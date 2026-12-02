# Build plan — Elixir real-time chat take-home

**Stack:** Elixir + Phoenix 1.8 (LiveView 1.1) + Ecto + Postgres
**App name used throughout:** `chat_app` / `ChatApp` / `ChatAppWeb` (single find-replace if you want something else)
**Estimated effort:** 6–8 focused hours across 14 commits

---

## 0. What is actually being assessed

The brief says "functionality, correctness, and design clarity, not aesthetics", and names OTP explicitly. Decoding that into things a reviewer will look for:

| Signal they want | How this plan shows it |
|---|---|
| Understands OTP | Presence/Tracker + PubSub + per-connection LiveView processes; **and an explicit written argument for why no GenServer is needed here** |
| Understands persistence vs ephemeral state | Messages in Postgres, presence in a CRDT. No `last_seen` column, no cleanup job |
| Reactive UI done properly | PubSub fan-out + LiveView streams + presence diffs. Zero polling |
| Design clarity | Two thin contexts, schemas private, one module owns each PubSub topic |
| Correctness | Find-or-create race, multi-tab presence, deterministic message ordering, no N+1 |
| Judgement | Deliberately *not* over-structuring a 2-table app, and saying so |

The last row is worth as much as the rest. A reviewer who sees a 9-layer hexagonal architecture over two tables reads that as poor judgement. See `PRINCIPLES.md` §0.

---

## 1. Scope decisions (lock these before writing code)

1. **One global room.** No room list, no DMs. A `Rooms` context would be purely additive later; don't add a speculative `room_id` column now.
2. **Identity = session cookie.** Enter name → find-or-create user → `user_id` in the Plug session. Survives refresh and reconnect.
3. **Online = at least one live connection to the chat room.** Someone sitting on the lobby page is *not* online. Two tabs = one online user.
4. **Presence is never persisted.** Restart the server and everybody is offline. This is correct, not a gap — document it.
5. **Last 50 messages on load.** No infinite scroll.
6. **Known, accepted hole:** with no auth, typing an existing name impersonates that user. Call this out loudly in the README as a direct consequence of "no authentication required", with the mitigation named and scoped out.

---

## 2. Architecture

### Contexts

```
ChatApp.Accounts   — who exists            (Postgres)
ChatApp.Chat       — what was said         (Postgres + PubSub)
ChatApp.Presence   — who is here right now (Phoenix.Tracker CRDT, no DB)
```

Three bounded contexts, no cross-context schema access. The web layer calls all three and composes.

### File layout

```
lib/chat_app/
  accounts.ex                    # public API — defdelegate only
  accounts/
    schema/user.ex
    repository.ex                # every Repo.* call for this context
    actions/find_or_create_user.ex   # find-or-create + unique-race handling

  chat.ex                        # public API — defdelegate only
  chat/
    schema/message.ex
    repository.ex
    events.ex                    # owns the topic string + payload shapes
    actions/post_message.ex      # insert -> preload author -> broadcast

  presence.ex                    # use Phoenix.Presence + init/1 + handle_metas/4
  presence/roster.ex             # PURE: merge(users, online_user_ids) -> entries

lib/chat_app_web/
  router.ex
  user_session.ex                # plug + on_mount hook: fetch/require current user
  controllers/session_controller.ex   # POST /join, DELETE /leave
  live/lobby_live.ex             # "/"      all users + status + join form
  live/chat_live.ex              # "/chat"  messages + roster + composer
  components/chat_components.ex  # <.roster>, <.message_bubble>, <.status_dot>
```

**Why `ChatApp.Presence` and not the generator's `ChatAppWeb.Presence`:** online/offline is in the functional requirements, so it is domain state, not transport state. Putting it in `lib/chat_app/` keeps the web layer free of domain ownership. Worth one line in the README — a deliberate, explained deviation from convention reads better than silently following it.

### Where "decorate users with their status" lives

This is the one genuine cross-domain question, and the trap is writing an `Analytics`-style module that aliases both `User` and the presence map.

Instead:

```elixir
# lib/chat_app/presence/roster.ex — pure, no DB, no schema aliases
def build(users, %MapSet{} = online_user_ids) do
  users
  |> Enum.map(fn user ->
    %{
      id: user.id,
      name: user.name,
      status: if(MapSet.member?(online_user_ids, user.id), do: :online, else: :offline)
    }
  end)
  |> Enum.sort_by(&{&1.status != :online, String.downcase(&1.name)})
end
```

It takes a list of maps and a `MapSet` of ids and returns plain maps. It aliases nothing, touches no `Repo`, and unit-tests in microseconds. The LiveView calls `Accounts.list_users/0` and `Presence.online_ids/0` and hands both to it.

Driven by the user list rather than the online set, so it composes with a bounded `list_users/1`: an online user outside that page is simply absent instead of a half-populated entry.

### Presence → LiveView: use `handle_metas/4`, not raw diffs

The naive approach is for every LiveView to subscribe to the presence topic and call `Presence.list/1` on each `presence_diff`. The Phoenix docs flag the cost: each LiveView process then holds the full presence map in its own heap.

Better, and the pattern the docs themselves recommend for LiveView:

1. `ChatApp.Presence` implements the optional `init/1` and `handle_metas/4` callbacks.
2. `handle_metas/4` walks `joins`/`leaves` and `Phoenix.PubSub.local_broadcast/3`s small messages — `{:presence, {:join, user_id}}` / `{:presence, {:leave, user_id}}` — on a proxy topic.
3. Each LiveView subscribes to the proxy topic and keeps **only a `MapSet` of online user ids**.

Two traps here that only show up at runtime: the tracked topic must not be the topic `Chat` publishes on, and a leave must be ignored while the user still has another connection. Both are explained with the shipped code in `PRINCIPLES.md` §5 — read it before writing a LiveView that subscribes to either.

`local_broadcast` is right here, not `broadcast`: the tracker on every node receives the same diff, so each node broadcasts to its own subscribers. Keep `handle_metas/4` cheap — it runs inside a tracker shard process; id extraction and a broadcast only.

*Time-pressure fallback:* subscribe to the presence topic directly and recompute from `Presence.list/1` on each diff. Works, costs more memory per connection. If you take the fallback, say so in the README and say why — a named trade-off beats an unexplained one.

### Message flow — one path, not two

```
ChatLive  --phx-submit-->  Chat.post_message(user_id, body)
                             |-> Repository.create_message       (Postgres)
                             |-> Repository.preload_author       (no N+1 on render)
                             '-> Events.broadcast_message_created
                                   |
                PubSub "chat:lobby" fan-out to every subscribed LiveView
                                   |
                     handle_info({:message_created, msg}) -> stream_insert(at: -1)
```

The sender does **not** optimistically insert locally. It broadcasts and receives its own message back through `handle_info`. One rendering path for everyone, and if the broadcast is broken the author sees it immediately instead of it only failing for other people. Round-trip cost is sub-millisecond.

### Supervision tree (goes in the README verbatim)

```
ChatApp.Supervisor
├── ChatApp.Repo                    DB connection pool
├── Phoenix.PubSub (ChatApp.PubSub) node-local + distributed fan-out
├── ChatApp.Presence                Phoenix.Tracker shards (CRDT, heartbeats)
├── ChatAppWeb.Telemetry
└── ChatAppWeb.Endpoint
    └── one LiveView process per connected browser tab
```

### Why there is no GenServer — write this paragraph

> Chat state has two parts and neither wants a GenServer. Messages are durable, so Postgres is the source of truth and PubSub is enough to notify. Liveness is ephemeral and node-local, so `Phoenix.Tracker` — a CRDT that monitors tracked pids and replicates by heartbeat — already solves it, including cleanup when a tab dies. A `RoomServer` GenServer would add a single point of failure and serialise every message through one mailbox while buying nothing.
>
> A GenServer *would* be right for: per-user rate limiting, typing indicators with TTL (state that is ephemeral, mutable, and needs a timer), or an in-memory cache of the last N messages to spare Postgres on a hot room.

Resisting the obvious-looking abstraction, with the boundary stated, is the OTP answer they are looking for.

---

## 3. Data model

```elixir
# users
field :name, :string           # trimmed, 1..30 chars, display case preserved
timestamps(type: :utc_datetime_usec)

create unique_index(:users, ["lower(name)"], name: :users_lower_name_index)

# messages
field :body, :string           # :text column, trimmed, 1..2000 chars
belongs_to :user, ChatApp.Accounts.Schema.User   # on_delete: :restrict
timestamps(type: :utc_datetime_usec)

create index(:messages, [:user_id])
create index(:messages, [:inserted_at, :id])
```

Three details worth their line of justification:

- **`utc_datetime_usec`.** Default second-granularity timestamps make fast consecutive messages tie, and the ordering flickers between page loads. Order by `[asc: inserted_at, asc: id]` for a total order regardless.
- **Unique index on `lower(name)`.** Case-insensitive uniqueness without needing the `citext` extension. "Divij" and "divij" are the same person; the first spelling is kept for display.
- **`on_delete: :restrict`.** Users are never deleted here. `:delete_all` would quietly destroy chat history — the stricter default is right until a product decision says otherwise.

### The find-or-create race

Two visitors submit the same new name in the same millisecond: both `get_by` return `nil`, both insert, one hits the unique index.

```elixir
# accounts/actions/find_or_create_user.ex
def run(name) when is_binary(name) do
  name = String.trim(name)

  case Repository.get_user_by_name(name) do
    {:ok, user} -> {:ok, user}
    {:error, :not_found} -> create(name)
  end
end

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

This sequences two repository calls and branches on the first result, so by the layering rules it is an action, not a repository function. (`Repo.insert(on_conflict: :nothing)` + re-fetch is the alternative; the explicit version reads better and makes the race visible to a reviewer.) Test it with `Task.async_stream` and the sandbox in shared mode.

Note the constraint check scans the errors rather than matching a literal `[name: {_, [constraint: :unique, _]}]`. The literal pattern happens to work when the unique violation is the only error, but it silently stops matching the moment a changeset carries a second error or Ecto changes the order of the opts — and the failure mode is returning a changeset to a user who should simply have been handed the winner's row.

---

## 4. The join flow — the one non-obvious plumbing problem

A LiveView cannot write to the Plug session. So the name form has to reach a controller.

**Route table**

```
GET    /         LobbyLive    all users + status + join form
POST   /join     SessionController.create    find-or-create, put_session, redirect
GET    /chat     ChatLive     live_session with on_mount: :require_joined
DELETE /leave    SessionController.delete    clear_session, redirect to "/"
```

**Recommended implementation (what `phx.gen.auth` does for login):** `LobbyLive` owns the form with `phx-submit="join"` for live validation, and on a valid changeset sets `@trigger_submit` on a form carrying `action={~p"/join"}` and `phx-trigger-action={@trigger_submit}`. The browser then does a real POST, the controller writes the session, and redirects to `/chat`. You get live validation *and* a real cookie.

**Minimum viable version:** a plain `<form action={~p"/join"} method="post">` inside the LiveView with a CSRF token, validating server-side in the controller and redirecting back with a flash on error. Less polished, equally correct. Start here if time is tight.

`ChatAppWeb.UserSession` holds both halves — a `fetch_current_user` plug for controllers and an `on_mount(:require_joined, ...)` hook that reads `session["user_id"]`, assigns `current_user`, and `redirect`s to `/` when it is missing or stale.

Both `/` and `/chat` are LiveViews, so the lobby's user list updates live too — someone joining while you are still on the landing page appears immediately.

---

## 5. Commit plan

Fourteen commits, each one compiling and green. This *is* the "show your work" deliverable, so no `git init && git add .` at the end.

| # | Commit message | Contents |
|---|---|---|
| 1 | `chore: scaffold phoenix app with postgres` | `mix phx.new chat_app`, `docker-compose.yml`, `.tool-versions`, green `mix test` |
| 2 | `docs: add design principles and build plan` | `PRINCIPLES.md`, `PLAN.md`, README skeleton |
| 3 | `feat(accounts): user schema and migration` | schema, changeset, `lower(name)` unique index |
| 4 | `feat(accounts): repository and context api` | `repository.ex`, `accounts.ex`, tests for CRUD + validation |
| 5 | `feat(accounts): find-or-create user action` | `actions/find_or_create_user.ex`, case-insensitivity test, concurrent-join test |
| 6 | `feat(chat): message schema, repository, context` | schema, migration, indexes, `list_recent/1` ordering + limit tests |
| 7 | `feat(chat): pubsub events module and post message action` | `chat/events.ex` owning topic + payloads, `subscribe/0`, `post_message` action |
| 8 | `feat(presence): tracker with handle_metas proxy` | `presence.ex`, supervision tree wiring, `online_ids/0` |
| 9 | `feat(presence): pure roster merge` | `presence/roster.ex` + fast unit tests |
| 10 | `feat(web): session controller and join flow` | router, `user_session.ex`, `session_controller.ex`, controller tests |
| 11 | `feat(web): lobby liveview with live roster` | `/` user list + status + join form |
| 12 | `feat(web): chat liveview with streams and presence` | `/chat`, message stream, composer, roster sidebar |
| 13 | `test(web): multi-client broadcast and presence tests` | two `live/1` sessions proving fan-out and join/leave |
| 14 | `docs: readme — setup, assumptions, architecture` | the real README, final `mix format`, `mix credo` clean |

Treat the table as the feature spine, not a transcript. `chore:`, `style:` and `docs:` commits land between these as tooling is added and as a document is found to disagree with the code — correcting the document in its own commit is the point, since the next feature is written from it.

Keep a short `docs/JOURNAL.md` with dated entries as you go — decisions taken, alternatives rejected, anything you got wrong and fixed. Two or three sentences per entry. It directly answers "show how you arrived at the final product" in a way a diff cannot.

---

## 6. Test plan

| File | What it proves |
|---|---|
| `test/chat_app/accounts_test.exs` | create/validate; join is idempotent; join is case-insensitive; blank and 31-char names rejected; concurrent join yields exactly one user |
| `test/chat_app/chat_test.exs` | body validation (blank, whitespace-only, over-length); `list_recent/1` returns oldest→newest and respects the limit; author is preloaded (assert not `%Ecto.Association.NotLoaded{}`) |
| `test/chat_app/presence/roster_test.exs` | pure merge: all offline, mixed, online-first then alphabetical sort; an online id with no user is ignored; only `:id`, `:name`, `:status` survive. No DB, `async: true` |
| `test/chat_app/presence_test.exs` | tracker: tracking puts a user online, a lost connection takes them offline, two tabs collapse and survive one closing, and presence diffs stay off the chat topic. Real spawned process per tab, `async: false` |
| `test/chat_app_web/controllers/session_controller_test.exs` | `POST /join` sets `:user_id` and redirects; an existing or differently-cased name reuses that user; a blank or over-long name redirects with a flash and writes no session; `DELETE /leave` clears |
| `test/chat_app_web/user_session_test.exs` | the plug assigns `current_user` or `nil`, a stale id counting as nil; the `on_mount` hook continues when joined and halts to `/` with a flash when not |
| `test/chat_app_web/live/chat_live_test.exs` | **the one that matters:** two sessions, A sends, assert it renders in B. B joins → A's roster shows B online. B's process exits → A shows B offline |

**Sandbox gotcha to plan for:** PubSub and Presence cross process boundaries, so a LiveView test with two clients needs `Ecto.Adapters.SQL.Sandbox.mode(ChatApp.Repo, {:shared, self()})` and `async: false`, or explicit `Sandbox.allow/3`. Getting this wrong produces `DBConnection.OwnershipError` and is the single most common place these take-homes fall over. Fix it in `DataCase`/`ConnCase` once.

For presence-leave assertions, `assert_receive` on the proxy message is enough and no polling helper is needed: a local track or an exit runs the diff synchronously inside the tracker shard, so only a couple of message hops separate the cause from the notification. The 1500ms `broadcast_period` governs replication *between* nodes, which a single-node test never waits on. Close a tab with `Process.monitor/1` and a `:DOWN` assertion rather than a sleep.

---

## 7. README outline (the graded artifact)

1. **What it does** — three bullets, one screenshot or an asciinema cast.
2. **Setup** — `.tool-versions` (Elixir/OTP/Node versions), `docker compose up -d` for Postgres, `mix setup`, `mix phx.server`, `mix test`. Must work from a cold clone with no edits.
3. **Assumptions** — the numbered list from §1 plus: plain text only (HEEx escapes by default, so no XSS); UTC display; no rate limiting; no edit/delete; cluster-safe design but no `libcluster` configured.
4. **Architecture** — the context diagram, the file layout, the supervision tree, the message-flow diagram.
5. **Design decisions** — presence as a CRDT rather than a DB column; broadcast-to-self rather than optimistic insert; `handle_metas` proxy rather than per-LiveView presence maps; the `lower(name)` index; **why no GenServer**; and why the structure is deliberately two thin contexts rather than full layering (link `PRINCIPLES.md` §0).
6. **Testing** — how to run, what is covered, what is not.
7. **What I'd do next** — rooms, message pagination, auth + impersonation fix, rate limiting, typing indicators, `libcluster` + a clustered presence demo, OpenTelemetry.
8. **AI usage** — point at `PRINCIPLES.md`, `CLAUDE.md`, and `docs/PROMPTS.md`. The brief encourages submitting your AI instruction files; a principles file that the code visibly obeys is the strongest version of that.

---

## 8. Suggested session order

| Session | Work | Commits |
|---|---|---|
| 1 (~1h) | Scaffold, Postgres, docs committed up front | 1–2 |
| 2 (~2h) | Both contexts end to end with tests, no web layer | 3–7 |
| 3 (~1.5h) | Presence + roster, tested in isolation before any UI | 8–9 |
| 4 (~2h) | Join flow, both LiveViews, minimal styling | 10–12 |
| 5 (~1.5h) | Multi-client tests, README, journal, format/credo pass | 13–14 |

Build the contexts before the UI. It keeps the LiveViews thin by construction, and if you run out of time you have a tested domain rather than a pretty shell.

---

## 9. Things that will bite you

- **Presence `track` in `mount`** must be guarded by `if connected?(socket)`, or you track the dead first-render process.
- **Presence key must be the user id as a string**, not the pid. Keying per connection breaks multi-tab collapsing.
- **`stream_insert(..., at: -1)`** to append; omitting `at:` prepends.
- **Streams and `:key` don't mix.** `:key` is for `:for` over plain assigns (the roster). Streams track DOM ids themselves.
- **CSRF token** is required on a plain form inside a LiveView.
- **`mix format` and `mix credo`** before the final commit. Unformatted Elixir in a take-home is a free deduction.
