# 0070: keep the exploratory testing tool in its own Rust workspace, with a driver per platform

## Status

Proposed

## Date

2026-12-24

## Context

Agents test the macOS app by driving it one command at a time and record what they find as replays. A first version in Python did this from inside the app's UI test target. It was never merged. Its driver was a skipped test among Time Tracker's native UI tests, so it needed the app's Xcode project, its scheme and its test host. Another macOS app of the owner, Merrylights, needs the same tool, and later apps may not be written in Swift.

The owner's Mac runs an installed copy of Time Tracker all day. Launching a test build by its URL can hand XCTest the running copy with the same bundle identifier, and then clicks change real data. All projects also share that Mac's one screen.

## Decision

- `tools/ui-explorer` is a Cargo workspace of its own, with its own lock file. It can move to a repository of its own as it is. Nothing in it names Time Tracker. `scripts/tests/test_swiftui_explore.py` fails when something does.
- The core is written in Rust. It holds everything that isn't about one platform: sessions, the screen lock and time limits, element matching, checks before input, and replays. It runs on Linux too, where the tests play whole sessions against a fake driver that crashes, hangs or launches the wrong app.
- A driver is a separate program that the core talks to through JSON files in the session's folder ([PROTOCOL.md](../../../tools/ui-explorer/PROTOCOL.md)). The macOS driver is a small Xcode project whose UI test bundle has no target app. Its run script names the app in the test configuration.
- The driver and the core both compare the path of the controlled process with the configured build after every launch, before any input. The driver repeats this before each command. If the path differs, the session ends without input.
- Each app has a small folder of its own that connects it: `explorer.toml`, scripts for test data in any language, and test missions. Time Tracker's is `apps/swiftui/explore`.
- The tool keeps the screen lock that `scripts/run-native-ui.py` uses, so exploratory sessions and UI tests never overlap. No option raises the limits of 480 seconds per session and 60 seconds between two.

Python for the core was rejected. The limits, the crash cleanup and the message formats are what must not break, and in Rust the compiler checks more of them. `apps/omarchy/explore` stays as it is, because it runs in a headless session of its own and needs neither a screen lock nor XCTest.

## Consequences

The driver and the app are built separately, so they can drift apart. The app's test arguments, its resize notification and its element identifiers are a contract that no compiler checks. The self-test replay finds a break, but it needs the Mac's screen, so it runs by hand.

Each app needs its adapter folder, a few hundred lines for Time Tracker because of its server, proxy and seeds.

Neither CI nor `scripts/mac-checks.py` builds the macOS driver. `scripts/check.py` and CI check the Rust workspace when its files or Time Tracker's adapter change.

Cleaning up stops every process that runs from the configured paths. A wrong path could stop too much, so the core refuses relative paths and any path that contains its own program. For the same reason, a mutant could stop unrelated processes. `mutations.yml` tests all mutants of the workspace on a throwaway runner, and a developer's machine only those in files that don't choose which processes to stop.
