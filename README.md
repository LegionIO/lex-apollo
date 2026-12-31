# lex-apollo

Shared durable knowledge store for applications, document ingestion and retrieval-augmented inference. Clients publish knowledge via RabbitMQ; a dedicated Apollo service persists to PostgreSQL+pgvector or SQLite. Supports semantic search, concept graph traversal, and expertise tracking.

## Overview

`lex-apollo` operates in two modes:

- **Client mode**: Load this gem without LegionIO. `Client` executes against loaded local models or returns action payloads where supported; `Runners::Request` handles broker publication when no local service is available.
- **Service mode**: A dedicated Apollo process runs the actors, subscribes to queues, generates embeddings, and writes to PostgreSQL+pgvector or SQLite.

PostgreSQL uses native vector distance; SQLite stores JSON vectors and computes exact similarity over eligible rows, keeping bounded top-k results without limiting the candidate set before ranking. Both backends enforce the same ownership, filter, provenance, and traversal boundaries.

## Installation

Add to your Gemfile:

```ruby
gem 'lex-apollo'
```

## Usage

### Standalone Client

```ruby
require 'legion/extensions/apollo'
require 'legion/extensions/apollo/client'

client = Legion::Extensions::Apollo::Client.new

# Store locally when connected, or build a payload for the caller
client.store_knowledge(
  content:      'BGP route reflectors reduce full-mesh IBGP complexity',
  content_type: :fact,
  source_agent: 'my-agent-001',
  tags:         ['bgp', 'routing', 'ibgp'],
  context:      { source: 'network_team_wiki' }
)

# Build a query payload
client.query_knowledge(
  query:          'BGP route reflector configuration',
  min_confidence: 0.6,
  limit:          10
)

# Get related entries (concept graph traversal)
client.related_entries(entry_id: 'entry-uuid', depth: 2)

# Deprecate a stale entry
client.deprecate_entry(entry_id: 'entry-uuid', reason: 'superseded by RFC 7938')
```

Content types: `:fact`, `:concept`, `:procedure`, `:association`, `:observation`

### Expertise Queries

```ruby
# Get proficiency scores for a domain
client.get_expertise(domain: 'networking', min_proficiency: 0.3)

# Read distinct current owner/domain pairs across all domains
client.get_expertise(domain: nil, all_domains: true, limit: 1000, min_proficiency: 0.0)

# Find domains where coverage is thin (below min agent count)
client.domains_at_risk(min_agents: 2)

# Full agent knowledge profile
client.agent_profile(agent_id: 'my-agent-001')
```

Expertise reports require current, confirmed, global, non-inference source evidence for each owner and exact stored domain. Equivalent Unicode spellings can be separate physical domains; these reads do not establish normalized-topic absence or sole ownership beyond the requested domain. Cached scores alone do not establish coverage. Historical scores remain stored. Applications decide how to react to thin coverage through their existing workflows; Apollo does not validate membership transitions or authorize reactions.

The opt-in `all_domains: true` inventory requires `domain: nil` and a positive integer `limit`. Its `entries` contain only distinct `{ agent_id:, domain: }` pairs ordered by stored domain and agent ID. `count` describes returned pairs; `complete: false` means more matching pairs exist, so absence cannot be inferred from that result. Completeness applies to the current query and its `min_proficiency` filter, not a durable snapshot. Use `min_proficiency: 0.0` when all nonnegative proficiency values should count. Stored domain spelling is preserved. Without `all_domains: true`, exact-domain results and their existing fields are unchanged, including a nil-domain lookup.

### Maintenance

```ruby
# Multiply each non-archived entry's confidence by the supplied factor
client.force_decay(factor: 0.5)

# Archive non-archived entries untouched for N days
client.archive_stale(days: 90)

# Resolve a corroboration dispute
client.resolve_dispute(entry_id: 'entry-uuid', resolution: :accept)
```

These operations execute against the service database when the global data connection is active and the required models have loaded. Without local data, Ruby clients return an action envelope for the caller to dispatch.

Apollo checks both conditions because the data loader can record an optional model file even when its table was absent. Model classes also survive connection shutdown. After shutdown the health endpoint reports a degraded service, and request runners can still dispatch through an available broker. Missing identity models cannot confer access through aliases or team membership.

- `deprecate_entry` archives the entry and preserves its other source metadata, storing the supplied reason as `source_context.deprecation_reason`. An identical repeat is a no-op.
- `force_decay` accepts a finite factor from 0 through 1 and changes confidence only; it does not implicitly archive entries.
- `archive_stale` accepts nonnegative days and uses `COALESCE(updated_at, created_at)` to determine staleness.
- `resolve_dispute` accepts `:accept` or `:keep` to confirm a disputed entry, or `:reject` to archive it. It records `source_context.dispute_resolution`, sets `confirmed_at` when confirming, and preserves confidence. Unknown resolutions and non-disputed entries fail without mutation.

The standalone deprecation endpoint returns HTTP 200 after success, 404 for a missing entry, 503 when local data is unavailable, and 500 when persistence fails. Lifecycle status and metadata changes commit together.

## Architecture

### Client Mode

Runners build structured payloads and publish to the `legion.apollo` exchange via RabbitMQ. No PostgreSQL or pgvector dependency is needed in the calling agent. Transport requires `Legion::Transport` to be loaded.

Startup explicitly binds the ingest, query, writeback-store, and writeback-vectorize queues to `legion.apollo`, using each queue's name as its routing key. The `legion.apollo.gas` queue binds separately to `llm.audit` with routing key `llm.audit.complete`. Repeated startup preserves these bindings.

Automatic writeback checks research tool calls in `Legion::LLM::Inference::Response#tools`, accepting typed tools and symbol/string-keyed hashes. Existing response `tool_calls` and enrichment-based tool history remain supported. Responses must meet the configured minimum content length; Apollo context alone does not qualify a response for capture.

### Search tools

Semantic searches, chronological browsing, traversal, export and expertise select latest, unexpired, unforgotten and non-archived entries
before applying the requested limit. A local writer can pass `is_latest: false`
to `handle_ingest` to stage a new candidate until its source revision is ready.
The writer owns publication of that revision. Duplicate writes leave the
existing entry's visibility unchanged. Historical entries remain stored.
Results retain the actual `source_agent`, `knowledge_domain`, `source_provider`, `source_channel`, native `content_hash` and submitted `source_context`. Revision and ancestry fields stay in the context supplied by the issuer; Apollo does not infer them from tags, timestamps, providers or text. A duplicate retains the original stored context. Retrieval reinforcement does not create another source or independent observation.

Local callers of `retrieve_relevant` can pass `entry_ids` to search a subset of
the entries already visible to them. An empty list matches nothing.

On a LegionIO host, `Knowledge.query_knowledge`, `Knowledge.handle_query` and
`Knowledge.retrieve_relevant` accept a `query` field. The deferred tools
`Request.query` and `Request.retrieve` accept `text` instead.

Pass `limit` as a positive JSON integer, for example
`{"query":"timer","limit":2,"min_confidence":0.6,"tags":["garden"]}`.
Omit it to use the configured `query.default_limit` or `query.retrieval_limit`.
MCP rejects numeric strings, zero, negative and fractional limits before running
the search. Integer-valued JSON numbers such as `2.0` become Ruby integers.

### Service Request Contract

The canonical exchange is `legion.apollo`, routing key `legion.apollo.query`. Requests use `action: "query"`, `"retrieve"`, or `"traverse"`; query text is the `query` field. Omitted action defaults to `query`. `Runners::Request.query` and `.retrieve` accept Ruby `text:` and translate it to the wire field. This release does not bridge the core client's older `apollo` exchange or `text` payload.

RabbitMQ callers supply `reply_to` and `correlation_id` as AMQP properties (body fields are accepted when properties are absent). Replies contain the actual Knowledge result, use the default exchange and supplied queue, and retain correlation. Unsupported actions and invalid request fields receive structured errors. Reply publication uses mandatory routing and publisher confirms; failure reaches subscription retry handling, preserving reply metadata. Requests without `reply_to` remain fire-and-forget; `Request` returns dispatch status, not a synchronous remote result.

Search/retrieval accept `status`, `tags`, `domain`, `min_confidence`, `exclude_source_agents`, and `tag_match`. The default `query.tag_match` value of `any` means tag overlap. Use `tag_match: :all` with both `llm_conversation_history` and the conversation-specific tag to isolate one conversation. Filtering also applies to chronological browse fallback. Search uses embedding task `:query` and ingestion uses `:document`.

### Ownership Boundaries

HTTP reads and deprecation derive the database principal from authenticated `legion.auth` / `legion.principal` middleware state. JSON identity fields are not trusted. Anonymous or unmapped callers see only global entries; private/team ingestion requires a resolved owner. Authentication middleware must populate those environment values before mounting this standalone API. Statistics retain their existing global aggregate behavior.

Broker producers are trusted to supply database principal IDs. Missing or null request principals mean global-only visibility, and missing ingestion ownership stays null rather than becoming the receiving service's identity. Producer scope, identity, provenance, context, and supplied embeddings survive ingestion and writeback-store decoding. Direct internal Knowledge calls retain their existing nil-principal/process-identity semantics.

Traversal checks the seed and every hop: inaccessible and archived nodes cannot bridge into visible results. Mesh export includes only global confirmed entries. Migrations 149 and 150 scope active content-hash uniqueness to access scope and private/team owner; identical content may belong to different owners without rewriting its hash. Global entries share one global hash boundary. Archived copies are excluded from uniqueness.

Apollo's `Legion::Extensions::Apollo::Helpers::EntryVisibility` checks incoming records and filters stored entries before ranking and graph expansion. It rejects local-only records, reserved tracker tags, `incognito: true`, `gaia_private: true` and private enrichment keys. The same check examines nested metadata, matches and message content blocks. Cycles and nesting beyond 100 levels fail closed. Public knowledge endpoints return HTTP 403 for restricted inputs. An active identity alias can grant private access only when the entry has no explicit principal. Team access requires active, unexpired memberships on both sides.

Previously promoted entries carrying reserved GAIA tags or private flags in stored source metadata are excluded from browse, semantic search, graph traversal, re-embedding, corroboration, and mesh export. These filters do not remove old database copies or recognize unmarked free text. Keep the client and service updated together so private records stay on the agent before transport.

### Embedding Compatibility and Migration

Use `legion-data >= 1.11.13` with migrations through 150 and `legion-llm >= 0.16.18`. Migrations 140 through 148 add SQLite vector storage and embedding metadata for active and archived entries. Migrations 149 and 150 replace global hash uniqueness with ownership-scoped uniqueness. PostgreSQL retains its existing `vector(1024)` columns and indexes. Route embeddings with the configured column dimension on that backend.

Every usable vector carries `embedding_provenance`: routed provider/model, authoritative revision (or exact instance when no revision is known), actual dimensions, document/query prefix pair, normalization, task, and stable `space_id`. Search uses query vectors; stored vectors must be document vectors. Only compatible profiles participate in similarity, corroboration, or contradiction checks, even when two unrelated models return the same dimension. Invalid, zero, or unknown-profile vectors cannot silently enter comparisons.

`legion-llm` owns embedding routing; Apollo has no independent default model/provider. Supplied document vectors are reused only with valid provenance. Unknown legacy/precomputed vectors regenerate through the real router before successful ingestion. Source model/provider metadata remains separate from embedding provenance.

Backfill legacy rows in bounded batches:

```ruby
maintenance = Legion::Extensions::Apollo::Runners::Maintenance
result = maintenance.reembed_entries(limit: 100, after_id: nil)
# Continue from result[:next_after_id]; inspect result[:failures] for retries.
```

The default selects active rows with unknown space IDs. To migrate a known space after a model, dimension, prefix, or revision change, pass `legacy_only: false, from_space_id: old_space_id` and optionally constrain the target with `provider:`, `model:`, `instance:`, and `dimensions:`. Each batch generates real embeddings and updates only vector/provenance fields; concurrent content changes are skipped. IDs, content, hashes, ownership, status, and timestamps remain unchanged. Queries in the new space exclude incompatible old rows until migration reaches them.

Service searches start from `Legion::Data::Model::Apollo::Entry`. PostgreSQL materializes compatible embeddings before computing pgvector distances. SQLite retains the best eligible matches as it scans. The vector comparison runner is internal. Use the five text-search tools for MCP requests.

### Writeback Delivery

`WritebackVectorize` dispatches to the callable Writeback runner. Generation errors, explicit ingest failures, and failed broker publications raise into subscription retry handling. Forwarding strips the inbound exchange/routing key so generated vectors reach `legion.apollo.writeback.store`, not the vectorizer again. Producer ownership (including explicit null), context, source metadata, and embedding provenance survive delivery. Mandatory routing and bounded publisher confirms establish broker acceptance, not synchronous remote persistence.

`Ingest`, `WritebackStore`, and `GasSubscriber` reject unsuccessful runner results into retry handling rather than acknowledging them as completed. The subscription delivery hook invokes the runner directly because the host task dispatcher can suppress runner exceptions; Apollo does not generate tasks or subtasks for these deliveries. Retry exhaustion dead-letters the message. RPC retries retain `reply_to` and `correlation_id`.

The host subscription owns retry scheduling. The transport publisher owns mandatory returns, confirmation timeouts, and channel retirement. The writeback consumers check their eligibility before preparing or activating a subscription.

### Service Mode

Service actors include:

| Actor | Type | Interval | Purpose |
|---|---|---|---|
| `Ingest` | Subscription | on-message | Receive knowledge, generate embeddings, persist to the configured backend |
| `QueryResponder` | Subscription | on-message | Handle semantic queries, return results via RPC |
| `Decay` | Interval | 3600s | Confidence decay cycle across all entries |
| `ExpertiseAggregator` | Interval | 1800s | Recalculate domain proficiency scores |
| `CorroborationChecker` | Interval | 900s | Scan pending entries for auto-confirm threshold |
| `GasSubscriber` | Subscription | on-message | Process `llm.audit.complete` events and persist accepted GAS outputs |
| `WritebackVectorize` | Subscription | on-message | Generate compatible document vectors and ingest or forward with retryable failures |
| `WritebackStore` | Subscription | on-message | Persist producer-owned writeback payloads |
| `ContradictionScanner` | Interval | 600s | Scan queued entries and retain failures for retry |
| `EntityWatchdog` | Interval | 120s | Extract entities from recent `TaskLog.entry` values and publish missing knowledge |

GAS ingestion is disabled by default (`extensions.apollo.gas.enabled: false`). When enabled, it processes only audit events explicitly marked `content_sanitized: true` with `access_scope: private` and a positive `identity_principal_id`. It rejects source text containing recognized PII or PHI patterns, skips sensitive-looking derived entries, and stores accepted entries under that principal. The current `legion-llm` audit publisher does not supply those scope and sanitization fields, so its events remain non-persisting until that producer contract is added. GAS does not deposit a raw response when its LLM is unavailable, and it does not promote private audit content into the unscoped anticipation store.

GAS executes five phases: comprehend, extract, relate, synthesize, and deposit. `process` reports `phases_completed: 5` after those phases run. The retired anticipation phase does not generate speculative follow-up questions; `gas.max_anticipations` and the `anticipations` result field have been removed. MCP's intent/tool-chain patterns are unscoped and are not a destination for private audit-derived facts.

The entity watchdog is disabled by default (`extensions.apollo.entity_watchdog.enabled: false`). When enabled, its database query reads only global/public task logs or private/team logs matching the process principal or identity. It preserves each log's scope and principal when checking or publishing entities. Task-log producers must set the correct scope and identity: logs incorrectly marked global remain visible and produce global knowledge, so keep the watchdog disabled until those producers are fixed.

Actors own scheduling and delivery management; runner modules own workflows. Call public runner methods on their modules rather than extending arbitrary objects. Helpers provide private, concern-prefixed utilities. The existing `Helpers::Writeback.evaluate_and_route` and `content_hash(content:)` APIs remain unchanged pending their separate caller migration.

Semantic embedding or lookup failure returns an explicit failure, not browse results or an empty successful search. Expertise queries require local models, return plain hashes, and count distinct agents for domain coverage. The watchdog counts accepted publications, remembers only successfully processed log texts, and retries failed texts.

### Atomic Ingestion

After text embedding is complete, an ingest commits its Entry change (including a corroboration boost), expertise bookkeeping, and ingest access log in one database transaction. Contradiction scanning is queued only after that transaction commits. Failed entry, expertise, access-log, or corroboration-side-effect writes leave no partial row, confidence boost, or queued contradiction work.

Content-hash uniqueness conflicts use a nested savepoint. If another transaction committed a winner in the same scope and owner boundary, Apollo records against that winner; if no permitted winner can be read after rollback, the ingest fails rather than reporting a nil, foreign, or partial success.

Apollo preflights Entry, Expertise, and AccessLog before ingestion writes anything; a missing required model rejects the request without a partial entry. Semantic queries require AccessLog before embedding, lookup, or confidence boosts so reads remain auditable. Traversal requires it only when a non-`unknown` agent causes an audit write. Relation remains optional for statistics, but corroboration does not promote a candidate unless it can persist the matching relation.

### GAS Persistence

GAS deposits facts and synthesis through normal Knowledge ingestion. New synthesis entries remain candidates and record their original source indices plus successfully stored source entry IDs in `source_context`; existing deduplicated entries retain their metadata.

The `process` result's top-level counts describe generated phase outputs. Its `deposited` object reports storage outcomes:

- `deposited`, `facts`, and `synthesis` count successful ingest results with entry IDs, including deduplication—not just newly inserted rows.
- `failed` counts rejected or failed entry writes.
- `relations`, `relations_failed`, and `relations_skipped` distinguish persisted edges, failed writes or missing endpoints, and intentionally skipped edges.
- Top-level `success` is false when an entry or relation write fails; operational phase failures also return an explicit error.

Relations must meet the configured confidence gate, use a supported type, and connect an unambiguous successful fact deposit to an existing target in the same access scope. Self-links and duplicate edges within the batch are skipped. Independent relation failures do not discard successful entry deposits or prevent later edges from being processed. Existing GAS types `supports_by` and `extends` are also accepted by graph traversal.

Relation deduplication is batch-local; repeated audit events are not an exactly-once delivery contract.

GAS reports operational failures through the framework's `handle_exception` hook. The caller receives `audit_processing_failed` on phase failure. The original exception can contain parser or driver details, so restrict access to log destinations. Apollo does not add the audit contents to the diagnostic context.

### Reference evidence

The caller supplies references and its scoped matching operation. Apollo ranks the matching passages in memory. A host using `legion-apollo`
and `lex-knowledge` can pass its scoped matcher directly.

```ruby
require 'legion/extensions/apollo/helpers/reference_evidence'
require 'legion/extensions/knowledge/helpers/local_reference'

matches = Legion::Extensions::Apollo::Helpers::ReferenceEvidence.reference_evidence(
  scope: scope, references: approved_references, cues: ['backup'], limit: 3,
  &Legion::Extensions::Knowledge::Helpers::LocalReference.method(:matches)
)
```

The block receives `scope:`, `reference:` and `cues:` and returns an array of
approved matches. Each match supplies `id`, `document_id`, `matched_cues`,
`line`, `offset` and the original excerpt. The helper accepts at most 16
references and returns up to three passages. It returns an empty array
without a matcher, valid budget or matching passage. There is no fallback
to a shared service. Scores weight cues by rarity among matching documents.
Ranking adds only `score`; it preserves the matcher's existing IDs, coordinates, revisions and other source fields. Scope and use remain with the caller.

### Apollo settings

Configure these keys under `extensions.apollo`. The defaults live in
[`settings.rb`](lib/legion/extensions/apollo/settings.rb). Standalone clients
and the reference helper use the same defaults before the host builds the
extension. A partial section changes only the specified keys.

| Key | Default | Effect |
| --- | --- | --- |
| `reference_evidence.max_references` | 16 | Decline the whole request before calling the matcher if it exceeds this count. |
| `reference_evidence.max_results` | 3 | Return the smaller of this count and the caller's positive integer limit. |
| `reference_evidence.rarity_smoothing` | 1.0 | A larger positive value reduces the extra weight given to rare cues. |
| `visibility.max_envelope_depth` | 100 | Reject nested payloads that cannot be fully checked within this many object and array layers. |
| `confidence.write_gate`, `confidence.novelty_gate` | 0.6, 0.3 | Publish an eligible insight only when both scores exceed their gates. Each gate accepts 0 through 1. |
| `query.default_limit`, `query.retrieval_limit`, `query.default_min_confidence` | 10, 5, 0.3 | Supply omitted search and retrieval options, including HTTP requests. |
| `query.semantic_statuses` | `["confirmed"]` | Select statuses for semantic searches through `handle_query`. Browsing with no status filter shows all non-archived rows. |
| `query.retrieval_statuses` | `["confirmed", "candidate"]` | Supply omitted status filters for `query_knowledge` and `retrieve_relevant`. |
| `query.min_semantic_chars` | 3 | Browse when trimmed text is shorter. Set to zero for semantic search on any nonempty text. Empty text still browses. |
| `query.tag_match` | `any` | Choose `any` or `all` for tag matching when the request omits this field. |
| `ingest.max_tags` | 5 | Limit normalized tags after checking the complete input for private data. Zero stores no tags. |
| `graph.default_depth` | 2 | Supply the traversal depth when the caller omits it. |
| `writeback.min_content_length`, `writeback.max_content_length` | 50, 4000 | Set the research response length required for capture and the characters retained. |
| `writeback.min_tag_length`, `writeback.max_tags` | 3, 5 | Set the minimum word length and maximum number of derived tags. |
| `corroboration.candidate_limit`, `corroboration.evidence_limit` | 100, 500 | Bound the candidate batch and each evidence search after visibility filtering. |
| `maintenance.decay_page_size` | 500 | Read this many SQLite entries per decay page. Use a positive integer. |
| `contradiction.min_confidence` | 0.0 | Exclude weaker comparison entries before contradiction classification. |
| `gas.min_synthesis_facts` | 2 | Set the minimum facts required for a synthesis. Values below two are invalid. |
| `entity_watchdog.history_batches`, `entity_watchdog.min_history_entries` | 4, 100 | Retain successful log fingerprints up to the larger of `log_limit × history_batches` and `min_history_entries`. Set both to zero to disable retention. |
| `maintenance.reembed_limit` | 100 | Select the default re-embedding batch size. The existing request range is 1 through 1000. |
| `expertise.aggregate_batch_size` | 250 | Read and refresh this many agent and domain pairs per batch. Use a positive integer. Shutdown pauses between batches. The next run recomputes all groups. |
| `expertise.critical_domain_threshold` | 3 | Raise departure severity to critical above this many sole-expert domains. |

Reference counts, envelope depth, derived tag count and corroboration scan
limits accept positive integers up to the defaults shown. Invalid settings
for these budgets raise `ArgumentError` before the operation. Lowering a gate
never authorizes a private insight or permits a shared lookup of local passages.

### Existing optional adapters

The published `GaiaIntegration` and `redistribute_knowledge` interfaces remain compatible for existing consumers. Their later retirement requires identifying and migrating supported callers to their actual GAIA or Memory owner. They are optional: ordinary ingest, query, traversal, export and RAG require neither GAIA nor cognitive Memory.

GAS uses `Legion::LLM::Helper#llm_structured` through the normal shared inference pipeline, without synthetic GAIA caller identity. Apollo logs operation and input size as `action=llm_call source=lex-apollo`; embedding and contradiction markers use debug, while entity extraction and GAS use info.

## Confidence Model

Entries have a confidence score between 0.0 and 1.0:

- New entries start at `confidence.initial` (default 0.5) with status `candidate`
- Ingestion corroborates confirmed evidence. The bounded periodic checker can bootstrap one confirmation from a pair of independently sourced candidates; it marks that confirmation as bootstrap-derived so its paired candidate does not confirm solely by seeing the new status on a later scan.
- Corroboration stays within the same knowledge domain, content type, and access scope. Equal known providers and equal source channels are not independent. Private evidence requires the same resolved owner; team evidence requires shared identity-group membership. Unresolved private/team ownership does not corroborate.
- Each retrieval adds a small boost (+0.02, capped at 1.0)
- The hourly maintenance cycle applies age-dependent power-law decay after `decay_min_age_hours` (default 168 hours), using `power_law_alpha` (default 0.05). Eligible entries below `decay_threshold` (default 0.05) are archived.

The extension registers `Legion::Extensions::Apollo.default_settings` with the settings loader when first required. Maintenance owns decay, and the confidence helpers calculate retrieval and corroboration boosts.

## Requirements

### Client mode
- Ruby >= 3.4
- `legion-settings >= 1.4.5`
- RabbitMQ (via `legion-transport >= 1.4.32`)

### Service mode
- PostgreSQL with pgvector (including `vector_norm`) or SQLite with JSON and window-function support
- RabbitMQ
- `legion-data >= 1.11.13`, with migrations through 150 applied
- `legion-llm >= 0.16.18`, with an available routed embedding provider

## Development

The test bundle uses the published `pg` driver only for regression coverage; it is not a runtime gem or an existing-database requirement. The full RSpec suite always checks PostgreSQL query shapes. When `initdb` and `pg_ctl` are installed, one example creates its own cluster under `tmp/`, connects through a private Unix socket with TCP disabled, verifies concurrent UUID-table writes and removes the cluster. It never connects to an existing PostgreSQL service. Without server tools, that live example reports the unavailable prerequisite explicitly; SQLite and dialect checks still run.

The standalone test bundle uses `json_schemer` to validate the input schemas
declared by all five search runners. It needs no LegionIO host or MCP server.
The test harness records the runner definitions and checks the limits and
filters that reach semantic search.

For the host integration check, run `ruby spec/fixtures/apollo_search_tools.rb`
in a fresh process with LegionIO, its MCP adapter, and the candidate Apollo
gem installed. The fixture exercises native runner discovery, all five subscription targets, extension settings and MCP input validation. It loads the canonical data models against an in-memory SQLite fixture and isolates the embedding and search calls.

Every CI event, packaged installation and local development bundle resolves the same published gemspec dependency contract. Step 01 needs no pending Data PR, sibling source override, commit pin or release-order prerequisite. There are no sibling PR checkouts, companion pins or event-specific dependency paths. Run the full checks from the gem root.

```bash
bundle install
mkdir -p tmp
bundle exec rspec --format json --out tmp/rspec_results.json --format progress --out tmp/rspec_progress.txt > tmp/rspec_process.log 2>&1
bundle exec rubocop -A
```

## License

MIT
