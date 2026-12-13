#!/usr/bin/env bash
# Builds the offscreen renderer and writes the mockup's PNGs to renders/, at twice the pixel
# density. SCENARIO_FILTER=today renders only the scenarios whose name starts with it.
# Usage: render.sh [output directory]
set -euo pipefail
design_dir=$(cd "$(dirname "$0")" && pwd)
build_dir=${BUILD_DIR:-$design_dir/build}
output_dir=${1:-$design_dir/renders}

mkdir -p "$build_dir"
(cd "$build_dir" && qmake6 "$design_dir/runner/runner.pro" >/dev/null && make --quiet -j"$(nproc)")
QT_QPA_PLATFORM=offscreen QT_SCALE_FACTOR=${QT_SCALE_FACTOR:-2} TZ=Europe/Berlin \
    "$build_dir/tt-overview-design" "$design_dir" "$output_dir"
