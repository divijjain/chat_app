defmodule ChatAppWeb.SessionController do
  @moduledoc """
  Joining and leaving the room.

  Exists because a LiveView cannot write the Plug session — the lobby form
  posts here so identity survives a refresh and a reconnect.
  """

  use ChatAppWeb, :controller

  alias ChatApp.Accounts
  alias ChatAppWeb.CoreComponents
  alias ChatAppWeb.UserSession

  @doc "Finds or creates the named user and writes them into the session."
  def create(conn, %{"user" => user_params}) do
    case Accounts.find_or_create_user(Map.get(user_params, "name", "")) do
      {:ok, user} ->
        conn
        |> UserSession.put_current_user(user)
        |> redirect(to: ~p"/rooms")

      {:error, changeset} ->
        conn
        |> put_flash(:error, name_error(changeset))
        |> redirect(to: ~p"/")
    end
  end

  @doc "Clears the session and returns to the lobby."
  def delete(conn, _params) do
    conn
    |> UserSession.clear_current_user()
    |> redirect(to: ~p"/")
  end

  defp name_error(changeset) do
    changeset.errors
    |> CoreComponents.translate_errors(:name)
    |> Enum.map_join(", ", &("Name " <> &1))
  end
end
