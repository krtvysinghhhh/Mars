"""Time complete release CLI searches through migration and steady-state reads."""

import json
import platform
import sqlite3
import subprocess
import tempfile
import time
from pathlib import Path

with tempfile.TemporaryDirectory() as folder:
    db = Path(folder) / "history.sqlite"
    conn = sqlite3.connect(db)
    conn.executescript(Path("src/001.sql").read_text())
    with conn:
        conn.execute("INSERT INTO project VALUES ('p','demo')")
        conn.execute("INSERT INTO session(id,project_id,title) VALUES ('s','p','demo')")
        conn.executemany(
            "INSERT INTO message(session_id,role,body) VALUES('s','user',?)",
            ((f"item{i} group{i % 1000} " + "sample " * 30,) for i in range(100000)),
        )
    conn.close()
    samples = []
    for index in range(31):
        start = time.perf_counter_ns()
        rows = json.loads(
            subprocess.check_output(
                ["target/release/mars-core", "db", db, "p", "find", f"group{index}"],
                timeout=30,
            )
        )
        samples.append((time.perf_counter_ns() - start) / 1e6)
        if len(rows) != 50 or any(
            row[1] != "s" or row[2].split()[1] != f"group{index}" for row in rows
        ):
            raise RuntimeError("Incorrect results")
    conn = sqlite3.connect(db)
    if conn.execute("PRAGMA integrity_check").fetchall() != [("ok",)]:
        raise RuntimeError("Integrity check failed")
    version = conn.execute("PRAGMA user_version").fetchone()[0]
    conn.close()
    warm = sorted(samples[1:])
    print(
        json.dumps(
            dict(
                os=platform.system(),
                arch=platform.machine(),
                version=version,
                rows=100000,
                unit="ms",
                migration_and_first_query=samples[0],
                p50=(warm[14] + warm[15]) / 2,
                p95=warm[28],
                maximum=warm[-1],
                samples=samples[1:],
            ),
            indent=2,
        )
    )
