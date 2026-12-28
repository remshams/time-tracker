# Native E2E coverage

The suite drives the shipped macOS application through XCUITest and the production Rust bridge. The CLI creates fixtures, acts as another client, and verifies stored results. It does not perform the UI action under test.

## Test layout

Native suites follow the application's `App`, `Features`, and `Infrastructure` folders. Feature-specific UI helpers live beside their suites, including creation, renaming, worklog editing, menu actions, and connection settings. The tracker window helpers live in `Support`; lifecycle suites live in `Infrastructure/MacLifecycle`.

`Support` owns the shared test base, database fixtures, process management, proxy controls, and assertions used across features. A suite runs against local storage, except that a suite whose name starts with `Server` starts a real server and holds only cases that need one. `OpenDialogUITests` is the exception to that naming rule: it starts a real server without the prefix, because its tracking failure alert needs the proxy. `ConnectionUITests` and a few others switch between both. The two nightly groups select test classes by name, independently of their file paths ([ADR 0067](../../docs/architecture/adr/0067-test-journeys-in-the-native-ui-suite.md)). Portable `TrackerClientTests` follow that package's `App`, `Contracts`, and `Features` folders, with shared fakes in `Support`.

## Run the tests

```sh
apps/swiftui/check-native-ui.sh
apps/swiftui/check-native-ui.sh --smoke
apps/swiftui/check-native-ui.sh --group data
apps/swiftui/check-native-ui.sh --pagination
```

The full suite requires macOS, Xcode 27, and a desktop session. The runner builds `tt-cli` and `tt`, supplies an absolute Python 3 path, and disables parallel XCTest execution. `scripts/mac-checks.py` runs only the smoke tests before a merge. The nightly workflow `native-ui.yml` runs two groups on separate macOS runners and the package tests on a third. Every group remains serial because status items, menus, shortcuts, and the clipboard share its desktop. The Return correction case temporarily enables system button navigation through the global Core Foundation preference domain and verifies AppKit's mode before launch. It then Tabs to the native Save button and presses Return. Teardown restores and verifies the exact prior key value or absence. Bounded fresh AppKit processes verify the original mode, enabled navigation and restored mode, independently of the long-lived runner's cached getter. The keyboard layout cases select the US and German input sources for the whole Mac and restore the selected and enabled sources in teardown. Window layout cases resize the real AppKit window through an isolated DEBUG fixture event.

The previous seven-test native UI step took 7 minutes 20 seconds in [CI run 37833088852](https://github.com/remshams/time-tracker/actions/runs/37833088852). That historical measurement is not the baseline for issue #44. Nightly group jobs have a 63-minute job limit and a 40-minute UI step limit. Each case has a 360-second execution allowance. Group runs fail after 2280 seconds overall, smoke and pagination runs after 1440 seconds, and either fails after 180 seconds without output; the full manual suite retains its 7200-second total allowance. Diagnostic commands share one 20-second budget. Logs and result bundles are retained for every group.

The pagination selector runs the pagination case of `WorklogHistoryUITests` with the same 53-row fixture and assertions as the full suite. Set `TT_UI_TEST_OUTPUT_DIR` to a separate directory for each manual run to preserve its log, timing JSON, process samples and result bundle. Phase records use a monotonic clock and include fixture preparation, launch/readiness, task selection, traversal, assertions and teardown. The timing JSON retains every completed test, failed and unfinished cases, raw phase records and phase aggregates.

The CI workflow has an opt-in `native_benchmark` dispatch. Supply the full SHA of an instrumentation checkpoint as `baseline_ref`, choose `index` or `accessibility` as `history_binding`, and alternate `baseline_last` between repeated dispatches. Each benchmark runs the baseline and one candidate sequentially on one `xcode-27` desktop using Xcode 27.1. It uploads separate artifacts for both samples and records their revisions, runner details, order and failure status. Missing cases or phase records fail the comparison. The `baseline_ref` must include [ADR 0067](../../docs/architecture/adr/0067-test-journeys-in-the-native-ui-suite.md), because an older checkout runs a second, server case, which fails validation. Compare XCTest and phase durations for automation gains; sample and runner wall times also contain build work. Report queue time separately using the workflow and job timestamps.

| Index | Group | Suites |
| --- | --- | --- |
| 1 | `data` | Connection, outages and server recovery, the server journey, catalog, creation, task move, projects, rename, archive, bulk archive, tracking, daily totals, day overview, history, and worklog correction, deletion, move and split |
| 2 | `mac` | Smoke, menu actions, Quick Track, lifecycle, settings, appearance and open dialogs |

## Fixtures and failure evidence

Each test has a private temporary directory and UUID preferences suite. The app keeps the isolated launch contract `-tt-ui-testing`, `TT_UI_TEST_DATABASE_PATH`, and `TT_UI_TEST_DEFAULTS_SUITE`. Relaunch uses the same fixture; an independent test gets a new fixture. Cleanup stops server/proxy processes, removes preferences, and deletes the whole directory, including SQLite sidecars.

`TrackerFixture` uses direct CLI commands for local or real server state. `ControlledProxy` forwards UI traffic to that server while fixture writes bypass the proxy. Fault rules match in order, once per rule, using a method and path substring. A new plan releases gates from its previous plan, and waits ignore released gates. Gates can hold before a write, hold a committed response, drop a committed response, fail a read, or return incompatible protocol data. The bridge runs calls one at a time on a serial worker, so a held request also delays every later call. Native cases assert backend identity and proxy request counts after a rejected or unconfirmed write. Write assertions exclude native task-list and history preflights while allowing background overview polls and the Rust adapter's item reads. Tracking conflict cases change server state after the adapter's read so the server receives and rejects the stale write.

Child processes, health checks, gates, and UI waits have deadlines. Failure attachments include every app window, the accessibility hierarchy, CLI output, and server/proxy logs. Clipboard contents are restored on normal exit and test teardown. Shortcut changes live in the fixture preferences suite; a temporary Carbon registration exercises a real conflict and is released immediately.

DEBUG lifecycle notifications use the isolated suite name and require the UI-test flag. They reach the native lifecycle observer and real application session. They establish notification delivery and application behavior, not evidence that macOS generated a real screen-lock or sleep event.

## Coverage map

Paths below are relative to this directory.

| Index | Workflow | Native evidence |
| --- | --- | --- |
| 1 | Launch, isolation, cleanup, diagnostics | [SmokeUITests](Tests/UITests/App/SmokeUITests.swift) and [shared support](Tests/UITests/Support/TrackerUITestCase.swift) |
| 2 | Empty sidebar tabs and the create button of the empty state, the selection and its history kept while external activity reorders the list, scrolling the sidebar to a task selected by creation, today's summary or a tab switch, collapsing a project across a relaunch and creating a task in it from its heading | [TaskCatalogUITests](Tests/UITests/Features/TaskCatalog/TaskCatalogUITests.swift); the scrolling cases run in `TaskSelectionScrollUITests` in the same file |
| 3 | Creation from the toolbar, Command-N, the File menu and the context menu, trimmed names, a duplicate name creating a second task, a task in a new project and one in an existing project, cancellation | [TaskCreationUITests](Tests/UITests/Features/TaskCreation/TaskCreationUITests.swift) |
| 4 | Moving a running task to another, no and a new project from its header, the same choices in the sidebar's context menu for an unselected task | [TaskMoveUITests](Tests/UITests/Features/TaskMove/TaskMoveUITests.swift) |
| 5 | Projects dialog: adding and renaming, the pencil putting the cursor in the rename field, Escape leaving a rename before the dialog, scrolling to the error of a refused rename at the end of a long list | [ProjectManagementUITests](Tests/UITests/Features/ProjectManagement/ProjectManagementUITests.swift) |
| 6 | Start, switch and stop from the toolbar pill and the sidebar context menu, the running indicator, exact running identity after relaunch | [TrackingUITests](Tests/UITests/Features/Tracking/TrackingUITests.swift) |
| 7 | History newest first with only the selected task's rows, 50-row pagination, a cursor invalidated while an older page loads, empty and running states, day groups with totals, the midnight split, the loading state of a held selection, retry after a failed read | [WorklogHistoryUITests](Tests/UITests/Features/WorklogHistory/WorklogHistoryUITests.swift) with `ServerWorklogHistoryUITests` in the same file, [ServerRecoveryUITests](Tests/UITests/Features/Connection/ServerRecoveryUITests.swift) |
| 8 | Rename from the header and the context menu, preserved history and timer, cancellation, conflict on save and reload | [TaskRenameUITests](Tests/UITests/Features/TaskRename/TaskRenameUITests.swift) |
| 9 | Cancelling the context menu's archive dialog, archive and immediate unarchive with preserved history and tab | [TaskArchivingUITests](Tests/UITests/Features/TaskArchiving/TaskArchivingUITests.swift) |
| 10 | Bulk preview, stable geometry, refresh progress and dismissal during a refresh, confirmation with a running timer, candidates that changed after the preview, unconfirmed response after a double timeout | [retained cases](Tests/UITests/Features/BulkTaskArchiving/BulkTaskArchivingUITests.swift), [extended cases](Tests/UITests/Features/BulkTaskArchiving/BulkTaskArchivingExtendedUITests.swift) |
| 11 | Completed start and end correction and running start correction, minute precision, saving from the keyboard with the focus on the button or in a date field, and a click on Save, both right after a typed digit, the preview after a deleted digit and a digit typed after it | [WorklogCorrectionUITests](Tests/UITests/Features/WorklogCorrection/WorklogCorrectionUITests.swift) |
| 12 | Completed and running moves, archived source, fuzzy destination search, delayed search and history reload | [WorklogMoveUITests](Tests/UITests/Features/WorklogMove/WorklogMoveUITests.swift) with `ServerWorklogMoveUITests` in the same file |
| 13 | Deleting a completed worklog keeps the others, also after a relaunch | [WorklogDeletionUITests](Tests/UITests/Features/WorklogDeletion/WorklogDeletionUITests.swift) |
| 14 | Test/adopt connection, distinct sources, rollback, saved settings | [ConnectionUITests](Tests/UITests/Features/Connection/ConnectionUITests.swift) |
| 15 | Initial/later outage, cached state, disabled writes, Retry, incompatible endpoint | [ConnectionUITests](Tests/UITests/Features/Connection/ConnectionUITests.swift), [ServerRecoveryUITests](Tests/UITests/Features/Connection/ServerRecoveryUITests.swift) |
| 16 | Commands during background reads, server-rejected tracking conflicts, an unconfirmed rename or bulk archive after a double timeout, no native read before writing or automatic resubmission, connection change after an unconfirmed write | [ServerRecoveryUITests](Tests/UITests/Features/Connection/ServerRecoveryUITests.swift), [ConnectionUITests](Tests/UITests/Features/Connection/ConnectionUITests.swift), [bulk archive cases](Tests/UITests/Features/BulkTaskArchiving/BulkTaskArchivingExtendedUITests.swift) |
| 17 | Native menu opening, navigation, Return and dismissal, including the shortcut from another app without bringing Time Tracker forward | [MenuBarUITests](Tests/UITests/Features/MenuBar/MenuBarUITests.swift) |
| 18 | Menu tracking, primary clicks, remembered task per source, saved task order in the sidebar and menu | `MenuBarUITests`, `ServerMenuBarUITests`, and `MenuSourceUITests` in [MenuBarUITests.swift](Tests/UITests/Features/MenuBar/MenuBarUITests.swift) |
| 19 | Copying the name and the exact and rounded time, cached totals during an outage, copying a captured task after another client replaced its timer, stable menu frames during ticks | [MenuBarUITests](Tests/UITests/Features/MenuBar/MenuBarUITests.swift) with `ServerMenuBarUITests` in the same file |
| 20 | Saved toggles, shortcut recording/cancellation/defaults, registration conflict, Open Quick Track recording (including Space) and its duplicate-of-Open-menu error, defaults restored while Open Quick Track has Open menu's default, a keyboard layout that lacks both keys and one that swaps them | [SettingsUITests](Tests/UITests/Features/Connection/SettingsUITests.swift) |
| 21 | Quit with a running timer and relaunch. The single tracker window has no dedicated test; reopening it after closing runs in `LifecycleUITests` and `ServerLifecycleUITests` | [TrackingUITests](Tests/UITests/Features/Tracking/TrackingUITests.swift) |
| 22 | Sidebar, status item and menu totals against CLI reports, no total for a task without time today, the live running total, today's split and its segments | [DailyTotalsUITests](Tests/UITests/Features/DailyTotals/DailyTotalsUITests.swift) |
| 23 | Visibility, controlled lock/unlock/sleep/wake, display ticks without requests, initial keyboard focus on the task list when the window opens or reopens, failed starts from Quick Track and the status item while the window is closed | [LifecycleUITests](Tests/UITests/Infrastructure/MacLifecycle/LifecycleUITests.swift) with `ServerLifecycleUITests` in the same file; real-event checks below remain open |
| 24 | Light/Dark identity, size, sidebar, text status, task color identity | [AppearanceUITests](Tests/UITests/App/AppearanceUITests.swift); platform checks below remain open |
| 25 | One dialog at a time: the task row, task list and worklog row context menus open normally and stay closed while a sheet or the tracking failure alert is open, a sheet blocks Start tracking and keeps the window open | [OpenDialogUITests](Tests/UITests/App/OpenDialogUITests.swift) |
| 26 | Quick Track: opening over another app without activating Time Tracker, search and Return, arrow keys, stopping from the header, an earlier start and its interval setting, Escape, closing on the shortcut or an outside click, copy keys and the context menu, creating and starting a task, a rejected name | [QuickTrackUITests](Tests/UITests/Features/QuickTrack/QuickTrackUITests.swift) |
| 27 | Completed and running splits, the default split time, stepping the picker, a click on Split right after a typed digit, moving the later half to a task whose name is typed without clicking the search | [WorklogSplitUITests](Tests/UITests/Features/WorklogSplit/WorklogSplitUITests.swift) |
| 28 | Against a real server: create a task, start and stop tracking, correct, split and delete worklogs | [ServerJourneyUITests](Tests/UITests/App/ServerJourneyUITests.swift) |
| 29 | Day overview: today's blocks and total, stepping through days with the keys, deleting a block, the worklog actions in the history's order, the scroll position of today and of a past day, scrolling to the worklog that the arrow keys select, every task total at the minimum window size, Command-0 | [DayOverviewUITests](Tests/UITests/Features/DayOverview/DayOverviewUITests.swift) |

## Dedicated-Mac acceptance

Record the macOS/Xcode version, application revision, backend, steps, result, and stored worklog evidence for these checks. Hosted CI and simulated notifications do not close them.

| Index | Check | Evidence status |
| --- | --- | --- |
| 1 | Real lock/unlock with pause enabled and disabled; prove the locked interval is excluded | Open |
| 2 | Lock followed by sleep, wake while locked, and a competing remote timer before unlock | Open |
| 3 | Real sleep/wake with pause disabled | Open |
| 4 | Multiple displays and menu-bar auto-hiding | Open |
| 5 | Keyboard-layout changes while the saved global shortcut is registered | Open |
| 6 | Real day rollover and DST transition, alongside portable calendar tests | Open |
| 7 | Visual readability and control geometry across supported macOS appearances | Automated geometry and identity checks; visual acceptance open |
| 8 | Drag native window borders to the minimum size and expand them | Open. Hosted pointer drags did not resize the window; CI checks real AppKit window sizing and resulting control geometry through a guarded DEBUG fixture notification. |

While a native popup tracks, its label and actions retain the captured task. Live durations continue updating, and the sidebar reconciles current state. Reopening the popup captures the current task.

Changing the data source through Settings closes an open native menu. Source-switch/reopen journeys therefore cover the reachable native interaction. Captured-source invalidation while a menu snapshot exists remains covered by portable state tests rather than an artificial native session hook.

## Local validation

At checkpoint `a80d4d8`, the Python suite passes 64 tests. Rust workspace tests and coverage pass, and all 1,174 reported functions are below the CRAP threshold of 12. Scoped `tracker-swift-bridge` mutations produce 87 caught and 43 unviable cases, with zero missed or timed-out cases. The bridge crate's unit and integration tests remain enabled.

The `a80d4d8` change adds native Swift tests, accessibility observations, and native menu shortcut delivery during AppKit tracking. It does not change portable Swift state or Rust production behavior. Portable Swift mutations are therefore unchanged; the Rust bridge check covers the production boundary exercised by the native journeys. Native Swift line coverage is not inferred from the portable package's coverage percentage.

Native worklog deletion at `23aa8c2` changes portable Swift state (`WorklogDeletionState`, `TrackerSession`) and adds the `tt_bridge_delete_worklog` export, so the `a80d4d8` conclusions above do not apply to it. At that commit the Python suite passes 171 tests, with 2 skipped because they need the Muter tool. Rust workspace tests and coverage pass, and all 1,452 reported functions are below the CRAP threshold of 12. Scoped `tracker-swift-bridge` mutations of `backend.rs`, `worklogs.rs`, and `lib.rs` produce 92 caught and 43 unviable cases, with zero missed or timed-out cases. The portable package passes 476 tests with 99.05% line coverage. The pull request's focused Swift mutation job covers the changed portable files.
