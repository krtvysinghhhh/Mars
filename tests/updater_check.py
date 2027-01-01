#!/usr/bin/env python3
"""Production hardening verification harness for Mars SoftwareUpdateManager & appcast."""

from __future__ import annotations

import base64
import hashlib
import http.server
import plistlib
import shutil
import socketserver
import subprocess
import sys
import tempfile
import threading
import zipfile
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
    gen = repo_root / "scripts" / "generate_appcast.py"

    with tempfile.TemporaryDirectory(prefix="mars-updater-hardening-") as tmp:
        root = Path(tmp)
        v2_app = root / "v2" / "Mars.app"
        make_disposable_app(v2_app, "0.4.0", "420")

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

        # Verify generate_appcast.py rejects unsigned production appcast (--require-signature)
        unsigned_res = subprocess.run(
            [
                sys.executable,
                str(gen),
                "--version",
                "0.4.0",
                "--build",
                "420",
                "--download-url",
                "https://example.com/Mars-0.4.0-arm64.zip",
                "--archive",
                str(v2_zip),
                "--require-signature",
                "--output",
                str(root / "unsigned.xml"),
            ],
            capture_output=True,
            text=True,
        )
        if unsigned_res.returncode == 0:
            raise SystemExit(
                "FAIL: generate_appcast.py allowed unsigned production appcast"
            )
        print(
            "PASS: generate_appcast.py fails closed when --require-signature is set without EdDSA signature"
        )

        # Verify generate_appcast.py rejects zip with path traversal
        evil_zip = root / "evil.zip"
        with zipfile.ZipFile(evil_zip, "w") as zf:
            zf.writestr("../escape.txt", "bad")
        evil_res = subprocess.run(
            [
                sys.executable,
                str(gen),
                "--version",
                "0.4.0",
                "--build",
                "420",
                "--download-url",
                "https://example.com/evil.zip",
                "--archive",
                str(evil_zip),
                "--ed-signature",
                "AAAA",
                "--output",
                str(root / "evil.xml"),
            ],
            capture_output=True,
            text=True,
        )
        if evil_res.returncode == 0:
            raise SystemExit("FAIL: generate_appcast.py allowed zip path traversal")
        print("PASS: generate_appcast.py rejects zip traversal archive")

        # Build synthetic Homebrew Caskroom fixture (proving symlink + .metadata receipt check)
        installed_app = root / "Installed" / "Mars.app"
        unrelated_app = root / "Unrelated" / "Mars.app"
        installed_app.mkdir(parents=True)
        unrelated_app.mkdir(parents=True)
        caskroom_meta = root / "Caskroom" / "mars" / ".metadata" / "0.3.1"
        caskroom_ver = root / "Caskroom" / "mars" / "0.3.1"
        caskroom_meta.mkdir(parents=True)
        caskroom_ver.mkdir(parents=True)
        (caskroom_ver / "Mars.app").symlink_to(installed_app)

        priv_key = Ed25519PrivateKey.generate()
        pub_b64 = base64.b64encode(
            priv_key.public_key().public_bytes(Encoding.Raw, PublicFormat.Raw)
        ).decode("ascii")
        valid_sig = base64.b64encode(priv_key.sign(zip_bytes)).decode("ascii")
        bad_sig = base64.b64encode(priv_key.sign(b"tampered-payload")).decode("ascii")

        serve_dir = root / "www"
        serve_dir.mkdir()
        shutil.copy2(v2_zip, serve_dir / "Mars-0.4.0-arm64.zip")

        class Handler(http.server.SimpleHTTPRequestHandler):
            def __init__(self, *a, **kw):
                super().__init__(*a, directory=str(serve_dir), **kw)

            def log_message(self, format, *args):  # noqa: A002
                pass

        httpd = socketserver.TCPServer(("127.0.0.1", 0), Handler)
        port = httpd.server_address[1]
        base_url = f"http://127.0.0.1:{port}"
        thread = threading.Thread(target=httpd.serve_forever, daemon=True)
        thread.start()

        try:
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
                    "--require-signature",
                    "--notes",
                    "Sparkle 2 production hardening verified.",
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

            proc = subprocess.run(
                [str(binary), base_url, pub_b64, str(v2_zip), str(root)],
                capture_output=True,
                text=True,
            )
            print(proc.stdout, end="")
            if proc.returncode != 0:
                print(proc.stderr, file=sys.stderr)
                return proc.returncode
        finally:
            httpd.shutdown()
            httpd.server_close()

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
