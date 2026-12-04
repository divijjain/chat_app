defmodule ChatAppWeb.RoomsLiveTest do
  use ChatAppWeb.ConnCase, async: false

  import ChatApp.AccountsFixtures
  import ChatApp.ChatFixtures
  import ChatAppWeb.LiveTestHelpers
  import Phoenix.LiveViewTest

  alias ChatApp.Chat

  setup do
    {:ok, user: user_fixture(name: "alice")}
  end

  describe "getting in" do
    test "sends a visitor back to the lobby", %{conn: conn} do
      assert {:error, {:redirect, %{to: "/"}}} = live(conn, ~p"/rooms")
    end

    test "lets a joined user in", %{conn: conn, user: user} do
      {:ok, view, _html} = conn |> join_as(user) |> live(~p"/rooms")

      assert has_element?(view, "#rooms")
      assert has_element?(view, "#room-form")
    end
  end

  describe "the list" do
    test "shows a room, linked by id", %{conn: conn, user: user} do
      room = room_fixture(name: "elixir-talk")

      {:ok, view, _html} = conn |> join_as(user) |> live(~p"/rooms")

      assert has_element?(view, "#room-#{room.id}", "elixir-talk")
      assert has_element?(view, ~s|#room-#{room.id} a[href="/rooms/#{room.id}"]|)
    end

    test "counts nobody in an empty room", %{conn: conn, user: user} do
      room = room_fixture()

      {:ok, view, _html} = conn |> join_as(user) |> live(~p"/rooms")

      assert has_element?(view, "#room-#{room.id}", "0 here")
    end

    test "counts somebody who is in it", %{conn: conn, user: user} do
      room = room_fixture()
      {:ok, view, _html} = conn |> join_as(user) |> live(~p"/rooms")

      open_room_tab(room.id, user_fixture(name: "bob"))

      await_element(view, "#room-#{room.id}", "1 here")
    end

    test "counts them out again when they leave", %{conn: conn, user: user} do
      room = room_fixture()
      {:ok, view, _html} = conn |> join_as(user) |> live(~p"/rooms")

      tab = open_room_tab(room.id, user_fixture(name: "bob"))
      await_element(view, "#room-#{room.id}", "1 here")

      close_tab(tab)

      await_element(view, "#room-#{room.id}", "0 here")
    end

    test "does not count somebody in a different room", %{conn: conn, user: user} do
      room = room_fixture()
      elsewhere = room_fixture()
      {:ok, view, _html} = conn |> join_as(user) |> live(~p"/rooms")

      open_room_tab(elsewhere.id, user_fixture(name: "bob"))

      await_element(view, "#room-#{elsewhere.id}", "1 here")
      assert has_element?(view, "#room-#{room.id}", "0 here")
    end
  end

  describe "creating one" do
    test "makes the room and goes straight into it", %{conn: conn, user: user} do
      {:ok, view, _html} = conn |> join_as(user) |> live(~p"/rooms")

      view |> form("#room-form", room: %{name: "brand-new"}) |> render_submit()

      assert {:ok, room} = Chat.get_room_by_name("brand-new")
      assert_redirected(view, ~p"/rooms/#{room.id}")
    end

    test "rejects a name already taken, ignoring case", %{conn: conn, user: user} do
      room_fixture(name: "taken")
      {:ok, view, _html} = conn |> join_as(user) |> live(~p"/rooms")

      html = view |> form("#room-form", room: %{name: "TAKEN"}) |> render_submit()

      assert html =~ "has already been taken"
    end

    test "rejects a blank name without creating anything", %{conn: conn, user: user} do
      {:ok, view, _html} = conn |> join_as(user) |> live(~p"/rooms")
      before = length(Chat.list_rooms())

      html = view |> form("#room-form", room: %{name: "   "}) |> render_submit()

      assert html =~ "can&#39;t be blank"
      assert length(Chat.list_rooms()) == before
    end
  end

  describe "the old single-room URL" do
    test "sends /chat to the room the migration backfilled into", %{conn: conn, user: user} do
      assert {:ok, general} = Chat.get_room_by_name("general")

      conn = conn |> join_as(user) |> get(~p"/chat")

      assert redirected_to(conn) == ~p"/rooms/#{general.id}"
    end
  end
end
