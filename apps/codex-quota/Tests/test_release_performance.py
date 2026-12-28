"""Gate mutation tests. Never call GitHub or launch the product."""

from copy import deepcopy
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Scripts"))
import check_release_performance as gate


class PerformanceGateTests(unittest.TestCase):
    def setUp(self):
        self.valid = dict(power="AC Power", fixture_bytes=16777950, warm_ms=120, cold_ms=500,
                          warm_scan_ms=12, ui_cycle_ms=[2400, 2100], append_ms=[12, 11, 15],
                          scan_ticks=4, quota_ticks=4, helper_ticks=38, metrics={})
        for i, (role, limits) in enumerate(gate.BUDGETS.items()):
            row = dict.fromkeys([*gate.COMMON, *limits], 0)
            row.update(seconds=72.01, samples=73, pid=100 + i, forks_per_sec=0,
                       rss_median_bytes=20_000_000, rss_peak_bytes=35_000_000,
                       footprint_median_bytes=10_000_000, footprint_peak_bytes=20_000_000)
            self.valid["metrics"][role] = row

    def reject(self, report):
        with self.assertRaises((RuntimeError, KeyError)):
            gate.assess(report, self.valid)

    def test_complete_measurement_and_realistic_noise(self):
        candidate = deepcopy(self.valid)
        candidate["metrics"]["codex"]["disk_write_bytes"] = 15_000_000
        gate.assess(candidate, self.valid)
        self.assertEqual(candidate["baseline_changes"]["codex"]["disk_write_bytes"], 15_000_000)

    def test_bootstrap_cli_uses_all_previous_measurements(self):
        import statistics
        previous = json.loads(gate.BASELINE.read_text())
        rows = previous["codex_rate_samples"]
        self.assertEqual(len(rows), 4)
        self.assertTrue(all(row["seconds"] >= gate.SECONDS for row in rows))
        for key in ("cpu_pct", "power_mw", "wakeups_per_sec"):
            self.assertAlmostEqual(previous["metrics"]["codex"][key],
                                   statistics.median(row[key] for row in rows), delta=1e-5)
        candidate = deepcopy(self.valid)
        candidate["metrics"]["codex"]["wakeups_per_sec"] = 5
        self.reject(candidate)

    def test_each_limit_blocks_at_boundary(self):
        for role, limits in gate.BUDGETS.items():
            for key, value in {**gate.COMMON, **limits}.items():
                with self.subTest(role=role, field=key):
                    candidate = deepcopy(self.valid)
                    candidate["metrics"][role][key] = value
                    self.reject(candidate)

    def test_missing_or_invalid_counters(self):
        for role, row in self.valid["metrics"].items():
            candidate = deepcopy(self.valid)
            del candidate["metrics"][role]
            self.reject(candidate)
            for key in row:
                for value in (None, float("nan"), -1):
                    with self.subTest(role=role, field=key, value=value):
                        candidate = deepcopy(self.valid)
                        candidate["metrics"][role][key] = value
                        self.reject(candidate)

    def test_insufficient_or_excessive_activity(self):
        for key, wrong in (("power", "Battery Power"), ("ui_cycle_ms", [2200]),
                           ("warm_scan_ms", 450), ("append_ms", [12, 13, 600]),
                           ("scan_ticks", 5), ("quota_ticks", 3), ("helper_ticks", 45)):
            self.reject({**self.valid, key: wrong})
        for key, value in (("seconds", 59), ("samples", 40), ("cpu_pct", 1.5), ("power_mw", 30)):
            candidate = deepcopy(self.valid)
            candidate["metrics"]["app"][key] = value
            self.reject(candidate)

    @patch.object(gate, "latest_release", return_value=("v2.0.0", "sha256:" + "a" * 64))
    def test_last_passing_package_is_mandatory(self, _latest):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory)
            with self.assertRaises(FileNotFoundError):
                gate.baseline(output, "2.0.1")
            path = output / "release-performance-v2.0.0.json"
            valid = dict(version="2.0.0", status="PASS", archive_sha256="a" * 64)
            path.write_text(json.dumps(valid))
            self.assertEqual(gate.baseline(output, "2.0.1"), valid)
            for changes in (dict(version="1.9.9"), dict(status="FAIL"), dict(archive_sha256="b" * 64)):
                path.write_text(json.dumps({**valid, **changes}))
                with self.assertRaises(RuntimeError):
                    gate.baseline(output, "2.0.1")


if __name__ == "__main__":
    unittest.main()
