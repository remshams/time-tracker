# 0047: keep a daily note per task and local date

## Context

At the end of the day, the user copies a row for each task into a spreadsheet: the task, the rounded time and what they did. A task often has several worklogs a day, so a description on a worklog would be split or repeated.

## Decision

- A daily note is plain text for one task on one local date, stored apart from the worklogs. A task has at most one note per date, and saving empty text deletes it.
- The client picks the date from its own clock and time zone. The core and the server treat it as a key and never derive it from a timestamp, because the server doesn't know the user's time zone.
- So the core accepts any date, and the clients refuse dates in the future.
- A save carries the text that the user saw, and the server refuses it when the stored text differs ([ADR 0048](0048-let-the-server-refuse-stale-writes.md)).
- A note stays when its task has no time left on that date. The desktop apps hide it until the task has time there again.
- The desktop apps build the text for the spreadsheet, with times rounded to 15 minutes. That is presentation, so each app has its own copy, and their tests check the same cases.

## Rejected alternatives

- **A description on each worklog.** The spreadsheet needs one text per task and day.
- **UTC bounds instead of a date.** A note needs only a key for its day, not an interval.
