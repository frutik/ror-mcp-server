# Changelog

## 0.2.1 — 2026-11-29

### Fixed

These change `:fixed` only; `:parity` is unchanged except for the `_id: {}` crash.

- A `$limit` followed by `$match` or `$sort` no longer gets cut down to `default_limit`.
- `{"$project": {"_id": 0}}` drops `id` and keeps the other fields. A `$project` that leaves no
  fields is an error. Before, both returned every published field.
- `$group` without accumulators gives one row per group. Before, it gave one row per record.
- `{"$group": {"_id": {}}}` without accumulators no longer raises. `:fixed` gives one empty group
  when any row matches, none otherwise; `:parity` returns every row, as django-mcp-server does.

## 0.2.0 — 2026-11-29

### Added

- `skills:` on a server publishes `SKILL.md` playbooks through the MCP Skills extension
  (`io.modelcontextprotocol/skills`), and `rails g ror_mcp:skill` writes one. A bad skill fails boot
  and `ror_mcp:check`; `ror_mcp:describe` lists skills. In development an edited skill reloads, and
  `.rb` files in a skill are not autoloaded. ADR 0016.

- `confirm:` on a `writes: true` tool asks the user before it runs, through MCP elicitation
  (`input_required`, MCP 2026-07-28). Stateless servers only; clients without form elicitation
  get an error and the tool does not run. The answer is sealed and bound to the tool, its
  arguments and the server (`request_state_key`, default from `secret_key_base`). `on_tool`
  events carry `confirmation`. An accepted answer is not single-use: resending it within 10
  minutes runs the tool again, so `confirm:` tools must be safe to repeat. ADR 0016.

## 0.1.3 — 2026-10-24

### Added

- `:fixed`: `$group` takes MongoDB's `{"$count": {}}` accumulator, counting rows like `{"$count": 1}`. `:parity`
  keeps django-mcp-server's error.

## 0.1.2 — 2026-10-24

Security fixes from a review of `:fixed` semantics, the read-only envelope and the HTTP endpoint, plus new
settings for them. Upgrading from 0.1.1 needs no code change unless one of these applies:

### Upgrading

- A browser page on another origin now gets `403` (non-browser MCP clients send no `Origin` and are unaffected).
  List browser apps in `c.allowed_origins`, or set `allowed_origins: :any` on a server.
- `:fixed`: a `$group` with more than `max_limit` groups (1000 by default) is now an error; narrow it with `$match`.
  `max_limit` also caps queries when `default_limit` is nil.
- Two models joined through `$lookup` must share a connection class; models on separate connection classes no
  longer join, even if their configuration names the same database.

### Security

- `:fixed`: a `$lookup` that names a second collection for a reference another `$lookup` already joined is now
  rejected. Such a query used to read one collection's rows under the other's fields, so a more restricted
  collection could expose rows its `scope` excludes. One collection under several aliases still works.
- `:fixed`: a `$lookup` now applies the target collection's `scope` whenever it restricts rows. Scopes that did so
  without a `where`, `joins` or `limit` on the relation (a `from` subquery, `offset`, `having`) were dropped, and the
  join read the whole table.
- A collection `scope` with `limit` or `offset` now bounds the collection's rows. Pipeline stages used to replace
  that window (`limit(0)` published every row, a `$match` reached rows past the limit); the scope is now a derived
  table that stages work inside, in both semantics.
- References and `$lookup` between collections now require the same connection class. The check compared only
  adapter and database name, and answered "same" when a connection was missing, so two databases sharing a name
  (two hosts, or SQLite `:memory:`) passed and the join read the queried database's same-named table. One check
  now serves the schema and the compiler.
- Read-only tools: Rails' write check now applies even when `ActiveRecord::Base` has no connection (it used to be
  skipped along with the rest of the envelope). New `databases AnalyticsRecord, …` on a toolset: read-only tools
  also get a rolled-back read-only transaction on those databases, and a listed database without a connection
  fails the call.
- `:fixed`: `max_limit` caps every query, also when `default_limit` is nil; it used to cap only an explicit or
  default limit. A `$group` with more than `max_limit` groups is refused with an error instead of returning them
  all (its output can't be paged, so cutting it short would look complete).
- Endpoints validate `Origin`, as the MCP transport spec requires: a browser request from another origin gets 403
  before authentication, for every method. Requests without `Origin` (non-browser clients) and from the server's
  own origin pass. New `c.allowed_origins` (global, or `allowed_origins:` per server; `:any` turns it off). The
  docs no longer claim Rails' `config.hosts` checks `Origin`; it checks `Host`.
- Sessions: a session id is issued only when `initialize` succeeds (a malformed one used to allocate a session that
  never went away). `:memory` sessions now expire (14 days, like `:cache`) and are capped at 10,000, oldest first;
  `SessionStore::Memory.new(expires_in:, max:)` sets other bounds.
- New `c.max_request_bytes` (4 MiB): a larger POST body gets 413. The endpoint reads the body with that bound once,
  before parsing; it used to read and parse the whole body to spot `initialize`, ahead of the SDK's own bound.

### Added

- `c.allowed_origins` / `allowed_origins:` per server, `c.max_request_bytes`, `databases` on toolsets, and
  `SessionStore::Memory.new(expires_in:, max:)` (see above).
- Architecture decision records in `docs/adr/`.

### Fixed

- `:fixed`: a `$match` or `$sort` after a `$limit`/`$skip` window taken without `$sort` no longer fails with
  "The method .reorder() must contain arguments".
- Documented: a collection's primary key is always addressable as `_id` / `pk`, even when `fields` leaves it out
  (`fields` decides whether rows and the schema show it). `:fixed`: `alias._id` after a `$lookup` now means the
  joined collection's primary key, like `alias.pk`; it used to fail.

### Docs

- Docs and the collection generator write `instructions` as a quoted heredoc (`<<~'TXT'`): in an interpolating
  one, Ruby reads `#$name` / `#@name` in pipeline examples as variables and the text silently loses them.

## 0.1.1 — 2026-10-24

Version bump only; no functional changes since 0.1.0.

## 0.1.0 — 2026-10-24

First release: a Rails port of [django-mcp-server](https://github.com/omarbenhamid/django-mcp-server).

- MCP servers as Rack endpoints on the official `mcp` gem: `RorMcp.configure`, several servers,
  global or per-server `authenticate`, Django-style sessions (`:memory`, `:cache`, custom), stateless servers,
  `get_server_instructions`, `RorMcp::Engine` / `RorMcp.endpoint(:name)`.
- `RorMcp::Collection`: ActiveRecord models published as collections with a field whitelist,
  `scope(context)`, search fields, `extra_filters`, computed fields, `describe` / `choice_labels` /
  `description`, `reference`, `max_limit`, `connects_to`, `routing_field`, CSV / JSONL / embedded-resource output.
- `query_data_collections` with django-mcp-server's description and pipeline syntax: `$match` (incl. `$text`,
  extended operators), `$search`, `$lookup`, `$sort`, `$skip`, `$limit`, `$project`, `$group`.
- `:parity` semantics reproduce django-mcp-server answer for answer (verified against a Django reference app);
  `:fixed` semantics (default) correct its leaks and quirks (PLAN §1B).
- `RorMcp::Toolset`: Ruby methods as tools with declared parameters, FastMCP's result conversion,
  `serialize_with`, `writes: true`.
- Safety envelope: read-only transaction, statement timeout, replica role; default/max limits (`:fixed`);
  description budget; `query.ror_mcp` / `tool.ror_mcp` instrumentation.
- Generators `ror_mcp:install`, `ror_mcp:collection`, `ror_mcp:toolset`; rake `ror_mcp:describe`, `ror_mcp:check`.
- Verified on SQLite, PostgreSQL and MySQL; Ruby 3.2+, Rails 7.1+.
