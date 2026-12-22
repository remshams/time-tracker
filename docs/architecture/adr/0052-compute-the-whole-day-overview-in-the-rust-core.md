# 0052: compute the whole day overview in the Rust core

## Status

Proposed. Partially superseded by [ADR 0063](0063-raise-the-protocol-version-for-every-api-change.md) for keeping the protocol version and the `server_update_required` kind.

## Date

2026-12-09

## Context

Issue #462 adds the day overview. It shows the last seven local days of work across all tasks: a timeline of each day's worklogs, the gaps between them, totals per task and a few facts about the day. Both desktop apps get the view.

No read returned that data. `tt_bridge_history` covers one task, and `GET /v1/worklogs` without a task pages through every worklog, newest first, 50 at a time. A week of work would take several pages and a client loop.

[ADR 0049](0049-group-worklogs-into-local-days-in-the-rust-core.md) moved the midnight split, the day totals and the history axis into `tracker-application`, because Swift and Qt each had a copy and the copies drifted. The overview needs those rules and more: gaps, overlapping worklogs of different tasks, totals per task and its own axis. Leaving the extra rules to the clients would start two new copies.

## Decision

- `tracker-application` reads every worklog that overlaps a half-open range `[from, to)` with its task: `TrackerRepository::worklogs_in_range` and `TrackerApplication::worklogs_in_range`. A worklog belongs to the range when it starts before `to` and has no end or ends after `from`, so a worklog that only touches a bound stays out. Archived tasks and the running worklog are included. Rows come ordered by start, then worklog ID, and each row carries its task, so no catalog lookup can miss a task that another client created or archived. An empty or reversed range reads nothing. `tracker-storage` answers with one query that joins worklogs and tasks.
- `day_overview` in `tracker-application` builds the overview from those rows with the splitter behind `group_worklog_days`, so the midnight split, the running segment, segment hours and keys follow ADR 0049. `day_overview_range` picks the range. It runs from the start of the oldest of the seven local days to the start of tomorrow. A date the time zone skipped moves the start to the next date. The rules on top of ADR 0049:
  - The overview has seven days, oldest first, today last. Today is the local date of `now`. A day without worklogs is present, with no segments and a total of 0. The split walks only the seven dates, so a worklog that started long before them, which a correction allows, costs no more than one inside them. Its segments keep the offsets and continuation flags of the whole split.
  - Segments within a day are sorted oldest start first; segments that start together keep the read order. A timeline reads top to bottom. The history lists the newest first.
  - Each day has its own hour axis: the hours with segments, rounded out to whole hours, and at least 08:00 to 18:00. The history's shared axis and 8-hour minimum don't apply, because the overview shows one day at a time.
  - A gap is untracked time of at least 1 minute between the day's first segment start and its last segment end. While tracking runs, the running segment ends at `now`, so the last end is `now`. Gaps carry wall-clock hours like segments.
  - Different tasks may overlap. The total is the sum of the segments' seconds and equals the sum of the task totals; overlapping time counts once per task. Tracked seconds are the time in which any worklog ran: the segments are merged into covered stretches, measured at full precision and rounded down to whole seconds once, so worklogs that overlap by less than a second don't each add a second. Untracked seconds are the rest of the whole seconds between the first start and the last end, short stretches included, so the two add up to that span and untracked seconds can exceed the sum of the gaps.
  - Totals per task are sorted by seconds, longest first, then by task name and task ID.
  - First start and last end are instants, or none on an empty day.
- The server serves the range read at `GET /v1/state/worklog-range?from=&to=`. It answers with the echoed bounds at microsecond precision, each task once and the worklogs. Reasons for this route:
  - `GET /v1/worklogs?from=&to=` would reach older servers' history route, whose query rejects unknown fields with HTTP 400 `invalid_request`. Clients could not tell an old server from a bad request.
  - `GET /v1/worklogs/range` would match `/v1/worklogs/{id}`, which has no GET, so older servers would answer 405.
  - A path under `/v1/state` is unknown to older servers, which answer a bare 404, the same signal that the split and daily note routes use. The state routes already return tasks together with other resources from one read.
  - The server returns worklogs, not the overview, because it doesn't know the user's time zone. The overview is computed where the time zone is known.
- The protocol version stays at 6, because the change only adds a route. Older clients never call it.
- `tracker-remote` checks the reply against the request: the echoed bounds must match, each task and each worklog appears once, and every worklog has its task and overlaps the range. Otherwise the read is a protocol failure. A bare 404 reports that the server needs an update, with the message that split and daily notes use. `tracker-remote` exports that message as `SERVER_UPDATE_REQUIRED`.
- `TrackerBackend::day_overview` in `tracker-client` picks the range, reads the worklogs from the local or remote backend and builds the days, each segment with its whole worklog's times, so the bridge only converts the days to JSON and the TUI and CLI can call the same method.
- `tracker-bridge` exports `tt_bridge_day_overview(bridge, time_zone, now)`. The name is the domain term. It takes an open bridge, because it reads, and C string arguments like the other bridge reads. It doesn't take a JSON request like `tt_bridge_worklog_days`, which only computes. The reply has one entry per day with the date, total, tracked and untracked seconds, first start, last end, axis, segments, gaps and task totals. Segments and task totals carry `taskId`, `taskName` and `taskArchived`, so clients need no catalog lookup, also for tasks the catalog doesn't hold. Segments have the fields of the `tt_bridge_worklog_days` segments plus the task fields, and the bridge builds both from one struct. That includes `key`, `seconds` and `offsetSeconds` from ADR 0049, so a client can tick the running segment between two reads. Segments also carry `worklogStart` and `worklogEnd`, the whole worklog's times; `worklogEnd` is `null` while the worklog runs. A segment's own times are cut at midnight, and a worklog's first day can lie before the seven days, so only these give a client the values that the correction, split, move and deletion writes expect.
- The bridge reports the bare 404 with the kind `server_update_required`, so clients can show their own "server needs an update" text without comparing messages. Other failures keep the kinds `unavailable`, `protocol` and `general`. The read never sets `uncertain`.
- The clients keep presentation, such as the day strip, day titles, hour labels, quiet hours folded into bands, hatching and the needle.

## Consequences

The macOS app and `tt-desktop` call one export and draw what it returns. A fix to the overview's rules lands once in Rust and gets Rust's mutation checks.

The server has to be upgraded before the desktop clients that show the overview; until then they show that the server needs an update. Older `tt` and `tt-cli` clients keep working against the new server.

Each read sends a week of worklogs over HTTP and the C bridge. A busy week holds a few hundred worklogs, so the reply stays small. Clients should read when the overview opens, the selected day or minute changes, or after a write, not on every frame.

The bridge compares the failure message with `SERVER_UPDATE_REQUIRED` to pick the `server_update_required` kind. The split and daily note calls still report that case as `general`; they can adopt the kind in a later change.
