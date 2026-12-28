# 0053: record read failures on the connection store

## Status

Proposed. It supersedes [ADR 0033](0033-report-bulk-archive-preview-failures-through-a-closure.md), and partially supersedes the clauses of ADR 0030, ADR 0035, ADR 0037, ADR 0038 and ADR 0039 listed under [Superseded clauses](#superseded-clauses). All other decisions in those records remain accepted.

Partially superseded by [ADR 0054](0054-keep-shared-state-in-one-owning-store.md) for the catalog's `selectionChanged` closure; all other decisions remain accepted.

Partially superseded by [ADR 0072](0072-send-the-refresh-request-from-tracker-sync.md) for `DailyTotalsStore` handing back the task list; all other decisions remain accepted.

## Date

2026-12-10

## Context

Four package stores send reads that can show the tracker is gone: the history pages, the day overview, today's report and the bulk archive preview. A failed read that is unavailable marks the connection stale and makes sure that a poll follows, which recovers the connection. A failed read from a server that speaks another protocol marks the connection stale and blocked, and no poll follows, because polling can't fix the mismatch.

[ADR 0033](0033-report-bulk-archive-preview-failures-through-a-closure.md) gave `BulkTaskArchivingStore` a `recordPreviewFailure` closure that pointed at `TrackerSync.recordReadFailure(_:)`. The history, the overview and today's totals later got the same closure as a late-bound property. All four closures did the same thing: ask `ConnectionStore` whether the failure needs recovery, record it there, and schedule the poll.

The history, the overview and today's totals already hold `ConnectionStore`. `BulkTaskArchivingStore` dropped it when [ADR 0055](0055-let-the-presentation-gate-decide-whether-a-dialog-can-open.md) moved dialog availability into `PresentationGate`.

## Decision

`ConnectionStore.recordReadFailure(_:)` records a read failure. It keeps the check for failures that need recovery and passes those to `ConnectionStore.recordFailure(_:)`. The stores call it directly and no longer take a closure for it. `BulkTaskArchivingStore` takes `ConnectionStore` again for this call only; whether a dialog can open still comes from the gate.

`recordFailure(_:)` marks the connection failed and then calls one closure, `connectionFailed`, which `TrackerFeatures` points at `TrackerSync.connectionFailed()`. That method marks today's totals as cached, whichever request noticed the failure, and schedules a poll unless one is already waiting. For a protocol failure, `recordFailure(_:)` also sets `protocolBlocked`, so `connectionFailed()` cancels the pending poll and schedules none. A failed task list goes through `recordFailure(_:)` too, so `TrackerSync` no longer pairs the two calls itself. `TrackerSync` counts the polls that got no task list, and only they lengthen the backoff. A failed history page or Retry in an outage would otherwise delay the recovery to a minute after the server is back.

This record replaces ADR 0033's decision. With it, `TaskCreationStore` is again the one dialog store with a second closure, as [ADR 0032](0032-move-the-dialogs-into-feature-stores.md) said before ADR 0033 changed that clause.

### Superseded clauses

This record replaces these clauses:

- [ADR 0030](0030-replace-the-session-with-feature-stores.md), "Who writes the stores", as amended by ADR 0035: "The store reports it through a closure that `TrackerFeatures` wires to `TrackerSync`. The history store still doesn't call the connection store." The history store records the failure on `ConnectionStore`, which it already holds.
- [ADR 0035](0035-put-user-actions-on-feature-stores.md), "`TrackerSync` keeps the orchestration", as amended by [ADR 0039](0039-let-the-stores-keep-their-own-values-current.md): "`TrackerSync` keeps loading, failure recovery and polling." `TrackerSync` keeps loading and polling. `ConnectionStore` records connection failures and asks `TrackerSync` for the recovery poll.
- [ADR 0037](0037-let-daily-totals-load-and-roll-over-in-their-store.md), "Decision", as amended by ADR 0039: "The store hands back the list, read failures and the refresh". The store hands back the list and the refresh, and records read failures on `ConnectionStore`.
- ADR 0037, "Decision": the `acceptTaskList(reportRequested:)` method. A task list no longer changes the status of the totals. `TrackerSync.connectionFailed()` marks them as cached when the connection fails, so the parameter is gone.
- [ADR 0038](0038-move-the-remaining-feature-rules-out-of-tracker-sync.md), "Connection recovery rule", as amended by ADR 0039: "`ConnectionStore.requiresRecovery(after:)` decides which read failures mark the connection as failed." and "`TrackerSync` records the failure and schedules polling." `ConnectionStore.recordReadFailure(_:)` decides which read failures mark the connection as failed, records them and schedules polling through the closure that `TrackerFeatures` points at `TrackerSync`.
- ADR 0038, "What stays in TrackerSync": "`TrackerSync` keeps … recording connection failures". `TrackerSync` reports failed task lists to `ConnectionStore`, which records them and the read failures.
- ADR 0038, "Showing a created task", and its clause on ADR 0035 under "Superseded clauses": "the catalog's existing `reloadHistory` closure". The catalog reports each tab or selection change through one `selectionChanged` closure, which `TrackerFeatures` points at the history reload and the day overview. The same change dropped the catalog's second closure for the overview, so this record names the clause that still mentions the old one.

## Consequences

- The recovery rule and the recorded failure live next to the connection state they change. `TrackerSync` reports failed task lists to `ConnectionStore` and schedules the polls.
- `ConnectionStore` has one more closure to `TrackerSync`, next to `switchConnection` and `refreshTaskList`, and four closures go away.
- A new store that reads in the background records its failures through the connection store it already holds.
- `Features/BulkTaskArchiving` depends on `Features/Connection` again, next to `Features/Presentation`.
