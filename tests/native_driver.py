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
    private = args[0] not in ("models", "attachment", "ask", "gguf-select", "local-catalog", "gguf-plan")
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
        result = subprocess.run(command, input=frame, capture_output=True, check=True, timeout=8)
        if args[0] in ("chat", "ask"):
            assert json.loads(result.stderr) == dict(input=5, output=3, total=8, cache_read=None, cache_write=None)
            return result.stdout.decode()  # Native chat is a byte stream, not a line protocol.
        return result.stdout.decode().strip()


run(["init", path])
assert run(db + ["create", "session"]) == "true"
assert json.loads(run(["models", provider])) == ["fixture"]
assert json.loads(run(["models", provider, "details"])) == {"fixture": {}}
assert run(chat, "one") == "reply 🌙"
run(chat + ["--history"], "two", interrupt=True)
assert json.loads(run(db + ["draft", "session"])) == "partial"
run(db + ["discard", "session"])
copy = json.loads(run(["attachment", str(Path(path).parent), "notes.md"]))
Path(path).with_name("notes.md").write_text("mutated")
assert run(["ask", provider, "fixture"], "review\n\n" + copy) == "reply 🌙"
assert run(["ask", provider, "fixture"], "whitespace") == "  indented 🌙\n\n"
header = json.dumps(["mars.v1", "", "ask", provider, "fixture"]).encode()
frame = len(header).to_bytes(4, "big") + header + b"tool block"
blocked = subprocess.run([binary, "--native"], input=frame, capture_output=True, timeout=8)
assert blocked.returncode == 1 and blocked.stdout.decode() == "reply 🌙"
assert json.loads(blocked.stderr) == {
    "version": "mars.v1", "kind": "tool_blocked",
    "message": "Tool call requested. No tool was run.", "draft": False,
}
assert run(db + ["export", "session", path + ".mars"]) == "3"

root = Path(path).parent
listing = json.loads(run(["local-catalog", str(root.resolve())]))
assert str(root.resolve() / "probe.gguf") in listing["models"]
assert str(root.resolve() / "llama-cli") in listing["tools"]
assert json.loads(run(["gguf-plan", str(root / "probe.gguf"), "8589934592"]))["context"] == 2048
variants = [str(root / (name + ".gguf")) for name in ("q4", "q6", "unknown")]
pick = json.loads(run(["gguf-select", "8589934592", *variants]))
assert pick["index"] == 1 and pick["quantization"] == "Q6_K"
assert json.loads(subprocess.check_output([binary, "gguf-plan", root / "probe.gguf", "8589934592"],
                                          timeout=8))["context"] == 2048
with subprocess.Popen([binary, "gguf-stdin", root / "llama-cli", root / "probe.gguf", "8589934592", "cpu"],
                      stdin=subprocess.PIPE, stdout=subprocess.PIPE) as worker:
    try:
        worker.stdin.write(b"pipe only")
        worker.stdin.close()
        assert worker.stdout.read(12) == b"worker-ready"
        worker.terminate()
        assert worker.wait(timeout=5) < 0
    finally:
        if worker.poll() is None:
            worker.kill()
run(["verify", path])
