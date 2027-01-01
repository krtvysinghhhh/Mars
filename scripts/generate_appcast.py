#!/usr/bin/env python3
"""Generate and validate a Sparkle 2 compatible appcast.xml for Mars."""

from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import zipfile
from dataclasses import dataclass
from pathlib import Path
from xml.sax.saxutils import escape

APPCAST_HEADER = """<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0"
     xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"
     xmlns:dc="http://purl.org/dc/elements/1.1/"
     xmlns:mars="https://marsbykrtvysingh.web.app/ns/mars">
  <channel>
    <title>Mars Releases</title>
    <link>https://marsbykrtvysingh.web.app/</link>
    <description>Signed native macOS updates for Mars.</description>
    <language>en</language>
"""

APPCAST_FOOTER = """  </channel>
</rss>
"""


@dataclass(frozen=True)
class ReleaseMeta:
    version: str
    build_number: int
    download_url: str
    length_bytes: int
    ed_signature: str
    sha256: str
    min_os: str
    arch: str
    channel: str
    notes: str
    release_notes_url: str
    pub_date: str


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(65536), b""):
            digest.update(chunk)
    return digest.hexdigest()


def validate_zip_archive(path: Path) -> None:
    """Reject zip traversal, absolute paths, and symlinks escaping the bundle root."""
    with zipfile.ZipFile(path, "r") as zf:
        for info in zf.infolist():
            name = info.filename
            if (
                name.startswith("/")
                or name.startswith("\\")
                or ".." in Path(name).parts
            ):
                raise SystemExit(f"Unsafe zip member path rejected: {name}")
            mode = (info.external_attr >> 16) & 0o170000
            if mode == 0o120000:
                target = zf.read(info).decode("utf-8", errors="replace").strip()
                if target.startswith("/"):
                    raise SystemExit(
                        f"Absolute symlink rejected in archive: {name} -> {target}"
                    )
                resolved = (Path(name).parent / target).as_posix()
                if resolved.startswith("..") or "/../" in f"/{resolved}/":
                    raise SystemExit(
                        f"Escaping symlink rejected in archive: {name} -> {target}"
                    )


def build_item(meta: ReleaseMeta) -> str:
    escaped_notes = escape(meta.notes.strip())
    escaped_url = escape(meta.download_url, {'"': "&quot;"})
    escaped_sig = escape(meta.ed_signature, {'"': "&quot;"})
    escaped_sha = escape(meta.sha256, {'"': "&quot;"})
    escaped_arch = escape(meta.arch, {'"': "&quot;"})
    escaped_notes_url = escape(meta.release_notes_url)
    channel_tag = (
        f"\n      <sparkle:channel>{escape(meta.channel)}</sparkle:channel>"
        if meta.channel and meta.channel != "stable"
        else ""
    )
    return f"""    <item>
      <title>Mars {escape(meta.version)}</title>
      <pubDate>{escape(meta.pub_date)}</pubDate>
      <sparkle:version>{meta.build_number}</sparkle:version>
      <sparkle:shortVersionString>{escape(meta.version)}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>{escape(meta.min_os)}</sparkle:minimumSystemVersion>{channel_tag}
      <sparkle:releaseNotesLink>{escaped_notes_url}</sparkle:releaseNotesLink>
      <mars:arch>{escape(meta.arch)}</mars:arch>
      <mars:sha256>{escape(meta.sha256)}</mars:sha256>
      <description><![CDATA[{escaped_notes}]]></description>
      <enclosure url="{escaped_url}"
                 length="{meta.length_bytes}"
                 type="application/octet-stream"
                 sparkle:version="{meta.build_number}"
                 sparkle:shortVersionString="{escape(meta.version)}"
                 sparkle:edSignature="{escaped_sig}"
                 mars:sha256="{escaped_sha}"
                 mars:arch="{escaped_arch}" />
    </item>
"""


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Generate Sparkle 2 appcast.xml for Mars."
    )
    parser.add_argument(
        "--version", required=True, help="Semantic version (e.g. 0.4.0)"
    )
    parser.add_argument(
        "--build", required=True, type=int, help="Monotonic CFBundleVersion integer"
    )
    parser.add_argument(
        "--download-url", required=True, help="HTTPS URL to signed Mars zip archive"
    )
    parser.add_argument(
        "--archive",
        type=Path,
        help="Local archive path for size, SHA-256, and zip safety validation",
    )
    parser.add_argument(
        "--length",
        type=int,
        default=0,
        help="Archive byte length if --archive is omitted",
    )
    parser.add_argument(
        "--sha256",
        default="",
        help="Archive SHA-256 hex digest if --archive is omitted",
    )
    parser.add_argument(
        "--ed-signature", default="", help="Base64 Sparkle EdDSA signature"
    )
    parser.add_argument(
        "--require-signature",
        action="store_true",
        help="Fail closed if --ed-signature is missing",
    )
    parser.add_argument("--min-os", default="13.0", help="Minimum macOS version")
    parser.add_argument("--arch", default="arm64", help="Target architecture")
    parser.add_argument(
        "--channel", default="stable", help="Update channel (stable or development)"
    )
    parser.add_argument(
        "--notes-file", type=Path, help="Markdown/text release notes file"
    )
    parser.add_argument("--notes", default="", help="Inline release notes text")
    parser.add_argument(
        "--release-notes-url",
        default="https://github.com/krtvysinghhhh/Mars/releases",
        help="Public release notes URL",
    )
    parser.add_argument(
        "--output", required=True, type=Path, help="Destination appcast.xml path"
    )
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    if not args.download_url.startswith(
        "https://"
    ) and not args.download_url.startswith("http://127.0.0.1"):
        raise SystemExit("Download URL must use HTTPS.")
    if args.require_signature and not args.ed_signature.strip():
        raise SystemExit(
            "Refusing to generate production appcast without a Sparkle EdDSA signature."
        )

    length_bytes = args.length
    digest = args.sha256
    if args.archive:
        if not args.archive.is_file():
            raise SystemExit(f"Archive not found: {args.archive}")
        validate_zip_archive(args.archive)
        length_bytes = args.archive.stat().st_size
        digest = sha256_file(args.archive)

    notes = args.notes
    if args.notes_file and args.notes_file.is_file():
        notes = args.notes_file.read_text(encoding="utf-8")
    if not notes.strip():
        notes = f"Mars {args.version} for Apple Silicon macOS."

    pub_date = dt.datetime.now(dt.timezone.utc).strftime("%a, %d %b %Y %H:%M:%S +0000")
    meta = ReleaseMeta(
        version=args.version,
        build_number=args.build,
        download_url=args.download_url,
        length_bytes=length_bytes,
        ed_signature=args.ed_signature,
        sha256=digest,
        min_os=args.min_os,
        arch=args.arch,
        channel=args.channel,
        notes=notes,
        release_notes_url=args.release_notes_url,
        pub_date=pub_date,
    )
    xml = APPCAST_HEADER + build_item(meta) + APPCAST_FOOTER
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(xml, encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
