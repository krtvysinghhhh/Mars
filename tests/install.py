"""Exercise installer rotation on disposable copies of the signed macOS build."""
import os
import shutil
import subprocess
import tempfile
from pathlib import Path


def fixture(root):
    for folder in ("scripts", "bin", "target"):
        (root / folder).mkdir()
    shutil.copy("scripts/install.sh", root / "scripts")
    # Never build recursively or touch the user's live applications.
    (root / "scripts/mac.sh").write_text("exit 0\n")
    (root / "assets").symlink_to(Path("assets").resolve())
    source = Path(os.environ.get("MARS_BUILD_DIR", "target")).resolve() / "Mars.app"
    (root / "target/Mars.app").symlink_to(source)
    ps = root / "bin/ps"
    ps.write_text('#!/bin/sh\necho "$TEST_LIVE"\n')
    ps.chmod(0o700)
    register = root / "bin/lsregister"
    register.write_text("""#!/bin/sh
echo "$1 $2" >> "$HOME/registrations"
if [ "$TEST_FAIL:$1" = register:-f ] && [ ! -e "$HOME/injected" ]; then
    touch "$HOME/injected"
    exit 1
fi
""")
    register.chmod(0o700)
    move = root / "bin/mv"
    move.write_text("""#!/bin/sh
case "$TEST_FAIL:$1" in
    stage:*/staged.app|rotate:*/copy/Mars.app)
        if [ ! -e "$HOME/injected" ]; then
            touch "$HOME/injected"
            exit 1
        fi ;;
esac
exec /bin/mv "$@"
""")
    move.chmod(0o700)

    dest = root / "Applications/Mars.app"
    old = root / "Applications/MARS.app"
    legacy = root / "Applications/.mars-previous.app"
    prev = root / "Library/Application Support/Mars/Backups.noindex/Mars.app"

    def install(live=None, fail="", ok=True, build_dir=None):
        env = dict(os.environ, HOME=str(root), PATH=f"{root}/bin:{os.environ['PATH']}", MARS_LSREGISTER=str(register),
                   MARS_BUILD_DIR=str(build_dir or root / "target"),
                   TEST_LIVE=str(live / "Contents/MacOS/Mars") if live else "", TEST_FAIL=fail)
        result = subprocess.run(["bash", "scripts/install.sh"], check=False, cwd=root, env=env,
                                capture_output=True, timeout=20)
        assert (result.returncode == 0) == ok, result.stderr
        if fail:
            (root / "injected").unlink()
        assert not list(prev.parent.glob(".mars-install.*"))
        if ok:
            assert dest.name in os.listdir(dest.parent) and old.name not in os.listdir(dest.parent)
            assert (root / "registrations").read_text().splitlines()[-1] == f"-f {dest}"

    install()
    first = dest.stat().st_ino
    for forbidden in (dest.parent, prev.parent):
        install(build_dir=forbidden, ok=False)
        assert dest.stat().st_ino == first
    install(live=dest, ok=False)
    assert dest.stat().st_ino == first
    dest.rename(old)
    install(live=old, ok=False)
    assert old.name in os.listdir(dest.parent)
    shutil.copytree(old, legacy)
    live_inode = legacy.stat().st_ino
    install(live=legacy)
    assert legacy.stat().st_ino == live_inode and prev.stat().st_ino != first
    backup = prev.stat().st_ino
    install(live=prev, ok=False)
    current = dest.stat().st_ino
    for failure in ("stage", "rotate", "register"):
        install(fail=failure, ok=False)
        assert dest.stat().st_ino == current and prev.stat().st_ino == backup
    install()
    assert not legacy.exists() and (prev.parent / "Legacy/Mars.app").is_dir()


with tempfile.TemporaryDirectory() as folder:
    fixture(Path(folder).resolve())
print("Installer rotation, active bundles and rollback recovery passed")
