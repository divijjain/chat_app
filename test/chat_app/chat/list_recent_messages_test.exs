defmodule ChatApp.Chat.Actions.ListRecentMessagesTest do
  @moduledoc """
  Which store a read comes from, and the trimming only the cached path does:
  Postgres trims in the query, the cache trims the window in memory.

  `async: false` because warming the cache means changing application env, which
  `config/test.exs` leaves off for the rest of the suite.
  """

  use ChatApp.DataCase, async: false

  import ChatApp.AccountsFixtures
  import ChatApp.ChatFixtures

  alias ChatApp.Chat
  alias ChatApp.Chat.Cache

  setup do
    table = :"list_recent_cache_#{System.unique_integer([:positive])}"
    previous = Application.get_env(:chat_app, Cache)
    Application.put_env(:chat_app, Cache, table: table, enabled: true)
    on_exit(fn -> Application.put_env(:chat_app, Cache, previous) end)

    {:ok, table: table, user: user_fixture(name: "alice")}
  end

  describe "a warm cache" do
    test "answers the read instead of Postgres", %{table: table, user: user} do
      rendered_message_fixture(user, body: "only in the database")
      warm(table, user, ["only in the cache"])

      assert Enum.map(Chat.list_recent_messages(), & &1.body) == ["only in the cache"]
    end

    test "keeps the newest when the limit truncates, still oldest first", %{
      table: table,
      user: user
    } do
      warm(table, user, ["cached one", "cached two", "cached three"])

      assert Enum.map(Chat.list_recent_messages(limit: 2), & &1.body) ==
               ["cached two", "cached three"]
    end

    test "returns the whole window when the limit exceeds it", %{table: table, user: user} do
      warm(table, user, ["cached one", "cached two"])

      assert Enum.map(Chat.list_recent_messages(limit: 50), & &1.body) ==
               ["cached one", "cached two"]
    end

    test "returns nothing for a room that is warm but empty", %{table: table, user: user} do
      rendered_message_fixture(user, body: "only in the database")
      warm(table, user, [])

      assert Chat.list_recent_messages(limit: 2) == []
    end
  end

  describe "a cold cache" do
    test "falls back to Postgres, which applies the limit", %{user: user} do
      for body <- ["first", "second", "third"] do
        rendered_message_fixture(user, body: body)
      end

      assert Enum.map(Chat.list_recent_messages(limit: 2), & &1.body) == ["second", "third"]
    end
  end

  defp warm(table, user, bodies) do
    Cache.new(table)
    messages = Enum.map(bodies, &rendered_message_fixture(user, body: &1))
    :ok = Cache.put(messages, table)
    messages
  end
end
