#!/bin/bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PACKAGE_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
BUILD_FLAGS=(--build-system native --disable-sandbox --package-path "$PACKAGE_ROOT")
COMPILER_FLAGS=(-parse-as-library)
if [[ -n "${CODEX_QUOTA_SDK:-}" ]]; then
    BUILD_FLAGS+=(--sdk "$CODEX_QUOTA_SDK")
    COMPILER_FLAGS+=(-sdk "$CODEX_QUOTA_SDK")
fi
swift build "${BUILD_FLAGS[@]}" --target CodexQuotaCore
BIN_DIR="$(swift build "${BUILD_FLAGS[@]}" --show-bin-path)"
CHECK_BINARY="$(mktemp "${TMPDIR:-/tmp}/key-mapping-controller-checks.XXXXXX")"
trap 'rm -f "$CHECK_BINARY"' EXIT
swiftc "${COMPILER_FLAGS[@]}" -I "$BIN_DIR/Modules" \
    "$PACKAGE_ROOT/Sources/CodexQuotaApp/SystemActionRunner.swift" \
    "$PACKAGE_ROOT/Sources/CodexQuotaApp/SystemPrivacyAccess.swift" \
    "$PACKAGE_ROOT/Sources/CodexQuotaApp/AppText.swift" \
    "$PACKAGE_ROOT/Sources/CodexQuotaApp/ModifierTapGesture.swift" \
    "$PACKAGE_ROOT/Sources/CodexQuotaApp/DoubleCommandTapShortcut.swift" \
    "$PACKAGE_ROOT/Sources/CodexQuotaApp/HIDKeyMappingBackend.swift" \
    "$PACKAGE_ROOT/Sources/CodexQuotaApp/DoubleCommandTapController.swift" \
    "$PACKAGE_ROOT/Tests/KeyMappingControllerChecks.swift" \
    "$BIN_DIR"/CodexQuotaCore.build/*.swift.o -o "$CHECK_BINARY"
"$CHECK_BINARY"
