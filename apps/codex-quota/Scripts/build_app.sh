#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PACKAGE_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck source-path=SCRIPTDIR
# shellcheck source=version.env
source "$SCRIPT_DIR/version.env"
if [[ ! "$APP_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "Invalid APP_VERSION in version.env" >&2
    exit 1
fi
if [[ ! "$BUILD_NUMBER" =~ ^[1-9][0-9]*$ ]]; then
    echo "Invalid BUILD_NUMBER in version.env" >&2
    exit 1
fi
if (( $# > 1 )) || [[ -n "${1:-}" && "$1" != "--test-only" ]]; then
    echo "Usage: $0 [--test-only]" >&2
    exit 2
fi
# Recent Command Line Tools ship the SwiftUI SDK without its compiler macros.
# Use the installed full toolchain for this process when no override was set.
if [[ -z "${DEVELOPER_DIR:-}" && -z "${CODEX_QUOTA_SDK:-}" &&
      "$(xcode-select -p)" == "/Library/Developer/CommandLineTools" &&
      -x "/Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild" ]]; then
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi
SWIFT_FLAGS=(--build-system native --disable-sandbox --package-path "$PACKAGE_ROOT")
if [[ -n "${CODEX_QUOTA_SDK:-}" ]]; then
    SWIFT_FLAGS+=(--sdk "$CODEX_QUOTA_SDK")
fi
swift run "${SWIFT_FLAGS[@]}" CodexQuotaCoreTests
swift test "${SWIFT_FLAGS[@]}"
# Run in a fresh process so the peak memory budget covers the scanner alone.
(
    probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/quota-energy.XXXXXXXX")"
    trap 'rm -rf "$probe_dir"' EXIT
    set -- -O -swift-version 6 -D SCANNER_ENERGY_CHECKS
    if [[ -n "${CODEX_QUOTA_SDK:-}" ]]; then set -- "$@" -sdk "$CODEX_QUOTA_SDK"; fi
    swiftc "$@" "$PACKAGE_ROOT/Sources/CodexQuotaCore/CodexDesktopSessionScanner.swift" \
        "$PACKAGE_ROOT/Tests/ScannerEnergyChecks.swift" -o "$probe_dir/scan"
    "$probe_dir/scan"
)
if [[ "${1:-}" == "--test-only" ]]; then
    exit 0
fi

WORKSPACE_ROOT="$(cd "$PACKAGE_ROOT/../.." && pwd)"
OUTPUT_DIR="$WORKSPACE_ROOT/outputs"
APP="$OUTPUT_DIR/Codex Quota.app"
ZIP="$OUTPUT_DIR/Codex Quota-arm64.zip"
TEMP_DIR="$PACKAGE_ROOT/.build-app"
STAGING_APP="$TEMP_DIR/Codex Quota.app"
STAGING_ZIP="$TEMP_DIR/Codex Quota-arm64.zip"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
PRODUCTS=("Codex Quota.app" "Codex Quota-arm64.zip" "Codex Quota-arm64.zip.sha256")
REPLACING=0
COMMITTED=0

# Acquire the staging directory before installing the trap. Another invocation
# (or an interrupted replacement) may still own the files in this directory.
if ! mkdir "$TEMP_DIR"; then
    echo "Staging directory is in use or needs recovery: $TEMP_DIR" >&2
    exit 1
fi
cleanup() {
    local status=$? name
    trap - EXIT
    trap '' HUP INT TERM
    if [[ "$REPLACING" == 1 && "$COMMITTED" == 0 ]]; then
        for name in "${PRODUCTS[@]}"; do
            # If the staged file is gone, it was moved into outputs.
            if [[ ! -e "$TEMP_DIR/$name" ]]; then
                mv "$OUTPUT_DIR/$name" "$TEMP_DIR/$name" || exit 1
            fi
            if [[ -e "$TEMP_DIR/previous/$name" ]]; then
                mv "$TEMP_DIR/previous/$name" "$OUTPUT_DIR/$name" || exit 1
            fi
        done
    fi
    rm -rf "$TEMP_DIR"
    exit "$status"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
mkdir -p "$STAGING_APP/Contents/MacOS" "$STAGING_APP/Contents/Resources" "$STAGING_APP/Contents/Library/LaunchServices" "$TEMP_DIR/previous"

swift build "${SWIFT_FLAGS[@]}" -c release --arch arm64
BIN_DIR="$(swift build "${SWIFT_FLAGS[@]}" -c release --arch arm64 --show-bin-path)"
# The linker keeps build paths in local debug symbols, even in an optimized
# binary. Remove them from staged copies only, before signing the bundle.
APP_BINARY="$STAGING_APP/Contents/MacOS/CodexQuotaApp"
HELPER_BINARY="$STAGING_APP/Contents/Library/LaunchServices/CodexQuotaSleepHelper"
xcrun strip -S -o "$APP_BINARY" "$BIN_DIR/CodexQuotaApp"
xcrun strip -S -o "$HELPER_BINARY" "$BIN_DIR/CodexQuotaSleepHelper"
python3 -B - "$PACKAGE_ROOT" "$APP_BINARY" "$HELPER_BINARY" <<'PYTHON'
from pathlib import Path
import os
import sys

paths = [Path(sys.argv[1]).resolve(), Path.home().resolve()]
for binary in map(Path, sys.argv[2:]):
    data = binary.read_bytes()
    if any(os.fsencode(path) + b"/" in data for path in paths):
        sys.exit(f"Local build path found in {binary.name}")
PYTHON

# Approved Chenshou assets; keep the bundle identity and update path stable.
cp "$PACKAGE_ROOT/Resources/chenshou.icns" "$STAGING_APP/Contents/Resources/icon.icns"
cp "$PACKAGE_ROOT/Resources/chenshou-icon.png" "$STAGING_APP/Contents/Resources/chenshou-icon.png"
cp "$PACKAGE_ROOT/Resources/chenshou-mark.png" "$STAGING_APP/Contents/Resources/chenshou-mark.png"

cat > "$STAGING_APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>CodexQuotaApp</string>
    <key>CFBundleIconFile</key>
    <string>icon</string>
    <key>CFBundleIdentifier</key>
    <string>local.openclaw.codexquota</string>
    <key>CFBundleName</key>
    <string>Codex Quota</string>
    <key>CFBundleDisplayName</key>
    <string>Codex Quota</string>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>en</string>
        <string>zh-Hans</string>
    </array>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$APP_VERSION</string>
    <key>CFBundleVersion</key>
    <string>$BUILD_NUMBER</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSAppleEventsUsageDescription</key>
    <string>Codex Quota opens the selected Codex CLI session in Terminal.</string>
    <key>LSUIElement</key>
    <true/>
</dict>
</plist>
PLIST

chmod -R u=rwX,go=rX "$STAGING_APP"
chmod 755 "$STAGING_APP/Contents/MacOS/CodexQuotaApp"
chmod 755 "$STAGING_APP/Contents/Library/LaunchServices/CodexQuotaSleepHelper"
xattr -cr "$STAGING_APP"
plutil -lint "$STAGING_APP/Contents/Info.plist"
test "$(plutil -extract CFBundleShortVersionString raw "$STAGING_APP/Contents/Info.plist")" = "$APP_VERSION"
test "$(plutil -extract CFBundleVersion raw "$STAGING_APP/Contents/Info.plist")" = "$BUILD_NUMBER"
test "$(plutil -extract CFBundleDevelopmentRegion raw "$STAGING_APP/Contents/Info.plist")" = "en"
test "$(plutil -extract CFBundleLocalizations.0 raw "$STAGING_APP/Contents/Info.plist")" = "en"
test "$(plutil -extract CFBundleLocalizations.1 raw "$STAGING_APP/Contents/Info.plist")" = "zh-Hans"

VERIFY_ICONSET="$TEMP_DIR/verify.iconset"
EXPECTED_ICONS="$TEMP_DIR/expected-icons.txt"
ACTUAL_ICONS="$TEMP_DIR/actual-icons.txt"
iconutil -c iconset "$STAGING_APP/Contents/Resources/icon.icns" -o "$VERIFY_ICONSET"
printf '%s\n' \
    icon_16x16.png icon_16x16@2x.png \
    icon_32x32.png icon_32x32@2x.png \
    icon_128x128.png icon_128x128@2x.png \
    icon_256x256.png icon_256x256@2x.png \
    icon_512x512.png icon_512x512@2x.png \
    | sort > "$EXPECTED_ICONS"
find "$VERIFY_ICONSET" -maxdepth 1 -type f -exec basename {} \; | sort > "$ACTUAL_ICONS"
diff -u "$EXPECTED_ICONS" "$ACTUAL_ICONS"

SIGNING_IDENTITY="-"
SIGNING_LABEL="ad-hoc"
LOCAL_IDENTITY_SHA="$(security find-identity -v -p codesigning | awk '$0 ~ /"Codex Quota Local"$/ { print $2; exit }')"
if [[ -n "$LOCAL_IDENTITY_SHA" ]]; then
    # The keychain currently has two items with this display name. The SHA-1
    # identity from security avoids codesign's ambiguous-name resolution.
    SIGNING_IDENTITY="$LOCAL_IDENTITY_SHA"
    SIGNING_LABEL="Codex Quota Local ($LOCAL_IDENTITY_SHA)"
fi
echo "Signing Codex Quota with: $SIGNING_LABEL"
codesign --force --deep --sign "$SIGNING_IDENTITY" "$STAGING_APP"
chmod -R u=rwX,go=rX "$STAGING_APP"
chmod 755 "$STAGING_APP/Contents/MacOS/CodexQuotaApp"
if find "$STAGING_APP" \( -perm -002 -o -perm -020 \) -print -quit | grep -q .; then
    echo "staging app contains group- or world-writable paths" >&2
    exit 1
fi
codesign --verify --deep --strict "$STAGING_APP"

# Do not export host metadata (including com.apple.provenance) as __MACOSX.
# Existing automatic updaters require an app-only archive.
ditto -c -k --norsrc --noextattr --keepParent "$STAGING_APP" "$STAGING_ZIP"
chmod 644 "$STAGING_ZIP"
unzip -t "$STAGING_ZIP" >/dev/null
ARCHIVE_ENTRIES="$TEMP_DIR/archive-entries.txt"
unzip -Z1 "$STAGING_ZIP" > "$ARCHIVE_ENTRIES"
if ! awk 'index($0, "Codex Quota.app/") != 1 { bad = 1 } END { exit NR == 0 || bad }' "$ARCHIVE_ENTRIES"; then
    echo "staged ZIP must contain only Codex Quota.app" >&2
    exit 1
fi

VERIFY_ZIP_DIR="$TEMP_DIR/verify-zip"
mkdir -p "$VERIFY_ZIP_DIR"
ditto -x -k "$STAGING_ZIP" "$VERIFY_ZIP_DIR"
VERIFY_ZIP_APP="$VERIFY_ZIP_DIR/Codex Quota.app"
test -d "$VERIFY_ZIP_APP"
test -x "$VERIFY_ZIP_APP/Contents/MacOS/CodexQuotaApp"
test -x "$VERIFY_ZIP_APP/Contents/Library/LaunchServices/CodexQuotaSleepHelper"
test -f "$VERIFY_ZIP_APP/Contents/Resources/icon.icns"
plutil -lint "$VERIFY_ZIP_APP/Contents/Info.plist"
test "$(plutil -extract CFBundlePackageType raw "$VERIFY_ZIP_APP/Contents/Info.plist")" = "APPL"
test "$(plutil -extract CFBundleShortVersionString raw "$VERIFY_ZIP_APP/Contents/Info.plist")" = "$APP_VERSION"
test "$(plutil -extract CFBundleVersion raw "$VERIFY_ZIP_APP/Contents/Info.plist")" = "$BUILD_NUMBER"
file "$VERIFY_ZIP_APP/Contents/MacOS/CodexQuotaApp" | grep -q 'arm64'
if find "$VERIFY_ZIP_APP" \( -perm -002 -o -perm -020 \) -print -quit | grep -q .; then
    echo "staged ZIP contains group- or world-writable app paths" >&2
    exit 1
fi
codesign --verify --deep --strict "$VERIFY_ZIP_APP"

(cd "$TEMP_DIR" && shasum -a 256 "Codex Quota-arm64.zip" > "Codex Quota-arm64.zip.sha256")

mkdir -p "$OUTPUT_DIR"
REPLACING=1
for name in "${PRODUCTS[@]}"; do
    if [[ -e "$OUTPUT_DIR/$name" ]]; then
        mv "$OUTPUT_DIR/$name" "$TEMP_DIR/previous/$name"
    fi
    mv "$TEMP_DIR/$name" "$OUTPUT_DIR/$name"
done
COMMITTED=1

# Avoid a second Launchpad entry for the development bundle.
"$LSREGISTER" -u "$APP" 2>/dev/null || true
echo "Built $APP"
echo "Built $ZIP"
