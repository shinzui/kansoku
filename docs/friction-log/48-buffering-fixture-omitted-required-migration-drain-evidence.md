---
type: Friction Entry
title: "Buffering fixture omitted required migration drain evidence"
description: "The packaged buffering fixture required an update before it could initialize disposable databases for shared queue tests."
generated:
  by: "codex-cli/gpt-6.3-astra"
  at: "2026-12-27T20:07:08Z"
frictionId: FRIC-48
status: "resolved"
impact: detour
kind: tooling
origin: "mori://shinzui/kansoku"
affects: "mori://shinzui/kansoku"
plan: "docs/plans/81-support-multiple-kansoku-server-pods.md"
workaround: "Call the existing drain evidence producer after joining the fresh store setup commands."
resolution: "The shared fixture now writes owner-bound drain evidence before each guarded setup entry."
amended:
  - by: "codex-cli/gpt-6.3-astra"
    at: "2026-12-27T20:09:16Z"
    change: "Both multi-process and buffering tests use the joined setup producer."
---
# Buffering fixture omitted required migration drain evidence

## Attempted

Reuse Case.migrate in scripts/clickhouse_buffering_acceptance.py.

## Encountered

Both up and finish supplied the predecessor without the owner-bound drain file required by bindDrain.

## Workaround

Call the existing drain evidence producer after joining the fresh store setup commands.
