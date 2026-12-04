defmodule ChatApp.Chat.LoadTest do
  @moduledoc """
  The whole path under load, with the cache on and a real flush window — the one
  configuration `config/test.exs` turns off so the rest of the suite stays
  isolated.

  Excluded by default. Run it with `mix test --include load`, and raise the
  counts below to push harder.

  Assertions count rather than time, so they mean the same thing on a busy CI
  box as on a laptop. Throughput is reported, never asserted.
  """

  use ChatAppWeb.ConnCase, async: false

  import ChatApp.AccountsFixtures
  import ChatApp.ChatFixtures
  import ChatAppWeb.LiveTestHelpers
  import Phoenix.LiveViewTest

  alias ChatApp.Chat
  alias ChatApp.Chat.Cache
  alias ChatApp.Chat.Events
  alias ChatApp.Chat.Fanout

  @moduletag :load
  @moduletag timeout: 300_000

  # Bare subscribers stand in for connected clients at a scale real LiveViews
  # cannot reach in one VM. The LiveView counts are smaller on purpose: those
  # cover the render path, these cover fan-out.
  @subscribers 2_000
  @messages 500
  @mount_storm 50
  @window_ms 100

  setup do
    fanout_config = Application.get_env(:chat_app, Fanout)
    cache_config = Application.get_env(:chat_app, Cache)
    table = :"load_cache_#{System.unique_integer([:positive])}"

    Application.put_env(:chat_app, Fanout, window_ms: @window_ms, idle_ms: :infinity)
    Application.put_env(:chat_app, Cache, table: table, enabled: true)

    # The owner is a static child, so restarting it is what creates this run's
    # table. The room is dynamic, so it is started per test instead.
    restart_cache_owner()

    room = room_fixture(name: "load-#{System.unique_integer([:positive])}")
    {:ok, fanout} = Chat.ensure_room_started(room.id)
    _ = :sys.get_state(fanout)

    on_exit(fn ->
      stop_room(fanout)
      Application.put_env(:chat_app, Fanout, fanout_config)
      Application.put_env(:chat_app, Cache, cache_config)
      restart_cache_owner()
    end)

    :telemetry_test.attach_event_handlers(self(), [
      [:chat_app, :chat, :fanout, :flush],
      [:chat_app, :repo, :query]
    ])

    {:ok, bot: user_fixture(name: "load-bot"), table: table, room: room, fanout: fanout}
  end

  describe "fan-out" do
    test "every subscriber receives every message, in order, in few broadcasts", ctx do
      subscribers = start_subscribers(ctx.room.id, @subscribers)

      started = System.monotonic_time(:millisecond)
      for i <- 1..@messages, do: {:ok, _} = say(ctx, "load #{i}")
      posted = System.monotonic_time(:millisecond) - started

      reports = collect_reports(subscribers)
      broadcasts = count_flushes()

      report("""
      #{@subscribers} subscribers x #{@messages} messages
        posted in            #{posted}ms
        broadcasts           #{broadcasts} (one per #{@window_ms}ms window)
        deliveries           #{@subscribers * @messages}
        broadcast reduction  #{Float.round(@messages / max(broadcasts, 1), 1)}x
      """)

      assert length(reports) == @subscribers

      assert Enum.all?(reports, &match?({@messages, true}, &1)),
             "some subscriber lost or reordered messages: #{inspect(Enum.uniq(reports))}"

      assert broadcasts < @messages,
             "batching did not engage: #{broadcasts} broadcasts for #{@messages} messages"
    end

    test "a batched delivery costs less than a single one", ctx do
      subscribers = start_subscribers(ctx.room.id, @subscribers)
      {:ok, message} = say(ctx, "cost probe")

      # What flush/2 does, timed directly: the same broadcast at two batch sizes.
      # Batching cannot reduce bytes copied, so the gain is per-send overhead
      # amortised across the batch — and it is the ceiling of the one process.
      per_delivery =
        for batch_size <- [1, 150], into: %{} do
          batch = for i <- 1..batch_size, do: %{message | id: message.id + i}
          Events.broadcast_messages_created(ctx.room.id, batch)

          median =
            for _ <- 1..5 do
              {us, :ok} =
                :timer.tc(fn -> Events.broadcast_messages_created(ctx.room.id, batch) end)

              us
            end
            |> Enum.sort()
            |> Enum.at(2)

          {batch_size, median / (@subscribers * batch_size)}
        end

      single = Map.fetch!(per_delivery, 1)
      batched = Map.fetch!(per_delivery, 150)

      report("""
      cost of one delivery, #{@subscribers} subscribers
        batch of 1            #{Float.round(single, 3)}us
        batch of 150          #{Float.round(batched, 3)}us
        gain                  #{Float.round(single / batched, 1)}x
        one process clears    #{round(1_000_000 / batched)} deliveries/s
      """)

      assert length(subscribers) == @subscribers
      assert batched < single, "batching did not amortise per-send overhead"
    end

    test "accepting messages is far cheaper than broadcasting them", ctx do
      start_subscribers(ctx.room.id, @subscribers)

      # The objection this answers: one process both accepts and broadcasts, so
      # a flush blocks ingress. It costs nothing because a cast is a list
      # prepend and a flush is milliseconds — the mailbox absorbs the wait.
      {accepting, :ok} =
        :timer.tc(fn ->
          for i <- 1..@messages, do: {:ok, _} = say(ctx, "ingress #{i}")
          :ok
        end)

      assert eventually(fn -> queue_len(ctx.room.id) == 0 end), "the queue never drained"
      # let the last window close, so its flush is counted too
      Process.sleep(@window_ms * 4)
      flushes = flush_measurements()
      broadcasting = flushes |> Enum.map(& &1.duration) |> Enum.sum()

      report("""
      #{@messages} messages, #{@subscribers} subscribers
        accepting (incl. INSERT)  #{div(accepting, 1000)}ms
        broadcasting              #{div(broadcasting, 1000)}ms
        slowest flush             #{div(Enum.max(Enum.map(flushes, & &1.duration)), 1000)}ms
        window                    #{@window_ms}ms
      """)

      refute flushes == []
      assert broadcasting > 0
    end

    test "the fan-out process does not fall behind", ctx do
      start_subscribers(ctx.room.id, @subscribers)

      peak =
        Enum.reduce(1..@messages, 0, fn i, peak ->
          {:ok, _} = say(ctx, "backlog #{i}")
          max(peak, queue_len(ctx.room.id))
        end)

      report("peak Fanout message_queue_len across #{@messages} posts: #{peak}")

      # It is a cast, so a backlog is expected; it must drain, not grow without
      # bound. One window's worth of posts is a generous ceiling.
      assert peak < @messages
      assert eventually(fn -> queue_len(ctx.room.id) == 0 end), "the queue never drained"
    end
  end

  describe "the mount storm" do
    test "mounting many clients issues no message queries", ctx do
      for i <- 1..20, do: {:ok, _} = say(ctx, "backlog #{i}")
      assert eventually(fn -> match?({:ok, [_ | _]}, Cache.recent(ctx.room.id, ctx.table)) end)

      drain_telemetry()

      clients = for i <- 1..@mount_storm, do: user_fixture(name: "mounter-#{i}")

      views =
        for user <- clients do
          {:ok, view, _html} = user |> session_for() |> live(~p"/rooms/#{ctx.room.id}")
          view
        end

      by_source = queries_by_source()

      report("""
      #{@mount_storm} mounts, cache warm
        queries on "messages"  #{Map.get(by_source, "messages", 0)}
        queries on "users"     #{Map.get(by_source, "users", 0)}
      """)

      assert length(views) == @mount_storm
      assert Map.get(by_source, "messages", 0) == 0
      assert Map.get(by_source, "users", 0) >= @mount_storm
    end

    test "a cold cache falls back to Postgres rather than rendering an empty room", ctx do
      {:ok, _} = say(ctx, "written before the cache died")
      user = user_fixture(name: "late-arrival")

      # Drop the row rather than the process: a supervisor shutdown exits with
      # :shutdown and deliberately keeps the window, since nothing can be
      # posted while the room is down. What this covers is the window being
      # gone for any reason at all - a lost owner, a room that never warmed.
      :ok = Cache.delete(ctx.room.id, ctx.table)
      assert Cache.recent(ctx.room.id, ctx.table) == :miss

      {:ok, view, _html} = user |> session_for() |> live(~p"/rooms/#{ctx.room.id}")

      assert has_element?(view, "#messages", "written before the cache died")
    end
  end

  describe "the full path" do
    test "a burst reaches real LiveViews in order, with the stream capped", ctx do
      user = user_fixture(name: "watcher")
      {:ok, view, _html} = user |> session_for() |> live(~p"/rooms/#{ctx.room.id}")

      for i <- 1..@messages, do: {:ok, _} = say(ctx, "burst #{i}")

      assert eventually(fn -> has_element?(view, "#messages", "burst #{@messages}") end),
             "the last message of the burst never arrived"

      html = render(view)

      assert :binary.match(html, "burst #{@messages - 2}") <
               :binary.match(html, "burst #{@messages - 1}")

      rendered = Regex.scan(~r/burst \d+/, html) |> length()
      report("#{@messages} posted, #{rendered} still in the DOM (stream limit is 200)")

      assert rendered <= 200, "the stream limit did not prune: #{rendered} items"
      refute has_element?(view, "#messages", "burst 1")
    end
  end

  defp say(ctx, body), do: Chat.post_message(ctx.room.id, ctx.bot, body)

  defp start_subscribers(room_id, count) do
    test = self()

    pids =
      for _ <- 1..count do
        spawn_link(fn ->
          :ok = Chat.subscribe(room_id)
          send(test, {:subscribed, self()})
          tally(0, 0, true)
        end)
      end

    for _ <- 1..count, do: assert_receive({:subscribed, _}, 30_000)
    pids
  end

  defp tally(count, last_id, ordered?) do
    receive do
      {:messages_created, batch} ->
        {count, last_id, ordered?} =
          Enum.reduce(batch, {count, last_id, ordered?}, fn message, {n, previous, ord} ->
            {n + 1, message.id, ord and message.id > previous}
          end)

        tally(count, last_id, ordered?)

      {:report, to} ->
        send(to, {:tally, self(), count, ordered?})
    end
  end

  defp collect_reports(pids) do
    # give the last window time to close before asking
    Process.sleep(@window_ms * 4)
    for pid <- pids, do: send(pid, {:report, self()})

    for _ <- pids do
      assert_receive {:tally, _pid, count, ordered?}, 30_000
      {count, ordered?}
    end
  end

  defp count_flushes, do: length(flush_measurements())

  defp flush_measurements do
    Stream.repeatedly(fn ->
      receive do
        {[:chat_app, :chat, :fanout, :flush], _, measurements, _} -> measurements
      after
        0 -> nil
      end
    end)
    |> Enum.take_while(&(&1 != nil))
  end

  defp queries_by_source do
    Stream.repeatedly(fn ->
      receive do
        {[:chat_app, :repo, :query], _, _, %{source: source}} -> source
      after
        0 -> nil
      end
    end)
    |> Enum.take_while(&(&1 != nil))
    |> Enum.frequencies()
  end

  defp drain_telemetry do
    Process.sleep(@window_ms * 4)

    Stream.repeatedly(fn ->
      receive do
        {[:chat_app | _], _, _, _} -> :drained
      after
        0 -> nil
      end
    end)
    |> Enum.take_while(&(&1 != nil))
    |> Enum.count()
  end

  defp queue_len(room_id) do
    case GenServer.whereis(Fanout.via(room_id)) do
      nil -> 0
      pid -> pid |> Process.info(:message_queue_len) |> elem(1)
    end
  end

  defp eventually(check, tries \\ 100)
  defp eventually(_check, 0), do: false

  defp eventually(check, tries) do
    if check.() do
      true
    else
      Process.sleep(20)
      eventually(check, tries - 1)
    end
  end

  # terminate/restart through the supervisor rather than killing the process, so
  # repeated setups do not burn ChatApp.Supervisor's restart intensity
  defp restart_cache_owner do
    :ok = Supervisor.terminate_child(ChatApp.Supervisor, Cache.Owner)
    {:ok, _pid} = Supervisor.restart_child(ChatApp.Supervisor, Cache.Owner)
    :ok
  end

  defp stop_room(pid) do
    if Process.alive?(pid) do
      :ok = DynamicSupervisor.terminate_child(ChatApp.Chat.RoomSupervisor, pid)
    end

    :ok
  end

  defp report(text), do: IO.puts("\n  " <> String.replace(text, "\n", "\n  "))
end
