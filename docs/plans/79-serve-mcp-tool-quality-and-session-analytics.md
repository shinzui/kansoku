---
id: 79
slug: serve-mcp-tool-quality-and-session-analytics
title: "Serve MCP tool quality and session analytics"
kind: exec-plan
created_at: 2026-11-27T04:20:28Z
intention: "intention_01m8dkm5z9eahta89wqgzv6b9n"
master_plan: "docs/masterplans/9-add-first-class-mcp-analytics-to-kansoku.md"
provenance:
  created_by:
    model: "gpt-6.2-astra"
    harness: "codex-cli"
    at: 2026-11-27T04:20:28Z
  reviews:
    - model: "claude-opus-5-5"
      harness: "claude-code"
      at: 2026-11-27T20:11:39Z
      verdict: "changes-requested"
      note: "Partial current-day range unstated; discovery-only detail and fixture session ambiguous"
  revisions:
    - model: "claude-opus-5-5"
      harness: "claude-code"
      at: 2026-11-27T20:13:19Z
      mode: "update"
      note: "Apply review: partial-day ranges, discovery-only 404, session fixture, ADR amendment"
    - model: "gpt-6.2-sol"
      harness: "codex-cli"
      at: 2026-11-28T19:54:30Z
      mode: "implement"
      note: "Implement scoped MCP reports and session pages from eligible facts"
---

# Serve MCP tool quality and session analytics

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture


A service-token holder can answer which tools are used, how often they fail, how long they take and which operations occurred in an observed MCP session. The service provides typed answers for the dashboard and for direct HTTP clients. The denominators, labels and date range mean the same thing for both.


## Progress


- [x] An authenticated report returns exact range totals, daily series and breakdowns for real accepted MCP observations.
- [x] A paged session directory and chronological history return scoped, whitelisted metadata, including equal-time events and partial date windows.

2026-11-28 — Both route families passed focused native HTTP acceptance in an owned
stack. The four-call fixture yielded one failure, p50 400 ms and p95 670 ms. This
run exercised writer redelivery, date clipping, both cursor directions, the
1,000/1,001 group boundary, erasure and served OpenAPI. The full SDK-required packaged gate subsequently passed.


## Surprises & Discoveries




## Decision Log


2026-11-26 — Compute v1 reports from retained, eligible canonical events. This makes a retry or queue redelivery invisible to reports and preserves the existing retention path. Count sessions observed in the requested window. Events without session context still contribute to the call population.


## Outcomes & Retrospective

2026-11-28 — Accepted the four service-token routes and generated OpenAPI from
`b3e5e12ed682c528d8b7fde72ab32fbb8991f10c`. The HTTP fixture passed against both
source and packaged servers (`cohort-3u1kzovh`, `cohort-fwgwteww`). The sampled
range returned 4 calls, 1 failure, 25%, p50 400 ms and p95 670 ms. The proof
covered legacy masking, redelivery, day boundaries, grouped nulls, scoped
Relay pages, erasure and served OpenAPI. The native socket fault returned a
retryable 503 and recovered in the same pool. The administrative retention
scenario removed the expired session and preserved the fresh one. The
deterministic check passed 572 core examples and 23 client examples. The
broader `KANSOKU_REQUIRE_SDK=1` packaged run also passed (`run-mb1p7juz`), including
the required read fixture and retention.



## Context and Orientation


Start after the completed [event-contract plan](77-accept-and-publish-the-mcp-analytics-event-contract.md). It supplies five v1 event names, a private `mcp_analytics_valid` flag on the internal canonical source, identity fields and a fixture. `kansoku-api/src/Kansoku/Api.hs` assembles NamedRoutes. Use `kansoku-api/src/Kansoku/Users/{Api,Types}.hs` and `kansoku-core/src/Kansoku/Users/{Handler,Query,Validation,History}.hs` for scoped handlers, paging, query ownership and projection. Wire the new family through `kansoku-core/src/Kansoku/Server.hs`. `kansoku-core/src/Kansoku/Metrics/Query.hs` demonstrates parameterized canonical reads. Web sessions use separate, whole-retained-history rules. No join to web sessions or identity inference is necessary. [Account scope](../adr/0003-api-key-authentication-and-account-scoped-analytics.md) · [Web session population](../adr/0013-whole-retained-replay-safe-web-sessions.md) · [Safe projection](../adr/0025-identified-user-resources-and-safe-event-projection.md)

Existing responses have explicit work and cardinality limits. The service returns RFC 9457 errors and serves its checked-in OpenAPI description. Its percentile convention is exact inclusive interpolation, also called R-7. [Aggregate bounds](../adr/0009-bounded-complete-aggregate-responses.md) · [Problem responses](../adr/0008-rfc9457-problem-details-and-generated-client-media.md) · [Exact percentiles](../adr/0020-custom-metric-definitions-and-bounded-or-filters.md)


## Plan of Work


**Milestone 1. Answer a range report from calls.** Create MCP API and DTO modules under `kansoku-api/src/Kansoku/Mcp/`, and handler, query and validation modules under `kansoku-core/src/Kansoku/Mcp/`. Add GET /mcp/overview and GET /mcp/breakdown. All endpoints take required UTC dates from inclusive, to exclusive, spanning 1–366 days. A range whose last day is the current unfinished UTC day, such as from today to tomorrow, is valid. That day reports the facts written so far, and the response schema documents that it may still change. This is the dashboard's opt-in “today so far” view. Optional exact `server` selection is the sourceService key. Reject unsupported filters or repeated scalars. Every native query binds the service principal's account, enforces its dates, the private eligibility bit, source agent and the exact supported schema/event names. Use the existing query pool, maintenance fence, deadlines, native settings and typed row decoders. Validate inputs before checkout.

Overview returns `totals` and `days` (ascending UTC day, zero-filled). Both include calls, failedCalls, failureRate, p50Ms, p95Ms, linkedCalls, observedSessions, identifiedUsers, initializations, listResponses, unknownToolRequests and missingCapabilities. Calls count final `mcp_tool_call` facts. Failures are tool_error, protocol_error and cancelled. Rates are fractions in [0,1]. Compute range and each day from their own underlying facts using exact inclusive percentiles across all successful and failed calls. With zero calls both percentiles and failureRate are null. Count exact distinct (account, server, nonempty sessionId) and distinct nonempty explicit userId among completed calls. `linkedCalls` counts completed calls with sessionId; sessions with only discovery are excluded from the session count and directory. Missing capabilities and unknown tool requests count their own event kinds regardless of linkage. Count all eligible observations even if HTTP enrichment labels the agent a bot.

Breakdown takes one required `by` from server, tool, client, model, outcome, errorKind, intentTag or capabilityTag. Return a typed group label (null when missing) and count. For call-based groups also return failures, failureRate, p50Ms and p95Ms. The errorKind dimension selects failed calls; capabilityTag selects reported gaps and only returns counts. Document these populations in the response schema. Tool groups use the server/tool pair so identically named tools on different servers remain distinguishable. Order by count descending then stable group key, null last for ties. Cap a complete aggregate at 1,000 groups, fetch an overflow witness and return a stable 400 with a narrowing instruction. Distinguish a known empty result from query failure (503). Expose an optional exact registered `tool` filter on the call-based breakdown for per-tool failure inspection; reject it on capabilityTag. Demonstrate one successful call through normal HTTP and compare the read result to the fixture before adding the rest of the groupings.

**Milestone 2. Follow an observed session.** Add GET /mcp/sessions and GET /mcp/sessions/{sessionId}/events. Both require the same dates; detail also requires a server key. Directory rows represent the server/session pairs with at least one completed call in the interval. For those pairs show first/last observed timestamps across eligible facts in the interval, call and failure counts. Directory ordering is last observed descending, server and session ID ascending. Detail is a chronological timeline of all five eligible event types for a selected directory entry, sorted by occurrence then event ID. Omit optional metadata when unavailable. Build fresh DTOs from approved columns; the tool, outcome, latency, failure category, versions, client, model and categorical labels are sufficient. Send no property map, raw context or user IDs in timeline responses. Use the existing Relay page-size conventions (default 20, max 100) with deterministic full ordering keys and scoped cursors. Unknown, foreign, expired or outside-window session detail shares a 404, and so does a server/session pair that has only discovery observations in the window. Explain window clipping and eventual consistency in OpenAPI. Keep pagination errors compatible with the existing route family.

Document queries in `docs/guides/query-metrics.md`. Amend the MCP service ADR that the event-contract plan created in `docs/adr/` with these population definitions: unlinked calls, denominators, discovery-only sessions and partial-day ranges. Then run `just adr-check`. Publish the generated OpenAPI document. Use the same event predicates for the directory, timeline and overview to avoid drift. Preserve the generic event metrics and stable reader SQL contract.


## Concrete Steps


From the Kansoku root, add deterministic route/compiler tests and extend the owned native and packaged fixtures. Inspect the MCP scenario registration that the event-contract plan added to `scripts/acceptance.py` before adding the case. The TypeScript producer plan edits the same file in parallel, so rebase onto its case if that plan lands first. Register it so required mode fails if skipped. Run:

```bash
nix develop -c just openapi
nix develop -c just check
nix develop -c just adr-check
nix develop -c just acceptance
```

Issue requests against the disposable service and service token established by the fixture. An example path is `/mcp/overview?from=2026-11-25&to=2026-11-27&server=docs`. Expected values below use four fixture calls in that interval.


## Validation and Acceptance


Seed four docs/search calls of 100, 300, 500 and 700 ms. Use session A for the first two, session B for the third, and omit session on the fourth. Make only the 300 ms call return tool_error. Give the first two the same explicit user and omit userId elsewhere. Across the interval expect 4 calls, 1 failure, failureRate 0.25, p50Ms 400, p95Ms 670, linkedCalls 3, observedSessions 2 and identifiedUsers 1. Split the four calls across two UTC days, with A crossing midnight, and assert range totals are computed independently from daily rows. Add an `mcp_tools_list` response in session A inside the range, an unknown-tool request, an explicit gap, and a session C with only `mcp_initialize` and `mcp_tools_list`. None adds a call or a counted session. Session A's detail includes its list response in occurrence order. Session C has no directory row, and its detail returns the shared 404. A request from today to tomorrow returns the calls written today so far. Null labels remain selectable as a group. The gap breakdown agrees with the missingCapabilities counter.

Repeat an event and physically redeliver its queued fact. Inject a same-shaped legacy row, a web event, same session/tool IDs under another server and a second account. Verify exact totals, scope, absent credentials (401), a write-only key (403), empty results and clipped dates. Page forward and back across equal timestamps with no gaps or repeats on settled data. Test 1,000 and 1,001 groups, invalid dates and native timeout/recovery. Erasure and retention make removed facts disappear from both aggregate and timeline reads. Keep the sample JSON, commands and served OpenAPI check in the acceptance evidence. [Owned acceptance](../adr/0010-owned-executable-acceptance-environments.md)


## Idempotence and Recovery


Reads do not persist MCP rollups, cursors or session materializations. Retry transient failures with the same principal and selection. Multi-page reads are current views and may change as facts arrive or expire. Use fixed settled fixtures for deterministic comparisons and disposable database roots for repeated native runs.


## Interfaces and Dependencies


This child owns the four /mcp read operations, their public types, error codes, limits and checked-in OpenAPI descriptions. The approved event catalog and canonical storage from the prerequisite are the only producer dependency. The UI can consume this contract after completion, independently of TypeScript producer progress.

Revision 2026-11-27: The pre-implementation review made partial-day ranges and discovery-only detail explicit, tightened the session fixture, and assigned this child the ADR amendment.
