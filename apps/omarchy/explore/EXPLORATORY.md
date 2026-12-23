# Exploratory testing of tt-desktop

This is the recipe for an exploratory test session of the Omarchy app. A person or an agent runs it with
`explore.py`, which starts tt-desktop in a fenced session that stays up between commands. The charters
below point each session at the areas the automated tests cover least. Agents doing a charter read
this file and must not edit it.

## A run

1. Build, then run `apps/omarchy/explore/explore.py selftest`. It replays `selftest/*.replay` and checks
   the tool itself: seeds, the tree, keys, clicks in dialogs and menus, `tt-cli`, the local server and
   the network fence. Fix the tool before an exploratory session if it fails.
2. Run `apps/omarchy/explore/sweep.py --out <folder>`, about 4 minutes. It checks what needs no judgement:
   that the keyboard works after each dialog and menu closes, that dialogs fit at 640x420, 800x500 and
   1280x800, and that each footer hint's key does something. Confirm its faults before reporting them,
   and look at the screenshots it lists.
3. Run the charters below, one session each, in parallel if you like.
4. Write each finding as a replay file (see Reporting) and run `replay.py` on all of them from fresh
   sessions. Only the ones that fail at their last expectation are confirmed.

## Fences

- Every session runs in its own network namespace that has only a loopback interface. Use only
  `explore.py --session <name> up` to start one. Don't start tt-desktop, tt-server or tt-cli any
  other way.
- Never type a URL other than the one `up --server` prints into Settings, except as an invalid input
  (`http://`, `localhost`, `ftp://x`). The production server is out of bounds.
- Don't edit repository files. Write notes and screenshots only into the session's own directory or a
  scratch directory you were given.
- Use your own session name, so parallel sessions don't collide. Run `down` when you are done.
- The namespace blocks the network, not the file system. The user's own session bus stays reachable
  by its path, and through it systemd could start processes outside the fence. Never call `busctl`,
  `systemd-run`, `dbus-send` or similar from `exec`.

## The tool

Build once: `apps/omarchy/bin/build` and `cargo build --locked -p tracker-cli -p tracker-server-app`.
Besides what `bin/e2e` needs (sway, wtype, at-spi2-core, python-gobject), the tool needs
unprivileged user namespaces, `ip` from iproute2, curl for the selftest, grim for screenshots, and
`wayland-scanner`, a C compiler and libwayland-client to build `headless/pointer/` into `build/` on the first
`up`. That build is outside qmake and `bin/lint`. `--faketime` needs libfaketime.
`test_tools.py` holds the tools' unit tests; `bin/test` runs them. The tools share the headless
session setup in `apps/omarchy/headless` with the E2E harness.

```sh
E=apps/omarchy/explore/explore.py
$E --session a up --seed workday          # local database; or add --server for a local tt-server
$E --session a tree                       # what the window shows: role, name, [focused, disabled, selected]
$E --session a tree --grep worklog
$E --session a key l t Tab                # keys: j k l h space Return Escape Tab slash comma question
$E --session a key shift+a ctrl+q         # modifiers
$E --session a type "09:30"
$E --session a find --role heading --name "Edit times"          # waits up to 10 s
$E --session a find --contains "Edit times" --gone
$E --session a find --role "list item" --contains "0 to " --flag selected   # flags: selected, focused, checked, disabled
$E --session a find --role text --name "Task name" --field text            # print one field: role, name, flags, text
$E --session a tree --json --all          # one JSON object per node, hidden ones too, with extents
$E --session a click --role "list item" --contains "Code review" --button right   # or --double
$E --session a shot /path/to/shot.png     # look at it with your image reader
$E --session a cli tasks list             # tt-cli against the same data; fails when tt-cli does
$E --session a cli --field data.id tasks create "Spike"   # print one field of the JSON
$E --session a cli tracking start <task-id> --at 2026-12-08T09:00:00Z   # act as another client; --at goes after the subcommand
$E --session a server stop|start          # only in --server sessions: an outage
$E --session a app restart                # tt-desktop again with the same data and settings
$E --session a log app                    # the app's stderr
$E --session a down
```

Seeds: `empty`; `workday` (4 active tasks, one archived, worklogs yesterday and today, one across
the midnight before yesterday, Code review running for 25 minutes); `busy` (workday plus 40 long-named tasks, a Unicode name,
and a task with 42 worklogs over 14 days). Key names follow xkb: `space`, `Return`, `Escape`, `Tab`,
`BackSpace`, `Delete`, `slash`, `comma`, `question`, `Up`, `Down`.

`tree` reads the accessibility tree. Some things only show on screen, such as colours, eliding,
overlap and empty space: take a screenshot when the tree can't answer the question.

Known limits of the tool:

- `tree --grep` matches plain text, not a regular expression. Pipe `tree` into `grep -E` for alternatives.
- `click` finds a dialog's controls by assuming the dialog is centred, because Qt reports the dialog at
  0,0. Check with a screenshot when a click seems to miss, and use `click --at x,y` then.
- `ctrl+a` through wtype doesn't reliably select all text. Clear a field with `BackSpace` presses, and
  send them in separate `key` calls, since a burst can drop one.
- `type` can't send text that starts with `-`.
- Several sessions at once share the machine's CPU. If `up` fails while others run, read
  `<root>/logs` and try again. `up` prints the root: `$TT_EXPLORE_HOME/<name>`, by default
  `$TMPDIR/tt-explore/<name>` or `/tmp/tt-explore/<name>`. Keep that path short, since it holds the
  session's sockets.

The app reads tasks, tracking and today's totals every 30 seconds and after each of its own writes.
A change made through `cli` shows up after the next poll or `r`.

## What the automated tests cover

Qt unit tests (`apps/omarchy/tests`) drive each C++ store with a scripted gateway, so store logic is
covered well. Some of them load real QML views offscreen: the footer hints while no timer runs, `t`
refusing a start after the end, the selection staying on a worklog that an edit moves across midnight,
the timeline, and dialog layout at the smallest window size. The E2E tests
(`apps/omarchy/e2e/test_desktop.py`) drive the app on the local database, by keyboard apart from
opening context menus and choosing Rename and Delete in them: Space start, switch and stop, `n` create,
`e` rename, `a` archive and unarchive, `A` bulk archive, `/` filter, `t` edit the start of a completed
worklog, `m` move, `x` split a completed worklog, `d` delete, and the keyboard after a context menu
closes or opens a dialog.

`sweep.py` covers focus after each dialog and context menu closes, dialog fit at three sizes, and
footer hints against what their keys do. It runs by hand, not in CI.

Nothing automated covers: the QML views and key handling beyond those paths, server mode in the real
app, outages and recovery, changes from another client, the mouse beyond opening context menus and
choosing Rename and Delete in them, the footer hints while a timer runs (stop, greyed delete), running
worklogs in the dialogs, worklogs across midnight and invalid input beyond the cases above, cut-off
text and overlap that only a screenshot shows, long or unusual names, and quitting.

## Charters

Each charter is one session of about 40 minutes. Start from the seed it names, and restart from a
fresh `up` when the data no longer fits.

1. **Connection and outages** (`--server --seed workday`). Settings (`,`): test and connect with valid,
   invalid and unreachable URLs, switch to the local database and back, restart the app with the saved
   choice. Stop the server, then try every write (start, stop, create, rename, archive, edit, move,
   split, delete) and every dialog. Start the server again and measure how long until the app recovers
   and what the user has to do. Change data with `cli` while the app shows an older state, then write
   from the app over it (stop a timer another client already stopped, edit a deleted worklog, rename an
   archived task). Note how errors read.
2. **Tracking and the running worklog** (`--seed workday`). Start and stop with Space, Return, `s`, the
   tracking strip, its context menu and a double-click on a row. Open `t`, `x`, `m`, `d` and the context
   menu on the running worklog. Rename and archive the running task. Check that the timer, the title,
   the row, today's total and the day share bar agree, also across a stop and a start.
3. **Worklog editing edge cases** (`--seed workday`, then `busy`). Edit times with invalid input (25:00,
   9:5, letters, empty, end before start, a date in the future, a range over midnight), overlap with
   another worklog, split at the very start or end or outside the range, split a worklog across
   midnight, move to an archived task or to the same task, delete the last worklog of a day. Watch
   which worklog is selected afterwards and where the focus goes. Use `j`/`k` through many days in
   `busy`.
4. **Tasks and the sidebar** (`--seed busy`). Create and rename with empty, whitespace-only, duplicate,
   very long, Unicode and emoji names. Archive and unarchive, including the running task. Bulk archive
   with nothing to archive and with the running task inactive. Filter, then use `n`, `e`, `a`, Space and
   `l` while the filter is on; filter with no match; switch tabs with a filter. Scroll with `j` past the
   visible rows. Open `?`, then press other keys. Check selection after each change.
5. **Mouse, layout and dialogs** (`--seed busy`, also `up --size 800x500` and `--theme`). Start from the
   sweep's screenshots. Use each context menu item, not just Escape. Double-click a worklog. Click
   outside an open dialog; press keys while a menu is open. Screenshot the main view at the small size,
   and look for clipped text, overlap, unreadable colours and controls you can't reach.

## Reporting

Keep a running log of what you tried, so the gaps are visible as well as the findings. For each
finding give:

- a title that names the wrong behaviour;
- the charter, and a severity: `bug` (wrong data, lost work, crash, a stuck state), `ux` (confusing
  but correct) or `docs`;
- the path of a replay file that shows it (below);
- what you expected, what happened, and the evidence: tree lines, a screenshot path, `cli` output;
- whether it reproduced on a second try from a fresh `up`;
- a suspected cause with `file:line` when you found one, marked as a guess.

Report only what you reproduced. Put one-off or unconfirmed oddities in a separate list. End with the
paths you covered without finding anything, and the ones you couldn't reach.

A replay file holds the steps of one finding as `explore.py` commands, and expectations for the
correct behaviour. `replay.py` runs it in a fresh session: it fails while the bug is there and passes
once it is fixed. The fixed bug's file then becomes a test in `test_desktop.py`. Run
`replay.py --help` for the format; `selftest/local.replay` is an example. For a finding:

```text
# The keyboard works again after the tracking strip's menu closes.
up --seed workday
key j
key k
click --role button --contains "Stop Code review" --button right
expect --role "menu item" --name "Show task"
key Escape
expect-gone --role "menu item" --name "Show task"
key j
expect --role "list item" --contains "Support inbox" --flag selected --timeout 3
```

Put an `expect` before the step that shows the bug, as above, so a failure at the last line means
the bug and not a broken setup. Some faults need earlier navigation: the context menus only lose the
keyboard after `j` or `k`.
