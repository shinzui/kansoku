---
type: Runbook
title: "Operate Kansoku"
description: "Operate migrations, credentials, probes and telemetry, diagnose pipeline failures, and coordinate recovery and data maintenance."
docId: DOC-9
tags: ["operations", "migrations", "observability", "recovery"]
generated:
  by: process:codex
  at: "2026-10-17T00:54:46Z"
---

# Operate Kansoku

Kansoku runs the HTTP server, PostgreSQL queue producer, Shibuya batch writer, ClickHouse query
pool, queue-depth poller, and rejection cleanup in one supervised process. Operate PostgreSQL and ClickHouse as
durable dependencies; restarting Kansoku does not replace their backups, monitoring, or capacity
planning.

## Migrations and startup order

Kansoku has two independent, forward-only migration systems:

1. `just migrate` (or `cabal run kansoku-migrate -- up`) installs the vendored PGMQ schema and
   then the application credential, rejection, acceptance, maintenance, cohort, metric-definition
   and native-administration session tables in PostgreSQL.
2. `kansoku-ch-migrate` executes its compiled native plan under a persistent maintenance
   session and records immutable checksummed events in `kansoku_migration_ledger`. Follow the
   [first-use and subsequent-upgrade runbook](clickhouse-migrations.md), including retained
   identities, explicit initialization, external drain and deliberate repair.

Apply both before starting a new release. Normal `kansoku-server` startup does not migrate a
database; it only idempotently creates the configured PGMQ queue after the PGMQ schema exists.
Use the migration executable's read-only commands to inspect the PostgreSQL plan:

```bash
cabal run kansoku-migrate -- plan
cabal run kansoku-migrate -- list
cabal run kansoku-migrate -- status
cabal run kansoku-migrate -- verify
```

Run `cabal run kansoku-migrate -- --help` for the authoritative command list for the pinned
version. ClickHouse migration files are immutable after application. Back up durable data and
test migrations against a restored copy before a production rollout.

`just ch-reset` refuses: dropping analytics alone would leave native history current and skip
recreation. The old shell runner is retired. Replace disposable development stacks with new owned
roots and identities; existing data is never imported or deleted automatically. Native upgrades
require backup/rehearsal of both stores, stopped submitting clients/external reader schedules,
fresh counter-bound drain evidence and current-history verification before session completion.
Only the exact qualified Darwin/arm64 artifact is currently proved; Linux acceptance and the
actual deployment target remain unresolved gates. See [adoption evidence](../evidence/clickhouse-migrate-adoption.md).

### Legacy PostgreSQL installations

The standard `up` path is for a fresh database or one already tracked by the current pg-migrate
ledger. A database containing a PGMQ schema installed by an older Kansoku/`pgmq-migration`
release but no current ledger is not auto-classified. `up` refuses to claim that history and can
fail when the baseline encounters an existing PGMQ object. This is intentional evidence
protection, not an idempotent success.

Do not drop, edit, or repeatedly replay that database. Preserve it, inspect both the old
`public.schema_migrations` history and current pg-migrate status, and plan an explicit history
import or a data cutover using the pinned `pgmq-migration` package's schema-migration guidance.
Kansoku's CLI does not currently automate that legacy import. A development database with no
valuable data may instead be replaced deliberately after confirming its exact path and backup
requirements.

## Credentials and accounts

Issue credentials only after the PostgreSQL plan is applied:

```bash
just issue-key write account_123 "browser production"
just issue-key service account_123 "reporting backend"
```

The plaintext token is displayed once. Store it immediately in a secret manager. PostgreSQL
stores only its SHA-256 hash. Write keys can ingest; service tokens can ingest and query metrics.
Every request performs a database lookup, so revocation takes effect on the next request.

There is not yet a key-management HTTP API or revocation CLI. Revoke by the printed key UUID,
using an administrative PostgreSQL session and an audited change:

```sql
UPDATE kansoku.api_keys
SET revoked_at = now()
WHERE id = '00000000-0000-0000-0000-000000000000'
  AND revoked_at IS NULL;
```

Confirm that exactly one row changed. Do not identify a key by plaintext—the database never
stores it. Issue a replacement as a separate step and update callers before revoking during a
zero-downtime rotation.

## Probes and public references

| Route | Success | Meaning |
| --- | --- | --- |
| `GET /health/live` | HTTP 200 JSON | Process responsiveness, independent of dependencies. |
| `GET /health/ready` | HTTP 200 JSON | PostgreSQL/PGMQ can admit durable events. |
| `GET /health/pipeline` | HTTP 200 JSON | Delivery dependencies and backlog are healthy. |
| `GET /internal/metrics` | HTTP 200 Prometheus text | Pipeline telemetry, when enabled. |
| `GET /openapi.json` | HTTP 200 JSON | Current generated public HTTP contract. |
| `GET /v1/schemas` | HTTP 200 JSON | Current public event schema catalog. |

Use `/health/live` for orchestration liveness and `/health/ready` for readiness.
Canonical bodies contain exactly `status`, `check`, and `failingSince`: healthy is
`{"status":"ok","check":"all","failingSince":null}`; failure is HTTP 503 with
`status: failed`, the first failing check, and the original consecutive failure onset.
Recovery resets the onset. Dependency failure does not fail liveness.

Admission readiness checks only `pgmq_reachable`, including bounded pool acquisition.
ClickHouse failure, topology mismatch and growing backlog leave admission healthy while
PostgreSQL can accept events. Invalid configuration and queue provisioning still fail startup;
persistent maintenance fences still reject protected traffic with 503.

`/health/pipeline` checks writer liveness, PGMQ, the observer's fresh topology result,
writer breaker state, native query reachability, queue depth and local outstanding batch age.
Each slot has a 750 ms deadline and the complete endpoint has a 2 second deadline.
It reports `clickhouse_topology_unchecked`, `clickhouse_topology_unavailable`,
`clickhouse_topology_mismatch` or `clickhouse_topology_stale` when applicable.
Topology observations run asynchronously even with no events: eight seconds per attempt,
five seconds between attempts, and a twenty-second freshness limit. HTTP probes read the
snapshot and never scan the replica inventory. The observer cannot authorize an insert.
`writer_storage_parked` and `writer_storage_unavailable` expose the writer's separate state.
`KANSOKU_READY_MAX_QUEUE_DEPTH` and `KANSOKU_READY_MAX_FLUSH_AGE_SEC` retain their names
for configuration compatibility and now control pipeline diagnostics only.

All three probes use the exact canonical schema with independent failure-onset trackers.
They stay outside customer OpenAPI, authentication, ingestion CORS and body limits,
and are excluded from access logging. `/health` and `/ready` return HTTP 404.
Use `/health/live` for liveness, `/health/ready` for admission, and `/health/pipeline`
for storage/delivery monitoring. Move ClickHouse and backlog alerts from readiness to
pipeline health or the corresponding metrics before rolling out the new semantics.

The reference and operational routes are unauthenticated. Restrict `/health/ready`, `/health/pipeline`,
`/internal/metrics`, and deployment-specific diagnostics with network policy or a reverse proxy.

## Prometheus metrics

The built-in scrape exports these Kansoku pipeline instruments in addition to runtime/process
metrics:

- `kansoku_queue_length`
- `kansoku_queue_archive_length`
- `kansoku_queue_oldest_message_age_seconds`
- `kansoku_writer_batches_total`
- `kansoku_writer_events_written_total`
- `kansoku_writer_batch_flush_seconds`
- `kansoku_writer_insert_failures_total`
- `kansoku_writer_breaker_state`
- `kansoku_writer_recovery_failures_total`
- `kansoku_writer_dead_letters_total`
- `kansoku_ingest_events_total{outcome,transport}`
- `kansoku_ingest_newly_queued_total{transport}`
- `kansoku_ingest_rate_limited_requests_total{transport}`
- `kansoku_ingest_rejections_total{reason,transport}`
- `kansoku_ingest_timestamp_adjustments_total{adjustment,transport}`
- `kansoku_ingest_quarantine_failures_total`
- `kansoku_ingest_quarantine_cleanup_lag_seconds`

Alert on sustained queue growth and oldest-message age, admission and pipeline failures, insert-failure or
dead-letter increases, and a mismatch between accepted traffic and written-event rate. A completed
batch resets the local stale-flush pipeline condition, so monotonic counters are
important for historical alerting.

Accepted counts include acknowledged equal retries after commit; newly queued counts include only
new identities. Rate-limited requests have their own request counter and no event outcome.
Rejected counts increase once per event, and
reason counts once per distinct reason per event. Labels never contain account, credential or
payload values. Transports are `single` and `batch` (the later beacon route uses the same
instruments). Compare rates while watching queue depth/oldest age for backlog; writer retries
and replay mean counters are not an exact equality invariant.

Opt-in quarantine preserves original parsed event objects for declared-schema failures only.
Writes have one 250 ms best-effort budget per request on a dedicated short-lived connection
and cannot roll back queue writes or invalidate an ingest-pool connection.
No request credentials or transport envelopes are captured. Oversized objects are replaced
with `{}`; `payload_truncated` and `original_payload_bytes` explain the loss. Cleanup runs on
startup and hourly, including when new capture is disabled. Expiry and per-account row caps
are eventual within that interval; failures retry each minute and increase the failure counter.
The cleanup-lag gauge is refreshed each minute. This is not a hard deletion deadline.

## Traces

Every non-probe request writes one JSON access line to stdout. Fields are `method`,
`path` (without query), `path_truncated`, numeric `status`, UTC `time`, monotonic
`duration_ms`, optional `user_agent`/`user_agent_truncated`, and valid lowercase
`trace_id`/`span_id` when provided by the serving context. Path and user-agent
inputs are capped at 2048 and 512 bytes. Canonical and compatibility probes are
excluded by exact path; authenticated traffic is included. Bodies, credentials,
cookies, arbitrary headers and query values are never captured. Diagnostics use stderr.

HTTP and writer spans export only when traces are explicitly configured. Incoming
W3C `traceparent` supplies the parent of one server span. Served routes produce
bounded names such as `GET metrics/events`; unmatched routes retain a method-only
name. Instrumentation sees a bounded request copy without query values, while the
application receives its complete original request and the instrumented context.
This privacy boundary applies before processors/exporters, including legacy,
`http`, and `http/dup` semantic modes. A 5xx response records the actual status and
an error span without copying the problem body.

The process owns tracer and optional meter providers. Exit and exception unwinding
flush providers before shutdown. HTTP instruments are OTel request duration,
active-request and request-count instruments, enabled for export by explicit
`OTEL_METRICS_EXPORTER` configuration; the pipeline instruments above remain
Prometheus-owned. See [configuration](configuration.md#trace-export) for opt-in
variables. Writer batches do not claim to be children of individual ingest requests.

## Failure and recovery behavior

### PostgreSQL unavailable

Ingest and credential checks return retryable HTTP 503, `/health/ready` fails `pgmq_reachable`, and queue
sampling logs warnings. Restore PostgreSQL, then confirm `/health/ready` and queue metrics recover.
Accepted events already in the queue remain durable.

### ClickHouse unavailable

The server starts without any synchronous ClickHouse exchange. `/health/ready` remains
200 and valid events return 202 after PostgreSQL commit while one or all replicas are
unavailable. `/health/pipeline` returns 503. Metric queries may return retryable 503;
explicit deployment migration jobs still require ClickHouse and never run on server startup.
Interrupted and failed query
connections close before errors propagate; the next pool checkout opens a fresh connection.
Pool shutdown closes idle physical connections. Metric queries return retryable HTTP 503.
The writer retains one unchanged batch and closes the source gate before further adapter pulls.
Prefetch is disabled, the inbox and ready-batch buffer are each one element, and a read already
in progress may finish. For the single constant batch key, a conservative retained-delivery
bound is `2 * writerBatch + adapterBatch + 3` (11003 at defaults); recovery itself retains
one unchanged active batch. Framework buffers and chunks account for the rest.
A separate physical connection probes storage every five seconds (750 ms deadline); ping permits
another insert attempt, and only a successful insert reopens consumption. Inserts have a 30-second
deadline. Each attempt validates the actual insertion connection and, in replicated mode,
complete UUID coverage, one-shard cardinality, exact cluster UUID inventory, schema and checked
writer settings within eight seconds, leaving twenty seconds for the all-replica quorum wait.
A ping is only a retry hint. Cached connections repeat validation before every batch.
Unavailable observations retain events; observed mismatches park them with a safe log reason
and submit no event INSERT. Both retry automatically after correction. Never lower quorum
or switch to direct mode to bypass a mismatch. The endpoint must route fresh connections
across all configured replicas, and runtime users need SELECT on the inventory and schema
system tables plus the remote/cluster privileges needed to inspect every replica.
A target repaired behind the same endpoint recovers in the running process. Environment
selectors change only through a rollout; retain PostgreSQL queues during that rollout.
Failed connections are discarded. Native batch lease renewal uses at least 60 seconds.

`kansoku_writer_breaker_state` is 0 while closed, 1 while unavailable, and 2 for a rejected
SQL/schema insert. State 2 parks the batch and retries at the same cadence; repair the schema
rather than replaying valid data. Recovery failures increment their own counter. Batch-flush
histograms include time retained for recovery. Alert on an open breaker and archive growth.

The adapter delivery maximum is 9223372036854775807, with a proven source pause. Its underlying
read count is still a finite Int32; overflow fails rather than archiving a valid event. This is
a practically non-exhausting delivery policy, conditional on finite PostgreSQL disk/WAL capacity
and eventual storage recovery. Ordinary storage retry renews the held batch without consuming
more deliveries. A restart redelivers leased messages after visibility expiry; immutable acceptance
and canonical reads make uncertain committed inserts safe. Allow at least the 35-second total
writer shutdown deadline before forcibly terminating the process.

Run `just ch-buffering-acceptance` for packaged startup/admission/mismatch/recovery checks
using the fast Nix-native direct and replicated fixture. Add `--production-fixture` for a
major change's exact production-version Linux fixture under Apple Container; its evidence
has a separate platform/version scope. Docker and Colima are not used for ClickHouse.

Run `just outage-acceptance` for the owned packaged-server ten-minute, 200-events/s outage and
restart proof, or `just outage-smoke` for a short recovery regression. Both require native tools
from `nix develop`, own their stores/processes, fail on missing required cases, and record private
measurement reports under `.dev/acceptance/outage-*/report.json`. See the
[capacity procedure](capacity.md) for finite disk and drain budgets.

### Malformed queued payload

A payload that no longer decodes as an analytics event is dead-lettered and increments
`kansoku_writer_dead_letters_total`. Inspect the archived body and producing version before any
manual replay.

### Graceful shutdown

Allow routing to converge while the retiring pod still serves. SIGTERM or SIGINT
withdraws readiness and closes the listening socket. Warp allows 30 seconds for admitted
requests. Concurrently the writer allows 30 seconds for drain within 35 seconds total.
Keep PostgreSQL, its proxy and the query pool available until both drains finish.
Allow 60 seconds after the signal for shutdown including telemetry. Producer-side Haskell clients still need their own `flush`/`close` handling.

## Event identity and analytical replay

`kansoku.accepted_events` retains account/event IDs, canonical producer SHA-256 hashes, first
acceptance times and optional erasure tombstones indefinitely. Budget PostgreSQL disk for this
ledger as well as queued payloads. Do not truncate it during queue maintenance: that would allow
an old ID to be normalized and accepted again. It contains no complete event payload.

`analytics.events_canonical` is the internal logical source, currently `events_raw FINAL` with
its native JSON column explicitly projected. Query-time sums, averages, sessions and identity
joins use that source. Daily event/page-view rollups store exact distinct event-ID states; use
`uniqExactMerge`, not `countMerge`. Duplicate physical raw rows are expected after uncertain
insert acknowledgements. Their logical identity does not depend on background merges or a
finite insert-block token window.

Migration `0017_replay_safe_sources.sql` requires the writer stopped for its entire execution.
It builds replacement rollups from canonical retained rows, verifies every aggregate group,
then atomically swaps each public table name. If interrupted, keep the writer stopped and the
native maintenance session fenced. Inspect fresh guarded history and follow the
[explicit recovery runbook](clickhouse-migrations.md#interruption-receipts-and-explicit-repair)
for the recorded attempt and selected step. Never replay the whole original SQL file or clear
native history; an additive backfill into an existing rollup can double-count, and repeating
an exchange can swap the old table back in. Fresh-install and interrupted-rebuild native checks
verify this administrative boundary.

## Data maintenance

Identity evidence and raw identifiers require special handling for erasure and fingerprint
retention. Follow [Identity data deletion and fingerprint retention](../runbooks/identity-data-deletion.md)
exactly; those ClickHouse mutations are asynchronous, expensive, and irreversible.

The raw `analytics.events_raw` table is the event source of truth. Establish external backup,
retention, disk, and replica procedures appropriate to the deployed ClickHouse topology. Kansoku
does not currently automate backups or tenant-specific raw-event retention.

[Documentation index](../README.md)


Identity-resolved metric queries prepare exact, account/date-scoped snapshots on their physical
ClickHouse query connection. The query role needs permission to create temporary tables and
read the three identity indexes plus `system.tables` and `system.parts`. The public
`analytics.events_resolved` SQL view remains independent of these application sessions.

Each connection allows 64 MiB for signal observations, 64 MiB for session observations and
128 MiB for resolved contexts; construction queries have a 256 MiB memory cap. Multiply the
resident 256 MiB cap by the configured query pool size when sizing ClickHouse memory. Exceeding
a cap fails the request and disposes the connection; it never serves a truncated identity map.
New index parts, mutations and table replacements trigger rebuilding before reuse. Fingerprint
expiry also triggers rebuilding even without storage changes; an engine-clock guard fails
closed if a deadline crosses during request preparation. Pool disposal, idle expiry and
shutdown remove the temporary snapshots. Complete erasure must scrub all three indexes and
raw/replayable inputs as described in the identity deletion runbook.

## Administrative lifecycle

Use [kansoku-admin](administration.md) for key metadata/revocation, resumable identity unlinking
or explicit-fact deletion, applied event/fingerprint retention, transactional archive replay,
bounded purges and rejection inspection. Normal startup applies no maintenance policy. Confirmed
jobs persist a global fence and keep it on failure; inspect and resume instead of replaying old
migration files or manually clearing state.

## Replicated runtime policy

For one shard with two replicas, configure `KANSOKU_CH_MIGRATION_CLUSTER` and
`KANSOKU_CH_MIGRATION_REPLICA_IDS` consistently in migrations, the runtime and
administration. The inventory is a canonical set of expected server UUIDs, not a
count or a list discovered from whichever servers answer. Native endpoint/TCP/TLS
configuration remains separate from migration HTTP transport. Direct mode remains
the default only when both topology selectors are absent.

Every new writer connection uses synchronous insertion, quorum equal to the
expected replica count, serial quorum inserts, a 20-second server quorum timeout,
raw and dependent-view block deduplication, and materialized-view errors that
propagate to the writer. Effective settings are checked rather than silently
accepted or downgraded. A stopped replica sacrifices write availability: queue
acknowledgement waits for complete native success. Recovery reconnects and reapplies
the same policy, and re-evaluates dispositions/retention for its held payloads.
An HTTP ingest 202 acknowledges PostgreSQL acceptance, not a native write.

Insert-block deduplication has finite windows. An identical native batch retry can
avoid physical duplicate raw rows within those windows; regrouped or late replay
still depends on immutable event acceptance, canonical facts and replay-safe
aggregate states. Do not advertise unbounded physical exactly-once storage,
cross-table transactions or filesystem power-loss durability from quorum settings.

Ordinary analytics reads remain eventually consistent. Kansoku-owned immediate
verification uses an explicit same-connection synchronization helper; see
[the reader guide](consume-clickhouse.md). Maintenance has the stronger all-replica
fenced protocol in [administration](administration.md). The identity cache's
`system.parts` size estimate remains replica-local and is not a completion barrier.

Run `just ch-runtime-replicated` in the Nix shell with an explicit local
`CLICKHOUSE_MIGRATE_DOCKER_CONTEXT` for the owned exact-candidate proof. Focused
cases use `python3 scripts/clickhouse_replicated_runtime_acceptance.py --case
maintenance` (or `topology`, `rebuild`, `writer`, `readback`); `--packaged` exercises
the Nix production executables. Missing prerequisites fail rather than skip.
Private reports under `.dev/acceptance/` retain settings, UUIDs, job/fence and
population observations. The local Docker proof does not qualify a managed
production endpoint, Linux application client or automatic replica replacement.

## Operate overlapping servers

Use a maintenance window to replace a legacy writer with one coordinated pod.
Verify both histories, ingestion and delivery before enabling overlap. Online
checks run the candidate image in order.

```bash
kansoku-migrate verify --json
kansoku-ch-migrate deployment-check --json
```

Require both exit codes to be zero and retain both reports. Pending migrations
require separately scheduled maintenance. Keep releases serialized. Use a fresh
attempt for every upgrade and rollback and retain online mode during scale-down.
Only deploy pairs proven together with the same queue and migration contracts.
During partial rollback include every live digest. Never introduce a third image
or undo a Deployment outside the verification workflow.

Two or more pods require spare capacity, zero unavailable, one surge, separate
hosts where possible, and proof of backend readiness before old endpoints retire.
The proposed 15-second minimum readiness, 30-second public drain, 90-second
pre-stop delay and 150-second grace need qualification on the actual load balancer.
A single pod uses Recreate. No uninterrupted rollout is claimed without the
[Plan 81](../plans/81-support-multiple-kansoku-server-pods.md) routing tests.

Sum request counters across pods. Take the maximum of duplicated queue gauges.
Alert on missing scrapes, rising oldest age or depth, stalled local batches and
sustained growth in `kansoku_writer_contention_total` and
`kansoku_writer_contention_seconds_total`. Brief contention is expected.
An idle writer stays healthy while a peer drains. A lost writer's messages become
available after their leases expire, normally 60 seconds after the last renewal.
ClickHouse outages can delay analytics while admission remains available.
