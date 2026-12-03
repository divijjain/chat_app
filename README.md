# chat_app

A real-time group chat in Elixir, Phoenix LiveView and Postgres. Pick a name,
join one shared room, see who is online as it happens.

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
indicators. The design is cluster-safe (PubSub and the presence CRDT both
replicate), but no `libcluster` is configured.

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
  chat/schema/{message,author}.ex Author is a read projection: id + name
  chat/repository.ex              every Repo.* call for Chat
  chat/events.ex                  owns the topic string and payload shapes
  chat/actions/post_message.ex    insert -> preload author -> broadcast

  presence.ex                     Phoenix.Presence + init/1 + handle_metas/4
  presence/roster.ex              pure: merge(users, online ids) -> entries

lib/chat_app_web/
  user_session.ex                 plug + on_mount — the only reader of identity
  roster_assigns.ex               roster plumbing shared by both pages
  controllers/session_controller.ex   POST /join, DELETE /leave
  live/lobby_live.ex              "/"      everyone, their status, the join form
  live/chat_live.ex               "/chat"  messages, composer, roster
  components/chat_components.ex   <.roster>, <.message_bubble>, <.status_dot>
```

Supervised: `Telemetry`, `Repo`, `DNSCluster`, `Phoenix.PubSub`, `Presence`
(tracker shards), `Endpoint`, plus one LiveView process per connected tab.

A LiveView cannot write the Plug session — the only reason a controller exists
in an otherwise LiveView-only app. The lobby form validates live, then
`phx-trigger-action` hands it to the browser for a real POST so the cookie gets
written.

**Message flow, send to render:**

```
ChatLive --phx-submit--> Chat.post_message(user_id, body)
                           ├─ Repository.create_message     (Postgres)
                           ├─ Repository.with_author        (no N+1 on render)
                           └─ Events.broadcast_message_created
                                 │
              PubSub "chat:lobby" fan-out to every subscribed LiveView
                                 │
                   handle_info({:message_created, msg}) -> stream_insert(at: -1)
```

The sender doesn't insert locally. It broadcasts and receives its own message
back like everyone else: one rendering path for every client, and a broken
broadcast fails loudly for the author instead of silently for everyone else.

---

## 4. Design

Domain-driven in the parts that earn it; argued in full in
[`PRINCIPLES.md`](PRINCIPLES.md).

**Bounded contexts, not layers.** Each context is a module of `defdelegate`s
with its schemas, queries and invariants behind it. Two thin contexts rather
than symmetrical layers over two tables — structure is a cost paid for clarity,
and nine layers over two tables buys the opposite.

**Actions only where something is coordinated.** Two exist: the find-or-create
race, and insert→preload→broadcast. Everything else is a repository call plus a
delegate. No action per CRUD verb.

**One repository per context holds every `Repo` call,** so a domain's
persistence story is readable in one file and queries never leak into LiveViews.

**Pure modules where logic has no side effects.** `Presence.Roster` merges a
user list with a set of online ids — testable with no database and no process.

**Presence is domain state, not a web concern.** It lives in `lib/chat_app/`,
against the generator's convention, because online/offline is in the
requirements. A convention deviated from with a stated reason is fine; silently
is not. (So don't run `mix phx.gen.presence` — conflicting second module.)

**No GenServer, deliberately.** Messages are durable, so Postgres is the source
of truth and PubSub only has to notify. Liveness is ephemeral and node-local, so
`Phoenix.Tracker` — a CRDT that monitors the pids it tracks — already handles it,
cleanup on a dead tab included. A `RoomServer` would add a single point of
failure and serialise every message through one mailbox while buying nothing.
One *would* be right for rate limiting or typing indicators with a TTL.

**Invariants sit where they can be enforced.** Case-insensitive identity is a
unique index on `lower(name)`, not an application check that races. The message
FK is `on_delete: :restrict`, so history can't be silently destroyed the day
users become deletable.

**Two presence details found by reading the dependency, not the guides.**
Phoenix broadcasts `presence_diff` to the tracked topic unconditionally, so
`handle_metas/4` *adds* a notification rather than replacing one — the tracked
topic must differ from the one `Chat` publishes on. And the diff reports one
leave per *connection*, which is what collapses two tabs into one online user.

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
