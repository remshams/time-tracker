# 0065: check the macOS app on the Mac mini

## Status

Proposed. Partially supersedes [ADR 0015](0015-use-github-hosted-runners-for-ci.md)'s native builds and layout checks on GitHub, [ADR 0025](0025-fit-native-ci-within-the-macos-runner-limit.md)'s Rust tests on macOS in every CI run, [ADR 0051](0051-run-platform-ci-jobs-only-for-the-paths-they-read.md)'s native CI job, and the native macOS CI job of [ADR 0060](0060-run-the-full-native-ui-suite-at-night.md). All other decisions of these records remain accepted.

## Date

2026-12-23

## Context

GitHub drops a macOS job when no runner is free for about 15 minutes. From 9 November to 2 December 2026 it dropped none of this repository's 714 finished macOS jobs. From 3 to 21 December it dropped 47 of 615, and on 22 and 23 December 51 of 121. Most were checks of pull requests and of `main` during the day. `CI passed` needs the macOS job, so each drop blocked a merge until a rerun got a runner. In [a community discussion](https://github.com/orgs/community/discussions/211885), GitHub names a lack of capacity as the cause and expects relief in January or February 2027.

The macOS job took a median of 9.7 minutes. About 2.5 of them went to the Swift package tests and the Rust workspace tests, which also run on Linux for every pull request. Little of that code is specific to macOS.

The Mac mini has Xcode and a desktop session, and agents already work on it. On the busiest of the last 100 merged pull requests' days, 13 pull requests touched paths that the macOS app uses.

## Decision

- `scripts/mac-checks.py` checks the macOS app for the checked-out commit: the Debug build with every UI test, the arm64 Release build, the three UI smoke tests and the layout check. It reports the result to GitHub as the commit status `Mac checks`, which `main` requires next to `CI passed`.
- An agent runs it once for each pull request, on the final commit before the merge. A new commit has no status and needs a new run. The script tests a clean checkout and compares the commit again before it reports success.
- `scripts/ci-native-scope.py` still decides whether a change can affect the app. If it can't, the script reports success without a run, on any machine. If it can, the script needs macOS. A change to `tools/ui-explorer` needs it too, for the check of the tool's macOS driver ([ADR 0070](0070-keep-the-exploratory-tool-in-its-own-rust-workspace.md)).
- The smoke tests and the layout check hold the screen lock of [ADR 0062](0062-run-every-mutation-test-at-night.md), because the projects on the Mac mini share one screen.
- CI has no macOS job for pull requests or `main` any more. The Swift package tests and the Rust workspace tests on macOS move to the nightly `native-ui.yml`.
- `main` doesn't require a branch to be up to date before a merge. Every merge would make the other open pull requests repeat the run.
- Nobody runs the script, or anything else from a pull request of an outside contributor, on any machine before somebody has read the code. The script runs from the checkout, so the pull request can change it.

A self-hosted GitHub runner on the Mac mini was rejected. The repository is public, and a pull request from a fork could run its code on a machine that holds the user's logins. Rerunning dropped jobs was rejected, because a rerun often gets no runner either.

## Consequences

A merge no longer waits for a free macOS runner on GitHub. It waits for the Mac mini instead: while that is off or unreachable, no pull request that can affect the macOS app can merge.

GitHub accepts the status from anybody with write access. An agent could report success without a run, and nothing would notice. The status is only as reliable as whoever sets it, which is weaker than a check that GitHub runs.

No clean machine builds the app before a merge. A build that depends on something left behind on the Mac mini passes there. The nightly UI tests build it on a fresh runner. The Mac mini can also have another Xcode version than the workflows, which pin 27.1.

A Swift or Rust test that fails only on macOS can reach `main` when the branch was pushed from Linux. The nightly run finds it.

Two pull requests that pass on their own can break the app together, because nothing checks the app on `main` after a merge. The nightly run finds that too.

The nightly workflow now needs five macOS runners, which is all that GitHub gives this account at once.
