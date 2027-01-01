"""Process-tree CPU and physical-memory sampling helpers for scripts/physical.py."""

import ctypes as C
from statistics import median
from typing import NamedTuple

LIMIT = 100_000_000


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
