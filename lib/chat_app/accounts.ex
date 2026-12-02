defmodule ChatApp.Accounts do
  @moduledoc """
  Who exists.

  Users are identified by a display name and nothing else, unique without
  regard to case. `Schema.User` is private to this directory — callers get
  structs back but never name the module.
  """

  alias ChatApp.Accounts.Repository

  defdelegate list_users(opts \\ []), to: Repository
  defdelegate get_user(id), to: Repository
end
