#!/usr/bin/env bash
# Builds tools/selfcheck/main.swift with the app's own ArmCheck.swift and runs every case. Needs no permissions.
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
OUT="$PROJECT_DIR/build/selfcheck"
mkdir -p "$OUT"

swiftc -swift-version 5 -module-name SwitchSelfcheck \
    "$PROJECT_DIR/Sources/Switch/ArmCheck.swift" \
    "$PROJECT_DIR/tools/selfcheck/main.swift" \
    -o "$OUT/switch-selfcheck"

exec "$OUT/switch-selfcheck" "$@"
