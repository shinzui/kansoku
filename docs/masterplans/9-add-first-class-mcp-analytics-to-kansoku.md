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
| EP-77 | Accept and publish the MCP analytics event contract | [77-accept-and-publish-the-mcp-analytics-event-contract.md](../plans/77-accept-and-publish-the-mcp-analytics-event-contract.md) | None | None | Not Started |
| EP-78 | Instrument MCP servers with the Kansoku TypeScript SDK | [78-instrument-mcp-servers-with-the-kansoku-typescript-sdk.md](../plans/78-instrument-mcp-servers-with-the-kansoku-typescript-sdk.md) | EP-77 | None | Not Started |
| EP-79 | Serve MCP tool quality and session analytics | [79-serve-mcp-tool-quality-and-session-analytics.md](../plans/79-serve-mcp-tool-quality-and-session-analytics.md) | EP-77 | None | Not Started |
| EP-80 | Explore MCP analytics in the Kansoku dashboard | [80-explore-mcp-analytics-in-the-kansoku-dashboard.md](../plans/80-explore-mcp-analytics-in-the-kansoku-dashboard.md) | EP-79 to start, EP-78 for milestone 2 | None | Not Started |


## Dependency Graph


Complete EP-77 first. Its accepted output includes a committed catalog and an eligible event observed through the writer. EP-78 needs that commit for the SDK pin. EP-79 needs the canonical stored fact and its eligibility rules. Both children can then run in parallel.

EP-80 begins after EP-79 publishes its tested OpenAPI contract. It can develop against seeded events while EP-78 is underway. Its final live milestone requires the accepted adapter from EP-78. This is a hard dependency of that milestone only. There is no dependency from the producer back to the UI.


## Integration Points


| Shared boundary | Owner | Handoff and proof |
|---|---|---|
| Event names, envelope, metric-eligible rows, safe field limits | EP-77 | Publish catalog, examples and a committed fixture. EP-78 sends it through normal authenticated ingest. EP-79 selects the same rows after duplicate delivery, including legacy negatives. |
| Node dispatch and session attribution | EP-78 | One production entry point measures a real tool and preserves its result. Publish a locally runnable sample in the SDK project. Other languages use the HTTP contract. |
| Service-token read routes, DTOs, limits and sample answers | EP-79 | Generate OpenAPI. EP-80 parses it with the production UI client and runs a live fixture before building all screens. |
| Cross-repository proof | EP-80 | Drive the SDK sample from an MCP client into an owned Kansoku stack. Observe counts and the corresponding session in the production UI. Record the three tested revisions, commands and observations. |

During implementation, record first-acceptance eligibility, the treatment of unlinked calls and the privacy boundary in a service ADR. Record query denominators and range semantics with the released read contract. Update producer and UI decisions in their owning repositories where their boundaries change. Each child updates evidence in its own plan. A cross-repository commit trailer should identify this plan by its canonical URI, `mori://shinzui/kansoku/masterplans/9-add-first-class-mcp-analytics-to-kansoku`.


## Progress


The four plans are drafted. EP-77 is ready to start. No product code or integration gate has been completed.


## Surprises & Discoveries




## Decision Log


2026-11-26 — Use server-side observation and ordinary Kansoku events. A separate collector would duplicate credential, delivery, erasure and retention paths. Canonical facts let MCP analytics participate in the same operational model.

2026-11-26 — Include a TypeScript producer and a dashboard in their owning repositories. A server-only release would leave operators to author both instrumentation and analysis. Treat agent intent as optional, operator-governed categories in this release. This delivers a measurable signal without introducing a free-text retention or model-processing service.


## Outcomes & Retrospective
