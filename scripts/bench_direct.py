"""Measure visible generated output and llama.cpp timings. Use only a trusted worker."""

import argparse
import hashlib
import json
import os
import platform
import re
import selectors
import subprocess
import time
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument("engine", type=Path)
parser.add_argument("model", type=Path)
parser.add_argument("--backend", choices=("cpu", "metal"), default="cpu")
parser.add_argument(
    "--prompt", default="Once upon a time", help="Synthetic test prompt"
)
args = parser.parse_args()
worker, model = args.engine.resolve(), args.model.resolve()
core = Path("target/release/mars-core").resolve()
memory = str(os.sysconf("SC_PHYS_PAGES") * os.sysconf("SC_PAGE_SIZE"))
if not args.prompt.strip():
    parser.error("Provide a nonempty benchmark prompt")
prompt = (args.prompt + "\n").encode("utf-8")
plan = json.loads(
    subprocess.check_output([core, "gguf-plan", model, memory], timeout=120)
)
with model.open("rb") as source:
    digest = hashlib.file_digest(source, "sha256").hexdigest()


def run():
    started = time.monotonic_ns()
    command = [
        core,
        "gguf-stdin",
        worker,
        model,
        memory,
        args.backend,
        str(len(prompt)),
    ]
    first = None
    data = {"output": bytearray(), "diagnostics": bytearray()}
    with (
        subprocess.Popen(
            command,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        ) as proc,
        selectors.DefaultSelector() as events,
    ):
        try:
            proc.stdin.write(prompt)
            proc.stdin.close()
            events.register(proc.stdout, selectors.EVENT_READ, "output")
            events.register(proc.stderr, selectors.EVENT_READ, "diagnostics")
            while events.get_map():
                left = 180 - (time.monotonic_ns() - started) / 1e9
                if left <= 0:
                    raise TimeoutError("Local completion stalled")
                for key, _ in events.select(left):
                    chunk = os.read(key.fd, 8192)
                    if not chunk:
                        events.unregister(key.fileobj)
                        continue
                    if key.data == "output" and first is None:
                        first = time.monotonic_ns()
                    data[key.data].extend(chunk)
                    if len(data[key.data]) > 1048576:
                        raise RuntimeError("Worker output too large")
            if proc.wait(timeout=5) or first is None:
                raise RuntimeError("Missing completion")
            ended = time.monotonic_ns()
        finally:
            if proc.poll() is None:
                proc.kill()
                proc.wait()
    if not data["output"].strip() or data["output"].startswith(prompt.strip()):
        raise RuntimeError("Missing generated text or prompt echo")
    prefix = rb"(?:llama_perf_context_print|common_perf_print):\s+"
    timings = re.findall(
        prefix
        + rb"(prompt eval time|eval time)\s*=\s*([0-9.]+) ms /\s*(\d+) (?:tokens|runs).*?([0-9.]+) tokens per second",
        data["diagnostics"],
    )
    if [row[0] for row in timings] != [b"prompt eval time", b"eval time"]:
        raise RuntimeError("Missing llama.cpp timing records")
    load = re.search(prefix + rb"load time\s*=\s*([0-9.]+) ms", data["diagnostics"])
    return dict(
        first_output_ms=round((first - started) / 1e6, 3),
        load_ms=float(load[1]) if load else None,
        prompt_eval_ms=float(timings[0][1]),
        wall_ms=round((ended - started) / 1e6, 3),
        prompt_tokens=int(timings[0][2]),
        prompt_tps=float(timings[0][3]),
        decode_steps=int(timings[1][2]),
        decode_tps=float(timings[1][3]),
    )


print(
    json.dumps(
        dict(
            os=platform.system(),
            architecture=platform.machine(),
            backend_requested=args.backend,
            physical_bytes=int(memory),
            model_sha256=digest,
            model_bytes=model.stat().st_size,
            plan=plan,
            runs=[run() for _ in range(5)],
        ),
        indent=2,
    )
)
