defmodule ChatAppWeb.LobbyLiveTest do
  use ChatAppWeb.ConnCase, async: false

  import ChatApp.AccountsFixtures
  import Phoenix.LiveViewTest

  alias ChatApp.Presence

  describe "joining" do
    test "offers the join form to a visitor", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")

      assert has_element?(view, "#join-form")
      refute has_element?(view, "#joined-notice")
    end

    test "shows who you are instead, once joined", %{conn: conn} do
      user = user_fixture(name: "alice")

      {:ok, view, _html} = conn |> join_as(user) |> live(~p"/")

      assert has_element?(view, "#joined-notice", "alice")
      assert has_element?(view, "#leave-link")
      refute has_element?(view, "#join-form")
    end

    test "reports a blank name without submitting", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")

      html =
        view
        |> form("#join-form", user: %{name: ""})
        |> render_change()

      assert html =~ "can&#39;t be blank"
      refute has_element?(view, "#join-form[phx-trigger-action]")
    end

    test "reports a name over the length limit", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")

      html =
        view
        |> form("#join-form", user: %{name: String.duplicate("a", 31)})
        |> render_change()

      assert html =~ "should be at most 30"
    end

    test "hands a valid name to the controller by triggering the form action", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")

      view |> form("#join-form", user: %{name: "alice"}) |> render_submit()

      assert has_element?(view, "#join-form[phx-trigger-action][action='/join']")
    end
  end

  describe "the roster" do
    test "lists everyone who exists, offline by default", %{conn: conn} do
      user_fixture(name: "alice")
      user_fixture(name: "bob")

      {:ok, view, _html} = live(conn, ~p"/")

      assert has_element?(view, "#lobby-roster", "alice")
      assert has_element?(view, "#lobby-roster", "bob")
      assert has_element?(view, "#lobby-roster li [aria-label='offline']")
      refute has_element?(view, "#lobby-roster li [aria-label='online']")
    end

    test "says so when nobody has joined", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")

      assert render(view) =~ "Nobody has joined yet"
    end

    test "turns a user online when they appear in the room", %{conn: conn} do
      user = user_fixture(name: "alice")
      {:ok, view, _html} = live(conn, ~p"/")

      open_tab(user)

      await_element(view, "#lobby-roster-#{user.id} [aria-label='online']")
    end

    test "turns them offline again when they go", %{conn: conn} do
      user = user_fixture(name: "alice")
      {:ok, view, _html} = live(conn, ~p"/")

      tab = open_tab(user)
      await_element(view, "#lobby-roster-#{user.id} [aria-label='online']")

      close_tab(tab)

      await_element(view, "#lobby-roster-#{user.id} [aria-label='offline']")
    end

    test "shows somebody who joined after the page was open", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")
      refute has_element?(view, "#lobby-roster", "carol")

      open_tab(user_fixture(name: "carol"))

      await_element(view, "#lobby-roster", "carol")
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
