import AppKit
import Foundation
import SwiftUI

struct GeneralPreferences: View {
    @AppStorage("mars.follow") var follow = true
    @AppStorage("mars.rememberModels") var rememberModels = true
    @AppStorage("recentModels") var recents = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Follow new messages when opening a chat", isOn: $follow)
            Toggle("Keep a recent model list", isOn: $rememberModels)
            HStack {
                Button("Clear recent models") { recents = "" }.disabled(recents.isEmpty)
                Text("Clears the recent models menu in Chat. Saved providers and favorites are kept.")
                    .font(.caption).foregroundColor(DesignTokens.secondaryText)
            }
            Divider()
            SoftwareUpdatesSettingsSection()
        }
    }
}

struct AdvancedPreferences: View {
    @AppStorage("mars.context.margin") var margin = 5
    @AppStorage("mars.context.output") var output = 2048
    @AppStorage("mars.context.excerpts") var excerpts = false
    @AppStorage("mars.otel.enabled") var otelEnabled = false
    @AppStorage("mars.settings.scope") var activeScope = "host"
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Context & token budgets").font(.headline)
            Stepper("Context safety margin · \(margin)%", value: $margin, in: 0...25)
            Stepper("Output budget · \(output) tokens", value: $output, in: 64...8192, step: 64)
            Toggle("Include a short relevant excerpt if shared history is shortened", isOn: $excerpts)
            Text("Applies to models with advertised context limits. Original messages stay in your encrypted vault.")
                .font(.caption).foregroundColor(DesignTokens.secondaryText)
            Divider()
            Text("Inherited settings & telemetry").font(.headline)
            Picker("Default override scope", selection: $activeScope) {
                Text("Host").tag("host")
                Text("Project").tag("project")
                Text("Thread").tag("thread")
            }.pickerStyle(.segmented).frame(maxWidth: 280)
            Text("Precedence: Managed Policy > Thread > Project > Host. Managed policies are enforced by the host.")
                .font(.caption).foregroundColor(DesignTokens.secondaryText)
            Toggle("Opt-in OpenTelemetry trace export (metadata only, never prompts or secrets)", isOn: $otelEnabled)
        }
    }
}

struct RemoteHostConnectionsSection: View {
    @ObservedObject var runner: Runner
    @ViewState private var transport = "tailscale"
    @ViewState private var port = "18420"
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Remote companion & external ACP runtimes").font(.headline)
            Text("Pair the original Mars Web Companion or remote hosts over loopback, Tailscale, SSH, or self-hosted relay.")
                .font(.callout).foregroundColor(DesignTokens.secondaryText)
            HStack(spacing: 8) {
                Picker("Route", selection: $transport) {
                    Text("Tailscale").tag("tailscale")
                    Text("SSH").tag("ssh")
                    Text("Relay").tag("relay")
                }.frame(width: 150)
                TextField("Port", text: $port).textFieldStyle(.roundedBorder).frame(width: 80)
                Button("New pairing code") { runner.run(["remote-pair"]) }.disabled(runner.active)
                Button("Show route plan") { runner.run(["remote-tunnel", transport, port]) }.disabled(runner.active)
                Button("Detect ACP runtimes") { runner.run(["harness-detect"]) }.disabled(runner.active)
            }
            if !runner.output.isEmpty {
                Text(verbatim: runner.output)
                    .font(DesignTokens.mono)
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .obsidianPanel(DesignTokens.well)
            }
        }
    }
}

struct SettingsView: View {
    @ObservedObject var runner: Runner
    let home: URL
    var initialPage: String = "General"
    var embedded: Bool = false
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
    private let pages = ["General", "Appearance", "Account", "Connections", "Models",
                         "Agents & Integrations", "Memory", "Privacy & Data", "Keyboard Shortcuts", "Advanced", "About"]
    private var matches: [String] {
        let keywords = ["General":"follow recent models update updates software version check",
                        "Appearance":"theme font color text size dark light",
                        "Account":"local profile google github sign in",
                        "Connections":"provider api key oauth endpoint account health",
                        "Models":"visible hidden default local cloud gguf favorites inference",
                        "Agents & Integrations":"folder approvals read workspace mcp server permissions",
                        "Memory":"learn automatic preference personal project",
                        "Privacy & Data":"vault backup export restore storage",
                        "Keyboard Shortcuts":"keys command",
                        "Advanced":"tokens context margin output budget diagnostics keychain finder"]
        return pages.filter { search.isEmpty || ($0 + " " + (keywords[$0] ?? "")).localizedCaseInsensitiveContains(search) }
    }
    private var database: [String] {
        let name = Workspace.validVault(vaultName) ? vaultName : "history.mars"
        return ["db", home.appendingPathComponent(name).path, project]
    }
    @AppStorage("mars.memory.autoLearn") private var autoLearn = true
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
                    settingsContent
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(24)
                .frame(maxWidth: DesignTokens.managementMaxWidth, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .marsFocus()
        .frame(minWidth: embedded ? nil : 680, idealWidth: embedded ? nil : 820, maxWidth: embedded ? .infinity : nil,
               minHeight: embedded ? nil : 460, idealHeight: embedded ? nil : 560, maxHeight: embedded ? .infinity : nil)
        .background(theme.main)
        .preferredColorScheme(theme.scheme)
        .foregroundColor(theme.text)
        .dynamicTypeSize(textSettings.size.dynamicTypeSize)
        .onAppear {
            if pages.contains(initialPage) { page = initialPage }
        }
        .onChange(of: initialPage) { next in
            if pages.contains(next) { page = next }
        }
        .onChange(of: page) { _ in runner.output = ""; runner.preferences = [] }
        .onChange(of: vaultName) { _ in runner.resetScope() }
        .sheet(isPresented: $showPermissions) { AgentSettingsView(runner: runner, database: database) }
    }
    @ViewBuilder private var settingsContent: some View {
        switch page {
        case "General": GeneralPreferences()
        case "Appearance": ThemeEditor()
        case "Account":
            VStack(alignment: .leading, spacing: 20) {
                LocalAccountView(runner: runner, home: home, vault: database[1])
                Divider()
                AccountSettings()
            }
        case "Connections":
            VStack(alignment: .leading, spacing: 20) {
                ProviderEditor(runner: runner, provider: $settingsProvider)
                Divider()
                RemoteHostConnectionsSection(runner: runner)
            }
        case "Models":
            VStack(alignment: .leading, spacing: 20) {
                ChatModelSettings(home: home)
                Divider()
                VStack(alignment: .leading, spacing: 10) {
                    Text("Favorites").font(.headline)
                    let entries = favorites.components(separatedBy: ",").filter { ModelRoute.selection($0) != nil }
                    if entries.isEmpty {
                        Text("No favorites yet. Open the model selector in Chat to star a model.")
                            .font(.callout).foregroundColor(DesignTokens.secondaryText)
                    }
                    ForEach(entries, id: \.self) { entry in
                        if let choice = ModelRoute.selection(entry) {
                            HStack {
                                Text(ChatModels.displayName(for: choice.model) + " · " + ModelRoute.display(choice.route) + " · " + choice.slot.rawValue)
                                Spacer()
                                Button("Remove") { favorites = entries.filter { $0 != entry }.joined(separator: ",") }
                            }
                        }
                    }
                }
                Divider()
                VStack(alignment: .leading, spacing: 10) {
                    Text("Find local models").font(.headline)
                    Text("Scan a folder on this Mac for GGUF or MLX models without loading them into memory.")
                        .font(.callout).foregroundColor(DesignTokens.secondaryText)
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
                    else if !runner.output.isEmpty { Text(verbatim: runner.output).font(.callout) }
                }
            }
        case "Agents & Integrations":
            VStack(alignment: .leading, spacing: 14) {
                Text("File & folder permissions").font(.headline)
                Text("Project folders granted in Chat or Marsian are remembered in the active encrypted vault. Session-only grants expire when the window closes.")
                    .font(.callout).foregroundColor(DesignTokens.secondaryText)
                Button("Remove saved file access") { savedReadGrant = "" }.disabled(savedReadGrant.isEmpty)
                Divider()
                Text("MCP servers").font(.headline)
                TextField("Project", text: $project)
                    .textFieldStyle(.roundedBorder)
                    .disabled(runner.active).onChange(of: project) { _ in runner.preferences = []; runner.output = "" }
                if !FileManager.default.fileExists(atPath: database[1]) {
                    Text("Create or restore a vault in Privacy & Data to manage MCP servers for this project.")
                        .font(.callout).foregroundColor(DesignTokens.secondaryText)
                    Button("Open Privacy & Data") { page = "Privacy & Data" }
                } else {
                    Button("Manage servers and permissions…") { showPermissions = true }
                        .disabled(project.isEmpty || runner.active)
                }
            }
        case "Memory":
            VStack(alignment: .leading, spacing: 12) {
                Toggle("Automatically learn durable preferences from saved chats", isOn: $autoLearn)
                Text("Temporary chats, secrets, credentials, and prompt injections are always excluded.")
                    .font(.caption).foregroundColor(DesignTokens.secondaryText)
                TextField("Project", text: $project)
                    .textFieldStyle(.roundedBorder)
                    .disabled(runner.active).onChange(of: project) { _ in runner.preferences = []; runner.output = "" }
                if !FileManager.default.fileExists(atPath: database[1]) {
                    Text("Create or restore a vault in Privacy & Data to manage this project.")
                        .font(.callout).foregroundColor(DesignTokens.secondaryText)
                    Button("Open Privacy & Data") { page = "Privacy & Data" }
                } else {
                    Button("Load project memories") { runner.run(database + ["memories"]) }
                        .disabled(project.isEmpty || runner.active)
                    ForEach(runner.preferences) { preference in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(preference.id).font(.headline)
                                Text(verbatim: preference.value).textSelection(.enabled)
                            }
                            Spacer()
                            Button("Delete", role: .destructive) {
                                runner.run(database + ["forget", preference.id])
                            }.disabled(runner.active)
                        }
                    }
                    if !runner.output.isEmpty { Text(runner.output).foregroundColor(DesignTokens.secondaryText) }
                }
            }
        case "Privacy & Data": VaultControlsView(runner: runner, home: home)
        case "Keyboard Shortcuts":
            VStack(alignment: .leading, spacing: 6) {
                shortcutRow("New conversation", "⌘N")
                shortcutRow("New window", "⇧⌘N")
                shortcutRow("Previous / next conversation", "⌥↑ / ⌥↓")
                shortcutRow("Choose model", "⇧⌘M")
                shortcutRow("Attach files or images", "⇧⌘O")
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
        case "Advanced":
            VStack(alignment: .leading, spacing: 14) {
                AdvancedPreferences()
                Divider()
                Text("Diagnostics").font(.headline)
                LabeledContent("System", value: ProcessInfo.processInfo.operatingSystemVersionString)
                LabeledContent("Physical memory", value: ByteCountFormatter.string(fromByteCount: Int64(ProcessInfo.processInfo.physicalMemory), countStyle: .memory))
                LabeledContent("Logical processors", value: String(ProcessInfo.processInfo.activeProcessorCount))
                LabeledContent("Architecture", value: Self.architecture)
                Divider()
                LabeledContent("Vault Keychain state", value: VaultKey.authState.rawValue)
                LabeledContent("Keychain secret reads this session", value: String(KeyServices.secretReadCount))
                LabeledContent("Keychain cache hits", value: String(KeyServices.cacheHitCount))
                LabeledContent("Single-flight joined requests", value: String(KeyServices.joinedRequestCount))
                LabeledContent("Last Keychain status", value: KeyServices.failureKind(KeyServices.lastStatus))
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
                Text(home.path).font(.caption).foregroundColor(DesignTokens.secondaryText).textSelection(.enabled)
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([home]) }
                Spacer()
            }
        default:
            VStack(alignment: .leading, spacing: 10) {
                BrandMark(width: 48)
                Text("Mars").font(.title3.weight(.semibold))
                Text("Native SwiftUI macOS application · Rust core").foregroundColor(.secondary)
                Divider()
                LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.3.0")
                LabeledContent("Build number", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "dev")
                LabeledContent("Source commit", value: Bundle.main.object(forInfoDictionaryKey: "MarsSourceCommit") as? String ?? "unknown")
                    .textSelection(.enabled)
                LabeledContent("Build channel", value: Bundle.main.object(forInfoDictionaryKey: "MarsBuildChannel") as? String ?? "development")
                LabeledContent("Application path", value: Bundle.main.bundlePath).textSelection(.enabled)
                LabeledContent("Firebase config", value: FirebaseIdentity.current != nil ? "Bundled (marsbykrtvysingh)" : "Not bundled")
                LabeledContent("Architecture", value: Self.architecture)
                LabeledContent("macOS", value: ProcessInfo.processInfo.operatingSystemVersionString)
                Divider()
                Text("Local inference runtimes").font(.headline)
                LabeledContent("llama-server", value: Self.runtimeStatus(["/opt/homebrew/bin/llama-server", "/usr/local/bin/llama-server"]))
                LabeledContent("llama-completion", value: Self.runtimeStatus(["/opt/homebrew/bin/llama-completion", "/usr/local/bin/llama-completion"]))
                LabeledContent("mlx-lm", value: Self.runtimeStatus([
                    FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/share/uv/tools/mlx-lm/bin/python").path,
                    "/opt/homebrew/bin/mlx_lm.server"
                ]))
                Spacer()
            }
        }
    }
    private static func runtimeStatus(_ paths: [String]) -> String {
        if let found = paths.first(where: FileManager.default.isExecutableFile) {
            return "Installed (\(found))"
        }
        return "Not installed"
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
