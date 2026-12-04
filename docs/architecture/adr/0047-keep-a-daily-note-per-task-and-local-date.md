# 0047: keep a daily note per task and local date

## Status

Accepted

## Date

2026-12-03

## Context

The user copies what they worked on into a spreadsheet at the end of the day: one row per task with the rounded time and a short description. Worklogs only hold intervals, and one task often has several worklogs a day, so a description on a worklog would be split or repeated. The description belongs to the task and the day, not to an interval.

The clients decide where a day starts: the macOS app and `tt-desktop` send the local day as UTC bounds to the daily overview, and the server never knows the user's time zone.

## Decision

- A daily note is plain text for one task on one local calendar date, stored separately from worklogs. Each task has at most one note per date.
- The date is the client's local date as `YYYY-MM-DD` text. The client picks it from its own clock and time zone; the core and the server treat it as a key and never derive it from timestamps. Notes don't need UTC bounds, so a notes read takes only the date.
- The text is trimmed, uses `\n` line endings, keeps tabs and line breaks, rejects other control characters and has at most 2,000 Unicode scalar values. Saving empty text deletes the note. Clients count scalars, not graphemes, so their counters match the core.
- A save carries the reviewed text: the note the user saw, or none. The repository compares it with the stored text and writes in one SQLite transaction. A mismatch fails with `daily_note_changed` (HTTP 409), and the client offers a reload. Saving the stored text again changes nothing.
- Tasks are never deleted, so notes stay with their task. Archived tasks keep and accept notes.
- The core accepts any date. Clients reject future dates from their own clock: the desktop apps only offer today, and `tt-cli notes set` checks its local date. The server can't check "future" without trusting a client's idea of today, so it doesn't.
- Migration 8 adds the STRICT table `daily_notes` with primary key `(task_id, note_date)`, checks for the date form and the text length, and an index by date.
- The server adds `GET /v1/daily-notes/{date}` and `PUT /v1/daily-notes/{date}/{task_id}`. The protocol version stays at 6, because the change only adds routes and older clients never call them. A client talking to an older server gets a bare 404 and reports that the server needs an update, for the read as well as the save.
- Notes are not cached in the application or the remote client. A failed note save needs no recovery read. A note request the server answered, with notes or a refusal such as `daily_note_changed`, leaves the state that gates task and tracking writes unchanged, so the bridge doesn't ask for a refresh of other resources. An unreachable server or an invalid response gates later writes until a refresh, as for any other request.
- Copying for the spreadsheet happens in each desktop client: `task ⇥ rounded duration ⇥ note`, with tabs turned into spaces and rows separated by line breaks. A note cell with a line break or a double quote goes in double quotes, with each inner quote doubled, so a spreadsheet pastes it as one cell and keeps its line breaks. A client may also copy a row in two shorter formats with the same cell format: the time and note, `rounded duration ⇥ note` (the default for a row's copy button on macOS), and the note alone. The macOS app offers all three. The two shorter formats are macOS-only so far; the Omarchy app copies only full rows. The cell rule is the same in both clients. The rounding is the 15-minute rounding the macOS app already uses for its rounded copy. The format stays in the clients because it is presentation, and both clients test it against the cases below.

## Copy cases

Both desktop clients keep these cases in their copy tests. Rounding goes to the nearest 15 minutes, with halves rounded up, and shows `Ym` when the hours are zero.

| Time today | Rounded |
| --- | --- |
| 0 s | `0m` |
| 7 m 29 s | `0m` |
| 7 m 30 s | `15m` |
| 45 m | `45m` |
| 1 h 22 m 30 s | `1h 30m` |
| 2 h | `2h 0m` |
| 3 h 14 m 42 s | `3h 15m` |

| Task name | Note | Copied row |
| --- | --- | --- |
| `Review` | `Fixed tests` + line break + `Wrote docs` | `Review⇥1h 30m⇥"Fixed tests` + line break + `Wrote docs"` |
| `A⇥B` | `x⇥y` | `A B⇥1h 30m⇥x y` |
| `Review` | none | `Review⇥1h 30m⇥` |
| `Review` | `Said "hi"` | `Review⇥1h 30m⇥"Said ""hi"""` |

The macOS app also copies the time and note, and the note alone:

| Format | Note | Copy |
| --- | --- | --- |
| Time and note | `Fixed tests` + line break + `Wrote docs` (task `Review`, 1h 30m) | `1h 30m⇥"Fixed tests` + line break + `Wrote docs"` |
| Time and note | none | `1h 30m⇥` |
| Note | `Said "hi"` | `"Said ""hi"""` |

`⇥` stands for a tab. A line or paragraph separator (U+2028, U+2029) counts as a line break. A line break inside a quoted note is copied as `\n`, so an empty line in a note stays an empty line inside the quotes. A note without a line break or a double quote is copied as it is. Rows are joined with a line break and the copy has no trailing line break. Numbers pastes a quoted cell as one cell with its line breaks, and the duration cells still count up as before.

## Consequences

The server has to be upgraded before the desktop clients, or their notes views report that the server needs an update. Old `tt` and `tt-cli` clients keep working against the new server.

Editing notes of past days needs no schema or protocol change, because the core already accepts any date. Only the desktop views limit themselves to today.

A note whose task has no time on a date stays stored. The desktop views list only tasks with time that day, so such a note is hidden until time is tracked again.
