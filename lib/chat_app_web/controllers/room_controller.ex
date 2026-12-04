defmodule ChatAppWeb.RoomController do
  @moduledoc """
  Keeps the old single-room URL working.

  `/chat` predates rooms and is in README screenshots and bookmarks, so it
  redirects to the room the migration backfilled every existing message into,
  and to the index if that room has since been renamed or removed.
  """

  use ChatAppWeb, :controller

  alias ChatApp.Chat

  @default_room "general"

  @spec default(Plug.Conn.t(), map()) :: Plug.Conn.t()
  def default(conn, _params) do
    case Chat.get_room_by_name(@default_room) do
      {:ok, room} -> redirect(conn, to: ~p"/rooms/#{room.id}")
      {:error, :not_found} -> redirect(conn, to: ~p"/rooms")
    end
  end
end
