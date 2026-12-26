# 0070: keep the exploratory testing tool in its own Rust workspace, with a driver per platform

## Status

Proposed

## Date

2026-12-24

## Context

Agents test the macOS app by driving it one command at a time and record what they find as replays. A first version in Python did this from inside the app's UI test target. It was never merged, because it needed Time Tracker's Xcode project, scheme and test host. Another macOS app of the owner, Merrylights, needs the same tool, and later apps may not be written in Swift.

Another copy of the tested app may be running, such as the installed one or one from another checkout. XCTest can pick that copy because it has the same bundle identifier, and then clicks could change real data.

## Decision

- `tools/ui-explorer` is a Cargo workspace of its own that doesn't know Time Tracker, so it can move to its own repository. `scripts/tests/test_swiftui_explore.py` fails when it names the app. Each app connects itself with a small folder, here `apps/swiftui/explore`.
- The core is written in Rust and runs without a screen, so its tests run on Linux in CI against a fake driver.
- The driver for a platform is a separate program in whatever language the platform needs. Both sides exchange JSON files ([PROTOCOL.md](../../../tools/ui-explorer/PROTOCOL.md)).
- The core and the driver check that they control the configured build and not another copy. If they don't, the session ends without input.
- Sessions take the same screen lock as the UI tests, and no option raises their time limits.

Python for the core was rejected. The limits, the crash cleanup and the message formats must not break, and in Rust the compiler checks more of them. `apps/omarchy/explore` stays as it is, because its headless session needs neither a screen lock nor XCTest.

## Consequences

The driver and the app are built separately, so no compiler notices when they drift apart. `selftest.replay` does, but it needs the Mac's screen and runs by hand. Neither CI nor `scripts/mac-checks.py` builds the macOS driver.

Each app needs its own folder, a few hundred lines for Time Tracker because of its server, proxy and test data.

Cleaning up stops every process that runs from the configured paths, so a wrong path or a mutant could stop unrelated programs. The core refuses relative paths and any path that contains its own program, and the [tool's README](../../../tools/ui-explorer/README.md#work-on-the-tool) says which mutation tests need a throwaway machine.
