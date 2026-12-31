# Changelog

## [0.4.63] - 2026-12-31

### Added
- Opt into a bounded all-domain expertise inventory through `get_expertise`, with distinct current source-backed owner/domain pairs and explicit completeness. Existing exact-domain and nil lookups retain their behavior.

## [0.4.62] - 2026-12-30

### Fixed
- Resolve the normal published dependency contract using `legion-data >= 1.11.13`, without a sibling checkout or pending release.
- Preserve atomic capped retrieval boosts with native named-model scalar updates, including NULL confidence, visibility and current-source guards.
- Keep expertise writes bounded and conditional through native named-model CTE queries, retaining newer ingestion, shutdown and duplicate-row behavior.

## [0.4.61] - 2026-12-30

### Fixed
- Reconcile expertise batching, shutdown deferral, host-owned retries and current-source retrieval in one release.
- Keep staged, expired, forgotten and archived evidence out of retrieval, traversal, export and expertise coverage.
- Preserve ordinary source context in results and reinforce only still-current rows atomically.
- Use native structured LLM calls for GAS and identify Apollo model-call telemetry without GAIA attribution.

### Changed
- Require `legion-data >= 1.11.18` for named atomic reinforcement and batched expertise writes. CI and packaged installations resolve published gems; local development may use the real guarded sibling under the same contract.
- Retire the unshipped Mesh departure-policy API; preserve published adapter and redistribution compatibility.

## [0.4.60] - 2026-12-27

### Fixed
- Disable DNS bootstrap during verification and isolate standalone GAS startup from operator settings.
- Apply retrieval confidence boosts to the current stored value, preserving concurrent increments and the 1.0 cap without additional database requests.

### Changed
- Run pull-request tests and Bundler Audit against the complete tested LLM, shared LLM and MCP companion revisions. Keep local, main and scheduled bundles on published gems and reject incomplete PR companion sets.

## [0.4.59] - 2026-12-27

### Added
- Let an authorized local plan check a confirmed departure against current, public expertise. A sole match requests independent verification. No notice, tool or remote action is registered.

### Fixed
- Disable DNS bootstrap during verification and isolate standalone GAS startup from operator settings.
- Require `legion-transport >= 1.4.32` for `Message#publish!` and `Legion::Transport::PublishRejected` when dispatching queries, ingestion and writeback.
- Count distinct expertise owners in one query for the existing departure report. An equivalent Unicode domain held by another agent prevents a sole-expert claim for a plan.
- Keep retry counting and settlement with the host subscription. Use the host’s task-aware publisher when available and retain RPC reply fields on older hosts.
- Refresh expertise in batches of agent and domain pairs. The default `expertise.aggregate_batch_size` is 250. Preserve newer ingestion, refresh existing activity timestamps and stop between batches during shutdown.

### Changed
- Run pull-request tests and Bundler Audit against the complete tested LLM, shared LLM and MCP companion revisions. Keep local, main and scheduled bundles on published gems and reject incomplete PR companion sets.

## [0.4.57] - 2026-12-24

### Fixed
- Require `legion-transport >= 1.4.32` for `Message#publish!` and `Legion::Transport::PublishRejected` when dispatching queries, ingestion and writeback.
- Let local retrieval narrow the ranked candidates to a set of entry IDs within the existing ownership and visibility checks.
- Log a native `gaia_llm_call` event at the `unknown` level before embedding, entity extraction, contradiction checks and GAS model calls. Include operation and input size without source text.
- Exclude superseded and expired entries before semantic ranking and chronological browsing. These rows receive no query boosts or access records.
- Allow a local writer to stage new candidates with `is_latest: false` until it confirms their source revision. Duplicate writes preserve the existing entry's visibility.

## [0.4.55] - 2026-12-21

### Added
- Rank approved local excerpts with `Legion::Extensions::Apollo::Helpers::ReferenceEvidence.reference_evidence`. The caller supplies the scope and matching block. A missing matcher produces no evidence.
- Configure reference counts, rarity smoothing, visibility depth, writeback tag budgets, corroboration scans, re-embedding batches and departure severity under `extensions.apollo`. Reference and visibility ceilings still apply.
- Configure query status filters, the minimum semantic search length, tag matching and ingestion limits, SQLite decay pages, contradiction confidence, the synthesis fact minimum and watchdog history under `extensions.apollo`.

### Changed
- Register Apollo defaults once with `legion-settings >= 1.4.5`. Hosted and standalone calls now use the framework's merged settings and request overlays. Report exceptions through `legion-logging >= 1.5.0`.
- Use the canonical Apollo and Identity models in `legion-data >= 1.11.8` for service reads, writes and graph traversal. Semantic search uses the registered Entry model and no longer accepts a caller-selected database.
- Require routed embedding provenance from `legion-llm >= 0.16.18`. CI now uses the published dependencies for all checks.
- Delegate retry scheduling and reply confirmations to the host subscription and transport publisher. Preserve the original message ID and RPC routing on retry.
- Validate all five search schemas in the standalone suite without installing the host. Exercise the real MCP adapter separately in `spec/fixtures/apollo_search_tools.rb`.
- Report the original exception and operation through the framework. Keep audit failure responses generic and omit request data from logging context.
- `Legion::Extensions::Apollo::GaiaIntegration.publish_insight` and `Legion::Extensions::Apollo::GaiaIntegration.publishable?` accept `insight:` and honor the configured confidence and novelty gates.
- Share Apollo entry visibility rules across HTTP, broker messages, runner calls, research writeback and graph queries.
- Reject wrapped evidence and legacy owner digests before ranking or delivery. Report private audit failures as `audit_processing_failed` without exposing their content.

### Fixed
- Require both an active global data connection and the operation's optional models. Retained model classes can no longer route requests into a disconnected database or leave the health endpoint reporting success.
- Limit reads to verified ownership paths when identity or group membership models are unavailable.
- Load Apollo defaults for standalone publication and client queries before extension startup. HTTP search, retrieval and traversal now respect the configured runner defaults.
- Reject GAIA relationship snapshots and private partner context before shared ingestion, model calls, broker publication, and automatic research writeback.
- Exclude legacy tracker tags and private source metadata from browsing, semantic ranking, every traversal hop, mesh redistribution, corroboration and document re-embedding. Reject inactive identity aliases and expired or stale team memberships.
- Check canonical inference messages for private metadata before research writeback. Disabled writeback consumers skip preparation and activation.
- Commit agent erasure and redaction together so a failed redaction rolls back the deletion.

## [0.4.54] - 2026-12-18

### Fixed
- Declare positive integer limits on the three Apollo knowledge search tools
  and the two request runners. MCP validates arguments before executing a search.
  Omitting the limit preserves the configured query or retrieval default.
- Describe numeric confidence, tag and status filters, and the retrieval skip flag
  with their native types.

## [0.4.51] - 2026-12-16

### Fixed
- Remove the unreachable GAS anticipation LLM/promotion path and its obsolete `max_anticipations` setting. Audit-derived private facts are not published to an unscoped pattern store (#44).
- Report the five executed GAS phases and remove the inactive `anticipations` result field. Preserve private fact deposition without speculative follow-up LLM calls.

## [0.4.50] - 2026-11-19

### Fixed
- Aggregate expertise counts and average confidence in the database, returning one row per agent and domain instead of loading every knowledge entry into Ruby. Preserve first-tag and general-domain fallbacks on PostgreSQL and SQLite.

## [0.4.49] - 2026-11-18

### Fixed
- Filter opt-in entity-watchdog task-log reads in SQL to global/public rows or private/team rows matching the running process principal or identity before log content leaves the database. Preserve restricted scope and principal through entity lookup and publication.
- Avoid delivering raw LLM audit events to disabled GAS subscribers; omit the audit queue binding on new disabled setups.

## [0.4.48] - 2026-11-18

### Fixed
- Disable GAS audit-event ingestion by default. Require explicit private principal scope and sanitized content before processing, reject sensitive-looking source and derived text, never deposit raw responses in mechanical mode, and restrict semantic relation lookup to the same principal (#47).

## [0.4.47] - 2026-11-18

### Fixed
- Scale the power-law decay exponent by the configured actor interval so hourly runs apply approximately one daily decay step instead of compounding 24 daily steps (#45).

## [0.4.46] - 2026-11-18

### Fixed
- Disable the entity watchdog's task-log scan by default. Opt in with `apollo.entity_watchdog.enabled: true` only where reading and publishing entities from recent task logs is intended and permitted; disabled scans never query `task_logs`.

## [0.4.45] - 2026-10-30

### Fixed
- Enforce caller scope on HTTP reads, deprecation, and every traversal hop; reject inaccessible seeds and hidden bridges, omit archived graph entries, and export only global confirmed mesh knowledge.
- Resolve HTTP ownership from authenticated framework principals, not request-body identity fields or receiving-process identity. Preserve explicit producer ownership and provenance through ingestion and writeback-store decoding; reject ownerless private/team writes.
- Restrict content-hash deduplication and race recovery to the same scope and private/team owner, preventing cross-owner IDs or confidence updates.
- Add `tag_match: :all` for conjunctive conversation tags while retaining default `:any`; apply confidence and source-agent exclusions to semantic queries, retrieval, and browse fallback.
- Dispatch canonical `legion.apollo` query/retrieve/traverse requests to the correct handlers and publish correlated, confirmed RabbitMQ replies. Preserve reply routing across retries and propagate unroutable, rejected, or timed-out publications.
- Preserve request filters, source metadata, and supplied embeddings on the wire; keep domain `content_type` in the JSON body without overriding the AMQP JSON content type.
- Use the released transport keyword envelope callback and reliable publisher for ingest/writeback. Preserve encrypted wire payloads and IV metadata, reject unaccepted publication without spooling, and support the in-process transport without database access.
- Request query embeddings for search and document embeddings for ingestion.
- Repair the writeback vectorizer's actual subscription receiver, reject failed generation/ingestion/publication, preserve source context and embedding provenance, and discard inbound routing metadata before forwarding to the store queue. Mandatory returns and bounded publisher confirms reach retry handling.
- Support SQLite JSON vectors/tags/provenance and native PostgreSQL vectors with portable traversal and SQLite decay; keep native entry IDs and matching query filters on both backends.
- Enforce embedding-space, model/revision, dimension, paired-prefix, and normalization compatibility before similarity, corroboration, or contradiction checks. Decode native PostgreSQL JSONB provenance and regenerate unknown legacy/precomputed document vectors instead of fabricating model identity.
- Dispatch GAS deposits and semantic lookups through callable Knowledge runner methods.
- Resolve unpublished companion dependencies before PR checks install the bundle, using exact commits and automatically returning to published gems when available. Preserve both Ruby test versions, full lint/security checks, and uploaded RSpec results without lowering runtime dependency floors.
- Keep actors limited to scheduling and delivery management; move expertise aggregation, entity-watchdog scanning, and contradiction workflows into runners, and keep utility helpers private and concern-prefixed.
- Reject failed ingest and writeback-store deliveries into bounded retries and dead-lettering instead of acknowledging unsuccessful runner results. Preserve correlated RPC retries without depending on the host task dispatcher's success envelope.
- Return explicit failures for unavailable models, semantic embedding errors, and failed GAS phases instead of reporting empty successful results. Read watchdog text from `TaskLog.entry`, retain failed texts for retry, and report accepted partial publications.
- Count distinct agents in expertise coverage and retain separate agent/domain groups even when identifiers contain colons.
- Accept both published legion-llm 0.16.9 flat embedding results and 0.16.10+ provenance results: flat results derive a stable deterministic space identity (instance-sourced `space_id`, mirroring the 0.16.10 identity fields) so semantic search and space-compatibility checks work on either release, and spaces carry over unchanged across the upgrade when the underlying identity does not.
- Parse the writeback integration specs' `APOLLO_RESULT=` payload to end of output instead of a single line, so the checks survive pretty-printed JSON dumps.

### Added
- Add bounded `Maintenance.reembed_entries` for legacy backfill and model/dimension migration, with resumable cursors, truthful partial failures, and unchanged content/hash/ownership/status.

### Changed
- Require `legion-transport >= 1.4.31` for the published keyword envelope API and fail-closed encryption contract.
- Use keyword-only arguments for Apollo-owned methods changed in this release and discard unused keywords with `**`; preserve required positional framework callbacks while dropping extra keywords before superclass dispatch.
- Require `legion-data >= 1.10.29` (migration 139) and `legion-llm >= 0.16.9` for ownership-scoped hash uniqueness and durable embedding provenance. The original content hash remains unchanged; published mainline migrations 137 and 138 remain untouched.
- Embedding routing remains solely owned by `legion-llm`; remove obsolete Apollo provider/model settings. Core-client legacy wire migration and synchronous remote retrieval remain outside this server release.
- Load standalone runners with their declared native dependencies, without adding LegionIO as a runtime or development dependency. Preserve the existing writeback helper entry points until their separate caller migration.

## [0.4.44] - 2026-10-30

### Fixed
- Preflight required Entry, Expertise, and AccessLog models before ingestion mutates data; unavailable deployments now log the missing components and return `apollo_data_not_available` without creating partial entries (#42).
- Refuse semantic queries that cannot be audited before embedding, lookup, or confidence boosts; preserve non-audited traversal only for the `unknown` agent.
- Require Relation persistence before bounded corroboration promotion; keep relation statistics optional when the relation model is unavailable.

## [0.4.43] - 2026-10-30

### Fixed
- Commit entry creation or corroboration, expertise bookkeeping, and ingest access logging as one transaction; queue contradiction work only after commit (#41).
- Roll back complete ingest state when any synchronous persistence side effect fails, including a corroboration confidence update.
- Recover content-hash races through a nested savepoint only when a committed winner exists; otherwise return a truthful failure without partial data.

## [0.4.42] - 2026-10-30

### Fixed
- Retain independently sourced candidate evidence during ingest and bootstrap exactly one fresh-store confirmation through the bounded corroboration checker (#40).
- Snapshot pre-existing confirmations so a bootstrap-derived confirmation cannot promote its paired candidate on a later scan or duplicate the relation.
- Preserve domain, type, access scope, provider, source-channel, private-owner, and team-membership corroboration boundaries during bootstrap.

## [0.4.41] - 2026-10-30

### Fixed
- Execute service-side deprecation, force decay, stale archival, and dispute resolution while retaining no-data client action envelopes (#39).
- Archive deprecated entries with retained reason/source metadata; make identical repeats idempotent and return truthful HTTP success, missing, unavailable, and persistence-failure responses.
- Apply the approved dispute policy: `accept`/`keep` confirms, `reject` archives, and invalid or non-disputed decisions leave state unchanged. Persist lifecycle status and decision metadata atomically.
- Keep force decay limited to confidence multiplication and use last-update-or-creation time for stale archival.
- Handle bodyless API requests and pass explicit payload hashes to the JSON helper so health, validation, and unavailable-data responses remain JSON.

## [0.4.40] - 2026-10-30

### Fixed
- Persist GAS synthesis through normal ingestion and report separate successful entry, failed entry, persisted relation, failed relation, and skipped relation counts (#38).
- Resolve graph sources from successful fact IDs, including deduplicated entries; reject missing endpoints, self-links, cross-scope links, weak/unsupported edges, and duplicate edges within a batch.
- Retain synthesis provenance for successfully stored sources and continue processing independent relations after a write failure.
- Include the existing GAS `supports_by` and `extends` relation types in the traversal vocabulary.

## [0.4.39] - 2026-10-29

### Fixed
- Load the GAS runner explicitly and return its module as the subscription receiver, so audit events call `Gas.process` instead of attempting to dispatch on a String (#37).

## [0.4.38] - 2026-10-29

### Fixed
- Recognize research tools in canonical `Response.tools`, including typed tool objects and symbol/string-keyed hashes, when deciding whether to capture writeback (#36).
- Preserve existing `tool_calls` and enrichment-based research detection; Apollo-only and non-research responses remain ineligible.

## [0.4.37] - 2026-10-29

### Fixed
- Dispatch the contradiction scanner through its actual actor entry point and deliberately invoke the internal private detector (#35).
- Snapshot pending work safely, continue after individual failures, and retain only failed items for a later scan.
- Commit contradiction relations and disputed statuses atomically after LLM checks; database failures roll back and remain retryable.

## [0.4.36] - 2026-10-29

### Fixed
- Declare all five Apollo exchange-to-queue bindings explicitly for the two-exchange topology instead of relying on single-exchange inference (#34).
- Bind the GAS subscription even when its queue class is already loaded; repeated startup remains idempotent.

## [0.4.35] - 2026-10-29

### Fixed
- Construct request query and ingest messages with keyword payloads so Ruby 3.4+ can publish them through the real transport classes (#33).
- Check the transport connection's actual session state instead of calling an unavailable top-level `connected?` API.

## [0.4.34] - 2026-10-29

### Fixed
- Scope ingestion and maintenance corroboration to matching domains, content types, access scopes, and eligible lifecycle states (#32).
- Reuse query visibility rules for private ownership and shared-team membership; unresolved ownership cannot corroborate restricted knowledge.
- Search past dependent sources instead of allowing the first same-source match to hide eligible independent evidence.

## [0.4.33] - 2026-10-29

### Fixed
- Bind semantic-search and graph-traversal values through Sequel, including tags, statuses, domains, ownership, limits, confidence thresholds, and traversal depth (#31).
- Bind vector literals and contradiction-query limits instead of interpolating values into SQL.

## [0.4.32] - 2026-10-29

### Fixed
- Preserve usable writeback embeddings during ingestion instead of generating them again, allowing storage-only nodes to persist vectors without an embedding provider (#30).
- Reject zero, nonnumeric, and nonfinite supplied vectors before persistence; retain the existing embedding fallback when no usable vector is supplied.

## [0.4.31] - 2026-10-29

### Fixed
- Detect embedding capability through the provider-agnostic SSOT router lane rather than an Ollama-specific availability check.

## [0.4.30] - 2026-07-31

### Removed
- **`apollo_setting` wrapper method deleted.** All 40 call sites across 10 files converted to direct bracket access against registered defaults in `default_settings`. Single source of truth for all Apollo configuration per standards section 3.

### Changed
- **Contradiction detection moved off the synchronous write path.** `handle_ingest` no longer blocks on `detect_contradictions`. When enabled, contradiction work is enqueued to the new `ContradictionScanner` interval actor (10-minute cadence, configurable via `apollo.actors.contradiction_interval`). The return payload retains a stable `contradictions: []` key.
- New setting `apollo.contradiction.enabled` (default: `false`) controls whether contradiction detection runs at all. When false, no LLM calls or vector scans are performed for contradiction purposes.
- Corrected CLAUDE.md backing store description from Azure to self-hosted PostgreSQL + pgvector.
- All helpers, runners, and actors now read settings via bracket access (`settings[:namespace][:key]`) instead of the removed `apollo_setting(*keys, default:)` proxy.

### Added
- `Actor::ContradictionScanner` — interval actor that drains a thread-safe queue of pending entries and runs `detect_contradictions` out-of-band from the write path.
- `contradiction_interval` setting under `apollo.actors` (default: 600 seconds).

## [0.4.27] - 2026-05-15

### Added
- `handle_ingest` now accepts and persists `access_scope`, `identity_principal_id`, `identity_id`, and `identity_canonical_name` to `apollo_entries`. These kwargs are injected automatically by `legion-apollo`'s identity middleware; no callers need updating. Defaults to `access_scope: 'global'` for backward compatibility.
- `build_semantic_search_sql` accepts an optional `requesting_principal_id:` kwarg and adds an access-scope SQL filter when provided: `global` entries are always visible, `team` entries are visible when the requesting principal shares a group membership with the submitter, and `private` entries are visible only to the owning principal (checked via both `identity_principal_id` FK and an `identities` subquery for multi-provider auth).
- `handle_query` and `retrieve_relevant` both accept and forward `requesting_principal_id:` to the SQL builder — covers the GAIA path (`handle_query`) and the direct-call path (`retrieve_relevant`).
- Browse-mode fallback in `handle_query` (`list_entries_chronologically`) also applies the same access-scope filter when `requesting_principal_id:` is provided.
- Private-entry dedup guard in `active_duplicate_for_hash`: when `access_scope: 'private'` and `identity_principal_id` is set, the dedup query is scoped per-principal so two different principals writing identical content each get their own row.

### Fixed
- `handle_erasure_request` now clears `identity_principal_id`, `identity_id`, and `identity_canonical_name` on confirmed (redacted) entries in addition to the existing `source_agent`/`source_provider`/`source_channel` redaction — GDPR right-to-erasure compliance gap.

## [0.4.26] - 2026-05-11

### Fixed
- Handle `Sequel::UniqueConstraintViolation` in `create_candidate_entry` gracefully — a race condition during concurrent knowledge ingestion can cause two threads to pass the content_hash dedup check simultaneously and both attempt to insert the same row. On collision, the rescue block now looks up the existing winner row by content_hash (excluding archived) and returns its ID so the caller continues normally (access log, contradiction detection, etc.) instead of propagating a database error.
- Added `Sequel::UniqueConstraintViolation` stub to the test-only Sequel shim so the race-condition rescue path is exercisable in unit tests without a live database.

## [0.4.25] - 2026-05-08

### Fixed
- Entity watchdog now remembers processed task-log text during the process lifetime so unchanged logs do not trigger repeated structured LLM extraction on every watchdog interval.

## [0.4.24] - 2026-05-07

### Fixed
- Prevent zero-vector embeddings from being stored as valid semantic vectors when LLM embedding is unavailable.
- Avoid self-referential corroboration relations, bound corroboration maintenance scans, and preserve valid decay age filtering.
- Parse structured GAS LLM phase responses from `result[:data]` before falling back to JSON strings.
- Make Apollo write-privilege memoization thread-safe.

## [0.4.23] - 2026-05-06

### Fixed
- Apollo data model access now prefers the namespaced `Legion::Data::Model::Apollo::*` classes introduced by the legion-data schema cleanup while retaining fallback compatibility with the legacy `ApolloEntry`, `ApolloRelation`, `ApolloAccessLog`, and `ApolloExpertise` constants.

### Changed
- Apollo defaults are now declared directly in `Apollo.default_settings`, and Apollo helpers, runners, actors, and API paths use `Legion::Logging::Helper`, `Legion::Settings::Helper`, and `Legion::JSON` helper methods instead of direct logging/settings/JSON calls.

## [0.4.22] - 2026-04-28

### Fixed
- `/api/apollo/stats` now returns the health UI metrics Interlink expects: `recent_24h`, `avg_confidence`, and a synthesized `by_status["active"]` count for non-archived entries. This keeps the Knowledge Health cards populated instead of rendering missing values. Fixes #16.

## [0.4.21] - 2026-04-27

### Changed
- `Apollo::Runners::Knowledge#handle_ingest` now emits warn-level logs on the three early-return failure paths (nil/blank content, nil content_type, apollo_data_not_available). Companion to PR #15: that PR added `handle_exception` to the rescue paths; this PR closes the silent-failure window for the early-return paths that fire BEFORE any rescue would. Tag values in the log line are sanitized via `gsub(/[\r\n]+/, ' ')` to prevent log-line injection from caller-controlled tags.

## [0.4.20] - 2026-04-25

### Fixed
- `Knowledge#handle_ingest` now sanitizes stored content for PostgreSQL by scrubbing invalid UTF-8 and removing null bytes before inserts.
- `Knowledge#handle_ingest` now truncates short metadata fields to schema-safe lengths before writing entries.
- `Knowledge#handle_query` now treats very short queries as browse/list requests, returning recent non-archived entries without embedding noise while preserving explicit status filters.
- `Knowledge` Sequel rescue paths now log exception class, message, and a short backtrace before returning structured errors.
- Apollo runners and actors now emit debug/info lifecycle logs around ingest, query, browse, maintenance, expertise, entity extraction, writeback vectorization, entity watchdog, and GAS pipeline paths so debug-level logging can trace workflows end to end.

## [0.4.19] - 2026-04-24

### Fixed
- `store_knowledge` no longer rejects LLM-provided content_type values — normalizes free-form strings (`"reasoning"`, `"text"`, `"text/plain"`, `":fact"`, `"inference"`) to valid symbols via alias map with `:observation` fallback
- `GaiaIntegration.publish_insight` now passes `:observation` instead of the domain string as content_type (was sending `"general"` or domain names which failed validation)
- `llm_detects_conflict?` truncates content to 4000 chars before sending to LLM to prevent context overflow errors (was passing full entry content, hitting 65536-token limit)

## [0.4.18] - 2026-04-24

### Fixed
- `store_knowledge`, `query_knowledge`, `related_entries` now execute directly when PostgreSQL is available instead of returning unexecuted command hashes — MCP tool calls were returning dispatch payloads (`{action: :query, ...}`) as their result, making the knowledge base unsearchable via LLM tools
- `query_knowledge` and `retrieve_relevant` now include `candidate` status in default search filters so newly stored entries are immediately retrievable (previously only `confirmed` entries were returned)

### Changed
- Reduce `POWER_LAW_ALPHA` from 0.5 to 0.05 — decay was compounding hourly and crushing entry confidence within a day
- Reduce `DECAY_THRESHOLD` from 0.1 to 0.05 — entries were being archived too eagerly
- Decay cycle now operates on age in **days** instead of hours, preventing aggressive per-cycle compounding
- Add `DECAY_MIN_AGE_HOURS` (168h / 7 days) — entries younger than this are completely exempt from decay and archival
- `apply_decay` Ruby helper matches the new SQL behavior (days-based, minimum age guard)

## [0.4.17] - 2026-04-03

### Changed
- resolve rubocop Style/IfUnlessModifier offense in runners/knowledge.rb

## [0.4.16] - 2026-03-30

### Changed
- update to rubocop-legion 0.1.7, resolve all offenses

## [0.4.15] - 2026-03-28

### Changed
- Update exchange name from `apollo` to `legion.apollo` (unified naming convention)
- Update all queue names to use `legion.apollo.` prefix (ingest, query, writeback.store, writeback.vectorize, gas)
- Update all DLX references from `apollo.dlx` to `legion.apollo.dlx`
- Update all message routing keys to use `legion.apollo.` prefix

## [0.4.14] - 2026-03-27

### Fixed
- Replace `Legion::JSON.load` calls in `Runners::Gas` with `json_load` helper to satisfy CI Helper Migration lint

## [0.4.13] - 2026-03-27

### Changed
- Replace all `Legion::Logging.xxx(...)` calls in `lib/` with `log.xxx(...)` to satisfy CI Helper Migration lint check
- Add `log` module-function/class-method to `Runners::Gas`, `Helpers::Similarity`, `Helpers::Capability`, `Helpers::Confidence`, `Helpers::Writeback`, and `Helpers::EntityWatchdog`
- Instance methods in `Runners::Knowledge` use `log` via existing `Helpers::Lex` include

## [0.4.12] - 2026-03-27

### Fixed
- All bare `rescue` blocks in `lib/` now capture the exception as `=> e` and log `e.message` to satisfy the Rescue Logging lint rule

## [0.4.11] - 2026-03-27

### Fixed
- `handle_ingest`: made `content:` and `content_type:` optional with nil defaults, added `skip:` parameter for GAIA dream cycle phase wiring compatibility

## [0.4.10] - 2026-03-26

### Changed
- set remote_invocable? false for local dispatch

## [0.4.9] - 2026-03-25

### Changed
- `Helpers::Writeback#write_directly` now routes through `Legion::Apollo.ingest` when the core library is loaded, falling back to `Runners::Knowledge.handle_ingest` for backward compatibility when it is not

## [0.4.8] - 2026-03-25

### Changed
- Removed `Helpers::Embedding` direct Ollama bypass; all embedding generation now routes through `Legion::LLM::Embeddings.generate`
- `Runners::Knowledge`, `Helpers::Writeback`, and `Actor::WritebackVectorize` all use `Legion::LLM::Embeddings.generate` and extract `[:vector]` from the result hash
- Zero-vector fallback (`Array.new(1024, 0.0)`) preserved when LLM is unavailable or returns nil vector

### Removed
- `lib/legion/extensions/apollo/helpers/embedding.rb` — direct Faraday/Ollama embedding bypass (superseded by `Legion::LLM` provider routing)
- `spec/legion/extensions/apollo/helpers/embedding_spec.rb` — tests for removed helper

## [0.4.7] - 2026-03-25

### Added
- Knowledge capture writeback system: `Helpers::Writeback` evaluates LLM responses for Apollo ingest with echo chamber prevention
- `Helpers::TagNormalizer` for mechanical tag normalization (aliases, special chars, max 5)
- `Helpers::Capability` for detecting embed/write capabilities per node
- Writeback transport layer: `Messages::Writeback`, `Queues::WritebackStore`, `Queues::WritebackVectorize`
- Writeback subscription actors: `Actor::WritebackStore` (pre-embedded), `Actor::WritebackVectorize` (needs embedding)
- Content hash dedup in `Runners::Knowledge#handle_ingest` — collision boosts confidence instead of inserting
- Identity tracking: `submitted_by`, `submitted_from`, `content_hash` fields on knowledge entries

## [0.4.6] - 2026-03-25

### Added
- Apollo-specific embedding provider/model settings: `apollo.embedding.provider` and `apollo.embedding.model` override LLM defaults
- `embedding_opts` helper reads Apollo settings and passes `provider:`/`model:` to `Legion::LLM.embed`
- Local-first embedding: `detect_local_model` checks Ollama for pulled 1024-dim models (`mxbai-embed-large`, `bge-large`, `snowflake-arctic-embed`) before falling back to cloud provider

### Changed
- `DEFAULT_DIMENSION` changed from 1536 to 1024 for cross-provider compatibility (Bedrock Titan v2, OpenAI with dimensions:, Ollama models)
- `Helpers::Embedding.generate` now passes provider/model from Apollo settings, falling back to LLM defaults when not configured

## [0.4.5] - 2026-03-25

### Added
- `handle_traverse` method in Knowledge runner: executes recursive CTE graph traversal SQL, returns formatted entries with depth and activation scores (closes #3)
- `Runners::Request` client-tier runner with `data_required? false`: routes `query`, `retrieve`, `ingest`, `traverse` locally when DB is available or via transport when it isn't (closes #1)
- REST API (`Api` Sinatra app) with 8 endpoints: health, query, ingest, traverse, retrieve, deprecate, expertise, stats (closes #5)
- Conditional `require 'legion/extensions/apollo/api'` when Sinatra is available

### Fixed
- Contradiction detection now orders by embedding distance (`<=>` pgvector operator) before LIMIT, scanning the most semantically similar entries instead of arbitrary rows (closes #4)
- Whitelisted `relation_types` in `handle_traverse` against `RELATION_TYPES` constant to prevent SQL injection

### Changed
- GAIA phase wiring updated: `knowledge_retrieval` now targets `Request#retrieve` instead of `Knowledge#retrieve_relevant` (in legion-gaia)

## [0.4.4] - 2026-03-24

### Changed
- All ~35 hardcoded numeric thresholds, limits, intervals, and confidence values are now configurable via `Legion::Settings[:apollo]`
- `Helpers::Confidence` gains `apollo_setting(*keys, default:)` lookup helper and accessor methods for every constant (initial_confidence, corroboration_boost, retrieval_boost, power_law_alpha, decay_threshold, write gates, stale_days)
- `Helpers::GraphQuery` gains `spread_factor`, `default_depth`, `min_activation`, `default_query_limit`, `default_query_min_confidence` settings-aware accessors
- `Runners::Gas` gains `relate_confidence_gate`, `synthesis_confidence_cap`, `max_anticipations`, `similar_entries_limit`, `fallback_confidence` settings-aware accessors
- `Runners::Knowledge` method defaults (query limits, min_confidence, contradiction/corroboration params) now read from Settings
- `Runners::Maintenance` removed duplicate private helpers, delegates to `Helpers::Confidence` methods
- `Runners::Expertise` proficiency cap and min_agents_at_risk configurable
- Actor intervals (Decay, ExpertiseAggregator, CorroborationChecker, EntityWatchdog) configurable via `apollo.actors.*_interval`
- EntityWatchdog lookback_seconds, log_limit, exists_min_confidence configurable
- EntityExtractor min_confidence configurable via `apollo.entity_extractor.min_confidence`
- Helpers::EntityWatchdog detect_confidence configurable

## [0.4.3] - 2026-03-24

### Fixed
- Embedding `generate()` now calls `Legion::LLM.embed(text)` with positional arg and extracts `:vector` from the returned Hash (was passing keyword arg to positional param and checking for Array instead of Hash — zero vectors on every call)
- Added warning logging when embeddings fall back to zero vectors (was completely silent)
- GasSubscriber now overrides `create_queue` to bind `apollo.gas` queue to `llm.audit` exchange with routing key `llm.audit.complete` (was bound to the wrong exchange with wrong routing key — GAS pipeline never received messages)
- Renamed `Queues::Gas` to `Queues::GasSubscriber` and `Queues::Query` to `Queues::QueryResponder` to match Subscription actor constant lookup convention
- Added `Transport::Exchanges::LlmAudit` exchange class for the `llm.audit` exchange
- Decay actor `runner_function` changed from `'force_decay'` (a no-op message builder) to `'run_decay_cycle'` (the actual DB decay implementation — confidence decay was never running)
- Removed dead `PhaseWiring.register_handler(:post_tick_reflection)` call from entry point (method does not exist in legion-gaia; entity watchdog runs independently as an Every actor)

### Changed
- Embedding dimension is now configurable via `Legion::Settings[:apollo][:embedding][:dimension]` (default: 1536)

## [0.4.2] - 2026-03-24

### Fixed
- fix `undefined method 'scan_and_ingest' for module EntityExtractor` in EntityWatchdog actor — self-contained actors must override `runner_class` to return `self.class` so the framework dispatches to the actor instance, not the runner module

## [0.4.1] - 2026-03-23

### Changed
- route llm calls through pipeline when available, add caller identity for attribution

## [0.4.0] - 2026-03-23

### Added
- `Runners::Gas`: 6-phase GAS (Generation-Augmented Storage) pipeline
  - Phase 1 (Comprehend): LLM-based fact extraction via GaiaCaller, mechanical fallback
  - Phase 2 (Extract): delegates to existing `EntityExtractor` runner
  - Phase 3 (Relate): queries Apollo for similar entries, classifies 8 relationship types via LLM, confidence > 0.7 gate
  - Phase 4 (Synthesize): generates derivative knowledge with geometric mean confidence, capped at 0.7
  - Phase 5 (Deposit): atomic write of facts to Apollo via `Knowledge.handle_ingest`
  - Phase 6 (Anticipate): generates follow-up questions, promotes to TBI PatternStore when available
- `Actor::GasSubscriber`: subscription actor binding to `llm.audit.complete` routing key
- `Transport::Queues::Gas`: durable queue for GAS audit event processing

## [0.3.9] - 2026-03-23

### Fixed
- Guard `log.info` call in `redistribute_knowledge` with `Legion::Logging` check to prevent `NoMethodError` when `Helpers::Lex` is not loaded

## [0.3.8] - 2026-03-23

### Changed
- `Helpers::Embedding.generate` now accepts any non-empty embedding vector and auto-detects dimension
- Added `dimension` and `zero_vector` module methods for dynamic dimension support
- Removed hardcoded 1536-dimension requirement (supports any embedding model dimension)

## [0.3.7] - 2026-03-22

### Changed
- Add legion-cache, legion-crypt, legion-data, legion-json, legion-logging, legion-settings, and legion-transport as runtime dependencies
- Replace direct Legion::Logging calls with injected log helper in runners and actors
- Update spec_helper with real sub-gem helper stubs (Legion::Logging stub removed)

## [0.3.6] - 2026-03-21

### Added
- Time-aware power-law decay in batch cycle (alpha=0.5 per Murre & Dros 2015)
- Source channel diversity enforcement in corroboration paths
- Right-to-erasure propagation via handle_erasure_request
- Knowledge domain namespaces with query filtering
- Domain-aware mesh propagation filtering (prepare_mesh_export)

### Changed
- POWER_LAW_ALPHA updated from 0.1 to 0.5
- run_decay_cycle uses time-aware SQL instead of flat multiplier

## [0.3.4] - 2026-03-20

### Added
- `Helpers::EntityWatchdog`: regex-based entity detection for persons, services, repos, and configurable concepts
- GAIA `post_tick_reflection` handler for passive entity detection (enabled via `apollo.entity_watchdog.enabled`)
- Deduplication by type+value, configurable type filtering, and `link_or_create` for Apollo integration

## [0.3.3] - 2026-03-20

### Added
- `Runners::EntityExtractor`: LLM-backed structured extraction of people, services, repositories, and concepts from arbitrary text
- `Actors::EntityWatchdog`: interval actor (120s) that reads recent task logs, extracts entities, deduplicates against Apollo, and publishes ingest messages for net-new entities
- Settings support: `apollo.entity_watchdog.types`, `apollo.entity_watchdog.min_confidence`, `apollo.entity_watchdog.dedup_threshold`
- Fallback behavior when `Legion::LLM` is unavailable (returns empty entity list, no error)

## [0.3.2] - 2026-03-20

### Changed
- Replace exponential confidence decay (`confidence * 0.998`) with power-law decay
  (`confidence / (1 + alpha)` per tick, where `alpha` defaults to 0.1)
- Configurable via `apollo.power_law_alpha` setting (default: 0.1)
- Source diversity enforcement in corroboration: same-source corroboration (matching
  `source_provider`) receives 50% boost weight instead of full weight
- `check_corroboration` skips auto-promotion when both candidate and match have
  the same known `source_provider` (correlated error prevention)
- `apply_corroboration_boost` accepts optional `weight:` kwarg (default: 1.0)

### Added
- `source_provider` field populated on ingest via explicit kwarg or agent name inference
- `handle_ingest` accepts `source_provider:` kwarg; derives provider from agent name
  convention when not explicitly provided

## [0.3.1] - 2026-03-17

### Added
- `Apollo::Transport` module now extends `Legion::Extensions::Transport` to provide the `build` method expected by LegionIO's `build_transport` call

## [0.3.0] - 2026-03-17

### Added
- Contradiction detection: LLM-based conflict analysis during knowledge ingest via structured output
- `detect_contradictions`: finds similar entries and checks for semantic conflicts, creates `contradicts` relations
- `run_decay_cycle`: hourly confidence reduction with configurable rate (0.998 default) and archival threshold (0.1)
- `GaiaIntegration.publish_insight`: auto-publish high-confidence insights from cognitive reflection phase
- `GaiaIntegration.handle_mesh_departure`: knowledge vulnerability detection when agents leave the mesh

## [0.2.0] - 2026-03-16

### Added
- `Helpers::Embedding` — embedding generation wrapper with legion-llm + zero-vector fallback
- `Knowledge.handle_ingest` — server-side ingest: embedding, corroboration check, entry creation, expertise upsert
- `Knowledge.handle_query` — server-side query: semantic search via pgvector, retrieval boost, access logging
- `Knowledge.retrieve_relevant` — GAIA tick phase handler for knowledge_retrieval (phase 4)
- `Maintenance.check_corroboration` — periodic scan promoting candidates to confirmed via similarity threshold
- `Expertise.aggregate` — periodic proficiency recalculation using log2-weighted average confidence

## [0.1.0] - 2026-03-15

### Added
- Initial scaffold with helpers, runners, actors, transport, and standalone client
- Confidence helper with decay, boost, and write gate logic
- Similarity helper with cosine distance and corroboration classification
- Graph query builder for recursive CTE traversal and pgvector semantic search
- Knowledge, Expertise, and Maintenance runners (client-side RMQ payloads)
- Ingest, QueryResponder, Decay, ExpertiseAggregator, CorroborationChecker actors
- Transport layer: apollo exchange, ingest/query queues, ingest/query messages
- Standalone Client with agent_id injection
- GAIA tick integration: knowledge_retrieval phase (phase 4)
- legion-data migration 012 with PostgreSQL+pgvector tables (guarded)
