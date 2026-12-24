# 0018: compose resource state in client workflows

## Status

Partially superseded on 11 October 2026 by [ADR 0019](0019-read-coherent-workflow-state.md). Selected task-list and daily totals refreshes now use coherent aggregate routes. Independent resource contracts, guarded writes, resource observations, command recovery and lifecycle remain accepted.

Partially superseded by [ADR 0031](0031-remove-server-revisions-from-writes-and-reads.md) for revisions paired with observations, Rust remote command preflights and move-destination guards, and revision matching for running projection; all other decisions remain accepted.

Partially superseded by [ADR 0048](0048-let-the-server-refuse-stale-writes.md), which removes the connection write block that task and tracking commands kept until a coherent refresh.

Partially superseded by [ADR 0029](0029-send-native-requests-directly.md) for the Swift session's preflight reads, operation states and generation checks; all other decisions remain accepted.

Partially superseded by [ADR 0068](0068-return-the-task-list-from-the-bridge-refresh.md) for the C bridge's separate resource reads and refresh status; all other decisions remain accepted.

Accepted and implemented on 9 October 2026. This implements [issue #18](https://github.com/remshams/time-tracker/issues/18) on top of the validated protocol-3 route refactoring in [PR #17](https://github.com/remshams/time-tracker/pull/17). The implementation request authorizes this stack before the base PR merges.

## Context

[ADR 0017](0017-separate-http-resources-from-client-refreshes.md) split HTTP resources, but internal tracker snapshots still joined task catalogs and tracking. Reports, history pages and command responses carried that state across the native bridge. The TUI attached the same catalog and tracking state to every completed request. Those attachments hid which reads each workflow needed.

## Decision

Remove the broad Rust and Swift tracker snapshot types, the protocol snapshot DTO, the bridge snapshot export and the TUI application snapshot. Keep protocol 3, HTTP routes, response shapes and the database schema unchanged.

The remote client retains separate task and tracking observations. An observation pairs its value with the opaque revision returned by its own read. An absent observation means unloaded; a loaded empty catalog and loaded idle tracking remain distinct. Reports and history keep their scoped data and revision.

Clients select their refresh dependencies. `Tasks` and `Tracking` read independently. `TaskList` selects a coherent catalog and tracking pair. `DailyTotals` selects report and tracking; `TaskListWithTotals` also selects the catalog. The Rust coordinator stages selected responses, validates them and compares revisions before adopting them together. It retries reconciliation once. Failed reads or exhausted reconciliation retain all previously confirmed observations.

Commands retain their own safe preflight dependencies, reviewed values, timestamps and request IDs. A caller cannot remove a command guard by selecting fewer display resources. Original receipts describe committed domain outcomes and never advance resource revisions. A validated successful receipt remains successful when a subsequent recovery read fails. Task and tracking commands retain the existing connection write block until a coherent refresh succeeds. Scoped correction and move commands retain their independent exact-worklog and destination guards, including before catalog initialization. Lost or invalid receipts remain uncertain, with the existing identical-request retry and guarded recovery.

The C bridge exports separate resource reads and refresh status. Commands return affected task or worklog values and optional original receipt metadata. Swift's worker performs a selected refresh and captures each required observation in one serialized operation. Feature workflows compose task-list or daily-totals state in Swift; reports, history and commands carry no task-list attachment. A report remains valid when task labels are missing. Running projection requires a matching report and tracking revision and the expected active-worklog anchor.

The TUI completes requests with their focused outcome. Its controller publishes the resources required by that request before applying the outcome. Confirmed tracking writes remain successful when a later refresh fails. The TUI then reports that tracking was saved and the display may be stale, while retaining the last coherent observations. Returning to the task list explicitly refreshes the catalog and tracking pair. Report rows use task IDs and optional labels, preserving totals if label resolution fails. The CLI resolves labels explicitly where its established JSON output requires them.

Use names that identify the value and its role. Resource reads retain `Observation` names, feature compositions use `Resources`, and cached application values use task or tracking state names. `WorklogPageAdoption` names the local history transaction values needed to update the requested task's latest-work start, the active worklog and the active task's latest-work start. `WorklogPage.adoption` is absent for independent remote pages. Reserve snapshot terminology for values deliberately captured and held fixed, such as menu presentation, session timezone rules and a database read transaction.

Local initialization and recovery return task items and active tracking as separate values from one SQLite transaction. A selected task-list totals read also uses one transaction. Reports, archive operations and history retain only the transaction values their adoption requires. Correction, deletion and move results continue adopting committed worklog and activity values without a post-commit read. Independent remote history has no local transaction adoption state; an unloaded tracking cache must never become a synthetic idle observation.

## Lifecycle and failure invariants

The Swift session owns publication, while its worker owns serialized bridge access and disposal. Operations move from queued to executing to completed; cancellation or replacement invalidates publication through the existing connection and selection generations. Closing the worker queues disposal after its operations. Older connection candidates, history responses and command refreshes cannot replace a newer session's resources.

A saved command and a later display refresh have separate results. The session completes the saved edit, then publishes refreshed resources if its generation is still current. If the refresh fails, it retains confirmed display values and reports stale connection state. It does not resubmit the saved command.

Resource isolation must preserve active-task protection, exact worklog comparisons, archive preview expiry, atomic switches and history cursor invalidation. Shared transport limits, sanitized errors and the existing connection policy remain in force. The change adds no network destination, persistent receipt store or exported credentials.

## Consequences

Resource dependencies and freshness are explicit. Timer and report reads avoid loading unrelated catalogs. Controllers have more typed reads and some feature-specific composition, while Rust continues owning reconciliation and command recovery.

The main regression risks are missing an implicit refresh dependency, publishing only part of a selected group, or treating a receipt as current state. Tests cover independent reads, failed refresh retention, revision races, missing metadata, stale intent and committed outcomes after recovery failures. The [architecture diagrams and bridge method table](../diagrams.html) describe the implemented ownership and retain the stated scope of historical quality measurements.
