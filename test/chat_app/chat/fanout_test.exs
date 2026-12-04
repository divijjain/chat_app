defmodule ChatApp.Chat.FanoutTest do
  @moduledoc """
  The batching the rest of the suite deliberately bypasses: `config/test.exs` sets
  `window_ms: 0`, so every other test sees one broadcast per message.

  Each test starts its own instance with an explicit window. `async: false`
  because these broadcast on the shared chat topic, and because the warm path
  needs the sandbox connection. Assertions match on unique bodies rather than
  counting broadcasts, so a message from elsewhere cannot confuse them.
  """

  use ChatApp.DataCase, async: false

  import ChatApp.AccountsFixtures
  import ChatApp.ChatFixtures

  alias ChatApp.Chat.Cache
  alias ChatApp.Chat.Events
  alias ChatApp.Chat.Fanout

  setup do
    :ok = Events.subscribe()
    {:ok, user: user_fixture(name: "alice")}
  end

  describe "batching" do
    test "the first message after an idle window goes out immediately", %{user: user} do
      fanout = start_fanout(window_ms: 50)
      message = rendered_message_fixture(user, body: "leading edge")

      Fanout.enqueue(fanout, message)

      assert_receive {:messages_created, [broadcast]}
      assert broadcast.body == "leading edge"
    end

    test "messages arriving inside the window go out as one batch, in order", %{user: user} do
      fanout = start_fanout(window_ms: 50)

      Fanout.enqueue(fanout, rendered_message_fixture(user, body: "opens the window"))
      assert_receive {:messages_created, [_]}

      Fanout.enqueue(fanout, rendered_message_fixture(user, body: "buffered one"))
      Fanout.enqueue(fanout, rendered_message_fixture(user, body: "buffered two"))

      assert_receive {:messages_created, batch}
      assert Enum.map(batch, & &1.body) == ["buffered one", "buffered two"]
    end

    test "an arrival does not push the window back, so a busy room cannot starve", %{user: user} do
      fanout = start_fanout(window_ms: 100)

      Fanout.enqueue(fanout, rendered_message_fixture(user, body: "opens the window"))
      assert_receive {:messages_created, [_]}

      Fanout.enqueue(fanout, rendered_message_fixture(user, body: "early"))
      Process.sleep(60)
      Fanout.enqueue(fanout, rendered_message_fixture(user, body: "late"))

      assert_receive {:messages_created, batch}, 70
      assert Enum.map(batch, & &1.body) == ["early", "late"]
    end

    test "latency returns to zero once the room goes idle", %{user: user} do
      fanout = start_fanout(window_ms: 50)

      Fanout.enqueue(fanout, rendered_message_fixture(user, body: "first burst"))
      assert_receive {:messages_created, [_]}

      Process.sleep(80)
      Fanout.enqueue(fanout, rendered_message_fixture(user, body: "after idle"))

      assert_receive {:messages_created, [broadcast]}, 20
      assert broadcast.body == "after idle"
    end

    test "a zero window is one broadcast per message, in order", %{user: user} do
      fanout = start_fanout(window_ms: 0)

      for body <- ~w(one two three) do
        Fanout.enqueue(fanout, rendered_message_fixture(user, body: body))
      end

      assert_receive {:messages_created, [%{body: "one"}]}
      assert_receive {:messages_created, [%{body: "two"}]}
      assert_receive {:messages_created, [%{body: "three"}]}
    end
  end

  describe "the cache" do
    test "warms from Postgres on start", %{user: user} do
      rendered_message_fixture(user, body: "already said")
      table = unique_table()

      fanout = start_fanout(window_ms: 0, table: table)
      _ = :sys.get_state(fanout)

      assert {:ok, [message]} = Cache.recent(table)
      assert message.body == "already said"
    end

    test "a flush writes the window", %{user: user} do
      table = unique_table()
      fanout = start_fanout(window_ms: 0, table: table)

      Fanout.enqueue(fanout, rendered_message_fixture(user, body: "into the cache"))
      _ = :sys.get_state(fanout)

      assert {:ok, messages} = Cache.recent(table)
      assert Enum.map(messages, & &1.body) == ["into the cache"]
    end

    test "sorts by insertion and ignores a message it already holds", %{user: user} do
      table = unique_table()
      fanout = start_fanout(window_ms: 0, table: table)

      older = rendered_message_fixture(user, body: "older")
      newer = rendered_message_fixture(user, body: "newer")

      Fanout.enqueue(fanout, newer)
      Fanout.enqueue(fanout, older)
      Fanout.enqueue(fanout, older)
      _ = :sys.get_state(fanout)

      assert {:ok, messages} = Cache.recent(table)
      assert Enum.map(messages, & &1.body) == ["older", "newer"]
    end

    test "orders by the clock, not by the microsecond field", %{user: user} do
      table = unique_table()
      fanout = start_fanout(window_ms: 0, table: table)

      earlier =
        at(rendered_message_fixture(user, body: "earlier"), ~U[2026-01-01 10:00:01.900000Z])

      later = at(rendered_message_fixture(user, body: "later"), ~U[2026-01-01 10:00:02.100000Z])

      Fanout.enqueue(fanout, later)
      Fanout.enqueue(fanout, earlier)
      _ = :sys.get_state(fanout)

      assert {:ok, messages} = Cache.recent(table)
      assert Enum.map(messages, & &1.body) == ["earlier", "later"]
    end

    test "is left alone when no table is configured", %{user: user} do
      fanout = start_fanout(window_ms: 0, table: nil)

      Fanout.enqueue(fanout, rendered_message_fixture(user, body: "no cache here"))

      assert_receive {:messages_created, [%{body: "no cache here"}]}
      assert Cache.recent(Cache.table()) == :miss
    end
  end

  describe "shutting down" do
    test "drains the buffer rather than dropping it", %{user: user} do
      fanout = start_fanout(window_ms: 5_000)

      Fanout.enqueue(fanout, rendered_message_fixture(user, body: "opens the window"))
      assert_receive {:messages_created, [_]}

      Fanout.enqueue(fanout, rendered_message_fixture(user, body: "still buffered"))
      _ = :sys.get_state(fanout)

      stop_supervised!(fanout)

      assert_receive {:messages_created, [%{body: "still buffered"}]}
    end

    test "re-broadcasts recent messages on start, so a crash loses nothing", %{user: user} do
      rendered_message_fixture(user, body: "committed but unannounced")

      start_fanout(window_ms: 0, table: unique_table())

      assert_receive {:messages_created, [%{body: "committed but unannounced"}]}
    end
  end

  defp start_fanout(opts) do
    name = :"fanout_#{System.unique_integer([:positive])}"

    opts =
      opts
      |> Keyword.put_new(:table, nil)
      |> Keyword.put(:name, name)

    start_supervised!(Supervisor.child_spec({Fanout, opts}, id: name))
    name
  end

  defp unique_table, do: :"fanout_cache_#{System.unique_integer([:positive])}"

  defp at(message, %DateTime{} = inserted_at), do: %{message | inserted_at: inserted_at}
end
