defmodule ChatApp.Chat do
  @moduledoc """
  What was said, and where.

  Rooms are public: existing is the only thing that makes one readable, which is
  why `get_room/1` is the gate every caller passes through before subscribing.
  `Schema.Message`, `Schema.Room` and `Schema.Author` are private to this
  directory.
  """

  alias ChatApp.Chat.Actions.{ListRecentMessages, PostMessage}
  alias ChatApp.Chat.Events
  alias ChatApp.Chat.Fanout
  alias ChatApp.Chat.Repository
  alias ChatApp.Chat.Schema.Message
  alias ChatApp.Chat.Schema.Room

  @spec list_rooms() :: [Room.t()]
  defdelegate list_rooms(), to: Repository

  @doc """
  A room by id, or `:not_found`.

  The authorization check for a public room. Callers must pass it before
  `subscribe/1`, or a client could listen to any room by guessing an id.
  """
  @spec get_room(pos_integer() | String.t()) :: {:ok, Room.t()} | {:error, :not_found}
  defdelegate get_room(id), to: Repository

  @spec get_room_by_name(String.t()) :: {:ok, Room.t()} | {:error, :not_found}
  defdelegate get_room_by_name(name), to: Repository

  @spec change_room(map()) :: Ecto.Changeset.t(Room.t())
  defdelegate change_room(attrs \\ %{}), to: Repository

  @spec create_room(map()) :: {:ok, Room.t()} | {:error, Ecto.Changeset.t(Room.t())}
  defdelegate create_room(attrs), to: Repository

  @spec list_recent_messages(pos_integer(), keyword()) :: [Message.t()]
  defdelegate list_recent_messages(room_id, opts \\ []), to: ListRecentMessages, as: :run

  @spec change_message(map()) :: Ecto.Changeset.t(Message.t())
  defdelegate change_message(attrs \\ %{}), to: Repository

  @typedoc "Anything carrying the two author fields — a `User` struct is one."
  @type author :: %{id: pos_integer(), name: String.t()}

  @spec post_message(pos_integer(), author(), String.t()) ::
          {:ok, Message.t()} | {:error, Ecto.Changeset.t(Message.t())}
  defdelegate post_message(room_id, author, body), to: PostMessage, as: :run

  @doc "Subscribes the caller to a room. Authorize with `get_room/1` first."
  @spec subscribe(pos_integer()) :: :ok | {:error, term()}
  defdelegate subscribe(room_id), to: Events

  @doc "Starts a room's fan-out so a reader's first message does not have to."
  @spec ensure_room_started(pos_integer()) :: {:ok, pid()} | {:error, term()}
  defdelegate ensure_room_started(room_id), to: Fanout, as: :ensure_started
end
