# tt-desktop: Time Tracker for Omarchy

![tt-desktop with a running task, today's totals and the worklog timeline](docs/screenshot.png)

`tt-desktop` is the Omarchy desktop app for Time Tracker. It shows your tasks, the running timer, today's totals and each task's worklogs on a timeline, and edits tasks and worklogs. It follows the current Omarchy theme while it runs, and every action has a key: press `?` to see them. It doesn't show projects or a day overview yet.

The Omarchy bar widget stays the status indicator and pauses tracking when the screen locks. `tt-desktop` has no tray icon. Closing it leaves a running timer running.

## Build and run

You need Omarchy (or Arch Linux with Hyprland), Rust, and Qt 6 (`qt6-base`, `qt6-declarative` and `qt6-wayland`).

```sh
apps/omarchy/bin/build           # debug build into apps/omarchy/build/tt-desktop
apps/omarchy/bin/build release   # release build
apps/omarchy/bin/test            # Qt Test unit tests offscreen, then the exploratory tools' unit tests
apps/omarchy/bin/lint            # formatting, clang-tidy and the style checks
apps/omarchy/bin/e2e             # black-box tests in a headless session
```

[explore/EXPLORATORY.md](explore/EXPLORATORY.md) describes how to test the running app by hand or with an agent, in a headless session with its own data.

To install the current checkout as an Arch package, so it shows up in the app launcher, run `python3 scripts/install-omarchy-app.py` from the repository root.

## Data source

By default the app opens the local database that the terminal client uses too. In Settings (`,`), choose Server and enter the full HTTP or HTTPS origin with its port, for example `http://<server-tailscale-ip>:<port>`. Test connection checks it, and Connect switches to it and saves the choice. A failed connection keeps the previous source. A server never falls back to the local database, and switching never copies data.

The settings live in `~/.config/tt-desktop/tt-desktop.ini`.

## How it's built

C++ and Qt Quick on the Rust core, through the same C bridge as the macOS app. The [architecture document](../../docs/architecture/architecture.md) describes the modules, and [ADR 0042](../../docs/architecture/adr/0042-build-the-omarchy-client-with-qt-quick-on-the-shared-c-bridge.md) explains the choice.
