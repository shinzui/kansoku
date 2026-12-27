---
type: Friction Entry
title: "No disposable operator installation or qualified release pair for rollout tests"
description: "Live deployment qualification needs dedicated managed routing, isolated stores and immutable release builds that the current local fixtures do not supply."
generated:
  by: "codex-cli/gpt-6.3-astra"
  at: "2026-12-27T20:24:12Z"
frictionId: FRIC-49
status: logged
impact: blocked
kind: environment
origin: "mori://shinzui/kansoku"
affects: "mori://tan/tan-app-infrastructure/packages/kansoku"
plan: "docs/plans/81-support-multiple-kansoku-server-pods.md"
---
# No disposable operator installation or qualified release pair for rollout tests

## Attempted

Checked .dev/acceptance/rollout/{direct,replicated}.json and kubectl config get-contexts -o name before the Plan 81 operator recipes.

## Encountered

Neither descriptor exists. The available contexts do not identify a dedicated owned qualification cluster. Existing Atomic database allocation is restricted to staging by the shared tenant library.
