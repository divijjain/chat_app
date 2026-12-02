# chat_app

A real-time group chat built with Elixir, Phoenix LiveView and Postgres.
Pick a name, join one shared room, see who else is online as it happens.

> **Build status:** this README is filled in as the app is built. Sections
> marked _(pending)_ describe code that does not exist yet; they are written
> once they describe something real. The design they will document is already
> settled in [`PRINCIPLES.md`](PRINCIPLES.md) and [`PLAN.md`](PLAN.md).

---

## 1. What it does

- **One shared room.** Enter a display name and you are in. No signup, no password.
- **Messages are durable.** Everything said is persisted to Postgres and the last
  50 messages are replayed on load.
- **Presence is live.** Every user is listed with an online/offline dot that
  updates the moment someone opens or closes a tab. No polling anywhere.

_(screenshot pending)_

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
mix precommit            # compile --warnings-as-errors, deps.unlock, format, test
```

The compose credentials match [`config/dev.exs`](config/dev.exs) and
[`config/test.exs`](config/test.exs), so a cold clone needs no edits. If you
already run Postgres on 5432 with a `postgres`/`postgres` superuser, skip
`docker compose` entirely. `docker compose down -v` throws the data away.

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
is fine; deviated from silently is not.

- File layout — _(pending)_
- Supervision tree — _(pending)_
- Message flow, send to render — _(pending)_

---

## 5. Design decisions

Each of these is argued in full in [`PRINCIPLES.md`](PRINCIPLES.md); this section
will summarise the reasoning and link to the code that implements it.

- **Why there is no GenServer.** Messages are durable, so Postgres is the source
  of truth and PubSub is enough to notify. Liveness is ephemeral and node-local,
  so `Phoenix.Tracker` — a CRDT that monitors tracked pids and replicates by
  heartbeat — already handles it, cleanup on a dead tab included. A `RoomServer`
  would add a single point of failure and serialise every message through one
  mailbox while buying nothing. _(full writeup pending)_
- **Presence as a CRDT, not a `last_seen` column.** No cleanup job either; both
  would reimplement, worse, what OTP already gives us. _(pending)_
- **`handle_metas/4` on a proxy topic**, so each LiveView holds a `MapSet` of
  online ids instead of its own copy of the whole presence map. _(pending)_
- **Broadcast to yourself** rather than optimistically inserting locally: one
  rendering path for every client, and a broken broadcast fails loudly for the
  author instead of silently for everyone else. _(pending)_
- **Microsecond timestamps** and `order_by: [asc: inserted_at, asc: id]`, so fast
  consecutive messages have a total order instead of flickering. _(pending)_
- **A unique index on `lower(name)`**, giving case-insensitive identity with no
  `citext` extension, so the migration runs on any Postgres. _(pending)_
- **Two thin contexts rather than full layering.** Structure is a cost paid to
  buy clarity, and symmetrical layers over two tables cost clarity instead. See
  [`PRINCIPLES.md` §0](PRINCIPLES.md) for where that line is drawn and why.

---

## 6. Testing

_(pending)_ — what is covered, what is not, and how to run it.

The one test that matters is a two-client LiveView test: a single client cannot
prove fan-out, and fan-out is the requirement.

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

A principles file that the code visibly obeys is the useful artifact here. The
git history is the other half: fourteen commits in sequence rather than one
`git add .`, so the order the thing was built in is readable.
