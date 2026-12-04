defmodule ChatApp.PresenceTest do
  use ChatApp.DataCase, async: false

  import ChatApp.AccountsFixtures
  import ChatApp.ChatFixtures

  alias ChatApp.Presence

  setup do
    :ok = Presence.subscribe()
  end

  describe "track_user/1" do
    test "puts the user online" do
      %{id: id} = user = user_fixture()

      open_tab(user)

      assert_receive {:presence, {:join, ^id}}
      assert online?(user)
    end

    test "leaves other users alone" do
      %{id: id} = user = user_fixture()
      other = user_fixture()

      open_tab(user)
      assert_receive {:presence, {:join, ^id}}

      refute online?(other)
    end
  end

  describe "the tracked topic" do
    test "keeps presence diffs out of chat subscribers' mailboxes" do
      %{id: id} = user = user_fixture()
      :ok = ChatApp.Chat.subscribe(room_fixture().id)

      open_tab(user)

      assert_receive {:presence, {:join, ^id}}
      refute_received %Phoenix.Socket.Broadcast{event: "presence_diff"}
    end
  end

  describe "room presence" do
    test "a room roster carries names, so it needs no query" do
      user = user_fixture(name: "Rosalind")
      room = room_fixture()

      open_room_tab(room.id, user)

      assert [%{id: id, name: "Rosalind"}] = Presence.room_members(room.id)
      assert id == user.id
    end

    test "being in one room does not put you in another" do
      user = user_fixture()
      room = room_fixture()
      other = room_fixture()

      open_room_tab(room.id, user)

      assert Presence.room_members(other.id) == []
    end

    test "a room roster is empty before anyone arrives" do
      assert Presence.room_members(room_fixture().id) == []
    end

    test "room presence does not make somebody globally online" do
      user = user_fixture()

      open_room_tab(room_fixture().id, user)

      refute online?(user)
    end
  end

  describe "losing a connection" do
    test "takes the user offline" do
      %{id: id} = user = user_fixture()
      tab = open_tab(user)
      assert_receive {:presence, {:join, ^id}}

      close_tab(tab)

      assert_receive {:presence, {:leave, ^id}}
      refute online?(user)
    end
  end

  describe "multiple tabs" do
    test "keep the user online until the last one closes" do
      %{id: id} = user = user_fixture()
      first = open_tab(user)
      second = open_tab(user)

      close_tab(first)

      refute_receive {:presence, {:leave, ^id}}, 200
      assert online?(user)

      close_tab(second)

      assert_receive {:presence, {:leave, ^id}}
      refute online?(user)
    end
  end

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

  defp open_room_tab(room_id, user) do
    test = self()

    pid =
      spawn(fn ->
        {:ok, _ref} = Presence.track_room(room_id, user)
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

  defp online?(user), do: MapSet.member?(Presence.online_ids(), user.id)
end
