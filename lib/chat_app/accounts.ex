defmodule ChatApp.Accounts do
  @moduledoc """
  Who exists.

  Users are identified by a display name and nothing else, unique without
  regard to case. `Schema.User` is private to this directory — callers get
  structs back but never name the module.
  """

  alias ChatApp.Accounts.Actions.FindOrCreateUser
  alias ChatApp.Accounts.Repository

  defdelegate list_users(opts \\ []), to: Repository
  defdelegate change_user(attrs \\ %{}), to: Repository
  defdelegate get_user(id), to: Repository
  defdelegate find_or_create_user(name), to: FindOrCreateUser, as: :run
end
