defmodule ChatApp.SeedsTest do
  @moduledoc """
  Runs the real seed script.

  `priv/repo/seeds.exs` is never compiled, so a context signature change breaks
  it silently — which is exactly what happened twice. Evaluating it inside the
  sandbox is the cheapest thing that notices.

  `async: false` because the script posts, which starts room processes outside
  this test's ownership.
  """

  use ChatApp.DataCase, async: false

  import ExUnit.CaptureIO

  alias ChatApp.Accounts
  alias ChatApp.Chat

  @seeds Path.expand("../../priv/repo/seeds.exs", __DIR__)

  test "the seed script runs against an empty database" do
    output = capture_io(fn -> Code.eval_file(@seeds) end)

    assert output =~ "Seeded 6 people"
    assert output =~ "general:"
    assert output =~ "deploys:"
  end

  test "it seeds rooms that can be read back, each with its own messages" do
    capture_io(fn -> Code.eval_file(@seeds) end)

    assert {:ok, general} = Chat.get_room_by_name("general")
    assert {:ok, deploys} = Chat.get_room_by_name("deploys")

    general_bodies = Chat.list_recent_messages(general.id) |> Enum.map(& &1.body)
    deploys_bodies = Chat.list_recent_messages(deploys.id) |> Enum.map(& &1.body)

    refute general_bodies == []
    refute deploys_bodies == []
    assert general_bodies -- deploys_bodies == general_bodies
  end

  test "it attaches real authors, not ids" do
    capture_io(fn -> Code.eval_file(@seeds) end)

    {:ok, general} = Chat.get_room_by_name("general")
    [first | _] = Chat.list_recent_messages(general.id)

    refute match?(%Ecto.Association.NotLoaded{}, first.author)
    assert first.author.name in ~w(Alice Bremner Carol Dinesh Divij Erin)
  end

  test "running it twice adds nobody and says so" do
    capture_io(fn -> Code.eval_file(@seeds) end)

    users_before = length(Accounts.list_users())
    {:ok, general} = Chat.get_room_by_name("general")
    messages_before = length(Chat.list_recent_messages(general.id))

    output = capture_io(fn -> Code.eval_file(@seeds) end)

    assert output =~ "already had messages, left alone"
    assert length(Accounts.list_users()) == users_before
    assert length(Chat.list_recent_messages(general.id)) == messages_before
  end
end
