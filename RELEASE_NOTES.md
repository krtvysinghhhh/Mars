# Mars 0.2.0

First integrated desktop release: the primary interface work and the
secondary coding-workspace/account work combined into one build.

## Highlights

- Text sizes Small / Medium / Large / Extra Large (Medium default), persisted
  and applied across chat, sidebar, composer and settings.
- Clean unboxed user messages; Return sends, Shift+Return for a new line;
  uppercase model display in the composer (stored model IDs unchanged).
- Fully aligned expanded/collapsed sidebar, borderless conversation search.
- Local account profile with versioned `.marsbackup` and plain JSON
  export/restore (no cloud sign-in required). Backups contain unencrypted
  conversation text — SHA-256 checksums verify integrity only; they are not
  encryption. Backups never include provider keys or Keychain items.
- Coding workspace: projects/folders, context references, Plan/Build agent
  modes with approvals, diff review, Git inspection, MCP and scheduling,
  revocation-capable chat sharing via the optional identity service.

## Signing

This build is **ad-hoc signed** (no Developer ID identity was available).
macOS Gatekeeper will warn on first launch ("unidentified developer" /
cannot verify). Right-click → Open, or remove quarantine manually if you
trust the source. It is published as a prerelease, not a notarized release.

Requires macOS 13.0 or later, Apple silicon (arm64).

## Install

```sh
brew tap krtvysinghhhh/mars
brew install --cask krtvysinghhhh/mars/mars
```

Or download `Mars-0.2.0-arm64.zip`, unzip, and move `Mars.app` to
Applications. Verify with `shasum -a 256 -c SHA256SUMS`.

## Upgrade / rollback

Upgrading with Homebrew (`brew upgrade --cask mars`) replaces only the app
bundle; your vault, conversations, models and Keychain items are untouched.
To roll back, reinstall the previous version from its GitHub release page
or restore the previous app bundle you kept aside.
