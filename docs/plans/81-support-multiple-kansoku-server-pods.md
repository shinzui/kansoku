---
id: 81
slug: support-multiple-kansoku-server-pods
title: "Support multiple Kansoku server pods"
kind: exec-plan
created_at: 2026-12-27T19:13:01Z
intention: "intention_01mawekr3ve4vbzwyrk4t3h3yy"
provenance:
  created_by:
    model: "gpt-6.3-astra"
    harness: "codex-cli"
    at: 2026-12-27T19:13:01Z
  revisions:
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T19:26:41Z
      mode: "discuss"
      note: "Evaluate writer coordination with two live servers, compare quorum modes and ClickHaskell changes, and qualify per-batch exclusion before election."
---

# Support multiple Kansoku server pods

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture

Run two or more copies of `kansoku-server` behind one Kubernetes Service. A pod is one running copy with its own HTTP listener. Any ready pod can accept an event, recognize a retry sent to another pod and answer an account's queries. During ordinary pod replacement, a healthy peer keeps accepting traffic. If the pod delivering events to ClickHouse disappears, a peer takes over and drains the same durable queue automatically.

Prove this by sending requests to two packaged processes on separate ports, removing the writer during an insert and comparing the eventual analytics results with the events accepted through both ports. Then make the deployment capable of selecting more than one serving pod. Planned maintenance can still pause protected traffic.


## Progress

- [ ] M1. Two packaged servers consume the same queue and serialize replicated inserts without parking on ordinary contention.
- [ ] M2. Health distinguishes idle consumers from stalled delivery and either pod can shut down while a peer continues serving.

- [ ] M3. Crash, connection loss, replay, storage outage and maintenance tests pass against both supported ClickHouse configurations.
- [ ] M4. Operator guidance and tested deployment configuration support scaling up, replacing a pod and returning to one.


## Surprises & Discoveries

**2026-12-27 — The overlap problem occurs at the table.** In disposable two-replica tests on native ClickHouse 26.8.28.14 and Apple Container Altinity 26.3.60.10002, stopping fetches on the second replica held an insert open on the first. With quorum two and serial inserts, an overlapping insert on the other replica failed with code 286 (`UNSATISFIED_QUORUM_FOR_PREVIOUS_WRITE`). With parallel quorum enabled, both succeeded. These were independent HTTP clients without the Haskell driver.

Two processes of the unmodified local Cabal server executable against the Altinity fixture shared one queue with adapter and writer batches of one. Both became ready. Pausing fetches for `analytics.events_raw` on both replicas and sending a distinct event to each port forced contention. The server log confirmed 286. After restoring fetches the failed insert retried and the queue emptied. This small run did not exercise crash recovery or measure throughput.

```text
During overlap     readiness 200/200    writer breaker states 2/0    native submissions 1/1
After recovery     readiness 200/200    writer breaker states 0/0    native submissions 2/1
Canonical counts   replica 1 = 2        replica 2 = 2
```

**2026-12-27 — Parallel quorum changes what verification can see.** In a separate Altinity test, two PostgreSQL sessions took turns using a nonblocking advisory lock for two serial quorum writes to a fresh ReplicatedMergeTree table. The second client saw contention, deferred submission and succeeded on retry after release. Both replicas returned IDs 1 and 2. The same table then received IDs 3 and 4 using parallel quorum. Both writes succeeded. After `SYSTEM SYNC REPLICA` on both replicas, ordinary reads returned 1–4 while sequential reads returned only 1–2 on both. A subsequent serial write of ID 5 brought sequential reads to 1–5. This demonstrates the risk of mixing modes even when every replica acknowledges. The lock experiment used independent clients and a simple table. Production batch integration and dependent views still need M1 and M3.


## Decision Log

**2026-12-27 — Initial proposal, superseded after testing.** Elect a single queue consumer using a dedicated PostgreSQL session to preserve serial inserts and one process's bound on retained messages. The experiments above narrow the coordination requirement to overlapping writes.

**2026-12-27 — Qualify a lock per replicated batch first.** Every pod already has a consumer, queue leases, an independent connection and a PostgreSQL session covering each write attempt. Reuse that session for a short exclusive reservation on the shared destination. A waiting pod keeps its own batch. This avoids leader monitoring, role transitions and a standby shutdown path. It preserves synchronous all-replica writes. It adds contention and increases total in-flight messages with pod count. M1 must measure both before promoting the design. This is a recommendation under evaluation.

**2026-12-27 — Preserve single-pod operation and make overlap opt-in.** Older binaries ignore this coordination protocol. Introduce the new image at one pod before enabling overlap. The deployment changes belong to the infrastructure owner. Live environment changes and publishing a release are separate operations.


## Outcomes & Retrospective


## Context and Orientation

The explicit cap lives in `mori://tan/tan-app-infrastructure/packages/kansoku`. Its `serving.ts` function `createKansokuServing` sets one replica during serving, zero during bootstrap and maintenance, and uses `Recreate`, which stops the old pods before starting replacements. Its `index.test.ts` asserts this. A ClickHouse replica is a storage copy. The two storage replicas already covered by [Plan 63](63-keep-writes-and-maintenance-jobs-correct-on-a-replicated-cluster.md) can still have a single application pod. [Plan 72](72-keep-kansoku-starting-and-accepting-events-while-clickhouse-is-unavailable.md) established that ingest can remain available during a storage outage.

In `kansoku-server/app/Main.hs`, `runServer` calls `provisionQueue` from `kansoku-core/src/Kansoku/Ingest/Queue.hs` and unconditionally starts a writer alongside HTTP, the queue sampler, topology observer and quarantine cleanup. PGMQ is the durable message queue in PostgreSQL. A reader temporarily hides a message from other readers until it acknowledges success or the visibility timeout expires. The current writer renews that timeout while retrying. It does not elect a single consumer across processes.

[ADR-1](../adr/0001-sdk-grade-ingest-contract-boundaries.md) and [ADR-3](../adr/0003-api-key-authentication-and-account-scoped-analytics.md) make PostgreSQL authoritative for credentials and accepted identities. In `kansoku-core/src/Kansoku/Ingest/Acceptance.hs`, `acceptQueuedBatch` claims account and event ID together and publishes in the same transaction. A 202 means durable acceptance, which can precede analytics visibility. Rate limits apply per credential per process. Preserve these semantics across pods.

[ADR-2](../adr/0002-pipeline-observability-readiness-and-writer-recovery.md) separates readiness to accept events from delivery diagnostics. [ADR-4](../adr/0004-queryable-event-properties-and-identity-resolved-projection.md) requires every configured storage replica to confirm replicated inserts. See `roleSettings` in `kansoku-core/src/Kansoku/ClickHouse/Consistency.hs` for serial quorum settings. A retry can create extra physical rows. The canonical view and replay-safe aggregates must count each accepted identity once, even when a retry groups events differently.

[ADR-17](../adr/0017-fenced-resumable-administration-and-applied-retention.md) and [ADR-22](../adr/0022-explicit-clickhouse-migrations-and-persistent-administrative-sessions.md) require a persistent maintenance fence, a database record that blocks protected work across processes and restarts. A shared traffic lock covers each admitted operation. Maintenance waits for exclusive access and independent evidence that outstanding native requests have finished. Migrations run explicitly. The deployment contract in `mori://tan/tan-app-infrastructure/okf/adrs/concepts/ADR-25` runs migration Jobs ahead of each new image. Even a rolling deployment can include this intentional interruption.

[ADR-10](../adr/0010-owned-executable-acceptance-environments.md) requires packaged binaries and disposable stores. [Proposed ADR-27](../adr/0027-best-effort-live-activity-isolated-from-writing.md) keeps future live notifications independent of delivery. Do not add a notification dependency or require clients to keep using the same pod.


[ADR-13](../adr/0013-whole-retained-replay-safe-web-sessions.md) already records that sequential reads can hide historical rows during reconstruction. In `kansoku-core/src/Kansoku/ClickHouse/Consistency.hs`, `withConsistentReadbackOn` synchronizes the selected replica and uses sequential consistency on that connection. Ordinary analytics queries allow delayed visibility. Preserve both contracts.

## Plan of Work

### Driver assessment and alternatives

Cabal and Nix use `vendor/ClickHaskell` via `cabal.project` and `flake.module.nix`. On 2026-12-27 Hackage and upstream tags both identified 1.1.0 as the latest release. Upstream `mori://KovalevDima/ClickHaskell/repos/ClickHaskell` at `4360a2760ca98c76b4a09b7ec9df2244548bbb10` includes QueryKind and progress/profile packet fixes already covered locally, serialization changes and a separate proxy prototype. Its open pull request 479 covers failed-connection cleanup. The upstream branch still reconnects during exception cleanup and lacks the local public `closeConnection`. Keep the vendored repair described in `vendor/ClickHaskell/KANSOKU.md`. Driver synchronization in `vendor/ClickHaskell/ClickHaskell.hs` protects one connection. No driver upgrade addresses server error 286.

Compare these alternatives using the same event load, steady queue age, recovery delay, verification results and operational requirements. Uncoordinated consumers recovered in the small test, but `classify` in `kansoku-core/src/Kansoku/Writer/Recovery.hs` parks database exceptions and retries on a five-second probe cycle. Even a specialized retry for 286 would routinely discard physical connections under contention. Parallel quorum requires redesigning sequential verification and mixed-version rollout. Keep those settings unchanged.

A separate one-replica writer Deployment plus independently scaled API pods avoids election and keeps batching efficient. It requires a worker-only startup mode, separate monitoring, migration dependencies and rollout handling. Kubernetes would replace a failed worker while events wait in PostgreSQL. A single desired replica cannot prove exclusion during failures. Prefer that split if measurements show excessive per-pod buffering, small writes or unfair scheduling and the worker restart delay is acceptable. Reconsider election only if a single consumer's resource bound and immediate takeover by an already running peer are both required. Any solution still needs safe replay when a client disconnects mid-insert.


### M1. Qualify per-batch coordination on two servers

Build the smallest real test first in a new `scripts/multi_pod_acceptance.py` with a `multi-pod-acceptance` recipe in `justfile`. Reuse packaged binary resolution, child records and request helpers from `scripts/clickhouse_buffering_acceptance.py`. Use `scripts/isolated_postgres.py` and `scripts/native_clickhouse_fixture.py` for fresh stores. Migrate once before starting clients. For native migration entries follow the explicit predecessor-bound drain evidence in `scripts/clickhouse_replicated_runtime_acceptance.py` and `scripts/drain_evidence_fixture.py`. Issue disposable write and service credentials. Start two processes together with the same database, fresh queue and ClickHouse target, separate loopback ports and independent instances of `NativeProxy` from `scripts/replicated_clickhouse.py`. Prove concurrent provisioning, admission and delivery first. If provisioning races, serialize creation in the same PostgreSQL transaction and keep genuine failures fatal.

Reproduce the 286 case above before adding the guard. Set `KANSOKU_WRITER_ADAPTER_BATCH=1` and `KANSOKU_WRITER_MAX_BATCH=1`. While the first insert waits for replication, require the second process to claim a distinct message. Use live queue read counts, proxy counters and a contention counter as barriers. Always restart fetches during cleanup. After the change expect exactly one submitted insert until release, no contention-induced storage failures, and both messages delivered after release.

In `kansoku-core/src/Kansoku/Maintenance.hs` add a writer-specific wrapper around `withTraffic`. Preserve the shared traffic lock (726401,1) and the persistent fence check. For replicated writes only, use the very same checked-out connection to try `pg_try_advisory_lock(726401,3)` once, with the existing 500 ms coordination bound. This is a database-local reservation, released on explicit unlock or session termination. One Kansoku PostgreSQL installation coordinates all runtime submissions to its one raw table. Key 2 stays reserved for administration. Key by destination even if two queue names feed the table. Keep direct storage on its current path and validate concurrent delivery there.

Return a distinct busy outcome when the call returns false. Release the shared traffic lock and pool resource immediately. On success, run `rewriteQueuedEvents` and the synchronous `insertWriterEvents` in `kansoku-core/src/Kansoku/Writer/Run.hs`, then verify `pg_advisory_unlock(726401,3)` before returning the session. Use masked cleanup and the existing session-destruction path on exceptions, cancellation, ambiguous results or failed unlock. A successful native response followed by uncertain cleanup may be retried safely. Never use the advisory lock as proof that a disconnected native request has finished.

In `kansoku-core/src/Kansoku/Writer/Recovery.hs` distinguish busy from failure. Wait outside all traffic locks with a short randomized delay, initially 25–100 ms capped at 500 ms, then reacquire admission and reread dispositions. Keep at most one active retrying batch per processor. Renew its PGMQ visibility before expiration using the existing renewal callback. Keep the 30-second insert deadline per attempt separate from contention waiting. Propagate shutdown and preserve the storage breaker and lease-failure handling. Only completed work may reach the success path in `kansoku-core/src/Kansoku/Writer/Batch.hs`. An actual 286 after session loss still follows safe storage recovery.

Add contention and cancellation tests using `withMigratedStore` from `kansoku-core/test/Kansoku/PostgresTestSupport.hs` and extend `kansoku-core/test/Kansoku/Writer/RecoverySpec.hs`. Register new suites in `kansoku-core/kansoku-core.cabal` and `kansoku-core/test/Spec.hs`. Compare one, two and three processes with identical traffic and default batch settings. Record submitted batches, rows per batch, lock waits, peak leased messages, queue age and drain time. The conservative retained bound in ADR-2 is 11,003 messages per process at defaults, or 33,009 with three concurrent processes. Prove each claimed batch progresses under sustained contention. Reject this design if a healthy contender starves, healthy contention trips storage alarms, or the same sustained load drains with one pod but grows an unbounded backlog with two. Revisit the separate worker option before expanding the implementation.


### M2. Distinguish idle and blocked writers and drain either pod

In `kansoku-core/src/Kansoku/Observability.hs` record bounded per-process contention counts and waiting duration. In `kansoku-server/app/Main.hs`, `kansoku-core/src/Kansoku/Server.hs` and `kansoku-core/src/Kansoku/Readiness.hs`, keep liveness local and serving readiness dependent on PostgreSQL/PGMQ. Apply local flush age to outstanding local work, starting at the first uncompleted batch or last progress during continuous work. A busy retry must not reset this clock. Keep shared queue depth and oldest-message monitoring so a failure to pull anywhere remains visible. Preserve existing topology and breaker diagnostics. Keep the idempotent quarantine cleanup in `kansoku-core/src/Kansoku/Ingest/Quarantine.hs` per process initially. Test concurrent expiry and row limits. If duplicate scans are costly, guard the cleanup statement separately with a nonblocking transaction lock.

Use the existing SIGTERM and SIGINT notification. Replace the race that lets writer exit cancel HTTP with coordinated shutdown. In `startServer` use Warp's shutdown callback and finite graceful timeout. Withdraw readiness, stop accepting connections and signal the writer to drain. Allow up to 15 seconds for HTTP and the existing 30-second drain within 35 seconds for the writer, running concurrently. Bound shutdown below the deployment's 60-second grace. Cancelled work must release its database session and leave unacknowledged messages available for redelivery.

Extend `kansoku-core/test/Kansoku/HealthSpec.hs` and `kansoku-core/test/Kansoku/ReadinessSpec.hs` for idle, waiting, failed and draining states. Keep `kansoku-core/test/Kansoku/HttpIntegrationSpec.hs` and the probe conformance suite passing. Hold backlog past a short flush threshold, exercise shutdown of both the lock holder and a waiter separately, and start a replacement before stopping a healthy pod. A peer must keep returning 202. The retiring process must exit within budget.


### M3. Exercise failure and maintenance across processes

Extend the same fixture to direct storage and one shard with two storage replicas. Use bounded polling of real state and explicit barriers in the proxy. Capture the process serving each request, lock waits, the submitting process, queue and archive counts, accepted IDs and independently queried results from each storage replica. Keep raw logs private. Fail on a missing prerequisite, dead child outside the intended failure, zero selected cases or a skipped assertion.

With storage unavailable, race equal requests, hold a claimed message and terminate the writer abruptly. Repeat with storage healthy and the proxy holding the reply to a marked insert already visible in ClickHouse. Then break only the PostgreSQL session holding the batch lock while both processes stay alive. Target the exact backend in the disposable database. Hold the original native reply, let a peer attempt an insert and require eventual recovery with no premature acknowledgement even if ClickHouse rejects an overlap. Check cancellation while the queue is idle and during retry. Restore storage and compare canonical and aggregate results using the independent replica checks in `scripts/clickhouse_replicated_runtime_acceptance.py`. Exercise the same logic under a replacement that temporarily brings the process count to three.

Use the packaged `kansoku-ch-migrate maintenance begin` sequence from `scripts/clickhouse_buffering_acceptance.py` while traffic is running. Exercise handoff under the fence. Check protected requests on every port and watch both native proxies. Finish through the existing verified session procedure only after all clients have drained. Use `scripts/drain_evidence_fixture.py` and the retention scenario in `scripts/clickhouse_replicated_runtime_acceptance.py` for the administrative test. Only create fresh, owner-bound drain evidence after establishing exclusion and drain. Use one event older than the one-day cutoff and one current event. First keep the same writer holding a failed batch across retention and prove `rewriteQueuedEvents` in `kansoku-core/src/Kansoku/Maintenance.hs` filters it on retry. Then repeat with handoff and verify the successor delivers only surviving events from the queue. M3 passes when the full cases below succeed on both topologies and the original single-process gates stay green.

### M4. Enable a controlled serving rollout

In `docs/guides/configuration.md`, `docs/guides/operations.md` and `docs/guides/administration.md`, explain shared configuration, writer replacement, shutdown, timeouts, storage outages, maintenance and rollback. Include a connection budget for the peak pod count including the extra replacement pod. Each pod has a 20-connection application pool in `kansoku-core/src/Kansoku/Postgres.hs`, a separate 20-session maintenance pool and dedicated diagnostic sessions, plus its ClickHouse query pool and observers. Include headroom for Jobs and the writer. Two pods can admit up to twice the configured per-process credential rate and burst. Document outer limits. Sum request counters, take the maximum of repeated shared queue gauges, and alert on sustained contention, missing scrapes, stalled local work or growing shared backlog.

Update ADR-2, the historical [Plan 16](16-pipeline-observability-queue-depth-writer-lag-and-exported-telemetry.md) handoff required by that decision and the applicable maintenance guidance. Follow `agents/skills/exec-plan/ADR.md` for strict profile and log updates. Record any edit to an older plan with the provenance script. Refresh the guide log as well.

Implement the deployment change as a separate companion change in `mori://tan/tan-app-infrastructure/packages/kansoku`. In that package's `index.ts` and `serving.ts`, add optional positive integer `kansoku:servingReplicas` defaulting to 1. Reject fractional, zero and negative values. Keep zero for bootstrap and maintenance. For serving counts greater than one use `RollingUpdate` with `maxUnavailable: 0` and `maxSurge: 1`, allowing one extra pod to become ready before retiring an old one. Keep the original one-pod strategy at one. Preserve the probes, 60-second grace, Service selectors, public path allowlist, credentials and Job dependencies. Extend that package's `index.test.ts` for both stacks, all phases, invalid values and the configured two-pod strategy. Check that scaling alone leaves migration Job names and templates unchanged. Update its `README.md` and monitoring instructions. M4 requires passing deployment render tests and the local documentation gates. Keep this milestone open if only the application work is available. No live deployment is required.


## Concrete Steps

Run from the Kansoku checkout root on Apple Silicon macOS with Nix and Bun. Inspect the current dependency sources through Mori before editing. Use the existing dependency versions.

```bash
mori registry search shibuya-pgmq-adapter
mori registry show KovalevDima/ClickHaskell --full
mori registry docs KovalevDima/ClickHaskell
mori registry show shinzui/pgmq-hs --full
mori registry docs shinzui/pgmq-hs
mori path mori://yesodweb/wai/packages/warp
nix develop --no-write-lock-file -c just build-with-tests
nix develop --no-write-lock-file -c just deterministic-test
```

Expect package paths, a successful build and nonempty passing suites with zero pending cases. Rerun both gates after changing core or test wiring. The next recipe is new. Forward its arguments to the new Python script and always select the packaged executables. Run the smoke case for M1, the handoff case for M2 and both full runs for M3. Include all new sources in the Git file set before the Nix build so the flake sees them.

```bash
nix develop --no-write-lock-file -c just multi-pod-acceptance --case smoke
nix develop --no-write-lock-file -c just multi-pod-acceptance --case handoff
nix develop --no-write-lock-file -c just multi-pod-acceptance
nix develop --no-write-lock-file -c just multi-pod-acceptance --production-fixture
```

The default full run uses the native Darwin fixture. The last run needs Apple Container and uses `scripts/apple_clickhouse_fixture.py` for the qualified Linux Altinity database. Never use Colima. Keep evidence separate by fixture, binary revision and scenario. Require an explicit summary like the following for each full run.

```text
Multi-pod acceptance passed: direct and replicated, zero skipped
```

Run the existing regressions and documentation gates from the same root. Each must exit zero. The buffering gate writes evidence under `docs/evidence/clickhouse-buffering/`. Review generated changes before committing.

```bash
nix develop --no-write-lock-file -c just ch-buffering-acceptance
nix develop --no-write-lock-file -c just check
nix develop --no-write-lock-file -c just adr-check
nix develop --no-write-lock-file -c just guides-check
git diff --check
```

For the companion change, resolve the package from the Kansoku root. The package is two levels below its infrastructure workspace. Use the workspace's existing pnpm environment and dependencies. Run the mock deployment tests and type check there.

```bash
app_dir="$(mori path mori://tan/tan-app-infrastructure/packages/kansoku)"
(
  cd "$app_dir/../.." || exit 1
  pnpm exec vitest run apps/kansoku/index.test.ts && pnpm run typecheck
)
```

Expect both staging and production render tests to pass with zero failures and no TypeScript diagnostics. No cluster credentials are needed for the mock tests.


## Validation and Acceptance

**Admission.** Require live and ready HTTP 200 on both ports. With the writer blocked on storage, submit one valid page view with the same account and event ID to both `POST /v1/events` endpoints concurrently. Expect two 202 responses, one row in `kansoku.accepted_events` and exactly one matching queue message, including invisible messages. Change a property under the same ID and expect 400 `event_id_conflict`. Verify indexed batch conflicts, a browser beacon retry using the body credential format in `docs/guides/send-events.md`, and a second account reusing the ID without cross-account reads. Send distinct events through both ports. After recovery query through both using service credentials and compare the account-scoped totals.

**Availability and delivery.** Start at one, scale to two, replace one with temporary overlap and return to one. Sample both metrics endpoints directly. Both processes must be able to deliver, with one replicated insert at a time while the coordination sessions are healthy. An idle consumer must stay ready and pass pipeline checks while its peer alone flushes for longer than the threshold. During a ClickHouse outage both accept, the pipeline degrades, and valid messages remain queued. PostgreSQL unavailability fails readiness. Check that a healthy peer keeps accepting during graceful and abrupt removal of the submitting pod. On a healthy test network require the peer to deliver a new visible event within ten seconds after lock release and resolution of any prior native insert. Measure lock release separately from process death. With the default 60-second visibility timeout and healthy stores allow 120 seconds for small test queues to drain after lock release or storage repair, whichever comes later.

**Replay and maintenance.** Compare the exact accepted account and event ID pairs, excluding intentionally expired rows, with `analytics.events_canonical` and finalized `analytics.daily_event_counts` on every storage replica. Require one logical contribution each, an empty live queue and no valid events in the archive. Record physical raw counts separately. While fenced, both servers must return retryable 503 `maintenance_unavailable` for ingest and protected reads. After admitted work drains, no fresh native insert may start, including after takeover. Prove delivery resumes after verified release. Confirm role changes, liveness and readiness using the existing probe tests and packaged evidence. Mock renders and local processes establish deployment configuration and process behavior. They do not establish managed-cluster routing or absence of downtime during migrations.


## Idempotence and Recovery

Create a fresh private directory under `.dev/acceptance/`, new stores, unique identifiers, loopback ports and credentials for every run. Retain child handles and PIDs. Stop only owned processes and containers, including on timeouts and exceptions. Preserve redacted failure evidence. Rerun against fresh resources without clearing shared queues, changing visibility manually or forcing a fence open.

For adoption, keep one pod and `Recreate` while replacing the old image with the coordinated image. Verify the old process is gone, the queue drains and a test event reaches analytics. Then set the serving count to two in a separate configuration change, staging first. Verify both endpoints and the shared queue before further scaling. Future overlapping images must agree on queue envelopes, lock keys, schema and admission settings. Include every old, new and terminating client in maintenance drain evidence.

If adoption fails, keep the compatible image and return to one pod. Check lock waits, oldest queue age and canonical delivery. Before reverting to an older image restore the one-pod strategy and ensure every upgraded writer has stopped. Confirm schema and queued payload compatibility. Preserve the queue and accepted identities. For a retained maintenance fence use `docs/guides/clickhouse-migrations.md` or `docs/guides/administration.md` to recover the recorded owner before resuming service.


## Interfaces and Dependencies

The deployment unit remains one server executable. All pods share one writable PostgreSQL database, `KANSOKU_QUEUE_NAME`, ClickHouse target and replica inventory, and identical account quotas and ingestion settings. Require session-preserving PostgreSQL connections for advisory locks. No new schema, external coordination service, public route or client header is planned.

The writer-specific traffic wrapper should return an explicit busy or completed result. Infrastructure failures continue through existing exception handling. Keep PostgreSQL connection ownership inside the wrapper. All processes run the existing HTTP and writer supervision. Use the existing queue adapter (`mori://shinzui/shibuya-pgmq-adapter/packages/shibuya-pgmq-adapter`), batch processor (`mori://shinzui/shibuya/packages/shibuya-core`) and queue client (`mori://shinzui/pgmq-hs/packages/pgmq-hasql`). Use `runSettings`, `setInstallShutdownHandler` and `setGracefulShutdownTimeout` from `mori://yesodweb/wai/packages/warp` for bounded HTTP shutdown.

Revision note, 2026-12-27. Two-server and replicated storage experiments isolated quorum contention and a mixed-mode read hazard. Qualify batch-level exclusion first, keeping election and a separate worker as alternatives. No runtime change has been accepted yet.
