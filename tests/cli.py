"""Run the compiled CLI in fresh processes with a disposable v1 database."""
import json
import os
import sqlite3
import subprocess
import tempfile
import unittest
from contextlib import closing
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BIN = ROOT / "target" / os.getenv("PROFILE", "debug") / "mars-core"


class CLI(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.db = self.root / "test.sqlite"
        conn = sqlite3.connect(self.db)
        conn.executescript((ROOT / "src/001.sql").read_text())
        with conn:
            conn.execute("INSERT INTO project VALUES ('p','demo')")
            conn.execute("INSERT INTO session(id,project_id,title) VALUES ('s','p','old')")
            conn.execute("INSERT INTO message(session_id,role,body) VALUES ('s','user','v1')")
        conn.close()

    def test_catalog(self):
        root = (self.root / "AI").resolve()
        folder = root / "models"
        folder.mkdir(parents=True)
        model = folder / "Qwen.GGUF"
        model.write_bytes(bytes(24))
        tool = root / "llama-cli"
        tool.write_text("#!/bin/sh\ntouch SHOULD_NOT_RUN")
        tool.chmod(0o700)
        (root / ".hidden.gguf").write_bytes(bytes(24))
        (root / "ggml-vocab-only.gguf").write_bytes(bytes(24))
        (root / "short.gguf").write_bytes(b"GGUF")
        (root / "alias.gguf").symlink_to(model)
        (root / "loop").symlink_to(root)
        os.mkfifo(root / "pipe.gguf")
        def scan():
            return json.loads(subprocess.check_output([BIN, "local-catalog", root], cwd=root, timeout=5))
        self.assertEqual(scan(), {"models": [str(model)], "mlx": [], "tools": [str(tool)], "partial": False})
        mlx = root / "mlx"
        mlx.mkdir()
        for name in ("config.json", "tokenizer.json", "model.safetensors"):
            (mlx / name).touch()
        self.assertEqual(scan()["mlx"], [str(mlx)])
        self.assertFalse((root / "SHOULD_NOT_RUN").exists())
        for i in range(70):
            (root / f"{i}.gguf").write_bytes(bytes(24))
        listing = scan()
        self.assertTrue(listing["partial"])
        self.assertEqual(len(listing["models"]) + len(listing["tools"]) + len(listing["mlx"]), 64)
        self.assertNotEqual(subprocess.run([BIN, "local-catalog", root / "loop"], check=False,
                                           capture_output=True, timeout=5).returncode, 0)

    def test_mlx_worker_rejects_unsafe_or_oversize_input(self):
        import runpy
        import sys
        from io import BytesIO, TextIOWrapper
        from unittest.mock import Mock, patch

        generate = runpy.run_path(str(ROOT / "src/local/mlx_worker.py"))["generate"]
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            config = folder / "config.json"
            config.write_text('{"model_type":"llama","max_position_embeddings":2048}')
            (folder / "model.safetensors").touch()
            with patch.object(sys, "stdin", TextIOWrapper(BytesIO(b"a" * 32769))):
                self.assertRaises(ValueError, generate, folder)
            config.write_text('{"model_type":"llama","model_file":"unsafe.py"}')
            self.assertRaises(ValueError, generate, folder)
            config.write_text('{"model_type":"unsupported"}')
            self.assertRaises(ValueError, generate, folder)
            config.write_text('{"model_type":"llama","max_position_embeddings":260}')
            runtime = Mock()
            tokenizer = Mock(chat_template=None)
            tokenizer.encode.return_value = [1] * 5
            runtime.load.return_value = (None, tokenizer)
            with patch.dict(sys.modules, {"mlx_lm": runtime}), \
                    patch.object(sys, "stdin", TextIOWrapper(BytesIO(b"prompt"))):
                self.assertRaises(ValueError, generate, folder)
                runtime.stream_generate.assert_not_called()
                self.assertFalse(runtime.load.call_args.kwargs["trust_remote_code"])
            (folder / "tokenizer.json").symlink_to(config)
            self.assertRaises(ValueError, generate, folder)

    def call(self, *args, text=""):
        return json.loads(subprocess.check_output(
            [BIN, "db", self.db, "p", *args], input=text, text=True, timeout=10))

    def test_migration(self):
        self.assertEqual(self.call("history", "s"), [[1, "user", "v1"]])
        self.assertEqual(self.call("append", "s", "assistant", text="hello"), 2)
        self.assertEqual(self.call("find", "hello"), [[2, "s", "hello"]])

    def test_forget_after_restart(self):
        self.call("remember", "editor", text="Zed")
        self.assertEqual(self.call("recall", "editor"), "Zed")
        self.assertTrue(self.call("forget", "editor"))
        self.assertIsNone(self.call("recall", "editor"))

    def test_citations(self):
        doc = self.call("import", "Notes", text="M2 system")
        self.assertEqual(self.call("cite", "m2"), [[doc, "Notes", "M2 system"]])

    def test_interrupted_turn(self):
        # Seed the same committed checkpoint left behind when a process exits.
        self.call("history", "s")
        with closing(sqlite3.connect(self.db)) as db, db:
            db.execute("INSERT INTO draft(session_id,body) VALUES('s','partial')")
        self.assertEqual(self.call("draft", "s"), "partial")
        self.assertTrue(self.call("recover", "s"))
        self.assertIsNone(self.call("draft", "s"))
        self.assertEqual(self.call("read", "2"), "partial")
        self.assertTrue(self.call("edit", "1", text="revised"))
        self.assertTrue(self.call("branch", "s", "fork", "1"))
        self.assertEqual(self.call("history", "fork")[0][2], "revised")
        self.assertTrue(self.call("flags", "fork", "true", "false"))
        self.assertEqual(len(self.call("page", "s", "2")), 1)
        # Timeline returns full bodies ascending with a truncation flag.
        timeline = self.call("timeline", "fork", "9223372036854775807")
        self.assertEqual([row[1:] for row in timeline], [["user", "revised", False]])

    def test_concurrent_claim(self):
        import concurrent.futures
        task = self.call("schedule", "0", "5", "-", text="once")
        with concurrent.futures.ThreadPoolExecutor(4) as pool:
            claims = list(pool.map(lambda _: self.call("claim"), range(4)))
        self.assertEqual([x for x in claims if x], [[task, "once"]])
        self.assertTrue(self.call("finish", str(task), "done", text="reviewed"))
        self.assertEqual(self.call("events", str(task)), ["waiting", "running", "done"])
        self.assertEqual(self.call("reap"), 0)

    def test_stream_commit_and_fault(self):
        from http.server import BaseHTTPRequestHandler, HTTPServer
        from threading import Thread

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *args):
                pass

            def do_POST(self):
                body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
                self.send_response(200)
                self.send_header("Content-Type", "text/event-stream")
                self.end_headers()
                if body["messages"][0]["content"] == "empty":
                    self.wfile.write(b'data: [DONE]\n\n')
                    return
                self.wfile.write(b'data: {"choices":[{"delta":{"content":"answer"}}]}\n\n')
                if body["messages"][0]["content"] == "cut":
                    self.wfile.write(b'data: {"choices":[{"finish_reason":"length"}]}\n\ndata: [DONE]\n\n')
                if body["messages"][0]["content"] == "ok":
                    self.wfile.write(b'data: [DONE]\n\n')

        with HTTPServer(("127.0.0.1", 0), Handler) as server:
            thread = Thread(target=server.serve_forever, daemon=True)
            thread.start()
            try:
                cmd = [BIN, "chat", self.db, "p", "s", f"local:{server.server_port}", "fake"]
                result = subprocess.run(cmd, input="ok", text=True, capture_output=True, timeout=8, check=False)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(result.stdout, "answer")
                self.assertEqual(self.call("history", "s")[0][1:], ["assistant", "answer"])
                result = subprocess.run(cmd, input="fault", text=True, capture_output=True, timeout=8, check=False)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(self.call("draft", "s"), "answer")
                self.assertEqual(self.call("history", "s")[0][1:], ["user", "fault"])
                self.assertTrue(self.call("discard", "s"))
                result = subprocess.run(cmd, input="cut", text=True, capture_output=True, timeout=8, check=False)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("output limit", result.stderr)
                self.assertEqual(self.call("draft", "s"), "answer")
                self.assertEqual(self.call("history", "s")[0][1:], ["user", "cut"])
                self.assertTrue(self.call("discard", "s"))
                result = subprocess.run([BIN, "ask", cmd[-2], "fake"], input="empty", check=False,
                                        text=True, capture_output=True, timeout=8)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("No visible response", result.stderr)
            finally:
                server.shutdown()
                thread.join()

    def test_model_discovery_is_bounded_and_keyless_on_loopback(self):
        from http.server import BaseHTTPRequestHandler, HTTPServer
        from threading import Thread

        requests = []
        responses = [(200, b'{"data":[{"id":"z"},{"id":"a/b"},{"id":"z"},{"id":"../bad"}]}'),
                     (401, b'private server text'), (200, b'{}'), (200, b' ' * 2097153)]

        class Catalog(BaseHTTPRequestHandler):
            def log_message(self, *args):
                pass

            def do_GET(self):
                requests.append((self.path, self.headers.get("Authorization")))
                status, data = responses.pop(0)
                self.send_response(status)
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                try:
                    self.wfile.write(data)
                except (ConnectionResetError, BrokenPipeError):
                    pass

        with HTTPServer(("127.0.0.1", 0), Catalog) as server:
            thread = Thread(target=server.serve_forever, daemon=True)
            thread.start()
            provider = f"local:{server.server_port}"
            try:
                for error in [None, "Authentication failed", "Malformed", "exceeds the size limit"]:
                    r = subprocess.run([BIN, "models", provider], text=True, capture_output=True, check=False,
                                       env={**os.environ, f"MARS_{provider.upper()}_KEY": "secret"}, timeout=8)
                    if error:
                        self.assertNotEqual(r.returncode, 0)
                        self.assertIn(error, r.stderr)
                        self.assertNotIn("private server text", r.stderr)
                    else:
                        self.assertEqual(r.returncode, 0, r.stderr)
                        self.assertEqual(json.loads(r.stdout), ["a/b", "z"])
            finally:
                server.shutdown()
                thread.join()
        self.assertEqual(requests, [("/v1/models", None)] * 4)

    def test_export_snapshot(self):
        import stat

        path = self.root / "chat.jsonl"
        body = "long\n🙂" * 10000
        self.call("append", "s", "assistant", text=body)
        self.call("remember", "test", text="private")
        self.call("create", "other")
        self.call("append", "other", "user", text="private")
        cmd = [BIN, "db", self.db, "p", "export", "s"]
        with closing(sqlite3.connect(self.db)) as db, db:
            db.execute("INSERT INTO draft(session_id,body) VALUES('s','private')")
        self.assertEqual(self.call("export", "s", str(path)), 2)
        raw = path.read_bytes()
        self.assertNotIn(b"private", raw)
        self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o600)
        header, first, last, footer = map(json.loads, raw.splitlines())
        self.assertEqual(header["format"], "mars.chat.v1")
        self.assertEqual(first["body"], "v1")
        self.assertEqual(last["body"], body)
        self.assertEqual(footer, {"messages": 2})
        link = self.root / "link"
        link.symlink_to(path)
        for output in [path, link]:
            self.assertNotEqual(subprocess.run([*cmd, output], capture_output=True, check=False, timeout=8).returncode, 0)
        self.assertEqual(path.read_bytes(), raw)
        cmd[3] = "another-project"
        missing = self.root / "wrong.jsonl"
        self.assertNotEqual(subprocess.run([*cmd, missing], capture_output=True, check=False, timeout=8).returncode, 0)
        self.assertFalse(missing.exists())

    def test_history_opt_in_and_temporary_prompt(self):
        from http.server import BaseHTTPRequestHandler, HTTPServer
        from threading import Thread

        seen = []

        class Capture(BaseHTTPRequestHandler):
            def log_message(self, *args):
                pass

            def do_POST(self):
                seen.append(json.loads(self.rfile.read(int(self.headers["Content-Length"]))))
                self.send_response(200)
                self.send_header("Content-Type", "text/event-stream")
                self.end_headers()
                self.wfile.write(b'data: {"choices":[{"delta":{"content":"saved"}}]}\n\ndata: [DONE]\n\n')

        with HTTPServer(("127.0.0.1", 0), Capture) as server:
            thread = Thread(target=server.serve_forever, daemon=True)
            thread.start()
            dest = [f"local:{server.server_port}", "fixture"]
            cmd = [BIN, "chat", self.db, "p", "s", *dest]
            try:
                self.call("remember", "test", text="private preference")
                for prompt, flags in [("one", []), ("two", ["--history"]), ("three", [])]:
                    subprocess.run(cmd + flags, input=prompt, text=True, capture_output=True, check=True, timeout=8)
                subprocess.run([BIN, "ask", *dest], input="temporary", text=True, capture_output=True, check=True, timeout=8)
            finally:
                server.shutdown()
                thread.join()
        self.assertEqual([[m["content"] for m in r["messages"]] for r in seen],
                         [["one"], ["one", "saved", "two"], ["three"], ["temporary"]])
        self.assertEqual([m["role"] for m in seen[1]["messages"]], ["user","assistant","user"])
        self.assertNotIn("private preference", str(seen))
        self.assertFalse(self.call("find", "temporary"))

    def test_worker_contract(self):
        launcher = self.root / "worker"
        launcher.write_text('#!/bin/sh\ntest -z "$MARS_TEST_KEY" && test "$1" = -m && test "$3" = -f && cat "$4"\n')
        launcher.chmod(0o700)
        model = self.root / "sample.gguf"
        prompt = self.root / "prompt"
        prompt.write_text("local only")
        cmd = [BIN, "gguf", launcher, model, prompt]
        model.write_bytes(b"broken")
        self.assertNotEqual(subprocess.run(cmd, capture_output=True, check=False, timeout=8).returncode, 0)
        model.write_bytes(b"GGUF" + bytes([3]) + bytes(19))
        env = dict(os.environ, MARS_TEST_KEY="fixture")
        self.assertEqual(subprocess.check_output(cmd, env=env), b"local only")


if __name__ == "__main__":
    unittest.main()
