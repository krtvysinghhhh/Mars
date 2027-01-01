import pathlib
import plistlib
import runpy
import sys
import tempfile

root = pathlib.Path(__file__).resolve().parents[1]
stage = runpy.run_path(str(root / "scripts/firebase-config.py"))["stage"]
template = (root / "scripts/mac.sh").read_text().split("<<'PLIST'\n")[1].split("\nPLIST")[0]
with tempfile.TemporaryDirectory() as directory:
    contents = pathlib.Path(directory)
    (contents / "Resources").mkdir()
    info = contents / "Info.plist"
    info.write_text(template)
    source = pathlib.Path(sys.argv[1])
    config = plistlib.loads(source.read_bytes())
    wrong = contents / "wrong.plist"
    for key in ("PROJECT_ID", "BUNDLE_ID", "REVERSED_CLIENT_ID", "GOOGLE_APP_ID"):
        wrong.write_bytes(plistlib.dumps({**config, key: "wrong"}))
        try:
            stage(wrong, contents)
        except ValueError:
            continue
        raise AssertionError(key)
    assert info.read_text() == template
    stage(source, contents)
    result = plistlib.loads(info.read_bytes())
    assert [item["CFBundleURLSchemes"][0] for item in result["CFBundleURLTypes"]] == [
        "dev.mars.workspace.auth", config["REVERSED_CLIENT_ID"]]
    staged = plistlib.loads((contents / "Resources/GoogleService-Info.plist").read_bytes())
    assert staged["API_KEY"] == config["API_KEY"]
    assert staged["IS_ANALYTICS_ENABLED"] is False
    print("Firebase staging and four invalid configuration checks passed")
