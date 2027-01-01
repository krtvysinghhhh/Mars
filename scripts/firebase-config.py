"""Stage only the public Apple client configuration in a fresh Mars bundle."""

import pathlib
import plistlib
import sys


def stage(source, contents):
    info_path = contents / "Info.plist"
    info = plistlib.loads(info_path.read_bytes())
    config = plistlib.loads(source.read_bytes())
    keys = (
        "PROJECT_ID",
        "BUNDLE_ID",
        "CLIENT_ID",
        "REVERSED_CLIENT_ID",
        "API_KEY",
        "GOOGLE_APP_ID",
        "GCM_SENDER_ID",
    )
    if not all(isinstance(config.get(k), str) and config[k] for k in keys):
        raise ValueError("Incomplete Firebase client configuration")
    scheme = config["REVERSED_CLIENT_ID"]
    if (
        config["PROJECT_ID"] != "marsbykrtvysingh"
        or config["BUNDLE_ID"] != info["CFBundleIdentifier"]
        or config.get("IS_SIGNIN_ENABLED") is not True
        or not config["CLIENT_ID"].endswith(".apps.googleusercontent.com")
        or scheme != ".".join(reversed(config["CLIENT_ID"].split(".")))
        or not config["GOOGLE_APP_ID"].startswith(
            "1:" + config["GCM_SENDER_ID"] + ":ios:"
        )
    ):
        raise ValueError("Firebase configuration does not match Mars")
    public = {key: config[key] for key in keys}
    public.update(IS_SIGNIN_ENABLED=True, IS_ANALYTICS_ENABLED=False, PLIST_VERSION="1")
    info["CFBundleURLTypes"].append({"CFBundleURLSchemes": [scheme]})
    (contents / "Resources" / "GoogleService-Info.plist").write_bytes(
        plistlib.dumps(public)
    )
    info_path.write_bytes(plistlib.dumps(info))


if __name__ == "__main__":
    stage(pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]))
