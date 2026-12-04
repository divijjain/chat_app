defmodule ChatApp.Chat.FanoutTest do
  @moduledoc """
  The batching the rest of the suite deliberately bypasses: `config/test.exs` sets
  `window_ms: 0`, so every other test sees one broadcast per message.

  Each test starts its own instance for its own room, with an explicit window and
  an explicit name — a name rather than the registered via-tuple, so these never
  contend with the rooms the application supervises. `async: false` because the
  warm path needs the sandbox connection. Assertions match on unique bodies
  rather than counting broadcasts, so a message from elsewhere cannot confuse
  them.
  """

  use ChatApp.DataCase, async: false

  import ChatApp.AccountsFixtures
  import ChatApp.ChatFixtures

  alias ChatApp.Chat.Cache
  alias ChatApp.Chat.Events
  alias ChatApp.Chat.Fanout

  setup do
    room = room_fixture()
    :ok = Events.subscribe(room.id)
    {:ok, room: room, user: user_fixture(name: "alice")}
  end

  describe "batching" do
    test "the first message after an idle window goes out immediately", ctx do
      fanout = start_fanout(ctx.room, window_ms: 50)

      Fanout.cast(fanout, said(ctx, "leading edge"))

      assert_receive {:messages_created, [broadcast]}
      assert broadcast.body == "leading edge"
    end

    test "messages arriving inside the window go out as one batch, in order", ctx do
      fanout = start_fanout(ctx.room, window_ms: 50)

      Fanout.cast(fanout, said(ctx, "opens the window"))
      assert_receive {:messages_created, [_]}

      Fanout.cast(fanout, said(ctx, "buffered one"))
      Fanout.cast(fanout, said(ctx, "buffered two"))

      assert_receive {:messages_created, batch}
      assert Enum.map(batch, & &1.body) == ["buffered one", "buffered two"]
    end

    test "an arrival does not push the window back, so a busy room cannot starve", ctx do
      fanout = start_fanout(ctx.room, window_ms: 100)

      Fanout.cast(fanout, said(ctx, "opens the window"))
      assert_receive {:messages_created, [_]}

      Fanout.cast(fanout, said(ctx, "early"))
      Process.sleep(60)
      Fanout.cast(fanout, said(ctx, "late"))

      assert_receive {:messages_created, batch}, 70
      assert Enum.map(batch, & &1.body) == ["early", "late"]
    end

    test "latency returns to zero once the room goes idle", ctx do
      fanout = start_fanout(ctx.room, window_ms: 50)

      Fanout.cast(fanout, said(ctx, "first burst"))
      assert_receive {:messages_created, [_]}

      Process.sleep(80)
      Fanout.cast(fanout, said(ctx, "after idle"))

      assert_receive {:messages_created, [broadcast]}, 20
      assert broadcast.body == "after idle"
    end

    test "a zero window is one broadcast per message, in order", ctx do
      fanout = start_fanout(ctx.room, window_ms: 0)

      for body <- ~w(one two three), do: Fanout.cast(fanout, said(ctx, body))

      assert_receive {:messages_created, [%{body: "one"}]}
      assert_receive {:messages_created, [%{body: "two"}]}
      assert_receive {:messages_created, [%{body: "three"}]}
    end
  end

  describe "one room per process" do
    test "a flush reaches only its own room's subscribers", ctx do
      other = room_fixture()
      fanout = start_fanout(other, window_ms: 0)

      Fanout.cast(fanout, said(%{ctx | room: other}, "for the other room"))

      refute_receive {:messages_created, _}, 100
    end

    test "two rooms keep separate windows", ctx do
      table = unique_table()
      other = room_fixture()

      mine = start_fanout(ctx.room, window_ms: 0, table: table)
      theirs = start_fanout(other, window_ms: 0, table: table)

      Fanout.cast(mine, said(ctx, "mine"))
      Fanout.cast(theirs, said(%{ctx | room: other}, "theirs"))
      _ = :sys.get_state(mine)
      _ = :sys.get_state(theirs)

      assert {:ok, [%{body: "mine"}]} = Cache.recent(ctx.room.id, table)
      assert {:ok, [%{body: "theirs"}]} = Cache.recent(other.id, table)
    end
  end

  describe "the cache" do
    test "warms from Postgres on start", ctx do
      said(ctx, "already said")
      table = unique_table()

      fanout = start_fanout(ctx.room, window_ms: 0, table: table)
      _ = :sys.get_state(fanout)

      assert {:ok, [message]} = Cache.recent(ctx.room.id, table)
      assert message.body == "already said"
    end

    test "warms only its own room", ctx do
      other = room_fixture()
      said(ctx, "mine")
      said(%{ctx | room: other}, "theirs")
      table = unique_table()

      fanout = start_fanout(ctx.room, window_ms: 0, table: table)
      _ = :sys.get_state(fanout)

      assert {:ok, [%{body: "mine"}]} = Cache.recent(ctx.room.id, table)
      assert Cache.recent(other.id, table) == :miss
    end

    test "a flush writes the window", ctx do
      table = unique_table()
      fanout = start_fanout(ctx.room, window_ms: 0, table: table)

      Fanout.cast(fanout, said(ctx, "into the cache"))
      _ = :sys.get_state(fanout)

      assert {:ok, messages} = Cache.recent(ctx.room.id, table)
      assert Enum.map(messages, & &1.body) == ["into the cache"]
    end

    test "sorts by insertion and ignores a message it already holds", ctx do
      table = unique_table()
      fanout = start_fanout(ctx.room, window_ms: 0, table: table)

      older = said(ctx, "older")
      newer = said(ctx, "newer")

      Fanout.cast(fanout, newer)
      Fanout.cast(fanout, older)
      Fanout.cast(fanout, older)
      _ = :sys.get_state(fanout)

      assert {:ok, messages} = Cache.recent(ctx.room.id, table)
      assert Enum.map(messages, & &1.body) == ["older", "newer"]
    end

    test "orders by the clock, not by the microsecond field", ctx do
      table = unique_table()
      fanout = start_fanout(ctx.room, window_ms: 0, table: table)

      earlier = at(said(ctx, "earlier"), ~U[2026-01-01 10:00:01.900000Z])
      later = at(said(ctx, "later"), ~U[2026-01-01 10:00:02.100000Z])

      Fanout.cast(fanout, later)
      Fanout.cast(fanout, earlier)
      _ = :sys.get_state(fanout)

      assert {:ok, messages} = Cache.recent(ctx.room.id, table)
      assert Enum.map(messages, & &1.body) == ["earlier", "later"]
    end

    test "is left alone when no table is configured", ctx do
      fanout = start_fanout(ctx.room, window_ms: 0, table: nil)

      Fanout.cast(fanout, said(ctx, "no cache here"))

      assert_receive {:messages_created, [%{body: "no cache here"}]}
      assert Cache.recent(ctx.room.id, Cache.table()) == :miss
    end
  end

  describe "shutting down" do
    test "drains the buffer rather than dropping it", ctx do
      fanout = start_fanout(ctx.room, window_ms: 5_000)

      Fanout.cast(fanout, said(ctx, "opens the window"))
      assert_receive {:messages_created, [_]}

      Fanout.cast(fanout, said(ctx, "still buffered"))
      _ = :sys.get_state(fanout)

      stop_supervised!(fanout)

      assert_receive {:messages_created, [%{body: "still buffered"}]}
    end

    test "re-broadcasts recent messages on start, so a crash loses nothing", ctx do
      said(ctx, "committed but unannounced")

      start_fanout(ctx.room, window_ms: 0, table: unique_table())

      assert_receive {:messages_created, [%{body: "committed but unannounced"}]}
    end

    test "stops itself once the room falls idle, and drops its cache row", ctx do
      table = unique_table()
      fanout = start_fanout(ctx.room, window_ms: 0, table: table, idle_ms: 80)
      pid = GenServer.whereis(fanout)
      ref = Process.monitor(pid)

      Fanout.cast(fanout, said(ctx, "then silence"))
      _ = :sys.get_state(pid)
      assert {:ok, [_]} = Cache.recent(ctx.room.id, table)

      assert_receive {:DOWN, ^ref, :process, ^pid, :normal}, 2_000
      assert Cache.recent(ctx.room.id, table) == :miss
    end

    test "a message keeps the room alive", ctx do
      fanout = start_fanout(ctx.room, window_ms: 0, idle_ms: 120)
      ref = Process.monitor(GenServer.whereis(fanout))

      for _ <- 1..4 do
        Process.sleep(50)
        Fanout.cast(fanout, said(ctx, "still here #{System.unique_integer([:positive])}"))
      end

      refute_receive {:DOWN, ^ref, :process, _, _}, 0
    end
  end

  defp start_fanout(room, opts) do
    name = :"fanout_#{System.unique_integer([:positive])}"

    opts =
      opts
      |> Keyword.put_new(:table, nil)
      |> Keyword.put_new(:idle_ms, :infinity)
      |> Keyword.put(:room_id, room.id)
      |> Keyword.put(:name, name)

    start_supervised!(Supervisor.child_spec({Fanout, opts}, id: name))
    name
  end

  defp said(%{room: room, user: user}, body) do
    rendered_message_fixture(user, room_id: room.id, body: body)
  end

  # The Fanout no longer creates the table — Cache.Owner does, so that it
  # outlives the rooms writing to it. Start a private owner per test, under a
  # name of its own so it never contends with the application's.
  defp unique_table do
    unique = System.unique_integer([:positive])
    table = :"fanout_cache_#{unique}"
    name = :"fanout_cache_owner_#{unique}"

    start_supervised!(
      Supervisor.child_spec({Cache.Owner, table: table, enabled: true, name: name}, id: name)
    )

    table
  end

  defp at(message, %DateTime{} = inserted_at), do: %{message | inserted_at: inserted_at}
end
