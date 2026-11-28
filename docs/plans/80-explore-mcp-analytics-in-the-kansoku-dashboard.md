---
id: 80
slug: explore-mcp-analytics-in-the-kansoku-dashboard
title: "Explore MCP analytics in the Kansoku dashboard"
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
      note: "No live-stack harness (real Playwright config starts nothing); contract refresh takes no ref"
  revisions:
    - model: "claude-opus-5-5"
      harness: "claude-code"
      at: 2026-11-27T20:13:19Z
      mode: "update"
      note: "Apply review: real contract refresh, owned live driver, expected failure category"
    - model: "gpt-6.2-sol"
      harness: "codex-cli"
      at: 2026-11-28T20:20:36Z
      mode: "implement"
      note: "Consume the accepted MCP query contract and prove the full dashboard journey"
---

# Explore MCP analytics in the Kansoku dashboard

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture


An operator opens MCP Analytics in the existing Kansoku dashboard, finds a failing tool, checks its latency and inspects the sequence of observed calls in a session. The page shows when a client supplied no session, model or intent information. It works with the account already selected in Kansoku.


## Progress


- [x] The production UI client parses a seeded real report and the screen presents totals, tool quality and session detail using typed responses.
- [x] A real MCP client invocation through the packed SDK appears in the production UI with the expected failure and session context.


## Surprises & Discoveries

2026-11-28 — The legacy serial browser suite still requires an external web
analytics seed. An owned MCP account reached its pre-existing missing LCP
tile. The broad fake-browser suite also hit two Health failures reproduced at
the pre-MCP revision `b3f4560` with separate listeners.
[FRIC-46](../friction-log/46-legacy-real-browser-suite-needs-an-external-web-analytics-seed.md)
[FRIC-47](../friction-log/47-broad-fake-browser-suite-fails-two-existing-health-report-checks.md)


## Decision Log


2026-11-26 — Present the backend's whole-range percentiles, counts and failure fractions directly. An explicit “today so far” selection makes newly instrumented calls visible during setup while the initial report uses complete UTC days.


## Outcomes & Retrospective

2026-11-28 — The production TypeScript decoder ran against the packaged backend
before the full report was built. It parsed four seeded calls, one failure, a
25% failure rate, p50 400 ms, p95 670 ms, empty model labels, UTC boundaries,
scoped Relay pages and RFC 9457 validation. The three focused fake browser
cases then passed, including an equal-time timeline, keyboard navigation,
reload and Back, stateless activity, pagination, overflow narrowing and
unavailable-service states. The vendored catalog is version 6 and records
the accepted server handoff.

The owned `test:mcp-live` run `run-i3yS6p` used these build revisions.

| Checkout | Tested commit |
|---|---|
| [Kansoku](mori://shinzui/kansoku) | `d1c0272039170392beb0caacfc1eb385f66f9477` |
| [TypeScript SDK](mori://shinzui/kansoku-ts) | `6d01fc1f6f6c031b4993d620acbf0a2176501dba` |
| [Dashboard](mori://shinzui/kansoku-ui) | `67cd1f62b3a9a3dbb479a64fdcd51ecaf1b5be81` |

The driver packed and installed the Node artifact in a fresh sample directory,
invoked a real MCP client, and then started the production dashboard. The
independent public API read agreed with Chromium on 3 calls, 1 failure
(33.3%), 2 linked calls and 1 observed session for `example-docs` with **Today
so far** selected. The session showed success followed by a tool error and the
error category breakdown showed 1 Unreported failure. The second service-token
connection returned zero calls, null latency and rate, and no session. The
browser sent requests through Start and carried no service credential. The
driver recorded the public report, revisions and browser summary with its
owned process inventory.

Dashboard typechecking, lint, formatting, production build, 898 deterministic
tests and the UI ADR check passed. The required MCP real-browser case ran without
skips. The broad fake-browser run had 408 passes and three failures. The catalog
assertion was updated for the five new event names and the six-case browser
catalog suite then passed. The two remaining Health failures reproduced on
the pre-MCP revision. The legacy real-browser suite passed three cases before
its missing LCP seed stopped the serial run. FRIC-46 and FRIC-47 record these
baseline gaps.



## Context and Orientation


Start after the completed [read API](79-serve-mcp-tool-quality-and-session-analytics.md). It publishes GET /mcp/overview, /mcp/breakdown, /mcp/sessions and /mcp/sessions/{sessionId}/events. The first two return complete range aggregates. The second pair gives paginated, windowed session history. The screen and typed client belong to [the UI project](mori://shinzui/kansoku-ui). Source-file handles are pending. Within that project, `packages/api/src/wire/` holds runtime validators and `packages/api/src/client.ts` is the typed frontend client. `apps/web/src/server/kansoku.server.ts` resolves credentials, and `apps/web/src/server/kansoku.ts` exposes browser-callable functions. `apps/web/src/routes/_shell/` and `apps/web/src/features/reports/` show how existing reports enter navigation. `packages/testing/` contains the fake service. `packages/api/src/users.real.test.ts` shows how a production decoder is exercised against a real disposable account. The OpenAPI document is not vendored. The `wire/` validators are hand-written and cite Kansoku's `docs/api/openapi.json` in comments. `packages/testing/src/scripts/refresh-contracts.ts`, run with `bun run --filter @kansoku-ui/testing refresh-contracts`, copies only `../kansoku/docs/contracts/events.json`. It takes no revision argument and records the Kansoku checkout's HEAD in `packages/testing/contracts/SOURCE.md`. `apps/web/playwright.real.config.ts` starts nothing. It drives a UI already running at `PLAYWRIGHT_BASE_URL`, which defaults to `http://localhost:3100`.

Keep the active account in every server call and cache key. The browser sees connection summaries and public report fields only. The shell owns navigation and detail sheets. The UI currently defaults to closed UTC days and reserves partial-day reports for site health. Extend that documented exception specifically to MCP Analytics when the user selects today. [UI credential boundary](mori://shinzui/kansoku-ui/okf/adrs/concepts/ADR-1) · [Shell](mori://shinzui/kansoku-ui/okf/adrs/concepts/ADR-2) · [Fixture and real service](mori://shinzui/kansoku-ui/okf/adrs/concepts/ADR-5) · [Percentile display](mori://shinzui/kansoku-ui/okf/adrs/concepts/ADR-11) · [Report periods](mori://shinzui/kansoku-ui/okf/adrs/concepts/ADR-12)

The service guarantees account isolation, complete aggregates within fixed limits, and a safe projection for event history. Represent server errors as errors and missing samples as absent. [Account scope](../adr/0003-api-key-authentication-and-account-scoped-analytics.md) · [Bounded results](../adr/0009-bounded-complete-aggregate-responses.md) · [Safe projection](../adr/0025-identified-user-resources-and-safe-event-projection.md)


## Plan of Work


**Milestone 1. Take a real response through the UI client.** Check out the accepted server commit in the sibling Kansoku checkout, then run `refresh-contracts` so that `SOURCE.md` records it. Write the MCP wire validators against `docs/api/openapi.json` at that same commit. Add runtime schemas, typed client operations and Start server functions for the four routes. Make the fake service return fixtures validated with those same schemas. Before designing the full page, seed a real backend through its write endpoint and run the production client on overview and one session page. Compare nulls, fractional rates, day boundaries, cursors and error media with the published OpenAPI. Hold that sample as the reference for the browser tests.

Register an MCP Analytics entry in the rail and a report route in the existing shell. Provide account connection, UTC range and optional server selection. Show calls, failed calls and failure rate, whole-range p50/p95, observed sessions and identified users. Show linked calls out of total calls, so an operator can judge session coverage. Use the daily series for trends, and the backend's tool breakdown for a table of calls, failures and latency. Additional selectable breakdowns cover clients, reported models and configured intent labels. Put discovery counts, explicit capability-gap categories and unknown-tool counts in views labeled for those populations. Keep missing model or category as “unreported.” An empty response supports the setup instructions in the producer guide; unavailable, invalid range, old backend (unsupported endpoint), and over-limit responses each need an actionable state.

The session directory links a server/session pair to a detail sheet with chronological observations. Preserve the range, connection and server in navigation, including reload and browser Back. Page through the API without fetching every row. Show failed status and bounded categories in place. Label the timeline as activity in the selected interval. Changing the account clears prior data and selection. Keep tokens and private response objects out of HTML, logs, browser requests and the bundle. Update the UI period decision for the opt-in unfinished UTC day and label it visibly as partial.

**Milestone 2. Prove the operator journey.** This milestone also requires the completed [TypeScript adapter and sample](78-instrument-mcp-servers-with-the-kansoku-typescript-sdk.md). Add a driver script at `apps/web/scripts/mcp-live-acceptance.ts`, exposed as the `@kansoku-ui/web` script `test:mcp-live`. Kansoku's required acceptance must not depend on this repository, so the driver lives here. It reads the Kansoku and SDK checkouts from `KANSOKU_PROJECT` and `KANSOKU_SDK_PROJECT`. It starts the Kansoku service executable with disposable stores, following the setup in Kansoku's `scripts/acceptance.py`, and issues disposable write and service credentials. It builds and starts the production UI with the service connection, then runs the SDK's `examples/mcp-server` sample with the write key and a real MCP client. It then runs the MCP scenario under `playwright.real.config.ts` with `PLAYWRIGHT_BASE_URL` set. The driver records every PID it starts, stops only those, and fails when a checkout or service is missing. Seed a known session containing one success and one tool-returned failure, plus one unlinked success. Open the MCP report for the correct server and today so far. Within the bounded writer-settle timeout the operator must see three calls, one failure, failure rate one third, two linked calls and one session. Open that session and find its two terminal calls in order. Click through the tool's failure category breakdown. The sample's failure is a tool-returned `isError` result that carries no `errorKind`. Expect one failed call in the “unreported” group. Repeat the check with a second account containing no events. Capture the tested revisions, public API values and browser assertions in this plan.


## Concrete Steps


Locate the console checkout from the Kansoku root. Run the UI gates from that checkout and add a focused scenario to its existing real-backend Playwright configuration. Use the service executable and disposable database setup documented by Kansoku's `scripts/acceptance.py`. Supply the production UI server with the test service connection and the sample server with the write key using environment variables. Adapt the real-suite fixture to own this data and explicitly fail if its producer or service is missing in required mode.

```bash
mori path mori://shinzui/kansoku-ui
mori path mori://shinzui/kansoku-ts
```

```bash
nix develop -c bun run check
nix develop -c bun run test
nix develop -c bun run test:e2e
nix develop -c bun run build
nix develop -c bun run --filter @kansoku-ui/web test:e2e:real
KANSOKU_PROJECT="$(mori path mori://shinzui/kansoku)" KANSOKU_SDK_PROJECT="$(mori path mori://shinzui/kansoku-ts)" nix develop -c bun run --filter @kansoku-ui/web test:mcp-live
```


## Validation and Acceptance


In the deterministic fixture, four calls of 100, 300, 500 and 700 ms with one failure yield a displayed 25% and p95 of 670 ms. Include unequal daily populations to catch attempts to average bucket percentiles. Zero calls yield a zero count and unavailable latency and rate. A stateless-only fixture shows tool traffic and zero observed sessions. Test equal-time ordering and pagination, reported model versus missing, a capability category and an unknown-tool request, empty and unauthorized accounts, backend error, narrowing an over-limit query and keyboard navigation to the session sheet. The real acceptance gate must use a production build, actual instrumented dispatch, the real writer and the production client. Verify the public service response independently alongside the browser assertion. A fixture-only or skipped run leaves this child open.


## Idempotence and Recovery


Use disposable roots and account credentials for writes. The sample's retry of the same event does not change the UI totals. Poll for the known number of facts with a deadline and diagnostic report on timeout. Stop only services started by the run. An older service yields an unavailable-feature state and other report routes continue to work. Browser refresh and query retries are read-only.


## Interfaces and Dependencies


This child owns the dashboard experience and the final live proof. It consumes the API after the read child completes. UI work can run before the adapter is ready. The accepted sample is required for the final milestone. Product code belongs to [the console](mori://shinzui/kansoku-ui), and the sample belongs to [the producer](mori://shinzui/kansoku-ts/packages/kansoku-mcp). Cross-repository commits can cite `mori://shinzui/kansoku/plans/80-explore-mcp-analytics-in-the-kansoku-dashboard` and `mori://shinzui/kansoku/masterplans/9-add-first-class-mcp-analytics-to-kansoku`. The “today so far” selection relies on the read plan's documented partial-day range.

Revision 2026-11-27: The pre-implementation review replaced an assumed contract refresh and a self-starting real suite with the actual refresh behavior and an owned live driver. It also fixed the expected failure category.
