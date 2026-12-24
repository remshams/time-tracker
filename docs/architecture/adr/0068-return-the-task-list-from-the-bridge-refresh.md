# 0068: return the task list from the bridge refresh

## Status

Proposed

## Date

2026-12-24

## Context

[ADR 0018](0018-compose-resource-state-in-client-workflows.md) gave the C bridge separate exports for tasks, tracking and the report, next to refreshes that answered only with a status. Projects later got an export of their own. Both desktop apps refreshed first and then collected each kind of data they needed with one call.

That split allowed a state that never made sense: a refresh that succeeded, followed by an export that answered null because nothing was loaded. Each client needed code for it. No client collected data without a refresh before it.

## Decision

- `tt_bridge_refresh_resources` returns the task list it read: every task, every project and the running worklog, or null while nothing runs. `tt_bridge_refresh_totals` returns the same task list and the report.
- The bridge has no exports that return its cached task list or report.
- The Rust clients keep their separate task and tracking observations. The bridge builds its answer from them.
- tt-desktop still refreshes the task list and the totals with two calls, so it keeps the task list when only the report fails.

## Consequences

A client makes one call and decodes one answer. A successful refresh always carries data.

A client can't ask the bridge again for data it already read. It keeps the last answer itself, as both apps do.

Tests that check what the bridge holds in memory after a failed request can't use the C interface for it, so they live inside `tracker-bridge`.
