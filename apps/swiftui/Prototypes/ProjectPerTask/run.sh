#!/bin/sh
# Throwaway prototype. Builds and opens the one-project-per-task design with in-memory data; it never touches tt.db.
# Pass --check <dir> to replay the Quick Track checks and write PNGs instead, or --app <dir> to write a double-clickable app there.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
app="$here/../.."
build="$app/../../.build/project-per-task-prototype"
mkdir -p "$build"
flags="-swift-version 6 -default-isolation MainActor -enable-upcoming-feature NonisolatedNonsendingByDefault -enable-upcoming-feature InferIsolatedConformances"
export MACOSX_DEPLOYMENT_TARGET=27.0
# shellcheck disable=SC2086
find "$app/TrackerClient/Sources/TrackerClient" -name '*.swift' -print0 | xargs -0 xcrun swiftc $flags \
    -parse-as-library -module-name TrackerClient -emit-module -emit-module-path "$build/TrackerClient.swiftmodule" \
    -emit-library -static -o "$build/libTrackerClient.a"
# shellcheck disable=SC2086
xcrun swiftc $flags -parse-as-library -I "$build" -L "$build" -lTrackerClient \
    "$app/Sources/TimeTrackerSwiftUI/Shared/DesignTokens/DesignTokens.swift" \
    "$app/Sources/TimeTrackerSwiftUI/Shared/TaskIndicators/TaskIndicatorView.swift" \
    "$here"/*.swift -o "$build/project-prototype"
[ "${1:-}" = --build-only ] && exit 0
if [ "${1:-}" = --app ]; then
    bundle="$2/Project per Task Prototype.app"
    mkdir -p "$bundle/Contents/MacOS"
    cp "$build/project-prototype" "$bundle/Contents/MacOS/project-prototype"
    cat > "$bundle/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>project-prototype</string>
<key>CFBundleIdentifier</key><string>prototype.projectpertask</string>
<key>CFBundleName</key><string>Project per Task Prototype</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>LSMinimumSystemVersion</key><string>$MACOSX_DEPLOYMENT_TARGET</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
    codesign --force --sign - "$bundle"
    exit 0
fi
exec "$build/project-prototype" "$@"
