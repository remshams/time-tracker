# 0051: run platform CI jobs only for the paths they read

## Status

Accepted, with its native job time limit superseded by [ADR 0060](0060-run-the-full-native-ui-suite-at-night.md) and its native CI job by [ADR 0065](0065-check-the-macos-app-on-the-mac-mini.md). Partially supersedes ADR 0025's skip list and native time limits. All other ADR 0025 decisions remain accepted.

## Date

2026-12-08

## Context

The pull request runs from 10 November to 8 December 2026 took a median of 32.5 minutes and a 90th percentile of 79.9 minutes. The four native macOS UI groups took 22 to 34 minutes each, and the focused Swift mutation job took 16 minutes. Every other job finished in 1 to 7 minutes.

During the 7 and 8 December 2026 batch of pull requests, agents waited about 620 minutes on CI and spent about 80 minutes on local validation. None of the roughly ten failed or cancelled attempts came from a code defect. About five were macOS UI flakes, about four had no macOS runner, and two were GitHub start or trigger problems.

Pull requests #454 and #455 changed only the Omarchy app and its tooling, but still ran the macOS jobs, because ADR 0025's skip list didn't name the new script `scripts/omarchy-list-models.py`. Every failure on those pull requests came from the macOS jobs.

Self-hosted runners and a macOS virtual machine on a local Mac were ruled out, so the macOS jobs stay on GitHub-hosted runners.

## Decision

- `scripts/ci-native-scope.py` decides three job sets from the pull request or push diff. Each set lists the paths it reads, and any other path skips it. Markdown files never count. Manual runs, pushes without a previous commit, failed comparisons, and changes to the CI workflow or the scope script run every set. The Swift mutation job still runs only on pull requests.
- The native macOS jobs run for `apps/swiftui/`, `crates/`, `apps/cli/`, `apps/server/`, the Cargo manifests and config, and the scripts and actions these jobs use. Rust files under `tests/`, `tests.rs`, and `*_tests.rs` don't count, because only `#[cfg(test)]` modules and integration test targets compile them and Linux CI runs them. A Python test checks that every `tests` and `*_tests` module declaration stays behind `#[cfg(test)]`. The portable Swift package tests under `apps/swiftui/TrackerClient/Tests/` don't count either, because the Linux Swift job runs them.
- The Linux Swift job runs for `apps/swiftui/TrackerClient/`, Swift files under `apps/swiftui/Sources/`, the Swift feature dependency configuration, and the Swift style, coverage, and feature dependency tooling. It doesn't read the native UI tests.
- The Swift mutation job runs for `apps/swiftui/TrackerClient/` and the Muter tooling.
- The native UI tests retry a failed test once with `-retry-tests-on-failure -test-iterations 2`. The timing report lists every test that passed only on its retry. Pagination benchmarks don't retry, so their timings stay comparable.
- Group runs stop after 38 minutes instead of 30, the UI step after 40 minutes instead of 32, and the native job after 63 minutes instead of 55. The longest group takes about 28 minutes, and the extra time fits one retry of a test that runs up to the 360-second per-test limit. The per-test limit and the three-minute silence limit don't change, so a silent hang still stops the run without a retry.

## Consequences

Pull requests that change only the Omarchy app, the terminal app, Python tooling, or tests finish without macOS runners. Rust-only pull requests skip both Swift jobs, and Swift app changes outside the portable package skip the mutation job.

A single flaky UI test no longer fails a group. A test that keeps failing still fails it, and one that passes only on retry stays visible in the timing report and the job log.

A new path that a native or Swift job starts reading must be added to its list in `scripts/ci-native-scope.py`, or changes to that path skip the job. The macOS jobs no longer test Rust test-only or terminal app changes on macOS; Linux CI still runs those tests.

A group that hits a real hang still stops after three minutes of silence, but a failing group can now run up to eight minutes longer before it fails.
