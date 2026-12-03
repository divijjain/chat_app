defmodule ChatApp.Accounts.Schema.User do
  @moduledoc """
  A chat participant, identified by nothing but a display name.
  """

  use Ecto.Schema

  import Ecto.Changeset

  schema "users" do
    field :name, :string

    timestamps(type: :utc_datetime_usec)
  end

  @type t :: %__MODULE__{
          id: pos_integer() | nil,
          name: String.t() | nil,
          inserted_at: DateTime.t() | nil,
          updated_at: DateTime.t() | nil
        }

  @doc """
  Casts and validates a display name.

  `unique_constraint/3` has to name the index explicitly: Ecto derives index
  names from column names, and it cannot derive the name of an expression
  index on `lower(name)`.
  """
  @spec changeset(t(), map()) :: Ecto.Changeset.t(t())
  def changeset(user, attrs) do
    user
    |> cast(attrs, [:name])
    |> update_change(:name, &String.trim/1)
    |> validate_required([:name])
    |> validate_length(:name, min: 1, max: 30)
    |> unique_constraint(:name, name: :users_lower_name_index)
  end
end
