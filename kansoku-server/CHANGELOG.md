# Changelog

## 0.3.0.0 — 2026-12-28

### Breaking Changes

- Require PostgreSQL migration `0018-queue-v3-disposition` and ClickHouse migration `0027_mcp_analytics`. Apply both in a maintenance window before starting this version.
- Write queue envelope version 3, which kansoku-server 0.2.1.0 cannot read. Do not run the two versions together, and drain the queue before going back.
- Reserve five `mcp_*` event names. Events with these names that do not follow the MCP analytics contract are now rejected.
- Run on kansoku-core 0.4.0.0 and kansoku-api 0.4.0.0, which have breaking library changes.

### New Features

- Support several server processes on one queue, with coordinated replicated writes.
- Drain HTTP requests alongside event delivery on SIGTERM or SIGINT, and withdraw readiness first.
- Add `kansoku-ch-migrate deployment-check --json`, a read-only check of the migration history on the target and every replica.
- Serve MCP tool quality and session analytics under `/mcp`.

### Bug Fixes

- Judge `/health/pipeline` by the age of the outstanding local batch, so an idle writer stays healthy while a peer drains the queue.

### Other Changes

- Use the Hackage release of clickhouse-migrate 0.2.1.0.
- Publish this package through GitHub tags and releases only. The runnable distribution is the TAN container image.

## 0.2.1.0 — 2026-11-14

### New Features

- Require complete recovery sets before native ClickHouse migration and support audited adoption of a verified rebuilt direct server.
- Verify renamed ClickHouse restores read-only against the embedded schema expectation and trusted retention policy.
- Require per-entry diagnostic persistence before owner-bound repair authorization.
- Run on kansoku-core 0.3.0.0, including ClickHouse outage buffering, analyses, calendar retention, and user host counts.

### Bug Fixes

- Require fresh owner-bound drain authority before native maintenance.

### Other Changes

- Pin the clickhouse-migrate toolkit to a qualified source revision that provides the external-drain API.
- Add ClickHouse recovery and schema contract test suites and Nix-native outage buffering qualification.
- Publish this package through GitHub tags and releases only. The runnable distribution is the TAN container image.

## 0.2.0.0 — 2026-11-12

### Breaking Changes

- Adopt the revised core runtime and explicit PostgreSQL and ClickHouse migration requirements.

### New Features

- Ship server, administration, PostgreSQL migration, and ClickHouse migration executables.
- Select and fence direct or replicated migration targets with embedded migration histories.
- Add API key issuance, ingestion CORS, telemetry, readiness, and graceful shutdown.
- Support configured replica consistency and qualified replicated runtime operation.

### Bug Fixes

- Coordinate server and writer lifetimes and preserve graceful draining.
- Rebuild retained sessions without counting diagnostic events as engagement.

### Other Changes

- Use the released clickhouse-migrate 0.2.0.0 cohort.
- Publish this package through GitHub tags and releases only. The runnable distribution is the TAN container image.
