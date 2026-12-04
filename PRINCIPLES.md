# chat_app — Elixir design principles

These are the agreed design principles for this codebase.
Reference this before writing any new module.

Adapted from the `better_me` principles. Where this document differs, the
difference is deliberate and the reason is stated — this app has two tables
and one room, and the structure is scaled to match.

---

## 0. proportionality — read this first

### principle
Structure is a cost paid to buy clarity. In a two-context app, layers that exist
only to be symmetrical cost clarity instead of buying it. Keep every **boundary**;
drop **ceremony** that has nothing to coordinate.

### what we keep from the full design
- Contexts are the public API. Schemas are private to their context directory.
- No module aliases schemas from more than one domain.
- All `Repo.*` calls live in `repository.ex`.
- Every query is scoped to the data it is allowed to see.
- Pure logic lives in modules with no DB and no side effects.
- Tagged tuples everywhere. No exceptions for control flow.

### what we deliberately drop
- **No `actions/` module unless there is genuinely something to coordinate.**
  Two actions earn their place in this codebase: `Accounts.Actions.Join`
  (two sequenced repository calls plus a unique-constraint race) and
  `Chat.Actions.PostMessage` (insert → preload → broadcast). `create_message`,
  `list_users` and friends are a single `Repo` call each and delegate straight
  to the repository.
- **No pure-index context file dogma where there is nothing to index.** Context
  files are still delegation-only, but at six functions each that is a property
  of the code, not a rule being enforced.
- **No speculative schema.** No `room_id` column, no `last_seen` column, no
  soft-delete flags. Adding a `Rooms` context later is additive; carrying dead
  columns now is not.

### the rule
> Add a layer when a concrete problem in *this* codebase needs it.
> Not because the layer exists in another codebase.

A reviewer reading two tables wrapped in nine layers reads poor judgement.
State the reasoning in the README rather than leaving it to be inferred.

---

## 1. domain-driven boundaries

### principle
Each domain is a self-contained context. Nothing outside the context touches its
schemas directly. All access goes through the context module.

### the three contexts

| Context | Owns | Storage |
|---|---|---|
| `ChatApp.Accounts` | who exists | Postgres |
| `ChatApp.Chat` | what was said | Postgres + PubSub + ETS (derived) |
| `ChatApp.Presence` | who is here right now | `Phoenix.Tracker` CRDT — no DB |

### rules
- Contexts are the public API. Schemas are private implementation detail.
- No cross-context schema imports. If `Chat` needs a user it calls
  `Accounts.get_user/1`, never `%Accounts.Schema.User{}` directly.
- Cross-context communication via return values and PubSub messages, never
  shared Ecto queries.
- **`Presence` lives in `lib/chat_app/`, not `lib/chat_app_web/`.** Online/offline
  is a functional requirement, so it is domain state. Phoenix's generator puts
  presence in the web namespace because it is usually a transport concern; here
  it is not. Deviating from a convention with a stated reason is fine; deviating
  silently is not.

### structure
```
lib/chat_app/
  accounts.ex                  # context — public API, defdelegate only
  accounts/
    schema/user.ex             # private to context
    repository.ex              # all Repo.* calls
    actions/find_or_create_user.ex   # find-or-create + race handling

  chat.ex                      # context — public API
  chat/
    schema/message.ex
    schema/room.ex
    repository.ex
    cache.ex                   # all :ets.* calls — each room's last N messages
    cache/owner.ex             # owns the ETS table, outlives every room
    events.ex                  # owns the PubSub topics + payload shapes
    fanout.ex                  # one GenServer per active room: batches, cache row
    actions/post_message.ex    # insert -> attach author -> enqueue
    actions/list_recent_messages.ex  # cache, falling back to Postgres

  presence.ex                  # use Phoenix.Presence, init/1, handle_metas/4
  presence/roster.ex           # pure merge — no DB, no schema aliases
```

### good
```elixir
# caller knows nothing about the schema
{:ok, user} = ChatApp.Accounts.find_or_create_user("Divij")
{:ok, msg}  = ChatApp.Chat.post_message(user.id, "hello")
```

### bad
```elixir
# leaking schema knowledge outside the context
alias ChatApp.Chat.Schema.Message
%Message{} |> Message.changeset(attrs) |> Repo.insert()
```

### the one cross-domain question in this app

"Show every user with their online status" needs `Accounts` data and `Presence`
data. The trap is a module that aliases both.

**Bad — a module that reaches into two domains:**
```elixir
defmodule ChatApp.Dashboard do
  alias ChatApp.Accounts.Schema.User     # foreign schema
  alias ChatApp.Presence                 # and presence internals

  def users_with_status do
    User |> Repo.all() |> Enum.map(&add_status/1)   # Repo call outside a repository
  end
end
```

**Good — a pure function over plain data, called from the web layer:**
```elixir
# lib/chat_app/presence/roster.ex
defmodule ChatApp.Presence.Roster do
  @moduledoc "Pure. Merges a user list with a set of online ids."

  def build(users, %MapSet{} = online_ids) do
    users
    |> Enum.map(fn user ->
      %{
        id: user.id,
        name: user.name,
        status: if(MapSet.member?(online_ids, user.id), do: :online, else: :offline)
      }
    end)
    |> Enum.sort_by(&{&1.status != :online, String.downcase(&1.name)})
  end
end
```

```elixir
# in the LiveView — each context called directly, no intermediary
roster =
  Roster.build(Accounts.list_users(), Presence.online_ids())
```

`Roster` aliases nothing, hits no database, and tests in microseconds. It accepts
any map with `:id` and `:name`, so it does not know the `User` struct exists.

**The test:** if a module needs to `alias` schemas from more than one domain, it is
in the wrong place. Either move the query into the owning domain, or make the
module pure and compose at the call site.

---

## 2. internal structure

### principle
A context has at most four kinds of module. The public API file delegates
everything. All `Repo` calls live in `repository.ex`. Coordination and side
effects live in `actions/*.ex`. Pure logic lives in its own module.

```
public API  ->  chat.ex                   defdelegate only, no logic
repo layer  ->  chat/repository.ex        all Repo.* calls, query composition
cache layer ->  chat/cache.ex             all :ets.* calls, query-free
events      ->  chat/events.ex            topic names + payload shapes + subscribe
process     ->  chat/fanout.ex            timers, serialisation, ETS ownership
action layer -> chat/actions/*.ex         coordination, side effects, multi-step
pure logic  ->  presence/roster.ex        no DB, no side effects
schemas     ->  chat/schema/*.ex          Ecto schemas and changesets
```

### rules
- `chat.ex` and `accounts.ex` contain only `defdelegate`. No `import`, no logic.
- `repository.ex` is the only file that calls `Repo.*` directly, and `cache.ex`
  the only one that calls `:ets.*`.
- Action modules call `Repository.*`, `Cache.*`, `Events.*` and the context's
  process — never `Repo.*` or `:ets.*`.
- Action modules are private to their context — never called from outside it.
- Pure modules have no DB and no side-effect dependencies.
- **Write an action only when there is coordination.** The test is unchanged:
  > "Does this function need the result of one call to decide what to do next,
  > or does it have a side effect beyond the write?"

  Yes → action. No → repository function plus a delegate.

### the events module — one owner per topic

Raw topic strings scattered across LiveViews and actions are how real-time code
rots. One module per context owns the topic and the payload shapes.

```elixir
defmodule ChatApp.Chat.Events do
  def topic(room_id), do: "chat:room:#{room_id}"

  def subscribe(room_id), do: Phoenix.PubSub.subscribe(ChatApp.PubSub, topic(room_id))

  def broadcast_messages_created(room_id, messages) do
    Phoenix.PubSub.broadcast(ChatApp.PubSub, topic(room_id), {:messages_created, messages})
  end
end
```

```elixir
# chat.ex
defdelegate subscribe(room_id), to: Events
```

No LiveView ever builds a topic string. Changing the topic or the payload is a
one-file change, and the set of events a context emits is readable in one screen.
One topic *per room* does not weaken the rule — it is the same rule with the
room as a parameter, and `topic/1` is still the only place the string is spelled.

**A per-room topic is also an authorization boundary.** Subscribing is
unconditional at the PubSub level, so whatever picks the room decides who can
listen. That check belongs in the context — `Chat.get_room/1` — and never in a
LiveView, which is why the room id is resolved before `subscribe/1` is called and
a malformed id answers `:not_found` rather than raising.

### a context may also own a process and a non-Postgres store

Two more kinds of module exist in `Chat`. Both generalise rules already here.

```
process     ->  chat/fanout.ex       one GenServer per active room: timers,
                                     serialisation, lifecycle
cache layer ->  chat/cache.ex        all :ets.* calls, query-free
table owner ->  chat/cache/owner.ex  holds the ETS table and nothing else
```

- **One module per store, not one module per database.** `repository.ex` is the
  only file that calls `Repo.*`; `cache.ex` is the only file that calls `:ets.*`.
  The rule was never about Postgres. It was about a store having one owner.
- **A table outlives the processes that write to it.** An ETS table dies with its
  creator, so once rooms come and go the table cannot belong to a room.
  `Cache.Owner` exists for that one reason and does nothing else, which is what
  keeps a room crash costing one row instead of every room's window.
- **A process module holds callbacks, not logic.** Everything a `Fanout` callback
  *does* is a call into `Events`, `Cache` or `Repository`. Domain logic inside a
  GenServer callback is in the wrong file.
- **The cache module is not a process.** `Cache.recent/0` runs in the caller — a
  LiveView's own `mount`. A module read from ten thousand processes must not also
  be the one writer.
- **Only the process writes the cache.** `Cache.put/2` is public because its one
  caller lives in another module; the constraint is stated in the `@moduledoc`.
- **A missing table is a legal answer, not an error.** `Cache.recent/0` returns
  `:miss` for cold, disabled, and owner-is-dead alike, because the caller's
  response to all three is the same: read Postgres.
- Actions may call the context's process (`Fanout.enqueue/1`) exactly as they call
  `Events`. It is a side effect, which is what actions are for.

### good — public API is a pure index
```elixir
defmodule ChatApp.Chat do
  alias ChatApp.Chat.{Events, Repository}
  alias ChatApp.Chat.Actions.PostMessage

  defdelegate list_recent_messages(opts \\ []), to: Repository
  defdelegate change_message(message, attrs \\ %{}), to: Repository
  defdelegate new_message(), to: Repository
  defdelegate post_message(user_id, body), to: PostMessage, as: :run
  defdelegate subscribe(), to: Events
end
```

### good — action coordinates, never touches Repo
```elixir
defmodule ChatApp.Chat.Actions.PostMessage do
  alias ChatApp.Chat.{Events, Repository}

  def run(user_id, body) do
    with {:ok, message} <- Repository.create_message(user_id, body),
         message <- Repository.with_author(message) do
      Events.broadcast_message_created(message)
      {:ok, message}
    end
  end
end
```

The author is preloaded **before** the broadcast. Every subscriber renders the
message without its own query — the N+1 is designed out rather than patched later.

### bad — context doing everything
```elixir
defmodule ChatApp.Chat do
  def post_message(user_id, body) do
    {:ok, msg} =
      %Message{}
      |> Message.changeset(%{user_id: user_id, body: body})
      |> Repo.insert()                                      # Repo call in context

    Phoenix.PubSub.broadcast(ChatApp.PubSub, "chat:room:1", {:new, msg})  # raw topic
    {:ok, msg}                                              # author not preloaded
  end
end
```

### when to use each layer
| Scenario | Layer |
|---|---|
| Single `Repo` call | `repository.ex` + delegate |
| Sequences repository calls, branches on results | `actions/*.ex` |
| Has a side effect (broadcast, job, email) | `actions/*.ex` |
| Names a topic or defines a payload | `events.ex` |
| Pure calculation or merge, no I/O | dedicated module |

### size as a signal
- Action past ~30 lines → split it.
- `repository.ex` past ~150 lines → extract a query helper module.
- Logic inside `repository.ex` deciding *which* query to run based on a previous
  result → move it to an action.

---

## 3. context design

### rules
- Context files are delegation-only.
- All `Repo.*` calls live exclusively in `repository.ex`.
- **Scope every query to what the caller may see.** This app has no per-user
  ownership of messages — the room is shared, which is the requirement — but
  every list query is still bounded by an explicit `limit`. Unbounded queries
  are not acceptable at any scale.
- Pure logic lives in its own module with no DB dependency.

### function naming conventions
```elixir
list_users()                          # list, never raises
get_user(id)                          # {:ok, user} | {:error, :not_found}
get_user!(id)                         # raises — LiveView assigns only
find_or_create_user(name)             # delegates to an action
list_recent_messages(opts \\ [])      # bounded, ordered, author preloaded
post_message(user_id, body)           # domain verb — delegates to an action
subscribe()                           # delegates to Events
online_ids()                          # MapSet of user ids
```

Domain verbs (`post_message`) over CRUD verbs (`create_message`) in the public
API. The verb names what happened in the domain; the layer that handles it is
nobody else's business.

With one constraint: a domain verb must name **this** context's domain. The
first draft of the find-or-create action was `Accounts.join/1`, which failed
that test — `Accounts` owns who exists, not who is in the room, and `Presence`
already emits `{:presence, {:join, id}}` for the actual room join. One word
meaning two things in one app, next to `Ecto.Query.join/5`. Where no domain
verb fits without borrowing another context's vocabulary, an explicit name
beats a misleading one, so it is `find_or_create_user/1`.

---

## 4. schema + changeset patterns

### principle
Schemas define shape. Changesets define rules. Keep them separate and composable.

### rules
- Plain integer primary keys. Ecto's default; do not set `@primary_key` or
  `migration_primary_key` without a specific reason.
- `timestamps(type: :utc_datetime_usec)` on both tables.
- Typed columns for known fields. No JSONB in this app — every field is known at
  design time.
- `Ecto.Enum` for fixed value sets.
- Never put authorization logic in a changeset.
- Trim user-supplied strings in the changeset, not in the LiveView.

### microsecond timestamps are not optional here
Default timestamps have second granularity. Two messages sent in the same second
tie, and their order flickers between page loads. Use `:utc_datetime_usec` and
order by `[asc: inserted_at, asc: id]` for a total order even on an exact tie.

### case-insensitive uniqueness without an extension
```elixir
# migration
create table(:users) do
  add :name, :string, null: false
  timestamps(type: :utc_datetime_usec)
end

create unique_index(:users, ["lower(name)"], name: :users_lower_name_index)
```

```elixir
def changeset(user, attrs) do
  user
  |> cast(attrs, [:name])
  |> update_change(:name, &String.trim/1)
  |> validate_required([:name])
  |> validate_length(:name, min: 1, max: 30)
  |> unique_constraint(:name, name: :users_lower_name_index)
end
```

"Divij" and "divij" are the same person. The first spelling submitted is kept for
display. No `citext` extension needed, so the migration runs on any Postgres.

### foreign keys say what happens on delete
```elixir
add :user_id, references(:users, on_delete: :restrict), null: false
```

`:restrict`, not `:delete_all`. Users are never deleted in this app, and
`:delete_all` would quietly destroy chat history the day that changes. The
stricter default forces a deliberate decision later.

---

## 5. real-time: processes, PubSub, presence

### principle
Durable state goes in Postgres. Ephemeral state goes in a process. Never
confuse the two, and never poll.

### rules
- **One process per connected client.** The LiveView process holds that
  connection's state. No shared mutable state, so a crashing tab takes nothing
  else with it.
- **PubSub for fan-out.** Never poll the database, never `Process.send_after`
  a refresh loop, never Postgres `LISTEN/NOTIFY` for something PubSub does.
- **Presence for liveness.** `Phoenix.Presence` is `Phoenix.Tracker`: a CRDT
  replicated across nodes by heartbeat, which monitors the pids it tracks. A dead
  tab untracks itself. That is why there is **no `last_seen` column and no cleanup
  job** — adding either would mean reimplementing, worse, something OTP gives us.
- **Track in `mount` only when connected.**
  ```elixir
  if connected?(socket), do: Presence.track_user(user)
  ```
  Without the guard you track the static-render process, which dies immediately.
- **Key presence by user id, as a string.** Keying per connection breaks
  multi-tab collapsing. Keyed by user id, two tabs produce one key with two
  metas, and the user goes offline only when the last one leaves.
- **Broadcast to yourself.** The sender does not insert locally and broadcast to
  others. It broadcasts, and renders its own message via `handle_info` like
  everyone else. One rendering path, and a broken broadcast fails loudly for the
  author instead of silently for everyone else.

### presence reaches LiveView through a proxy topic
Every LiveView subscribing to the raw presence topic and calling `Presence.list/1`
on each diff means every LiveView process holds the whole presence map on its own
heap. Instead, implement the optional `init/1` and `handle_metas/4` callbacks and
let the tracker publish small messages on a topic of its own:

```elixir
defmodule ChatApp.Presence do
  use Phoenix.Presence, otp_app: :chat_app, pubsub_server: ChatApp.PubSub

  @topic "presence:lobby"

  def track_user(user), do: track(self(), @topic, to_string(user.id), %{})
  def room_topic(room_id), do: "presence:room:#{room_id}"

  def online_ids do
    @topic |> list() |> Map.keys() |> MapSet.new(&String.to_integer/1)
  end

  def subscribe, do: Phoenix.PubSub.subscribe(ChatApp.PubSub, proxy(@topic))

  @impl true
  def init(_opts), do: {:ok, %{}}

  @impl true
  def handle_metas(topic, %{joins: joins, leaves: leaves}, presences, state) do
    for {id, _meta} <- joins, do: notify(topic, {:join, String.to_integer(id)})

    for {id, _meta} <- leaves, not Map.has_key?(presences, id) do
      notify(topic, {:leave, String.to_integer(id)})
    end

    {:ok, state}
  end

  defp proxy(topic), do: topic <> ":clients"

  defp notify(topic, payload) do
    Phoenix.PubSub.local_broadcast(ChatApp.PubSub, proxy(topic), {:presence, payload})
  end
end
```

Deriving the proxy as `<topic>:clients` rather than naming it is what lets one
`handle_metas/4` serve every topic once there are many — the global one the lobby
reads and one per room.

### two presence scopes, because they answer different questions
The global topic answers "who is online" for the lobby. A room's topic answers
"who is in this room", and carries the display name in the tracker meta — so a
room roster is a CRDT read and costs **no query at all**, which removed one of
the two queries each mount still made. A room LiveView tracks both: its room, so
the roster beside the messages is the people actually there, and the global one,
so the lobby can still show that person as online.

That also changes what leaving looks like. The lobby lists everyone who exists
and greys out whoever is offline; a room lists only who is present, so leaving
removes the row rather than dimming it.

Each LiveView then keeps only a `MapSet` of online ids:

```elixir
def handle_info({:presence, {:join, id}}, socket) do
  {:noreply, update(socket, :online_ids, &MapSet.put(&1, id))}
end

def handle_info({:presence, {:leave, id}}, socket) do
  {:noreply, update(socket, :online_ids, &MapSet.delete(&1, id))}
end
```

Four details that matter, the first two learned the hard way:

- **The tracked topic is not the chat topic.** `Phoenix.Presence.handle_diff/2`
  `local_broadcast`s a `%Phoenix.Socket.Broadcast{event: "presence_diff"}` to the
  tracked topic *unconditionally* — implementing `handle_metas/4` adds a second
  notification, it does not replace the first. Track on the same topic `Chat`
  publishes to and every `Chat.subscribe/0` caller receives a `presence_diff` it
  has no `handle_info` clause for, which crashes the LiveView and gives back the
  per-process bookkeeping the proxy exists to avoid. Keep the two topics
  distinct, and assert the separation in a test — it is invisible until it
  breaks, and the crash points nowhere near the cause.
- **Suppress a leave while the user still has metas.** The diff reports one leave
  per *connection*, so an unguarded `MapSet.delete` marks somebody offline the
  moment they close one of two tabs. `handle_metas/4`'s third argument is the
  post-merge presence map, and Phoenix removes a key only once its last meta
  goes, so `Map.has_key?/2` against it is exactly the "last tab closed" test.
  This guard is what makes the multi-tab rule above true in practice.
- `local_broadcast`, not `broadcast`. The tracker on every node receives the same
  diff, so each node notifies its own subscribers. A cluster-wide broadcast would
  deliver N copies.
- `handle_metas/4` runs inside a tracker shard process. Extract ids and broadcast;
  do nothing expensive, and never touch the database there.

### when a GenServer is the right answer
Not for chat state. Messages are durable (Postgres is the source of truth) and
liveness is ephemeral (the tracker is). A `RoomServer` that *held* the room — its
messages as process state, or every client having to `call` it to read them —
would be the wrong shape at any scale.

A GenServer earns its place when state is **ephemeral, mutable, and needs a timer
or a serialisation point**: per-user rate limiting, typing indicators with a TTL,
an in-memory cache of the last N messages for a hot room.

`Chat.Fanout` is that last case plus one more — it is a room's **serialisation
point for fan-out** — and it is deliberately not a room:

- **It holds no durable state.** Postgres does. Its cache row is derived, and
  re-warmed from `Repository.list_recent_messages/2` on every start.
- **Nothing reads through it.** `mount` reads the ETS table from its own process,
  so ten thousand connects do not queue behind one mailbox. There is no
  `GenServer.call` anywhere on the read path.
- **It never touches the database on the hot path.** Its only `Repo` call is the
  one-off warm in `handle_continue/2`.
- **It does not own the table it writes to.** `Cache.Owner` does, because a room
  process is now mortal and a table dies with its creator.

### one process per room, started on demand
There is one `Fanout` per *active* room, registered in `Chat.Registry` and
started under `Chat.RoomSupervisor` by `ensure_started/1` — which both posting
and mounting call, because `enqueue/2` is a cast and a cast to a room that is not
running goes nowhere.

Rooms stop themselves after `idle_ms` with nothing said, and that is safe for a
reason worth stating: **subscriptions belong to PubSub, not to the room process.**
A client stays subscribed across an idle stop, so a later post restarts the room
and still reaches everyone listening. Nothing can be posted while a room is down,
which is why its window cannot go stale while it is gone.

A clean stop drops the room's cache row and a crash keeps it. That asymmetry is
deliberate: the idle path is the one that must bound memory to active rooms,
whereas a crash should not cost every reader a query for something still correct.
`child_spec/1` sets `restart: :transient` so the supervisor honours the
difference instead of restarting a room that meant to go.

### on the single point of failure
An earlier version of this section rejected a room process because it would "add a
single point of failure and serialise every message through one mailbox for no
gain". The exposure is real and worth stating plainly: if a `Fanout` dies
mid-window, up to one window of that room's messages are committed to Postgres
but never broadcast, and everyone in that room misses them at once.

One process per room is what bounds the blast radius. A crash costs one room,
not the application — which is the single biggest thing multi-room bought, and
it was a side effect rather than the goal.

Three things bound it:

1. **Nothing is lost.** The rows are in Postgres before the `Fanout` sees them.
   What a crash loses is *notification*, not data.
2. **Trappable exits drain.** It traps exits and flushes its buffer in
   `terminate/2`, so shutdowns, deploys and a raising callback all flush first.
   On start it re-broadcasts the last second of messages, which covers an
   untrappable kill. `stream_insert` is keyed by DOM id, so re-delivery is free.
3. **Reconnecting reconciles.** A client whose socket drops re-mounts and re-reads
   the window from the cache.

And "for no gain" was the part that was wrong. `Phoenix.PubSub.broadcast/3`
dispatches in the **calling** process, so broadcasting from the sender's own
LiveView costs one `send/2` per subscriber per message, performed serially inside
whichever client pressed Enter. At 10k clients and 1000 msg/s that is 10M sends
and 10M render-and-diff cycles per second, degrading everyone — a certainty, not a
risk. The `Fanout` turns one dispatch per message into one per window.

Be precise about the trade, though, because it is not free. Those 10M sends were
spread across a thousand sender processes and could use every core; one room's
`Fanout` is one process. It wins on the two things that matter — the per-delivery
cost falls ~4× (measured below) and the receiver-side overhead is amortised across
a batch — and it loses parallelism on the dispatch loop itself. That is a good
trade at this scale and a bad one eventually, which is why the ceiling below is a
number.

**Rooms are what make that ceiling recede.** Every figure below scales with
subscribers on *one topic*, so splitting 10k people across a hundred rooms means
a broadcast reaches a hundred processes rather than ten thousand, and the hundred
rooms run on different cores without any of the cross-shard ordering care that
hash sharding would need — each room only ever needs its own total order. What
rooms divide is the *aggregate*, though, never the *maximum*: one room with 10k
people in it has exactly the numbers below, which is why the per-room gauge still
matters and why sharding is still the answer for a single hot room.

It also *improves* ordering. Two senders broadcasting from their own processes
race, so two subscribers can disagree about which message came first. One process
emitting an ordered sequence of batches gives every subscriber identical order.

### what batching changes, and what it does not

It does not make the fan narrower. Every flush still reaches every subscriber.
What collapses is **how many times the fan opens** — the window caps that at
`1000 / window_ms` per second however much was said:

| per second, 10k subscribers at 1000 msg/s | before | after |
|---|---|---|
| dispatch loops | 1000 | ~6.7 |
| `send/2` calls | 10M | ~67k |
| render-diff-encode cycles | 10M | ~67k |
| **message-deliveries** | **10M** | **10M** |
| **CPU per delivery, measured** | **~1.2µs** | **~0.32µs** |

The send *count* falls 150×; the *work* falls about 4×. Those are two different
numbers and only the second is a saving — a batched `send/2` still copies every
message to every receiver's heap, so the fourth row cannot move.

Measured on one node at 2000 subscribers, by
`test/chat_app/chat/load_test.exs`: 1.15µs per delivery at a batch of one against
0.32µs at a batch of 150, a 3.6× gain. Against subscribers that drain without
doing any work the floor is 0.16µs, and the curve is flat after a batch of about
fifty — but subscribers that actually render compete for the same schedulers, so
0.32µs is the number to plan with and 0.16µs is the best case.

The row that pays is the third. A LiveView render, diff and socket encode is tens
of microseconds, and batching means each client runs **one** `handle_info`
producing one diff that happens to carry a hundred new list items, rather than a
hundred diffs carrying one each — the payload is much the same, the per-cycle
overhead is paid once.

### the ceiling of one process
At ~0.32µs per delivery one `Fanout` clears about **3M deliveries per second** —
at 10k subscribers, **~300 msg/s**. That is the whole budget of this design, and
it is worth knowing rather than discovering. For scale, 300 msg/s in a 10k room is
a message from every person present every thirty seconds.

Two consequences. **Widening the window buys nothing** once the per-delivery cost
is at its floor: doubling it halves the flushes and doubles each batch, for the
same total copying. Only more processes help. And **the trigger for sharding is a
rate, not a hunch** — past that rate the buffer outgrows the window,
`message_queue_len` climbs and latency drifts past one window, which is what the
load test's queue-depth measurement is there to catch.

The fix is to shard the topic: subscribers pick a shard by
`:erlang.phash2(self(), k)` and K broadcasts go out in parallel, which only
`Events` needs to know about. Batching is what makes it safe, since the batch is
the unit of ordering — and the await on the parallel broadcast is load-bearing,
because it makes flush N finish before flush N+1 starts, so every shard sees
batches in the same order. Fire-and-forget instead and two flushes race to one
shard, which loses the linearizability batching just bought.

Expect about **4×, not K×**. Measured at 8000 subscribers on 8 schedulers: 4.5M
deliveries/s on one topic, 17M at four shards, ~18M at eight, and no further gain
past that. The fan-out is **memory-bandwidth-bound, not CPU-bound** — it is
copying bytes between heaps, and the cores share one memory controller. So
`k = System.schedulers_online()` is the right K, and more is noise.

That sublinearity is the useful part, because it says which lever to pull next.
Sharding parallelises the copying; it does not reduce it. The things that reduce
it attack bytes directly, have no ceiling, and compose with sharding: do not
deliver to clients whose tab is hidden (they pay full fan-out cost today for
nothing), and send ids rather than structs so each reader copies out of ETS in
its own process. Reach for those second, and for a second node or a rate limit
after that.

Note also what the one process *buys back* on the way out. Before batching the
dispatch loops ran in a thousand client processes and could use every core, so
raw dispatch has the higher ceiling on that step alone; the `Fanout` wins because
the receiver-side render-diff-encode is the dominant cost and batching amortises
it, and because no client's Enter key blocks on 10k sends any more.

### accepting and broadcasting in the same mailbox
The obvious objection is that one process both accepts messages and broadcasts to
every client, so while it is copying a batch to 10k subscribers it reads no mail.
That is true and it costs nothing, because the two halves are nowhere near the
same price: accepting is a prepend onto a list, a microsecond or two, while a
flush is tens to hundreds of milliseconds. The mailbox absorbs everything that
arrives during a flush for free, and `handle_cast` clears the backlog in
microseconds once the flush returns.

Measured, 2000 subscribers against a 150ms window:

| rate | p50 | p99 | max | drift across the run |
|---|---|---|---|---|
| 100 msg/s | 76ms | 149ms | 151ms | none |
| 500 msg/s | 77ms | 149ms | 151ms | none |
| 1500 msg/s | 77ms | 149ms | 151ms | none |
| 3000 msg/s | 134ms | 330ms | 348ms | 100ms → 236ms |

Up to the ceiling the window holds **exactly** — 151ms worst case against a 150ms
budget, at fifteen times the rate the first row carries. The last row is past it:
latency more than doubles over a two-second run and keeps climbing. Note the
predicted ceiling was 3M deliveries/s ÷ 2000 subscribers ≈ 1500 msg/s, and 1500
is the last rate that holds. The model and the measurement agree.

So splitting ingress from egress would buy nothing: it moves the same copying
into another process while adding a hop. What helps is K broadcasters working in
*parallel*, which is the sharding above — and that is a different change from
merely separating the two roles.

The one thing to know about overload is how it fails. `GenServer.cast` cannot
refuse, so past the ceiling there is no backpressure: the buffer and mailbox grow
and latency climbs until memory does. It degrades by growing, not by shedding,
which is why `flush.duration` is on the dashboard — a flush approaching
`window_ms` is the signal, and it arrives well before anything breaks.

### backpressure: shed, do not block
`enqueue/1` is a `cast` and must stay one. The tempting fix is a `call`, and it is
wrong on four counts: the row is already committed and the user already told
"sent", so blocking cannot un-accept it; it serialises every sender through one
mailbox, the thing this design exists to avoid; a blocked sender stops servicing
its own WebSocket, so the UI freezes rather than merely lagging; and the default
timeout then crashes senders into the reconnect-and-re-mount spiral that the read
cache was built to prevent.

So the only honest place to refuse is **admission** — a per-user rate limit before
the insert, where the producer can actually be told no. Everything after the
insert can only choose between growing and shedding, and for chat it should shed:
the stream limit is 200 and the cache keeps 50, so a batch larger than the stream
limit is already waste on the receiver and unreadable by a human. Dropping the
*oldest* undelivered messages discards exactly what `merge/2`'s `take/2` would
have discarded anyway, which makes a bounded buffer a no-op below its threshold
rather than a loss.

### the slow consumer
The hazard that is easy to miss is not this process but a subscriber that does not
read. `send/2` cannot refuse, and nothing tells the broadcaster. Measured, one
stuck subscriber among 500: its mailbox and heap grow perfectly linearly, ~20 KiB
per batch, with no feedback beyond a mild reduction penalty on the sender. At one
flush per window that is ~134 KiB/s per stuck client, so a tab suspended for ten
minutes holds ~80 MB — a likelier way to exhaust memory than saturating the
`Fanout`, because a backgrounded tab is ordinary.

The fix is a dispatcher that skips anyone already behind, and it is sound **only
because the cache exists**: a skipped client is not losing data, it is reading the
window on its next render. That is the load-bearing link between the two halves of
this change — the ETS window built for the mount storm is also what makes load
shedding a policy rather than a bug. Better still, have hidden tabs unsubscribe,
which removes the cost at its source instead of paying `Process.info/2` per
delivery on the hot path.

If the copying itself ever becomes the wall, the lever is the payload's **shape,
not its size**. A binary over 64 bytes is refcounted and off-heap, so sending it
to N processes copies a pointer; every other term is copied per recipient.
Measured at 8000 subscribers with a batch of 150: 275ms as structs, **8ms as one
pre-encoded binary** — 32× — while sending *only the 150 ids* took 12ms, slower
than the 20KB binary it replaced. Smaller terms do not help; unshared ones hurt.

`Phoenix.Channel` already exploits this. Any broadcast a channel does not
`intercept` is encoded once and the flattened binary handed to every subscriber's
transport (`Phoenix.Channel.Server.send/4`). LiveView cannot: each socket's diff
depends on its own state, so there is no shared payload — `push_event` included.
Reaching for that 32× therefore means rendering the message list client-side,
which splits the markup between HEEx and JS, moves stream limiting into a hook,
and trades HEEx's escaping for an `innerHTML` XSS surface. A large win behind a
real cost, and strictly after sharding.

Measured on one node, posting 300 messages in a tight loop: **3 broadcasts**,
largest batch 291, `message_queue_len` 0 throughout. A single message into a
quiet room arrived as a batch of one in 2–3ms, against a 150ms window — which is
the leading edge doing its job.

### the timer is not a poll
The "never `Process.send_after` a refresh loop" rule above stands unchanged. A
refresh loop asks "has anything changed?" on a schedule, and is wrong because
PubSub already knows the answer. The `Fanout`'s timer is armed *by* an arrival and
fires once, to close a window an arrival opened. It never fires on an idle room,
and it never asks the database anything.

---

## 6. error handling

### principle
Errors are data. Tagged tuples consistently. Exceptions are for genuinely
unexpected failures.

### rules
- Context functions return `{:ok, result} | {:error, reason}`.
- `reason` is a changeset (validation), an atom (`:not_found`), or a string
  (external failure).
- `with` for multi-step operations — fail fast, one error path.
- Bang functions only in LiveView assigns where a miss should 404. Never in
  business logic.
- Never `rescue` in a context. Let it crash; the supervisor is the recovery
  mechanism. Reserve `rescue` for external boundaries.

### the one place we match on a constraint error
The find-or-create race is the exception that proves the rule — we match on a
specific, expected database constraint, not on arbitrary failure. Losing the
race means the winner's row is the one we wanted, so we re-fetch it; anything
else is a real validation failure and propagates:

```elixir
defp create(name) do
  case Repository.create_user(%{name: name}) do
    {:ok, user} -> {:ok, user}
    {:error, changeset} -> resolve_conflict(changeset, name)
  end
end

defp resolve_conflict(changeset, name) do
  if name_taken?(changeset) do
    Repository.get_user_by_name(name)
  else
    {:error, changeset}
  end
end

defp name_taken?(%Ecto.Changeset{errors: errors}) do
  Enum.any?(errors, fn {field, {_message, opts}} ->
    field == :name and Keyword.get(opts, :constraint) == :unique
  end)
end
```

**Ask the changeset a question; do not match its shape.** The tempting version
is one clause:

```elixir
{:error, %Ecto.Changeset{errors: [name: {_, [constraint: :unique, _]}]}} ->
```

It passes a test and is wrong in two ways. The outer list pins the changeset to
*exactly one* error, so a unique violation arriving alongside any other error
stops matching. The inner list pins `opts` to two entries in that order, which
is Ecto's current shape, not a contract. Both failures are silent and identical:
the race falls through to the catch-all and a user who should have been handed
the winner's row gets a changeset instead. A predicate over `errors` has neither
pin, and names the condition it is testing.

---

## 7. query + performance patterns

### principle
Fetch only what you need. Avoid N+1. Let Postgres do the work.

### rules
- Preload explicitly. Ecto has no lazy loading.
- Filter, sort and limit in `Ecto.Query`, never in `Enum` afterwards.
- Index every foreign key and every filtered or ordered column.
- Every list query has a `limit`. No unbounded fetches.

### bounded, ordered, preloaded
```elixir
def list_recent_messages(opts \\ []) do
  limit = Keyword.get(opts, :limit, 50)

  from(m in Message,
    order_by: [desc: m.inserted_at, desc: m.id],
    limit: ^limit,
    preload: [:user]
  )
  |> Repo.all()
  |> Enum.reverse()
end
```

Newest-first in SQL so the `limit` takes the right rows, then reversed in memory
so the template renders oldest → newest. Reversing 50 loaded rows is free;
ordering ascending with a limit would have taken the *oldest* 50.

### indexes
```elixir
create index(:messages, [:user_id])
create index(:messages, [:room_id, :inserted_at, :id])   # compound — the recent query
create unique_index(:users, ["lower(name)"], name: :users_lower_name_index)
```

### the write path is not the bottleneck, and must not be batched
Measured against a real database with `synchronous_commit = on`, so every number
below is a committed transaction, not a sandboxed one:

| writers | inserts/s | p50 | p99 |
|---|---|---|---|
| 1 | 5,473 | 0.14ms | 1.3ms |
| 10 (= `pool_size`) | 17,794–21,666 | 0.23ms | 0.75ms |
| 50 | 26,387 | 1.7ms | 4.64ms |

One connection carries 5,473 inserts/s, so 1000 msg/s is about 6% of the pool.
`Repo.insert_all` would reach 160,000/s at a batch of 150 — and we still do not
want it. Batching the *write* would break the invariant the shed policy in §5
rests on: the row is committed before the `Fanout` ever sees it, so a crash loses
notifications and never data. Batch the writes and a crash loses messages a user
was already told were sent. It also inverts the error path, surfacing constraint
failures a window after the post rather than at it. Batch the broadcast, never
the insert.

### reads starve writes, and that is what the cache is really protecting
The pool is shared, so the danger is not insert cost but contention. Five steady
writers against a rising number of concurrent readers issuing the two queries a
mount still makes:

| concurrent readers | writes/s | p50 | p99 | errors |
|---|---|---|---|---|
| 0 | 17,794 | 0.23ms | 0.75ms | 0 |
| 10 | 11,113 | 0.38ms | 1.24ms | 0 |
| 50 | 3,197 | 1.53ms | 2.91ms | 0 |
| 200 | 907 | 5.44ms | 7.61ms | 0 |

A twentyfold collapse, and note it degrades by *queuing* rather than failing —
zero write errors throughout. But at 200 readers the write path delivers 907/s,
which no longer covers 1000 msg/s: the whole margin is eaten by read contention,
not by Postgres.

So the ETS window is not only a latency fix. By removing two of the four queries
a mount used to make, it halves the read pressure that starves writes — the
mount storm and the write ceiling are the same problem. The next moves are the
two surviving queries (`get_user` and `list_users`, both cacheable), and separate
pools for reads and writes if writes must never queue behind a connect storm. A
bigger `pool_size` is not the answer on its own; throughput already plateaus
above ~25 writers, and Postgres has its own `max_connections` to spend.

One ordering caveat while this is single-node: `timestamps/1` sets `inserted_at`
in the *caller's* process, so message order follows the application clock rather
than commit order. One VM means one clock and it is fine. Several nodes means
clock skew can reorder messages, and the fix then is a database-side sequence or
`now()`, not a sort.

---

## 8. LiveView structure

### principle
LiveViews are thin. They subscribe, assign, handle events, and delegate.
All business logic lives in contexts.

### rules
- One LiveView per page.
- `handle_event` callbacks are 3–5 lines — delegate to a context immediately.
- Subscribe in `mount`, guarded by `connected?/1`.
- Assign only what the template renders.
- **Streams for the message list.** Never assign a growing list of messages;
  the whole list would be diffed on every new message.
- **Plain assigns for the roster.** It is bounded and small, and `:for` with
  `:key` gives change tracking without stream bookkeeping.

### module order (consistent everywhere)
```elixir
defmodule ChatAppWeb.ChatLive do
  use ChatAppWeb, :live_view

  alias ChatApp.{Accounts, Chat, Presence}
  alias ChatApp.Presence.Roster

  # 1. mount
  def mount(_params, _session, socket) do
    user = socket.assigns.current_user

    if connected?(socket) do
      Chat.subscribe()
      Presence.subscribe()
      Presence.track_user(user)
    end

    {:ok,
     socket
     |> assign(users: Accounts.list_users(), online_ids: Presence.online_ids())
     |> assign(form: to_form(Chat.new_message()))
     |> stream(:messages, Chat.list_recent_messages())}
  end

  # 2. handle_event — thin
  def handle_event("send", %{"message" => %{"body" => body}}, socket) do
    case Chat.post_message(socket.assigns.current_user.id, body) do
      {:ok, _message} ->
        {:noreply, assign(socket, form: to_form(Chat.new_message()))}

      {:error, changeset} ->
        {:noreply, assign(socket, form: to_form(changeset))}
    end
  end

  # 3. handle_info — one clause per event shape
  def handle_info({:message_created, message}, socket) do
    {:noreply, stream_insert(socket, :messages, message, at: -1)}
  end

  def handle_info({:presence, {:join, id}}, socket) do
    {:noreply, update(socket, :online_ids, &MapSet.put(&1, id))}
  end

  def handle_info({:presence, {:leave, id}}, socket) do
    {:noreply, update(socket, :online_ids, &MapSet.delete(&1, id))}
  end

  # 4. render
  # 5. private helpers
  defp roster(assigns), do: Roster.build(assigns.users, assigns.online_ids)
end
```

Note what is absent: no `Repo`, no query, no topic string, no presence
bookkeeping beyond a `MapSet`.

### the session boundary
A LiveView cannot write the Plug session, so the join form posts to a controller.
`ChatAppWeb.UserSession` holds both halves — a `fetch_current_user` plug for
controllers and an `on_mount(:require_joined, ...)` hook for `live_session`.
Identity is read in exactly one place.

---

## 9. elixir fundamentals

### pattern matching over conditionals
```elixir
# good
def status_label(:online),  do: "online"
def status_label(:offline), do: "offline"

# bad
def status_label(status) do
  if status == :online, do: "online", else: "offline"
end
```

### pipelines over rebinding
```elixir
# good
user
|> cast(attrs, [:name])
|> update_change(:name, &String.trim/1)
|> validate_required([:name])
```

### let it crash
Do not defensively rescue. An unexpected DB failure should crash the LiveView
process; the supervisor restarts it and the client reconnects. Reserve `rescue`
for external boundaries.

### tagged tuples and `with`
`{:ok, result}` / `{:error, reason}` everywhere. No naked returns, no exceptions
for control flow.

### processes and message passing
| need | tool |
|---|---|
| per-connection state | the LiveView process (already one per client) |
| fan-out to many processes | `Phoenix.PubSub` |
| who is connected | `Phoenix.Presence` / `Phoenix.Tracker` |
| ephemeral mutable state with a timer | `GenServer` — `Chat.Fanout`, one per room |
| a derived read cache many processes read | ETS owned by that `GenServer` |
| one-off async work | `Task` under a `Task.Supervisor` |

### naming
- `snake_case` for functions, variables, files; `PascalCase` for modules.
- `?` for predicates: `online?/1`.
- `!` for raise-on-failure variants — LiveView assigns only.

### comments and docstrings

Docstrings restate; commit messages and this file argue. Keeping the two
separate is what stops the same reasoning being written three times and then
drifting apart.

- **`@doc` is one line.** What the function does, nothing else.
- **No comments inside function bodies.** If a constraint is not obvious from
  the code, fold the shortest possible version into the `@doc` line. If it will
  not fit there, it is reasoning — it belongs in the commit message.
- **`@moduledoc` is a few lines, not a page.** What the module owns, and its
  boundary if that is not obvious from where it sits.
- Full rationale — why a query is shaped a certain way, which alternative was
  rejected — goes in the commit message and, when it is a rule rather than a
  one-off, here.

### good
```elixir
@doc "Fetches an already-trimmed name, case-folded to match the `lower(name)` index."
def get_user_by_name(name) do
```

### bad
```elixir
@doc """
Fetches a user by name, ignoring case.

Case folding here is not a convenience — it is what makes the identity model
consistent. The `lower(name)` unique index decides that "Divij" and "divij"
are one person, so a lookup that respected case would report `:not_found`
for a name the database would then refuse to insert.
"""
def get_user_by_name(name) do
  # lower(?) matches the expression index, so this is an index scan
  query = from(u in User, where: fragment("lower(?)", u.name) == ^String.downcase(name))
```

Three copies of one idea: the docstring, the comment, and the commit that
introduced it. Two of them will be wrong within a month.

---

## 10. HEEx + UI

### principle
Minimal UI is explicitly acceptable for this exercise. Minimal does not mean
sloppy: semantic HTML, declared attrs, correct change tracking.

### rules
- **Always `:if` / `:for` attribute syntax.** Never `<%= if %>` or `<%= for %>`.
- **`:key` on every `:for` over plain assigns.** LiveView 1.1's `:key` gives
  change tracking in comprehensions, so prepending to a list no longer resends
  everything after it.
- **Streams do not take `:key`.** `@streams` tracks DOM ids itself; `:key` is for
  `:for` over ordinary assigns. The message list is a stream, the roster is a
  keyed comprehension.
- `attr` declarations on every function component — compile-time validated,
  and they document the contract.
- Extract repeated UI into function components once it appears twice.
- No inline conditional with more than two branches; extract a private function.
- **One colour vocabulary: the theme tokens.** `base-100`/`base-200`/`base-300`
  for surfaces, `base-content` for text (with `/60`, `/80` for muted), `primary`
  for the accent, `error` for failure, and the `radius-*` scale for corners. A
  raw palette value in a template — `text-zinc-500`, `bg-emerald-500` — is a
  bug: a design decision made at a call site where nobody will find it again.
  `--color-primary` is set to the app's emerald in both themes, which is why a
  stock `btn-primary` or `chat-bubble-primary` carries our accent and not
  daisyUI's.
- **No `dark:` at a call site.** The tokens carry both themes, so a `dark:`
  variant in a template means the colour was literal rather than semantic.
  There are zero `dark:` variants in `lib/chat_app_web`, and that is the test.
- **daisyUI is the component vocabulary; look before hand-rolling.** It covers
  more of this app than it first appears: `chat`/`chat-bubble` for messages,
  `status` for the liveness dot, `list`/`list-row` for the roster, plus `btn`,
  `input`, `alert`/`toast` and `card`. Write markup of our own only where
  daisyUI has nothing — and when you do, build it from the same tokens.
- **Plain Tailwind is for layout around a component, not for restyling one.**
  `class="card min-h-0 flex-1"` is fine: `card` is the component, the rest is
  where it sits. `class="btn px-7 text-sm"` is not — that is arguing with the
  component's own rules, and one of the two will win unpredictably. This
  replaces the earlier blanket ban on mixing the two on one element, which was
  unworkable: every component needs layout utilities beside it.
- **Variants are attrs, never class strings at the call site.**
  `<.button variant="primary">`, not `class="btn btn-primary"`. The attr is
  compile-time validated by `values:`; a class string is checked by nobody.
  The daisyUI class belongs inside the component, where the attr maps onto it.
- HEEx escapes interpolation by default, which is what makes user-submitted
  message bodies safe. Never reach for `raw/1` on user content.
- **Every interactive control has an accessible name.** A placeholder is not a
  label. Pass `label` to `<.input>`, or `aria-label` where the design has no
  room for visible text. An empty `<label>` element is worse than none: it
  makes the field announce as blank.
- **A region that updates without user interaction announces itself.** The
  message list carries `role="log"` and `aria-live="polite"`, because the whole
  point of the app is messages arriving with no interaction to notice — which
  is exactly the case a screen reader user cannot see.

### the message stream
```heex
<div id="messages" phx-update="stream" class="flex flex-col gap-2">
  <div :for={{dom_id, message} <- @streams.messages} id={dom_id}>
    <span class="font-medium">{message.author.name}</span>
    <span class="text-xs text-gray-400">
      {Calendar.strftime(message.inserted_at, "%H:%M")}
    </span>
    <p>{message.body}</p>
  </div>
</div>
```

### the roster — keyed comprehension, not a stream
```heex
<ul>
  <li :for={entry <- @roster} :key={entry.id} class="flex items-center gap-2">
    <.status_dot status={entry.status} />
    <span>{entry.name}</span>
  </li>
</ul>
```

```elixir
attr :status, :atom, required: true

def status_dot(assigns) do
  ~H"""
  <span
    class={[
      "inline-block h-2 w-2 rounded-full",
      @status == :online && "bg-green-500",
      @status == :offline && "bg-gray-300"
    ]}
    aria-label={status_label(@status)}
  />
  """
end
```

---

## 11. testing approach

### principle
Test contexts and pure modules heavily. Test the web layer where it proves
real-time behaviour — which is the whole point of this app.

### rules
- One test file per context module.
- Simple fixture helpers in `test/support/`. No mocking; real DB with the Sandbox.
- Pure modules tested with no DB and `async: true`.
- Happy path plus the two most likely failure paths.
- **At least one multi-client LiveView test.** A single-client test cannot prove
  fan-out works, and fan-out is the requirement.

### the test that proves the app works
```elixir
test "a message sent by one client appears for another", %{conn: conn} do
  {:ok, view_a, _} = conn |> join_as("alice") |> live(~p"/rooms/#{room.id}")
  {:ok, view_b, _} = build_conn() |> join_as("bob") |> live(~p"/rooms/#{room.id}")

  view_a
  |> form("#message-form", message: %{body: "hello from alice"})
  |> render_submit()

  assert render(view_b) =~ "hello from alice"
end
```

### the sandbox gotcha — fix it once, in the case template
PubSub and Presence cross process boundaries. A test with two LiveView clients
needs shared-mode ownership and cannot be `async`:

```elixir
setup tags do
  pid = Ecto.Adapters.SQL.Sandbox.start_owner!(ChatApp.Repo, shared: not tags[:async])
  on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(pid) end)
  :ok
end
```

Getting this wrong produces `DBConnection.OwnershipError` from inside a presence
callback, and the error points nowhere near the cause.

### asserting on presence leaves
Assert on the proxy message. `assert_receive` already waits, so a single-node
test needs no polling helper and no `:timer.sleep/1`:

```elixir
describe "losing a connection" do
  test "takes the user offline" do
    %{id: id} = user = user_fixture()
    tab = open_tab(user)
    assert_receive {:presence, {:join, ^id}}

    close_tab(tab)

    assert_receive {:presence, {:leave, ^id}}
    refute online?(user)
  end
end

defp online?(user), do: MapSet.member?(Presence.online_ids(), user.id)
```

A tab is a real process, and it is closed with a monitor rather than a sleep:

```elixir
defp open_tab(user) do
  test = self()

  pid =
    spawn(fn ->
      {:ok, _ref} = Presence.track_user(user)
      send(test, {:tracked, self()})

      receive do
        :close -> :ok
      end
    end)

  assert_receive {:tracked, ^pid}
  pid
end

defp close_tab(pid) do
  ref = Process.monitor(pid)
  send(pid, :close)
  assert_receive {:DOWN, ^ref, :process, ^pid, :normal}
end
```

Why no polling: a local `track` or process exit runs the diff *synchronously*
inside the tracker shard, so only a couple of message hops separate the cause
from the notification. The tracker's 1500ms `broadcast_period` governs
replication between nodes, which a single-node test never waits on. By the time
the leave message arrives the shard's table is already updated, so reading
`online_ids/0` straight afterwards is safe.

Presence tests are `async: false` — the tracker is global — so assert membership
for specific ids rather than on the whole set.

**This holds only while the asserting process is the subscriber.** A LiveView
test watching a roster change is observing a *third* process, and PubSub
dispatches to subscribers one `send` at a time, so our copy of a broadcast
arriving proves nothing about the LiveView having received or processed its own.
There, wait on the view with a bounded retry:

```elixir
defp await_element(view, selector, text \\ nil, tries \\ 50)

defp await_element(view, selector, text, 0) do
  assert has_element?(view, selector, text)
end

defp await_element(view, selector, text, tries) do
  if has_element?(view, selector, text) do
    assert has_element?(view, selector, text)
  else
    Process.sleep(5)
    await_element(view, selector, text, tries - 1)
  end
end
```

The adverse interleaving is rare — it needs the tracker descheduled between two
sends in one dispatch loop — which is exactly why it belongs behind a helper
rather than in a reviewer's judgement. Assert straight after `assert_receive`
only when the process holding the state is the one that received the message.

---

## summary — the checklist

Before committing any new module:

- [ ] Schema is private to its context directory
- [ ] No module aliases schemas from more than one domain
- [ ] No `Repo.*` call outside a `repository.ex`
- [ ] No action module that does not actually coordinate something
- [ ] No raw PubSub topic string outside an `events.ex` / presence module
- [ ] All public functions return `{:ok, _} | {:error, _}` — no naked returns
- [ ] Every list query has a `limit` and an explicit `order_by`
- [ ] Associations needed by the template are preloaded before broadcast
- [ ] Foreign key indexes and the ordering index exist in the migration
- [ ] `timestamps(type: :utc_datetime_usec)` on new tables
- [ ] `Presence.track` is guarded by `connected?(socket)`
- [ ] `handle_event` delegates to a context within 5 lines
- [ ] Message list uses a stream; roster uses `:for` + `:key`
- [ ] No `<%= if %>` / `<%= for %>` — attribute syntax only
- [ ] `attr` declarations on every function component
- [ ] No `raw/1` on user-supplied content
- [ ] `@doc` is one line, and no comments inside function bodies
- [ ] A test for the happy path and one for a failure path
- [ ] Multi-client behaviour covered by a two-session LiveView test
- [ ] `mix format` and `mix credo` clean
