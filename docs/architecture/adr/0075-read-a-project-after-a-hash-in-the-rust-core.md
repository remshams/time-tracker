# 0075: read a project after a # in the Rust core

## Status

Proposed. It partially supersedes [ADR 0009](0009-task-search.md) and [ADR 0074](0074-put-equal-names-first-in-a-task-search.md) for the search of active tasks, which now also finds tasks through their project's name, and for the move and split dialogs of the macOS app, which use that search.

## Date

2026-12-29

## Context

Since tasks have a project ([ADR 0059](0059-give-each-task-an-optional-project.md)), two tasks can have the same name. Quick Track needs a way to say which project is meant, for finding a task and for creating one, without leaving the keyboard. tt-desktop will need the same later.

A project name can have several words, and the user types only the start of one. The text can stand before or after the task's name, and `#123` usually names an issue.

## Decision

- `task_query` in `tracker-application` splits a typed text into the task's part and the project's. It is a pure function over the text and the projects, so a client reads each keystroke without waiting for a request. `tt_bridge_read_task_query` exports it. Each match comes with the text that picks it, so a client that offers the matches never writes a `#` itself.
- The first word that starts with `#` begins the project. The project takes as many of the following words as a project matches, and the rest belongs to the task. If none matches, all of them name a new project, as typed.
- Every typed word must start a word of the project's name. An equal name comes first, then names that start with the text, then the others. Among equals the caller's order decides, and Quick Track passes the project tracked last first. The start of "No project" matches as well, after the projects.
- `#` followed by a digit stays part of the task's name, unless the words are a project's whole name. Without any project, every `#` does.
- The search of active tasks also finds tasks through words of their project's name, after all tasks whose own names match. Both groups keep the order of ADR 0074. A picked project limits the search to its tasks, and then only their own names count. Otherwise `release notes #rel` would find every task in "Release 2027" with "notes" in its name.
- A new task can have the name of a task in another project, but Quick Track offers it only after a `#`. Without one, any active task with the typed name hides the row that creates it.
- The move and split dialogs of the macOS app use the search of active tasks too, so a destination is found through its project's name. They don't read a `#`. While nothing is typed, they show the destinations below their projects. A typed text gives one list in the search's order, because Return moves the time to the first match.
- Return never creates a project by itself. Quick Track highlights the row that creates one only after the user moved to it.

### Rejected alternatives

- **Match any letters of a project's name**, as the task search does. `#ace` would pick Acme, and a new task would land in the wrong project.
- **Send the raw text to the search and return the project with the result.** The project would lag behind the text while a request runs, and a failed search would leave the meaning of the text unknown.

## Consequences

The move and split dialogs of `tt-desktop`, the terminal UI and `tt-cli` search task names only, as before.

While `#glo` could mean the project "Global code", the text `#glo code` picks it instead of the task "code" in Globex, because the longest match wins. For the same reason, `notes #Globex Europe` means the task "notes Europe" in an existing project Globex, so Quick Track can't create "Globex Europe". The project menus with New project… can.

A project whose name starts with a digit is found by another word of its name or by its whole name.

The project and the task are two writes. When the task fails, the project stays, and the same text then finds it.
