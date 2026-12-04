defmodule ChatApp.Presence do
  @moduledoc """
  Who is here right now — on the node, and in each room.

  A `Phoenix.Tracker` CRDT keyed by user id — no database, nothing persisted.
  The tracker monitors the pids it tracks, so a dead tab untracks itself and
  a restart leaves everybody offline.

  Two scopes, because they answer different questions. The global topic answers
  "who is online" for the lobby. A room topic answers "who is in this room", and
  carries the display name in the tracker meta, so a room roster costs no query
  at all — which is one of the two per-mount queries multi-room removes.

  Published on each topic's proxy (`<topic>:clients`):

      {:presence, {:join, user_id}}
      {:presence, {:leave, user_id}}
  """

  use Phoenix.Presence,
    otp_app: :chat_app,
    pubsub_server: ChatApp.PubSub

  alias ChatApp.Accounts.Schema.User

  @topic "presence:lobby"

  @type event :: {:join, pos_integer()} | {:leave, pos_integer()}
  @type member :: %{id: pos_integer(), name: String.t()}

  @doc "Tracks the calling process as online. Guard the call with `connected?/1`."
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

  @doc "Subscribes the calling process to global join and leave notifications."
  @spec subscribe() :: :ok | {:error, term()}
  def subscribe, do: Phoenix.PubSub.subscribe(ChatApp.PubSub, proxy(@topic))

  @doc "The presence topic for one room."
  @spec room_topic(pos_integer()) :: String.t()
  def room_topic(room_id), do: "presence:room:#{room_id}"

  @doc "Tracks the calling process as present in a room, carrying its name."
  @spec track_room(pos_integer(), User.t()) :: {:ok, binary()} | {:error, term()}
  def track_room(room_id, user) do
    track(self(), room_topic(room_id), to_string(user.id), %{name: user.name})
  end

  @doc "Subscribes the calling process to one room's join and leave notifications."
  @spec subscribe_room(pos_integer()) :: :ok | {:error, term()}
  def subscribe_room(room_id) do
    Phoenix.PubSub.subscribe(ChatApp.PubSub, proxy(room_topic(room_id)))
  end

  @doc "Everyone present in a room, name included. Reads the CRDT, never the database."
  @spec room_members(pos_integer()) :: [member()]
  def room_members(room_id) do
    room_id
    |> room_topic()
    |> list()
    |> Enum.flat_map(&member/1)
  end

  @impl true
  def init(_opts), do: {:ok, %{}}

  @doc "Turns tracker diffs into one small message per user, on the local node only."
  @impl true
  def handle_metas(topic, %{joins: joins, leaves: leaves}, presences, state) do
    for {id, _meta} <- joins, do: notify(topic, {:join, String.to_integer(id)})

    for {id, _meta} <- leaves, not Map.has_key?(presences, id) do
      notify(topic, {:leave, String.to_integer(id)})
    end

    {:ok, state}
  end

  @spec member({String.t(), map()}) :: [member()]
  defp member({id, %{metas: [%{name: name} | _]}}) do
    [%{id: String.to_integer(id), name: name}]
  end

  defp member({_id, _presence}), do: []

  @spec proxy(String.t()) :: String.t()
  defp proxy(topic), do: topic <> ":clients"

  @spec notify(String.t(), event()) :: :ok
  defp notify(topic, payload) do
    Phoenix.PubSub.local_broadcast(ChatApp.PubSub, proxy(topic), {:presence, payload})
  end
end
