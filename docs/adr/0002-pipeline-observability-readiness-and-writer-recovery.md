---
type: Architecture Decision Record
title: Pipeline observability, readiness, and writer recovery
description: Add OpenTelemetry tracing, Prometheus pipeline metrics, ordered readiness checks, and logical writer-connection recovery for the PGMQ-to-ClickHouse pipeline.
timestamp: 2026-12-27T20:11:50Z
generated:
  by: human:kansoku-maintainers
  at: 2026-07-19T00:00:00Z
docId: ADR-2
status: Accepted
date: 2026-07-19
---

# ADR 0002: Pipeline observability, readiness, and writer recovery

- Deciders: Kansoku maintainers

## Context

Kansoku accepts analytics events into a durable PostgreSQL PGMQ queue and writes them to
ClickHouse in Shibuya-managed batches. Process supervision detects a dead writer, but before
EP-16 the service exported no spans, queue or writer metrics, or signal that a live writer was
failing to flush. Operators could only diagnose pipeline health by querying both databases.

The public analytics API already owns `/metrics/*`, and the served Servant type is also the
source of the public OpenAPI document. EP-14 separately established ingest-only CORS and body
limits. Operational telemetry must not enter those public API or middleware contracts.

Live dependency failure also exposed a driver ownership problem. ClickHaskell serializes a
connection through an internal `MVar`; when an operation fails and the driver's immediate
reconnection fails too, that opaque state can remain empty. Reusing the handle then blocks
forever, preventing queue recovery and graceful cancellation.

## Decision

Kansoku uses OpenTelemetry for traces and Prometheus for operational metrics. Real trace SDK
initialization is opt-in through standard OpenTelemetry exporter variables; with none present,
development retains the no-op provider. The server owns the provider lifetime and shuts it down
after writer/HTTP supervision unwinds, flushing buffered spans. A registered `console` exporter
supports collector-free validation, while configured OTLP remains the production export path.
Its JSON snapshot includes name, trace/span IDs, attributes, events and status so executable
privacy checks inspect the complete captured span rather than only its name.

Prometheus owns writer/backlog instruments plus the ingest instruments below: queue length, oldest queued-message
age, writer batches, successfully written events, batch insert duration, insert failures, and
decode dead letters. `GET /internal/metrics` is an exact WAI-level operational route on the main
port. It stays outside Servant/OpenAPI, ingest CORS, and body-size handling, and can be disabled
with `KANSOKU_INTERNAL_METRICS_ENABLED`.

A supervised poller samples PGMQ metrics once per configured interval and publishes one shared
sample to Prometheus and pipeline health. `/health/ready` evaluates only bounded
PostgreSQL/PGMQ admission reachability. `/health/pipeline` evaluates writer liveness,
PGMQ, fresh successful topology observation, breaker state, native query reachability,
queue depth and successful-flush age. Storage outages and backlog cannot remove a pod
from ingest service while its durable admission store works. The existing READY depth
and age variable names remain compatible and control pipeline diagnostics.
The local flush clock starts when a batch handler starts and stops at success.
A retry preserves that clock. An idle peer has no local flush deadline. Ignore samples
older than three poll intervals. Shared queue depth and oldest age expose a fleet
that has stopped pulling. On shutdown admission also checks the drain signal.

The batch writer owns a logical `WriterConnection`, not a process-lifetime physical driver
handle. It lazily opens and caches one ClickHouse connection, clears that cache whenever an
operation throws, and opens a fresh connection on the next Shibuya delivery. Query connections
remain in EP-11's separate bounded pool. The batch handler converts synchronous insert failures
to `AckRetry` and rethrows asynchronous cancellation so supervision and graceful shutdown remain
effective.

## Shared probes and query connection lifetime

The operational Servant surface uses released servant-health 0.1.0.0, independently
of the public analytics API. `/health/live`, `/health/ready` and `/health/pipeline` use its fixed
200/503 JSON contract. Each check has a startup-allocated failure tracker; consecutive
failures retain their onset until recovery. Liveness reads in-process state only.
Admission checks only PGMQ; pipeline short-circuits in the order above. Native ClickHouse ping is a
query-path dependency check; it does not scan tables. External checks have a 750 ms
budget including pool wait and disposal, and the complete probe has a 2 second budget.
The legacy `/health` and `/ready` routes are removed; existing deployments must
use `/health/live` and `/health/ready`. The three canonical probe paths stay outside
customer OpenAPI, auth and ingest middleware, and form the shared access-log
exclusion inventory. Readiness exposes the first failure through the canonical
contract. Pipeline has its own failure tracker and the same exact schema. The fleet
two-probe conformance adapter remains supported.

Query operations let exceptions escape the resource-pool callback, so failed handles
are physically disposed before errors propagate. A later checkout creates a fresh
connection. Idle resources close after 60 seconds and application shutdown closes the
pool. The writer keeps its independent connection/retry ownership.

The released driver at `mori://KovalevDima/ClickHaskell/packages/ClickHaskell`,
v1.1.0 revision `4524fbdd08cd0cf4a3468180323cbf6c4cf5667b`, reconnects during
exception cleanup and has no public close operation. A minimal checked-in compatibility
repair in `vendor/ClickHaskell` adds idempotent close, invalidates failed handles without
reconnection, and closes sockets on failed or interrupted initial authentication. Cabal
and Nix consume the same source. Native regression tests use a controlled TCP proxy and
an isolated real ClickHouse instance to exercise failed connect, stalled handshake,
stalled query, failure without reconnect, cancellation and size-one pool recovery. The
external watchdog prevents a broken deadline hanging the suite. Keep this repair until a
released driver supplies equivalent lifetime behavior and passes those native tests.

## HTTP tracing and access privacy

One outer WAI span observes the assembled application, with exact analytics and
operational Servant proxies annotating its route. No Raw root fallback creates an
empty route label. An inner access logger observes actual auth, body-limit, framework
and application statuses; the existing problem boundary retains its CORS placement.
Incoming W3C context becomes the remote parent, and valid serving IDs correlate with
one JSON access line. Unmatched requests have method-only span names.

The only production-exposed HTTP middleware sanitizes instrumentation inputs before
capture: no raw or parsed query, only necessary propagation/host/user-agent headers,
and bounded path/user-agent input. The inner closure restores the complete original
request with the instrumented vault. Response callbacks also capture the sanitized
copy. Exported spans and access records therefore omit query values, credentials and
payloads in all three HTTP semantic modes. Shared probe paths emit no access records.

Access JSON writes to stdout in one line operation; application diagnostics remain
on stderr. Its fixed fields are method, query-free path, path truncation flag, numeric
status, UTC time, monotonic duration_ms, optional user-agent and its truncation flag,
and valid lowercase trace/span IDs. Input byte limits are 2048 for path and 512 for
user-agent. No body or arbitrary header capture is provided.

Tracer and optional meter providers are installed before constructing instrumentation.
Trace export requires explicit endpoint/exporter configuration; HTTP metric export
requires explicit OTEL_METRICS_EXPORTER. SDK_DISABLED takes precedence. Bracket exit
flushes both providers before shutdown, including exception unwinding. Prometheus
pipeline ownership and the lack of per-event queue trace propagation remain deliberate.
In-memory span tests cover production route annotation, remote parenting, concurrent
context isolation, bounded failures and secret absence; separate subprocesses cover
legacy/stable/duplicate semantic modes and buffered normal/exceptional shutdown.

The verified dependency cohort is WAI instrumentation 1.0.0.0 with the existing 1.0
SDK/API and `mori://shinzui/hs-opentelemetry-instrumentation-servant` at immutable
revision `5e99a7857032484abc669076704dee4335e7d0ad` for MultiVerb/AuthProtect
support. Cabal and Nix pins agree.

## Alternatives considered

- OpenTelemetry metrics were rejected for this surface because they require an OTLP collector;
  a direct Prometheus scrape works in development and production without another process.
- `/metrics` was rejected because it is already the analytics query namespace. A separate
  listener was rejected as unnecessary deployment surface.
- Adding `/internal/metrics` to Servant was rejected because it would publish an operational
  endpoint in the customer-facing OpenAPI document and pull it inside ingest middleware.
- Querying PGMQ on every readiness request was rejected because probe frequency would dictate
  database scan load and could make readiness itself expensive.
- Trusting ClickHaskell's in-place reconnect was rejected after live recovery hung and source
  inspection showed the unrepairable empty-lock path. Restarting the whole Kansoku process was
  rejected because Shibuya already provides safe redelivery and the service owns the physical
  connection boundary.
- Swallowing all `SomeException` values as retryable insert failures was rejected because it also
  swallows thread cancellation and can wedge graceful shutdown.

## Consequences

Operators can distinguish a dead writer, an unreachable queue, excessive backlog, and a live but
stale writer in one pipeline response, and can correlate those states with scrape counters and
exported spans. Default development requires no exporter or new environment variables.

The queue sample is deliberately eventually consistent. A missing or stale sample disables the
two pipeline threshold checks; PostgreSQL reachability still fails independently. Readiness
recovers after backlog drains and does not retain historical failure state, so alerting should
also watch the monotonic insert-failure and dead-letter counters.

The source gate pauses before adapter pulls while one unchanged batch is retained. Prefetch is
disabled, the inbox and ready-batch output each have capacity one, and the gate cancels an
internal empty-poll pull on opening. For the single constant key, the conservative retained
bound is `2 * writerBatch + adapterBatch + 3`, including the active/ready batches, adapter
chunk and handoff slots (11003 at defaults).
One already-issued read can finish. Failed inserts invalidate their connection; a separate
750 ms native probe runs every five seconds, and only a successful bounded insert reopens
consumption. Native batch lease renewal uses at least 60 seconds. SQL/schema errors park and
alert rather than exhaust deliveries. Cancellation propagates through probes and recovery.

The adapter maximum is Int64 maxBound (9223372036854775807), with native read_ct still Int32.
This is practically non-exhausting, not an unbounded outage guarantee; overflow fails rather
than archives valid data. Durable capacity and eventual storage recovery remain prerequisites.
Malformed payloads archive explicitly. The queue/archive gauges, breaker state (0 closed,
1 unavailable, 2 parked), recovery failures, newly queued events and rate-limited requests
separate admission, replay and outage behavior. Batch residence includes retained recovery.

Changes to operational route placement, readiness semantics, writer connection ownership, or
trace/metric export boundaries must update the server, conformance and readiness tests, EP-16,
and this ADR together.

## Ingest outcomes

The same process-owned `PipelineMetrics` instance reaches the shared ingest service.
`kansoku_ingest_events_total{outcome,transport}` counts acceptance only after queue commit
and rejection once per event. `kansoku_ingest_rejections_total{reason,transport}` counts each
distinct constructor-derived reason once per event. Timestamp adjustments use
`kansoku_ingest_timestamp_adjustments_total{adjustment,transport}` with `skew_corrected` and
`clamped`. All label vocabularies are fixed; payload, account and credential values never
become labels. Single and batch routes share this path; beacon integration extends it.

Quarantine failures and cleanup lag have dedicated instruments. Queue depth and oldest age
remain the backlog signals; accepted and written counters are not an exact equality invariant
because retries and replay affect writer attempts. Queue failures log a constant diagnostic,
so statement/parameter dumps cannot expose payloads.

## PostgreSQL diagnostic lifetime

Quarantine owns short-lived dedicated PostgreSQL connections rather than borrowing from the
credential/queue pool. Its deadline covers connection setup and the database operation. A
blocked-query regression exposed blocking libpq result reads and Hasql's result-draining
exception cleanup: timeout and cancellation could hang behind a lock. Released Hasql
1.10.3.7 and 2.0.1.0 still perform that cleanup. Kansoku therefore owns the small nonblocking
libpq path in `Kansoku.Ingest.Quarantine`: asynchronous connect/poll, parameterized JSONB
commands, explicit output flush, IO-manager waits before results, and local socket closure on
failure or cancellation. This path uses dedicated connections and never changes pool state.
The credential/queue driver remains the normal released dependency.

The libpq dependency is released postgresql-libpq 0.11.0.0 (upstream v0.11.0.0, commit
`a9122f8ecc11365a26a5489b3a2e1cdf64c0c661`), verified against Hackage and upstream tags.
Its intended source handle is `mori://haskellari/postgresql-libpq/packages/postgresql-libpq`;
Mori registry coverage is pending. The Hasql source is `mori://hasql/hasql/packages/hasql`.
Owned blocked-query, cancellation, stalled-handshake, socket-close and recovery tests protect
this lifetime boundary.

## Released queue lifecycle baseline

Both build paths consume released Shibuya core 0.10.0.1, PGMQ adapter 0.16.1.0 and
PGMQ client/migration 0.6.1.1. The native PGMQ component installs the SQL schema through
explicit administrative migrations. Kansoku's graceful writer shutdown allows 30 seconds
to drain and a finite 35-second total deadline. The handler propagates all
SomeAsyncException cancellation, including AsyncCancelled.

Owned PostgreSQL tests verify real adapter acknowledgement, retained processor failure
on exhausted acknowledgement, cancellation and repeated stop, and a lost dead-letter COMMIT
confirmation. The latter closes a test proxy after PostgreSQL commits but before returning
CommandComplete. Shibuya retries the failed finalizer; the adapter's transactional source-row
claim prevents duplicate dead-letter insertion. This establishes queue lifecycle behavior;
ClickHouse replay safety and source pausing require the subsequent acceptance-ledger and
storage-breaker work.

## Native command/query classification repair

The same vendored 1.1.0 driver consumes progress/profile status packets during commands and
inserts, including CREATE-AS-SELECT/INSERT-SELECT cache preparation. Commands still reject data
rows. QueryKind wire codes are corrected to 0/1/2: the original offset labels an initial request
as secondary, changing native analyzer and query-log behavior. Hackage and upstream tags still
select 1.1.0 on 2026-10-15. Native same-socket command/ping and benchmark query-log checks cover
these repairs; the benchmark counts preflight and cache construction, not only the final SELECT.

## Startup-independent storage observation

Server startup performs no ClickHouse exchange. A supervised observer starts Unchecked,
bounds complete topology checks to eight seconds, waits five seconds between attempts,
and records the observation time, typed category and safe reason. Results older than
twenty seconds are stale. Ordinary native failures remain in the retry loop; cancellation
escapes and releases partial acquisitions. HTTP probes only read the snapshot.
Unavailable/indeterminate exchange and positively observed mismatch are distinct; the
writer owns its breaker and independently validates every batch. Neither a successful
ping nor an observer snapshot authorizes an insert. Runtime mismatch parks valid data
without archiving or acknowledging it, preserving admission while operators repair the
target or roll out corrected environment selectors. Query failures remain retryable 503.
Full write admission and budgets are in [ADR-4](0004-queryable-event-properties-and-identity-resolved-projection.md).

## Multiple server processes

Each server consumes the same PGMQ queue. Serialize queue creation with transaction
key (726401,4). A replicated batch tries session key (726401,3) inside its existing
shared traffic scope, before rewriting or submitting. Direct storage skips this key.
A busy consumer releases the scope, waits 25–100 ms with jitter and renews its leases
on re-entry. Its storage breaker stays unchanged. Each retry rechecks dispositions.
Failed unlock or cancellation discards the session. Lost sessions can leave native
requests in flight, so retain serial all-replica quorum, logical replay protection
and independent maintenance drain evidence. All writers to a replicated destination
must share one PostgreSQL database and this protocol. The retained-message bound
applies per process, including replacements.

SIGTERM and SIGINT start concurrent HTTP and writer drains. Keep dependencies alive
through both. The shutdown signal withdraws admission while liveness remains local.
See [Plan 81](../plans/81-support-multiple-kansoku-server-pods.md) for qualification limits.
