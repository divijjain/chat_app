defmodule ChatAppWeb.MultiClientTest do
  @moduledoc """
  Two connected clients at once — the behaviour a single-client test cannot prove.
  """

  use ChatAppWeb.ConnCase, async: false

  import ChatApp.AccountsFixtures
  import ChatApp.ChatFixtures
  import ChatAppWeb.LiveTestHelpers
  import Phoenix.LiveViewTest

  alias ChatApp.Presence

  setup do
    {:ok,
     alice: user_fixture(name: "Alice"),
     bob: user_fixture(name: "Bob"),
     room: room_fixture(name: "together")}
  end

  describe "message fan-out" do
    test "a message one client sends arrives at the other", ctx do
      {view_a, view_b} = both_in(ctx)

      view_a |> form("#message-form", message: %{body: "hello from alice"}) |> render_submit()

      await_element(view_b, "#messages", "hello from alice")
    end

    test "it is attributed to its sender for the receiver, not marked as theirs", ctx do
      {view_a, view_b} = both_in(ctx)

      view_a |> form("#message-form", message: %{body: "hello from alice"}) |> render_submit()

      await_element(view_b, "#messages", "Alice")
      refute has_element?(view_b, "#messages", "(you)")
      await_element(view_a, "#messages", "(you)")
    end

    test "a burst from one client arrives at the other in order", ctx do
      {view_a, view_b} = both_in(ctx)

      for body <- ~w(first second third) do
        view_a |> form("#message-form", message: %{body: body}) |> render_submit()
      end

      await_element(view_b, "#messages", "third")

      html = render(view_b)
      assert :binary.match(html, "first") < :binary.match(html, "second")
      assert :binary.match(html, "second") < :binary.match(html, "third")
    end

    test "both directions work on the same pair of views", ctx do
      {view_a, view_b} = both_in(ctx)

      view_a |> form("#message-form", message: %{body: "from alice"}) |> render_submit()
      await_element(view_b, "#messages", "from alice")

      view_b |> form("#message-form", message: %{body: "from bob"}) |> render_submit()
      await_element(view_a, "#messages", "from bob")
    end

    test "a message does not reach a client in another room", ctx do
      elsewhere = room_fixture()
      {:ok, view_a, _html} = enter(ctx.alice, ctx.room)
      {:ok, view_b, _html} = enter(ctx.bob, elsewhere)

      view_a |> form("#message-form", message: %{body: "only for this room"}) |> render_submit()

      await_element(view_a, "#messages", "only for this room")
      refute has_element?(view_b, "#messages", "only for this room")
    end
  end

  describe "presence between clients" do
    test "arriving in the room shows up in the other client's roster", ctx do
      {:ok, view_a, _html} = enter(ctx.alice, ctx.room)
      refute has_element?(view_a, "#chat-roster-#{ctx.bob.id}")

      {:ok, _view_b, _html} = enter(ctx.bob, ctx.room)

      await_element(view_a, "#chat-roster-#{ctx.bob.id} [aria-label='online']")
    end

    test "closing the room shows up as leaving", ctx do
      {view_a, view_b} = both_in(ctx)
      await_element(view_a, "#chat-roster-#{ctx.bob.id} [aria-label='online']")

      close_view(view_b)

      await_no_element(view_a, "#chat-roster-#{ctx.bob.id}")
    end

    test "a second tab keeps them here until the last one closes", ctx do
      bob_id = ctx.bob.id
      :ok = Presence.subscribe_room(ctx.room.id)
      {:ok, view_a, _html} = enter(ctx.alice, ctx.room)

      {:ok, first, _html} = enter(ctx.bob, ctx.room)
      {:ok, second, _html} = enter(ctx.bob, ctx.room)
      await_element(view_a, "#chat-roster-#{bob_id} [aria-label='online']")

      close_view(first)

      refute_receive {:presence, {:leave, ^bob_id}}, 200
      assert has_element?(view_a, "#chat-roster-#{bob_id} [aria-label='online']")

      close_view(second)

      await_no_element(view_a, "#chat-roster-#{bob_id}")
    end

    test "being in one room does not put you in another's roster", ctx do
      elsewhere = room_fixture()
      {:ok, view_a, _html} = enter(ctx.alice, ctx.room)
      {:ok, _view_b, _html} = enter(ctx.bob, elsewhere)

      await_element(view_a, "#chat-roster-#{ctx.alice.id}")
      refute has_element?(view_a, "#chat-roster-#{ctx.bob.id}")
    end
  end

  describe "the lobby watching the rooms" do
    test "somebody entering a room turns online for a lobby visitor", ctx do
      {:ok, lobby, _html} = live(ctx.conn, ~p"/")
      await_element(lobby, "#lobby-roster-#{ctx.bob.id} [aria-label='offline']")

      {:ok, _room, _html} = enter(ctx.bob, ctx.room)

      await_element(lobby, "#lobby-roster-#{ctx.bob.id} [aria-label='online']")
    end

    test "a brand new name appears in a lobby already open", ctx do
      {:ok, lobby, _html} = live(ctx.conn, ~p"/")
      refute has_element?(lobby, "#lobby-roster", "Carol")

      carol = user_fixture(name: "Carol")
      {:ok, _room, _html} = enter(carol, ctx.room)

      await_element(lobby, "#lobby-roster", "Carol")
    end
  end

  defp enter(user, room), do: user |> session_for() |> live(~p"/rooms/#{room.id}")

  defp both_in(%{alice: alice, bob: bob, room: room}) do
    {:ok, view_a, _html} = enter(alice, room)
    {:ok, view_b, _html} = enter(bob, room)
    {view_a, view_b}
  end
end
