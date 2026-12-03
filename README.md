# chat_app

A real-time group chat built with Elixir, Phoenix LiveView and Postgres.
Pick a name, join one shared room, see who else is online as it happens.

---

## 1. What it does

- **One shared room.** Enter a display name and you are in. No signup, no password.
- **Messages are durable.** Everything said is persisted to Postgres and the last
  50 messages are replayed on load.
- **Presence is live.** Every user is listed with an online/offline dot that
  updates the moment someone opens or closes a tab. No polling anywhere.

| The lobby | The room |
|---|---|
| ![The lobby, showing the join form and everyone who exists](docs/images/lobby.jpg) | ![The room, showing messages, the composer and the roster](docs/images/room.jpg) |

---

## 2. Setup

Requires Elixir/OTP as pinned in [`.tool-versions`](.tool-versions)
(Erlang 29.0.3, Elixir 1.20.2-otp-29) and Docker for Postgres. There is no npm
step — Phoenix 1.8 runs `tailwind` and `esbuild` as standalone binaries.

```sh
docker compose up -d     # postgres:16-alpine on localhost:5432
mix setup                # deps.get + ecto.create + ecto.migrate + assets
mix phx.server           # http://localhost:4000
```

```sh
mix test                 # creates and migrates the test database itself
mix precommit            # compile --warnings-as-errors, deps.unlock, format, credo, test
```

The compose credentials match [`config/dev.exs`](config/dev.exs) and
[`config/test.exs`](config/test.exs), so a cold clone needs no edits. If you
already run Postgres on 5432 with a `postgres`/`postgres` superuser, skip
`docker compose` entirely. `docker compose down -v` throws the data away.

Open two browser windows to see the point of the exercise: join under two names
and watch messages and the roster update in both without a refresh.

---

## 3. Assumptions

Scope decisions, locked before any code was written:

1. **One global room.** No room list, no DMs. A `Rooms` context would be purely
   additive later, so there is no speculative `room_id` column now.
2. **Identity is a session cookie.** Submitting a name finds or creates a user
   and puts `user_id` in the Plug session. It survives refresh and reconnect.
3. **Online means at least one live connection to the chat room.** Sitting on
   the lobby page is not online. Two tabs count as one online user.
4. **Presence is never persisted.** Restart the server and everyone is offline.
   This is correct rather than missing — see §5.
5. **The last 50 messages load.** No pagination, no infinite scroll.
6. **Plain text only.** HEEx escapes interpolation by default, so message bodies
   are safe without sanitising; `raw/1` is never used on user content.
7. **Timestamps display in UTC.** No per-user timezone handling.

Deliberately out of scope: authentication, rate limiting, editing and deleting
messages, read receipts, typing indicators. The design is cluster-safe (PubSub
and the presence CRDT both replicate across nodes) but no `libcluster` is
configured, so a multi-node deployment needs that added.

### Known hole: name impersonation

The brief asks for no authentication, and the direct consequence is that typing
a name somebody already used makes you that user. There is no secret to prove
otherwise. This is called out rather than hidden because the fix is not a patch
to this design — it needs real credentials, which is a different exercise. The
mitigation, if it were in scope, is `phx.gen.auth` plus a password or magic link
on the users table; nothing else in the architecture would change.

---

## 4. Architecture

Three bounded contexts. Nothing outside a context touches its schemas, and no
module aliases schemas from more than one domain.

| Context | Owns | Storage |
|---|---|---|
| `ChatApp.Accounts` | who exists | Postgres |
| `ChatApp.Chat` | what was said | Postgres + PubSub |
| `ChatApp.Presence` | who is here right now | `Phoenix.Tracker` CRDT — no DB |

`Presence` lives in `lib/chat_app/`, not `lib/chat_app_web/`. Phoenix's generator
puts presence in the web namespace because it is usually a transport concern.
Here online/offline is in the functional requirements, so it is domain state and
belongs with the other domains. A convention deviated from with a stated reason
is fine; deviated from silently is not. Running `mix phx.gen.presence` would
produce a second, conflicting module — don't.

### File layout

```
lib/chat_app/
  accounts.ex                           public API — defdelegate only
  accounts/
    schema/user.ex                      private to the context
    repository.ex                       every Repo.* call for Accounts
    actions/find_or_create_user.ex      find-or-create + unique-race recovery

  chat.ex                               public API — defdelegate only
  chat/
    schema/message.ex
    schema/author.ex                    read projection: an author's id and name
    repository.ex                       every Repo.* call for Chat
    events.ex                           owns the topic string and payload shapes
    actions/post_message.ex             insert -> preload author -> broadcast

  presence.ex                           Phoenix.Presence + init/1 + handle_metas/4
  presence/roster.ex                    pure: merge(users, online ids) -> entries

lib/chat_app_web/
  router.ex
  user_session.ex                       plug + on_mount hooks: the only reader of identity
  roster_assigns.ex                     roster socket plumbing shared by both pages
  controllers/session_controller.ex     POST /join, DELETE /leave
  live/lobby_live.ex                    "/"      everyone, their status, the join form
  live/chat_live.ex                     "/chat"  messages, composer, roster
  components/chat_components.ex         <.roster>, <.message_bubble>, <.status_dot>
```

### Routes

```
POST    /join      SessionController :create    find or create, write session, redirect
DELETE  /leave     SessionController :delete    clear session
GET     /          LobbyLive                    open to everyone
GET     /chat      ChatLive                     live_session :require_joined
```

A LiveView cannot write the Plug session, which is the only reason a controller
exists in an otherwise LiveView-only app. The lobby's form validates live, then
`phx-trigger-action` hands it to the browser for a real POST so the cookie gets
written. [`UserSession`](lib/chat_app_web/user_session.ex) holds both halves —
a plug for controllers, two `on_mount` hooks for `live_session` — so identity is
read in exactly one place.

### Supervision tree

```
ChatApp.Supervisor
├── ChatAppWeb.Telemetry
├── ChatApp.Repo                        DB connection pool
├── DNSCluster                          :ignore in dev
├── Phoenix.PubSub (ChatApp.PubSub)     node-local + distributed fan-out
├── ChatApp.Presence                    Phoenix.Tracker shards (CRDT, heartbeats)
└── ChatAppWeb.Endpoint
    └── one LiveView process per connected browser tab
```

### Message flow, send to render

```
ChatLive  --phx-submit-->  Chat.post_message(user_id, body)
                             ├─ Repository.create_message        (Postgres)
                             ├─ Repository.with_author           (no N+1 on render)
                             └─ Events.broadcast_message_created
                                   │
                PubSub "chat:lobby" fan-out to every subscribed LiveView
                                   │
                     handle_info({:message_created, msg}) -> stream_insert(at: -1)
```

The sender does not insert locally. It broadcasts and receives its own message
back like everyone else.

---

## 5. Design decisions

Each is argued in full in [`PRINCIPLES.md`](PRINCIPLES.md).

**Why there is no GenServer.** Chat state has two parts and neither wants one.
Messages are durable, so Postgres is the source of truth and PubSub is enough to
notify. Liveness is ephemeral and node-local, so `Phoenix.Tracker` — a CRDT that
monitors the pids it tracks and replicates by heartbeat — already handles it,
including cleanup when a tab dies. A `RoomServer` would add a single point of
failure and serialise every message through one mailbox while buying nothing.

A GenServer *would* be right for per-user rate limiting, typing indicators with
a TTL, or an in-memory cache of a hot room's last N messages: state that is
ephemeral, mutable, and wants a timer or a serialisation point.

**Presence as a CRDT, not a `last_seen` column.** The tracker monitors tracked
pids, so a dead tab untracks itself. That is why there is no `last_seen` column
and no cleanup job — either would reimplement, worse, what OTP already gives us.

**`handle_metas/4` on a proxy topic.** The naive approach has every LiveView
subscribe to the presence topic and call `Presence.list/1` on each diff, so every
process holds the whole presence map on its own heap. Instead the tracker
publishes `{:presence, {:join | :leave, user_id}}` on a topic of its own and each
LiveView keeps only a `MapSet` of ids. Two details that are invisible until they
bite, both found by reading the dependency rather than the guides:

- Phoenix broadcasts `presence_diff` to the *tracked* topic unconditionally —
  implementing `handle_metas/4` adds a notification, it does not replace one. So
  the tracked topic must not be the topic `Chat` publishes on, or every chat
  subscriber receives a message it has no clause for.
- The diff reports one leave per *connection*. A leave is ignored while the user
  still has metas, which is what makes two tabs collapse into one online user.

**Broadcast to yourself** rather than optimistically inserting locally: one
rendering path for every client, and a broken broadcast fails loudly for the
author instead of silently for everyone else.

**Microsecond timestamps** and `order_by: [desc: inserted_at, desc: id]` with the
result reversed, so the limit takes the newest 50 and fast consecutive messages
have a total order instead of flickering between loads.

**A unique index on `lower(name)`**, giving case-insensitive identity with no
`citext` extension, so the migration runs on any Postgres. "Divij" and "divij"
are one person and the first spelling is kept for display.

**`on_delete: :restrict`** on the message foreign key. Users are never deleted
here, and `:delete_all` would quietly destroy chat history the day that changes.

**Two thin contexts rather than full layering.** Structure is a cost paid to buy
clarity, and symmetrical layers over two tables cost clarity instead. Actions
exist only where something is coordinated — the find-or-create race and the
insert/preload/broadcast sequence — and everything else is a repository call and
a delegate. See [`PRINCIPLES.md` §0](PRINCIPLES.md) for where that line is drawn.

---

## 6. Testing

```sh
mix test                              # 114 tests
mix test test/chat_app                # contexts and pure modules only
mix test test/chat_app_web            # controllers and LiveViews
```

| Area | What it proves |
|---|---|
| `accounts_test.exs` | validation; find-or-create is idempotent and case-insensitive; concurrent joins yield exactly one user |
| `chat_test.exs` | body validation; `list_recent_messages/1` ordering and limit; the author is preloaded |
| `presence/roster_test.exs` | the pure merge: sort, an online id with no user, and that only `:id`, `:name` and `:status` survive |
| `presence_test.exs` | the tracker: join, leave on a lost connection, two tabs collapsing, and that presence diffs stay off the chat topic |
| `user_session_test.exs` | the plug and both hooks, including a session naming a deleted user |
| `session_controller_test.exs` | the join flow writes a session; a bad name does not |
| `lobby_live_test.exs`, `chat_live_test.exs` | each page on its own |
| `multi_client_test.exs` | **the one that matters:** two live sessions, fan-out in both directions, join and leave across clients, and multi-tab at the UI level |

Two things worth knowing if you extend these.

**The sandbox.** PubSub and presence cross process boundaries, so any test with
two clients needs shared-mode ownership and cannot be `async`. `DataCase` and
`ConnCase` already do this via `Sandbox.start_owner!(shared: not tags[:async])`.
Getting it wrong produces a `DBConnection.OwnershipError` raised inside a
presence callback, pointing nowhere near the cause.

**Waiting correctly.** `assert_receive` is enough when the asserting process is
the subscriber. A LiveView test is watching a *third* process, and PubSub
delivers to subscribers one send at a time, so receiving your own copy proves
nothing about the view having handled its own. Those assertions go through
`await_element/4` in [`test/support/live_test_helpers.ex`](test/support/live_test_helpers.ex).

**Not covered:** anything that depends on client-side DOM behaviour.
`LiveViewTest` asserts server-rendered HTML, so a bug in which the browser keeps
a stale input value is invisible to it — exactly the bug that `.ClearOnSent`
exists to fix, found by opening a browser. The JS hooks are tested only in the
sense that the events they listen for are asserted.

---

## 7. What I'd do next

In rough order of value:

1. Rooms — a `Rooms` context plus `room_id` on messages, additive to all of this.
2. Message pagination for history beyond the last 50.
3. Real authentication, which closes the impersonation hole in §3.
4. Per-user rate limiting — the first thing here that genuinely wants a GenServer.
5. Typing indicators (ephemeral state with a TTL — also a GenServer).
6. `libcluster` plus a clustered presence demo across two nodes.
7. OpenTelemetry spans on the message path.
8. A browser-level test for the JS hooks, which is the gap §6 names.

---

## 8. AI usage

This was built with AI assistance, and the instruction files are part of the
submission rather than hidden:

- [`PRINCIPLES.md`](PRINCIPLES.md) — the design principles the code is held to.
  Written before the code and referenced on every module.
- [`AGENTS.md`](AGENTS.md) — framework-level working agreements, with
  `PRINCIPLES.md` taking precedence where the two disagree.
- [`PLAN.md`](PLAN.md) — the build plan, including the commit sequence.
- [`docs/JOURNAL.md`](docs/JOURNAL.md) — dated entries as the work happened:
  decisions taken, alternatives rejected, things got wrong and fixed.

A principles file that the code visibly obeys is the useful artifact here, and
the two documents disagreeing with the code is treated as a defect: several
commits exist only to correct `PRINCIPLES.md` or `PLAN.md` once the
implementation proved them wrong. The git history is the other half — a sequence
of commits rather than one `git add .`, so the order the thing was built in, and
the things that had to be corrected, are both readable.
