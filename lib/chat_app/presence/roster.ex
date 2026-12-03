defmodule ChatApp.Presence.Roster do
  @moduledoc """
  Merges a user list with a set of online ids.

  Pure — no database, no schema aliases, no knowledge of the `User` struct.
  Takes any map carrying `:id` and `:name`, which is what lets the web layer
  compose `Accounts` and `Presence` without a module that reaches into both.
  """

  @type entry :: %{id: pos_integer(), name: String.t(), status: :online | :offline}

  @doc "Builds roster entries, online users first, then by name ignoring case."
  @spec build([%{id: pos_integer(), name: String.t()}], MapSet.t(pos_integer())) :: [entry()]
  def build(users, %MapSet{} = online_user_ids) do
    users
    |> Enum.map(fn user ->
      %{
        id: user.id,
        name: user.name,
        status: if(MapSet.member?(online_user_ids, user.id), do: :online, else: :offline)
      }
    end)
    |> Enum.sort_by(&{&1.status != :online, String.downcase(&1.name)})
  end
end
