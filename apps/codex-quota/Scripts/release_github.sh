#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PACKAGE_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
REPO_ROOT="$(cd "$PACKAGE_ROOT/../.." && pwd)"
# shellcheck source-path=SCRIPTDIR
# shellcheck source=version.env
source "$SCRIPT_DIR/version.env"
TAG="v$APP_VERSION"
REPOSITORY="huangs9121/codex-assistant"
ZIP="outputs/Codex Quota-arm64.zip"
RELEASE_NOTES="docs/releases/$TAG.md"
REPORT="outputs/release-performance-$TAG.json"
TEMP_DIR=""

cleanup() {
    if [[ -n "$TEMP_DIR" ]]; then
        # Running the extracted candidate can register it as another app.
        local register=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
        if [[ -x "$register" && -x "$TEMP_DIR/Codex Quota.app/Contents/MacOS/CodexQuotaApp" ]]; then
            "$register" -u "$TEMP_DIR/Codex Quota.app" || echo "Check temporary app registration" >&2
        fi
        rm -rf "$TEMP_DIR"
    fi
}
trap cleanup EXIT

archive_sha256() {
    shasum -a 256 "$1" | awk '{print $1}'
}

verify_archives() {
    if [[ "$(archive_sha256 "$ZIP")" != "$ZIP_SHA256" || "$(archive_sha256 "$UPLOAD_ZIP")" != "$ZIP_SHA256" ]]; then
        echo "Release archive changed. Rebuild and rerun performance checks." >&2
        exit 1
    fi
}

validate_repository_url() {
    case "$1" in
        "https://github.com/$REPOSITORY" | \
        "https://github.com/$REPOSITORY.git" | \
        "git@github.com:$REPOSITORY" | \
        "git@github.com:$REPOSITORY.git" | \
        "ssh://git@github.com/$REPOSITORY" | \
        "ssh://git@github.com/$REPOSITORY.git")
            return 0
            ;;
        *)
            return 1
            ;;
    esac
}

# Retry only the two remote reads. Never repeat tag, push or publication.
read_remote() {
    local delay status error
    local transient='timed? ?out|EOF|connection (reset|aborted)|(HTTP |returned error: )(408|50[234])|stream .*not closed cleanly'
    case "$1" in
        fetch) set -- git fetch origin main --tags ;;
        view) set -- gh release view "$TAG" --repo "$REPOSITORY" ;;
        *) return 2 ;;
    esac
    for delay in 1 2 0; do
        if error="$("$@" 2>&1 >/dev/null)"; then
            return 0
        else
            status=$?
        fi
        if [[ "$delay" == 0 ]] || ! grep -Eqi "$transient" <<< "$error"; then
            printf '%s\n' "$error" >&2
            return "$status"
        fi
        sleep "$delay" || return 1
    done
}

ensure_public_release_absent() {
    local release_error release_status
    if release_error="$(read_remote view 2>&1)"; then
        echo "Public release already exists: $TAG" >&2
        exit 1
    else
        release_status=$?
        if ! grep -Eqi 'release not found|HTTP 404' <<< "$release_error"; then
            printf '%s\n' "$release_error" >&2
            exit "$release_status"
        fi
    fi
}

cd "$REPO_ROOT"

ORIGIN_URL="$(git remote get-url origin)"
if ! validate_repository_url "$ORIGIN_URL"; then
    echo "Origin must be huangs9121/codex-assistant on github.com" >&2
    exit 1
fi

PUSH_URLS=()
while IFS= read -r push_url; do
    if [[ -n "$push_url" ]]; then
        PUSH_URLS+=("$push_url")
    fi
done < <(git remote get-url --push --all origin)
if [[ "${#PUSH_URLS[@]}" -ne 1 ]] || ! validate_repository_url "${PUSH_URLS[0]:-}"; then
    echo "Origin must have exactly one approved push URL" >&2
    exit 1
fi

if [[ -n "$(git status --porcelain)" ]]; then
    echo "Release requires a clean Git worktree" >&2
    exit 1
fi
if [[ "$(git branch --show-current)" != "main" ]]; then
    echo "Release must run from the main branch" >&2
    exit 1
fi

read_remote fetch

if [[ "$(git rev-parse HEAD)" != "$(git rev-parse origin/main)" ]]; then
    echo "HEAD must match origin/main" >&2
    exit 1
fi
SOURCE_COMMIT="$(git rev-parse HEAD)"
if git rev-parse --verify --quiet "refs/tags/$TAG" >/dev/null; then
    echo "Local tag already exists: $TAG" >&2
    exit 1
fi
ensure_public_release_absent

test -f "$SCRIPT_DIR/check_release_performance.py"
test -f "$SCRIPT_DIR/check_update_chain.py"
test -f "$PACKAGE_ROOT/Tests/test_release_flow.py"
python3 -B -m unittest discover -s "$PACKAGE_ROOT/Tests" -p 'test_release_*.py'
"$SCRIPT_DIR/build_app.sh"

test -f "$ZIP"
test -f "$RELEASE_NOTES"
TITLE="$(awk 'NR == 1 { sub(/^#[[:space:]]*/, ""); sub(/[[:space:]]+$/, ""); print; exit }' "$RELEASE_NOTES")"
TEMP_DIR="$(mktemp -d)"
# Test and upload the same private copy, even if another build replaces outputs/.
UPLOAD_ZIP="$TEMP_DIR/${ZIP##*/}"
ZIP_SHA256="$(archive_sha256 "$ZIP")"
cp "$ZIP" "$UPLOAD_ZIP"
chmod 0444 "$UPLOAD_ZIP"
verify_archives
unzip -t "$UPLOAD_ZIP" >/dev/null
ditto -x -k "$UPLOAD_ZIP" "$TEMP_DIR"
ZIP_APP="$TEMP_DIR/Codex Quota.app"
test "$(plutil -extract CFBundleShortVersionString raw "$ZIP_APP/Contents/Info.plist")" = "$APP_VERSION"
test "$(plutil -extract CFBundleVersion raw "$ZIP_APP/Contents/Info.plist")" = "$BUILD_NUMBER"
codesign --verify --deep --strict "$ZIP_APP"
file "$ZIP_APP/Contents/MacOS/CodexQuotaApp" | grep -q 'arm64'

# A previous report in outputs/ must never satisfy a new release.
FRESH_REPORT="$TEMP_DIR/${REPORT##*/}"
gate_status=0
python3 -B "$SCRIPT_DIR/check_release_performance.py" \
    --archive "$ZIP" --app "$ZIP_APP" --version "$APP_VERSION" \
    --build "$BUILD_NUMBER" --commit "$SOURCE_COMMIT" --report "$FRESH_REPORT" || gate_status=$?
if [[ ! -s "$FRESH_REPORT" ]]; then
    echo "Missing fresh performance report. Release blocked." >&2
    exit 1
fi
cp "$FRESH_REPORT" "$REPORT"
echo "Performance report: $REPO_ROOT/$REPORT"
cat "$REPORT"
if [[ "$gate_status" != 0 ]]; then
    exit "$gate_status"
fi
python3 -B - "$FRESH_REPORT" "$ZIP_SHA256" "$APP_VERSION" "$BUILD_NUMBER" "$SOURCE_COMMIT" <<'PYTHON'
import json
import sys

_, path, digest, version, build, commit = sys.argv
with open(path, encoding="utf-8") as source:
    report = json.load(source)
expected = dict(status="PASS", archive_sha256=digest, version=version, build=build, commit=commit)
for key, value in expected.items():
    if report.get(key) != value:
        sys.exit(f"Performance report failed or mismatched: {key}")
PYTHON
verify_archives

if [[ -n "$(git status --porcelain)" ]]; then
    echo "Release requires a clean Git worktree after building" >&2
    exit 1
fi
if [[ "$(git branch --show-current)" != "main" ]]; then
    echo "Release branch changed while building" >&2
    exit 1
fi
if [[ "$(git rev-parse HEAD)" != "$SOURCE_COMMIT" ]]; then
    echo "HEAD changed while building" >&2
    exit 1
fi

read_remote fetch

CURRENT_HEAD="$(git rev-parse HEAD)"
REMOTE_HEAD="$(git rev-parse origin/main)"
if [[ "$CURRENT_HEAD" != "$SOURCE_COMMIT" ]] || [[ "$REMOTE_HEAD" != "$SOURCE_COMMIT" ]]; then
    echo "Release source changed after building" >&2
    exit 1
fi
if git rev-parse --verify --quiet "refs/tags/$TAG" >/dev/null; then
    echo "Local tag already exists: $TAG" >&2
    exit 1
fi
ensure_public_release_absent
verify_archives

git tag -a "$TAG" "$SOURCE_COMMIT" -m "Codex Quota $APP_VERSION"
git push origin "$TAG"

if [[ "$(archive_sha256 "$UPLOAD_ZIP")" != "$ZIP_SHA256" ]]; then
    echo "Upload archive changed after pushing $TAG. Release creation blocked." >&2
    exit 1
fi
if ! gh release create "$TAG" "$UPLOAD_ZIP" \
    --repo "$REPOSITORY" \
    --title "${TITLE:-Codex Quota $APP_VERSION}" \
    --notes-file "$RELEASE_NOTES" \
    --verify-tag; then
    echo "Release creation failed after pushing $TAG; do not automatically delete or change the public tag" >&2
    exit 1
fi

python3 -B "$SCRIPT_DIR/check_update_chain.py" --expected-sha256 "$ZIP_SHA256" --expected-build "$BUILD_NUMBER"
