#!/usr/bin/env python3
"""Measure physical footprint on macOS. No message data, argv or secret collection."""

import argparse
import ctypes as C
import hashlib
import json
import os
import platform
import re
import signal
import subprocess
import sys
import tempfile
import time
from array import array
from collections import defaultdict
from contextlib import contextmanager
from datetime import UTC, datetime
from pathlib import Path
from statistics import median
from typing import NamedTuple

LIMIT = 100_000_000
ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "target" / "physical"
EXTERNAL = (
    "idle",
    "streaming",
    "multimodal",
    "local",
    "switching",
    "agent",
    "mcp",
    "automation",
    "interactive",
)


class Usage(NamedTuple):
    start: int
    footprint: int
    peak: int
    rss: int
    cpu_seconds: float


class Darwin:
    """Read public Darwin libproc counters for explicitly selected trees only."""

    def __init__(self):
        self.lib = C.CDLL("/usr/lib/libproc.dylib", use_errno=True)
        timebase = (C.c_uint32 * 2)()
        if C.CDLL(None).mach_timebase_info(timebase) or not timebase[1]:
            raise RuntimeError("mach timebase unavailable")
        self.seconds = timebase[0] / timebase[1] / 1e9

    def usage(self, pid):
        # Darwin sys/resource.h, rusage_info_v4. First 16 bytes are the UUID.
        words = (C.c_uint64 * 37)()
        if self.lib.proc_pid_rusage(pid, 4, words):
            raise OSError(C.get_errno(), "process unavailable")
        return Usage(
            words[10],
            words[9],
            words[30],
            words[8],
            (words[2] + words[3]) * self.seconds,
        )

    def require(self, pid, expected):
        name = C.create_string_buffer(256)
        if not self.lib.proc_name(pid, name, len(name)) or name.value != expected:
            raise RuntimeError("Expected process not found")

    def children(self, pid):
        ids = (C.c_int * 256)()
        count = self.lib.proc_listchildpids(pid, ids, C.sizeof(ids))
        if not 0 <= count < len(ids):
            raise RuntimeError("Child enumeration failed or exceeded limit")
        return ids[:count]


class Tree:
    def __init__(self, source, root, server=None):
        self.source = source
        self.root = root
        self.server = server
        self.starts = {}
        self.previous = {}

    def sample(self, now):
        """Sample coincident charges only. Discard incomplete helper aggregates."""
        seen, current = set(), {}
        helpers = worker = count = 0
        cpu = 0.0
        missing = False
        # Process independent model first to reject accidental double attribution.
        pending = [(self.root, False)]
        if self.server is not None:
            pending.append((self.server, True))
        while pending:
            pid, model = pending.pop()
            if pid in seen or len(seen) >= 256:
                raise RuntimeError("Unstable, overlapping or excessive process trees")
            seen.add(pid)
            try:
                row = self.source.usage(pid)
                children = self.source.children(pid)
            except ProcessLookupError:
                if pid in (self.root, self.server):
                    raise
                missing = True
                continue
            if (
                pid in (self.root, self.server)
                and self.starts.setdefault(pid, row.start) != row.start
            ):
                raise RuntimeError("PID changed identity")
            if model:
                worker += row.footprint
            elif pid == self.root:
                app = row
            else:
                helpers += row.footprint
                count += 1
            key = (pid, row.start)
            if key in self.previous:
                then, used = self.previous[key]
                if now > then:
                    cpu += max(row.cpu_seconds - used, 0) / (now - then) * 100
            current[key] = now, row.cpu_seconds
            pending.extend((child, model) for child in children)
        data = {
            "app": app.footprint,
            "app_rss": app.rss,
            "app_lifetime_peak": app.peak,
            "helper_count": count,
            "incomplete": missing,
            "cpu_percent": round(cpu, 3) if self.previous else None,
        }
        if not missing:
            data.update(helpers=helpers, client=app.footprint + helpers)
            if self.server is not None:
                data.update(server=worker, total=data["client"] + worker)
        self.previous = current
        return data


def memory(series):
    if not series:
        return None
    peak = max(series)
    return {
        "samples": len(series),
        "first": series[0],
        "median": median(series),
        "last": series[-1],
        "peak": peak,
        "peak_MiB": round(peak / 2**20, 3),
        "over_100_MB": sum(v > LIMIT for v in series),
    }


class Record:
    def __init__(self, stream):
        self.stream = stream
        self.phase = "launch"
        self.series = defaultdict(lambda: defaultdict(lambda: array("Q")))
        self.events = []
        self.incomplete = 0
        self.last = 0
        self.max_gap = 0

    def add(self, elapsed, data):
        if "event" in data:
            self.phase = data["phase"]
            self.events.append(dict(t=round(elapsed, 4), **data))
        else:
            bucket = self.series[self.phase]
            self.max_gap = max(self.max_gap, elapsed - self.last)
            self.last = elapsed
            self.incomplete += int(data["incomplete"])
            for key, value in data.items():
                if key == "cpu_percent" and value is not None:
                    bucket["cpu_milli"].append(round(value * 1000))
                elif key not in ("cpu_percent", "incomplete"):
                    bucket[key].append(value)
        self.stream.write(
            json.dumps(
                {"t": round(elapsed, 4), "phase": self.phase} | data,
                separators=(",", ":"),
            )
            + "\n"
        )

    def summary(self):
        phases = {}
        for name, series in self.series.items():
            cpu = series["cpu_milli"]
            phases[name] = {
                k: memory(v)
                for k, v in series.items()
                if k not in ("cpu_milli", "helper_count", "app_lifetime_peak")
            }
            phases[name].update(
                peak_helpers=max(series["helper_count"]),
                last_helpers=series["helper_count"][-1],
                mean_cpu_pct=round(sum(cpu) / len(cpu) / 1000, 2) if cpu else None,
            )
        events = [e for e in self.events if e["event"] != "heartbeat"]
        gaps = [
            e["metrics"]["actor_gap_ms"]
            for e in self.events
            if e["event"] == "heartbeat"
        ]
        return {
            "phases": phases,
            "markers": events,
            "incomplete_samples": self.incomplete,
            "max_sampling_gap_s": round(self.max_gap, 4),
            "max_actor_gap_ms": round(max(gaps), 2) if gaps else None,
            "thermal_values": sorted({e["thermal"] for e in self.events}),
            "lifetime_app_peak": max(
                (max(s["app_lifetime_peak"]) for s in self.series.values()),
                default=None,
            ),
            "failed_phases": sorted(
                {e["phase"] for e in events if e["event"] == "failed"}
            ),
        }


def system_metadata():
    # Keep host-identifying fields (serial, UUID, account name) out of reports.
    raw = subprocess.check_output(
        ["/usr/sbin/system_profiler", "SPHardwareDataType"],
        text=True,
        stderr=subprocess.DEVNULL,
        timeout=40,
    )
    fields = dict(
        re.findall(
            r"^ +(Model Name|Model Identifier|Chip|Memory): (.+)$", raw, re.MULTILINE
        )
    )
    if fields.get("Chip") != "Apple M2":
        raise RuntimeError("This acceptance harness requires a physical Apple M2")
    fields["os"] = subprocess.check_output(
        ["/usr/bin/sw_vers", "-productVersion"], text=True
    ).strip()
    fields["build"] = subprocess.check_output(
        ["/usr/bin/sw_vers", "-buildVersion"], text=True
    ).strip()
    return fields


@contextmanager
def fixture(enabled):
    if not enabled:
        yield "-"
        return
    sys.path.insert(0, str(ROOT / "tests"))
    from runner_check import Fixture, Thread, ThreadingHTTPServer
    from runner_check import requests as history

    class Quiet(Fixture):
        def log_message(self, *args):
            pass

        def setup(self):
            super().setup()
            self.connection.settimeout(5)

    with ThreadingHTTPServer(("127.0.0.1", 0), Quiet) as server:
        thread = Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            yield str(server.server_port)
        finally:
            server.shutdown()
            thread.join(timeout=5)
            history.clear()


def binaries():
    return {
        name: hashlib.sha256((BUILD / name).read_bytes()).hexdigest()
        for name in ("mars-physical", "mars-core", "mars-extract", "Providers.json")
    }


def _drain_child_events(child, buffer, now, elapsed, last_signal, record):
    chunk = child.stdout.read(65536)
    if not chunk:
        return buffer, last_signal
    buffer += chunk
    while b"\n" in buffer:
        line, buffer = buffer.split(b"\n", 1)
        event = json.loads(line)
        last_signal = now
        record.add(elapsed, event)
    return buffer, last_signal


def observe(source, record, args, command):
    start = time.monotonic()
    wall = time.time()
    child = None
    buffer = b""
    last_signal = start
    with tempfile.TemporaryDirectory(prefix="mars-profile-") as private:
        try:
            if args.pid:
                source.require(args.pid, b"Mars")
                record.phase = args.phase
            else:
                safe = {
                    "PATH": "/usr/bin:/bin",
                    "HOME": private,
                    "CFFIXED_USER_HOME": private,
                    "TMPDIR": private + "/",
                }
                child = subprocess.Popen(
                    command,
                    stdout=subprocess.PIPE,
                    stderr=subprocess.DEVNULL,
                    stdin=subprocess.DEVNULL,
                    env=safe,
                    start_new_session=True,
                )
                os.set_blocking(child.stdout.fileno(), False)
            tree = Tree(source, args.pid or child.pid, args.server_pid)
            while True:
                now = time.monotonic()
                elapsed = now - start
                if abs(time.time() - wall - elapsed) > 3:
                    raise RuntimeError("Sleep or clock change detected")
                if child:
                    done = child.poll() is not None
                    buffer, last_signal = _drain_child_events(
                        child, buffer, now, elapsed, last_signal, record
                    )
                    if done:
                        if (
                            child.returncode
                            or buffer
                            or not record.events
                            or record.events[-1]["event"] != "finished"
                        ):
                            raise RuntimeError(
                                "Incomplete run or unexpected process exit"
                            )
                        break
                    if now - last_signal > 30 or elapsed > args.seconds + 300:
                        raise RuntimeError(
                            "No main actor progress or workload exceeded deadline"
                        )
                elif elapsed >= args.seconds:
                    break
                try:
                    data = tree.sample(now)
                except ProcessLookupError:
                    if child and child.poll() is not None:
                        continue
                    raise
                record.add(elapsed, data)
                time.sleep(max(0, args.interval_ms / 1000 - (time.monotonic() - now)))
            if not record.series:
                raise RuntimeError("No physical samples")
        finally:
            if child:
                if child.poll() is None:
                    os.killpg(child.pid, signal.SIGTERM)
                    try:
                        child.wait(timeout=3)
                    except subprocess.TimeoutExpired:
                        os.killpg(child.pid, signal.SIGKILL)
                        child.wait(timeout=3)
                child.stdout.close()


def options(argv=None):
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--out", type=Path, required=True, help="new report directory")
    ap.add_argument("--seconds", type=int, default=0, help="0 = one cycle, 3600 = soak")
    ap.add_argument("--interval-ms", type=int, default=20)
    ap.add_argument(
        "--fixtures", action="store_true", help="local agent/MCP protocol fixtures"
    )
    ap.add_argument(
        "--offline-bonsai",
        nargs=2,
        type=Path,
        metavar=("ENGINE", "WEIGHTS"),
        help="explicitly trusted patched llama-completion and genuine local Bonsai GGUF",
    )
    ap.add_argument("--bonsai-port", type=int)
    ap.add_argument(
        "--server-pid", type=int, help="already-running verified Bonsai llama-server"
    )
    ap.add_argument("--model", choices=("Ternary-Bonsai-2-9B-PTQ1_0", "bonsai-9b"))
    ap.add_argument(
        "--pid",
        type=int,
        help="observe existing Mars instead of launching isolated profile",
    )
    ap.add_argument("--phase", choices=EXTERNAL)
    args = ap.parse_args(argv)
    if not 0 <= args.seconds <= 3600 or not 10 <= args.interval_ms <= 500:
        ap.error("Use 0–3600 seconds and 10–500 ms sampling")
    if any(not 1 <= p < 2**31 for p in (args.pid, args.server_pid) if p is not None):
        ap.error("Expected a positive process ID")
    if args.bonsai_port is not None and not 1 <= args.bonsai_port <= 65535:
        ap.error("Invalid Bonsai port")
    if args.offline_bonsai:
        engine, weights = args.offline_bonsai
        if (
            args.bonsai_port
            or args.server_pid
            or args.model
            or args.pid
            or not engine.is_absolute()
            or not weights.is_absolute()
            or engine.name != "llama-completion"
            or weights.name != "Ternary-Bonsai-2-9B-PTQ1_0.gguf"
            or not engine.is_file()
            or not weights.is_file()
            or weights.is_symlink()
        ):
            ap.error(
                "Choose a trusted absolute offline engine and the original Bonsai weights only"
            )
    if args.pid:
        if (
            not args.phase
            or not args.seconds
            or args.fixtures
            or args.bonsai_port
            or args.model
        ):
            ap.error(
                "Observer mode takes --pid, --phase, --seconds and optionally --server-pid"
            )
    elif (
        args.phase
        or len({bool(args.bonsai_port), bool(args.model), bool(args.server_pid)}) != 1
    ):
        ap.error("For Bonsai supply --model, --bonsai-port and --server-pid together")
    if (
        not args.pid
        and args.seconds == 3600
        and not (args.fixtures and args.bonsai_port)
        and not args.offline_bonsai
    ):
        ap.error("Select verified Bonsai with --fixtures or the offline subset")
    return args


def main():
    args = options()
    if sys.platform != "darwin" or platform.machine() != "arm64" or os.getenv("CI"):
        raise SystemExit("Requires a physical Apple Silicon Mac outside CI")
    hardware = system_metadata()
    source = Darwin()
    if args.server_pid:
        source.require(args.server_pid, b"llama-server")
    meta = {
        "hardware": hardware,
        "mode": "operator-observed" if args.pid else "optimized-offscreen",
        "checkout": subprocess.check_output(
            ["git", "rev-parse", "HEAD"], cwd=ROOT, text=True
        ).strip(),
        "dirty": bool(
            subprocess.check_output(["git", "status", "--porcelain"], cwd=ROOT)
        ),
        "duration_requested": args.seconds,
        "interval_ms": args.interval_ms,
        "limit_bytes": LIMIT,
        "separate_llama_server": bool(args.server_pid),
        "fixtures": args.fixtures,
        "model": args.model,
        "binaries": None if args.pid else binaries(),
    }
    if args.offline_bonsai:
        meta["mode"] = "optimized-offscreen-offline-subset"
        meta["model"] = "Ternary-Bonsai-2-9B-PTQ1_0"
        meta["backend"] = "CPU, three threads, context 512, output cap 64"
        for name, path in zip(("engine", "weights"), args.offline_bonsai):
            with path.open("rb") as file:
                digest = hashlib.sha256()
                for chunk in iter(lambda: file.read(1024 * 1024), b""):
                    digest.update(chunk)
                meta[name + "_sha256"] = digest.hexdigest()
    args.out.mkdir(mode=0o700, parents=True, exist_ok=False)
    with (args.out / "samples.jsonl").open("x", buffering=1) as stream:
        record = Record(stream)
        failure = None
        meta["started_utc"] = datetime.now(UTC).isoformat()
        try:
            with fixture(args.fixtures) as port:
                command = [
                    BUILD / "mars-physical",
                    "--physical",
                    "--footprint",
                    str(args.seconds),
                    port,
                    str(args.bonsai_port or "-"),
                    args.model or "-",
                ]
                if args.offline_bonsai:
                    command.extend(args.offline_bonsai)
                observe(source, record, args, command)
        except (RuntimeError, OSError, ValueError, KeyboardInterrupt) as exc:
            failure = str(exc) if isinstance(exc, RuntimeError) else type(exc).__name__
        meta["finished_utc"] = datetime.now(UTC).isoformat()
    summary = record.summary()
    summary.update(
        meta,
        failure=failure,
        samples_sha256=hashlib.sha256(
            (args.out / "samples.jsonl").read_bytes()
        ).hexdigest(),
    )
    with (args.out / "summary.json").open("x") as out:
        json.dump(summary, out, indent=2)
    print(args.out / "summary.json")
    return 1 if failure or summary["failed_phases"] else 0


if __name__ == "__main__":
    raise SystemExit(main())
