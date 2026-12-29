import AppKit
import Darwin
import Foundation
import SwiftUI
import Security
import LocalAuthentication
import Network
import CryptoKit
import UniformTypeIdentifiers

struct VaultControlsView: View {
    @ObservedObject var runner: Runner
    let home: URL
    @AppStorage("activeVault") private var activeVault = "history.mars"
    @ViewState private var vaults = [String]()
    var legacy: String { home.appendingPathComponent("history.sqlite").path }
    var vault: String {
        home.appendingPathComponent(Workspace.validVault(activeVault) ? activeVault : "history.mars").path
    }
    func refresh() {
        vaults = ((try? FileManager.default.contentsOfDirectory(atPath: home.path)) ?? [])
            .filter(Workspace.validVault).sorted()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Privacy & Storage").font(.headline)
            Text(home.path).font(.caption).textSelection(.enabled)
            Text(vaults.contains(activeVault) ? "Vault present · Verify to check integrity" : "Vault not initialized").font(.caption)
            if runner.vaultIssue != nil {
                Text("Storage could not be opened. Authorize the original key and verify this vault. If verification fails, restore a verified backup into a separate vault. Your existing files stay untouched.")
                    .font(.callout).foregroundColor(DesignTokens.error)
            }
            Text("Vaults and exports require this Mac’s Keychain entry. Losing it prevents recovery.")
                .font(.callout).foregroundColor(.secondary)
            if FileManager.default.fileExists(atPath: legacy) {
                Text("Legacy history is plaintext. Close older Mars windows before migration. The original stays on disk.")
                    .foregroundColor(.orange).font(.callout)
            }
            if !vaults.isEmpty {
                Picker("Active vault", selection: $activeVault) {
                    ForEach(vaults, id: \.self) { name in Text(name).tag(name) }
                }
            }
            HStack {
                if !vaults.contains("history.mars") {
                    Button(FileManager.default.fileExists(atPath: legacy) ? "Migrate a copy" : "Create encrypted vault") {
                        let path = home.appendingPathComponent("history.mars").path
                        runner.run(FileManager.default.fileExists(atPath: legacy) ? ["migrate", legacy, path] : ["init", path])
                    }
                }
                if vaults.contains(activeVault) {
                    Button("Authorize vault…") {
                        Task {
                            if await VaultKey.authorize() {
                                runner.run(["verify", vault])
                            } else { runner.reportVaultIssue(VaultKey.unavailable) }
                        }
                    }
                    Button("Verify") { runner.run(["verify", vault]) }
                    Button("Back up…") {
                        let panel = NSSavePanel()
                        panel.nameFieldStringValue = "Mars-backup.mars"
                        panel.message = "Choose a new file. This encrypted backup requires your original Keychain entry."
                        if panel.runModal() == .OK, let url = panel.url {
                            runner.run(["backup", vault, url.path])
                        }
                    }
                }
                Button("Restore a copy…") {
                    let panel = NSOpenPanel()
                    panel.message = "Restore an encrypted backup or export into a separate vault."
                    if panel.runModal() == .OK, let url = panel.url {
                        let name = "restored-" + UUID().uuidString + ".mars"
                        runner.run(["restore", url.path, home.appendingPathComponent(name).path])
                    }
                }
            }
            if !runner.output.isEmpty {
                Text(runner.output).font(.callout).foregroundColor(.secondary).textSelection(.enabled)
            }
        }
        .onAppear { refresh() }
        .onChange(of: runner.vaultRevision) { _ in refresh() }
    }
}
