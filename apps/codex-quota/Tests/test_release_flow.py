"""Run the real release entry point in a disposable repo with no Git or GitHub access."""

from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


ENTRY_POINT = Path(__file__).resolve().parents[1] / "Scripts" / "release_github.sh"

STUB = r"""#!/bin/bash
set -eu
case "${0##*/}" in
    git)
        case "$1" in
            remote) echo https://github.com/huangs9121/codex-assistant.git ;;
            status|fetch) ;;
            branch) echo main ;;
            rev-parse) [[ "$2" != --verify ]] || exit 1; echo "$COMMIT" ;;
            tag|push) echo "git $1" >> "$EVENTS" ;;
            *) exit 91 ;;
        esac ;;
    gh)
        case "$1 $2" in
            'release view') echo 'release not found' >&2; exit 1 ;;
            'release create')
                echo 'gh release create' >> "$EVENTS"
                [[ "$3" == v9.9.9 && "${4##*/}" == 'Codex Quota-arm64.zip' ]] || exit 94
                [[ ! "$4" -ef 'outputs/Codex Quota-arm64.zip' ]] || exit 95
                python3 -B -c 'import os, sys; sys.exit(bool(os.stat(sys.argv[1]).st_mode & 0o222))' "$4"
                [[ "$(cat "$4")" == candidate && "$7" == --title && "$8" == "Test release" ]] || exit 96 ;;
            *) exit 92 ;;
        esac ;;
    build_app.sh) mkdir -p outputs; echo candidate > 'outputs/Codex Quota-arm64.zip' ;;
    unzip|codesign) ;;
    ditto) mkdir -p "$4/Codex Quota.app" ;;
    plutil) if [[ "$2" == CFBundleVersion ]]; then echo 42; else echo 9.9.9; fi ;;
    file) echo arm64 ;;
    *) exit 93 ;;
esac
"""

GATE = """
from pathlib import Path
import hashlib, json, os, sys

args = dict(zip(sys.argv[1::2], sys.argv[2::2]))
archive = Path(args['--archive'])
assert archive.read_text().strip() == 'candidate'
assert Path(args['--app']).is_dir() and args['--report']
assert (args['--version'], args['--build'], args['--commit']) == ('9.9.9', '42', os.environ['COMMIT'])
mode = os.environ['MODE']
report = dict(status='PASS', archive_sha256=hashlib.sha256(archive.read_bytes()).hexdigest(),
              version=args['--version'], build=args['--build'], commit=args['--commit'])
if mode == 'bad-report':
    report['status'] = 'FAIL'
if mode == 'wrong-build':
    report['build'] = '41'
if mode == 'wrong-digest':
    report['archive_sha256'] = '0' * 64
if mode == 'stale-report':
    Path('outputs/release-performance-v9.9.9.json').write_text(json.dumps(report))
else:
    Path(args['--report']).write_text(json.dumps(report))
if mode in ('swap', 'swap-copy'):
    if mode == 'swap-copy':
        archive = Path(args['--app']).parent / archive.name
    replacement = archive.with_suffix('.other')
    replacement.write_text('replaced')
    replacement.replace(archive)
with open(os.environ['EVENTS'], 'a') as events:
    print('gate', mode, file=events)
sys.exit(47 if mode == 'fail' else 0)
"""


class ReleaseFlowTests(unittest.TestCase):
    def run_release(self, mode):
        with tempfile.TemporaryDirectory(prefix="release flow ") as temp:
            root = Path(temp)
            scripts = root / "apps/codex-quota/Scripts"
            scripts.mkdir(parents=True)
            tests = scripts.parent / "Tests"
            tests.mkdir()
            (tests / "test_release_flow.py").touch()
            if mode == "broken-tests":
                (tests / "test_release_broken.py").write_text('raise ValueError("broken test")')
            entry = scripts / ENTRY_POINT.name
            shutil.copyfile(ENTRY_POINT, entry)
            (scripts / "version.env").write_text("APP_VERSION=9.9.9\nBUILD_NUMBER=42\n")
            if mode != "missing":
                (scripts / "check_release_performance.py").write_text(GATE)
            (scripts / "check_update_chain.py").write_text(
                'import os\nwith open(os.environ["EVENTS"], "a") as f: print("verify update", file=f)\n'
                'raise SystemExit(48 if os.environ["MODE"] == "chain-fail" else 0)'
            )
            notes = root / "docs/releases/v9.9.9.md"
            notes.parent.mkdir(parents=True)
            notes.write_text("# Test release\n\nUpdate notes")

            # Deliberately do not inherit PATH, HOME, credentials or any release flags.
            tools = root / "bin"
            tools.mkdir()
            for name in "dirname mktemp grep cat rm mkdir shasum awk cp chmod".split():
                (tools / name).symlink_to(shutil.which(name))
            (tools / "python3").symlink_to(sys.executable)
            stub = tools / "stub"
            stub.write_text(STUB)
            stub.chmod(0o700)
            for name in "git gh unzip codesign ditto plutil file".split():
                (tools / name).symlink_to(stub)
            (scripts / "build_app.sh").symlink_to(stub)
            events = root / "events"
            events.touch()
            result = subprocess.run(
                ["/bin/bash", str(entry)], cwd=root, capture_output=True, text=True, timeout=15,
                env=dict(PATH=str(tools), HOME=temp, TMPDIR=temp, MODE=mode,
                         EVENTS=str(events), COMMIT="a" * 40),
            )
            if mode == "broken-tests":
                self.assertFalse((root / "outputs").exists())
            report = root / "outputs/release-performance-v9.9.9.json"
            if mode in ("pass", "fail"):
                self.assertTrue(report.is_file(), result.stderr)
                self.assertIn(report.read_text(), result.stdout)
            return result.returncode, events.read_text().splitlines(), result.stdout + result.stderr

    def test_failed_tests_block_build_and_release(self):
        status, events, output = self.run_release("broken-tests")
        self.assertNotEqual(status, 0, events)
        self.assertIn("broken test", output)
        self.assertEqual(events, [], output)

    def test_failed_gate_blocks_tag_push_and_release(self):
        status, events, output = self.run_release("fail")
        self.assertNotEqual(status, 0, events)
        self.assertEqual(events, ["gate fail"], output)

    def test_missing_gate_blocks_tag_push_and_release(self):
        status, events, output = self.run_release("missing")
        self.assertNotEqual(status, 0, events)
        self.assertEqual(events, [], output)

    def test_replaced_archive_or_invalid_report_blocks_release_even_on_zero_exit(self):
        for mode in ("swap", "swap-copy", "bad-report", "wrong-build", "wrong-digest", "stale-report"):
            with self.subTest(mode=mode):
                status, events, output = self.run_release(mode)
                self.assertNotEqual(status, 0, events)
                self.assertEqual(events, ["gate " + mode], output)

    def test_update_check_failure_is_propagated(self):
        status, events, output = self.run_release("chain-fail")
        self.assertEqual(status, 48, output)
        self.assertEqual(events[-2:], ["gh release create", "verify update"], output)

    def test_passed_gate_publishes_only_the_verified_copy(self):
        status, events, output = self.run_release("pass")
        self.assertEqual(events, [
            "gate pass", "git tag", "git push", "gh release create", "verify update"
        ], output)
        self.assertEqual(status, 0, output)


if __name__ == "__main__":
    unittest.main()
