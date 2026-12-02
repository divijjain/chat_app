defmodule ChatApp.PresenceTest do
  use ChatApp.DataCase, async: false

  import ChatApp.AccountsFixtures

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
      :ok = ChatApp.Chat.subscribe()

      open_tab(user)

      assert_receive {:presence, {:join, ^id}}
      refute_received %Phoenix.Socket.Broadcast{event: "presence_diff"}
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

  defp close_tab(pid) do
    ref = Process.monitor(pid)
    send(pid, :close)
    assert_receive {:DOWN, ^ref, :process, ^pid, :normal}
  end

  defp online?(user), do: MapSet.member?(Presence.online_ids(), user.id)
end
