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
     |> push_event("scroll-to-latest", %{})}
  end

  def handle_info({:presence, event}, socket) do
    {:noreply, RosterAssigns.apply_presence(socket, event)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <div class="flex flex-col gap-4">
        <header class="flex items-center justify-between gap-4">
          <div>
            <h1 class="text-2xl font-semibold tracking-tight text-base-content">
              The room
            </h1>
            <p class="text-sm text-base-content/60">
              Here as <span class="font-medium">{@current_user.name}</span>
            </p>
          </div>

          <nav class="flex items-center gap-4 text-sm">
            <.link
              navigate={~p"/"}
              id="lobby-link"
              class="text-base-content/60 hover:text-base-content"
            >
              Lobby
            </.link>
            <.link
              href={~p"/leave"}
              method="delete"
              id="leave-link"
              class="text-base-content/60 underline decoration-dotted hover:text-base-content"
            >
              Leave
            </.link>
          </nav>
        </header>

        <div class="flex min-h-0 flex-1 gap-6">
          <section class="flex min-h-0 min-w-0 flex-1 flex-col rounded-box border border-base-300">
            <div
              id="message-scroll"
              phx-hook=".AutoScroll"
              class="h-[60vh] overflow-y-auto overscroll-contain"
            >
              <div
                id="messages"
                phx-update="stream"
                role="log"
                aria-live="polite"
                aria-label="Messages"
                class="flex flex-col gap-4 p-4"
              >
                <div id="messages-empty" class="hidden text-sm text-base-content/60 only:block">
                  Nothing said yet. Go first.
                </div>
                <div :for={{dom_id, message} <- @streams.messages} id={dom_id}>
                  <.message_bubble
                    message={message}
                    own={message.user_id == @current_user.id}
                  />
                </div>
              </div>
            </div>

            <.form
              for={@form}
              id="message-form"
              phx-hook=".ClearOnSent"
              phx-submit="send"
              class="flex items-start gap-2 border-t border-base-300 p-3"
            >
              <div class="min-w-0 flex-1">
                <.input
                  field={@form[:body]}
                  type="text"
                  placeholder="Say something…"
                  aria-label="Message"
                  autocomplete="off"
                />
              </div>
              <.button variant="primary" phx-disable-with="Sending…">Send</.button>
            </.form>
          </section>

          <aside class="hidden w-44 shrink-0 sm:block">
            <.roster id="chat-roster" entries={@roster} class="space-y-2" />
          </aside>
        </div>
      </div>
    </Layouts.app>

    <script :type={Phoenix.LiveView.ColocatedHook} name=".ClearOnSent">
      export default {
        mounted() {
          this.handleEvent("composer:sent", () => this.el.reset())
        }
      }
    </script>

    <script :type={Phoenix.LiveView.ColocatedHook} name=".AutoScroll">
      export default {
        mounted() {
          this.toBottom()
          this.handleEvent("scroll-to-latest", () => this.toBottomIfFollowing())
        },
        toBottom() {
          this.el.scrollTop = this.el.scrollHeight
        },
        toBottomIfFollowing() {
          const slack = this.el.scrollHeight - this.el.scrollTop - this.el.clientHeight
          if (slack < 120) { this.toBottom() }
        }
      }
    </script>
    """
  end
end
