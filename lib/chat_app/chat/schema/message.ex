defmodule ChatApp.Chat.Schema.Message do
  @moduledoc """
  Something said in the room.
  """

  use Ecto.Schema

  import Ecto.Changeset

  alias ChatApp.Chat.Schema.Author

  schema "messages" do
    field :body, :string
    belongs_to :author, Author, foreign_key: :user_id

    timestamps(type: :utc_datetime_usec)
  end

  @doc "Casts and validates a message body. `user_id` is set programmatically, never cast."
  def changeset(message, attrs) do
    message
    |> cast(attrs, [:body])
    |> update_change(:body, &String.trim/1)
    |> validate_required([:body])
    |> validate_length(:body, min: 1, max: 2000)
    |> foreign_key_constraint(:user_id)
  end
end
