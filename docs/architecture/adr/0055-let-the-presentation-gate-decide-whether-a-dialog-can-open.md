# 0055: let the presentation gate decide whether a dialog can open

## Status

Proposed. It partially supersedes the clauses of ADR 0032 and ADR 0036 listed under [Superseded clauses](#superseded-clauses). All other decisions in those records remain accepted.

## Date

2026-12-11

## Context

[ADR 0036](0036-let-dialog-stores-claim-a-presentation-gate.md) put the one-dialog-at-a-time rule into each dialog store's `canOpen`. Seven stores wrote the same line, `connection.confirmed && !gate.isClaimed`, and `TaskArchivingStore` wrote it into `canBegin`. Each store took a `ConnectionStore` only for that line. A new dialog store copied it again, and nothing stopped a copy from drifting.

The worklog actions had the same problem in the macOS app. The task history's row menu and the day overview's inspectors and block menu each listed Edit times, Move, Split and Delete, read four `canOpen` values and repeated the rule that a running worklog can't be deleted. The overview listed Split before Move; the history listed Move before Split.

## Decision

### The gate owns the rule

`PresentationGate` moves from `Shared/` to `Features/Presentation` in `TrackerClient`. It takes the `ConnectionStore` and answers `canPresent`: the connection is confirmed and no sheet or alert shows. It is the only place that combines the two.

The dialog stores drop their `ConnectionStore` and their `canOpen`. Their `open` checks `gate.canPresent`. A store keeps only a condition of its own: `WorklogDeletionStore.canOpen(worklog:)` adds that the worklog has ended, and `TaskArchivingStore` adds its own checks to `canArchive` and `canUnarchive`.

Views and the New Task command read `canPresent` from the gate, which the app puts into the environment. ADR 0036's rule that a disabled button doesn't repeat the check still holds: `open` checks again.

### One worklog action set

`Features/WorklogActions` in the app target holds `WorklogAction` and the `WorklogActions` view. The history's row menu and accessibility actions, the overview's inspectors, a block's menu and a block's accessibility actions all draw it with their own labels. The order is the history's: Edit times, Move, Split, a divider, Delete.

### Rejected alternatives

- **Keep `canOpen` on each store, forwarding to the gate.** Every store would still carry a property whose answer doesn't depend on that store, and a new store would copy it.
- **Keep the gate in `Shared/` and pass the connection as a closure.** `Shared/` holds helpers that no feature owns. A closure would hide the dependency on `Connection` from `feature-dependencies.toml`.

### Superseded clauses

This record replaces this clause of ADR 0032:

- "Decision": "`canOpen...` and per-task checks such as `canArchive(taskID:)` move to the dialog store." Whether a dialog can open moves to the gate; per-task checks stay on the store.

It replaces these clauses of ADR 0036:

- "A presentation gate in `Shared/`": the gate lives in `Features/Presentation` and depends on `Features/Connection`.
- "The rule lives in each store's `canOpen`": the rule lives in `PresentationGate.canPresent`.
- "No checks at call sites", first sentence: views and commands read `canPresent` from the gate, or a store's own check such as `WorklogDeletionStore.canOpen(worklog:)`, and call `open`.

## Consequences

A new dialog store takes the gate, claims it from `isPresented` and checks `gate.canPresent` in `open`. It doesn't take the connection.

The dialog stores' folders depend on `Features/Presentation` instead of `Features/Connection`. `Features/DayOverview` and `Features/WorklogHistory` in the app depend on `Features/WorklogActions`.

The day overview's menus and inspectors list Move before Split, as the history does.

Unit tests check the rule once on the gate, and `PresentationGateTests` checks that each dialog's `open` follows it.
