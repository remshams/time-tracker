# 0073: run the native UI suite in one job

## Status

Proposed. Partially supersedes [ADR 0067](0067-test-journeys-in-the-native-ui-suite.md)'s two native UI groups. All other decisions of that record remain accepted.

## Date

2026-12-28

## Context

The native UI tests ran in groups because pull requests waited for them. Since [ADR 0060](0060-run-the-full-native-ui-suite-at-night.md) they run at night, when nobody waits. The groups `data` and `mac` only shared out the load: both drive the macOS app and need a Mac, although their names suggest otherwise.

On 28 December 2026 the `data` group took 2,152 of its 2,280 seconds, so every new test risked a timeout. Moving tests to the other group would only shift the problem.

The suite had grown to 125 cases and 64 minutes of test time. Many still checked a rule that a test on Linux covers, against ADR 0067.

## Decision

- The UI tests whose rule a test of the Swift package or the Rust core covers are removed. A UI test stays when it checks a user journey, what macOS does, or code that only the app target has, such as the registration of shortcuts, saved preferences and the Rust bridge worker.
- `native-ui.yml` runs the whole suite in one job, which stops the tests after 60 minutes.
- `check-native-ui.sh --suite <test class>` replaces `--group` for work on one test class.

Keeping two groups was rejected. They would save about 20 minutes that nobody waits for, but need a second scarce macOS runner and a new balance whenever tests are added.

## Consequences

The suite has 85 cases and about 43 minutes of test time. A nightly run needs two macOS runners instead of three, and builds the app once.

A rerun after a failure repeats the whole suite. A test that hangs without output ends the run, so the tests after it have no result.

Nobody notices in a UI test when a view loses its connection to a rule that only a removed test showed, such as the search indicator of the Move dialog.
