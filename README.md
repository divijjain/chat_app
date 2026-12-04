# chat_app

A real-time group chat in Elixir, Phoenix LiveView and Postgres. Pick a name,
join one shared room, see who is online as it happens.

![Three users joining, chatting and leaving, side by side](docs/images/demo.gif)

Three browsers, unedited: Divij, Alice and Carol join one at a time and each
arrival turns green in the others' rosters; they talk, and each panel renders
its own messages on the right; then Carol leaves and goes grey everywhere. No
refreshes. ([full resolution](docs/images/demo.mp4))

| The lobby | The room |
|---|---|
| ![The lobby: the join form and everyone who exists](docs/images/lobby.jpg) | ![The room: messages, the composer and the roster](docs/images/room.jpg) |

---

## 1. Requirements

- **One shared room, no signup.** Submit a display name and you are in.
- **Messages are durable.** Persisted to Postgres; the last 50 replay on load.
- **Presence is live.** Everyone is listed with an online/offline dot that
  changes the moment a tab opens or closes. No polling anywhere.

Scope locked before any code was written:

| Decision | Consequence |
|---|---|
| One global room | No `room_id` column; a `Rooms` context stays purely additive |
| Identity is a session cookie | Survives refresh and reconnect; no password |
| Online = a live connection **to the room** | The lobby doesn't count; two tabs are one online user |
| Presence is never persisted | Restart and everyone is offline — correct, not missing |
| Last 50 messages | No pagination |
| Plain text, UTC | HEEx escapes interpolation, so bodies need no sanitising |

Out of scope: auth, rate limiting, edit/delete, read receipts, typing
indicators. The design is cluster-safe — PubSub and the presence CRDT both
replicate across nodes — but running it clustered is not part of this exercise.

**Known hole.** With no auth, typing a name somebody already used makes you that
user. Stated rather than hidden, because the fix isn't a patch to this design —
it needs real credentials, and nothing else here would change.

---

## 2. Setup

Needs Elixir/OTP as pinned in [`.tool-versions`](.tool-versions) and Docker for
Postgres. No npm step — Phoenix 1.8 runs `tailwind` and `esbuild` as standalone
binaries.

```sh
docker compose up -d     # postgres:16-alpine on localhost:5432
mix setup                # deps.get + ecto.create + ecto.migrate + assets
mix phx.server           # http://localhost:4000

mix test                 # creates and migrates the test database itself
mix precommit            # warnings-as-errors, deps.unlock, format, credo, test
```

Compose credentials match [`config/dev.exs`](config/dev.exs) and
[`config/test.exs`](config/test.exs), so a cold clone needs no edits. Open two
windows under two names to see the point of the exercise.

---

## 3. Architecture

Three bounded contexts. Nothing outside a context touches its schemas.

| Context | Owns | Storage |
|---|---|---|
| `ChatApp.Accounts` | who exists | Postgres |
| `ChatApp.Chat` | what was said | Postgres + PubSub |
| `ChatApp.Presence` | who is here right now | `Phoenix.Tracker` CRDT — no DB |

```
lib/chat_app/
  accounts.ex                     public API — defdelegate only
  accounts/schema/user.ex         private to the context
  accounts/repository.ex          every Repo.* call for Accounts
  accounts/actions/find_or_create_user.ex   find-or-create + race recovery

  chat.ex                         public API — defdelegate only
  chat/schema/{message,author,room}.ex  Author is a read projection: id + name
  chat/repository.ex              every Repo.* call for Chat
  chat/cache.ex                   every :ets.* call for Chat — 50 per room
  chat/cache/owner.ex             owns the ETS table, outlives every room
  chat/events.ex                  owns the topic strings and payload shapes
  chat/fanout.ex                  one GenServer per active room
  chat/actions/post_message.ex    insert -> attach author -> enqueue
  chat/actions/list_recent_messages.ex  the cache, falling back to Postgres

  presence.ex                     Phoenix.Presence + init/1 + handle_metas/4
  presence/roster.ex              pure: merge(users, online ids) -> entries

lib/chat_app_web/
  user_session.ex                 plug + on_mount — the only reader of identity
  roster_assigns.ex               roster plumbing shared by both pages
  controllers/session_controller.ex   POST /join, DELETE /leave
  controllers/room_controller.ex  GET /chat — redirects the pre-rooms URL
  live/lobby_live.ex              "/"             everyone, status, join form
  live/rooms_live.ex              "/rooms"        the index, with live counts
  live/chat_live.ex               "/rooms/:id"    messages, composer, roster
  components/chat_components.ex   <.roster>, <.message_bubble>, <.status_dot>
```

A LiveView cannot write the Plug session — the only reason a controller exists
in an otherwise LiveView-only app. The lobby form validates live, then
`phx-trigger-action` hands it to the browser for a real POST so the cookie gets
written.

### OTP: how chat and presence talk

Supervised: `Telemetry`, `Repo`, `Phoenix.PubSub`, `Presence` (tracker shards),
`Chat.Registry`, `Chat.Cache.Owner`, `Chat.RoomSupervisor`, `Endpoint` — plus one
LiveView process **per connection, not per user**. That gap is the whole presence
design.

Rooms are not in that list because they are not static: one `Chat.Fanout` is
started per *active* room under `Chat.RoomSupervisor` and stops itself once the
room falls idle. `Cache.Owner` is static precisely because they are not — an ETS
table dies with its creator, so the table has to outlive the rooms writing rows
into it.

```
   Divij, tab 1     Divij, tab 2      Alice, tab 1
        │                │                 │
   ┌────┴─────┐    ┌─────┴────┐     ┌──────┴───┐
   │ ChatLive │    │ ChatLive │     │ ChatLive │    3 processes
   │  room 7  │    │  room 7  │     │  room 7  │
   └────┬─────┘    └─────┬────┘     └──────┬───┘
        └────────────────┼─────────────────┘
                         │
                 Phoenix.PubSub bus
          ┌──────────────┴──────────────┐
   "chat:room:7"                   Tracker CRDT
   fan-out per CONNECTION          keyed per USER, per topic
   -> 3 deliveries                 -> Divij [meta, meta], Alice [meta]
                                   -> roster shows 2 dots
```

Only room 7's subscribers are touched. That is what makes rooms the cheapest
scaling lever in the app: every fan-out cost scales with subscribers on one
topic, so splitting people across rooms divides the work without any of the
ordering care that hash-sharding one topic would need.

Chat and presence share nothing but the bus: different state, different topics,
different delivery scope.

| Topic | Published by | Delivery | Subscribed by |
|---|---|---|---|
| `chat:room:<id>` | that room's `Chat.Fanout`, via `Chat.Events` | `broadcast` — cluster-wide, batched | ChatLive |
| `presence:lobby` | the tracker, automatically | cluster-wide | **nobody** |
| `presence:lobby:clients` | `Presence.handle_metas/4` | `local_broadcast` — node-local | ChatLive + LobbyLive |
| `presence:room:<id>` | the tracker, automatically | cluster-wide | **nobody** |
| `presence:room:<id>:clients` | `Presence.handle_metas/4` | `local_broadcast` — node-local | ChatLive + RoomsLive |

The middle row is why there are three topics and not two. Phoenix publishes
`presence_diff` to the tracked topic whether or not you implement
`handle_metas/4`, so the tracked topic must not be the one `Chat` uses —
otherwise every ChatLive receives a message it has no clause for. And
`handle_metas/4` runs on every node against its own replica, so it broadcasts
locally; cluster-wide would deliver each join once per node.

**Sending a message:**

```
ChatLive --phx-submit--> Chat.post_message(room_id, current_user, body)
                           ├─ Repository.create_message     (Postgres, 1 query)
                           ├─ Message.put_author            (in memory, no query)
                           ├─ Fanout.ensure_started         (idempotent)
                           └─ Fanout.enqueue                (a cast — never blocks)
                                 │
                 that room's Fanout: idle? broadcast now, open a window.
                 mid-window? buffer, and go out with the next flush.
                                 │
                           ├─ Cache.put      (this room's ETS row)
                           └─ Events.broadcast_messages_created
                                 │
            PubSub "chat:room:<id>" fan-out to that room's subscribers
                                 │
                handle_info({:messages_created, msgs}) -> stream_insert(at: -1)
```

`ensure_started` is not optional: `enqueue/2` is a cast, and a cast to a room
that is not running goes nowhere. `mount` calls it too, so the first person to
*read* a quiet room warms its window rather than leaving every later mount to
query.

One broadcast per window rather than per message, so the sender pays a single
`cast` instead of one `send/2` per person in the room.

The sender doesn't insert locally. It broadcasts and receives its own message
back like everyone else: one rendering path for every client, and a broken
broadcast fails loudly for the author instead of silently for everyone else.

**Opening or closing a tab:**

```
ChatLive mount --> Presence.track_room(room_id, user)   who is in this room
              └--> Presence.track_user(user)             who is online at all
                          │                       the lobby only reads
                   Tracker: {user_id => metas}, monitors the pid
                          │
                          └─> handle_metas/4 --> local_broadcast
                                 join  -> always
                                 leave -> only if no metas remain for that id
                                            │
                        ChatLive + LobbyLive handle_info({:presence, event})
                                            │
                     RosterAssigns.apply_presence -> Roster.build -> re-render
```

Two things fall out of this. A tab that dies — crash, closed laptop, lost
network — needs no cleanup code, because the tracker monitors the pid and the
`DOWN` fires the leave. And two tabs collapse into one online user, because the
leave branch checks for remaining metas before notifying anyone.

---

## 4. Design

Domain-driven in the parts that earn it; argued in full in
[`PRINCIPLES.md`](PRINCIPLES.md).

**Bounded contexts, not layers.** Each context is a module of `defdelegate`s
with its schemas, queries and invariants behind it. Two thin contexts rather
than symmetrical layers over two tables — structure is a cost paid for clarity,
and nine layers over two tables buys the opposite.

**Actions only where something is coordinated.** One test decides: *does this
need the result of one call to pick the next, or have a side effect beyond the
write?* Yes → an action; no → a repository function plus a delegate. Three of the
public functions qualify. `find_or_create_user/1` branches on a lookup,
then on the insert failing the unique index when another connection claimed the
name first — re-read, don't error. `post_message/3` must attach the author and
start the room before announcing, and must announce nothing if the insert failed.
`list_recent_messages/2` picks between two stores, reading Postgres only when the
cache misses. The rest are single queries. `Presence` has no actions at all.

Side effects alone don't earn one: `subscribe/1` and the broadcast itself live
in `events.ex`, which owns the topic and knows *how* to publish; `fanout.ex`
decides *when* to publish. The action decides neither — it sequences. An action
is a sequencer, not a wrapper per CRUD verb.

**One repository per context holds every `Repo` call,** so a domain's
persistence story is readable in one file and queries never leak into LiveViews.

**Pure modules where logic has no side effects.** `Presence.Roster` merges a
user list with a set of online ids — testable with no database and no process.

**Presence is domain state, not a web concern.** It lives in `lib/chat_app/`,
against the generator's convention, because online/offline is in the
requirements. A convention deviated from with a stated reason is fine; silently
is not. (So don't run `mix phx.gen.presence` — conflicting second module.)

**One GenServer per room, and it is not the room.** Messages are durable, so
Postgres is the source of truth; liveness is ephemeral and node-local, so
`Phoenix.Tracker` — a CRDT that monitors the pids it tracks — already handles it,
cleanup on a dead tab included. Neither needs a process, and a `RoomServer`
*holding* a room would be wrong at any scale.

`Chat.Fanout` exists for the one thing neither covers: fan-out cost. There is one
per *active* room, started on demand and stopped once the room falls idle, so a
crash costs one room rather than the application, and an unvisited room costs
nothing at all.
`Phoenix.PubSub.broadcast/3` dispatches in the **calling** process, so
broadcasting from the sender's own LiveView costs one `send/2` per subscriber,
performed serially inside whichever client pressed Enter — and every subscriber
one render-and-diff per message, which is quadratic in the number of people
present. The `Fanout` batches: the first message after an idle window goes out at
once, and arrivals during the cooldown that follows go out together when it
closes. A quiet room pays no added latency; a busy one pays at most one window,
and the broadcast rate becomes a function of the window instead of the message
rate. It also owns a 50-message ETS cache, so `mount` renders the backlog without
a query — which protects the write path as much as the read one, since reads and
writes share one pool and a connect storm is what starves inserts.

It is one process, and that has a measured ceiling: batching cuts the cost of a
delivery from ~1.2µs to ~0.32µs, so one `Fanout` clears ~3M deliveries/s — at 10k
subscribers, ~300 msg/s. Past that the answer is to shard the topic, not to widen
the window, since the window does not change how many bytes get copied. The full
argument, the numbers and the single point of failure it is are in
[`PRINCIPLES.md` §5 — when a GenServer is the right answer](PRINCIPLES.md#when-a-genserver-is-the-right-answer).

**Invariants sit where they can be enforced.** Case-insensitive identity is a
unique index on `lower(name)`, not an application check that races. The message
FK is `on_delete: :restrict`, so history can't be silently destroyed the day
users become deletable.

**The two presence details in §3 came from reading the dependency, not the
guides.** That `handle_metas/4` adds a notification rather than replacing one,
and that the diff reports one leave per *connection*, are both load-bearing and
neither is in the documentation — the first dictates the three-topic layout, the
second is what collapses two tabs into one online user.

---

## 5. Database schema

```mermaid
erDiagram
    users ||--o{ messages : wrote
    users {
        bigserial id PK
        varchar255 name "NOT NULL, unique on lower(name)"
        timestamp inserted_at "usec precision"
        timestamp updated_at
    }
    messages {
        bigserial id PK
        text body "NOT NULL"
        bigint user_id FK "NOT NULL, ON DELETE RESTRICT"
        timestamp inserted_at "indexed with id"
        timestamp updated_at
    }
```

- **`body` is `text`**, so the database imposes no practical ceiling. The real
  limit is `validate_length(:body, min: 1, max: 2000)` in the changeset,
  counted in graphemes.
- **`users_lower_name_index`** is a unique *expression* index — case-insensitive
  identity with no `citext` extension, so the migration runs on any Postgres.
  "Divij" and "divij" are one person; the first spelling is kept for display.
- **`messages (inserted_at, id)`** serves the only read path. Microsecond
  timestamps plus the id tiebreak give fast consecutive messages a total order,
  and `ORDER BY inserted_at DESC, id DESC LIMIT 50` runs as a backward index
  scan. Keyset pagination later needs no migration.
- **`messages (user_id)`** is unused by application queries and still correct:
  the `RESTRICT` foreign key scans it whenever a user delete is attempted.

---

## 6. Testing

```sh
mix test                 # 151 tests
mix test test/chat_app   # contexts and pure modules
```

| Area | What it proves |
|---|---|
| `accounts_test`, `schema/user_test` | validation; find-or-create is idempotent and case-insensitive; concurrent joins yield exactly one user |
| `chat_test`, `schema/{message,author}_test` | body validation; ordering, limit, preloaded author |
| `presence/roster_test` | the pure merge: sort, an online id with no user, and that only `:id`, `:name`, `:status` survive |
| `presence_test` | the tracker: join, leave on a lost connection, two tabs collapsing, diffs staying off the chat topic |
| `user_session_test`, `session_controller_test` | the plug, both hooks, a session naming a deleted user, and that a bad name writes none |
| `lobby_live_test`, `chat_live_test`, `roster_assigns_test` | each page on its own |
| `multi_client_test` | **the one that matters:** two live sessions, fan-out both ways, join and leave across clients, multi-tab at the UI level |

**The sandbox.** PubSub and presence cross process boundaries, so a two-client
test needs shared-mode ownership and cannot be `async`. `DataCase` and
`ConnCase` handle it with `Sandbox.start_owner!(shared: not tags[:async])`.
Getting it wrong raises `DBConnection.OwnershipError` inside a presence
callback, pointing nowhere near the cause.

**Waiting correctly.** `assert_receive` suffices when the asserting process is
the subscriber. A LiveView test watches a *third* process, and PubSub delivers
one send at a time, so receiving your own copy proves nothing about the view
having handled its own. Those go through `await_element/4` in
[`test/support/live_test_helpers.ex`](test/support/live_test_helpers.ex).

**Not covered:** client-side DOM behaviour. `LiveViewTest` asserts
server-rendered HTML, so a stale input value in the browser is invisible to it —
exactly the bug `.ClearOnSent` fixes, found by opening a browser.

---

## 7. AI usage

Built with AI assistance; the instruction files are part of the submission
rather than hidden.

- [`PRINCIPLES.md`](PRINCIPLES.md) — the principles the code is held to, written
  before the code and referenced on every module.
- [`AGENTS.md`](AGENTS.md) — framework-level working agreements, with
  `PRINCIPLES.md` winning where the two disagree.
- [`PLAN.md`](PLAN.md) — the build plan, including the commit sequence.
- [`docs/JOURNAL.md`](docs/JOURNAL.md) — dated entries as the work happened:
  decisions, rejected alternatives, things got wrong and fixed.

A principles file the code visibly obeys is the useful artifact. Documents
disagreeing with the code is treated as a defect — several commits exist only to
correct `PRINCIPLES.md` or `PLAN.md` once the implementation proved them wrong.
The git history is the other half: a sequence of commits rather than one
`git add .`, so the build order and the corrections are both readable.
