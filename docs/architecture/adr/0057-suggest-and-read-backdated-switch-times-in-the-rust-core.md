# 0057: suggest and read backdated switch times in the Rust core

## Status

Proposed

## Date

2026-12-14

## Context

The user often forgets to switch tasks, for example when a meeting starts. They fixed it by hand: switch now, then correct the old worklog's end and the new worklog's start in two dialogs. They want to say "this task started at 10:00" while switching.

The switch write already takes a past operation instant. `Tracking::switch` stops the running worklog and starts the new one at that instant, and the core and the server refuse an instant that isn't after the running worklog's start. So a backdated switch needs no new write, protocol version or server change. It needs the times a client offers and a way to read a time the user types.

A proof of concept in the macOS app kept those rules in Swift. `tt-desktop` will offer the same step later, and [ADR 0049](0049-group-worklogs-into-local-days-in-the-rust-core.md) showed that two client copies of a calendar rule drift apart.

## Decision

- `tracker-application` owns the rules in `switch_times`:
  - `suggest_switch_times` takes the running worklog's start, now, an IANA time zone and a `SwitchTimeInterval` of 5, 10, 15 or 30 minutes. It returns up to 5 marks on that interval in local time, after the running start and not after now, oldest first. When no mark on the interval fits, it returns five-minute marks. The newest full or half hour is preselected, because meetings start there; without one, the newest mark is.
  - `read_switch_time` reads `9:45`, `9.45`, `945` and `9` as that local time today, and `-15` and `15m` as minutes before now. A time the clocks skip is a problem; a time that occurs twice is the later occurrence unless it is still ahead. The time must not be after now and must be after the running start. Problems come in that order.
  - Both compare canonical instants, as the switch write does.
- A backdated switch is offered only while a worklog runs. While nothing runs, the time since the last stop may hold another task's worklog that the client doesn't see, and a start in the past could overlap it.
- Only case (a) is covered: the user notices while the new activity still runs. Reassigning part of a finished worklog to another task needs a new write and is left for later.
- `tracker-bridge` exports `tt_bridge_switch_times`, a pure function with a JSON request like `tt_bridge_worklog_days`. The answer has the suggestions with their whole minutes ago, the preselected index, the instant a typed text names, and a problem kind with an English message. The message names the running task, so the request carries its name. The client sends the chosen instant as the switch's operation instant.
- Clients keep presentation and the setting: chip labels, the preview bars and durations, which suggestion is highlighted after the user moves, and the saved interval. The macOS app stores the interval in `UserDefaults`, like the task order.
- The macOS app asks the export again only when the request changes, at most once a second while the step shows, and it remembers the chosen suggestion by its instant, from the preselected one on, so a new minute that shifts the suggestions doesn't move the choice. A chosen time that newer suggestions push out stays chosen.

## Consequences

`tt-desktop` can add the step with one bridge call and no copy of the rules. The rules get Rust's mutation checks.

The switch's operation instant now comes from the user rather than the clock in this one flow. The server's check against the running start stays the guard against a stale or wrong time; the client doesn't refuse the write on its own ([ADR 0048](0048-let-the-server-refuse-stale-writes.md)).

Undo for a backdated switch is not part of this change.
