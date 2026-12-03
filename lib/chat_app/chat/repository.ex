defmodule ChatApp.Chat.Repository do
  @moduledoc """
  Every `Repo` call belonging to the `ChatApp.Chat` context.
  """

  import Ecto.Query

  alias ChatApp.Chat.Schema.Message
  alias ChatApp.Repo

  @default_limit 50

  @doc "Lists the most recent messages oldest-first, author preloaded."
  @spec list_recent_messages(keyword()) :: [Message.t()]
  def list_recent_messages(opts \\ []) do
    limit = Keyword.get(opts, :limit, @default_limit)

    from(m in Message,
      order_by: [desc: m.inserted_at, desc: m.id],
      limit: ^limit,
      preload: [:author]
    )
    |> Repo.all()
    |> Enum.reverse()
  end

  @doc "A message changeset for the composer, validated without touching the database."
  @spec change_message(map()) :: Ecto.Changeset.t(Message.t())
  def change_message(attrs \\ %{}), do: Message.changeset(%Message{}, attrs)

  @doc "Inserts a message. Internal — `Chat.post_message/2` is the public path."
  @spec create_message(pos_integer(), String.t()) ::
          {:ok, Message.t()} | {:error, Ecto.Changeset.t(Message.t())}
  def create_message(user_id, body) do
    %Message{user_id: user_id}
    |> Message.changeset(%{body: body})
    |> Repo.insert()
  end

  @doc "Preloads the author, so subscribers render without a query of their own."
  @spec with_author(Message.t()) :: Message.t()
  def with_author(%Message{} = message), do: Repo.preload(message, :author)
end
