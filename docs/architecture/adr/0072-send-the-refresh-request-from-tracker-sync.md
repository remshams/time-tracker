# 0072: send the refresh request from TrackerSync

## Status

Proposed. It partially supersedes these records:

- [ADR 0037](0037-let-daily-totals-load-and-roll-over-in-their-store.md) for `DailyTotalsStore` holding the report client, sending the request and handing the task list back through a closure.
- [ADR 0050](0050-drop-superseded-replies-through-one-helper-per-client.md) for `DailyTotalsStore` running today's report through `LatestRequest`.
- [ADR 0053](0053-record-read-failures-on-the-connection-store.md) for `DailyTotalsStore` handing back the task list.

## Date

2026-12-28

## Context

One request returns the task list and today's report together. Since ADR 0037, `DailyTotalsStore` sent it, kept the totals and handed the task list back to `TrackerSync` through the `acceptReportedTaskList` closure, and `TrackerSync` informed all stores.

A store for daily totals therefore fetched the task list of the whole app, and a reader who followed a refresh through `TrackerSync` lost it at the closure.

ADR 0037 moved the request into the store because `TrackerSync` called the store's `begin`, `validate`, `accept` and `fail` in order and so knew the rules for a report.

## Decision

`TrackerSync` holds the report client and sends the request. It calls `DailyTotalsStore` twice:

- `begin()` before the request returns the day and the cutoff to request, and shows the loading status before the first report.
- `finish(_:requested:)` after it takes in the reply or the failure. The store validates the report, keeps the totals or records the failure, and returns the task list of a valid report. `TrackerSync` hands that list to all stores.

The rules for the day, the validation and the display of a failure stay in the store, as ADR 0037 decided. `TrackerSync` doesn't know why a reply was refused.

`TrackerSync` also drops a reply that a connection change superseded, through its own `LatestRequest`, because it runs the connection change.

### Rejected alternatives

- **One call that takes the request as a closure.** `DailyTotalsStore.load(sending:)` would save the second call, but the store would still run the request, only less visibly.
- **Two requests, one for the task list and one for the report.** Each class would load only its own data, but every poll would send two requests, and the two answers could disagree.

## Consequences

`TrackerSync.reloadTaskList()` shows the whole refresh in one class. `DailyTotalsStore` no longer knows the report client, and one closure between the two goes away.

`DailyTotalsStore` runs its midnight timer whether or not a report client exists. Only tests leave the client out.
