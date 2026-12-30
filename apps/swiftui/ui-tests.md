# Native UI tests

The suite drives the shipped macOS app through XCUITest and the production Rust bridge. `tt-cli` creates the data, acts as another client and checks what was stored. It never performs the action under test.

The test names say what the suite covers. Print them with:

```sh
grep -rnoE 'func test\w+' apps/swiftui/Tests/UITests
```

## Run the tests

```sh
apps/swiftui/check-native-ui.sh
apps/swiftui/check-native-ui.sh --smoke
apps/swiftui/check-native-ui.sh --suite QuickTrackUITests
apps/swiftui/check-native-ui.sh --pagination
```

They need macOS, Xcode 27 and a desktop session. On the first run, allow Xcode to control the desktop when macOS asks. `scripts/mac-checks.py` runs the smoke tests before a merge.

The tests run one after another, because status items, menus, shortcuts and the clipboard share the desktop. Some change the keyboard navigation or the input source of the whole Mac and restore it afterwards.

Set `TT_UI_TEST_OUTPUT_DIR` to a separate folder for each manual run, so it keeps its log, timings, process samples and result bundle. The `native_benchmark` input of the CI workflow compares the pagination test of two revisions on one Mac. Both must contain commit `0725a6d46`, because the test had a second case before. Compare the XCTest and phase durations there, because the wall times include the build.

## Layout and fixtures

Suites and their helpers follow the app's `App`, `Features` and `Infrastructure` folders. `Support` holds what several features share. A suite whose name starts with `Server` starts a real server and holds only cases that need one. `OpenDialogUITests` and `ConnectionUITests` start one too.

- Each test has its own folder and preferences suite, which cleanup deletes. A relaunch uses the same ones.
- `TrackerFixture` changes data through `tt-cli`, past the proxy that the app uses.
- `ControlledProxy` can hold a request before the write, hold the response after it, or fail the request. The bridge runs one call at a time, so a held request delays every later one.
- DEBUG notifications simulate the screen lock and sleep. They show how the app reacts, not that macOS sends the real events.

## Check by hand

No test covers these. Note the macOS version, the app's revision, the steps and the stored worklogs.

- Lock and unlock the screen with the pause setting on and off. The locked time doesn't count while it is on.
- Lock, sleep, wake while locked, and start another timer from elsewhere before the unlock.
- Sleep and wake with the pause setting off.
- Several displays, and a menu bar that hides itself.
- Change the keyboard layout while a global shortcut is saved.
- A real change of the day, and of daylight saving time.
- Readability and control sizes in every macOS appearance.
- Drag the window's borders and the sidebar's edge, and use full screen.
- Cut, copy, paste, select all, undo and redo in the task name and server URL fields.
- Reopen the closed window through Spotlight. The File menu has no New Window command.
- Keep a task's submenu open for 15 seconds while tracking runs. The times advance and the highlighted entry stays selected.
- Long task names and server URLs in the menu.
- The scroll positions of the task list and the history after several polls.
- A failed Unarchive after the window was closed opens the window with the error.
- A slow connection. The window stays responsive while the history loads.
