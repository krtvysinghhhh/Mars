"""Hosted Mac only. Exercise two independent Swift processes and disposable items."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import uuid


def check(binary):
    namespace = str(uuid.uuid4())
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory).resolve()
        command = [binary, namespace, root]
        try:
            for action in ("create", "reopen"):
                subprocess.run([*command, action], timeout=45, check=True)
            for name in ("vault", "backup", "restored"):
                data = (root / (name + ".mars")).read_bytes()
                if not data or b"synthetic-" in data or data.startswith(b"SQLite format 3"):
                    raise RuntimeError("Unexpected vault contents")
        finally:
            subprocess.run([*command, "cleanup"], timeout=15, check=True)


if __name__ == "__main__":
    if sys.platform != "darwin" or os.getenv("RUNNER_ENVIRONMENT") != "github-hosted":
        raise SystemExit("Hosted macOS runner required")
    check(sys.argv[1])
