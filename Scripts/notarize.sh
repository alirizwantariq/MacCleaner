#!/bin/bash
# Archive, sign, notarize and staple MacCleaner for distribution outside the App Store.
#
# The app cannot ship on the Mac App Store — it requires ENABLE_APP_SANDBOX = NO to
# reach caches outside its own container — so Developer ID + notarization is the
# distribution path.
#
# One-time setup:
#   1. Join the Apple Developer Program ($99/year).
#   2. Create a "Developer ID Application" certificate and install it in your keychain.
#   3. Store notarytool credentials once:
#        xcrun notarytool store-credentials "MacCleanerNotary" \
#          --apple-id "you@example.com" --team-id "ABCDE12345"
#      (use an app-specific password from appleid.apple.com, not your account password)
#
# Usage:
#   TEAM_ID=ABCDE12345 NOTARY_PROFILE=MacCleanerNotary ./Scripts/notarize.sh [--dmg]

set -euo pipefail

cd "$(dirname "$0")/.."

PROJECT="MacCleaner.xcodeproj"
SCHEME="MacCleaner"
APP_NAME="MacCleaner"
BUILD_DIR="build"
ARCHIVE="$BUILD_DIR/$APP_NAME.xcarchive"
EXPORT_DIR="$BUILD_DIR/export"
APP="$EXPORT_DIR/$APP_NAME.app"
ZIP="$BUILD_DIR/$APP_NAME.zip"
DMG="$BUILD_DIR/$APP_NAME.dmg"

MAKE_DMG=false
[[ "${1:-}" == "--dmg" ]] && MAKE_DMG=true

# --- Preflight -------------------------------------------------------------

fail() { echo "error: $*" >&2; exit 1; }

[[ -n "${TEAM_ID:-}" ]] || fail "TEAM_ID is not set. Find it at developer.apple.com → Membership."
[[ -n "${NOTARY_PROFILE:-}" ]] || fail "NOTARY_PROFILE is not set. See the setup notes at the top of this script."

command -v xcodebuild >/dev/null 2>&1 || fail "xcodebuild not found. Run: sudo xcode-select -s /Applications/Xcode.app"
xcrun --find notarytool >/dev/null 2>&1 || fail "notarytool not found. It ships with Xcode 13 and later."

# A Developer ID certificate is required. Ad-hoc signing cannot be notarized.
if ! security find-identity -v -p codesigning | grep -q "Developer ID Application"; then
  fail "No 'Developer ID Application' certificate in the keychain. Create one in Xcode → Settings → Accounts → Manage Certificates."
fi

echo "==> Team $TEAM_ID, notary profile $NOTARY_PROFILE"
rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR"

# --- Archive ---------------------------------------------------------------

echo "==> Archiving"
xcodebuild archive \
  -project "$PROJECT" \
  -scheme "$SCHEME" \
  -configuration Release \
  -archivePath "$ARCHIVE" \
  -destination "generic/platform=macOS" \
  CODE_SIGN_STYLE=Automatic \
  DEVELOPMENT_TEAM="$TEAM_ID"

# --- Export ----------------------------------------------------------------

cat > "$BUILD_DIR/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>method</key>
    <string>developer-id</string>
    <key>teamID</key>
    <string>$TEAM_ID</string>
    <key>signingStyle</key>
    <string>automatic</string>
    <key>destination</key>
    <string>export</string>
</dict>
</plist>
PLIST

echo "==> Exporting"
xcodebuild -exportArchive \
  -archivePath "$ARCHIVE" \
  -exportPath "$EXPORT_DIR" \
  -exportOptionsPlist "$BUILD_DIR/ExportOptions.plist"

[[ -d "$APP" ]] || fail "Export did not produce $APP"

# --- Notarize the app ------------------------------------------------------

echo "==> Zipping for submission"
# ditto preserves the bundle structure and symlinks; `zip` does not.
ditto -c -k --keepParent "$APP" "$ZIP"

echo "==> Submitting to Apple (this usually takes a few minutes)"
xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait

echo "==> Stapling the ticket to the app"
xcrun stapler staple "$APP"

echo "==> Verifying Gatekeeper acceptance"
spctl --assess --type execute --verbose=4 "$APP"
xcrun stapler validate "$APP"

# --- Optional DMG ----------------------------------------------------------

if $MAKE_DMG; then
  echo "==> Building DMG"
  hdiutil create -volname "$APP_NAME" -srcfolder "$APP" -ov -format UDZO "$DMG"

  echo "==> Notarizing the DMG"
  xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$DMG"
  xcrun stapler validate "$DMG"
  echo "==> Done: $DMG"
else
  echo "==> Done: $APP (pass --dmg to also produce a notarized disk image)"
fi
