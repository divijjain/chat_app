defmodule ChatApp.Chat.CacheTest do
  @moduledoc """
  The cache needs no database and no process: each test owns a table that dies
  with it, which is what makes these safely `async`.
  """

  use ExUnit.Case, async: true

  alias ChatApp.Chat.Cache
  alias ChatApp.Chat.Schema.Author
  alias ChatApp.Chat.Schema.Message

  @room 1
  @other_room 2

  setup do
    {:ok, table: :"cache_test_#{System.unique_integer([:positive])}"}
  end

  describe "recent/2" do
    test "misses when the table was never created", %{table: table} do
      assert Cache.recent(@room, table) == :miss
    end

    test "misses when the table exists but the room was never written", %{table: table} do
      Cache.new(table)

      assert Cache.recent(@room, table) == :miss
    end

    test "returns what was put, in the order it was put", %{table: table} do
      messages = [message(1, "first"), message(2, "second")]
      Cache.new(table)
      :ok = Cache.put(@room, messages, table)

      assert {:ok, [first, second]} = Cache.recent(@room, table)
      assert first.body == "first"
      assert second.body == "second"
    end

    test "a warm but empty room is not a miss", %{table: table} do
      Cache.new(table)
      :ok = Cache.put(@room, [], table)

      assert Cache.recent(@room, table) == {:ok, []}
    end

    test "one room's window is not another's", %{table: table} do
      Cache.new(table)
      :ok = Cache.put(@room, [message(1, "mine")], table)
      :ok = Cache.put(@other_room, [message(2, "theirs")], table)

      assert {:ok, [mine]} = Cache.recent(@room, table)
      assert {:ok, [theirs]} = Cache.recent(@other_room, table)
      assert mine.body == "mine"
      assert theirs.body == "theirs"
    end

    test "a room nobody wrote misses even when its neighbours are warm", %{table: table} do
      Cache.new(table)
      :ok = Cache.put(@room, [message(1, "mine")], table)

      assert Cache.recent(@other_room, table) == :miss
    end
  end

  describe "put/3" do
    test "replaces the window rather than adding to it", %{table: table} do
      Cache.new(table)
      :ok = Cache.put(@room, [message(1, "old")], table)
      :ok = Cache.put(@room, [message(2, "new")], table)

      assert {:ok, [only]} = Cache.recent(@room, table)
      assert only.body == "new"
    end

    test "is a no-op against a table that does not exist", %{table: table} do
      assert Cache.put(@room, [message(1, "nowhere")], table) == :ok
    end
  end

  describe "delete/2" do
    test "forgets one room and leaves the rest", %{table: table} do
      Cache.new(table)
      :ok = Cache.put(@room, [message(1, "mine")], table)
      :ok = Cache.put(@other_room, [message(2, "theirs")], table)

      :ok = Cache.delete(@room, table)

      assert Cache.recent(@room, table) == :miss
      assert {:ok, [_]} = Cache.recent(@other_room, table)
    end

    test "is a no-op against a table that does not exist", %{table: table} do
      assert Cache.delete(@room, table) == :ok
    end
  end

  defp message(id, body) do
    %Message{
      id: id,
      body: body,
      user_id: 1,
      room_id: @room,
      author: %Author{id: 1, name: "alice"},
      inserted_at: DateTime.utc_now()
    }
  end
end
