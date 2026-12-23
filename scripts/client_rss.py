"""Observe a running Mars process tree. Never collect argv or write process names."""
import argparse
from collections import defaultdict
import json
import os
import platform
import subprocess
import time

LIMIT = 100_000_000


def snapshot(lines, root):
    children = defaultdict(list)
    entries = {}
    for line in lines:
        fields = line.split(None, 3)
        if len(fields) < 4:
            continue
        pid, parent, kib = map(int, fields[:3])
        entries[pid] = (kib * 1024, os.path.basename(fields[3]))
        children[parent].append(pid)
    if root not in entries or entries[root][1] != "Mars" or entries[root][0] <= 0:
        raise RuntimeError("Mars PID unavailable. Discard this run.")
    pending = [(root, False)]
    seen = set()
    client = worker = 0
    while pending:
        pid, inference = pending.pop()
        if pid in seen:
            raise RuntimeError("Inconsistent process tree")
        seen.add(pid)
        size, name = entries[pid]
        inference = inference or name == "llama-cli"
        if inference:
            worker += size
        else:
            client += size
        pending.extend((child, inference) for child in children[pid])
    return client, worker


def summarize(samples):
    if not samples:
        raise ValueError("Missing samples")
    client = max(c for c, _ in samples)
    return dict(samples=len(samples), client_peak_bytes=client,
                worker_peak_bytes=max(w for _, w in samples),
                combined_peak_bytes=max(c+w for c, w in samples),
                over_limit_samples=sum(c > LIMIT for c, _ in samples),
                client_limit_bytes=LIMIT, exceeded=client > LIMIT)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("pid", type=int)
    parser.add_argument("--seconds", type=int, default=60)
    args = parser.parse_args()
    if args.pid <= 0 or not 1 <= args.seconds <= 3600:
        parser.error("Expected a positive Mars PID and 1–3600 seconds")
    start = time.monotonic()
    samples = []
    while time.monotonic() - start < args.seconds:
        lines = subprocess.check_output(["/bin/ps", "-axww", "-o", "pid=,ppid=,rss=,comm="],
                                        timeout=5, errors="replace").splitlines()
        samples.append(snapshot(lines, args.pid))
        time.sleep(0.1)
    result = summarize(samples)
    result.update(os=platform.system(), arch=platform.machine(),
                  elapsed_seconds=round(time.monotonic()-start, 3))
    print(json.dumps(result, indent=2))
    return 1 if result["exceeded"] else 0


if __name__ == "__main__":
    raise SystemExit(main())
