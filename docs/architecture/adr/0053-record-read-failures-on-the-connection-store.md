# 0053: record read failures on the connection store

## Status

Proposed. It supersedes [ADR 0033](0033-report-bulk-archive-preview-failures-through-a-closure.md).

## Date

2026-12-10

## Context

Four package stores send reads that can show the tracker is gone: the history pages, the day overview, today's report and the bulk archive preview. A failed read that is unavailable or speaks another protocol marks the connection stale and schedules the next poll with a longer backoff.

[ADR 0033](0033-report-bulk-archive-preview-failures-through-a-closure.md) gave `BulkTaskArchivingStore` a `recordPreviewFailure` closure that pointed at `TrackerSync.recordReadFailure(_:)`. The history, the overview and today's totals later got the same closure as a late-bound property. All four closures did the same thing: ask `ConnectionStore` whether the failure needs recovery, record it there, and schedule the poll.

Each of these stores already holds `ConnectionStore`.

## Decision

`ConnectionStore.recordReadFailure(_:)` records a read failure. It keeps the check for failures that need recovery and passes those to `ConnectionStore.recordFailure(_:)`. The stores call it directly and no longer take a closure for it.

`recordFailure(_:)` marks the connection failed, counts the failure and then calls one closure, `schedulePolling`, which `TrackerFeatures` points at `TrackerSync.schedulePolling()`. A failed task list goes through the same method, so `TrackerSync` no longer pairs the two calls itself. The poll is scheduled after the failure counts, as before, so the backoff stays the same.

This record replaces ADR 0033's decision. With it, `TaskCreationStore` is again the one dialog store with a second closure, as [ADR 0032](0032-move-the-dialogs-into-feature-stores.md) said before ADR 0033 changed that clause.

## Consequences

- The recovery rule lives next to the connection state it changes, and `TrackerSync` only schedules polls.
- `ConnectionStore` has one more closure to `TrackerSync`, next to `switchConnection` and `refreshTaskList`, and four closures go away.
- A new store that reads in the background records its failures through the connection store it already holds.
