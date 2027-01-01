# Mars macOS Firebase build

Run from the repository root with a current Apple configuration downloaded for dev.mars.workspace.

```sh
export MARS_FIREBASE_PLIST="$HOME/Downloads/GoogleService-Info.plist"
python3 tests/firebase_config.py "$MARS_FIREBASE_PLIST"
sh scripts/mac.sh
codesign --verify --strict --deep target/Mars.app
```

Keep the plist outside Git. Builds without the variable retain the previous local and optional identity service behavior. With the variable set, Google opens a system browser with PKCE. GitHub uses the registered OAuth app's Device Flow. No provider secret belongs in the app. Enter the code only at github.com/login/device. The client does not request repository permissions.

Firebase identity does not switch or isolate local vaults. Use separate macOS accounts for separate private data. The device stores the Firebase refresh token under a dedicated Keychain account when available, with a 30-day local restore window renewed on reconnect. Sign out replaces the saved value with an inert marker and disables restore on this Mac. Sign-out does not revoke other devices.

## Optional text size transfer

Review firebase/firestore.rules against the deployed rules before publishing. These rules assume a new database and grant no other access. Do not replace rules used by other applications. The only path is users/{uid}/preferences/appearance. Save writes a textSize enum and server timestamp. Restore applies that value locally. No automatic uploads, messages, credentials, telemetry or files are included.

## Manual acceptance

1. In an isolated macOS user profile, launch the packaged app offline and continue locally. Verify the existing local backup and restore controls.
2. Open Settings > Account. Cancel each provider and check the buttons recover. Complete Google login, relaunch and sign out. Repeat with GitHub, checking the OAuth app name.
3. After rules deployment save a text size, change it locally and restore. Verify an unrelated UID cannot read that document, list documents or overwrite it. Check the offline failure preserves the local value.
