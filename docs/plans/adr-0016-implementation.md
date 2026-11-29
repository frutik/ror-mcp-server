# Implementation plan: ADR 0016 (skills, confirming writes)

Status: Draft, to be done after ADR 0016 is accepted. A spike, then three PRs. Skills and
confirmation are independent; skills come first because they are smaller and need no client
research.

| Step | What | Release | Size |
|---|---|---|---|
| 0 | Spike: does a real client send 2026-07-28 requests with `elicitation.form`? **Done: go** | none | S |
| 1 | Skills **(done; Claude Code: public beta, interactive sessions only, see ADR 0016 Status)** | 0.2.x minor | M |
| 2 | Confirming writes **(done)** | 0.2.x minor | M–L |
| 3 | Docs: PLAN, README, CHANGELOG, ADR status | with each PR | S |

Everything below uses the installed `mcp` 1.10.0. No new dependency.

---

## Step 0: Spike (go / no-go for step 2)

Confirmation only works for clients on the 2026-07-28 stateless lifecycle that declare
`elicitation.form` (ADR 0016 §2). Before writing any of step 2, find out whether that client exists
today.

1. Add a throwaway `writes: true` tool to a `stateless: true` server in `spec/dummy`. It returns an
   `MCP::Server::InputRequiredResult` with one `elicitation/create` entry, or `"no elicitation"`
   when `server_context.modern?` is false.
2. Connect Claude Code (≥ 2.1.331) and the MCP Inspector, and call the tool.
3. Write down for each client: the protocol version it sent, whether `elicitation.form` was in
   `_meta`, whether the user saw a form, and whether the retry carried `requestState` and
   `inputResponses`.

**Result goes into the ADR's Context.** If no client in use speaks the modern wire, step 2 waits;
step 1 ships regardless. Throw the spike code away.

**Done on 2026-11-29: go.** Claude Code 2.1.332 completed the round trip on a stateless server for
accept, decline and cancel. The findings are in ADR 0016's Context. Two changes for step 2 follow
from them: the form has no fields (2.4), and a dismissed form may never send an answer (2.6). The
MCP Inspector was not tested. The spike code is deleted.

---

## Step 1: Skills (one PR)

### 1.1 Configuration

`lib/ror_mcp/configuration.rb`, `#server`: add `skills: nil` and store it in `ServerConfig`.

- If it is a String or Pathname, keep it as the path. If it is an Array, every element must be an
  `MCP::Skill`. Anything else raises `ConfigurationError` at configure time.
- The directory is **not** scanned here. The initializer runs before `Rails.root`-relative paths are
  final in some setups, and scanning belongs with the server build so a dev reload rescans.

### 1.2 Server

`lib/ror_mcp/server.rb`:
- `initialize`: `@skills = server_config.skills`.
- `build_mcp_server`: pass `skills: resolved_skills` to `MCP::Server.new`, where
  `resolved_skills` is `MCP::Skill.from_directory(path)` for a path and the Array as given. If
  nothing is configured, pass nothing, so `initialize` stays byte-identical for servers without
  skills.
- `CAPABILITIES` needs no change. It already declares `resources`, which the skills extension
  requires, and the SDK adds the `io.modelcontextprotocol/skills` entry itself when skills are
  configured (`effective_capabilities`).
- Wrap `ArgumentError` from the SDK (bad frontmatter, URI collision, size limits) in
  `ConfigurationError, "MCP server :shop skills: <message>"`, so every boot error the gem raises
  has the same type and says which server it belongs to.

### 1.3 Reload in development

`MCP::Skill.from_directory` records a digest for each file, and the SDK refuses to serve a file that
changed after registration (`-32603`). In development an edited `SKILL.md` would therefore break
until the next reload, and editing it alone does not trigger one.

- In `RorMcp::Engine`, add each configured skills directory to `config.watchable_dirs` (`md`
  and every other extension, since skills can ship scripts and data files). An edit then triggers
  `to_prepare`, which bumps the registry version and rebuilds the server (`Server#mcp_server`).
- Check this by hand: start `spec/dummy` in development, edit a skill, and request it again.
- `RorMcp::Engine` eager-loads `app/mcp` (`eager_load_dir`), so a skill that ships a helper
  `.rb` script under `app/mcp/skills/` would be loaded as a constant and break boot. Tell Zeitwerk
  to ignore that directory (`Rails.autoloaders.main.ignore(Rails.root.join("app/mcp/skills"))`)
  and every configured skills path under an autoload root. Spec: a skill with a `scripts/run.rb`
  boots.

### 1.4 Rake tasks

`lib/ror_mcp/inspector.rb`:
- `describe`: after the tools, print `skill <name> — <n> files, <size>` for each skill.
- `check`: call `RorMcp.server(key).mcp_server` inside the existing `rescue ConfigurationError`.
  Today `check` never builds the SDK server, so a broken skill would pass `check` and fail on the
  first request.

### 1.5 Generator

`rails g ror_mcp:skill NAME [--server=KEY]` (`lib/generators/ror_mcp/skill/`), modelled on
`toolset_generator.rb`:
- It writes `app/mcp/skills/<server>/<name>/SKILL.md` with frontmatter (`name: <name>`, a
  `description:` placeholder) and a short body explaining what a skill is for.
- `NAME` is dasherized and checked against `MCP::Skill::NAME_PATTERN`. An invalid name stops the
  generator with the rule.
- It prints the line to add to the initializer (`skills: Rails.root.join("app/mcp/skills/<server>")`)
  rather than editing the initializer, as the other generators do.
- `*~` goes into `app/mcp/skills/.gitignore`, because the SDK would publish editor backups.

### 1.6 Specs

- `spec/ror_mcp/skills_spec.rb` (new), using a temp directory per example:
  - a valid skill: `initialize` declares the extension; `skills/list` returns it; `resources/read`
    of `skill://<name>/SKILL.md` returns the file;
  - a server without `skills:` gives the same `initialize` result as today (regression);
  - a bad name, a missing `description`, an empty directory, or a `SKILL.md` at the root each
    raises `ConfigurationError` naming the server;
  - a skill file whose URI collides with a resource raises;
  - two servers with skills of the same name are fine.
- `generators_spec.rb`: a valid name, an invalid name, and the `.gitignore` file.
- Inspector: `check` reports a broken skill; `describe` lists skills.

Drive the specs through `RorMcp::Endpoint`, as `endpoint_spec.rb` does, so the JSON-RPC wire is
covered, not just the Ruby objects.

### 1.7 Docs

- README: a "Skills" section with the config line, the generator, a rule of thumb (short, always
  needed → `instructions`; long or task-specific → a skill), and the warnings (everything in the
  directory is published; every authenticated client sees every skill).
- PLAN §4.1: the `skills:` option. CHANGELOG: **Added**.

---

## Step 2: Confirming writes (one PR, only if step 0 says go)

### 2.1 DSL

`Toolset.tool(…, confirm: nil)`, stored in `Toolset::Tool` (a new struct member).
`Toolset.validate!` raises when:
- `confirm` is set and `writes` is false;
- `confirm` is something other than `true` or an object that responds to `call`.

### 2.2 Boot check: stateless servers only

In `Server#tools`, where `@stateless` and the toolset tools meet: if the server is not stateless and
any of its tools has `confirm`, raise `ConfigurationError`, "tool X uses confirm:, which needs a
stateless: true server (ADR 0016)". `Inspector.check` already calls `toolset_tools_for`; make it
call `Server#tools` so the check runs in `ror_mcp:check` too.

### 2.3 Sealing the request state

In `Server#build_mcp_server`, when any tool on the server has `confirm`, pass

```ruby
request_state_security: MCP::Server::RequestStateSecurity.new(
  key: Rails.application.key_generator.generate_key("ror_mcp request state", 32),
  ttl: 600,
  audience: @key.to_s,
)
```

- The key comes from `secret_key_base`, so it is the same on every worker. The audience is the
  server key, so a state from one server is refused by another.
- The SDK seals `requestState` on the way out, and on the way in it unseals and checks the tool
  name, the arguments digest, the TTL and the audience. A bad state is a JSON-RPC error and the tool
  does not run.

### 2.4 The confirmation flow

In `Toolset.run`, before `invoke`, when `tool.confirm` is set:

```
if confirmation_needed?(tool, arguments)   # true, or the proc's answer; a raising proc → error result
  return refuse(tool, :client)   unless server_context.modern? && elicitation_form?(server_context)
  return refuse(tool, :too_long) if JSON.generate(arguments).bytesize > 2048
  if server_context.request_state == "ror_mcp.confirm:#{tool.name}"     # sealed by us, verified by the SDK
    answer = server_context.input_response("confirm")
    return declined(tool) unless answer&.dig(:action) == "accept"
    # fall through to invoke
  else
    return InputRequiredResult.new(
      input_requests: { "confirm" => { method: "elicitation/create", params: {
        mode: "form",
        message: "Run #{tool.name} with these arguments?\n```json\n#{JSON.pretty_generate(arguments)}\n```",
        requestedSchema: { type: "object", properties: {} } } } },   # no fields: a required checkbox could not be submitted
      request_state: "ror_mcp.confirm:#{tool.name}",
    )
  end
end
```

The rules that matter:
- **The tool runs only when the request carries our own state.** `inputResponses` alone, with no
  `requestState` or a different one, never runs the tool; it gets asked again. Without this rule, a
  client could skip the question and send "accept" straight away. The SDK has already verified that
  the state is ours and was issued for these arguments.
- **The proc is evaluated only on the first round.** When the request carries our state, the
  user's answer stands even if the proc would now return a falsy value.
- **`decline` and `cancel`** produce a normal result (`error: false`), "The user declined
  `<tool>`.", so the model does not retry.
- `refuse` returns `isError` with the ADR's messages: the client lacks support, or the arguments
  are too long to show.

### 2.5 Instrumentation

`Toolset.call` reads `response.error?` and `response.content`, but `InputRequiredResult` has
neither. Change it to:
- set `payload[:confirmation]` to one of `:asked`, `:accepted`, `:declined`, `:refused_client`,
  `:refused_too_long` or `:proc_error`;
- skip the `error?` check for an `InputRequiredResult`.

`RorMcp::Instrumentation::Event` (in `envelope.rb`) gets a `confirmation` reader so `on_tool`
subscribers can see it. The SDK raises on a bad state before our code runs, so that case is not in
our events. Note this in the README.

### 2.6 Specs

`spec/ror_mcp/confirm_spec.rb` (new) goes through `RorMcp::Endpoint` on a stateless server.
Modern requests carry `_meta` with `io.modelcontextprotocol/protocolVersion: "2026-07-28"` and
`clientCapabilities`, plus the `MCP-Protocol-Version` header.

| Case | Expected |
|---|---|
| First call, modern, `elicitation.form` declared | `resultType: input_required`, one `confirm` request, sealed `requestState`; the tool body did **not** run |
| Retry with the state + accept (`content: {}`, as Claude Code sends it) | the body runs once; normal result |
| Retry with the state + decline / cancel | "declined" text result, `isError: false`; the body did not run |
| `inputResponses` accept, **no** `requestState` | asked again; the body did not run |
| State from a call with different arguments | JSON-RPC error from the SDK; the body did not run |
| State from another server (different audience) | error; the body did not run |
| Expired state (freeze time past 600 s) | error; the body did not run |
| Legacy request (2025-11-25, no `_meta`) | `isError` "needs a client that supports elicitation"; the body did not run |
| Modern without `elicitation.form` | the same refusal |
| Arguments over 2 KiB | `isError` "too long to confirm"; the body did not run |
| `confirm:` proc returns false | runs without asking |
| `confirm:` proc raises | `isError`; the body did not run |
| `confirm: true` on a read-only tool / on a stateful server | `ConfigurationError` at validate / build |
| Instrumentation | each case above emits the expected `confirmation` value |

"The body did not run" is asserted with a counter in the test toolset, not with the response.

A dismissed form may produce no retry at all (seen in the spike). The server sees only the first
round, so the first row already covers it: nothing runs. Do not add a server-side timeout or a
pending list, because the server keeps no state between rounds.

If `MCP::Client` in 1.10.0 drives the modern `input_required` loop (check
`lib/mcp/client.rb`), add one end-to-end example that uses it as the client. It catches wire
details that hand-written JSON gets wrong.

### 2.7 Docs

- README: a "Confirming writes" section with the DSL, the stateless-only rule, which clients work
  (from step 0), and in bold: **confirmation stops model mistakes; it is not authorization.**
- PLAN §4.3: the `confirm:` option. CHANGELOG: **Added**.
- ADR 0016: Status → Accepted, with the step 0 findings added to its Context.

---

## Risks

| Risk | Mitigation |
|---|---|
| No client speaks 2026-07-28 with elicitation yet | Settled by step 0: Claude Code 2.1.332 does. Other clients are unknown and get the "needs a client that supports elicitation" refusal |
| The skills extension (SEP-2640, beta) changes | The gem only passes a path to the SDK, so a change costs an SDK bump, not an API change for apps |
| A skill silently breaks in development after an edit | `watchable_dirs` (1.3), checked by hand |
| A client forges an "accept" | Only a request carrying our sealed state runs the tool (2.4); covered by spec |
| `secret_key_base` differs between workers | Already required by Rails for cookies; documented. A mismatch fails closed (an invalid state means the tool doesn't run) |
| Rotating `secret_key_base` | Pending confirmations fail, and the user is asked again |
| `Toolset.call` instrumentation crashes on `InputRequiredResult` | 2.5, covered by the instrumentation row of 2.6 |
| ADR 0017 (removing `:parity`) is in flight | No overlap: this touches `Server`, `Toolset`, `Configuration`, `Inspector`, `Engine` and the generators, while ADR 0017 touches the compiler and catalog. Only `server.rb`'s `warn_parity_fields` is near `build_mcp_server`; rebase if needed |
