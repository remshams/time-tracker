# macOS work

Read this before you change `apps/swiftui` or run anything on a Mac.

## Code

- Shared state lives in the `*Store` class that owns it, superseded replies go through `LatestRequest`, and spacing, type and opacity come from `Shared/DesignTokens`. `scripts/swift-style.py` catches most mistakes here, but not every counter that replaces `LatestRequest`.
- `App/` counts as an ordinary folder in the dependency check. The app and the package are separate targets, so same-named feature folders are separate nodes. `Shared/` holds helpers that no feature owns, and `Contracts/` holds protocols and wire models.
- A UI test class doesn't repeat another class's tests against a server.

## Which Mac to use

The app, its UI tests and the design snapshots build only on macOS with Xcode. If this machine isn't a Mac, delegate the work to a linked one. T3 Code lists them with `t3_environment_links`. Use only a Mac that the user has set aside for agent work, never a personal one. If you can't tell which one that is, ask. If none is reachable, say so.

All projects on a Mac share one screen and pointer, so UI tests that run at the same time break each other.

## Exploratory testing

- Drive the real app only through `apps/swiftui/explore/explore`, and read [its README](../../apps/swiftui/explore/README.md) first. It keeps the installed app, the user's data and the shared screen safe.
- On a Mac whose screen other jobs use too, `~/.config/ui-explorer/machine.toml` must exist, because the tool takes no shared lock without it. If `start` prints "Default limits" on such a Mac, end the session and create the file with these values, which fit `scripts/run-native-ui.py`. Never change them to save time.

  ```toml
  [screen]
  break_seconds = 15
  max_session_seconds = 480
  lock = "~/Library/Caches/agent-screen/screen.lock"
  ```

- After a change to `tools/ui-explorer` or `apps/swiftui/explore`, run `selftest.replay` on a Mac for agent work.
- `scripts/mac-checks.py` runs `tools/ui-explorer/drivers/macos/check/run` when the tool changed. It checks dragging, tooltips, what the driver refuses, the end after a killed supervisor and the video, but not what happens when XCTest starts the wrong copy of the app. Try that by hand after a change to `Target.swift` ([why](../../tools/ui-explorer/README.md#what-the-tool-refuses)). The driver must answer `fatal` before any input. XCTest then quits the wrong copy, even one that ran before, so use a copy without real data.

## Before a PR is ready

- For a visible change, push the branch and have a delegate on such a Mac capture before and after screenshots. Use `apps/swiftui/render-design-snapshots.sh`, which keeps its windows off the screen and so needs no lock, or the running app when the snapshots don't show the change. Without them, say so in the PR description.
- For a large change to the app's behavior, run the full UI suite with `gh workflow run native-ui.yml --ref <branch>`. It also runs every night.
- Run `apps/swiftui/check-native-ui.sh --suite <test class>` or `apps/swiftui/check-native-layout.sh` only to work on its tests or to debug a failure.

## Before the merge

`main` requires the commit status `Mac checks` ([ADR 0065](../architecture/adr/0065-choose-where-checks-run.md)). `python3 scripts/mac-checks.py` sets it for the pushed head commit.

1. Run it last. A new commit needs a new status.
2. If the script says that it must run on a Mac, have a delegate on one check out the commit in its own clean worktree and run it.
3. If the status is `error`, the checks didn't finish, for example because another project kept the screen or Time Tracker was running. The output names the reason. Remove it and run the script again.
