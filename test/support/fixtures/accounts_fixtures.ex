defmodule ChatApp.AccountsFixtures do
  @moduledoc """
  Test data for the `ChatApp.Accounts` context.
  """

  alias ChatApp.Accounts.Repository

  @doc "Inserts a user through the repository, with a generated name unless one is given."
  def user_fixture(attrs \\ %{}) do
    name =
      attrs
      |> Map.new()
      |> Map.get(:name, "user-#{System.unique_integer([:positive])}")

    {:ok, user} = Repository.create_user(%{name: name})
    user
  end
end
