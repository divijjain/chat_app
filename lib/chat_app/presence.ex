defmodule ChatApp.Presence do
  @moduledoc """
  Who is here right now.

  A `Phoenix.Tracker` CRDT keyed by user id — no database, nothing persisted.
  The tracker monitors the pids it tracks, so a dead tab untracks itself and
  a restart leaves everybody offline.

  Published on the proxy topic:

      {:presence, {:join, user_id}}
      {:presence, {:leave, user_id}}
  """

  use Phoenix.Presence,
    otp_app: :chat_app,
    pubsub_server: ChatApp.PubSub

  alias ChatApp.Accounts.Schema.User

  @topic "presence:lobby"
  @proxy_topic "presence:lobby:clients"

  @type event :: {:join, pos_integer()} | {:leave, pos_integer()}

  @doc "Tracks the calling process as the given user. Guard the call with `connected?/1`."
  @spec track_user(User.t()) :: {:ok, binary()} | {:error, term()}
  def track_user(user), do: track(self(), @topic, to_string(user.id), %{})

  @doc "The ids of every user holding at least one live connection."
  @spec online_ids() :: MapSet.t(pos_integer())
  def online_ids do
    @topic
    |> list()
    |> Map.keys()
    |> MapSet.new(&String.to_integer/1)
  end

  @doc "Subscribes the calling process to join and leave notifications."
  @spec subscribe() :: :ok | {:error, term()}
  def subscribe, do: Phoenix.PubSub.subscribe(ChatApp.PubSub, @proxy_topic)

  @impl true
  def init(_opts), do: {:ok, %{}}

  @doc "Turns tracker diffs into one small message per user, on the local node only."
  @impl true
  def handle_metas(_topic, %{joins: joins, leaves: leaves}, presences, state) do
    for {id, _meta} <- joins, do: notify({:join, String.to_integer(id)})

    for {id, _meta} <- leaves, not Map.has_key?(presences, id) do
      notify({:leave, String.to_integer(id)})
    end

    {:ok, state}
  end

  @spec notify(event()) :: :ok
  defp notify(payload) do
    Phoenix.PubSub.local_broadcast(ChatApp.PubSub, @proxy_topic, {:presence, payload})
  end
end
