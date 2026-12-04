defmodule ChatApp.Chat.CacheTest do
  @moduledoc """
  The cache needs no database and no process: each test owns a table that dies
  with it, which is what makes these safely `async`.
  """

  use ExUnit.Case, async: true

  alias ChatApp.Chat.Cache
  alias ChatApp.Chat.Schema.Author
  alias ChatApp.Chat.Schema.Message

  setup do
    {:ok, table: :"cache_test_#{System.unique_integer([:positive])}"}
  end

  describe "recent/1" do
    test "misses when the table was never created", %{table: table} do
      assert Cache.recent(table) == :miss
    end

    test "misses when the table exists but was never written", %{table: table} do
      Cache.new(table)

      assert Cache.recent(table) == :miss
    end

    test "returns what was put, in the order it was put", %{table: table} do
      messages = [message(1, "first"), message(2, "second")]
      Cache.new(table)
      :ok = Cache.put(messages, table)

      assert {:ok, [first, second]} = Cache.recent(table)
      assert first.body == "first"
      assert second.body == "second"
    end

    test "a warm but empty room is not a miss", %{table: table} do
      Cache.new(table)
      :ok = Cache.put([], table)

      assert Cache.recent(table) == {:ok, []}
    end
  end

  describe "put/2" do
    test "replaces the window rather than adding to it", %{table: table} do
      Cache.new(table)
      :ok = Cache.put([message(1, "old")], table)
      :ok = Cache.put([message(2, "new")], table)

      assert {:ok, [only]} = Cache.recent(table)
      assert only.body == "new"
    end

    test "is a no-op against a table that does not exist", %{table: table} do
      assert Cache.put([message(1, "nowhere")], table) == :ok
    end
  end

  defp message(id, body) do
    %Message{
      id: id,
      body: body,
      user_id: 1,
      author: %Author{id: 1, name: "alice"},
      inserted_at: DateTime.utc_now()
    }
  end
end
