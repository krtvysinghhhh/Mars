"""Regeneration must never manufacture fresh live provider evidence."""

import json
import shutil
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
import generate_provider_reports as reports


class ProviderReports(unittest.TestCase):
    def test_preserve_evidence_and_reject_substituted_route(self):
        with tempfile.TemporaryDirectory() as temp:
            self.addCleanup(setattr, reports, "ROOT", reports.ROOT)
            reports.ROOT = Path(temp)
            folder = reports.ROOT / "reports"
            folder.mkdir()
            live = folder / "cloud-provider-live-verification.json"
            for name in (live.name, "cloud-provider-inventory.csv"):
                shutil.copyfile(ROOT / "reports" / name, folder / name)
            original = live.read_bytes()
            manifest = json.loads(
                (ROOT / "reports/cloud-provider-capabilities.json").read_text()
            )["providers"]
            reports.generate(manifest)
            self.assertEqual(live.read_bytes(), original)
            reports.check_consistency(manifest)
            evidence = json.loads(original)
            evidence["entries"][0]["provider_id"] = "missing-route"
            live.write_text(json.dumps(evidence))
            with self.assertRaisesRegex(SystemExit, "live evidence"):
                reports.check_consistency(manifest)


if __name__ == "__main__":
    unittest.main()
