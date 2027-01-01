import AppKit
import CryptoKit
import Foundation
import SwiftUI

// MARK: - Focus Management (Phase M1)

extension View {
    /// Suppresses macOS automatic blue focus rings on pointer-activated controls
    /// without disabling keyboard navigation or VoiceOver accessibility.
    @ViewBuilder func marsFocus() -> some View {
        if #available(macOS 14, *) {
            focusEffectDisabled()
        } else {
            self
        }
    }
}

// MARK: - Unified Model Lifecycle & Registry (Phase B & Phase E)

enum ModelLifecycleState: String {
    case available = "Available"
    case downloading = "Downloading"
    case paused = "Paused"
    case verifying = "Verifying"
    case downloaded = "Downloaded"
    case compatible = "Compatible"
    case incompatible = "Incompatible"
    case loading = "Loading"
    case ready = "Ready"
    case generating = "Generating"
    case unloading = "Unloading"
    case unavailable = "Unavailable"
    case failed = "Failed"
    case restricted = "Restricted"
    case removed = "Removed"
}

enum ChatModels {
    /// Preferred trusted `llama-completion` executable for direct GGUF chat fallback.
    static var engine: String {
        ["/opt/homebrew/bin/llama-completion", "/usr/local/bin/llama-completion"]
            .first(where: FileManager.default.isExecutableFile) ?? ""
    }

    /// Preferred trusted `llama-server` executable for persistent local inference.
    static var serverEngine: String {
        ["/opt/homebrew/bin/llama-server", "/usr/local/bin/llama-server"]
            .first(where: FileManager.default.isExecutableFile) ?? ""
    }

    /// Filter out specialized non-chat models (embeddings, image/video/audio
    /// generation, live/realtime, computer-use, research agents, TTS, moderation)
    /// so ordinary chat requests never fail with HTTP 400 on incompatible endpoints.
    static func compatible(_ route: String, _ id: String) -> Bool {
        let name = id.lowercased()
        if route == "gemini" {
            let blockedGemini = [
                "antigravity", "deep-research", "computer-use", "robotics",
                "live-", "native-audio", "image", "imagen", "veo", "tts",
                "embedding", "aqa", "learnlm", "bisociate",
            ]
            if blockedGemini.contains(where: name.contains) { return false }
        }
        let blockedPrefixes = [
            "text-embedding-", "embedding-", "whisper-", "dall-e-",
            "gpt-image-", "tts-", "omni-moderation-", "text-moderation-",
            "sora-", "gpt-realtime", "gpt-4o-realtime", "gpt-4o-audio",
        ]
        if blockedPrefixes.contains(where: name.hasPrefix) { return false }
        if name.contains("rerank") || name.contains("embed") && !name.contains("chat") {
            return false
        }
        return true
    }

    /// Stable base64 preference key separating model identity from display formatting.
    static func key(_ catalog: Runner.ConnectedCatalog, _ id: String) -> String {
        Data((catalog.id + "|" + id).utf8).base64EncodedString()
    }

    /// Bounded read of `general.name` from a GGUF header (<= 8 KiB) so legacy
    /// SHA-256-named downloads recover human-readable model names without mapping weights.
    static func embeddedName(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 8192), data.starts(with: "GGUF".utf8) else { return nil }
        let field = Data([12, 0, 0, 0, 0, 0, 0, 0]) + Data("general.name".utf8) + Data([8, 0, 0, 0])
        guard let start = data.range(of: field)?.upperBound, start + 8 <= data.count else { return nil }
        let length = data[start..<(start + 8)].withUnsafeBytes { $0.loadUnaligned(as: UInt64.self).littleEndian }
        guard (1...256).contains(length), start + 8 + Int(length) <= data.count else { return nil }
        return String(data: data[(start + 8)..<(start + 8 + Int(length))], encoding: .utf8)
    }

    /// Consistent uppercase human-readable model display name across Chat, Marsian,
    /// selectors, and settings — never exposes raw SHA-256 hashes or internal prefixes.
    static func displayName(for modelID: String, filePath: String? = nil) -> String {
        var raw = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.hasPrefix("GGUF-") {
            raw = String(raw.dropFirst(5))
            // Strip trailing 12-hex content tag added for uniqueness.
            if let lastDash = raw.lastIndex(of: "-") {
                let tail = raw[raw.index(after: lastDash)...]
                if tail.count == 12 && tail.allSatisfy({ $0.isHexDigit }) {
                    raw = String(raw[..<lastDash])
                }
            }
        }
        if raw.lowercased().hasSuffix(".gguf") {
            raw = String(raw.dropLast(5))
        }
        if HubSidecar.digest(raw), let filePath {
            let url = URL(fileURLWithPath: filePath)
            if let recovered = embeddedName(url), !recovered.isEmpty {
                raw = recovered
            } else {
                raw = "LOCAL MODEL"
            }
        }
        if let slash = raw.lastIndex(of: "/") {
            raw = String(raw[raw.index(after: slash)...])
        }
        let cleaned = raw
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        return cleaned.isEmpty ? modelID.uppercased() : cleaned.uppercased()
    }

    /// Discover all regular, non-symlink GGUF files in `~/Library/Application Support/Mars/models`
    /// plus any user-scanned extra paths, mapping stable internal IDs to file paths.
    static func files(_ home: URL, extra: [String] = []) -> [String: String] {
        let dir = home.appendingPathComponent("models")
        let paths = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        var result = [String: String]()
        for path in Set(paths.map { dir.appendingPathComponent($0).path } + extra).sorted()
            where path.lowercased().hasSuffix(".gguf")
        {
            let url = URL(fileURLWithPath: path)
            guard let meta = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  meta.isRegularFile == true, meta.isSymbolicLink != true else { continue }
            let stem = url.deletingPathExtension().lastPathComponent
            let name = HubSidecar.read(dir, stem)?.file ?? (HubSidecar.digest(stem) ? embeddedName(url) : nil) ?? stem
            let tag = SHA256.hash(data: Data(path.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
            let label = HubSidecar.digest(name)
                ? "Local"
                : String(name.prefix(90)).replacingOccurrences(of: "[^a-zA-Z0-9_-]", with: "-", options: .regularExpression)
            result["GGUF-" + label + "-" + tag] = path
        }
        return result
    }

    static func local(_ files: [String: String]) -> [Runner.ConnectedCatalog] {
        files.isEmpty
            ? []
            : [.init(route: "gguf", slot: .primary, models: files.keys.sorted(), status: "On this Mac · GGUF")]
    }
}

// MARK: - Settings -> Chat Models (Phase E1 & E2)

struct ChatModelSettings: View {
    let home: URL
    @AppStorage("mars.chat.hidden") var hidden = ""
    @AppStorage("mars.chat.default") var preferred = ""
    @AppStorage("mars.marsian.default") var preferredMarsian = ""
    @AppStorage("mars.coding.default") var preferredCoding = ""
    @AppStorage("mars.planning.default") var preferredPlanning = ""
    @AppStorage("mars.local.default") var preferredLocal = ""
    @AppStorage("mars.favoriteModels") var favorites = ""
    @ViewState private var catalogs = [Runner.ConnectedCatalog]()
    @ViewState private var localPaths = [String: String]()
    @ViewState private var search = ""
    @ViewState private var compatibleOnly = true
    @ViewState private var downloadedOnly = false

    private func refresh() {
        localPaths = ChatModels.files(home)
        let routes = ModelRoute.routes("local", saved: UserDefaults.standard.string(forKey: "mars.gatewayBases") ?? "")
        catalogs = ChatModels.local(localPaths) + Runner.connectedCatalogs(addresses: Set(Credentials.accountNames() ?? []), routes: routes)
    }

    private var allVisibleOptions: [(key: String, label: String, isLocal: Bool)] {
        let hiddenSet = Set(hidden.split(separator: ",").map(String.init))
        var out = [(String, String, Bool)]()
        for catalog in catalogs {
            for id in catalog.models {
                if compatibleOnly && !ChatModels.compatible(catalog.route, id) { continue }
                let k = ChatModels.key(catalog, id)
                if hiddenSet.contains(k) { continue }
                let title = ChatModels.displayName(for: id, filePath: localPaths[id])
                let routeLabel = catalog.route == "gguf" ? "On this Mac" : ModelRoute.display(catalog.route)
                out.append((k, "\(title) · \(routeLabel)", catalog.route == "gguf" || catalog.route.hasPrefix("local")))
            }
        }
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Control which models appear in the Chat and Marsian model selectors, choose favorites, and configure independent defaults. Newly downloaded GGUF models appear immediately.")
                .font(.callout).foregroundStyle(.secondary)

            // Independent defaults (Phase E2)
            GroupBox("Default models") {
                VStack(alignment: .leading, spacing: 8) {
                    defaultPicker("Default Chat model", selection: $preferred, options: allVisibleOptions, followLabel: "Auto")
                    defaultPicker("Default Marsian model", selection: $preferredMarsian, options: allVisibleOptions, followLabel: "Follow Chat")
                    defaultPicker("Default Coding model", selection: $preferredCoding, options: allVisibleOptions, followLabel: "Follow Marsian")
                    defaultPicker("Default Planning model", selection: $preferredPlanning, options: allVisibleOptions, followLabel: "Follow Chat")
                    defaultPicker("Default Local model", selection: $preferredLocal, options: allVisibleOptions.filter(\.isLocal), followLabel: "Auto")
                }.padding(6)
            }

            HStack(spacing: 8) {
                TextField("Search models…", text: $search).textFieldStyle(.roundedBorder)
                Button("Refresh", action: refresh)
                Button("Show all") { hidden = "" }.disabled(hidden.isEmpty)
                Button("Hide all") {
                    var keys = [String]()
                    for catalog in catalogs {
                        for id in catalog.models where !compatibleOnly || ChatModels.compatible(catalog.route, id) {
                            keys.append(ChatModels.key(catalog, id))
                        }
                    }
                    hidden = Set(keys).sorted().joined(separator: ",")
                }
                Button("Reset") {
                    preferred = ""
                    preferredMarsian = ""
                    preferredCoding = ""
                    preferredPlanning = ""
                    preferredLocal = ""
                    hidden = ""
                }
            }

            HStack(spacing: 16) {
                Toggle("Compatible chat models only", isOn: $compatibleOnly)
                Toggle("Downloaded on this Mac only", isOn: $downloadedOnly)
            }.font(.caption)

            if catalogs.isEmpty {
                Text("Connect a provider in Providers & Accounts or download a GGUF in Models.")
                    .font(.callout).foregroundStyle(.secondary)
            }

            ForEach(catalogs) { catalog in
                if !downloadedOnly || catalog.route == "gguf" {
                    let ids = catalog.models.filter {
                        (!compatibleOnly || ChatModels.compatible(catalog.route, $0)) &&
                        (search.isEmpty || $0.localizedCaseInsensitiveContains(search) ||
                         ChatModels.displayName(for: $0, filePath: localPaths[$0]).localizedCaseInsensitiveContains(search))
                    }
                    if !ids.isEmpty {
                        Text((catalog.route == "gguf" ? "On this Mac" : ModelRoute.display(catalog.route)) + " · " + catalog.slot.rawValue)
                            .font(.subheadline.bold()).padding(.top, 4)
                        ForEach(ids, id: \.self) { id in
                            let key = ChatModels.key(catalog, id)
                            let display = ChatModels.displayName(for: id, filePath: localPaths[id])
                            HStack {
                                Toggle(display, isOn: Binding(
                                    get: { !hidden.split(separator: ",").contains(Substring(key)) },
                                    set: { show in
                                        var keys = Set(hidden.split(separator: ",").map(String.init))
                                        if show { keys.remove(key) } else {
                                            keys.insert(key)
                                            if preferred == key { preferred = "" }
                                        }
                                        hidden = keys.sorted().joined(separator: ",")
                                    }
                                ))
                                Spacer()
                                if catalog.route == "gguf" {
                                    Text(LocalInferenceManager.shared.activeModelPath == localPaths[id] && LocalInferenceManager.shared.state == .ready ? "Ready" : "Downloaded")
                                        .font(.caption2).foregroundStyle(.secondary)
                                }
                                Button {
                                    preferred = preferred == key ? "" : key
                                    hidden = hidden.split(separator: ",").filter { $0 != Substring(key) }.joined(separator: ",")
                                } label: {
                                    Image(systemName: preferred == key ? "star.fill" : "star")
                                }
                                .buttonStyle(.plain)
                                .help("Default for new chats")
                                .accessibilityLabel("Default for " + display)
                            }
                        }
                    }
                }
            }
        }.onAppear(perform: refresh)
    }

    @ViewBuilder
    private func defaultPicker(_ title: String, selection: Binding<String>, options: [(key: String, label: String, isLocal: Bool)], followLabel: String) -> some View {
        Picker(title, selection: selection) {
            Text(followLabel).tag("")
            ForEach(options, id: \.key) { item in
                Text(item.label).tag(item.key)
            }
        }
    }
}

// MARK: - Workspace Integration for Immediate Local Models & Visibility

extension Workspace {
    var chatFiles: [String: String] {
        _ = modelsRevision
        return ChatModels.files(home, extra: hubRunner.catalog?.models ?? [])
    }

    var visibleCatalogs: [Runner.ConnectedCatalog] {
        let hidden = Set(hiddenChats.split(separator: ",").map(String.init))
        return (ChatModels.local(chatFiles) + connectedCatalogs).compactMap { catalog in
            let ids = catalog.models.filter { ChatModels.compatible(catalog.route, $0) && !hidden.contains(ChatModels.key(catalog, $0)) }
            return ids.isEmpty ? nil : .init(route: catalog.route, slot: catalog.slot, models: ids, status: catalog.status)
        }
    }

    func chooseDefaultChat() {
        refreshConnectedCatalogs()
        let groups = visibleCatalogs
        if !preferredChat.isEmpty {
            for group in groups {
                if let id = group.models.first(where: { ChatModels.key(group, $0) == preferredChat }) {
                    selectConnected(group, id)
                    return
                }
            }
        }
        if groups.contains(where: { $0.route == provider && $0.slot == runner.slot && $0.models.contains(model) }) {
            if provider == "gguf", let path = chatFiles[model] {
                runner.localModel = path
                LocalInferenceManager.shared.warmGGUF(id: model, path: path)
            }
            return
        }
        if let firstGroup = groups.first, let firstModel = firstGroup.models.first {
            selectConnected(firstGroup, firstModel)
        } else {
            selectProvider("local")
        }
    }

    func useFile(_ path: String) {
        modelsRevision += 1
        guard let id = chatFiles.first(where: { $0.value == path })?.key else { return }
        runner.localModel = path
        if let catalog = ChatModels.local([id: path]).first {
            let key = ChatModels.key(catalog, id)
            hiddenChats = hiddenChats.split(separator: ",").filter { $0 != Substring(key) }.joined(separator: ",")
        }
        agentMode = false
        selectProvider("gguf", modelID: id)
        LocalInferenceManager.shared.warmGGUF(id: id, path: path)
        section = "Chat"
        showModelPopover = false
    }
}
