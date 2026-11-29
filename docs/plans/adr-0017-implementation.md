# Implementation plan: ADR 0017 (django-mcp-server is no longer the spec)

Status: Draft, to be done after ADR 0017 is accepted. Four PRs, merged in order. Each one leaves
`main` green.

| PR | What | Release | Size |
|---|---|---|---|
| 1 | Docs: the gem is its own spec | none | S |
| 2 | Remove `:parity` from the code and CI | **0.2.0** (breaking) | L |
| 3 | Delete the Django reference app, golden files and submodule | 0.2.0 or later, no gem change | M |
| 4 | Rename `spec/parity/` to `spec/e2e/` (optional) | none | S |

PR 2 must merge before PR 3: until `:parity` is gone, `expected/django*` is still what checks it.

---

## PR 1: Docs

No code. It makes the decision visible before anything is deleted.

- `docs/adr/0017-…`: Status → Accepted. `docs/adr/0008-…`: Status → Superseded by 0017. Fix both
  rows in `docs/adr/README.md`.
- `CLAUDE.md`:
  - drop the "Parity harness" section, the mirroring rules, `PYTHONHASHSEED`, "the reference app is
    the spec", and the submodule paragraph;
  - change "What this is" from "ports django-mcp-server" to a description of the gem;
  - mark the Python commands as "until PR 3".
- `PLAN.md`:
  - §1: the goal is the gem, not the port;
  - §1A: move to `docs/history/django-mcp-server-0.5.7.md`, or delete it, since git keeps it. The
    PLAN keeps one line pointing at it;
  - §1B: drop the `:parity` column of the deviations table and keep the `:fixed` behaviour as the
    spec. Rename C16 "Test suite + dummy app + end-to-end harness";
  - §2, §10.2: delete;
  - §7: the end-to-end suite replays `expected/fixed*`;
  - §8: add M8 "Own spec" with PRs 2–4 as its contents.
- `DEVELOPMENT.md`:
  - shrink the "Pipeline semantics" section to a note that says `:parity` will be removed in 0.2.0;
  - mark "Coming from django-mcp-server" as kept for migration and not maintained.
- `README.md`: nothing yet. The `:parity` warning stays until the option is gone (PR 2).
- Memory note `django-parity-dropped`: update to "decided in ADR 0017".

**Done when** a reader of CLAUDE.md and PLAN.md is no longer told to check behaviour against Django.

---

## PR 2: Remove `:parity` (release 0.2.0)

### 2.1 Pin test coverage first (separate commit, before deleting anything)

This is the main risk. `spec/ror_mcp/pipeline/compiler_spec.rb` runs its 47 examples in
`:parity` (its helper at line 30 passes `semantics: :parity`), and `query_tool_spec.rb` sets
`:parity` for all 8 of its examples. Deleting the mode as it stands would silently drop compiler
coverage.

For each example in those two files, choose one:

| Example tests… | Action |
|---|---|
| behaviour that is the same in both modes (most of `$match`, `$text`, `$group` arithmetic, the encodings) | switch it to `:fixed` and keep it |
| a quirk `:fixed` corrects (PLAN §1B table: `$skip` after `$limit`, `$sort` ≠ `1` meaning descending, `$project: {f: 0}` ignored, unrestricted `alias.field`, raw `[]`) | delete it, after checking that `fixed_semantics_spec.rb` or `fixed_contract_spec.rb` covers the corrected behaviour; if neither does, add the example there first |
| something `:fixed` does differently but neither spec covers | write the `:fixed` example first |

Also:
- `fixed_semantics_spec.rb:243`: "leaves `$group` unbounded under `:parity`". Delete it.
- `same_database_spec.rb:59` and `:86`: delete the `:parity` case and keep the `:fixed` one.
- `configuration_spec.rb`: rewrite for the new setter (2.2).

Check: run `bundle exec rspec` on SQLite, PostgreSQL and MySQL **before** touching `lib/`, so
the converted suite is green on today's code.

### 2.2 Configuration

`lib/ror_mcp/configuration.rb`:
- `pipeline_semantics = :parity` (or `"parity"`) raises `ConfigurationError`, "`:parity` was
  removed in 0.2.0 (ADR 0017); delete this line".
- `= :fixed` logs one deprecation warning and does nothing. Anything else raises, as today.
- Remove `attr_reader :pipeline_semantics` and `PIPELINE_SEMANTICS`.
- `lib/generators/ror_mcp/install/templates/initializer.rb.tt:21`: delete the line.

### 2.3 Remove the `semantics:` parameter

These callers read `pipeline_semantics` or pass `semantics:`, and all of them change in one commit:
- `Executor#initialize` (`executor.rb:8`);
- `QueryTool.description` (`query_tool.rb:35`);
- `Compiler#initialize` (`compiler.rb:29`);
- `Pipeline::Catalog.new(…, semantics:)` and its callers;
- the specs that pass `semantics:`.

### 2.4 Make the `fixed?` branches unconditional

Keep the `:fixed` branch, delete the other one, and delete `fixed?` itself (`catalog.rb:23`,
`compiler.rb:75`).

| File | Places | What goes |
|---|---|---|
| `pipeline/compiler.rb` | 117, 150, 157, 175, 183, 245, 278, 299, 348, 406, 434, 437 | the `@high`/`@skip` slicing (`:37–38`); the "sliced QuerySet can't be filtered" error; the derived-table aggregate (`:418`); `@fields.columns` without `$project`. `fixed_window` and `materialize!` become the only path |
| `pipeline/catalog.rb` | 47, 63, 79 | the model-name lookup fallback; `nil`, which meant "everything" |
| `pipeline/fields.rb` | 60–61, 79 | `collection_for(reflection.klass)`; `computed_by_model`, if nothing else uses it |
| `pipeline/lookups.rb` | 27, 52 | the parity `register` path (the `localField.replace("_id", "")` mangling); `register_fixed` becomes `register` |
| `schema.rb` | 53, 104 | the `published_models.include?` branch |
| `server.rb` | 101–110 | the `:parity`-only boot warning about `fields` not restricting queries |
| `collection.rb` | 116, 122 | comments only: drop "(`:fixed` semantics)" |

Then delete the comments that explain `:parity` (`grep -rn "parity\|django" lib`). The exceptions
are `PythonRepr` and the DRF-encoding comments, which still describe real behaviour. Expect a net
deletion of a few hundred lines.

### 2.5 Dummy app and CI

- `spec/dummy/config/initializers/ror_mcp.rb:5`: delete the `RORMCP_SEMANTICS` line and change the
  comments ("Mirrors …django_app…") to describe the dummy app itself. Server names
  (`parity-shop`, `parity-analytics`) and the `parity-secret` token **stay**: they are in the
  recordings, and renaming them is PR 4.
- Comments in `spec/dummy/app/mcp/**` and `spec/dummy/config/routes.rb` about `:parity` mode: delete
  them.
- `spec/parity/bin/ci-parity`: always use `expected/fixed$suffix` and drop `RORMCP_SEMANTICS`.
- `.github/workflows/ci.yml`: drop the `semantics` axis and the `RORMCP_SEMANTICS` env var, and
  name the job `e2e (${{ matrix.db }})`. That gives 3 jobs instead of 6. `main` has no branch
  protection today, so no required checks need updating; if protection is added before this
  merges, update its job names.

### 2.6 Release

- `README.md`: remove the `:parity` warning (around line 452) and the `pipeline_semantics` line from
  the configuration block.
- `CHANGELOG.md`, `## 0.2.0`, **Breaking**: `:parity` removed, setting it raises; setting
  `pipeline_semantics` is deprecated. Name the last commit with `expected/django` (which is
  PR 3's parent) once PR 3 has merged.
- `lib/ror_mcp/version.rb`: `0.2.0`. Tag `v0.2.0` after merging.

### Verification

- `bundle exec rspec`: SQLite, PostgreSQL and MySQL, and the Rails 7.1 gemfile.
- `bundle exec rubocop`.
- `spec/parity/bin/ci-parity` on all three databases: `expected/fixed*` unchanged. **No
  re-recording in this PR.** Any diff in the recordings means `:fixed` behaviour changed, which is
  a bug here.
- `(cd spec/dummy && bin/rails ror_mcp:describe && bin/rails ror_mcp:check)`. Compare the
  `describe` output with `main` before the change: it must be identical.
- A fresh `rails new` app with the gem from the branch: run `rails g ror_mcp:install`, boot it,
  set `pipeline_semantics = :parity`, and check that boot fails with the new message.

---

## PR 3: Delete Django

**Deleted:**
- `spec/parity/django_app/`, `spec/parity/expected/django{,-postgresql,-mysql}/`;
- `spec/parity/bin/django-server`, `spec/parity/bin/generate-query-tool-text`,
  `spec/parity/client/compare_dbs.py`;
- the submodule: `git submodule deinit -f django-mcp-server && git rm django-mcp-server`, then
  delete `.gitmodules` and `.git/modules/django-mcp-server`.

**Changed:**
- `lib/ror_mcp/tools/query_tool_text.rb`: remove the "GENERATED by …" header and turn it into
  plain source. **Do not change the text**: its typos and trailing spaces are in the recordings.
  Cleaning them up is a separate PR that updates `expected/fixed*` and gets a CHANGELOG entry.
- `spec/parity/requirements.txt`: keep only the MCP client. Lift the `mcp==1.30.0` pin, which was
  there only because of django-mcp-server, after checking that `mcp_parity.py` and `sdk_smoke.py`
  pass with the current `mcp` 2.x.
- `.github/dependabot.yml`: add the `pip` ecosystem for `spec/parity` and drop the comment about the
  Django baseline.
- `spec/parity/client/mcp_parity.py`: default `--base-url` to `http://127.0.0.1:3765` and
  `--expected` to `expected/fixed`, and change the docstring to "record from the dummy app, review
  the diff".
- `spec/parity/README.md`: rewrite as the end-to-end suite's README (what it checks, how to run it,
  how to re-record and review).
- `CLAUDE.md`, `DEVELOPMENT.md`: remove the Python reference-app commands and `git submodule update
  --init`.

**Kept:** `LICENSE` (the django-mcp-server notice) and the README credit line.

### Verification

- A **fresh clone without `--recurse-submodules`** passes `bundle exec rspec`, `ci-parity` on all
  three databases, and `sdk_smoke.py`.
- `grep -rni "django" . --exclude-dir={vendor,.git,docs/adr}` matches only `LICENSE`, the README
  credit line, the CHANGELOG and DEVELOPMENT.md's migration section.
- `mcp_parity.py record` into a temp directory gives no diff against `expected/fixed`. That proves
  the suite can re-record itself.

---

## PR 4 (optional): Rename to `spec/e2e/`

A mechanical change: `git mv spec/parity spec/e2e`, `ci-parity` → `ci-e2e`, `mcp_parity.py` →
`mcp_e2e.py`, and update the paths in CI, `spec_helper.rb:13`, the docs and the scripts.
Optionally rename `parity-shop` and `parity-analytics` to `e2e-*`. That changes `serverInfo.name`
in every recording, so it needs one reviewed re-record.

---

## Risks

| Risk | Mitigation |
|---|---|
| Compiler coverage lost along with `:parity` examples | Step 2.1 runs first, as its own commit, and is green before any `lib/` change |
| A `:fixed` behaviour changes by accident while branches are deleted | `expected/fixed*` must not change in PR 2; `ror_mcp:describe` output is identical |
| A user's app sets `:parity` | It fails at boot with a fix in the message; CHANGELOG under **Breaking**; users pinned to `v0.1.3` are unaffected until they upgrade |
| The Python client breaks on `mcp` 2.x after unpinning | Unpin in PR 3 only after both client scripts pass; otherwise keep the pin and drop only the reason comment |
| Conflict with ADR 0016 work (#53) | None in code: 0016 touches `Server#build`, `Toolset` and the config, while this plan touches the compiler, catalog, fields, lookups and schema. Only the ADR index line conflicts |
