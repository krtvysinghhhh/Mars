import AppKit
import Darwin
import Foundation
import SwiftUI
import Security

private enum KeyServices {
    #if MARS_KEYCHAIN_TEST
    // The separate hosted test binary cannot select production service names.
    static let namespace = "dev.mars.ci." + UUID(uuidString: CommandLine.arguments[1])!.uuidString
    #else
    static let namespace = "dev.mars"
    #endif
}

enum Credentials {
    static func query(_ name: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: KeyServices.namespace + ".provider",
         kSecAttrAccount as String: name]
    }

    static func put(_ name: String, _ key: String) -> OSStatus {
        let search = query(name)
        if key.isEmpty { return SecItemDelete(search as CFDictionary) }
        let value = [kSecValueData as String: Data(key.utf8)]
        let status = SecItemUpdate(search as CFDictionary, value as CFDictionary)
        guard status == errSecItemNotFound else { return status }
        var attributes = search.merging(value) { _, new in new }
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(attributes as CFDictionary, nil)
    }

    static func get(_ name: String) -> String? {
        var q = query(name)
        q[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

enum VaultKey {
    static var item: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: KeyServices.namespace + ".private-storage",
         kSecAttrAccount as String: "development-v1",
         kSecAttrSynchronizable as String: false]
    }

    static func read(create: Bool) -> Data? {
        #if MARS_RUNNER_TEST
        return Data(repeating: 35, count: 32)
        #else
        var query = item
        query[kSecReturnData as String] = true
        var value: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &value)
        if status == errSecSuccess {
            guard let bytes = value as? Data, bytes.count == 32 else { return nil }
            return bytes
        }
        guard create && status == errSecItemNotFound else { return nil }
        var bytes = Data(count: 32)
        let generated = bytes.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
            SecRandomCopyBytes(kSecRandomDefault, buffer.count, buffer.baseAddress!)
        }
        guard generated == errSecSuccess else { return nil }
        var record = item
        record[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        record[kSecValueData as String] = bytes
        let added = SecItemAdd(record as CFDictionary, nil)
        guard added == errSecSuccess || added == errSecDuplicateItem else { return nil }
        // Verify retrieval before using the key. Never replace an existing key.
        return read(create: false)
        #endif
    }
}

@MainActor
final class Runner: ObservableObject {
    @Published var vaultRevision = 0
    @Published var output = ""
    @Published var usage = ""

    @Published var localModel = ""
    // Runner is MainActor-isolated. Reserve before returning to the event loop.
    private static var directWorker: Process?

    private struct ModelPlan: Decodable {
        let index: Int?
        let quantization: String?
        let architecture: String
        let context, kv_bytes, estimate: Int64
    }

    struct TimelineMessage: Decodable, Identifiable {
        let id: Int64
        let role: String
        let body: String
        let truncated: Bool
        init(from decoder: Decoder) throws {
            var container = try decoder.unkeyedContainer()
            id = try container.decode(Int64.self)
            role = try container.decode(String.self)
            body = try container.decode(String.self)
            truncated = try container.decode(Bool.self)
        }
    }
    @Published var timeline: [TimelineMessage] = []

    private struct Counts: Decodable {
        let input, output, total, cache_read, cache_write: UInt64?
        var label: String {
            var parts = [String]()
            if let value = input { parts.append("input \(value)") }
            if let value = output { parts.append("output \(value)") }
            if let value = total { parts.append("total \(value)") }
            if let value = cache_read { parts.append("cache read \(value)") }
            if let value = cache_write { parts.append("cache write \(value)") }
            return "Reported tokens · " + parts.joined(separator: " · ")
        }
    }
    @Published var models: [String] = []
    @Published var active = false
    private var worker: Process?

    func stop() {
        if let process = worker, process.isRunning { process.terminate() }
    }

    @Published private(set) var attachment: String?

    func clearAttachment() {
        if output == attachment { output = "" }
        attachment = nil
    }

    func sendChat(_ args: [String], prompt: String, cloud: String? = nil, approved: String?) {
        guard !active, approved == attachment else { return }
        let message = prompt + (approved.map { "\n\n" + $0 } ?? "")
        guard message.utf8.count <= 262144 else {
            output = "Shorten the prompt or remove the attachment."
            return
        }
        run(args, input: message, cloud: cloud)
        if active { attachment = nil }
    }

    func run(_ args: [String], input: String = "", cloud: String? = nil) {
        guard !active, input.utf8.count <= 262144 else { return }
        usage = ""
        if !(args.first == "db" && args.dropFirst(3).first == "timeline") { timeline = [] }
        let discovering = args.first == "models"
        if args.first == "attachment" { clearAttachment() }
        if discovering { models = [] }
        guard let executable = Bundle.main.executableURL?.deletingLastPathComponent()
            .appendingPathComponent("mars-core") else { output = "Core unavailable"; return }
        let process = Process()
        let send = Pipe()
        let receive = Pipe()
        process.executableURL = executable
        process.environment = [:]
        let op = args.first ?? ""
        let localWorker = op == "gguf-stdin"
        let planning = op == "gguf-plan"
        let selecting = op == "gguf-select"
        if selecting { localModel = "" }
        if localWorker && Self.directWorker != nil {
            output = "A local model is running in another window. Stop it or wait for completion."
            return
        }
        if let provider = cloud {
            let index: Int
            switch op {
            case "models", "ask": index = 1
            case "chat": index = 4
            default: output = "Unexpected provider credential."; return
            }
            guard args.indices.contains(index), args[index] == provider else {
                output = "Provider does not match the selected credential."
                return
            }
        }
        let stored = ["db", "chat", "init", "migrate", "backup", "verify", "restore"].contains(op)
        var flags = [String]()
        var secrets = Data()
        defer { secrets.resetBytes(in: 0..<secrets.count) }
        if stored {
            let creating = op == "init" || op == "migrate"
            if creating && FileManager.default.fileExists(atPath: args.last ?? "") {
                output = "A vault already exists. Verify it in Settings."
                return
            }
            guard var bytes = VaultKey.read(create: creating) else {
                output = "Private key unavailable. Unlock Keychain or set up storage in Settings."
                return
            }
            flags.append("--vault")
            secrets.append(bytes)
            bytes.resetBytes(in: 0..<bytes.count)
        }
        if let provider = cloud {
            guard let token = Credentials.get(provider), (1...8192).contains(token.utf8.count) else {
                output = "Save a valid provider key first."
                return
            }
            flags.append("--token")
            var length = UInt16(token.utf8.count).bigEndian
            withUnsafeBytes(of: &length) { secrets.append(contentsOf: $0) }
            secrets.append(contentsOf: token.utf8)
        }
        guard let header = try? JSONEncoder().encode(flags + args), header.count <= 65536 else {
            output = "Request metadata too large."
            return
        }
        var length = UInt32(header.count).bigEndian
        var packet = withUnsafeBytes(of: &length) { Data($0) }
        packet.append(header)
        packet.append(secrets)
        packet.append(contentsOf: input.utf8)
        if localWorker || planning {
            // Direct llama.cpp consumes a raw pipe and takes over the helper PID.
            packet = localWorker ? Data(input.utf8) : Data()
            process.arguments = args
        } else {
            process.arguments = ["--native"]
        }
        process.standardInput = send
        process.standardOutput = receive
        let diagnostics = Pipe()
        if localWorker {
            process.standardError = FileHandle.nullDevice
        } else {
            process.standardError = diagnostics
        }
        do { try process.run() } catch { output = error.localizedDescription; return }
        if localWorker { Self.directWorker = process }
        worker = process
        output = ""
        active = true
        let writer = send.fileHandleForWriting
        let reader = receive.fileHandleForReading
        let diagnosticReader = diagnostics.fileHandleForReading
        let metadata = Task.detached { () -> Data in
            if localWorker { return Data() }
            defer { try? diagnosticReader.close() }
            var data = Data()
            while true {
                let chunk = diagnosticReader.availableData
                if chunk.isEmpty { return data }
                if chunk.count > 4096 - data.count { return Data() }
                data.append(chunk)
            }
        }
        DispatchQueue.global().async { [packet] in
            var buffer = packet
            defer { buffer.resetBytes(in: 0..<buffer.count) }
            try? writer.write(contentsOf: buffer)
            try? writer.close()
        }
        Task {
            let timeout = Task { @MainActor in
                guard localWorker else { return }
                try? await Task.sleep(nanoseconds: 180_000_000_000)
                if !Task.isCancelled && self.worker === process { self.stop() }
            }
            defer { timeout.cancel() }
            let data = await Task.detached(priority: .userInitiated) { [self] in
                var data = Data()
                var shown = ""
                var decoded = 0
                var last = Date.distantPast
                // Read chunks off the UI thread. Await each refresh to bound queued work.
                let limit = args.first == "db" ? 6 * 1048576 + 1024 : 1048576 + 1
                while true {
                    let chunk = reader.availableData
                    if chunk.isEmpty { break }
                    if chunk.count > limit - data.count {
                        await self.stop()
                        data.append(Data("\nOutput limit reached.".utf8))
                        break
                    }
                    data.append(chunk)
                    if !discovering && !selecting && op != "attachment" && Date().timeIntervalSince(last) > 0.12 {
                        // Decode only newly arrived bytes. Hold back a trailing UTF-8
                        // scalar split across pipe chunks; the final value assigned
                        // after the loop is decoded from the complete buffer.
                        var end = data.count
                        while end > decoded,
                              String(bytes: Array(data[decoded..<end]), encoding: .utf8) == nil { end -= 1 }
                        if end > decoded, let text = String(bytes: Array(data[decoded..<end]), encoding: .utf8) {
                            shown += text
                            decoded = end
                            let snapshot = shown
                            await MainActor.run { self.output = snapshot }
                        }
                        last = Date()
                    }
                }
                try? reader.close()
                process.waitUntilExit()
                return data
            }.value
            let status = await metadata.value
            output = String(decoding: data, as: UTF8.self)
            if selecting && process.terminationStatus != 0 {
                output = "Selection stopped or no compatible variants fit. Check the files or choose one GGUF."
            } else if process.terminationStatus != 0 {
                let detail = String(decoding: status, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                output += "\n" + (detail.isEmpty ? "Stopped or failed." : detail)
            } else if op == "attachment" {
                attachment = try? JSONDecoder().decode(String.self, from: data)
                output = attachment ?? "Unable to read this attachment."
            } else if planning || selecting {
                if let info = try? JSONDecoder().decode(ModelPlan.self, from: data) {
                    let bytes = ByteCountFormatter.string(fromByteCount: info.estimate, countStyle: .memory)
                    let cache = ByteCountFormatter.string(fromByteCount: info.kv_bytes, countStyle: .memory)
                    output = "\(info.architecture) · \(info.context) tokens · estimated \(bytes) including \(cache) KV cache"
                    if selecting {
                        if let index = info.index, index >= 0, index < args.count - 2, let label = info.quantization {
                            localModel = args[index + 2]
                            output = label + " · " + output
                        } else { output = "Invalid selection. Choose files again." }
                    }
                } else { output = "Could not read model metadata." }
            } else if op == "chat" || op == "ask" {
                usage = (try? JSONDecoder().decode(Counts.self, from: status))?.label ?? "Token usage unavailable"
            } else if args.first == "db", args.dropFirst(3).first == "timeline" {
                if let rows = try? JSONDecoder().decode([TimelineMessage].self, from: data), !rows.isEmpty {
                    timeline = rows
                    output = "\(rows.count) messages loaded."
                } else { output = "Could not read timeline." }
            } else if args.first == "db", args.dropFirst(3).first == "remove-session" {
                output = "Session removed from this vault. An encrypted recovery copy was saved."
            } else if args.first == "db", args.dropFirst(3).first == "export" {
                output = "Exported " + output.trimmingCharacters(in: .whitespacesAndNewlines) + " messages."
            } else if ["init", "migrate", "backup", "restore", "verify"].contains(op) {
                switch op {
                case "init": output = "Encrypted storage created."
                case "verify": output = "Vault checks passed."
                case "migrate": output = "Encrypted copy verified. The original plaintext database remains on disk."
                case "backup": output = "Encrypted backup verified. Keep this Mac’s Keychain entry."
                default: output = "Restored to a separate encrypted vault. Select it in Settings."
                }
                vaultRevision += 1
            } else if discovering {
                if let names = try? JSONDecoder().decode([String].self, from: data) {
                    models = names
                    output = names.isEmpty ? "No usable model IDs returned. Enter an ID manually." :
                        "Found \(names.count) IDs on the first page. Type part of an ID to filter. Chat support varies."
                } else { output = "Unable to read the model list." }
            }
            if Self.directWorker === process { Self.directWorker = nil }
            worker = nil
            active = false
        }
    }
}

struct Workspace: View {
    @StateObject private var runner = Runner()
    @State private var provider = "local"
    @State private var model = ""
    @State private var key = ""
    @SceneStorage("mars.section") private var section = "Chat"
    @SceneStorage("mars.project") private var project = "personal"
    @SceneStorage("mars.session") private var session = "first"
    @State private var columnVisibility = NavigationSplitColumnVisibility.all
    @State private var showInspector = false
    @State private var showPalette = false
    @State private var searchTerm = ""
    @FocusState private var searchFocused: Bool
    struct SectionItem { let name: String; let symbol: String }
    let sections = [
        SectionItem(name: "Chat", symbol: "bubble.left.and.bubble.right"),
        SectionItem(name: "Local", symbol: "externaldrive.badge.icloud"),
        SectionItem(name: "Memory", symbol: "brain"),
        SectionItem(name: "Research", symbol: "magnifyingglass"),
        SectionItem(name: "Tasks", symbol: "checkmark.square"),
        SectionItem(name: "Code", symbol: "chevron.left.forwardslash.chevron.right"),
        SectionItem(name: "Downloads", symbol: "arrow.down.circle"),
        SectionItem(name: "Settings", symbol: "gearshape"),
    ]
    @State private var input = ""
    @State private var field = ""
    @State private var digest = ""
    @State private var bytes = ""
    enum ChatMode: Hashable { case prompt, history, temporary }
    @State private var mode: ChatMode = .prompt
    @State private var confirmAttachment = false
    @State private var confirmRemoval = false
    @State private var confirmDiscard = false
    @State private var network = false
    @State private var folder = ""
    @State private var localExecutable = ""
    @State private var requestMetal = false
    @State private var confirmLocal = false
    let local = ["local", "ollama", "lmstudio"]
    let remote = ["anthropic","openai","gemini","xai","groq","deepseek","mistral","openrouter","together","fireworks","huggingface"]
    let home: URL
    @AppStorage("activeVault") private var activeVault = "history.mars"
    @State private var vaults = [String]()
    var legacy: String { home.appendingPathComponent("history.sqlite").path }
    var vault: String {
        home.appendingPathComponent(Self.validVault(activeVault) ? activeVault : "history.mars").path
    }
    var db: [String] { ["db", vault, project] }
    static func validVault(_ name: String) -> Bool {
        if name == "history.mars" { return true }
        guard name.hasPrefix("restored-"), name.hasSuffix(".mars") else { return false }
        return UUID(uuidString: String(name.dropFirst(9).dropLast(5))) != nil
    }
    func refreshVaults() {
        vaults = ((try? FileManager.default.contentsOfDirectory(atPath: home.path)) ?? [])
            .filter(Self.validVault).sorted()
    }
    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebar
        } detail: {
            detail
        }
        .frame(minWidth: 720, minHeight: 500)
        .sheet(isPresented: $showPalette) { palette }
        .onChange(of: section) { _ in input = ""; field = ""; key = ""; network = false; runner.output = ""; runner.timeline = [] }
        .onChange(of: [provider, model, project, session, section]) { _ in
            runner.clearAttachment()
            runner.usage = ""
            if mode == .history { mode = .prompt }
            network = false
        }
        .onChange(of: input) { _ in network = false }
        .onChange(of: mode) { _ in runner.clearAttachment(); network = false }
        .onAppear { refreshVaults() }
        .onChange(of: runner.vaultRevision) { _ in refreshVaults() }
        .onChange(of: activeVault) { _ in
            runner.clearAttachment()
            runner.output = ""
            mode = .prompt
            network = false
            input = ""
        }
        .onDisappear { runner.stop() }
    }
    var sidebar: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { newSession() } label: {
                Label("New conversation", systemImage: "square.and.pencil")
            }
            .accessibilityLabel("New conversation")
            TextField("Search conversations", text: $searchTerm)
                .focused($searchFocused)
                .accessibilityLabel("Search conversations in the current project")
                .onSubmit { runSearch() }
            List {
                ForEach(sections, id: \.name) { item in
                    Button { section = item.name } label: {
                        Label(item.name, systemImage: item.symbol)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    .background(section == item.name ? Color(nsColor: .selectedContentBackgroundColor) : Color.clear)
                    .accessibilityLabel(item.name)
                }
            }
            .listStyle(.sidebar)
            VStack(alignment: .leading, spacing: 4) {
                TextField("Project", text: $project).accessibilityLabel("Project")
                TextField("Session", text: $session).accessibilityLabel("Session")
            }
            Spacer()
        }
        .padding(10)
        .navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 320)
    }
    var detail: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading) {
                shortcutButtons
                Group {
                    if section == "Chat" || section == "Settings" {
                        HStack {
                            Picker("Provider", selection: $provider) {
                                ForEach(local + remote, id: \.self) { Text($0) }
                            }.onChange(of: provider) { _ in key = ""; network = false; model = ""; runner.models = [] }
                            TextField("Model ID", text: $model)
                            modelControls
                        }
                    }
                    if section == "Settings" {
                        vaultControls
                        if remote.contains(provider) {
                            SecureField("API key", text: $key)
                            HStack {
                                Button("Save in Keychain") { save(key) }.disabled(key.isEmpty)
                                Button("Remove key") { save("") }
                            }
                        }
                    } else {
                        controls
                    }
                }.disabled(runner.active)
                HStack {
                    if runner.active { ProgressView().controlSize(.small); Button("Stop") { runner.stop() }.keyboardShortcut(.cancelAction) }
                    if !runner.usage.isEmpty {
                        Text(runner.usage).font(.caption).foregroundColor(.secondary)
                    }
                    Spacer()
                    Button(showInspector ? "Hide inspector" : "Inspector") { showInspector.toggle() }
                        .accessibilityLabel(showInspector ? "Hide inspector" : "Show inspector")
                }
                if section == "Chat", !runner.timeline.isEmpty {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            ForEach(runner.timeline) { message in
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(message.role).font(.caption).foregroundColor(.secondary)
                                        if message.truncated {
                                            Text("preview truncated").font(.caption).foregroundColor(.secondary)
                                        }
                                        Spacer()
                                        Button("Copy") { copyText(message.body) }
                                            .font(.caption)
                                            .accessibilityLabel("Copy message")
                                    }
                                    Text(message.body)
                                        .textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxWidth: .infinity, minHeight: 140, maxHeight: .infinity)
                } else {
                    ScrollView { Text(runner.output).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                        .frame(maxWidth: .infinity, minHeight: 140, maxHeight: .infinity)
                }
            }.padding()
            if showInspector {
                Divider()
                inspector
                    .frame(width: 260)
            }
        }
    }
    var inspector: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Inspector").font(.headline)
            LabeledContent("Provider", value: provider)
            LabeledContent("Model", value: model.isEmpty ? "Not set" : model)
            LabeledContent("Section", value: section)
            LabeledContent("Project", value: project)
            LabeledContent("Session", value: session)
            LabeledContent("Activity", value: runner.active ? "Working" : "Idle")
            if !runner.usage.isEmpty {
                Text(runner.usage).font(.caption).foregroundColor(.secondary)
            }
            Text(runner.attachment == nil ? "No attachment staged." : "Attachment staged — review before sending.")
                .font(.caption).foregroundColor(.secondary)
            Spacer()
        }
        .padding(12)
        .accessibilityLabel("Inspector")
    }
    var palette: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Go to").font(.headline)
            ForEach(sections, id: \.name) { item in
                Button { section = item.name; showPalette = false } label: {
                    Label(item.name, systemImage: item.symbol)
                }
            }
            Divider()
            Button("New conversation") { newSession(); showPalette = false }
            Button("List models") {
                showPalette = false
                runner.run(["models", provider], cloud: remote.contains(provider) ? provider : nil)
            }
            Button("Toggle sidebar") { toggleSidebar(); showPalette = false }
            Button("Toggle inspector") { showInspector.toggle(); showPalette = false }
        }
        .padding(16)
        .frame(width: 320)
    }
    var shortcutButtons: some View {
        Group {
            Button("") { newSession() }.keyboardShortcut("n", modifiers: .command)
            Button("") { showPalette = true }.keyboardShortcut("k", modifiers: .command)
            Button("") { section = "Settings" }.keyboardShortcut(",", modifiers: .command)
            Button("") { section = "Chat" }.keyboardShortcut("1", modifiers: .command)
            Button("") { section = "Code" }.keyboardShortcut("2", modifiers: .command)
            Button("") { section = "Research" }.keyboardShortcut("3", modifiers: .command)
            Button("") { section = "Tasks" }.keyboardShortcut("4", modifiers: .command)
            Button("") { toggleSidebar() }.keyboardShortcut("s", modifiers: [.command, .option])
            Button("") { showInspector.toggle() }.keyboardShortcut("i", modifiers: [.command, .option])
            Button("") { section = "Chat"; searchFocused = true }.keyboardShortcut("f", modifiers: .command)
            Button("") { section = "Chat"; searchFocused = true }.keyboardShortcut("f", modifiers: [.command, .shift])
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
    }
    func newSession() {
        session = "chat-" + String(UUID().uuidString.prefix(8)).lowercased()
        input = ""
        runner.output = ""
        section = "Chat"
    }
    func copyText(_ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .plainText)
    }
    func runSearch() {
        let term = searchTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }
        runner.run(db + ["find", term])
    }
    func toggleSidebar() {
        columnVisibility = columnVisibility == .detailOnly ? .all : .detailOnly
    }
    @ViewBuilder var modelControls: some View {
        Button("List models") {
            network = false
            runner.run(["models", provider], cloud: remote.contains(provider) ? provider : nil)
        }.help("Contact \(provider) for model IDs. No prompt or conversation is sent.")
        if !runner.models.isEmpty {
            Menu("Choose") {
                let matches = runner.models.filter { model.isEmpty || $0.localizedCaseInsensitiveContains(model) }
                Button("Clear filter") { model = "" }
                Divider()
                ForEach(matches.prefix(30), id: \.self) { id in
                    Button(id) { model = id }
                }
                if matches.count > 30 { Text("Type to narrow the list") }
                if matches.isEmpty { Text("No matches") }
            }.fixedSize()
        }
    }
    @ViewBuilder var vaultControls: some View {
        let old = FileManager.default.fileExists(atPath: legacy)
        Text("Private storage").font(.headline)
        Text("Vaults and exports require this Mac’s Keychain entry. Losing it prevents recovery.")
            .font(.callout)
        if old {
            Text("Legacy history is plaintext. Close older Mars windows before migration. The original stays on disk.")
                .foregroundColor(.orange)
        }
        if !vaults.isEmpty {
            Picker("Active vault", selection: $activeVault) {
                ForEach(vaults, id: \.self) { name in Text(name).tag(name) }
            }
        }
        HStack {
            if !vaults.contains("history.mars") {
                Button(old ? "Migrate a copy" : "Create encrypted vault") {
                    let path = home.appendingPathComponent("history.mars").path
                    runner.run(old ? ["migrate", legacy, path] : ["init", path])
                }
            }
            if vaults.contains(activeVault) {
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
    }
    func sendMessage(_ approved: String?) {
        guard !remote.contains(provider) || network else { return }
        let args = mode == .temporary ? ["ask", provider, model] :
            ["chat", db[1], project, session, provider, model] + (mode == .history ? ["--history"] : [])
        runner.sendChat(args, prompt: input, cloud: remote.contains(provider) ? provider : nil, approved: approved)
        network = false
        if mode == .history && runner.active { mode = .prompt }
    }

    var attachmentControls: some View {
        HStack {
            if let copy = runner.attachment {
                Button("Review attachment") { runner.output = copy }
                Button("Remove attachment") { runner.clearAttachment(); network = false }
            } else {
                Button("Attach text…") {
                    let panel = NSOpenPanel()
                    panel.resolvesAliases = false
                    guard panel.runModal() == .OK, let url = panel.url else { return }
                    network = false
                    runner.run(["attachment", url.deletingLastPathComponent().path, url.lastPathComponent])
                }
                Text("UTF-8 TXT, MD or CSV up to 64 KiB").font(.caption)
            }
        }
    }

    func exportChat(removing: Bool = false) {
        let selection = db + [removing ? "remove-session" : "export", session]
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Mars-chat.mars"
        panel.message = removing ?
            "Choose a new recovery file. The session will be removed only after verification." :
            "Save committed messages in a new encrypted file. Your original Keychain entry is required to restore."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        runner.run(selection + [url.path])
    }
    func save(_ value: String) {
        runner.models = []
        let status = Credentials.put(provider, value)
        runner.output = status == errSecSuccess ? "Keychain updated." : "Keychain error \(status)"
        key = ""
    }
    func chooseLocal(engine: Bool) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = !engine
        panel.message = engine ? "Choose a trusted llama-cli executable" :
            "Choose one GGUF or 2–8 quantizations of the same trusted model. Mars prioritizes context, then precision."
        panel.directoryURL = engine ? nil : home
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let path = url.resolvingSymlinksInPath()
        if engine {
            guard path.lastPathComponent == "llama-cli", FileManager.default.isExecutableFile(atPath: path.path) else {
                runner.output = "Choose an executable named llama-cli."
                return
            }
            localExecutable = path.path
        } else {
            let files = panel.urls.map { $0.resolvingSymlinksInPath() }
            guard files.count <= 8, files.allSatisfy({ $0.pathExtension.lowercased() == "gguf" }) else {
                runner.output = "Choose a GGUF model."
                return
            }
            if files.count > 1 {
                runner.run(["gguf-select", String(ProcessInfo.processInfo.physicalMemory)] + files.map { $0.path })
                return
            }
            runner.localModel = path.path
        }
        runner.output = ""
    }
    @ViewBuilder var localControls: some View {
        let memory = String(ProcessInfo.processInfo.physicalMemory)
        Text("Temporary text completion. Only run a trusted llama-cli. It runs with your account permissions. No history or cloud fallback.")
            .font(.callout)
        HStack {
            Button("Choose llama-cli…") { chooseLocal(engine: true) }
            Text(localExecutable).lineLimit(1).truncationMode(.middle)
        }
        HStack {
            Button("Choose GGUF…") { chooseLocal(engine: false) }
            Text(runner.localModel).lineLimit(1).truncationMode(.middle)
        }
        HStack {
            Button("Estimate memory") { runner.run(["gguf-plan", runner.localModel, memory]) }
                .disabled(runner.localModel.isEmpty)
            #if arch(arm64)
            Toggle("Request Metal offload", isOn: $requestMetal)
            #endif
            Spacer()
            Button("Run locally…") { confirmLocal = true }
                .disabled(localExecutable.isEmpty || runner.localModel.isEmpty ||
                          input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || input.utf8.count > 262144)
                .confirmationDialog("Run this executable with the current prompt?", isPresented: $confirmLocal, titleVisibility: .visible) {
                    Button("Run once") {
                        runner.run(["gguf-stdin", localExecutable, runner.localModel, memory, requestMetal ? "metal" : "cpu"], input: input)
                    }
                } message: { Text(localExecutable + "\n" + runner.localModel) }
        }
    }
    @ViewBuilder var controls: some View {
        if section != "Code" {
            TextEditor(text: $input).accessibilityLabel(section + " input").frame(height: 100).border(Color.secondary)
        }
        switch section {
        case "Local":
            localControls
        case "Chat":
            attachmentControls
            Picker("Next message", selection: $mode) {
                Text("Prompt only").tag(ChatMode.prompt)
                Text("Include history").tag(ChatMode.history)
                Text("Temporary").tag(ChatMode.temporary)
            }.pickerStyle(.segmented)
            Text(mode == .history ? "Send up to 12 recent exchanges from this session, including replies from other providers." :
                 mode == .temporary ? "Mars will skip local history. The provider may retain this request." :
                 "Send only this prompt and save the exchange locally.")
                .font(.callout).foregroundColor(.secondary)
            if remote.contains(provider) {
                Toggle(mode == .history ? "Send prompt and history to \(provider). Charges may apply." :
                       "Send prompt to \(provider). Charges may apply.", isOn: $network)
            }
            HStack {
                Group {
                    Button("Create") { runner.run(db + ["create", session]) }
                    Menu("Session") {
                        Button("Export…") { exportChat() }
                        Button("Remove with recovery copy…") { confirmRemoval = true }
                    }.fixedSize()
                        .confirmationDialog("Remove \(session) from \(project)?", isPresented: $confirmRemoval, titleVisibility: .visible) {
                            Button("Save a copy and remove…", role: .destructive) { exportChat(removing: true) }
                        } message: {
                            Text("Resolve any draft first. The recovery copy requires this Mac’s Keychain entry. Memories and other copies will remain.")
                        }
                    Button("History") { runner.run(db + ["history", session]) }
                    Button("Load timeline") {
                        runner.run(db + ["timeline", session, String(Int64.max)])
                    }.accessibilityLabel("Load recent messages")
                    Button("Draft") { runner.run(db + ["draft", session]) }
                    Button("Keep partial reply") { runner.run(db + ["recover", session]) }
                    Button("Discard draft") { confirmDiscard = true }
                        .confirmationDialog("Discard the partial reply in \(session)?", isPresented: $confirmDiscard) {
                            Button("Discard reply", role: .destructive) { runner.run(db + ["discard", session]) }
                        }
                }.disabled(mode == .temporary)
                Spacer()
                Button("Send") {
                    if runner.attachment != nil { confirmAttachment = true }
                    else { sendMessage(nil) }
                }.keyboardShortcut(.return, modifiers: .command)
                    .confirmationDialog("Send the reviewed copy to \(provider) / \(model)?",
                                        isPresented: $confirmAttachment, titleVisibility: .visible,
                                        presenting: runner.attachment) { copy in
                        Button("Send with attachment") { sendMessage(copy) }
                        Button("Cancel", role: .cancel) {}
                    } message: { _ in
                        Text(mode == .temporary ? "The provider may retain the filename and text." :
                             "The filename and text will be saved with this prompt and may appear in shared history and exports.")
                    }
                    .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                              input.utf8.count > 262144 || model.isEmpty || (remote.contains(provider) && !network))
            }
        case "Memory":
            TextField("Preference name", text: $field)
            HStack {
                Button("List") { runner.run(db + ["memories"]) }
                Button("Save") { runner.run(db + ["remember",field], input: input) }
                Button("Forget") { runner.run(db + ["forget",field]) }.disabled(field.isEmpty)
            }
        case "Research":
            TextField("Document title or search term", text: $field)
            HStack {
                Button("Store text") { runner.run(db + ["import",field], input: input) }
                Button("Find excerpts") { runner.run(db + ["cite",field]) }
            }
        case "Tasks":
            TextField("Task ID", text: $field)
            HStack {
                Button("Queue for review") { runner.run(db + ["schedule","0","0","-"],input: input) }
                Button("Events") { runner.run(db + ["events",field]) }
                Button("Cancel task") { runner.run(db + ["finish",field,"cancelled"],input: "User cancelled") }
            }
        case "Code":
            Button("Choose project directory") {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true
                panel.canChooseFiles = false
                if panel.runModal() == .OK { folder = panel.url?.path ?? "" }
            }
            Text(folder)
            TextField("Relative file path", text: $field)
            Button("Read file") { runner.run(["preview",folder,field]) }.disabled(folder.isEmpty)
        case "Downloads":
            Text("Paste a direct HTTPS GGUF link above. Redirects are refused.")
            TextField("Expected SHA-256", text: $digest)
            TextField("Exact bytes", text: $bytes)
            Button("Download and verify") { runner.run(["download",home.path,digest,bytes],input: input) }
        default: EmptyView()
        }
    }
}

#if !MARS_RUNNER_TEST && !MARS_KEYCHAIN_TEST
@main
struct MarsApp: App {
    init() { signal(SIGPIPE, SIG_IGN) }
    var body: some Scene {
        WindowGroup {
            if let folder = try? Self.directory() {
                Workspace(home: folder)
            } else { Text("Cannot open Mars data directory.") }
        }
    }
    static func directory() throws -> URL {
        let fm = FileManager.default
        let folder = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent("MarsDevelopment")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return folder
    }
}
#endif
