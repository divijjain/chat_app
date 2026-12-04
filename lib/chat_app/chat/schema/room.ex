defmodule ChatApp.Chat.Schema.Room do
  @moduledoc """
  A named room. Public: existing is the only thing that makes one readable.
  """

  use Ecto.Schema

  import Ecto.Changeset

  schema "rooms" do
    field :name, :string

    timestamps(type: :utc_datetime_usec)
  end

  @type t :: %__MODULE__{
          id: pos_integer() | nil,
          name: String.t() | nil,
          inserted_at: DateTime.t() | nil,
          updated_at: DateTime.t() | nil
        }

  @doc "Casts and validates a room name, unique ignoring case."
  @spec changeset(t(), map()) :: Ecto.Changeset.t(t())
  def changeset(room, attrs) do
    room
    |> cast(attrs, [:name])
    |> update_change(:name, &String.trim/1)
    |> validate_required([:name])
    |> validate_length(:name, min: 1, max: 40)
    |> unique_constraint(:name, name: :rooms_lower_name_index)
  end
end
