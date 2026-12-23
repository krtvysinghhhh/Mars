"""Exercise the Swift Process bridge without using the real application directory."""
import json
import subprocess
import sys
import tempfile
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from threading import Event, Thread

stop = Event()
requests = []


class Fixture(BaseHTTPRequestHandler):
    def do_GET(self):
        assert self.path == "/v1/models" and not self.headers.get("Authorization")
        self.send_response(200)
        self.end_headers()
        self.wfile.write(b'{"data":[{"id":"fixture"}]}')

    def do_POST(self):
        assert self.path == "/v1/chat/completions" and not self.headers.get("Authorization")
        messages = json.loads(self.rfile.read(int(self.headers["Content-Length"])))["messages"]
        requests.append([message["content"] for message in messages])
        first = len(requests) == 1
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()
        chunk = {"choices": [{"delta": {"content": "reply 🌙" if first else "partial"}}]}
        self.wfile.write(f"data: {json.dumps(chunk)}\n\n".encode())
        self.wfile.flush()
        if first:
            self.wfile.write(b"data: [DONE]\n\n")
        else:
            stop.wait(20)


with tempfile.TemporaryDirectory() as folder, ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
    thread = Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        db = Path(folder) / "temporary.sqlite"
        subprocess.run([sys.argv[1], db, f"local:{server.server_port}"], check=True, timeout=40)
        assert requests == [["one"], ["one", "reply 🌙", "two"]]
        rows = [json.loads(line) for line in Path(str(db) + ".jsonl").read_text().splitlines()]
        assert [row["body"] for row in rows[1:-1]] == ["one", "reply 🌙", "two"]
    finally:
        stop.set()
        server.shutdown()
        thread.join()
