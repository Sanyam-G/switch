#!/usr/bin/env bash
# Builds and runs the checks for DisplayHolder, the commit-time rule that hides a game holding the display (#216).
# Pure inputs only: it reads no windows and needs no permissions.
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
SRC="$PROJECT_DIR/Sources/Switch"
OUT="$PROJECT_DIR/build/display-holder"
mkdir -p "$OUT"

# DisplayHolder takes a WindowInfo, which brings in what WindowEnumerator reaches; the rest of the app needs Sparkle.
swiftc -swift-version 5 -module-name DisplayHolderCheck \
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
    "$SRC/DisplayHolder.swift" \
    "$PROJECT_DIR/tools/display-holder/main.swift" \
    -F /System/Library/PrivateFrameworks -framework SkyLight \
    -o "$OUT/display-holder-check"

exec "$OUT/display-holder-check" "$@"
