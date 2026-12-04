defmodule ChatAppWeb.TelemetryTest do
  @moduledoc """
  The dashboard's metric list is hand-maintained, so these pin the chat metrics
  to the event `Fanout` actually emits: a renamed measurement is a silent gap.
  """

  use ChatApp.DataCase, async: false

  import ChatApp.AccountsFixtures
  import ChatApp.ChatFixtures

  alias ChatApp.Chat.Fanout
  alias ChatAppWeb.Telemetry

  @flush [:chat_app, :chat, :fanout, :flush]

  test "metrics/0 builds every metric without raising" do
    metrics = Telemetry.metrics()

    assert [_ | _] = metrics
    assert Enum.all?(metrics, &is_struct(&1))
    assert Enum.all?(metrics, &(&1.event_name != []))
  end

  test "every chat metric names a measurement the fan-out emits" do
    user = user_fixture(name: "alice")
    name = :"telemetry_fanout_#{System.unique_integer([:positive])}"
    handler = {self(), name}

    :ok =
      :telemetry.attach(
        name,
        @flush,
        fn event, measurements, metadata, {pid, _} ->
          send(pid, {:flushed, event, measurements, metadata})
        end,
        handler
      )

    on_exit(fn -> :telemetry.detach(name) end)

    start_supervised!(
      Supervisor.child_spec({Fanout, window_ms: 0, table: nil, name: name}, id: name)
    )

    Fanout.enqueue(name, rendered_message_fixture(user, body: "measured"))

    assert_receive {:flushed, @flush, measurements, metadata}
    assert Map.has_key?(metadata, :window_ms)

    declared =
      Telemetry.metrics()
      |> Enum.filter(&(&1.event_name == @flush))
      |> Enum.map(&List.last(&1.name))

    assert [_ | _] = declared

    for measurement <- declared do
      assert Map.has_key?(measurements, measurement),
             "metrics/0 declares #{inspect(measurement)}, which the flush event does not carry"
    end
  end
end
