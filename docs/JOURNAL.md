# Journal

Dated entries as the work happened — decisions taken, alternatives rejected,
things got wrong and fixed. Two or three sentences each. The diff shows what
changed; this shows why.

---

## 2026-12-02 — scaffold and the Postgres story (commit 1)

Scaffolded with `mix phx.new chat_app` and added `docker-compose.yml` pinning
`postgres:16-alpine` with the credentials already in `config/dev.exs`, so a cold
clone needs no edits. Dropped Node from `.tool-versions` after checking that
`assets/` has no `node_modules`: Phoenix 1.8 runs tailwind and esbuild as
standalone binaries, and pinning a version for a step that does not exist would
be a lie in the one file a reviewer trusts to be literal.

Could not verify `docker compose up` end to end — the Docker daemon is down on
this machine and port 5432 is already held by a Homebrew Postgres 16.14 whose
`postgres` role takes the configured password. The suite ran against that
instead. The compose file is correct by inspection but wants one real run before
the README claims "works from a cold clone".

Left `daisyui` in place even though `PRINCIPLES.md` §10 says not to mix it with
plain Tailwind, so that commit 1 is honestly "what the generator produced"
rather than a quietly edited scaffold. It comes out when the UI commits land and
it actually matters.

## 2026-12-02 — docs committed up front (commit 2)

`PRINCIPLES.md` and `PLAN.md` go in before any domain code, which is the point:
principles written after the fact describe whatever was built, and are worth
much less. The README is a skeleton with the settled parts already real — setup
commands that work today, the scope decisions, the three-context table — and
`_(pending)_` markers on the sections that would otherwise describe code that
does not exist.

Those markers are deliberate. A mid-history README that confidently documents an
unbuilt supervision tree is a small lie that a reviewer reading commits in order
will catch, and the cost of being caught is higher than the cost of an honest
placeholder.

Wrote the impersonation hole into the README now rather than at the end. It is a
direct consequence of "no authentication required" in the brief, and a known
limitation stated early reads as judgement, whereas the same text added in the
final commit reads as something noticed late.

## 2026-12-02 — the join action is not a join (commit 5)

Wrote the find-or-create action as `Accounts.join/1`, following PLAN.md, and
the name did not survive review. `Accounts` owns who exists; it does not own
who is in the room. The real room join is `Presence.track_user/1` and the
`{:presence, {:join, id}}` events the tracker proxies — so `join` meant two
different things in one app, in a codebase that also has `Ecto.Query.join/5`.

Renamed to `find_or_create_user/1`. That is a CRUD-style name, which §3 of
PRINCIPLES.md argued against, so §3 gained the constraint that makes both
defensible: prefer a domain verb, but it has to name *this* context's domain,
and where none fits without borrowing another context's vocabulary an explicit
name beats a misleading one.

PLAN.md still says `actions/join.ex`. Left as written — it is the plan as it
was made, and recording the divergence here is the point of this file.

Also discovered while testing the race that the pre-check prevents none of it:
instrumenting the recovery branch showed 19 of 20 concurrent callers reach it,
because all 20 SELECTs complete before the first INSERT lands. The pre-check
is a fast path for returning users, not a guard. Ecto's savepoints keep the
conflicts from poisoning the sandbox transaction, which is why the test can
stay `async: true`.
