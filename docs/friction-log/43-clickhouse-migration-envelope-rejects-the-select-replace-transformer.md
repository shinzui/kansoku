---
type: Friction Entry
title: "ClickHouse migration envelope rejects the SELECT REPLACE transformer"
description: "The SQL embedding validator treats the SELECT REPLACE transformer as replacement DDL, so masking two columns required restating the entire canonical projection."
generated:
  by: "codex-cli/gpt-6.2-sol"
  at: "2026-11-28T18:57:45Z"
frictionId: FRIC-43
status: "accepted"
impact: detour
kind: tooling
origin: "mori://shinzui/kansoku"
affects: "mori://shinzui/clickhouse-migrate"
plan: "docs/plans/77-accept-and-publish-the-mcp-analytics-event-contract.md"
workaround: "List the existing projection explicitly in its stable order and replace the two expressions in place"
resolution: "The explicit canonical projection preserves column positions and fits the supported migration SQL envelope."
amended:
  - by: "codex-cli/gpt-6.2-sol"
    at: "2026-11-28T19:11:22Z"
    change: "Keep the explicit projection under the existing migration safety policy."
---
# ClickHouse migration envelope rejects the SELECT REPLACE transformer

## Attempted

Run just build-with-tests with CREATE OR REPLACE VIEW and a SELECT REPLACE transformer

## Encountered

The embed build rejected the update-canonical step before execution

```text
ManifestError InvalidDefinition / UnsupportedSql at the SELECT REPLACE token
```

## Workaround

List the existing projection explicitly in its stable order and replace the two expressions in place
