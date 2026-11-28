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
  reviews:
    - model: "claude-opus-5-5"
      harness: "claude-code"
      at: 2026-11-27T20:11:39Z
      verdict: "changes-requested"
      note: "Kansoku probe skipped unless SDK env set; kansoku-js envelope hard-codes source web"
  revisions:
    - model: "claude-opus-5-5"
      harness: "claude-code"
      at: 2026-11-27T20:13:19Z
      mode: "update"
      note: "Apply review: required SDK env for acceptance, kansoku-js reuse boundary, size budgets"
    - model: "gpt-6.2-sol"
      harness: "codex-cli"
      at: 2026-11-28T19:42:26Z
      mode: "implement"
      note: "Implement the Node adapter against the accepted ingest contract"
---

# Instrument MCP servers with the Kansoku TypeScript SDK

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture


An MCP server author can instrument a real TypeScript server, invoke a tool and flush valid Kansoku events through a write key. The producer handles latency, failures, session attribution and retries. A tool still returns its original response when Kansoku is unavailable.


## Progress


- [x] 2026-11-28 — Packed ESM Node smoke, real SDK wire parity against the local receiver, and canonical observations from the packaged Kansoku writer passed.
- [x] The adapter, sample server and delivery checks pass over stdio and Streamable HTTP, including errors and unlinked calls.


## Surprises & Discoveries

2026-11-28 — The full SDK-required run passed 712 source examples before the
native query-pool script timed out rebuilding the same test executable under
different Cabal flags. Packaged acceptance now passes its prebuilt test
executable to the native recovery and limits scenarios.
[FRIC-45](../friction-log/45-packaged-acceptance-rebuilds-its-native-recovery-tests-inside-the-timeout.md)




## Decision Log


2026-11-26 — Add a Node-only entry in a separate package. The existing browser packages have browser identity, delivery and published size contracts. Reuse transport-neutral code where it satisfies server semantics. Choose the official TypeScript v2 SDK as the first tested consumer.


## Outcomes & Retrospective

The producer pins the accepted catalog at `b71eaf91d684dddbd38e2f0a863454d52a5ef940`. The focused packaged-service scenario verified two linked calls per transport, one failure on each, discovery, two unknown requests and one canonical call after retrying an acknowledged commit with identical bytes. Its private evidence is in `.dev/acceptance/cohort-bqcfsmt6`. Seven focused TypeScript tests covered terminal dispatch, concurrent sessions, reconnection, stateless attribution, partial acknowledgement, Retry-After, backpressure, and shutdown. The final SDK checkout was
`6d01fc1f6f6c031b4993d620acbf0a2176501dba`. At that revision, `nix develop -c just ci`
passed, including native Node protocol tests, the packed ESM smoke, browser bundle size and
SSR. The SDK-required packaged service run `run-mb1p7juz` passed with all MCP and browser
scenarios enabled. FRIC-45 is resolved by reusing the already-built native test executable.



## Context and Orientation


The hard prerequisite is the completed [event contract](77-accept-and-publish-the-mcp-analytics-event-contract.md), including a committed contract pin and real acceptance fixture. Kansoku accepts an event or batch at /v1/events and /v1/batch, authenticates the account, and deduplicates identical immutable events. In the TypeScript repository the contract sync reads committed server objects, and the browser packages already test retry and package behavior. Work in [the TypeScript project](mori://shinzui/kansoku-ts). Its source-file handles are pending. The project-relative starting points are `scripts/sync-contracts.ts`, `contracts/`, `packages/kansoku-js/`, `scripts/build.ts`, the root `package.json` and `justfile`. In `packages/kansoku-js/src/`, `retry.ts` already implements the delivery rules this adapter needs. It honours integer-second `Retry-After` on 429, splits a batch on 413, treats 400, 401, 403 and 404 as permanent, checks a 202 acknowledgement index by index, and backs off with jitter up to 30 seconds. Reuse it. Do not reuse `envelope.ts`, which sets `source: "web"` (line 44) and has browser identity. `types.ts` exposes only `sourceService`. `examples/` is already a workspace containing `react-vite` and `vanilla-vite`. `scripts/check-size.ts` enforces gzip budgets for the browser packages. Leave the Node package out of those browser budgets, or give it a separate budget, and record which you chose. `bun scripts/sync-contracts.ts` takes `--from` (default `../kansoku`) and `--ref`, which can be a branch or a commit. It reads `docs/api/openapi.json` and `docs/contracts/events.json` at that commit. Follow [the pinned contract decision](mori://shinzui/kansoku-ts/okf/adrs/concepts/ADR-1), amend [the two-browser-package boundary](mori://shinzui/kansoku-ts/okf/adrs/concepts/ADR-6) for the new producer and preserve the service's [immutable ingest rules](../adr/0001-sdk-grade-ingest-contract-boundaries.md).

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

Extend the owned packaged-service harness in Kansoku by following `scripts/sdk_protocol_acceptance.py`. That module already runs `bun run scripts/protocol-live.ts` with the SDK checkout as its working directory. The runner calls SDK checks only when `KANSOKU_SDK_PROJECT` names the SDK checkout (`scripts/acceptance.py` lines 204–211), and it skips them silently otherwise. Beside the existing trait and beacon guards, add a guard that raises when the configured SDK lacks the MCP sample probe. Add the case to the MCP scenario registration that [the event-contract plan](77-accept-and-publish-the-mcp-analytics-event-contract.md) introduced. The read plan edits that file in parallel, so rebase onto it if it has landed. Run from the server checkout:

```bash
KANSOKU_SDK_PROJECT="$(mori path mori://shinzui/kansoku-ts)" KANSOKU_REQUIRE_SDK=1 nix develop -c just acceptance
```

A run without these variables is not acceptance evidence for this child.


## Validation and Acceptance


Over both transports, invoke a registered tool successfully, return isError, and invoke an unknown tool. Assert two completed calls, one failed outcome and one unknown observation. An input-required result followed by a successful completing invocation yields one call. Compare instrumented and plain return values, thrown errors and listed schemas. Exercise concurrent connection-local request IDs, absent session and model metadata, a reconnect, and a registered tool that returns immediately while telemetry delivery is paused. Two simultaneous sessions cannot exchange metadata. Read captured bodies and recorded diagnostics for planted sentinels.

Exercise partial batch rejection, timeout after server commit, 429, full buffer and shutdown with an unavailable collector. Resend an immutable event and observe one eligible canonical row. Use a real service and the public schema catalog at least once. The package check imports the packed Node artifact and confirms browser entry points, SSR behavior and budgets. Record the exact SDK, protocol revisions, transports and any unobservable lifecycle states in the package README. [Owned acceptance](../adr/0010-owned-executable-acceptance-environments.md)


## Idempotence and Recovery


Make close safe to call twice. Tear down only listeners and process resources the integration owns. Keep event IDs stable through transport retries, with separate IDs for new executions. Run fixtures against fresh disposable accounts. The host can disable the wrapper or its telemetry client immediately without changing the tool registry.


## Interfaces and Dependencies


The package and executable sample belong to [the TypeScript project](mori://shinzui/kansoku-ts). New package handle: `mori://shinzui/kansoku-ts/packages/kansoku-mcp`. The dashboard's final proof consumes the sample as a black box. Analytics reads are independent of this adapter. The dashboard's final proof treats a tool-returned `isError` result without an exception as a failure with no `errorKind`. Keep that behavior and document it in the README. When recording commits outside Kansoku, identify this child as `mori://shinzui/kansoku/plans/78-instrument-mcp-servers-with-the-kansoku-typescript-sdk` and its parent as `mori://shinzui/kansoku/masterplans/9-add-first-class-mcp-analytics-to-kansoku`.

Revision 2026-11-27: The pre-implementation review added the required SDK environment for Kansoku acceptance and named the reusable and non-reusable kansoku-js modules. It also noted the existing examples workspace and size budgets.
