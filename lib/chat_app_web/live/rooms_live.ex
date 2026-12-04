defmodule ChatAppWeb.RoomsLive do
  @moduledoc """
  The room index: every room, who is in each one, and the form to make another.

  Live counts come from each room's presence topic, so this page subscribes to
  all of them. That is affordable because rooms are few and a presence diff is
  small — and it is the first thing to revisit if rooms ever become many, since
  it is the one page whose cost grows with the number of rooms rather than with
  the number of people.
  """

  use ChatAppWeb, :live_view

  alias ChatApp.Chat
  alias ChatApp.Presence

  @impl true
  def mount(_params, _session, socket) do
    rooms = Chat.list_rooms()

    if connected?(socket) do
      Presence.track_user(socket.assigns.current_user)
      for room <- rooms, do: Presence.subscribe_room(room.id)
    end

    {:ok,
     socket
     |> assign(page_title: "Rooms", rooms: rooms)
     |> assign(form: to_form(Chat.change_room()))
     |> assign_counts()}
  end

  @impl true
  def handle_event("validate", %{"room" => params}, socket) do
    {:noreply, assign(socket, form: validated_form(params))}
  end

  def handle_event("create", %{"room" => params}, socket) do
    case Chat.create_room(params) do
      {:ok, room} ->
        {:noreply, push_navigate(socket, to: ~p"/rooms/#{room.id}")}

      {:error, changeset} ->
        {:noreply, assign(socket, form: to_form(Map.put(changeset, :action, :validate)))}
    end
  end

  @impl true
  def handle_info({:presence, _event}, socket) do
    {:noreply, assign_counts(socket)}
  end

  defp assign_counts(socket) do
    counts =
      Map.new(socket.assigns.rooms, fn room ->
        {room.id, length(Presence.room_members(room.id))}
      end)

    assign(socket, counts: counts)
  end

  defp validated_form(params) do
    params
    |> Chat.change_room()
    |> Map.put(:action, :validate)
    |> to_form()
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <div class="mx-auto flex w-full max-w-2xl flex-col gap-6">
        <.page_header title="Rooms">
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

        <section class="card border border-base-300 bg-base-100">
          <ul id="rooms" class="list">
            <li :if={@rooms == []} class="px-4 py-6 text-sm text-base-content/60">
              No rooms yet. Make the first one.
            </li>

            <li
              :for={room <- @rooms}
              :key={room.id}
              id={"room-#{room.id}"}
              class="list-row items-center"
            >
              <.link navigate={~p"/rooms/#{room.id}"} class="list-col-grow truncate font-medium">
                {room.name}
              </.link>
              <span class="text-xs tabular-nums text-base-content/60">
                {Map.get(@counts, room.id, 0)} here
              </span>
            </li>
          </ul>
        </section>

        <section class="card border border-base-300 bg-base-100 p-4">
          <.form
            for={@form}
            id="room-form"
            phx-change="validate"
            phx-submit="create"
            class="flex gap-2"
          >
            <div class="flex-1">
              <.input field={@form[:name]} type="text" placeholder="New room name" />
            </div>
            <button type="submit" id="create-room" class="btn btn-primary">Create</button>
          </.form>
        </section>
      </div>
    </Layouts.app>
    """
  end
end
