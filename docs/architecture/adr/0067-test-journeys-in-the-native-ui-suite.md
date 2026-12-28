# 0067: test journeys in the native UI suite

## Status

Proposed. Partially supersedes [ADR 0060](0060-run-the-full-native-ui-suite-at-night.md)'s four native UI groups. All other decisions of that record remain accepted. Its two groups are superseded by [ADR 0073](0073-run-the-native-ui-suite-in-one-job.md).

## Date

2026-12-23

## Context

The nightly native UI suite ran 258 cases, which took 118 minutes of test time on four runners. 97 of those cases, 44 minutes, were server reruns: a `Server` class inherited every case of a local class and ran it again against a server. The macOS app barely differs between local storage and a server. The difference is in the Rust core, whose bridge tests run every worklog and task write against a real server.

Many of the other cases checked a single rule, validation or message that a unit test of the Swift package or the Rust core already covers.

## Decision

- UI tests cover user journeys and platform behavior, such as shortcuts, the menu bar, focus, windows, screen lock, scrolling, relaunch and layout. A single rule, validation or message belongs in a unit test. The earlier rule in `AGENTS.md` to keep E2E tests unchanged unless behavior changes is dropped, because it kept redundant tests in place (the owner's decision).
- A UI test class doesn't repeat another class's cases against a server. A `Server` class holds only cases that need a server. One journey in `ServerJourneyUITests` creates, tracks, corrects, splits and deletes through the app and checks what the server stored. `scripts/swift-style.py` rejects a UI test class that inherits from another UI test class with tests.
- `native-ui.yml` runs the suite in two groups of about equal length, `data` and `mac`, instead of four. Each group keeps the time limits of the former ones.

Keeping the reruns and adding runners was rejected, because they test the same Swift code twice and GitHub runs only five macOS jobs at once for this account.

## Consequences

The suite has 114 cases and about 57 minutes of test time. A nightly run needs three macOS runners instead of five.

Nothing tests the one-line binding between a view and its store's rule, such as `.disabled(!canSubmit)`. A view can lose it while every test passes.

A difference between the two storage modes that only shows in the app is found only on the paths of the server cases.
