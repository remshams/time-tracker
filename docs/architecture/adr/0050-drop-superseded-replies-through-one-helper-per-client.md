# 0050: drop superseded replies through one helper per client

## Status

Proposed.

Partially superseded by [ADR 0072](0072-send-the-refresh-request-from-tracker-sync.md) for `DailyTotalsStore` running today's report through the helper; all other decisions remain accepted.

## Date

2026-12-07

## Context

The native clients send reads in the background: searches, previews, history pages and today's report. A reply can arrive after the user moved on, for example after typing another query, selecting another task, closing a dialog or switching the connection. Applying such a reply shows data for something the user no longer looks at.

Each store guarded against this by hand, with its own counter or key comparison, and each one forgot a case:

- Swift: 7d7b5431 ignored results from closed presentations, b85ab1d8 rejected stale loads, and ea0e3290 and af0748d2 fixed further cases. `BulkTaskArchivingStore` kept a `generation` counter, `QuickTrackStore` and `WorklogDestinationSearch` a `revision` counter, and `WorklogHistoryStore` compared the requested task with the selected one.
- TUI: 581c8419.
- Qt: 655e0760 ("A report for another day is ignored", "No reads run while the first connection opens").

The hand-written checks still had gaps. `WorklogHistoryStore` kept an older page of the selected task that was loading when a reload started, and appended it to the reloaded first page. `DailyTotalsStore` accepted a report that the previous connection answered after a source change, which replaced the new connection's totals and task list.

## Decision

Each native client has one helper that drops superseded replies, and every store routes its background reads through it.

### The rule

- A store keeps one helper per kind of read, such as the Quick Track search or the history pages.
- Starting a read through the helper supersedes the running one, whatever it asks for. The request captures what it asks for, such as the task, the day or the query, so the store doesn't compare keys when the reply arrives.
- A read whose caller waits for its own reply and acts on it is superseded only by a reset. `TrackerSync` reloads after a write and then, for example, selects the created task. A poll that reloads meanwhile must not drop the write's reload, or the follow-up runs against the list from before the write.
- The store resets the helper when the user moves on without starting another read: a dialog closes, the days field becomes invalid, the selection or the connection changes.
- Requests are never cancelled. Only their replies are dropped, including failures, so a superseded failure doesn't mark the connection stale.
- A reply that is still current can be invalid for the store's state, for example a report for a day that has ended. The store checks that as part of validating the reply, like any other malformed reply.
- Writes stay out of scope. A write's follow-up, such as Quick Track starting a created task, belongs to the dialog opening that sent it, not to the newest read.

### Swift

`Shared/LatestRequest` in the TrackerClient package holds two counters. `start(_:deliver:)` sends a request in a new task and calls `deliver` with its outcome while no later `start` or `reset` happened. `run(_:)` serves a caller that waits, such as `DailyTotalsStore.load()`: it returns the outcome, or `nil` when a `reset` happened while the request ran.

`BulkTaskArchivingStore` (previews), `QuickTrackStore` (searches and the end of the chosen task's latest worklog), `WorklogDestinationSearch` (move and split destinations) and `WorklogHistoryStore` (history pages) use `start`. `DailyTotalsStore` runs today's report through `run` and resets it on a connection change. The move and split dialogs drop the search reply when they close, so the search takes the source task as a value instead of reading the dialog again. When only the "Started earlier" step closes, `QuickTrackStore` needs no reset: the reply changes nothing without the step, and opening the step again starts a new read.

`scripts/swift-style.py` rejects a `generation` or `revision` variable in the package's sources and names `LatestRequest` in its error. The check is a name match: it catches the counters the stores used before, not every possible hand-written guard. Review covers the rest.

The settings window's connection test lives in the macOS app target, which can't see the package's internal helper. It stays as it is for now.

### Qt

`Shared/LatestRequest.h` in tt-desktop is a template on the reply type, so `Shared` doesn't include `Contracts/BridgeReply.h`. `Contracts/TrackerGateway.h` includes the helper, and a template keeps that dependency one-way. Each instance is one slot. `start(callback)` replaces the slot's state and returns a `Ticket` that holds a weak pointer to it, and `reset()` replaces the state without starting a request. A ticket answers at most once, and only while no newer `start()` or `reset()` replaced its state and the owning store still exists. Only `start()` can create a ticket, and a ticket answers through `answer()` rather than `operator()`, so it can't stand in for a plain callback.

The five `TrackerGateway` reads take a `Ticket`: `testConnection`, `refreshOverview`, `history`, `previewInactiveTasks` and `moveCandidates`. Passing a lambda to one of them doesn't compile, so a store can't read without the check. Writes and `connectTo` keep plain callbacks. `connectTo` switches the bridge's data source, so `ConnectionStore` must see every answer, even after the draft resets. On quit, `RustTrackerGateway` skips every queued ticket read and still runs queued writes.

`ConnectionStore` (connection test), `WorklogHistoryStore` (history pages), `BulkTaskArchivingStore` (previews) and `WorklogDestinationSearch` (move destinations) own one slot each. Before, the last three kept their own generation counter and `ConnectionStore` had no check. `ConnectionStore::resetDraft` resets the test slot, so a test still running when Settings reopens doesn't write into the fresh draft. `TrackerSync` owns the overview slot and resets it on a new connection or a new day, then reads again at once, so a read for the old source or day never reaches the stores. Other refreshes don't reset it: one that arrives while a read runs waits and reads once more afterwards, so polls and writes don't pile reads up on the worker thread. `DailyTotalsStore` keeps its cutoff-date check, because `DisplayClock` emits `dayChanged` on its next tick and a reply can arrive between midnight and that tick.

The TUI is out of scope for this record.

### Rejected alternatives

- **Cancel the superseded request.** The bridge and the HTTP client don't support cancellation, and a cancelled request can still have reached the tracker. Dropping the reply gives the same result for reads.
- **Compare a key when the reply arrives.** This is what the stores did. Each store had to know which state changes invalidate a reply, and the history store missed a reload of the same task.
- **A lint rule that understands every guard.** A name check is cheap and catches the pattern the stores repeated. A check that recognises any comparison between a captured value and a stored one would need a Swift parser.

## Consequences

- A newer read started through `start` always wins, even for the same key. Two history reloads of one task apply only the second page.
- Overlapping `run` reads of one connection each apply their reply in arrival order, as before.
- A store that adds a background read uses the helper or explains in review why it doesn't need one.
- The Quick Track create flow keeps its `session` counter, because it scopes a write's follow-up to a dialog opening.
