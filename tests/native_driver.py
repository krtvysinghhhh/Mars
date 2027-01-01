"""Replay the native request protocol on hosts without SwiftUI."""
import base64
import json
import subprocess
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from threading import Event, Thread

_, path, provider = sys.argv
binary = Path(__file__).resolve().parents[1] / "target/release/mars-core"
db = ["db", path, "demo"]
usage = {"input": 5, "output": 3, "total": 8, "cache_read": None, "cache_write": None}
chat = ["chat", path, "demo", "session", provider, "fixture"]


def run(args, data="", interrupt=False):
    private = args[0] not in ("models", "attachment", "image", "ask", "gguf-select", "local-catalog", "gguf-plan")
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
            assert json.loads(result.stderr) == usage
            return result.stdout.decode()  # Native chat is a byte stream, not a line protocol.
        return result.stdout.decode().strip()


def run_v2(args, options, data="", images=()):
    header = json.dumps(["mars.v2", "", *options, *args]).encode()
    prompt = data.encode()
    frame = len(header).to_bytes(4, "big") + header
    frame += len(prompt).to_bytes(4, "big") + prompt
    for code, image in images:
        frame += bytes([code]) + len(image).to_bytes(4, "big") + image
    return subprocess.run([binary, "--native"], input=frame, capture_output=True, timeout=8, check=False)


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
blocked = subprocess.run([binary, "--native"], input=frame, capture_output=True, timeout=8, check=False)
assert blocked.returncode == 1 and blocked.stdout.decode() == "reply 🌙"
assert json.loads(blocked.stderr) == {
    "version": "mars.v1", "kind": "tool_blocked",
    "message": "Tool call requested. No tool was run.", "draft": False,
}
# Passing advertised limits frames the prompt and reports a local estimate
# separately from provider-reported usage.
bounded = run_v2(["ask", provider, "fixture"], ['--limits={"context":8,"output":4}'], "hello")
assert bounded.returncode == 0 and bounded.stdout.decode() == "reply 🌙"
report = json.loads(bounded.stderr)
assert usage == {
    key: report[key] for key in ("input", "output", "total", "cache_read", "cache_write")
}
assert report["estimate"] == {
    "basis": "utf8_bytes_div_4_text_only", "input_bytes": 5, "input_tokens": 2,
    "limit_tokens": 8, "output_reserved": 4, "history_bytes": 0,
    "history_pairs": 0, "dropped_pairs": 0,
}
# Image input without advertised support fails closed before any request.
png = b"\x89PNG\r\n\x1a\nsafe-test"
unsupported = run_v2(["ask", provider, "fixture"],
                     ['--limits={"context":128,"image":false}', "--images=1"], "describe", [(0, png)])
assert unsupported.returncode == 1 and unsupported.stdout == b""
failure = json.loads(unsupported.stderr)
assert failure["kind"] == "unsupported" and failure["draft"] is False
assert "image input" in failure["message"]
# With explicit image support the framed bytes reach the provider as a part.
described = run_v2(["ask", provider, "fixture"],
                   ['--limits={"image":true}', "--images=1"], "describe image", [(0, png)])
assert described.returncode == 0 and described.stdout.decode() == "reply 🌙"
report = json.loads(described.stderr)
assert report["estimate"]["basis"] == "utf8_bytes_div_4_text_only"
assert report["estimate"]["input_bytes"] == len("describe image")
assert report["estimate"]["input_tokens"] == 4
# A prompt that cannot fit an explicit context limit fails clearly.
overflow = run_v2(["ask", provider, "fixture"], ['--limits={"context":2,"output":1}'], "hello")
assert overflow.returncode == 1 and overflow.stdout == b""
failure = json.loads(overflow.stderr)
assert failure["kind"] == "context" and failure["draft"] is False
assert "context window" in failure["message"]
# Invalid protocol options and duplicate options are rejected before dispatch.
for bad in (
    ["--images=0", "--images=0"],
    ["--limits={\"context\":0}"],
    ["--limits={\"unknown\":true}"],
    ["--limits={} trailing"],
):
    rejected = run_v2(["ask", provider, "fixture"], bad, "hello")
    assert rejected.returncode == 1 and rejected.stdout == b"", bad
assert run(db + ["export", "session", path + ".mars"]) == "3"

root = Path(path).parent
pixel = b"\x89PNG\r\n\x1a\nsample"
(root / "pixel.png").write_bytes(pixel)
staged = json.loads(run(["image", str(root), "pixel.png"]))
assert staged["mime"] == "image/png" and staged["bytes"] == len(pixel)
assert base64.b64decode(staged["base64"]) == pixel
bad_header = json.dumps(["image", str(root), "../pixel.png"]).encode()
bad = subprocess.run([binary, "--native"], check=False,
                     input=len(bad_header).to_bytes(4, "big") + bad_header,
                     capture_output=True, timeout=8)
assert bad.returncode == 1 and bad.stdout == b""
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
# Agent flow over the same loopback fixture: read, approved write, deny, cancel.
def agent_packet(args, data=""):
    header = json.dumps(["mars.v2", "", '--limits={"context":128000,"output":1024,"tools":true}', "--vault", *args]).encode()
    frame = len(header).to_bytes(4, "big") + header + b"#" * 32
    if data:
        prompt = data.encode()
        frame += len(prompt).to_bytes(4, "big") + prompt
    return frame


def run_agent(args, data=""):
    return subprocess.run([binary, "--native"], input=agent_packet(args, data), capture_output=True, timeout=15, check=False)


workspace = root / "agent-ws"
workspace.mkdir(exist_ok=True)
(workspace / "note.txt").write_text("agent note\n")
assert run(db + ["create", "agent-session"]) == "true"
agent_args = ["agent", path, "demo", "agent-session", provider, "fixture"]
started = run_agent(agent_args + ["start", str(workspace.resolve())], "agent-write please")
assert started.returncode == 0, started.stderr
report = json.loads(started.stdout)
assert report["state"] == "awaiting_approval" and len(report["pending"]) == 1, (report, started.stderr)
assert report["pending"][0]["name"] == "write_file" and "+hello agent" in report["pending"][0]["diff"]
assert not (workspace / "out.txt").exists()
approved = run_agent(agent_args + ["approve", report["run"], report["pending"][0]["call_id"]])
assert approved.returncode == 0, approved.stderr
report = json.loads(approved.stdout)
assert report["state"] == "completed" and "agent done" in report["text"], report
assert (workspace / "out.txt").read_text() == "hello agent\n"
denied_start = run_agent(agent_args + ["start", str(workspace.resolve())], "agent-deny please")
assert denied_start.returncode == 0, denied_start.stderr
denied = json.loads(denied_start.stdout)
assert denied["state"] == "awaiting_approval", denied
refused = run_agent(agent_args + ["deny", denied["run"], denied["pending"][0]["call_id"]])
assert refused.returncode == 0, refused.stderr
report = json.loads(refused.stdout)
assert report["state"] == "completed" and "denied ok" in report["text"], report
assert not (workspace / "denied.txt").exists()
cancel_start = run_agent(agent_args + ["start", str(workspace.resolve())], "agent-cancel-run please")
assert cancel_start.returncode == 0, cancel_start.stderr
cancelled_run = json.loads(cancel_start.stdout)
assert cancelled_run["state"] == "awaiting_approval", cancelled_run
cancelled = run_agent(agent_args + ["cancel", cancelled_run["run"]])
assert cancelled.returncode == 0, cancelled.stderr
assert json.loads(cancelled.stdout)["state"] == "cancelled"
assert not (workspace / "never.txt").exists()
runs = run_agent(agent_args + ["runs"])
assert runs.returncode == 0, runs.stderr
assert {row["state"] for row in json.loads(runs.stdout)} == {"completed", "cancelled"}

(workspace / "AGENTS.md").write_text("Project fixture")
(workspace / ".git").mkdir()
(workspace / ".git/HEAD").write_text("ref: refs/heads/test-branch\n")
parallel = run_agent(agent_args + ["start-guided", str(workspace.resolve())], "agent-parallel")
assert parallel.returncode == 0, parallel.stderr
report = json.loads(parallel.stdout)
assert report["instructions"] == "Project fixture" and report["estimated"] > 0
assert [row["state"] for row in report["activity"]] == ["executed", "failed", "pending"], report
assert not (workspace / "forbidden.txt").exists()
assert "Git branch: test-branch" in report["pending"][0]["diff"]
assert json.loads(run_agent(agent_args + ["latest"]).stdout)["run"] == report["run"]
decision = ["approve", report["run"], report["pending"][0]["call_id"]]
assert run_agent(agent_args[:-1] + ["different"] + decision).returncode != 0
assert run(db + ["policy-set", "write", "note.txt", "deny"]) == "true"
assert run_agent(agent_args + decision).returncode != 0
assert run(db + ["policy-remove", "write", "note.txt"]) == "true"
approved = run_agent(agent_args + decision)
assert approved.returncode == 0, approved.stderr
edit = json.loads(approved.stdout)["activity"][-1]
assert edit["rollback"] and (workspace / "note.txt").read_text() == "updated note\n"
rollback = agent_args + ["rollback", report["run"], str(edit["step"]), edit["callID"]]
(workspace / "note.txt").write_text("user edit\n")
assert run_agent(rollback).returncode != 0 and (workspace / "note.txt").read_text() == "user edit\n"
(workspace / "note.txt").write_text("updated note\n")
assert json.loads(run_agent(rollback).stdout)["activity"][-1]["restored"]
assert (workspace / "note.txt").read_text() == "agent note\n"
assert run_agent(rollback).returncode != 0
server = "http://127.0.0.1:" + provider.split(":")[1] + "/mcp"
assert run(db + ["mcp-add", "probe", "probe", "http", server, "[]"]) == "true"
assert json.loads(run(db + ["agent-settings"]))["servers"][0]["enabled"]
assert json.loads(run(db + ["mcp-check", "probe"])) == ["mcp__probe__lookup", "mcp__probe__second"]
assert run(db + ["mcp-set", "probe", "false"]) == "true"
assert run(db + ["mcp-remove", "probe"]) == "true"

# Stop the native worker during an open MCP discovery request, not between
# turns. Verify that this releases both the socket and the active-run slot.
connected = Event()
closed = Event()


class Stalled(BaseHTTPRequestHandler):
    def do_POST(self):
        self.connection.settimeout(4)
        self.rfile.read(int(self.headers["Content-Length"]))
        connected.set()
        if not self.connection.recv(1):
            closed.set()


with HTTPServer(("127.0.0.1", 0), Stalled) as stalled:
    stalled.timeout = 4
    thread = Thread(target=stalled.handle_request, daemon=True)
    thread.start()
    endpoint = f"http://127.0.0.1:{stalled.server_port}/mcp"
    assert run(db + ["mcp-add", "stall", "stall", "http", endpoint, "[]"]) == "true"
    assert run(db + ["create", "stop-session"]) == "true"
    stop_args = ["agent", path, "demo", "stop-session", provider, "fixture"]
    with subprocess.Popen([binary, "--native"], stdin=subprocess.PIPE, stderr=subprocess.PIPE) as worker:
        worker.stdin.write(agent_packet(stop_args + ["start", str(workspace.resolve())], "stop now"))
        worker.stdin.close()
        try:
            assert connected.wait(3)
            worker.terminate()
            assert worker.wait(timeout=3) == 1
            assert closed.wait(1)
        finally:
            if worker.poll() is None:
                worker.kill()
    thread.join(timeout=1)
    assert json.loads(run_agent(stop_args + ["latest"]).stdout)["state"] == "interrupted"
    assert run(db + ["mcp-remove", "stall"]) == "true"
run(["verify", path])
