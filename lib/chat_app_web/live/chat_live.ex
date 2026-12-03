defmodule ChatAppWeb.ChatLive do
  @moduledoc """
  The room: recent messages, the composer, and who is here.

  Reached only with a session, through `UserSession`'s `:require_joined` hook,
  and the only page that tracks presence — being in the lobby is not being here.
  """

  use ChatAppWeb, :live_view

  alias ChatApp.Chat
  alias ChatApp.Presence
  alias ChatAppWeb.RosterAssigns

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
     |> stream(:messages, Chat.list_recent_messages())}
  end

  @impl true
  def handle_event("send", %{"message" => %{"body" => body}}, socket) do
    case Chat.post_message(socket.assigns.current_user.id, body) do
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
  def handle_info({:message_created, message}, socket) do
    {:noreply,
     socket
     |> stream_insert(:messages, message, at: -1)
     |> push_event("scroll-to-latest", %{own: message.user_id == socket.assigns.current_user.id})}
  end

  def handle_info({:presence, event}, socket) do
    {:noreply, RosterAssigns.apply_presence(socket, event)}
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
