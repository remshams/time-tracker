# tt-desktop: Time Tracker for Omarchy

![tt-desktop with a running task, today's totals and the worklog timeline](docs/screenshot.png)

`tt-desktop` is the Omarchy desktop app for Time Tracker. It shows your tasks, the running timer, today's totals and each task's worklogs on a timeline, and edits tasks and worklogs. It follows the current Omarchy theme while it runs, and every action has a key.

The Omarchy bar widget stays the status indicator and pauses tracking when the screen locks. `tt-desktop` has no tray icon. Closing it leaves a running timer running.

## Build and run

You need Omarchy (or Arch Linux with Hyprland), Rust 1.88 or newer, and Qt 6 (`qt6-base`, `qt6-declarative` and `qt6-wayland`).

```sh
apps/omarchy/bin/build           # debug build into apps/omarchy/build/tt-desktop
apps/omarchy/bin/build release   # release build
apps/omarchy/bin/test            # Qt Test unit tests, offscreen
```

To install the current checkout as an Arch package, so it shows up in the app launcher, run `python3 scripts/install-omarchy-app.py` from the repository root.

## Data source

By default the app opens the local database that the terminal client uses too. In Settings (`,`), choose Server and enter the full HTTP or HTTPS origin with its port, for example `http://<server-tailscale-ip>:<port>`. Test connection checks it, and Connect switches to it and saves the choice. A failed connection keeps the previous source. A server never falls back to the local database, and switching never copies data.

The settings live in `~/.config/tt-desktop/tt-desktop.conf`.

## Keys

| Key | Action |
| --- | --- |
| `j` `k` or `↓` `↑` | Select the next or previous task, or worklog in the worklog pane |
| `l` `→` / `h` `←` | Move to the worklogs / back to the tasks |
| `Tab` | Switch between Active and Archived |
| `Space` or `Return` | Start the selected task, or stop it while it runs |
| `s` | Stop tracking |
| `/` | Filter tasks; `Escape` clears the filter |
| `n` | New task |
| `e` | Rename the selected task |
| `a` | Archive or unarchive the selected task |
| `A` | Archive inactive tasks |
| `t` | Edit the selected worklog's times |
| `m` | Move the selected worklog to another task |
| `x` | Split the selected worklog at a time, and optionally move one half to another task |
| `d` | Delete the selected worklog |
| `N` | Open today's notes |
| `w` | Write the selected task's note for today |
| `y` | Copy the selected task's row for a spreadsheet |
| `r` | Reload |
| `,` | Settings |
| `?` | Show every key |
| `q` or `Ctrl+Q` | Quit. Tracking keeps running. |

The Split dialog cuts one worklog in two at a time you choose. The split time starts in the middle of a completed worklog, or at the last full minute of a running one. The date field appears only when the worklog spans more than one day. The earlier half keeps the worklog, and the later half of a running worklog keeps running. You can also move one half to another task, using the same search as Move.

## Today's notes

The Notes line at the top of the sidebar counts how many of today's tasks have a note. Click it or press `N` to open Today's notes: every task with time today, archived ones included, ordered by time today. Each row shows the time rounded to 15 minutes and the note.

On that page, `Tab` edits the next task's note and saves the one you leave, `Ctrl+Enter` saves, `Ctrl+D` saves and copies the row, `Escape` discards the draft or goes back to the tasks, and `Ctrl+Shift+C` copies the day. In the task list, `w` writes the selected task's note in a dialog with the same keys, and `y` copies the row. Both work only for tasks with time today. Leaving the page saves its draft. A draft that fails to save stays open: the page shows it when you come back, and `w` shows it with its error instead of opening another task's note.

A copy puts one line per task on the clipboard: name, rounded time and note, separated by tabs. A note with a line break or a double quote is put in double quotes, with each quote inside doubled, so it pastes as one cell that keeps its line breaks. Paste it into a spreadsheet with a cell selected. Copy day takes the stored notes, so an unsaved draft isn't in it. A save sends the note you saw along, so a note changed in another window or on another computer isn't overwritten; Reload shows the stored note. Until you press Reload or Escape, `Tab` tries the same save again and reports the conflict again. A draft started before midnight still saves to the day it began on.

Right-click a task, a worklog or the tracking strip for the same actions. Double-click a task to start it, or a worklog to edit its times.

## How it's built

The app is C++ and Qt Quick, built with qmake6. It links the Rust core through the C ABI of `crates/tracker-bridge`, the same library the macOS app uses. [ADR 0042](../../docs/architecture/adr/0042-build-the-omarchy-client-with-qt-quick-on-the-shared-c-bridge.md) explains the choice.

- `src/Bridge/RustTrackerGateway` runs every bridge call on one worker thread and answers on the GUI thread.
- `src/Features/<Feature>/` holds each feature's C++ store and its QML views. Stores depend on `src/Contracts/TrackerGateway.h`, so tests script the replies with `tests/FakeTrackerGateway.h`.
- `src/App/` holds the window and the views that combine several features: the sidebar, its task rows, the tracking strip and the status line.
- `src/App/TrackerSync` reads tasks, tracking and today's totals after connecting, after every write, at midnight and every 30 seconds.
- `src/Shared/Tokens.qml` holds the font sizes, spacing, opacities and fixed sizes the views use. `bin/lint` rejects number literals for font sizes, spacing, padding, margins, radii and opacities anywhere else. A new QML file in `src/Shared/` also needs a line in `src/Shared/qmldir`.
- `src/Shared/Theme` reads `~/.local/state/omarchy/current/theme/colors.toml` and reloads it when the theme changes. It reads Hyprland's `decoration:rounding` once at startup.
