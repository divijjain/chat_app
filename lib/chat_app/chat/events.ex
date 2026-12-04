defmodule ChatApp.Chat.Events do
  @moduledoc """
  Owns the chat topic and the shape of everything published on it.

  No other module names the topic string, so changing it or a payload is a
  one-file change.

  Published:

      {:messages_created, [%Message{author: %Author{}}]}

  Always a list — a batch of one when the room is quiet. `ChatApp.Chat.Fanout`
  decides the size and when a batch goes out; this module only knows how.

  `broadcast`, not the `local_broadcast` `Presence` uses: a message lives on one
  node, so node-local delivery would drop it for every other node.
  """

  alias ChatApp.Chat.Schema.Message

  @topic "chat:lobby"

  @doc "Subscribes the calling process to the chat topic."
  @spec subscribe() :: :ok | {:error, term()}
  def subscribe, do: Phoenix.PubSub.subscribe(ChatApp.PubSub, @topic)

  @doc "Publishes a batch of created messages, authors attached, to every node."
  @spec broadcast_messages_created([Message.t()]) :: :ok | {:error, term()}
  def broadcast_messages_created(messages) do
    Phoenix.PubSub.broadcast(ChatApp.PubSub, @topic, {:messages_created, messages})
  end
end
