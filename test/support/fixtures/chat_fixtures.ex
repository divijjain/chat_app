defmodule ChatApp.ChatFixtures do
  @moduledoc """
  Test data for the `ChatApp.Chat` context.
  """

  import ChatApp.AccountsFixtures

  alias ChatApp.Chat.Repository
  alias ChatApp.Chat.Schema.Message

  @doc "Inserts a room with a name no other test will pick."
  def room_fixture(attrs \\ %{}) do
    attrs = Map.new(attrs)
    name = Map.get(attrs, :name, "room-#{System.unique_integer([:positive])}")

    {:ok, room} = Repository.create_room(%{name: name})
    room
  end

  @doc """
  Inserts a message through the repository.

  Creates an author and a room unless either is given. A fresh room per message
  is deliberate: it keeps tests that broadcast from reaching each other, since
  the topic is now per room.
  """
  def message_fixture(attrs \\ %{}) do
    attrs = Map.new(attrs)
    user_id = Map.get_lazy(attrs, :user_id, fn -> user_fixture().id end)
    room_id = Map.get_lazy(attrs, :room_id, fn -> room_fixture().id end)
    body = Map.get(attrs, :body, "message-#{System.unique_integer([:positive])}")

    {:ok, message} = Repository.create_message(room_id, user_id, body)
    message
  end

  @doc "A message with its author attached, as the cache and a broadcast carry it."
  def rendered_message_fixture(user, attrs \\ %{}) do
    attrs
    |> Map.new()
    |> Map.put(:user_id, user.id)
    |> message_fixture()
    |> Message.put_author(user)
  end
end
