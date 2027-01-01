"""Encrypted release helper benchmark on disposable data with a random pipe key."""

import json
import os
import platform
import sqlite3
import statistics
import subprocess
import sys
import tempfile
import time
from pathlib import Path

binary = Path("target/release/mars-core").resolve()
if sys.platform not in ("linux", "darwin"):
    raise SystemExit("Unknown RSS units")
key = os.urandom(32)
measurements = {}


def measure(name, *args):
    start = time.perf_counter_ns()
    rss = subprocess.check_output(
        [launcher, binary, "--vault", *args], input=key, timeout=180, env={}
    )
    elapsed = (time.perf_counter_ns() - start) / 1e6
    peak = int(rss) * (1024 if sys.platform == "linux" else 1)
    measurements.setdefault(name, []).append((elapsed, peak))


with tempfile.TemporaryDirectory() as folder:
    root = Path(folder).resolve()
    launcher = root / "peak"
    subprocess.run(
        ["cc", "-O2", "-Wall", "-Werror", "scripts/peak.c", "-o", launcher], check=True
    )
    original, vault, backup, recovered = [
        root / f for f in ("original", "vault", "backup", "restored")
    ]
    conn = sqlite3.connect(original)
    for n in range(1, 5):
        conn.executescript(Path(f"src/{n:03}.sql").read_text())
    with conn:
        conn.execute("INSERT INTO project VALUES ('p','demo')")
        conn.execute("INSERT INTO session(id,project_id,title) VALUES ('s','p','demo')")
        conn.executemany(
            "INSERT INTO message(session_id,role,body) VALUES('s','user',?)",
            ((f"item{i} group{i % 1000} " + "sample " * 30,) for i in range(100000)),
        )
    conn.close()
    measure("migration", "migrate", original, vault)
    for i in range(30):
        measure("search", "db", vault, "p", "find", f"group{i}")
        measure("history", "db", vault, "p", "history", "s")
    measure("backup", "backup", vault, backup)
    measure("restore", "restore", backup, recovered)
    measure("verify", "verify", recovered)
    for db in (vault, recovered):
        rows = json.loads(
            subprocess.check_output(
                [binary, "--vault", "db", db, "p", "find", "group12"],
                input=key,
                timeout=30,
            )
        )
        if len(rows) != 50 or any(row[2].split()[1] != "group12" for row in rows):
            raise RuntimeError("Incorrect restored search results")
    results = {}
    for name, samples in measurements.items():
        times, rss = zip(*samples)
        results[name] = dict(
            runs=len(samples),
            peak_rss_bytes=max(rss),
            median_ms=round(statistics.median(times), 3),
            maximum_ms=round(max(times), 3),
        )
        if len(times) == 30:
            results[name]["p95_ms"] = round(sorted(times)[28], 3)
    print(
        json.dumps(
            dict(
                os=platform.system(),
                arch=platform.machine(),
                messages=100000,
                vault_bytes=vault.stat().st_size,
                results=results,
            ),
            indent=2,
        )
    )
    if max(x["peak_rss_bytes"] for x in results.values()) > 100_000_000:
        raise SystemExit("CLI child exceeded 100 MB")
