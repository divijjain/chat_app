defmodule ChatApp.Chat.Actions.ListRecentMessages do
  @moduledoc """
  Reads recent messages from the ETS cache, falling back to Postgres on a miss.

  An action, not a delegate, because picking between two stores is coordination;
  and it lives here rather than in `Cache` so that no module names two stores.

  Private to `ChatApp.Chat` — reached through `Chat.list_recent_messages/1`.
  """

  alias ChatApp.Chat.Cache
  alias ChatApp.Chat.Repository
  alias ChatApp.Chat.Schema.Message

  @doc "Recent messages oldest-first, from the cache when this node has a warm one."
  @spec run(keyword()) :: [Message.t()]
  def run(opts \\ []) do
    case Cache.recent() do
      {:ok, messages} -> newest(messages, Keyword.get(opts, :limit))
      :miss -> Repository.list_recent_messages(opts)
    end
  end

  @spec newest([Message.t()], pos_integer() | nil) :: [Message.t()]
  defp newest(messages, nil), do: messages
  defp newest(messages, limit), do: Enum.take(messages, -limit)
end
