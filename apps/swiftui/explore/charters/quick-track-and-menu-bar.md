# Quick Track, the menu bar and the global shortcuts

Mission: find out whether somebody can run their day from the keyboard and the menu bar without ever opening the
window, and whether what they see there is always true.

Rules: [ADR 0057](../../../../docs/architecture/adr/0057-suggest-and-read-backdated-switch-times-in-the-rust-core.md) for
"Started earlier", [ADR 0074](../../../../docs/architecture/adr/0074-put-equal-names-first-in-a-task-search.md) for
the order of found tasks and
[ADR 0075](../../../../docs/architecture/adr/0075-read-a-project-after-a-hash-in-the-rust-core.md) for `#`.

Not a bug, in the menu bar:

- While the menu is open, its times run, but its rows, their actions and the text next to the icon stay as they were.
  If another client replaces the running worklog meanwhile, the time at the top says "Unavailable".
- `~` marks an old total. Without any total the menu says "Unavailable", and `-` stands next to the icon.
- An archived task in Today can't be started. Its submenu only copies its name and time.
- A left click on the icon stops the running task or starts the last tracked one. If that one is archived or gone, it
  opens the menu. It does nothing during a request or an outage.
- The last tracked task is saved for each server and for the local database. It stays when its worklog is deleted.
  Another task replaces it when that task's latest start moves later and is then after the remembered
  task's, also by a correction.
- A rounded duration goes to the nearest 15 minutes, so it can be `0m`.

Not a bug, in Quick Track:

- It doesn't list the running task or archived ones, and it ignores the sidebar's project filter.
- Nothing is highlighted while the typed name is the running task's, or while only the running task matches. A row that
  also creates a project is never highlighted on its own. Return beeps then.
- A new project is saved before its task, so it stays when the task fails.
- A tracking error shows in Quick Track while it is open, otherwise in the window. A closed window doesn't open for it.
- "Started earlier" takes a typed time that is still ahead as yesterday's only if that was at most six hours ago. If no
  time fits the interval from Settings, it suggests steps of five minutes. If it can't read the task's last worklog, it
  can offer a time that the switch then refuses.
- Its shortcut does nothing while the menu is open.

Risks: a wrong task starts or stops, a switch stores a wrong time, a key goes to the wrong window, a dialog or menu
shows old state, a shortcut dies.

Easy to miss:

- The dialog and the menus open over every app and every state of the window, and `cli` can change the data under them.
- "Started earlier" reads times in several forms, and its suggestions depend on what runs.
- The session starts with the default shortcuts, ⌃⌥T and ⌃⌥Space.

Not here: recording other shortcuts, also one that is taken, belongs to [Settings](settings.md).

Folders: `Features/MenuBar`, `Features/QuickTrack`, `Features/TaskCopying`
