---
type: Friction Entry
title: "Backup authorization was unavailable on the release host"
description: "The operator could inspect backup status but could not request a new backup through the provider API."
generated:
  by: "codex-cli/gpt-6.3-astra"
  at: "2026-12-27T22:07:42Z"
frictionId: FRIC-50
status: "resolved"
impact: blocked
kind: environment
origin: "mori://shinzui/kansoku"
affects: "https://docs.altinity.com/altinitycloud/administratorguide/acm-api-quickstart/"
plan: "docs/plans/81-support-multiple-kansoku-server-pods.md"
workaround: "The owner authorized a one-release exception. Wait for the next hourly backup and verify its successful completion in system.backup_actions before initiating deployment. Confirm API access before future changes."
resolution: "The operator corrected the API allowlist and verified access to the target and the matching backup listing."
amended:
  - by: "codex-cli/gpt-6.3-astra"
    at: "2026-12-27T22:25:05Z"
    change: "The same header now passes read-only checks after the allowlist correction."
---
# Backup authorization was unavailable on the release host

## Attempted

Verify the migration target using the documented ACM cluster lookup before requesting a backup.

## Encountered

The operator lacked a usable ACM header. Retesting with the replacement header failed at the read-only lookup.

```text
HTTP 401
```

## Workaround

The owner authorized a one-release exception. Wait for the next hourly backup and verify its successful completion in system.backup_actions before initiating deployment. Confirm API access before future changes.
