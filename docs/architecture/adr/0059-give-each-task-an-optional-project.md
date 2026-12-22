# 0059: give each task an optional project

## Status

Proposed

## Date

2026-12-21

## Context

The user works on several projects and wants to see the time each one took. Time is tracked in worklogs, and every worklog belongs to a task. The project could sit on the worklog, on the task, or on both.

Quick Track will find a project by its name, so two projects with equal names would be ambiguous. The server and every client run the same version and are updated together, so no older client has to keep working.

## Decision

- A task has one project or none, and the domain `Task` holds it as `Option<ProjectId>`. A worklog has no project of its own and counts for the project of its task. The same work for two projects is two tasks, and task names don't have to be unique.
- Moving a task to another project therefore moves all its time, including earlier time. To correct time tracked for the wrong project, the user moves the worklog to another task.
- A move carries the project the user saw, with "no project" as a valid value, and fails when the stored project differs ([ADR 0048](0048-let-the-server-refuse-stale-writes.md)). It doesn't check the task name, so a rename in the meantime doesn't block it. A move advances the task's `updated_at` like a rename; moving to the current project changes nothing. Running and archived tasks can move, and their worklogs stay as they are.
- An archived project keeps its tasks but takes no new ones: creating a task in it or moving one into it fails. A missing project fails too. Storage checks both in the write transaction, and `Project::takes_tasks` decides.
- Project names follow the rules of task names. No two projects can have the same name when case is ignored, and archived projects count too, so restoring one never causes a conflict.
- The domain decides which names are the same, in `ProjectName::matches`. Storage reads the names and compares them in the write transaction, under the write lock. A unique index can't express the rule, because SQLite folds only ASCII letters. A stored folded name with a unique index was the alternative. It would freeze today's folding in the data and need a migration for every change to it.
- Projects are archived, never deleted, so tasks and their time keep their project.
- A rename carries the reviewed name and fails when the stored name differs ([ADR 0048](0048-let-the-server-refuse-stale-writes.md)).
- Migration 9 adds the STRICT table `projects` and the nullable column `tasks.project_id`, which references it. Existing tasks get no project.
- The task response gets the task's project, which raises the protocol to 7. `GET /v1/tasks`, `/v1/state/daily-overview` and `/v1/state/worklog-range` also return all projects, archived ones included, from the same transaction as their tasks. There is no separate project read, so every task of these reads comes with its project. The local and the remote application keep the projects of the last such read. After a project write, the local application updates its list and the remote one reads the task list again.
- `POST /v1/projects` creates a project, `PATCH /v1/projects/{id}` renames it, `POST /v1/tasks` takes an optional `project_id`, and the `move_to_project` change of `PATCH /v1/tasks/{id}` moves a task. A stale move or rename answers HTTP 409 `conflict`. A missing or archived project and a taken name answer HTTP 400 `invalid_request`.

## Consequences

A worklog can't be billed to a project other than its task's. Changing that later needs a new column and a rule for existing worklogs.

A direct SQL write can store two equal project names, or put a task in an archived project, because no constraint guards these rules.

Every project write reads all projects. One person has few of them, so this costs less than keeping a second copy of each name.

An older build refuses a database at schema 9. All apps that share a local `tt.db` need the update together. Protocol 7 has the same effect for a server and its remote clients.
