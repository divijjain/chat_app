defmodule ChatAppWeb.ChatLiveTest do
  use ChatAppWeb.ConnCase, async: false

  import ChatApp.AccountsFixtures
  import ChatApp.ChatFixtures
  import ChatAppWeb.LiveTestHelpers
  import Phoenix.LiveViewTest

  alias ChatApp.Chat
  alias ChatApp.Chat.Cache

  setup do
    {:ok, user: user_fixture(name: "alice"), room: room_fixture(name: "the-room")}
  end

  describe "getting in" do
    test "sends a visitor back to the lobby", %{conn: conn, room: room} do
      assert {:error, {:redirect, %{to: "/"}}} = live(conn, ~p"/rooms/#{room.id}")
    end

    test "says why they were sent back", %{conn: conn, room: room} do
      assert {:error, {:redirect, %{flash: flash}}} = live(conn, ~p"/rooms/#{room.id}")
      assert Phoenix.Flash.get(flash, :error) =~ "name"
    end

    test "sends back a session naming a user who no longer exists", %{conn: conn, room: room} do
      conn = init_test_session(conn, %{"user_id" => -1})

      assert {:error, {:redirect, %{to: "/"}}} = live(conn, ~p"/rooms/#{room.id}")
    end

    test "lets a joined user in", %{conn: conn, user: user, room: room} do
      {:ok, view, _html} = conn |> join_as(user) |> live(~p"/rooms/#{room.id}")

      assert has_element?(view, "#message-form")
      assert has_element?(view, "#chat-roster")
    end

    test "names the room it let them into", %{conn: conn, user: user, room: room} do
      {:ok, view, _html} = conn |> join_as(user) |> live(~p"/rooms/#{room.id}")

      assert has_element?(view, "h1", room.name)
    end
  end

  describe "a room that is not there" do
    test "sends an unknown id back to the index", %{conn: conn, user: user} do
      assert {:error, {:live_redirect, %{to: "/rooms"}}} =
               conn |> join_as(user) |> live(~p"/rooms/#{-1}")
    end

    test "sends a malformed id back rather than raising", %{conn: conn, user: user} do
      assert {:error, {:live_redirect, %{to: "/rooms"}}} =
               conn |> join_as(user) |> live(~p"/rooms/nonsense")
    end

    test "says why", %{conn: conn, user: user} do
      assert {:error, {:live_redirect, %{flash: flash}}} =
               conn |> join_as(user) |> live(~p"/rooms/#{-1}")

      assert Phoenix.Flash.get(flash, :error) =~ "does not exist"
    end
  end

  describe "the message history" do
    test "shows the recent messages oldest first", %{conn: conn, user: user, room: room} do
      message_fixture(room_id: room.id, user_id: user.id, body: "first thing")
      message_fixture(room_id: room.id, user_id: user.id, body: "second thing")

      {:ok, view, html} = conn |> join_as(user) |> live(~p"/rooms/#{room.id}")

      assert has_element?(view, "#messages", "first thing")
      assert has_element?(view, "#messages", "second thing")

      assert :binary.match(html, "first thing") < :binary.match(html, "second thing")
    end

    test "says so when nothing has been said", %{conn: conn, user: user, room: room} do
      {:ok, view, _html} = conn |> join_as(user) |> live(~p"/rooms/#{room.id}")

      assert render(view) =~ "Nothing said yet"
    end

    test "shows only this room's messages", %{conn: conn, user: user, room: room} do
      other = room_fixture()
      message_fixture(room_id: room.id, user_id: user.id, body: "said in here")
      message_fixture(room_id: other.id, user_id: user.id, body: "said next door")

      {:ok, view, _html} = conn |> join_as(user) |> live(~p"/rooms/#{room.id}")

      assert has_element?(view, "#messages", "said in here")
      refute has_element?(view, "#messages", "said next door")
    end

    test "marks your own messages as yours", %{conn: conn, user: user, room: room} do
      other = user_fixture(name: "bob")
      message_fixture(room_id: room.id, user_id: user.id, body: "mine")
      message_fixture(room_id: room.id, user_id: other.id, body: "theirs")

      {:ok, view, _html} = conn |> join_as(user) |> live(~p"/rooms/#{room.id}")

      assert has_element?(view, "#messages", "(you)")
      assert has_element?(view, "#messages", "bob")
    end
  end

  describe "sending" do
    test "renders a message the sender posted", %{conn: conn, user: user, room: room} do
      {:ok, view, _html} = conn |> join_as(user) |> live(~p"/rooms/#{room.id}")

      view |> form("#message-form", message: %{body: "hello room"}) |> render_submit()

      await_element(view, "#messages", "hello room")
    end

    test "clears the composer afterwards", %{conn: conn, user: user, room: room} do
      {:ok, view, _html} = conn |> join_as(user) |> live(~p"/rooms/#{room.id}")

      view |> form("#message-form", message: %{body: "hello room"}) |> render_submit()

      refute has_element?(view, "#message-form input[value='hello room']")
      assert_push_event(view, "composer:sent", %{})
    end

    test "leaves a rejected body in the composer to be corrected", %{
      conn: conn,
      user: user,
      room: room
    } do
      {:ok, view, _html} = conn |> join_as(user) |> live(~p"/rooms/#{room.id}")

      view
      |> form("#message-form", message: %{body: String.duplicate("a", 2001)})
      |> render_submit()

      refute_push_event(view, "composer:sent", %{})
    end

    test "rejects a blank body without posting", %{conn: conn, user: user, room: room} do
      {:ok, view, _html} = conn |> join_as(user) |> live(~p"/rooms/#{room.id}")

      html = view |> form("#message-form", message: %{body: "   "}) |> render_submit()

      assert html =~ "can&#39;t be blank"
      assert Chat.list_recent_messages(room.id) == []
    end

    test "posts into the room it is showing", %{conn: conn, user: user, room: room} do
      other = room_fixture()
      {:ok, view, _html} = conn |> join_as(user) |> live(~p"/rooms/#{room.id}")

      view |> form("#message-form", message: %{body: "hello room"}) |> render_submit()

      assert [%{body: "hello room"}] = Chat.list_recent_messages(room.id)
      assert Chat.list_recent_messages(other.id) == []
    end

    test "attributes the message to the sender, not to a name in the params", %{
      conn: conn,
      user: user,
      room: room
    } do
      {:ok, view, _html} = conn |> join_as(user) |> live(~p"/rooms/#{room.id}")

      view |> form("#message-form", message: %{body: "hello room"}) |> render_submit()

      assert [%{body: "hello room", user_id: author_id}] = Chat.list_recent_messages(room.id)
      assert author_id == user.id
    end
  end

  describe "scrolling to the latest message" do
    test "marks the sender's own message as theirs", %{conn: conn, user: user, room: room} do
      {:ok, view, _html} = conn |> join_as(user) |> live(~p"/rooms/#{room.id}")

      view |> form("#message-form", message: %{body: "hello room"}) |> render_submit()

      assert_push_event(view, "scroll-to-latest", %{own: true})
    end

    test "marks somebody else's message as not theirs", %{conn: conn, user: user, room: room} do
      {:ok, view, _html} = conn |> join_as(user) |> live(~p"/rooms/#{room.id}")
      other = user_fixture(name: "bob")

      {:ok, _message} = Chat.post_message(room.id, other, "hello from bob")

      assert_push_event(view, "scroll-to-latest", %{own: false})
    end

    test "does not scroll for a message that was rejected", %{conn: conn, user: user, room: room} do
      {:ok, view, _html} = conn |> join_as(user) |> live(~p"/rooms/#{room.id}")

      view |> form("#message-form", message: %{body: "   "}) |> render_submit()

      refute_push_event(view, "scroll-to-latest", %{})
    end
  end

  describe "presence" do
    test "shows the arriving user in the room's roster", %{conn: conn, user: user, room: room} do
      {:ok, view, _html} = conn |> join_as(user) |> live(~p"/rooms/#{room.id}")

      await_element(view, "#chat-roster-#{user.id} [aria-label='online']")
    end

    test "shows somebody else arriving", %{conn: conn, user: user, room: room} do
      other = user_fixture(name: "bob")
      {:ok, view, _html} = conn |> join_as(user) |> live(~p"/rooms/#{room.id}")

      open_room_tab(room.id, other)

      await_element(view, "#chat-roster-#{other.id} [aria-label='online']")
    end

    test "drops them from the roster when they leave", %{conn: conn, user: user, room: room} do
      other = user_fixture(name: "bob")
      {:ok, view, _html} = conn |> join_as(user) |> live(~p"/rooms/#{room.id}")

      tab = open_room_tab(room.id, other)
      await_element(view, "#chat-roster-#{other.id}")

      close_tab(tab)

      # Unlike the lobby's roster, a room shows who is here, not everyone who
      # exists — so leaving removes the row rather than greying it out.
      await_no_element(view, "#chat-roster-#{other.id}")
    end

    test "does not show someone present in a different room", %{
      conn: conn,
      user: user,
      room: room
    } do
      other = user_fixture(name: "bob")
      elsewhere = room_fixture()
      {:ok, view, _html} = conn |> join_as(user) |> live(~p"/rooms/#{room.id}")

      open_room_tab(elsewhere.id, other)

      await_element(view, "#chat-roster-#{user.id}")
      refute has_element?(view, "#chat-roster-#{other.id}")
    end
  end

  describe "the message cache" do
    setup %{room: room} do
      table = :"chat_live_cache_#{System.unique_integer([:positive])}"
      previous = Application.get_env(:chat_app, Cache)
      Application.put_env(:chat_app, Cache, table: table, enabled: true)
      on_exit(fn -> Application.put_env(:chat_app, Cache, previous) end)

      Cache.new(table)
      {:ok, table: table, room: room}
    end

    test "mount renders the cached window instead of querying", %{
      conn: conn,
      user: user,
      room: room,
      table: table
    } do
      persisted = rendered_message_fixture(user, room_id: room.id, body: "in the database")

      # Start and warm the room first, so its own warm cannot land on top of the
      # row planted below. mount only ensures it is started, never re-warms it.
      {:ok, pid} = Chat.ensure_room_started(room.id)
      _ = :sys.get_state(pid)

      Cache.put(room.id, [%{persisted | body: "only in the cache"}], table)

      {:ok, view, _html} = conn |> join_as(user) |> live(~p"/rooms/#{room.id}")

      assert has_element?(view, "#messages", "only in the cache")
      refute has_element?(view, "#messages", "in the database")
    end

    test "mount falls back to Postgres when the room has no warm window", %{
      conn: conn,
      user: user,
      room: room,
      table: table
    } do
      rendered_message_fixture(user, room_id: room.id, body: "straight from the database")

      assert Cache.recent(room.id, table) == :miss

      {:ok, view, _html} = conn |> join_as(user) |> live(~p"/rooms/#{room.id}")

      assert has_element?(view, "#messages", "straight from the database")
    end
  end
end
