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
