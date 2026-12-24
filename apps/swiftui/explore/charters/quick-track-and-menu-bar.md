# Quick Track, the menu bar and the global shortcuts

Mission: find out whether somebody can run their day from the keyboard and the menu bar without ever opening the
window, and whether what they see there is always true.

Rules: [Quick Track](../../README.md#quick-track), [Menu bar clicks](../../README.md#menu-bar-clicks-and-task-colors),
[Menu navigation](../../README.md#menu-navigation-and-task-actions) and
[ADR 0057](../../../../docs/architecture/adr/0057-suggest-and-read-backdated-switch-times-in-the-rust-core.md) for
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
