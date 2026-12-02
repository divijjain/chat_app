defmodule ChatApp.Presence.RosterTest do
  use ExUnit.Case, async: true

  alias ChatApp.Presence.Roster

  describe "build/2" do
    test "marks users holding a connection online and the rest offline" do
      users = [user(1, "alice"), user(2, "bob")]

      assert [
               %{id: 1, name: "alice", status: :online},
               %{id: 2, name: "bob", status: :offline}
             ] = Roster.build(users, online([1]))
    end

    test "marks everyone offline when nobody is connected" do
      users = [user(1, "alice"), user(2, "bob")]

      assert Enum.all?(Roster.build(users, online([])), &(&1.status == :offline))
    end

    test "sorts online users ahead of offline users" do
      users = [user(1, "alice"), user(2, "bob"), user(3, "carol")]

      assert [
               %{name: "bob", status: :online},
               %{name: "alice", status: :offline},
               %{name: "carol", status: :offline}
             ] = Roster.build(users, online([2]))
    end

    test "sorts by name within a status, ignoring case" do
      users = [user(1, "bob"), user(2, "Alice"), user(3, "carol")]

      assert ["carol", "Alice", "bob"] =
               users |> Roster.build(online([3])) |> Enum.map(& &1.name)
    end

    test "is driven by the user list, so an online id with no user is ignored" do
      users = [user(1, "alice")]

      assert [%{id: 1, status: :online}] = Roster.build(users, online([1, 404]))
    end

    test "projects away every field but id, name and status" do
      user = Map.put(user(1, "alice"), :inserted_at, ~U[2026-12-03 10:00:00.000000Z])

      assert [entry] = Roster.build([user], online([1]))
      assert Enum.sort(Map.keys(entry)) == [:id, :name, :status]
    end

    test "returns an empty list when there are no users" do
      assert [] = Roster.build([], online([1]))
    end
  end

  defp user(id, name), do: %{id: id, name: name}

  defp online(ids), do: MapSet.new(ids)
end
