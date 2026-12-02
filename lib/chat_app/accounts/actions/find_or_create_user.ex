defmodule ChatApp.Accounts.Actions.FindOrCreateUser do
  @moduledoc """
  Resolves a display name to a user, creating one if the name is unclaimed.

  Private to `ChatApp.Accounts` — reached through
  `Accounts.find_or_create_user/1`.
  """

  alias ChatApp.Accounts.Repository

  @doc "Finds or creates a user by display name, re-fetching if a concurrent insert won the race."
  def run(name) when is_binary(name) do
    name = String.trim(name)

    case Repository.get_user_by_name(name) do
      {:ok, user} -> {:ok, user}
      {:error, :not_found} -> create(name)
    end
  end

  defp create(name) do
    case Repository.create_user(%{name: name}) do
      {:ok, user} -> {:ok, user}
      {:error, changeset} -> resolve_conflict(changeset, name)
    end
  end

  defp resolve_conflict(changeset, name) do
    if name_taken?(changeset) do
      Repository.get_user_by_name(name)
    else
      {:error, changeset}
    end
  end

  defp name_taken?(%Ecto.Changeset{errors: errors}) do
    Enum.any?(errors, fn {field, {_message, opts}} ->
      field == :name and Keyword.get(opts, :constraint) == :unique
    end)
  end
end
