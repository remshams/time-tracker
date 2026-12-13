#!/bin/sh
# Renders one worklog overview design proposal into PNGs (light and dark).
#   render.sh <design.swift> <out-dir>
# The Rust bridge and TrackerClient are built once into $WOD_CACHE (default: $TMPDIR/wod-cache), so several designs
# can render in parallel. Delete the cache after changing TrackerClient or the bridge.
set -eu

design=$1
out_dir=$2
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
app_dir=$(CDPATH= cd -- "$here/../.." && pwd)
cache=${WOD_CACHE:-"${TMPDIR:-/tmp}/wod-cache"}
swift_flags="-swift-version 6 -default-isolation MainActor -enable-upcoming-feature NonisolatedNonsendingByDefault -enable-upcoming-feature InferIsolatedConformances"
export MACOSX_DEPLOYMENT_TARGET=27.0

mkdir -p "$cache"
# mkdir is atomic, so only one parallel run builds the cache; the others wait for its marker.
if [ ! -f "$cache/ready" ]; then
    if mkdir "$cache/lock" 2>/dev/null; then
        cargo build --manifest-path "$app_dir/../../Cargo.toml" --locked -p tracker-bridge --target-dir "$cache/rust"
        # shellcheck disable=SC2086
        find "$app_dir/TrackerClient/Sources/TrackerClient" -name '*.swift' -print0 | xargs -0 xcrun swiftc $swift_flags \
            -parse-as-library -module-name TrackerClient -emit-module -emit-module-path "$cache/TrackerClient.swiftmodule" \
            -emit-library -static -o "$cache/libTrackerClient.a"
        touch "$cache/ready"
    else
        while [ ! -f "$cache/ready" ]; do sleep 2; done
    fi
fi

build_dir=$(mktemp -d)
trap 'rm -rf "$build_dir"' EXIT HUP INT TERM
# shellcheck disable=SC2086
find "$app_dir/Sources/TimeTrackerSwiftUI" -name '*.swift' \
    ! -name TimeTrackerApp.swift ! -name TrackerApplicationDelegate.swift \
    ! -name TrackerApplicationMenus.swift ! -name TrackerWorker.swift -print0 |
    xargs -0 xcrun swiftc $swift_flags -parse-as-library -D DEBUG -I "$cache" -L "$cache" -lTrackerClient \
        -import-objc-header "$app_dir/Sources/TimeTrackerSwiftUI/TimeTracker-Bridging-Header.h" \
        -L "$cache/rust/debug" -ltracker_bridge \
        "$here/HarnessSupport.swift" "$here/Harness.swift" "$design" \
        -framework AppKit -framework SwiftUI -framework Carbon -framework Security -framework CoreFoundation \
        -framework SystemConfiguration -o "$build_dir/render"

TZ=Europe/Berlin "$build_dir/render" "$out_dir"
