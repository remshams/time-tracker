# 0042: build the Omarchy client with Qt Quick on the shared C bridge

## Context

On Omarchy, only the terminal UI and a bar widget were available. Nothing showed what the macOS main window shows. Omarchy's own apps are written in C++ and Qt Quick, follow the Omarchy theme and install as Arch packages. The macOS app already reached the Rust core through a static library with a C interface that held nothing specific to Swift.

## Decision

- `tt-desktop` is written in C++ and Qt Quick. QML holds layout and interaction, C++ feature stores hold the presentation state, and the domain rules stay in Rust.
- Both desktop apps link the same `tracker-bridge`.
- Calls that need an open bridge run on one worker thread, in order, and answer on the GUI thread. The pure worklog rules run on the GUI thread. Stores use the `TrackerGateway` interface, so tests can script the answers.
- It covers the main window only. The bar widget shows the status and pauses tracking on screen lock.
- Lists that views show update rows in place by a stable key. A new list on each poll would recreate the rows and close their menus.

Presentation rules therefore exist twice, in Swift and in C++. That is acceptable while they stay small.

## Rejected alternatives

- **Rust objects through cxx-qt.** It adds a build layer that Omarchy's apps don't use.
- **GTK4 with gtk-rs.** It looks like GNOME and needs its own CSS to follow Omarchy's themes.
- **iced or Slint.** Text input and accessibility are weaker, and theming starts from nothing.
- **Tauri.** It adds a webview and a second UI stack.
- **Calling `tt-cli` for each action**, as the bar widget does. It starts a process each time and offers only a part of the guarded writes.
