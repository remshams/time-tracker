# AGENTS.md

Time Tracker shares a Rust core across a terminal UI, an automation CLI, a native macOS app, and an Omarchy desktop app (`apps/omarchy`). Clients use local SQLite storage or connect to a separate HTTP server that owns its SQLite database. Web clients and external integrations remain future work.

## Project context

- One person uses the application. Design for that user, not for teams or shared accounts.
- The user works in one window at a time. For example, while the macOS menu bar panel is open, they don't edit data in the main window.
- The user may switch between computers but rarely sends commands from two of them at once. Concurrent use of several windows or machines can happen, but don't optimize for it.
- Don't complicate the code for rare cases. If another window or machine changed data in the meantime, telling the user to reload is acceptable when handling the change automatically would add a lot of code or effort.
- Don't make the bridge or the Rust clients refuse a write because an earlier request failed or the cached data may be stale. Writes carry the values the user reviewed and the server refuses stale ones ([ADR 0048](docs/architecture/adr/0048-let-the-server-refuse-stale-writes.md)).
- Simple doesn't mean sloppy. The quality bar stays the same: correct behavior, clear errors, tests, and the validation steps below.

## Code organization

- Follow domain-driven design. Model code around the domain concepts, such as tasks, tracking, and worklogs, and use their names for types, functions, and modules.
- Inside a crate or app, split code by feature, not by technical layer. Keep a feature's state, logic, and views together, as `crates/tracker-domain/src/` and `apps/swiftui/Sources/TimeTrackerSwiftUI/Features/` do. Don't add folders such as `models/`, `services/`, or `views/` that collect one technical role across all features.
- Features may depend on other features, but their dependencies must not form a cycle. The compiler doesn't catch dependencies between folders in one target, so `scripts/feature-dependencies.py` does. Each app lists every dependency between its source folders (in tt-desktop, the folders under `src/`) in `feature-dependencies.toml` next to it, and the check fails when the code and that file disagree or the folders form a cycle ([ADR 0045](docs/architecture/adr/0045-enforce-feature-dependencies-with-a-checked-graph.md)). When you add or remove a dependency, edit the file by hand.
- In the Swift app and package, the rule covers every folder in a target, and `App/` counts as an ordinary folder. Check each target separately. The package can't see the app, so same-named feature folders in the two targets are separate nodes ([ADR 0034](docs/architecture/adr/0034-allow-no-cycles-between-folders-in-a-target.md)). `Shared/` holds helpers that no feature owns, and `Contracts/` holds protocols and wire models ([ADR 0030](docs/architecture/adr/0030-replace-the-session-with-feature-stores.md)).
- Keep the crate boundaries described in `docs/architecture/architecture.md`. This rule covers the code inside each crate and app, not the crate split. `scripts/crate-dependencies.py` checks that the crate diagram and table there match the Cargo manifests.

## Rules and what enforces them

Each rule here has a check that fails when the rule is broken. Rules that need judgment, such as the project context above, stay in prose.

| Rule | Enforced by |
|---|---|
| The bridge and the Rust clients don't refuse a write because an earlier request failed ([ADR 0048](docs/architecture/adr/0048-let-the-server-refuse-stale-writes.md)). | `after_an_unreachable_server_the_server_refuses_stale_writes_instead_of_the_bridge` in `crates/tracker-bridge/tests/remote_bridge.rs`; `a_stale_local_save_reports_a_changed_note` in `crates/tracker-bridge/src/daily_note_tests.rs` compares the whole error JSON. |
| Worklog days and correction checks come from the Rust core, through `tt_bridge_worklog_days` and `tt_bridge_preview_worklog_correction` ([ADR 0049](docs/architecture/adr/0049-group-worklogs-into-local-days-in-the-rust-core.md)). | Partly: the tests in `crates/tracker-application/src/worklog_days.rs` and `worklog_correction.rs` pin the rule, and the correction write runs the same check. tt-desktop's store tests run the real rules through `Bridge/WorklogRules`. Nothing fails on a new copy in a client; review catches that. |
| Suggested and typed times of a backdated switch come from the Rust core, through `tt_bridge_switch_times` ([ADR 0057](docs/architecture/adr/0057-suggest-and-read-backdated-switch-times-in-the-rust-core.md)). | Partly: the tests in `crates/tracker-application/src/switch_times.rs` and `crates/tracker-bridge/src/switch_times.rs` pin the rules, and the switch write refuses a time not after the running start. Nothing fails on a new copy in a client; review catches that. |
| Background reads drop superseded replies through `LatestRequest` ([ADR 0050](docs/architecture/adr/0050-drop-superseded-replies-through-one-helper-per-client.md)). | Swift: `scripts/swift-style.py` rejects `var generation` and `var revision` in the package. Qt: the compiler, because every `TrackerGateway` read takes a `LatestRequest` ticket. |
| tt-desktop lists that views show are keyed `QAbstractListModel`s, not `QVariantList` properties ([ADR 0039](docs/architecture/adr/0039-let-the-stores-keep-their-own-values-current.md)). | `scripts/omarchy-list-models.py`, run by `apps/omarchy/bin/lint`. |
| Source folders in the Omarchy and Swift apps depend on each other only as `feature-dependencies.toml` lists, without cycles ([ADR 0045](docs/architecture/adr/0045-enforce-feature-dependencies-with-a-checked-graph.md)). | `scripts/feature-dependencies.py`, run by `apps/omarchy/bin/lint` and the CI Swift job. |
| tt-desktop's E2E suite (`apps/omarchy/e2e`) and its exploratory tools (`apps/omarchy/explore`) don't import each other; both use `apps/omarchy/headless`, which imports neither. | `FolderDependencyTests` in `apps/omarchy/explore/test_tools.py`, run by `apps/omarchy/bin/test`. |
| The crate diagram and table in the architecture document match the Cargo manifests. | `scripts/crate-dependencies.py`, run in CI. |
| `tt-server` doesn't depend on the terminal UI crates: ratatui, crossterm and `tracker-tui`. | `scripts/server-dependencies.py`, run by `scripts/check.py` and CI. |
| Each piece of shared state in the Swift app has one owning `*Store` class, which holds it as `private(set)` and changes it through its own methods. Other types read it from that store and never assign it ([ADR 0054](docs/architecture/adr/0054-keep-shared-state-in-one-owning-store.md)). | `scripts/swift-style.py` rejects a stored `var` of a `*Store` class in `apps/swiftui/Sources` or `apps/swiftui/TrackerClient/Sources` that other types can assign, settable closures included, unless the line or the comment above it says `owned-state-exception:` with a reason. |
| A pushed branch passed the checks that its changes need. | `.githooks/pre-push` in a clone that set `core.hooksPath`. CI checks it again once the PR is ready. Nothing stops `--no-verify`. |
| Spacing, type and opacity values come from design tokens ([ADR 0040](docs/architecture/adr/0040-use-design-tokens-for-spacing-type-and-color-in-the-macos-app.md), [ADR 0043](docs/architecture/adr/0043-use-design-tokens-for-spacing-type-and-opacity-in-the-omarchy-app.md)). | `scripts/swift-style.py` for the macOS app's views; `scripts/omarchy-qml-style.py`, run by `apps/omarchy/bin/lint`, for tt-desktop's QML. |

When the operator corrects an agent, fix the mistake and add the rule to this table. If the rule was already written down and nothing enforced it, add the enforcement in the same change, at the highest level that works: a type the compiler checks, then a test, then a lint script.

## General

- Always apply the `unslop` skill when writing or editing any text (responses, code comments, docs, commit messages, etc.)
- Use English text for test names, fixtures, inputs, and expected values. When a test needs a non-language Unicode glyph, such as a double-width terminal character, use a symbol or emoji instead of Chinese, Japanese, or Korean text.

## Architecture documentation

Start with [the architecture document](docs/architecture/architecture.md). Use the
`architecture-docs` skill to change it, and update it in the same change when
modules, dependencies, processes or external systems change. The
[ADR index](docs/architecture/adr/README.md) records decisions.

`docs/architecture/diagrams.html` holds the earlier method-level diagrams. It stays
unchanged while the architecture-docs standard is piloted; don't update it.

## Git

- When pushing a branch, push it to every configured remote unless the user explicitly requests otherwise.

## GitHub issues

- Use the `github-issue` skill when creating or updating an issue. Apply the `unslop` skill before publishing it.
- Take module names from the crates and clients in the [architecture document](docs/architecture/architecture.md#module-responsibilities). Also name the affected [domain concepts](docs/architecture/architecture.md#domain-language), such as worklog overlap or active tracking.

## Pull request descriptions

- Use the `pull-request-description` skill when creating or updating a PR description. Apply the `unslop` skill to the description before publishing it.
- Take module names from the crates and clients in the [architecture document](docs/architecture/architecture.md#module-responsibilities). Also name the affected [domain concepts](docs/architecture/architecture.md#domain-language), such as worklog overlap or active tracking.
- For post-merge steps, read [Deploy a server](docs/deployment.md) for server rollout, migrations and rollback. For a protocol change, state which server and client versions work together and whether the upgrade order matters. The [protocol and schema upgrade notes](docs/deployment.md#protocol-and-schema-upgrades) show earlier examples.

## CodeRabbit

- CodeRabbit does not review pull requests automatically. The free plan reviews about one PR per hour, so reviews of several PRs queue for hours.
- A PR gets one initial CodeRabbit review when it changes production behavior and `git diff --shortstat origin/<base>...HEAD -- . ':!docs' ':!*.md' ':!Cargo.lock'` shows at least 300 insertions plus deletions. Docs-only PRs, refactors that don't change behavior and smaller PRs skip it; write "CodeRabbit review skipped: <reason>" in the PR description. Request it anyway when the user asks. In a stack, decide for each layer on its diff against its own base.
- Request the review only when the PR is finished: your own review rounds are done, CI passes, and the branch is rebased onto its base. For a stack, wait until every layer is finished, then request one review for each layer that qualifies. Use `gh pr comment <number> --body "@coderabbitai review"`.
- Fix all actionable findings in one push and add a regression test for every fix that changes behavior. Reply on each thread with the commit that fixes it, or the reason for declining.
- Before replying, review the fix commits against the commit CodeRabbit reviewed, and check that each "Fixed in <sha>" reply points to a commit that addresses that finding.
- After the initial review, do not request another one, except when a fix changes production behavior for a Major or Critical finding. Then request one incremental review with `@coderabbitai review`.
- When several agents work on PRs in parallel, the orchestrating agent requests the reviews, one PR at a time. Sub-agents do not post `@coderabbitai` commands.
- If CodeRabbit replies that the rate limit is exceeded, wait the stated time, then trigger the request again. Count from when its message was posted; the number in it does not count down.

## Install the macOS app locally

- When the user asks to install the current version on this machine, run `python3 scripts/install-macos-app.py` and report its output. It builds Release, quits the running app, replaces `~/Applications/TimeTracker.app` and relaunches it. Don't look for another procedure or make a backup.

## Verify macOS changes on the Mac mini

- The macOS app target, its native UI tests and the design snapshots (`apps/swiftui/render-design-snapshots.sh`) build only on macOS with Xcode. On another machine, don't leave them to CI.
- The Mac mini linked as a T3 environment is an unattended agent runner with Xcode and cargo. No one uses its desktop, so builds, UI tests and screenshots can take over its screen. Its clone sets `git config tracker.uiSmoke true`, so `check.py` runs the UI smoke tests there. List the linked machines with `t3_environment_links`.
- For a change under `apps/swiftui/` other than `TrackerClient/Tests`, or to the bridge API the app calls in `crates/tracker-bridge`, push the branch and give a delegate on the Mac mini the work before you mark the PR ready:
  - Build the app.
  - Run `apps/swiftui/check-native-ui.sh --group <group>` for the groups that cover the change (see "Native UI end-to-end tests" in `apps/swiftui/README.md`), and `apps/swiftui/check-native-layout.sh` for a layout change.
  - For a visible change, capture before and after screenshots, from the design snapshots or from the running app.
- If the Mac mini isn't reachable, mark the PR ready anyway and say in its description which macOS checks didn't run.
- Use the MacBook Air only for installs and light checks. It is the user's own laptop.

## Install the Omarchy app locally

- When the user asks to install the current version on this machine, run `python3 scripts/install-omarchy-app.py` and report its output. It builds the `tt-desktop` package with makepkg, quits the running app, installs the package with `sudo pacman -U` and relaunches it. Don't look for another procedure.

## End-to-end tests

- Keep E2E tests unchanged when a task does not change requirements or externally observable behavior.
- If changed requirements or behavior warrant E2E updates, update or add those tests without asking for permission. At handoff, summarize which E2E tests were updated or added and why.
- Write E2E tests as black-box tests. Drive the application only through its public interface (CLI, HTTP API, or UI) and assert only on externally observable results such as output, exit codes, responses, persisted files, or rendered UI.
- Do not import internal modules, call internal functions, mock internal components, or inspect internal state from E2E tests. Set up preconditions through the public interface where possible. Test harness code that starts real external dependencies (servers, databases, proxies) is fine.

## Validation

- After completing a task or feature, commit it and run `python3 scripts/check.py`. It runs the formatting, lint, test, coverage and CRAP checks for the files the branch changed, and remembers which ones the commit passed. The pre-push hook runs the same checks, so a push after it starts at once. Don't skip the hook with `--no-verify`.
- Open every PR as a draft. CI runs nothing on a draft. Before you mark it ready with `gh pr ready`, run `python3 scripts/check.py --full`, which adds the Swift mutation tests, finish the Mac mini checks and your own review rounds. If the PR needs larger changes later, turn it back into a draft with `gh pr ready --undo`.
- Each clone needs `git config core.hooksPath .githooks` once. The relative path makes every worktree run the hooks of its own branch.
- `check.py` leaves what a machine can't run to CI. Run the rest yourself: the Rust mutation checks below, and for macOS app changes the steps in [Verify macOS changes on the Mac mini](#verify-macos-changes-on-the-mac-mini).
- `apps/omarchy/bin/test --coverage` needs gcovr (`pip install gcovr==8.8`). `apps/omarchy/bin/e2e` needs `sway`, `wtype`, `at-spi2-core`, `python-gobject`, and a C compiler with `wayland-scanner` for the pointer helper it builds, and runs in its own headless session.
- The Swift checks run on Linux too. On Arch, `python3 scripts/install-swift-linux.py` installs the pinned toolchain in `~/.local/opt`, where `check.py` finds it. Native UI E2E and layout tests remain outside the initial Swift style scope.
- Use cargo-mutants 27.1.0. Install it with `cargo install --locked cargo-mutants --version 27.1.0` if it is unavailable.
- `check.py` runs Cargo with CI's Rust version. Install it with `rustup toolchain install 1.98.1 --component clippy,rustfmt,llvm-tools-preview`. After `cargo llvm-cov` ran with another Rust version, delete `target/llvm-cov-target`: coverage binaries built by another toolchain stay there and skew the CRAP scores.
- Use cargo-llvm-cov 0.9.0 and cargo-crap 0.4.3. Install them with `cargo +stable install --locked --version 0.9.0 cargo-llvm-cov` and `cargo +stable install --locked --version 0.4.3 cargo-crap` if they are unavailable.
- Treat missed and timed-out mutants, and CRAP scores above the configured threshold, as failures. Report any that cannot be resolved.
- Resolve a surviving mutant (cargo-mutants reports it as missed, Muter as `passed`) by adding a test. Before deleting the code instead, trace every path that reaches it, including error paths, and confirm that none needs it. If the code is needed but no test can observe the change, keep it and report the mutant.
- `.cargo/mutants.toml` excludes one named glue mutant: `RealEffects::show_cursor` in `apps/tui/src/terminal.rs`. Ratatui's `Terminal::drop` re-shows the cursor after our restore, so removing that crossterm call is not observable by any test; the same bytes reach the terminal either way.
- `cargo-crap` cannot match the macro-generated functions in `crates/tracker-domain/src/ids.rs`. Direct tests for those functions remain required; do not refactor the ID types to satisfy the report.

### Mutation check scope

- Select the scope from the entire task's changes, including committed and uncommitted changes, rather than only the latest edit.
- For Rust production changes, run `cargo mutants --workspace --file <path>` for each changed source file, or repeat `--file` in one command. Use repository-relative paths. Keep unit and integration tests enabled; add `--test-workspace true` when selected mutants rely on tests in other crates.
- For test-only changes, mutate the production files exercised by the changed tests. If that mapping is unclear, use `cargo mutants --package <name>` for each affected crate. For shared code, dependency, feature, or build configuration changes, expand the scope to affected crates; use `cargo mutants --workspace` when the impact cannot be bounded.
- For portable Swift changes, `python3 scripts/check.py --full` on Linux runs the Muter regression checks and mutates the files CI's scope selector picks ([ADR 0058](docs/architecture/adr/0058-check-pushes-locally-and-start-ci-when-a-pr-is-ready.md)). When the selector reports `review-required`, extend its mapping in `scripts/swift-mutation-scope.py` until the scope is bounded ([ADR 0014](docs/architecture/adr/0014-scope-mutation-checks-to-task-changes.md)). `python3 scripts/swift-mutations.py --files <path> ...` stays available for a quicker look at single files.
- Skip mutation checks for documentation-only changes and other changes that cannot affect production behavior, tests, or build inputs. Report the selected scope or reason for skipping at handoff.
- `--in-diff` and `--iterate` are optional diagnostic shortcuts, not substitutes for the required file or crate checks. They can miss reduced test coverage in unchanged production code.
- Pull requests run a focused portable Swift mutation check. Keep full Rust and Swift mutation runs manual; do not schedule them or add a repository file that tracks the last run.
