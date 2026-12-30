# 0059: give each task an optional project

## Context

The user wants to see how much time each project took. Time is tracked in worklogs, and every worklog belongs to a task. The project could belong to the worklog, to the task or to both.

## Decision

- A task has one project or none. A worklog has none of its own and counts for its task's project. The same work for two projects is two tasks, and tasks may share a name.
- Moving a task to another project therefore moves all its time, also earlier time. To correct time that was tracked for the wrong project, the user moves the worklog to another task.
- Projects are archived, never deleted, so tasks keep their project. An archived project takes no new tasks.
- Two projects can't have the same name, whatever the case, because the user picks a project by typing its name. Archived projects count, so restoring one never causes a conflict.
- Storage compares the names in Rust, under the write lock. No constraint in the database guards the rule against direct SQL writes.
- There is no separate read for projects. The task list, the daily overview and the worklog range return the projects from the same transaction as their tasks.

## Rejected alternatives

- **A project on the worklog, or on both.** Every worklog already has a task, which says what the work was for. Adding one later needs a new column and a rule for the existing worklogs.
- **A unique index on the name.** SQLite folds only ASCII letters. An index on a folded copy of the name would need a migration whenever the folding changes.
