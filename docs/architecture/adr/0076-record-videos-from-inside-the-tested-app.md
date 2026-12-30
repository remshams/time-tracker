# 0076: record videos from inside the tested app

## Status

Proposed

## Date

2026-12-30

## Context

A finding of the nightly exploration that takes several steps is hard to understand from a picture. Its issue is public, so a video may show only the tested app, never another window, a notification or the desktop. The recording also runs at night, when nobody can answer a question of macOS, and such a question blocks every other job on the shared screen.

## Decision

The macOS driver of `tools/ui-explorer` starts the tested app with `Recorder.dylib` loaded into it (`DYLD_INSERT_LIBRARIES`). The library records the app with ScreenCaptureKit and asks only for `SCShareableContent.currentProcess`, the content that macOS lets every process record without the permission for screen recordings. It keeps only the app's own process of that, because the wallpaper and the menu bar are in there too. ScreenCaptureKit compares bundle identifiers, so another running copy of the app would be in the video as well, such as the installed one with real data. If one runs at any time during the recording, there is no video.

These ways were rejected:

- **A separate recorder with the permission for screen recordings.** It could record every window, and only its own filter would keep them out. macOS ties the permission to the program's signature, so a rebuild without a certificate loses it, and it asks again from time to time.
- **XCTest's own recording.** It needs no permission, but it shows the whole screen. A mask would have to follow each window and couldn't remove a notification in front of one.
- **A list of the app's own windows instead of the whole app.** It would leave out another copy, but macOS asks for the permission then, even though the windows belong to the app itself.
- **Screenshots in a row.** The driver can't take any while it clicks or types, so the interesting moments would be missing.

## Consequences

Nobody has to grant anything, and windows of other apps can't get into a video, even if they cover the app.

A video works only for an app without the hardened runtime and the sandbox, such as a local debug build. Apps with their own signing need another way.

The recorded app runs a little code that the shipped one doesn't, so only a replay with `--video` loads it. When the recording fails, the app crashes or another copy of it runs, the replay keeps its verdict and has no video.

The driver is no longer only a test bundle: its build also makes the library.
