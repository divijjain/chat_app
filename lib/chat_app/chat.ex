defmodule ChatApp.Chat do
  @moduledoc """
  What was said.

  One shared room, persisted to Postgres. `Schema.Message` and
  `Schema.Author` are private to this directory.
  """

  alias ChatApp.Chat.Actions.PostMessage
  alias ChatApp.Chat.Events
  alias ChatApp.Chat.Repository
  alias ChatApp.Chat.Schema.Message

  @spec list_recent_messages(keyword()) :: [Message.t()]
  defdelegate list_recent_messages(opts \\ []), to: Repository

  @spec change_message(map()) :: Ecto.Changeset.t(Message.t())
  defdelegate change_message(attrs \\ %{}), to: Repository

  @spec post_message(pos_integer(), String.t()) ::
          {:ok, Message.t()} | {:error, Ecto.Changeset.t(Message.t())}
  defdelegate post_message(user_id, body), to: PostMessage, as: :run

  @spec subscribe() :: :ok | {:error, term()}
  defdelegate subscribe(), to: Events
end
