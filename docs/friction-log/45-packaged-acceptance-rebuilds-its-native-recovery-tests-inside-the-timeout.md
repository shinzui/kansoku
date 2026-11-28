---
type: Friction Entry
title: "Packaged acceptance rebuilds its native recovery tests inside the timeout"
description: "The native recovery scenario reconfigures and compiles the Cabal graph after the packaged gate has already built and run those tests."
generated:
  by: "codex-cli/gpt-6.2-sol"
  at: "2026-11-28T20:07:57Z"
frictionId: FRIC-45
status: "resolved"
impact: detour
kind: tooling
origin: "mori://shinzui/kansoku"
affects: "mori://shinzui/kansoku"
plan: "docs/plans/78-instrument-mcp-servers-with-the-kansoku-typescript-sdk.md"
workaround: "Pass the already validated test executable to native recovery and query limits from packaged acceptance. Retain their owned databases and standalone build paths."
resolution: "Required acceptance passes the already-built executable into the native recovery and limits scenarios."
amended:
  - by: "codex-cli/gpt-6.2-sol"
    at: "2026-11-28T20:36:23Z"
    change: "The SDK-required packaged run passed native recovery, native limits and the complete service and SDK gates."
---
# Packaged acceptance rebuilds its native recovery tests inside the timeout

## Attempted

Run the SDK-required packaged acceptance on the candidate from a fresh qualification worktree.

## Encountered

After the main Hspec suite passed 712 examples, native-query-pool.py invoked Cabal with different compiler flags. Nested compilation consumed the 120-second recovery scenario deadline before the SDK probe ran.

```text
subprocess.TimeoutExpired: Command '['python3', 'scripts/native-query-pool.py']' timed out after 120 seconds
```

## Workaround

Pass the already validated test executable to native recovery and query limits from packaged acceptance. Retain their owned databases and standalone build paths.
