#!/usr/bin/env python3
"""Two-version end-to-end verification harness for Mars SoftwareUpdateManager."""

from __future__ import annotations

import base64
import hashlib
import http.server
import os
import plistlib
import shutil
import socketserver
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat


def make_disposable_app(app_path: Path, version: str, build: str) -> None:
    macos_dir = app_path / "Contents" / "MacOS"
    macos_dir.mkdir(parents=True, exist_ok=True)
    exe = macos_dir / "Mars"
    exe.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
    exe.chmod(0o755)
    plist = {
        "CFBundleExecutable": "Mars",
        "CFBundleIdentifier": "dev.mars.workspace",
        "CFBundleName": "Mars",
        "CFBundlePackageType": "APPL",
        "CFBundleShortVersionString": version,
        "CFBundleVersion": build,
    }
    with (app_path / "Contents" / "Info.plist").open("wb") as handle:
        plistlib.dump(plist, handle)
    subprocess.run(["codesign", "--force", "--sign", "-", str(app_path)], check=True)


def main() -> int:
    if len(sys.argv) < 2:
        raise SystemExit("Usage: updater_check.py <updater-check-binary>")
    binary = Path(sys.argv[1]).resolve()
    repo_root = Path(__file__).resolve().parent.parent

    with tempfile.TemporaryDirectory(prefix="mars-updater-e2e-") as tmp:
        root = Path(tmp)
        v1_app = root / "v1" / "Mars.app"
        v2_app = root / "v2" / "Mars.app"
        make_disposable_app(v1_app, "0.3.1", "310")
        make_disposable_app(v2_app, "0.4.0", "420")

        # User data alongside app must remain untouched across update.
        user_data = root / "user_vault.mars"
        user_data.write_text("encrypted-vault-sentinel", encoding="utf-8")

        v2_zip = root / "Mars-0.4.0-arm64.zip"
        subprocess.run(
            [
                "ditto",
                "-c",
                "-k",
                "--sequesterRsrc",
                "--keepParent",
                str(v2_app),
                str(v2_zip),
            ],
            check=True,
        )
        zip_bytes = v2_zip.read_bytes()
        sha256_hex = hashlib.sha256(zip_bytes).hexdigest()

        priv_key = Ed25519PrivateKey.generate()
        pub_b64 = base64.b64encode(
            priv_key.public_key().public_bytes(Encoding.Raw, PublicFormat.Raw)
        ).decode("ascii")
        valid_sig = base64.b64encode(priv_key.sign(zip_bytes)).decode("ascii")
        bad_sig = base64.b64encode(priv_key.sign(b"tampered-payload")).decode("ascii")

        serve_dir = root / "www"
        serve_dir.mkdir()
        shutil.copy2(v2_zip, serve_dir / "Mars-0.4.0-arm64.zip")

        flaky_attempts = {"count": 0}

        class Handler(http.server.SimpleHTTPRequestHandler):
            def __init__(self, *a, **kw):
                super().__init__(*a, directory=str(serve_dir), **kw)

            def log_message(self, format, *args):  # noqa: A002
                pass

            def do_GET(self):
                if self.path == "/flaky.zip":
                    flaky_attempts["count"] += 1
                    if flaky_attempts["count"] == 1:
                        self.send_response(503)
                        self.end_headers()
                        self.wfile.write(b"Transient error")
                        return
                    self.path = "/Mars-0.4.0-arm64.zip"
                super().do_GET()

        httpd = socketserver.TCPServer(("127.0.0.1", 0), Handler)
        port = httpd.server_address[1]
        base_url = f"http://127.0.0.1:{port}"
        thread = threading.Thread(target=httpd.serve_forever, daemon=True)
        thread.start()

        try:
            gen = repo_root / "scripts" / "generate_appcast.py"
            subprocess.run(
                [
                    sys.executable,
                    str(gen),
                    "--version",
                    "0.4.0",
                    "--build",
                    "420",
                    "--download-url",
                    f"{base_url}/Mars-0.4.0-arm64.zip",
                    "--archive",
                    str(v2_zip),
                    "--ed-signature",
                    valid_sig,
                    "--notes",
                    "Native Software Update Engine verified.",
                    "--output",
                    str(serve_dir / "appcast-valid.xml"),
                ],
                check=True,
            )
            subprocess.run(
                [
                    sys.executable,
                    str(gen),
                    "--version",
                    "0.4.0",
                    "--build",
                    "420",
                    "--download-url",
                    f"{base_url}/Mars-0.4.0-arm64.zip",
                    "--length",
                    str(len(zip_bytes)),
                    "--sha256",
                    sha256_hex,
                    "--ed-signature",
                    bad_sig,
                    "--notes",
                    "Tampered signature test.",
                    "--output",
                    str(serve_dir / "appcast-badsig.xml"),
                ],
                check=True,
            )
            subprocess.run(
                [
                    sys.executable,
                    str(gen),
                    "--version",
                    "0.4.0",
                    "--build",
                    "420",
                    "--download-url",
                    f"{base_url}/flaky.zip",
                    "--archive",
                    str(v2_zip),
                    "--ed-signature",
                    valid_sig,
                    "--notes",
                    "Flaky download retry test.",
                    "--output",
                    str(serve_dir / "appcast-flaky.xml"),
                ],
                check=True,
            )

            env = os.environ.copy()
            proc = subprocess.run(
                [str(binary), base_url, pub_b64, str(v1_app)],
                capture_output=True,
                text=True,
                env=env,
            )
            print(proc.stdout, end="")
            if proc.returncode != 0:
                print(proc.stderr, file=sys.stderr)
                return proc.returncode

            # Wait up to 3 seconds for detached replacement script to finish swapping v1 -> v2.
            replaced = False
            for _ in range(30):
                plist_path = v1_app / "Contents" / "Info.plist"
                if plist_path.is_file():
                    with plist_path.open("rb") as handle:
                        info = plistlib.load(handle)
                    if (
                        info.get("CFBundleShortVersionString") == "0.4.0"
                        and info.get("CFBundleVersion") == "420"
                    ):
                        replaced = True
                        break
                time.sleep(0.1)

            if not replaced:
                print(
                    "FAIL: Disposable v1 app bundle was not upgraded to v2 (0.4.0 build 420)",
                    file=sys.stderr,
                )
                return 1
            if user_data.read_text(encoding="utf-8") != "encrypted-vault-sentinel":
                print("FAIL: User data was altered during update", file=sys.stderr)
                return 1
            print(
                "PASS: Disposable v1 (0.3.1) atomically upgraded to v2 (0.4.0 build 420) with user data intact"
            )
        finally:
            httpd.shutdown()
            httpd.server_close()

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
