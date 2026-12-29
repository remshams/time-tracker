# Tasks, projects and the sidebar

Mission: keep a growing list of tasks in order, as somebody with several projects would, and find out whether every task
stays where the user put it and can be found again.

Rules: [Create a task](../../README.md#create-a-task), [Change a task's project](../../README.md#change-a-tasks-project),
[Manage projects](../../README.md#manage-projects), [Edit a task name](../../README.md#edit-a-task-name),
[Archive and unarchive](../../README.md#archive-and-unarchive-tasks), [Task order](../../README.md#task-order), the
sidebar's part of [Today's totals](../../README.md#todays-totals) and
[ADR 0059](../../../../docs/architecture/adr/0059-give-each-task-an-optional-project.md).

Risks: a task in the wrong project, an action on another task than the clicked one, a wrong order, a selection that is
lost or jumps, a heading that disagrees with its tasks, a second task or project after a failed save, a dialog behind
another one.

Easy to miss:

- No seed has a project, and the sidebar is a plain list until one exists.
- New project… saves the project and the task separately, so one can succeed without the other.
- Active and Archived each remember a selection. Collapsed projects hide tasks, also the running one.
- Task names may repeat, project names may not, whatever their case. No client can archive a project yet.

Not here: archiving many tasks at once has its [own charter](bulk-archiving.md).

Folders: `Features/Navigation`, `Features/Presentation`, `Features/ProjectManagement`, `Features/Projects`,
`Features/TaskArchiving`, `Features/TaskCatalog`, `Features/TaskCreation`, `Features/TaskEditing`,
`Features/TaskGroups`, `Features/TaskIndicators`, `Features/TaskMove`, `Features/TaskRename`
