"""RSS accounting and evidence boundaries."""
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
from client_rss import LIMIT, snapshot, summarize


class Accounting(unittest.TestCase):
    def test_descendants_only(self):
        samples = ["2 1 10 /Applications/Mars Dev.app/Contents/MacOS/Mars",
                   "5 3 8 helper", "4 2 2 mars-core", "3 2 30 /opt/local/llama-cli",
                   "7 1 99 llama-cli", "8 4 4 unknown"]
        self.assertEqual(snapshot(samples, 2), (16*1024, 38*1024))
        with self.assertRaises(RuntimeError):
            snapshot(samples, 4)
        with self.assertRaises(RuntimeError):
            snapshot(samples, 9)

    def test_coincident_peaks_and_limit(self):
        result = summarize([(LIMIT, 0), (1, 2*LIMIT)])
        self.assertEqual(result["combined_peak_bytes"], 2*LIMIT + 1)
        self.assertFalse(result["exceeded"])
        self.assertTrue(summarize([(LIMIT + 1, 0)])["exceeded"])
        with self.assertRaises(ValueError):
            summarize([])


if __name__ == "__main__":
    unittest.main()
