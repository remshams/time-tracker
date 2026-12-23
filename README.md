# Time Tracker

A time tracker written in Rust. `tt` provides the keyboard-driven TUI, and `tt-cli` provides commands for scripts and external agents. Both run locally or connect to a separate `tt` server on Linux and macOS. A native macOS proof of concept is in [`apps/swiftui`](apps/swiftui/README.md). An Omarchy desktop app, `tt-desktop`, is in [`apps/omarchy`](apps/omarchy/README.md). `plan.md` is the source of truth for scope and milestones.

## Current state

The TUI works end to end. Local mode stores tasks and worklogs in SQLite. Remote mode sends the same actions to a separately running server, which owns its own SQLite database. Both modes seed a new database with three example tasks and keep one timer running across restarts: quitting never stops the active worklog, and the next start resumes it. Tasks are reusable, so starting a task again records a new worklog instead of resuming an old one. Archived tasks can be browsed in their own view and restored from there; restoring preserves the task's identifier, name, and worklogs.

Tasks carry creation and metadata-update timestamps. The default list order puts the most recently worked tasks first without loading their full worklog histories. Tasks without worklogs follow, newest first. The TUI can also order tasks by their latest metadata update or creation time. Starting or switching tracking updates that task's latest-work value and re-sorts the default view, while selection stays with the task.

Both task views support fuzzy name search. Matching tasks appear in order of their latest activity, using the newer of the task's metadata update and latest worklog start. The worklog move dialog uses the same order for its fuzzy destination matches.

Enter opens the selected task's worklog history from either task view. History loads newest first in bounded batches of 50 and includes the active worklog. Timestamps display in an IANA timezone resolved once when the process starts, as `YYYY-MM-DD HH:MM`, without seconds, fractions, or a visible offset. The active row shares the timer header's monotonic duration. A selected history row can be corrected without changing its identity, task, or active state. Completed rows can also be permanently deleted. Press `d` to open a confirmation, then press `y` or Enter. Pressing `d` again confirms too. Escape or `n` cancels. Running worklogs are rejected with the exact message `Running worklogs cannot be deleted`. Deletion works for archived-task history. After deletion, history selects the row now at the deleted index. If no row remains there, it selects the preceding final row. Only empty history has no selection.

The database enforces the tracking rules itself, so a second `tt` process sees the same bounds: an archived task cannot receive new worklogs, a task with an active worklog cannot be archived, at most one worklog is active, and worklogs for the same task cannot overlap. Touching intervals are valid. Completed intervals require an end strictly later than their start, and worklogs for different tasks may overlap. Deletion compares the exact worklog ID, task ID, start, and end before removing a completed row. The delete transaction also returns the task's latest worklog start, so task ordering does not rely on a second read. Seeding, switching, correction, and deletion compare-and-set writes run in transactions, so simultaneous processes neither double-seed a new database nor silently overwrite stale state.

While a timer runs, the visible elapsed time comes from a monotonic clock anchored to the worklog's UTC start, so system clock adjustments do not make the timer jump. Stopping or switching derives its UTC instant from the same clock, so the persisted duration always matches the displayed one. Correcting an active start re-anchors that monotonic clock.

Task names are trimmed, non-empty, at most 256 characters long, and free of control characters. The same rules guard names read back from the database. Renaming, archiving, or restoring a task advances its metadata-update timestamp without moving it backward. Tracking activity does not change that timestamp because recent work is derived from worklogs separately.

## Prerequisites

- Linux or macOS
- A terminal at least 60 columns wide. Narrower terminals show a resize message instead of the interactive interface.
- Rust 1.88 or newer, installed with [rustup](https://rustup.rs). The workspace uses edition 2024, and Ratatui requires Rust 1.88.
- For the checks and coverage, CI's Rust version: `rustup toolchain install 1.100.1 --component clippy,rustfmt,llvm-tools-preview`

## Build and run

```sh
cargo run -p tracker-tui        # run in development
cargo install --path apps/tui   # install the binary as `tt`
cargo run -p tracker-cli -- --help
cargo install --path apps/cli   # install the binary as `tt-cli`
cargo install --path apps/server # install the binary as `tt-server`
python3 scripts/install-macos-app.py # macOS: build and install the native app in ~/Applications
```

### Command line interface

`tt-cli` provides task and project management, tracking, worklog history and editing, and reports without opening a terminal interface. It uses the same local database and application rules as the TUI, or the same remote server through `--server URL`. See the [CLI reference](docs/cli.md) for commands, JSON output, and guarded writes.

### Remote mode

Start a server on an explicit loopback or Tailscale address, then point one or more clients at it:

```sh
tt-server --bind 127.0.0.1:8765
tt --server http://127.0.0.1:8765
```

Use `tt-server --bind ADDRESS:PORT --db PATH` to choose the server database. Without `--db`, the server uses `tt-server.db` in the application-data directory. The compatibility form `tt-server serve --bind ADDRESS:PORT [--db PATH]` supports existing systemd units; `tt serve` now directs users to `tt-server`. The local TUI continues to use `tt.db`; starting either mode does not copy or merge data. The client uses the server for every task, timer, history, and report action and never opens the server database directly. It refreshes shared state about once a second and reconnects after interruptions. If a write loses its response, check the refreshed server state before repeating it; the server keeps the timer running while clients are disconnected. The transport resends a failed write once with the identical body and request ID. The server replays receipts from an in-memory cache of 1,024 entries; after a restart or eviction, an old request can run again if its expected values still match.

Clients and servers must run the same protocol version under `/v1`. Update the server, CLI, TUI and macOS app together; incompatible versions fail the health check before loading resources. See [the upgrade notes](docs/deployment.md#protocol-and-schema-upgrades).

The first remote release assumes a trusted Tailscale network or localhost. HTTP traffic has no application-level authentication or TLS, so bind only to an address available to trusted peers. The server rejects wildcard, public, and ordinary LAN bind addresses and checks non-loopback addresses against the device's current `tailscale ip` output. It also rejects unexpected HTTP Host names. To export or remove the data, stop the server and copy or delete its SQLite database file and associated SQLite sidecar files.

To update a server that runs under systemd on another machine, use the [deployment script](docs/deployment.md). It builds a revision on the host and checks it against a copy of the database. If the revision's migrations change the schema or rows, it shows the changes and deploys only after you pass `--accept-migration-changes`. If the live checks fail, it restores the database backup and the previous binary.

## Data and database location

The database lives in the platform application-data directory:

- Linux: `$XDG_DATA_HOME/Time Tracker/tt.db`, or `~/.local/share/Time Tracker/tt.db` when `XDG_DATA_HOME` is unset
- macOS: `~/Library/Application Support/Time Tracker/tt.db`

On first start the directory is created with mode 0700 and the database file with mode 0600. On every start the final directory and the database file are checked: a symbolic link or an object owned by another user is refused, and permissions of owner-owned objects are repaired to 0700 and 0600. The database itself is opened with `SQLITE_OPEN_NOFOLLOW`.

A new database starts with no tasks. Create tasks through the TUI or CLI. Existing tasks, including example tasks from earlier versions, remain intact. Migrations are concurrency-safe and a database written by a newer version of Time Tracker is refused with a clear error.

## Keybindings

Navigation is keyboard-first. The footer always lists the keys available in the current mode.

The list panel shows Active and Archived as tabs on its top border, with the current view highlighted. The bottom right border shows the current sort order. Active opens by default. Each view remembers its selection and shows its own empty-state text. The timer header keeps showing the running task and elapsed time in the Archived view.

Shared:

- `Tab`: move to the next task tab. `Shift+Tab`: move to the previous one. Navigation wraps between Active and Archived. The compact footer writes `⇧tab` for Shift+Tab.
- `j` / `k` or Down / Up: move the selection, with safe bounds at both ends.
- `s`: cycle through Recently worked, Recently updated, and Recently created ordering. One session-only choice applies to both task views, and selection follows the same task when its row changes.
- `/`: search names in the current task view. Matches update as you type and use latest-activity order even when another list sort is selected. Up and Down navigate results while typing; Enter keeps the filter and restores normal task actions. Escape cancels editing, or clears a committed filter. Switching views clears the filter. Below 110 columns the footer of a filtered Active list uses `␣` for Space.
- `q` or Escape: quit. An active timer keeps running and is recovered on the next start.
- Only unmodified keys act in the task list and confirmation modes; modifier chords other than Ctrl+C are ignored.

Active view only:

- Space: start the selected task, stop the active task, or switch from the active task to the selected one in a single transaction. Stop and switch instants come from the monotonic elapsed clock, so the stored duration always matches what was displayed, even across system clock adjustments. The write also compares the active start, so a correction from another `tt` process forces a state reload and retry instead of saving a different duration. If another process wins any tracking conflict first, the screen reloads tasks, the active timer, and the elapsed clock from the database before the concise error is shown.
- `a`: add a task. `e`: rename the selected task (the input starts pre-filled). `d`: archive the selected task after confirmation. `D`: preview and archive every active task with no worklog in the last 14 days, after confirmation. New tasks get 14 days before they qualify. A running worklog protects its task. The bulk action includes tasks hidden by search. The active task cannot be archived. After a successful add, rename, or archive, the list is updated from the stored result.

Archiving stays in the Active view and remembers the archived task's identifier, so the Archived view selects that task the next time it is opened.

Archived view only:

- `u`: restore the selected task to the Active view without confirmation. The restore stays in the Archived view and removes the row there, and the Active view remembers the restored task for selection. The task keeps its identifier, name, and worklogs. A successful restore uses the authoritative stored task. After a successful write or an ordinary write failure, the application refreshes active tracking; a refresh failure is reported instead of claiming authoritative state.

Worklog history:

- Enter opens the selected task's history from either task view.
- The panel title shows the path back to the source view, for example `Active › Build testing › Worklogs`. Long task names are shortened to keep `Worklogs` visible.
- `j` / `k` or Down / Up moves between loaded worklogs without wrapping.
- `e` corrects the selected worklog. Completed worklogs expose start and end; active worklogs expose only start.
- `m` opens the move dialog and keeps the user in the source history while they search for a destination. Search is fuzzy, ranks matches by latest activity, and excludes the source and archived tasks. Tab and Shift+Tab switch between search and results; Up and Down navigate destination results even while search has focus, while `j` and `k` navigate only in the result list. Enter moves the worklog, and Escape cancels.
- `d` opens a permanent-deletion confirmation for a completed row. `y` or Enter confirms. A second `d` confirms the deletion, so `y` or Enter is not needed. `n` or Escape cancels. The dialog shows the interval and warns that the action cannot be undone. Running rows are never deletable, and archived-task history supports the same action. If deleting loaded rows exposes an older page, `o` loads it and selects its first row.
- `o` loads the next batch of older worklogs when one exists.
- `r` discards the loaded pages and reloads the newest batch.
- Escape returns to the same task and task view. `q` and Ctrl+C quit without stopping active tracking.

Worklog correction:

- The fields contain local `YYYY-MM-DD HH:MM` timestamps. Input is local time. Changed fields align to local wall-clock second 00 before conversion to UTC, while unchanged fields keep their stored seconds and fractions. Times skipped by a daylight-saving change are rejected. When a local time occurs twice, the editor keeps the original timestamp's offset where possible.
- `Tab` or `Shift+Tab` switches between start and end when both exist.
- `j` and `k` move the focused displayed minute forward and backward by five minutes. `J` and `K` do the same by one hour. A nudge makes the field minute-precise, so it discards that field's hidden seconds and fractions before applying the adjustment. If a historical second-level offset change makes the result impossible to represent exactly as a local minute, the adjustment is rejected and the draft stays open.
- Typing edits at the cursor. Left and Right move the cursor; Backspace and Delete remove characters.
- Enter saves. Escape cancels without writing. Ctrl+C quits without writing or stopping active tracking.
- Invalid, overlapping, and stale corrections keep the draft open. The app uses one timezone-rules snapshot for history, correction, parsing, ambiguity handling, and nudges. It first accepts a valid `TZ` IANA name, including common colon and zoneinfo-path forms, then asks Linux or macOS for the OS IANA timezone. If both fail, it uses UTC and shows an error status. A successful correction reloads the newest history page because changing a start may reorder the rows. If that reload fails after the save commits, history is marked unavailable until `r` succeeds rather than showing outdated history rows.

Worklog move:

- Moving is separate from correction. Correction preserves the task; move changes only the owning task.
- A move preserves the worklog ID, timestamps, and active or completed state. It rejects archived destinations, same-task overlap, active-worklog conflicts, stale source data, and cancellation without changing storage. A successful move returns both task aggregates, increments both tasks' history revisions, leaves the UI in the source history, and reloads that history without changing either task's `updated_at`.

A year before `0000` has a sign, such as `-0001`; the month, day, hour, and minute layout stays the same. Timestamps run from year -9999 to 9999 ([ADR 0061](docs/architecture/adr/0061-use-jiff-for-time-and-keep-chronos-text.md)).

Task text input (`a` and `e`):

- Printable characters and Backspace edit the text; Space is ordinary input. Input stops growing at 256 characters, the task-name limit.
- Enter confirms, Escape cancels. An invalid name (empty, control characters, or too long) shows an error and keeps the input open.
- The modal scrolls horizontally: with a long text the tail of the buffer and the cursor stay visible, cutting only on whole characters.

Archive confirmation:

- `y` or Enter confirms, `n` or Escape cancels.
- `D` on the Active tab previews the number of inactive tasks and sample names. A task qualifies only if it was created and its metadata last changed more than 14 days ago and has no worklog overlapping that UTC window or running timer. Confirmation uses the preview's original time and archives eligible tasks in one transaction. Local mode requires the candidate IDs to match the preview. Server mode archives the tasks that match the preview's time and period when it runs and reports the actual count, which can differ from the preview. Recorded positive-duration work starting at or after the preview time prevents a task from qualifying. If confirmation fails, open a fresh preview before trying again. The server accepts the preview time only while it is within 15 minutes of its clock.

Ctrl+C quits from every mode.

## Architecture

Start with the [architecture document](docs/architecture/architecture.md) for the system context, processes, module dependencies, runtime flows and the domain language. Open [architecture.html](docs/architecture/architecture.html) in a browser for the same content with rendered diagrams. The [method-level diagrams](docs/architecture/diagrams.html) cover client state ownership and the Swift-to-Rust bridge call paths.

The workspace has eleven Rust packages:

- `apps/cli`: the `tt-cli` binary. Command parsing and handlers are grouped by tasks, projects, tracking, worklogs, and reports. It uses the existing application services and remote client; it does not access raw SQL or set up a terminal.

- `crates/tracker-domain`: tasks, encapsulated worklogs, tracking state, identifiers, and timestamp-correction invariants. `Task` owns its identity, and `Worklog` owns reusable same-task half-open overlap semantics. The crate has no application, terminal, database, or network code.
- `crates/tracker-application`: backend-neutral repository ports and synchronous use cases. Its source is split into `error`, `model`, `repository`, and task, tracking, and worklog service modules. The `calendar_reports` and `task_search` modules share report boundaries, fuzzy matching, and search ordering across clients. Presentation code uses semantic failure categories, failure origin, and recovery status rather than matching repository failures. Commands return the exact domain value when there is no alternative outcome.
- `crates/tracker-storage`: SQLite persistence. Its adapter is split into `mapping`, `tasks`, `tracking`, and `worklogs`. `SqliteRepository` still owns one `Connection`; transaction-aware helpers continue to take an explicit `&Connection`. Application repository ports contain only the queries and writes used by application workflows. Direct connection access and the full worklog listing compile only for storage tests. The opt-in `test-support` feature adds in-memory databases and plain task lookups, which the TUI, server, client, and C bridge tests use.
- `crates/tracker-protocol`: versioned JSON requests and responses shared by the HTTP adapters.
- `apps/server`: the `tt-server` binary, with argument validation and server database selection.
- `crates/tracker-server`: REST routes that run the application service against the server's SQLite database. It serializes requests against one application instance, runs the application's expected-value checks on writes, and replays receipts for resent requests from a bounded in-memory cache.
- `crates/tracker-remote`: HTTP adapter implementing the application-service ports for the TUI. It keeps confirmed task, tracking, and report observations, returns history pages without caching, sends writes with the caller's reviewed values and no pre-write read, sends client-created UTC timestamps, and refreshes affected resources after writes and reconnections. Selected task-list and totals workflows use purpose-based aggregates from one server read transaction.
- `crates/tracker-client`: shared local and remote dispatch through `TrackerBackend`.
- `crates/tracker-bridge`: the Rust C bridge that the native macOS app and the Omarchy app link.
- `apps/tui`: the `tt` binary. `app.rs` holds `AppState`, the presentation state, and the test-only `App` controller. Its private `TaskCatalog`, `TrackingSession`, and `ShellState` owners live under `app/`. `TaskCatalog` owns task data, ordering, and lookup. `ScreenState` owns task-list state, and history moves that exact state in and out when users return. `ShellState` owns the startup timezone, status, lifecycle, and screen. `AppState` queues application requests, and `runtime::run` executes them and applies their completions. The folders under `screens` contain screen state, commands, keymaps, rendering, and tests. Each screen owns its semantic command enum. `command.rs` contains only the event-loop wrapper, which tags a task-list payload, tags a worklog-history payload, or requests global quit. `AppState::handle_command` dispatches a tagged payload only when its screen is active. Its single mismatch guard leaves dormant state untouched and makes no application-service call. `components` contains shared stateless rendering functions, while `support` contains clock, timestamp, and error helpers. `ui.rs` renders an immutable `AppView`; it never receives `AppState` or the application service. `terminal.rs` owns setup and cleanup, and `main.rs` creates SQLite storage and the application service before starting the TUI.

The architecture cleanup preserves observable behavior. The domain, application, and SQLite split remains intact. In the TUI, `TaskCatalog` keeps task data across screen transitions, history retains the exact task-list state to restore, tracking state stays paired with its monotonic clock, and shell state owns the screen, status, lifecycle, and startup timezone.

The TUI uses one Tokio event loop for terminal events, a fixed redraw tick, and application request completions. It executes local requests synchronously and awaits remote HTTP requests without blocking terminal input. Screen keymaps return typed local commands or a mode-sensitive quit request. The shared key dispatcher filters non-press events, handles Ctrl+C globally, wraps local payloads with the active screen tag, and normalizes quit requests to the global command. At startup, the TUI resolves one IANA timezone-rules snapshot and uses it for the rest of the process. `tracker-application` validates tracking and correction candidates before writing. It uses atomic repository operations for switches, compare-and-set correction, exact compare-and-delete, and bulk archiving. Bulk archive previews read the full candidate set. Local confirmation checks the previewed IDs; remote confirmation recomputes eligibility at the original preview time and period. Both archive in one write transaction. A deletion accepts only the same ID, task, start, and end the UI read. SQLite returns the affected task's latest-work aggregate from that delete transaction, using `MAX(start_us)`, so the application updates task ordering without a post-commit race. The schema guard at version 5 rejects every direct SQL delete of an active worklog. Deletion leaves history cursor revisions unchanged because it does not move any remaining row. Worklog history uses 50-record cursor pages ordered by start descending and `WorklogId` ascending. Cursors carry their task identifier and its history revision, so they cannot cross tasks and another client's start correction resets pagination instead of omitting or duplicating a moved row. Inserts and end-only changes keep cursors valid. In local mode, each history page, the requested and active tasks' latest-work aggregates, and global active state come from one bounded read transaction, so recently-worked ordering, a running row, and the timer header agree without scanning every task's history. Remote history pages carry scoped worklogs and their continuation cursor; callers refresh tracking separately when required. Clearing tracking includes the worklog the TUI expects to stop, so stale state cannot stop another process's timer. The TUI displays worklog timestamps in local `YYYY-MM-DD HH:MM` form. Changed correction fields align to local wall-clock second 00 before conversion to UTC. Historical offsets can therefore produce a UTC instant with nonzero seconds. Unchanged fields retain their stored UTC seconds and microseconds. Durations and live timers remain `HH:MM:SS`. The TUI does not sequence persistence or handle SQLite errors.

Terminal setup and teardown are staged: raw mode, the alternate screen, and cursor visibility are tracked in one restoration state shared by the guard and the panic hook, so exactly the completed stages are restored exactly once, and a raw-mode failure writes no escape sequence at all.

## Terminal theming

The TUI uses named ANSI colors, terminal defaults, and reverse video rather than fixed RGB values. The terminal emulator supplies the palette, so the same binary works with local themes and over SSH. It has no Omarchy runtime dependency.

Theme-related source files are `apps/tui/src/styles.rs` and `scripts/audit-omarchy-themes.py`. The audit role mappings mirror `styles.rs`; change both files together. Run the audit against an Omarchy themes checkout:

```sh
python3 scripts/audit-omarchy-themes.py /path/to/omarchy/themes
python3 scripts/audit-omarchy-themes.py --strict /path/to/omarchy/themes
```

The audit discovers theme directory names and requires the current inventory of exactly 17 dark and 5 light themes. The default audit reports contrast misses without failing. `--strict` fails on misses. A few themes may remain known exceptions until their upstream palettes change.

## Validation

Commit your change, then run the checks it needs:

```sh
python3 scripts/check.py          # formatting, lint, tests, coverage and CRAP for what the branch changed
python3 scripts/check.py --full   # also the Omarchy E2E and Swift mutation tests, before a pull request is marked ready
```

A check runs when a file it reads changed since the last commit on the branch that passed it. The results are in `.git/tracker-checks`, and every worktree of the clone shares them. Checks that need another platform are left to CI. `scripts/check.py` lists each check with its commands, which also run on their own.

Some Rust tests check a rule for many generated inputs with [proptest](https://docs.rs/proptest). They run with every `cargo test` and check the same inputs each time, because `.cargo/config.toml` fixes the seed. To try others:

```sh
PROPTEST_RNG_SEED=7 PROPTEST_CASES=100000 cargo test --release -p tracker-application
```

Run mutation checks on the production files affected by the task:

```sh
cargo mutants --workspace --file crates/tracker-domain/src/task.rs
```

Repeat `--file` for multiple files, or use `--package <name>` for an affected crate. Add `--test-workspace true` when selected mutants rely on tests in other crates. Include production code exercised by changed tests and widen the scope for shared code or build input changes. Documentation-only changes skip mutation checks. The scope rules in `AGENTS.md` also cover the portable Swift client. Pull requests run the focused Swift mutation check; the full Rust and Swift mutation runs happen every night.

Missed and timed-out mutants fail the check, as do CRAP scores above 12. The pinned tool versions and full rules live in `AGENTS.md`.

## Continuous integration

GitHub Actions runs every regular check for every pull request that is ready for review,
push to `main`, and manual CI run. A draft runs no checks. Marking it ready starts them, and until then the
required `CI passed` check stays missing. A PR turned back into a draft keeps the result of its last ready run
until its next push, and GitHub doesn't merge a draft. The only changed-file filter skips the Swift jobs when a
change cannot affect them. CI uses GitHub-hosted Ubuntu 24.04 runners. Only the nightly native UI tests and the
manual benchmark use macOS runners. A Mac outside GitHub checks the macOS app before a merge, see
[Checks of the macOS app](#checks-of-the-macos-app). The workflows use read-only repository permissions, except
the audit's reporting job, which can only write issues. They also use pinned action revisions, dependency and build
caches, and seven-day report retention.

| # | Workflow | Checks | Trigger |
|---|---|---|---|
| 1 | [CI](.github/workflows/ci.yml) | Rust formatting, Clippy with warnings denied, a check that `tt-server` has no terminal UI dependencies, a check of the ADR numbers, a check that an API change raises the protocol version, a check that no UI test class repeats another class's tests, Python script tests, and arbitre with shellcheck for the workflows | Every ready PR, push to `main`, and manual run |
| 2 | CI | Full Rust workspace tests on Linux under coverage, including existing integration and TUI E2E tests, and the configured CRAP threshold of 12 | Every ready PR, push to `main`, and manual run |
| 3 | CI | Pinned Swift formatting and linting, portable Swift tests, and at least 95% executable line coverage on Linux | Every ready PR, push to `main`, and manual run |
| 4 | CI, `swift-mutations` job | Focused portable Swift mutation checks for changed production files; reports are uploaded as `swift-pr-mutations` | Every ready pull request only |
| 5 | CI | `CI passed` requires every regular job to succeed. It accepts skipped Swift jobs only when the scope found no change that affects them | Every ready PR, push to `main`, and manual run |
| 6 | [Mutation tests](.github/workflows/mutations.yml) | Full Rust mutation suite in four parts and full portable Swift mutation suite, on Linux; missed, timed-out, and unresolved mutants fail their jobs | Each night on `main`, unless a run there already tested the commit, and manual runs |
| 7 | [Native UI tests](.github/workflows/native-ui.yml) | The full native UI E2E suite in two groups, and the full Rust workspace tests and Swift package tests on macOS, each on its own macOS runner | Each night on `main`, unless a run there already tested the commit, and manual runs |
| 8 | [Dependency audit](.github/workflows/dependencies.yml) | `cargo audit` checks `Cargo.lock` against RustSec advisories. When a scheduled run doesn't succeed, it opens an issue or comments on the one still open | Monday at 06:23 UTC and manual runs |

The T3 Code task "Check the nightly tests" starts workflows 6 and 7 at 05:30 German time, because GitHub starts
scheduled runs hours late. No nightly tests run while `saiph` or T3 is down
([ADR 0060](docs/architecture/adr/0060-run-the-full-native-ui-suite-at-night.md)).

[Dependabot](.github/dependabot.yml) opens one grouped pull request a month for the
minor and patch updates of the Cargo dependencies and one for the GitHub Actions.
Each major update gets its own pull request. Dependabot counts a 0.x bump such as
0.43 to 0.44 as minor, so a breaking update of a 0.x crate still lands in the grouped
pull request. Dependabot skips releases younger than seven days. Update the rest by
hand: the Swift toolchain and swiftly, Xcode, Muter, arbitre, cargo-audit in
`dependencies.yml`, the versions in `AGENTS.md` and their pins in the workflows,
`setup-rust` and `check.py`, and the `rust_image` in the server's `deploy.json`.

The focused Swift job always runs `python3 scripts/swift-muter-regressions.py`. It then mutates the production files of the Swift package that the pull request changed, and runs the package's whole test suite against each mutant:

```sh
python3 scripts/swift-mutations.py --changed-since origin/main
```

A pull request that changes none of these files mutates nothing. The nightly workflow tests the full package, which also covers a changed test whose production files stayed the same, and you can start it by hand. The `swift-pr-mutations` artifact contains `.build/swift-mutations`.

CI pins Rust 1.100.1 in the [shared Rust setup action](.github/actions/setup-rust/action.yml),
Swift 6.4.4 for Linux through the
[swiftly setup action](.github/actions/setup-swift/action.yml), and Xcode 27.1,
which ships Swift 6.4, for the native app. Coverage and mutation tool
versions follow `AGENTS.md`. The workflows' macOS jobs use
GitHub's `xcode-27` image, which includes macOS 27, Xcode 27.1,
and the macOS 27 SDK. The nightly native UI tests need three macOS runners, and GitHub allows this
personal account five concurrent macOS jobs.
Native UI E2E and layout checks require a desktop session. The [native coverage map](apps/swiftui/e2e-coverage.md) records automated cases and dedicated-Mac acceptance checks.

The `native-scope` job runs `scripts/ci-native-scope.py` against the pull request
or push diff and decides which Swift jobs the change needs. `scripts/mac-checks.py`
asks the same script about the macOS app. Each set lists
the paths it reads; a change outside them skips it. Markdown files never count.

- Checks of the macOS app: `apps/swiftui/`, `crates/`, `apps/cli/`, `apps/server/`, the
  Cargo manifests, and the scripts these checks run. Rust test files (`tests/`,
  `tests.rs`, `*_tests.rs`) and the portable Swift package tests are left out,
  because Linux CI runs them and the app never compiles them.
- Swift on Linux: `apps/swiftui/TrackerClient/`, Swift files under
  `apps/swiftui/Sources/`, and the Swift style, coverage, and feature-dependency
  tooling.
- Swift mutations: `apps/swiftui/TrackerClient/` and the Muter tooling.

A change to the scope script runs every set, and so does a failed comparison. Manual
runs, pushes without a previous commit, and changes to `ci.yml` run both Swift sets. Swift mutations still run only
on pull requests.

The nightly UI groups have a 63-minute limit and their UI steps 40 minutes. The UI steps have per-test XCTest limits and a
process watchdog that fails on prolonged silence.
A failed UI test runs once more before the job fails, and the timing report lists
every test that passed only on that retry. Pagination benchmarks run without retries.
Native diagnostics include per-test timings and stack samples from stalled
processes. These limits keep an unresponsive accessibility query from consuming
an hour of CI.

### Checks of the macOS app

`main` also requires the commit status `Mac checks`. `scripts/mac-checks.py` sets it for the
checked-out commit, which has to be pushed already:

```sh
python3 scripts/mac-checks.py
```

It builds the Debug app with all UI tests and the Release app, runs three UI smoke tests and the
scene layout checks, and reports the result to GitHub with `gh`. It needs a Mac with Xcode and a
desktop session, except when the change can't affect the macOS app. Then it sets the status at once
on any machine. A new commit needs a new status.
[ADR 0065](docs/architecture/adr/0065-check-the-macos-app-on-the-mac-mini.md) explains why GitHub
doesn't run these checks.

The Release build must have an Apple Silicon slice and no Intel slice. It publishes nothing and
needs no Apple Developer account.

To enable these workflows:

1. Enable GitHub Actions for the repository under Settings > Actions > General.
   GitHub-hosted runners support personal repositories and need no runner app
   installation. Standard runners are free for public repositories; private
   repositories use the account's included minutes and billing limits. See
   [GitHub-hosted runners](https://docs.github.com/en/actions/reference/runners/github-hosted-runners).
2. Push these workflow files to the default branch, then select Actions > CI >
   Run workflow and choose the branch to test. Manual workflows must exist on
   the default branch before GitHub offers their Run workflow button. A push to
   `main` or a pull request also starts CI automatically. If the default branch
   will keep a different name, update the CI push branch filter.
3. Confirm the nightly native UI tests pass on the `xcode-27` image.
   This image is currently in public preview. Its installed software is listed in
   [GitHub's Xcode 27 image manifest](https://github.com/actions/runner-images/blob/main/images/macos/xcode-27-arm64-Readme.md).
4. Require `CI passed` and `Mac checks` in the default branch protection rule. The focused Swift
   mutation job is part of required CI. The nightly mutation tests, the scheduled
   dependency audit and the nightly native UI tests are separate from these required
   checks.

Full mutation testing runs at night when `main` has an untested commit. To run it for another branch,
open Actions > Mutation tests > Run workflow and select the branch. The Swift job in regular CI runs only its selected PR scope. This CI
policy does not change the local before-handoff checks in `AGENTS.md`.

## Hooks

After cloning, point Git at the repository-owned hooks. Use the relative path, so each worktree runs the hooks of its own branch:

```sh
git config core.hooksPath .githooks
```

The pre-commit hook checks Rust formatting and Swift formatting when staged changes affect the Swift style scope. Install the [Swift style tools](apps/swiftui/README.md#formatting-and-linting) before committing Swift changes.

The pre-push hook runs the checks from `scripts/check.py` that the pushed commit hasn't passed yet, without the slow ones that `--full` adds. It tests the checkout, so the pushed branch must be checked out without uncommitted changes, unless the commit passed before. Tags, deleted branches and `pr-assets` need no checks.

Completed worklogs require an end strictly later than their start after microsecond canonicalization. A stop or switch at the active start fails and keeps the timer running. Schema migration 7 deletes existing zero-duration worklogs. They cover no time, so totals do not change. Back up the database before upgrading if you want to keep those entries. See [ADR 0024](docs/architecture/adr/0024-id-only-worklog-cursors-and-positive-durations.md) for cursor compatibility and migration details. Regenerate saved history cursors and remote preview tokens after upgrading all clients and the server.
