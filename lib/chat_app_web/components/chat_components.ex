defmodule ChatAppWeb.ChatComponents do
  @moduledoc """
  Presentation shared by the lobby and the chat room.

  Every component here takes plain maps — roster entries as `Presence.Roster`
  builds them — and knows nothing about schemas or contexts.
  """

  use Phoenix.Component

  attr :id, :string, required: true
  attr :entries, :list, required: true
  attr :class, :any, default: nil

  @doc "Renders roster entries, each with a liveness dot."
  def roster(assigns) do
    ~H"""
    <section id={@id} class={@class}>
      <h2 class="text-xs font-semibold uppercase tracking-wide text-zinc-500">
        People <span class="tabular-nums">({length(@entries)})</span>
      </h2>

      <p :if={@entries == []} class="py-3 text-sm text-zinc-500">
        Nobody has joined yet.
      </p>

      <ul class="divide-y divide-zinc-100 dark:divide-zinc-800">
        <li
          :for={entry <- @entries}
          :key={entry.id}
          id={"#{@id}-#{entry.id}"}
          class="flex items-center gap-2.5 py-2"
        >
          <.status_dot status={entry.status} />
          <span class="truncate text-sm text-zinc-800 dark:text-zinc-200">{entry.name}</span>
        </li>
      </ul>
    </section>
    """
  end

  attr :message, :map, required: true
  attr :own, :boolean, default: false

  @doc "Renders one message with its author and the time it was said."
  def message_bubble(assigns) do
    ~H"""
    <article class="group flex flex-col gap-0.5">
      <header class="flex items-baseline gap-2">
        <span class={[
          "text-sm font-medium",
          @own && "text-emerald-700 dark:text-emerald-400",
          !@own && "text-zinc-900 dark:text-zinc-100"
        ]}>
          {@message.author.name}<span :if={@own} class="font-normal text-zinc-400">&nbsp;(you)</span>
        </span>
        <time
          datetime={DateTime.to_iso8601(@message.inserted_at)}
          class="text-xs tabular-nums text-zinc-400 opacity-0 transition-opacity group-hover:opacity-100"
        >
          {Calendar.strftime(@message.inserted_at, "%H:%M")}
        </time>
      </header>

      <p class="whitespace-pre-wrap break-words text-sm text-zinc-700 dark:text-zinc-300">
        {@message.body}
      </p>
    </article>
    """
  end

  attr :status, :atom, required: true

  @doc "Renders a dot standing for one person's liveness."
  def status_dot(assigns) do
    ~H"""
    <span
      class={[
        "inline-block size-2 shrink-0 rounded-full transition-colors",
        @status == :online && "bg-emerald-500",
        @status == :offline && "bg-zinc-300 dark:bg-zinc-600"
      ]}
      title={status_label(@status)}
      aria-label={status_label(@status)}
    />
    """
  end

  defp status_label(:online), do: "online"
  defp status_label(:offline), do: "offline"
end
