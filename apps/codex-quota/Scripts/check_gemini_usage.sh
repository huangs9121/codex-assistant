#!/bin/bash
set -euo pipefail
PACKAGE_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_FLAGS=(--build-system native --disable-sandbox --package-path "$PACKAGE_ROOT")
COMPILER_FLAGS=(-parse-as-library -swift-version 6)
if [[ -n "${CODEX_QUOTA_SDK:-}" ]]; then
    BUILD_FLAGS+=(--sdk "$CODEX_QUOTA_SDK")
    COMPILER_FLAGS+=(-sdk "$CODEX_QUOTA_SDK")
fi
swift build "${BUILD_FLAGS[@]}" --target CodexQuotaCore
BIN_DIR="$(swift build "${BUILD_FLAGS[@]}" --show-bin-path)"
CHECK_BINARY="$(mktemp "${TMPDIR:-/tmp}/gemini-usage-checks.XXXXXX")"
trap 'rm -f "$CHECK_BINARY"' EXIT
swiftc "${COMPILER_FLAGS[@]}" -I "$BIN_DIR/Modules" \
    "$PACKAGE_ROOT/Sources/CodexQuotaApp/GeminiUsageController.swift" \
    "$PACKAGE_ROOT/Tests/GeminiUsageControllerChecks.swift" \
    "$BIN_DIR"/CodexQuotaCore.build/*.swift.o -o "$CHECK_BINARY"
"$CHECK_BINARY"
