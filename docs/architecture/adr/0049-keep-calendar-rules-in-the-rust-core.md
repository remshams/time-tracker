# 0049: keep calendar rules in the Rust core

## Context

Both desktop apps split worklogs at midnight, added up days and fitted the hour axis on their own. Reviews fixed the same bugs in both copies: worklogs past midnight, days with a clock change, loops that never ended. The copies still drifted apart. The dialogs repeated the rules for corrections too.

## Decision

- `tracker-application` holds every rule about local days and times: `worklog_days`, `day_overview`, `worklog_correction`, `switch_times`, the report periods, the task search and `task_query`. Their module comments describe the rules.
- The desktop apps call them through `tt_bridge_*` and draw what they return. Rules that need no data are pure functions that take JSON, so an app can call them on every edit.
- A preview and the write that follows run the same check.
- The client passes its time zone and the current time. The server returns worklogs instead of days, because it doesn't know the time zone.
- Clients keep the presentation: titles, labels, highlighting and where things are drawn.

Nothing notices a new copy of a rule in a client. Three small ones remain: the hour axis of the worklog dialogs and the check for a positive duration when splitting in the macOS app, and the reading of the split time in `tt-desktop`.

## Rejected alternatives

- **A copy in each app, checked against the same test cases.** The copies drifted apart. Only the task colors work this way, because they are a short formula that views need for every row on every redraw.
- **Computing days on the server.** It would have to know each client's time zone, and local mode has no server.
