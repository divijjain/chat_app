# Seeds the shared room with a handful of people and a short conversation.
#
#     mix run priv/repo/seeds.exs
#
# Re-runnable: names resolve to existing users, and the conversation is only
# inserted when the room is empty. Everything goes through the context APIs,
# so seeded rows are built exactly as a real join and a real send build them.

alias ChatApp.Accounts
alias ChatApp.Chat

people = ~w(Alice Bremner Carol Dinesh Divij Erin)

users =
  Map.new(people, fn name ->
    {:ok, user} = Accounts.find_or_create_user(name)
    {name, user}
  end)

conversation = [
  {"Divij", "Room's up. If you can read this, PubSub is doing its job."},
  {"Alice", "Loud and clear. I opened two tabs to see whether presence double-counts me."},
  {"Bremner", "And does it?"},
  {"Alice", "No — one dot per person, not one per tab."},
  {"Carol", "What happens when you close just one of the two?"},
  {"Divij", "Nothing. The tracker only marks you offline when the last tab goes."},
  {"Dinesh", "Where do these messages actually live? Still in memory somewhere?"},
  {"Divij", "Postgres. Reload the page and the last fifty are still here."},
  {"Erin", "Just found the grey dots — that's people who joined but aren't here now?"},
  {"Carol", "That's it. Green is online, everyone who ever joined stays listed in grey."},
  {"Bremner", "Good. A chat that forgets who exists is a chat nobody trusts."},
  {"Dinesh", "Then say something — it lands for all of us at once."}
]

case Chat.list_recent_messages() do
  [] ->
    Enum.each(conversation, fn {name, body} ->
      {:ok, _message} = Chat.post_message(Map.fetch!(users, name).id, body)
    end)

    IO.puts("Seeded #{map_size(users)} people and #{length(conversation)} messages.")

  [_ | _] ->
    IO.puts("Seeded #{map_size(users)} people. The room already has messages — left them alone.")
end
