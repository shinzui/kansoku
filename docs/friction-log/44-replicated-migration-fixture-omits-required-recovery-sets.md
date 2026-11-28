---
type: Friction Entry
title: "Replicated migration fixture omits required recovery sets"
description: "The owned two-replica migration gate rehearses a populated upgrade without producing the fenced backup manifest now required by the CLI."
generated:
  by: "codex-cli/gpt-6.2-sol"
  at: "2026-11-28T19:21:14Z"
frictionId: FRIC-44
status: "resolved"
impact: detour
kind: tooling
origin: "mori://shinzui/kansoku"
affects: "mori://shinzui/kansoku"
plan: "docs/plans/77-accept-and-publish-the-mcp-analytics-event-contract.md"
workaround: "Connect the fixture bridge to the same recovery-set producer as packaged direct acceptance and produce real owned backups"
resolution: "The bridge now proves drained owned state and produces the required PostgreSQL and ClickHouse backups before the populated upgrade."
amended:
  - by: "codex-cli/gpt-6.2-sol"
    at: "2026-11-28T19:30:20Z"
    change: "Reuse the owned recovery-set producer and verify the direct and two-replica upgrade cases."
---
# Replicated migration fixture omits required recovery sets

## Attempted

Run the owned direct and replicated upgrade cases from just ch-migrations-replicated

## Encountered

The direct control refused the populated upgrade before application SQL

```text
Complete --recovery-set FILE required before pending migration SQL; back up PostgreSQL, analytics and kansoku_migration_ledger in one fenced drained interval; fence retained
```

## Workaround

Connect the fixture bridge to the same recovery-set producer as packaged direct acceptance and produce real owned backups
