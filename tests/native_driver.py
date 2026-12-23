#!/usr/bin/env python3
"""Replay the native request protocol on hosts without SwiftUI."""
import json
import subprocess
import sys
from pathlib import Path

_, path, provider = sys.argv
binary = Path(__file__).resolve().parents[1] / "target/release/mars-core"
db = ["db", path, "demo"]
chat = ["chat", path, "demo", "session", provider, "fixture"]


def run(args, data="", interrupt=False):
    private = args[0] != "models"
    header = json.dumps((["--vault"] if private else []) + args).encode()
    frame = len(header).to_bytes(4, "big") + header + (b"#" * 32 if private else b"") + data.encode()
    command = [binary, "--native"]
    if interrupt:
        with subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE) as proc:
            proc.stdin.write(frame)
            proc.stdin.close()
            assert proc.stdout.read(7) == b"partial"
            proc.terminate()
            proc.wait(timeout=5)
    else:
        return subprocess.check_output(command, input=frame, timeout=8).decode().strip()


run(["init", path])
assert run(db + ["create", "session"]) == "true"
assert json.loads(run(["models", provider])) == ["fixture"]
assert run(chat, "one") == "reply 🌙"
run(chat + ["--history"], "two", interrupt=True)
assert json.loads(run(db + ["draft", "session"])) == "partial"
run(db + ["discard", "session"])
assert run(db + ["export", "session", path + ".mars"]) == "3"
