---
id: 78
slug: instrument-mcp-servers-with-the-kansoku-typescript-sdk
title: "Instrument MCP servers with the Kansoku TypeScript SDK"
kind: exec-plan
created_at: 2026-11-27T04:20:28Z
intention: "intention_01m8dkm5z9eahta89wqgzv6b9n"
master_plan: "docs/masterplans/9-add-first-class-mcp-analytics-to-kansoku.md"
provenance:
  created_by:
    model: "gpt-6.2-astra"
    harness: "codex-cli"
    at: 2026-11-27T04:20:28Z
---

# Instrument MCP servers with the Kansoku TypeScript SDK

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture


An MCP server author can instrument a real TypeScript server, invoke a tool and flush valid Kansoku events through a write key. The producer handles latency, failures, session attribution and retries. A tool still returns its original response when Kansoku is unavailable.


## Progress


- [ ] A packed Node adapter observes a real SDK dispatch and sends a conforming event with unchanged MCP behavior.
- [ ] The adapter, sample server and delivery checks pass over stdio and Streamable HTTP, including errors and unlinked calls.


## Surprises & Discoveries




## Decision Log


2026-11-26 — Add a Node-only entry in a separate package. The existing browser packages have browser identity, delivery and published size contracts. Reuse transport-neutral code where it satisfies server semantics. Choose the official TypeScript v2 SDK as the first tested consumer.


## Outcomes & Retrospective




## Context and Orientation


The hard prerequisite is the completed [event contract](77-accept-and-publish-the-mcp-analytics-event-contract.md), including a committed contract pin and real acceptance fixture. Kansoku accepts an event or batch at /v1/events and /v1/batch, authenticates the account, and deduplicates identical immutable events. In the TypeScript repository the contract sync reads committed server objects, and the browser packages already test retry and package behavior. Work in [the TypeScript project](mori://shinzui/kansoku-ts). Its source-file handles are pending. The project-relative starting points are `scripts/sync-contracts.ts`, `contracts/`, `packages/kansoku-js/`, `scripts/build.ts`, the root `package.json` and `justfile`. Follow [the pinned contract decision](mori://shinzui/kansoku-ts/okf/adrs/concepts/ADR-1), amend [the two-browser-package boundary](mori://shinzui/kansoku-ts/okf/adrs/concepts/ADR-6) for the new producer and preserve the service's [immutable ingest rules](../adr/0001-sdk-grade-ingest-contract-boundaries.md).

On 2026-11-26 npm reported @modelcontextprotocol/server 2.4.0. Its upstream release tag resolves to commit 951fe5603a7ec0b2dcb6a0b95d92cd86f93ad9e5. The high-level server resolves the registered name, validates inputs, invokes a tool and validates output. A callback alone misses some dispatch failures. Recheck the registry and tag before setting peer bounds, and qualify only the combinations actually exercised. [npm release metadata](https://registry.npmjs.org/@modelcontextprotocol/server/2.4.0) · [Upstream implementation at the release](https://raw.githubusercontent.com/modelcontextprotocol/typescript-sdk/951fe5603a7ec0b2dcb6a0b95d92cd86f93ad9e5/packages/server/src/server/mcp.ts) · [MCP tool semantics](https://modelcontextprotocol.io/specification/2026-07-28/server/tools)


## Plan of Work


**Milestone 1. Demonstrate one real round trip.** Create `packages/kansoku-mcp/` in the TypeScript project. Provide a factory taking the Kansoku URL, a server-held write key, a stable server key and optional label mappings. Expose a documented dispatcher wrapper that receives a known-tool resolver and the original dispatch function, observes both request and final result, and preserves the dispatcher's type, result and errors. Offer a working integration through a public SDK serving or request-handler boundary in the sample. Use a low-level server with application-owned dispatch if high-level registration exposes only pre-validation callbacks. Do not depend on private SDK handler maps. Start with one known tool, an official MCP client and a recording HTTP receiver. Compare wire replies with instrumentation disabled, then use the packed adapter with the owned Kansoku service. Pass this proof before adding attribution or extra event kinds.

**Milestone 2. Complete the supported signals.** Capture start time and monotonic elapsed milliseconds. Map a completed known tool to success, tool_error (including isError), protocol_error or cancelled from the observable final result. Classify exceptions with bounded error categories. Ignore intermediate input-required responses and task handles until a final outcome can be observed and associated with that call. Leave unobservable completions uncounted. Emit only `mcp_unknown_tool` for an unknown name. Emit `mcp_initialize` for an actual successful handshake and `mcp_tools_list` for a successful list response page. An explicit application method captures `mcp_missing_capability` using a configured category. Do not install a synthetic tool or alter tool schemas. Notifications and non-tool operations do not increment call counts.

Allocate an analytics UUID for each application-established session. A new, single-session stdio connection can own one when the host confirms that boundary. With a multiplexed process require a caller-supplied per-session context. For HTTP accept an application mapping from a session to a fresh analytics UUID; never transmit a bearer token or a raw Mcp-Session-Id. Stateless requests without a trustworthy grouping key omit sessionId. Prefer per-request client/protocol metadata where available, fall back to the same session's negotiated metadata, clear state on close, and bound the lifetime and size of any map. Resolve user ID only from trusted application identity. Map optional client/model/intent/capability labels through configured vocabularies. Copy the registered tool name; omit unknown model or intent. Never retain raw parameters, results, arbitrary headers, error messages, stack traces or free-text reasons in the queued event or logs.

The immutable batch envelope contains a UUID per observation, `source="agent"`, `sourceService`, start/receipt timestamps, schemaVersion 1, empty context and catalog-declared properties. Use a bounded asynchronous buffer, an observable dropped count, and bounded flush/close suitable for a short-lived process. Preserve the full event across ambiguous delivery. Respect per-index 202 rejections, Retry-After, transient failures and terminal 4xx responses. Apply the explicit duration limit and report unsupported measurements as dropped. Never block tool dispatch on network I/O. Send no analytics to stdio protocol stdout.


## Concrete Steps


Resolve the SDK project with Mori from the Kansoku root, then work at that returned root. Pull the hard prerequisite's exact commit into the offline contract snapshot. Replace the angle-bracket arguments with the local server checkout and the accepted commit. Add a sample under `examples/mcp-server/` with a documented command that runs both transports and a probe that fails on zero observations. Wire package, browser budget, type, test and smoke checks into the normal SDK recipes.

```bash
mori path mori://shinzui/kansoku-ts
```

```bash
bun scripts/sync-contracts.ts --from <kansoku-checkout> --ref <accepted-server-commit>
nix develop -c just ci
```

Extend the owned packaged-service harness in Kansoku by following `scripts/sdk_protocol_acceptance.py`. Run its new MCP probe from the server checkout through the existing entry point.

```bash
nix develop -c just acceptance
```


## Validation and Acceptance


Over both transports, invoke a registered tool successfully, return isError, and invoke an unknown tool. Assert two completed calls, one failed outcome and one unknown observation. An input-required result followed by a successful completing invocation yields one call. Compare instrumented and plain return values, thrown errors and listed schemas. Exercise concurrent connection-local request IDs, absent session and model metadata, a reconnect, and a registered tool that returns immediately while telemetry delivery is paused. Two simultaneous sessions cannot exchange metadata. Read captured bodies and recorded diagnostics for planted sentinels.

Exercise partial batch rejection, timeout after server commit, 429, full buffer and shutdown with an unavailable collector. Resend an immutable event and observe one eligible canonical row. Use a real service and the public schema catalog at least once. The package check imports the packed Node artifact and confirms browser entry points, SSR behavior and budgets. Record the exact SDK, protocol revisions, transports and any unobservable lifecycle states in the package README. [Owned acceptance](../adr/0010-owned-executable-acceptance-environments.md)


## Idempotence and Recovery


Make close safe to call twice. Tear down only listeners and process resources the integration owns. Keep event IDs stable through transport retries, with separate IDs for new executions. Run fixtures against fresh disposable accounts. The host can disable the wrapper or its telemetry client immediately without changing the tool registry.


## Interfaces and Dependencies


The package and executable sample belong to [the TypeScript project](mori://shinzui/kansoku-ts). New package handle: `mori://shinzui/kansoku-ts/packages/kansoku-mcp`. The dashboard's final proof consumes the sample as a black box. Analytics reads are independent of this adapter. When recording commits outside Kansoku, identify this child as `mori://shinzui/kansoku/plans/78-instrument-mcp-servers-with-the-kansoku-typescript-sdk` and its parent as `mori://shinzui/kansoku/masterplans/9-add-first-class-mcp-analytics-to-kansoku`.
