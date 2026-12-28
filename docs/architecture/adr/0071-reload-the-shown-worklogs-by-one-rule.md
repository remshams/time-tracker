# 0071: reload the shown worklogs by one rule

## Status

Proposed. It partially supersedes [ADR 0030](0030-replace-the-session-with-feature-stores.md) for the clause "History reloads after the catalog applied a refresh, and only when the selection, the task's `latestStart` or the active worklog changed".

## Date

2026-12-27

## Context

The macOS app polls the task list every 5 seconds while a window shows. The task list says when the running worklog or a task's latest start changed. It doesn't say when another client, such as `tt` or the app on another computer, corrected, split, moved or deleted a worklog and both stayed the same.

The worklog history and the day overview each had their own rule for when a task list reloads them:

- The history reloaded when the selected task's latest start or running worklog changed. After an outage it reloaded only if its last request had failed, so it could keep a worklog that another client had deleted meanwhile.
- The overview reloaded when the running worklog changed and after every outage. Its own timer also reloaded it once a minute, but only while a worklog ran. Without one, it kept showing the old days for as long as it stayed on the screen, next to a sidebar that already showed the new total.

A history reload also requested only the first page. It dropped the older pages that the user had loaded, after a change by another client as well as after the user's own edit or timer start.

## Decision

One rule, `ReloadRule` in the package's `Shared/`, decides for both stores. A task list reloads the shown worklogs when one of these holds:

- It shows a change: the running worklog for the overview, the selected task's latest start or running worklog for the history.
- It ends a stale connection.
- The last load started at least a minute ago.

The overview's minute timer and its midnight timer go away, because the task lists do their job. `DailyTotalsStore` already refreshes the task list at midnight, and the poll follows. A write by the app and the user opening a view still reload as before.

A history reload requests as many pages as it takes to show no fewer rows than before, and the old rows stay until all of them arrived. When a start changed or a worklog moved since the last page, the tracker answers with the first page again ([ADR 0024](0024-id-only-worklog-cursors-and-positive-durations.md)). The store then loads the pages after it, also for a request for an older page.

A reload that a task list starts doesn't show as loading, because the user didn't ask for it.

### Rejected alternatives

- **A change counter in the task list.** The database has a counter for all worklogs, so the app could notice each change within 5 seconds. That needs a change in the storage, the server, the protocol and the bridge, and [ADR 0031](0031-remove-server-revisions-from-writes-and-reads.md) removed such counters from the reads. A delay of a minute is fine for one person who uses two clients.
- **Reload with every poll.** It sends the last seven days, or every loaded history page, every 5 seconds, almost always unchanged.

## Consequences

A change by another client shows after about a minute at most, and at once when it starts or stops tracking.

After midnight, the overview can show the previous day as today for up to about a minute, while the sidebar already counts the new day. A running worklog keeps counting on the previous day until then.

The history sends one more request a minute for each page that the user loaded, also while the window is hidden, because the poll runs then too. The overview still loads only while it shows.

A change that arrives while an older page is loading drops that page, because the newer read wins ([ADR 0050](0050-drop-superseded-replies-through-one-helper-per-client.md)). The user then clicks "Load older worklogs" again. The other way round, a click while a reload runs drops the reload, and the history catches up a minute later. Both need a click within one request, so neither gets code of its own.

After the app's own write, the history can request its pages twice: once for the changed task list and once for the write.

While the server can't be reached, the overview no longer sends a request of its own each minute, so only the poll counts failures.
