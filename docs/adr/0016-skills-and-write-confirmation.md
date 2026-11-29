# 16. Serve skills; confirm writes by elicitation; no tasks or uploads yet

Date: 2026-11-29 · Status: Proposed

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

- The query tool's description must match django-mcp-server word for word (PLAN §1B), so an app
  cannot add its own guidance there ("orders are in cents", "always `$match` on `shop` first").
  `instructions` and `get_server_instructions` help, but the model reads them all at once and
  never loads them on demand.
- `writes: true` tools (ADR 0005) run outside the read-only envelope, and the only thing between
  the model and a write is the client's permission prompt. The server has no way to ask the user
  itself.

The endpoint is stateless toward the SDK and answers JSON only, with no SSE (PLAN §1B,
`RorMcp::Endpoint`). That limits how elicitation can work: see below.

## Decision

### 1. Skills: opt-in, from a directory, per server

```ruby
RorMcp.configure do |c|
  c.server :shop, skills: Rails.root.join("app/mcp/skills/shop")
end
```

- `skills:` takes a directory (passed to `MCP::Skill.from_directory`) or an Array of `MCP::Skill`.
  `RorMcp::Server#build` passes it to `MCP::Server.new(skills:)`. Nothing else in the gem changes.
- Nothing is published unless `skills:` is set, so `:parity` servers and existing apps answer
  `initialize` and `tools/list` exactly as they do today.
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
  bypass) before the SDK sees the request. Letting such requests skip the Django session rules
  would be a separate decision with parity impact, and this ADR does not make it.
- On the first call, `Toolset` returns an `InputRequiredResult` holding one `elicitation/create`
  (form mode) that shows the tool name and its arguments, plus a sealed `request_state`. It does
  this before the block runs.
- On the retry, the SDK unseals the state and checks that it was issued for this tool with these
  exact arguments. `accept` runs the block. `decline` or `cancel` returns a normal (not `isError`)
  text result, "The user declined `refund_order`.", so the model stops instead of retrying.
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

## Consequences

### Pros

- Apps can document their data for the model without touching the tool text that has to match
  Django. The model loads a skill only when it needs it, so skills cost no context until used.
- Skills live in the app's repository next to `app/mcp`, so a change to a tool and the change to
  its skill go in the same commit.
- A write can wait for the user's approval no matter which client runs the agent. The approval is
  bound to the exact arguments, so the model cannot get "refund order 1" approved and then send
  "refund order 2".
- Both features are a thin layer over the SDK. We write about 100 lines of our own code and no
  protocol code.
- Both are opt-in, so existing servers, the parity golden files and the Django mirror stay
  unchanged.

### Cons

- **Confirmation is a guard against mistakes, not authorization.** The client produces the
  answer, so a client that sends `inputResponses: {action: "accept"}` without asking anyone gets
  through. Real permission checks stay in `authenticate` and in the tool itself. The README must
  say this plainly.
- Clients on the 2025-xx protocols cannot call `confirm: true` tools at all. During the migration
  period some users will see those tools refused. The other choice, running the write without a
  confirmation, is worse.
- Only stateless servers can use confirmation. An app that wants it on a stateful (Django-style
  session) server has to move those tools to a separate `stateless: true` server.
- Each confirmed call takes two round trips and runs the tool's argument validation twice (the SDK
  replays the handler).
- The skills feature depends on an SDK extension still marked beta (SEP-2640). If its format
  changes we may need an SDK bump, but the gem's own API (a directory path) should not change.
- Every server that sets `skills:` declares one more capability in `initialize`. If someone later
  configures skills on a parity server, its recordings will differ from Django's.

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

- **Replays and forged answers.** A replayed or edited `request_state`, a state issued for other
  arguments or another tool, or an expired one is refused by `RequestStateSecurity` with an error
  result, and the tool does not run. Rotating `secret_key_base` invalidates confirmations that are
  still pending, which is acceptable.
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

- PLAN.md §1B (features beyond 0.5.7) and §4 (DSL): add `skills:` and `confirm:`.
- DEVELOPMENT.md: neither feature exists in django-mcp-server, so both count as additions with no
  parity impact.
- README: a "Skills" section, and a "Confirming writes" section that says it is not authorization.
- Specs: skill build failures, `confirm` on each wire, a forged or expired state, decline, and the
  proc form.
