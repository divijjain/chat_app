defmodule ChatApp.Accounts.Repository do
  @moduledoc """
  Every `Repo` call belonging to the `ChatApp.Accounts` context.
  """

  import Ecto.Query

  alias ChatApp.Accounts.Schema.User
  alias ChatApp.Repo

  @default_limit 100

  @doc "Lists users, bounded and ordered by name so the limit truncates deterministically."
  def list_users(opts \\ []) do
    limit = Keyword.get(opts, :limit, @default_limit)

    User
    |> order_by([u], asc: u.name, asc: u.id)
    |> limit(^limit)
    |> Repo.all()
  end

  @doc "Fetches a user by id."
  def get_user(id) do
    case Repo.get(User, id) do
      nil -> {:error, :not_found}
      %User{} = user -> {:ok, user}
    end
  end

  @doc "Fetches an already-trimmed name, case-folded to match the `lower(name)` index."
  def get_user_by_name(name) do
    query = from(u in User, where: fragment("lower(?)", u.name) == ^String.downcase(name))

    case Repo.one(query) do
      nil -> {:error, :not_found}
      %User{} = user -> {:ok, user}
    end
  end

  @doc "A user changeset for the join form, validated without touching the database."
  def change_user(attrs \\ %{}), do: User.changeset(%User{}, attrs)

  @doc "Inserts a user. Internal — `Accounts.find_or_create_user/1` is the public path."
  def create_user(attrs) do
    %User{}
    |> User.changeset(attrs)
    |> Repo.insert()
  end
end
