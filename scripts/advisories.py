"""Screen lockfile versions against explicit OSV lists. Not a semver-range audit."""

import hashlib
import json
import sys
import tomllib
import zipfile
from pathlib import Path

archive = Path(sys.argv[1])
locked = tomllib.loads(Path("Cargo.lock").read_text())["package"]
versions = {(dep["name"], dep["version"]) for dep in locked if "source" in dep}
print(
    len(versions),
    "locked dependencies",
    hashlib.sha256(archive.read_bytes()).hexdigest(),
)
hits = set()
with zipfile.ZipFile(archive) as data:
    for item in data.namelist():
        if not item.endswith(".json"):
            continue
        advisory = json.loads(data.read(item))
        if advisory.get("withdrawn"):
            continue
        for entry in advisory.get("affected", []):
            if not isinstance(entry, dict):
                raise SystemExit(f"Malformed advisory entry in {item}")
            pkg = entry.get("package")
            if not isinstance(pkg, dict) or not isinstance(pkg.get("name"), str):
                raise SystemExit(f"Malformed package record in {item}")
            name = pkg["name"]
            for version in entry.get("versions", []):
                if (name, version) in versions:
                    hits.add((name, version, advisory["id"]))
print("Explicit matches", sorted(hits))
sys.exit(bool(hits))
