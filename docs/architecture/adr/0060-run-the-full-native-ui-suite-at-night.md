# 0060: run the full native UI suite at night

## Status

Proposed. Partially supersedes [ADR 0025](0025-fit-native-ci-within-the-macos-runner-limit.md)'s native UI groups in every CI run, [ADR 0051](0051-run-platform-ci-jobs-only-for-the-paths-they-read.md)'s native job time limit, and the local UI smoke tests of [ADR 0058](0058-check-pushes-locally-and-start-ci-when-a-pr-is-ready.md). All other decisions of these records remain accepted.

## Date

2026-12-22

## Context

From 10 November to 22 December 2026, a successful pull request run took a median of 40.4 minutes. Without the four native UI group jobs, the same runs would have taken 14.9 minutes. A push to `main` took 35.3 minutes, or 6.4 without them.

A native UI job failed in 46 of 160 finished pull request runs, and 13 more got no macOS runner. Of 71 failed group jobs, 19 passed on a rerun of the same commit, and most others went away with a change to a test or an unrelated commit. Going by the fix commits, about four were real problems in the app. No app bug turned up only on `main`.

The suite does find bugs that no other test sees, so it should keep running, but its result isn't worth the wait on every push.

The Mac mini ran the UI smoke tests before each push. All projects on it share one screen, so they got in the way of other projects' UI tests.

## Decision

- `.github/workflows/native-ui.yml` runs the full suite every night at 03:17 UTC and by hand for any branch. It keeps the four groups, each on its own GitHub-hosted runner. Some tests skip themselves in the first 85 minutes of the day, and the runners use UTC, so the run starts after that. A scheduled run skips the tests when an earlier run on `main` already passed or failed on the same commit.
- CI runs one native macOS job. It keeps the Swift package tests, the Rust workspace tests, the Debug and Release builds and the layout check, and runs the three smoke tests. Building them compiles the whole UI test target, so a change that breaks another UI test's build still fails the pull request. The job stops after 50 minutes.
- `scripts/check.py` and the pre-push hook run no macOS UI tests.
- A scheduled T3 task reads the nightly result each morning, reruns failed groups once and opens an issue for what fails again. It lives in T3 and not in this repository, because it has to tell a flaky test from a broken app.

Three alternatives were rejected. Running the suite only for changes to the macOS app leaves the wait where most of it is. Running it at night on the Mac mini would take its screen for about 105 minutes, while GitHub gives each group a clean desktop. Dropping CI in favor of local checks would lose the clean machines and the merge gate.

## Consequences

A pull request needs one macOS runner instead of four, and should finish in about 15 minutes at the median. That number is a projection from earlier runs.

A change can break a macOS workflow and reach `main`. The nightly run finds it within a day, and the cause is then one of that day's commits. Before merging a large change to the app, someone has to start the workflow for its branch.

The nightly run doesn't repeat a commit it already tested, so a flaky or environment-caused failure that the first run missed isn't noticed until the next commit.

No required check depends on the nightly run. A broken suite blocks nothing, so it stays useful only while someone acts on its issues. If the T3 task stops, GitHub's email about the failed run is the only notice.
