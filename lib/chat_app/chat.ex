defmodule ChatApp.Chat do
  @moduledoc """
  What was said.

  One shared room, persisted to Postgres. `Schema.Message` and
  `Schema.Author` are private to this directory.
  """

  alias ChatApp.Chat.Actions.PostMessage
  alias ChatApp.Chat.Events
  alias ChatApp.Chat.Repository

  defdelegate list_recent_messages(opts \\ []), to: Repository
  defdelegate change_message(attrs \\ %{}), to: Repository
  defdelegate post_message(user_id, body), to: PostMessage, as: :run
  defdelegate subscribe(), to: Events
end
