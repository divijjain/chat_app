defmodule ChatAppWeb.ChatLiveTest do
  use ChatAppWeb.ConnCase, async: false

  import ChatApp.AccountsFixtures
  import ChatApp.ChatFixtures
  import ChatAppWeb.LiveTestHelpers
  import Phoenix.LiveViewTest

  alias ChatApp.Chat
  alias ChatApp.Chat.Cache

  setup do
    {:ok, user: user_fixture(name: "alice")}
  end

  describe "getting in" do
    test "sends a visitor back to the lobby", %{conn: conn} do
      assert {:error, {:redirect, %{to: "/"}}} = live(conn, ~p"/chat")
    end

    test "says why they were sent back", %{conn: conn} do
      assert {:error, {:redirect, %{flash: flash}}} = live(conn, ~p"/chat")
      assert Phoenix.Flash.get(flash, :error) =~ "name"
    end

    test "sends back a session naming a user who no longer exists", %{conn: conn} do
      conn = init_test_session(conn, %{"user_id" => -1})

      assert {:error, {:redirect, %{to: "/"}}} = live(conn, ~p"/chat")
    end

    test "lets a joined user in", %{conn: conn, user: user} do
      {:ok, view, _html} = conn |> join_as(user) |> live(~p"/chat")

      assert has_element?(view, "#message-form")
      assert has_element?(view, "#chat-roster")
    end
  end

  describe "the message history" do
    test "shows the recent messages oldest first", %{conn: conn, user: user} do
      message_fixture(user_id: user.id, body: "first thing")
      message_fixture(user_id: user.id, body: "second thing")

      {:ok, view, html} = conn |> join_as(user) |> live(~p"/chat")

      assert has_element?(view, "#messages", "first thing")
      assert has_element?(view, "#messages", "second thing")

      assert :binary.match(html, "first thing") < :binary.match(html, "second thing")
    end

    test "says so when nothing has been said", %{conn: conn, user: user} do
      {:ok, view, _html} = conn |> join_as(user) |> live(~p"/chat")

      assert render(view) =~ "Nothing said yet"
    end

    test "marks your own messages as yours", %{conn: conn, user: user} do
      other = user_fixture(name: "bob")
      message_fixture(user_id: user.id, body: "mine")
      message_fixture(user_id: other.id, body: "theirs")

      {:ok, view, _html} = conn |> join_as(user) |> live(~p"/chat")

      assert has_element?(view, "#messages", "(you)")
      assert has_element?(view, "#messages", "bob")
    end
  end

  describe "sending" do
    test "renders a message the sender posted", %{conn: conn, user: user} do
      {:ok, view, _html} = conn |> join_as(user) |> live(~p"/chat")

      view |> form("#message-form", message: %{body: "hello room"}) |> render_submit()

      await_element(view, "#messages", "hello room")
    end

    test "clears the composer afterwards", %{conn: conn, user: user} do
      {:ok, view, _html} = conn |> join_as(user) |> live(~p"/chat")

      view |> form("#message-form", message: %{body: "hello room"}) |> render_submit()

      refute has_element?(view, "#message-form input[value='hello room']")
      assert_push_event(view, "composer:sent", %{})
    end

    test "leaves a rejected body in the composer to be corrected", %{conn: conn, user: user} do
      {:ok, view, _html} = conn |> join_as(user) |> live(~p"/chat")

      view
      |> form("#message-form", message: %{body: String.duplicate("a", 2001)})
      |> render_submit()

      refute_push_event(view, "composer:sent", %{})
    end

    test "rejects a blank body without posting", %{conn: conn, user: user} do
      {:ok, view, _html} = conn |> join_as(user) |> live(~p"/chat")

      html = view |> form("#message-form", message: %{body: "   "}) |> render_submit()

      assert html =~ "can&#39;t be blank"
      assert Chat.list_recent_messages() == []
    end

    test "attributes the message to the sender, not to a name in the params", %{
      conn: conn,
      user: user
    } do
      {:ok, view, _html} = conn |> join_as(user) |> live(~p"/chat")

      view |> form("#message-form", message: %{body: "hello room"}) |> render_submit()

      assert [%{body: "hello room", user_id: author_id}] = Chat.list_recent_messages()
      assert author_id == user.id
    end
  end

  describe "scrolling to the latest message" do
    test "marks the sender's own message as theirs", %{conn: conn, user: user} do
      {:ok, view, _html} = conn |> join_as(user) |> live(~p"/chat")

      view |> form("#message-form", message: %{body: "hello room"}) |> render_submit()

      assert_push_event(view, "scroll-to-latest", %{own: true})
    end

    test "marks somebody else's message as not theirs", %{conn: conn, user: user} do
      {:ok, view, _html} = conn |> join_as(user) |> live(~p"/chat")
      other = user_fixture(name: "bob")

      {:ok, _message} = Chat.post_message(other, "hello from bob")

      assert_push_event(view, "scroll-to-latest", %{own: false})
    end

    test "does not scroll for a message that was rejected", %{conn: conn, user: user} do
      {:ok, view, _html} = conn |> join_as(user) |> live(~p"/chat")

      view |> form("#message-form", message: %{body: "   "}) |> render_submit()

      refute_push_event(view, "scroll-to-latest", %{})
    end
  end

  describe "presence" do
    test "shows the arriving user as online in their own roster", %{conn: conn, user: user} do
      {:ok, view, _html} = conn |> join_as(user) |> live(~p"/chat")

      await_element(view, "#chat-roster-#{user.id} [aria-label='online']")
    end

    test "shows somebody else arriving", %{conn: conn, user: user} do
      other = user_fixture(name: "bob")
      {:ok, view, _html} = conn |> join_as(user) |> live(~p"/chat")

      open_tab(other)

      await_element(view, "#chat-roster-#{other.id} [aria-label='online']")
    end

    test "shows them leaving again", %{conn: conn, user: user} do
      other = user_fixture(name: "bob")
      {:ok, view, _html} = conn |> join_as(user) |> live(~p"/chat")

      tab = open_tab(other)
      await_element(view, "#chat-roster-#{other.id} [aria-label='online']")

      close_tab(tab)

      await_element(view, "#chat-roster-#{other.id} [aria-label='offline']")
    end
  end

  describe "the message cache" do
    setup do
      table = :"chat_live_cache_#{System.unique_integer([:positive])}"
      previous = Application.get_env(:chat_app, Cache)
      Application.put_env(:chat_app, Cache, table: table, enabled: true)
      on_exit(fn -> Application.put_env(:chat_app, Cache, previous) end)

      {:ok, table: table}
    end

    test "mount renders the cached window instead of querying", %{
      conn: conn,
      user: user,
      table: table
    } do
      persisted = rendered_message_fixture(user, body: "in the database")
      Cache.new(table)
      Cache.put([%{persisted | body: "only in the cache"}], table)

      {:ok, view, _html} = conn |> join_as(user) |> live(~p"/chat")

      assert has_element?(view, "#messages", "only in the cache")
      refute has_element?(view, "#messages", "in the database")
    end

    test "mount falls back to Postgres when the cache is cold", %{conn: conn, user: user} do
      rendered_message_fixture(user, body: "straight from the database")

      {:ok, view, _html} = conn |> join_as(user) |> live(~p"/chat")

      assert has_element?(view, "#messages", "straight from the database")
    end
  end
end
