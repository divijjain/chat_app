defmodule ChatAppWeb.ChatLive do
  @moduledoc """
  One room: its recent messages, the composer, and who is in it.

  Reached only with a session, through `UserSession`'s `:require_joined` hook.
  The room id comes from the URL, so `Chat.get_room/1` is the authorization
  gate — an unknown or malformed id lands back on the index rather than
  subscribing to a topic nobody vouched for.

  `mount` subscribes *before* reading the backlog: that way a message can only
  arrive twice, never be missed, and a duplicate is free because streams are
  keyed by DOM id. Messages arrive in batches, so the scroll hook is told once
  per batch whether any of it was yours.

  Two presences are tracked, because they answer different questions: the global
  one so the lobby can show this person as online, and the room's own so the
  roster beside the messages is the people actually here. The room roster comes
  from the tracker's metas, so it costs no query.
  """

  use ChatAppWeb, :live_view

  alias ChatApp.Chat
  alias ChatApp.Presence
  alias ChatApp.Presence.Roster

  @stream_limit -200

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Chat.get_room(id) do
      {:ok, room} -> {:ok, mount_room(socket, room)}
      {:error, :not_found} -> {:ok, no_such_room(socket)}
    end
  end

  defp mount_room(socket, room) do
    if connected?(socket) do
      {:ok, _pid} = Chat.ensure_room_started(room.id)
      Chat.subscribe(room.id)
      Presence.subscribe_room(room.id)
      Presence.track_room(room.id, socket.assigns.current_user)
      Presence.track_user(socket.assigns.current_user)
    end

    socket
    |> assign(page_title: room.name, room: room)
    |> assign(form: to_form(Chat.change_message()))
    |> assign_members()
    |> stream(:messages, Chat.list_recent_messages(room.id), at: -1, limit: @stream_limit)
  end

  defp no_such_room(socket) do
    socket
    |> put_flash(:error, "That room does not exist.")
    |> push_navigate(to: ~p"/rooms")
  end

  @impl true
  def handle_event("send", %{"message" => %{"body" => body}}, socket) do
    case Chat.post_message(socket.assigns.room.id, socket.assigns.current_user, body) do
      {:ok, _message} ->
        {:noreply,
         socket
         |> assign(form: to_form(Chat.change_message()))
         |> push_event("composer:sent", %{})}

      {:error, changeset} ->
        {:noreply, assign(socket, form: to_form(Map.put(changeset, :action, :validate)))}
    end
  end

  @impl true
  def handle_info({:messages_created, messages}, socket) do
    own? = Enum.any?(messages, &(&1.user_id == socket.assigns.current_user.id))

    {:noreply,
     socket
     |> insert_messages(messages)
     |> push_event("scroll-to-latest", %{own: own?})}
  end

  def handle_info({:presence, _event}, socket) do
    {:noreply, assign_members(socket)}
  end

  # Re-reading the whole roster is cheaper than merging a diff into it: it is a
  # CRDT read, the list is one room's worth of people, and it cannot drift.
  defp assign_members(socket) do
    members = Presence.room_members(socket.assigns.room.id)
    assign(socket, roster: Roster.build(members, MapSet.new(members, & &1.id)))
  end

  defp insert_messages(socket, messages) do
    Enum.reduce(messages, socket, fn message, acc ->
      stream_insert(acc, :messages, message, at: -1, limit: @stream_limit)
    end)
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <div class="flex flex-col gap-4">
        <.page_header title={@room.name}>
          <:subtitle_block>
            Here as <span class="font-medium">{@current_user.name}</span>
          </:subtitle_block>
          <:actions>
            <.link
              navigate={~p"/rooms"}
              id="rooms-link"
              class="text-base-content/60 hover:text-base-content"
            >
              All rooms
            </.link>
            <.leave_link />
          </:actions>
        </.page_header>

        <div class="flex min-h-0 flex-1 gap-6">
          <section class="card min-h-0 min-w-0 flex-1 border border-base-300 bg-base-100">
            <.message_list
              id="messages"
              messages={@streams.messages}
              current_user_id={@current_user.id}
            />
            <.composer form={@form} />
          </section>

          <aside class="hidden w-44 shrink-0 sm:block">
            <.roster id="chat-roster" entries={@roster} class="space-y-2" />
          </aside>
        </div>
      </div>
    </Layouts.app>
    """
  end
end
