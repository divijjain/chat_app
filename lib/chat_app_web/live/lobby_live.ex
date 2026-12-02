defmodule ChatAppWeb.LobbyLive do
  @moduledoc """
  The landing page: everyone who exists, who is online, and the join form.

  Open to visitors who have not joined, so the roster is live here too — a
  person appearing in the room shows up without a refresh.
  """

  use ChatAppWeb, :live_view

  alias ChatApp.Accounts
  alias ChatApp.Presence
  alias ChatAppWeb.RosterAssigns

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Presence.subscribe()

    {:ok,
     socket
     |> assign(form: to_form(Accounts.change_user()), trigger_submit: false)
     |> RosterAssigns.assign_roster()}
  end

  @impl true
  def handle_event("validate", %{"user" => params}, socket) do
    {:noreply, assign(socket, form: validated_form(params))}
  end

  def handle_event("join", %{"user" => params}, socket) do
    changeset = Accounts.change_user(params)

    if changeset.valid? do
      {:noreply, assign(socket, trigger_submit: true)}
    else
      {:noreply, assign(socket, form: validated_form(params))}
    end
  end

  @impl true
  def handle_info({:presence, event}, socket) do
    {:noreply, RosterAssigns.apply_presence(socket, event)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <div class="space-y-8">
        <header class="space-y-1">
          <h1 class="text-2xl font-semibold tracking-tight text-zinc-900 dark:text-zinc-100">
            Lobby
          </h1>
          <p class="text-sm text-zinc-500">
            Pick a name to join the room. Reusing a name picks that person back up.
          </p>
        </header>

        <div
          :if={@current_user}
          id="joined-notice"
          class="flex items-center justify-between gap-4 rounded-lg border border-zinc-200 px-4 py-3 dark:border-zinc-700"
        >
          <p class="text-sm text-zinc-700 dark:text-zinc-300">
            Joined as <span class="font-medium">{@current_user.name}</span>
          </p>
          <div class="flex items-center gap-4">
            <.link
              navigate={~p"/chat"}
              id="enter-room-link"
              class="text-sm font-medium text-emerald-700 hover:underline dark:text-emerald-400"
            >
              Enter the room <span aria-hidden="true">&rarr;</span>
            </.link>
            <.link
              href={~p"/leave"}
              method="delete"
              id="leave-link"
              class="text-sm text-zinc-500 underline decoration-dotted hover:text-zinc-900 dark:hover:text-zinc-100"
            >
              Leave
            </.link>
          </div>
        </div>

        <.form
          :if={is_nil(@current_user)}
          for={@form}
          id="join-form"
          action={~p"/join"}
          method="post"
          phx-change="validate"
          phx-submit="join"
          phx-trigger-action={@trigger_submit}
          class="space-y-4"
        >
          <.input
            field={@form[:name]}
            type="text"
            label="Display name"
            autocomplete="off"
            phx-debounce="300"
          />
          <.button variant="primary" phx-disable-with="Joining…">Join the room</.button>
        </.form>

        <.roster id="lobby-roster" entries={@roster} class="space-y-2" />
      </div>
    </Layouts.app>
    """
  end

  defp validated_form(params) do
    params
    |> Accounts.change_user()
    |> Map.put(:action, :validate)
    |> to_form()
  end
end
