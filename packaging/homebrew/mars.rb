cask "mars" do
  arch arm: "arm64"

  version "0.3.0"
  # Populated automatically by `.github/workflows/release.yml` from `SHA256SUMS`
  # when a signed macOS release archive is published.
  sha256 :no_check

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
