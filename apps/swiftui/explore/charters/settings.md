# Settings

Mission: change every setting the way a curious user does, and find out whether each one takes effect in the
sidebar, the menu bar and Quick Track, survives a restart and never says something that isn't true.

Rules: [Connect to a server](../../README.md#connect-to-a-server), [Task order](../../README.md#task-order),
[Default project](../../README.md#default-project), the start of
[Menu navigation](../../README.md#menu-navigation-and-task-actions) for the shortcuts,
[Pause tracking](../../README.md#pause-tracking-when-the-screen-locks), and what
[Today's totals](../../README.md#todays-totals) and [Started earlier](../../README.md#started-earlier) say about their
settings.

Risks: a setting that isn't saved or doesn't apply, a refused shortcut that replaces the old one, both shortcuts dead
after a conflict, a tested connection that looks like the one in use, a failed Connect that loses the old connection.

Easy to miss:

- Test connection changes nothing, and Connect saves only what worked. Everything else saves at once.
- Which server URLs you may type is in the [rules for testers](../README.md#rules-for-testers). `--server` gives you a
  working one and the empty local database to switch between.
- A recorded shortcut works in every app while the session runs. Over Finder the tool only presses
  combinations with ⌃⌥, so record one of those to test it there, and restore the defaults afterwards.
- The switch for the automatic pause can be tested, the pause itself can't.

Not here: a server that fails while it is in use belongs to [server outages](server-outages.md), and what the shortcuts
open belongs to [Quick Track and the menu bar](quick-track-and-menu-bar.md).

Folders: `Features/GlobalShortcuts`, `Features/Settings`, `Features/TrackingAutomation`
