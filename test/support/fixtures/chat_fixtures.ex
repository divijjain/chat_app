defmodule ChatApp.ChatFixtures do
  @moduledoc """
  Test data for the `ChatApp.Chat` context.
  """

  import ChatApp.AccountsFixtures

  alias ChatApp.Chat.Repository
  alias ChatApp.Chat.Schema.Message

  @doc "Inserts a message through the repository, creating an author unless one is given."
  def message_fixture(attrs \\ %{}) do
    attrs = Map.new(attrs)
    user_id = Map.get_lazy(attrs, :user_id, fn -> user_fixture().id end)
    body = Map.get(attrs, :body, "message-#{System.unique_integer([:positive])}")

    {:ok, message} = Repository.create_message(user_id, body)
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
