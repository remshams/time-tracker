# 0049: group worklogs into local days in the Rust core

## Status

Proposed

## Date

2026-12-07

## Context

The history panels in the macOS app and in `tt-desktop` show a task's worklogs per local day on a shared hour axis. Each client split worklogs at midnight, summed the days and fitted the axis on its own: Swift in `WorklogDays` and `WorklogHourAxis`, Qt in `WorklogHistoryStore`. Review rounds fixed the same kinds of bugs in both copies: worklogs past midnight on one day only, rows of one worklog sharing a key, day totals that didn't tick or ticked on the wrong day, and loops that never ended under mutation. The copies also drifted apart. The Qt axis widened to later hours first and showed 8 to 18 without worklogs, while the Swift axis widened in both directions and showed 9 to 17.

The correction dialogs repeated the correction rules for their previews. Swift reimplemented the positive canonical duration check twice before it matched the Rust rule, and Qt read local date and time fields with its own daylight saving gap handling.

## Decision

- `tracker-application` owns the day grouping in `worklog_days`. `group_worklog_days` takes the worklogs, an IANA time zone, the current instant and whether older worklogs are unloaded and returns the days and the axis. It is a calendar policy and needs time zone rules, so it lives next to `calendar_reports` rather than in `tracker-domain`.
- One rule set replaces the two client copies:
  - A worklog has one segment on each local date it touches. Each segment is clamped to its day; a date that the time zone skipped has no segment.
  - A worklog fills at most 31 days, counted from its start. A longer one is a mistake, such as a start typed as year 206, which would otherwise make hundreds of thousands of segments. Its first days show the wrong start, and the user can correct it from any of them. The history doesn't say that later days are missing, and a timer that runs longer has no running segment.
  - A running worklog ends at the current instant. An end before the start is invalid data and shows as a moment at the start, on the start day.
  - A worklog that ends exactly at midnight belongs to the day before only. A moment at midnight stays on its own day.
  - Days are newest first. Within a day, segments are sorted by their start, newest first; segments that start together keep the input order, which is the history order.
  - A segment's key is `<worklog id>@<local date>`, for every segment, so each one is unique within the history.
  - Only the last segment of a running worklog runs. Each segment carries its whole-second offset from the worklog's start, so a client can tick the running segment between rebuilds as the worklog's whole elapsed seconds minus the offset. A segment's seconds use the same arithmetic, so the live value matches the grouped one and the segments of a worklog within the 31 days add up to its whole seconds.
  - A day's total is the sum of its segments' whole seconds. The oldest day's total is hidden while older worklogs are unloaded, because it would be partial. A client that knows a better total, such as the daily report for today, can replace it.
  - Segment hours are wall-clock hours from 0 to 24, so on a daylight saving day a segment sits at its clock times. An end at the next midnight is 24, and the end never falls below the start.
  - The axis fits all segments rounded out to whole hours and spans at least 8 hours. A short span widens the start by the larger half and the end by the rest; whatever midnight blocks on one side goes to the other. Without segments it shows 9 to 17. This is the Swift rule; `tt-desktop` dropped its own rule when it adopted the export.
- `tracker-application` owns the correction check in `worklog_correction`. `check_worklog_correction` canonicalizes the times and applies the domain correction rules. The correction write, `tt-cli` and the preview all call it, so there is one copy in Rust too. `preview_worklog_correction` reads local `YYYY-MM-DD` and `H:MM` fields or resolved instants, rejects a time that a daylight saving gap skips and reports the first problem in field order. A time that occurs twice, when the clocks go back, takes the offset of the value it replaces, so editing a worklog in the repeated hour keeps it there; otherwise it is the first occurrence. Swift and Qt always took the first occurrence.
- `tracker-bridge` exports both as `tt_bridge_worklog_days` and `tt_bridge_preview_worklog_correction`. They take one JSON request and need no open bridge, so clients can call them on every redraw or edit. Problems carry a stable kind for clients that localize and an English message for clients that don't.
- The clients keep presentation: day titles, time labels, hour labels and grid lines.

## Consequences

`tt-desktop` uses both exports: its history store and correction dialog no longer carry their own copies of the rules. The macOS app has to switch in a later change; until then the Rust functions exist next to the Swift copies. `tt-desktop`'s split dialog still reads its local date and time fields with `LocalFields`, because the exports don't cover a split time. The macOS worklog dialogs (correction, move and deletion) fit their own hour axis around one worklog with the same widening rule; the exports don't cover that yet, so that copy stays in Swift until a later change exports the axis on its own. The terminal UI has no day timeline, so it doesn't change.

A fix to the day rules or the correction preview lands once and reaches both desktop clients. The rules get Rust's mutation checks instead of a separate Swift and Qt run.

A redraw now crosses the C bridge with the loaded history as JSON. Histories are loaded 50 worklogs at a time, so the request stays small, but clients should call the export when the history, the minute or the day changes, not on every animation frame.

## Follow-up

- The macOS app uses both exports. The package's `WorklogRules` contract carries the JSON, so the package tests check the requests it sends and how it shows the answers; the rules themselves are tested in Rust. The history asks for the days again when the loaded worklogs, the time zone or the minute changes, or when the running row has reached midnight, and ticks the running row between two answers. Only the row of the worklog that tracking runs ticks; the days' dates are read as Gregorian. The correction sheet checks the draft on save and shows the previewed duration. `WorklogDays`' midnight split, the history's axis widening and the correction sheet's duration check are gone from Swift.
- The date pickers resolve local times to instants, so the sheet sends `{"at": ...}` and the repeated-hour rule doesn't apply to it.
- The macOS app now shows the bridge's error instead of skipping a worklog it can't read. Its rows keep their own IDs: a row after midnight is `<worklog id>.<local date>`, which the UI tests and accessibility identifiers use, rather than the segment's key.
- Still in Swift: the worklog dialogs' one-worklog axis (`WorklogHourAxis(covering:)` and `WorklogSpan`) and the split dialog's positive-duration check (`hasPositiveWorklogDuration` in `WorklogSplit`). Both wait for exports of their own.
