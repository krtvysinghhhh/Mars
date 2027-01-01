#!/usr/bin/env python3
"""Single-source-of-truth generator and consistency verifier for Mars cloud provider reports."""

import argparse
import csv
import json
import subprocess
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def load_manifest(core_bin: Path):
    raw = subprocess.check_output([str(core_bin), "providers"], text=True)
    manifest = json.loads(raw)
    ids = [p["id"] for p in manifest]
    if len(ids) != len(set(ids)):
        raise SystemExit("Duplicate provider IDs in mars-core manifest")
    return manifest


def _read_rows(path):
    with path.open(newline="") as source:
        return list(csv.DictReader(source))


def check_consistency(manifest):
    inv_path = ROOT / "reports" / "cloud-provider-inventory.csv"
    inv_rows = _read_rows(inv_path)
    inv_by_id = {r["canonical_provider_id"]: r for r in inv_rows}
    if len(inv_by_id) != len(inv_rows):
        raise SystemExit("Duplicate provider IDs in inventory")
    manifest_ids = {p["id"] for p in manifest}

    missing_in_inv = sorted(manifest_ids - set(inv_by_id))
    if missing_in_inv:
        raise SystemExit(
            f"Manifest providers missing from inventory CSV: {missing_in_inv}"
        )

    caps = json.loads(
        (ROOT / "reports" / "cloud-provider-capabilities.json").read_text()
    )
    if caps.get("total_manifest_providers") != len(manifest):
        raise SystemExit(
            f"Capabilities report count mismatch: {caps.get('total_manifest_providers')} != {len(manifest)}"
        )

    if caps.get("providers") != manifest:
        raise SystemExit("Capabilities differ from the core manifest")

    live = json.loads(
        (ROOT / "reports" / "cloud-provider-live-verification.json").read_text()
    )
    if live.get("total_providers") != len(manifest):
        raise SystemExit(
            f"Live verification report count mismatch: {live.get('total_providers')} != {len(manifest)}"
        )

    evidence = live["entries"]
    if len(evidence) != len(manifest) or {r["provider_id"] for r in evidence} != manifest_ids:
        raise SystemExit("Review live evidence for changed provider IDs")

    parity_rows = _read_rows(ROOT / "reports" / "cloud-provider-parity.csv")
    if len(parity_rows) != len(inv_rows):
        raise SystemExit(
            f"Parity CSV row count mismatch: {len(parity_rows)} != {len(inv_rows)}"
        )

    if {r["canonical_provider_id"] for r in parity_rows} != set(inv_by_id):
        raise SystemExit("Parity provider IDs differ from inventory")

    print(
        f"CONSISTENCY_OK: {len(manifest)} manifest routes, {len(inv_rows)} inventory rows, all reports synchronized."
    )


def _sync_inventory_rows(manifest, inv_rows):
    # Only independent verification can change existing acceptance records.
    existing_ids = {r["canonical_provider_id"] for r in inv_rows}
    for p in manifest:
        pid = p["id"]
        if pid not in existing_ids:
            inv_rows.append(
                {
                    "canonical_provider_id": pid,
                    "provider_name": p["name"],
                    "category": p["category"],
                    "upstream_application": "mars-core",
                    "upstream_source_reference": f"mars-core providers#{pid}",
                    "authentication_methods": p["auth"],
                    "api_protocol": p["protocol"],
                    "regional_endpoints": pid,
                    "subscription_integration": (
                        "yes"
                        if p["category"] in ("regional_variant", "subscription_agent")
                        else "no"
                    ),
                    "model_discovery_method": p["discovery"],
                    "streaming_support": "unknown",
                    "tool_calling": "unknown",
                    "vision_support": "unknown",
                    "reasoning_support": "unknown",
                    "context_metadata": "registry+discovery",
                    "usage_reporting": "unknown",
                    "runtime_dependencies": "unknown",
                    "mars_implementation_status": "unverified",
                    "automated_test_status": "unverified",
                    "live_verification_status": "unverified",
                    "known_limitations": f"Manifest route ({p['category']}, {p['protocol']})",
                }
            )


def _write_csv_reports(inv_path, inv_rows):
    with inv_path.open("w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=list(inv_rows[0].keys()))
        w.writeheader()
        w.writerows(inv_rows)

    with (ROOT / "reports" / "cloud-provider-parity.csv").open("w", newline="") as f:
        w = csv.writer(f)
        w.writerow(
            [
                "canonical_provider_id",
                "provider_name",
                "category",
                "hermes_agent",
                "opencode",
                "t3code",
                "models_dev",
                "mars_status",
                "parity_notes",
            ]
        )
        for r in inv_rows:
            up = r["upstream_application"]
            w.writerow(
                [
                    r["canonical_provider_id"],
                    r["provider_name"],
                    r["category"],
                    "yes" if "hermes-agent" in up else "no",
                    "yes" if "opencode" in up else "no",
                    "yes" if "t3code" in up else "no",
                    "yes" if "models.dev" in up else "no",
                    r["mars_implementation_status"],
                    r["known_limitations"],
                ]
            )


def _write_capabilities(manifest, now):
    (ROOT / "reports" / "cloud-provider-capabilities.json").write_text(
        json.dumps(
            {
                "generated_utc": now,
                "total_manifest_providers": len(manifest),
                "providers": manifest,
            },
            indent=2,
        )
    )


def generate(manifest):
    now = datetime.now(timezone.utc).isoformat()
    inv_path = ROOT / "reports" / "cloud-provider-inventory.csv"
    inv_rows = _read_rows(inv_path)
    _sync_inventory_rows(manifest, inv_rows)
    _write_csv_reports(inv_path, inv_rows)
    _write_capabilities(manifest, now)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument(
        "--core", type=Path, default=ROOT / "target" / "release" / "mars-core"
    )
    ap.add_argument("--check", action="store_true")
    args = ap.parse_args()
    manifest = load_manifest(args.core)
    if args.check:
        check_consistency(manifest)
    else:
        generate(manifest)
        check_consistency(manifest)


if __name__ == "__main__":
    main()
