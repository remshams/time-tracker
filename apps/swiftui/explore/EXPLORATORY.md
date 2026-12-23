# Exploratory testing of the macOS app

An agent or a person plays a QA tester here: drive the real app with `explore.py`, one command at a time, look at the
result, decide what to try next, and look for bugs that the unit and E2E tests miss. The four charters below say where
to look. Agents who run a charter read this file and don't edit it.

## How it works

`explore.py start` launches the Debug app in a UI test host, with its own database, preferences and server. The test
`ExploratoryDriver` stays running and takes commands, because the test host has the permissions for clicks, keys and
screenshots. `ExploratoryDriver` skips itself in every other test run. A supervisor process holds the Mac's screen lock
for the session and cleans up at the end.

## Fences

All projects on the Mac mini share one screen, and other jobs give up after waiting ten minutes for it. The tool
enforces these limits, and no option changes them:

- It holds `~/Library/Caches/agent-screen/screen.lock` from before the launch until the app and the test runner have
  quit.
- A session ends eight minutes after it took the lock, and the cleanup is over within nine.
- The tool stays off the screen for 60 seconds between two sessions, across all checkouts. Sessions queue behind each
  other, so only one runs at a time.
- With `TT_EXPLORE_UNTIL=04:00` set, no session starts that could still hold the screen after 04:00. Set the variable
  if you were given an end time.

These are up to you:

- Start the app, `tt-server` and `tt-cli` only through `explore.py`. The installed Time Tracker on the Mac belongs to
  the user, and so do its data and server. Leave it running.
- Don't type a server URL other than the session's own into Settings, except an invalid one such as `http://` or
  `ftp://x`, or `http://127.0.0.1:1` for an unreachable server.
- Never delete or edit the lock files, and never use `pkill` or `killall`. Other checkouts run the same programs.
- Leave the system settings and keyboard layouts alone.
- End a session with `end` as soon as you stop using the screen. Think, read code and write notes between sessions.
- Don't edit repository files. Write notes, screenshots and replay files into a folder of your own under
  `~/.cache/agent-tmp`.

## A run

```sh
E=apps/swiftui/explore/explore.py
$E build                                   # once per checkout state; needs no screen
export TT_EXPLORE_SESSION=c1               # your own session name, instead of --session c1 each time
$E start --seed workday                    # waits for the screen, up to an hour; --server, --appearance Dark
$E tree                                    # windows, sheets, menus, the status item, the Quick Track panel
$E tree --grep button
$E find --id connection-summary.status --field value
$E find --role Button --contains "Stop tracking" --timeout 5
$E find --id quick-track.search --gone
$E click --role StaticText --name "Support inbox"
$E click --id menu.status --button right   # or --double, --hold cmd, --at 500,300
$E hover --contains "Start tracking"
$E scroll --id day-overview.timeline --dy -300    # negative shows what is further down
$E key ctrl+alt+shift+space                # keys: a 7 return escape tab space backspace delete up down left right
$E key cmd+a backspace                     # home end pageup pagedown; modifiers cmd ctrl alt shift
$E type "code rev"
$E type -- -15                             # text that starts with a dash
$E shot ~/.cache/agent-tmp/my-notes/a.png  # look at it with your image reader
$E resize 700x500                          # the tracker window
$E front finder                            # keys then go to Finder; `front tracker` comes back
$E clipboard                               # what the app copied
$E cli tasks list                          # tt-cli on the session's data, as another client
$E cli --field data.state tracking status  # one field of its JSON
$E server stop                             # --server sessions only: connection refused until `server start`
$E fault drop-after PUT /v1/tracking --times 2    # starts and stops are PUTs
$E requests                                # what the app sent to the server
$E app restart                             # same data and preferences
$E log                                     # the app's log messages and crash reports
$E status                                  # the seconds left
$E end
```

Run `start` in the background if your shell has a time limit, because it can wait long for the screen. A session also
ends after 150 seconds without a command, so be there when it is ready.

Exit codes: 1 means that the command failed and the session goes on, 3 that no session runs. A missing element is a 1.

Seeds: `empty`; `workday` has four active tasks and an archived one, worklogs yesterday and today, one across the
midnight before yesterday, and Code review running for 25 minutes; `busy` adds 40 tasks with long names, one with
Unicode in its name, and one with 42 worklogs over 14 days. In the first two hours after midnight, `workday` has no
finished worklog today. Add more with `cli`, for example a day with a long gap:

```sh
$E cli tracking start <task-id> --at 2026-12-22T06:00:00Z
$E cli tracking stop --expected-active <worklog-id> --at 2026-12-22T06:40:00Z
```

Starting a task in the past stops a task that runs, so stop the running one first. `$E cli worklogs --help` lists the
corrections, moves, splits and deletions that another client can make.

The session's shortcuts are ⌃⌥⇧T for the menu and ⌃⌥⇧Space for Quick Track, because the installed app owns the
defaults ⌃⌥T and ⌃⌥Space. The app reads its data every 5 seconds while a window shows, so a change made with `cli`
appears after that.

`fault` changes what the proxy between the app and its server does with the next matching requests: `fail` answers 503,
`hold-before` and `hold-after` keep a request before or after the server handled it until `fault release` or 25
seconds, `drop-after` lets the server commit and cuts the connection, `invalid-protocol` answers with another protocol
version. The app repeats an unanswered write once, so use `--times 2` to let a write fail for good.

Known limits of the tool:

- A command takes 0.2 to 1 second. After `click` or `key` the app may still work, so read the result with `find`, which
  waits up to 10 seconds, and not with an immediate `cli`.
- `click` goes to the center of the element's frame. It refuses an element that is scrolled out of view or that lies
  under a sheet, menu or dialog. It doesn't notice another app's window in front, and on a wide row the center can hit
  something else than you meant. Use `--at` then, with the numbers after @ in the tree.
- With Finder in front, each click and key can take 10 seconds, and `type` sends single keys. The tool refuses plain
  keys when neither Quick Track nor a menu is open there, because Finder would get them.
- Some things are only in the screenshot: a date picker's date and time, the hour labels, folds without a gap length,
  colors and anything cut off. Check the picker with a screenshot before you save.
- A screenshot shows the app's windows, menus and status item on gray. When another app is in front, its windows can
  cover them.
- Times are in the en_US format with AM and PM, whatever the Mac uses. `cli` prints and takes UTC.
- Tooltips, dragging, VoiceOver, several displays, sleep and the screen lock are out of reach.
- `resize` uses the app's test hook, not the window border. `end` sets the default size again.
- The clipboard gets its old content back when the session ends normally, but not when the test host was killed.

## What the automated tests cover

[e2e-coverage.md](../e2e-coverage.md) maps the native tests, which run every night on local data and with a server.
They cover the main path of every feature, most of them with one worklog or two. The unit tests of `TrackerClient`
cover the stores with scripted replies, and those of the Rust crates cover the rules for times, days and overlaps.

What they leave open, and what you should look at:

- States that follow from several actions in a row, such as an edit after a midnight split after a restart.
- Whether the sidebar, the pill, the header, the overview, the menu and the status item agree after each change.
- Where the focus and the selection go after a dialog closes.
- What only a screenshot shows: clipped or overlapping text, wrong colors, empty space, a jump in the layout.
- How errors read, and whether the user can tell what to do next.
- Fast and unusual input: double clicks, keys during a request, a click outside, a second dialog.

## Charters

Each charter is a mission for about an hour of work in several sessions. The ideas are a start, not a script. Follow
what looks odd. Compare the screen with `cli` after each write.

### 1. Quick Track, the menu bar and the global shortcuts

Mission: find out whether somebody can run their day from the keyboard and the menu bar without ever opening the
window, and whether what they see there is always true.

Rules: [Quick Track](../README.md#quick-track), [Menu bar clicks](../README.md#menu-bar-clicks-and-task-colors),
[Menu navigation](../README.md#menu-navigation-and-task-actions) and
[ADR 0057](../../../docs/architecture/adr/0057-suggest-and-read-backdated-switch-times-in-the-rust-core.md) for
"Started earlier".

Risks: a wrong task starts or stops, a switch stores a wrong time, a key goes to the wrong window, a dialog or menu
shows old state, a shortcut dies.

Ideas, from `workday` and then `busy`:

- Type a part of a name, a name in other case, spaces only, an emoji, a very long name, the exact name of the running
  task and of an archived task. What does the create row offer, and what does Return do?
- Go up to the header and down past the last row. Change the search while a row is highlighted. Hold an arrow key in
  `busy` and watch whether the highlight stays visible.
- Open the "Started earlier" step with Tab and with the button. Try `9:45`, `945`, `15m`, `-15`, a time still ahead, a
  time before the running worklog began, `24:00`, letters. Pick a suggestion, type, clear the text: which time counts?
- Leave the step open while the running task is stopped or switched with `cli`, and while a minute passes. Open it right
  after a start, when no suggestion fits, and with nothing running.
- After a backdated switch, check that the two worklogs meet exactly, in `cli` and in the day overview. Switch to a time
  before midnight.
- Open the dialog with `front finder`, from Settings, over an open sheet, and while the status menu is open. Which app is
  in front after Escape, after a click outside and after a start?
- Status item: left click with a running task, twice in a row, with nothing running, after the last task was archived or
  deleted from view. Right click and Control-click.
- Status menu: arrow keys into a submenu, stop from the submenu, copy the name and the durations, change tracking with
  `cli` while the menu is open and then use the old entry.
- Record another shortcut in Settings and use it, cancel a recording with Escape, record one that the other binding
  has, restart the app. Restoring the defaults collides with the installed app here, which is a chance to read the error.

### 2. The day overview and its worklog actions

Mission: find out whether the overview tells the truth about each of the last seven days, and whether its actions do
what they say on the worklog that is selected.

Rules: [Today's totals](../README.md#todays-totals), the part about the day overview.

Risks: a block at the wrong place or on the wrong day, totals that don't add up, an action on another worklog than the
selected one, a selection that survives its worklog, unreadable blocks.

Ideas, from `workday`, with extra worklogs from `cli`:

- For each day, add up the blocks, the task totals, the tracked and untracked time and the chip in the strip. Compare
  with `cli reports`.
- Build days with untracked time just under and just over three hours, two folds in one day, a worklog before 8:00, one
  after 18:00, one of a minute, several short ones in a row, and overlapping worklogs of two and three tasks. Take
  screenshots.
- Look at days without worklogs at both ends of the week and between two full days. Step through them with the buttons,
  ⌘[ and ⌘]. Which keys and buttons are disabled where?
- Look at both days of the worklog that crosses midnight. Select it on one day, then use Edit times, Split, Move and
  Delete. Which duration does the inspector show?
- Select with a click and with the arrow keys, clear with Escape, the close button and a click on empty space. Click
  into a gap, onto a fold, onto the hour labels. Change the day with a selection.
- Delete or move the selected worklog, or change it with `cli`. What is selected afterwards, and does the timeline jump?
- Use the actions on the running worklog. Watch the needle, the hatched block and the totals for more than a minute.
- Repeat a few steps in a narrow window (`resize 700x500`), where the totals move below the strip, and in Dark.

### 3. Editing worklogs

Mission: try to store a worklog that must not exist, or to lose time that was tracked.

Rules: [Edit worklog times](../README.md#edit-worklog-times), [Move](../README.md#move-worklogs),
[Split](../README.md#split-worklogs) and [Delete](../README.md#delete-worklogs).

Risks: overlapping worklogs of one task, an end before the start, times in the future, a running worklog that stops or
loses its start, a draft that is lost after an error, a dialog that refuses something without saying why.

Ideas, from `workday` and the task with many worklogs in `busy`:

- Edit times: an end before and equal to the start, a time in the future, an overlap with the worklog before and after,
  exactly touching another worklog, another date, a range across midnight and one of several days. Type digits into the
  picker's fields, use its arrows and Tab, and press Return while a field has the focus.
- Change a time and change it back: is Save off again, and did the seconds survive? Read them with `cli worklogs list`.
- Running worklog: move its start earlier, later, into the future, over a previous worklog of the same task. Watch the
  pill and today's total afterwards.
- Split at the first and last possible minute, a worklog of one and of two minutes, the running one, one across
  midnight. Move a half to a task that has a worklog at that time.
- Move to a task that would overlap, search for something without a match, press Return without a selection.
- Delete the only worklog of a task, the last one of a day, and one below "Load older worklogs".
- Open a dialog, change or delete the same worklog with `cli`, then confirm. Read the message, and check that the
  draft stays and that reopening shows the new values.
- Do two edits quickly one after the other. Press Escape while a request runs (`--server`, `fault hold-after`).

### 4. Server outages, recovery and other clients

Mission: find out what the user sees and loses when the server goes away in the middle of work, and when another
computer changed the data. Run everything with `--server`.

Rules: [Connect to a server](../README.md#connect-to-a-server), [Tracking](../README.md#tracking),
[Refresh](../README.md#refresh-and-battery-behavior) and
[ADR 0048](../../../docs/architecture/adr/0048-let-the-server-refuse-stale-writes.md).

Not a bug: the app sends a write although an earlier request failed, and the server refuses stale ones. Asking the user
to reload is fine when another client changed the data.

Risks: old data that looks current, a write that is lost or happens twice without a word, controls that stay disabled
after the server is back, a wrong message, a fallback to local data.

Ideas:

- `server stop` while the window, the day overview, Quick Track, the status menu or a dialog is open. What says that the
  data is old? Try every write there. Is it clear what still works?
- `server start`: how long until the app recovers by itself, and with Retry? The pause between two tries grows to 60
  seconds. Is anything still disabled, or an old error still on screen?
- Start the app while the server is down (`server stop`, `app restart`), then bring it back.
- `fault drop-after` with `--times 2` on a start, a stop, a create, an edit and a split: the server did it, the app can't
  know. Does the text say so, and does the screen show the truth after the reload? Method and path come from `requests`.
- `fault hold-before` on a write: press the button again, close the dialog, switch the task, open Quick Track. Then
  `fault release`.
- `fault fail` and `invalid-protocol` on `GET /v1/state/daily-overview` and `GET /v1/health`.
- As another client, with `cli`: stop or replace the running timer just before you click Stop, rename or archive the
  selected task, delete the selected worklog, add a worklog to the shown day. Compare what each view shows after 5
  seconds.
- Switch to the local database in Settings and back while a dialog is open. The local database is the session's own and
  starts empty, so the seed's tasks must disappear.

### Areas for a later run

These four leave out tasks and the sidebar, archiving in bulk, Settings, appearance and layout, and the automatic pause
when the screen locks. The pause needs a real lock of the screen, which would stop the other jobs on the Mac.

## Reporting

Keep a log of what you tried, so the gaps are visible as well as the findings. For each finding give:

- a title that names the wrong behavior;
- the charter, and a severity: `bug` (wrong data, lost work, a crash, a stuck state), `ux` (confusing but correct) or
  `docs`;
- the path of a replay file that shows it;
- what you expected, with the README section or ADR that says so, and what happened, with tree lines, `cli` output and
  a screenshot path;
- whether it happened again in a fresh session;
- a suspected cause with `file:line` if you found one, marked as a guess.

Report as findings only what you reproduced. List oddities that you saw once separately. End with what you covered
without a finding and what you couldn't reach.

A replay file holds the steps of one finding as `explore.py` commands, and expectations for the correct behavior.
`replay.py` runs it in a fresh session with the same limits. It fails while the bug is there and passes once it is
fixed. `replay.py --help` describes the format, and [selftest.replay](selftest.replay) is an example.

```sh
apps/swiftui/explore/replay.py ~/.cache/agent-tmp/my-notes/stale-row.replay
```

It exits with 0 when every file passed, with 1 when an expectation failed, and with 3 when a session didn't start or
ended early, which says nothing about the app. Put an `expect` before the step that shows the bug, so that a failure at
the last line means the bug and not a broken setup.
