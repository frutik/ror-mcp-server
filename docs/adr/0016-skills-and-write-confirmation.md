# 16. Serve skills; confirm writes by elicitation; no tasks or uploads yet

Date: 2026-11-29 · Status: Accepted (both implemented, see Status below)

## Context

The 2026-07-28 MCP release and the extensions around it add four features that clients such as
Claude Code now use:

| Feature | What it is | In `mcp` 1.10.0 (our pin) |
|---|---|---|
| Skills (SEP-2640, `io.modelcontextprotocol/skills`) | A server ships `SKILL.md` playbooks, served as `skill://` resources, that tell the model *how* to use its tools | Yes: `MCP::Server.new(skills:)`, `MCP::Skill.from_directory`, `skills_handlers` |
| Elicitation through `input_required` (SEP-2322) | A tool call answers "I need input first"; the client asks the user and retries the call with the answers | Yes: `MCP::Server::InputRequiredResult`, `server_context.input_responses`, `RequestStateSecurity` |
| Tasks | Long-running work handed to the server and collected later | No (only a capability name in a comment) |
| Direct file uploads | Files sent to the server without passing through the model's context | Not released |

Two needs in this gem match the first two features:

- Apps need to give the model guidance that is longer than a tool description ("orders are in
  cents", "always `$match` on `shop` first", worked pipelines for common questions). Today that
  goes into the tool description, a collection's `instructions`, or `get_server_instructions`. All
  three are sent in full to every session and cost context whether they are used or not. A skill
  is listed by name and description only, and the model loads its body when a task calls for it.
- `writes: true` tools (ADR 0005) run outside the read-only envelope, and the only thing between
  the model and a write is the client's permission prompt. The server has no way to ask the user
  itself.

The endpoint is stateless toward the SDK and answers JSON only, with no SSE (PLAN §1B,
`RorMcp::Endpoint`). That limits how elicitation can work: see below.

### What a real client does (spike, 2026-11-29)

Claude Code 2.1.332 was pointed at `spec/dummy` through a logging proxy, with a throwaway
confirming tool on the stateless `analytics` server. Findings:

- **Stateless server:** Claude Code opens with `server/discover` and sends every request on
  2026-07-28 (the `mcp-protocol-version` header and the `_meta` envelope), with no `initialize`. Each
  request declares `elicitation: {form: {}, url: {}}`. Our endpoint and the SDK handled it.
- **Stateful server:** `server/discover` gets 400 "Session required". Claude Code then falls back to
  `initialize` on 2025-11-25, and confirmation is impossible there.
- **The round trip works.** Claude Code showed the form, then called the tool again with the same
  arguments, our `requestState` byte for byte, and the answer in `inputResponses`. All three answers
  arrived: `accept` (with `content: {}`), `decline`, and `cancel` (the headless `claude -p` cancels
  on its own). The tool body ran exactly once, and only after accept.
- **Form shape matters.** A form with no fields (`properties: {}`) could be accepted. A form with
  one required boolean field and no default could not: Accept could not be submitted.
- **Closing the form is not always reported.** In one run, dismissing it sent nothing back; in
  another, it arrived as `decline`. Both are safe, because the tool does not run either way.
- **The model retries after an error.** When a retry came back as an error, the model called the
  delete tool again by itself, this time without state.

## Decision

### 1. Skills: opt-in, from a directory, per server

```ruby
RorMcp.configure do |c|
  c.server :shop, skills: Rails.root.join("app/mcp/skills/shop")
end
```

- `skills:` takes a directory (passed to `MCP::Skill.from_directory`) or an Array of `MCP::Skill`.
  `RorMcp::Server#build` passes it to `MCP::Server.new(skills:)`. Nothing else in the gem changes.
- Nothing is published unless `skills:` is set, so existing apps answer `initialize` and
  `tools/list` exactly as they do today.
- The directory is scanned when the server is built, which already happens again on every dev
  reload (`Engine` `to_prepare`). Edits show up after a reload, the same as `app/mcp`.
- `rails g ror_mcp:skill NAME [--server=S]` writes a `SKILL.md` skeleton with valid frontmatter.
- `ror_mcp:describe` lists the skills, and `ror_mcp:check` builds them, so a bad skill fails in CI
  and not on the first request.

### 2. Confirming writes: opt-in per tool, modern wire only, fail closed

```ruby
tool :refund_order, writes: true, confirm: true, description: "Refund an order" do |order_id:|
```

- `confirm: true` only works together with `writes: true`; using it on a read-only tool raises
  at boot.
- `confirm: true` only works on `stateless: true` servers, and raises at boot on a stateful one.
  The reason: a 2026-07-28 client sends no `initialize` and no `Mcp-Session-Id`, so on a stateful
  server `RorMcp::Endpoint` answers 400 "Session required" (`endpoint.rb`, after the `stateless?`
  bypass) before the SDK sees the request. Letting such requests skip the endpoint's session
  rules would be a separate decision, and this ADR does not make it.
- On the first call, `Toolset` returns an `InputRequiredResult` holding one `elicitation/create`
  (form mode) that shows the tool name and its arguments, plus a sealed `request_state`. It does
  this before the block runs. The form has **no fields** (`requestedSchema: {type: "object",
  properties: {}}`): the user's choice of accept or decline is the answer. A field to tick could
  not be submitted in Claude Code (see Context).
- On the retry, the SDK unseals the state and checks that it was issued for this tool with these
  exact arguments. `accept` runs the block. `decline` or `cancel` returns a normal (not `isError`)
  text result, "The user declined `refund_order`.", so the model stops instead of retrying. The
  spike showed that a model retries a destructive tool after an error result. If the client never
  answers (a dismissed form), no retry arrives, and nothing runs.
- The state is sealed with `MCP::Server::RequestStateSecurity`. Its key is derived from
  `secret_key_base` through `Rails.application.key_generator`, with a 10-minute TTL. That makes it
  valid on every worker and unusable for different arguments, a different tool, or after it expires.
- **Fail closed.** `Toolset` checks two things before it returns an `InputRequiredResult`. If either
  check fails, the tool is refused (`isError`, text: "`refund_order` needs a client that supports
  elicitation (MCP 2026-07-28)") and never runs:
  - `server_context.modern?` is false, meaning the request uses a 2025-xx protocol version. If we
    returned the result anyway, the SDK would reject it with a generic internal error ("input_required
    results require the 2026-07-28 stateless lifecycle"). Its legacy shim cannot help: the shim
    needs an SDK session, and our SDK runs stateless with no session. It would also need a
    response stream, which the JSON-only endpoint does not have.
  - `server_context.client_capabilities` lacks `elicitation.form`. Modern clients declare their
    capabilities on every request, so this can be checked per call. The SDK also enforces it, but
    only with a generic error.
- **Arguments too long to show are refused, not truncated.** If the JSON of the arguments is over
  2 KiB, the call is refused with an error saying so. The user must be able to see everything that
  will run. Truncating would let the part that matters sit past the cut while the seal still
  approves all of it.
- `confirm:` also accepts a proc, `confirm: ->(args) { args[:amount] > 100 }`, which decides per
  call and returns a falsy value to skip the confirmation. This is the only form of the option
  beyond `true`. The proc runs only on the first round. A retry that carries a valid sealed state
  honours the user's answer, even if the proc would now return a falsy value.

### 3. Not adopted

- **Tasks.** Every query runs under a statement timeout and row limits (the safety envelope), so
  nothing in the gem runs long. Supporting tasks would mean a job backend, stored results,
  retention rules, and checking on every poll that the caller owns the task, and the SDK has none
  of it yet. Apps with long jobs can use ActiveJob behind their own pair of tools ("start" and
  "status"). We will revisit when the SDK ships tasks.
- **File uploads.** These are not in the spec or the SDK yet. When they arrive they will have to
  work within `max_request_bytes` (ADR 0013), which caps request bodies at 4 MiB by default.

### Status (2026-11-29)

- **Confirming writes is implemented** as decided above. Two details were settled while building it:
  - `confirm:` is checked in `Toolset.validate!`, which runs at boot (`to_prepare`) and in
    `ror_mcp:check`.
  - The seal key is a setting, `request_state_key`, which defaults to a key derived from
    `secret_key_base`. Gem specs and non-Rails hosts have no `secret_key_base`.
- **Skills are implemented** as decided above. Settled while building them:
  - A bad skill fails at boot: `to_prepare` scans every server's skills directory.
  - The engine tells Zeitwerk to ignore each skills directory, which must happen before the
    autoloader is set up. Without that, a skill shipping a `.rb` script stops the app from booting
    ("wrong constant name Order-report"). The engine also adds each directory to `watchable_dirs`
    for every extension.
  - Claude Code supports MCP skills as a public beta from v2.1.331. They are on for Pro, Max and
    Ultra logins, and off for Team and Enterprise until an admin enables them. API-key logins don't
    have them yet. The spike's `claude -p` run did not request `skills/list` because headless mode
    is one of the documented unsupported cases, not because the feature was off. An interactive
    check of `/skills` against this server is still to do.

## Consequences

### Pros

- Long guidance moves out of the tool description into skills, which cost no context until the
  model loads one. Short, always-needed hints still belong in the description.
- Skills live in the app's repository next to `app/mcp`, so a change to a tool and the change to
  its skill go in the same commit.
- A write can wait for the user's approval no matter which client runs the agent. The approval is
  bound to the exact arguments, so the model cannot get "refund order 1" approved and then send
  "refund order 2".
- Both features are a thin layer over the SDK. We write about 100 lines of our own code and no
  protocol code.
- Both are opt-in, so existing servers stay unchanged.

### Cons

- **Confirmation is a guard against mistakes, not authorization.** The client produces the
  answer, so a client that sends `inputResponses: {action: "accept"}` without asking anyone gets
  through. Real permission checks stay in `authenticate` and in the tool itself. The README must
  say this plainly.
- Clients on the 2025-xx protocols cannot call `confirm: true` tools at all. During the migration
  period some users will see those tools refused. The other choice, running the write without a
  confirmation, is worse.
- Only stateless servers can use confirmation. An app that wants it on a stateful (session)
  server has to move those tools to a separate `stateless: true` server.
- Each confirmed call takes two round trips and runs the tool's argument validation twice (the SDK
  replays the handler).
- The skills feature depends on an SDK extension still marked beta (SEP-2640). If its format
  changes we may need an SDK bump, but the gem's own API (a directory path) should not change.
- Every server that sets `skills:` declares one more capability in `initialize`.
- Guidance can now live in three places (description, `instructions`, skills). The README needs a
  rule of thumb for which goes where, or apps will duplicate it.

### Edge cases

Skills:

- **Bad skill files.** A skill whose name is not lowercase-hyphenated, does not match its directory
  name, or has no `description`, and a directory without any `SKILL.md`, all raise
  `ArgumentError` when the server is built. Boot and `ror_mcp:check` fail. Requests never see it.
- **URI collisions.** A skill file whose `skill://` URI matches a published resource raises at
  build time (the SDK checks this).
- **Size limits.** The SDK enforces 512 files and 16 MiB per skill.
- **Everything is published.** Every regular file except dotfiles is served, editor backups (`*~`)
  included. Symlinks are skipped. The generator adds `*~` to `.gitignore`, and the README warns.
- **Files changed after boot.** In production these are refused with a generic `-32603` until the
  next deploy or restart. In development a reload rescans the directory.
- **No per-user skills.** Every authenticated client sees the same skills. Hiding a skill per caller
  needs the SDK's `skills_handlers`, which cannot be combined with `skills:`. That is out of scope;
  a skill should never contain anything the server's tool descriptions would not already show.
- **Several servers.** Each server has its own `skills:` root. Two servers can each have a skill
  with the same name, because URIs are scoped per server.
- **Clients without skill support** ignore the extension, so nothing breaks.

Confirmation:

- **Forged answers.** An edited `request_state`, a state issued for other arguments, another tool
  or another server, or an expired one is refused by `RequestStateSecurity` with an error, and the
  tool does not run. Rotating `secret_key_base` invalidates confirmations that are still pending,
  which is acceptable.
- **Replays are not refused.** The seal has no one-time nonce, and the SDK keeps nothing between
  rounds. So within the 10-minute TTL, resending an accepted retry (a client retrying after a
  timeout does exactly this) runs the tool again. One "yes" can cause two writes. Making the state
  single-use would need server-side storage shared by all workers, which the stateless design
  avoids. So `confirm:` tools must be safe to repeat, the README says so, and a spec pins this
  behaviour.
- **No side effects before the answer.** The confirmation check runs before the tool's block. Code
  in the block runs only after `accept` and only once, because the first round returns before the
  block starts.
- **Model-supplied arguments.** The confirmation text shows them in full inside a code block, so
  they cannot pose as part of the server's question. Arguments over 2 KiB are refused (see
  Decision). The seal binds the digest of exactly the arguments that were shown.
- **Proc errors.** If a `confirm:` proc raises, the tool returns an error and does not run.
- **Stateful servers.** The `Mcp-Session-Id` handling does not change. A 2026-07-28 client cannot
  reach a stateful server at all (400 before the SDK), which is why `confirm:` is refused there at
  boot and not at call time.
- **Instrumentation.** `ror_mcp.tool` events get a `confirmation:` key with one of `:asked`,
  `:accepted`, `:declined`, `:refused_client` or `:refused_state`, so operators can see how often
  writes are stopped.

### To do on acceptance

- PLAN.md §4 (DSL): add `skills:` and `confirm:`.
- README: a "Skills" section, and a "Confirming writes" section that says it is not authorization.
- Specs: skill build failures, `confirm` on each wire, a forged or expired state, decline, and the
  proc form.
