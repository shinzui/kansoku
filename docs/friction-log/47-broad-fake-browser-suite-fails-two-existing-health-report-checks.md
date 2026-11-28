---
type: Friction Entry
title: "Broad fake-browser suite fails two existing Health report checks"
description: "Two Health assertions require an isolated baseline rerun to establish the scope of the failure."
generated:
  by: "codex-cli/gpt-6.2-sol"
  at: "2026-11-28T20:40:18Z"
frictionId: FRIC-47
status: "accepted"
impact: detour
kind: tooling
origin: "mori://shinzui/kansoku"
affects: "mori://shinzui/kansoku-ui"
plan: "docs/plans/80-explore-mcp-analytics-in-the-kansoku-dashboard.md"
workaround: "Compare the two cases against the unchanged baseline and run the new MCP cases against both the fake service and production."
resolution: "Record the two verified baseline failures. The MCP branch passes its focused fake and production browser coverage."
amended:
  - by: "codex-cli/gpt-6.2-sol"
    at: "2026-11-28T20:40:21Z"
    change: "Reproduced both failures on the pre-feature dashboard with fresh listeners and dependencies."
---
# Broad fake-browser suite fails two existing Health report checks

## Attempted

Run nix develop -c bun run test:e2e in the dashboard workspace.

## Encountered

The Health custom-date test did not find its From input after reload, and the Health error report could not find a /pricing ranked row. Both failed at the same assertions in the unmodified b3f4560 dashboard worktree with independent fake and web listeners.

```text
reports/health-partial.spec.ts:102 waited for From (UTC). reports/health.spec.ts:81 waited for /pricing.
```

## Workaround

Compare the two cases against the unchanged baseline and run the new MCP cases against both the fake service and production.
