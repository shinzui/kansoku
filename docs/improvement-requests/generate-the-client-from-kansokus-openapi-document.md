---
type: Improvement Request
title: Generate kansoku-ts-client from Kansoku's own OpenAPI document
description: kansoku-ts-client 0.1.0 was generated from the scaffold's example widget document; regenerate it from Kansoku's docs/api/openapi.json so consumers get the metrics operations.
timestamp: "2026-11-29T05:30:00Z"
generated:
  by: process:claude-code
  at: "2026-11-29T05:30:00Z"
requestId: IR-23
status: proposed
origin: mori://shinzui/madoguchi/plans/8-consume-the-owners-published-typescript-clients-through-a-runtime-bridge
acceptanceCriteria:
  - id: AC-1
    statement: kansoku-ts-client is generated from Kansoku's docs/api/openapi.json, not the scaffold's example openapi.yaml, and records the Kansoku revision it was generated from.
    verification: The client's generated API lists the /metrics/* operations and no widget operations; its source record names a Kansoku revision.
  - id: AC-2
    statement: The client exposes GET /metrics/events and the other /metrics/<family> routes with their from, to, timeGrain, groupBy and filter parameters, returning MetricResult, through make({ baseUrl, fetch, headers }) with an injectable fetch and results that expose the HTTP status.
    verification: Call getMetricsEvents with a stub fetch and narrow on status 200.
  - id: AC-3
    statement: A clean checkout builds an archive with bun install --frozen-lockfile, bun run generate, bun run build and npm pack, and generate leaves the tree clean.
    verification: Run the commands in a fresh clone and check git status.
links:
  - mori://shinzui/madoguchi/adr/0002-consume-owner-published-typescript-clients
---

# Generate kansoku-ts-client from Kansoku's own OpenAPI document

## Context

Madoguchi, Kikan's GraphQL gateway, consumes the clients owners publish (Madoguchi ADR 0002).
`mori://shinzui/kansoku-ts-client` at `77a2af0` (version 0.1.0) builds and passes its tests, but its
generated API has only `getWidget` and `createWidget`: it was generated from the scaffold's
example `openapi.yaml`, not from Kansoku's `docs/api/openapi.json`. Madoguchi's `metrics` field
needs the metrics routes, called with Kansoku's service token.

## Requested change

Regenerate the client from Kansoku's published OpenAPI document (the `kansoku-api` declaration the
client's README already references), record the producer revision, and publish the new version.
Madoguchi's bridge requires an injectable `fetch`, a result that exposes the HTTP status, and a
recorded producer revision.

## Acceptance

See the criteria above. Madoguchi moves its pin and replaces its widget-based bridge test with a
metrics call.
