defmodule ChatApp.Chat.Actions.ListRecentMessages do
  @moduledoc """
  Reads one room's recent messages from the ETS cache, falling back to Postgres.

  An action, not a delegate, because picking between two stores is coordination;
  and it lives here rather than in `Cache` so that no module names two stores.

  Private to `ChatApp.Chat` — reached through `Chat.list_recent_messages/2`.
  """

  alias ChatApp.Chat.Cache
  alias ChatApp.Chat.Repository
  alias ChatApp.Chat.Schema.Message

  @doc "Recent messages oldest-first, from the cache when this room has a warm one."
  @spec run(pos_integer(), keyword()) :: [Message.t()]
  def run(room_id, opts \\ []) do
    case Cache.recent(room_id) do
      {:ok, messages} -> newest(messages, Keyword.get(opts, :limit))
      :miss -> Repository.list_recent_messages(room_id, opts)
    end
  end

  @spec newest([Message.t()], pos_integer() | nil) :: [Message.t()]
  defp newest(messages, nil), do: messages
  defp newest(messages, limit), do: Enum.take(messages, -limit)
end
