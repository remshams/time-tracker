# Quick Track, the menu bar and the global shortcuts

Mission: find out whether somebody can run their day from the keyboard and the menu bar without ever opening the
window, and whether what they see there is always true.

Rules: [Quick Track](../../README.md#quick-track), [Menu bar clicks](../../README.md#menu-bar-clicks-and-task-colors),
[Menu navigation](../../README.md#menu-navigation-and-task-actions) and
[ADR 0057](../../../../docs/architecture/adr/0057-suggest-and-read-backdated-switch-times-in-the-rust-core.md) for
"Started earlier".

Risks: a wrong task starts or stops, a switch stores a wrong time, a key goes to the wrong window, a dialog or menu
shows old state, a shortcut dies.

Easy to miss:

- The dialog and the menus open over every app and every state of the window, and `cli` can change the data under them.
- "Started earlier" reads times in several forms, and its suggestions depend on what runs.
- The session starts with the default shortcuts, ⌃⌥T and ⌃⌥Space.

Not here: recording other shortcuts, also one that is taken, belongs to [Settings](settings.md).

Folders: `Features/MenuBar`, `Features/QuickTrack`, `Features/TaskCopying`
