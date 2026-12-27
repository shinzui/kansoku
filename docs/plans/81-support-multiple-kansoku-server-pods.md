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
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T19:41:21Z
      mode: "update"
      note: "Require uninterrupted compatible rollouts, read-only migration checks, mixed-version rollback and real Kubernetes drain evidence."
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T19:46:59Z
      mode: "update"
      note: "Bind ledger rows to replica IDs, define verified rollout attempts and isolated operator fixtures, and make contention, handoff and availability tests reproducible."
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T20:07:07Z
      mode: "implement"
      note: "Implement and qualify coordinated batches, shutdown and online rollout checks."
  reviews:
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T19:46:45Z
      verdict: "changes-requested"
      note: "At 0c0eda7, replica history attribution, rollout attempt enforcement, disposable stack support, lease handoff and request timing need executable checks."
---

# Support multiple Kansoku server pods

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture

Run two or more copies of `kansoku-server` behind one Kubernetes Service. A pod is one running copy with its own HTTP listener. Any ready pod can accept an event, recognize a retry sent to another pod and answer an account's queries. During ordinary pod replacement, a healthy peer keeps accepting traffic. If the pod delivering events to ClickHouse disappears, a peer takes over and drains the same durable queue automatically.

Deploy a compatible release and roll back to its predecessor without interrupting ingestion or reads. From the first deployment check until old pods have exited, a continuous client using the real Service and public ingestion route must see zero failed requests without retries. Every accepted event must eventually appear once in analytics. Repeat during a Kubernetes node drain. Healthy databases, sufficient cluster capacity and at least two ready serving pods are prerequisites.

The first transition from a legacy single pod and operations that require exclusive schema changes still need planned maintenance. Separate those operations from ordinary image releases. A release needing maintenance must stop before changing the running service.

## Progress

- [x] (2026-12-27) M1. Two packaged servers consume the same queue and serialize replicated inserts without parking on ordinary contention.
- [x] (2026-12-27) M2. Health distinguishes idle consumers from stalled delivery and either pod can shut down while a peer continues serving.
- [x] (2026-12-27) M3. Crash, connection loss, replay, storage outage and maintenance tests pass against both supported ClickHouse configurations.
- [ ] M4. Fresh, read-only Jobs verify both migration histories on disposable installations, including every replica, and block unsafe releases without fencing traffic.
- [ ] M5. Compatible old and new images serve together in both upgrade directions, with tested deployment settings for overlap and draining.
- [ ] M6. Continuous requests through real Kubernetes routing pass during upgrade, rollback, a failed rollout and node drain, with exact eventual event counts.

2026-12-27 handoff. M1–M3 passed on the packaged server. M4's local
verification and the M5 rendering checks pass. Staging and production each
serve from two pods on the same coordinated image after successful online
verification. See Outcomes for the limits of these checks. The shared Pulumi
program, separate qualification entry point and
attempt journal are in `mori://tan/tan-app-infrastructure/packages/kansoku`.
M4–M6 still need disposable installations, distinct compatible images and
operator runs. The cluster recipe records traffic and
audits operator observations. It does not provision stores, submit revisions,
delay backend registration or evict nodes. See FRIC-49 and the remaining steps
under Outcomes.

## Surprises & Discoveries

**2026-12-27 — The admin client also needs replica coverage.** An early
retention test connected the administrator to the first native port. Both
fixtures refused the job with only one observed UUID and preserved the fence.
A separate round-robin native proxy allowed the job to check both replicas.
A second retention test must submit a row newer than the previous cutoff but
older than the next one, or it never exercises a pending insert.

**2026-12-27 — The shared installation has traffic.** Read-only production
samples on the shared cluster showed one ready Recreate pod and a writer
counter increasing from 140,203 to 140,208. The samples do not establish
producer identity. Never run fault injection there. The shared tenant library
also reserves existing Atomic databases for staging. Direct qualification
needs an independent supported allocation (FRIC-49).

**2026-12-27 — The overlap problem occurs at the table.** In disposable two-replica tests on native ClickHouse 26.8.28.14 and Apple Container Altinity 26.3.60.10002, stopping fetches on the second replica held an insert open on the first. With quorum two and serial inserts, an overlapping insert on the other replica failed with code 286 (`UNSATISFIED_QUORUM_FOR_PREVIOUS_WRITE`). With parallel quorum enabled, both succeeded. These were independent HTTP clients without the Haskell driver.

Two processes of the unmodified local Cabal server executable against the Altinity fixture shared one queue with adapter and writer batches of one. Both became ready. Pausing fetches for `analytics.events_raw` on both replicas and sending a distinct event to each port forced contention. The server log confirmed 286. After restoring fetches the failed insert retried and the queue emptied. This small run did not exercise crash recovery or measure throughput.

```text
During overlap     readiness 200/200    writer breaker states 2/0    native submissions 1/1
After recovery     readiness 200/200    writer breaker states 0/0    native submissions 2/1
Canonical counts   replica 1 = 2        replica 2 = 2
```

**2026-12-27 — Parallel quorum changes what verification can see.** In a separate Altinity test, two PostgreSQL sessions took turns using a nonblocking advisory lock for two serial quorum writes to a fresh ReplicatedMergeTree table. The second client saw contention, deferred submission and succeeded on retry after release. Both replicas returned IDs 1 and 2. The same table then received IDs 3 and 4 using parallel quorum. Both writes succeeded. After `SYSTEM SYNC REPLICA` on both replicas, ordinary reads returned 1–4 while sequential reads returned only 1–2 on both. A subsequent serial write of ID 5 brought sequential reads to 1–5. This demonstrates the risk of mixing modes even when every replica acknowledges. The lock experiment used independent clients and a simple table. Production batch integration and dependent views still need M1 and M3.

**2026-12-27 — A probe can name a different replica from the history reader.** In the pinned 0.2.1.0 source of `mori://shinzui/clickhouse-migrate/packages/clickhouse-migrate`, `ClickHouseMigrate.Internal.ServerPolicy.withTransportChecked` retains the probe identity. A new connection may pass admission on another allowed member. `ClickHouseMigrate.Internal.LedgerSchema.readQuery` returns four event fields without a server ID. Collecting distinct `HistoryReport.server` values alone could certify a replica whose history was never read.

**2026-12-27 — The companion has no disposable deployment target.** In `mori://tan/tan-app-infrastructure/packages/kansoku`, `environment.ts` accepts only staging and production, each with fixed storage and routes. The test override substitutes production target metadata only. M4 needs a separate environment before running real Jobs. M6 needs that same environment for routing and eviction.

## Decision Log

**2026-12-27 — Initial proposal, superseded after testing.** Elect a single queue consumer using a dedicated PostgreSQL session to preserve serial inserts and one process's bound on retained messages. The experiments above narrow the coordination requirement to overlapping writes.

**2026-12-27 — Qualify a lock per replicated batch first.** Every pod already has a consumer, queue leases, an independent connection and a PostgreSQL session covering each write attempt. Reuse that session for a short exclusive reservation on the shared destination. A waiting pod keeps its own batch. This avoids leader monitoring, role transitions and a standby shutdown path. It preserves synchronous all-replica writes. It adds contention and increases total in-flight messages with pod count. M1 must measure both before promoting the design. This is a recommendation under evaluation.

**2026-12-27 — Preserve single-pod operation and make overlap opt-in.** Older binaries ignore this coordination protocol. Introduce the new image at one pod before enabling overlap. The deployment changes belong to the infrastructure owner. Live environment changes and publishing a release are separate operations.

**2026-12-27 — Make compatible releases traffic-preserving.** Keep image-specific checks in deployment order. In online mode they may only observe existing migration state. Never turn an unsuccessful check into automatic maintenance. Run necessary changes separately under the existing maintenance protocol. Require evidence through the load balancer as well as direct process tests because traffic can still reach a retiring pod after deletion starts.

**2026-12-27 — Separate release attempts from replica count.** Select online verification explicitly and keep it selected when scaling back to one. Otherwise a scale operation could recreate the mutating Jobs. Use a new attempt for each promotion or rollback, with separate evidence for every attempt. Reuse the same deployment code on isolated infrastructure so rejection and recovery can be tested without touching shared stacks.

## Outcomes & Retrospective

**2026-12-27 — Packaged delivery.** Baseline `533b50a` reproduced native 286,
one submission per process and one parked writer. With coordination only the
holder submitted during the pause. Three contention retries incurred zero
storage failures. All four raw and canonical events were present on both
replicas within 1.3 seconds of release.

Five minutes at 50 events per second per installation gave these observations.
The queue samples are at one-minute boundaries. Submission counts and peak
leases for the last row include a separate burst of 24,000 events.

| Processes | Queue depth | Native submissions by process | Peak leased | Drain seconds |
| --- | --- | --- | ---: | ---: |
| 1 | 546, 537, 529, 521, 512 | 31 | 552 | 11.01 |
| 2 | 545, 534, 526, 517, 508 | 30, 31 | 548 | 11.20 |
| 3 | 524, 517, 509, 552, 434 | 32, 33, 32 | 24,000 | 10.85 steady, 13.06 burst |

All queues drained with no archived rows, breaker trips or failed inserts.
The three writers delivered 13,077, 12,917 and 13,006 rows with 142, 185
and 149 waits respectively. Both replicas reconciled 39,000 logical IDs and
39,000 physical rows. Batch timing comes from sampled counters, with about
half-second resolution in the steady run. These numbers describe this load
only.

**Shutdown and recovery.** Both full runs passed direct and replicated storage
with zero skipped. The longest observed graceful exit was 30.05 seconds,
including the HTTP body released after writer exit. The longest small-queue
drain was 95.21 seconds. Both fixtures finished with 11 retained IDs on direct
storage and 15 on each replicated copy after crash, replay and retention.
Canonical IDs and daily distinct totals matched separately. The 15 packaged
buffering cases and 40 migration cases passed. The local buffering report is in
`.dev/acceptance/plan81/buffering.json`. A single package was tested across a
working-tree commit, so retain the existing published evidence. FRIC-48 was
resolved by supplying owner-bound drain evidence to the buffering fixture.

**First adoption, 2026-12-27.** The released Linux image for `257d136` has
digest `sha256:69cd18ad9b4155721cc2cb58a02aa74380885768e1dc4d976012a402cbbef462`.
Registry readback reproduced all three migration plans. PostgreSQL reached
Kansoku 0018 and ClickHouse reached 0027 (266 direct steps, 263 replicated).
Both installations completed maintenance with one server and Recreate.
Each replacement accepted one scoped event and returned an authenticated
count of one. Production had an interval with no available pod. The owner
approved a one-release exception to use the next verified hourly backup
before the production migration (FRIC-50). Future migrations retain the
on-demand backup requirement. FRIC-50 in `docs/friction-log/` was resolved
after the operator corrected the API allowlist and verified the backup listing.

The operator ran new read-only Jobs at one replica. Both PostgreSQL checks
reported 24 applied entries including six queue extension migrations, with no
pending, unknown or damaged history. Both ClickHouse checks reported current
history, observing one direct identity and two replicated identities. The
next changes reused the completed Jobs and scaled staging first, then
production. The reviewed configuration and accepted attempts are in
`mori://tan/tan-app-infrastructure/packages/kansoku` at `1daae40c`.

Each installation reached two available pods on separate nodes. Both load
balancer readiness gates passed and both writers delivered. A scoped write
to each pod returned 202 and both authenticated reads reported two events.
A different account sent one public batch and one beacon. Both returned
202 without rejections. Replaying the same payloads on individual pods
left both counts at two. All temporary keys were revoked. One earlier
single-pod staging test logged a transient topology exchange failure and
recovered. Both new production pods reported zero insert failures, zero
dead letters and empty queues at the last sample.

Of 96 sampled production public preflights paired with internal readiness
checks, 95 pairs passed. One preflight timed out before the Deployment
changed. These sparse checks cannot establish uninterrupted ingestion.
The release used the same digest throughout the scale-up and did not
exercise a rollback, a failed rollout or node evacuation.

**Remaining qualification.** Packaged online inspection passed on both
topologies. The tests covered administrative contention, fenced and pending
state, damaged PostgreSQL history, divergent payloads, truncation and pinned
replica reads. The companion passed 42 tests and TypeScript checking. Its
journal tool completed a temporary failure, retry and acceptance sequence.
The two-way lease harness passed a same-binary rehearsal on both topologies.
The recorder passed ten unit tests and a local 150-write, three-read rehearsal.
None of these establishes cross-version compatibility or routed availability.

All six descriptor-dependent invocations refused missing fixtures before
making any cluster changes. FRIC-49 remains logged. Obtain the owned
installations, provision their identities, label resources and bootstrap
without recurring Jobs. Build and attest distinct A and B images and matching
servers. Integrate the operator's evidence collector and serialized release
steps with the observer below. Exercise both real Job failures, recovery and
every rollout scenario on each topology. Review the actual traces before
recording any successful qualification in the release journal.


## Context and Orientation

The explicit cap lives in `mori://tan/tan-app-infrastructure/packages/kansoku`. Its `serving.ts` function `createKansokuServing` sets one replica during serving, zero during bootstrap and maintenance, and uses `Recreate`, which stops the old pods before starting replacements. Its `index.test.ts` asserts this. A ClickHouse replica is a storage copy. The two storage replicas already covered by [Plan 63](63-keep-writes-and-maintenance-jobs-correct-on-a-replicated-cluster.md) can still have a single application pod. [Plan 72](72-keep-kansoku-starting-and-accepting-events-while-clickhouse-is-unavailable.md) established that ingest can remain available during a storage outage.

In `kansoku-server/app/Main.hs`, `runServer` calls `provisionQueue` from `kansoku-core/src/Kansoku/Ingest/Queue.hs` and unconditionally starts a writer alongside HTTP, the queue sampler, topology observer and quarantine cleanup. PGMQ is the durable message queue in PostgreSQL. A reader temporarily hides a message from other readers until it acknowledges success or the visibility timeout expires. The current writer renews that timeout while retrying. It does not elect a single consumer across processes.

[ADR-1](../adr/0001-sdk-grade-ingest-contract-boundaries.md) and [ADR-3](../adr/0003-api-key-authentication-and-account-scoped-analytics.md) make PostgreSQL authoritative for credentials and accepted identities. In `kansoku-core/src/Kansoku/Ingest/Acceptance.hs`, `acceptQueuedBatch` claims account and event ID together and publishes in the same transaction. A 202 means durable acceptance, which can precede analytics visibility. Rate limits apply per credential per process. Preserve these semantics across pods.

[ADR-2](../adr/0002-pipeline-observability-readiness-and-writer-recovery.md) separates readiness to accept events from delivery diagnostics. [ADR-4](../adr/0004-queryable-event-properties-and-identity-resolved-projection.md) requires every configured storage replica to confirm replicated inserts. See `roleSettings` in `kansoku-core/src/Kansoku/ClickHouse/Consistency.hs` for serial quorum settings. A retry can create extra physical rows. The canonical view and replay-safe aggregates must count each accepted identity once, even when a retry groups events differently.

[ADR-17](../adr/0017-fenced-resumable-administration-and-applied-retention.md) and [ADR-22](../adr/0022-explicit-clickhouse-migrations-and-persistent-administrative-sessions.md) require a persistent maintenance fence, a database record that blocks protected work across processes and restarts. A shared traffic lock covers each admitted operation. Maintenance waits for exclusive access and independent evidence that outstanding native requests have finished. Migrations run explicitly. The deployment contract in `mori://tan/tan-app-infrastructure/okf/adrs/concepts/ADR-25` runs migration Jobs ahead of each new image. Today the package's `bootstrap.ts` runs PostgreSQL `up` and `migrate-clickhouse.ts` runs `migrate-clickhouse-v2.sh`. That script begins maintenance before it knows whether any SQL is pending. Even a code-only release can return 503 on every pod. Preserve the PostgreSQL → ClickHouse → server dependency order while removing this interruption for compatible releases.

[ADR-10](../adr/0010-owned-executable-acceptance-environments.md) requires packaged binaries and disposable stores. [Proposed ADR-27](../adr/0027-best-effort-live-activity-isolated-from-writing.md) keeps future live notifications independent of delivery. Do not add a notification dependency or require clients to keep using the same pod.

[ADR-13](../adr/0013-whole-retained-replay-safe-web-sessions.md) already records that sequential reads can hide historical rows during reconstruction. In `kansoku-core/src/Kansoku/ClickHouse/Consistency.hs`, `withConsistentReadbackOn` synchronizes the selected replica and uses sequential consistency on that connection. Ordinary analytics queries allow delayed visibility. Preserve both contracts.

[ADR-24](../adr/0024-package-tan-images-from-the-source-flake.md) requires immutable Linux image identities. [ADR-23](../adr/0023-verified-tls-for-native-clickhouse-connections.md) requires certificate verification when native TLS is configured. Test real previous and candidate images by registry digest, the immutable identifier of their content. The [proposed deployment migration command](../improvement-requests/ship-one-deployment-migration-command.md) concerns the mutating path. Online verification can ship independently.

The infrastructure owner uses the in-cluster Pulumi operator to apply reviewed Git changes under `mori://tan/tan-app-infrastructure/okf/adrs/concepts/ADR-11`. A stack is one independently configured deployment. Use the companion package’s normal revision bump and reconciliation path, including for the test stack. Do not apply Pulumi directly or edit stack pins by hand. These instructions authorize no changes to shared environments.

## Plan of Work

### Driver assessment and alternatives

Cabal and Nix use `vendor/ClickHaskell` via `cabal.project` and `flake.module.nix`. On 2026-12-27 Hackage and upstream tags both identified 1.1.0 as the latest release. Upstream `mori://KovalevDima/ClickHaskell/repos/ClickHaskell` at `4360a2760ca98c76b4a09b7ec9df2244548bbb10` includes QueryKind and progress/profile packet fixes already covered locally, serialization changes and a separate proxy prototype. Its open pull request 479 covers failed-connection cleanup. The upstream branch still reconnects during exception cleanup and lacks the local public `closeConnection`. Keep the vendored repair described in `vendor/ClickHaskell/KANSOKU.md`. Driver synchronization in `vendor/ClickHaskell/ClickHaskell.hs` protects one connection. No driver upgrade addresses server error 286.

Compare these alternatives using the same event load, steady queue age, recovery delay, verification results and operational requirements. Uncoordinated consumers recovered in the small test, but `classify` in `kansoku-core/src/Kansoku/Writer/Recovery.hs` parks database exceptions and retries on a five-second probe cycle. Even a specialized retry for 286 would routinely discard physical connections under contention. Parallel quorum requires redesigning sequential verification and mixed-version rollout. Keep those settings unchanged.

A separate one-replica writer Deployment plus independently scaled API pods avoids election and keeps batching efficient. It requires a worker-only startup mode, separate monitoring, migration dependencies and rollout handling. Kubernetes would replace a failed worker while events wait in PostgreSQL. A single desired replica cannot prove exclusion during failures. Prefer that split if measurements show excessive per-pod buffering, small writes or unfair scheduling and the worker restart delay is acceptable. Reconsider election only if a single consumer's resource bound and immediate takeover by an already running peer are both required. Any solution still needs safe replay when a client disconnects mid-insert.


### M1. Qualify per-batch coordination on two servers

Build the smallest real test first in a new `scripts/multi_pod_acceptance.py` with a `multi-pod-acceptance` recipe in `justfile`. Reuse packaged binary resolution, child records and request helpers from `scripts/clickhouse_buffering_acceptance.py`. Use `scripts/isolated_postgres.py` and `scripts/native_clickhouse_fixture.py` for fresh stores. Migrate once before starting clients. For native migration entries follow the explicit predecessor-bound drain evidence in `scripts/clickhouse_replicated_runtime_acceptance.py` and `scripts/drain_evidence_fixture.py`. Issue disposable write and service credentials. Start two processes together with the same database, fresh queue and ClickHouse target, separate loopback ports and independent instances of `NativeProxy` from `scripts/replicated_clickhouse.py`. Prove concurrent provisioning, admission and delivery first. If provisioning races, serialize creation in the same PostgreSQL transaction and keep genuine failures fatal.

Reproduce the 286 case above before adding the guard. Set `KANSOKU_WRITER_ADAPTER_BATCH=1` and `KANSOKU_WRITER_MAX_BATCH=1`. While the first insert waits for replication, require the second process to claim a distinct message. Use live queue read counts, proxy counters and a contention counter as barriers. Introduce the counter with the guard in M1 so the smoke test can prove the second writer tried the lock. The HTTP port receiving an event says nothing about which writer claims it. Identify the first submitter from its proxy, then send the second event. If the first adapter buffers the second message, add distinct messages one at a time up to seven messages total (the ADR-2 bound of six plus one at these settings) and include them all in reconciliation. Restore fetches before the 20-second quorum timeout in the healthy case. A missing second claim or an expired quorum deadline makes this run inconclusive and fails the test. Always restart fetches during cleanup. After the change expect exactly one submitted insert until release, no contention-induced storage failures, and all submitted messages delivered after release.

In `kansoku-core/src/Kansoku/Maintenance.hs` add a writer-specific wrapper around `withTraffic`. Preserve the shared traffic lock (726401,1) and the persistent fence check. For replicated writes only, use the very same checked-out connection to try `pg_try_advisory_lock(726401,3)` once, with the existing 500 ms coordination bound. This is a database-local reservation, released on explicit unlock or session termination. One Kansoku PostgreSQL installation coordinates all runtime submissions to its one raw table. Key 2 stays reserved for administration. Use the same key even if two queue names feed that table. Independent PostgreSQL databases targeting the same table fall outside this protocol. Keep direct storage on its current path and validate concurrent delivery there.

Return a distinct busy outcome when the call returns false. Release the shared traffic lock and pool resource immediately. On success, run `rewriteQueuedEvents` and the synchronous `insertWriterEvents` in `kansoku-core/src/Kansoku/Writer/Run.hs`, then verify `pg_advisory_unlock(726401,3)` before returning the session. Use masked cleanup and the existing session-destruction path on exceptions, cancellation, ambiguous results or failed unlock. A successful native response followed by uncertain cleanup may be retried safely. Never use the advisory lock as proof that a disconnected native request has finished.

In `kansoku-core/src/Kansoku/Writer/Recovery.hs` distinguish busy from failure. Wait outside all traffic locks with a short randomized delay, initially 25–100 ms capped at 500 ms, then reacquire admission and reread dispositions. Keep at most one active retrying batch per processor. Renew its PGMQ visibility before expiration using the existing renewal callback. Keep the 30-second insert deadline per attempt separate from contention waiting. Propagate shutdown and preserve the storage breaker and lease-failure handling. Only completed work may reach the success path in `kansoku-core/src/Kansoku/Writer/Batch.hs`. An actual 286 after session loss still follows safe storage recovery.

Add contention and cancellation tests using `withMigratedStore` from `kansoku-core/test/Kansoku/PostgresTestSupport.hs` and extend `kansoku-core/test/Kansoku/Writer/RecoverySpec.hs`. Register new suites in `kansoku-core/kansoku-core.cabal` and `kansoku-core/test/Spec.hs`. For the sustained comparison, replay the same fixed-rate schedule with one, two and three processes at default batch settings. Start with 50 events per second for five minutes per run, spread across the available HTTP ports. On the three-process replicated run use a separate burst large enough to fill all three batches and prove actual contention. Record the schedule and per-process batch start and completion times. Require all three to submit during that burst and a nonzero busy count in the forced overlap. Require every retained batch in each run to finish by the 120-second drain deadline. Compare the backlog at one-minute boundaries and after stopping input.

Record submitted batches, rows per batch, lock waits, peak leased messages, queue age and drain time. The conservative retained bound in ADR-2 is 11,003 messages per process at defaults, or 33,009 with three concurrent processes. Prove each claimed batch progresses under sustained contention. Reject this design if a healthy contender starves, healthy contention trips storage alarms, or backlog grows in each of the last three intervals with multiple pods while the single pod keeps up. Report only the tested load and duration. Revisit the separate worker option before expanding the implementation.


### M2. Distinguish idle and blocked writers and drain either pod

In `kansoku-core/src/Kansoku/Observability.hs` extend the M1 contention counter with per-process waiting duration and use bounded labels. In `kansoku-server/app/Main.hs`, `kansoku-core/src/Kansoku/Server.hs` and `kansoku-core/src/Kansoku/Readiness.hs`, keep liveness local and serving readiness dependent on PostgreSQL/PGMQ. Apply local flush age to outstanding local work, starting at the first uncompleted batch or last progress during continuous work. A busy retry must not reset this clock. Keep shared queue depth and oldest-message monitoring so a failure to pull anywhere remains visible. Preserve existing topology and breaker diagnostics. Keep the idempotent quarantine cleanup in `kansoku-core/src/Kansoku/Ingest/Quarantine.hs` per process initially. Test concurrent expiry and row limits. If duplicate scans are costly, guard the cleanup statement separately with a nonblocking transaction lock.

Use the existing SIGTERM and SIGINT notification. Replace the race that lets writer exit cancel HTTP with coordinated shutdown. In `startServer` use Warp's shutdown callback and finite graceful timeout. Keep serving during the Kubernetes pre-stop interval while routers remove the endpoint. On signal, withdraw readiness, stop accepting connections and start the writer drain. Allow up to 30 seconds for HTTP and the existing 30-second drain within 35 seconds for the writer, running concurrently. Keep the PostgreSQL proxy and pools available until both finish. Leave time for resource cleanup. A cancelled batch releases its session and stays eligible for redelivery. Keep the post-signal budget below 60 seconds. M5 budgets the pre-stop interval separately within the total pod grace period.

Extend `kansoku-core/test/Kansoku/HealthSpec.hs` and `kansoku-core/test/Kansoku/ReadinessSpec.hs` for idle, waiting, failed and draining states. Keep `kansoku-core/test/Kansoku/HttpIntegrationSpec.hs` and the probe conformance suite passing. Hold backlog past a short flush threshold, exercise shutdown of both the lock holder and a waiter separately, and start a replacement before stopping a healthy pod. A peer must keep returning 202. The retiring process must exit within budget. In the handoff case hold an admitted request across SIGTERM and release it after the writer exits. Require its normal response and eventual delivery by a peer. Time exit from signal delivery and fail on forced termination. The child helper in `scripts/clickhouse_buffering_acceptance.py` forces cleanup after 40 seconds, so give this test its own watchdog beyond the 60-second limit. Preserve fail-fast supervision for unexpected child exits outside shutdown.


### M3. Exercise failure and maintenance across processes

Extend the same fixture to direct storage and one shard with two storage replicas. Use bounded polling of real state and explicit barriers in the proxy. Capture the process serving each request, lock waits, the submitting process, queue and archive counts, accepted IDs and independently queried results from each storage replica. Keep raw logs private. Fail on a missing prerequisite, dead child outside the intended failure, zero selected cases or a skipped assertion.

With storage unavailable, race equal requests, hold a claimed message and terminate the writer abruptly. Repeat with storage healthy and the proxy holding the reply to a marked insert already visible in ClickHouse. On replicated storage only, break just the PostgreSQL session holding the batch lock while both processes stay alive. Match the granted key (726401,3) in the disposable database to exactly one owned backend before disconnecting it. A held success reply proves lost acknowledgement. Separately stop fetches before quorum completes, confirm an outstanding insert, disconnect the lock holder and observe a peer submission before restoring fetches. Require eventual recovery with no premature acknowledgement even if ClickHouse rejects an overlap. On direct storage run the lost-reply case and assert no key 3 is held. Check cancellation while the queue is idle and during retry. Restore storage and compare canonical and aggregate results using the independent replica checks in `scripts/clickhouse_replicated_runtime_acceptance.py`. Exercise the same logic under a replacement that temporarily brings the process count to three.

Use the packaged `kansoku-ch-migrate maintenance begin` sequence from `scripts/clickhouse_buffering_acceptance.py` while traffic is running. Exercise handoff under the fence. Check protected requests on every port and watch both native proxies. Finish through the existing verified session procedure only after all clients have drained. Use `scripts/drain_evidence_fixture.py` and the retention scenario in `scripts/clickhouse_replicated_runtime_acceptance.py` for the administrative test. Only create fresh, owner-bound drain evidence after establishing exclusion and drain. Use one event older than the one-day cutoff and one current event. First keep the same writer holding a failed batch across retention and prove `rewriteQueuedEvents` in `kansoku-core/src/Kansoku/Maintenance.hs` filters it on retry. Then repeat with handoff and verify the successor delivers only surviving events from the queue. M3 passes when the full cases below succeed on both topologies and the original single-process gates stay green.

### M4. Check migration history without interrupting serving pods

First make the Job tests runnable. In `mori://tan/tan-app-infrastructure/packages/kansoku` extract the resource construction from `index.ts` into a shared function. Pass a fully resolved environment into `createKansokuBootstrap` in `bootstrap.ts`. Keep the staging and production resolver in `environment.ts` closed to overrides. Add a separate qualification entry point for the operator that calls the same function with an owned test environment. Give it a separate stack, namespace, database instances, target and ledger IDs, service identity, public hostname and certificate. Reject missing ownership, shared resource identities or a mismatch with the selected test context before registering resources. Cover those refusals in `index.test.ts`. For the first test installation build a coordination-capable baseline image A containing both online commands. With serving and recurring Jobs withheld, bootstrap fresh stores once using the PostgreSQL steps in `docs/guides/operations.md` followed by the explicit initialization procedure in `docs/guides/clickhouse-migrations.md`. Then establish A with one serving pod. Never use an online check to initialize a store.

Implement an explicit online deployment path. In the companion package `mori://tan/tan-app-infrastructure/packages/kansoku`, read `kansoku:migrationMode` in `index.ts` and pass it to `bootstrap.ts` and `migrate-clickhouse.ts`. Default to `legacy` for existing stacks. Require `online` when serving with multiple replicas. Allow `online` at one replica for adoption and scale-down. The current single-pod delivery mode remains available for initial adoption. Keep bootstrap and maintenance as distinct, deliberately selected operations. Reject an attempt to run the mutating deployment scripts as an online rollout. An image whose checks fail may never replace serving pods or change their route, credentials or Service selector.

For online releases use the candidate's `/bin/kansoku-migrate verify --json` in the PostgreSQL Job. In `kansoku-server/app/Migrate.hs` the strict verifier uses the compiled plan from `kansoku-core/src/Kansoku/Migrations.hs`. Require current, compatible history including the queue component. Check the pinned binary on a pending suffix and on missing, failed and changed history. Refuse every such case. Verification checks the ledger, the stored record of completed migrations. It cannot certify arbitrary manual schema edits.

Add `kansoku-ch-migrate deployment-check --json` in `kansoku-server/src/Kansoku/ClickHouseMigration/Command.hs` and invoke it directly from the online ClickHouse Job. Reuse the compiled topology-specific plan, retained target, server or complete replica set, and ledger UUID from `kansoku-server/src/Kansoku/ClickHouseMigration/Config.hs`. Extend `kansoku-core/src/Kansoku/Admin/Coordination.hs` with a scoped helper using its dedicated administrator connection and nonblocking lock (726401,2). Check the persisted fence is clear before and after inspection and verify the same backend still owns that lock. Never acquire the exclusive traffic lock, create a session, start a recovery set or clear an existing fence. Run the read-only equivalent of `verify --require-current --json` using `I.verify I.Observe` and `I.verifyOptions True` with initialization disabled. Require initialized, resolved, compatible and current history. Keep this check for both topologies.

For replicated storage also read the complete ordered ledger directly from each responding server. Use the configured endpoint, authenticated request pattern in `kansoku-server/src/Kansoku/ClickHouseMigration/Config.hs` and fresh connections. Return the identity in the same query as the rows. Stream the full response with throwing overflow settings and reject truncated or empty results. Keep raw events private.

```sql
SELECT toString(serverUUID()) AS replica_id, sequence, event_id, ledger_id, event
FROM kansoku_migration_ledger.events
ORDER BY sequence, event_id
FORMAT JSONEachRow
```

Require one expected UUID throughout each response. Compare the four ordered ledger fields exactly across replicas and match sequence, event and ledger IDs to the successful verifier’s ordered history. Count each replica once and reject changing results, unknown IDs or incomplete coverage. Start with 64 observations and 35 seconds overall for coverage, following ADR-22. Never redirect to an observed host. In the fixture switch connections after the probe so both probe identities appear but only one replica serves rows. Require failure until both histories are observed. Also simulate a divergent row with unchanged IDs.

Only exact success exits zero. Emit one redacted, versioned JSON report with target, topology, observed IDs, ledger identity, compiled plan digest and verdict. Distinguish pending migrations from incompatible or unavailable inspection. Treat lost connectivity, timeout, cancellation, invalid output, unresolved receipts, an unfinished job or administrator contention as blocked. Never infer success from an empty report. Keep the existing guarded verification and finish checks in the fenced path. A read-only success neither authorizes a future mutation nor releases a previous failure.

Serialize deployments and maintenance per installation through the rollout controller or operator procedure until rollout or rollback finishes. Recheck before switching images if that serialization is interrupted. The short administrator lock protects inspection only. Keep runtime traffic checks in force throughout.

Before the operator sees a change, have the release workflow write a reviewed attempt record with a unique `kansoku:rolloutAttempt`, source and candidate digests, stack, target, topology, migration mode and compatibility evidence. Validate the transition against the last accepted deployment and the installation’s attempt history. Reject missing, reused or mismatched attempts on a new release, including A → B → A. Permit identical reconciliation and scale-only changes without issuing an attempt. Pass the same attempt ID as `operationRevision` to both online Jobs. Set `backoffLimit: 0` and `replaceUnready: false` on both. Test that a retry after failure requires a fresh attempt and produces two fresh Job names. Demonstrate that ordinary operator reconciliation cannot retry a failed attempt or reuse the last successful Job for a different attempt. Reject unrelated route, tenant, credential or selector changes in the same release before applying it. The current dependency edges gate only the Deployment child. Retain the old Job templates and evidence for the legacy mode. Never repurpose or automatically retry a failed native operation.

Extend `scripts/clickhouse_migrations_acceptance.py` and the M1 harness. Exercise packaged commands locally first. Add the `--case checks` mode of `scripts/rolling_deployment_acceptance.py` and its `rolling-deployment-acceptance` recipe now. Start the traffic recorder described in Validation and Acceptance before either Job. On each test stack run the real online Jobs against the current A digest with a fresh attempt and an unchanged serving template. This isolates Job behavior while one pod still uses `Recreate`. Verify failed candidates are blocked before replacement. M6 covers successful image changes with two pods.

Keep destructive fault injection on disposable stores isolated from the healthy traffic baseline. Compare fence transitions, session and audit rows, both ledgers and recorded queries across the check. Use an observer of changes in the disposable database so even a short-lived fence fails the test. Require no migration writes, no traffic errors and unchanged history. Repeat with a pending suffix in each store, missing or incompatible history, wrong target, unreachable replica, held administrator lock and an already active fence. Require blocked rollout, unchanged serving digest and no new mutation. Also test a stale attempt, failure of the first Job with no second Job started, and failure of the second with no Deployment change. In the pre-fenced case require the original fence and its normal 503 behavior to survive. Run explicitly selected maintenance on a pending fixture and recheck after verified completion. Add companion tests in `index.test.ts` and `migrate-clickhouse-v2.test.ts` for both paths.


### M5. Deploy two compatible versions and roll back safely

In `docs/guides/configuration.md`, `docs/guides/operations.md` and `docs/guides/administration.md`, explain shared configuration, writer replacement, shutdown, timeouts, storage outages, maintenance and rollback. Include a connection budget for the peak pod count including the extra replacement pod and any still-terminating pods. Each pod has a 20-connection application pool in `kansoku-core/src/Kansoku/Postgres.hs`, a separate 20-session maintenance pool and dedicated diagnostic sessions, plus its ClickHouse query pool and observers. Include headroom for Jobs and the writer. Two pods can admit up to twice the configured per-process credential rate and burst. Document outer limits. Sum request counters, take the maximum of repeated shared queue gauges, and alert on sustained contention, missing scrapes, stalled local work or growing shared backlog.

During implementation update ADR-2, ADR-22, the historical [Plan 16](16-pipeline-observability-queue-depth-writer-lag-and-exported-telemetry.md) handoff required by that decision and the applicable maintenance guidance. Follow `agents/skills/exec-plan/ADR.md` for strict profile and log updates. Record any edit to an older plan with the provenance script. Refresh the guide log as well.

In the same infrastructure package, add optional positive integer `kansoku:servingReplicas` in `index.ts` and `serving.ts`, defaulting to 1. Keep zero in bootstrap and maintenance. One replica retains `Recreate` and is ineligible for the zero-downtime claim. For two or more require `RollingUpdate`, `maxUnavailable: 0`, `maxSurge: 1` and an initial `minReadySeconds` of 15. This allows a replacement to become stably ready before an old pod leaves. Keep the PodDisruptionBudget at `minAvailable: 1` so voluntary eviction must leave a healthy pod. Prefer separate hosts and prove the tested pods actually occupy separate nodes. Verify spare capacity for replacement and a drain. Preserve startup and liveness on `/health/live`, readiness and public backend health on `/health/ready`, all Service selectors and the exact public route allowlist. Require the new backend to be routable before removing the last healthy old endpoint.

In M6 check that the cluster’s load balancer readiness gate actually holds replacement pods out of the Deployment’s available count until the public backend is healthy. Delay backend registration beyond 15 seconds in qualification and verify the old endpoint survives. If the cluster lacks that gate, block promotion until an equivalent controller check is implemented and tested. A fixed delay and a PostgreSQL readiness probe alone cannot establish external routing.

Use the existing `TanPublicBackend.drainingTimeoutSec` and `TanDeployment.preStopSleepSeconds` options in `serving.ts`. Start with 30 seconds to finish public requests, 90 seconds before sending SIGTERM to allow for routing propagation plus that drain, and 150 seconds total termination grace including the hook and M2 shutdown. Verify support on the target cluster, measure actual removal latency and increase budgets if necessary. Test connection reuse and requests already in flight. Avoid withdrawing readiness early in a way that strands traffic. Check exact rendered values, Job dependencies, scale-only stability and invalid configuration in the companion `index.test.ts` for both stacks. Refresh its `README.md`, monitoring guidance and the infrastructure decision describing automatic migration on each image.

Qualify a pair of distinct, coordination-capable image digests A and B. For first qualification build two real revisions with the same migration plans. Use the M4 baseline as A once it supports coordination and both online checks. Record their source revisions, queue versions, lock key, admission settings, schema expectations and both migration plan digests. In the M1 fixture use each image's matching server build together.

For A → B start only A. Set `NativeProxy.client_marker` to the native insert statement marker and set `client_hold` before enqueueing the event. Wait for `client_seen` and record the queue message ID, read count and visibility deadline. Terminate the owned producer abruptly. Extend the proxy in `scripts/replicated_clickhouse.py` to return without forwarding the held chunk when closed. Its current hold loop falls through to `sendall`. Close that proxy and verify the event is absent from raw storage. Set B’s `reply_marker` to the unique event ID before starting B against the same stores and let the lease expire naturally. Observe a higher read count for the same message while B’s proxy holds the reply. Drop that reply with `drop.set()` as in `scripts/clickhouse_replicated_runtime_acceptance.py` and allow B to retry. Require delivery and acknowledgement by B. The proxy counts incoming statements even when it blocks forwarding, so check storage independently. Repeat with B producing and A consuming. Separately run both processes together for the overlap tests. Prove each can decode the other's envelopes, authenticate the same keys, return consistent queries and recognize cross-version retries and conflicts. Roll A → B → A with outstanding work. Reject unsupported pairings before touching serving pods. Include a negative case with an unsupported envelope or missing lock protocol. If a schema or envelope evolution is needed, first deploy readers compatible with both representations. Enable new writes only when every live and rollback reader accepts them. Defer removal of old formats until retained messages and the rollback window are covered.

Record the tested pair and settings in the release evidence. Before promoting a compatible image change outside qualification, require the M4 workflow to match both digests, topology and settings to the successful M5 and M6 evidence. Compare against the live image set during partial rollback. Refuse a third, unqualified image. The isolated qualification target can exercise an unqualified candidate. M5 passes with both directions of the mixed-version tests, deployment render tests and documentation checks.


### M6. Prove uninterrupted traffic through Kubernetes

Extend the M4 harness and recipe with the full rollout suite as the default case. Use the M4 disposable operator stack with the companion deployment, its actual Job ordering and at least three schedulable nodes. Run the internal Service client inside the cluster and the public client through the managed hostname. Neither client may run on the node under test. Require an explicitly selected test context, namespace and ownership marker on every selected node, target and workload. Verify no unrelated workloads would be evicted. Refuse ambient, shared or production targets. A local process simulation remains useful for development. Only a real Kubernetes run can close this milestone.

Start steady traffic on A before any Job runs. Exercise a rejected migration check, a candidate held unready, a successful A → B rollout, B → A rollback and a voluntary node drain with a serving pod on that node. In the failed cases verify that healthy A pods remain routable and restore the tested configuration. Also roll back after one B pod has become ready while A still serves. Use a test-only rollout pause or readiness barrier to make coexistence observable. Require each version to receive requests in the overlap. Run the real deployment workflow for upgrades and rollback so the checks cannot be bypassed. Drain one owned node through the eviction API respecting the disruption budget, wait for the replacement on another node and restore scheduling in cleanup. Never force deletion or bypass a blocked eviction. Keep sending requests until all retiring pods exit, routing converges and the post-scenario measurement interval ends. Stop sending, collect outstanding responses, then measure queue drain. Repeat for both supported storage configurations. Record managed load-balancer evidence separately from internal Service evidence.


## Concrete Steps

Run from the Kansoku checkout root on Apple Silicon macOS with Nix and Bun. Inspect the current dependency sources through Mori before editing. Use the existing dependency versions.

```bash
mori registry list
mori registry search shibuya-pgmq-adapter
mori registry show shinzui/pg-migrate --full
mori registry show shinzui/clickhouse-migrate --full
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
nix develop --no-write-lock-file -c just multi-pod-acceptance --case load
nix develop --no-write-lock-file -c just multi-pod-acceptance --case checks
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
nix develop --no-write-lock-file -c just ch-migrations-acceptance
nix develop --no-write-lock-file -c just check
nix develop --no-write-lock-file -c just adr-check
nix develop --no-write-lock-file -c just guides-check
git diff --check
```

For the companion change, resolve the package from the Kansoku root. Use the infrastructure repository’s Pulumi development shell for Node 24 and pnpm with the installed workspace dependencies. Run the mock deployment tests and type check there.

```bash
app_dir="$(mori path mori://tan/tan-app-infrastructure/packages/kansoku)" && (
  cd "$app_dir/../../.." || exit 1
  nix develop .#pulumi --no-write-lock-file -c bash -ec '
    cd pulumi
    node --version
    pnpm exec vitest run apps/kansoku/index.test.ts apps/kansoku/migrate-clickhouse-v2.test.ts
    pnpm run typecheck
  '
)
```

Expect both staging and production render tests to pass with zero failures and no TypeScript diagnostics. No cluster credentials are needed for the mock tests.

For M4 run the following inside the candidate's two verification Jobs against the owned installation, using each Job's existing database environment. These commands also define the interface to exercise in the new tests. The ClickHouse subcommand is new. Both exit zero only for current compatible history and print JSON. Retain the structured reports and exit codes with the rollout attempt.

```bash
/bin/kansoku-migrate verify --json
/bin/kansoku-ch-migrate deployment-check --json
```

Run the new recipes below from the Kansoku root in milestone order. The first two runs exercise M4, the middle pair M5 and the last pair M6. Follow `docs/guides/container-image.md` for digest and source evidence. Have the test provisioning workflow write a private descriptor for each topology under `.dev/acceptance/rollout/`. Include the explicit Kubernetes context, namespace, ownership token, dedicated node names, installation and storage identities, route addresses, trusted image digest and matching build path for A (also B from M5 onward), deployment stack, run ID, and references to temporary credentials. Associate each deployment action with its own attempt ID under that run. Keep secrets out of arguments and reports. The harness must verify ownership before any changes and fail on missing inputs. Use the same companion configuration and stack update path as a deployment. Do not send production credentials or run a production deployment.

```bash
nix develop --no-write-lock-file -c just rolling-deployment-acceptance --case checks --fixture .dev/acceptance/rollout/direct.json
nix develop --no-write-lock-file -c just rolling-deployment-acceptance --case checks --fixture .dev/acceptance/rollout/replicated.json
nix develop --no-write-lock-file -c just multi-pod-acceptance --case mixed-version --fixture .dev/acceptance/rollout/direct.json
nix develop --no-write-lock-file -c just multi-pod-acceptance --case mixed-version --fixture .dev/acceptance/rollout/replicated.json
nix develop --no-write-lock-file -c just rolling-deployment-acceptance --fixture .dev/acceptance/rollout/direct.json
nix develop --no-write-lock-file -c just rolling-deployment-acceptance --fixture .dev/acceptance/rollout/replicated.json
```

The current observer interface is in `scripts/rollout_fixture.py` and
`scripts/rolling_deployment_acceptance.py`. Supply a mode-0600 file from
the trusted provisioning workflow. In addition to `topology`, `lock` and
`queueVersion`, each release object (`A`, later `B`) declares `revision`,
`digest`, absolute `server` path, `lock`, `readVersions`, `writeVersion`,
`admissionSha256`, `postgresPlanSha256` and `clickhousePlanSha256`. The
descriptor is a trusted build input. Its format checks cannot attest an executable.

For cluster measurements set `owner` to the 10–16 character lower-case
alphanumeric suffix of the dedicated `qualification-<owner>` stack,
namespace, project and cluster. Set `context` to the full GKE context name.
Provide `nodes`, `drainNode`, `run`, `account`, `seconds`, `writeKeyFile`,
`readPath` with UTC from/to dates and `expected` containing the exact seeded
response. Reserve the test account for this run. Use a different historical
interval for the seed and exclude it from the reconciliation queries.
Label the cluster resources with `kansoku.io/qualification` equal to `owner`.
Mirror `target`, `run`, `stack`, `public` (HTTPS origin), `topology`, `ledgerId`
and `storage` (JSON array of server UUIDs) in the owned `qualification-target`
ConfigMap. Mount temporary `KANSOKU_TEST_SERVICE_TOKEN` and
`KANSOKU_TEST_WRITE_KEY` credentials only in the owned `qualification-client`
pod with Python 3.11 or newer. The external client needs only the write key.

The observer writes private client traces and EndpointSlice, pod and Job
samples under `<run>-<case>` beside the descriptor. The operator must start
the first attempt after both clients have produced 60 seconds of steady
traffic. Leave at least 60 seconds after the last termination. Provide the
independently collected `operator.json` atomically there by the drain deadline.
Its `run`, `target`, ordered `scenarios`, epoch-second intervals, attempt
IDs, Job outcomes, backend and drain measurements must satisfy `audit`.
For each UUID report the account's canonical IDs and daily distinct page
views, plus physical count, as checked by `reconcile`. Preserve the underlying
evidence for review. The recorder can reject missing observations, but cannot
itself prove the integrity of an external collector.

Use only the trusted build paths and topology from the descriptor for the M5 local tests. Create fresh local stores and never redirect fault injection to the stack. Keep mixed-version selection explicit so the default local cases need no cluster descriptor. Expect a successful summary per topology with nonzero counts per scenario and zero failures. A missing cluster or absent previous release is an outstanding check. Example Kubernetes summary follows.

```text
upgrade, rollback, partial rollback, refused rollout, unready candidate, node drain
failed requests 0 | sampling gaps 0 | missing IDs 0 | duplicate logical contributions 0 | skipped 0
```


## Validation and Acceptance

**Admission.** Require live and ready HTTP 200 on both ports. With the writer blocked on storage, submit one valid page view with the same account and event ID to both `POST /v1/events` endpoints concurrently. Expect two 202 responses, one row in `kansoku.accepted_events` and exactly one matching queue message, including invisible messages. Change a property under the same ID and expect 400 `event_id_conflict`. Verify indexed batch conflicts, a browser beacon retry using the body credential format in `docs/guides/send-events.md`, and a second account reusing the ID without cross-account reads. Send distinct events through both ports. After recovery query through both using service credentials and compare the account-scoped totals.

**Availability and delivery.** Start at one, scale to two, replace one with temporary overlap and return to one. Sample both metrics endpoints directly. Both processes must be able to deliver, with one replicated insert at a time while the coordination sessions are healthy. An idle consumer must stay ready and pass pipeline checks while its peer alone flushes for longer than the threshold. During a ClickHouse outage both accept, the pipeline degrades, and valid messages remain queued. PostgreSQL unavailability fails readiness. Check that a healthy peer keeps accepting during graceful and abrupt removal of the submitting pod. On a healthy test network require the peer to deliver a new visible event within ten seconds after lock release and resolution of any prior native insert. Measure lock release separately from process death. With the default 60-second visibility timeout and healthy stores allow 120 seconds for small test queues to drain after lock release or storage repair, whichever comes later.

**Replay and maintenance.** Compare the exact accepted account and event ID pairs, excluding intentionally expired rows, with `analytics.events_canonical` on every storage replica. Derive expected totals independently from the submitted events that were accepted and retained. Compare those totals by account, UTC day and event name with `uniqExactMerge(events)` grouped by those columns in `analytics.daily_event_counts`. The aggregate stores distinct counts and cannot show which IDs contributed. Require one logical contribution each, an empty live queue and no valid events in the archive. Record physical raw counts separately. While fenced, both servers must return retryable 503 `maintenance_unavailable` for ingest and protected reads. After admitted work drains, no fresh native insert may start, including after takeover. Prove delivery resumes after verified release. Confirm liveness and readiness using the existing probe tests and packaged evidence.

**Zero downtime.** Use a fixed, below-limit workload for at least 60 seconds before and after each scenario and continuously through verification, rollout and termination. Schedule ten requests per second on each of the three internal routes (`POST /v1/events`, `POST /v1/batch` and `POST /v1/beacon`) and each public route (`POST /v1/batch` and `POST /v1/beacon`). Add one authenticated internal `GET /metrics/events` per second as shown in `docs/guides/send-events.md`. Use a seeded, closed historical interval with a stable expected result. Exercise both fresh and reused connections. Send one valid uniquely identified event per ingest request, check the 202 response and zero per-event rejections, and require HTTP 200 and the expected answer on reads. Include in-flight requests spanning endpoint removal. Disable client and harness retries, record timeouts and transport failures as failures, and preserve the first result of every scheduled attempt. Generate traffic independently of response completion.

Use a monotonic clock and number each scheduled slot per stream. Allow exactly one launch within each 100 ms ingest slot and each one-second read slot. A complete second has 50 writes and one read. Fail on a missing, duplicate or late launch, a missing result, any non-success including 429, 502 or 503, or a response exceeding the five-second client deadline. A read exactly one second after its predecessor is on schedule. Never fill a missed slot with a later burst. Test the recorder with an on-time trace, a skipped slot, a late burst, a partial 202 rejection and a timeout followed by success.

Correlate a timestamped request log with both image digests, ready endpoints, backend health, migrations, pod lifetimes, node events, queue depth and per-version counters. Require continuous ready endpoints and proof that the scenarios really ran. After drain reconcile identities and grouped totals separately on every replica using the replay checks above. Use the M3 small-queue deadline after the load stops and fail on missing events, unintended archive entries or duplicate logical contributions. A retry that eventually succeeds cannot repair a failed availability run. Report the workload and worst latency as measured evidence. A passing run supports the tested upgrade path only. Deliberate maintenance and independent database outages have the separate expectations above.


## Idempotence and Recovery

Create a fresh private directory under `.dev/acceptance/`, new stores, unique identifiers, loopback ports and credentials for every run. Retain child handles and PIDs. Stop only owned processes and containers, including on timeouts and exceptions. Preserve redacted failure evidence. Rerun against fresh resources without clearing shared queues, changing visibility manually or forcing a fence open.

For first adoption, keep one pod and `Recreate` while installing the coordinated release and check-capable Jobs during a declared transition window. Leave existing legacy Job templates untouched until the explicit mode switch. Switch to the new verification templates with a distinct operation revision. Verify the legacy process is gone, both histories are current and an event reaches analytics. Confirm online mode at one replica. Then enable two replicas in a separate change with the same completed check Jobs, staging first. This first change also enables the rolling strategy and drain settings. Test subsequent scale-only changes between two and three without replacing Jobs or changing the pod template. Establish this baseline before claiming zero downtime. Keep enough capacity for the surge and terminating pods. Include every old, new and terminating client in maintenance drain evidence.

If an online check fails, preserve the old deployment and investigate the precise result. Resolve a storage or identity problem before retrying with fresh verification. For pending changes, use the separately scheduled PostgreSQL-first and fenced ClickHouse procedures in `docs/guides/operations.md` and `docs/guides/clickhouse-migrations.md`. Check that running and rollback binaries accept the resulting schema. If they cannot coexist, use a planned maintenance window. Never bypass a fence to preserve availability. After verified completion rerun both checks before serving the candidate. Recover a retained owner through `docs/guides/administration.md` or the migration guide.

For a failed or partial compatible rollout, stop advancement, keep serving replicas, and select the previously tested digest through the same verified online workflow with a fresh attempt ID. Confirm new-version messages drain through the previous reader before declaring recovery. Avoid a direct Kubernetes undo that skips verification. If reverting to an incompatible legacy image is unavoidable, use a separate maintenance window and establish that all upgraded writers have stopped before starting legacy code. Preserve queue state and accepted identities. After tests restore scheduling only for nodes cordoned by this run, release test traffic clients and remove only owned resources. Keep failure evidence and rerun the entire affected scenario after fixing it.


## Interfaces and Dependencies

The deployment unit remains one server executable. All pods share one writable PostgreSQL database, `KANSOKU_QUEUE_NAME`, ClickHouse target and replica inventory, and identical account quotas and ingestion settings. Require session-preserving PostgreSQL connections for advisory locks. No new schema, external coordination service, public route or client header is planned.

The deployment checks use the versions of `mori://shinzui/pg-migrate/packages/pg-migrate-cli` and `mori://shinzui/clickhouse-migrate/packages/clickhouse-migrate-cli` pinned by `cabal.project`. Bind a release attempt to the same image digest for the two Jobs and serving Deployment. Record the source and candidate digests, compatibility evidence and target identity together. The read-only online check has no first-use, repair, initialization or automatic migration mode.

The writer-specific traffic wrapper should return an explicit busy or completed result. Infrastructure failures continue through existing exception handling. Keep PostgreSQL connection ownership inside the wrapper. All processes run the existing HTTP and writer supervision. Use the existing queue adapter (`mori://shinzui/shibuya-pgmq-adapter/packages/shibuya-pgmq-adapter`), batch processor (`mori://shinzui/shibuya/packages/shibuya-core`) and queue client (`mori://shinzui/pgmq-hs/packages/pgmq-hasql`). Use `runSettings`, `setInstallShutdownHandler` and `setGracefulShutdownTimeout` from `mori://yesodweb/wai/packages/warp` for bounded HTTP shutdown.

Revision note, 2026-12-27. Two-server and replicated storage experiments isolated quorum contention and a mixed-mode read hazard. Qualify batch-level exclusion first, keeping election and a separate worker as alternatives. No runtime change has been accepted yet.

Revision note, 2026-12-27. Added zero-downtime acceptance for compatible releases. Online Jobs verify both migration histories without fencing traffic. Mixed-version rollback and real Kubernetes routing and node-drain tests are required before deployment qualification. The initial legacy transition and exclusive migrations remain separate maintenance operations.

Revision note, 2026-12-27. Review found that a probe could misattribute ledger rows, a paused writer could retain its lease and the companion lacked an isolated target. Added per-replica checks, explicit release attempts, an operator-run test stack and reproducible handoff and traffic measurements.
