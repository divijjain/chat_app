defmodule ChatApp.Chat.Events do
  @moduledoc """
  Owns the chat topics and the shape of everything published on them.

  One topic per room. No other module builds the topic string, so changing it or
  a payload is a one-file change — the §2 rule, now parameterised.

  Published:

      {:messages_created, [%Message{author: %Author{}}]}

  Always a list — a batch of one when the room is quiet. That room's
  `ChatApp.Chat.Fanout` decides the size and when a batch goes out; this module
  only knows how.

  `broadcast`, not the `local_broadcast` `Presence` uses: a message lives on one
  node, so node-local delivery would drop it for every other node.
  """

  alias ChatApp.Chat.Schema.Message

  @doc "The PubSub topic for one room."
  @spec topic(pos_integer()) :: String.t()
  def topic(room_id), do: "chat:room:#{room_id}"

  @doc "Subscribes the calling process to one room. Authorize before calling."
  @spec subscribe(pos_integer()) :: :ok | {:error, term()}
  def subscribe(room_id), do: Phoenix.PubSub.subscribe(ChatApp.PubSub, topic(room_id))

  @doc "Publishes a batch of created messages, authors attached, to every node."
  @spec broadcast_messages_created(pos_integer(), [Message.t()]) :: :ok | {:error, term()}
  def broadcast_messages_created(room_id, messages) do
    Phoenix.PubSub.broadcast(ChatApp.PubSub, topic(room_id), {:messages_created, messages})
  end
end
