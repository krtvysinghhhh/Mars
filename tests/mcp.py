"""Synthetic native-worker replay for modern MCP. No accounts or internet."""
import json
import os
import subprocess
import tempfile
import unittest
from http.server import ThreadingHTTPServer
from pathlib import Path
from threading import Thread

from runner_check import Fixture

VERSION = "2026-07-28"
BINARY = Path(__file__).resolve().parents[1] / "target" / os.getenv("PROFILE", "release") / "mars-core"


class Modern(Fixture):
    def log_message(self, *args):
        pass

    def do_POST(self):
        message = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        assert not self.headers.get("Authorization")
        assert not self.headers.get("Mcp-Session-Id")
        if self.path == "/v1/chat/completions":
            self.agent(message)
            return
        assert self.path == "/current"
        method, params = message["method"], message["params"]
        assert self.headers["Mcp-Method"] == method
        assert self.headers["Mcp-Protocol-Version"] == VERSION
        assert params["_meta"]["io.modelcontextprotocol/protocolVersion"] == VERSION
        assert params["_meta"]["io.modelcontextprotocol/clientCapabilities"] == {}
        self.server.requests.append(method)
        result = {"resultType": "complete"}
        if method == "server/discover":
            result.update(supportedVersions=[VERSION], capabilities={"tools": {}, "resources": {}, "prompts": {}})
        elif method == "tools/list":
            schema = {"type": "object", "properties": {"topic": {"type": "string", "x-mcp-header": "Topic"}}}
            result.update(tools=[{"name": "lookup", "inputSchema": schema}])
        elif method == "tools/call":
            assert self.headers["Mcp-Name"] == params["name"] == "lookup"
            assert self.headers["Mcp-Param-Topic"] == params["arguments"]["topic"] == "mars"
            result.update(content=[{"type": "text", "text": "untrusted fixture result"}])
        elif method == "resources/list":
            result.update(resources=[{"uri": "file:///remote.txt", "name": "remote"}])
        elif method == "resources/read":
            assert self.headers["Mcp-Name"] == params["uri"] == "file:///remote.txt"
            result.update(contents=[{"uri": params["uri"], "text": "only from server"}])
        elif method == "prompts/list":
            result.update(prompts=[{"name": "hello"}])
        elif method == "prompts/get":
            assert self.headers["Mcp-Name"] == params["name"] == "hello"
            assert params["arguments"] == {"user": "demo"}
            result.update(messages=[{"role": "user", "content": {"type": "text", "text": "hello demo"}}])
        else:
            raise AssertionError("unexpected method")
        self.send_response(200)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.end_headers()
        self.wfile.write(json.dumps({"jsonrpc": "2.0", "id": message["id"], "result": result}).encode())

    def agent(self, message):
        if any(m["role"] == "tool" for m in message["messages"]):
            delta = {"content": "observed"}
            reason = "stop"
        else:
            delta = {"tool_calls": [{"index": 0, "id": "external", "type": "function",
                                     "function": {"name": "mcp__demo__lookup", "arguments": '{"topic":"mars"}'}}]}
            reason = "tool_calls"
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()
        for choice in [{"delta": delta}, {"delta": {}, "finish_reason": reason}]:
            self.wfile.write(b"data: " + json.dumps({"choices": [choice]}).encode() + b"\n\n")
        self.wfile.write(b"data: [DONE]\n\n")


class ModernMCP(unittest.TestCase):
    def setUp(self):
        self.server = ThreadingHTTPServer(("127.0.0.1", 0), Modern)
        self.server.requests = []
        self.addCleanup(self.server.server_close)
        self.thread = Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()
        self.addCleanup(self.thread.join)
        self.addCleanup(self.server.shutdown)
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.folder = Path(temp.name).resolve()
        vault = str(self.folder / "test.mars")
        self.db = ["db", vault, "p"]
        self.agent = ["agent", vault, "p", "s", f"local:{self.server.server_port}", "fixture"]
        self.request(["init", vault])
        self.request(self.db + ["create", "s"])
        self.url = f"http://127.0.0.1:{self.server.server_port}/current"
        self.request(self.db + ["mcp-add", "one", "demo", "http", self.url, "[]"])

    def request(self, args, body="", *, fail=False):
        agent = args[0] == "agent"
        options = ['--limits={"context":128000,"output":1024,"tools":true}'] if agent else []
        header = json.dumps(["mars.v2", "", *options, "--vault", *args]).encode()
        payload = body.encode()
        if agent:
            payload = len(payload).to_bytes(4, "big") + payload
        packet = len(header).to_bytes(4, "big") + header + b"x" * 32 + payload
        result = subprocess.run([BINARY, "--native"], input=packet, capture_output=True, check=False, timeout=20)
        if fail:
            self.assertNotEqual(result.returncode, 0)
            return
        self.assertEqual(result.returncode, 0, result.stderr)
        if result.stdout and args[0] != "init":
            return json.loads(result.stdout)

    def test_explicit_previews(self):
        self.assertEqual(self.request(self.db + ["mcp-check", "one"]), ["mcp__demo__lookup"])
        for kind, item, args, text in [("resources", "file:///remote.txt", {}, "only from server"),
                                      ("prompts", "hello", {"user": "demo"}, "hello demo")]:
            catalog = self.request(self.db + ["mcp-browse", "one", kind])
            self.assertEqual(catalog["items"], [item])
            command = self.db + ["mcp-preview", "one", kind, catalog["pin"], item]
            self.assertIn(text, self.request(command, json.dumps(args))["text"])
            count = len(self.server.requests)
            command[-2] = "stale"
            self.request(command, "{}", fail=True)
            self.assertEqual(len(self.server.requests), count)
        self.assertNotIn("tools/call", self.server.requests)

    def test_review_revoke_and_single_invocation(self):
        started = self.request(self.agent + ["start", str(self.folder)], "lookup")
        self.assertEqual(started["pending"][0]["name"], "mcp__demo__lookup")
        self.assertNotIn("tools/call", self.server.requests)
        decision = self.agent + ["approve", started["run"], "external"]
        self.request(self.db + ["policy-set", "external", "mcp__demo__lookup", "deny"])
        self.request(decision, fail=True)
        self.assertNotIn("tools/call", self.server.requests)
        self.request(self.db + ["policy-remove", "external", "mcp__demo__lookup"])
        self.assertEqual(self.request(decision)["state"], "completed")
        self.request(decision, fail=True)
        self.assertEqual(self.server.requests.count("tools/call"), 1)

    def test_disabled_server_and_read_only_policy(self):
        options = json.dumps({"steps": 2, "calls": 1, "reviewReads": True, "readOnly": True})
        self.request(self.agent + ["start", str(self.folder), options], "lookup", fail=True)
        self.assertEqual(self.server.requests, [])
        self.request(self.db + ["mcp-set", "one", "false"])
        self.request(self.db + ["mcp-check", "one"], fail=True)
        self.assertEqual(self.server.requests, [])


if __name__ == "__main__":
    unittest.main()
