# Tasks, projects and the sidebar

Mission: keep a growing list of tasks in order, as somebody with several projects would, and find out whether every task
stays where the user put it and can be found again.

Rules: [ADR 0059](../../../../docs/architecture/adr/0059-give-each-task-an-optional-project.md).

Not a bug:

- Two tasks may have the same name. Two projects may not, whatever their case, and archived ones count too.
- New project… saves the project and then the task. If the second save fails, the project stays.
- "Yesterday" and the task order follow the start of a worklog, not its end.
- An empty project shows only in Active, like an empty No project once there is a project. An archived project shows
  only where it has tasks.
- A project's time includes its archived tasks.
- Starting a task doesn't expand its project. Creating, moving, restoring or showing one does.
- The project filter isn't saved. The total and the bar still cover the whole day, and the filtered project can't be
  collapsed. The selected task stays selected when the filter hides it.
- Hiding a task deselects it while several are selected. If none would be left, the one that was selected first stays
  open, as a single hidden task does. ⌘-click can't deselect the last task.
- With several tasks selected, the context menu only moves them, and no start is offered in the toolbar.
- Dragging a selected task drags all selected ones. Dragging another one moves only that and keeps the selection.
- A drop outside the sidebar's projects, or on the task's own project, does nothing.
- Several tasks move one after the other. After a failure the moved ones stay moved, and the next try moves the rest.
- Starting, creating, moving, restoring or showing a task of another project turns the filter off.
- Archiving asks first, and restoring doesn't. A restored task isn't started, and the tab stays.
- A failed restore opens the window if it is closed.

Risks: a task in the wrong project, an action on another task than the clicked one, a wrong order, a selection that is
lost or jumps, a total that disagrees with its tasks, a second task or project after a failed save, a dialog behind
another one.

Easy to miss:

- No seed has a project, and the sidebar is a plain list until one exists.
- Active and Archived each remember a selection. Collapsed projects hide tasks, also the running one.
- No client can archive a project yet.

Not here: archiving many tasks at once has its [own charter](bulk-archiving.md).

Folders: `Features/DailyTotals`, `Features/Navigation`, `Features/Presentation`, `Features/ProjectManagement`,
`Features/Projects`, `Features/TaskArchiving`, `Features/TaskCatalog`, `Features/TaskCreation`, `Features/TaskEditing`,
`Features/TaskGroups`, `Features/TaskMove`, `Features/TaskRename`
