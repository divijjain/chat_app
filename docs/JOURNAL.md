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

## 2026-12-03 — the presence snippet in PRINCIPLES was wrong twice (commit 8)

§5 was written before the tracker existed and got two things wrong that only
show up at runtime. It tracked presence on `"chat:lobby"`, the same topic `Chat`
publishes on. Reading `Phoenix.Presence.handle_diff/2` shows the `presence_diff`
broadcast to the tracked topic is unconditional — implementing `handle_metas/4`
adds a notification rather than replacing one — so sharing the topic would put a
`%Phoenix.Socket.Broadcast{}` in the mailbox of every chat subscriber, crashing
LiveViews with no clause for it. The tracker now runs on `"presence:lobby"`, and
a test asserts chat subscribers stay clean; it fails if the topics ever merge.

It also deleted an id on every leave. The diff reports one leave per connection,
so closing one of two tabs would have marked somebody offline — the exact thing
the multi-tab rule two paragraphs above it promises. `handle_metas/4`'s third
argument is the post-merge presence map and Phoenix drops a key only once its
last meta goes, so `Map.has_key?/2` is precisely the "last tab closed" test.

Both fixes went back into §5 in their own commit. A snippet someone will copy is
worse than no snippet when it is wrong.

## 2026-12-03 — what assert_receive does and does not prove (commits 11, 13)

The first version of the lobby's live-roster tests asserted immediately after
the *test process* received the presence broadcast. That reads as synchronous
and is not: PubSub delivers to subscribers one `send` at a time, so our copy
arriving says nothing about the LiveView having received, let alone handled,
its own. Thirty seeds passed either way — the adverse interleaving needs the
tracker descheduled between two sends in one loop — which is exactly the kind
of thing that stays green locally and flakes in CI.

Replaced with a bounded `await_element/4`. That contradicted the absolute "no
polling needed" rule §11 had just gained, so §11 was narrowed: `assert_receive`
is sufficient when the asserting process is the subscriber, and not when a third
process holds the state. Left unqualified, the rule would have aimed commit 13's
two-session tests — the ones the brief actually cares about — straight at the
interleaving most likely to flake.

Commit 13 uses both styles in one test on purpose: `refute_receive` for the
leave broadcast, `await_element` for the roster.

## 2026-12-03 — a bug the suite could not see (commit 12)

Took screenshots of `/chat` and found the composer still holding the text of the
message just sent, while the test asserting it had been cleared passed. Both
were right: the server re-rendered an empty value, and LiveView marks an input
the user has edited as dirty and refuses to patch it until a native `reset`
event clears the flag. The stale value was client state, and `LiveViewTest`
asserts server-rendered HTML.

Fixed with a `.ClearOnSent` colocated hook that resets the form when the send
succeeds and never when it fails, so a rejected body stays there to be corrected.
The test now asserts the pushed event in both directions rather than the markup
alone, since the markup was never the thing that was wrong.

The general lesson is recorded in the README's testing section: anything
depending on client-side DOM behaviour is invisible to `LiveViewTest`, and the
only reason this was caught is that somebody opened a browser.

## 2026-12-03 — daisyUI stayed (commit 12)

Commit 1's entry said daisyUI would come out "when the UI commits land and it
actually matters". It did not. `core_components.ex` is generated against daisyUI
throughout, and removing it means rewriting every generated component to satisfy
a rule about not mixing vocabularies — disproportionate for a two-page app.

What §10 actually forbids is mixing daisyUI and plain Tailwind *on the same
element*, and that is honoured: the generated components keep their classes,
everything written here is plain Tailwind, and the two never meet on one tag.
Recording the reversal rather than quietly dropping the earlier promise.

## 2026-12-03 — the cold-clone claim, finally verified (commit 14)

Commit 1's entry flagged that `docker compose up` had never actually run, and
the README was about to claim a cold clone works. Verified it properly: brought
the compose file up under a throwaway project name on port 5433, so the
already-occupied 5432 was left alone, and confirmed `postgres:16-alpine` starts
and passes its healthcheck. Then created and migrated a fresh database in it and
checked the result in `psql` — both tables, the `lower(name)` unique index and
the compound `inserted_at, id` index all apply cleanly to an empty Postgres 16.
Torn down afterwards, volume included.

Also added `credo --strict` to the `precommit` alias. Both `PLAN.md` row 14 and
§9 assume credo is clean at the end, and nothing was enforcing it per commit; it
happened to pass throughout, which is luck rather than a process.

## 2026-12-03 — removing the scaffold we never used (post-plan)

A readability pass over what `mix phx.new` left behind. Nothing in the domain
code moved: every function in both contexts, both repositories, both actions,
`Presence`, `Roster`, `RosterAssigns` and `UserSession` has a caller, and the
test support helpers are all used too. The dead weight was entirely generated
code for features this app does not have.

Out: the whole mailer stack (`ChatApp.Mailer`, the `:swoosh` dep, its config in
four files, the runtime comment block and the `/dev/mailbox` route) — no line of
this app ever sent an email. The `:api` pipeline and its commented-out scope,
since `:browser` is the only pipeline any route uses. `header/1`, `table/1` and
`list/1` from `core_components.ex`, none of them ever rendered. The `hidden`,
`checkbox`, `select` and `textarea` clauses of `input/1` — both forms in this
app are `type="text"`. The `:channel` and `:live_component` macros in
`chat_app_web.ex`, neither of which anything invokes. `priv/repo/seeds.exs`,
which held comments and no seeds. `priv/static/images/logo.svg`, unreferenced.

Trimming `input/1` is the one change that could bite later: a `type="select"`
would otherwise fall through to the generic clause and render a nonsense
`<input type="select">`. The generated `attr :type` already carries a `values:`
list, so narrowing that list to the types that survive turns a future mistake
into a compile-time error instead of a silently broken form. The docstring says
where to get a clause back from.

Kept deliberately: `:req`, because `AGENTS.md` names it the HTTP client to reach
for and it should be there when something needs it; `dns_cluster`, which is
wired into the supervision tree and is the thing that would make `Phoenix.Tracker`
work across nodes; `ErrorJSON`, which `render_errors` still names; the LiveDashboard
dev route; and `assets/tsconfig.json`, which costs nothing and buys editor
completion. `gettext` stays because `translate_error/1` is the shared path
between the forms and `SessionController`.

`core_components.ex` went from 506 lines to 289. `precommit` is clean: no
warnings, credo --strict quiet, 114 tests passing, and `mix assets.build`
still produces both bundles.

## 2026-12-03 — seeds, properly this time (post-plan)

The entry above deleted `priv/repo/seeds.exs` as a file of comments with no
seeds. That was true of the generated file and the wrong conclusion about the
idea: a cold clone that comes up to an empty room shows nothing working, and
the README promises `mix setup` is all it takes. So the file is back, with
actual data — six people and a twelve-message conversation that walks through
what the app does — and back in the `ecto.setup` alias.

It seeds through `Accounts.find_or_create_user/1` and `Chat.post_message/2`
rather than touching `Repo`, so a seeded row is built exactly as a real join
and a real send build one. That also makes it re-runnable: names resolve to
users that already exist, and the conversation only goes in when the room is
empty, which is what `mix setup` on an existing database needs. Running it
twice against the dev database confirmed both paths.

Staying behind the contexts has one visible cost: all twelve messages share a
timestamp, so the hover times in `message_bubble/1` read the same `%H:%M`.
Spreading them needs an explicit `inserted_at`, which only a direct `Repo`
write can set, and widening the public API for the benefit of a seed script is
the speculative surface §0 rejects. Noted here rather than worked around.

A seeded name resolving to a user who already exists is not hypothetical: the
dev database held a `divij` row from joining by hand, and the script's `Divij`
matched it through the `lower(name)` index instead of inserting a second one.
That is the case-insensitive uniqueness from commit 3 doing its job on the
first input that was not a test.

## 2026-12-03 — daisyUI's components, after arguing against them (post-plan)

Commit 494f3f2 moved every call site onto the theme tokens and took daisyUI's
component classes out. The tokens were the right half and they stay. The
components half is reversed here, because the case against them was made
without checking what daisyUI actually ships.

It ships `chat`, `chat-bubble`, `chat-start`/`chat-end` and `chat-header`; a
`status` dot; and `list`/`list-row`. Those are not generic furniture — they map
one-to-one onto `message_bubble/1`, `status_dot/1` and `roster/1`, the three
components this app had hand-written. Arguing that a component library brings
"someone else's design decisions" is fair in general and was wrong here: the
library had already made the decisions this app needed, and `--color-primary`
being the app's emerald is what keeps `chat-bubble-primary` on-brand rather
than stock.

So the rule in §10 is now: look for a daisyUI component before writing one, and
use plain Tailwind for layout *around* a component rather than to restyle one.
That last clause matters — the original rule banned daisyUI and Tailwind on the
same element at all, which is unworkable, since `class="card min-h-0 flex-1"`
is exactly how a component gets placed.

The conversion surfaced a bug that predates it. `message_bubble/1` carried
`whitespace-pre-wrap`, and HEEx keeps the source newlines and indentation
around `{@message.body}`, so every message rendered with a blank line above and
below it — 88px of bubble for one 24px line. Invisible while the text sat on
the page background; obvious the moment it had a bubble behind it. The
interpolation now sits flush against its tags, held there by `phx-no-format`,
because `mix format` otherwise expands it back and reintroduces the bug.

What came out of the token commit survives untouched: no raw palette value and
no `dark:` variant anywhere in `lib/chat_app_web`, and the two accessibility
fixes — the composer's accessible name and `role="log"` on the message list.
Checked in a browser in both themes rather than trusting the suite, which is
how the whitespace bug was found at all.

## 2026-12-03 — the two colocated hooks, and a scroll bug behind one (post-plan)

Audited both hooks after the daisyUI conversion changed the DOM around them.
`.ClearOnSent` is not redundant, which was worth establishing rather than
assuming: with its `composer:sent` push disabled, the submitted text stays in
the input, because LiveView deliberately will not overwrite the value of a
focused field. The hook is the reason the composer empties at all.

`.AutoScroll` had a real bug. `handle_info/2` pushed `scroll-to-latest` with no
payload, so the hook applied one rule to every message: scroll only if you were
already near the bottom. That is right for somebody else's message — being
yanked away while reading history is worse than missing a line — and wrong for
your own, where you just acted and expect to see the result. Scrolled up and
sending left the sender's message in the DOM but off screen, and since the
composer clears on send, it read as the message having vanished.

The fix puts the decision where the information is. The server knows whose
message it is, so the event now carries `own:`, and the hook branches on it
rather than guessing from scroll position alone. Measured both ways in a
browser: another person's message leaves `scrollTop` at 150, the sender's own
takes it to the bottom.

The scrolling itself stays invisible to `LiveViewTest`, but the contract that
feeds it does not, and that is the half worth pinning: three tests now assert
`scroll-to-latest` carries `own: true` for the sender, `own: false` for anybody
else, and is not pushed at all for a rejected body. Checked by mutation —
dropping the payload fails two of them.

## 2026-12-03 — splitting the templates up (post-plan)

`ChatLive.render/1` had grown to 112 lines, 25 of them inline JavaScript sitting
fifty lines away from the elements the hooks bind to. Four components come out
of it, and `render/1` is now 38 lines.

Two of them are §10's rule as written — extract at the second use.
`page_header/1` was hand-rolled identically in both LiveViews, and `leave_link/1`
was duplicated down to the id and the class string. `page_header/1` takes a
plain `subtitle` string for the lobby and a `:subtitle_block` slot for the room,
which needs markup around the current user's name.

The other two are a different justification and worth being honest about:
`message_list/1` and `composer/1` each have exactly one caller, so §10's
second-use rule does not reach them. They are extracted because a 112-line
template is itself the problem, the same way a long function earns a private
helper. What makes them worth it beyond line count is cohesion: each one now
sits with the colocated hook that drives it. `.AutoScroll` is meaningless
without `#messages-scroll` and `.ClearOnSent` is meaningless without the form,
and previously you had to scroll past the whole template to connect them.

Moving a colocated hook between modules re-keys it — the bundle now registers
`ChatAppWeb.ChatComponents.AutoScroll` where it had `ChatLive.AutoScroll` — and
nothing in the suite would notice if that broke, since both hooks are
client-side. Checked in a browser: mount still scrolls to the bottom, the
composer still clears, and a message sent while scrolled up still pulls the
sender down to it. The scroll container's id moved from `message-scroll` to
`messages-scroll`, derived from the list id so the two cannot drift apart.
