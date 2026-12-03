defmodule ChatApp.Chat.Actions.PostMessage do
  @moduledoc """
  Persists a message, loads its author, then announces it.

  Private to `ChatApp.Chat` — reached through `Chat.post_message/2`.
  """

  alias ChatApp.Chat.Events
  alias ChatApp.Chat.Repository
  alias ChatApp.Chat.Schema.Message

  @doc "Posts a message to the room. Nothing is broadcast unless the insert succeeded."
  @spec run(pos_integer(), String.t()) ::
          {:ok, Message.t()} | {:error, Ecto.Changeset.t(Message.t())}
  def run(user_id, body) do
    with {:ok, message} <- Repository.create_message(user_id, body) do
      message = Repository.with_author(message)
      Events.broadcast_message_created(message)
      {:ok, message}
    end
  end
end
