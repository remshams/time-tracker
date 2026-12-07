# 0048: let the server refuse stale writes instead of a bridge write gate

## Status

Accepted. Supersedes the write gate in [ADR 0018](0018-compose-resource-state-in-client-workflows.md), [ADR 0029](0029-send-native-requests-directly.md), [ADR 0031](0031-remove-server-revisions-from-writes-and-reads.md) and [ADR 0047](0047-keep-a-daily-note-per-task-and-local-date.md).

## Date

2026-12-07

## Context

`tracker-bridge` kept a `requires_refresh` flag on remote connections. It was set when a connection opened, after a failed refresh, after any failed remote write and after an unreachable server or an invalid response. While it was set, the bridge refused task create, rename, archive, restore, bulk archive and the tracking writes with "Refresh server state before changing tracker state", and every error reply carried `requiresRefresh`. Worklog writes and daily note saves skipped the gate and relied on the server's checks.

[ADR 0029](0029-send-native-requests-directly.md) already moved the native clients to "the server checks, clients don't guard". Most gated writes send the values the user reviewed: the expected task name or the expected active worklog. The server compares them in the same transaction as the write and refuses a stale one. The gate added a second, client-side check on top.

The gate also grew with each feature. The daily notes work spent five commits (3621a16e, b2a168b4, 7a4852be, 07a17119, 717d8af5) deciding which note results set or clear it. The same pattern shows up elsewhere: agents add or extend client-side guards for rare cases with several devices, which [AGENTS.md](../../../AGENTS.md#project-context) asks us not to optimize for.

## Decision

- The bridge keeps no state that decides whether a write may be sent. Every write goes to the server, and the server refuses it when the reviewed values no longer match.
- Error replies carry `error`, `kind` and `uncertain`. `requiresRefresh` is gone from the bridge, the Swift package, the macOS app and `tt-desktop`.
- `uncertain` stays: a write whose request may have reached the server still reports "Could not confirm the change".
- The clients keep reloading after every write, failed or not. The macOS app marks the connection stale when a read reports `unavailable` or `protocol`.
- Task create, restore, resume and bulk archive carry no expected values. A retry after a timeout can create a duplicate task or start tracking that another device stopped, and bulk archive archives the tasks the server finds inactive when it runs, which can differ from the preview. The single user can fix that by hand, so no guard is added for it.
- `tracker-remote` no longer keeps the connection failure unchanged across daily note requests. That rule only served the gate, and the TUI, the only reader of that failure, doesn't use notes.
- `tracker-bridge/tests/remote_bridge.rs` checks that after an unreachable server, the next rename reaches the server without a refresh and the server refuses it with a conflict because its reviewed name is stale. Create and start then succeed.

## Consequences

The bridge loses its gate state and the error JSON loses a field. Both apps link the bridge, so client and bridge always change together and no protocol or server change is needed.

A write sent right after an outage now reaches the server instead of failing in the bridge. The macOS app still disables its write controls while the connection is stale; that is a display state, not a check on the request. When the reviewed values are stale, the user sees the server's conflict message instead of the refresh message, and the reload that follows every failed write shows the current state.

Before, a failed refresh or report read, a local task conflict and, while the gate was set, any failed history or preview read asked for a refresh, and the macOS app marked the connection stale for each of them. Now only `unavailable` and `protocol` failures do. A conflict on a read is rare, and the next poll or write reloads anyway.

New client-side write guards need an ADR that explains why the server can't check the case.
