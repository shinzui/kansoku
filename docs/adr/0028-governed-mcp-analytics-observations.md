---
type: Architecture Decision Record
title: Governed MCP analytics observations
description: Use closed MCP event schemas and first-acceptance eligibility to protect canonical analytics from historical and ungoverned payloads.
docId: ADR-28
status: Accepted
date: 2026-11-28
timestamp: 2026-11-28T20:01:33Z
generated:
  by: codex-cli/gpt-6.2-sol
  at: 2026-11-28T18:59:55Z
originatingPlan: docs/plans/77-accept-and-publish-the-mcp-analytics-event-contract.md
---

# Governed MCP analytics observations

## Context

Kansoku historically accepted arbitrary event names. Registering a property
schema can make matching fields on old events visible in generic reports and
individual event history. MCP producers also need analytics across queue
redelivery and retention with the same account and erasure guarantees as
other events.

## Decision

Reserve `mcp_tool_call`, `mcp_initialize`, `mcp_tools_list`, `mcp_unknown_tool`
and `mcp_missing_capability` at version 1. Publish their closed property sets
in the existing schema catalog. Require the agent source, bounded operational
labels, optional explicit analytics session and governed user IDs, and an
empty context. Validate original envelope keys before the first queue
publication. MCP submissions skip browser enrichment and payload quarantine.

Set a private eligibility marker only when a validated fact wins immutable
acceptance. Queue envelope v3 carries the marker separately from producer
content. Naked, v1, and v2 messages decode with MCP eligibility disabled.
The writer rechecks the typed fact and persists the marker on the raw row.
Existing first-acceptance and erasure dispositions continue to apply.

The canonical reader retains historical MCP events and their ordinary counts.
It projects an empty object in both the string and typed JSON property columns
for rows without the first-acceptance marker. This protects user history and generic
property dimensions as well as the dedicated MCP reads. Historical raw rows
keep their original payload and a default-false marker. Existing web sessions
continue to use web-source events.

## Read populations

Compute MCP reads from eligible, retained v1 agent facts in the authenticated account.
Reports include unlinked completed calls in the call denominator and exact latency
population. Session and user counts use explicitly supplied nonempty IDs from completed
calls. Count sessions by server and analytics session ID. A directory entry requires a
completed call in the selected window and can include discovery among its observed times
and timeline entries. Discovery-only sessions return the same missing response as any
session outside the selection. The timeline projects approved metadata fields and pages
within one fixed account, server, session, and date selection.

Read windows use inclusive lower and exclusive upper UTC days. The current unfinished
UTC day is available as a partial day. Whole-range and daily percentiles use their own
underlying facts. Retention and erasure apply through the canonical source.

## Rollout

Follow the existing explicit PostgreSQL and ClickHouse migration procedures
before starting the updated service. Coordinate old writers and ingress as one
upgrade. Pause ingress, drain or stop old writers, complete the migrations, and
start v3-capable consumers before allowing ingress to publish v3 messages.
Enable MCP producers after the new ingest and writer are live. A rollback to
v2-only writers requires draining v3 messages with a v3-capable writer first.
Older messages can be consumed by v3-capable writers.
