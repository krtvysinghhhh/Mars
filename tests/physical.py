"""Deterministic libproc accounting tests, without touching a physical device."""
import io
import json
import sys
import unittest
from contextlib import redirect_stderr
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
from physical import LIMIT, Record, Tree, Usage, memory, options


class Source:
    def __init__(self):
        self.rows = {i: Usage(i, i * 1000, i * 2500, i * 3000, i * .1) for i in range(1, 8)}
        self.descendants = {1: [2, 3], 3: [4], 5: [6]}

    def usage(self, pid):
        if pid not in self.rows:
            raise ProcessLookupError()
        return self.rows[pid]

    def children(self, pid):
        return self.descendants.get(pid, [])


class Accounting(unittest.TestCase):
    def test_scope_coincident_charges_and_rss(self):
        source = Source()
        tree = Tree(source, 1, 5)
        first = tree.sample(0)
        self.assertEqual(first["app"], 1000)
        self.assertEqual(first["app_rss"], 3000)
        self.assertEqual(first["client"], 10000)
        self.assertEqual(first["helper_count"], 3)
        self.assertEqual(first["server"], 11000)
        self.assertEqual(first["total"], 21000)
        self.assertIsNone(first["cpu_percent"])
        source.rows[1] = Usage(1, 5000, 9000, 12000, 1.6)
        source.descendants[1] = []
        second = tree.sample(1)
        self.assertEqual(second["cpu_percent"], 150)
        self.assertEqual(second["helper_count"], 0)
        self.assertEqual(second["total"], 16000)
        report = Record(io.StringIO())
        report.add(0, first)
        report.add(1, second)
        stats = report.summary()
        self.assertEqual(stats["phases"]["launch"]["client"]["peak"], 10000)
        self.assertEqual(stats["phases"]["launch"]["total"]["peak"], 21000)
        self.assertEqual(stats["lifetime_app_peak"], 9000)

    def test_pid_reuse_overlap_and_disappearance(self):
        source = Source()
        tree = Tree(source, 1, 5)
        tree.sample(0)
        del source.rows[2]
        partial = tree.sample(.5)
        self.assertTrue(partial["incomplete"])
        self.assertNotIn("client", partial)
        self.assertNotIn("total", partial)
        source.rows[5] = source.rows[6]
        with self.assertRaises(RuntimeError):
            tree.sample(1)
        with self.assertRaises(RuntimeError):
            Tree(Source(), 1, 3).sample(0)
        with self.assertRaises(ProcessLookupError):
            Tree(source, 2).sample(0)

    def test_counter_limits(self):
        self.assertIsNone(memory([]))
        data = memory([LIMIT - 1, LIMIT + 1, LIMIT])
        self.assertEqual(data["median"], LIMIT)
        self.assertEqual(data["peak_MiB"], 95.367)
        self.assertEqual(data["over_100_MB"], 1)

    def test_timestamps_and_failed_phases(self):
        output = io.StringIO()
        record = Record(output)
        record.add(0, {"event": "begin", "phase": "ocr", "thermal": 0})
        record.add(.03, Tree(Source(), 1).sample(.03))
        record.add(.5, {"event": "heartbeat", "phase": "ocr", "thermal": 1, "metrics": {"actor_gap_ms": 507}})
        record.add(.51, {"event": "failed", "phase": "ocr", "thermal": 1})
        self.assertEqual(record.summary()["failed_phases"], ["ocr"])
        self.assertEqual(record.summary()["max_actor_gap_ms"], 507)
        self.assertEqual(record.summary()["thermal_values"], [0, 1])
        self.assertEqual(json.loads(output.getvalue().splitlines()[1])["phase"], "ocr")
        self.assertNotIn("server", record.summary()["phases"]["ocr"])

    def test_invalid_modes_and_unqualified_soak(self):
        for extra in (["--seconds", "3600"], ["--server-pid", "0"], ["--seconds", "-1"],
                      ["--bonsai-port", "80"], ["--pid", "5"], ["--interval-ms", "1"],
                      ["--pid", "3", "--phase", "agent", "--seconds", "10", "--fixtures"]):
            with redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
                options(["--out", "unused", *extra])
        args = options(["--out", "unused", "--seconds", "3600", "--fixtures",
                        "--bonsai-port", "18091", "--model", "bonsai-9b", "--server-pid", "12"])
        self.assertEqual(args.seconds, 3600)


if __name__ == "__main__":
    unittest.main()
