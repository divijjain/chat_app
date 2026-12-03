defmodule ChatAppWeb.ChatComponents do
  @moduledoc """
  Presentation shared by the lobby and the chat room.

  Every component here takes plain maps — roster entries as `Presence.Roster`
  builds them — and knows nothing about schemas or contexts. Structure comes
  from daisyUI's `list`, `chat` and `status` components, coloured by the theme
  tokens; see `PRINCIPLES.md` §10.
  """

  use Phoenix.Component

  import ChatAppWeb.CoreComponents

  attr :id, :string, required: true
  attr :entries, :list, required: true
  attr :class, :any, default: nil

  @doc "Renders roster entries, each with a liveness dot."
  def roster(assigns) do
    ~H"""
    <section id={@id} class={@class}>
      <h2 class="text-xs font-semibold uppercase tracking-wide text-base-content/60">
        People <span class="tabular-nums">({length(@entries)})</span>
      </h2>

      <p :if={@entries == []} class="py-3 text-sm text-base-content/60">
        Nobody has joined yet.
      </p>

      <ul class="list">
        <li
          :for={entry <- @entries}
          :key={entry.id}
          id={"#{@id}-#{entry.id}"}
          class="list-row items-center gap-2.5 px-0"
        >
          <.status_dot status={entry.status} />
          <span class="list-col-grow truncate text-sm">{entry.name}</span>
        </li>
      </ul>
    </section>
    """
  end

  attr :message, :map, required: true
  attr :own, :boolean, default: false

  @doc "Renders one message as a chat bubble, aligned by who said it."
  def message_bubble(assigns) do
    ~H"""
    <article class={[
      "chat group",
      @own && "chat-end",
      !@own && "chat-start"
    ]}>
      <header class="chat-header text-base-content/70">
        {@message.author.name}<span :if={@own} class="font-normal">&nbsp;(you)</span>
        <time
          datetime={DateTime.to_iso8601(@message.inserted_at)}
          class="ml-1 text-xs tabular-nums opacity-0 transition-opacity group-hover:opacity-100"
        >
          {Calendar.strftime(@message.inserted_at, "%H:%M")}
        </time>
      </header>

      <%!-- phx-no-format: pre-wrap renders the source newlines around the
      interpolation as blank lines inside the bubble, so it must stay inline --%>
      <div
        class={["chat-bubble whitespace-pre-wrap break-words", @own && "chat-bubble-primary"]}
        phx-no-format
      >{@message.body}</div>
    </article>
    """
  end

  attr :status, :atom, required: true

  @doc "Renders a dot standing for one person's liveness."
  def status_dot(assigns) do
    ~H"""
    <span
      class={["status status-sm", @status == :online && "status-primary"]}
      title={status_label(@status)}
      aria-label={status_label(@status)}
    />
    """
  end

  attr :title, :string, required: true
  attr :subtitle, :string, default: nil
  slot :subtitle_block, doc: "markup subtitle, when a plain string will not do"
  slot :actions, doc: "links shown opposite the title"

  @doc "Renders a page title, its subtitle, and any page-level links."
  def page_header(assigns) do
    ~H"""
    <header class="flex items-start justify-between gap-4">
      <div class="space-y-1">
        <h1 class="text-2xl font-semibold tracking-tight text-base-content">{@title}</h1>
        <p :if={@subtitle || @subtitle_block != []} class="text-sm text-base-content/60">
          {@subtitle}{render_slot(@subtitle_block)}
        </p>
      </div>

      <nav :if={@actions != []} class="flex items-center gap-4 text-sm">
        {render_slot(@actions)}
      </nav>
    </header>
    """
  end

  @doc "Renders the link that ends the session."
  def leave_link(assigns) do
    ~H"""
    <.link
      href="/leave"
      method="delete"
      id="leave-link"
      class="text-base-content/60 underline decoration-dotted hover:text-base-content"
    >
      Leave
    </.link>
    """
  end

  attr :id, :string, required: true
  attr :messages, :any, required: true, doc: "the @streams.messages collection"
  attr :current_user_id, :integer, required: true

  @doc "Renders the scrolling message log, following the latest message as it arrives."
  def message_list(assigns) do
    ~H"""
    <div
      id={"#{@id}-scroll"}
      phx-hook=".AutoScroll"
      class="h-[60vh] overflow-y-auto overscroll-contain"
    >
      <div
        id={@id}
        phx-update="stream"
        role="log"
        aria-live="polite"
        aria-label="Messages"
        class="flex flex-col gap-4 p-4"
      >
        <div id={"#{@id}-empty"} class="hidden text-sm text-base-content/60 only:block">
          Nothing said yet. Go first.
        </div>
        <div :for={{dom_id, message} <- @messages} id={dom_id}>
          <.message_bubble message={message} own={message.user_id == @current_user_id} />
        </div>
      </div>
    </div>

    <script :type={Phoenix.LiveView.ColocatedHook} name=".AutoScroll">
      export default {
        mounted() {
          this.toBottom()
          this.handleEvent("scroll-to-latest", ({own}) => {
            // your own message always wins; somebody else's only if you were following
            if (own) { this.toBottom() } else { this.toBottomIfFollowing() }
          })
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

  attr :form, :any, required: true
  attr :id, :string, default: "message-form"

  @doc "Renders the message composer, cleared by the server once a message lands."
  def composer(assigns) do
    ~H"""
    <.form
      for={@form}
      id={@id}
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

    <script :type={Phoenix.LiveView.ColocatedHook} name=".ClearOnSent">
      export default {
        mounted() {
          // LiveView will not overwrite a focused input, so the reset has to be explicit
          this.handleEvent("composer:sent", () => this.el.reset())
        }
      }
    </script>
    """
  end

  defp status_label(:online), do: "online"
  defp status_label(:offline), do: "offline"
end
