import AppKit
import Darwin
import Foundation
import SwiftUI
import Security
import CryptoKit
import UniformTypeIdentifiers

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

    // Ask for account identifiers only. Never enumerate credential values.
    static func accountNames() -> [String]? {
        #if MARS_RUNNER_TEST || MARS_UI_TEST
        return []
        #else
        var request = query("")
        request.removeValue(forKey: kSecAttrAccount as String)
        request[kSecReturnAttributes as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let rows = result as? [[String:Any]] else { return nil }
        return rows.compactMap { $0[kSecAttrAccount as String] as? String }
        #endif
    }

    static func valid(_ key: String) -> Bool {
        (1...8192).contains(key.utf8.count) && key.utf8.allSatisfy { (33...126).contains($0) }
    }

    static func put(_ name: String, _ key: String) -> OSStatus {
        guard key.isEmpty || valid(key) else { return errSecParam }
        return store(name, Data(key.utf8))
    }

    static func store(_ name: String, _ payload: Data) -> OSStatus {
        #if MARS_RUNNER_TEST || MARS_UI_TEST
        return errSecInteractionNotAllowed
        #else
        let search = query(name)
        if payload.isEmpty { return SecItemDelete(search as CFDictionary) }
        let value = [kSecValueData as String: payload]
        let status = SecItemUpdate(search as CFDictionary, value as CFDictionary)
        guard status == errSecItemNotFound else { return status }
        var attributes = search.merging(value) { _, new in new }
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(attributes as CFDictionary, nil)
        #endif
    }

    static func get(_ name: String) -> String? {
        data(name).flatMap { String(data: $0, encoding: .utf8) }
    }
    static func data(_ name: String) -> Data? {
        #if MARS_RUNNER_TEST || MARS_UI_TEST
        return nil
        #else
        var q = query(name)
        q[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return data
        #endif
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
        #if MARS_RUNNER_TEST || MARS_UI_TEST
        // Test builds never touch this Mac's Keychain.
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

extension Notification.Name {
    static let marsListChanged = Notification.Name("MarsListChanged")
    static let marsSessionRemoved = Notification.Name("MarsSessionRemoved")
    static let marsVaultReady = Notification.Name("MarsVaultReady")
}

// Existing accounts remain at their exact legacy Keychain address.
struct ProviderAccount: Equatable, Hashable {
    enum Slot: String, CaseIterable { case primary = "Primary", work = "Work", other = "Other" }
    let provider: String
    let slot: Slot
    init?(_ provider: String, slot: Slot) {
        guard ModelRoute.cloud.contains(provider) || ModelRoute.gateway(provider) == provider else { return nil }
        self.provider = provider
        self.slot = slot
    }
    var address: String { slot == .primary ? provider : "account.v1|" + slot.rawValue + "|" + provider }
    static func grouped(_ names: [String]) -> [(String, [Self])] {
        let accounts = names.compactMap { name -> Self? in
            let parts = name.components(separatedBy: "|")
            if parts.count == 1 { return Self(name, slot: .primary) }
            guard parts.count == 3, parts[0] == "account.v1", let slot = Slot(rawValue: parts[1]),
                  slot != .primary else { return nil }
            return Self(parts[2], slot: slot)
        }
        let groups = Dictionary(grouping: accounts, by: { $0.provider })
        return groups.keys.sorted().map { provider in
            (provider, (groups[provider] ?? []).sorted { $0.slot.rawValue < $1.slot.rawValue })
        }
    }
    var catalog: String { "catalog.v1|" + address }
    var label: String { provider + " · " + slot.rawValue }

    func replace(_ token: String) -> OSStatus {
        let status = Credentials.put(address, token)
        if status == errSecSuccess || (token.isEmpty && status == errSecItemNotFound) {
            _ = Credentials.store(catalog, Data())
        }
        return status
    }
}

enum CredentialKind: Equatable {
    case invalid, ambiguous, sharedGoogle, perplexity, suggested(String)
    static func classify(_ key: String) -> Self {
        guard Credentials.valid(key), key.utf8.count >= 12,
              !key.hasPrefix("sk-ant-oat"), !key.hasPrefix("sk-admin-"),
              !key.hasPrefix("eyJ"), !key.contains("://") else { return .invalid }
        if key.hasPrefix("AIza") { return .sharedGoogle }
        let formats = [("sk-ant-api", "anthropic"), ("sk-proj-", "openai"), ("sk-or-v1-", "openrouter"),
                       ("gsk_", "groq"), ("xai-", "xai"), ("hf_", "huggingface"), ("csk-", "cerebras"),
                       ("nvapi-", "nvidia"), ("pplx-", "perplexity")]
        for (prefix, name) in formats where key.hasPrefix(prefix) {
            let tail = key.utf8.dropFirst(prefix.utf8.count)
            guard tail.count >= 8, tail.allSatisfy({ (48...57).contains($0) || (65...90).contains($0)
                || (97...122).contains($0) || $0 == 45 || $0 == 95 }) else { return .invalid }
            return name == "perplexity" ? .perplexity : .suggested(name)
        }
        // Shared sk- formats cannot identify a service.
        return .ambiguous
    }
    func permits(_ destination: String) -> Bool {
        switch self {
        case .invalid: return false
        case .ambiguous: return true
        case .sharedGoogle: return destination == "gemini"
        case .perplexity: return destination == "perplexity" || destination == "perplexity-orchestrator"
        case .suggested(let name): return name == destination || (name == "openai" && destination == "openai-responses")
        }
    }
}

enum ModelRoute {
    static let cloud = ["anthropic","openai","openai-responses","gemini","xai","groq","deepseek","mistral","openrouter","together","fireworks","huggingface","cerebras","nvidia","perplexity","perplexity-orchestrator"]
    static func hint(_ secret: String) -> String? {
        if case .suggested(let provider) = CredentialKind.classify(secret) { return provider }
        return nil
    }

    static func gateway(_ value: String) -> String? {
        guard value.utf8.count <= 300, value.hasPrefix("https://"), value.hasSuffix("/v1"),
              let url = URLComponents(string: value), url.path == "/v1",
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              let host = url.host, host.contains("."), host == host.lowercased(),
              !host.hasSuffix("."), !host.hasSuffix(".local"), !host.hasSuffix(".internal"),
              !host.hasSuffix(".localhost"), !host.hasSuffix(".lan"), !host.hasSuffix(".home.arpa"),
              host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({ label in
                  !label.isEmpty && label.count <= 63 && !label.hasPrefix("-") && !label.hasSuffix("-")
                    && label.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
              }), host.last?.isLetter == true else { return nil }
        var base = "https://" + host
        if let port = url.port {
            guard (1...65535).contains(port), port != 443 else { return nil }
            base += ":\(port)"
        }
        return base + "/v1" == value ? value : nil
    }
    static func routes(_ current: String, saved: String = "") -> [String] {
        var result = cloud
        for candidate in [current] + saved.split(separator: ",").prefix(32).map(String.init) {
            if let valid = gateway(candidate), !result.contains(valid) { result.append(valid) }
        }
        return result
    }

    static func remember(_ route: String, _ model: String, slot: ProviderAccount.Slot) {
        guard validModel(model) else { return }
        let prefs = UserDefaults.standard
        prefs.set(route, forKey: "lastProvider")
        prefs.set(model, forKey: "lastModel")
        prefs.set(slot.rawValue, forKey: "lastSlot")
    }
    static var defaultSlot: ProviderAccount.Slot {
        ProviderAccount.Slot(rawValue: UserDefaults.standard.string(forKey: "lastSlot") ?? "") ?? .primary
    }
    static func validModel(_ id: String) -> Bool {
        let sensitive = ["sk-", "AIza", "eyJ", "gsk_", "hf_", "nvapi-", "csk-", "pplx-", "xai-"]
        return (1...256).contains(id.utf8.count) && !sensitive.contains(where: { id.hasPrefix($0) }) && !id.contains("..")
            && id.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || "-_.:/".utf8.contains($0) }
    }
    static func loopback(_ value: String) -> String? {
        guard let port = UInt16(value), port != 0, String(port) == value else { return nil }
        return "local:" + value
    }

    static func entry(_ route: String, _ model: String, _ slot: ProviderAccount.Slot) -> String {
        let base = route + "|" + model
        if slot == .primary || ProviderAccount(route, slot: slot) == nil { return base }
        return base + "|" + slot.rawValue
    }
    static func selection(_ entry: String) -> (route: String, model: String, slot: ProviderAccount.Slot)? {
        let fields = entry.contains("|") ? entry.components(separatedBy: "|") : recent(entry)
        guard fields.count == 2 || fields.count == 3, validModel(fields[1]),
              let slot = ProviderAccount.Slot(rawValue: fields.count == 3 ? fields[2] : "Primary") else { return nil }
        let route = fields[0]
        let local = ["local", "ollama", "lmstudio"].contains(route) ||
            (route.hasPrefix("local:") && loopback(String(route.dropFirst(6))) == route)
        guard local ? slot == .primary : ProviderAccount(route, slot: slot) != nil else { return nil }
        return (route, fields[1], slot)
    }
    // Legacy entries used a colon, which also occurs in ports and model tags.
    static func recent(_ entry: String) -> [String] {
        entry.split(separator: entry.contains("|") ? "|" : ":", maxSplits: 1).map(String.init)
    }
}

private struct AgentSettingsView: View {
    @ObservedObject var runner: Runner
    let database: [String]
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var target = ""
    @State private var transport = "http"
    @State private var action = "write"
    @State private var denied = ""
    @State private var confirmServer = false

    private func refresh() { runner.run(database + ["agent-settings"]) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("MCP & permissions").font(.headline)
                Spacer()
                Button("Refresh", action: refresh).disabled(runner.active)
                Button("Done") { dismiss() }
            }
            Text("Project: \(database[2]). Enabled servers share tool descriptions with the model. Approve each call.")
                .foregroundColor(DesignTokens.secondaryText)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let settings = runner.agentSettings {
                        ForEach(settings.servers) { server in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text("\(server.name) · \(server.transport)")
                                    Text(server.target).textSelection(.enabled).font(DesignTokens.mono)
                                }
                                Spacer()
                                if server.enabled && server.transport == "http" {
                                    Button("Check tools") { runner.run(database + ["mcp-check", server.id]) }
                                }
                                Button(server.enabled ? "Disable" : "Enable") {
                                    runner.run(database + ["mcp-set", server.id, String(!server.enabled)])
                                }
                                Button("Remove", role: .destructive) {
                                    runner.run(database + ["mcp-remove", server.id])
                                }
                            }
                        }
                    }
                    Picker("Transport", selection: $transport) {
                        Text("HTTP").tag("http")
                        Text("Sandboxed stdio").tag("stdio")
                    }.pickerStyle(.segmented)
                    TextField("Server name (lowercase)", text: $name)
                    TextField(transport == "http" ? "HTTPS or loopback URL, no credentials" :
                              "Absolute path to standalone executable", text: $target)
                    Button("Add and enable…") { confirmServer = true }
                        .disabled(name.isEmpty || target.isEmpty)
                        .confirmationDialog("Trust this server for discovery?",
                                            isPresented: $confirmServer, titleVisibility: .visible) {
                            Button("Add and enable") {
                                runner.run(database + ["mcp-add", UUID().uuidString, name, transport, target, "[]"])
                            }
                        } message: { Text("\(name) · \(transport)\n\(target)") }
                    Divider()
                    Text("Project restrictions").font(.headline)
                    Text("Block an exact target. Removing a block restores one-time review, not automatic execution.")
                    if let settings = runner.agentSettings {
                        ForEach(settings.rules.filter { $0.count == 3 }, id: \.self) { rule in
                            HStack {
                                Text("\(rule[0]) · \(rule[1]) · \(rule[2] == "deny" ? "blocked" : "review required")")
                                Spacer()
                                Button("Remove rule") { runner.run(database + ["policy-remove", rule[0], rule[1]]) }
                            }
                        }
                    }
                    Picker("Action", selection: $action) {
                        Text("Write").tag("write")
                        Text("Command").tag("execute")
                        Text("MCP tool").tag("external")
                    }.pickerStyle(.segmented)
                    HStack {
                        TextField("Relative file, absolute binary or full MCP tool name", text: $denied)
                        Button("Block") { runner.run(database + ["policy-set", action, denied, "deny"]) }
                            .disabled(denied.isEmpty)
                    }
                }.disabled(runner.active).padding(10).obsidianPanel(DesignTokens.well)
            }
            if !runner.agentStatus.isEmpty { Text(runner.agentStatus).textSelection(.enabled) }
            if !runner.errorText.isEmpty { Text(runner.errorText).foregroundColor(.orange) }
        }.padding(18).frame(width: 600, height: 520).onAppear(perform: refresh)
    }
}

@MainActor
final class Runner: ObservableObject {
    @Published var vaultRevision = 0
    @Published var output = ""
    @Published var codePreview: String?
    @Published var usage = ""
    @Published var contextEstimate = ""

    struct LocalCatalog: Decodable {
        let mlx: [String]
        let models: [String]
        let tools: [String]
        let partial: Bool
    }
    // Foundation may present /private/var/... as /var/... even after
    // resolvingSymlinksInPath. The no-follow walker requires POSIX paths.
    func chooseModelFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.resolvesAliases = false
        panel.message = "Scan four levels for GGUF, MLX and llama-cli candidates. No downloads or execution."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        scanFolder(url)
    }

    func scanFolder(_ url: URL) {
        guard !active else { return }
        catalog = nil
        guard url.isFileURL, let resolved = Darwin.realpath(url.path, nil) else {
            output = "Cannot resolve this local directory."
            return
        }
        defer { free(resolved) }
        guard let path = String(validatingUTF8: resolved), path != "/" else {
            output = "Choose a local model directory."
            return
        }
        run(["local-catalog", path])
    }
    @Published var catalog: LocalCatalog?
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
    struct WorkspaceRow: Identifiable, Decodable {
        let id: Int64
        let label: String
        let excerpt: String
        init(from decoder: Decoder) throws {
            var row = try decoder.unkeyedContainer()
            id = try row.decode(Int64.self)
            label = try row.decode(String.self)
            excerpt = try row.decode(String.self)
        }
    }
    @Published var matches: [WorkspaceRow]? = nil
    @Published var showResult = false
    @Published var openedBranch: String?
    @Published var openedProject: String?
    @Published var projectIDs: [String] = []
    @Published var tasks: [WorkspaceRow] = []
    struct Preference: Identifiable {
        let id: String
        let value: String
        let source: String
    }
    @Published var preferences: [Preference] = []
    private var scopeRevision = 0

    func resetScope() {
        preferences = []
        codePreview = nil
        scopeRevision += 1
        matches = nil
        sessions = []
        timeline = []
        openedBranch = nil
        openedProject = nil
        projectIDs = []
        tasks = []
        output = ""
        usage = ""
        contextEstimate = ""
        errorText = ""
        agent = nil
        agentSettings = nil
        agentStatus = ""
        resetDraft()
        clearAttachment()
        stagedImages = []
    }

    // Never re-decode a complete stream to find a split UTF-8 scalar.
    nonisolated static func prefixEnd(_ bytes: Data, from start: Int) -> Int {
        var index = bytes.count
        while index > start && bytes.count - index < 3 && bytes[index - 1] & 0xc0 == 0x80 {
            index -= 1
        }
        guard index > start else { return bytes.count }
        let lead = bytes[index - 1]
        let width = lead >= 0xf0 ? 4 : lead >= 0xe0 ? 3 : lead >= 0xc0 ? 2 : 1
        return bytes.count - index + 1 < width ? index - 1 : bytes.count
    }

    struct SessionItem: Decodable, Identifiable, Equatable {
        let id: String
        let title: String
        let pinned: Bool
        let archived: Bool
        let messages: Int
        init(from decoder: Decoder) throws {
            var container = try decoder.unkeyedContainer()
            id = try container.decode(String.self)
            title = try container.decode(String.self)
            pinned = try container.decode(Bool.self)
            archived = try container.decode(Bool.self)
            messages = try container.decode(Int.self)
        }
    }
    @Published var sessions: [SessionItem] = []
    struct Draft {
        let session: String
        let turn: Int64
        let bytes: Int64
    }
    @Published private(set) var draftState: Draft?
    var draftAvailable: Bool { draftState != nil }
    func resetDraft() { draftState = nil }
    var retryPrompt: TimelineMessage? {
        guard let state = draftState, state.turn > 0 else { return nil }
        return timeline.first { $0.id == state.turn && $0.role == "user" && !$0.truncated }
    }
    @Published var errorText = ""
    @Published var chatRevision = 0
    @Published var runSerial = 0

    private struct Counts: Decodable {
        let input, output, total, cache_read, cache_write: UInt64?
        struct Estimate: Decodable {
            let basis: String?
            let input_bytes, input_tokens, limit_tokens, output_reserved, history_bytes, history_pairs, dropped_pairs: Int?
        }
        let estimate: Estimate?
        var usageLabel: String {
            var parts = [String]()
            if let value = input { parts.append("input \(value)") }
            if let value = output { parts.append("output \(value)") }
            if let value = total { parts.append("total \(value)") }
            if let value = cache_read { parts.append("cache read \(value)") }
            if let value = cache_write { parts.append("cache write \(value)") }
            return parts.isEmpty ? "" : "Reported tokens · " + parts.joined(separator: " · ")
        }
        var estimateLabel: String {
            guard let estimate, let tokens = estimate.input_tokens else { return "" }
            var text = "Local estimate (not provider usage) · ~\(tokens) input tokens"
            if let limit = estimate.limit_tokens { text += " of \(limit)" }
            if let pairs = estimate.history_pairs {
                text += " · \(pairs) history pair" + (pairs == 1 ? "" : "s")
            }
            if let dropped = estimate.dropped_pairs, dropped > 0 {
                text += " · \(dropped) older dropped"
            }
            return text
        }
    }
    struct ModelInfo: Codable {
        let context, input, output: Int?
        let tools, structured, reasoning, image, file: Bool?
        let efforts: [String]?
        var description: String {
            var labels = [String]()
            if let context { labels.append("Context \(context)") }
            if let input { labels.append("Input \(input)") }
            if let output { labels.append("Output \(output)") }
            if tools == true { labels.append("Tools") }
            if reasoning == true { labels.append("Reasoning") }
            if structured == true { labels.append("Structured output") }
            if image == true { labels.append("Image") }
            if file == true { labels.append("File") }
            return labels.isEmpty ? "Capabilities unknown" : labels.joined(separator: " · ")
        }
        /// Compact limits object for the backend's `--limits=` option. Absent
        /// fields stay unknown; no capability is inferred from a name.
        var limitsJSON: String? {
            var object = [String: Any]()
            if let window = context ?? input { object["context"] = window }
            if let maximum = output { object["output"] = maximum }
            if let value = image { object["image"] = value }
            if let value = file { object["file"] = value }
            if let value = tools { object["tools"] = value }
            if let value = structured { object["structured"] = value }
            if let value = reasoning { object["reasoning"] = value }
            guard !object.isEmpty,
                  let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
                  let text = String(data: data, encoding: .utf8), text.utf8.count <= 2048 else { return nil }
            return text
        }
    }
    // Sensitive provider model IDs and the binding to this exact credential
    // stay in a separate device-only Keychain item. Never cache raw HTTP data.
    struct Snapshot: Codable {
        let binding: Data
        let records: [String: ModelInfo]
        let fetched: Date
        static func digest(_ key: String) -> Data { Data(SHA256.hash(data: Data(key.utf8))) }
        static func save(_ records: [String: ModelInfo], for account: ProviderAccount, token: String) -> Bool {
            guard records.count <= 4096, records.keys.allSatisfy(ModelRoute.validModel),
                  Credentials.get(account.address) == token else { return false }
            let entry = Snapshot(binding: digest(token), records: records, fetched: Date())
            guard let data = try? JSONEncoder().encode(entry), data.count <= 524288 else { return false }
            return Credentials.store(account.catalog, data) == errSecSuccess
        }
        static func read(_ account: ProviderAccount) -> Snapshot? {
            guard let data = Credentials.data(account.catalog), data.count <= 524288,
                  let saved = try? JSONDecoder().decode(Self.self, from: data),
                  saved.records.count <= 4096, saved.records.keys.allSatisfy(ModelRoute.validModel),
                  let key = Credentials.get(account.address), saved.binding == digest(key) else { return nil }
            return saved
        }
    }
    struct CloudConsent {
        let account: ProviderAccount
        private let fingerprint: Data
        init?(_ account: ProviderAccount) {
            guard let token = Credentials.get(account.address), Credentials.valid(token) else { return nil }
            self.account = account
            fingerprint = Snapshot.digest(token)
        }
        func permits(_ route: ProviderAccount, token: String) -> Bool {
            route == account && Snapshot.digest(token) == fingerprint
        }
    }
    @Published var slot: ProviderAccount.Slot = ModelRoute.defaultSlot
    @Published var catalogStatus = ""
    @Published var reasoningEffort = ""
    @Published var catalogAccount: ProviderAccount?
    func restoreModels(_ provider: String) {
        guard !active else { return }
        clearCatalog()
        guard let account = ProviderAccount(provider, slot: slot), let snapshot = Snapshot.read(account) else { return }
        catalogAccount = account
        modelInfo = snapshot.records
        models = modelInfo.keys.sorted()
        catalogStatus = "Cached " + snapshot.fetched.formatted(date: .abbreviated, time: .shortened) + " · Refresh to check access."
    }

    struct ProviderFailure: Decodable {
        let version: String
        let kind: String
        let message: String
        let draft: Bool
    }
    @Published private(set) var providerFailure: ProviderFailure?
    struct PendingApproval: Decodable, Identifiable {
        let step: Int64
        let call_id: String
        let name: String
        let diff: String
        var id: String { "\(step)-\(call_id)" }
    }
    struct Activity: Decodable, Identifiable {
        let step: Int64
        let callID, name, state, detail, diff: String
        let rollback, restored: Bool
        var id: String { "\(step)-\(callID)" }
    }
    struct AgentReport: Decodable {
        let activity: [Activity]
        let estimated, compacted: Int
        let instructions, workspace, provider, model: String
        let run: String
        let state: String
        let step: Int64
        let text: String
        let error: String
        let pending: [PendingApproval]
    }
    @Published private(set) var agent: AgentReport?
    struct Server: Decodable, Identifiable {
        let id, name, transport, target: String
        let enabled: Bool
    }
    struct AgentSettings: Decodable {
        let servers: [Server]
        let rules: [[String]]
    }
    @Published private(set) var agentSettings: AgentSettings?
    @Published private(set) var agentStatus = ""
    func clearAgent() { agent = nil }
    static func supportsAgent(_ info: ModelInfo?) -> Bool { info?.tools == true }
    enum Generation: Equatable {
        case idle, starting, streaming, cancelling, cancelled, failed, completed
    }
    @Published private(set) var generation: Generation = .idle
    private func acceptCatalog(_ data: Data, account: ProviderAccount?, candidate: String?, binding: Data?) {
        guard let details = try? JSONDecoder().decode([String:ModelInfo].self, from: data),
              details.count <= 4096 else {
            errorText = "Invalid model catalog. No credential was changed."
            return
        }
        let filtered = details.filter { ModelRoute.validModel($0.key) }
        if let account {
            guard account.slot == slot else { return }
            if let candidate {
                guard !filtered.isEmpty else {
                    errorText = "No usable models returned. The previous credential was kept."
                    return
                }
                guard account.replace(candidate) == errSecSuccess else {
                    errorText = "Catalog received but Keychain could not save this account."
                    return
                }
            }
            guard let token = Credentials.get(account.address), Snapshot.digest(token) == binding else {
                errorText = "The credential changed. Refresh this account."
                return
            }
            catalogAccount = account
            let persisted = Snapshot.save(filtered, for: account, token: token)
            catalogStatus = (candidate == nil ? "" : "Key saved. ") +
                (account.provider == "openrouter" ? "Key checked. " : "Catalog received. ") +
                (persisted ? "Saved in Keychain." : "Session only. Catalog cache unavailable.")
        }
        modelInfo = filtered
        models = filtered.keys.sorted()
        output = "Listed \(models.count) model IDs. Chat access is unverified."
    }
    @Published var modelInfo: [String:ModelInfo] = [:]
    @Published var models: [String] = []
    func clearCatalog() {
        catalogStatus = ""
        reasoningEffort = ""
        catalogAccount = nil
        models = []
        modelInfo = [:]
    }
    @Published var active = false
    private var worker: Process?

    func stop() {
        if let process = worker, process.isRunning {
            if generation == .starting || generation == .streaming { generation = .cancelling }
            process.terminate()
        }
    }

    @Published private(set) var copies: [String] = []
    var attachment: String? { copies.isEmpty ? nil : copies.joined(separator: "\n\n") }

    struct StagedImage: Equatable {
        let name: String
        let mime: String
        let data: Data
    }
    struct StagedImageResult: Decodable {
        let name: String
        let mime: String
        let bytes: Int
        let base64: String
    }
    @Published private(set) var stagedImages: [StagedImage] = []
    static let imageMimes = ["image/png": UInt8(0), "image/jpeg": 1, "image/webp": 2, "image/gif": 3]
    static func imageCode(_ mime: String) -> UInt8? { imageMimes[mime] }

    func clearAttachment() {
        if output == attachment { output = "" }
        copies = []
    }
    func clearImages() {
        guard !active else { return }
        stagedImages = []
    }
    func removeImage(_ index: Int) {
        guard !active, stagedImages.indices.contains(index) else { return }
        stagedImages.remove(at: index)
    }
    func removeCopy(_ index: Int) {
        guard !active, copies.indices.contains(index) else { return }
        if output == attachment { output = "" }
        copies.remove(at: index)
    }
    static func needsReader(_ path: String) -> Bool {
        ["pdf", "png", "jpg", "jpeg"].contains((path as NSString).pathExtension.lowercased())
    }
    func stage(_ urls: [URL]) {
        guard !active else { errorText = "Wait for the current operation to finish."; return }
        guard !urls.isEmpty, copies.count + urls.count <= 8, urls.allSatisfy({ $0.isFileURL }) else {
            errorText = "Choose up to eight local files."
            return
        }
        if urls.count > 1 && urls.contains(where: { Self.needsReader($0.path) }) {
            errorText = "Add PDFs and images one at a time. Existing attachments are kept."
            return
        }
        let paths = urls.map { url -> String in
            let path = url.path
            // Expand only the system temporary-directory aliases. Never
            // resolve a user-controlled leaf or an intermediate symlink.
            if path.hasPrefix("/var/") || path.hasPrefix("/tmp/") { return "/private" + path }
            return path
        }
        run(["attachments"] + paths)
    }

    func stageImage(_ url: URL) {
        guard !active else { errorText = "Wait for the current operation to finish."; return }
        guard url.isFileURL, stagedImages.count < 4 else {
            errorText = "Choose one image at a time. Up to four images per message."
            return
        }
        let path = url.path
        // Expand only the system temporary-directory aliases. The Rust helper
        // verifies the leaf without following links and sniffs the real type.
        let physical = (path.hasPrefix("/var/") || path.hasPrefix("/tmp/")) ? "/private" + path : path
        let target = URL(fileURLWithPath: physical)
        guard physical.utf8.count <= 4096, !target.lastPathComponent.isEmpty else {
            errorText = "Invalid image selection."
            return
        }
        run(["image", target.deletingLastPathComponent().path, target.lastPathComponent])
    }

    func sendChat(_ args: [String], prompt: String, cloud: String? = nil, approved: String?, consent: CloudConsent? = nil, images: [StagedImage] = []) {
        guard !active, approved == attachment else { return }
        let message = prompt + (approved.map { "\n\n" + $0 } ?? "")
        guard message.utf8.count <= 262144, images.count <= 4,
              images.reduce(0, { $0 + $1.data.count }) <= 12 * 1024 * 1024 else {
            errorText = "Shorten the prompt or remove the attachment."
            output = errorText
            return
        }
        run(args, input: message, cloud: cloud, consent: consent, images: images)
    }

    private func workspaceResult(_ args: [String], _ data: Data) -> String? {
        let decoder = JSONDecoder()
        do {
            switch args[3] {
            case "agent-settings":
                agentSettings = try decoder.decode(AgentSettings.self, from: data)
                agentStatus = ""
                return "Agent settings loaded."
            case "mcp-check":
                let names = try decoder.decode([String].self, from: data)
                agentStatus = "Connected · \(names.count) tools: " + names.joined(separator: ", ")
                return agentStatus
            case "mcp-add", "mcp-set", "mcp-remove", "policy-set", "policy-remove":
                let changed = try decoder.decode(Bool.self, from: data)
                agentStatus = changed ? "Saved. Refresh for current settings." : "No change. Refresh and try again."
                agentSettings = nil
                return agentStatus
            case "open-project":
                guard try decoder.decode(Bool.self, from: data) else { return "Project unavailable." }
                openedProject = args[2]
                return "Project ready."
            case "projects":
                projectIDs = try decoder.decode([String].self, from: data)
                return projectIDs.isEmpty ? "No saved projects." : "Choose a saved project from the menu."
            case "tasks":
                tasks = try decoder.decode([WorkspaceRow].self, from: data)
                return tasks.isEmpty ? "No tasks in this project." : "Latest \(tasks.count) tasks."
            case "schedule":
                let id = try decoder.decode(Int64.self, from: data)
                tasks = []
                return "Task #\(id) queued for review. Nothing was executed."
            case "finish":
                tasks = []
                return try decoder.decode(Bool.self, from: data) ? "Task cancelled." : "No pending task changed."
            case "events":
                let states = try decoder.decode([String].self, from: data)
                return states.isEmpty ? "No events." : states.joined(separator: " → ")
            case "memories":
                let rows = try decoder.decode([[String]].self, from: data)
                preferences = rows.compactMap { row in
                    row.count == 3 ? Preference(id: row[0], value: row[1], source: row[2]) : nil
                }
                return preferences.isEmpty ? "No active preferences." : "Showing up to 100 active preferences."
            case "remember", "forget":
                let changed = try decoder.decode(Bool.self, from: data)
                preferences = []
                if args[3] == "remember" { return changed ? "Preference saved." : "No change." }
                return changed ? "Preference removed." : "No match."
            case "import": return "Stored source #\(try decoder.decode(Int64.self, from: data))."
            case "cite":
                let rows = try decoder.decode([WorkspaceRow].self, from: data)
                return rows.isEmpty ? "No matching excerpts." : rows.map {
                    "[\($0.id)] \($0.label)\n\($0.excerpt)"
                }.joined(separator: "\n\n")
            default: return nil
            }
        } catch {
            return "Unable to read the workspace result."
        }
    }

    private func op_isAgent(_ args: [String]) -> Bool { args.first == "agent" }

    func run(_ args: [String], input: String = "", cloud: String? = nil, candidate: String? = nil, consent: CloudConsent? = nil, images: [StagedImage] = []) {
        guard !active, input.utf8.count <= 262144 else { return }
        let publicCatalog = args == ["models", "openrouter", "public"]
        if publicCatalog && (cloud != nil || candidate != nil || !input.isEmpty || !images.isEmpty) {
            errorText = "Public discovery accepts no credentials or content."
            return
        }
        let auxiliary = args.first == "db" && ["timeline", "sessions", "draft-state"].contains(args.dropFirst(3).first ?? "")
        if !auxiliary { errorText = ""; usage = ""; contextEstimate = ""; providerFailure = nil }
        let discovering = args.first == "models"
        let protocolV2 = ["chat", "ask", "agent"].contains(args.first ?? "")
        if args.first == "preview" { codePreview = nil }
        if args.first == "attachment" { clearAttachment() }
        if discovering { clearCatalog() }
        if op_isAgent(args), !images.isEmpty {
            errorText = "Images are not sent to agent runs."
            return
        }
        if !images.isEmpty {
            guard protocolV2, images.count <= 4,
                  images.allSatisfy({ !$0.data.isEmpty && $0.data.count <= 8 * 1024 * 1024 && Self.imageCode($0.mime) != nil }),
                  images.reduce(0, { $0 + $1.data.count }) <= 12 * 1024 * 1024 else {
                errorText = "Images are not valid for this request."
                return
            }
        }
        let modelIndex = (args.first == "chat" || args.first == "agent") ? 5 : 2
        let selectedModel = args.indices.contains(modelIndex) ? args[modelIndex] : ""
        let advertised = protocolV2 ? modelInfo[selectedModel] : nil
        if !images.isEmpty, advertised?.image != true {
            errorText = "This model does not advertise image input. Choose a vision model or remove the images."
            output = errorText
            return
        }
        let extracting = args.count == 2 && args.first == "attachments" && Self.needsReader(args[1])
        guard let executable = Bundle.main.executableURL?.deletingLastPathComponent()
            .appendingPathComponent(extracting ? "mars-extract" : "mars-core") else { output = "Core unavailable"; return }
        let scope = scopeRevision
        let process = Process()
        let send = Pipe()
        let receive = Pipe()
        process.executableURL = executable
        process.environment = [:]
        let op = args.first ?? ""
        if op == "db", args.dropFirst(3).first == "mcp-check" { agentStatus = "" }
        let streamText = ["chat", "ask", "gguf-stdin", "mlx-stdin"].contains(op)
        showResult = streamText || op == "attachments" || op == "attachment" || (op == "db" && args.dropFirst(3).first == "export")
        let localWorker = op == "gguf-stdin" || op == "mlx-stdin"
        let planning = op == "gguf-plan"
        let selecting = op == "gguf-select"
        if op == "local-catalog" { catalog = nil }
        if selecting { localModel = "" }
        if localWorker && Self.directWorker != nil {
            output = "A local model is running in another window. Stop it or wait for completion."
            return
        }
        if let provider = cloud {
            let index: Int
            switch op {
            case "models", "ask": index = 1
            case "chat", "agent": index = 4
            default: output = "Unexpected provider credential."; return
            }
            guard args.indices.contains(index), args[index] == provider else {
                output = "Provider does not match the selected credential."
                return
            }
        }
        let stored = ["db", "chat", "agent", "init", "migrate", "backup", "verify", "restore"].contains(op)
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
                errorText = "Private key unavailable. Unlock Keychain or set up storage in Settings."
                output = errorText
                return
            }
            flags.append("--vault")
            secrets.append(bytes)
            bytes.resetBytes(in: 0..<bytes.count)
        }
        let account = cloud.flatMap { ProviderAccount($0, slot: slot) }
        var binding: Data?
        let previous = candidate == nil ? nil : account.flatMap { Credentials.get($0.address) }.map(Snapshot.digest)
        if let candidate {
            guard let account, args == ["models", account.provider, "details"],
                  CredentialKind.classify(candidate).permits(account.provider) else {
                errorText = "Choose the matching provider and use an API key."
                return
            }
        }
        if cloud != nil {
            guard let account, let token = candidate ?? Credentials.get(account.address), Credentials.valid(token) else {
                errorText = "Save a valid provider key first."
                output = errorText
                return
            }
            guard CredentialKind.classify(token).permits(account.provider) else {
                errorText = "This key format does not match the account. Check the saved API key."
                return
            }
            if !discovering && consent?.permits(account, token: token) != true {
                errorText = "The cloud account changed. Review the destination and approve again."
                clearCatalog()
                return
            }
            if discovering { binding = Snapshot.digest(token) }
            flags.append("--token")
            var length = UInt16(token.utf8.count).bigEndian
            withUnsafeBytes(of: &length) { secrets.append(contentsOf: $0) }
            secrets.append(contentsOf: token.utf8)
        }
        var envelope = [protocolV2 ? "mars.v2" : "mars.v1", cloud ?? ""]
        if cloud == "openrouter", op == "chat" || op == "ask" || op == "agent", !reasoningEffort.isEmpty {
            guard catalogAccount == account, args.indices.contains(modelIndex),
                  modelInfo[selectedModel]?.efforts?.contains(reasoningEffort) == true else {
                errorText = "Refresh the model list and select a supported reasoning effort."
                return
            }
            envelope.append("--effort=" + reasoningEffort)
        }
        if protocolV2 {
            if let limits = advertised?.limitsJSON { envelope.append("--limits=" + limits) }
            if !images.isEmpty { envelope.append("--images=" + String(images.count)) }
        }
        guard let header = try? JSONEncoder().encode(envelope + flags + args), header.count <= 65536 else {
            output = "Request metadata too large."
            return
        }
        var length = UInt32(header.count).bigEndian
        var packet = withUnsafeBytes(of: &length) { Data($0) }
        packet.append(header)
        packet.append(secrets)
        if protocolV2 {
            let prompt = Data(input.utf8)
            var promptLength = UInt32(prompt.count).bigEndian
            packet.append(withUnsafeBytes(of: &promptLength) { Data($0) })
            packet.append(prompt)
            for image in images {
                guard let code = Self.imageCode(image.mime), image.data.count <= 8 * 1024 * 1024 else {
                    errorText = "Images are not valid for this request."
                    output = errorText
                    return
                }
                var imageLength = UInt32(image.data.count).bigEndian
                packet.append(code)
                packet.append(withUnsafeBytes(of: &imageLength) { Data($0) })
                packet.append(image.data)
            }
        } else {
            packet.append(contentsOf: input.utf8)
        }
        if localWorker {
            // One-shot local workers consume a raw pipe and take over the helper PID.
            packet = Data(input.utf8)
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
        let pressure = localWorker ?
            DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main) : nil
        pressure?.setEventHandler { [weak self, weak process] in
            guard let self, let process, self.worker === process else { return }
            self.stop()
            self.output = "Local inference stopped under memory pressure."
        }
        pressure?.activate()
        worker = process
        output = ""
        active = true
        if streamText || op == "agent" { generation = .starting }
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
                guard localWorker || extracting else { return }
                try? await Task.sleep(nanoseconds: extracting ? 20_000_000_000 : 180_000_000_000)
                if !Task.isCancelled && self.worker === process { self.stop() }
            }
            defer { timeout.cancel(); pressure?.cancel() }
            let data = await Task.detached(priority: .userInitiated) { [self] in
                var data = Data()
                var shown = ""
                var decoded = 0
                var last = Date.distantPast
                // Read chunks off the UI thread. Await each refresh to bound queued work.
                let limit = args.first == "db" ? 6 * 1048576 + 1024 :
                    (args.first == "image" ? 12 * 1048576 + 4096 :
                    (args.first == "agent" ? 8 * 1048576 + 4096 : 1048576 + 1))
                while true {
                    let chunk = reader.availableData
                    if chunk.isEmpty { break }
                    if chunk.count > limit - data.count {
                        await self.stop()
                        data.append(Data("\nOutput limit reached.".utf8))
                        break
                    }
                    data.append(chunk)
                    if streamText && Date().timeIntervalSince(last) > 0.12 {
                        // Decode only newly arrived bytes. Hold back a trailing UTF-8
                        // scalar split across pipe chunks; the final value assigned
                        // after the loop is decoded from the complete buffer.
                        let end = Runner.prefixEnd(data, from: decoded)
                        if end > decoded {
                            shown += String(decoding: data[decoded..<end], as: UTF8.self)
                            decoded = end
                            let snapshot = shown
                            await MainActor.run { if self.scopeRevision == scope {
                                if self.generation == .starting { self.generation = .streaming }
                                self.output = snapshot
                            } }
                        }
                        last = Date()
                    }
                }
                try? reader.close()
                process.waitUntilExit()
                return data
            }.value
            let status = await metadata.value
            if streamText || op == "agent" {
                if process.terminationStatus == 0 { generation = .completed }
                else { generation = generation == .cancelling ? .cancelled : .failed }
            }
            defer {
                if Self.directWorker === process { Self.directWorker = nil }
                worker = nil
                active = false
                runSerial += 1
            }
            guard scopeRevision == scope else { return }
            let structured = op == "local-catalog" || auxiliary || discovering || selecting || planning || op == "attachments" || op == "attachment" || op == "image" || op == "agent"
                || (op == "db" && args.dropFirst(3).first == "find")
            output = structured ? "" : String(decoding: data, as: UTF8.self)
            if selecting && process.terminationStatus != 0 {
                output = "Selection stopped or no compatible variants fit. Check the files or choose one GGUF."
            } else if process.terminationStatus != 0 {
                let detail: String
                if op == "mlx-stdin" {
                    detail = "MLX stopped. Check memory, Python with mlx-lm, model compatibility and prompt length."
                } else if extracting {
                    detail = "Unable to extract safe text. Check the file format, permissions and limits."
                } else if (op == "chat" || op == "ask" || op == "agent" || discovering),
                          let issue = try? JSONDecoder().decode(ProviderFailure.self, from: status),
                          issue.version == "mars.v1" {
                    providerFailure = issue
                    detail = issue.message + (issue.draft ? " Inspect the recovered draft." : "")
                } else {
                    detail = String(decoding: status, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                }
                output += "\n" + (detail.isEmpty ? "Stopped or failed." : detail)
                if op == "db", args.count == 7, ["recover", "discard"].contains(args[3]) {
                    errorText = "Could not update this draft. It may have changed in another window. Review it again."
                    resetDraft()
                    chatRevision += 1
                } else if op == "chat" || op == "ask" || op == "agent" || discovering || op == "attachments" || op == "attachment" || op == "image" || op == "db" {
                    errorText = detail.isEmpty ? "The request did not complete." : detail
                    if op == "chat" { chatRevision += 1 }
                }
            } else if op == "agent" {
                if let report = try? JSONDecoder().decode(AgentReport.self, from: data) {
                    agent = report
                    output = report.text.isEmpty ? "Agent \(report.state) (step \(report.step))." : report.text
                    if !report.error.isEmpty { errorText = report.error }
                    if report.state == "completed" { chatRevision += 1 }
                } else {
                    errorText = "Unable to read the agent result."
                    output = errorText
                }
            } else if op == "attachments" {
                guard let batch = try? JSONDecoder().decode([String].self, from: data),
                      batch.count == args.count - 1,
                      (copies + batch).joined(separator: "\n\n").utf8.count <= 196608 else {
                    errorText = "Unable to attach files. Check the combined 192 KiB limit."
                    return
                }
                copies += batch
                output = ""
            } else if op == "attachment" {
                if let copy = try? JSONDecoder().decode(String.self, from: data) {
                    copies = [copy]
                    output = copy
                } else { errorText = "Unable to read this attachment." }
            } else if op == "image" {
                guard let result = try? JSONDecoder().decode(StagedImageResult.self, from: data),
                      let raw = Data(base64Encoded: result.base64),
                      !raw.isEmpty, raw.count == result.bytes, raw.count <= 8 * 1024 * 1024,
                      Self.imageCode(result.mime) != nil,
                      !result.name.isEmpty, result.name.utf8.count <= 255,
                      !result.name.contains("/"),
                      stagedImages.count < 4,
                      stagedImages.reduce(0, { $0 + $1.data.count }) + raw.count <= 12 * 1024 * 1024 else {
                    errorText = "Unable to stage this image. Choose a PNG, JPEG, WebP or GIF up to 8 MiB."
                    output = errorText
                    return
                }
                stagedImages.append(StagedImage(name: result.name, mime: result.mime, data: raw))
                output = ""
            } else if op == "local-catalog" {
                catalog = try? JSONDecoder().decode(LocalCatalog.self, from: data)
                if let catalog {
                    output = "Candidates: \(catalog.models.count) GGUF, \(catalog.mlx.count) MLX, " +
                        "\(catalog.tools.count) llama-cli."
                    if catalog.partial { output += " Partial scan. Choose a smaller folder to inspect more files." }
                } else { output = "Cannot read the folder results." }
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
                copies = []
                stagedImages = []
                let report = try? JSONDecoder().decode(Counts.self, from: status)
                usage = report?.usageLabel ?? ""
                if usage.isEmpty { usage = "Token usage unavailable" }
                contextEstimate = report?.estimateLabel ?? ""
                if op == "chat" { chatRevision += 1 }
            } else if op == "db", args.count == 6, args[3] == "move" {
                guard (try? JSONDecoder().decode(Bool.self, from: data)) == true else {
                    errorText = "Move failed. Check the destination project and resolve any draft."
                    output = errorText
                    return
                }
                output = ""
                NotificationCenter.default.post(name: .marsSessionRemoved, object: [args[1],args[2],args[4]])
                NotificationCenter.default.post(name: .marsListChanged, object: [args[1],args[5]])
            } else if op == "db", args.count == 6, args[3] == "duplicate" {
                openedBranch = args[5]
                output = ""
                NotificationCenter.default.post(name: .marsListChanged, object: [args[1],args[2]])
            } else if op == "db", args.count >= 4, let result = workspaceResult(args, data) {
                output = result
            } else if op == "preview" {
                codePreview = try? JSONDecoder().decode(String.self, from: data)
                output = codePreview == nil ? "Cannot decode file preview." : ""
            } else if op == "db", args.count == 7, ["fork-before", "branch"].contains(args[3]) {
                openedBranch = args[5]
                output = ""
            } else if op == "db", args.dropFirst(3).first == "find" {
                matches = try? JSONDecoder().decode([WorkspaceRow].self, from: data)
                if matches == nil { errorText = "Could not read search results." }
            } else if args.first == "db", args.dropFirst(3).first == "sessions" {
                if let rows = try? JSONDecoder().decode([SessionItem].self, from: data) {
                    sessions = rows
                }
                output = ""
            } else if op == "db", args.count == 5, args[3] == "draft-state" {
                resetDraft()
                if let state = try? JSONDecoder().decode([Int64].self, from: data), state.count == 2 {
                    draftState = Draft(session: args[4], turn: state[0], bytes: state[1])
                }
                output = ""
            } else if args.first == "db", args.dropFirst(3).first == "flags"
                || args.dropFirst(3).first == "rename" {
                if (try? JSONDecoder().decode(Bool.self, from: data)) != true {
                    errorText = "Conversation not updated. Check the title and refresh the list."
                }
                NotificationCenter.default.post(name: .marsListChanged, object: [args[1],args[2]])
                output = ""
            } else if args.first == "db", args.dropFirst(3).first == "timeline" {
                if let rows = try? JSONDecoder().decode([TimelineMessage].self, from: data) {
                    timeline = rows
                    output = rows.isEmpty ? "" : "\(rows.count) messages loaded."
                } else { output = "Could not read timeline." }
            } else if args.first == "db", args.dropFirst(3).first == "recover" || args.dropFirst(3).first == "discard" {
                resetDraft()
                chatRevision += 1
            } else if args.first == "db", args.dropFirst(3).first == "remove-session", args.count == 6 {
                matches = nil
                NotificationCenter.default.post(name: .marsSessionRemoved, object: Array(args[1...2]) + [args[4]])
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
                if op == "init" || op == "migrate" {
                    NotificationCenter.default.post(name: .marsVaultReady, object: nil)
                }
            } else if discovering {
                if args.last == "details" {
                    if candidate != nil, let account,
                       previous != Credentials.get(account.address).map(Snapshot.digest) {
                        errorText = "Account changed during discovery. Reconnect to replace it."
                        return
                    }
                    acceptCatalog(data, account: account, candidate: candidate, binding: binding)
                } else if let names = try? JSONDecoder().decode([String].self, from: data) {
                    models = names.filter(ModelRoute.validModel)
                    if publicCatalog {
                        catalogStatus = "Public OpenRouter IDs only · no key sent · access and tools unverified."
                    }
                    output = models.isEmpty ? "No usable model IDs returned. Enter an ID manually." :
                        "Found \(models.count) model IDs. Type part of an ID to filter. Chat support varies."
                } else { output = "Unable to read the model list." }
            }

        }
    }
}

struct HiddenWindowTitle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            // Seamless title bar: no title text and no contrasting toolbar
            // material strip; the surface colors come from the columns.
            content.toolbar(removing: .title)
                .toolbarBackground(.hidden, for: .windowToolbar)
        } else {
            content
        }
    }
}

// Bounded, local-only rendering. Preserve the original source for copying.
enum MessageBlock: Equatable {
    case prose(String)
    case code(String, String)
    case table([[String]])
    case formula(String)
    case literal(String)

    static func parse(_ source: String) -> [MessageBlock] {
        guard source.utf8.count <= 32768 else { return [.literal(source)] }
        let lines = source.components(separatedBy: "\n")
        guard lines.count <= 512 else { return [.literal(source)] }
        var result: [MessageBlock] = []
        var prose: [String] = []
        func flush() {
            if !prose.isEmpty {
                result.append(.prose(prose.joined(separator: "\n")))
                prose.removeAll(keepingCapacity: true)
            }
        }
        func cells(_ line: String) -> [String]? {
            guard line.hasPrefix("|"), line.hasSuffix("|"), line.count >= 3,
                  !line.contains("\\|") else { return nil }
            let row = String(line.dropFirst().dropLast()).components(separatedBy: "|")
            guard (2...8).contains(row.count) else { return nil }
            return row.map { $0.trimmingCharacters(in: .whitespaces) }
        }
        var i = 0
        while i < lines.count {
            if result.count >= 64 { return [.literal(source)] }
            let line = lines[i]
            if line.hasPrefix("```") {
                flush()
                let language = String(line.dropFirst(3).prefix(40))
                let start = i + 1
                i = start
                while i < lines.count && lines[i] != "```" { i += 1 }
                result.append(.code(language, lines[start..<i].joined(separator: "\n")))
            } else if line.count > 4 && line.hasPrefix("$$") && line.hasSuffix("$$") {
                flush()
                result.append(.formula(String(line.dropFirst(2).dropLast(2))))
            } else if i + 1 < lines.count, let header = cells(line), let rule = cells(lines[i+1]),
                      header.count == rule.count, rule.allSatisfy({ $0.count >= 3 && $0.allSatisfy { $0 == "-" } }) {
                flush()
                var rows = [header]
                i += 1
                while i + 1 < lines.count, let row = cells(lines[i+1]), row.count == header.count {
                    if rows.count == 32 { return [.literal(source)] }
                    rows.append(row)
                    i += 1
                }
                result.append(.table(rows))
            } else {
                prose.append(line)
            }
            i += 1
        }
        flush()
        return result
    }

    static func math(_ source: String) -> String {
        let symbols = ["\\pi":"π", "\\theta":"θ", "\\alpha":"α", "\\beta":"β", "\\times":"×",
                       "\\leq":"≤", "\\geq":"≥", "\\infty":"∞", "\\sum":"∑", "\\pm":"±"]
        return source.components(separatedBy: " ").map { token in
            if let symbol = symbols[token] { return symbol }
            if token.count == 3 && (token.hasSuffix("^2") || token.hasSuffix("^3")) {
                return String(token.prefix(1)) + (token.hasSuffix("2") ? "²" : "³")
            }
            return token
        }.joined(separator: " ")
    }
}

struct MessageContent: View, Equatable {
    let source: String
    private static let keywords: Set<String> = [
        "let","var","func","class","return","if","else","for","in","while","def","import",
        "fn","pub","mut","use","struct","enum","case","const","function","async","await","try","throw"
    ]

    private func code(_ text: String) -> AttributedString {
        guard text.utf8.count <= 8192 else { return AttributedString(text) }
        var output = AttributedString()
        var word = ""
        func flush() {
            guard !word.isEmpty else { return }
            var part = AttributedString(word)
            if Self.keywords.contains(word) { part.foregroundColor = Color.accentColor }
            else if word.allSatisfy({ $0.isNumber }) { part.foregroundColor = Color.purple }
            output.append(part)
            word = ""
        }
        for ch in text {
            if ch.isLetter || ch.isNumber || ch == "_" { word.append(ch) }
            else { flush(); output.append(AttributedString(String(ch))) }
        }
        flush()
        return output
    }

    private func inline(_ value: String) -> AttributedString {
        var result = (try? AttributedString(markdown: value, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(value)
        result.link = nil
        return result
    }

    @ViewBuilder private func block(_ item: MessageBlock) -> some View {
        switch item {
        case .literal(let value):
            Text(verbatim: value)
        case .prose(let value):
            Text(inline(value))
        case .formula(let text):
            Text(verbatim: MessageBlock.math(text)).font(.system(.body, design: .serif)).italic()
                .padding(12).frame(maxWidth: .infinity).obsidianPanel()
        case .code(let language, let value):
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(verbatim: language.isEmpty ? "Code" : language).lineLimit(1)
                    Spacer()
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(value, forType: .string)
                    } label: { Label("Copy", systemImage: "doc.on.doc") }
                    .buttonStyle(.plain).accessibilityLabel("Copy code")
                }.font(DesignTokens.mono).foregroundColor(DesignTokens.secondaryText)
                    .padding(8).background(DesignTokens.sidebar)
                ScrollView(.horizontal) { Text(code(value)).font(DesignTokens.mono).lineSpacing(3).padding(12) }
            }.obsidianPanel(DesignTokens.well)
        case .table(let rows):
            ScrollView(.horizontal) {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                    ForEach(rows.indices, id: \.self) { r in
                        GridRow {
                            ForEach(rows[r].indices, id: \.self) { c in
                                Text(verbatim: rows[r][c]).font(.system(size: 13)).padding(4).fontWeight(r == 0 ? .semibold : .regular)
                            }
                        }
                        if r < rows.count - 1 { Divider().gridCellUnsizedAxes(.horizontal) }
                    }
                }
            }
        }
    }

    var body: some View {
        let blocks = MessageBlock.parse(source)
        VStack(alignment: .leading, spacing: 8) {
            ForEach(blocks.indices, id: \.self) { index in block(blocks[index]) }
        }
    }
}

struct MessageRow: View {
    let message: Runner.TimelineMessage
    var onBranch: (() -> Void)?
    var onEdit: (() -> Void)?
    var onRegenerate: (() -> Void)?
    var actionsEnabled = true
    @State private var hovering = false
    var body: some View {
        Group {
            if message.role == "user" {
                HStack {
                    Spacer(minLength: 60)
                    VStack(alignment: .trailing, spacing: 2) {
                        MessageContent(source: message.body).equatable().font(DesignTokens.prose).lineSpacing(4)
                            .textSelection(.enabled)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .obsidianPanel()
                        actions
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        BrandMark(width: 16)
                        Text("Mars").font(.system(size: 12, weight: .semibold))
                    }.padding(.bottom, 6)
                    MessageContent(source: message.body).equatable().font(DesignTokens.prose).lineSpacing(4)
                        .textSelection(.enabled)
                    actions
                }
            }
        }
        .onHover { hovering = $0 }
        .modifier(HoverMotion(hovering: hovering))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(message.role == "user" ? "User prompt" : "Assistant response")
    }
    var actions: some View {
        HStack(spacing: 10) {
            if message.truncated {
                Text("Preview truncated").font(.caption2).foregroundColor(.secondary)
            }
            Button { copy(message.body) } label: {
                Label("Copy", systemImage: "doc.on.doc").labelStyle(.iconOnly)
            }
            .buttonStyle(.plain)
            .foregroundColor(.secondary)
            .help("Copy message")
            .accessibilityLabel("Copy message")
            if let onBranch {
                Button(action: onBranch) {
                    Label("Branch", systemImage: "arrow.triangle.branch").labelStyle(.iconOnly)
                }
                .buttonStyle(.plain)
                .foregroundColor(.secondary)
                .disabled(!actionsEnabled)
                .help("Branch through this message")
                .accessibilityLabel("Branch through this message")
            }
            if let onEdit {
                Button(action: onEdit) {
                    Label("Edit", systemImage: "pencil").labelStyle(.iconOnly)
                }
                .buttonStyle(.plain)
                .foregroundColor(.secondary)
                .disabled(!actionsEnabled)
                .help("Edit in new branch")
                .accessibilityLabel("Edit in new branch")
            }
            if let onRegenerate {
                Button(action: onRegenerate) {
                    Label("Regenerate", systemImage: "arrow.clockwise").labelStyle(.iconOnly)
                }
                .buttonStyle(.plain)
                .foregroundColor(.secondary)
                .disabled(!actionsEnabled)
                .help("Review prompt for regeneration")
                .accessibilityLabel("Review prompt for regeneration")
            }
        }
        .opacity(hovering ? 1 : 0.8)
    }
    func copy(_ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }
}

struct VaultControlsView: View {
    @ObservedObject var runner: Runner
    let home: URL
    @AppStorage("activeVault") private var activeVault = "history.mars"
    @State private var vaults = [String]()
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

struct ProviderEditor: View {
    @ObservedObject var runner: Runner
    @Binding var provider: String
    var useModel: ((String) -> Void)? = nil
    @State private var secret = ""
    @State private var secretDestination: String?
    @State private var connecting = false
    @State private var customBase = ""
    @State private var removing = false
    @State private var saving = false
    @State private var status = ""
    @State private var revealModels = false

    @AppStorage("mars.gatewayBases") private var savedBases = ""
    private var providers: [String] { ModelRoute.routes(provider, saved: savedBases) }
    private var target: Binding<String> {
        Binding(get: { provider }, set: { next in
            if providers.contains(provider) { secret = "" }
            change(next)
        })
    }
    private func change(_ next: String) {
        status = ""
        revealModels = false
        provider = next
        runner.clearCatalog()
    }
    private func write(_ value: String) {
        guard let identity = ProviderAccount(provider, slot: runner.slot) else { return }
        let result = identity.replace(value)
        if let base = ModelRoute.gateway(provider),
           result == errSecSuccess || (value.isEmpty && result == errSecItemNotFound) {
            var bases = savedBases.split(separator: ",").map(String.init).filter { $0 != base }
            if !value.isEmpty || ProviderAccount.Slot.allCases.contains(where: { slot in
                guard let id = ProviderAccount(base, slot: slot) else { return false }
                return Credentials.get(id.address) != nil
            }) { bases.insert(base, at: 0) }
            savedBases = bases.prefix(32).joined(separator: ",")
        }
        secret = ""
        runner.clearCatalog()
        revealModels = false
        status = result == errSecSuccess ? (value.isEmpty ? "Removed from this Mac." : "Saved in Keychain. Check the connection to load models.") : "Keychain error \(result)"
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SecureField("Paste API key", text: $secret)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Provider API key")
                .onChange(of: secret) { value in
                    secretDestination = value.isEmpty || !providers.contains(provider) ? nil : provider
                    if !value.isEmpty { status = ""; revealModels = false }
                }
            if !secret.isEmpty && CredentialKind.classify(secret) == .invalid {
                Text("Use an API key without whitespace or a URL. Session and admin tokens are unsupported.").font(.caption)
            } else if CredentialKind.classify(secret) == .sharedGoogle {
                Text("Google key format. Confirm it was issued for Gemini before connecting.").font(.caption)
                if provider != "gemini" { Button("Choose Gemini") { change("gemini") } }
            } else if CredentialKind.classify(secret) == .perplexity {
                Text("Select your Perplexity API. Each route uses a separate saved key.").font(.caption)
                HStack {
                    Button("Sonar") { change("perplexity") }
                    Button("Orchestrator") { change("perplexity-orchestrator") }
                }
            } else if ModelRoute.hint(secret) == "openai" {
                HStack {
                    Button("Chat Completions") { change("openai") }
                    Button("Responses") { change("openai-responses") }
                }
            } else if let hint = ModelRoute.hint(secret), hint != provider {
                Button("Use suggested provider · \(hint)") { change(hint) }
            } else if !secret.isEmpty && ModelRoute.hint(secret) == nil {
                Text("Select the provider manually. The key format is ambiguous.").font(.caption)
            }
            Picker("Provider", selection: target) {
                if !providers.contains(provider) { Text("Choose a cloud provider").tag(provider) }
                ForEach(providers, id: \.self) { Text($0).tag($0) }
            }
            if providers.contains(provider) {
                Picker("Account", selection: $runner.slot) {
                    ForEach(ProviderAccount.Slot.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.onChange(of: runner.slot) { _ in
                    secret = ""
                    status = ""
                    revealModels = false
                    runner.restoreModels(provider)
                }
            }
            DisclosureGroup("Custom OpenAI-compatible gateway") {
                TextField("https://host.example/v1", text: $customBase)
                Text("Enter a public HTTPS base ending in /v1. Do not include a secret. Saving a key remembers the base address in local preferences. Changing gateways clears the unsaved key.").font(.caption)
                Button("Use this gateway") {
                    guard let base = ModelRoute.gateway(customBase) else { return }
                    secret = ""
                    change(base)
                    customBase = ""
                }.disabled(ModelRoute.gateway(customBase) == nil)
            }
            if providers.contains(provider) {
                if secret.isEmpty {
                    HStack {
                        Button("Check & list models") {
                            status = ""
                            revealModels = true
                            runner.run(["models", provider, "details"], cloud: provider)
                        }
                        Button("Saved models") {
                            runner.restoreModels(provider)
                            revealModels = true
                        }
                        Button("Remove…") { removing = true }
                    }
                } else {
                    HStack {
                        Button("Connect…") { connecting = true }.buttonStyle(.borderedProminent)
                        Button("Save offline…") { saving = true }
                    }.disabled(!CredentialKind.classify(secret).permits(provider))
                }
                Text("Only \(provider) receives the key. A public catalog alone cannot verify credentials or chat access.")
                    .font(.caption).foregroundColor(.secondary)
            }
            if provider == "openai-responses" {
                Text("OpenAI Responses · Text only. Requests disable response storage. Provider retention rules still apply.").font(.caption)
            } else if provider == "perplexity" {
                Text("Sonar uses the original chat endpoint. If listing is unavailable, save offline and enter the exact Sonar model ID.").font(.caption)
            } else if provider == "perplexity-orchestrator" {
                Text("Orchestrator routes requests through Perplexity to the selected model provider. Choose a text chat model.").font(.caption)
            }
            if !status.isEmpty { Text(status).font(.callout) }
            if revealModels {
                if runner.active { ProgressView().controlSize(.small) }
                else if !runner.errorText.isEmpty { Text(runner.errorText).foregroundColor(.red) }
                else if runner.models.isEmpty { Text("No models listed. Enter an ID manually in Chat.") }
                else {
                    Text(runner.catalogStatus).font(.caption)
                    Text("\(runner.models.count) discovered models").font(.caption)
                    ScrollView {
                        LazyVStack(alignment: .leading) {
                            ForEach(runner.models, id: \.self) { id in
                                HStack {
                                    Text(verbatim: id).textSelection(.enabled)
                                    Spacer()
                                    Button("Use") {
                                        guard runner.catalogAccount == ProviderAccount(provider, slot: runner.slot) else { return }
                                        ModelRoute.remember(provider, id, slot: runner.slot)
                                        if let useModel { useModel(id); status = "Selected " + id }
                                        else { status = "Default for new windows. Use Apply default in an open chat." }
                                    }
                                    .accessibilityLabel("Use model \(id)")
                                }
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 110)
                }
            }
        }
        .disabled(runner.active)
        .confirmationDialog("Connect \(runner.slot.rawValue) to \(provider)?", isPresented: $connecting, titleVisibility: .visible) {
            Button("Check catalog and save key") {
                guard CredentialKind.classify(secret).permits(provider) else { return }
                revealModels = true
                runner.run(["models", provider, "details"], cloud: provider, candidate: secret)
                secret = ""
            }
        } message: {
            Text("Send this key only to the selected provider. Replace the saved key if usable model IDs return. A public list does not establish chat access. No prompt will be sent.")
        }
        .onChange(of: runner.catalogAccount) { identity in
            if let identity, let base = ModelRoute.gateway(identity.provider) {
                let rest = savedBases.split(separator: ",").map(String.init).filter { $0 != base }
                savedBases = ([base] + rest).prefix(32).joined(separator: ",")
            }
        }
        .confirmationDialog("Save or replace the \(provider) key for \(runner.slot.rawValue) without checking?", isPresented: $saving, titleVisibility: .visible) {
            Button("Save in Keychain") { if CredentialKind.classify(secret).permits(provider) { write(secret) } }
        }
        .confirmationDialog("Remove the \(runner.slot.rawValue) key for \(provider) from this Mac?", isPresented: $removing) {
            Button("Remove local key", role: .destructive) { write("") }
        }
        .onChange(of: provider) { name in
            if !secret.isEmpty {
                let kind = CredentialKind.classify(secret)
                if kind != .ambiguous && kind.permits(name) { secretDestination = name }
                else if let bound = secretDestination, bound != name { secret = "" }
                else if providers.contains(name) { secretDestination = name }
            }
            revealModels = false
            status = ""
        }
        .onDisappear { secret = ""; customBase = "" }
    }
}

struct GeneralPreferences: View {
    @AppStorage("mars.appearance") var appearance = "system"
    @AppStorage("mars.follow") var follow = true
    @AppStorage("mars.rememberModels") var rememberModels = true
    @AppStorage("recentModels") var recents = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Appearance", selection: $appearance) {
                Text("System").tag("system")
                Text("Light").tag("light")
                Text("Dark").tag("dark")
            }
            Toggle("Follow new messages when opening a chat", isOn: $follow)
            Toggle("Keep a recent model list", isOn: $rememberModels)
            Button("Clear recent models") { recents = "" }.disabled(recents.isEmpty)
        }
    }
}

struct SettingsView: View {
    @ObservedObject var runner: Runner
    let home: URL
    @State private var settingsProvider = "local"
    @State private var showLocal = false
    @AppStorage("mars.appearance") private var appearance = "system"
    var body: some View {
        TabView {
            VaultControlsView(runner: runner, home: home)
                .padding(20)
                .tabItem { Label("Privacy & Storage", systemImage: "lock.shield") }
            GeneralPreferences().padding(20).tabItem { Label("General", systemImage: "slider.horizontal.3") }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Picker("Connection type", selection: $showLocal) {
                        Text("Providers & keys").tag(false)
                        Text("Local models").tag(true)
                    }.pickerStyle(.segmented).disabled(runner.active)
                    if showLocal {
                        Text("Discover local GGUF files").font(DesignTokens.heading)
                        Text("Inspect models here without loading them. Use the Local workspace to run a model.")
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
                    } else { ProviderEditor(runner: runner, provider: $settingsProvider) }
                }.padding(20).onChange(of: showLocal) { _ in runner.output = ""; runner.catalog = nil }
            }
            .tabItem { Label("Providers", systemImage: "key") }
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
                shortcutRow("Send message", "⌘↩")
                shortcutRow("Stop generating", "⌘. / Esc")
                Spacer()
            }
            .padding(20)
            .tabItem { Label("Shortcuts", systemImage: "keyboard") }
            VStack(alignment: .leading, spacing: 12) {
                Text("Diagnostics").font(DesignTokens.heading)
                LabeledContent("System", value: ProcessInfo.processInfo.operatingSystemVersionString)
                LabeledContent("Physical memory", value: ByteCountFormatter.string(fromByteCount: Int64(ProcessInfo.processInfo.physicalMemory), countStyle: .memory))
                LabeledContent("Logical processors", value: String(ProcessInfo.processInfo.activeProcessorCount))
                LabeledContent("Architecture", value: Self.architecture)
                Divider()
                Text("Application data").font(.headline)
                Text(home.path).textSelection(.enabled)
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([home]) }
                Spacer()
            }.padding(20).tabItem { Label("Diagnostics", systemImage: "waveform.path.ecg") }
            VStack(alignment: .leading, spacing: 8) {
                BrandMark(width: 48)
                Text("Mars").font(.title3.weight(.semibold))
                Text("Version 0.1.0-dev").foregroundColor(.secondary)
                Text("Native SwiftUI client · Rust helper").foregroundColor(.secondary)
                Spacer()
            }
            .padding(20)
            .tabItem { Label("About", systemImage: "info.circle") }
        }
        .frame(width: 740, height: 540).background(DesignTokens.workspace)
        .preferredColorScheme(appearance == "system" ? nil : (appearance == "dark" ? .dark : .light))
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

enum DesignTokens {
    static func adaptive(light: UInt32, dark: UInt32, contrast: Bool = false) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let darkMode = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let high = appearance.bestMatch(from: [.accessibilityHighContrastDarkAqua, .accessibilityHighContrastAqua, .darkAqua, .aqua])
            let boost = contrast && (high == .accessibilityHighContrastDarkAqua || high == .accessibilityHighContrastAqua)
            let value: UInt32 = boost ? (darkMode ? 0xA1A0A5 : 0x47464B) : (darkMode ? dark : light)
            return NSColor(
                srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
                green: CGFloat((value >> 8) & 0xFF) / 255,
                blue: CGFloat(value & 0xFF) / 255,
                alpha: 1
            )
        })
    }
    static let workspace = adaptive(light: 0xFFFFFF, dark: 0x141313)
    static let sidebar = adaptive(light: 0xF7F3F2, dark: 0x191819)
    static let well = adaptive(light: 0xFFFFFF, dark: 0x0E0E0E)
    static let elevated = sidebar
    static let hover = adaptive(light: 0xF1EDED, dark: 0x201F20)
    static let selected = adaptive(light: 0xEBE7E7, dark: 0x2B2A2A)
    static let border = adaptive(light: 0xE2E0E4, dark: 0x2C2B2E, contrast: true)
    static let primaryText = adaptive(light: 0x1C1B1C, dark: 0xE5E2E1)
    static let secondaryText = adaptive(light: 0x47464B, dark: 0xA1A0A5)
    static let mutedText = secondaryText
    static let ink = adaptive(light: 0x18181B, dark: 0xE4E1E6)
    static let onInk = adaptive(light: 0xFFFFFF, dark: 0x1B1B1E)
    static let error = adaptive(light: 0xBA1A1A, dark: 0xFFB4AB)
    static let readingColumn: CGFloat = 720
    static let composerWidth: CGFloat = 680
    static let prose = Font.system(size: 14)
    static let mono = Font.system(size: 12, design: .monospaced)
    static let heading = Font.system(size: 20, weight: .semibold)
    static let display = Font.system(size: 28, weight: .semibold)
    static let rowHeight: CGFloat = 28
    static let rowRadius: CGFloat = 6
}

private extension View {
    func obsidianPanel(_ fill: Color = DesignTokens.sidebar, radius: CGFloat = 8) -> some View {
        background(fill, in: RoundedRectangle(cornerRadius: radius))
            .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(DesignTokens.border, lineWidth: 1))
    }
}

private struct HoverMotion: ViewModifier {
    @Environment(\.accessibilityReduceMotion) var reduced
    let hovering: Bool
    func body(content: Content) -> some View {
        content.animation(reduced ? nil : .easeOut(duration: 0.08), value: hovering)
    }
}

struct BrandMark: View {
    #if MARS_RUNNER_TEST
    private static let artwork: NSImage? = Bundle.main.executableURL
        .map { $0.deletingLastPathComponent().appendingPathComponent("BrandMark.png") }
        .flatMap { NSImage(contentsOf: $0) }
    #else
    private static let artwork: NSImage? = Bundle.main.url(forResource: "BrandMark", withExtension: "png")
        .flatMap { NSImage(contentsOf: $0) }
    #endif
    var width: CGFloat = 100
    var body: some View {
        Group {
            if let image = Self.artwork {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: width)
            } else {
                Image(systemName: "circle.dotted")
                    .font(.system(size: width * 0.5))
                    .foregroundColor(DesignTokens.secondaryText)
            }
        }
        .accessibilityLabel("Mars")
    }
}

struct SidebarRow: View {
    let title: String
    let symbol: String
    var selected: Bool = false
    var action: () -> Void
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 16))
                    .foregroundColor(DesignTokens.primaryText.opacity(0.8))
                    .frame(width: 20)
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(DesignTokens.primaryText)
                Spacer()
            }
            .padding(.horizontal, 12)
            .frame(height: DesignTokens.rowHeight)
            .background(selected ? DesignTokens.selected : (hovering ? DesignTokens.hover : Color.clear),
                        in: RoundedRectangle(cornerRadius: DesignTokens.rowRadius))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .modifier(HoverMotion(hovering: hovering))
        .accessibilityLabel(title)
    }
}

struct ConversationRow<MenuContent: View>: View {
    let item: Runner.SessionItem
    let selected: Bool
    var running = false
    var onSelect: () -> Void
    @ViewBuilder var menu: () -> MenuContent
    @State private var hovering = false
    var body: some View {
        HStack(spacing: 2) {
        Button(action: onSelect) {
            HStack(spacing: 8) {
                if item.pinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 10))
                        .foregroundColor(DesignTokens.mutedText)
                }
                Text(item.title.isEmpty ? item.id : item.title)
                    .font(.system(size: 13))
                    .foregroundColor(DesignTokens.primaryText)
                    .lineLimit(1)
                Spacer()
                if running {
                    ProgressView().controlSize(.mini)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: DesignTokens.rowHeight)
            .background(selected ? DesignTokens.selected : (hovering ? DesignTokens.hover : Color.clear),
                        in: RoundedRectangle(cornerRadius: DesignTokens.rowRadius))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .modifier(HoverMotion(hovering: hovering))
        .contextMenu { menu() }
        .help(item.title.isEmpty ? item.id : item.title)
        .accessibilityLabel("Open conversation \(item.title)")
        Menu { menu() } label: { Image(systemName: "ellipsis").frame(width: 24, height: 24) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("Actions for \(item.title)")
        }
    }
}

struct ModelSelector<PopoverContent: View>: View {
    let title: String
    let provider: String
    let isLocal: Bool
    @Binding var presented: Bool
    @ViewBuilder var popover: () -> PopoverContent
    @State private var hovering = false
    var body: some View {
        Button { presented = true } label: {
            HStack(spacing: 6) {
                Image(systemName: isLocal ? "cpu" : "cloud")
                    .font(.system(size: 12))
                    .foregroundColor(DesignTokens.secondaryText)
                Text(title.isEmpty ? "Select model" : title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(DesignTokens.primaryText)
                    .lineLimit(1)
                Text(provider).lineLimit(1).truncationMode(.middle).frame(maxWidth: 130)
                    .font(.system(size: 12))
                    .foregroundColor(DesignTokens.mutedText)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(DesignTokens.mutedText)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(hovering ? DesignTokens.hover : DesignTokens.elevated, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(DesignTokens.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .modifier(HoverMotion(hovering: hovering))
        .accessibilityLabel("Choose model")
        .popover(isPresented: $presented) { popover() }
    }
}

struct ChatComposer<ToolsContent: View>: View {
    @Binding var text: String
    let isActive: Bool
    let canSend: Bool
    var focused: FocusState<Bool>.Binding
    var onSend: () -> Void
    var onStop: () -> Void
    var onAttach: () -> Void
    var onImage: () -> Void
    let selectedModel: String
    var openModels: () -> Void
    @ViewBuilder var tools: () -> ToolsContent
    @State private var hovering = false
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topLeading) {
                if text.isEmpty {
                    Text("Ask Mars anything, type / for commands or @ for context")
                        .font(.system(size: 15))
                        .foregroundColor(DesignTokens.mutedText)
                        .padding(.top, 1)
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $text)
                    .focused(focused)
                    .font(DesignTokens.prose)
                    .scrollContentBackground(.hidden)
                    .background(Color.clear)
                    .frame(height: editorHeight)
                    .accessibilityLabel("Message")
                    .accessibilityIdentifier("mars.composer")
            }
            HStack(spacing: 12) {
                Button(action: onImage) {
                    Label("Image", systemImage: "photo")
                        .font(.system(size: 12))
                        .foregroundColor(DesignTokens.secondaryText)
                }
                .buttonStyle(.plain)
                .disabled(isActive)
                .help("Add an image for a vision-capable model")
                .accessibilityLabel("Add image for model input")
                Button(action: onAttach) {
                    Label("Attach", systemImage: "paperclip")
                        .font(.system(size: 12))
                        .foregroundColor(DesignTokens.secondaryText)
                }
                .buttonStyle(.plain)
                .keyboardShortcut("o", modifiers: [.command, .shift])
                .disabled(isActive)
                .help("Attach text, PDF text or image OCR")
                .accessibilityLabel("Attach a file for text review")
                Menu {
                    tools()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "wrench.and.screwdriver").font(.system(size: 13))
                        Text("Tools").font(.system(size: 13))
                        Image(systemName: "chevron.down").font(.system(size: 9))
                    }
                    .foregroundColor(DesignTokens.secondaryText)
                }
                .menuStyle(.borderlessButton)
                .accessibilityLabel("Tools")
                Button(action: openModels) {
                    Label(selectedModel.isEmpty ? "Model" : selectedModel, systemImage: "cpu")
                        .lineLimit(1).truncationMode(.middle).frame(maxWidth: 180)
                }.buttonStyle(.plain).disabled(isActive).accessibilityLabel("Choose model for message")
                Spacer(minLength: 0)
                if isActive {
                    Button(action: onStop) {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(DesignTokens.onInk)
                            .frame(width: 32, height: 28)
                            .background(DesignTokens.ink, in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel("Stop generating")
                    .accessibilityIdentifier("mars.stop")
                } else {
                    Button(action: onSend) {
                        HStack(spacing: 6) {
                            Text("Send").font(.system(size: 13, weight: .medium))
                            Text("⌘↩").font(DesignTokens.mono)
                        }.padding(.horizontal, 10).frame(height: 28)
                            .foregroundColor(canSend ? DesignTokens.onInk : DesignTokens.mutedText)
                            .background(canSend ? DesignTokens.ink : DesignTokens.hover, in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!canSend)
                    .accessibilityLabel("Send message")
                    .accessibilityIdentifier("mars.send")
                }
            }
        }
        .padding(12)
        .frame(maxWidth: DesignTokens.composerWidth)
        .obsidianPanel(DesignTokens.sidebar, radius: 10)
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(focused.wrappedValue ? DesignTokens.secondaryText : Color.clear))
        .onHover { hovering = $0 }
        .modifier(HoverMotion(hovering: hovering))
    }
    var editorHeight: CGFloat {
        var lines = 1, column = 0
        for ch in text {
            if ch == "\n" { lines += 1; column = 0 }
            else { if column == 58 { lines += 1; column = 0 }; column += 1 }
            if lines >= 7 { return 154 }
        }
        return min(154, max(44, CGFloat(lines) * 22 + 6))
    }
}

struct EmptyConversationView<ComposerContent: View>: View {
    @ViewBuilder var composer: () -> ComposerContent
    var body: some View {
        VStack(spacing: 12) {
            Spacer(minLength: 8)
            BrandMark(width: 48)
            Text("Ready when you are").font(DesignTokens.display).tracking(-0.4)
            Text("Choose a model, then type / for commands or @ to add context.")
                .foregroundColor(DesignTokens.secondaryText).font(.system(size: 13))
                .multilineTextAlignment(.center)
            Spacer(minLength: 8)
            composer().padding(.bottom, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct WorkspaceToolbar<SelectorContent: View, TrailingContent: View>: View {
    @ViewBuilder var selector: () -> SelectorContent
    @ViewBuilder var trailing: () -> TrailingContent
    var body: some View {
        HStack(spacing: 8) {
            selector()
            trailing()
        }
        .padding(.horizontal, 16)
        .frame(height: 44)
        .overlay(alignment: .bottom) { DesignTokens.border.frame(height: 1) }
    }
}


// One contiguous edit hunk, bounded by the same 64 KiB limit as policy.preview.
// Matching UTF-8 rather than canonical equivalence keeps whitespace and Unicode changes visible.
struct ReviewedChange {
    let original: String
    let proposed: String
    let start: Int
    let removed: String
    let added: String

    init?(_ before: String, _ after: String) {
        guard before.utf8.count <= 65536, after.utf8.count <= 65536,
              !after.utf8.contains(0), !before.utf8.elementsEqual(after.utf8) else { return nil }
        let a = before.components(separatedBy: "\n")
        let b = after.components(separatedBy: "\n")
        var first = 0, endA = a.count, endB = b.count
        while first < min(endA, endB), a[first].utf8.elementsEqual(b[first].utf8) { first += 1 }
        while endA > first, endB > first, a[endA-1].utf8.elementsEqual(b[endB-1].utf8) {
            endA -= 1
            endB -= 1
        }
        start = first + 1
        original = before
        proposed = after
        removed = a[first..<endA].map { "- " + $0 }.joined(separator: "\n")
        added = b[first..<endB].map { "+ " + $0 }.joined(separator: "\n")
    }

    // Export only a new file. Never follow aliases or overwrite the source.
    func saveCopy(_ url: URL) throws {
        guard url.isFileURL, url.path.hasPrefix("/"), !url.lastPathComponent.hasPrefix("."),
              url.path == url.standardizedFileURL.path else { throw CocoaError(.fileWriteInvalidFileName) }
        let fd = Darwin.open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW_ANY | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try file.write(contentsOf: Data(proposed.utf8))
        try file.synchronize()
        try file.close()
    }
}

private struct CodeReview: View {
    let name: String
    let source: String
    @State private var draft: String
    @State private var pending: ReviewedChange?
    @State private var status = ""
    init(name: String, source: String) {
        self.name = name
        self.source = source
        _draft = State(initialValue: source)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(name, systemImage: "doc.text").font(.headline).lineLimit(1)
            if let change = pending {
                Label("Review changes from line " + String(change.start), systemImage: "lock.shield").font(.headline)
                ScrollView([.horizontal, .vertical]) {
                    VStack(alignment: .leading, spacing: 4) {
                        if !change.removed.isEmpty {
                            Text(verbatim: change.removed).foregroundColor(DesignTokens.error)
                        }
                        if !change.added.isEmpty {
                            Text(verbatim: change.added).foregroundColor(DesignTokens.primaryText)
                        }
                    }.font(DesignTokens.mono).textSelection(.enabled).padding(12)
                }.frame(height: 240).obsidianPanel(DesignTokens.well)
                Text("Saving creates a new plaintext file. The original stays unchanged. No command will run.")
                HStack {
                    Button("Discard changes", role: .destructive) { draft = source; pending = nil; status = "" }
                    Button("Edit") { pending = nil; status = "" }
                    Spacer()
                    Button("Save reviewed copy…") { export(change) }
                }
            } else {
                TextEditor(text: $draft).font(DesignTokens.mono).scrollContentBackground(.hidden)
                    .accessibilityLabel("Proposed file contents").padding(12).frame(height: 240).obsidianPanel(DesignTokens.well)
                    .onChange(of: draft) { _ in status = "" }
                HStack {
                    Text(String(draft.utf8.count) + " / 65536 bytes").font(DesignTokens.mono)
                        .foregroundColor(draft.utf8.count > 65536 ? DesignTokens.error : DesignTokens.secondaryText)
                    Spacer()
                    Button("Review changes") {
                        pending = ReviewedChange(source, draft)
                        if pending == nil { status = "Make a change and use UTF-8 text without NUL bytes, up to 64 KiB." }
                    }.disabled(source.utf8.elementsEqual(draft.utf8))
                }
            }
            if !status.isEmpty { Text(status).textSelection(.enabled) }
        }.padding(12).obsidianPanel().accessibilityElement(children: .contain)
    }
    private func export(_ change: ReviewedChange) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Reviewed-" + (name as NSString).lastPathComponent
        panel.message = "Choose a new filename in a trusted folder. Existing files are never replaced."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try change.saveCopy(url)
            pending = nil
            status = "Saved " + url.lastPathComponent
        } catch { status = "Save failed. Choose an unused filename and check for a partial copy." }
    }
}

struct Workspace: View {
    @StateObject private var runner = Runner()
    let home: URL
    @SceneStorage("mars.provider") private var provider = UserDefaults.standard.string(forKey: "lastProvider") ?? "local"
    @State private var model = UserDefaults.standard.string(forKey: "lastModel") ?? ""
    @AppStorage("mars.appearance") private var appearance = "system"
    @AppStorage("mars.follow") private var followDefault = true
    @AppStorage("mars.rememberModels") private var rememberModels = true
    @AppStorage("mars.favoriteModels") private var favorites = ""
    @State private var showAccounts = false
    @SceneStorage("mars.section") private var section = "Chat"
    @SceneStorage("mars.project") private var project = "personal"
    @SceneStorage("mars.session") private var session = "first"
    @SceneStorage("mars.collapsed") private var collapsed = false
    @SceneStorage("mars.width") private var windowWidth = 0.0
    @State private var dragStart: CGFloat?
    @State private var liveWidth: CGFloat?
    @State private var moveTarget: String?
    @State private var destination = ""
    @State private var reviewFiles = false
    @State private var onboarding = false
    @AppStorage("sidebarWidth") private var storedSidebarWidth = 240.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @SceneStorage("mars.inspectorWidth") private var inspectorWidth = 420.0
    @State private var inspectorStart: CGFloat?
    @State private var compactSplit = false
    @State private var showInspector = false
    @State private var paletteIndex = 0
    @State private var onboardingProvider = false
    @State private var showPalette = false
    @State private var commandSearch = ""
    @FocusState private var commandFocused: Bool
    @State private var searchTerm = ""
    @FocusState private var searchFocused: Bool
    @FocusState private var composerFocused: Bool
    @State private var followLatest = true
    @State private var showArchived = false
    @State private var showModelPopover = false
    @State private var accountGroups: [(String, [ProviderAccount])] = []
    @State private var browsingAccounts = false
    @State private var accountMessage = ""
    @State private var pendingAccountModel: String?
    @State private var modelIndex = 0
    @State private var modelFilter = ""
    @FocusState private var modelFilterFocused: Bool
    @AppStorage("recentModels") private var recentModels = ""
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
    @State private var agentMode = false
    @State private var showAgentSettings = false
    @State private var useInstructions = false
    @State private var restoring: Runner.Activity?
    @AppStorage("agentWorkspace") private var agentFolder = ""
    @State private var confirmAttachment = false
    @State private var confirmRemoval = false
    @State private var projectEntry = ""
    @State private var cancelTask: Int64?
    @State private var taskScheduled = false
    @State private var taskDate = Date()
    @State private var taskPriority = 0
    @State private var confirmForget = false
    @State private var consent: Runner.CloudConsent?
    @State private var folder = ""
    @State private var localExecutable = ""
    @State private var mlxPython = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".local/share/uv/tools/mlx-lm/bin/python").path
    @State private var mlxFolder = ""
    @State private var confirmMLX = false
    @State private var requestMetal = false
    @State private var confirmLocal = false
    @State private var serverPort = ""
    var local: [String] {
        ["local", "ollama", "lmstudio"] + (provider.hasPrefix("local:") ? [provider] : [])
    }
    func selectProvider(_ name: String, modelID: String = "") {
        guard !runner.active else { return }
        consent = nil
        modelFilter = ""
        runner.clearCatalog()
        runner.errorText = ""
        provider = name
        model = modelID
        runner.clearAgent()
        runner.restoreModels(name)
    }
    var providerSelection: Binding<String> {
        Binding(get: { provider }, set: { selectProvider($0) })
    }
    @AppStorage("mars.gatewayBases") private var savedBases = ""
    var remote: [String] { ModelRoute.routes(provider, saved: savedBases) }
    @AppStorage("activeVault") private var activeVault = "history.mars"
    var legacy: String { home.appendingPathComponent("history.sqlite").path }
    var vault: String {
        #if MARS_RUNNER_TEST
        if let testVault { return testVault }
        #endif
        return home.appendingPathComponent(Self.validVault(activeVault) ? activeVault : "history.mars").path
    }
    #if MARS_RUNNER_TEST
    @State private var testVault: String?
    /// Deterministic composer-submission probe input, consumed in onAppear
    /// where @State/@SceneStorage setters are effective.
    static var composerProbe: (text: String, provider: String, model: String, vault: String, project: String, session: String)?
    static var composerProbeFired = false
    static var composerProbeConsumed = false
    static var composerProbeRunner: Runner?
    static var composerProbeInputAfterSend: String?
    static var composerProbeRoute = ""
    var testRunner: Runner { runner }
    var testComposerText: String { input }
    #endif
    var vaultExists: Bool { FileManager.default.fileExists(atPath: vault) }
    var db: [String] { ["db", vault, project] }
    static func validVault(_ name: String) -> Bool {
        if name == "history.mars" { return true }
        guard name.hasPrefix("restored-"), name.hasSuffix(".mars") else { return false }
        return UUID(uuidString: String(name.dropFirst(9).dropLast(5))) != nil
    }
    var body: some View {
        workspaceSplit
        .frame(minWidth: 920, minHeight: 620)
        .modifier(HiddenWindowTitle())
        .foregroundColor(DesignTokens.primaryText)
        .preferredColorScheme(appearance == "system" ? nil : (appearance == "dark" ? .dark : .light))
        .confirmationDialog("Remove \(pendingRemovalSession) from \(project)?", isPresented: $confirmRemoval, titleVisibility: .visible) {
            Button("Save a copy and remove…", role: .destructive) { exportSession(pendingRemovalSession, removing: true) }
        } message: {
            Text("Resolve any draft first. The recovery copy requires this Mac’s Keychain entry. Memories and other copies will remain.")
        }
        .sheet(isPresented: $showPalette) { palette }
        .onChange(of: showPalette) { open in
            // Sheet dismissal does not restore @FocusState; return keyboard
            // focus to the composer so typing goes where the user expects.
            if !open && section == "Chat" && !showModelPopover {
                DispatchQueue.main.async { composerFocused = true }
            }
        }
        .onChange(of: runner.slot) { _ in
            consent = nil
            modelFilter = ""
            if remote.contains(provider) { model = pendingAccountModel ?? "" }
            pendingAccountModel = nil
            mode = mode == .history ? .prompt : mode
        }
        .onChange(of: showModelPopover) { open in
            if !open { browsingAccounts = false; accountGroups = [] }
            if open && !runner.active && remote.contains(provider) && runner.models.isEmpty {
                runner.restoreModels(provider)
            }
            if !open && section == "Chat" && !showPalette {
                DispatchQueue.main.async { composerFocused = true }
            }
        }
        .sheet(isPresented: $reviewFiles) { fileReview }
        .sheet(isPresented: $onboarding) { onboardingView }
        .alert("Move to an existing project", isPresented: Binding(
            get: { moveTarget != nil }, set: { if !$0 { moveTarget = nil } })) {
            TextField("Destination project", text: $destination)
            Button("Cancel", role: .cancel) { moveTarget = nil }
            Button("Move") {
                if let target = moveTarget { runner.run(db + ["move", target, destination]) }
                moveTarget = nil
            }.disabled(destination.isEmpty || destination == project)
        } message: { Text("All saved messages move together. Project preferences stay behind.") }
        .alert("Rename conversation", isPresented: Binding(
            get: { renameTarget != nil },
            set: { if !$0 { renameTarget = nil } }
        )) {
            TextField("Title", text: $renameText)
            Button("Cancel", role: .cancel) { renameTarget = nil }
            Button("Rename") {
                let title = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
                if let target = renameTarget, !title.isEmpty {
                    runner.run(db + ["rename", target, title])
                }
                renameTarget = nil
            }
        }
        .onChange(of: section) { _ in
            input = ""; field = ""; consent = nil
            runner.catalog = nil
            runner.preferences = []
            runner.codePreview = nil
            runner.tasks = []
            runner.projectIDs = []
            projectEntry = ""
            runner.output = ""; runner.timeline = []; runner.resetDraft()
            if section == "Chat" && !runner.active { loadConversation() }
        }
        .onChange(of: [provider, model, project, session, section]) { _ in
            runner.reasoningEffort = ""
            runner.clearAttachment()
            runner.usage = ""
            if mode == .history { mode = .prompt }
            consent = nil
        }
        .onChange(of: input) { _ in consent = nil }
        .onChange(of: mode) { _ in
            if !runner.active { runner.clearAttachment() }
            consent = nil
            if !runner.active { runner.output = ""; runner.showResult = false }
        }
        .onChange(of: session) { _ in
            followLatest = followDefault
            runner.resetDraft()
            runner.errorText = ""
            if section == "Chat" { loadConversation() }
        }
        .onChange(of: project) { _ in
            runner.resetScope()
            queuedPrompt = nil
            reloadScope = runner.active
            input = ""
            searchTerm = ""
            field = ""
            cancelTask = nil
            taskScheduled = false
            taskPriority = 0
            didAutoSelect = false
            session = "chat-" + UUID().uuidString
        }
        .onChange(of: activeVault) { _ in
            didAutoSelect = false
            searchTerm = ""
            field = ""
            cancelTask = nil
            projectEntry = ""
            confirmForget = false
            runner.resetScope()
            queuedPrompt = nil
            reloadScope = runner.active
            mode = .prompt
            consent = nil
            input = ""
            loadConversation()
        }
        .onReceive(NotificationCenter.default.publisher(for: .marsListChanged)) { notice in
            guard let scope = notice.object as? [String], scope == [vault,project] else { return }
            runner.matches = nil
            if runner.active { pendingSessions = true } else { loadSessions() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .marsSessionRemoved)) { notice in
            sessionRemoved(notice)
        }
        .onReceive(NotificationCenter.default.publisher(for: .marsVaultReady)) { _ in
            if section == "Chat" && !runner.active { loadConversation() }
        }
        .onChange(of: runner.chatRevision) { _ in
            if section == "Chat" { loadConversation() }
        }
        .onChange(of: runner.runSerial) { _ in
            guard !runner.active else { return }
            if reloadScope {
                reloadScope = false
                loadConversation()
                return
            }
            if let selected = runner.openedProject {
                runner.openedProject = nil
                project = selected
                projectEntry = ""
                return
            }
            if let fork = runner.openedBranch {
                runner.openedBranch = nil
                didAutoSelect = true
                mode = .prompt
                consent = nil
                runner.clearAttachment()
                runner.timeline = []
                session = fork
                input = queuedPrompt ?? ""
                queuedPrompt = nil
                composerFocused = true
                return
            }
            queuedPrompt = nil
            // Resume the most recent non-empty conversation once per window
            // when the restored session is unknown. Never interrupt a chat in
            // progress or an unsent draft. The timeline is started directly
            // because a session change alone could be dropped while a helper
            // is active; the remaining loads drain on later completions.
            if !didAutoSelect, pendingDraft, !runner.active, input.isEmpty,
               !runner.sessions.contains(where: { $0.id == session }),
               let latest = runner.sessions.first(where: { !$0.archived && $0.messages > 0 }) {
                didAutoSelect = true
                pendingSessions = false
                pendingDraft = false
                session = latest.id
                loadTimeline()
                pendingSessions = true
                return
            }
            if pendingTimeline {
                pendingTimeline = false
                loadConversation()
                return
            }
            if pendingSessions {
                pendingSessions = false
                pendingDraft = true
                loadSessions()
            } else if pendingDraft {
                pendingDraft = false
                checkDraft()
            }
        }

        .onAppear {
            #if MARS_RUNNER_TEST
            if CommandLine.arguments.contains("--snapshots") {
                RunnerCheck.populate(runner)
                return
            }
            if let probe = Self.composerProbe, !Self.composerProbeConsumed {
                Self.composerProbeConsumed = true
                Self.composerProbeFired = true
                testVault = probe.vault
                // Scope-change handlers clear the composer, and loads started
                // above keep the runner busy briefly; submit once idle. All
                // routing state is set synchronously at dispatch time because
                // scene restoration can overwrite earlier assignments.
                Task { @MainActor in
                    for _ in 0..<50 {
                        if !runner.active {
                            project = probe.project
                            session = probe.session
                            provider = probe.provider
                            model = probe.model
                            testVault = probe.vault
                            input = probe.text
                            sendFromComposer()
                            Self.composerProbeRunner = runner
                            Self.composerProbeInputAfterSend = input
                            Self.composerProbeRoute = "vault=\(vault) project=\(project) session=\(session) provider=\(provider) model=\(model) mode=\(mode)"
                            break
                        }
                        try? await Task.sleep(nanoseconds: 200_000_000)
                    }
                }
            }
            #endif
            // Ephemeral intent never survives a launch: temporary mode bypasses
            // local storage, so it must always be an explicit per-request choice.
            mode = vaultExists ? .prompt : .temporary
            followLatest = followDefault
            onboarding = !vaultExists
            consent = nil
            loadConversation()
            DispatchQueue.main.async { composerFocused = true }
        }
        .onDisappear { runner.stop() }
    }
    private var onboardingView: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                BrandMark(width: 48)
                Text("Welcome to Mars").font(DesignTokens.display)
                Text("Start locally or connect a provider. You control what leaves this Mac.")
                    .foregroundColor(DesignTokens.secondaryText)
                Spacer()
                SidebarRow(title: "Private storage", symbol: "lock.shield", selected: !onboardingProvider) { onboardingProvider = false }
                SidebarRow(title: "Provider setup", symbol: "key", selected: onboardingProvider) { onboardingProvider = true }
            }.padding(20).frame(width: 240).background(DesignTokens.sidebar)
            Divider()
            VStack(alignment: .leading, spacing: 16) {
                ScrollView {
                    if onboardingProvider {
                        ProviderEditor(runner: runner, provider: providerSelection, useModel: { id in model = id; showModelPopover = false })
                    } else { VaultControlsView(runner: runner, home: home) }
                }
                Divider()
                HStack {
                    Spacer()
                    Button(vaultExists ? "Continue" : "Use temporary chat") {
                        mode = vaultExists ? .prompt : .temporary
                        onboarding = false
                    }.disabled(runner.active).buttonStyle(.borderedProminent).tint(DesignTokens.ink)
                }
            }.padding(24)
        }.frame(width: 820, height: 510).background(DesignTokens.workspace).interactiveDismissDisabled()
    }
    var sidebar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                BrandMark(width: 24)
                Text("Mars").font(.system(size: 15, weight: .semibold)).foregroundColor(DesignTokens.primaryText)
                Spacer()
            }
            .padding(.bottom, 4)
            SidebarRow(title: "New conversation", symbol: "square.and.pencil") { newSession() }
            SidebarRow(title: "Commands  ⌘K", symbol: "command") { showPalette = true }
            Menu {
                ForEach(sections, id: \.name) { item in
                    Button { section = item.name } label: { Label(item.name, systemImage: item.symbol) }
                }
            } label: { Label("Workspaces", systemImage: "square.grid.2x2").frame(maxWidth: .infinity, alignment: .leading) }
                .menuStyle(.borderlessButton).padding(.horizontal, 8).frame(height: 28)
            Divider()
            TextField("Search conversations", text: $searchTerm)
                .font(.system(size: 13))
                .focused($searchFocused)
                .accessibilityLabel("Search conversations in the current project")
                .onSubmit { runSearch() }
            if let matches = runner.matches {
                HStack {
                    Text("\(matches.count) matches").font(.caption)
                    Spacer()
                    Button("Clear") { runner.matches = nil; searchTerm = "" }
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(matches) { hit in
                            Button {
                                runner.matches = nil
                                searchTerm = ""
                                selectSession(hit.label)
                            } label: {
                                Text(hit.excerpt).lineLimit(3).multilineTextAlignment(.leading)
                            }.buttonStyle(.plain)
                        }
                    }
                }
            } else if vaultExists || !runner.sessions.isEmpty {
                conversationList
            }
            Spacer()
            Button { section = "Settings" } label: {
                Label(project, systemImage: "folder").lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            }.buttonStyle(.plain).accessibilityLabel("Manage project " + project)
            Divider()
            settingsAccess.padding(6)
        }
        .padding(8)
        .background(DesignTokens.sidebar)
    }
    static func width(_ requested: CGFloat, available: CGFloat) -> CGFloat {
        min(max(requested, 200), max(200, min(320, available - 460)))
    }
    private func commitWidth(_ value: CGFloat) {
        windowWidth = Double(value)
        storedSidebarWidth = Double(value)
        liveWidth = nil
        dragStart = nil
    }
    private var workspaceSplit: some View {
        GeometryReader { geometry in
            let saved = CGFloat(windowWidth > 0 ? windowWidth : storedSidebarWidth)
            let width = Self.width(liveWidth ?? saved, available: geometry.size.width)
            HStack(spacing: 0) {
                if !collapsed {
                    sidebar.frame(width: width).disabled(runner.active)
                    ZStack {
                        Rectangle().fill(DesignTokens.sidebar)
                        DesignTokens.border.frame(width: 1)
                    }
                    .frame(width: 6).contentShape(Rectangle())
                    .onHover { inside in
                        if inside { NSCursor.resizeLeftRight.set() } else { NSCursor.arrow.set() }
                    }
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .onChanged { drag in
                            if dragStart == nil { dragStart = width }
                            liveWidth = Self.width((dragStart ?? width) + drag.translation.width, available: geometry.size.width)
                        }
                        .onEnded { _ in commitWidth(liveWidth ?? width) })
                    .onTapGesture(count: 2) { commitWidth(240) }
                    .accessibilityElement().accessibilityLabel("Sidebar width")
                    .accessibilityValue("\(Int(width)) points")
                    .accessibilityAdjustableAction { direction in
                        commitWidth(Self.width(width + (direction == .increment ? 16 : -16), available: geometry.size.width))
                    }
                }
                let room = geometry.size.width - (collapsed ? 0 : width + 6)
                detail.frame(maxWidth: .infinity, maxHeight: .infinity)
                if showInspector {
                    inspectorPanel(room: room)
                }
            }
            .onAppear { compactSplit = geometry.size.width < width + 812 }
            .onChange(of: geometry.size.width < width + 812) { compact in
                compactSplit = compact
                if compact && showInspector { collapsed = true }
            }
        }
    }
    @ViewBuilder var settingsAccess: some View {
        if #available(macOS 14.0, *) {
            SettingsLink { Label("Settings", systemImage: "gearshape").frame(maxWidth: .infinity, alignment: .leading) }
                .buttonStyle(.plain)
        } else {
            Button { section = "Settings" } label: {
                Label("Settings", systemImage: "gearshape").frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
        }
    }
    var conversationList: some View {
        let pinned = runner.sessions.filter { $0.pinned && !$0.archived }
        let active = runner.sessions.filter { !$0.pinned && !$0.archived }
        let archived = runner.sessions.filter { $0.archived }
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 3) {
                if !pinned.isEmpty {
                    Text("Pinned").font(.caption.weight(.semibold)).foregroundColor(.secondary)
                    ForEach(pinned) { item in sessionRow(item) }
                }
                if !active.isEmpty {
                    Text("Conversations").font(.caption.weight(.semibold)).foregroundColor(.secondary)
                    ForEach(active) { item in sessionRow(item) }
                }
                if !archived.isEmpty {
                    DisclosureGroup("Archived", isExpanded: $showArchived) {
                        ForEach(archived) { item in sessionRow(item) }
                    }
                }
            }
        }
    }
    func sessionRow(_ item: Runner.SessionItem) -> some View {
        ConversationRow(item: item, selected: session == item.id,
                        running: item.id == session && runner.active,
                        onSelect: { selectSession(item.id) }) {
            Button(item.pinned ? "Unpin" : "Pin") {
                runner.run(db + ["flags", item.id, item.pinned ? "false" : "true", item.archived ? "true" : "false"])
            }
            Button(item.archived ? "Unarchive" : "Archive") {
                runner.run(db + ["flags", item.id, item.pinned ? "true" : "false", item.archived ? "false" : "true"])
            }
            Button("Rename…") {
                renameTarget = item.id
                renameText = item.title
            }
            Divider()
            Button("Duplicate") {
                runner.run(db + ["duplicate", item.id, "chat-" + UUID().uuidString.lowercased()])
            }.disabled(!input.isEmpty || runner.attachment != nil)
            Button("Move to project…") { destination = ""; moveTarget = item.id }
            Button("Copy conversation ID") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(item.id, forType: .string)
            }
            Button("Export…") { exportSession(item.id, removing: false) }
            Button("Delete with recovery copy…", role: .destructive) {
                confirmRemoval = true
                pendingRemovalSession = item.id
            }
        }
    }
    @State private var pendingRemovalSession = ""
    @State private var renameTarget: String?
    @State private var renameText = ""
    static func inspectorSize(_ preferred: CGFloat, room: CGFloat) -> CGFloat {
        min(max(preferred, 320), max(320, min(560, room - 486)))
    }
    private func inspectorPanel(room: CGFloat) -> some View {
        let width = Self.inspectorSize(CGFloat(inspectorWidth), room: room)
        return HStack(spacing: 0) {
            DesignTokens.border.frame(width: 1).frame(width: 6).contentShape(Rectangle())
                .onHover { if $0 { NSCursor.resizeLeftRight.set() } else { NSCursor.arrow.set() } }
                .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { event in
                        if inspectorStart == nil { inspectorStart = width }
                        inspectorWidth = Double(Self.inspectorSize((inspectorStart ?? width) - event.translation.width, room: room))
                    }.onEnded { _ in inspectorStart = nil })
                .onTapGesture(count: 2) { inspectorWidth = 420 }
                .accessibilityElement().accessibilityLabel("Inspector width")
                .accessibilityValue("\(Int(width)) points")
                .accessibilityAdjustableAction { direction in
                    inspectorWidth = Double(Self.inspectorSize(width + (direction == .increment ? 16 : -16), room: room))
                }
            ScrollView { inspector }.frame(width: width)
        }.background(DesignTokens.sidebar)
    }
    var detail: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                shortcutButtons.disabled(runner.active)
                if runner.active {
                    Button("Abort") { runner.stop() }.keyboardShortcut(".", modifiers: .command)
                        .frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
                }
                if section != "Chat" {
                    HStack {
                        Button { toggleSidebar() } label: { Image(systemName: "sidebar.left") }.accessibilityLabel("Toggle sidebar")
                        Button { section = "Chat" } label: { Label("Chat", systemImage: "chevron.left") }.disabled(runner.active)
                        Spacer()
                        Button { toggleInspector() } label: { Image(systemName: "sidebar.right") }.accessibilityLabel("Toggle inspector")
                    }.buttonStyle(.plain).padding(.horizontal, 16).frame(height: 44)
                    Divider()
                }
                if section == "Chat" {
                    conversationToolbar
                    if runner.timeline.isEmpty && !runner.active && runner.output.isEmpty && !runner.draftAvailable {
                        EmptyConversationView { composerBlock }
                    } else {
                        if runner.draftAvailable {
                            draftBanner.disabled(runner.active)
                        }
                        conversationScroll
                        composerBlock
                            .padding(.bottom, 14)
                    }
                } else if section == "Settings" {
                    settingsPage
                } else {
                    workspacePage
                }
            }

        }
        .background(DesignTokens.workspace)
    }
    var conversationToolbar: some View {
        WorkspaceToolbar {
            Button { toggleSidebar() } label: { Image(systemName: "sidebar.left") }
                .buttonStyle(.plain).accessibilityLabel("Toggle sidebar")
            Text(project).foregroundColor(DesignTokens.secondaryText).lineLimit(1)
            Text("/").foregroundColor(DesignTokens.secondaryText)
            Text(runner.sessions.first(where: { $0.id == session })?.title ?? "New conversation")
                .font(.system(size: 14, weight: .semibold)).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 4)
            ModelSelector(title: model, provider: provider, isLocal: local.contains(provider), presented: $showModelPopover) {
                modelPopover
            }
        } trailing: {
            if !runner.usage.isEmpty {
                Text(runner.usage).font(.system(size: 12)).foregroundColor(DesignTokens.mutedText)
            }
            Button { toggleInspector() } label: {
                Image(systemName: "sidebar.right")
            }
            .buttonStyle(.plain)
            .help("Inspector")
            .accessibilityLabel("Toggle inspector")
        }

    }
    private var favoriteList: [String] { favorites.split(separator: ",").map(String.init) }
    private var favoriteID: String { ModelRoute.entry(provider, model, runner.slot) }
    private func chooseAccount(_ route: String, _ slot: ProviderAccount.Slot, modelID: String = "") {
        guard !runner.active else { return }
        if runner.slot != slot {
            pendingAccountModel = modelID
            runner.slot = slot
        }
        selectProvider(route, modelID: modelID)
        browsingAccounts = false
        if !modelID.isEmpty { showModelPopover = false }
    }
    private var savedAccounts: some View {
        DisclosureGroup("Saved accounts", isExpanded: $browsingAccounts) {
            if !accountMessage.isEmpty { Text(accountMessage).font(.caption) }
            ForEach(accountGroups.indices, id: \.self) { i in
                HStack {
                    Text(verbatim: accountGroups[i].0).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    ForEach(accountGroups[i].1, id: \.self) { account in
                        Button(account.slot.rawValue) { chooseAccount(account.provider, account.slot) }
                    }
                }
            }
        }.onChange(of: browsingAccounts) { open in
            accountGroups = []
            guard open else { return }
            guard let names = Credentials.accountNames() else {
                accountMessage = "Unlock Keychain to list saved accounts."
                return
            }
            accountGroups = ProviderAccount.grouped(names)
            accountMessage = accountGroups.isEmpty ? "No saved accounts." : "Choose an account to load its saved catalog."
        }
    }
    private var favoriteControls: some View {
        HStack {
            Menu("Favorites") {
                ForEach(favoriteList, id: \.self) { item in
                    if let choice = ModelRoute.selection(item) {
                        Button(choice.model + " · " + choice.route + " · " + choice.slot.rawValue) {
                            chooseAccount(choice.route, choice.slot, modelID: choice.model)
                        }
                    }
                }
            }.disabled(favoriteList.isEmpty)
            Button(favoriteList.contains(favoriteID) ? "Unstar" : "Star current") {
                var list = favoriteList
                if list.contains(favoriteID) { list.removeAll { $0 == favoriteID } }
                else { list.append(favoriteID) }
                favorites = list.joined(separator: ",")
            }.disabled(!ModelRoute.validModel(model))
        }
    }
    private func modelResults(_ matches: [String]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if matches.isEmpty { Text("No matches. Press Return to use a valid model ID.").font(.callout) }
                    ForEach(matches.indices, id: \.self) { i in
                        let id = matches[i]
                        Button { model = id; showModelPopover = false } label: {
                            HStack {
                                Image(systemName: local.contains(provider) ? "cpu" : "cloud")
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: id).lineLimit(1)
                                    Text(runner.modelInfo[id]?.description ?? "Capabilities unknown")
                                        .font(.system(size: 12)).foregroundColor(DesignTokens.secondaryText).lineLimit(2)
                                }
                                Spacer()
                                if id == model { Image(systemName: "checkmark") }
                            }.padding(.horizontal, 8).frame(minHeight: 36).contentShape(Rectangle())
                                .background(i == modelIndex ? DesignTokens.selected : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                        }.buttonStyle(.plain).id(i)
                    }
                }
            }.onChange(of: modelIndex) { proxy.scrollTo($0) }
        }.frame(height: 170)
    }
    var modelPopover: some View {
        ScrollView { modelControls }.frame(width: 420, height: 460)
    }
    private var modelControls: some View {
        let matches = runner.models.filter { modelFilter.isEmpty || $0.localizedCaseInsensitiveContains(modelFilter) }
        return modelContent(matches)
    }
    private func modelContent(_ matches: [String]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Search models or enter an ID", text: $modelFilter)
                .frame(height: 36)
                .onChange(of: modelFilter) { _ in modelIndex = 0 }
                .onChange(of: provider) { _ in modelIndex = 0 }
                .onMoveCommand { direction in
                    if direction == .down { modelIndex = min(max(0, matches.count - 1), modelIndex + 1) }
                    if direction == .up { modelIndex = max(0, modelIndex - 1) }
                }
                .focused($modelFilterFocused)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    let typed = modelFilter.trimmingCharacters(in: .whitespacesAndNewlines)
                    let match = matches.indices.contains(modelIndex) ? matches[modelIndex] : matches.first
                    if let match {
                        model = match
                    } else if !typed.isEmpty {
                        // Explicit fallback for custom OpenAI-compatible endpoints.
                        guard ModelRoute.validModel(typed) else {
                            runner.errorText = "Enter a valid model ID or use API key & connection."
                            return
                        }
                        model = typed
                    }
                    if !model.isEmpty { showModelPopover = false }
                }
            DisclosureGroup("API key & connection", isExpanded: $showAccounts) {
                ProviderEditor(runner: runner, provider: providerSelection, useModel: { id in model = id; showModelPopover = false })
            }
            savedAccounts
            favoriteControls
            if let saved = UserDefaults.standard.string(forKey: "lastProvider"),
               let id = UserDefaults.standard.string(forKey: "lastModel"), ModelRoute.validModel(id),
               ModelRoute.routes(saved).contains(saved) || ["local","ollama","lmstudio"].contains(saved) || saved.hasPrefix("local:") {
                Button("Apply default · " + id + " · " + saved + " · " + ModelRoute.defaultSlot.rawValue) {
                    chooseAccount(saved, ModelRoute.defaultSlot, modelID: id)
                }
            }
            Picker("Provider", selection: providerSelection) {
                ForEach(local + remote, id: \.self) { Text($0).tag($0) }
            }
            .disabled(runner.active)
            HStack {
                Text("127.0.0.1:")
                TextField("Port", text: $serverPort)
                    .accessibilityLabel("Local OpenAI-compatible server port")
                Button("Connect") {
                    guard let route = ModelRoute.loopback(serverPort), !runner.active else { return }
                    selectProvider(route)
                    runner.run(["models", route, "details"])
                }
                .disabled(runner.active || ModelRoute.loopback(serverPort) == nil)
            }
            Text("Connect requests the model list only. Use a server you trust.")
                .font(.caption).foregroundColor(.secondary)
            let recents = (rememberModels ? recentModels : "").split(separator: ",").map(String.init)
            if !recents.isEmpty {
                Text("Recent").font(.caption.weight(.semibold)).foregroundColor(.secondary)
                ForEach(recents.prefix(5), id: \.self) { entry in
                    if let choice = ModelRoute.selection(entry) {
                        Button {
                            chooseAccount(choice.route, choice.slot, modelID: choice.model)
                        } label: {
                            HStack {
                                Text(verbatim: choice.model).lineLimit(1)
                                Spacer()
                                Text(choice.route + " · " + choice.slot.rawValue).foregroundColor(.secondary).font(.caption)
                            }
                        }.buttonStyle(.plain)
                    }
                }
            }
            if !runner.models.isEmpty {
                if !runner.catalogStatus.isEmpty {
                    Text(runner.catalogStatus).font(.caption).foregroundColor(.secondary)
                }
                Text(local.contains(provider) ? "On this provider" : "Cloud models · " + runner.slot.rawValue).font(.caption.weight(.semibold)).foregroundColor(.secondary)
                modelResults(matches)
                Text("Provider metadata only. Missing limits, pricing and features are unknown. Mars sends text here.")
                    .font(.caption).foregroundColor(.secondary)
            }
            HStack {
                Button("Fetch models") {
                    consent = nil
                    runner.run(["models", provider, "details"], cloud: remote.contains(provider) ? provider : nil)
                }
                Spacer()
                TextField("Custom model ID", text: $model).frame(width: 140)
            }
            if provider == "openrouter" {
                Button("Browse public IDs without a key") {
                    consent = nil
                    runner.run(["models", "openrouter", "public"])
                }
            }
            if !model.isEmpty && !ModelRoute.validModel(model) {
                Text("Invalid model ID. Paste credentials only in API key & connection.").foregroundColor(.red).font(.caption)
            }
            if !runner.errorText.isEmpty {
                Text(runner.errorText).foregroundColor(.red).font(.caption).lineLimit(3)
            }
            Text(local.contains(provider) ? "Mars connects to loopback. A local server may forward requests. Use only a trusted server." :
                 "Fetching models or sending contacts \(provider).")
                .font(.caption).foregroundColor(.secondary)
        }
        .padding(14)
        .frame(width: 372)
        .disabled(runner.active)
        .onAppear { DispatchQueue.main.async { modelFilterFocused = true } }
    }
    var draftBanner: some View {
        HStack {
            Image(systemName: "arrow.clockwise.circle").foregroundColor(.secondary)
            if let draft = runner.draftState, draft.session == session {
                Text(draft.bytes > 0 ? "Unfinished reply · \(draft.bytes) bytes" : "No reply was saved.")
                Spacer()
                if let prompt = runner.retryPrompt {
                    Button("Review retry…") { prepareBranch(prompt, edit: true) }
                        .help("Open the original prompt in a new branch. No message is sent.")
                        .disabled(!input.isEmpty || runner.attachment != nil)
                }
                if draft.bytes > 0 {
                    Button("Keep") {
                        runner.run(db + ["recover", session, String(draft.turn), String(draft.bytes)])
                    }
                }
                Button("Discard", role: .destructive) {
                    runner.run(db + ["discard", session, String(draft.turn), String(draft.bytes)])
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(Color.primary.opacity(0.05))
    }
    private func prepareBranch(_ message: Runner.TimelineMessage, edit: Bool) {
        guard !runner.active, input.isEmpty, runner.attachment == nil else { return }
        let target = "chat-" + UUID().uuidString.lowercased()
        queuedPrompt = edit ? message.body : nil
        runner.run(db + [edit ? "fork-before" : "branch", session, target, String(message.id)])
        if !runner.active { queuedPrompt = nil }
    }

    @ViewBuilder private func messageView(_ message: Runner.TimelineMessage) -> some View {
        let canAct = !runner.active && input.isEmpty && runner.attachment == nil
        let previous = runner.timeline.last(where: { $0.id < message.id })
        MessageRow(
            message: message,
            onBranch: { prepareBranch(message, edit: false) },
            onEdit: message.role == "user" && !message.truncated ? { prepareBranch(message, edit: true) } : nil,
            onRegenerate: message.role == "assistant" && previous?.role == "user" && !(previous?.truncated ?? true)
                ? { if let previous { prepareBranch(previous, edit: true) } } : nil,
            actionsEnabled: canAct
        )
            .contextMenu {
                Button("Branch through this message") { prepareBranch(message, edit: false) }
                    .disabled(runner.active || !input.isEmpty || runner.attachment != nil)
                if message.role == "user" && !message.truncated {
                    Button("Edit in new branch…") { prepareBranch(message, edit: true) }
                        .disabled(runner.active || !input.isEmpty || runner.attachment != nil)
                } else if message.role == "assistant",
                          let previous = runner.timeline.last(where: { $0.id < message.id }),
                          previous.role == "user", !previous.truncated {
                    Button("Review prompt for regeneration…") { prepareBranch(previous, edit: true) }
                        .disabled(runner.active || !input.isEmpty || runner.attachment != nil)
                }
            }
    }
    var conversationScroll: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(runner.timeline) { message in
                        messageView(message).id(message.id)
                    }
                    if runner.active || runner.showResult || (runner.timeline.isEmpty && !runner.output.isEmpty) {
                        if !runner.output.isEmpty {
                            MessageContent(source: runner.output).font(DesignTokens.prose).lineSpacing(4)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id("streaming")
                        }
                        if runner.active {
                            ProgressView().controlSize(.small)
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 16)
                .padding(.bottom, 32)
                .frame(maxWidth: DesignTokens.readingColumn)
                .frame(maxWidth: .infinity)
            }
            .overlay(alignment: .bottomTrailing) {
                if runner.active || !followLatest {
                    Button(followLatest ? "Pause scrolling" : "Jump to latest") {
                        followLatest.toggle()
                        if followLatest {
                            if runner.showResult && !runner.output.isEmpty {
                                proxy.scrollTo("streaming", anchor: .bottom)
                            } else if let last = runner.timeline.last {
                                proxy.scrollTo(last.id, anchor: .bottom)
                            }
                        }
                    }.controlSize(.small).padding(8)
                }
            }
            .onChange(of: runner.timeline.last?.id) { _ in
                if followLatest, let last = runner.timeline.last {
                    withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
            .onChange(of: runner.output) { _ in
                guard followLatest && runner.showResult else { return }
                proxy.scrollTo("streaming", anchor: .bottom)
            }
        }
    }
    // Only a trailing, whitespace-delimited mention can open the system picker.
    // Never interpret a pasted path as permission to read a file.
    static func filePrefix(_ text: String) -> String? {
        let suffix = text.suffix(6)
        guard let at = suffix.lastIndex(of: "@"),
              at == text.startIndex || text[text.index(before: at)].isWhitespace,
              "@file".hasPrefix(text[at...].lowercased()) else { return nil }
        return String(text[..<at])
    }
    static func suggestions(for text: String) -> [String] {
        if text.first == "/", text.utf8.count <= 32 {
            return ["/model", "/attach", "/agent", "/search", "/commands", "/temporary", "/history", "/prompt", "/review", "/sidebar", "/inspector"]
                .filter { $0.hasPrefix(text.lowercased()) }
        }
        if text.first == "@", text.utf8.count <= 8, !text.contains(where: { $0.isWhitespace }) {
            return ["@file", "@history"].filter { $0.hasPrefix(text.lowercased()) }
        }
        return filePrefix(text) == nil ? [] : ["@file"]
    }
    static func exactAction(_ text: String) -> String? {
        let suffix = text.suffix(10).lowercased()
        return suggestions(for: text).first { action in
            action == "@file" ? suffix.hasSuffix(action) : action == suffix
        }
    }
    private func available(_ action: String) -> Bool {
        switch action {
        case "@history", "/history", "/prompt": return vaultExists && runner.attachment == nil
        case "/temporary": return runner.attachment == nil
        case "/agent": return vaultExists && Runner.supportsAgent(runner.modelInfo[model])
            && runner.attachment == nil && runner.stagedImages.isEmpty
        case "/review": return runner.attachment != nil
        default: return true
        }
    }
    private func complete(_ action: String) {
        guard !runner.active, available(action), Self.suggestions(for: input).contains(action) else { return }
        if action == "@file" || action == "/attach" {
            let prefix = Self.filePrefix(input) ?? ""
            if chooseAttachments() { input = prefix }
            return
        }
        input = ""
        switch action {
        case "/model": performCommand("Choose model")
        case "/agent": agentMode = true
        case "/search": revealSearch()
        case "/commands": showPalette = true
        case "@history", "/history": mode = .history
        case "/prompt": mode = .prompt
        case "/temporary": mode = .temporary
        case "/review": reviewFiles = true
        case "/sidebar": toggleSidebar()
        case "/inspector": toggleInspector()
        default: break
        }
    }
    @ViewBuilder private var completions: some View {
        let items = Self.suggestions(for: input).filter { available($0) }
        if !items.isEmpty && !runner.active {
            ScrollView {
                ForEach(items, id: \.self) { action in
                    Button { complete(action) } label: {
                        HStack {
                            Text(action).font(DesignTokens.mono)
                            Spacer()
                            Text(action == "@history" ? "Include saved history on the next send" :
                                (action == "@file" || action == "/attach" ? "Choose files for review" : "Open"))
                                .foregroundColor(DesignTokens.secondaryText)
                        }.frame(height: 28).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }.frame(height: CGFloat(min(5, items.count)) * 36).padding(8).frame(maxWidth: DesignTokens.composerWidth).obsidianPanel()
        }
    }
    var composerBlock: some View {
        VStack(spacing: 6) {
            if runner.attachment != nil {
                HStack {
                    Image(systemName: "doc.text").foregroundColor(DesignTokens.secondaryText)
                    Text("\(runner.copies.count) attached · review before sending").font(.system(size: 12))
                    Spacer()
                    Button("Review") { reviewFiles = true }
                    Button("Remove") { runner.clearAttachment(); consent = nil }
                }
                .font(.system(size: 12))
                .frame(maxWidth: DesignTokens.composerWidth)
            }
            if !runner.stagedImages.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "photo").foregroundColor(DesignTokens.secondaryText)
                    Text("\(runner.stagedImages.count) image\(runner.stagedImages.count == 1 ? "" : "s") for direct model input")
                        .font(.system(size: 12))
                    if let first = runner.stagedImages.first {
                        Text(first.name + (runner.stagedImages.count > 1 ? " +\(runner.stagedImages.count - 1)" : ""))
                            .font(.system(size: 12)).foregroundColor(DesignTokens.mutedText)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                    Button("Clear images") { runner.clearImages(); consent = nil }
                        .font(.system(size: 12))
                }
                .frame(maxWidth: DesignTokens.composerWidth)
            }
            if runner.active && [.starting, .streaming, .cancelling].contains(runner.generation) {
                Text(runner.generation == .starting ? "Waiting for response…" :
                     (runner.generation == .cancelling ? "Stopping…" : "Receiving response…")).font(.caption)
            }
            if !runner.errorText.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: runner.providerFailure?.kind == "tool_blocked" ? "lock.shield.fill" : "exclamationmark.triangle.fill")
                        .accessibilityHidden(true)
                        .foregroundColor(.orange)
                        .font(.system(size: 12))
                    Text(runner.errorText)
                        .font(.system(size: 12))
                        .textSelection(.enabled)
                        .lineLimit(4)
                    Spacer()
                    if runner.providerFailure?.kind == "authentication" {
                        Button("Check account") { showModelPopover = true }
                            .disabled(runner.active)
                    }
                    Button { runner.errorText = "" } label: {
                        Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
                    }
                    .buttonStyle(.plain)
                    .foregroundColor(DesignTokens.secondaryText)
                    .accessibilityLabel("Dismiss error")
                }
                .padding(10)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                .frame(maxWidth: DesignTokens.composerWidth)
            }
            if provider == "openrouter", let efforts = runner.modelInfo[model]?.efforts, !efforts.isEmpty {
                Picker("Reasoning effort", selection: $runner.reasoningEffort) {
                    Text("Provider default").tag("")
                    ForEach(efforts, id: \.self) { Text($0.capitalized).tag($0) }
                }.frame(maxWidth: DesignTokens.composerWidth)
                    .disabled(runner.active).onChange(of: runner.reasoningEffort) { _ in consent = nil }
            }
            if remote.contains(provider) {
                HStack {
                    Text(consent != nil ? "Will send to \(provider) · \(runner.slot.rawValue). Charges may apply." :
                         "Cloud requests go to \(provider) · \(runner.slot.rawValue). Charges may apply.")
                        .font(.system(size: 12)).foregroundColor(DesignTokens.secondaryText)
                    Spacer()
                    if consent == nil {
                        Button("Approve this send") {
                            guard let account = ProviderAccount(provider, slot: runner.slot),
                                  let approval = Runner.CloudConsent(account) else {
                                runner.errorText = "Save a key for this account or unlock Keychain first."
                                return
                            }
                            consent = approval
                        }.disabled(runner.active || input.isEmpty || !ModelRoute.validModel(model))
                            .font(.system(size: 12))
                    }
                }
                .frame(maxWidth: DesignTokens.composerWidth)
            }
            if agentMode { agentPanel }
            if let report = runner.agent, !report.pending.isEmpty { approvalPanel(report) }
            if let report = runner.agent, report.state == "running", report.pending.isEmpty {
                HStack {
                    Text("Agent run \(report.run) was interrupted.").font(.system(size: 12))
                    Spacer()
                    Button("Resume") { resumeAgent() }.font(.system(size: 12)).disabled(runner.active)
                    Button("Cancel run") { cancelAgent() }.font(.system(size: 12)).disabled(runner.active)
                }.frame(maxWidth: DesignTokens.composerWidth, alignment: .leading)
            }
            completions
            ChatComposer(text: $input, isActive: runner.active, canSend: Self.exactAction(input).map { available($0) } ?? canSend, focused: $composerFocused,
                         onSend: sendFromComposer, onStop: { runner.stop() }, onAttach: attachText, onImage: chooseImage, selectedModel: model, openModels: { showModelPopover = true }) {
                toolsMenuContent
            }
            .dropDestination(for: URL.self) { urls, _ in
                guard !runner.active, !urls.isEmpty else { return false }
                consent = nil
                runner.stage(urls)
                return runner.active
            }
            .confirmationDialog("Send the reviewed copy to \(provider) / \(model)?",
                                isPresented: $confirmAttachment, titleVisibility: .visible,
                                presenting: runner.attachment) { copy in
                Button("Send with attachment") { sendMessage(copy) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text(mode == .temporary ? "The provider may retain the filename and text." :
                     "The filename and text will be saved with this prompt and may appear in shared history and exports.")
            }
            if !runner.contextEstimate.isEmpty {
                Text(runner.contextEstimate)
                    .font(.system(size: 11)).foregroundColor(DesignTokens.mutedText)
                    .frame(maxWidth: DesignTokens.composerWidth, alignment: .leading)
            }
            Text(agentMode ? "Shares recent history and workspace reads with this model. " +
                 "Read-only children may make additional requests. Writes, commands and external calls need approval." :
                 mode == .temporary ? "Temporary chat — nothing is saved on this Mac." :
                 mode == .history ? "History will be shared with \(provider) for this message." :
                 "History stays local. The selected provider receives the current prompt.")
                .font(.system(size: 12)).foregroundColor(DesignTokens.mutedText)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
    }
    var canSend: Bool {
        !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && input.utf8.count <= 262144 && ModelRoute.validModel(model)
            && (vaultExists || (!agentMode && mode == .temporary))
            && (mode == .temporary || !runner.draftAvailable)
            && (!agentMode || (Runner.supportsAgent(runner.modelInfo[model]) && !agentFolder.isEmpty
                && runner.attachment == nil && runner.stagedImages.isEmpty && mode != .temporary))
            && (runner.agent?.pending.isEmpty ?? true)
            && (!remote.contains(provider) || consent != nil)
    }
    @ViewBuilder var agentPanel: some View {
        HStack {
            Toggle("Include root AGENTS.md", isOn: $useInstructions)
                .disabled(agentFolder.isEmpty)
                .onChange(of: useInstructions) { _ in consent = nil }
                .onChange(of: agentFolder) { _ in useInstructions = false }
            Spacer()
            Button("MCP & permissions…") { showAgentSettings = true }
                .disabled(runner.active || !vaultExists)
                .sheet(isPresented: $showAgentSettings) { AgentSettingsView(runner: runner, database: db) }
            Button("Load latest run") {
                runner.run(["agent", db[1], project, session, provider, model, "latest"])
            }.disabled(runner.active || !vaultExists)
        }.font(.system(size: 12)).frame(maxWidth: DesignTokens.composerWidth)
        if let report = runner.agent {
            let summary = "\(report.state.capitalized) · step \(report.step)/12 · \(report.activity.count) tools"
            DisclosureGroup("\(summary) · ~\(report.estimated) input tokens") {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("\(report.provider) / \(report.model) · \(report.workspace)").textSelection(.enabled)
                        if report.compacted > 0 {
                            Text("\(report.compacted) earlier tool exchanges omitted from context")
                        }
                        if !report.instructions.isEmpty {
                            DisclosureGroup("AGENTS.md snapshot") { Text(report.instructions).textSelection(.enabled) }
                        }
                        ForEach(report.activity) { item in
                            HStack {
                                Image(systemName: item.name == "delegate" ? "arrow.triangle.branch" : "wrench")
                                let status = item.restored ? "restored" : item.state
                                Text("\(item.step) · \(item.name) · \(item.detail) · \(status)")
                                Spacer()
                                if item.rollback {
                                    Button("Restore…") { restoring = item }.disabled(runner.active)
                                }
                            }
                            if !item.diff.isEmpty {
                                DisclosureGroup("Review diff") {
                                    Text(item.diff).font(DesignTokens.mono).textSelection(.enabled)
                                }
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 180)
            }
            .font(.system(size: 12)).frame(maxWidth: DesignTokens.composerWidth)
            .confirmationDialog("Restore this file from the checkpoint?", isPresented: Binding(
                get: { restoring != nil }, set: { if !$0 { restoring = nil } }
            ), titleVisibility: .visible, presenting: restoring) { item in
                Button("Restore \(item.detail)") {
                    runner.run(["agent", db[1], project, session, provider, model, "rollback",
                                report.run, String(item.step), item.callID])
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in Text("Restores only if the file still matches this edit. No provider request.") }
        }
        HStack(spacing: 8) {
            Image(systemName: "wrench.and.screwdriver").foregroundColor(DesignTokens.secondaryText)
            if agentFolder.isEmpty {
                Text("Choose a workspace folder for agent tools.").font(.system(size: 12))
            } else {
                Text(agentFolder).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            if runner.modelInfo[model]?.tools != true {
                Text("Selected model does not advertise tools.").font(.system(size: 12)).foregroundColor(.orange)
            }
            Button("Choose folder") { chooseAgentFolder() }.font(.system(size: 12))
            if !agentFolder.isEmpty {
                Button("Clear") { agentFolder = ""; consent = nil }.font(.system(size: 12))
            }
            Button("Off") { agentMode = false; consent = nil }.font(.system(size: 12))
        }
        .frame(maxWidth: DesignTokens.composerWidth, alignment: .leading)
    }
    func approvalPanel(_ report: Runner.AgentReport) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Approval needed · \(report.workspace) · step \(report.step)")
                .font(.system(size: 12, weight: .semibold))
            ScrollView {
            ForEach(report.pending) { pending in
                VStack(alignment: .leading, spacing: 4) {
                    Text(pending.name + " · " + pending.call_id).font(DesignTokens.mono)
                    Text(pending.diff).font(DesignTokens.mono).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                    HStack {
                        Button("Approve once") { decideAgent(pending, approve: true) }
                        Button("Deny", role: .destructive) { decideAgent(pending, approve: false) }
                    }.font(.system(size: 12)).disabled(runner.active)
                }
            }
            }.frame(maxHeight: 220)
            Button("Cancel run") { cancelAgent() }.font(.system(size: 12)).disabled(runner.active)
        }
        .padding(10)
        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
        .frame(maxWidth: DesignTokens.composerWidth, alignment: .leading)
    }
    func chooseAgentFolder() {
        guard !runner.active else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.resolvesAliases = false
        panel.message = "Choose the trusted workspace folder agents may read, and write only after approval. No shell is used."
        guard panel.runModal() == .OK, let url = panel.url, url.isFileURL,
              let resolved = Darwin.realpath(url.path, nil) else { return }
        defer { free(resolved) }
        guard let path = String(validatingUTF8: resolved), path != "/" else { return }
        agentFolder = path
        consent = nil
    }
    func agentConsent() -> Bool {
        guard remote.contains(provider) else { return true }
        guard let account = ProviderAccount(provider, slot: runner.slot),
              let approval = Runner.CloudConsent(account) else {
            runner.errorText = "Save a key for this account or unlock Keychain first."
            return false
        }
        consent = approval
        return true
    }
    func decideAgent(_ pending: Runner.PendingApproval, approve: Bool) {
        guard !runner.active, let report = runner.agent, agentConsent() else { return }
        runner.run(["agent", db[1], project, session, provider, model,
                    approve ? "approve" : "deny", report.run, pending.call_id],
                   cloud: remote.contains(provider) ? provider : nil, consent: consent)
        consent = nil
    }
    func cancelAgent() {
        guard !runner.active, let report = runner.agent else { return }
        runner.run(["agent", db[1], project, session, provider, model, "cancel", report.run])
    }
    func resumeAgent() {
        guard !runner.active, let report = runner.agent, agentConsent() else { return }
        runner.run(["agent", db[1], project, session, provider, model, "resume", report.run],
                   cloud: remote.contains(provider) ? provider : nil, consent: consent)
        consent = nil
    }
    @ViewBuilder var toolsMenuContent: some View {
        Button { mode = mode == .history ? .prompt : .history } label: {
            Label("Include conversation history", systemImage: mode == .history ? "checkmark" : "")
        }
        Button { mode = mode == .temporary ? .prompt : .temporary } label: {
            Label("Temporary chat", systemImage: mode == .temporary ? "checkmark" : "")
        }
        Button { agentMode.toggle() } label: {
            Label("Agent tools (workspace)", systemImage: agentMode ? "checkmark" : "")
        }.disabled(runner.modelInfo[model]?.tools != true)
        Divider()
        ForEach(sections.filter { $0.name != "Chat" && $0.name != "Settings" }, id: \.name) { item in
            Button(item.name) { section = item.name }
        }
        Button("Load timeline") { loadTimeline() }
    }
    func sendFromComposer() {
        if let action = Self.exactAction(input) {
            complete(action)
            return
        }
        if runner.attachment != nil {
            confirmAttachment = true
        } else {
            sendMessage(nil)
        }
    }
    var fileReview: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Review the exact text to be sent").font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(runner.copies.indices, id: \.self) { i in
                        Button("Remove file \(i + 1)") {
                            runner.removeCopy(i)
                            consent = nil
                            if runner.copies.isEmpty { reviewFiles = false }
                        }
                        Text(verbatim: runner.copies[i]).font(.body.monospaced()).textSelection(.enabled)
                        Divider()
                    }
                }
            }
            Button("Done") { reviewFiles = false }.keyboardShortcut(.defaultAction)
        }.padding(20).frame(width: 560, height: 430)
    }
    func attachText() { _ = chooseAttachments() }
    func chooseImage() {
        guard !runner.active else { return }
        let panel = NSOpenPanel()
        panel.resolvesAliases = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.png, .jpeg, .webP, .gif]
        panel.message = "Add one PNG, JPEG, WebP or GIF up to 8 MiB. It is sent directly to a vision-capable model and may leave this Mac. Use Attach for local OCR or PDFs."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        consent = nil
        runner.stageImage(url)
    }
    private func chooseAttachments() -> Bool {
        guard !runner.active else { return false }
        let panel = NSOpenPanel()
        panel.resolvesAliases = false
        panel.allowsMultipleSelection = true
        panel.message = "Add up to eight text or source files, or one text PDF (24 pages), PNG or JPEG at a time (4 MiB, 12 MP). Only extracted text is shared. Review for OCR errors and missing pages. 64 KiB of text each, 192 KiB combined."
        guard panel.runModal() == .OK else { return false }
        consent = nil
        runner.stage(panel.urls)
        return true
    }
    var projectControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            LabeledContent("Current project", value: project)
            HStack {
                TextField("Project name", text: $projectEntry).accessibilityLabel("Project name")
                Button("Open or create") {
                    runner.run(["db", vault, projectEntry.trimmingCharacters(in: .whitespacesAndNewlines), "open-project"])
                }.disabled(projectEntry.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || projectEntry.utf8.count > 200)
                Button("List projects") { runner.run(db + ["projects"]) }
                if !runner.projectIDs.isEmpty {
                    Menu("Switch") {
                        ForEach(runner.projectIDs, id: \.self) { name in
                            Button(name) { project = name; projectEntry = "" }
                        }
                    }
                }
            }
            if !vaultExists { Text("Create an encrypted vault in Settings first.").font(.caption) }
        }
        .disabled(runner.active || !vaultExists)
    }

    var workspacePage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(section).font(DesignTokens.heading)
                if ["Tasks", "Research", "Memory"].contains(section) { projectControls }
                Group {
                    controls
                }
                .disabled(runner.active || (!vaultExists && ["Memory", "Research", "Tasks"].contains(section)))
                if runner.active {
                    HStack { ProgressView().controlSize(.small); Button("Stop") { runner.stop() }.keyboardShortcut(.cancelAction) }
                }
                if !runner.output.isEmpty {
                    Text(verbatim: runner.output).font(section == "Code" ? DesignTokens.mono : DesignTokens.prose)
                        .textSelection(.enabled).padding(12).frame(maxWidth: .infinity, alignment: .leading).obsidianPanel(DesignTokens.well)
                }
            }
            .padding(20)
            .frame(maxWidth: 860, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    var settingsPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Settings").font(DesignTokens.heading)
                VaultControlsView(runner: runner, home: home)
                Divider()
                Text("Project").font(.headline)
                projectControls
                Text("Conversations are stored per project. Your current project is used for new chats.")
                    .font(.caption).foregroundColor(.secondary)
                Divider()
                Text("General").font(.headline)
                GeneralPreferences()
                Divider()
                Text("Provider").font(.headline)
                ProviderEditor(runner: runner, provider: providerSelection, useModel: { id in model = id; showModelPopover = false })
                Divider()
                Text("Advanced").font(.headline)
                HStack {
                    Button("Export conversation…") { exportSession(session, removing: false) }
                    Button("Remove conversation…", role: .destructive) { confirmRemoval = true; pendingRemovalSession = session }
                }
                if !runner.output.isEmpty {
                    Text(runner.output).font(.callout).foregroundColor(.secondary).textSelection(.enabled)
                }
            }
            .padding(20)
            .frame(maxWidth: 700, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    var inspector: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Inspector").font(.headline)
            LabeledContent("Provider", value: provider)
            LabeledContent("Model", value: model.isEmpty ? "Not set" : model)
            LabeledContent("Section", value: section)
            LabeledContent("Project", value: project)
            LabeledContent("Conversation", value: session)
            LabeledContent("Activity", value: runner.active ? "Working" : "Idle")
            if !runner.usage.isEmpty {
                Text(runner.usage).font(.caption).foregroundColor(.secondary)
            }
            if !runner.contextEstimate.isEmpty {
                Text(runner.contextEstimate).font(.caption).foregroundColor(.secondary)
            }
            Text(runner.stagedImages.isEmpty ? "No images for model input." :
                 "\(runner.stagedImages.count) image\(runner.stagedImages.count == 1 ? "" : "s") staged for direct model input.")
                .font(.caption).foregroundColor(.secondary)
            Text(runner.attachment == nil ? "No attachment staged." : "Attachment staged — review before sending.")
                .font(.caption).foregroundColor(.secondary)
            Spacer()
        }
        .padding(12)
        .accessibilityLabel("Inspector")
    }
    private var commandNames: [String] {
        let all = sections.map { $0.name } + ["New conversation", "Toggle sidebar", "Toggle inspector", "Find conversations", "Choose model", "Focus message"]
        return all.filter { commandSearch.isEmpty || $0.localizedCaseInsensitiveContains(commandSearch) }
    }
    private func revealSearch() {
        if compactSplit { showInspector = false }
        collapsed = false
        DispatchQueue.main.async { searchFocused = true }
    }
    private func performCommand(_ command: String) {
        showPalette = false
        switch command {
        case "New conversation": newSession()
        case "Toggle sidebar": toggleSidebar()
        case "Toggle inspector": toggleInspector()
        case "Find conversations": revealSearch()
        case "Choose model", "Focus message":
            section = "Chat"
            DispatchQueue.main.async {
                if command == "Choose model" { showModelPopover = true }
                else { composerFocused = true }
            }
        default:
            if sections.contains(where: { $0.name == command }) { section = command }
        }
    }
    private func adjacentConversation(_ offset: Int) {
        guard !runner.active, input.isEmpty, runner.attachment == nil else { return }
        let list = runner.sessions.filter { !$0.archived }
        guard !list.isEmpty else { return }
        let index = list.firstIndex(where: { $0.id == session }) ?? (offset > 0 ? -1 : list.count)
        let next = index + offset
        if list.indices.contains(next) { selectSession(list[next].id) }
    }
    private var paletteSessions: [Runner.SessionItem] {
        guard input.isEmpty && runner.attachment == nil else { return [] }
        return Array(runner.sessions.lazy.filter { item in
            !item.archived && (commandSearch.isEmpty || item.title.localizedCaseInsensitiveContains(commandSearch))
        }.prefix(12))
    }
    private func runPalette(_ index: Int) {
        let names = commandNames
        if names.indices.contains(index) { performCommand(names[index]); return }
        let sessions = paletteSessions
        if sessions.indices.contains(index - names.count) {
            showPalette = false
            selectSession(sessions[index - names.count].id)
        }
    }
    private func paletteRow(_ title: String, icon: String, index: Int) -> some View {
        Button { runPalette(index) } label: {
            Label(title, systemImage: icon).lineLimit(1).padding(.horizontal, 8)
                .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
                .background(index == paletteIndex ? DesignTokens.selected : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).id(index)
    }
    var palette: some View {
        let names = commandNames
        let sessions = paletteSessions
        let total = names.count + sessions.count
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "magnifyingglass")
                TextField("Search commands and current project titles", text: $commandSearch)
                    .textFieldStyle(.plain).focused($commandFocused)
                    .onSubmit { runPalette(paletteIndex) }
                Button("Close") { showPalette = false }.keyboardShortcut(.cancelAction)
            }.frame(height: 36)
            Divider()
            if total == 0 { Text("No matching commands or conversations").foregroundColor(.secondary) }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(names.indices, id: \.self) { i in
                            paletteRow(names[i], icon: sections.first(where: { $0.name == names[i] })?.symbol ?? "command", index: i)
                        }
                        if !sessions.isEmpty { Text("Conversations · " + project).font(.headline).padding(8) }
                        ForEach(sessions.indices, id: \.self) { i in
                            paletteRow(sessions[i].title, icon: "bubble.left", index: names.count + i)
                        }
                    }
                }.onChange(of: paletteIndex) { proxy.scrollTo($0) }
            }
            Divider()
            Text("↑ ↓ Navigate    ↩ Open    Esc Close").font(DesignTokens.mono).foregroundColor(DesignTokens.secondaryText)
        }
        .padding(16).frame(width: 600, height: 390).background(DesignTokens.sidebar)
        .onMoveCommand { direction in
            if direction == .down { paletteIndex = min(max(0, total - 1), paletteIndex + 1) }
            if direction == .up { paletteIndex = max(0, paletteIndex - 1) }
        }
        .onChange(of: commandSearch) { _ in paletteIndex = 0 }
        .onAppear { commandSearch = ""; paletteIndex = 0; commandFocused = true }
    }
    var shortcutButtons: some View {
        Group {
            Group {
                Button("") { adjacentConversation(-1) }.keyboardShortcut(.upArrow, modifiers: .option)
                Button("") { adjacentConversation(1) }.keyboardShortcut(.downArrow, modifiers: .option)
                Button("") { performCommand("Choose model") }.keyboardShortcut("m", modifiers: [.command, .shift])
                Button("") { newSession() }.keyboardShortcut("n", modifiers: .command)
                Button("") { toggleSidebar() }.keyboardShortcut("/", modifiers: .command)
                Button("") { toggleInspector() }.keyboardShortcut("\\", modifiers: .command)
            }
            Button("") { showPalette = true }.keyboardShortcut("k", modifiers: .command)
            Button("") { section = "Chat" }.keyboardShortcut("1", modifiers: .command)
            Button("") { section = "Code" }.keyboardShortcut("2", modifiers: .command)
            Button("") { section = "Research" }.keyboardShortcut("3", modifiers: .command)
            Button("") { section = "Tasks" }.keyboardShortcut("4", modifiers: .command)
            Button("") { toggleSidebar() }.keyboardShortcut("s", modifiers: [.command, .option])
            Button("") { toggleInspector() }.keyboardShortcut("i", modifiers: [.command, .option])
            Button("") { revealSearch() }.keyboardShortcut("f", modifiers: .command)
            Button("") { revealSearch() }.keyboardShortcut("f", modifiers: [.command, .shift])
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
    }
    private func sessionRemoved(_ notice: Notification) {
        guard let removed = notice.object as? [String], removed.count == 3,
              removed[0] == vault, removed[1] == project else { return }
        runner.matches = nil
        runner.sessions.removeAll { $0.id == removed[2] }
        if session == removed[2] {
            didAutoSelect = true
            runner.resetScope()
            queuedPrompt = nil
            reloadScope = runner.active
            session = "chat-" + UUID().uuidString.lowercased()
        } else if runner.active {
            pendingSessions = true
        } else {
            loadSessions()
        }
    }
    func newSession() {
        guard !runner.active else { return }
        didAutoSelect = true
        runner.matches = nil
        session = "chat-" + UUID().uuidString.lowercased()
        input = ""
        runner.output = ""
        runner.timeline = []
        section = "Chat"
    }
    func selectSession(_ id: String) {
        guard !runner.active else { return }
        didAutoSelect = true
        if session == id && section == "Chat" { loadConversation(); return }
        session = id
        section = "Chat"
        runner.timeline = []
    }
    @State private var queuedPrompt: String?
    @State private var reloadScope = false
    @State private var pendingSessions = false
    @State private var pendingDraft = false
    @State private var pendingTimeline = false
    @State private var didAutoSelect = false
    func loadConversation() {
        guard vaultExists else { return }
        // A load requested while a helper is running must not be dropped:
        // drain it on the next run completion instead.
        guard !runner.active else { pendingTimeline = true; return }
        pendingSessions = true
        loadTimeline()
    }
    func loadSessions() {
        guard vaultExists, !runner.active else { return }
        runner.run(db + ["sessions"])
    }
    func loadTimeline() {
        guard vaultExists, !runner.active else { return }
        runner.run(db + ["timeline", session, String(Int64.max)])
    }
    func checkDraft() {
        guard vaultExists, !runner.active else { return }
        runner.run(db + ["draft-state", session])
    }
    func runSearch() {
        let term = searchTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !runner.active, !term.isEmpty, vaultExists else { return }
        runner.run(db + ["find", term])
        if section != "Chat" { section = "Chat" }
    }
    private var splitMotion: Animation? { reduceMotion ? nil : .timingCurve(0.2, 0, 0, 1, duration: 0.18) }
    func toggleSidebar() {
        withAnimation(splitMotion) {
            collapsed.toggle()
            if !collapsed && compactSplit { showInspector = false }
        }
    }
    private func toggleInspector() {
        withAnimation(splitMotion) {
            showInspector.toggle()
            if showInspector && compactSplit { collapsed = true }
        }
    }
    func sendMessage(_ approved: String?) {
        guard !runner.active, canSend, local.contains(provider) || remote.contains(provider) else { return }
        let entry = ModelRoute.entry(provider, model, runner.slot)
        var entries = recentModels.split(separator: ",").map(String.init)
        entries.removeAll { old in
            guard let selected = ModelRoute.selection(old) else { return false }
            return ModelRoute.entry(selected.route, selected.model, selected.slot) == entry
        }
        if !model.contains(",") { entries.insert(entry, at: 0) }

        let args = agentMode ? ["agent", db[1], project, session, provider, model,
                                useInstructions ? "start-guided" : "start", agentFolder] :
            (mode == .temporary ? ["ask", provider, model] :
            ["chat", db[1], project, session, provider, model] + (mode == .history ? ["--history"] : []))
        runner.sendChat(args, prompt: input, cloud: remote.contains(provider) ? provider : nil, approved: approved, consent: consent, images: agentMode ? [] : runner.stagedImages)
        consent = nil
        // The message is on its way; clear the composer so the next prompt
        // starts empty (a rejected send leaves the text intact).
        if runner.active {
            ModelRoute.remember(provider, model, slot: runner.slot)
            if rememberModels { recentModels = entries.prefix(8).joined(separator: ",") }
            input = ""
        }
        if mode == .history && runner.active { mode = .prompt }
    }
    func exportSession(_ target: String, removing: Bool) {
        let selection = ["db", vault, project, removing ? "remove-session" : "export", target]
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Mars-chat.mars"
        panel.message = removing ?
            "Choose a new recovery file. The conversation will be removed only after verification." :
            "Save committed messages in a new encrypted file. Your original Keychain entry is required to restore."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        runner.run(selection + [url.path])
    }
    @ViewBuilder var catalogControls: some View {
        HStack {
            Button("Scan local folder…") { runner.chooseModelFolder() }
            if let catalog = runner.catalog {
                #if arch(arm64)
                if !catalog.mlx.isEmpty {
                    Menu("MLX candidates") {
                        ForEach(catalog.mlx, id: \.self) { path in
                            Button(path) { mlxFolder = path }
                        }
                    }
                }
                #endif
                if !catalog.models.isEmpty {
                    Menu("Found models") {
                        ForEach(catalog.models, id: \.self) { path in
                            Button(path) {
                                runner.localModel = path
                                runner.run(["gguf-plan", path, String(ProcessInfo.processInfo.physicalMemory)])
                            }
                        }
                    }
                }
                if !catalog.tools.isEmpty {
                    Menu("Found tools") {
                        ForEach(catalog.tools, id: \.self) { path in
                            Button(path) { localExecutable = path }
                        }
                    }
                }
                Button("Clear list") { runner.catalog = nil }
            }
        }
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
        catalogControls
        #if arch(arm64)
        if !mlxFolder.isEmpty {
            VStack(alignment: .leading) {
                Text("Apple MLX · offline · 2,048 tokens including 256 reserved for output").font(.callout)
                Text(mlxFolder).lineLimit(1).truncationMode(.middle)
                TextField("Trusted Python environment with mlx-lm", text: $mlxPython)
                HStack {
                    Button("Run MLX once…") { confirmMLX = true }
                        .disabled(runner.active || input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                                  input.utf8.count > 32768 || !FileManager.default.isExecutableFile(atPath: mlxPython))
                        .confirmationDialog("Run this trusted MLX runtime and model with your account permissions?",
                                            isPresented: $confirmMLX, titleVisibility: .visible) {
                            Button("Run once") { runner.run(["mlx-stdin", mlxPython, mlxFolder], input: input) }
                        } message: { Text(mlxPython + "\n" + mlxFolder) }
                    Button("Clear MLX selection") { mlxFolder = "" }
                }
            }.padding(8).obsidianPanel(DesignTokens.well)
        }
        #endif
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
            TextEditor(text: $input).accessibilityLabel(section + " input").font(DesignTokens.prose)
                .scrollContentBackground(.hidden).frame(height: 100).padding(8).obsidianPanel(DesignTokens.well)
        }
        switch section {
        case "Local":
            localControls
        case "Chat":
            EmptyView()
        case "Memory":
            TextField("Preference name", text: $field)
            HStack {
                Button("List") { runner.run(db + ["memories"]) }
                Button("Save") { runner.run(db + ["remember",field], input: input) }
                    .disabled(field.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Forget…") { confirmForget = true }.disabled(field.isEmpty)
                    .confirmationDialog("Forget this preference in \(project)?", isPresented: $confirmForget) {
                        Button("Forget preference", role: .destructive) { runner.run(db + ["forget",field]) }
                    }
            }
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(runner.preferences) { preference in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: preference.id).font(.headline)
                            Text(verbatim: preference.value).lineLimit(6).textSelection(.enabled)
                            Text(verbatim: preference.source).font(DesignTokens.mono).foregroundColor(DesignTokens.secondaryText)
                        }
                        Spacer()
                        Button("Edit") { field = preference.id; input = preference.value }
                            .disabled(!input.isEmpty && input != preference.value)
                    }.padding(12).obsidianPanel()
                }
            }
        case "Research":
            TextField("Document title or search term", text: $field)
            HStack {
                Button("Store text") { runner.run(db + ["import",field], input: input) }
                    .disabled(field.isEmpty || input.isEmpty)
                Button("Find excerpts") { runner.run(db + ["cite",field]) }
            }
        case "Tasks":
            Text("Manual review queue. The due date sets eligibility for a claim. Tasks never run automatically.").font(.callout)
            Toggle("Schedule for later", isOn: $taskScheduled)
            if taskScheduled {
                DatePicker("Eligible after", selection: $taskDate, displayedComponents: [.date, .hourAndMinute])
            }
            Picker("Priority", selection: $taskPriority) {
                Text("Low").tag(-1)
                Text("Normal").tag(0)
                Text("High").tag(1)
            }.pickerStyle(.segmented)
            HStack {
                Button("Queue for review") {
                    let start = taskScheduled ? Int64(taskDate.timeIntervalSince1970) : 0
                    runner.run(db + ["schedule",String(start),String(taskPriority),"-"],input: input)
                }
                    .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Recent tasks") { runner.run(db + ["tasks"]) }
            }
            ForEach(runner.tasks) { task in
                HStack {
                    Text("#\(task.id) · \(task.label)").font(.caption)
                    Text(verbatim: task.excerpt).lineLimit(3)
                    Spacer()
                    Button("Events") { runner.run(db + ["events", String(task.id)]) }
                    if task.label == "waiting" || task.label == "running" {
                        Button("Cancel…") { cancelTask = task.id }
                    }
                }
                .confirmationDialog("Cancel task #\(task.id)?", isPresented: Binding(
                    get: { cancelTask == task.id }, set: { if !$0 { cancelTask = nil } })) {
                    Button("Cancel task", role: .destructive) {
                        runner.run(db + ["finish", String(task.id), "cancelled"], input: "User cancelled")
                    }
                }
            }
        case "Code":
            Text("Review a UTF-8 file up to 64 KiB. Edits are temporary until you save a separate copy. Links and hidden files are refused.").font(.caption)
            Button("Choose project directory") {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true
                panel.canChooseFiles = false
                panel.resolvesAliases = false
                if panel.runModal() == .OK {
                    runner.codePreview = nil
                    folder = panel.url?.path ?? ""
                    field = ""
                    runner.output = ""
                }
            }
            Text(folder)
            TextField("Relative file path", text: $field).onChange(of: field) { _ in if !runner.active { runner.codePreview = nil } }
            HStack {
                Button("Choose file…") {
                    let panel = NSOpenPanel()
                    panel.resolvesAliases = false
                    panel.directoryURL = URL(fileURLWithPath: folder)
                    guard panel.runModal() == .OK, let selected = panel.url else { return }
                    let prefix = folder.hasSuffix("/") ? folder : folder + "/"
                    guard selected.path.hasPrefix(prefix) else {
                        runner.output = "Choose a file inside the selected workspace."
                        return
                    }
                    let relative = String(selected.path.dropFirst(prefix.count))
                    field = relative
                    runner.run(["preview",folder,relative])
                }
                Button("Read file") { runner.run(["preview",folder,field]) }.disabled(field.isEmpty)
            }.disabled(folder.isEmpty)
            if let source = runner.codePreview {
                CodeReview(name: field, source: source).id(field)
            }
        case "Downloads":
            Text("Paste a direct HTTPS GGUF link above. Redirects are refused. The file is verified before use.")
            TextField("Expected SHA-256", text: $digest)
            TextField("Exact bytes", text: $bytes)
            Button("Download and verify") { runner.run(["download",home.path,digest,bytes],input: input) }
                .disabled(!input.hasPrefix("https://") || digest.utf8.count != 64 || !digest.allSatisfy { $0.isHexDigit } || (UInt64(bytes) ?? 0) == 0)
        default: EmptyView()
        }
    }
}

private struct MarsWindowCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Window") { openWindow(id: "workspace") }.keyboardShortcut("n", modifiers: [.command, .shift])
        }
    }
}

#if !MARS_RUNNER_TEST && !MARS_KEYCHAIN_TEST
@main
struct MarsApp: App {
    @StateObject private var runner = Runner()
    init() { signal(SIGPIPE, SIG_IGN) }
    var body: some Scene {
        WindowGroup(id: "workspace") {
            if let folder = try? Self.directory() {
                Workspace(home: folder)
            } else { Text("Cannot open Mars data directory.") }
        }
        .defaultSize(width: 1280, height: 840)
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unified)
        .commands { MarsWindowCommands() }
        Settings {
            if let folder = try? Self.directory() {
                SettingsView(runner: runner, home: folder)
            } else { Text("Cannot open Mars data directory.") }
        }
    }
    static func directory() throws -> URL {
        let fm = FileManager.default
        #if MARS_UI_TEST
        // Disposable profile for UI automation; never compiled into the shipped app.
        let arguments = CommandLine.arguments
        var override = ProcessInfo.processInfo.environment["MARS_DATA_DIR"]
        if let index = arguments.firstIndex(of: "--ui-test-data"), index + 1 < arguments.count {
            override = arguments[index + 1]
        }
        if let override {
            try fm.createDirectory(atPath: override, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            return URL(fileURLWithPath: override)
        }
        #endif
        let folder = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent("MarsDevelopment")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return folder
    }
}
#endif
