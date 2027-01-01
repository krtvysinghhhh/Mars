"""Linux-only sampled RSS for a controlled local GGUF run. No prompt or output logging."""

import hashlib
import json
import platform
import re
import subprocess
import sys
import tempfile
import time
from pathlib import Path

binary = Path("target/release/mars-core")
engine, model = map(Path, sys.argv[1:3])
assert sys.platform == "linux"


def rss(pid):
    try:
        return int(Path(f"/proc/{pid}/statm").read_text().split()[1]) * page_size
    except (OSError, IndexError):
        return 0


def run(prompt):
    with tempfile.TemporaryFile() as logs:
        start = time.monotonic()
        p = subprocess.Popen(
            [binary, "gguf", engine, model, prompt],
            stdout=subprocess.DEVNULL,
            stderr=logs,
        )
        client = worker = total = 0
        while p.poll() is None:
            children = []
            for stat in Path("/proc").glob("[0-9]*/stat"):
                try:
                    if stat.read_text().rsplit(")", 1)[1].split()[1] == str(p.pid):
                        children.append(stat.parent.name)
                except (OSError, IndexError):
                    continue
            a = rss(p.pid)
            b = sum(rss(pid) for pid in children)
            client, worker, total = max(client, a), max(worker, b), max(total, a + b)
            time.sleep(0.002)
        if p.wait():
            raise RuntimeError("Worker failure")
        wall = round((time.monotonic() - start) * 1000, 2)
        logs.seek(0)
        text = logs.read().decode(errors="replace")
        metrics = [
            line.strip()
            for line in text.splitlines()
            if re.match(
                r"^llama_perf_context_print:\s+(load time|prompt eval time|eval time)",
                line,
            )
        ]
        if not client or not worker or len(metrics) != 3:
            raise RuntimeError("Incomplete sample")
        return dict(
            wall_ms=wall,
            client_bytes=client,
            worker_bytes=worker,
            combined_bytes=total,
            timing=metrics,
        )


import os

page_size = os.sysconf("SC_PAGE_SIZE")
with tempfile.TemporaryDirectory() as tmp:
    prompt = Path(tmp) / "prompt"
    prompt.write_text("Once upon a time\n")
    with model.open("rb") as f:
        digest = hashlib.file_digest(f, "sha256").hexdigest()
    print(
        json.dumps(
            dict(
                platform=platform.machine(),
                model_sha256=digest,
                model_bytes=model.stat().st_size,
                runs=[run(prompt) for _ in range(3)],
            ),
            indent=2,
        )
    )
