defmodule ChatAppWeb.RosterAssigns do
  @moduledoc """
  The roster assigns shared by every page that shows who is here.

  Both the lobby and the room keep the same three assigns — the user list, the
  set of online ids, and the roster merged from both — and react to the same
  presence messages. The merge itself is `ChatApp.Presence.Roster`; this is only
  the socket plumbing around it.
  """

  import Phoenix.Component, only: [assign: 2, assign: 3, update: 3]

  alias ChatApp.Accounts
  alias ChatApp.Presence
  alias ChatApp.Presence.Roster

  @doc "Assigns the user list, the online ids, and the roster built from both."
  def assign_roster(socket) do
    socket
    |> assign(users: Accounts.list_users(), online_user_ids: Presence.online_ids())
    |> rebuild()
  end

  @doc "Applies one presence event, fetching a user the page has not seen before."
  def apply_presence(socket, {:join, user_id}) do
    socket
    |> merge_unknown_user(user_id)
    |> update(:online_user_ids, &MapSet.put(&1, user_id))
    |> rebuild()
  end

  def apply_presence(socket, {:leave, user_id}) do
    socket
    |> update(:online_user_ids, &MapSet.delete(&1, user_id))
    |> rebuild()
  end

  defp rebuild(socket) do
    assign(socket, :roster, Roster.build(socket.assigns.users, socket.assigns.online_user_ids))
  end

  defp merge_unknown_user(socket, user_id) do
    if Enum.any?(socket.assigns.users, &(&1.id == user_id)) do
      socket
    else
      add_user(socket, Accounts.get_user(user_id))
    end
  end

  defp add_user(socket, {:ok, user}), do: update(socket, :users, &[user | &1])
  defp add_user(socket, {:error, :not_found}), do: socket
end
