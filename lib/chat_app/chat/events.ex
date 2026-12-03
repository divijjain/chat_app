defmodule ChatApp.Chat.Events do
  @moduledoc """
  Owns the chat topic and the shape of everything published on it.

  No other module names the topic string, so changing it or a payload is a
  one-file change.

  Published:

      {:message_created, %Message{author: %Author{}}}
  """

  alias ChatApp.Chat.Schema.Message

  @topic "chat:lobby"

  @doc "Subscribes the calling process to the chat topic."
  @spec subscribe() :: :ok | {:error, term()}
  def subscribe, do: Phoenix.PubSub.subscribe(ChatApp.PubSub, @topic)

  @doc "Publishes a created message, author already loaded, to every node."
  @spec broadcast_message_created(Message.t()) :: :ok | {:error, term()}
  def broadcast_message_created(message) do
    Phoenix.PubSub.broadcast(ChatApp.PubSub, @topic, {:message_created, message})
  end
end
