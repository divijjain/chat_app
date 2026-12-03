defmodule ChatAppWeb.RosterAssignsTest do
  use ChatApp.DataCase, async: true

  import ChatApp.AccountsFixtures

  alias ChatAppWeb.RosterAssigns

  describe "assign_roster/1" do
    test "assigns the user list, the online ids, and the roster built from both" do
      user = user_fixture()

      socket = RosterAssigns.assign_roster(socket())

      assert Enum.map(socket.assigns.users, & &1.id) == [user.id]
      assert socket.assigns.online_user_ids == MapSet.new()
      assert [%{id: id, status: :offline}] = socket.assigns.roster
      assert id == user.id
    end
  end

  describe "apply_presence/2 on a join" do
    test "marks a user the page already knows about as online" do
      user = user_fixture()
      socket = RosterAssigns.assign_roster(socket())

      socket = RosterAssigns.apply_presence(socket, {:join, user.id})

      assert socket.assigns.online_user_ids == MapSet.new([user.id])
      assert [%{status: :online}] = socket.assigns.roster
    end

    test "fetches a user who joined after the page loaded" do
      socket = RosterAssigns.assign_roster(socket())
      latecomer = user_fixture(name: "Latecomer")

      socket = RosterAssigns.apply_presence(socket, {:join, latecomer.id})

      assert [%{id: id, name: "Latecomer", status: :online}] = socket.assigns.roster
      assert id == latecomer.id
    end

    test "does not fetch a user it already holds twice over" do
      user = user_fixture()
      socket = RosterAssigns.assign_roster(socket())

      socket =
        socket
        |> RosterAssigns.apply_presence({:join, user.id})
        |> RosterAssigns.apply_presence({:join, user.id})

      assert length(socket.assigns.users) == 1
      assert length(socket.assigns.roster) == 1
    end

    test "ignores a join for an id with no user behind it" do
      socket = RosterAssigns.assign_roster(socket())

      socket = RosterAssigns.apply_presence(socket, {:join, -1})

      assert socket.assigns.users == []
      assert socket.assigns.roster == []
      assert socket.assigns.online_user_ids == MapSet.new([-1])
    end
  end

  describe "apply_presence/2 on a leave" do
    test "takes the user offline but leaves them on the roster" do
      user = user_fixture()

      socket =
        socket()
        |> RosterAssigns.assign_roster()
        |> RosterAssigns.apply_presence({:join, user.id})
        |> RosterAssigns.apply_presence({:leave, user.id})

      assert socket.assigns.online_user_ids == MapSet.new()
      assert [%{id: id, status: :offline}] = socket.assigns.roster
      assert id == user.id
    end

    test "tolerates a leave for somebody who was never online" do
      user = user_fixture()

      socket =
        socket()
        |> RosterAssigns.assign_roster()
        |> RosterAssigns.apply_presence({:leave, user.id})

      assert socket.assigns.online_user_ids == MapSet.new()
      assert [%{status: :offline}] = socket.assigns.roster
    end
  end

  defp socket, do: %Phoenix.LiveView.Socket{assigns: %{__changed__: %{}}}
end
