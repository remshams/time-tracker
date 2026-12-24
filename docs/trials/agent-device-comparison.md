# agent-device compared with our UI explorer

Tried on the Mac mini on 2026-12-24 and 25, with macOS 27.3, Xcode 27.2 and agent-device 0.22.11. "Ours" is
`tools/ui-explorer` with `apps/swiftui/explore` from #558. "Trial" is
[`apps/swiftui/explore-agent-device`](../../apps/swiftui/explore-agent-device/README.md), which does the same work with
agent-device. It has two backends, XCTest and native (the accessibility interface).
[The security check](agent-device-security.md) is a separate document. This one has no recommendation.

Every number is from one or two runs on a Mac that other agents used at the same time. Read differences of a few tenths
of a second as equal.

## In short

- With XCTest, the trial runs our replays unchanged. 25 of 35 gave the reference verdict on the same line. Seven more
  differ from the reference in the same way as our own tool does today. Three differ from ours.
- agent-device doesn't left-click or press keys on macOS through XCTest. The trial does both with a C program of its own.
- The native backend left the pointer alone and mostly left the front app alone, and two sessions ran at once. It
  can't click a task in the sidebar or read the status menu, so only 10 of 35 replays gave the reference verdict.
- The trial needs 763 lines of code of our own, without tests, against 3,095 in our tool, which also has about 2,000
  lines of tests.
- **While I built the trial, the test app opened the real database twice.** See
  [Reliability](#5-reliability).

## 1. Features

"Own code" means that agent-device can't do it and the trial has code for it.

| Feature | Ours | agent-device, XCTest | agent-device, native |
| --- | --- | --- | --- |
| Start with test data | works | own code: agent-device refuses launch arguments on macOS | the same |
| Refuse the installed app | works | own code: copy with its own bundle ID, path check | the same |
| Read the main window | works | works | works, some roles have other names |
| Read sheets and Quick Track | works | works | works |
| Which element has the focus | works | own code | own code |
| Names of menu and menu item | works | no, except in the status menu, which takes three extra commands | no |
| Names in a pop-up or context menu | works | no | no |
| Status menu | works | works | no: `DEVICE_IN_USE` while a session holds the app |
| Left click, double-click | works | own code: agent-device says "Tapped", but nothing happens | buttons only; no tasks, rows or text |
| Right click | works | works | no, where I tried it |
| Date pickers | works | works, with own keys and clicks | not reached: the click that opens the sheet fails |
| Type text | works | works in a focused field | works |
| Plain keys, ⌘0 and other shortcuts | works | own code | own code, sent to the process |
| Global shortcuts | works | own code | own code, a key press for the whole Mac |
| Scroll | works at an element | at the middle of the window; one command didn't reach the end of a long list | no |
| Screenshot | app window | front window; the whole desktop if there is none | front window, without Quick Track |
| Hover, click and hold | works | not built; agent-device has hover only for the web | not built |
| Clipboard | works | works | no |
| `cli`, `server`, `fault`, `requests`, `log` | works | works, through our `time_tracker.py` | the same |
| Screen turn, time limits, cleanup after a crash | works | own code | own code |
| Leaves pointer and front app alone | no | no | pointer yes; the app comes to the front at launch and once did with a sheet |

The left click fails because agent-device's runner calls `XCUICoordinate.tap()`, which is a touch, on macOS. Its right
click uses `rightClick()` and works. A `click()` there would probably fix it. I didn't try that, and the current `main`
branch still has `tap()`.

## 2. Replays

The trial reads our `.replay` files as they are. The parser and the verdicts take about 130 lines. Converting to
agent-device's own `.ad` format would have lost the app commands, the expected failures and our verdicts, so I didn't
build it.

The seven replays to start with. "Ours" is a rerun on the same day, not the reference:

| Replay | Reference | Ours | XCTest | Native |
| --- | --- | --- | --- | --- |
| `quicktrack-late-open` | FAIL:10 | FAIL:10 | **PASS** (3 of 3) | BROKEN:4, status menu |
| `menu-shortcut-blocked` | FAIL:17 | same | same | BROKEN:5, status menu |
| `edit-two-digit-year` | FAIL:16 | same | same | BROKEN:8, click |
| `selection-not-scrolled` | FAIL:20 | same | same | same |
| `overview-shows-raw-url` | FAIL:9 | same | same | same once, FAIL:4 once |
| `no-clicks-recovers` | PASS | PASS | PASS | BROKEN:3, click |
| `selftest` | PASS | PASS | PASS | BROKEN:14, status menu |

The table shows undisturbed runs. Our tool's first runs of `quicktrack-late-open` and `edit-two-digit-year` failed on an
earlier line. A window of another app caused the second one; I don't know what caused the first. XCTest broke twice on
`no-clicks-recovers`, at least once because of another app. Its first run of `edit-two-digit-year` stopped at line 10,
because the trial couldn't read the focus yet.

All 35, with the best undisturbed run of up to four with XCTest and one full round with native:

| Result | XCTest | Native |
| --- | --- | --- |
| Same verdict and line as the reference | 25 | 10 |
| Not the reference, but the same as our tool today | 7 | 2 |
| Different | 3 | 23 |

**The seven that changed for both tools** are `split-ignores-typed-minute`, `edit-ignores-typed-minute`,
`return-does-not-split`, `edit-return-opens-calendar`, `outage-total-looks-current` and
`start-in-outage-says-nothing-running`, which now pass, and `edit-return-after-digit`, which stops one line earlier. The
app's sources are the same as in the reference run. I ran each once with our tool and didn't find out what changed, so
these bugs may depend on timing or on the state of the Mac.

**The three that differ with XCTest:**

- `quicktrack-late-open`: cause unknown. The trial sends the shortcut as a system event and our tool through XCTest. The
  trial also runs extra commands to read the open status menu. Either could hide the bug.
- `connect-hides-settings`: gap in agent-device. It doesn't give the names of the items in a pop-up menu.
- `edit-old-row-disappears`: gap in agent-device. `scroll` didn't move the list to its end, so the "Load older" button
  stayed out of reach. A loop in our layer could work around it.

**The 23 with native:** 16 stop at something the backend can't do (12 at a click, 4 at the status menu). One didn't run,
because I started the same replay in another round at that moment. The other six:

- `last-tracked-wrong` and `since-step-offers-overlap` read the status item, which the backend doesn't see.
- `history-stale-after-outage` and `edit-return-after-digit` didn't find a new task in the sidebar within 15 seconds,
  `overview-shows-raw-url` didn't find the day overview within 10, and `idle-overview-stale` passed. I didn't find the
  cause. The app may refresh later when it isn't in front.

## 3. Measurements

The same script ran with each tool. Seconds per command, including the start of the command line program:

| Command | Ours | XCTest | Native |
| --- | --- | --- | --- |
| Session start, on the screen | about 3 (derived) | 3.7 to 5.0 | 1.4 to 2.1 |
| Session start with a server | not measured | 8.1 | 2.7 |
| `tree` | 0.15 to 0.19 | 0.30 to 0.33 | 0.22 to 0.27 |
| `find` | 0.15 to 0.18 | 0.31 | 0.21 |
| `click` | 0.73 | 0.49 (own code) | 0.38 to 0.58 |
| `key` | 0.15 | 0.16 (own code) | 0.20 (own code) |
| `type support` | 0.37 | 1.71 | 0.16 |
| `shot` | 0.72 | 0.79 | 0.19 |
| `scroll` | 0.58 | 0.88 | doesn't work |
| Shortcut with Finder in front | **10.3** | 0.18 | 0.18 |
| `type abc` in Quick Track with Finder in front | **31.0** | 1.28 | 0.16 |
| `end` | 2.35 | 0.99 | 0.59 |
| Whole script, seconds of screen time | 84.6 | 27.8 | 9.1 |

About 62 of our tool's 84.6 seconds are three steps with Finder in front, where it waited about 10 seconds per key. The
reference run was much faster at this, and I don't know why. The native script does less, because its scroll fails.

Seconds of screen time per replay, from undisturbed runs:

| Replay | Ours | XCTest | Native |
| --- | --- | --- | --- |
| `menu-shortcut-blocked` | 33.1 | 25.2 to 26.1 | stops |
| `quicktrack-late-open` | 21.8 | 14.5 to 15.4 | stops |
| `selection-not-scrolled` | 18.4 | 18.1 to 23.2 | 12.6 to 13.4 |
| `selftest` | 16.9 | 16.2 | stops |
| `edit-two-digit-year` | 16.5 | 13.5 to 13.9 | stops |
| `no-clicks-recovers` | 15.7 to 15.8 | 15.2 to 15.8 | stops |
| `overview-shows-raw-url` | 13.5 | 14.2 to 14.9 | 9.9 |

The first XCTest snapshot after the runner was built took 11 seconds.

**Two sessions at once:** two native sessions ran together in one screen turn. Each kept its own data, Finder stayed in
front after the launches and the pointer didn't move. A global shortcut isn't sent to one copy, and I didn't try one
here. Our tool allows one session per turn. I didn't try two XCTest sessions, which share the pointer and the keyboard.

The trial holds the screen lock for native sessions too, because the app comes to the front when it starts.

## 4. Lines of code

Counted with one script. "Code" leaves out blank lines, comments and tests.

| Part | Lines | Code | Tests in the same files |
| --- | --- | --- | --- |
| Ours: core, Rust | 4,205 | 2,470 | 1,159 |
| Ours: macOS driver, Swift and scripts | 703 | 579 | |
| Ours: settings and wrapper for Time Tracker | 65 | 46 | |
| Ours: session tests | 923 | | |
| Ours: test helpers in `examples` | 202 | | |
| **Ours, without `time_tracker.py`** | **6,098** | **3,095** | |
| Trial: `explore.py` | 783 | 633 | none |
| Trial: `keys.c` and `launcher.c` | 146 | 120 | none |
| Trial: wrapper and `package.json` | 11 | 10 | |
| **Trial, without `time_tracker.py`** | **940** | **763** | |
| Used by both: `time_tracker.py` | 391 | 304 | |

With agent-device, all of `tools/ui-explorer` could go (6,033 lines), and the settings and wrapper too. The trial's layer
would replace it. That layer does sessions, the screen turn, matching and replays again, in less detail. It has no tests,
and it lacks `hover`, `click --hold`, `scroll --dx`, `tree --json` and `start --wait`, so a finished version would be
larger. agent-device itself is code that somebody else maintains but that we would have to read at every update.

A third way is to keep our core and use agent-device as another driver. I didn't try it.

## 5. Reliability

**The real database was opened.** For two sessions, about five minutes, an early version of my launcher didn't pass the
test arguments on correctly, and the test copy opened `~/Library/Application Support/Time Tracker/tt.db`. I saw it from
the contents of the window. The sessions had pressed the Window menu, ⌘0 and the status menu shortcut, and had edited
nothing. The file's size and its date of 21 December are unchanged, and there is no write-ahead log. This was a mistake
in my code. It was possible because agent-device can't pass arguments, so a wrong step leads to the real data.

The launcher now exits unless the session's data is set, and every start checks the arguments of the running process. I
tested starts without a launch file, with an empty one and with other arguments, and agent-device's own relaunch, which
gets the test data but loses the status item. When the launcher refuses, agent-device still reports "Opened".

**Errors that mislead**

- A left click with XCTest takes 5.5 seconds, says "Tapped" and does nothing. A click on the menu bar without a window
  says "Tapped (-inf,-inf)".
- After the app was killed, XCTest gives an empty tree marked "sparse" without saying that the app is gone. Native says
  "app is not running" at once.
- After the daemon was killed, a new one doesn't know the app. `find` finds nothing, or the error asks for a bundle ID.

**Hangs and flaky runs**

- One `type` in Quick Track ended with `runner_main_thread_timeout`, and the session held the screen for 71.6 seconds.
  The rerun was fine.
- Other apps, which came to the front without taking the screen lock, broke up to seven of the 35 XCTest
  replays in one round. All of them ran through in a later round. They disturbed our tool too: one start failed, one
  replay failed and one click was refused.
- The trial checks what lies under the pointer in the same program that clicks. For clicks that agent-device does
  itself, another window can come in between.

**What stays running**

- After a normal end, nothing.
- When agent-device's daemon was killed, `xcodebuild` and the runner went on. When the trial's supervisor was killed, the
  app and the runner went on. `end` or the next start stopped them. I didn't kill our tool's processes to compare.

**What stays on the disk:** `~/.agent-device` despite the variables that should move it, the trial's own folder, and one
preference file per app copy, which the trial now deletes.

## 6. What an agent sees

The same step, `tree --grep "Code review"`, shortened to three lines each. Ours:

```text
Window "Code review" #tracker @410,132 1100x760
      StaticText #task-details.name value="Code review" @774,208 146x30
  StatusItem "Tracking: Code review" #menu.status value="45 minutes" @1418,3 72x24
```

The trial with XCTest:

```text
        Group 'Code review' @410,135 1100x760
            StaticText 'Code review' #task-details.name @774,211 146x30
    StatusItem 'Tracking: Code review' #menu.status value='45 minutes' @1418,3 72x24
```

The trial formats these lines itself. agent-device prints JSON, or a text tree with references such as `@e12`. In its
XCTest tree a container takes over the label of something inside it, so a search by name finds more elements. Its text
elements have a label where ours have a value. The native tree has no status item.

A step that can't work, a click on a sidebar task with native:

```text
agent-device click: UNSUPPORTED_OPERATION unsupported-device-backend: no pressable accessibility element at the point
```

## 7. Dependencies, licence and releases

- MIT licence. No runtime dependencies and no install scripts. It needs Node, and Xcode to build its runner.
- Created on 2026-01-31, with 306 versions on npm. 15 stable releases came between 7 and 24 December.
- One person wrote most of it.
- 0.22.0 of 10 December moved macOS into a separate plugin and removed `startAgentDevice()`. Later 0.22 versions have
  commits marked as breaking for the SDK and the providers, and `swipe` lost an argument. Pinned versions are
  needed.
- About 30 issues in its repository concern macOS.
- Our tool depends on Rust crates and Xcode, and on nobody else's release plan. New macOS and Xcode versions are ours to
  handle.

## 8. Planned next steps

None of this was built. The column for ours is a judgment from its structure.

| Step | Ours | With agent-device |
| --- | --- | --- |
| Several steps per command | to build | to build in our layer; agent-device has `batch`, which can't include our keys, clicks and app commands |
| Several replays per screen turn | to build | to build in our layer; two native sessions at once did work |
| Known findings, coverage list | to build | the same work, independent of the driver |
| Merrylights or another macOS app | a settings file and an app script | the core of the layer fits, but `explore.py` and `launcher.c` contain Time Tracker names and need a split |
| iOS apps | needs a new driver | agent-device's main use, with simulators and devices; not tried here |

The gaps in this document are gaps on macOS. They say nothing about iOS.

## 9. Not tried

- iOS, Merrylights and any other app.
- `.ad` scripts, `batch`, the MCP server and the agent skills of agent-device.
- Hover, drag, and two XCTest sessions at once.
- A corrected click in agent-device's runner, or a newer version than 0.22.11.
- Killing our own tool's processes in the middle of a session.
- Long sessions. The longest trial session took a little over a minute.
- Tests and mutation checks for the trial's code.
