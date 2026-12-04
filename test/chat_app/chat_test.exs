defmodule ChatApp.ChatTest do
  use ChatApp.DataCase, async: true

  import ChatApp.AccountsFixtures
  import ChatApp.ChatFixtures

  alias ChatApp.Chat
  alias ChatApp.Chat.Repository

  setup do
    {:ok, room: room_fixture(), user: user_fixture(name: "Divij")}
  end

  describe "create_message/3" do
    test "inserts a message", %{room: room, user: user} do
      assert {:ok, message} = Repository.create_message(room.id, user.id, "hello")
      assert message.body == "hello"
      assert message.user_id == user.id
      assert message.room_id == room.id
    end

    test "trims surrounding whitespace", %{room: room, user: user} do
      assert {:ok, message} = Repository.create_message(room.id, user.id, "  hello  ")
      assert message.body == "hello"
    end

    test "keeps microsecond precision on timestamps", %{room: room, user: user} do
      assert {:ok, message} = Repository.create_message(room.id, user.id, "hello")
      assert message.inserted_at.microsecond != {0, 0}
    end

    test "rejects a blank body", %{room: room, user: user} do
      assert {:error, changeset} = Repository.create_message(room.id, user.id, "")
      assert "can't be blank" in errors_on(changeset).body
    end

    test "rejects a whitespace-only body", %{room: room, user: user} do
      assert {:error, changeset} = Repository.create_message(room.id, user.id, "   \n  ")
      assert "can't be blank" in errors_on(changeset).body
    end

    test "accepts a body of exactly 2000 characters", %{room: room, user: user} do
      body = String.duplicate("a", 2000)

      assert {:ok, message} = Repository.create_message(room.id, user.id, body)
      assert message.body == body
    end

    test "rejects a body longer than 2000 characters", %{room: room, user: user} do
      assert {:error, changeset} =
               Repository.create_message(room.id, user.id, String.duplicate("a", 2001))

      assert "should be at most 2000 character(s)" in errors_on(changeset).body
    end

    test "rejects an unknown author", %{room: room} do
      assert {:error, changeset} = Repository.create_message(room.id, -1, "hello")
      assert "does not exist" in errors_on(changeset).user_id
    end

    test "rejects an unknown room", %{user: user} do
      assert {:error, changeset} = Repository.create_message(-1, user.id, "hello")
      assert "does not exist" in errors_on(changeset).room_id
    end
  end

  describe "rooms" do
    test "lists rooms by name ignoring case" do
      room_fixture(name: "zebra")
      room_fixture(name: "Apple")

      names = Chat.list_rooms() |> Enum.map(& &1.name)
      assert Enum.find_index(names, &(&1 == "Apple")) < Enum.find_index(names, &(&1 == "zebra"))
    end

    test "creates a room" do
      assert {:ok, room} = Chat.create_room(%{name: "elixir"})
      assert room.name == "elixir"
    end

    test "rejects a duplicate name ignoring case" do
      room_fixture(name: "elixir")

      assert {:error, changeset} = Chat.create_room(%{name: "ELIXIR"})
      assert "has already been taken" in errors_on(changeset).name
    end

    test "rejects a blank name" do
      assert {:error, changeset} = Chat.create_room(%{name: "  "})
      assert "can't be blank" in errors_on(changeset).name
    end

    test "finds a room by id", %{room: room} do
      assert {:ok, found} = Chat.get_room(room.id)
      assert found.id == room.id
    end

    test "finds a room by a stringified id, as a URL supplies it", %{room: room} do
      assert {:ok, found} = Chat.get_room(to_string(room.id))
      assert found.id == room.id
    end

    test "an unknown id is not found, never an exception" do
      assert Chat.get_room(-1) == {:error, :not_found}
      assert Chat.get_room(2_147_483_647) == {:error, :not_found}
    end

    test "a malformed id is not found rather than a cast error" do
      assert Chat.get_room("nonsense") == {:error, :not_found}
      assert Chat.get_room("12abc") == {:error, :not_found}
      assert Chat.get_room("") == {:error, :not_found}
    end

    test "finds a room by name ignoring case", %{room: room} do
      assert {:ok, found} = Chat.get_room_by_name(String.upcase(room.name))
      assert found.id == room.id
    end
  end

  describe "list_recent_messages/2" do
    test "returns an empty list when nothing has been said", %{room: room} do
      assert Chat.list_recent_messages(room.id) == []
    end

    test "returns messages oldest first", %{room: room, user: user} do
      for body <- ["first", "second", "third"] do
        message_fixture(room_id: room.id, user_id: user.id, body: body)
      end

      assert Enum.map(Chat.list_recent_messages(room.id), & &1.body) ==
               ["first", "second", "third"]
    end

    test "keeps the newest when the limit truncates, still oldest first", %{
      room: room,
      user: user
    } do
      for body <- ["first", "second", "third"] do
        message_fixture(room_id: room.id, user_id: user.id, body: body)
      end

      assert Enum.map(Chat.list_recent_messages(room.id, limit: 2), & &1.body) ==
               ["second", "third"]
    end

    test "returns only the asked-for room's messages", %{room: room, user: user} do
      other = room_fixture()
      message_fixture(room_id: room.id, user_id: user.id, body: "mine")
      message_fixture(room_id: other.id, user_id: user.id, body: "theirs")

      assert Enum.map(Chat.list_recent_messages(room.id), & &1.body) == ["mine"]
      assert Enum.map(Chat.list_recent_messages(other.id), & &1.body) == ["theirs"]
    end

    test "preloads the author so templates do not query per message", %{room: room} do
      user = user_fixture(name: "Preloaded")
      message_fixture(room_id: room.id, user_id: user.id, body: "hello")

      assert [message] = Chat.list_recent_messages(room.id)
      refute match?(%Ecto.Association.NotLoaded{}, message.author)
      assert message.author.name == "Preloaded"
      assert message.author.id == user.id
    end

    test "orders by id when timestamps tie", %{room: room, user: user} do
      at = ~U[2026-12-02 10:00:00.000000Z]

      for body <- ["first", "second", "third"] do
        {:ok, message} = Repository.create_message(room.id, user.id, body)

        Ecto.Changeset.change(message, inserted_at: at)
        |> ChatApp.Repo.update!()
      end

      assert Enum.map(Chat.list_recent_messages(room.id), & &1.body) ==
               ["first", "second", "third"]
    end
  end

  describe "post_message/3" do
    test "persists the message", %{room: room, user: user} do
      assert {:ok, message} = Chat.post_message(room.id, user, "hello")
      assert message.body == "hello"
      assert message.room_id == room.id
      assert Enum.map(Chat.list_recent_messages(room.id), & &1.id) == [message.id]
    end

    test "broadcasts to the poster as well as everyone else", %{room: room, user: user} do
      :ok = Chat.subscribe(room.id)

      {:ok, message} = Chat.post_message(room.id, user, "broadcast to self")

      assert_receive {:messages_created, [broadcast]}
      assert broadcast.id == message.id
      assert broadcast.body == "broadcast to self"
    end

    test "broadcasts with the author already attached", %{room: room, user: user} do
      :ok = Chat.subscribe(room.id)

      {:ok, _message} = Chat.post_message(room.id, user, "author attached")

      assert_receive {:messages_created, [broadcast]}
      refute match?(%Ecto.Association.NotLoaded{}, broadcast.author)
      assert broadcast.author.name == "Divij"
    end

    test "takes any map carrying the author fields, not a User row", %{room: room, user: user} do
      :ok = Chat.subscribe(room.id)

      assert {:ok, _message} =
               Chat.post_message(room.id, %{id: user.id, name: user.name}, "a bare map")

      assert_receive {:messages_created, [broadcast]}
      assert broadcast.author.name == "Divij"
    end

    test "publishes a list even for a single message", %{room: room, user: user} do
      :ok = Chat.subscribe(room.id)

      {:ok, message} = Chat.post_message(room.id, user, "on its own")

      assert_receive {:messages_created, batch}
      assert [%{id: id}] = batch
      assert id == message.id
    end

    test "fans out to a second subscribed process", %{room: room, user: user} do
      test_pid = self()

      task =
        Task.async(fn ->
          :ok = Chat.subscribe(room.id)
          send(test_pid, :subscribed)

          receive do
            {:messages_created, [message]} -> message.body
          after
            2_000 -> :timed_out
          end
        end)

      assert_receive :subscribed

      {:ok, _message} = Chat.post_message(room.id, user, "fan out")

      assert Task.await(task) == "fan out"
    end

    test "does not reach a subscriber of a different room", %{room: room, user: user} do
      other = room_fixture()
      :ok = Chat.subscribe(other.id)

      {:ok, _message} = Chat.post_message(room.id, user, "not for you")

      refute_receive _, 100
    end

    test "does not broadcast or persist when the body is invalid", %{room: room, user: user} do
      :ok = Chat.subscribe(room.id)

      assert {:error, changeset} = Chat.post_message(room.id, user, "   ")
      assert "can't be blank" in errors_on(changeset).body

      refute_receive _, 100
      assert Chat.list_recent_messages(room.id) == []
    end

    test "does not broadcast when the author does not exist", %{room: room} do
      :ok = Chat.subscribe(room.id)

      assert {:error, changeset} = Chat.post_message(room.id, %{id: -1, name: "ghost"}, "hello")
      assert "does not exist" in errors_on(changeset).user_id

      refute_receive _, 100
    end
  end
end
