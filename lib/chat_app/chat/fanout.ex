defmodule ChatApp.Chat.Fanout do
  @moduledoc """
  One process per active room: it batches that room's broadcasts and keeps its
  cache row.

  The first arrival after an idle window goes out at once; arrivals during the
  cooldown that follows go out together when it closes. A fixed cooldown, never
  reset by an arrival, and a flushed batch is never empty.

  Rooms are started on demand through `ensure_started/1` and stop themselves
  after `idle_ms` with nothing said. Stopping is safe: subscriptions belong to
  PubSub, not to this process, so a later post restarts the room and reaches
  everyone still listening. A clean stop drops the room's cache row, which
  bounds memory to active rooms; a crash keeps it, so a restart costs nobody a
  query.

  Delivery is best-effort, as PubSub already was: `terminate/2` drains the buffer
  and a start re-broadcasts the last second of messages. Cache order uses the
  timestamp as an integer, because a `DateTime` sort key compares by term order
  and so weighs microseconds ahead of seconds.

  The `flush` event carries `duration` because it is this process's saturation
  gauge: a flush approaching `window_ms` means one process can no longer carry
  the room, and the answer is to shard the topic rather than widen the window.

  Why this process exists and what it costs are argued in `PRINCIPLES.md` §5.
  """

  use GenServer

  alias ChatApp.Chat.Cache
  alias ChatApp.Chat.Events
  alias ChatApp.Chat.Repository
  alias ChatApp.Chat.Schema.Message

  @registry ChatApp.Chat.Registry
  @supervisor ChatApp.Chat.RoomSupervisor

  @cache_limit 50
  @recovery_window_ms 1_000
  @default_window_ms 150
  @default_idle_ms 900_000

  defstruct [
    :room_id,
    window_ms: @default_window_ms,
    idle_ms: @default_idle_ms,
    cooling: nil,
    idle: nil,
    buffer: [],
    recent: [],
    table: nil
  ]

  @typep state :: %__MODULE__{
           room_id: pos_integer(),
           window_ms: non_neg_integer(),
           idle_ms: timeout(),
           cooling: reference() | nil,
           idle: reference() | nil,
           buffer: [Message.t()],
           recent: [Message.t()],
           table: atom() | nil
         }

  @doc "This room's registered name."
  @spec via(pos_integer()) :: GenServer.name()
  def via(room_id), do: {:via, Registry, {@registry, {:fanout, room_id}}}

  @doc "Starts the room if it is not running. Idempotent, and safe to race."
  @spec ensure_started(pos_integer()) :: {:ok, pid()} | {:error, term()}
  def ensure_started(room_id) do
    case Registry.lookup(@registry, {:fanout, room_id}) do
      [{pid, _}] ->
        {:ok, pid}

      [] ->
        case DynamicSupervisor.start_child(@supervisor, {__MODULE__, room_id: room_id}) do
          {:ok, pid} -> {:ok, pid}
          {:error, {:already_started, pid}} -> {:ok, pid}
          other -> other
        end
    end
  end

  @doc "Hands a persisted message to its room's fan-out. Never blocks the caller."
  @spec enqueue(pos_integer(), Message.t()) :: :ok
  def enqueue(room_id, %Message{} = message), do: cast(via(room_id), message)

  @doc "As `enqueue/2`, against an already-resolved server."
  @spec cast(GenServer.server(), Message.t()) :: :ok
  def cast(server, %Message{} = message), do: GenServer.cast(server, {:enqueue, message})

  @doc false
  def child_spec(opts) do
    %{
      id: {__MODULE__, Keyword.fetch!(opts, :room_id)},
      start: {__MODULE__, :start_link, [opts]},
      restart: :transient
    }
  end

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) do
    {name, opts} = Keyword.pop_lazy(opts, :name, fn -> via(Keyword.fetch!(opts, :room_id)) end)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @impl true
  def init(opts) do
    Process.flag(:trap_exit, true)

    state = %__MODULE__{
      room_id: Keyword.fetch!(opts, :room_id),
      window_ms: window_ms(opts),
      idle_ms: idle_ms(opts)
    }

    state = %{state | idle: arm_idle(state)}

    case cache_table(opts) do
      nil -> {:ok, state}
      table -> {:ok, %{state | table: table}, {:continue, :warm}}
    end
  end

  @impl true
  def handle_continue(:warm, state) do
    recent = Repository.list_recent_messages(state.room_id, limit: @cache_limit)
    Cache.put(state.room_id, recent, state.table)
    recover(state.room_id, recent)
    {:noreply, %{state | recent: recent}}
  end

  @impl true
  def handle_cast({:enqueue, message}, %__MODULE__{cooling: nil} = state) do
    {:noreply, flush([message], %{state | cooling: arm(state.window_ms)})}
  end

  def handle_cast({:enqueue, message}, state) do
    {:noreply, %{state | buffer: [message | state.buffer]}}
  end

  @impl true
  def handle_info(:window_closed, %__MODULE__{buffer: []} = state) do
    {:noreply, %{state | cooling: nil}}
  end

  def handle_info(:window_closed, state) do
    batch = Enum.reverse(state.buffer)
    {:noreply, flush(batch, %{state | buffer: [], cooling: arm(state.window_ms)})}
  end

  def handle_info(:idle, %__MODULE__{buffer: []} = state), do: {:stop, :normal, state}
  def handle_info(:idle, state), do: {:noreply, %{state | idle: arm_idle(state)}}

  @impl true
  def terminate(reason, state) do
    _state = drain(state)
    if reason == :normal, do: Cache.delete(state.room_id, state.table)
    :ok
  end

  @spec drain(state()) :: state()
  defp drain(%__MODULE__{buffer: []} = state), do: state
  defp drain(state), do: flush(Enum.reverse(state.buffer), state)

  @spec flush([Message.t()], state()) :: state()
  defp flush(messages, state) do
    recent = merge(state.recent, messages)
    Cache.put(state.room_id, recent, state.table)

    {duration, _} =
      :timer.tc(fn -> Events.broadcast_messages_created(state.room_id, messages) end)

    :telemetry.execute(
      [:chat_app, :chat, :fanout, :flush],
      %{batch_size: length(messages), duration: duration},
      %{room_id: state.room_id, window_ms: state.window_ms}
    )

    %{state | recent: recent, idle: arm_idle(state)}
  end

  @spec merge([Message.t()], [Message.t()]) :: [Message.t()]
  defp merge(recent, messages) do
    (recent ++ messages)
    |> Enum.uniq_by(& &1.id)
    |> Enum.sort_by(&position/1)
    |> Enum.take(-@cache_limit)
  end

  @spec position(Message.t()) :: {integer(), pos_integer()}
  defp position(%Message{} = message) do
    {DateTime.to_unix(message.inserted_at, :microsecond), message.id}
  end

  @spec recover(pos_integer(), [Message.t()]) :: :ok | {:error, term()}
  defp recover(room_id, recent) do
    cutoff = DateTime.add(DateTime.utc_now(), -@recovery_window_ms, :millisecond)

    case Enum.filter(recent, &(DateTime.compare(&1.inserted_at, cutoff) == :gt)) do
      [] -> :ok
      messages -> Events.broadcast_messages_created(room_id, messages)
    end
  end

  @spec arm(non_neg_integer()) :: reference() | nil
  defp arm(0), do: nil
  defp arm(window_ms), do: Process.send_after(self(), :window_closed, window_ms)

  @spec arm_idle(state()) :: reference() | nil
  defp arm_idle(%__MODULE__{idle_ms: :infinity}), do: nil

  defp arm_idle(%__MODULE__{idle: previous, idle_ms: idle_ms}) do
    if previous, do: Process.cancel_timer(previous)
    Process.send_after(self(), :idle, idle_ms)
  end

  @spec window_ms(keyword()) :: non_neg_integer()
  defp window_ms(opts) do
    Keyword.get_lazy(opts, :window_ms, fn ->
      Keyword.get(config(), :window_ms, @default_window_ms)
    end)
  end

  @spec idle_ms(keyword()) :: timeout()
  defp idle_ms(opts) do
    Keyword.get_lazy(opts, :idle_ms, fn ->
      Keyword.get(config(), :idle_ms, @default_idle_ms)
    end)
  end

  @spec cache_table(keyword()) :: atom() | nil
  defp cache_table(opts) do
    cond do
      Keyword.has_key?(opts, :table) -> opts[:table]
      Keyword.get(opts, :cache, Cache.enabled?()) -> Cache.table()
      true -> nil
    end
  end

  @spec config() :: keyword()
  defp config, do: Application.get_env(:chat_app, __MODULE__, [])
end
