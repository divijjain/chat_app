defmodule ChatAppWeb.UserSession do
  @moduledoc """
  The one place identity is read, for both halves of the stack.

  `fetch_current_user/2` is a plug for controllers; `on_mount/4` is the hook for
  `live_session`. A LiveView cannot write the Plug session, so joining goes
  through `SessionController` and both halves then read the same `:user_id`.

  A session naming a user who no longer exists counts as not joined.
  """

  use ChatAppWeb, :verified_routes

  import Plug.Conn

  alias ChatApp.Accounts

  @session_key "user_id"

  @doc "Writes the joined user into a renewed session."
  def put_current_user(conn, user) do
    conn
    |> configure_session(renew: true)
    |> put_session(@session_key, user.id)
  end

  @doc "Empties the session and drops its cookie, so leaving keeps nothing behind."
  def clear_current_user(conn) do
    conn
    |> clear_session()
    |> configure_session(drop: true)
  end

  @doc "Plug assigning `:current_user`, or `nil` when the session names nobody live."
  def fetch_current_user(conn, _opts) do
    assign(conn, :current_user, session_user(get_session(conn, @session_key)))
  end

  @doc "`live_session` hooks: `:mount_current_user` allows a `nil` user, `:require_joined` does not."
  def on_mount(:mount_current_user, _params, session, socket) do
    {:cont, Phoenix.Component.assign(socket, :current_user, session_user(session[@session_key]))}
  end

  def on_mount(:require_joined, _params, session, socket) do
    case session_user(session[@session_key]) do
      nil -> {:halt, to_lobby(socket)}
      user -> {:cont, Phoenix.Component.assign(socket, :current_user, user)}
    end
  end

  defp session_user(nil), do: nil

  defp session_user(user_id) do
    case Accounts.get_user(user_id) do
      {:ok, user} -> user
      {:error, :not_found} -> nil
    end
  end

  defp to_lobby(socket) do
    socket
    |> Phoenix.LiveView.put_flash(:error, "Enter a name to join the chat.")
    |> Phoenix.LiveView.redirect(to: ~p"/")
  end
end
