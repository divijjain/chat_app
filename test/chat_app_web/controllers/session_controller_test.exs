defmodule ChatAppWeb.SessionControllerTest do
  use ChatAppWeb.ConnCase, async: true

  import ChatApp.AccountsFixtures

  alias ChatApp.Accounts

  describe "POST /join" do
    test "creates the user and writes the session", %{conn: conn} do
      conn = post(conn, ~p"/join", user: %{name: "alice"})

      assert redirected_to(conn) == ~p"/rooms"

      user_id = get_session(conn, "user_id")
      assert {:ok, %{name: "alice"}} = Accounts.get_user(user_id)
    end

    test "reuses an existing user rather than failing on the unique index", %{conn: conn} do
      user = user_fixture(name: "alice")

      conn = post(conn, ~p"/join", user: %{name: "alice"})

      assert get_session(conn, "user_id") == user.id
    end

    test "treats a differently cased name as the same person", %{conn: conn} do
      user = user_fixture(name: "Alice")

      conn = post(conn, ~p"/join", user: %{name: "alice"})

      assert get_session(conn, "user_id") == user.id
    end

    test "trims the submitted name", %{conn: conn} do
      conn = post(conn, ~p"/join", user: %{name: "  alice  "})

      assert {:ok, %{name: "alice"}} = Accounts.get_user(get_session(conn, "user_id"))
    end

    test "rejects a blank name without joining", %{conn: conn} do
      conn = post(conn, ~p"/join", user: %{name: ""})

      assert redirected_to(conn) == ~p"/"
      assert Phoenix.Flash.get(conn.assigns.flash, :error) == "Name can't be blank"
      refute get_session(conn, "user_id")
    end

    test "rejects a name that is too long, saying how long is allowed", %{conn: conn} do
      conn = post(conn, ~p"/join", user: %{name: String.duplicate("a", 31)})

      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "30"
      refute get_session(conn, "user_id")
    end
  end

  describe "DELETE /leave" do
    test "clears the session", %{conn: conn} do
      conn = post(conn, ~p"/join", user: %{name: "alice"})
      assert get_session(conn, "user_id")

      conn = delete(conn, ~p"/leave")

      assert redirected_to(conn) == ~p"/"
      refute get_session(conn, "user_id")
    end

    test "is harmless when nobody has joined", %{conn: conn} do
      conn = delete(conn, ~p"/leave")

      assert redirected_to(conn) == ~p"/"
      refute get_session(conn, "user_id")
    end
  end
end
