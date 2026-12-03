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
| `ChatApp.Chat` | what was said | Postgres + PubSub |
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
    repository.ex
    events.ex                  # owns the PubSub topic + payload shapes
    actions/post_message.ex    # insert -> preload -> broadcast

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
events      ->  chat/events.ex            topic names + payload shapes + subscribe
action layer -> chat/actions/*.ex         coordination, side effects, multi-step
pure logic  ->  presence/roster.ex        no DB, no side effects
schemas     ->  chat/schema/*.ex          Ecto schemas and changesets
```

### rules
- `chat.ex` and `accounts.ex` contain only `defdelegate`. No `import`, no logic.
- `repository.ex` is the only file that calls `Repo.*` directly.
- Action modules call `Repository.*` and `Events.*` — never `Repo.*`.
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
  @topic "chat:lobby"

  def subscribe, do: Phoenix.PubSub.subscribe(ChatApp.PubSub, @topic)

  def broadcast_message_created(message) do
    Phoenix.PubSub.broadcast(ChatApp.PubSub, @topic, {:message_created, message})
  end
end
```

```elixir
# chat.ex
defdelegate subscribe(), to: Events
```

No LiveView ever writes `"chat:lobby"`. Changing the topic or the payload is a
one-file change, and the set of events a context emits is readable in one screen.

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

    Phoenix.PubSub.broadcast(ChatApp.PubSub, "chat:lobby", {:new, msg})  # raw topic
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
  @proxy_topic "presence:lobby:clients"

  def track_user(user), do: track(self(), @topic, to_string(user.id), %{})

  def online_ids do
    @topic |> list() |> Map.keys() |> MapSet.new(&String.to_integer/1)
  end

  def subscribe, do: Phoenix.PubSub.subscribe(ChatApp.PubSub, @proxy_topic)

  @impl true
  def init(_opts), do: {:ok, %{}}

  @impl true
  def handle_metas(_topic, %{joins: joins, leaves: leaves}, presences, state) do
    for {id, _meta} <- joins, do: notify({:join, String.to_integer(id)})

    for {id, _meta} <- leaves, not Map.has_key?(presences, id) do
      notify({:leave, String.to_integer(id)})
    end

    {:ok, state}
  end

  defp notify(payload) do
    Phoenix.PubSub.local_broadcast(ChatApp.PubSub, @proxy_topic, {:presence, payload})
  end
end
```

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
liveness is ephemeral (the tracker is). A `RoomServer` would add a single point of
failure and serialise every message through one mailbox for no gain.

A GenServer earns its place when state is **ephemeral, mutable, and needs a timer
or a serialisation point**: per-user rate limiting, typing indicators with a TTL,
an in-memory cache of the last N messages for a hot room.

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
create index(:messages, [:inserted_at, :id])   # compound — the recent query
create unique_index(:users, ["lower(name)"], name: :users_lower_name_index)
```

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
| ephemeral mutable state with a timer | `GenServer` — not needed in this app |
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
  {:ok, view_a, _} = conn |> join_as("alice") |> live(~p"/chat")
  {:ok, view_b, _} = build_conn() |> join_as("bob") |> live(~p"/chat")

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
