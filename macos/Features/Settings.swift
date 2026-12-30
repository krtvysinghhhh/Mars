import AppKit
import Foundation
import SwiftUI

struct GeneralPreferences: View {
    @AppStorage("mars.chat.learn") var learn = true
    @AppStorage("mars.follow") var follow = true
    @AppStorage("mars.context.margin") var margin = 5
    @AppStorage("mars.context.output") var output = 2048
    @AppStorage("mars.context.excerpts") var excerpts = false
    @AppStorage("mars.rememberModels") var rememberModels = true
    @AppStorage("recentModels") var recents = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Follow new messages when opening a chat", isOn: $follow)
            Toggle("Learn preferences from saved chats", isOn: $learn)
            Text("Saves short statements like “I prefer…” in project Memory. Temporary chats are excluded. Review or delete memories in Memory.").font(.caption).foregroundStyle(.secondary)
            Toggle("Keep a recent model list", isOn: $rememberModels)
            Stepper("Context safety margin · \(margin)%", value: $margin, in: 0...25)
            Stepper("Output budget · \(output) tokens", value: $output, in: 64...8192, step: 64)
            Toggle("Include a short relevant excerpt if shared history is shortened", isOn: $excerpts)
            Text("Applies to models with advertised limits. Original messages stay in the vault.").font(.caption)
            Button("Clear recent models") { recents = "" }.disabled(recents.isEmpty)
        }
    }
}

struct SettingsView: View {
    @ObservedObject var runner: Runner
    let home: URL
    @ViewState private var settingsProvider = "local"
    @ViewState private var page = "General"
    @ViewState private var project = "personal"
    @ViewState private var showPermissions = false
    @AppStorage("activeVault") private var vaultName = "history.mars"
    @ViewState private var search = ""
    @AppStorage("mars.agent.localReadGrant") private var savedReadGrant = ""
    @AppStorage("mars.favoriteModels") private var favorites = ""
    @ObservedObject private var theme = MarsTheme.shared
    @ObservedObject private var textSettings = TextSettings.shared
    private let pages = ["General", "Chat models", "Local Account", "Account", "Appearance", "Providers & Accounts", "Models", "Local Inference",
                         "Agent & Tools", "MCP", "Memory", "Privacy & Data", "Shortcuts", "Diagnostics", "About"]
    private var matches: [String] {
        let keywords = ["General":"tokens context history output", "Appearance":"theme font color",
                        "Providers & Accounts":"model key connection endpoint", "Agent & Tools":"folder approvals read workspace",
                        "MCP":"server permissions", "Privacy & Data":"vault backup export restore storage"]
        return pages.filter { search.isEmpty || ($0 + " " + (keywords[$0] ?? "")).localizedCaseInsensitiveContains(search) }
    }
    private var database: [String] {
        let name = Workspace.validVault(vaultName) ? vaultName : "history.mars"
        return ["db", home.appendingPathComponent(name).path, project]
    }
    var body: some View {
        HStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                TextField("Search settings", text: $search).accessibilityLabel("Search settings")
                if matches.isEmpty { Text("No matching settings").foregroundColor(.secondary) }
                ForEach(matches, id: \.self) { title in
                    Button { page = title } label: {
                        Text(title).frame(maxWidth: .infinity, alignment: .leading).padding(8)
                            .background(page == title ? theme.accent.opacity(0.15) : .clear,
                                        in: RoundedRectangle(cornerRadius: 7))
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(runner.active)
                }
                }.padding(12)
            }.frame(width: 205).background(theme.sidebar)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(page).font(DesignTokens.heading)
                    Text(["Memory","MCP"].contains(page) ? "Project settings" :
                         page == "Providers & Accounts" ? "Provider and account" : "This Mac")
                        .font(.callout).foregroundColor(.secondary)
                    settingsContent
                        .fixedSize(horizontal: false, vertical: true)
                }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .marsFocus().frame(width: 820, height: 550).background(theme.main)
        .preferredColorScheme(theme.scheme)
        .foregroundColor(theme.text)
        .dynamicTypeSize(textSettings.size.dynamicTypeSize)
        .onChange(of: page) { _ in runner.output = ""; runner.preferences = [] }
        .onChange(of: vaultName) { _ in runner.resetScope() }
        .sheet(isPresented: $showPermissions) { AgentSettingsView(runner: runner, database: database) }
    }
    @ViewBuilder private var settingsContent: some View {
        switch page {
        case "Privacy & Data": VaultControlsView(runner: runner, home: home)
        case "Local Account": LocalAccountView(runner: runner, home: home, vault: database[1])
        case "General": GeneralPreferences()
        case "Appearance": ThemeEditor()
        case "Account":
            AccountSettings()
        case "Providers & Accounts": ProviderEditor(runner: runner, provider: $settingsProvider)
        case "Chat models": ChatModelSettings(home: home)
        case "Models":
            Text("Favorites").font(.headline)
            let entries = favorites.components(separatedBy: ",").filter { ModelRoute.selection($0) != nil }
            if entries.isEmpty { Text("No favorites yet. Open the model selector in Chat to add one.").foregroundColor(.secondary) }
            ForEach(entries, id: \.self) { entry in
                if let choice = ModelRoute.selection(entry) {
                    HStack {
                        Text(choice.model + " · " + choice.route + " · " + choice.slot.rawValue)
                        Spacer()
                        Button("Remove") { favorites = entries.filter { $0 != entry }.joined(separator: ",") }
                    }
                }
            }
        case "Agent & Tools":
            Text("Choose a project folder from the chat tools menu. The active folder belongs to that window. Saved folders are stored in the project vault.")
            Button("Revoke remembered local reads") { savedReadGrant = "" }.disabled(savedReadGrant.isEmpty)
            Text("Session grants are separate. Revoke those in the active agent panel.")
        case "Memory", "MCP":
            TextField("Project", text: $project)
                .disabled(runner.active).onChange(of: project) { _ in runner.preferences = []; runner.output = "" }
            if !FileManager.default.fileExists(atPath: database[1]) {
                Text("Create or restore a vault in Privacy & Data to manage this project.")
                    .foregroundColor(DesignTokens.secondaryText)
                Button("Open Privacy & Data") { page = "Privacy & Data" }
            }
            if page == "MCP" {
                Button("Manage servers and permissions…") { showPermissions = true }
                    .disabled(project.isEmpty || runner.active || !FileManager.default.fileExists(atPath: database[1]))
            } else {
                Button("Load project memories") { runner.run(database + ["memories"]) }
                    .disabled(project.isEmpty || runner.active || !FileManager.default.fileExists(atPath: database[1]))
                ForEach(runner.preferences) { preference in
                    Text(preference.id).font(.headline)
                    Text(verbatim: preference.value).textSelection(.enabled)
                }
                Text(runner.output).foregroundColor(.secondary)
            }
        case "Local Inference":
            VStack(alignment: .leading, spacing: 12) {
                        Text("Discover local GGUF files").font(DesignTokens.heading)
                        Text("Open Chat to use downloaded GGUF models. Manage visibility and defaults in Chat models.")
                        Button("Scan local folder…") { runner.chooseModelFolder() }.disabled(runner.active)
                        if let catalog = runner.catalog {
                            LazyVStack(alignment: .leading, spacing: 8) {
                                ForEach(catalog.models, id: \.self) { path in
                                    HStack {
                                        Text(verbatim: path).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                                        Spacer()
                                        Button("Reveal") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
                                    }.padding(8).obsidianPanel()
                                }
                            }
                            Button("Clear list") { runner.catalog = nil; runner.output = "" }
                        }
                        if runner.active { ProgressView() }
                        else if !runner.output.isEmpty { Text(verbatim: runner.output) }
            }
        case "Shortcuts":
            VStack(alignment: .leading, spacing: 6) {
                Text("Keyboard shortcuts").font(.headline)
                shortcutRow("New conversation", "⌘N")
                shortcutRow("New window", "⇧⌘N")
                shortcutRow("Previous / next conversation", "⌥↑ / ⌥↓")
                shortcutRow("Choose model", "⇧⌘M")
                shortcutRow("Attach text or source", "⇧⌘O")
                shortcutRow("Command palette", "⌘K")
                shortcutRow("Search conversations", "⌘F")
                shortcutRow("Settings", "⌘,")
                shortcutRow("Coding workspace", "⌘2")
                shortcutRow("Research", "⌘3")
                shortcutRow("Tasks", "⌘4")
                shortcutRow("Toggle sidebar", "⌘/")
                shortcutRow("Toggle inspector", "⌘\\")
                shortcutRow("Send message", "Return")
                shortcutRow("New line in message", "⇧Return")
                shortcutRow("Stop generating", "⌘. / Esc")
                Spacer()
            }
        case "Diagnostics":
            VStack(alignment: .leading, spacing: 12) {
                LabeledContent("System", value: ProcessInfo.processInfo.operatingSystemVersionString)
                LabeledContent("Physical memory", value: ByteCountFormatter.string(fromByteCount: Int64(ProcessInfo.processInfo.physicalMemory), countStyle: .memory))
                LabeledContent("Logical processors", value: String(ProcessInfo.processInfo.activeProcessorCount))
                LabeledContent("Architecture", value: Self.architecture)
                Divider()
                LabeledContent("Keychain secret reads this session", value: String(KeyServices.secretReadCount))
                if let first = runner.lastSendTiming.firstTokenMs {
                    LabeledContent("Last send: first token", value: String(format: "%.0f ms", first))
                }
                if let total = runner.lastSendTiming.totalMs {
                    LabeledContent("Last send: total", value: String(format: "%.0f ms", total))
                }
                if runner.lastSendTiming.credentialReads > 0 {
                    LabeledContent("Last send: credential reads", value: String(runner.lastSendTiming.credentialReads))
                }
                Text("Application data").font(.headline)
                Text(home.path).textSelection(.enabled)
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([home]) }
                Spacer()
            }
        default:
            VStack(alignment: .leading, spacing: 8) {
                BrandMark(width: 48)
                Text("Mars").font(.title3.weight(.semibold))
                Text("Version 0.2.0").foregroundColor(.secondary)
                Text("Build \(Bundle.main.object(forInfoDictionaryKey: "MarsSourceCommit") as? String ?? "unknown")")
                    .font(.caption).foregroundColor(.secondary).textSelection(.enabled)
                Text("Native SwiftUI client · Rust helper").foregroundColor(.secondary)
                Spacer()
            }
        }
    }
    private static var architecture: String {
        #if arch(arm64)
        return "arm64"
        #else
        return "x86_64"
        #endif
    }
    func shortcutRow(_ label: String, _ keys: String) -> some View {
        HStack { Text(label); Spacer(); Text(keys).foregroundColor(.secondary).monospaced() }
            .font(.callout)
    }
}
