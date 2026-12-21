#!/bin/sh
# Records the walkthrough to <output.mp4>. It needs Accessibility and Screen Recording permission but neither the
# real mouse nor the keyboard, and the video holds only the prototype's windows. Usage: record.sh <output.mp4>
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
build="$here/../../../../../.build/project-per-task-prototype"
"$here/../run.sh" --build-only
xcrun swiftc -swift-version 6 -default-isolation MainActor -parse-as-library "$here/Driver.swift" -o "$build/driver"
# The prototype becomes the active app while it records, so wait until no UI test needs the screen.
while pgrep -f "^[^ ]*(UITests-Runner|xcodebuild .*test)" >/dev/null; do sleep 10; done
"$build/project-prototype" --demo & app=$!
trap 'kill $app 2>/dev/null || true' EXIT
sleep 2
"$build/driver" "$app" "$1"
