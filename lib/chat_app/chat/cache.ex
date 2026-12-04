defmodule ChatApp.Chat.Cache do
  @moduledoc """
  Every `:ets.*` call belonging to `ChatApp.Chat`: each room's last N messages.

  One table, one row per room, keyed by room id — not a table per room, because
  ETS tables are a VM-wide resource (`:ets.system_info(:ets_limit)`, 8192 here)
  and a row costs nothing. Each row is replaced whole, so no reader sees a
  half-trimmed window.

  Read from any process; written only by that room's `ChatApp.Chat.Fanout`. The
  table is owned by `ChatApp.Chat.Cache.Owner`, which outlives every room, so a
  room crash costs its own row and nobody else's.

  Cold, disabled and no-table-at-all all answer `:miss` — the caller reads
  Postgres for each. A warm but empty room is `{:ok, []}`, not a miss. See
  `PRINCIPLES.md` §2.
  """

  alias ChatApp.Chat.Schema.Message

  @default_table :chat_recent_messages

  @doc "The table name, overridable in config so a test can own its own."
  @spec table() :: atom()
  def table, do: Keyword.get(config(), :table, @default_table)

  @doc "Whether this node keeps a message cache at all."
  @spec enabled?() :: boolean()
  def enabled?, do: Keyword.get(config(), :enabled, true)

  @doc "Creates the table. Only `Cache.Owner` calls this."
  @spec new(atom()) :: atom()
  def new(table) do
    :ets.new(table, [:set, :public, :named_table, read_concurrency: true])
  end

  @doc "Replaces one room's whole window atomically. Only its `Fanout` calls this."
  @spec put(pos_integer(), [Message.t()], atom()) :: :ok
  def put(room_id, messages, table) do
    case :ets.whereis(table) do
      :undefined ->
        :ok

      _tid ->
        true = :ets.insert(table, {room_id, messages})
        :ok
    end
  end

  @doc "Forgets one room's window, so a cold read falls back to Postgres."
  @spec delete(pos_integer(), atom()) :: :ok
  def delete(room_id, table) do
    case :ets.whereis(table) do
      :undefined ->
        :ok

      _tid ->
        true = :ets.delete(table, room_id)
        :ok
    end
  end

  @doc "A room's cached window oldest-first, or `:miss` when it has no warm one."
  @spec recent(pos_integer()) :: {:ok, [Message.t()]} | :miss
  def recent(room_id), do: recent(room_id, table())

  @doc "As `recent/1`, against a named table."
  @spec recent(pos_integer(), atom()) :: {:ok, [Message.t()]} | :miss
  def recent(room_id, table) do
    case :ets.whereis(table) do
      :undefined -> :miss
      _tid -> lookup(table, room_id)
    end
  end

  @spec lookup(atom(), pos_integer()) :: {:ok, [Message.t()]} | :miss
  defp lookup(table, room_id) do
    case :ets.lookup(table, room_id) do
      [{^room_id, messages}] -> {:ok, messages}
      [] -> :miss
    end
  end

  @spec config() :: keyword()
  defp config, do: Application.get_env(:chat_app, __MODULE__, [])
end
