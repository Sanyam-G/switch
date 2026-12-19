#!/usr/bin/env bash
# Builds tools/bench/main.swift with the app's own sweep and filter sources and runs it.
# The process it runs in needs Accessibility; without it the bench says so and exits. Nothing here prompts.
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
SRC="$PROJECT_DIR/Sources/Switch"
OUT="$PROJECT_DIR/build/bench"
mkdir -p "$OUT"

# Only what WindowEnumerator.fullSnapshot and WindowFilter reach; the rest of the app needs Sparkle.
swiftc -O -swift-version 5 -module-name SwitchBench \
    "$SRC/Perf.swift" \
    "$SRC/PrivateSPI.swift" \
    "$SRC/AXWindowCache.swift" \
    "$SRC/WindowMRU.swift" \
    "$SRC/WindowInfo.swift" \
    "$SRC/WindowLanding.swift" \
    "$SRC/OtherSpaceTitles.swift" \
    "$SRC/WindowEnumerator.swift" \
    "$SRC/WindowFocuser.swift" \
    "$SRC/SwitchPreferences.swift" \
    "$SRC/WindowFilter.swift" \
    "$PROJECT_DIR/tools/bench/main.swift" \
    -F /System/Library/PrivateFrameworks -framework SkyLight \
    -o "$OUT/switch-bench"

exec "$OUT/switch-bench" "$@"
