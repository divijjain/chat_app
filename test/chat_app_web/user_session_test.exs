defmodule ChatAppWeb.UserSessionTest do
  use ChatAppWeb.ConnCase, async: true

  import ChatApp.AccountsFixtures

  alias ChatAppWeb.UserSession

  setup %{conn: conn} do
    {:ok, conn: init_test_session(conn, %{})}
  end

  describe "fetch_current_user/2" do
    test "assigns the user named by the session", %{conn: conn} do
      user = user_fixture()

      conn =
        conn
        |> UserSession.put_current_user(user)
        |> UserSession.fetch_current_user([])

      assert conn.assigns.current_user.id == user.id
    end

    test "assigns nil when nobody has joined", %{conn: conn} do
      conn = UserSession.fetch_current_user(conn, [])

      assert conn.assigns.current_user == nil
    end

    test "assigns nil when the session names a user who no longer exists", %{conn: conn} do
      conn =
        conn
        |> put_session("user_id", -1)
        |> UserSession.fetch_current_user([])

      assert conn.assigns.current_user == nil
    end
  end

  describe "on_mount :require_joined" do
    test "assigns the user and continues" do
      user = user_fixture()

      assert {:cont, socket} =
               UserSession.on_mount(:require_joined, %{}, %{"user_id" => user.id}, socket())

      assert socket.assigns.current_user.id == user.id
    end

    test "halts to the lobby when nobody has joined" do
      assert {:halt, socket} = UserSession.on_mount(:require_joined, %{}, %{}, socket())

      assert socket.redirected == {:redirect, %{to: ~p"/", status: 302}}
    end

    test "halts when the session names a user who no longer exists" do
      assert {:halt, socket} =
               UserSession.on_mount(:require_joined, %{}, %{"user_id" => -1}, socket())

      assert socket.redirected == {:redirect, %{to: ~p"/", status: 302}}
    end

    test "says why it sent you back" do
      assert {:halt, socket} = UserSession.on_mount(:require_joined, %{}, %{}, socket())

      assert socket.assigns.flash["error"] =~ "name"
    end
  end

  defp socket do
    %Phoenix.LiveView.Socket{assigns: %{__changed__: %{}, flash: %{}}}
  end
end
