# 0074: put equal names first in a task search

## Status

Proposed. It partially supersedes [ADR 0009](0009-task-search.md) for the order of search results. [ADR 0075](0075-read-a-project-after-a-hash-in-the-rust-core.md) adds the tasks found through their project's name to the search of active tasks, after these results.

## Date

2026-12-28

## Context

ADR 0009 orders search results by recent activity alone. Quick Track ([ADR 0044](0044-show-quick-track-in-a-non-activating-panel.md)) highlights the first result, and Return starts it. If "Design review" ran more recently than "Review", typing "Review" and Return started "Design review", although the user had typed the whole name of the other task.

The core, the terminal UI and `tt-cli` each combined the matching and the ranking themselves, so a change to the order in one of them would have missed the others.

## Decision

- Tasks whose name equals the search text come first. `TaskName::matches` compares them without case, as it does for project names, and the spaces around the search text don't count.
- Several tasks with the same name, and all other matches, keep the order of ADR 0009 among themselves. An empty search has no equal names and keeps its order.
- `search_tasks` in `tracker-application` matches and orders. The search of active tasks, the destinations for moving a worklog, the terminal UI's task views and `tt-cli tasks list --search` all call it.

### Rejected alternative

- **Rank by the quality of the match**, such as names that start with the search text or contain it as a word. ADR 0009 left such a score because a task used long ago could come before one used today. An equal name is the only case in which the search text says which task the user means.

## Consequences

A task that nobody used for a long time comes first when its whole name is typed. While the user types a longer name, a shorter task name that equals the text so far is first for that moment.

The rules for keeping a selection don't change. Clients that select the first result, such as Quick Track, now select the equal name. The terminal UI's task views and the move and split dialogs of `tt-desktop` still keep a selected task while it matches, so the selection can stay on another task than the first.

The sidebar filter of `tt-desktop` isn't a ranked search. It keeps the order of the sidebar.
