# Time Tracker architecture

Time Tracker shares one Rust core across a terminal UI, an automation CLI, a
native macOS app and an Omarchy desktop app. Each client opens a local SQLite
database or sends the same actions to `tt-server`, which owns its own database.
Domain rules and persistence live in Rust; clients own presentation, input and
scheduling ([ADR 0021](adr/0021-share-concrete-client-backend.md),
[ADR 0042](adr/0042-build-the-omarchy-client-with-qt-quick-on-the-shared-c-bridge.md)).

## Domain language

- **[Task](../../crates/tracker-domain/src/task.rs)**: a reusable activity with a
  name. Archiving hides it and keeps its worklogs.
- **[Project](../../crates/tracker-domain/src/project.rs)**: groups tasks. A task
  has one project or none, and its worklogs count for that project. Only
  `tt-cli` and the macOS app show projects so far.
- **[Worklog](../../crates/tracker-domain/src/worklog.rs)**: a recorded interval
  of one task; without an end it is active. Worklogs of one task can't overlap,
  and they can be corrected, split, moved and deleted.
- **[Active tracking](../../crates/tracker-domain/src/tracking.rs)**: the tracker
  is idle or runs one worklog across the database. Switching stops the old worklog
  and starts the new one in one write; closing a client leaves tracking running.
- **[Backdated switch](../../crates/tracker-application/src/switch_times.rs)**: a
  switch as of an earlier time, for one the user forgot.
- **Operation instant**: the time a client supplies for an action. The core never
  reads the clock for it.
- **History page**: up to 50 worklogs, newest first, continued with a cursor.
- **[Worklog day](../../crates/tracker-application/src/worklog_days.rs)**: one
  local date of a task's history. A worklog past midnight has a segment on each
  date it touches.
- **[Day overview](../../crates/tracker-application/src/day_overview.rs)**: the
  last seven local days across all tasks, with gaps and totals.
- **[Report](../../crates/tracker-application/src/service/reports.rs)**: task
  totals for an interval, archived tasks included.
- **[Daily note](../../crates/tracker-domain/src/daily_note.rs)**: what was worked
  on for one task on one local date, separate from its worklogs.
- **Reviewed values**: the values a user saw before a write. Guarded writes carry
  them, and storage rejects the write when the stored values differ.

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

One person uses the application, usually in one window at a time. When another
client or machine changed the same data, rejecting the outdated write and asking
for a reload is acceptable.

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

Each client selects local or remote mode at startup or in its settings, and a
remote failure never falls back to local storage. Local clients can share one
`tt.db`. The desktop apps link `tracker-bridge` as a static library, so each is
one process. [Deploy a server](../deployment.md) covers `tt-server`.

## Modules and dependencies

Arrows show permitted dependencies. The Cargo manifests enforce them between Rust
crates. Nothing compares the diagrams and the table below with the manifests, so
update them when a crate dependency changes.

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

Inside a crate or app, code is split by feature, and features must not depend on
each other in a cycle. For the desktop apps, `scripts/feature-dependencies.py`
checks this against the `feature-dependencies.toml` next to each app
([ADR 0045](adr/0045-enforce-feature-dependencies-with-a-checked-graph.md)).
Review checks it inside the Rust crates.

### Module responsibilities

- [tracker-domain](../../crates/tracker-domain/src/lib.rs): tasks, projects,
  worklogs, tracking transitions and daily notes with their rules. It does no
  database, network or UI work, and every other crate builds on it.
- [tracker-application](../../crates/tracker-application/src/service/mod.rs): the
  use cases, and the calculations that clients share, such as worklog days, the day
  overview and correction checks. It reaches data only through the
  [`TrackerRepository`](../../crates/tracker-application/src/repository.rs)
  contract.
- [tracker-storage](../../crates/tracker-storage/src/sqlite/mod.rs): implements
  that contract with SQLite, including migrations and transactional writes. Local
  clients and the server use the same code.
- [tracker-protocol](../../crates/tracker-protocol/src/lib.rs): the versioned JSON
  requests, reads and receipts that `tracker-remote` and `tracker-server` exchange.
  It contains no HTTP client or server.
- [tracker-server](../../crates/tracker-server/src/lib.rs): the HTTP routes. It
  runs the application's use cases one at a time and replays the receipt of a
  resent command.
- [tracker-remote](../../crates/tracker-remote/src/application/mod.rs): the HTTP
  client. It offers the use cases against a server, validates each response and
  recovers after failed writes.
- [tracker-client](../../crates/tracker-client/src/lib.rs): `TrackerBackend`, the
  one entry point for clients. It sends each operation to the local application or
  to `tracker-remote`.
- [tracker-bridge](../../crates/tracker-bridge/src/backend.rs): offers
  `TrackerBackend` and the pure rules to both desktop apps through a
  [C interface](../../crates/tracker-bridge/include/TrackerBridge.h) with JSON
  results. It keeps no rules of its own.
- [tracker-tui](../../apps/tui/src/app.rs): the `tt` terminal UI. One event loop
  handles input, redraws and finished requests.
- [tracker-cli](../../apps/cli/src/main.rs): the `tt-cli` commands for scripts and
  agents, with JSON output. See the [command reference](../cli.md).
- [tracker-server-app](../../apps/server/src/main.rs): the `tt-server` binary,
  which reads the arguments, opens the database and starts `tracker-server`.
- [TrackerClient](../../apps/swiftui/TrackerClient/Sources/TrackerClient/App/TrackerFeatures.swift):
  the state and actions of the macOS app as a Swift package without Rust, network
  or UI dependencies, so its tests also run on Linux. It reaches the tracker, the
  clock and the settings through protocols.
- [TimeTrackerSwiftUI](../../apps/swiftui/Sources/TimeTrackerSwiftUI/App/TimeTrackerApp.swift):
  the macOS app: tracker window, Settings, menu bar item, Quick Track panel, global
  shortcuts and lifecycle events. Its `TrackerWorker` implements the package's
  client protocol with the bridge.
- [tt-desktop](../../apps/omarchy/src/App/AppController.cpp): the Omarchy app, with
  Qt Quick views over C++ feature stores. `RustTrackerGateway` connects them to the
  bridge. The Omarchy bar widget lives outside this repository.

### State in the desktop apps

Both desktop apps follow the same pattern:

- **Stores**: each feature has a store that owns its state and its user actions.
  Views show the stores' values and call their actions. In the macOS app, a check
  enforces the ownership
  ([ADR 0054](adr/0054-keep-shared-state-in-one-owning-store.md)).
- **`TrackerSync`**: loads tasks, tracking and today's totals after connecting,
  after writes and on a poll, and hands them to the stores.
- **Bridge calls**: calls that need the database or the server run in order on one
  worker, off the UI thread. The pure rules run directly on the caller's thread.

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

The worker lane covers `TrackerWorker`, `tracker-bridge` and `tracker-client`. The
transport resends a failed write once with the same request ID. If that also
fails, the app reports that the change could not be confirmed.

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

The server lane includes `tracker-application`. In local mode, `tracker-client`
reads the same rows from `tracker-storage`. The days are computed on the client,
because the server doesn't know the user's time zone.

## Revisions and concurrency

No global revision guards writes. Each mechanism below covers a different risk.
Reviewed values and history counters also protect local mode, and storage compares
them in the same transaction as the write or read.

| Mechanism | Stored in | Protects against |
| --- | --- | --- |
| Reviewed values | The request | A write based on outdated data |
| Request ID | Server memory, at most 1,024 successful receipts | A resent command running twice |
| Per-task history counter | `history_order_revision` on each task | Continuing a task's history after its order changed |
| Global history counter | One `global_worklog_revision` row | Continuing the all-worklogs history after any worklog write |

A mismatch rejects the operation, which the server reports as HTTP 409. The apps
then reload. Some writes carry no reviewed values and apply to the current state,
such as creating, restoring, resuming and bulk archiving
([ADR 0048](adr/0048-let-the-server-refuse-stale-writes.md)). A server restart
forgets the receipts, so replay protection is limited, not exactly-once execution
([ADR 0031](adr/0031-remove-server-revisions-from-writes-and-reads.md)).

## Tests and quality gates

| Kind of test | What it covers |
| --- | --- |
| Unit tests | Single rules, validations and messages |
| Property tests | Rules of the Rust core that must hold for every input |
| E2E and UI tests | User journeys through the CLI, the HTTP API or the UI |
| Exploratory tests | Agents drive the real [macOS app](../../apps/swiftui/explore/README.md) and [`tt-desktop`](../../apps/omarchy/explore/EXPLORATORY.md) by test charters |

| When | What runs | Where |
| --- | --- | --- |
| Before a push | `scripts/check.py`: formatting, lint, tests and coverage for the changed parts | Pre-push hook |
| Before a pull request is ready | `scripts/check.py --full`: adds the `tt-desktop` E2E tests and Swift mutation tests. `cargo mutants` runs separately for changed Rust files | Development machine |
| When a pull request is ready | The same kinds of checks. Like the ones before, they don't build the macOS app | GitHub CI |
| Before the merge | `scripts/mac-checks.py`: macOS build, UI smoke tests and layout check, if the change can affect the app | A Mac set aside for agents |
| At night | All mutation tests and the full macOS UI suite | GitHub |

[Tests and tools](../agents/testing.md) and [macOS work](../agents/macos.md) have the
commands and the details.

## Decisions

The [decision records](adr/README.md) each start with their status. Follow the
supersession notes when reading older records. [diagrams.html](diagrams.html) holds
older method-level diagrams. Protocol and schema upgrade steps are in
[Deploy a server](../deployment.md#protocol-and-schema-upgrades).
