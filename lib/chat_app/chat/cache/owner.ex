defmodule ChatApp.Chat.Cache.Owner do
  @moduledoc """
  Owns the message cache table and does nothing else.

  An ETS table dies with the process that created it. Rooms come and go, so the
  table cannot belong to a room: this process holds it for the life of the node,
  and a room crash costs only its own row. See `PRINCIPLES.md` §2.
  """

  use GenServer

  alias ChatApp.Chat.Cache

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) do
    {name, opts} = Keyword.pop(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @impl true
  def init(opts) do
    if Keyword.get(opts, :enabled, Cache.enabled?()) do
      Cache.new(Keyword.get(opts, :table, Cache.table()))
    end

    {:ok, %{}}
  end
end
