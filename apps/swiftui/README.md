# Time Tracker for macOS

The macOS app lives in the menu bar and in one window. It uses the local database that `tt` uses too, or a tracker server.

## Build and run

You need macOS 27, Xcode 27 and Rust, on an Apple Silicon Mac. Open `apps/swiftui/TimeTracker.xcodeproj`, select the `TimeTracker` scheme and `My Mac`, then press Run. Xcode builds the Rust library too, and needs no Apple Developer account.

To use the current checkout as your everyday app, run this from the repository root:

```sh
python3 scripts/install-macos-app.py
```

It replaces `~/Applications/TimeTracker.app`, starts it, and keeps your settings and data. It keeps no backup: to go back, check out the version you want and run it again. This prints the installed commit, with `-dirty` for a build with uncommitted changes:

```sh
plutil -extract TTGitRevision raw ~/Applications/TimeTracker.app/Contents/Info.plist
```

## Connect to a server

Choose Server in Settings and enter the server's URL with its port, such as `http://100.101.102.103:8765`. Use its IP address, because the server refuses DNS names. The app never copies or merges data between a server and the local database.

When a request fails, the technical reason is in the system log:

```sh
log show --last 1h --predicate 'subsystem == "com.timetracker.swiftui"'
```

## Formatting and linting

```sh
python3 scripts/install-swift-style-tools.py   # once, installs the pinned tools under .build
python3 scripts/swift-style.py --format        # apply the formatting
python3 scripts/swift-style.py                 # check formatting, lint rules and design tokens
```

## Design tokens

Views take spacing, corner radii, fonts, colors, opacities, icon sizes, border widths and animations from [DesignTokens.swift](Sources/TimeTrackerSwiftUI/Shared/DesignTokens/DesignTokens.swift), and icon-only buttons take `IconButtonStyle`. Pick the nearest step instead of adding a value between two steps. Name a new token after what it is for, not after its value.

`swift-style.py` rejects number literals for spacing, corner radii, font sizes and opacities elsewhere. It doesn't read frames, line widths or animations, so use `IconSize`, `BorderWidth` and `Motion` there yourself.

## Tests

| Command, from the repository root | What it tests | Needs |
|---|---|---|
| `swift test --package-path apps/swiftui/TrackerClient` | The stores and rules of the app, without its views | Swift 6.4, also on Linux |
| `apps/swiftui/check-native-ui.sh` | User journeys in the real app. `--smoke` and `--suite <test class>` run fewer tests | A Mac with a desktop session |
| `apps/swiftui/check-native-layout.sh` | The layout of the split view and toolbar | A Mac with a desktop session |

[Tests and tools](../../docs/agents/testing.md) covers coverage and mutation checks. [e2e-coverage.md](e2e-coverage.md) lists what the UI tests cover, how they work, and what somebody has to check by hand. [macOS work](../../docs/agents/macos.md) says which Mac to use.

[explore/README.md](explore/README.md) describes how an agent or a person drives the real app for exploratory testing.

## Design snapshots

```sh
apps/swiftui/render-design-snapshots.sh [output-dir]
```

This renders the window and its dialogs with fixed data, in light and dark and in two sizes, into `apps/swiftui/design-snapshots/`. It keeps its windows off the screen, so you can run it while other work uses the Mac. File names contain the size, such as `idle-dark-760x532.png`.

While the screen is locked, the files get `-flat` in their name. They lack glass, the sidebar's task list and the tracking pill. Unlock the screen and run the script again to review those.

## Architecture

The [architecture document](../../docs/architecture/architecture.md#modules-and-dependencies) describes the package, the stores and how they stay current.

## App icon

Open `AppIcon.icon` in Icon Composer to change the icon and to preview its light, dark, tinted and clear looks. The bars are worklogs in [task colors](TrackerClient/Sources/TrackerClient/Features/TaskIndicators/TaskIndicator.swift). The orange one is the running task, so it ends under the marker, and nothing lies to the right of the marker.
