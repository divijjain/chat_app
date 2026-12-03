defmodule ChatApp.Accounts do
  @moduledoc """
  Who exists.

  Users are identified by a display name and nothing else, unique without
  regard to case. `Schema.User` is private to this directory — callers get
  structs back but never name the module.
  """

  alias ChatApp.Accounts.Actions.FindOrCreateUser
  alias ChatApp.Accounts.Repository
  alias ChatApp.Accounts.Schema.User

  @spec list_users(keyword()) :: [User.t()]
  defdelegate list_users(opts \\ []), to: Repository

  @spec change_user(map()) :: Ecto.Changeset.t(User.t())
  defdelegate change_user(attrs \\ %{}), to: Repository

  @spec get_user(pos_integer()) :: {:ok, User.t()} | {:error, :not_found}
  defdelegate get_user(id), to: Repository

  @spec find_or_create_user(String.t()) :: {:ok, User.t()} | {:error, Ecto.Changeset.t(User.t())}
  defdelegate find_or_create_user(name), to: FindOrCreateUser, as: :run
end
