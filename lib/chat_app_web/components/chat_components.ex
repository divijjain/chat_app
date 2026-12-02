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
