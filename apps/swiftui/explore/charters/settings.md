# Settings

Mission: change every setting the way a curious user does, and find out whether each one takes effect in the
sidebar, the menu bar and Quick Track, survives a restart and never says something that isn't true.

Not a bug:

- Test connection changes nothing, and Connect saves only what worked. After a failure the old connection stays.
- All settings are saved on this Mac only, also with a server.
- The automatic pause is off at first. Unlocking starts a new worklog, and only if the pause stopped the timer. Starting
  or stopping a task, another connection, turning it off or quitting cancels that.
- Restore default shortcuts changes both shortcuts.
- A shortcut stops working on a keyboard layout without its key, with an error in Settings, and works again after a
  switch back.
- The running task isn't always first in the task order, because the start of the latest worklog counts.
- The New task dialog opens with the project of the sidebar's filter, or of the heading it was opened from, instead of the
  default project. Quick Track ignores the filter and creates tasks in the default project unless `#` picks another.
- While the data source doesn't have the default project, or it is archived, Settings shows No project and new tasks get
  none. The choice stays saved and applies again once the project is back.

Risks: a setting that isn't saved or doesn't apply, a refused shortcut that replaces the old one, both shortcuts dead
after a conflict, a tested connection that looks like the one in use, a failed Connect that loses the old connection.

Easy to miss:

- Everything except the connection saves at once.
- Which server URLs you may type is in the [rules for testers](../README.md#rules-for-testers). `--server` gives you a
  working one and the empty local database to switch between.
- A recorded shortcut works in every app while the session runs. Over Finder the tool only presses
  combinations with ⌃⌥, so record one of those to test it there, and restore the defaults afterwards.
- The switch for the automatic pause can be tested, the pause itself can't.

Not here: a server that fails while it is in use belongs to [server outages](server-outages.md), and what the shortcuts
open belongs to [Quick Track and the menu bar](quick-track-and-menu-bar.md).

Folders: `Features/GlobalShortcuts`, `Features/Settings`, `Features/TrackingAutomation`
