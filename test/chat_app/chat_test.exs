defmodule ChatApp.ChatTest do
  use ChatApp.DataCase, async: true

  import ChatApp.AccountsFixtures
  import ChatApp.ChatFixtures

  alias ChatApp.Chat
  alias ChatApp.Chat.Repository

  describe "create_message/2" do
    test "inserts a message" do
      user = user_fixture()

      assert {:ok, message} = Repository.create_message(user.id, "hello")
      assert message.body == "hello"
      assert message.user_id == user.id
    end

    test "trims surrounding whitespace" do
      user = user_fixture()

      assert {:ok, message} = Repository.create_message(user.id, "  hello  ")
      assert message.body == "hello"
    end

    test "keeps microsecond precision on timestamps" do
      user = user_fixture()

      assert {:ok, message} = Repository.create_message(user.id, "hello")
      assert message.inserted_at.microsecond != {0, 0}
    end

    test "rejects a blank body" do
      user = user_fixture()

      assert {:error, changeset} = Repository.create_message(user.id, "")
      assert "can't be blank" in errors_on(changeset).body
    end

    test "rejects a whitespace-only body" do
      user = user_fixture()

      assert {:error, changeset} = Repository.create_message(user.id, "   \n  ")
      assert "can't be blank" in errors_on(changeset).body
    end

    test "accepts a body of exactly 2000 characters" do
      user = user_fixture()
      body = String.duplicate("a", 2000)

      assert {:ok, message} = Repository.create_message(user.id, body)
      assert message.body == body
    end

    test "rejects a body longer than 2000 characters" do
      user = user_fixture()

      assert {:error, changeset} =
               Repository.create_message(user.id, String.duplicate("a", 2001))

      assert "should be at most 2000 character(s)" in errors_on(changeset).body
    end

    test "rejects an unknown author" do
      assert {:error, changeset} = Repository.create_message(-1, "hello")
      assert "does not exist" in errors_on(changeset).user_id
    end
  end

  describe "list_recent_messages/1" do
    test "returns an empty list when nothing has been said" do
      assert Chat.list_recent_messages() == []
    end

    test "returns messages oldest first" do
      user = user_fixture()
      message_fixture(user_id: user.id, body: "first")
      message_fixture(user_id: user.id, body: "second")
      message_fixture(user_id: user.id, body: "third")

      assert Enum.map(Chat.list_recent_messages(), & &1.body) == ["first", "second", "third"]
    end

    test "keeps the newest when the limit truncates, still oldest first" do
      user = user_fixture()
      message_fixture(user_id: user.id, body: "first")
      message_fixture(user_id: user.id, body: "second")
      message_fixture(user_id: user.id, body: "third")

      assert Enum.map(Chat.list_recent_messages(limit: 2), & &1.body) == ["second", "third"]
    end

    test "preloads the author so templates do not query per message" do
      user = user_fixture(name: "Divij")
      message_fixture(user_id: user.id, body: "hello")

      assert [message] = Chat.list_recent_messages()
      refute match?(%Ecto.Association.NotLoaded{}, message.author)
      assert message.author.name == "Divij"
      assert message.author.id == user.id
    end

    test "orders by id when timestamps tie" do
      user = user_fixture()
      at = ~U[2026-12-02 10:00:00.000000Z]

      for body <- ["first", "second", "third"] do
        {:ok, message} = Repository.create_message(user.id, body)

        Ecto.Changeset.change(message, inserted_at: at)
        |> ChatApp.Repo.update!()
      end

      assert Enum.map(Chat.list_recent_messages(), & &1.body) == ["first", "second", "third"]
    end
  end

  describe "post_message/2" do
    test "persists the message" do
      user = user_fixture()

      assert {:ok, message} = Chat.post_message(user, "hello")
      assert message.body == "hello"
      assert Enum.map(Chat.list_recent_messages(), & &1.id) == [message.id]
    end

    test "broadcasts to the poster as well as everyone else" do
      user = user_fixture(name: "Divij")
      :ok = Chat.subscribe()

      {:ok, message} = Chat.post_message(user, "broadcast to self")

      assert_receive {:messages_created, [broadcast]}
      assert broadcast.id == message.id
      assert broadcast.body == "broadcast to self"
    end

    test "broadcasts with the author already attached" do
      user = user_fixture(name: "Divij")
      :ok = Chat.subscribe()

      {:ok, _message} = Chat.post_message(user, "author attached")

      assert_receive {:messages_created, [broadcast]}
      refute match?(%Ecto.Association.NotLoaded{}, broadcast.author)
      assert broadcast.author.name == "Divij"
    end

    test "takes any map carrying the author fields, not a User row" do
      user = user_fixture(name: "Divij")
      :ok = Chat.subscribe()

      assert {:ok, _message} = Chat.post_message(%{id: user.id, name: user.name}, "a bare map")

      assert_receive {:messages_created, [broadcast]}
      assert broadcast.author.name == "Divij"
    end

    test "publishes a list even for a single message" do
      user = user_fixture()
      :ok = Chat.subscribe()

      {:ok, message} = Chat.post_message(user, "on its own")

      assert_receive {:messages_created, batch}
      assert [%{id: id}] = batch
      assert id == message.id
    end

    test "fans out to a second subscribed process" do
      user = user_fixture()
      test_pid = self()

      task =
        Task.async(fn ->
          :ok = Chat.subscribe()
          send(test_pid, :subscribed)

          receive do
            {:messages_created, [message]} -> message.body
          after
            2_000 -> :timed_out
          end
        end)

      assert_receive :subscribed

      {:ok, _message} = Chat.post_message(user, "fan out")

      assert Task.await(task) == "fan out"
    end

    test "does not broadcast or persist when the body is invalid" do
      user = user_fixture()
      :ok = Chat.subscribe()

      assert {:error, changeset} = Chat.post_message(user, "   ")
      assert "can't be blank" in errors_on(changeset).body

      refute_receive _, 100
      assert Chat.list_recent_messages() == []
    end

    test "does not broadcast when the author does not exist" do
      :ok = Chat.subscribe()

      assert {:error, changeset} = Chat.post_message(%{id: -1, name: "ghost"}, "hello")
      assert "does not exist" in errors_on(changeset).user_id

      refute_receive _, 100
    end
  end
end
