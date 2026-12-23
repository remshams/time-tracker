# 0062: run every mutation test at night

## Status

Proposed. Partially supersedes the rule of [ADR 0014](0014-scope-mutation-checks-to-task-changes.md), [ADR 0015](0015-use-github-hosted-runners-for-ci.md) and [ADR 0058](0058-check-pushes-locally-and-start-ci-when-a-pr-is-ready.md) to keep full mutation runs manual, and ADR 0058's `tt-desktop` E2E tests in the pre-push hook. All other decisions of these records remain accepted. Partially superseded by [ADR 0064](0064-mutate-only-the-production-files-a-swift-branch-changed.md), which narrows the focused Swift check.

## Date

2026-12-22

## Context

A push that touches `tt-desktop` or the Rust crates took 130 to 253 seconds. The `tt-desktop` E2E tests were the slowest single check, at a median of 41 seconds. In the hook they failed three times, each time because of a flaky test. CI runs them again for every ready pull request and every push to `main`.

Focused mutation checks look only at the files a task selects. The full Rust run was manual, so nobody ran it regularly. The last complete one found five missed mutants, and a cancelled one on GitHub four.

A full Rust run takes about two hours on the Linux dev machine, and by projection about four in one GitHub job. GitHub stops a job after six hours. The full Swift run took 43 minutes there.

GitHub started the scheduled run of 23 December 2026 6.4 hours late. [ADR 0060](0060-run-the-full-native-ui-suite-at-night.md#context) has the numbers for the other scheduled runs.

## Decision

- The pre-push hook leaves out the `tt-desktop` E2E tests. `check.py --full` runs them, before a pull request is marked ready.
- `mutations.yml` tests every Rust and Swift mutant on `main` at night, and for any branch by hand. Four jobs share the Rust mutants round-robin, because the slow ones of the terminal UI sit next to each other.
- The focused mutation checks before a pull request is ready stay as they are.
- The scheduled T3 Code task that starts the nightly native UI tests and reads their result ([ADR 0060](0060-run-the-full-native-ui-suite-at-night.md#decision)) does the same for this workflow. It starts the workflow on `main` only when no run there has passed or failed on the current commit. The workflow has no `schedule` trigger. When GitHub delivers no result, the task runs the missing tests on the machines at home.
- The native UI tests on a Mac take a screen lock at a path that belongs to no project, because Merrylights' UI tests need the same screen.

Running the nightly tests at home was rejected. It would be faster, but speed matters little at night, and the T3 task would have to coordinate two places.

## Consequences

- A push of a `tt-desktop` change is about 40 seconds shorter, and an E2E failure can reach a draft pull request. It can't reach `main`, because CI requires these tests.
- A missed mutant outside a task's scope turns up in the next nightly run. No required check depends on the nightly run, so it is useful only while someone acts on its issues.
- The nightly run doesn't repeat a commit it already tested, so a flaky or environment-caused failure that the first run missed isn't noticed until the next commit.
- No tests run while `saiph` or T3 is down. The next run covers the commits of the missed nights. Nothing in this repository says that the T3 task stopped.
- The Rust jobs have a limit of three hours. When one comes close, use more parts.
- The screen lock works only for projects that take it.
