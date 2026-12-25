# macOS work

Read this before you change `apps/swiftui` or check anything on the Mac mini.

## Code

- Shared state lives in the `*Store` class that owns it, superseded replies go through `LatestRequest`, and spacing, type and opacity come from `Shared/DesignTokens`. `scripts/swift-style.py` catches most mistakes here, but not every counter that replaces `LatestRequest`.
- `App/` counts as an ordinary folder in the dependency check. The app and the package are separate targets, so same-named feature folders are separate nodes. `Shared/` holds helpers that no feature owns, and `Contracts/` holds protocols and wire models.
- A UI test class doesn't repeat another class's tests against a server.

## The Mac mini

The app, its UI tests and the design snapshots build only on macOS with Xcode. The Mac mini is an unattended agent runner. List the linked machines with `t3_environment_links`. All projects on it share one screen and pointer, so UI tests that run at the same time break each other. If it isn't reachable, say so and don't switch to another Mac.

## Before a PR is ready

- For a visible change, push the branch and have a delegate on the Mac mini capture before and after screenshots. Use `apps/swiftui/render-design-snapshots.sh`, which leaves the screen free, or the running app when the snapshots don't show the change. Without them, say so in the PR description.
- For a large change to the app's behavior, run the full UI suite with `gh workflow run native-ui.yml --ref <branch>`. It also runs every night.
- Run `apps/swiftui/check-native-ui.sh --group <group>` or `apps/swiftui/check-native-layout.sh` on the Mac mini only to work on its tests or to debug a failure.

## Before the merge

`main` requires the commit status `Mac checks` ([ADR 0065](../architecture/adr/0065-check-the-macos-app-on-the-mac-mini.md)). `python3 scripts/mac-checks.py` sets it for the pushed head commit.

1. Run it last. A new commit needs a new status.
2. If the script says it needs the Mac mini, have a delegate there check out the commit in its own clean worktree and run it.
3. If the status is `error`, the checks didn't finish, for example because another project kept the screen. Run the script again.
