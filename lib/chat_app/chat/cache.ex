defmodule ChatApp.Chat.Cache do
  @moduledoc """
  Every `:ets.*` call belonging to `ChatApp.Chat`: the room's last N messages.

  Read from any process; written only by `ChatApp.Chat.Fanout`, which owns the
  table. One ETS row, replaced whole, so no reader sees a half-trimmed window.

  Cold, disabled and owner-is-dead all answer `:miss` — the caller reads Postgres
  for each. A warm but empty room is `{:ok, []}`, not a miss. See `PRINCIPLES.md`
  §2.
  """

  alias ChatApp.Chat.Schema.Message

  @default_table :chat_recent_messages
  @key :recent

  @doc "The table name, overridable in config so a test can own its own."
  @spec table() :: atom()
  def table, do: Keyword.get(config(), :table, @default_table)

  @doc "Whether this node keeps a message cache at all."
  @spec enabled?() :: boolean()
  def enabled?, do: Keyword.get(config(), :enabled, true)

  @doc "Creates the table, owned by the calling process. Only `Fanout` calls this."
  @spec new(atom()) :: atom()
  def new(table) do
    :ets.new(table, [:set, :public, :named_table, read_concurrency: true])
  end

  @doc "Replaces the whole window in one atomic write. Only `Fanout` calls this."
  @spec put([Message.t()], atom()) :: :ok
  def put(messages, table) do
    case :ets.whereis(table) do
      :undefined -> :ok
      _tid -> insert(table, messages)
    end
  end

  @doc "The cached window oldest-first, or `:miss` when this node has no warm cache."
  @spec recent() :: {:ok, [Message.t()]} | :miss
  def recent, do: recent(table())

  @doc "As `recent/0`, against a named table."
  @spec recent(atom()) :: {:ok, [Message.t()]} | :miss
  def recent(table) do
    case :ets.whereis(table) do
      :undefined -> :miss
      _tid -> lookup(table)
    end
  end

  @spec insert(atom(), [Message.t()]) :: :ok
  defp insert(table, messages) do
    true = :ets.insert(table, {@key, messages})
    :ok
  end

  @spec lookup(atom()) :: {:ok, [Message.t()]} | :miss
  defp lookup(table) do
    case :ets.lookup(table, @key) do
      [{@key, messages}] -> {:ok, messages}
      [] -> :miss
    end
  end

  @spec config() :: keyword()
  defp config, do: Application.get_env(:chat_app, __MODULE__, [])
end
