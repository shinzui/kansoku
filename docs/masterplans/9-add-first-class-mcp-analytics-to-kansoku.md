---
id: 9
slug: add-first-class-mcp-analytics-to-kansoku
title: "Add first-class MCP analytics to Kansoku"
kind: master-plan
created_at: 2026-11-27T04:20:22Z
intention: "intention_01m8dkm5z9eahta89wqgzv6b9n"
provenance:
  created_by:
    model: "gpt-6.2-astra"
    harness: "codex-cli"
    at: 2026-11-27T04:20:22Z
  reviews:
    - model: "claude-opus-5-5"
      harness: "claude-code"
      at: 2026-11-27T20:11:39Z
      verdict: "changes-requested"
      note: "SDK probe skips without KANSOKU_SDK_PROJECT; no owners for shared acceptance harness, partial-day range, ADR split"
  revisions:
    - model: "claude-opus-5-5"
      harness: "claude-code"
      at: 2026-11-27T20:13:19Z
      mode: "update"
      note: "Apply review: owners for acceptance runner, migration lists, partial-day range; ADR split; UI live driver"
    - model: "gpt-6.2-sol"
      harness: "codex-cli"
      at: 2026-11-28T18:52:55Z
      mode: "implement"
      note: "Implement MCP analytics in dependency order"
---

# Add first-class MCP analytics to Kansoku

This MasterPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.


## Vision & Scope


An MCP server owner can instrument a server, exercise its tools and see what happened in a named MCP Analytics section of Kansoku. The operator can identify a slow or failing tool, compare clients, and open the observed sequence of operations in a session. A stateless call still contributes to tool health. A registration-derived tool name, an operator-supplied intent category and an explicit report of a missing capability answer different product questions.

PostHog uses ordinary analytics events to power its MCP dashboard, per-tool quality reports and session histories. It also collects agent explanations, groups them into themes and can surface requests for capabilities that a server lacks. Its custom-dispatcher guide distinguishes completed calls from unknown tools and intermediate results. These are product precedents for Kansoku's design. [Product overview](https://posthog.com/docs/mcp-analytics) · [Web views](https://posthog.com/docs/mcp-analytics/surfaces/web-app) · [Producer semantics](https://posthog.com/docs/mcp-analytics/installation/other-languages)

| Product question | First Kansoku release | Further PostHog features outside this release |
|---|---|---|
| Which tools get used, fail, or run slowly? | Calls, errors, error fraction, p50/p95 latency, UTC daily trend, tool/client/model breakdown | Alerting, automatic repair tasks |
| What happened in a session? | Windowed session directory and chronological metadata timeline, including discovery when observed | Content replay, inferred conversations |
| What were people trying to do? | Optional producer-defined intent labels and explicit missing-capability categories, with independent unknown-tool counts | Raw prompts, argument/result capture, generated summaries, AI clustering, injected virtual tools |
| How do I use this? | Native event catalog, language-neutral HTTP example, Haskell example, a Node TypeScript adapter and a screen in the existing UI | PostHog wire compatibility, an MCP server serving Kansoku queries, additional SDKs, resource/prompt instrumentation |

The MCP specification allows a tool result to carry an error even when the protocol exchange succeeds. The newer revision also supports intermediate results and per-request client metadata. Keep handler outcome, protocol failure and unavailable attribution distinct. [2025 tools](https://modelcontextprotocol.io/specification/2025-11-25/server/tools) · [2026 tools](https://modelcontextprotocol.io/specification/2026-07-28/server/tools)


## Decomposition Strategy


The event contract establishes what may enter the pipeline. A real producer and a query consumer can then proceed independently against the same committed examples. The read API owns population definitions so the dashboard, scripts and future clients agree. The last child owns the operator workflow and the proof that a real call reaches the screen.

Keep the existing authenticated ingest, immutable first acceptance and catalog versioning. Read canonical ClickHouse facts, carry a private first-acceptance marker across delayed delivery and keep web-session semantics intact. Use the established exact percentile, bounded response, safe projection and disposable acceptance conventions. [Ingest](../adr/0001-sdk-grade-ingest-contract-boundaries.md) · [Tenancy](../adr/0003-api-key-authentication-and-account-scoped-analytics.md) · [Schema governance](../adr/0007-versioned-event-schema-governance-and-publication.md) · [First-acceptance eligibility](../adr/0016-governed-current-user-traits-and-replay-safe-erasure.md) · [Web sessions](../adr/0013-whole-retained-replay-safe-web-sessions.md) · [Aggregate bounds](../adr/0009-bounded-complete-aggregate-responses.md) · [Percentiles](../adr/0020-custom-metric-definitions-and-bounded-or-filters.md) · [Public projection](../adr/0025-identified-user-resources-and-safe-event-projection.md) · [Owned acceptance](../adr/0010-owned-executable-acceptance-environments.md)

The producer repository pins committed server contracts and currently distributes two browser packages. Add a separately importable Node package there and document the expanded package boundary in its ADR. The UI resolves service tokens inside TanStack Start, uses test fixtures for development and exercises the real service for release evidence. [SDK contract pin](mori://shinzui/kansoku-ts/okf/adrs/concepts/ADR-1) · [SDK package boundary](mori://shinzui/kansoku-ts/okf/adrs/concepts/ADR-6) · [UI credential boundary](mori://shinzui/kansoku-ui/okf/adrs/concepts/ADR-1) · [UI acceptance](mori://shinzui/kansoku-ui/okf/adrs/concepts/ADR-5)


## Exec-Plan Registry


| # | Title | Path | Hard deps | Soft deps | Status |
|---|---|---|---|---|---|
| EP-77 | Accept and publish the MCP analytics event contract | [77-accept-and-publish-the-mcp-analytics-event-contract.md](../plans/77-accept-and-publish-the-mcp-analytics-event-contract.md) | None | None | Complete |
| EP-78 | Instrument MCP servers with the Kansoku TypeScript SDK | [78-instrument-mcp-servers-with-the-kansoku-typescript-sdk.md](../plans/78-instrument-mcp-servers-with-the-kansoku-typescript-sdk.md) | EP-77 | None | Complete |
| EP-79 | Serve MCP tool quality and session analytics | [79-serve-mcp-tool-quality-and-session-analytics.md](../plans/79-serve-mcp-tool-quality-and-session-analytics.md) | EP-77 | None | Complete |
| EP-80 | Explore MCP analytics in the Kansoku dashboard | [80-explore-mcp-analytics-in-the-kansoku-dashboard.md](../plans/80-explore-mcp-analytics-in-the-kansoku-dashboard.md) | EP-79 to start, EP-78 for milestone 2 | None | Complete |


## Dependency Graph


Complete EP-77 first. Its accepted output includes a committed catalog and an eligible event observed through the writer. EP-78 needs that commit for the SDK pin. EP-79 needs the canonical stored fact and its eligibility rules. Both children can then run in parallel.

EP-80 begins when EP-79 is Complete, which includes its tested OpenAPI contract. It can develop against seeded events while EP-78 is underway. Its final live milestone requires the accepted adapter from EP-78. This is a hard dependency of that milestone only. There is no dependency from the producer back to the UI.

EP-78 and EP-79 run in parallel and both edit the Kansoku packaged acceptance runner. Each adds its own named case to the registration that EP-77 introduces, and whichever lands second rebases onto the first. The live-activity initiative ([MasterPlan 8](8-stream-recent-events-and-page-views-over-websockets.md)) has not started either. Its EP-74 edits `kansoku-core/src/Kansoku/Writer/{Batch,Run,Recovery}.hs`, the same writer path that EP-77 milestone 2 changes for queue envelope v3. The two plans share no interface, so the initiative that lands second rebases. MCP events appear by name in that account-wide feed, which omits properties.


## Integration Points


| Shared boundary | Owner | Handoff and proof |
|---|---|---|
| Event names, envelope, metric-eligible rows, safe field limits | EP-77 | Publish catalog, examples and a committed fixture. EP-78 sends it through normal authenticated ingest. EP-79 selects the same rows after duplicate delivery, including legacy negatives. |
| Node dispatch and session attribution | EP-78 | One production entry point measures a real tool and preserves its result. Publish a locally runnable sample in the SDK project. Other languages use the HTTP contract. |
| Service-token read routes, DTOs, limits and sample answers | EP-79 | Generate OpenAPI. EP-80 parses it with the production UI client and runs a live fixture before building all screens. |
| Kansoku packaged acceptance runner (`scripts/acceptance.py`, `scripts/sdk_protocol_acceptance.py`) | EP-77 | EP-77 registers the MCP fixture scenario so that a skipped run fails in required mode. EP-79 adds read cases. EP-78 adds an SDK probe behind the existing `KANSOKU_SDK_PROJECT` and `KANSOKU_REQUIRE_SDK=1` gate. It also adds a file guard like the trait and beacon guards. Without those variables the runner silently skips every SDK check. |
| Migration sequence and image expectations | EP-77 | EP-77 appends a PostgreSQL migration for queue disposition and ClickHouse steps in both manifests. It updates the hard-coded migration lists in `nix/kansoku-image.nix`, `scripts/check_image_plans.py` and `scripts/check_container_image.py` in the same change. |
| Current unfinished UTC day in read ranges | EP-79 | A range from today to tomorrow is valid and returns facts written so far. OpenAPI documents the partial day. EP-80's opt-in “today so far” view and its live milestone depend on this. |
| Cross-repository proof | EP-80 | Drive the SDK sample from an MCP client into an owned Kansoku stack. Observe counts and the corresponding session in the production UI. Record the three tested revisions, commands and observations. |

During implementation, EP-77 creates one service ADR in the profile-governed `docs/adr/` bundle. It covers the reserved names, first-acceptance eligibility, queue envelope v3, the privacy boundary and suppression of historical properties. EP-79 amends that ADR with read populations: the treatment of unlinked calls, denominators, discovery-only sessions and range semantics, including the partial current day. Both run `just adr-check`. EP-78 amends [the kansoku-ts package boundary](mori://shinzui/kansoku-ts/okf/adrs/concepts/ADR-6). EP-80 amends [the kansoku-ui report-period decision](mori://shinzui/kansoku-ui/okf/adrs/concepts/ADR-12). Each child updates evidence in its own plan. A cross-repository commit trailer should identify this plan by its canonical URI, `mori://shinzui/kansoku/masterplans/9-add-first-class-mcp-analytics-to-kansoku`.


## Progress


All four children are complete. The SDK-required service gate and the owned MCP production-browser journey passed. The dashboard child records the verified pre-existing Health failures and the legacy browser suite’s external seed dependency.


## Surprises & Discoveries


2026-11-27 — The pre-implementation review checked the plans against the three working trees and found four plan-level gaps.

- Kansoku's `scripts/acceptance.py` runs SDK checks only when `KANSOKU_SDK_PROJECT` is set (lines 204–211). A plain `just acceptance` therefore skips any MCP probe that EP-78 adds.
- The kansoku-ui `apps/web/playwright.real.config.ts` starts no services, and nothing in that repository launches a Kansoku stack. EP-80 owns that orchestration.
- The kansoku-ui `packages/testing/src/scripts/refresh-contracts.ts` copies only `docs/contracts/events.json` from the Kansoku checkout's HEAD. That repository's `packages/api/src/wire/` validators are hand-written against `docs/api/openapi.json`.
- The kansoku-js envelope sets `source: "web"` in its source (`packages/kansoku-js/src/envelope.ts:44`).

The Mori registry is stale for kansoku-ts ADR-6 and for this initiative's own plan URIs. They are the intended canonical handles, but they do not resolve yet.


## Decision Log


2026-11-26 — Use server-side observation and ordinary Kansoku events. A separate collector would duplicate credential, delivery, erasure and retention paths. Canonical facts let MCP analytics participate in the same operational model.

2026-11-26 — Include a TypeScript producer and a dashboard in their owning repositories. A server-only release would leave operators to author both instrumentation and analysis. Treat agent intent as optional, operator-governed categories in this release. This delivers a measurable signal without introducing a free-text retention or model-processing service.

2026-11-27 — Assign the shared harness, migration expectations and partial-day range to single owners: EP-77, EP-77 and EP-79 respectively. Split the service ADR into creation by EP-77 and amendment by EP-79. Make EP-80 own a UI-side driver for the live proof rather than extending Kansoku's acceptance. Without these assignments, parallel children would edit the same runner without an owner, the SDK probe would silently skip, and the final proof would have no runnable harness. Kansoku's required acceptance must also not depend on the UI repository.


## Outcomes & Retrospective

Kansoku accepts the five governed MCP observations through the normal writer
and serves four service-token reads from eligible canonical facts. The
packaged gate passed with the actual Node producer, and direct and replicated
migration tests qualified the new eligibility projection. The dashboard
provides exact range totals, tool quality, explicit reported gaps and a scoped
session timeline. It defaults to 30 complete UTC days and offers **Today so
far** as an explicit partial-day selection.

The production dashboard, packaged backend and packed SDK agreed on three
calls, one failure, two linked calls and one observed session. The failure was
Unreported and the second account was empty. The read and browser plans record
the tested revisions and acceptance evidence.
[Dashboard proof](../plans/80-explore-mcp-analytics-in-the-kansoku-dashboard.md)



Revision 2026-11-27: The review added owners for the acceptance runner, migration expectations and partial-day range. It assigned the ADR split and the operator-journey driver, and it recorded the cross-repository discoveries. The child plans were updated to match.
