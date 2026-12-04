defmodule ChatApp.Chat.Repository do
  @moduledoc """
  Every `Repo` call belonging to the `ChatApp.Chat` context.
  """

  import Ecto.Query

  alias ChatApp.Chat.Schema.Message
  alias ChatApp.Chat.Schema.Room
  alias ChatApp.Repo

  @default_limit 50

  @doc "Lists one room's most recent messages oldest-first, author preloaded."
  @spec list_recent_messages(pos_integer(), keyword()) :: [Message.t()]
  def list_recent_messages(room_id, opts \\ []) do
    limit = Keyword.get(opts, :limit, @default_limit)

    from(m in Message,
      where: m.room_id == ^room_id,
      order_by: [desc: m.inserted_at, desc: m.id],
      limit: ^limit,
      preload: [:author]
    )
    |> Repo.all()
    |> Enum.reverse()
  end

  @doc "A message changeset for the composer, validated without touching the database."
  @spec change_message(map()) :: Ecto.Changeset.t(Message.t())
  def change_message(attrs \\ %{}), do: Message.changeset(%Message{}, attrs)

  @doc "Inserts a message. Internal — `Chat.post_message/3` is the public path."
  @spec create_message(pos_integer(), pos_integer(), String.t()) ::
          {:ok, Message.t()} | {:error, Ecto.Changeset.t(Message.t())}
  def create_message(room_id, user_id, body) do
    %Message{room_id: room_id, user_id: user_id}
    |> Message.changeset(%{body: body})
    |> Repo.insert()
  end

  @doc "Every room, by name ignoring case."
  @spec list_rooms() :: [Room.t()]
  def list_rooms do
    from(r in Room, order_by: [asc: fragment("lower(?)", r.name)])
    |> Repo.all()
  end

  @doc """
  A room by id, or `:not_found`. The only check that makes a room readable.

  Ids arrive from URLs, so a non-numeric one is `:not_found` rather than a
  `CastError` — the caller is handling an untrusted parameter either way.
  """
  @spec get_room(pos_integer() | String.t()) :: {:ok, Room.t()} | {:error, :not_found}
  def get_room(id) when is_binary(id) do
    case Integer.parse(id) do
      {parsed, ""} -> get_room(parsed)
      _ -> {:error, :not_found}
    end
  end

  def get_room(id) when is_integer(id) and id > 0 do
    case Repo.get(Room, id) do
      nil -> {:error, :not_found}
      room -> {:ok, room}
    end
  end

  def get_room(_id), do: {:error, :not_found}

  @doc "A room by name, ignoring case."
  @spec get_room_by_name(String.t()) :: {:ok, Room.t()} | {:error, :not_found}
  def get_room_by_name(name) do
    from(r in Room, where: fragment("lower(?)", r.name) == ^String.downcase(name))
    |> Repo.one()
    |> case do
      nil -> {:error, :not_found}
      room -> {:ok, room}
    end
  end

  @doc "A room changeset for the create form."
  @spec change_room(map()) :: Ecto.Changeset.t(Room.t())
  def change_room(attrs \\ %{}), do: Room.changeset(%Room{}, attrs)

  @doc "Creates a room."
  @spec create_room(map()) :: {:ok, Room.t()} | {:error, Ecto.Changeset.t(Room.t())}
  def create_room(attrs) do
    %Room{}
    |> Room.changeset(attrs)
    |> Repo.insert()
  end

  @doc "Ids of every room, for warming or sweeping. Cheap — rooms are few."
  @spec room_ids() :: [pos_integer()]
  def room_ids, do: Repo.all(from(r in Room, select: r.id))
end
