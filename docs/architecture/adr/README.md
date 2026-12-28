# Architecture decision records

This directory holds the architecture decisions for Time Tracker. Each record is one Markdown file named `NNNN-kebab-title.md`, numbered in decision order. Records use a lightweight format with five sections: Status, Date, Context, Decision, and Consequences.

## Rules

- A record starts as Proposed. Once a decision is approved, its status changes to Accepted.
- Accepted records are immutable. Fixing a typo is fine; changing what was decided is not. Write a new record instead.
- When every decision in a record changes, write a new record and mark the old one Superseded. The old record keeps its content and gains a Status note pointing at the replacement, for example `Superseded by ADR 0009`.
- When only part of a record changes, mark it `Partially superseded by ADR NNNN; all other decisions remain accepted.`
- When a record replaces all or part of an older one, the two link to each other. The new record doesn't need to list the replaced clauses.
- The table below is the index. When you add a record, add its row. `scripts/adr.py check` compares the file names, headings, rows and citations.
- Another branch can take your record's number first. After a rebase, run `python3 scripts/adr.py renumber`. It gives your record the next free number and rewrites its citations.

## Index

| Record | Title | Status |
|---|---|---|
| [0001](0001-record-architecture-decisions.md) | Record architecture decisions | Accepted |
| [0002](0002-task-timestamps-and-ordering.md) | Task timestamps and list ordering | Accepted |
| [0003](0003-canonical-timestamp-precision.md) | Canonical timestamp precision | Accepted |
| [0004](0004-paginated-worklog-history.md) | Paginate worklog history by cursor | Partially superseded by ADR 0006, ADR 0007, ADR 0017 and ADR 0024; all other decisions remain accepted. |
| [0005](0005-worklog-correction.md) | Correct worklog timestamps without overlap | Partially superseded by ADR 0006, ADR 0007, ADR 0017 and ADR 0024; all other decisions remain accepted. |
| [0006](0006-local-minute-tui-timestamps.md) | Local-minute TUI timestamps | Partially superseded by ADR 0061; all other decisions remain accepted. |
| [0007](0007-completed-worklog-deletion.md) | Delete completed worklogs | Accepted |
| [0008](0008-move-worklogs-between-tasks.md) | Move worklogs between tasks | Partially superseded by ADR 0017; all other decisions remain accepted. |
| [0009](0009-task-search.md) | Search and rank tasks by recent activity | Partially superseded by ADR 0074; all other decisions remain accepted. |
| [0010](0010-share-tui-application-requests.md) | Share TUI application requests across local and remote modes | Partially superseded by ADR 0021 and ADR 0031; all other decisions remain accepted. |
| [0011](0011-use-one-tui-event-loop-with-a-fixed-redraw-tick.md) | Use one TUI event loop with a fixed redraw tick | Accepted |
| [0012](0012-share-client-query-and-failure-policies.md) | Share client query and failure policies | Partially superseded by ADR 0013 and ADR 0031; all other decisions remain accepted. |
| [0013](0013-remove-remote-archive-candidate-fingerprints.md) | Remove remote archive candidate fingerprints | Partially superseded by ADR 0031; all other decisions remain accepted. |
| [0014](0014-scope-mutation-checks-to-task-changes.md) | Scope mutation checks to task changes | Partially superseded by ADR 0015, ADR 0058, ADR 0062 and ADR 0064; all other decisions remain accepted. |
| [0015](0015-use-github-hosted-runners-for-ci.md) | Use GitHub-hosted runners for CI | Partially superseded by ADR 0025, ADR 0058, ADR 0062, ADR 0064 and ADR 0065; all other decisions remain accepted. |
| [0016](0016-configurable-inactive-task-archiving.md) | Configurable inactive task archiving | Partially superseded by ADR 0017, ADR 0029 and ADR 0031; all other decisions remain accepted. |
| [0017](0017-separate-http-resources-from-client-refreshes.md) | Separate HTTP resources from client refreshes | Partially superseded by ADR 0019, ADR 0024 and ADR 0031; independent resources and guarded writes remain accepted. |
| [0018](0018-compose-resource-state-in-client-workflows.md) | Compose resource state in client workflows | Partially superseded by ADR 0019, ADR 0029, ADR 0031, ADR 0048 and ADR 0068; observations, command recovery and lifecycle remain accepted. |
| [0019](0019-read-coherent-workflow-state.md) | Read coherent workflow state | Partially superseded by ADR 0031; all other decisions remain accepted. |
| [0021](0021-share-concrete-client-backend.md) | Share the concrete client backend | Accepted |
| [0022](0022-consolidate-application-and-repository-contracts.md) | Consolidate application and repository contracts | Accepted |
| [0023](0023-enforce-reviewed-intent-at-application-boundaries.md) | Enforce reviewed intent at application boundaries | Partially superseded by ADR 0029; all other decisions remain accepted. |
| [0024](0024-id-only-worklog-cursors-and-positive-durations.md) | ID-only worklog cursors and positive durations | Accepted |
| [0025](0025-fit-native-ci-within-the-macos-runner-limit.md) | Fit native CI within the macOS runner limit | Partially superseded by ADR 0051, ADR 0060 and ADR 0065; all other decisions remain accepted. |
| [0026](0026-use-swift-observation-for-native-presentation.md) | Use Swift Observation for native presentation | Partially superseded by ADR 0030, ADR 0032 and ADR 0034; all other decisions remain accepted. |
| [0027](0027-check-reviewed-task-names-on-the-server.md) | Check reviewed task names on the server | Proposed; partially superseded by ADR 0031. |
| [0028](0028-ship-a-standalone-server-binary.md) | Ship a standalone server binary | Accepted |
| [0029](0029-send-native-requests-directly.md) | Send native requests directly | Accepted; partially superseded by ADR 0031, ADR 0036 and ADR 0048. |
| [0030](0030-replace-the-session-with-feature-stores.md) | Replace the session with feature stores | Partially superseded by ADR 0032, ADR 0034, ADR 0035, ADR 0037, ADR 0039, ADR 0053 and ADR 0071; all other decisions remain accepted. |
| [0031](0031-remove-server-revisions-from-writes-and-reads.md) | Remove server revisions from writes and reads | Accepted; partially superseded by ADR 0048. |
| [0032](0032-move-the-dialogs-into-feature-stores.md) | Move the dialogs into feature stores | Partially superseded by ADR 0033, ADR 0034, ADR 0035, ADR 0038, ADR 0039 and ADR 0055; all other decisions remain accepted. |
| [0033](0033-report-bulk-archive-preview-failures-through-a-closure.md) | Report bulk archive preview failures through a closure | Superseded by ADR 0053 |
| [0034](0034-allow-no-cycles-between-folders-in-a-target.md) | Allow no cycles between folders in a target | Partially superseded by ADR 0035 and ADR 0045; all other decisions remain accepted. |
| [0035](0035-put-user-actions-on-feature-stores.md) | Put user actions on feature stores | Accepted; partially superseded by ADR 0037, ADR 0038, ADR 0039, ADR 0053 and ADR 0054. |
| [0036](0036-let-dialog-stores-claim-a-presentation-gate.md) | Let dialog stores claim a presentation gate | Accepted; partially superseded by ADR 0055. |
| [0037](0037-let-daily-totals-load-and-roll-over-in-their-store.md) | Let daily totals load and roll over in their store | Accepted; partially superseded by ADR 0039, ADR 0053 and ADR 0072. |
| [0038](0038-move-the-remaining-feature-rules-out-of-tracker-sync.md) | Move the remaining feature rules out of TrackerSync | Accepted; partially superseded by ADR 0039, ADR 0053 and ADR 0054. |
| [0039](0039-let-the-stores-keep-their-own-values-current.md) | Let the stores keep their own values current | Accepted; partially superseded by ADR 0053. |
| [0040](0040-use-design-tokens-for-spacing-type-and-color-in-the-macos-app.md) | Use design tokens for spacing, type and color in the macOS app | Accepted; partially superseded by ADR 0041. |
| [0041](0041-add-icon-border-and-motion-tokens-for-the-tracking-pill.md) | Add icon, border and motion tokens for the tracking pill | Accepted |
| [0042](0042-build-the-omarchy-client-with-qt-quick-on-the-shared-c-bridge.md) | Build the Omarchy client with Qt Quick on the shared C bridge | Proposed |
| [0043](0043-use-design-tokens-for-spacing-type-and-opacity-in-the-omarchy-app.md) | Use design tokens for spacing, type and opacity in the Omarchy app | Proposed |
| [0044](0044-show-quick-track-in-a-non-activating-panel.md) | Show Quick Track in a non-activating panel | Accepted |
| [0045](0045-enforce-feature-dependencies-with-a-checked-graph.md) | Enforce feature dependencies with a checked graph | Proposed; partially superseded by ADR 0069. |
| [0046](0046-split-a-worklog-in-one-write.md) | Split a worklog in one write | Accepted; partially superseded by ADR 0063. |
| [0047](0047-keep-a-daily-note-per-task-and-local-date.md) | Keep a daily note per task and local date | Accepted; partially superseded by ADR 0048 and ADR 0063. |
| [0048](0048-let-the-server-refuse-stale-writes.md) | Let the server refuse stale writes instead of a bridge write gate | Accepted |
| [0049](0049-group-worklogs-into-local-days-in-the-rust-core.md) | Group worklogs into local days in the Rust core | Proposed |
| [0050](0050-drop-superseded-replies-through-one-helper-per-client.md) | Drop superseded replies through one helper per client | Proposed; partially superseded by ADR 0072 |
| [0051](0051-run-platform-ci-jobs-only-for-the-paths-they-read.md) | Run platform CI jobs only for the paths they read | Partially superseded by ADR 0060 and ADR 0065; all other decisions remain accepted. |
| [0052](0052-compute-the-whole-day-overview-in-the-rust-core.md) | Compute the whole day overview in the Rust core | Proposed; partially superseded by ADR 0063. |
| [0053](0053-record-read-failures-on-the-connection-store.md) | Record read failures on the connection store | Proposed; partially superseded by ADR 0054 and ADR 0072. |
| [0054](0054-keep-shared-state-in-one-owning-store.md) | Keep shared state in one owning store | Proposed |
| [0055](0055-let-the-presentation-gate-decide-whether-a-dialog-can-open.md) | Let the presentation gate decide whether a dialog can open | Proposed |
| [0056](0056-pick-task-colors-from-a-24-entry-hue-wheel.md) | Pick task colors from a 24-entry hue wheel | Proposed |
| [0057](0057-suggest-and-read-backdated-switch-times-in-the-rust-core.md) | Suggest and read backdated switch times in the Rust core | Proposed |
| [0058](0058-check-pushes-locally-and-start-ci-when-a-pr-is-ready.md) | Check pushes locally and start CI when a PR is ready | Proposed; partially superseded by ADR 0060, ADR 0062 and ADR 0064 |
| [0059](0059-give-each-task-an-optional-project.md) | Give each task an optional project | Proposed |
| [0060](0060-run-the-full-native-ui-suite-at-night.md) | Run the full native UI suite at night | Proposed; partially superseded by ADR 0065 and ADR 0067 |
| [0061](0061-use-jiff-for-time-and-keep-chronos-text.md) | Use jiff for time and keep chrono's text | Proposed |
| [0062](0062-run-every-mutation-test-at-night.md) | Run every mutation test at night | Proposed; partially superseded by ADR 0064 |
| [0063](0063-raise-the-protocol-version-for-every-api-change.md) | Raise the protocol version for every API change | Proposed |
| [0064](0064-mutate-only-the-production-files-a-swift-branch-changed.md) | Mutate only the production files a Swift branch changed | Proposed |
| [0065](0065-check-the-macos-app-on-the-mac-mini.md) | Check the macOS app on the Mac mini | Proposed |
| [0066](0066-check-rules-for-every-input-with-property-tests.md) | Check rules for every input with property tests | Proposed |
| [0067](0067-test-journeys-in-the-native-ui-suite.md) | Test journeys in the native UI suite | Proposed; partially superseded by ADR 0073 |
| [0068](0068-return-the-task-list-from-the-bridge-refresh.md) | Return the task list from the bridge refresh | Proposed |
| [0069](0069-drop-the-crate-diagram-check.md) | Drop the crate diagram check and ask for reasons in the feature list | Proposed |
| [0070](0070-keep-the-exploratory-tool-in-its-own-rust-workspace.md) | Keep the exploratory testing tool in its own Rust workspace, with a driver per platform | Proposed |
| [0071](0071-reload-the-shown-worklogs-by-one-rule.md) | Reload the shown worklogs by one rule | Proposed |
| [0072](0072-send-the-refresh-request-from-tracker-sync.md) | Send the refresh request from TrackerSync | Proposed |
| [0073](0073-run-the-native-ui-suite-in-one-job.md) | Run the native UI suite in one job | Proposed |
| [0074](0074-put-equal-names-first-in-a-task-search.md) | Put equal names first in a task search | Proposed |
