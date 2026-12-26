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
    (root / "target/Mars.app").symlink_to(Path("target/Mars.app").resolve())
    ps = root / "bin/ps"
    ps.write_text('#!/bin/sh\necho "$TEST_LIVE"\n')
    ps.chmod(0o700)
    move = root / "bin/mv"
    move.write_text("""#!/bin/sh
case "$TEST_FAIL:$1" in
    stage:*/staged.app|rotate:*/rollback.app)
        if [ ! -e "$HOME/injected" ]; then
            touch "$HOME/injected"
            exit 1
        fi ;;
esac
exec /bin/mv "$@"
""")
    move.chmod(0o700)

    dest = root / "Applications/MARS.app"
    prev = root / "Applications/.mars-previous.app"

    def install(live=None, fail="", ok=True):
        env = dict(os.environ, HOME=str(root), PATH=f"{root}/bin:{os.environ['PATH']}",
                   TEST_LIVE=str(live / "Contents/MacOS/Mars") if live else "", TEST_FAIL=fail)
        result = subprocess.run(["bash", "scripts/install.sh"], check=False, cwd=root, env=env,
                                capture_output=True, timeout=20)
        assert (result.returncode == 0) == ok, result.stderr
        if fail:
            (root / "injected").unlink()
        assert not list(dest.parent.glob(".mars-install.*"))

    install()
    first = dest.stat().st_ino
    install(live=dest, ok=False)
    assert dest.stat().st_ino == first
    install()
    assert prev.stat().st_ino == first
    install(live=prev)
    assert prev.stat().st_ino == first
    current = dest.stat().st_ino
    for failure in ("stage", "rotate"):
        install(fail=failure, ok=False)
        assert dest.stat().st_ino == current and prev.stat().st_ino == first
    (prev / "different").touch()
    install(live=prev, ok=False)
    assert (prev / "different").exists() and dest.stat().st_ino == current


with tempfile.TemporaryDirectory() as folder:
    fixture(Path(folder).resolve())
print("Installer rotation, active bundles and rollback recovery passed")
