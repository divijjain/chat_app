# Seeds a couple of rooms with people and a short conversation.
#
#     mix run priv/repo/seeds.exs
#
# Re-runnable: names and room names resolve to existing rows, and a room's
# conversation is only inserted when that room is empty. Everything goes through
# the context APIs, so seeded rows are built exactly as a real join and a real
# send build them.

alias ChatApp.Accounts
alias ChatApp.Chat

people = ~w(Alice Bremner Carol Dinesh Divij Erin)

users =
  Map.new(people, fn name ->
    {:ok, user} = Accounts.find_or_create_user(name)
    {name, user}
  end)

rooms = [
  {"general",
   [
     {"Divij", "Room's up. If you can read this, PubSub is doing its job."},
     {"Alice", "Loud and clear. I opened two tabs to see whether presence double-counts me."},
     {"Bremner", "And does it?"},
     {"Alice", "No — one dot per person, not one per tab."},
     {"Carol", "What happens when you close just one of the two?"},
     {"Divij", "Nothing. The tracker only marks you offline when the last tab goes."},
     {"Dinesh", "Where do these messages actually live? Still in memory somewhere?"},
     {"Divij", "Postgres. Reload the page and the last fifty are still here."},
     {"Erin", "The list on the right is only the six of us — where's everyone else?"},
     {"Carol", "A room shows who's in it. The lobby is the one that lists everybody."},
     {"Bremner", "Makes sense. A roster of people who left tells you nothing."},
     {"Dinesh", "Then say something — it lands for everyone in this room at once."}
   ]},
  {"deploys",
   [
     {"Divij", "Second room, so the index has something to show."},
     {"Erin", "Does a message in here reach the other one?"},
     {"Divij", "No. One topic per room, so a broadcast only touches this room."},
     {"Erin", "And a room nobody is in costs nothing?"},
     {"Divij", "Right — its process starts when someone arrives and stops when it goes quiet."}
   ]}
]

seeded =
  Enum.map(rooms, fn {room_name, conversation} ->
    {:ok, room} =
      case Chat.get_room_by_name(room_name) do
        {:ok, room} -> {:ok, room}
        {:error, :not_found} -> Chat.create_room(%{name: room_name})
      end

    case Chat.list_recent_messages(room.id) do
      [] ->
        Enum.each(conversation, fn {name, body} ->
          {:ok, _message} = Chat.post_message(room.id, Map.fetch!(users, name), body)
        end)

        {room_name, length(conversation)}

      [_ | _] ->
        {room_name, :left_alone}
    end
  end)

IO.puts("Seeded #{map_size(users)} people.")

Enum.each(seeded, fn
  {room_name, :left_alone} -> IO.puts("  #{room_name}: already had messages, left alone.")
  {room_name, count} -> IO.puts("  #{room_name}: #{count} messages.")
end)
