"""Opt-in integration for a trusted llama.cpp server and an existing GGUF."""
import http.client
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import time

server, model = map(lambda value: Path(value).resolve(strict=True), sys.argv[1:])
core = Path("target/release/mars-core").resolve(strict=True)
key = os.urandom(32)


def request(args, body=""):
    stored = args[0] in ("init", "chat", "db", "verify")
    header = json.dumps((["--vault"] if stored else []) + args).encode()
    frame = len(header).to_bytes(4, "big") + header + (key if stored else b"") + body.encode()
    out = subprocess.run([core, "--native"], input=frame, env={}, timeout=30,
                         check=True, capture_output=True)
    return out.stdout.decode()


with tempfile.TemporaryDirectory() as folder:
    vault = str(Path(folder).resolve() / "history.mars")
    request(["init", vault])
    for alias in ["fixture-a", "fixture-b"]:
        with socket.socket() as sock:
            sock.bind(("127.0.0.1", 0))
            port = sock.getsockname()[1]
        provider = f"local:{port}"
        with subprocess.Popen([server, "-m", model, "--host", "127.0.0.1", "--port", str(port),
                               "--alias", alias, "-c", "1024", "-n", "24", "-t", "2",
                               "--chat-template", "chatml", "-ngl", "0"],
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, env={}) as worker:
            try:
                for _ in range(300):
                    if worker.poll() is not None:
                        raise RuntimeError("Server exited during startup")
                    connection = http.client.HTTPConnection("127.0.0.1", port, timeout=1)
                    try:
                        connection.request("GET", "/health")
                        if connection.getresponse().status == 200:
                            break
                    except (OSError, http.client.HTTPException):
                        pass
                    finally:
                        connection.close()
                    time.sleep(.1)
                else:
                    raise TimeoutError("Model unavailable")
                ids = json.loads(request(["models", provider]))
                assert ids == [alias], ids
                history = ["--history"] if alias == "fixture-b" else []
                answer = request(["chat", vault, "demo", "one", provider, alias, *history],
                                 "Once upon a time")
                assert answer.strip()
                rows = json.loads(request(["db", vault, "demo", "timeline", "one", str(2**63-1)]))
                assert len(rows) == (4 if history else 2) and rows[-1][2] == answer
                print(alias, "catalog and encrypted completion passed", len(rows), "rows")
            finally:
                if worker.poll() is None:
                    worker.terminate()
                    try:
                        worker.wait(timeout=5)
                    except subprocess.TimeoutExpired:
                        worker.kill()
                        worker.wait()
    request(["verify", vault])
