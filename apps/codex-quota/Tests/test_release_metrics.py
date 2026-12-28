"""Run with python3 -B Tests/test_release_metrics.py on the Mac performing the release."""

import ctypes
import os
from pathlib import Path
import subprocess
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Scripts"))
import release_metrics as metrics


class CounterTests(unittest.TestCase):
    def test_v6_layout_and_units(self):
        self.assertEqual(ctypes.sizeof(metrics._Usage), 464)
        self.assertEqual(metrics._Usage.energy_nj.offset, 336)
        rows = [metrics._Usage(resident_size=rss, phys_footprint=foot)
                for rss, foot in [(100, 90), (350, 120), (120, 92)]]
        rows[0].energy_nj = 100_000_000
        rows[-1].energy_nj = 103_000_000
        rows[-1].user_time = round(0.5 / metrics._TICK)
        rows[-1].system_time = round(0.25 / metrics._TICK)
        rows[-1].child_user_time = round(0.125 / metrics._TICK)
        rows[-1].interrupt_wkups = 10
        rows[-1].pkg_idle_wkups = 2
        rows[0].logical_writes, rows[-1].logical_writes = 200, 355
        rows[-1].diskio_bytesread, rows[-1].diskio_byteswritten = 220, 1550
        result = metrics._summary(123, rows, 2.0, 3)
        self.assertAlmostEqual(result["cpu_pct"], 37.5)
        self.assertAlmostEqual(result["child_cpu_pct"], 6.25)
        self.assertEqual(result["power_mw"], 1.5)
        self.assertEqual(result["wakeups_per_sec"], 5)
        self.assertEqual(result["idle_wakeups_per_sec"], 1)
        self.assertEqual(result["logical_write_bytes"], 155)
        self.assertEqual(result["disk_read_bytes"], 220)
        self.assertEqual(result["disk_write_bytes"], 1550)
        self.assertEqual(result["forks_per_sec"], 1.5)
        self.assertEqual(result["rss_median_bytes"], 120)
        self.assertEqual(result["rss_peak_bytes"], 350)
        self.assertEqual(result["footprint_median_bytes"], 92)
        self.assertEqual(result["footprint_peak_bytes"], 120)

    def test_missing_energy_is_not_idle(self):
        rows = [metrics._Usage(), metrics._Usage()]
        with self.assertRaisesRegex(RuntimeError, "Missing CPU energy"):
            metrics._summary(123, rows, 1, 0)
        rows[0].energy_nj = rows[1].energy_nj = 200
        self.assertEqual(metrics._summary(123, rows, 1, 0)["power_mw"], 0)

    def test_no_partial_sample_or_duplicate_pid(self):
        for pids in ({}, {"app": 2, "helper": 3, "codex": 2},
                     {"app": -1, "helper": 2, "codex": 3}):
            with self.assertRaises(RuntimeError):
                metrics.sample(pids)

    def test_reused_pid_or_counter_reset_invalidates_window(self):
        pid = os.getpid()
        previous = metrics._read(pid, None)
        previous.proc_start_abstime += 1
        with self.assertRaisesRegex(RuntimeError, "changed"):
            metrics._read(pid, previous)
        previous = metrics._read(pid, None)
        previous.energy_nj = 2**64 - 1
        with self.assertRaisesRegex(RuntimeError, "counter reset"):
            metrics._read(pid, previous)


class MonitorTests(unittest.TestCase):
    def launch(self, script):
        process = subprocess.Popen([sys.executable, "-B", "-c",
                                    "import subprocess,time; print('ready',flush=True); " + script],
                                   stdout=subprocess.PIPE, text=True)
        self.addCleanup(process.stdout.close)
        self.addCleanup(process.wait)
        self.addCleanup(process.terminate)
        self.assertEqual(process.stdout.readline().strip(), "ready")
        return process.pid

    def setUp(self):
        self.pids = {"app": os.getpid(), "helper": self.launch("time.sleep(10)")}

    def test_live_child_fork_is_counted_without_inspecting_arguments(self):
        child = self.launch("time.sleep(0.2); subprocess.run(['/usr/bin/true']); time.sleep(10)")
        self.pids["codex"] = child
        self.assertIn(child, metrics.children(self.pids["app"]))
        self.assertTrue(os.path.isabs(metrics.path_for(child)))
        sample = metrics.sample(self.pids, seconds=1)
        self.assertEqual(set(sample), set(self.pids))
        self.assertGreaterEqual(sample["codex"]["fork_count"], 1)
        for name, pid in self.pids.items():
            self.assertEqual(sample[name]["pid"], pid)
            self.assertEqual(sample[name]["samples"], 2)
            self.assertGreater(sample[name]["rss_peak_bytes"], 0)
            self.assertGreaterEqual(sample[name]["seconds"], 1)

    def test_exit_invalidates_window(self):
        self.pids["codex"] = self.launch("time.sleep(0.1)")
        with self.assertRaises(RuntimeError):
            metrics.sample(self.pids, seconds=1)

    def test_wrong_parent_invalidates_window(self):
        self.pids["codex"] = self.launch("time.sleep(10)")
        self.pids["app"], self.pids["helper"] = self.pids["helper"], self.pids["app"]
        with self.assertRaisesRegex(RuntimeError, "direct child"):
            metrics.sample(self.pids, seconds=1)

    def test_sleep_and_long_sampling_delay_invalidate_window(self):
        self.pids["codex"] = self.launch("time.sleep(10)")
        ticks = round(2 / metrics._TICK)
        for jump in (0, ticks):
            with patch.object(metrics._lib, "mach_absolute_time", side_effect=[1, 1 + jump]), \
                 patch.object(metrics._lib, "mach_continuous_time", side_effect=[1, 1 + ticks]):
                with self.assertRaisesRegex(RuntimeError, "interrupted"):
                    metrics.sample(self.pids, seconds=1)


if __name__ == "__main__":
    unittest.main()
