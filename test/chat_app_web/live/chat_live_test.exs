defmodule ChatAppWeb.ChatLiveTest do
  use ChatAppWeb.ConnCase, async: false

  import ChatApp.AccountsFixtures
  import ChatApp.ChatFixtures
  import Phoenix.LiveViewTest

  alias ChatApp.Chat
  alias ChatApp.Presence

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

      assert has_element?(view, "#messages", "hello room")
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

  defp join_as(conn, user), do: init_test_session(conn, %{"user_id" => user.id})

  defp open_tab(user) do
    test = self()

    pid =
      spawn(fn ->
        {:ok, _ref} = Presence.track_user(user)
        send(test, {:tracked, self()})

        receive do
          :close -> :ok
        end
      end)

    assert_receive {:tracked, ^pid}
    pid
  end

  defp close_tab(pid) do
    ref = Process.monitor(pid)
    send(pid, :close)
    assert_receive {:DOWN, ^ref, :process, ^pid, :normal}
  end

  defp await_element(view, selector, text \\ nil, tries \\ 50)

  defp await_element(view, selector, text, 0) do
    assert has_element?(view, selector, text)
  end

  defp await_element(view, selector, text, tries) do
    if has_element?(view, selector, text) do
      assert has_element?(view, selector, text)
    else
      Process.sleep(5)
      await_element(view, selector, text, tries - 1)
    end
  end
end
