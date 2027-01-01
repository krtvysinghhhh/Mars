"""Peak RSS of individual CLI children on Linux and macOS. Run after release build."""

import json
import platform
import sqlite3
import subprocess
import sys
import tempfile
from pathlib import Path

if sys.platform not in ("linux", "darwin"):
    raise SystemExit("Unsupported wait4 RSS unit")
binary = str(Path("target/release/mars-core").resolve())


def measure(db, *operation):
    argv = [binary, "db", str(db), "p", *operation]
    value = subprocess.check_output([launcher, *argv], env={}, timeout=60)
    return int(value) * (1024 if sys.platform == "linux" else 1)


with tempfile.TemporaryDirectory() as directory:
    launcher = Path(directory) / "peak"
    subprocess.run(
        ["cc", "-O2", "-Wall", "-Werror", "scripts/peak.c", "-o", launcher], check=True
    )
    db = Path(directory) / "fixture.db"
    transcript = Path(directory) / "export.jsonl"
    con = sqlite3.connect(db)
    con.executescript(Path("src/001.sql").read_text())
    with con:
        con.execute("INSERT INTO project VALUES ('p','demo')")
        con.execute("INSERT INTO session(id,project_id,title) VALUES ('s','p','demo')")
        con.executemany(
            "INSERT INTO message(session_id,role,body) VALUES('s','user',?)",
            ((f"item{i} group{i % 1000} " + "sample " * 30,) for i in range(100000)),
        )
    con.close()
    peaks = dict(
        migration_search=measure(db, "find", "group50"),
        search=measure(db, "find", "group12"),
        page=measure(db, "history", "s"),
        export=measure(db, "export", "s", str(transcript)),
    )
    with transcript.open("rb") as stream:
        assert json.loads(next(stream))["format"] == "mars.chat.v1"
        for index in range(100000):
            assert json.loads(next(stream))["id"] == index + 1
        assert json.loads(next(stream)) == {"messages": 100000}
        assert not stream.read(1)
    print(
        json.dumps(
            dict(
                os=platform.system(),
                arch=platform.machine(),
                rows=100000,
                transcript_bytes=transcript.stat().st_size,
                peak_rss_bytes=peaks,
            ),
            indent=2,
        )
    )
    if max(peaks.values()) > 100_000_000:
        raise SystemExit("CLI child exceeded 100 MB")
