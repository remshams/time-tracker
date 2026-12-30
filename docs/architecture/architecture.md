# Time Tracker architecture

Time Tracker shares one Rust core across a terminal UI, an automation CLI, a
native macOS app and an Omarchy desktop app. Each client either opens a local SQLite database or sends the
same actions to `tt-server`, which owns its own SQLite database. Domain rules and
persistence live in Rust; clients own presentation, input and scheduling
([ADR 0021](adr/0021-share-concrete-client-backend.md),
[ADR 0028](adr/0028-ship-a-standalone-server-binary.md),
[ADR 0042](adr/0042-build-the-omarchy-client-with-qt-quick-on-the-shared-c-bridge.md)). Method-level diagrams
of the clients and the Swift-to-Rust bridge are in [diagrams.html](diagrams.html).

## Domain language

- **Task**: a reusable activity with a validated name, an archive flag and
  creation and update timestamps. Archiving keeps its worklogs. Owner:
  [task model](../../crates/tracker-domain/src/task.rs)
  ([ADR 0002](adr/0002-task-timestamps-and-ordering.md),
  [ADR 0009](adr/0009-task-search.md),
  [ADR 0074](adr/0074-put-equal-names-first-in-a-task-search.md),
  [ADR 0075](adr/0075-read-a-project-after-a-hash-in-the-rust-core.md)).
- **Worklog**: a recorded interval owned by one task; without an end it is
  active. Intervals include their start and exclude their end, must have a
  positive duration and can't overlap within one task. A correction, split,
  start or stop can't set a time before 1970. When a correction in the macOS app
  chooses the minute in which the task's previous worklog ends or its next one
  starts, it takes that exact instant, so hidden seconds neither overlap nor
  leave a gap ([rule](../../crates/tracker-application/src/worklog_correction.rs)). A split cuts one
  worklog into two adjacent ones at an instant; the earlier half keeps the ID
  and either half can move to another task in the same write. Owner:
  [worklog model](../../crates/tracker-domain/src/worklog.rs)
  ([ADR 0005](adr/0005-worklog-correction.md),
  [ADR 0007](adr/0007-completed-worklog-deletion.md),
  [ADR 0008](adr/0008-move-worklogs-between-tasks.md),
  [ADR 0046](adr/0046-split-a-worklog-in-one-write.md)).
- **Active tracking**: the tracker is idle or runs one worklog across the
  database. Switching stops the old worklog and starts the new one atomically;
  closing a client leaves tracking running. Stopping ends the worklog; starting
  again creates a new worklog, and the time in between is not work. Owner:
  [tracking model](../../crates/tracker-domain/src/tracking.rs).
- **Backdated switch**: a switch whose operation instant lies in the past, for
  a switch the user forgot. The running worklog stops at that instant and the
  chosen task starts there. The instant must be after the running worklog's
  start and not before the end of the chosen task's latest worklog, which the
  switch write checks, and not after now, which the switch time rules check.
  Clients offer it only while a worklog runs, with suggested times on a 5, 10,
  15 or 30 minute interval and typed times such as `9:45` or `-15`. Just after
  midnight, a typed `23:50` is yesterday's. Owner:
  [switch times](../../crates/tracker-application/src/switch_times.rs)
  ([ADR 0057](adr/0057-suggest-and-read-backdated-switch-times-in-the-rust-core.md)).
- **Operation instant**: the time a client supplies for an action. The
  application canonicalizes it to UTC microseconds; calendar boundaries use time
  zone rules ([ADR 0003](adr/0003-canonical-timestamp-precision.md),
  [ADR 0006](adr/0006-local-minute-tui-timestamps.md)).
- **History page**: up to 50 worklogs, newest start first, continued with a
  cursor holding the last ID and a database counter
  ([ADR 0004](adr/0004-paginated-worklog-history.md),
  [ADR 0024](adr/0024-id-only-worklog-cursors-and-positive-durations.md)).
- **Worklog day**: one local calendar date of a task's history. A worklog
  past midnight has a segment on each date it touches, up to 31 from its start,
  and a day's total is the sum of its segments. All days share one hour axis. Owner:
  [worklog days](../../crates/tracker-application/src/worklog_days.rs)
  ([ADR 0049](adr/0049-group-worklogs-into-local-days-in-the-rust-core.md)).
- **Day overview**: the last seven local days of worklogs across all tasks,
  archived ones included. Each day has its segments, the gaps of at least a
  minute between them, totals per task and per project, its own hour axis of at
  least 08:00 to 18:00, and tracked and untracked time. Not the same as the daily
  overview read `/v1/state/daily-overview`, which returns tasks, tracking and
  today's totals. Owner:
  [day overview](../../crates/tracker-application/src/day_overview.rs)
  ([ADR 0052](adr/0052-compute-the-whole-day-overview-in-the-rust-core.md)).
- **Report**: task totals for an interval. Running work is clipped at an explicit
  cutoff and archived tasks stay included. Owner:
  [report use cases](../../crates/tracker-application/src/service/reports.rs).
- **Inactive-task archive preview**: the tasks without creation, change or work
  within a period, 14 days by default, captured at a fixed time. Confirmation
  rechecks eligibility in one transaction
  ([ADR 0016](adr/0016-configurable-inactive-task-archiving.md)).
- **Project**: groups tasks. A task has one project or none; a worklog has
  none of its own and counts for its task's project. Names are unique ignoring
  case, also among archived projects, and projects are archived, never deleted.
  An archived project keeps its tasks but takes no new ones. Moving a task
  moves all its time. `tt-cli` lists, creates and renames projects, creates a
  task in one and moves a task, and so does the macOS app. The other clients
  don't show projects yet. A `#` in the text that finds or creates a task names
  its project. Owners:
  [project model](../../crates/tracker-domain/src/project.rs) and
  [task query](../../crates/tracker-application/src/task_query.rs)
  ([ADR 0059](adr/0059-give-each-task-an-optional-project.md),
  [ADR 0075](adr/0075-read-a-project-after-a-hash-in-the-rust-core.md)).
- **Project totals**: a day's task totals added up per project, longest first, and
  last the time of the tasks without a project. Owner:
  [project totals](../../crates/tracker-application/src/project_totals.rs).
- **Daily note**: what was worked on for one task on one local calendar date,
  separate from its worklogs. The client picks the date; each task has at most
  one note per date, and saving empty text deletes it. Owner:
  [daily note model](../../crates/tracker-domain/src/daily_note.rs)
  ([ADR 0047](adr/0047-keep-a-daily-note-per-task-and-local-date.md)).
- **Reviewed values**: the values a user saw before a write, such as a task or
  project name, a task's project, the active worklog or a daily note's text. Guarded writes carry them, and storage rejects the write
  when the stored values differ
  ([ADR 0023](adr/0023-enforce-reviewed-intent-at-application-boundaries.md)).

## Context

```mermaid
---
title: Time Tracker and its surroundings
---
flowchart TD
    user(["User<br>Tracks their own work time"]):::person
    automation(["Automation<br>Scripts and coding agents"]):::person
    tracker["Time Tracker<br>Tasks, tracking, worklogs and reports"]:::system
    macos["macOS<br>Menu bar, sleep, wake and screen lock"]:::external
    omarchy["Omarchy<br>Hyprland desktop, theme files"]:::external
    tailscale["Tailscale<br>Private network to the server host"]:::external
    user -->|uses the TUI and the desktop apps| tracker
    automation -->|runs tt-cli commands, reads JSON| tracker
    tracker -->|shows a menu bar item, observes lifecycle events| macos
    tracker -->|reads the theme colors and window rounding| omarchy
    tracker -->|reaches tt-server over HTTP| tailscale
```

One person uses the application, usually in one window at a time. Several
clients and machines can change the same data, but the design doesn't optimize
for it: rejecting an outdated write and asking for a reload is acceptable.

## Processes

```mermaid
---
title: Processes and databases
---
flowchart TD
    user(["User"]):::person
    automation(["Automation"]):::person
    tui["tt<br>Rust binary, terminal UI"]:::process
    cli["tt-cli<br>Rust binary<br>Commands with JSON output"]:::process
    mac["Time Tracker app<br>SwiftUI app with the Rust bridge linked in"]:::process
    desktop["tt-desktop<br>Qt Quick app with the Rust bridge linked in"]:::process
    server["tt-server<br>Rust binary under systemd<br>HTTP API on loopback or Tailscale"]:::process
    localdb[("Local database<br>SQLite tt.db")]:::store
    serverdb[("Server database<br>SQLite tt-server.db")]:::store
    user -->|keyboard| tui
    user -->|windows and menu bar| mac
    user -->|keyboard and window| desktop
    automation -->|arguments| cli
    tui -->|local mode: reads and writes| localdb
    cli -->|local mode: reads and writes| localdb
    mac -->|local mode: reads and writes| localdb
    desktop -->|local mode: reads and writes| localdb
    tui -->|remote mode: HTTP JSON| server
    cli -->|remote mode: HTTP JSON| server
    mac -->|remote mode: HTTP JSON| server
    desktop -->|remote mode: HTTP JSON| server
    server -->|reads and writes| serverdb
```

Each client selects its mode at startup: `tt` and `tt-cli` take `--server URL`,
`tt-cli` also takes `--db PATH`, and the macOS app and `tt-desktop` read their
Settings. Remote
failures never fall back to local storage. Local clients can open the same
`tt.db` at the same time; SQLite transactions and triggers keep them consistent.
The macOS app and `tt-desktop` link `tracker-bridge` as a static library and
call it through a C ABI on one serial worker, so each is one process.
[Deploy a server](../deployment.md) describes how `tt-server` is built and
rolled out.

## Modules and dependencies

Arrows show permitted dependencies. For Rust crates, the Cargo manifests are the
rule: a crate can only use the workspace crates it declares. Nothing checks the core
crate diagram and the application table below against them, so update both when a
crate dependency changes. The `TrackerClient` Swift package declares no Rust, network or UI dependency.

```mermaid
---
title: Rust core crates
---
flowchart TD
    client["tracker-client<br>crates/tracker-client<br>Selects the local or remote backend for clients"]:::module
    server["tracker-server<br>crates/tracker-server<br>HTTP routes, operation lock, receipt replay"]:::module
    remote["tracker-remote<br>crates/tracker-remote<br>HTTP client, validated observations, recovery"]:::module
    storage["tracker-storage<br>crates/tracker-storage<br>SQLite adapter, migrations, transactions"]:::module
    protocol["tracker-protocol<br>crates/tracker-protocol<br>Versioned requests, reads and receipts"]:::module
    application["tracker-application<br>crates/tracker-application<br>Use cases, repository contract, policies"]:::module
    domain["tracker-domain<br>crates/tracker-domain<br>Tasks, worklogs, tracking rules"]:::module
    client --> remote & storage & protocol & application & domain
    server --> storage & protocol & application & domain
    remote --> protocol & application & domain
    storage --> application & domain
    protocol --> application & domain
    application --> domain
```

```mermaid
---
title: Applications
---
flowchart TD
    mac["TimeTrackerSwiftUI<br>apps/swiftui/Sources/TimeTrackerSwiftUI<br>Scenes, views, AppKit integration, TrackerWorker"]:::module
    package["TrackerClient<br>apps/swiftui/TrackerClient<br>Portable feature state, TrackerFeatures and TrackerSync"]:::module
    bridge["tracker-bridge<br>crates/tracker-bridge<br>C ABI, JSON results, Tokio runtime"]:::module
    desktop["tt-desktop<br>apps/omarchy<br>Qt Quick views, C++ feature stores, gateway"]:::module
    tui["tracker-tui<br>apps/tui<br>The tt event loop, screens, rendering"]:::module
    cli["tracker-cli<br>apps/cli<br>The tt-cli commands, JSON, exit codes"]:::module
    serverapp["tracker-server-app<br>apps/server<br>The tt-server startup and arguments"]:::module
    core["Rust core<br>The seven crates above"]:::group
    mac --> package & bridge
    desktop --> bridge
    bridge & tui & cli & serverapp --> core
```

Which core crates each application may use:

| Application | Rust core crates |
| --- | --- |
| `tracker-tui` | client, application, domain, remote, storage |
| `tracker-cli` | client, application, domain, protocol, remote, storage |
| `tracker-bridge` | client, application, domain, protocol, remote, storage |
| `tracker-server-app` | server, storage |

Inside a crate or app, code is split by feature. Features may depend on other
features but not in a cycle. The compiler doesn't catch dependencies between
folders, so in the Omarchy and Swift apps `scripts/feature-dependencies.py`
checks them against `feature-dependencies.toml` next to each app. A comment
above a feature's section there says why a new dependency on another feature is
needed. Review still checks the modules inside a Rust crate
([ADR 0045](adr/0045-enforce-feature-dependencies-with-a-checked-graph.md),
[ADR 0069](adr/0069-drop-the-crate-diagram-check.md)).

In the Swift app and package, folders in a target must not form a cycle, and
`App/` counts as an ordinary folder. The check covers each target separately, and
same-named feature folders in the two targets are separate nodes
([ADR 0034](adr/0034-allow-no-cycles-between-folders-in-a-target.md)). `Shared/` holds
helpers no feature owns and `Contracts/` holds protocols and wire models
([ADR 0030](adr/0030-replace-the-session-with-feature-stores.md)). An app
feature folder whose store lives in the package uses the package folder's name,
such as `Features/WorklogCorrection` in both targets.

### Module responsibilities

- [tracker-domain](../../crates/tracker-domain/src/lib.rs): task, project and
  worklog identities, validated names, interval rules, tracking transitions,
  inactivity periods and daily note dates and text. No database, network or UI work; operation instants are
  inputs.
  [`calendar`](../../crates/tracker-domain/src/calendar.rs) owns the date text
  and finds time zones by their exact IANA name in the compiled-in tz rules
  ([ADR 0061](adr/0061-use-jiff-for-time-and-keep-chronos-text.md)).
- [tracker-application](../../crates/tracker-application/src/service/mod.rs):
  synchronous use cases through one
  [`TrackerRepository`](../../crates/tracker-application/src/repository.rs)
  contract, calendar and search policies, and semantic failures
  ([ADR 0012](adr/0012-share-client-query-and-failure-policies.md),
  [ADR 0022](adr/0022-consolidate-application-and-repository-contracts.md)).
  It groups worklogs into local days and checks worklog corrections with one
  function that the write, `tt-cli` and the correction preview share
  ([ADR 0049](adr/0049-group-worklogs-into-local-days-in-the-rust-core.md)).
  It reads every worklog of a time range with its task and builds the day
  overview from them
  ([ADR 0052](adr/0052-compute-the-whole-day-overview-in-the-rust-core.md)).
  `switch_times` suggests the times of a backdated switch and reads typed ones
  ([ADR 0057](adr/0057-suggest-and-read-backdated-switch-times-in-the-rust-core.md)).
  `task_query` reads the project after a `#` from the text that finds or creates a task
  ([ADR 0075](adr/0075-read-a-project-after-a-hash-in-the-rust-core.md)).
- [tracker-storage](../../crates/tracker-storage/src/sqlite/mod.rs):
  `SqliteRepository` implements the repository contract with database paths,
  [migrations](../../crates/tracker-storage/src/migrate.rs), coherent reads and
  transactional writes. Constraints and triggers also guard direct SQL writes.
  The range read joins worklogs and their tasks in one query. Creating or
  renaming a project checks in Rust, under the write lock, that the name is
  unique, because SQLite folds only ASCII letters. No constraint guards this
  against direct SQL writes. Creating a task in a project or moving it to one
  checks in the same transaction that the project exists and isn't archived.
  The foreign key guards only the first part against direct SQL writes.
- [tracker-protocol](../../crates/tracker-protocol/src/lib.rs): JSON
  requests, resource reads and command receipts, and `parse_worklog_cursor`, the
  one cursor validation rule. Every change to them or to the routes raises
  `VERSION`, and the health check refuses another version, so no client handles a
  missing route. `scripts/protocol.py` compares the sources with the routes and
  types that `wire.json` pins
  ([ADR 0063](adr/0063-raise-the-protocol-version-for-every-api-change.md)).
  [`timestamp`](../../crates/tracker-protocol/src/timestamp.rs) owns the RFC 3339
  timestamp text: the wire format, `format_microseconds` for the bridge and
  `parse_strict` for CLI options
  ([ADR 0061](adr/0061-use-jiff-for-time-and-keep-chronos-text.md)).
  No HTTP client, server or database
  ([ADR 0017](adr/0017-separate-http-resources-from-client-refreshes.md),
  [ADR 0031](adr/0031-remove-server-revisions-from-writes-and-reads.md)).
- [tracker-server](../../crates/tracker-server/src/lib.rs): HTTP routes,
  serialized operations, request-ID receipt replay and coherent aggregate reads.
  `POST /v1/projects` creates a project and `PATCH /v1/projects/{id}` renames
  it; there is no separate project read
  ([ADR 0019](adr/0019-read-coherent-workflow-state.md),
  [ADR 0027](adr/0027-check-reviewed-task-names-on-the-server.md)).
- [tracker-remote](../../crates/tracker-remote/src/application/mod.rs):
  `RemoteApplication` sends reviewed values without reading first, validates
  responses before publishing them and recovers after failed writes
  ([ADR 0018](adr/0018-compose-resource-state-in-client-workflows.md)). Splits are
  validated locally before they are sent. It keeps the projects from the last task
  list, daily overview or worklog range read and reloads them after each write,
  as it does for tasks.
- [tracker-client](../../crates/tracker-client/src/lib.rs): the `TrackerBackend`
  enum, which dispatches task, project, tracking, history, worklog range,
  report, archive and daily note operations to the local application or
  `RemoteApplication`. `TrackerBackend::day_overview` reads the worklog range
  and builds the day overview from it, so every client can use it.
- [tracker-tui](../../apps/tui/src/app.rs): the `tt` client. One event loop
  handles input, redraw ticks and request completions; a monotonic clock drives
  the elapsed timer
  ([ADR 0011](adr/0011-use-one-tui-event-loop-with-a-fixed-redraw-tick.md)).
- [tracker-cli](../../apps/cli/src/main.rs): the `tt-cli` client. Invalid input
  fails before a backend opens; see the [command reference](../cli.md).
- [tracker-server-app](../../apps/server/src/main.rs): `tt-server` requires an
  explicit loopback or Tailscale bind address and defaults to `tt-server.db`.
- [tracker-bridge](../../crates/tracker-bridge/src/backend.rs): the
  [C interface](../../crates/tracker-bridge/include/TrackerBridge.h)
  of the Rust static library that both desktop apps link. A failed request to
  the server returns a message for the user and, as `detail`, the technical
  reason, which the apps only log. Rename, archive,
  stop, switch and worklog writes carry the reviewed values, and so do project renames, moves of a
  task to a project and daily note saves
  (`tt_bridge_save_daily_note_at`); `tt_bridge_daily_notes` reads one day's notes. A refresh
  returns the task list it read, with every task, every project
  ([ADR 0059](adr/0059-give-each-task-an-optional-project.md)) and the running worklog. A refresh
  of the totals adds the report
  ([ADR 0068](adr/0068-return-the-task-list-from-the-bridge-refresh.md)). Creating a task (`tt_bridge_create_task_at`, or
  `tt_bridge_create_task_in_project_at` for one with an optional project) or a project, restore
  (`tt_bridge_unarchive_task_at`), resume (`tt_bridge_resume_tracking_at`,
  which starts only while nothing runs) and bulk archive
  (`tt_bridge_archive_inactive_tasks_at`) carry none. The bridge sends every
  write to the backend and keeps no write gate. The server refuses a stale
  write only when it carries reviewed values; create, restore, resume and bulk
  archive can apply to state that changed since the last read
  ([ADR 0048](adr/0048-let-the-server-refuse-stale-writes.md)).
  `tt_bridge_worklog_days`, `tt_bridge_preview_worklog_correction`,
  `tt_bridge_switch_times`, `tt_bridge_project_totals` and `tt_bridge_read_task_query` take a JSON request and need no open bridge.
  `tt_bridge_close_worklog_gaps` reads the task's worklogs in the chosen minutes
  and returns the times that the correction then previews and sends.
  `tt_bridge_day_overview` reads the last seven local days for a time zone and
  returns the day overview, with totals per task and per project, task names and
  project IDs on segments and task totals, and each
  segment's whole worklog start and end
  ([ADR 0052](adr/0052-compute-the-whole-day-overview-in-the-rust-core.md)).
- [TrackerClient](../../apps/swiftui/TrackerClient/Sources/TrackerClient/App/TrackerFeatures.swift):
  feature state, `TrackerFeatures` and `TrackerSync` behind injected client,
  report, clock, scheduler and settings interfaces. Each action sends its request right away; each feature
  disables only its own controls while a request runs
  ([ADR 0026](adr/0026-use-swift-observation-for-native-presentation.md),
  [ADR 0029](adr/0029-send-native-requests-directly.md)). Views read the task
  list, tab and each tab's selected task from the observable `TaskCatalogStore`,
  which also holds the sidebar's project filter, because it chooses a new
  selection only among the tasks that the filter shows,
  the projects from `ProjectStore`, the tab's tasks per project, which projects
  are collapsed and which one the sidebar is filtered by from `TaskGroupStore`,
  whether the detail pane shows the day overview or that task from
  `NavigationStore`, the shown task's worklogs from `WorklogHistoryStore`, the last seven days, the
  selected day and the selected worklog from `DayOverviewStore`, the
  connection settings and status from `ConnectionStore`, the running worklog, tracking error and timer
  text from `TrackingStore`, today's status, task totals and project totals from
  `DailyTotalsStore`, the auto-pause preference and status from
  `TrackingAutomationStore`, whether tracking can start or stop from
  `TrackingAvailability`, what the toolbar's tracking pill shows from
  `TrackingPill`, and each dialog's state from its own feature store
  ([ADR 0030](adr/0030-replace-the-session-with-feature-stores.md)). The
  window reads one `DetailDestination` from `NavigationStore`, and the
  detail pane, the window title and whether the toolbar shows the tracking
  pill all follow it. The menu
  bar observer reads these stores, the last tracked task from `MenuBarStore` and
  the start and stop checks from `TrackingAvailability` through one
  `Observations` loop, and `TrackerMenuSources` computes the names of the
  running task and its project from the connection, tracking, catalog and
  project stores. `QuickTrackStore` builds the Quick Track dialog from `QuickTrackInputs`, which `QuickTrackSources`
  reads from the stores, and the task IDs that the client's `searchTasks`
  returns, and starts and stops tracking through `TrackingStore`. While the
  dialog shows, it observes the task list in `TaskCatalogStore` and the projects
  in `ProjectStore` and searches again when the tasks or the project that the
  text means change.
  `tt_bridge_read_task_query` reads the project after a `#` from the typed text
  ([ADR 0075](adr/0075-read-a-project-after-a-hash-in-the-rust-core.md)). The store
  creates a new project through `ProjectStore`, and `TaskGroupStore` gives it the
  sidebar's project order. Its since
  step switches as of an earlier time with the instant that
  `tt_bridge_switch_times` suggests or reads from the typed text, through the
  package's `WorklogRules` contract. When the step opens, the store reads the
  chosen task's latest worklog with `history`, so that no offered time
  overlaps it
  ([ADR 0057](adr/0057-suggest-and-read-backdated-switch-times-in-the-rust-core.md)).
  Quick Track and the menu bar share `TrackingAvailability`, `TaskCopying`
  (the values the copy actions copy) and `DurationLineText`, and neither
  depends on the other's folder. `GlobalShortcuts` holds the Open menu and Open Quick Track
  shortcuts and depends on neither feature. `QuickTrackStore` reports
  whether the dialog shows to `TrackerSync` through a closure that
  `TrackerFeatures` sets, and `TrackerSync` passes it on to `TrackingStore`
  ([ADR 0044](adr/0044-show-quick-track-in-a-non-activating-panel.md)).
  `TrackerSync` loads,
  refreshes and polls the stores, handles visibility, sleep
  and wake, switches the connection, and reloads after dialog writes ([ADR 0032](adr/0032-move-the-dialogs-into-feature-stores.md)).
  Each store keeps its own observed values current. `Shared/DisplayClock` ticks
  every second while a window, the menu or the Quick Track dialog shows a running worklog, and every
  minute while the menu bar shows today's total; `TrackingStore` refreshes the
  timer text and `DailyTotalsStore` today's totals on each tick
  ([ADR 0039](adr/0039-let-the-stores-keep-their-own-values-current.md)).
  On a connection change `TrackerSync` calls `acceptConnection`, in a fixed order, on each store that holds state of the previous connection
  ([ADR 0038](adr/0038-move-the-remaining-feature-rules-out-of-tracker-sync.md)).
  It hands a loaded task list to the stores in a fixed order through their
  `acceptTaskList` methods and passes the values one store needs from
  another, such as the running worklog before and after the update.
  `WorklogHistoryStore` and `DayOverviewStore` decide from them whether to
  reload, both by `Shared/ReloadRule`: when the list shows a change, when it
  ends a stale connection, or a minute after the last load
  ([ADR 0071](adr/0071-reload-the-shown-worklogs-by-one-rule.md)). A history
  reload keeps the older pages that the user loaded.
  `DayOverviewStore` loads a new connection's overview in
  its `acceptConnection`. `TrackerSync` also tells it
  whether the Mac is awake and the main window visible, and reloads it after
  task and worklog writes. The first task list that reloads the overview after
  local midnight moves today forward.
  `TrackerSync` requests the task list and today's report in one request.
  `DailyTotalsStore` says which day to request, takes in the reply or the
  failure, and checks the report. `TrackerSync` then hands the task list of a
  valid report to all stores
  ([ADR 0072](adr/0072-send-the-refresh-request-from-tracker-sync.md)).
  `DailyTotalsStore` also runs the midnight rollover timer.
  It reads the tasks from `TaskCatalogStore` and the running worklog from
  `TrackingStore`, so `TrackerSync` hands it each task list after those two.
  `TrackingAvailability` reads the connection, catalog and tracking stores to
  decide which tracking requests are possible. `TrackingStore` starts and
  stops tracking after asking it, and `MenuBarStore` runs the status item's
  primary action through `TrackingStore`. `TrackingPill` reads the tracking,
  catalog, project and connection stores and `TrackingAvailability`. While
  nothing runs, it shows the task that `NavigationStore` shows, and Show Task
  selects its task there. It starts and stops
  tracking through `TrackingStore`, and keeps the clicked state shown until
  the store calls back that the request ended. The app turns the display clock's
  minute ticks on and off through `MenuBarStore` while the menu bar shows the
  daily total. `TrackingStore` cancels a pending
  auto-resume and reloads the task list through closures that
  `TrackerFeatures` sets, so `Tracking` doesn't depend on `TrackingAutomation`.
  It shows a failed request's error once that reload returns: in Quick Track
  while that is open, otherwise as an alert in the tracker window, which waits
  while the window is closed.
  `TrackingAutomationStore` pauses the running timer when the screen locks and
  resumes its task when the screen unlocks. It records and shows failures on
  `TrackingStore` directly, and reloads through a closure that
  `TrackerFeatures` sets.
  `WorklogCorrectionStore`, `WorklogMoveStore` and `WorklogSplitStore` observe
  the worklog that `TrackingStore` stopped last, so their open dialogs take over
  the end after a stop, a switch or an auto-pause. The move and split dialogs
  search their destinations with the task search that Quick Track uses, and list
  them below their projects in the order of `TaskGroupStore` while nothing is
  typed, and in the search's order otherwise
  ([ADR 0075](adr/0075-read-a-project-after-a-hash-in-the-rust-core.md)).
  `TrackerFeatures`, which `TrackerAppRuntime` and the
  test fixture create, creates and holds the stores, `TrackingAvailability`,
  `TaskCopying`, `TrackerMenuSources`, `QuickTrackSources` and `TrackerSync`,
  and passes the
  dialog stores `TrackerSync`'s `reloadAfterTaskWrite(then:)` or
  `reloadAfterWorklogWrite()` as their reload closures. `TaskCreationStore` also
  gets `NavigationStore.show(_:)` and `ProjectStore`, which owns the projects
  that each task list load brings, creates new ones, renames them and keeps the
  default project for new tasks, whose ID the app saves on this Mac.
  `TaskCreationStore` opens with the project of the filter in `TaskGroupStore`, or
  else with that default. For a task in a new
  project, `TaskCreationStore` sends two writes, the project and then the task.
  `TaskMoveStore` moves a task to another project, to none or, with the same two
  writes, to a new one. `ProjectManagementStore` holds the Projects dialog and
  adds and renames projects through `ProjectStore`.
  `NavigationStore`, `TaskMoveStore`, `TaskArchivingStore` and `QuickTrackStore` expand a
  task's project through `TaskGroupStore` when they show, move, restore or create the task.
  This turns off a filter that hides the task, and so does `TrackingStore` when a task starts.
  The dialog stores and `TrackingStore` also share one
  `Features/Presentation/PresentationGate`, which a dialog store claims while
  its sheet shows and `TrackingStore` and `TaskMoveStore` claim while their
  error alert shows. Its `canPresent` is the one rule for whether a dialog can
  open: the connection is confirmed and nothing is claimed. Views and each
  store's `open` read it, and
  a store adds only a condition of its own, such as a deletion's ended worklog
  ([ADR 0036](adr/0036-let-dialog-stores-claim-a-presentation-gate.md),
  [ADR 0055](adr/0055-let-the-presentation-gate-decide-whether-a-dialog-can-open.md)).
  A store that reopens its own dialog after a failed write, such as a failed
  unarchive, doesn't check the gate, so that dialog can still show behind
  another one.
  The stores that read in the background, such as the Quick Track and
  destination searches, the archive preview and the history pages, send each
  read through `Shared/LatestRequest`. It drops a reply once a newer read of the
  same kind started or the store reset it, for example when a dialog closes or
  the connection changes. `TrackerSync` also requests the task list with today's
  report through one, whose replies only a connection change drops.
  `scripts/swift-style.py` rejects hand-written `generation` and `revision` counters in the package
  ([ADR 0050](adr/0050-drop-superseded-replies-through-one-helper-per-client.md)).
  It also rejects a `*Store` class's stored `var` that other types can
  assign, unless it is `private(set)` or carries an `owned-state-exception`
  comment with a reason ([ADR 0054](adr/0054-keep-shared-state-in-one-owning-store.md)).
  Settings checks a connection with the stateless `testConnectionSettings`
  function, which leaves the current connection unchanged.
  Views change the tab on `TaskCatalogStore`, show the day overview or a task
  on `NavigationStore`, and retry the history and load older pages on
  `WorklogHistoryStore`. Each piece of shared state has one owning store,
  which holds it as `private(set)` and changes it through its own methods.
  `NavigationStore` owns what the detail pane shows; `TaskCatalogStore` keeps
  each tab's selected task. `WorklogHistoryStore` and `DayOverviewStore`
  observe `NavigationStore` through one `Observations` loop each and load on
  their own, so no store calls them after a tab or selection change
  ([ADR 0054](adr/0054-keep-shared-state-in-one-owning-store.md)). The overview opens the worklog dialogs with the segment's
  whole worklog, whose start and end midnight doesn't cut. In the app, the
  history's row menu and the overview's inspectors and block menu draw one
  `Features/WorklogActions` set, so they list the actions in one order. `WorklogHistoryStore` reads the shown task from
  `NavigationStore` and the stale connection from `ConnectionStore`, sends its
  own page requests, and records each failure on `ConnectionStore`. The
  overview and the archive preview do the same, and `DailyTotalsStore` records a
  failed report there.
  `ConnectionStore` keeps the failures that need recovery and reports them to
  `TrackerSync`, which marks today's totals as cached and makes sure that a poll follows
  ([ADR 0053](adr/0053-record-read-failures-on-the-connection-store.md)). Only `ConnectionStore` keeps the connection failure; the
  history and the overview show it when they have no read error of their own.
  Views connect and retry
  on `ConnectionStore` and turn the auto-pause on or off on
  `TrackingAutomationStore`. Through closures that `TrackerFeatures` sets,
  `ConnectionStore` lets `TrackerSync` switch the connection, refresh and
  react to a failed request.
  Turning the auto-pause on while the screen is locked pauses a running timer.
  No view reads `TrackerSync`.
  User actions live on the store of the feature that owns them. A view reads
  that store from the environment, and a package store reaches `TrackerSync`
  only through a closure that `TrackerFeatures` passes
  ([ADR 0035](adr/0035-put-user-actions-on-feature-stores.md)).
- [TimeTrackerSwiftUI](../../apps/swiftui/Sources/TimeTrackerSwiftUI/App/TimeTrackerApp.swift):
  one tracker window, Settings, the menu bar item, the Quick Track panel, the
  two global shortcuts and lifecycle handling. The `GlobalShortcuts` folder
  registers Open menu and Open Quick Track with macOS and saves them. The
  application runtime connects them: Open menu toggles the status item's menu,
  Open Quick Track toggles the panel, and the status item tells the shortcuts
  when its menu opens and closes. The Quick Track panel is a non-activating
  `NSPanel`, so it takes keyboard input without bringing the app or its window
  forward
  ([ADR 0044](adr/0044-show-quick-track-in-a-non-activating-panel.md)). The
  serial
  [`TrackerWorker`](../../apps/swiftui/Sources/TimeTrackerSwiftUI/Infrastructure/RustBridge/TrackerWorker.swift)
  keeps bridge calls and decoding off the UI thread and runs them in order.
  The history, the correction sheet, Quick Track and the daily totals take worklog days, the
  correction check, switch times, project totals and the project in a typed text from the Rust core through the package's
  `WorklogRules` contract, and
  the day overview reads its days from `tt_bridge_day_overview` through `TrackerWorker`;
  [`RustWorklogRules`](../../apps/swiftui/Sources/TimeTrackerSwiftUI/Infrastructure/RustBridge/RustWorklogRules.swift)
  passes the JSON to the five bridge exports on the calling thread, because
  they need no connection
  ([ADR 0049](adr/0049-group-worklogs-into-local-days-in-the-rust-core.md)).
  The views take spacing, radii, fonts, opacities, colors, icon sizes, border
  widths and animations from the design
  tokens in `Shared/DesignTokens`, and `scripts/swift-style.py` rejects number
  literals in view styling elsewhere
  ([ADR 0040](adr/0040-use-design-tokens-for-spacing-type-and-color-in-the-macos-app.md),
  [ADR 0041](adr/0041-add-icon-border-and-motion-tokens-for-the-tracking-pill.md)).

- [tt-desktop](../../apps/omarchy/src/App/AppController.cpp): the Omarchy
  client, C++ and Qt Quick built with qmake6. `RustTrackerGateway` runs every
  bridge call on one worker thread and answers on the GUI thread through the
  `TrackerGateway` interface, which tests replace with a scripted fake. Feature
  stores under `src/Features` hold the task list and selection
  (`TaskCatalogStore`), the running worklog (`TrackingStore`), today's totals
  (`DailyTotalsStore`), the selected task's history (`WorklogHistoryStore`),
  the connection (`ConnectionStore`) and each dialog's draft. `App/TrackerSync`
  reads tasks, tracking and today's report in one worker job after connecting,
  after every write, at midnight and on a 30-second poll. Every read on
  `TrackerGateway` takes a ticket from a `Shared/LatestRequest` slot that the
  reader, a feature store or `TrackerSync`, owns. The ticket drops the answer
  once a newer read or a reset replaced it or the reader is gone. `TrackerSync`
  resets its slot on a new connection or a new day, so a read for the old
  source or day never reaches the stores. Writes and `connectTo` answer through
  plain callbacks. On quit, `RustTrackerGateway` still runs queued writes but
  skips queued reads and reconnects. `Bridge/WorklogRules` calls the bridge's
  pure exports on the GUI thread: `WorklogHistoryStore` gets its worklog days
  and hour axis from `tt_bridge_worklog_days`, and the correction dialog checks
  its draft with `tt_bridge_preview_worklog_correction`. The app keeps only the
  labels and axis positions, and its tests run the real Rust rules
  ([ADR 0049](adr/0049-group-worklogs-into-local-days-in-the-rust-core.md)).
  `Bridge/WorklogRules` is the only part of `Bridge` that features include;
  every call that needs an open bridge goes through `TrackerGateway`.
  Lists that views show, such as the sidebar tasks, the history timeline, today's
  shares and the dialogs' task lists, are `QAbstractListModel` subclasses of
  `Shared/KeyedListModel`. They update rows in place by a stable key, so a poll or
  a clock tick keeps each unchanged row's delegate and open menu;
  `scripts/omarchy-list-models.py` rejects `QVariantList` list properties.
  `Shared/Theme`
  follows the Omarchy theme's `colors.toml` and Hyprland's rounding, and the
  views take font sizes, spacing, opacities and fixed sizes from the
  `Shared/Tokens` singleton, which `scripts/omarchy-qml-style.py` enforces
  ([ADR 0043](adr/0043-use-design-tokens-for-spacing-type-and-opacity-in-the-omarchy-app.md)).
  Task colors don't come from the theme: `Shared/TaskColor` picks them with the
  same 24-entry hue wheel as the macOS app
  ([ADR 0056](adr/0056-pick-task-colors-from-a-24-entry-hue-wheel.md)). The app
  shows the main window only; the Omarchy bar widget, which lives outside this
  repository, is the status indicator and pauses tracking on screen lock
  ([ADR 0042](adr/0042-build-the-omarchy-client-with-qt-quick-on-the-shared-c-bridge.md)).
  The same no-cycles rule as the Swift targets applies to its folders.

## Runtime flow

```mermaid
---
title: Starting tracking in the macOS app in remote mode
---
sequenceDiagram
    actor User
    participant App as macOS app
    participant Tracking as TrackingStore and TrackerSync
    participant Worker as TrackerWorker and bridge
    participant Remote as tracker-remote
    participant Server as tracker-server
    participant Application as tracker-application
    participant Storage as tracker-storage
    User->>App: Start on a task
    App->>Tracking: start, click time, expected worklog
    Tracking->>Worker: start request
    Worker->>Remote: start tracking through TrackerBackend
    Remote->>Server: PUT /v1/tracking, reviewed values, request ID
    Server->>Application: start under the operation lock
    Application->>Storage: compare and write in one transaction
    alt another client changed tracking
        Storage--xServer: active worklog differs
        Server--xRemote: HTTP 409 conflict
        Remote--xTracking: error shown in the feature
    else stored values match
        Storage-->>Server: new active worklog
        Server-->>Remote: command receipt
        Remote-->>Tracking: saved
    end
    Tracking->>Worker: reload tasks and today's totals
    Remote->>Server: GET /v1/state/daily-overview
    Server-->>Remote: tasks, tracking and totals, one transaction
    Remote-->>Tracking: daily overview
    Tracking-->>App: changed values only
```

The worker lane covers `TrackerWorker`, the `tt_bridge_start_tracking_if_active_at`
export of `tracker-bridge` and `TrackerBackend` in `tracker-client`. Replies
run back through it; the diagram skips those hops. The reload reads
`GET /v1/tasks` first only while the connection is unconfirmed or stale.
The transport resends a failed write once with the same request ID. If that
also fails, the app reports that the change could not be confirmed and doesn't
resend it.

```mermaid
---
title: Loading older history in the TUI in local mode
---
sequenceDiagram
    actor User
    participant Tui as tracker-tui
    participant Backend as tracker-client
    participant Application as tracker-application
    participant Storage as tracker-storage
    participant Db as tt.db
    User->>Tui: presses o to load older worklogs
    Tui->>Backend: next page after the task cursor
    Backend->>Application: worklogs after cursor
    Application->>Storage: page after ID and history counter
    Storage->>Db: one read transaction: counter, anchor and next 50 rows
    alt a start changed or the anchor is gone
        Db-->>Storage: counter differs
        Storage--xTui: worklog history changed
        Tui->>Backend: newest page
    else cursor still valid
        Db-->>Storage: rows
        Storage-->>Tui: page and next cursor
    end
    Tui-->>User: list on the next redraw tick
```

```mermaid
---
title: Loading the day overview through the bridge in remote mode
---
sequenceDiagram
    actor User
    participant App as Desktop app
    participant Bridge as tracker-bridge
    participant Backend as tracker-client
    participant Application as tracker-application
    participant Remote as tracker-remote
    participant Server as tracker-server
    participant Storage as tracker-storage
    User->>App: opens the day overview
    App->>Bridge: tt_bridge_day_overview, time zone and now
    Bridge->>Backend: day_overview, time zone and now
    Backend->>Application: day_overview_range
    Application-->>Backend: start of the oldest day to tomorrow
    Backend->>Remote: worklogs in range
    Remote->>Server: GET /v1/state/worklog-range
    Server->>Storage: worklogs and tasks, one query
    Storage-->>Server: rows by start
    Server-->>Remote: bounds, tasks and worklogs
    Remote-->>Backend: worklogs with their tasks
    Backend->>Application: day_overview
    Application-->>Backend: seven days
    Backend-->>Bridge: seven days
    Bridge-->>App: days as JSON
```

The server lane also covers `tracker-application`, which passes the read to
storage under the operation lock. In local mode `TrackerBackend` reads the
same rows from `tracker-storage` without HTTP. `tracker-client` asks
`tracker-application` for the days on the client, where the time zone is
known, because the server never learns it. The bridge only converts the days
to JSON, so the TUI and CLI can call the same `TrackerBackend::day_overview`.

## Revisions and concurrency

The server keeps no global revision. Guarded writes carry the values the caller reviewed,
and the shared application and storage operations compare them with stored state
in the same transaction as the write. Database counters guard history paging in
local and remote mode.

| Mechanism | Stored in | Protects against |
| --- | --- | --- |
| Reviewed values | The request | A write based on an outdated worklog, active timer, task name, task project, project name or daily note |
| Request ID | Server memory, at most 1,024 successful receipts | A resent command running twice while its receipt is cached |
| Per-task history counter | `history_order_revision` on each task | Continuing a task's history after a worklog start changed or a worklog moved |
| Global history counter | One `global_worklog_revision` row | Continuing the all-worklogs history after any worklog write |

**Reviewed values.** Correction compares the original worklog times; move,
split and deletion also compare the original task. A mismatch returns HTTP 409
`worklog_changed`. Start and switch compare the expected active worklog; stop
rejects a replacement timer and succeeds when no timer remains. Rename and archive
compare `expected_name` when the request carries it. Moving a task to a
project compares `expected_project_id`, where an absent value expects no
project, and a project rename compares `expected_name`. A changed timer, name
or project returns HTTP 409 `conflict`. A daily note save compares `expected_text`, where
an absent value expects no note; a mismatch returns HTTP 409
`daily_note_changed`
([ADR 0047](adr/0047-keep-a-daily-note-per-task-and-local-date.md)). Writes to unrelated tasks or worklogs never reject a
command. Create, restore, bulk archive, and rename or archive without
`expected_name` carry no reviewed values; `tt-cli tasks rename` and
`tasks archive` send no expected name and act on the current task.

**Request replay.** `WriteGuard.request_id` identifies a command. Under the
operation lock, an identical cached command returns its receipt with
`replayed: true`; the same ID with a different command returns HTTP 409. A
restart or eviction forgets receipts, so an old command can run again if its
reviewed values still match. This is bounded replay protection, not exactly-once
execution ([ADR 0031](adr/0031-remove-server-revisions-from-writes-and-reads.md)).

**Coherent reads.** `GET /v1/tasks` and `/v1/state/daily-overview` read
tasks, tracking, every project and totals in one SQLite transaction under the
operation lock. `/v1/state/worklog-range` reads the worklogs of a range with
their tasks in one query and every project in the same transaction.
Separate task, tracking, history and report reads stay independent.

**History counters.** SQLite triggers update the counters inside the worklog
write, including writes from other local processes. A continuation checks the
counter, resolves its anchor by ID and reads the next rows in one transaction; a
changed counter or missing anchor returns HTTP 409 `worklog_history_changed` and
needs a fresh first page. Renames, archiving, inserts, deletions and end-only
edits leave the task counter unchanged, because existing rows keep their order.
A split is an end-only edit plus an insert, unless it moves the earlier half to
another task. The global
counter changes on every worklog write.

The guards coexist because they cover different things: counters cover history
order, reviewed values cover the state a command was reviewed against, and both
also apply to local clients that never reach the server.

## Tests and quality gates

Unit tests sit next to the code. In the Rust core, property tests check rules that
must hold for every input, with a fixed seed
([ADR 0066](adr/0066-check-rules-for-every-input-with-property-tests.md)).
Black-box E2E tests drive the clients and the
HTTP API through their public interfaces. `scripts/check.py` runs the checks that a
branch's changes need, with CI's Rust and Swift versions, and the pre-push hook runs
the ones a pushed commit hasn't passed yet. `check.py --full` adds the `tt-desktop`
E2E tests and the focused Swift mutation check before a pull request is marked ready
([ADR 0058](adr/0058-check-pushes-locally-and-start-ci-when-a-pr-is-ready.md),
[ADR 0062](adr/0062-run-every-mutation-test-at-night.md)).
Rust changes run `cargo fmt --all --check`, Clippy with warnings as errors,
`cargo llvm-cov` for the full test suite with coverage and `cargo crap`. Every
change runs the Python script tests, `scripts/adr.py check`,
which keeps the numbers of the decision records unique, `scripts/protocol.py
check`, which compares the HTTP API with its pinned version,
`scripts/file-size.py`, which limits the length of source files,
`scripts/swift-style.py --ui-tests`, which rejects a UI test class that inherits
another class's tests, `scripts/fixed-waits.py`, which rejects a fixed wait in a
test without a reason, and `apps/swiftui/explore/charter_folders.py`, which checks that
each folder in `Features` and `Shared` of the macOS app belongs to one exploratory charter. Swift changes also
run `scripts/swift-style.py`, whose SwiftLint rules limit the complexity of a function,
the Swift feature dependency check and the Swift tests with coverage.
Changes to `tt-desktop`, the Rust crates or `tt-cli` run
`apps/omarchy/bin/lint` (clang-format, the QML design tokens, the list model check,
the feature dependency check and clang-tidy), `apps/omarchy/bin/test --coverage`
(Qt Test, then the unit tests of the exploratory test tools in
`apps/omarchy/explore` and a check that they and the E2E suite in
`apps/omarchy/e2e` don't import each other) and the release build.
A machine leaves the checks it can't run to CI, and none of them checks the macOS app. Mutation checks with cargo-mutants
and `scripts/swift-mutations.py` cover the files a task changed
([ADR 0014](adr/0014-scope-mutation-checks-to-task-changes.md),
[ADR 0064](adr/0064-mutate-only-the-production-files-a-swift-branch-changed.md)).

CI starts when a pull request is ready for review. It runs formatting, lint, the
checks that every change runs, Rust tests with coverage and CRAP, the Swift
feature dependency check, Swift style, tests and coverage on Linux, a focused Swift
mutation check on pull requests, and the `tt-desktop` lint, tests, release build and E2E tests in an Arch
Linux container
([ADR 0015](adr/0015-use-github-hosted-runners-for-ci.md),
[ADR 0025](adr/0025-fit-native-ci-within-the-macos-runner-limit.md)). The Swift,
Swift mutation and UI explorer jobs run only when a change touches the paths they read
([ADR 0051](adr/0051-run-platform-ci-jobs-only-for-the-paths-they-read.md)).

CI has no macOS job for a pull request. Before the merge, an agent runs
`scripts/mac-checks.py` on a linked Mac that is set aside for agent work. It builds the
app, runs three UI smoke tests and the layout check, and reports the commit status
`Mac checks`, which `main` requires
([ADR 0065](adr/0065-check-the-macos-app-on-the-mac-mini.md)). For a change to
`tools/ui-explorer`, it checks what the tool's macOS driver refuses and that it records a
video. A change that can't affect the app or the driver gets the status without a run.

All
Rust and Swift mutants ([ADR 0062](adr/0062-run-every-mutation-test-at-night.md)) and
the full native macOS UI suite with the Swift package and Rust tests on macOS
([ADR 0060](adr/0060-run-the-full-native-ui-suite-at-night.md),
[ADR 0067](adr/0067-test-journeys-in-the-native-ui-suite.md),
[ADR 0073](adr/0073-run-the-native-ui-suite-in-one-job.md)) run at night on
GitHub, and by hand for a branch. A scheduled T3 Code task on `saiph` starts them when
`main` has a commit they haven't tested. On a Mac with several projects, the native UI
tests hold a screen lock that the other projects' UI tests also take.

For exploratory testing of the macOS app, an agent drives the real app with
[`tools/ui-explorer`](../../tools/ui-explorer/README.md) and records bugs as replays.
The tool is no part of Time Tracker: it is a Cargo workspace of its own whose Rust core
runs the sessions, and a separate Xcode project that clicks, types and reads the screen.
For a video of a replay, that project loads a small library into the tested app, which
then records only itself
([ADR 0076](adr/0076-record-videos-from-inside-the-tested-app.md)).
[`apps/swiftui/explore`](../../apps/swiftui/explore/README.md) connects Time Tracker to
it with settings, test data and the test charters. On a Mac with several projects, a
settings file of that Mac tells the tool to take the same screen lock as the native UI
tests ([ADR 0070](adr/0070-keep-the-exploratory-tool-in-its-own-rust-workspace.md)).
`nightly.py` there chooses the charter for a nightly run from the commits since its last
one, and keeps its state and the latest run outside the repository, on the Mac that runs
it. It is made for a scheduled T3 Code task on the Mac mini and leaves the screen free
from 04:00. Confirmed findings become GitHub issues, whose replays the later runs repeat.
Changes to either folder run the workspace's `cargo fmt`, Clippy and tests.

## Decisions

The [decision records](adr/README.md) each start with their status. Follow the
supersession notes when reading older records. Protocol and schema upgrade steps
are in [Deploy a server](../deployment.md#protocol-and-schema-upgrades).
