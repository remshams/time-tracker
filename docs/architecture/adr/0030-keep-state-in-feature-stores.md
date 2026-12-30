# 0030: keep state in feature stores

## Context

One session object held the state of every feature in the macOS app, and a second one copied it for the views. Each new value needed changes in both.

## Decision

- Each piece of shared state has one owning `@Observable` store in its feature's folder. The store holds it as `private(set)` and changes it through its own methods. Others read it there and keep no copy.
- User actions are methods on the store of the feature that owns them. Views get stores from the SwiftUI environment.
- A store sends its own requests right away and disables only its own controls meanwhile.
- `TrackerSync` runs what spans features: polling, sleep and wake, and connection changes. It also sends the one request for the task list and today's totals, because the answer goes to all stores, in a fixed order.
- A store calls another store directly when that forms no cycle. It reaches `TrackerSync` through a closure that `TrackerFeatures` passes, because a direct call would form one.
- Stores assign a value only when it changed, because Observation reports equal assignments too. They keep derived values stored, because a computed one redraws its readers after every change of its inputs.
- `DisplayClock` is the one timer for running times, `PresentationGate` the one rule for whether a dialog can open, and `ReloadRule` the one rule for reloading worklogs.

## Rejected alternatives

- **Protocols that `TrackerSync` implements, or a shared hub for actions.** Protocols add a file and a test double each. A hub keeps the cycle.
- **The totals request in `DailyTotalsStore`.** That store would then load the task list for the whole app.
- **A timer in each store.** Each would repeat the rules for visibility and sleep.
- **A change counter in the task list, so other clients' edits show at once.** It needs changes from storage to bridge, and a delay of a minute is fine for one person.
- **Reloading worklogs with every poll.** It sends a week of worklogs every 5 seconds, almost always unchanged.
