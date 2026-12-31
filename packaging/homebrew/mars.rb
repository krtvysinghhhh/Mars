cask "mars" do
  arch arm: "arm64"

  version "0.3.0"
  # Local ARM64 candidate 493c322. Refresh from the published ZIP if rebuilt.
  sha256 "4f80818bae1d2ed6115decaef996ca88148624a963c2b92de5296f3e8280e1bb"

  url "https://github.com/krtvysinghhhh/Mars/releases/download/v#{version}/Mars-#{version}-#{arch}.zip",
      verified: "github.com/krtvysinghhhh/Mars/"
  name "Mars"
  desc "Native macOS AI workspace and coding assistant with encrypted SQLCipher storage"
  homepage "https://github.com/krtvysinghhhh/Mars"

  depends_on arch: :arm64
  depends_on macos: ">= :ventura"

  app "Mars.app"

  zap trash: [
    "~/Library/Preferences/dev.mars.workspace.plist",
    "~/Library/Caches/dev.mars.workspace",
  ]

  caveats <<~EOS
    User data, encrypted SQLCipher vaults, downloaded models, and Keychain
    credentials are stored outside Mars.app and are preserved across upgrades
    and uninstalls.

    Development prereleases without a Developer ID certificate are ad-hoc
    signed; macOS Gatekeeper may require Right-click -> Open on first launch.
  EOS
end
