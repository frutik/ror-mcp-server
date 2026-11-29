# 17. django-mcp-server is no longer the spec; `:parity` is removed

Date: 2026-11-29 · Status: Proposed · Supersedes 0008

## Context

The gem started as a port. To keep the port honest, django-mcp-server 0.5.7 was made the
specification: PLAN.md §1A describes its behaviour, the reference Django app's recorded output
(`spec/parity/expected/django*`) defines "done", and `pipeline_semantics = :parity` reproduces
every quirk byte for byte, including the unsafe ones. `:fixed` (the default) corrects them.

The port is finished (v0.1.x, all milestones through M7). Keeping Django as the spec now costs more
than it gives:

- New features have to fit what Django does, or argue why not. The query tool description is
  generated from Django's source (`spec/parity/bin/generate-query-tool-text`), so we cannot even
  improve its wording. ADR 0016 (skills) had to work around this.
- `:parity` is a mode no app should run. The README says "never use it in production": in that mode
  `fields` does not restrict queries, and any column of any model reachable through `belongs_to` can
  be read. It exists only to be compared with Django, yet every compiler change has to be built and
  checked twice (`compiler.rb`, `catalog.rb`, `fields.rb`, `server.rb`).
- CI runs every parity job twice (parity × fixed, on three databases), and re-recording the golden
  files needs a Python environment, the Django app and the vendored submodule.

What the harness checks still matters: a real MCP client (Python, outside our code) talks to the
dummy app over HTTP, and the answers must match the reviewed recordings for each database. Only the
Django half of that is obsolete.

## Decision

### 1. The gem is its own spec

- `:fixed` behaviour, as recorded in `spec/parity/expected/fixed*` and asserted by the specs
  (including the contract spec, ADR 0007), is what the gem promises. PLAN.md describes the gem as
  it is and as it is planned, not as a port. §1A (what Django does) moves to an appendix or is
  deleted.
- New features do not need to match or mention django-mcp-server.
- Client-visible behaviour is still a contract, but now with **our** users. These stay unchanged
  unless a later ADR changes them, and any change is listed in the CHANGELOG as breaking:
  - the tool names `query_data_collections` and `get_server_instructions`, and the parameter names
    `collection` and `search_pipeline`. Client prompts and agents written for the gem reference
    them;
  - the shape of result rows (PK as `id`, foreign keys as `<name>_id`, the date, decimal and UUID
    encodings);
  - the endpoint's session rules (404 / 400 / a session issued on `initialize`). ADR 0016 shows they
    block 2026-07-28 clients on stateful servers; changing them is a separate ADR.
- Wording that is free to change from now on: the query tool's preamble, the DSL explanation and
  the per-collection layout. The schema stays as Python-style text (`PythonRepr`) until someone
  shows that JSON reads better for models. That is a measurable question, not a parity one.
- `lib/ror_mcp/tools/query_tool_text.rb` stops being generated. It becomes ordinary source, and
  `spec/parity/bin/generate-query-tool-text` is deleted.

### 2. Remove `:parity` semantics

- Every `:parity` branch is deleted from the compiler, catalog, fields, schema and server, along
  with the boot warning that only `:parity` needed.
- `c.pipeline_semantics = :parity` raises at boot with "`:parity` was removed in 0.2.0 (ADR 0017);
  delete this line". `c.pipeline_semantics = :fixed` still works but logs a deprecation warning,
  and the option is removed in the release after.
- The `RORMCP_SEMANTICS` switch in the dummy app goes away.
- This is a breaking change, so the minor version goes up (0.2.0). Only apps that copied the
  setting from DEVELOPMENT.md are affected, and the README already told them not to run it.

### 3. Keep the harness, without Django

**Kept:** the dummy app, the Python client (`mcp_parity.py`, `sdk_smoke.py`), the pipelines, the
fixtures, `expected/fixed*` and `bin/ci-parity`. That is the end-to-end suite. Re-recording the
golden files (`mcp_parity.py record`) now records from the dummy app itself. A recording is accepted
only after its diff has been reviewed, which is how `expected/fixed` already works. The client
already supports this: `record --base-url http://127.0.0.1:3765 --expected …`. Only its defaults
change, to the dummy app's port (3765) and `expected/fixed`.

**Deleted:**
- `spec/parity/django_app/`, `expected/django*`, `bin/django-server` and `client/compare_dbs.py`;
- the Django lines in `requirements.txt` (only the MCP client stays);
- the `django-mcp-server` submodule, along with `.gitmodules` and the `git submodule update`
  step in the docs.

**CI:** the parity job loses its `semantics` axis, so it runs three jobs (one per database)
instead of six.

**Not done here:** renaming `spec/parity/` (say, to `spec/e2e/`). The name is stale, but renaming
touches every script, the CI workflow and the docs for no change in behaviour. It is a separate,
mechanical PR.

### 4. Credit and docs

- `LICENSE` keeps the django-mcp-server copyright notice. The tool text and the schema format are
  still derived from it, and MIT requires the notice whatever we change later.
- README keeps a single line of credit ("inspired by and originally ported from
  django-mcp-server") and loses the `:parity` warning along with the option.
- This ADR supersedes ADR 0008: with no `:parity` there is no "differences from Django" table to
  maintain. DEVELOPMENT.md keeps a short "Coming from django-mcp-server" section that maps the API,
  for people migrating, and says it is no longer maintained.
- CLAUDE.md: drop the parity rules (mirror the Django app, never hand-edit `expected/django`,
  `PYTHONHASHSEED`, "the reference app is the spec") and the submodule instructions.

## Consequences

### Pros

- One compiler path. Every future change to `$lookup`, `$group` or fields is written and reviewed
  once, and the unsafe mode is gone for good.
- We can improve the tool description for today's models, and add features (ADR 0016) without
  asking how Django would do it.
- CI goes from six parity jobs to three. Contributors no longer need Python 3, Django and a
  submodule to change the gem, only a Python MCP client to run the end-to-end suite.
- The repo loses about 3 MB of reference app, golden files and vendored source.

### Cons

- **Nothing checks us against Django any more.** If a user moves from django-mcp-server and an
  answer differs, we can no longer say whether that is intended. The recorded `expected/django`
  files stay in git history (the last commit before removal is named in the CHANGELOG) for anyone
  who needs to compare.
- **Breaking for `:parity` users.** An app that sets it fails at boot after upgrading. The error says
  what to do, but its clients will now see `:fixed` answers: stages applied in order, `$sort` only
  `1`/`-1`, row limits.
- **The `expected/fixed` recordings become the only judge.** They were reviewed against Django
  output, so they were checked twice. From now on a wrong recording that gets accepted in review
  stays wrong. The contract spec (ADR 0007) is the second check, so changes to `:fixed` should come
  with a contract-spec row, not only a re-recording.
- Wording changes to the tool description stop being free once users tune prompts around them, so
  we treat them like API changes and give them a CHANGELOG entry.

### Edge cases

- **Apps that never set `pipeline_semantics`** already run `:fixed`. Nothing changes for them except
  the deprecation of an option they don't use.
- **Toolsets and collections** are untouched by this ADR. `:parity` never affected toolsets, and
  collections lose only the `:parity` code paths.
- **Stateless servers, renderers (CSV and JSONL) and the safety envelope** already behaved the same
  in both modes, so none of them changes.
- **The golden files are per database.** `expected/fixed`, `fixed-postgresql` and `fixed-mysql`
  stay. Order-dependent answers already differ by database, and that is still recorded, not
  normalized away.
- **ADR history.** ADRs 0002–0015 discuss `:parity` in their reasoning. They stay as written. Where
  a decision applied "in both semantics" (ADR 0004), it simply applies now.
- **Bisecting.** Commits before the removal still need the submodule. Checking one out and running
  `git submodule update --init` keeps working, because the fork stays on GitHub.

### Order of work (one PR each)

1. Accept this ADR; update CLAUDE.md, PLAN.md, DEVELOPMENT.md and the ADR index.
2. Remove the `:parity` code paths, the dummy-app switch and the parity half of the CI matrix;
   make the setting raise; release 0.2.0.
3. Delete the Django app, `expected/django*`, the submodule and the query-text generator.
4. (Optional) Rename `spec/parity/` → `spec/e2e/`.
