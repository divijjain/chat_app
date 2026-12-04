defmodule ChatApp.Chat.Schema.Author do
  @moduledoc """
  Chat's read projection of a message author: id and display name, nothing else.

  Chat does not import `Accounts.Schema.User`, so the two contexts stay
  decoupled and a broadcast payload can only ever carry these two fields.
  """

  use Ecto.Schema

  schema "users" do
    field :name, :string
  end

  @type t :: %__MODULE__{id: pos_integer() | nil, name: String.t()}

  @doc "Builds an author in memory from anything carrying the two fields."
  @spec new(%{id: pos_integer(), name: String.t()}) :: t()
  def new(%{id: id, name: name}), do: %__MODULE__{id: id, name: name}
end
