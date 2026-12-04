defmodule ChatApp.Chat.Actions.PostMessage do
  @moduledoc """
  Persists a message, attaches its author, then hands it to that room's fan-out.

  The room is started before the message is handed over, because `enqueue/2` is
  a cast and a cast to a room that is not running goes nowhere.

  The author is any map carrying `:id` and `:name`, so attaching it in memory
  replaces what a preload cost a second query for, and `Chat` still never names
  `Accounts.Schema.User`.

  Private to `ChatApp.Chat` — reached through `Chat.post_message/3`.
  """

  alias ChatApp.Chat.Fanout
  alias ChatApp.Chat.Repository
  alias ChatApp.Chat.Schema.Message

  @type author :: %{id: pos_integer(), name: String.t()}

  @doc "Posts a message to a room. Nothing is announced unless the insert succeeded."
  @spec run(pos_integer(), author(), String.t()) ::
          {:ok, Message.t()} | {:error, Ecto.Changeset.t(Message.t())}
  def run(room_id, %{id: user_id, name: _name} = author, body) do
    with {:ok, message} <- Repository.create_message(room_id, user_id, body) do
      message = Message.put_author(message, author)
      {:ok, _pid} = Fanout.ensure_started(room_id)
      Fanout.enqueue(room_id, message)
      {:ok, message}
    end
  end
end
