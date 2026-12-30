# UI explorer

An agent or a person tests a real app here one command at a time: start it with its own data, look at the elements and
screenshots, click and type, and decide what to try next. What turns out to be a bug goes into a replay file, which
anybody can run again.

This folder knows no app. It is a Cargo workspace and an Xcode project of its own, so it can move to another repository
as it is.

| Part | Job |
| --- | --- |
| `core` | The command line in Rust: sessions, the screen lock, time limits, element matching and replays. It builds and tests without a Mac. |
| `drivers/macos` | A small Xcode project that launches a macOS app through XCTest, sends the input, and reads elements and screenshots. `Recorder.swift` is the library for [videos](#videos). |
| The app's folder | `explorer.toml`, a script for test data, the test missions and usually a short wrapper. It lives next to the app. |

## How the parts work together

```mermaid
flowchart LR
  You[Agent or person] -->|explore click| Command[Command<br/>one short process each]
  Command -->|command-7.json| Driver
  Driver -->|answer-7.json| Command
  Driver -->|clicks, keys, screenshots| App[Tested app]
  Supervisor -->|starts, watches, stops| Driver
  Supervisor -->|holds| Lock[Screen lock]
```

A session is one run of the app, from `start` to `end`. The core runs in two ways during that time:

- **A command**, such as `click`, does one thing, prints the result and exits. `steps` does several things.
- **The supervisor** is the same program in the background. `start` launches it. It holds the screen, starts the driver,
  and cleans up at the end.

A turn is the time in which a supervisor holds the screen. It has one session, or the sessions of several
[replays](#replays).

Four files describe the parts:

| File | Says | One per |
| --- | --- | --- |
| [PROTOCOL.md](PROTOCOL.md) | What the core and a driver say to each other | tool |
| `driver.toml` | How to build, start and clean up a driver | platform |
| `explorer.toml` | Which app to test, its scripts, when it is ready, and which keys are safe | app |
| `machine.toml` | How sessions share the screen with other jobs, see [Limits](#limits) | computer, optional |

For example, `explore click --role Button --name New` does this:

1. The core asks the driver for the `tree`, which holds all elements with their positions.
2. It looks for a button with the name New. If there is none, it asks again, for up to 10 seconds. If several match,
   the command fails and lists them, unless `--nth` chooses one.
3. It works out the center of the element. If the element is out of sight, disabled, or covered by a sheet, dialog, menu,
   popover or another window of the app, it asks again for up to 2 seconds, because a dialog may just be closing. Then
   the command fails and names the reason.
4. It sends the driver a `click` with that point.
5. The driver checks that it still controls the right app and that no other app's window lies there. Then it clicks.

`hover` and `scroll` find their element the same way, but also accept a disabled one, because pointing at it and
scrolling over it still work. With `--at 500,300`, the core skips steps 1 to 3 and takes that point, for example to
click a disabled button. `find` accepts several matches and prints the first one.

The core doesn't wait for what the click changes. Use `find` for that. Commands from `[commands]` in `explorer.toml`
never reach the driver. The core runs the app's script for them.

## A session

The examples call the program `explore`, as the wrapper of an app would.

```sh
explore build                           # the driver and the app; needs no screen
export UI_EXPLORER_SESSION=search       # your own session name, instead of --session search each time
explore start                           # waits for the screen, up to an hour, and says who has it
explore tree --grep Button              # plain text, not a pattern
explore click --role Button --name New
explore type "a new note"
explore find --id status --field value  # waits up to 10 seconds
explore shot /tmp/a.png
explore steps "key cmd+f" "type groc" "expect --role Button --contains Groceries"
explore end
```

`steps` runs several steps in one command and stops at the first one that fails, which it names. Each step is one
argument, written like a line of a [replay](#replays), so `expect`, `let` and `equal` work too.

`explore --help` lists every command, and `explore <command> --help` its options. Run `start` in the background if your
shell has a time limit, because it can wait long.

Exit codes: 1 means that the command failed and the session goes on, 2 that the command itself is wrong, and 3 that no
session runs. An element that doesn't appear is a 1.

A session's folder is `~/.cache/ui-explorer/<app>/<session>`. It holds the logs and
messages of the last session with that name.

### Limits

Sessions take turns, whatever app or checkout they belong to. A session without a command for 150 seconds ends.
`start --idle` changes that time. By default there is no other limit, which fits a computer that shares its screen with
nobody.

If other jobs use the same screen, such as UI tests, tell the tool about them in `~/.config/ui-explorer/machine.toml`:

```toml
[screen]
break_seconds = 15          # stay off the screen between two turns; default: 0
max_session_seconds = 480   # how long a turn may last; default: no limit
lock = "~/Library/Caches/agent-screen/screen.lock"   # the file that the other jobs lock with flock; default: none
```

- A waiting session prints who has the lock at the start, when the owner changes, and every 5 minutes with the time so
  far. It takes the name from the lock file, so other jobs should write theirs into it.
- The screen lock has no waiting line. A job that asks for it every 5 seconds gets its chance in a break of 15.
- The cleanup takes up to 60 seconds more than `max_session_seconds`. Both together should be shorter than the time after
  which the other jobs give up.
- The file belongs to the computer. No option or variable overrides it, because an agent can't see who else waits.
- `start` prints the limits that apply, so a missing file gets noticed.

With `UI_EXPLORER_UNTIL=04:00`, the screen is free at 04:00. No session starts that could last longer. Without
`max_session_seconds`, a session ends in time for its cleanup.

When the core, its supervisor process or the driver crashes, the others notice, quit the app and free the screen. If
somebody kills the supervisor, the driver quits the app by itself, and `end` removes the session's data. If the driver
hangs at that moment, the app stays on the screen until the next session stops it. Stopping `start` before the app runs
ends the session.

### What the tool refuses

- **Input to another copy of the app.** After each launch, the driver and then the core compare the path of the
  controlled process with `app` in `explorer.toml`. The driver repeats this before each command. If the path differs,
  the session ends and sends no input. That is why an installed copy can keep running with its own data, unless the app
  has global shortcuts.
- **Global shortcuts that another copy gets too.** If `explorer.toml` names them in `keys.global`, no session starts
  while another copy of the app runs. It names the copy and waits without the screen until the copy quits, up to an hour
  or `--wait`. Then it gives up, and later files of the same `replay` command look only once. The driver looks again
  right before the launch and before it sends one of these keys. A copy that it finds then isn't waited for.
- **Clicks that would hit something else.** Only one element may match, or `--nth` chooses one. It must be visible, in
  the window's scrolled area, and not under a sheet, menu, dialog or another window of the app. The driver also
  refuses a point where another app's window is on top.
- **Keys for another app.** When another app is in front, plain keys work only while the tested app shows an element from
  `keys.receivers`.
- **Keys under a system dialog**, such as a question about a download or a permission. `start` names an open one, and
  only the user may answer it. The app's own sheets, alerts and menus still get keys.

## Replays

`explore replay FILE...` runs each file in a session of its own, with a new driver, app and data:

```sh
# The search finds a note by a part of its title.
start --data many
key cmd+f
type groc
proves expect --role Button --contains "Groceries"
```

Write the expectations for the correct behavior, and put `proves` before the step that shows the bug. A failure there
prints `BUG CONFIRMED`, and one before it prints `BROKEN`. A click that several elements match is always `BROKEN`,
because it says nothing about the app. `explore replay --help` describes all kinds of lines, the verdicts and what a
failed replay saves.

Give one command all the files you want to run. Their sessions share turns on the screen, so the break comes after each
turn and not after each file:

- With `max_session_seconds`, a turn lasts that long. When the time is over in the middle of a file, the file starts
  again in the next turn, because its result would say nothing. Only a file that has a whole turn and still needs longer
  is `BROKEN`.
- Without a limit, all files share one turn. Sessions of other apps and checkouts wait until it is over.
- When the app, the driver or the supervisor crashes, the next file still runs, if necessary in a new turn.
- Stopping the command also ends its session, except with `--keep`.
- Each file keeps its session folder, `replay-` and the file's name, until a replay of that name runs again. If several
  files of one command have the same name, the later ones get a number, such as `replay-search-2`.

### Videos

`explore replay --video FILE...` also records the app while each file runs, and prints where `video.mp4` lies in the
session's folder.

- The video shows only the app's own windows, dialogs, menus and panels on gray, and the pointer. It needs no
  permission, because the driver loads a small library into the app, and macOS lets an app record itself.
- The status item's menu is in the video, but not the item itself, because macOS draws it in the menu bar. During the
  recording, macOS replaces the window's buttons with a badge. So the driver ignores the warning "Invalid view
  geometry" while it records, also one of the app.
- It is cut to the part of the screen that the app used and to its last minute. A launch in the middle of a file starts
  it again.
- Each input waits 0.7 seconds, so that somebody can follow. That can hide a bug that needs fast input.
- If the recording fails, the replay prints `no video` with the reason and keeps its verdict. There is also no video if
  the app doesn't run at the end of the file, for example after a crash, or if another copy of the app ran meanwhile,
  because macOS would show that one too.
- The next replay of the same name deletes the video, so copy it if you need it longer. `--keep` doesn't go with `--video`.

## Connect an app

1. Write an `explorer.toml` next to the app. Relative paths start at its folder, and all scripts run there.

   ```toml
   name = "notes"                                 # for `front notes` and the folder of the sessions
   app = "../build/Debug/Notes.app"               # a test build. Cleaning up stops every process of this path
   driver = "../tools/ui-explorer/drivers/macos"

   [scripts]                                      # in any language
   build = ["./notes-data", "build"]
   check = ["./notes-data", "check"]
   prepare = ["./notes-data", "prepare"]
   clean = ["./notes-data", "clean"]

   [launch]                                       # all optional
   menus = [["Window", "Notes"]]                  # menus to choose after each launch
   wait_for = [{ id = "status", name = ["Ready", "Offline"] }]
   ready_seconds = 15                             # raise it for an app that needs longer until then
   prepare_seconds = 60                           # raise it for a slow `prepare` script

   [keys]                                         # all optional
   receivers = [{ id_prefix = "panel." }, { role = "Menu" }]
   global = "ctrl+alt"                            # keys with these modifiers work over the other app of the
                                                  # driver, and reach every copy, so only one may run

   [commands.data]                                # commands that only this app has: `explore data list`
   run = ["./notes-data", "data"]
   help = "read or change the session's data"
   # after_end = true                             # also works after the session

   [replay_variables]
   FIRST = "Groceries"                            # $FIRST in replay files
   ```

   An element description has `role`, `id`, `id_prefix`, `name`, `contains` and `value`, like the options of `find`. A
   list means any of its values.

2. Write the four scripts. Each one can read `UI_EXPLORER_FOLDER`, the session's folder, and store its own files there.
   Their exit codes mean the same as those of the tool. The file `launched` there lists the process ID of each launch, for
   example to find crash reports.

   | Script | When it runs | What it does |
   | --- | --- | --- |
   | `build` | `explore build` | Builds the app. |
   | `check` | Before the session waits for the screen, without a session folder | Gets the options after `start` and refuses wrong ones, so nobody waits an hour for a typing error. |
   | `prepare` | Once the session has the screen | Gets the same options, creates the test data and prints the JSON below. |
   | `clean` | At the end, also after a crash, perhaps twice | Stops servers and deletes what lies outside the session's folder. It gets 10 seconds. |

   ```json
   {
     "arguments": ["-ui-testing", "YES"],
     "environment": {"NOTES_DATABASE": "/…/notes.db"},
     "resize": {"hook": {"notification": "notes.resize"}, "default": [1100, 760]}
   }
   ```

   Give each argument a value. macOS can start an app without its window when a name without one comes first.

   **The app must use the session's own data and preferences because of these arguments and variables.** Otherwise the
   session changes the user's real data. The tool can't check that. `resize` is optional. The macOS driver posts it as a
   distributed notification with the size.

3. Write a wrapper that sets `UI_EXPLORER_SETTINGS` to the `explorer.toml` and runs the `ui-explorer` program.

The app needs no test target. For a macOS app that no script has to build, let `build` do nothing.

## The macOS driver

`drivers/macos/build` needs Xcode, and the Mac needs the permissions that XCTest UI tests always need. Run the driver
where it was built. macOS asks the user for confirmation when a copied test runner starts.

The driver is a UI test bundle without a target app. Its `run` script writes the app's path into the test configuration,
so XCTest launches this very bundle, also while another copy with the same bundle identifier runs.

Its limits:

- The driver finds the order of the app's windows by comparing their frames with the list of macOS. If two windows have
  the same frame, it can't tell which one is in front, so a click on the one behind hits the other.
- `resize` needs a hook in the app. With one, every session starts with the default size, which macOS also saves for the
  installed copy of the app. The default size comes back at `end`, but only while the app still runs. Dragging, tooltips
  and several displays are untested.
- A screenshot shows the app's windows, menus and status items on gray. Another app's window in front of them is in the
  picture too.
- A video needs an app that macOS lets load other libraries and write into the session's folder: one without the hardened
  runtime and the sandbox, such as a local debug build.
- An open or save panel may be in the video and show the names of folders on this computer.
- The clipboard gets its old content back when the session ends normally, but not when somebody kills the driver.

## Work on the tool

```sh
cd tools/ui-explorer
cargo fmt --check && cargo clippy --all-targets -- -D warnings
cargo test
drivers/macos/build
```

`core/tests/sessions` runs whole sessions of the real program against a fake driver that crashes, hangs or launches
the wrong app. It needs no screen, and runs on Linux too.

`drivers/macos/check/run` runs a session of the real driver with a tiny app of its own. It checks that the driver refuses
input beside another copy of the app, plain keys for another app, keys under a system dialog, and a click under another
window. It also checks that it records a video, but none beside another copy of the app. It needs a Mac and the screen for
about a minute. Run it after a change to the driver or the core.

Be careful with mutation tests. The tool stops processes by their path, and a mutant can make a path match too much.
`.cargo/mutants.toml` leaves out the worst ones. Still, run cargo-mutants on `processes.rs`, `settings.rs`,
`supervisor.rs`, `session.rs`, `app.rs` and `commands.rs` only in a container or on a throwaway machine.
