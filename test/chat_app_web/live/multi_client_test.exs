defmodule ChatAppWeb.MultiClientTest do
  @moduledoc """
  Two connected clients at once — the behaviour a single-client test cannot prove.
  """

  use ChatAppWeb.ConnCase, async: false

  import ChatApp.AccountsFixtures
  import ChatAppWeb.LiveTestHelpers
  import Phoenix.LiveViewTest

  alias ChatApp.Presence

  setup do
    {:ok, alice: user_fixture(name: "Alice"), bob: user_fixture(name: "Bob")}
  end

  describe "message fan-out" do
    test "a message one client sends arrives at the other", %{alice: alice, bob: bob} do
      {:ok, view_a, _html} = alice |> session_for() |> live(~p"/chat")
      {:ok, view_b, _html} = bob |> session_for() |> live(~p"/chat")

      view_a |> form("#message-form", message: %{body: "hello from alice"}) |> render_submit()

      await_element(view_b, "#messages", "hello from alice")
    end

    test "it is attributed to its sender for the receiver, not marked as theirs", %{
      alice: alice,
      bob: bob
    } do
      {:ok, view_a, _html} = alice |> session_for() |> live(~p"/chat")
      {:ok, view_b, _html} = bob |> session_for() |> live(~p"/chat")

      view_a |> form("#message-form", message: %{body: "hello from alice"}) |> render_submit()

      await_element(view_b, "#messages", "Alice")
      refute has_element?(view_b, "#messages", "(you)")
      await_element(view_a, "#messages", "(you)")
    end

    test "a burst from one client arrives at the other in order", %{alice: alice, bob: bob} do
      {:ok, view_a, _html} = alice |> session_for() |> live(~p"/chat")
      {:ok, view_b, _html} = bob |> session_for() |> live(~p"/chat")

      for body <- ~w(first second third) do
        view_a |> form("#message-form", message: %{body: body}) |> render_submit()
      end

      await_element(view_b, "#messages", "third")

      html = render(view_b)
      assert :binary.match(html, "first") < :binary.match(html, "second")
      assert :binary.match(html, "second") < :binary.match(html, "third")
    end

    test "both directions work on the same pair of views", %{alice: alice, bob: bob} do
      {:ok, view_a, _html} = alice |> session_for() |> live(~p"/chat")
      {:ok, view_b, _html} = bob |> session_for() |> live(~p"/chat")

      view_a |> form("#message-form", message: %{body: "from alice"}) |> render_submit()
      await_element(view_b, "#messages", "from alice")

      view_b |> form("#message-form", message: %{body: "from bob"}) |> render_submit()
      await_element(view_a, "#messages", "from bob")
    end
  end

  describe "presence between clients" do
    test "arriving in the room shows up in the other client's roster", %{alice: alice, bob: bob} do
      {:ok, view_a, _html} = alice |> session_for() |> live(~p"/chat")
      await_element(view_a, "#chat-roster-#{bob.id} [aria-label='offline']")

      {:ok, _view_b, _html} = bob |> session_for() |> live(~p"/chat")

      await_element(view_a, "#chat-roster-#{bob.id} [aria-label='online']")
    end

    test "closing the room shows up as leaving", %{alice: alice, bob: bob} do
      {:ok, view_a, _html} = alice |> session_for() |> live(~p"/chat")
      {:ok, view_b, _html} = bob |> session_for() |> live(~p"/chat")
      await_element(view_a, "#chat-roster-#{bob.id} [aria-label='online']")

      close_view(view_b)

      await_element(view_a, "#chat-roster-#{bob.id} [aria-label='offline']")
    end

    test "a second tab keeps them here until the last one closes", %{alice: alice, bob: bob} do
      bob_id = bob.id
      :ok = Presence.subscribe()
      {:ok, view_a, _html} = alice |> session_for() |> live(~p"/chat")

      {:ok, first, _html} = bob |> session_for() |> live(~p"/chat")
      {:ok, second, _html} = bob |> session_for() |> live(~p"/chat")
      await_element(view_a, "#chat-roster-#{bob.id} [aria-label='online']")

      close_view(first)

      refute_receive {:presence, {:leave, ^bob_id}}, 200
      assert has_element?(view_a, "#chat-roster-#{bob.id} [aria-label='online']")

      close_view(second)

      await_element(view_a, "#chat-roster-#{bob.id} [aria-label='offline']")
    end
  end

  describe "the lobby watching the room" do
    test "somebody entering the room turns online for a lobby visitor", %{conn: conn, bob: bob} do
      {:ok, lobby, _html} = live(conn, ~p"/")
      await_element(lobby, "#lobby-roster-#{bob.id} [aria-label='offline']")

      {:ok, _room, _html} = bob |> session_for() |> live(~p"/chat")

      await_element(lobby, "#lobby-roster-#{bob.id} [aria-label='online']")
    end

    test "a brand new name appears in a lobby already open", %{conn: conn} do
      {:ok, lobby, _html} = live(conn, ~p"/")
      refute has_element?(lobby, "#lobby-roster", "Carol")

      carol = user_fixture(name: "Carol")
      {:ok, _room, _html} = carol |> session_for() |> live(~p"/chat")

      await_element(lobby, "#lobby-roster", "Carol")
    end
  end
end
