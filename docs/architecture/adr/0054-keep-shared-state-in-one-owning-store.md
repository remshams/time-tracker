# 0054: keep shared state in one owning store

## Status

Proposed. It partially supersedes the clauses of ADR 0035, ADR 0038 and ADR 0053 listed under [Superseded clauses](#superseded-clauses). All other decisions in those records remain accepted.

## Date

2026-12-11

## Context

The macOS window's detail pane shows the day overview or the selected task. [ADR 0053](0053-record-read-failures-on-the-connection-store.md) left that choice in `TaskCatalogStore` as `showsDayOverview`, next to the task list, the tab and the selection. Three things followed:

- The catalog guarded its tab change, its selection, its task list update and its remembered selections on the overview, although none of them is about the overview.
- `DetailDestination(catalog:)` derived the detail pane from the catalog.
- The catalog called a `selectionChanged` closure after each tab or selection change. `TrackerFeatures` pointed it at the history reload and the overview, which both hold the catalog, so the stores formed a cycle through the closure.

The package already reads other stores directly where that forms no cycle (ADR 0035), and the menu bar observer follows its stores through one `Observations` loop. A settable closure on a store hides who changes what. Several package stores still use one for a command that `TrackerSync` runs, because `TrackerSync` needs those stores when it is created.

## Decision

Each piece of shared state has one owning store. The owner holds it as `private(set)` and changes it only through its own methods. Other stores read it from the owner and keep no copy, and no other type assigns it.

- `NavigationStore`, in `Features/Navigation`, owns what the detail pane shows: `pane` is `.dayOverview` or `.task`. Views call `showDayOverview()` and `showTask(id:)`, and `TaskCreationStore` shows a created task through `show(_:)`. The store derives `DetailDestination`, `shownTaskID` and `shownTask`, which are `nil` while the overview shows. It lives as long as the app and isn't saved across launches.
- `TaskCatalogStore` keeps the task list, the order, the tab and each tab's selected task, which only the package reads. It knows nothing about the overview. A loaded task list reports to the history only a change of the selected task's latest start or running worklog; the history observes a change of the shown task itself, so one path decides each reload.
- `WorklogHistoryStore` and `DayOverviewStore` each read `NavigationStore` in one `Observations` loop. The history drops its pages while no task shows and loads the first page once when a task shows again. The overview loads only while it shows and the window is visible. `TrackingPill` reads the shown task from `NavigationStore`.
- `scripts/swift-style.py` rejects a stored `var` of a `*Store` class in `apps/swiftui/Sources` or `apps/swiftui/TrackerClient/Sources` that other types can assign, unless it is `private` or `private(set)`. This covers settable closures such as the `selectionChanged` hook. A declaration may stay assignable when it or the comment line above it carries `owned-state-exception:` with a reason. The existing `TrackerSync` commands on `ConnectionStore`, `DailyTotalsStore`, `QuickTrackStore`, `TrackingStore` and `TrackingAutomationStore`, the auto-resume cancel, the Quick Track beep, the global shortcut registration and the Settings connection draft carry one.

### Superseded clauses

This record replaces these clauses:

- [ADR 0035](0035-put-user-actions-on-feature-stores.md), "Closures where the environment can't reach": "such as reloading the history after the selection changes". The history observes `NavigationStore` and reloads on its own. A store still gets a closure for a `TrackerSync` command and marks it with an `owned-state-exception` comment.
- [ADR 0038](0038-move-the-remaining-feature-rules-out-of-tracker-sync.md), "Showing a created task": "`TaskCatalogStore.showTask(_:)` changes the tab and selection". `NavigationStore.show(_:)` changes them through the catalog and shows the task, and `TrackerFeatures` passes it to `TaskCreationStore`.
- [ADR 0053](0053-record-read-failures-on-the-connection-store.md), "Superseded clauses": "The catalog reports each tab or selection change through one `selectionChanged` closure, which `TrackerFeatures` points at the history reload and the day overview." The closure is gone; the history and the overview observe `NavigationStore`.

## Consequences

- The catalog has no overview guards, and `TaskCatalog` depends on no other feature. `Navigation` depends on `TaskCatalog`; `WorklogHistory`, `DayOverview` and `Tracking` depend on `Navigation`.
- The history and the overview react one main actor turn after the change instead of inside it. A task list that `TrackerSync` takes in may reload the history first; the observation then sees the same task and doesn't load it again. Until the history catches up, it reports no rows and a load for the newly shown task, and drops a page reply for the task it held, so no frame shows the previous task's rows. After dropping a reply it forgets that task, so the observation reloads whichever task shows next, even when the user returned to the same task before the observation ran. Tests wait for the request instead of checking the state right after the call.
- The catalog's selection stays set while the overview shows. Code that needs the shown task reads `NavigationStore`, not the catalog.
- A new store with assignable state fails the Swift style check until the state moves behind a method or the declaration gives a reason.
