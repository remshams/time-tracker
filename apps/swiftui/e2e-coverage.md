# Native E2E coverage

The suite drives the shipped macOS application through XCUITest and the production Rust bridge. The CLI creates fixtures, acts as another client, and verifies stored results. It does not perform the UI action under test.

## Test layout

Native suites follow the application's `App`, `Features`, and `Infrastructure` folders. Feature-specific UI helpers live beside their suites, including creation, renaming, worklog editing, menu actions, and connection settings. The tracker window helpers live in `Support`; lifecycle suites live in `Infrastructure/MacLifecycle`.

`Support` owns the shared test base, database fixtures, process management, proxy controls, and assertions used across features. Local and server variants remain together, and the four CI groups select the same test classes independently of their file paths. Portable `TrackerClientTests` follow that package's `App`, `Contracts`, and `Features` folders, with shared fakes in `Support`.

The issue #95 change, 18 October 2026, builds on `bda4a3b`. It replaces the native client's request scheduling with direct requests. The current sources declare 171 native test executions, including inherited local and server cases. This is a source count, not a completed macOS run. Native execution and final acceptance evidence belong in the implementation PR.

## Run the tests

```sh
apps/swiftui/check-native-ui.sh
apps/swiftui/check-native-ui.sh --smoke
apps/swiftui/check-native-ui.sh --group server
apps/swiftui/check-native-ui.sh --pagination
```

The full suite requires macOS, Xcode 27, and a desktop session. The runner builds `tt-cli` and `tt`, supplies an absolute Python 3 path, and disables parallel XCTest execution. CI runs four required groups on separate macOS runners, which leaves one of the account's five concurrent macOS runners free. Every group remains serial because status items, menus, shortcuts, and the clipboard share its desktop. The CI gate requires all groups to pass. The Return correction case temporarily enables system button navigation through the global Core Foundation preference domain and verifies AppKit's mode before launch. It then Tabs to the native Save button and presses Return. Teardown restores and verifies the exact prior key value or absence. Bounded fresh AppKit processes verify the original mode, enabled navigation and restored mode, independently of the long-lived runner's cached getter. Window layout cases resize the real AppKit window through an isolated DEBUG fixture event.

The previous seven-test native UI step took 7 minutes 20 seconds in [CI run 37833088852](https://github.com/remshams/time-tracker/actions/runs/37833088852). That historical measurement is not the baseline for issue #44. Current native jobs have a 40-minute job limit and a 32-minute UI step limit. Each case has a 360-second execution allowance. Group runs fail after 1800 seconds overall, pagination runs after 1440 seconds, and either fails after 180 seconds without output; the full manual suite retains its 7200-second total allowance. Diagnostic commands share one 20-second budget. Logs and result bundles are retained for every group.

The pagination selector runs both inherited local and server cases with the same 53-row fixture and assertions as the full suite. Set `TT_UI_TEST_OUTPUT_DIR` to a separate directory for each manual run to preserve its log, timing JSON, process samples and result bundle. Phase records use a monotonic clock and include fixture preparation, launch/readiness, task selection, traversal, assertions and teardown. The timing JSON retains every completed test, failed and unfinished cases, raw phase records and phase aggregates.

The CI workflow has an opt-in `native_benchmark` dispatch. Supply the full SHA of an instrumentation checkpoint as `baseline_ref`, choose `index` or `accessibility` as `history_binding`, and alternate `baseline_last` between repeated dispatches. Each benchmark runs the baseline and one candidate sequentially on one `xcode-27` desktop using Xcode 27.0. It uploads separate artifacts for both samples and records their revisions, runner details, order and failure status. Missing cases or phase records fail the comparison. Normal CI runs all four groups when changes can affect them. Compare XCTest and phase durations for automation gains; sample and runner wall times also contain build work. Report queue time separately using the workflow and job timestamps.

| Index | Group | Suites |
| --- | --- | --- |
| 1 | `core` | Smoke, catalog, creation, tracking, history, daily totals, today's notes, worklog move, and their server variants |
| 2 | `editing` | Rename, individual archive, existing and extended bulk archive, worklog correction and deletion, and server variants; the local Quick Track note card |
| 3 | `server` | Connection, outages, concurrency, pagination races, unconfirmed-write reporting, rejected tracking conflicts, settings, per-source remembered tasks, appearance, worklog split with its server variant, and the server Quick Track note card |
| 4 | `mac` | Menu actions, Quick Track, clipboard, shortcuts, and lifecycle; the menu bar, Quick Track and lifecycle suites have server variants; this group's job also runs the Swift package and Rust workspace tests, the arm64 Release build, and the layout check |

## Fixtures and failure evidence

Each test has a private temporary directory and UUID preferences suite. The app keeps the isolated launch contract `-tt-ui-testing`, `TT_UI_TEST_DATABASE_PATH`, and `TT_UI_TEST_DEFAULTS_SUITE`. Relaunch uses the same fixture; an independent test gets a new fixture. Cleanup stops server/proxy processes, removes preferences, and deletes the whole directory, including SQLite sidecars.

`TrackerFixture` uses direct CLI commands for local or real server state. `ControlledProxy` forwards UI traffic to that server while fixture writes bypass the proxy. Fault rules match in order, once per rule, using a method and path substring. A new plan releases gates from its previous plan, and waits ignore released gates. Gates can hold before a write, hold a committed response, drop a committed response, fail a read, or return incompatible protocol data. The bridge runs calls one at a time on a serial worker, so a held request also delays every later call. Native cases assert backend identity and proxy request counts after a rejected or unconfirmed write. Write assertions exclude native task-list and history preflights while allowing background overview polls and the Rust adapter's item reads. Tracking conflict cases change server state after the adapter's read so the server receives and rejects the stale write.

Child processes, health checks, gates, and UI waits have deadlines. Failure attachments include every app window, the accessibility hierarchy, CLI output, and server/proxy logs. Clipboard contents are restored on normal exit and test teardown. Shortcut changes live in the fixture preferences suite; a temporary Carbon registration exercises a real conflict and is released immediately.

DEBUG lifecycle notifications use the isolated suite name and require the UI-test flag. They reach the native lifecycle observer and real application session. They establish notification delivery and application behavior, not evidence that macOS generated a real screen-lock or sleep event.

## Coverage map

Paths below are relative to this directory. Local feature suites also have real-server subclasses unless the workflow concerns only macOS presentation.

| Index | Workflow | Native evidence |
| --- | --- | --- |
| 1 | Launch, isolation, cleanup, diagnostics | [SmokeUITests](Tests/UITests/App/SmokeUITests.swift) and [shared support](Tests/UITests/Support/TrackerUITestCase.swift) |
| 2 | Active/Archived, ordering, ID selection, the empty state without tasks and with only archived tasks, scrolling the sidebar to a task selected by creation, today's summary or a tab switch | [TaskCatalogUITests](Tests/UITests/Features/TaskCatalog/TaskCatalogUITests.swift); the scrolling cases run in `TaskSelectionScrollUITests` in the same file, without a server variant |
| 3 | Creation entry points, validation, cancellation, timer preservation | [TaskCreationUITests](Tests/UITests/Features/TaskCreation/TaskCreationUITests.swift) |
| 4 | Start and stop from the toolbar pill, switch from the sidebar context menu, exact running identity after relaunch | [TrackingUITests](Tests/UITests/Features/Tracking/TrackingUITests.swift) |
| 5 | History order, 50-row pagination, empty/running states, day groups with totals, the midnight split, selection and response ownership | [WorklogHistoryUITests](Tests/UITests/Features/WorklogHistory/WorklogHistoryUITests.swift), [ServerRecoveryUITests](Tests/UITests/Features/Connection/ServerRecoveryUITests.swift) |
| 6 | Rename, clicked target, preserved history/timer, conflict on save and reload | [TaskRenameUITests](Tests/UITests/Features/TaskRename/TaskRenameUITests.swift) |
| 7 | Archive/unarchive, cancellation, fallback selection, running guard, rename conflict on confirm | [TaskArchivingUITests](Tests/UITests/Features/TaskArchiving/TaskArchivingUITests.swift) |
| 8 | Bulk preview, period, geometry, confirmation, concurrent candidates, no second sheet while the preview is open, unconfirmed response after a double timeout | [retained cases](Tests/UITests/Features/BulkTaskArchiving/BulkTaskArchivingUITests.swift), [extended cases](Tests/UITests/Features/BulkTaskArchiving/BulkTaskArchivingExtendedUITests.swift) |
| 9 | Completed/running correction, precision, validation, conflict on save and reload | [WorklogCorrectionUITests](Tests/UITests/Features/WorklogCorrection/WorklogCorrectionUITests.swift) |
| 10 | Completed/running moves, search, archived source, overlap, conflict on confirm and reload | [WorklogMoveUITests](Tests/UITests/Features/WorklogMove/WorklogMoveUITests.swift) |
| 11 | Completed deletion, cancellation, running guard, conflict on confirm and reload | [WorklogDeletionUITests](Tests/UITests/Features/WorklogDeletion/WorklogDeletionUITests.swift) |
| 12 | Test/adopt connection, distinct sources, rollback, saved settings | [ConnectionUITests](Tests/UITests/Features/Connection/ConnectionUITests.swift) |
| 13 | Initial/later outage, cached state, disabled writes, Retry, incompatible endpoint | [ConnectionUITests](Tests/UITests/Features/Connection/ConnectionUITests.swift), [ServerRecoveryUITests](Tests/UITests/Features/Connection/ServerRecoveryUITests.swift) |
| 14 | Commands during background reads, server-rejected tracking conflicts, unconfirmed creation/rename/archive/correction/move/deletion after a double timeout, no native read before writing or automatic resubmission, per-feature in-flight state, connection change after an unconfirmed write | [ServerRecoveryUITests](Tests/UITests/Features/Connection/ServerRecoveryUITests.swift), [ConnectionUITests](Tests/UITests/Features/Connection/ConnectionUITests.swift) |
| 15 | Native menu opening, navigation, Return and dismissal, including the shortcut from another app without bringing Time Tracker forward | [MenuBarUITests](Tests/UITests/Features/MenuBar/MenuBarUITests.swift) |
| 16 | Menu tracking, primary clicks, remembered task per source, saved task order in the sidebar and menu | `MenuBarUITests`, `ServerMenuBarUITests`, and `MenuSourceUITests` in the same file |
| 17 | Clipboard, zero/archived/cached values, menu identity during refresh and ticks | [MenuBarUITests](Tests/UITests/Features/MenuBar/MenuBarUITests.swift) |
| 18 | Saved toggles, shortcut recording/cancellation/defaults, registration conflict, Open Quick Track recording (including Space) and its duplicate-of-Open-menu error | [SettingsUITests](Tests/UITests/Features/Connection/SettingsUITests.swift) |
| 19 | Quit with a running timer and relaunch. The single tracker window has no dedicated test; reopening it after closing runs in `ServerLifecycleUITests` | [TrackingUITests](Tests/UITests/Features/Tracking/TrackingUITests.swift) |
| 20 | Daily totals against CLI reports, overnight/live totals, source clearing, today's split and its segments, hidden zero totals, last tracked in the rows, today's total or last tracked in the task header | [DailyTotalsUITests](Tests/UITests/Features/DailyTotals/DailyTotalsUITests.swift), [ConnectionUITests](Tests/UITests/Features/Connection/ConnectionUITests.swift) |
| 21 | Visibility, controlled lock/unlock/sleep/wake, display ticks without requests | [LifecycleUITests](Tests/UITests/Infrastructure/MacLifecycle/LifecycleUITests.swift); real-event checks below remain open |
| 22 | Light/Dark identity, size, sidebar, text status, task color identity | [AppearanceUITests](Tests/UITests/App/AppearanceUITests.swift); platform checks below remain open |
| 23 | One dialog at a time: the task row and task list context menus, and the worklog row context menu open normally and stay closed while a sheet or the tracking failure alert is open | [OpenDialogUITests](Tests/UITests/App/OpenDialogUITests.swift) |
| 24 | Quick Track: opening over another app without activating Time Tracker, search and Return, arrow keys, stopping from the header, Escape, closing on the shortcut or an outside click, copy keys and the context menu, creating and starting a task, a rejected name | [QuickTrackUITests](Tests/UITests/Features/QuickTrack/QuickTrackUITests.swift) and `ServerQuickTrackUITests` in the same file |
| 25 | Completed/running splits, the default split time, stepping the picker, a moved earlier or later half, a worklog too short to split, destination search, overlap, conflict on confirm | [WorklogSplitUITests](Tests/UITests/Features/WorklogSplit/WorklogSplitUITests.swift) |
| 26 | Today's notes: the sidebar Notes line and its count, rows only for tasks with time today, writing a note with ⌘↩, Esc discarding a draft, Tab saving and moving on, a note changed by another client with Reload, Copy day by button and ⌘⇧C with a quoted multi-line note, copying a row's time and note, the row copy menu's Copy Row and Copy Note, Return continuing and ending a list, a day without tracked time | [DailyNotesUITests](Tests/UITests/Features/DailyNotes/DailyNotesUITests.swift) and `ServerDailyNotesUITests` in the same file |
| 27 | Quick Track notes: note states in the list, ⌘E with the note card, ⌘↩ save, Esc back without saving, ⌘D copying the time and note from the list and saving and copying from the card, Return continuing a list in the card's editor, ⌘C, ⌘S and ⌘T next to ⌘D | [QuickTrackNoteUITests](Tests/UITests/Features/QuickTrack/QuickTrackNoteUITests.swift) and `ServerQuickTrackNoteUITests` in the same file |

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

Native worklog deletion at `23aa8c2` changes portable Swift state (`WorklogDeletionState`, `TrackerSession`) and adds the `tt_bridge_delete_worklog` export, so the `a80d4d8` conclusions above do not apply to it. At that commit the Python suite passes 171 tests, with 2 skipped because they need the Muter tool. Rust workspace tests and coverage pass, and all 1,452 reported functions are below the CRAP threshold of 12. Scoped `tracker-swift-bridge` mutations of `backend.rs`, `worklogs.rs`, and `lib.rs` produce 92 caught and 43 unviable cases, with zero missed or timed-out cases. The portable package passes 476 tests with 99.05% line coverage. The pull request's focused Swift mutation job covers the changed portable files, and the `editing` native group runs `WorklogDeletionUITests` and `ServerWorklogDeletionUITests`.
