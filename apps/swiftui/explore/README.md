# Exploratory testing of the macOS app

An agent or a person plays a QA tester here. They drive the real app with `explore`, one command at a time, look at the
result, decide what to try next, and look for bugs that the unit and E2E tests miss. The [charters](charters) say where
to look. Agents who run a charter read these files and don't edit them.

The tool is [tools/ui-explorer](../../../tools/ui-explorer/README.md), which knows no app. Its README describes the
sessions, their limits, what the tool refuses, and replays. This folder holds Time Tracker's part: its settings in
`explorer.toml`, and its test data, server and log in `time_tracker.py`.

## Rules for testers

The tool enforces the limits of the machine, which `start` prints. Leave its `machine.toml` alone. These rules are up to you:

- Start the app, `tt-server` and `tt-cli` only through `explore`. An installed Time Tracker on the Mac belongs to the
  user, and so do its data and server. If it runs, a session waits until it quits. Ask the user before you quit it.
- If a system dialog is open, don't answer it and tell the user. `start` names it, and the tool sends no keys and no
  clicks into it. End the session, because you can't test much until the dialog is gone.
- Don't type a server URL other than the session's own into Settings, except an invalid one such as `http://` or
  `ftp://x`, or `http://127.0.0.1:1` for an unreachable server.
- Never delete or edit the lock files, and never use `pkill` or `killall`. Other checkouts run the same programs.
- Leave the system settings and keyboard layouts alone.
- End a session with `end` as soon as you stop using the screen. Think, read code and write notes between sessions.
- Don't edit repository files. Write notes, screenshots and replay files into a folder of your own under
  `~/.cache/agent-tmp`.
- If you were given an end time, set it, for example `export UI_EXPLORER_UNTIL=04:00`.

## A run

```sh
E=apps/swiftui/explore/explore
$E build                                   # once per checkout state; needs no screen
export UI_EXPLORER_SESSION=c1              # your own session name, instead of --session c1 each time
$E start --seed workday                    # waits for the screen, up to an hour; --server, --appearance Dark
$E tree                                    # windows, sheets, menus, the status item, the Quick Track panel
$E tree --grep button
$E find --id connection-summary.status --field value
$E find --role Button --contains "Stop tracking" --timeout 5
$E find --id quick-track.search --gone
$E click --role StaticText --name "Support inbox"
$E click --id menu.status --button right   # or --double, --hold cmd, --at 500,300
$E hover --contains "Start tracking"       # its tooltip needs a moment, see `hover --help`
$E drag --role StaticText --name "Support inbox" --to-at 900,500  # or --to-name; the app takes no drop yet
$E scroll --id day-overview.timeline --dy -300    # negative shows what is further down
$E key ctrl+alt+space                      # keys: a 7 return escape tab space backspace delete up down left right
$E key cmd+a backspace                     # home end pageup pagedown; modifiers cmd ctrl alt shift
$E type "code rev"
$E type -- -15                             # text that starts with a dash
$E steps "key cmd+a" "type 'code rev'" "expect --role Button --contains 'Code review'"  # stops at the first failure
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
$E status                                  # the phase, and the seconds left if this machine has a limit
$E end
```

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

The session has the app's default shortcuts, ⌃⌥T for the menu and ⌃⌥Space for Quick Track. macOS sends them to every
copy of the app, so a session waits while another copy runs. If somebody opens one later, the tool refuses these
keys. The app reads its data every 5 seconds while a window shows, so a change made with `cli` appears after that.

`fault` changes what the proxy between the app and its server does with the next matching requests: `fail` answers 503,
`hold-before` and `hold-after` keep a request before or after the server handled it until `fault release` or 25
seconds, `drop-after` lets the server commit and cuts the connection, and `invalid-protocol` answers like a healthy
server with another protocol version.

- Only one fault works at a time. A new one replaces the one before and lets the requests go on that it holds. The output
  says so, unless the old fault had done its job. Restarting the server drops the fault too.
- The app waits 5 seconds for an answer. If a write got none, it repeats the write once, but never a read. So use
  `--times 2` with `drop-after` to let it get no answer at all, although the server did the write.
- `hold-before` and `hold-after` with `--times 2` give no answer either if you release nothing for 10 seconds. With
  `hold-before`, the server hasn't done the write then. It still does if `fault release` or another fault comes within
  the 25 seconds, and never gets the request otherwise.
- The 503 of `fail` is an answer, so the app doesn't repeat the write. Use `--times 1`, the default, because a second
  fault would hit the user's next try.
- The app asks for the version only when it connects, and once more after a mismatch. To see its message about two
  versions, use `fault invalid-protocol GET /v1/health --times 2` and then `app restart`.

Good to know:

- A full `tree` is long. Write it to a file and search there, or use `tree --grep`.
- After `click` or `key` the app may still work, so read the result with `find`, which waits up to 10 seconds, and not
  with an immediate `cli`.
- If several elements match a `click`, `hover`, `drag` or `scroll`, it fails and lists them. An open task's name, for
  example, is in the sidebar and in the header, and some buttons contain a text with their own name. Add `--id` or
  `--role`, or choose one with `--nth`.
- `click` goes to the center of the element's frame. On a wide row the center can hit something else than you meant. Use
  `--at` then, with the numbers after @ in the tree.
- Quick Track's rows have the value `Highlighted`. For its header, look at the Stop button, `quick-track.stop`.
- With Finder in front, each click and key takes about a second, and `type` sends single keys.
- Some things are only in the screenshot: a date picker's date and time, the hour labels, folds without a gap length,
  colors and anything cut off. Check the picker with a screenshot before you save.
- Times are in the en_US format with AM and PM, whatever the Mac uses. `cli` prints and takes UTC.
- VoiceOver, several displays, sleep and the screen lock are out of reach. A locked screen would stop the other jobs on
  the Mac.

## What the automated tests cover

[Native UI tests](../ui-tests.md) says how to list the native tests, which run every night on local data and with a
server. They cover the main path of every feature, most of them with one worklog or two. The unit tests of `TrackerClient`
cover the stores with scripted replies, and those of the Rust crates cover the rules for times, days and overlaps.

What they leave open, and what you should look at:

- States that follow from several actions in a row, such as an edit after a midnight split after a restart.
- Whether the sidebar, the pill, the header, the overview, the menu and the status item agree after each change.
- Where the focus and the selection go after a dialog closes.
- What only a screenshot shows: clipped or overlapping text, wrong colors, empty space, a jump in the layout.
- How errors read, and whether the user can tell what to do next.
- Fast and unusual input: double clicks, keys during a request, a click outside, a second dialog.

## Charters

Each charter is a mission for about an hour of work in several sessions. It names the goal and the risks, lists what
looks like a bug but is decided, and leaves the steps to you. Two runs of the same charter should try different things:

- Before you start, choose an angle of your own, such as a kind of user, an unusual day, a risk from the list or a
  mix of two features. Write it into your log.
- If you know what earlier runs tried, choose something else.
- Drop your plan when something looks odd, and follow that.
- Compare the screen with `cli` after each write.

Exact steps belong in replay files, not in a charter.

These decisions hold in every charter, so none of this is a bug:

- A save sends what the user saw. If another client changed that, the save fails without a warning before it, and the
  draft stays. Saving again keeps failing until the user cancels and starts again.
- If the server gives no answer to two tries, the app says that it couldn't confirm the change, which may have been
  saved. Trying again is a new change and can create a second task.
- If the save works but the reload after it fails, the dialog closes and the app shows its old data as such.
- A dialog stays open when the connection changes. Its save then goes to the new data source and can fail.
- If another client changes an older worklog, the history and the day overview can take a minute to show it.

When something in the app should stay although a tester could take it for a bug, add it to "Not a bug" in the charter
that owns the folder. Don't describe there what the app or its code already shows.

- [Quick Track, the menu bar and the global shortcuts](charters/quick-track-and-menu-bar.md)
- [The day overview and its worklog actions](charters/day-overview.md)
- [Editing worklogs](charters/editing-worklogs.md)
- [Server outages, recovery and other clients](charters/server-outages.md)
- [Tasks, projects and the sidebar](charters/tasks-and-projects.md)
- [Archiving inactive tasks in bulk](charters/bulk-archiving.md)
- [Settings](charters/settings.md)
- [Appearance and layout](charters/appearance-and-layout.md)

The last paragraph of a charter lists the folders whose code it tests, for example `Features/MenuBar` for that folder in
the app and in `TrackerClient`. `charter_folders.py` fails when a folder in `Features` or `Shared` belongs to no charter
or to two, or doesn't exist. All other code belongs to no charter: `App`, `Infrastructure`, `Contracts`, the Rust crates
and the files directly in `Shared`. The folders don't limit a tester.
Most sections of Settings live in the folder of their feature, so try a section there too when its code changed.

## The nightly run

`nightly.py` decides which charter a night explores and sets the run up, so an agent only spends time on testing. Run it
from an up-to-date checkout of `main`, because it reads the charters there:

1. `nightly.py plan` compares `origin/main` with the commit that each charter explored last. It prints "nothing to do",
   or a charter with its changes and the next command. It chooses a charter that was never explored, then one that has
   been due for more than 7 days, then the one with the most changed lines. The others stay due.
2. Changes outside the charters' folders, such as in the Rust crates, are for the agent to judge. `nightly.py judged`
   records that, and makes the charters due that it names. Until then, `plan` lists the changes every night.
3. `nightly.py prepare` builds the commit in a worktree of its own and writes the brief for the testers, who also read
   [nightly-testers.md](nightly-testers.md). It deletes the files of the run before.
4. `nightly.py report` opens an issue with the label `exploratory-finding` for each confirmed finding. Everybody can read
   it, so its text, pictures and videos show only test data and no paths of this computer. It leaves out a video that is
   missing or larger than 10 MB, and opens the issue anyway.
5. `nightly.py finish` saves the explored commit, replays the open findings and removes the worktree. `--cut-off` leaves
   the charter due. No session starts that could last past the end time of 04:00, so stop exploring some time before
   that if the findings should be replayed. Those without a turn count as "couldn't run".

The user triages the issues, and their state decides what later runs do:

| Issue | Later runs |
| --- | --- |
| Open | Testers don't report it again, and `finish` runs its replay. The agent comments when it no longer occurs. |
| Closed as not planned or duplicate | The behavior stays. Testers don't report it again, and no replay runs. |
| Closed as completed | It is fixed. Testers report it again if it comes back. |

The state lies in `~/.local/state/time-tracker-explore`. On another Mac it starts empty, so each charter runs once more.
Set `EXPLORE_NIGHTLY_HOME` to a new, empty folder to try the script. After a feature folder moves to another charter,
delete that charter's commit from `state.json`, because it may not cover the folder's last changes.

These files are deleted, so the disk doesn't fill up:

| Files | Deleted by |
| --- | --- |
| Checkout and build, 2.6 GB | `finish`. If a run never got there, `plan` says so every night, and `finish --cut-off`, which replays the open findings first, or the next `prepare` deletes them. |
| Notes, logs, screenshots and copied videos of a run | The next `prepare`. Say in your report what was tried without a finding. |
| Session folders in `~/.cache/ui-explorer/tracker`, also of other explorations and with another `EXPLORE_NIGHTLY_HOME` | The first `prepare` after 7 days |

## Reporting

Keep a log of what you tried, so the gaps are visible as well as the findings. For each finding give:

- a title that names the wrong behavior;
- the charter and your angle, and a severity: `bug` (wrong data, lost work, a crash, a stuck state), `ux` (confusing
  but correct) or `docs`;
- the path of a replay file that shows it;
- what you expected and why, such as an ADR, a comment in the code or another place in the app that does it right, and
  what happened, with tree lines, `cli` output and a screenshot path;
- whether it happened again in a fresh session;
- a suspected cause with `file:line` if you found one, marked as a guess.

Report as findings only what you reproduced. List oddities that you saw once separately. End with what you covered
without a finding and what you couldn't reach.

Write a replay file for each finding, with `proves` before the step that shows the bug. `replay --help` describes the
format. [selftest.replay](selftest.replay) is an example, and it checks the tool itself after a change.

```sh
$E replay ~/.cache/agent-tmp/my-notes/*.replay    # all in one command, so they share the turns on the screen
$E replay apps/swiftui/explore/selftest.replay
$E replay --video ~/.cache/agent-tmp/my-notes/a.replay    # also records video.mp4 and prints its path
```

A video shows a problem over several steps, or a fix before and after it in a pull request. To compare two versions,
record the same replay in a checkout of each, and copy the first video before you record the second. Both get the same path.
