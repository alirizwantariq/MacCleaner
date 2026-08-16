#!/bin/bash
# DESTRUCTIVE test of the Cleaner path.
#
# Unlike run-tests.sh, this one really removes files. It only touches fixtures it
# creates itself under uniquely-named directories in ~/Library/Caches, verifies each
# one is recoverable in ~/.Trash, and then removes those fixtures from the Trash.
set -euo pipefail

cd "$(dirname "$0")/.."
SRC="MacCleaner"
OUT="$(mktemp -d)/maccleaner-cleanpath"

swiftc -swift-version 5 -default-isolation MainActor \
  "$SRC/Models/CleanupTarget.swift" \
  "$SRC/Models/CleanableItem.swift" \
  "$SRC/Core/PathGuard.swift" \
  "$SRC/Core/SystemAccess.swift" \
  "$SRC/Core/AppInventory.swift" \
  "$SRC/Core/DiskScanner.swift" \
  "$SRC/Core/Cleaner.swift" \
  "Tests/CleanPath/main.swift" \
  -o "$OUT"

"$OUT"
