defmodule ChatApp.Chat.Schema.Message do
  @moduledoc """
  Something said in the room.
  """

  use Ecto.Schema

  import Ecto.Changeset

  alias ChatApp.Chat.Schema.Author
  alias ChatApp.Chat.Schema.Room

  schema "messages" do
    field :body, :string
    belongs_to :author, Author, foreign_key: :user_id
    belongs_to :room, Room

    timestamps(type: :utc_datetime_usec)
  end

  @type t :: %__MODULE__{
          id: pos_integer() | nil,
          body: String.t() | nil,
          user_id: pos_integer() | nil,
          room_id: pos_integer() | nil,
          author: Author.t() | Ecto.Association.NotLoaded.t(),
          room: Room.t() | Ecto.Association.NotLoaded.t(),
          inserted_at: DateTime.t() | nil,
          updated_at: DateTime.t() | nil
        }

  @doc "Casts and validates a message body. `user_id` and `room_id` are set programmatically."
  @spec changeset(t(), map()) :: Ecto.Changeset.t(t())
  def changeset(message, attrs) do
    message
    |> cast(attrs, [:body])
    |> update_change(:body, &String.trim/1)
    |> validate_required([:body])
    |> validate_length(:body, min: 1, max: 2000)
    |> foreign_key_constraint(:user_id)
    |> foreign_key_constraint(:room_id)
  end

  @doc "Attaches an in-memory author, standing in for a preload the caller already has."
  @spec put_author(t(), %{id: pos_integer(), name: String.t()}) :: t()
  def put_author(%__MODULE__{} = message, author) do
    %{message | author: Author.new(author)}
  end
end
