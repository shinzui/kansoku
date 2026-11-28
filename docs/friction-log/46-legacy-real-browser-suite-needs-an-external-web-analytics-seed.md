---
type: Friction Entry
title: "Legacy real-browser suite needs an external web analytics seed"
description: "The shared serial browser suite stops on the Health panel when a new account contains only MCP observations."
generated:
  by: "codex-cli/gpt-6.2-sol"
  at: "2026-11-28T20:40:16Z"
frictionId: FRIC-46
status: "accepted"
impact: detour
kind: tooling
origin: "mori://shinzui/kansoku"
affects: "mori://shinzui/kansoku-ui"
plan: "docs/plans/80-explore-mcp-analytics-in-the-kansoku-dashboard.md"
workaround: "Run the MCP browser scenario against the owned production stack and verify the public API independently."
resolution: "Use the owned MCP production scenario as the feature gate. The historical session suite needs its own web, cohort and experiment fixture."
amended:
  - by: "codex-cli/gpt-6.2-sol"
    at: "2026-11-28T20:40:20Z"
    change: "Verified the existing missing-seed condition and separated the recorded coverage."
---
# Legacy real-browser suite needs an external web analytics seed

## Attempted

Run the real Playwright configuration through the owned dashboard driver with the legacy browser session enabled.

## Encountered

The MCP scenario passed. The separate serial session passed three cases and timed out waiting for the LCP tile in Health. Forty-one cases did not run. The missing fixture is already recorded at mori://shinzui/kansoku-ui/okf/friction-log/concepts/FRIC-11.

```text
session.spec.ts:101:1 waited for report-tile-vital-lcp until the 180000 ms deadline.
```

## Workaround

Run the MCP browser scenario against the owned production stack and verify the public API independently.
