defmodule ChatApp.Chat do
  @moduledoc """
  What was said.

  One shared room, persisted to Postgres. `Schema.Message` and
  `Schema.Author` are private to this directory.
  """

  alias ChatApp.Chat.Repository

  defdelegate list_recent_messages(opts \\ []), to: Repository
end
