# Appearance and layout

Mission: find the window, dialog or menu that looks broken with somebody's real data, in light and in dark. Judge by
screenshots, because the tree doesn't show what is cut off or unreadable.

Rules: [Design tokens](../../README.md#design-tokens), and `TaskColor` in
[`TaskIndicator.swift`](../../TrackerClient/Sources/TrackerClient/Features/TaskIndicators/TaskIndicator.swift) for the task
colors.

Not a bug:

- Two tasks can have the same color.
- A long name is cut off with "…" where a tooltip has the full one. To see it, `hover` over the name, wait
  with `find --role HelpTag`, and take a `shot`, because the tree doesn't have its text. Sidebar rows often show none,
  for a reason nobody knows yet. Then look for `.help` in the code, or `toolTip` for the menu.
- The window and the menu show tasks as `H:MM:SS`. Project headings, the total next to the menu bar icon and narrow
  views show `H:MM`.
- A right-click in the toolbar opens a menu only on the tracking pill, and the buttons always show only icons.

Risks: text that overlaps, is clipped or lacks contrast, a button pushed out of view, a dialog larger than its window, a
layout that jumps when a message or a spinner appears, two places that show the same thing differently.

Easy to miss:

- The window's content can't get smaller than 760x480, and the toolbar comes on top. Dialogs, the menu and
  Quick Track don't follow its size.
- `busy` has many tasks with long names, but no project. A name can have 256 characters, without a space or in another
  script. Long durations and long error messages stretch a layout too.
- Errors, empty lists and progress have layouts of their own. The `empty` seed, `--server` and `fault`
  bring them up.
- `--appearance` sets light or dark for a whole session, so look at the same places in two sessions.

Not here: whether the blocks of the day overview are at the right place belongs to [its own charter](day-overview.md).

Folders: `Features/TaskIndicators`, `Shared/DesignTokens`, `Shared/Dialog`, `Shared/Durations`, `Shared/ErrorBanner`,
`Shared/IconButtons`, `Shared/ProgressPresentation`, `Shared/TaskIndicators`, `Shared/TextFitting`
