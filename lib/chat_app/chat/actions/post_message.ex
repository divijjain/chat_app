defmodule ChatApp.Chat.Actions.PostMessage do
  @moduledoc """
  Persists a message, attaches its author, then hands it to the room's fan-out.

  The author is any map carrying `:id` and `:name`, so attaching it in memory
  replaces what a preload cost a second query for, and `Chat` still never names
  `Accounts.Schema.User`.

  Private to `ChatApp.Chat` — reached through `Chat.post_message/2`.
  """

  alias ChatApp.Chat.Fanout
  alias ChatApp.Chat.Repository
  alias ChatApp.Chat.Schema.Message

  @type author :: %{id: pos_integer(), name: String.t()}

  @doc "Posts a message to the room. Nothing is announced unless the insert succeeded."
  @spec run(author(), String.t()) ::
          {:ok, Message.t()} | {:error, Ecto.Changeset.t(Message.t())}
  def run(%{id: user_id, name: _name} = author, body) do
    with {:ok, message} <- Repository.create_message(user_id, body) do
      message = Message.put_author(message, author)
      Fanout.enqueue(message)
      {:ok, message}
    end
  end
end
