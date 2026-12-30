import SwiftUI
import CryptoKit

extension View {
    @ViewBuilder func marsFocus() -> some View {
        if #available(macOS 14, *) { focusEffectDisabled() } else { self }
    }
}

enum ChatModels {
    static var engine: String {
        ["/opt/homebrew/bin/llama-completion", "/usr/local/bin/llama-completion"]
            .first(where: FileManager.default.isExecutableFile) ?? ""
    }

    static func compatible(_ route: String, _ id: String) -> Bool {
        let name = id.lowercased()
        if route == "gemini" && ["antigravity", "deep-research", "computer-use", "robotics", "live-", "native-audio", "image", "tts"].contains(where: name.contains) { return false }
        return !["text-embedding-", "whisper-", "dall-e-", "gpt-image-", "tts-", "omni-moderation-"].contains(where: name.hasPrefix)
    }

    static func key(_ catalog: Runner.ConnectedCatalog, _ id: String) -> String {
        Data((catalog.id + "|" + id).utf8).base64EncodedString()
    }

    // Older downloads have only a content digest. Read a bounded GGUF string
    // field for display, without mapping the weights into the UI process.
    static func embeddedName(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 8192), data.starts(with: "GGUF".utf8) else { return nil }
        let field = Data([12,0,0,0,0,0,0,0]) + Data("general.name".utf8) + Data([8,0,0,0])
        guard let start = data.range(of: field)?.upperBound, start + 8 <= data.count else { return nil }
        let length = data[start..<(start+8)].withUnsafeBytes { $0.loadUnaligned(as: UInt64.self).littleEndian }
        guard (1...256).contains(length), start + 8 + Int(length) <= data.count else { return nil }
        return String(data: data[(start+8)..<(start+8+Int(length))], encoding: .utf8)
    }

    static func files(_ home: URL, extra: [String] = []) -> [String:String] {
        let dir = home.appendingPathComponent("models")
        let paths = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        var result = [String:String]()
        for path in Set(paths.map({ dir.appendingPathComponent($0).path }) + extra).sorted() where path.lowercased().hasSuffix(".gguf") {
            let url = URL(fileURLWithPath: path)
            guard let meta = try? url.resourceValues(forKeys: [.isRegularFileKey,.isSymbolicLinkKey]), meta.isRegularFile == true, meta.isSymbolicLink != true else { continue }
            let stem = url.deletingPathExtension().lastPathComponent
            let name = HubSidecar.read(dir, stem)?.file ?? (HubSidecar.digest(stem) ? embeddedName(url) : nil) ?? stem
            let tag = SHA256.hash(data: Data(path.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
            let label = HubSidecar.digest(name) ? "Local" : String(name.prefix(90)).replacingOccurrences(of: "[^a-zA-Z0-9_-]", with: "-", options: .regularExpression)
            result["GGUF-" + label + "-" + tag] = path
        }
        return result
    }

    static func local(_ files: [String:String]) -> [Runner.ConnectedCatalog] {
        files.isEmpty ? [] : [.init(route:"gguf", slot:.primary, models: files.keys.sorted(), status:"On this Mac · text only")]
    }
}

struct ChatModelSettings: View {
    let home: URL
    @AppStorage("mars.chat.hidden") var hidden = ""
    @AppStorage("mars.chat.default") var preferred = ""
    @ViewState private var catalogs = [Runner.ConnectedCatalog]()
    @ViewState private var search = ""

    private func refresh() {
        let routes = ModelRoute.routes("local", saved: UserDefaults.standard.string(forKey:"mars.gatewayBases") ?? "")
        catalogs = ChatModels.local(ChatModels.files(home)) + Runner.connectedCatalogs(addresses: Set(Credentials.accountNames() ?? []), routes: routes)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Chat models").font(.headline)
            Text("Choose what appears in Chat. The starred model starts new chats. New downloads appear automatically.").foregroundStyle(.secondary)
            HStack {
                TextField("Filter models", text: $search)
                Button("Refresh", action: refresh)
                Button("Reset") { preferred = ""; hidden = "" }
            }
            if catalogs.isEmpty { Text("Connect a provider or download a GGUF in Models.") }
            ForEach(catalogs) { catalog in
                let ids = catalog.models.filter { ChatModels.compatible(catalog.route,$0) && (search.isEmpty || $0.localizedCaseInsensitiveContains(search)) }
                if !ids.isEmpty {
                    Text(ModelRoute.display(catalog.route) + " · " + catalog.slot.rawValue).font(.subheadline.bold())
                    ForEach(ids, id: \.self) { id in
                        let key = ChatModels.key(catalog,id)
                        HStack {
                            Toggle(id, isOn: Binding(get: { !hidden.split(separator:",").contains(Substring(key)) }, set: { show in
                                var keys = Set(hidden.split(separator:",").map(String.init))
                                if show { keys.remove(key) } else {
                                    keys.insert(key)
                                    if preferred == key { preferred = "" }
                                }
                                hidden = keys.sorted().joined(separator:",")
                            }))
                            Spacer()
                            Button {
                                preferred = preferred == key ? "" : key
                                hidden = hidden.split(separator:",").filter { $0 != Substring(key) }.joined(separator:",")
                            } label: { Image(systemName: preferred == key ? "star.fill" : "star") }
                            .buttonStyle(.plain).help("Default for new chats").accessibilityLabel("Default for " + id)
                        }
                    }
                }
            }
        }.onAppear(perform: refresh)
    }
}

extension Workspace {
    var chatFiles: [String:String] {
        _ = modelsRevision
        return ChatModels.files(home, extra: hubRunner.catalog?.models ?? [])
    }

    var visibleCatalogs: [Runner.ConnectedCatalog] {
        let hidden = Set(hiddenChats.split(separator:",").map(String.init))
        return (ChatModels.local(chatFiles) + connectedCatalogs).compactMap { catalog in
            let ids = catalog.models.filter { ChatModels.compatible(catalog.route,$0) && !hidden.contains(ChatModels.key(catalog,$0)) }
            return ids.isEmpty ? nil : .init(route:catalog.route, slot:catalog.slot, models:ids, status:catalog.status)
        }
    }

    func chooseDefaultChat() {
        if preferredChat.isEmpty && ChatModels.compatible(provider,model) && hiddenChats.isEmpty {
            if provider == "gguf" && chatFiles[model] == nil { selectProvider("local") }
            return
        }
        refreshConnectedCatalogs()
        let groups = visibleCatalogs
        for group in groups {
            if let id = group.models.first(where: { ChatModels.key(group,$0) == preferredChat }) {
                selectConnected(group,id)
                return
            }
        }
        if !groups.contains(where: { $0.route == provider && $0.slot == runner.slot && $0.models.contains(model) }) {
            selectProvider("local")
        }
    }

    func useFile(_ path: String) {
        guard let id = chatFiles.first(where: { $0.value == path })?.key else { return }
        runner.localModel = path
        if let catalog = ChatModels.local([id:path]).first {
            let key = ChatModels.key(catalog,id)
            hiddenChats = hiddenChats.split(separator:",").filter { $0 != Substring(key) }.joined(separator:",")
        }
        agentMode = false
        selectProvider("gguf", modelID:id)
        section = "Chat"
        showModelPopover = false
    }
}
