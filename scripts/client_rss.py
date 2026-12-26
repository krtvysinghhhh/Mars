"""Observe a running Mars process tree. Never collect argv or write process names."""
import argparse
from collections import defaultdict
import json
import os
import platform
import subprocess
import time

LIMIT = 100_000_000


def tree_sample(lines, root):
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
    helpers = worker = count = 0
    while pending:
        pid, inference = pending.pop()
        if pid in seen:
            raise RuntimeError("Inconsistent process tree")
        seen.add(pid)
        size, name = entries[pid]
        inference = inference or name in ("llama-cli", "llama-server")
        if inference:
            worker += size
        elif pid != root:
            helpers += size
            count += 1
        pending.extend((child, inference) for child in children[pid])
    return entries[root][0], helpers, worker, count


def snapshot(lines, root):
    app, helpers, worker, _ = tree_sample(lines, root)
    return app + helpers, worker


def tree_report(samples):
    result = summarize([(app + helpers, worker) for app, helpers, worker, _ in samples])
    result.update(app_peak_rss_bytes=max(s[0] for s in samples),
                  helpers_peak_rss_bytes=max(s[1] for s in samples),
                  peak_helper_count=max(s[3] for s in samples),
                  final_helper_count=samples[-1][3],
                  final_worker_rss_bytes=samples[-1][2])
    return result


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
        samples.append(tree_sample(lines, args.pid))
        time.sleep(0.1)
    result = tree_report(samples)
    result.update(os=platform.system(), arch=platform.machine(),
                  elapsed_seconds=round(time.monotonic()-start, 3))
    print(json.dumps(result, indent=2))
    return 1 if result["exceeded"] else 0


if __name__ == "__main__":
    raise SystemExit(main())
