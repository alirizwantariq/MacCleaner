#!/bin/bash
# Compiles the app's logic layer together with Tests/main.swift and runs it.
#
# There is no Xcode test target, so this links the sources directly. The checks are
# read-only: nothing is deleted.
set -euo pipefail

cd "$(dirname "$0")/.."
SRC="MacCleaner"
OUT="$(mktemp -d)/maccleaner-tests"

swiftc -swift-version 5 -default-isolation MainActor \
  "$SRC/Models/CleanupTarget.swift" \
  "$SRC/Models/CleanableItem.swift" \
  "$SRC/Core/PathGuard.swift" \
  "$SRC/Core/SystemAccess.swift" \
  "$SRC/Core/AppInventory.swift" \
  "$SRC/Core/DiskScanner.swift" \
  "$SRC/Core/Cleaner.swift" \
  "Tests/main.swift" \
  -o "$OUT"

"$OUT"
