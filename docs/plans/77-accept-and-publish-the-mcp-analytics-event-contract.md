---
id: 77
slug: accept-and-publish-the-mcp-analytics-event-contract
title: "Accept and publish the MCP analytics event contract"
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
      note: "Claims verified; omits image migration-list checks and adr-check"
  revisions:
    - model: "claude-opus-5-5"
      harness: "claude-code"
      at: 2026-11-27T20:13:19Z
      mode: "update"
      note: "Apply review: image migration lists, ADR handle and adr-check, acceptance registration ownership"
    - model: "gpt-6.2-sol"
      harness: "codex-cli"
      at: 2026-11-28T18:52:55Z
      mode: "implement"
      note: "Implement the governed wire contract and first-acceptance eligibility"
---

# Accept and publish the MCP analytics event contract

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture


A server owner can submit a completed Model Context Protocol (MCP) tool call to the existing event endpoint and verify its accepted, replay-safe row. A producer can discover the v1 fields from the public catalog or copy a tested HTTP or Haskell example. The row carries enough metadata to measure a call without retaining what the agent sent or what the tool returned.


## Progress


- [x] 2026-11-28 — The owned direct stack accepted the shared HTTP fixture, accepted valid siblings in a mixed batch and beacon, and served catalog v6 matching the generated artifact.
- [x] 2026-11-28 — The packaged writer and owned migration scenarios verified first-acceptance eligibility, delayed v2 delivery, historical projection, erasure, and the appended schema on both deployment topologies.


## Surprises & Discoveries

2026-11-28 — The public user history and generic metrics both consume canonical properties. The canonical view masks string and typed JSON properties for historical rows with MCP names. Session queries also mask pre-existing raw web attribution for those names. The embedding SQL validator required listing the canonical columns explicitly in their established order. [FRIC-43](../friction-log/43-clickhouse-migration-envelope-rejects-the-select-replace-transformer.md)




2026-11-28 — The replicated harness used an old populated-upgrade path that omitted the required recovery set. It now produces real fenced backups through the shared producer, applies the appended MCP migration after diagnostic repair, and inspects the eligibility column on both replicas. [FRIC-44](../friction-log/44-replicated-migration-fixture-omits-required-recovery-sets.md)


## Decision Log


2026-11-26 — Reserve the five names below. The current registry accepts arbitrary event names. Stamp eligibility on first acceptance so an old payload that happens to look valid cannot become a newly governed observation.


## Outcomes & Retrospective

The focused scenario passed against the qualified direct ClickHouse candidate. It observed one eligible canonical fact after redelivery and verified that delayed v2 messages and historical rows stay outside MCP reads. The same run checked account stamping, rejection privacy, user history, web sessions and replay after erasure. Its private evidence is in `.dev/acceptance/cohort-uzcl98pd`. The repository check passed with 567 deterministic core examples, including the catalog compatibility and queue version cases, plus generated-contract, profile and telemetry validation. The packaged direct ClickHouse gate passed 35 cases with zero failures or skips. Its evidence is in `.dev/acceptance/ch-migrations-q2lcpgd1`. The focused MCP scenario also passed against the packaged server. Its evidence is in `.dev/acceptance/cohort-8h3jl4z5`. The two-replica gate passed the 15 native cases and the packaged full and hyphenated-cluster cases. Native full checks ran 85 query and metrics examples. The full packaged service runner passed, including its required MCP roundtrip and administrative regression cases. Its sanitized evidence is in `.dev/acceptance/run-kpbbo0yd/sanitized`.

FRIC-43 was accepted. Listing the canonical columns explicitly fits the existing migration safety policy and preserves their positions. FRIC-44 was resolved by adopting the shared recovery-set producer for the replicated upgrade.

```bash
nix develop -c python3 scripts/generate_clickhouse_schema_expectation.py
nix develop -c python3 scripts/mcp_analytics_acceptance.py
```



## Context and Orientation


Start at `kansoku-api/src/Kansoku/Event/{Types,Registry,Validation,Contract}.hs`. The registry describes property types and versions. Validation currently permits extra properties. `kansoku-core/src/Kansoku/Ingest/Service.hs` stamps account and receipt time before validation, and `Acceptance.hs` checks an account/event-ID ledger before validating a new fact. The private `QueuedEvent.hs` carries enrichment and trait eligibility. `kansoku-core/src/Kansoku/ClickHouse/EventRow.hs` writes typed rows. The quarantine path receives original rejected objects. Extend these boundaries specifically for MCP names. [Ingest contract](../adr/0001-sdk-grade-ingest-contract-boundaries.md) · [Schema publication](../adr/0007-versioned-event-schema-governance-and-publication.md) · [Eligibility precedent](../adr/0016-governed-current-user-traits-and-replay-safe-erasure.md) · [Explicit migrations](../adr/0022-explicit-clickhouse-migrations-and-persistent-administrative-sessions.md)

MCP servers expose named operations to clients. A call completes once. A later independent attempt has its own event ID. A transport retry resends the same fact. Discovery, an unavailable tool and an explicitly reported product gap have independent meanings. [MCP tools](https://modelcontextprotocol.io/specification/2026-07-28/server/tools) · [PostHog dispatcher reference](https://posthog.com/docs/mcp-analytics/installation/other-languages)


## Plan of Work


**Milestone 1. Publish and enforce the wire contract.** Declare v1 for `mcp_tool_call`, `mcp_initialize`, `mcp_tools_list`, `mcp_unknown_tool` and `mcp_missing_capability`. All use top-level `source="agent"`, `sourceService` (operator-assigned server key), UUID event ID, UTC start time in `occurredAt`, required wire `receivedAt`, and empty `context`. Optional `sessionId` is a producer-issued analytics UUID, shared only across a known session. Optional `userId` is the application's governed identifier. Honor the usual account stamping and optional delivery timestamp. Disallow unrelated envelope data for this family, including unknown top-level extensions, URLs, identifiers, anonymous IDs and request bodies. Check the original key set before a permissive JSON decoder can discard it. Accept the normal encoder's absent/null optional envelope representation consistently with the published examples.

Common optional properties are `clientName`, `clientVersion`, `serverVersion`, `protocolVersion` and `model`. Labels, including the server key, use 1–128 case-sensitive ASCII letters, digits, dot, underscore or hyphen. Omit unrecognized labels at the producer. All properties form a closed set per event. A tool call requires registered `toolName`, numeric `durationMs` (finite, 0 through 86,400,000 inclusive) and `outcome` in success, tool_error, protocol_error, cancelled. A failed call may include one `errorKind` from validation, permission, timeout, rate_limited, cancelled, internal, other. Optional `intentTag` is a producer-mapped category, never an agent sentence. Successful calls omit errorKind. A list response may include nonnegative integer `toolCount` up to 65,535 for that response page. Initialize and unknown-tool observations take only common fields. Missing-capability observations require `capabilityTag` from the producer's configured categories, including the fallback other. Unknown-tool observations omit the attempted name. Unknown, pending and input-required outcomes contribute no completed call.

Extend the public catalog so producers can discover closed properties, label constraints, numeric bounds and enum values. Document envelope and conditional rules in the guide. Version the catalog shape if it gains metadata and verify the previous catalog still decodes. Keep previously published event versions and extra-property behavior for unrelated names. Generate the catalog and affected OpenAPI schemas. Edit `docs/guides/send-events.md` and `docs/guides/haskell-sdk.md`. Use the existing Haskell `track` with a `baseEvent` of source `Agent` and a stable ID; the convenience builder currently sets `Service`. Add the example below as a shared fixture with fixed UUIDs and dates, plus distinct discovery and failure examples. In tests set fixture timestamps to an owned retained UTC interval.

```json
{
  "eventId": "488db263-b0db-41bd-8395-d8f315b18a40",
  "eventName": "mcp_tool_call",
  "schemaVersion": 1,
  "source": "agent",
  "sourceService": "docs",
  "occurredAt": "2026-11-26T12:00:00Z",
  "receivedAt": "2026-11-26T12:00:00Z",
  "sessionId": "ecbf02da-2465-4034-bd1a-f5012e12df12",
  "context": {},
  "properties": {"toolName": "search", "durationMs": 100, "outcome": "success"}
}
```

**Milestone 2. Carry eligibility through persistence.** Set a private MCP eligibility bit at first acceptance. Version the queue envelope, decode naked and v1/v2 messages with the bit false, preserve existing trait behavior and recheck the MCP flag against the typed fact at write time. Inspect the PostgreSQL queue disposition functions in `kansoku-core/src/Kansoku/Migrations.hs` for queue-version-specific erasure handling. Change released definitions only through an appended migration. Extend raw rows and the internal canonical projection with a default-false `mcp_analytics_valid` column. Update both manifests under `kansoku-server/migrations/`, embedded expectations and native assertions. Preserve stable reader projection order. Replayed legacy events retain their earlier disposition. There is no historical backfill.

In `Kansoku.Ingest.Quarantine` retain reason codes and size only, or skip the diagnostic row, for these five names. Keep submitted property keys and values out of rejection text, telemetry and diagnostic payloads. Exercise normal, batch and beacon validation through their shared service. Document how to drain or coordinate old writers before enabling v3 queue production, apply explicit storage migrations first and enable instrumented producers last. Record the durable boundary in a new ADR in `docs/adr/`. That directory is a profile-governed bundle, so allocate the next handle and run `just adr-check`. The ADR covers the reserved names, first-acceptance eligibility, queue envelope v3, the quarantine and privacy rules, and historical property suppression. [Serve MCP tool quality and session analytics](79-serve-mcp-tool-quality-and-session-analytics.md) later amends it with read populations.

The image checks hard-code migration lists. When you append the PostgreSQL disposition migration and the ClickHouse steps, update the expected PostgreSQL suffix in `nix/kansoku-image.nix` and `CURRENT_POSTGRES_SUFFIX` in `scripts/check_image_plans.py`. Update the migration-prefix comparison in `scripts/check_container_image.py` in the same commit. Commits b30ccb4 and 8607e56 show the pattern.

Check other catalog-driven public projections at declaration time. In `kansoku-core/src/Kansoku/Users/History.hs`, a newly declared scalar can become visible on an old ad hoc event with the same name and version. Suppress MCP properties on historical rows lacking the private marker. Exercise that case with a legacy string containing a sentinel and verify that the corresponding public history response omits it. Keep ordinary historical event counts available under their existing semantics.


## Concrete Steps


From the Kansoku root, use the development shell. After updating source, regenerate both artifacts and use the repository-owned database fixtures. Register the MCP scenarios in `scripts/acceptance.py` so the last command executes them and a skipped run fails in required mode. Later children add their own cases to this registration.

```bash
nix develop -c just contracts
nix develop -c just openapi
nix develop -c just check
nix develop -c just adr-check
nix develop -c just ch-migrations-acceptance
nix develop -c just ch-migrations-replicated
nix develop -c just acceptance
```


## Validation and Acceptance


A write key sends the example to POST /v1/events and receives 202. The batch route accepts the good row and reports a zero-based rejection index for a negative duration, an argument object or an extra context field. GET /v1/schemas matches the committed artifact. On a pristine owned stack, resend the original JSON and force writer redelivery. Query the internal canonical source and observe one eligible row. A changed immutable payload with the same ID is rejected. A legacy raw row and a delayed v2 queue message with the same shape remain ineligible. A producer-supplied eligibility flag cannot create an eligible fact.

With quarantine enabled, place a unique sentinel in a forbidden field. Check responses, rejection storage, queue, ClickHouse and captured application logs for its absence. Exercise a spoofed account, a non-MCP permissive event, a legacy identify and a web session as controls. Remove or expire an identified fixture through the existing administrative workflow and verify replay cannot reintroduce it. Run topology-specific migration assertions against owned fixtures. [Tenancy](../adr/0003-api-key-authentication-and-account-scoped-analytics.md) · [Web sessions](../adr/0013-whole-retained-replay-safe-web-sessions.md) · [Owned fixtures](../adr/0010-owned-executable-acceptance-environments.md)


## Idempotence and Recovery


Use the immutable ledger and the writer's existing redelivery. Give independent sample runs fresh fixture accounts or IDs. If migration verification fails, keep producers disabled, resume the explicit migration on the same owned fixture and recheck both layouts. A binary that only understands v2 cannot consume queued v3 messages. Drain them with the compatible writer before rolling a writer back. Do not erase accepted facts to retry setup.


## Interfaces and Dependencies


This child is ready immediately. Its handoff is a committed catalog revision, a sample accepted through public HTTP, an eligible canonical row, and a documented producer contract. Preserve the current public Haskell API for existing event producers. `analytics.events_canonical.mcp_analytics_valid` and the five exact v1 event names identify the read population. This child also owns the MCP scenario registration in `scripts/acceptance.py`, which the producer and read children extend in parallel. [The live-activity writer plan](74-publish-best-effort-activity-hints-without-delaying-writes.md) also edits `kansoku-core/src/Kansoku/Writer/`. It shares no interface with this plan, so whichever lands second rebases.

Revision 2026-11-27: Added the image migration-list updates, the ADR handle and check, and ownership of the acceptance registration after the pre-implementation review.
