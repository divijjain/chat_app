defmodule ChatAppWeb.ChatLive do
  @moduledoc """
  The room: recent messages, the composer, and who is here.

  Reached only with a session, through `UserSession`'s `:require_joined` hook,
  and the only page that tracks presence — being in the lobby is not being here.

  `mount` subscribes *before* reading the backlog: that way a message can only
  arrive twice, never be missed, and a duplicate is free because streams are
  keyed by DOM id. Messages arrive in batches, so the scroll hook is told once
  per batch whether any of it was yours.
  """

  use ChatAppWeb, :live_view

  alias ChatApp.Chat
  alias ChatApp.Presence
  alias ChatAppWeb.RosterAssigns

  @stream_limit -200

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Chat.subscribe()
      Presence.subscribe()
      Presence.track_user(socket.assigns.current_user)
    end

    {:ok,
     socket
     |> assign(page_title: "The room")
     |> assign(form: to_form(Chat.change_message()))
     |> RosterAssigns.assign_roster()
     |> stream(:messages, Chat.list_recent_messages(), at: -1, limit: @stream_limit)}
  end

  @impl true
  def handle_event("send", %{"message" => %{"body" => body}}, socket) do
    case Chat.post_message(socket.assigns.current_user, body) do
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

  def handle_info({:presence, event}, socket) do
    {:noreply, RosterAssigns.apply_presence(socket, event)}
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
        <.page_header title="The room">
          <:subtitle_block>
            Here as <span class="font-medium">{@current_user.name}</span>
          </:subtitle_block>
          <:actions>
            <.link
              navigate={~p"/"}
              id="lobby-link"
              class="text-base-content/60 hover:text-base-content"
            >
              Lobby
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
