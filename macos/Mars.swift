import AppKit
import Darwin
import Foundation
import SwiftUI
import Security
import LocalAuthentication
import Network
import CryptoKit
import UniformTypeIdentifiers

// Use the deployable SwiftUI property wrapper on all SDKs. On newer
// toolchains @State also names a build-time compiler plugin.
typealias ViewState<Value> = SwiftUI.State<Value>

private enum KeyServices {
    #if MARS_KEYCHAIN_TEST
    // The separate hosted test binary cannot select production service names.
    static let namespace = "dev.mars.ci." + UUID(uuidString: CommandLine.arguments[1])!.uuidString
    #else
    static let namespace = "dev.mars"
    #endif

    static func quiet(_ request: [String: Any]) -> [String: Any] {
        var request = request
        let context = LAContext()
        context.interactionNotAllowed = true
        request[kSecUseAuthenticationContext as String] = context
        return request
    }

    static func read(_ item: [String: Any], interactive: Bool = false) -> (OSStatus, Data?) {
        var query = interactive ? item : quiet(item)
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return (status, result as? Data)
    }

    @MainActor static var pending: Task<Data?, Never>?
    @MainActor static var pendingAccount: String?
    @MainActor static func authorize(_ item: [String: Any]) async -> Data? {
        #if MARS_RUNNER_TEST || MARS_UI_TEST
        return nil
        #else
        guard let service = item[kSecAttrService as String] as? String,
              let account = item[kSecAttrAccount as String] as? String else { return nil }
        let address = service + "|" + account
        if let pending { return pendingAccount == address ? await pending.value : nil }
        guard NSApp.isActive else { return nil }
        let request = Task.detached(priority: .userInitiated) { () -> Data? in
            let (status, raw) = read(item, interactive: true)
            return status == errSecSuccess ? raw : nil
        }
        pendingAccount = address
        pending = request
        defer { pending = nil; pendingAccount = nil }
        return await request.value
        #endif
    }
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
        let status = SecItemCopyMatching(KeyServices.quiet(request) as CFDictionary, &result)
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
        let search = KeyServices.quiet(query(name))
        if payload.isEmpty { return SecItemDelete(search as CFDictionary) }
        let value = [kSecValueData as String: payload]
        let status = SecItemUpdate(search as CFDictionary, value as CFDictionary)
        guard status == errSecItemNotFound else { return status }
        var attributes = query(name).merging(value) { _, new in new }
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
        let (status, data) = KeyServices.read(query(name))
        return status == errSecSuccess ? data : nil
        #endif
    }
}

enum VaultKey {
    static let unavailable = "Private storage is locked or its original key is unavailable."
    static var item: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: KeyServices.namespace + ".private-storage",
         kSecAttrAccount as String: "development-v1",
         kSecAttrSynchronizable as String: false]
    }

    static func normalize(_ data: Data) -> Data? {
        if data.count == 32 { return data }
        guard data.count == 64, let text = String(data: data, encoding: .ascii) else { return nil }
        var out = Data(capacity: 32)
        var digits = text.makeIterator()
        for _ in 0..<32 {
            guard let high = digits.next()?.hexDigitValue,
                  let low = digits.next()?.hexDigitValue else { return nil }
            out.append(UInt8(high << 4 | low))
        }
        return out
    }

    static func hexString(_ bytes: Data) -> Data {
        var text = ""
        text.reserveCapacity(bytes.count * 2)
        for byte in bytes {
            text += String(format: "%02x", byte)
        }
        return Data(text.utf8)
    }

    @MainActor private static var cached: Data?
    @MainActor private static var expiry: Task<Void, Never>?

    @MainActor static func lock() {
        expiry?.cancel()
        cached = nil
    }

    @MainActor private static func remember(_ bytes: Data?) -> Data? {
        #if !MARS_KEYCHAIN_TEST
        if NSApp?.isActive == true, let bytes {
            cached = bytes
            expiry?.cancel()
            expiry = Task {
                do { try await Task.sleep(nanoseconds: 60_000_000_000) } catch { return }
                cached = nil
            }
        }
        #endif
        return bytes
    }

    @MainActor static func authorize() async -> Bool {
        #if MARS_RUNNER_TEST || MARS_UI_TEST
        return false
        #else
        if cached != nil { return true }
        let raw = await KeyServices.authorize(item)
        return remember(raw.flatMap(normalize)) != nil
        #endif
    }

    @MainActor static func read(create: Bool) -> Data? {
        #if MARS_RUNNER_TEST || MARS_UI_TEST
        // Test builds never touch this Mac's Keychain.
        return Data(repeating: 35, count: 32)
        #else
        if let cached { return cached }
        guard KeyServices.pending == nil else { return nil }
        let (status, value) = KeyServices.read(item)
        if status == errSecSuccess {
            return remember(value.flatMap(normalize))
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
    static func savedSlots(_ route: String, in addresses: Set<String>) -> [Slot] {
        Slot.allCases.filter { slot in
            guard let account = Self(route, slot: slot) else { return false }
            return addresses.contains(account.address)
        }
    }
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

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

// OpenRouter exchanges a single-use code for an API key, not a refresh token.
// The unguessable callback path binds the response to this browser session.
@MainActor final class RouterAuthorization: ObservableObject {
    @Published private(set) var active = false
    @Published private(set) var error = ""
    private var listener: NWListener?
    private var deadline: Task<Void, Never>?
    private var exchange: Task<Void, Never>?
    private var clients = [NWConnection]()

    private static func encode(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    static func challenge(_ verifier: String) -> String {
        encode(Data(SHA256.hash(data: Data(verifier.utf8))))
    }
    private static func random() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, 32, &bytes) == errSecSuccess else {
            throw URLError(.cannotCreateFile)
        }
        return encode(Data(bytes))
    }
    static func code(_ request: String, port: UInt16, state: String) -> String? {
        let lines = request.components(separatedBy: "\r\n")
        guard let line = lines.first, request.contains("\r\n\r\n") else { return nil }
        let fields = line.components(separatedBy: " ")
        let hosts = lines.dropFirst().filter { $0.lowercased().hasPrefix("host:") }
        guard fields.count == 3, fields[0] == "GET", fields[2] == "HTTP/1.1",
              hosts.count == 1, hosts.first?.lowercased() == "host: localhost:\(port)",
              fields[1].hasPrefix("/mars/\(state)?"),
              let url = URLComponents(string: fields[1]), url.fragment == nil,
              let items = url.queryItems, items.count == 1, items[0].name == "code",
              let code = items[0].value, code.utf8.count <= 2048, Credentials.valid(code) else { return nil }
        return code
    }
    func cancel(_ reason: String = "") {
        deadline?.cancel()
        exchange?.cancel()
        listener?.cancel()
        listener = nil
        clients.forEach { $0.cancel() }
        clients.removeAll()
        active = false
        error = reason
    }
    func start(connected: @escaping (String) -> Void) {
        guard !active else { return }
        do {
            let verifier = try Self.random(), state = try Self.random()
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
            let server = try NWListener(using: parameters)
            listener = server
            active = true
            error = ""
            deadline = Task { [weak self] in
                do { try await Task.sleep(nanoseconds: 180_000_000_000) } catch { return }
                self?.cancel("Sign-in timed out.")
            }
            server.stateUpdateHandler = { [weak self, weak server] status in
                MainActor.assumeIsolated {
                guard let self, let server, self.listener === server else { return }
                if case .failed = status { self.cancel("Cannot open local callback."); return }
                guard case .ready = status, let port = server.port else { return }
                var url = URLComponents(string: "https://openrouter.ai/auth")
                url?.queryItems = [
                    URLQueryItem(name: "callback_url", value: "http://localhost:\(port.rawValue)/mars/\(state)"),
                    URLQueryItem(name: "code_challenge", value: Self.challenge(verifier)),
                    URLQueryItem(name: "code_challenge_method", value: "S256")
                ]
                guard let target = url?.url, NSWorkspace.shared.open(target) else {
                    self.cancel("Cannot open the browser."); return
                }
                }
            }
            server.newConnectionHandler = { [weak self, weak server] client in
                MainActor.assumeIsolated {
                guard let self, let server, self.listener === server, let port = server.port,
                      self.clients.count < 6 else { client.cancel(); return }
                self.clients.append(client)
                client.start(queue: .main)
                self.receive(client, server: server, port: port.rawValue, state: state) { [weak self] code in
                    self?.redeem(code, verifier: verifier, connected: connected)
                }
                }
            }
            server.start(queue: .main)
        } catch { cancel("Cannot start secure sign-in.") }
    }
    private func receive(_ client: NWConnection, server: NWListener, port: UInt16, state: String,
                         buffer: Data = Data(), completion: @escaping (String) -> Void) {
        let remaining = 8192 - buffer.count
        client.receive(minimumIncompleteLength: 1, maximumLength: remaining) { [weak self] data, _, done, error in
            MainActor.assumeIsolated {
            guard let self, self.listener === server, let data, error == nil else { client.cancel(); return }
            let bytes = buffer + data
            if !done && bytes.count < 8192 && bytes.range(of: Data("\r\n\r\n".utf8)) == nil {
                self.receive(client, server: server, port: port, state: state, buffer: bytes, completion: completion)
                return
            }
            guard let request = String(data: bytes, encoding: .utf8),
                  let code = Self.code(request, port: port, state: state) else {
                client.cancel(); return
            }
            self.listener = nil
            server.cancel()
            let reply = "HTTP/1.1 200 OK\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\n"
                + "Content-Type: text/plain\r\nConnection: close\r\n\r\nReturn to Mars to finish connecting."
            client.send(content: Data(reply.utf8), completion: .contentProcessed { _ in client.cancel() })
            completion(code)
            }
        }
    }
    private static func send(_ request: URLRequest) async throws -> Data {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 20
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 16384 else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return data
    }
    @discardableResult
    func redeem(_ code: String, verifier: String,
                transport: @escaping (URLRequest) async throws -> Data = RouterAuthorization.send,
                connected: @escaping (String) -> Void) -> Task<Void, Never> {
        active = true
        let task = Task {
            do {
                try Task.checkCancellation()
                var request = URLRequest(url: URL(string: "https://openrouter.ai/api/v1/auth/keys")!)
                request.httpMethod = "POST"
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try JSONEncoder().encode([
                    "code": code, "code_verifier": verifier, "code_challenge_method": "S256"
                ])
                let data = try await transport(request)
                guard data.count <= 16384 else { throw URLError(.dataLengthExceedsMaximum) }
                struct Reply: Decodable { let key: String }
                let key = try JSONDecoder().decode(Reply.self, from: data).key
                guard CredentialKind.classify(key).permits("openrouter") else { throw URLError(.badServerResponse) }
                try Task.checkCancellation()
                cancel()
                connected(key)
            } catch {
                if !Task.isCancelled { cancel("Sign-in failed. Retry or use an API key.") }
            }
        }
        exchange = task
        return task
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
    struct Definition: Decodable {
        let id, name, discovery: String
        let pkce: Bool
    }
    static let definitions: [Definition] = {
        #if MARS_RUNNER_TEST || MARS_KEYCHAIN_TEST
        let url = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
            .appendingPathComponent("Providers.json")
        #else
        guard let url = Bundle.main.url(forResource: "Providers", withExtension: "json") else { return [] }
        #endif
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([Definition].self, from: data)) ?? []
    }()
    static let cloud = definitions.map(\.id)
    static func display(_ id: String) -> String {
        definitions.first { $0.id == id }?.name ??
            ["local": "llama.cpp", "ollama": "Ollama", "lmstudio": "LM Studio"][id] ?? id
    }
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
        #if !MARS_RUNNER_TEST && !MARS_UI_TEST && !MARS_KEYCHAIN_TEST
        guard validModel(model) else { return }
        let prefs = UserDefaults.standard
        prefs.set(route, forKey: "lastProvider")
        prefs.set(model, forKey: "lastModel")
        prefs.set(slot.rawValue, forKey: "lastSlot")
        #endif
    }
    static var defaultSlot: ProviderAccount.Slot {
        ProviderAccount.Slot(rawValue: UserDefaults.standard.string(forKey: "lastSlot") ?? "") ?? .primary
    }
    static func validModel(_ id: String) -> Bool {
        #if !MARS_RUNNER_TEST && !MARS_UI_TEST && !MARS_KEYCHAIN_TEST
        if isFixture(id) { return false }
        #endif
        let sensitive = ["sk-", "AIza", "eyJ", "gsk_", "hf_", "nvapi-", "csk-", "pplx-", "xai-"]
        return (1...256).contains(id.utf8.count) && !sensitive.contains(where: { id.hasPrefix($0) }) && !id.contains("..")
            && id.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || "-_.:/".utf8.contains($0) }
    }
    static func isFixture(_ id: String) -> Bool {
        id.lowercased() == ["fixture", "model"].joined(separator: "-")
    }
    static func cleanSelections(_ prefs: UserDefaults) {
        if let id = prefs.string(forKey: "lastModel"), isFixture(id) {
            prefs.removeObject(forKey: "lastModel")
        }
        for field in ["recentModels", "mars.favoriteModels"] {
            guard let value = prefs.string(forKey: field) else { continue }
            let entries = value.components(separatedBy: ",").filter { entry in
                let fields = entry.contains("|") ? entry.components(separatedBy: "|") : recent(entry)
                return fields.count < 2 || !isFixture(fields[1])
            }
            let cleaned = entries.joined(separator: ",")
            if cleaned != value { prefs.set(cleaned, forKey: field) }
        }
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
    @ViewState private var name = ""
    @ViewState private var target = ""
    @ViewState private var transport = "http"
    @ViewState private var action = "write"
    @ViewState private var denied = ""
    @ViewState private var confirmServer = false
    @ViewState private var promptArguments = "{}"

    @ViewBuilder private var mcpBrowser: some View {
        if let catalog = runner.mcpCatalog {
            Divider()
            Text("\(catalog.source) · \(catalog.kind)").font(.headline)
            Text("Preview only. The selected server receives the item and arguments. No model request.").font(.caption)
            if catalog.kind == "prompts" {
                TextField("Prompt arguments as JSON", text: $promptArguments)
                Text("Use string values. Leave credentials and private content out.").font(.caption)
            }
            ForEach(catalog.items, id: \.self) { item in
                HStack {
                    Text(verbatim: item).textSelection(.enabled).font(DesignTokens.mono)
                    Spacer()
                    Button("Preview once") {
                        runner.run(database + ["mcp-preview", catalog.id, catalog.kind, catalog.pin, item],
                                   input: catalog.kind == "prompts" ? promptArguments : "{}")
                    }
                }
            }
            if let preview = runner.mcpPreview {
                Text("Untrusted server content · \(preview.source)").font(.headline)
                Text(verbatim: preview.key).font(.caption)
                Text(verbatim: preview.text).font(DesignTokens.mono).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func refresh() { runner.run(database + ["agent-settings"]) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("MCP & permissions").font(.headline)
                Spacer()
                if runner.active { Button("Stop") { runner.stop() } }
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
                                if server.enabled {
                                    Menu("Browse") {
                                        Button("Check tools") { runner.run(database + ["mcp-check", server.id]) }
                                        Button("Resources") { promptArguments = "{}"; runner.run(database + ["mcp-browse", server.id, "resources"]) }
                                        Button("Prompts") { promptArguments = "{}"; runner.run(database + ["mcp-browse", server.id, "prompts"]) }
                                    }.fixedSize()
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
                    mcpBrowser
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
        panel.message = "Scan four levels for GGUF, MLX and llama.cpp candidates. No downloads or execution."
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
        mcpCatalog = nil
        mcpPreview = nil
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
        struct Budget: Decodable {
            let media_reserve, accounted, margin, excerpts: Int
        }
        let budget: Budget?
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
            if let budget {
                text += " · budgeted \(budget.accounted) + \(budget.margin) safety"
                if budget.media_reserve > 0 { text += " · includes \(budget.media_reserve) for media" }
                if budget.excerpts > 0 { text += " · \(budget.excerpts) earlier excerpt" }
            }
            if let reserved = estimate.output_reserved { text += " · \(reserved) output reserved" }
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
        var pdf, audio_input, audio_output, text_input, text_output, streaming: Bool?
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
            if pdf == true { labels.append("PDF") }
            if streaming == false { labels.append("No streaming") }
            if audio_input == true || audio_output == true { labels.append("Audio advertised") }
            return labels.isEmpty ? "Capabilities unknown" : labels.joined(separator: " · ")
        }
        /// Compact limits object for the backend's `--limits=` option. Absent
        /// fields stay unknown; no capability is inferred from a name.
        var limitsJSON: String? {
            var object = [String: Any]()
            if let context { object["context"] = context }
            if let input { object["input"] = input }
            if context != nil || input != nil {
                let margin = UserDefaults.standard.object(forKey: "mars.context.margin") as? Int ?? 5
                object["margin"] = min(max(margin, 0), 25)
                object["summarize"] = UserDefaults.standard.bool(forKey: "mars.context.excerpts")
            }
            if let maxOutput = output ?? context.map({ max(1,$0 / 2) }) {
                let target = UserDefaults.standard.object(forKey: "mars.context.output") as? Int ?? 2048
                object["output"] = min(maxOutput, max(1, (context ?? Int.max) / 2), max(64, min(8192,target)))
            }
            if let pdf { object["pdf"] = pdf }
            if let audio_input { object["audio_input"] = audio_input }
            if let audio_output { object["audio_output"] = audio_output }
            if let text_input { object["text_input"] = text_input }
            if let text_output { object["text_output"] = text_output }
            if let streaming { object["streaming"] = streaming }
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
                  saved.records.count <= 4096,
                  let key = Credentials.get(account.address), saved.binding == digest(key) else { return nil }
            return Snapshot(binding: saved.binding, records: saved.records.filter { ModelRoute.validModel($0.key) },
                            fetched: saved.fetched)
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
    var catalogBinding: Data?
    @Published private var lastStream: String?
    func verifiedSelection(_ route: String, _ id: String) -> Bool {
        !id.isEmpty && lastStream == ModelRoute.entry(route, id, slot)
    }
    func restoreModels(_ provider: String) {
        guard !active else { return }
        clearCatalog()
        guard let account = ProviderAccount(provider, slot: slot), let snapshot = Snapshot.read(account) else { return }
        catalogAccount = account
        catalogBinding = snapshot.binding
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
        let stepLimit: Int?
        let reviewReads, readOnly: Bool?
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
    struct MCPCollection: Decodable {
        let source, id, kind, pin: String
        let items: [String]
    }
    struct MCPPreview: Decodable { let source, key, text: String }
    @Published private(set) var mcpCatalog: MCPCollection?
    @Published private(set) var mcpPreview: MCPPreview?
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
            catalogBinding = binding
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
        lastStream = nil
        catalogStatus = ""
        reasoningEffort = ""
        catalogAccount = nil
        catalogBinding = nil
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
    static let imageMimes = ["image/png": UInt8(0), "image/jpeg": 1, "image/webp": 2, "image/gif": 3, "application/pdf": 4]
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

    func stageImage(_ url: URL, document: Bool = false) {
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
        run([document ? "document" : "image", target.deletingLastPathComponent().path, target.lastPathComponent])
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
            case "mcp-browse":
                let collection = try decoder.decode(MCPCollection.self, from: data)
                mcpCatalog = collection
                agentStatus = "\(collection.items.count) \(collection.kind) from \(collection.source)."
                return agentStatus
            case "mcp-preview":
                mcpPreview = try decoder.decode(MCPPreview.self, from: data)
                return "MCP preview loaded."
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
                return try decoder.decode(Bool.self, from: data) ? "Task updated." : "No pending task changed."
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
        let publicCatalog = args == ["models", "openrouter", "public"] || args == ["models", "opencode", "public"]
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
        if images.contains(where: { $0.mime == "application/pdf" }),
           (advertised?.pdf != true || cloud != "anthropic" || (advertised?.input ?? advertised?.context) == nil) {
            errorText = "Native PDF unavailable. Remove it and use Attach to review extracted text."
            output = errorText
            return
        }
        if images.contains(where: { $0.mime != "application/pdf" }), advertised?.image != true {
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
        if op == "db", let operation = args.dropFirst(3).first,
           operation.hasPrefix("mcp-") || operation == "agent-settings" || operation.hasPrefix("policy-") {
            agentStatus = ""
            mcpPreview = nil
            if operation != "mcp-preview" { mcpCatalog = nil }
        }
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
            var allowNewKey = false
            if creating, let destination = args.last {
                let parent = URL(fileURLWithPath: destination).deletingLastPathComponent()
                if let files = try? FileManager.default.contentsOfDirectory(atPath: parent.path) {
                    allowNewKey = !files.contains { $0.lowercased().hasSuffix(".mars") }
                }
            }
            guard var bytes = VaultKey.read(create: allowNewKey) else {
                errorText = VaultKey.unavailable
                output = errorText
                return
            }
            flags.append("--vault")
            secrets.append(bytes)
            bytes.resetBytes(in: 0..<bytes.count)
        }
        let account = cloud.flatMap { ProviderAccount($0, slot: slot) }
        var binding: Data?
        var previous: Data?
        if let candidate {
            guard let account, args == ["models", account.provider, "details"],
                  CredentialKind.classify(candidate).permits(account.provider) else {
                errorText = "Choose the matching provider and use an API key."
                return
            }
            if let token = Credentials.get(account.address) {
                previous = Snapshot.digest(token)
            } else if Credentials.accountNames()?.contains(account.address) != false {
                errorText = "Authorize access to the saved account in Settings before replacing it."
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
            if !discovering, advertised?.limitsJSON != nil,
               (catalogAccount != account || catalogBinding != Snapshot.digest(token)) {
                clearCatalog()
                errorText = "Refresh this account’s model capabilities before sending."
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
        let accountSlot = op == "agent" && account != nil ? ["--slot=" + slot.rawValue] : []
        guard let header = try? JSONEncoder().encode(envelope + flags + args + accountSlot), header.count <= 65536 else {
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
            process.arguments = op == "gguf-stdin" ? args + [String(packet.count)] : args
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
                    (["image","document"].contains(args.first ?? "") ? 12 * 1048576 + 4096 :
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
            if op == "chat" || op == "ask" {
                let route = args[op == "chat" ? 4 : 1]
                lastStream = process.terminationStatus == 0 && !data.isEmpty
                    ? ModelRoute.entry(route, selectedModel, slot) : nil
            }
            let structured = op == "local-catalog" || auxiliary || discovering || selecting || planning || op == "attachments" || op == "attachment" || (op == "image" || op == "document") || op == "agent"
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
                } else if op == "chat" || op == "ask" || op == "agent" || discovering || op == "attachments" || op == "attachment" || (op == "image" || op == "document") || op == "db" {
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
            } else if (op == "image" || op == "document") {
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
                guard (op == "document") == (result.mime == "application/pdf") else {
                    errorText = "This file type differs from the selected input mode."
                    return
                }
                if op == "document" {
                    guard let source = CGDataProvider(data: raw as CFData),
                          let pdf = CGPDFDocument(source), !pdf.isEncrypted, (1...8).contains(pdf.numberOfPages) else {
                        errorText = "Use an unencrypted PDF with up to eight pages, or extract text locally."
                        return
                    }
                }
                stagedImages.append(StagedImage(name: result.name, mime: result.mime, data: raw))
                output = ""
            } else if op == "local-catalog" {
                catalog = try? JSONDecoder().decode(LocalCatalog.self, from: data)
                if let catalog {
                    output = "Candidates: \(catalog.models.count) GGUF, \(catalog.mlx.count) MLX, " +
                        "\(catalog.tools.count) executables."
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
                        catalogStatus = "Public IDs only · no key sent · access and tools unverified."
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
    @ViewState private var hovering = false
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
                            } else { runner.errorText = VaultKey.unavailable }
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

struct ProviderEditor: View {
    @ObservedObject var runner: Runner
    @Binding var provider: String
    var useModel: ((String) -> Void)? = nil
    @ViewState private var secret = ""
    @ViewState private var secretDestination: String?
    @ViewState private var connecting = false
    @ViewState private var customBase = ""
    @ViewState private var removing = false
    @ViewState private var saving = false
    @ViewState private var status = ""
    @ViewState private var revealModels = false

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
                            if provider == "opencode" {
                                runner.run(["models", provider, "public"])
                            } else { runner.run(["models", provider, "details"], cloud: provider) }
                        }
                        Button("Saved models") {
                            runner.restoreModels(provider)
                            revealModels = true
                        }
                        Button("Authorize…") {
                            guard let account = ProviderAccount(provider, slot: runner.slot) else { return }
                            Task {
                                let raw = await KeyServices.authorize(Credentials.query(account.address))
                                guard account == ProviderAccount(provider, slot: runner.slot) else { return }
                                status = raw == nil ? "Access denied or key unavailable." : "Access granted."
                            }
                        }
                        Button("Remove…") { removing = true }
                    }
                } else {
                    HStack {
                        if provider != "opencode" {
                            Button("Connect…") { connecting = true }.buttonStyle(.borderedProminent)
                        }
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
                if runner.active {
                    ProgressView().controlSize(.small)
                } else if !runner.errorText.isEmpty {
                    Text(runner.errorText).foregroundColor(.red)
                } else if runner.models.isEmpty {
                    Text("No eligible models returned.")
                } else {
                    Text(runner.catalogStatus).font(.caption)
                    Text("\(runner.models.count) discovered models").font(.caption)
                    ScrollView {
                        LazyVStack(alignment: .leading) {
                            ForEach(runner.models, id: \.self) { id in
                                HStack {
                                    Text(verbatim: id).textSelection(.enabled)
                                    Spacer()
                                    Button("Use") {
                                        let account = ProviderAccount(provider, slot: runner.slot)
                                        guard provider == "opencode" || runner.catalogAccount == account else { return }
                                        ModelRoute.remember(provider, id, slot: runner.slot)
                                        if let useModel { useModel(id); status = "Selected " + id }
                                        else { status = "Selected for new windows." }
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

private struct ScheduleBoard: Decodable {
    struct Schedule: Decodable, Identifiable {
        let id, name, kind, zone, missed: String
        let interval, due, retries: Int
        let enabled: Bool
        var next: String {
            guard enabled else { return "Inactive" }
            if kind == "wake" { return "On wake after the start time" }
            let formatter = DateFormatter()
            formatter.timeZone = TimeZone(identifier: zone) ?? TimeZone(secondsFromGMT: 0)
            formatter.dateStyle = .medium
            formatter.timeStyle = .short
            return formatter.string(from: Date(timeIntervalSince1970: Double(due))) + " " + zone
        }
    }
    struct Run: Decodable, Identifiable {
        let id, due, at, attempt: Int
        let name, state: String
        let task: Int?
        let retry: Bool
    }
    let schedules: [Schedule]
    let runs: [Run]
}

// Periodic work has its own helper. It can enqueue review items only.
// Multiple windows can wake together. SQLite serializes the due check.
private struct ScheduleClock: View {
    let database: [String]
    let enabled: Bool
    @StateObject private var worker = Runner()
    @ViewState private var pendingWake = false
    func tick(_ wake: Bool) {
        guard enabled else { return }
        guard !worker.active else { pendingWake = pendingWake || wake; return }
        worker.run(database + [wake ? "automation-wake" : "automation-tick"])
    }
    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .task(id: enabled) {
                guard enabled else { return }
                while !Task.isCancelled {
                    tick(false)
                    do { try await Task.sleep(nanoseconds: 30_000_000_000) } catch { return }
                }
            }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in tick(true) }
            .onChange(of: worker.runSerial) { _ in
                if pendingWake { pendingWake = false; tick(true) }
            }
    }
}

private struct ScheduleManager: View {
    let database: [String]
    @Binding var composer: String
    @Binding var enabled: Bool
    @StateObject private var worker = Runner()
    @ViewState private var board: ScheduleBoard?
    @ViewState private var editing: ScheduleBoard.Schedule?
    @ViewState private var removal: ScheduleBoard.Schedule?
    @ViewState private var name = ""
    @ViewState private var prompt = ""
    @ViewState private var kind = "once"
    @ViewState private var due = Date()
    @ViewState private var minutes = 60
    @ViewState private var retries = 0
    @ViewState private var missed = "coalesce"
    @ViewState private var active = true
    @ViewState private var operation = ""
    @ViewState private var review: String?
    @ViewState private var message = ""

    private func perform(_ args: [String], text: String = "") {
        guard !worker.active else { return }
        operation = args[0]
        worker.run(database + args, input: text)
    }
    private func refresh() { perform(["automation-dashboard"]) }
    private func reset() {
        editing = nil; prompt = ""; name = ""; due = Date()
        active = true; minutes = 60; kind = "once"; retries = 0; missed = "coalesce"
    }
    private func result() {
        guard worker.errorText.isEmpty else { message = worker.errorText; return }
        let data = Data(worker.output.utf8)
        let decoder = JSONDecoder()
        do {
            switch operation {
            case "automation-dashboard": board = try decoder.decode(ScheduleBoard.self, from: data)
            case "automation-prompt": prompt = try decoder.decode(String.self, from: data)
            case "automation-review":
                review = try decoder.decode(String.self, from: data)
                refresh()
            default:
                if worker.output.trimmingCharacters(in: .whitespacesAndNewlines) == "false" {
                    message = "The task or schedule changed. Check the latest state."
                } else {
                    if operation == "automation-create" || operation == "automation-edit" { reset() }
                    message = "Updated locally."
                }
                refresh()
            }
        } catch { message = "Unable to read the schedule result. Refresh before retrying." }
    }
    private var editor: some View {
        VStack(alignment: .leading) {
            Text(editing == nil ? "New schedule" : "Edit schedule").font(.headline)
            TextField("Name", text: $name)
            TextEditor(text: $prompt).frame(minHeight: 68)
            Button("Use composer text") { prompt = composer }.disabled(composer.isEmpty)
            Picker("Trigger", selection: $kind) {
                Text("Once").tag("once"); Text("Interval").tag("interval"); Text("Wake").tag("wake")
            }
            DatePicker("Starts", selection: $due)
            Text(TimeZone.current.identifier).font(.caption)
            if kind == "interval" { Stepper("Every \(minutes) min", value: $minutes, in: 1...525600) }
            if kind != "wake" {
                Picker("Missed runs", selection: $missed) {
                    Text("Queue the latest").tag("coalesce")
                    Text("Skip if a minute late").tag("skip")
                }
            }
            Stepper("Manual retries · \(retries)", value: $retries, in: 0...3)
            Toggle("Enabled", isOn: $active)
            HStack {
                Button(editing == nil ? "Create" : "Save") {
                    let args = [editing == nil ? "automation-create" : "automation-edit",
                                editing?.id ?? UUID().uuidString, name, kind, String(minutes * 60),
                                String(Int(due.timeIntervalSince1970)), TimeZone.current.identifier,
                                missed, String(retries), String(active)]
                    perform(args, text: prompt)
                }.disabled(prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                    name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                    name.utf8.count > 128 || prompt.utf8.count > 262144)
                if editing != nil { Button("Cancel edit") { reset() } }
            }
        }
    }
    private func row(_ item: ScheduleBoard.Schedule) -> some View {
        VStack(alignment: .leading) {
            Text(verbatim: item.name).bold()
            Text(item.next).font(.caption)
            HStack {
                Button("Edit") {
                    editing = item; name = item.name; prompt = ""; kind = item.kind
                    minutes = max(1, item.interval / 60); active = item.enabled
                    due = Date(timeIntervalSince1970: Double(item.due))
                    missed = item.missed; retries = item.retries
                    perform(["automation-prompt", item.id])
                }
                Button(item.enabled ? "Pause" : "Enable") {
                    perform(["automation-set", item.id, String(!item.enabled), "-"])
                }
                Button("Delete", role: .destructive) { removal = item }
            }
        }
    }
    private func history(_ item: ScheduleBoard.Run) -> some View {
        VStack(alignment: .leading) {
            Text(verbatim: "\(item.name) · \(item.state) · attempt \(item.attempt + 1)")
            Text(Date(timeIntervalSince1970: Double(item.at)).formatted()).font(.caption)
            if let id = item.task {
                HStack {
                    if item.state == "waiting" {
                        Button("Review") { perform(["automation-review", String(id)]) }
                    }
                    if item.state == "running" {
                        Button("Reviewed") { perform(["finish", String(id), "done"], text: "Review complete") }
                        Button("Failed") { perform(["finish", String(id), "failed"], text: "Review failed") }
                    }
                    if item.state == "running" || item.state == "waiting" {
                        Button("Cancel") { perform(["finish", String(id), "cancelled"], text: "Cancelled by user") }
                    }
                    if item.retry { Button("Queue retry") { perform(["automation-retry", String(id)]) } }
                }
            }
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("Queue due reviews while Mars is open", isOn: $enabled)
            Text("Requires an unlocked vault. No model calls or tools run automatically. Review expires after five minutes.").font(.caption)
            HStack {
                Button("Check now") { perform(["automation-tick"]) }
                Button("Refresh") { refresh() }
            }
            if !worker.errorText.isEmpty { Text(worker.errorText).foregroundColor(.orange) }
            else if !message.isEmpty { Text(message).font(.caption) }
            editor
            Text("Schedules").font(.headline)
            ForEach(board?.schedules ?? []) { row($0) }
            if let review {
                Text("Review only · nothing sent").font(.headline)
                Text(verbatim: review).textSelection(.enabled)
                Button("Copy to empty composer") { composer = review; self.review = nil }.disabled(!composer.isEmpty)
                Button("Dismiss review") { self.review = nil }
            }
            Text("Recent reviews").font(.headline)
            ForEach(board?.runs ?? []) { history($0) }
        }
        .disabled(worker.active)
        .onAppear { refresh() }
        .onChange(of: worker.runSerial) { _ in result() }
        .confirmationDialog("Delete schedule? Existing reviews and history are kept.", isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } })) {
            Button("Delete schedule", role: .destructive) {
                if let removal { perform(["automation-remove", removal.id]) }
                reset()
            }
        }
    }
}

struct GeneralPreferences: View {
    @AppStorage("mars.follow") var follow = true
    @AppStorage("mars.context.margin") var margin = 5
    @AppStorage("mars.context.output") var output = 2048
    @AppStorage("mars.context.excerpts") var excerpts = false
    @AppStorage("mars.rememberModels") var rememberModels = true
    @AppStorage("recentModels") var recents = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Follow new messages when opening a chat", isOn: $follow)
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
    @AppStorage("agentWorkspace") private var agentFolder = ""
    @AppStorage("mars.agent.localReadGrant") private var savedReadGrant = ""
    @AppStorage("mars.favoriteModels") private var favorites = ""
    @ObservedObject private var theme = MarsTheme.shared
    private let pages = ["General", "Appearance", "Providers & Accounts", "Models", "Local Inference",
                         "Agent & Tools", "MCP", "Memory", "Privacy & Data", "Shortcuts", "Diagnostics", "About"]
    private var database: [String] {
        let name = Workspace.validVault(vaultName) ? vaultName : "history.mars"
        return ["db", home.appendingPathComponent(name).path, project]
    }
    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(pages, id: \.self) { title in
                    Button { page = title } label: {
                        Text(title).frame(maxWidth: .infinity, alignment: .leading).padding(8)
                            .background(page == title ? theme.accent.opacity(0.15) : .clear,
                                        in: RoundedRectangle(cornerRadius: 7))
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(runner.active)
                }
                Spacer()
            }.padding(12).frame(width: 192).background(theme.sidebar)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(page).font(DesignTokens.heading)
                    settingsContent
                }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(width: 820, height: 550).background(theme.main)
        .preferredColorScheme(theme.scheme)
        .tint(theme.accent)
        .onChange(of: page) { _ in runner.output = ""; runner.preferences = [] }
        .onChange(of: vaultName) { _ in runner.resetScope() }
        .sheet(isPresented: $showPermissions) { AgentSettingsView(runner: runner, database: database) }
    }
    @ViewBuilder private var settingsContent: some View {
        switch page {
        case "Privacy & Data": VaultControlsView(runner: runner, home: home)
        case "General": GeneralPreferences()
        case "Appearance": ThemeEditor()
        case "Providers & Accounts": ProviderEditor(runner: runner, provider: $settingsProvider)
        case "Models":
            Text("Favorites").font(.headline)
            let entries = favorites.components(separatedBy: ",").filter { ModelRoute.selection($0) != nil }
            if entries.isEmpty { Text("No favorite models").foregroundColor(.secondary) }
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
            Text(agentFolder.isEmpty ? "No workspace authorized" : agentFolder).textSelection(.enabled)
            Button("Clear workspace access") { agentFolder = ""; savedReadGrant = "" }.disabled(agentFolder.isEmpty && savedReadGrant.isEmpty)
            Text("Clearing access blocks future approvals. Stop active work in its window.")
        case "Memory", "MCP":
            TextField("Project", text: $project)
                .disabled(runner.active).onChange(of: project) { _ in runner.preferences = []; runner.output = "" }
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
                shortcutRow("Send message", "⌘↩")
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
                Text("Application data").font(.headline)
                Text(home.path).textSelection(.enabled)
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([home]) }
                Spacer()
            }
        default:
            VStack(alignment: .leading, spacing: 8) {
                BrandMark(width: 48)
                Text("Mars").font(.title3.weight(.semibold))
                Text("Version 0.1.0-dev").foregroundColor(.secondary)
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

final class MarsTheme: ObservableObject {
    static let shared = MarsTheme()
    enum Style: String, Codable, CaseIterable {
        case system = "System", obsidian = "Obsidian", black = "Pure Black", moon = "Moonlight"
        case midnight = "Midnight Blue", rose = "Rose", light = "Soft Light", custom = "Custom"
        var defaults: Palette {
            switch self {
            case .system: return Palette(mode: "system")
            case .obsidian: return Palette(main: 0x131315, sidebar: 0x19191C, composer: 0x212125)
            case .black: return Palette(main: 0, sidebar: 0x060606, composer: 0x111111, intensity: 0)
            case .moon:
                return Palette(main: 0x1B1A27, sidebar: 0x222131, composer: 0x2A293B, accent: 0xAA9CF9, glow: 0x9986FF)
            case .midnight:
                return Palette(main: 0x0B1422, sidebar: 0x101D2E, composer: 0x162638, accent: 0x82B8FF, glow: 0x477FE9)
            case .rose:
                return Palette(main: 0x201519, sidebar: 0x271B20, composer: 0x302228, accent: 0xFF91A8, glow: 0xE95F84)
            case .light:
                return Palette(main: 0xFAF9F7, sidebar: 0xF2F0EE, composer: 0xFFFFFF, accent: 0xAD3954, mode: "light")
            case .custom: return Palette()
            }
        }
    }
    struct Palette: Codable {
        var main: UInt32 = 0x141313
        var sidebar: UInt32 = 0x191819
        var composer: UInt32 = 0x232124
        var accent: UInt32 = 0xE5677D
        var glow: UInt32 = 0xC64C77
        var intensity = 0.09
        var contrast = 0.9
        var density = 1.0
        var mode = "dark"
    }
    struct State: Codable {
        var style = Style.system
        var overrides = [String: Palette]()
    }
    private let prefs: UserDefaults
    @Published var state: State {
        didSet {
            if let data = try? JSONEncoder().encode(state) { prefs.set(data, forKey: "mars.theme.v1") }
        }
    }
    init(prefs: UserDefaults = .standard) {
        self.prefs = prefs
        var initial = State()
        if let data = prefs.data(forKey: "mars.theme.v1"), data.count < 32768,
           let saved = try? JSONDecoder().decode(State.self, from: data) {
            initial = saved
        } else if let old = prefs.string(forKey: "mars.appearance"), ["light", "dark"].contains(old) {
            initial.overrides[Style.system.rawValue] = Palette(mode: old)
        }
        state = initial
    }
    var palette: Palette {
        get { state.overrides[state.style.rawValue] ?? state.style.defaults }
        set { state.overrides[state.style.rawValue] = newValue }
    }
    var scheme: ColorScheme? {
        palette.mode == "light" ? .light : (palette.mode == "dark" ? .dark : nil)
    }
    static func luminance(_ rgb: UInt32) -> Double {
        func linear(_ shift: Int) -> Double {
            let component = Double((rgb >> shift) & 255) / 255
            return component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
        }
        return linear(16) * 0.2126 + linear(8) * 0.7152 + linear(0) * 0.0722
    }
    func surface(_ value: UInt32, light: UInt32, dark: UInt32) -> Color {
        let level = Self.luminance(value)
        return DesignTokens.adaptive(light: level >= 0.70 ? value : light, dark: level <= 0.05 ? value : dark)
    }
    var main: Color { surface(palette.main, light: 0xFCFBFA, dark: 0x141313) }
    var sidebar: Color { surface(palette.sidebar, light: 0xF5F3F2, dark: 0x191819) }
    var composer: Color { surface(palette.composer, light: 0xF2F0F1, dark: 0x222124) }
    var accent: Color {
        let value = palette.accent, level = Self.luminance(value)
        return DesignTokens.adaptive(light: level < 0.20 ? value : 0xA43655, dark: level > 0.26 ? value : 0xFA8DA2)
    }
    var text: Color { Color.primary.opacity(min(1, max(0.82, palette.contrast))) }
    var spacing: CGFloat { min(1.25, max(0.8, palette.density)) }
    func background(welcome: Bool) -> some View {
        let rgb = palette.glow
        let glow = DesignTokens.adaptive(light: rgb, dark: rgb)
        let amount = min(0.16, max(0, palette.intensity)) * (welcome ? 1 : 0.45)
        return main.overlay(RadialGradient(colors: [glow.opacity(amount), .clear],
                                           center: UnitPoint(x: 0.52, y: 0.34), startRadius: 0, endRadius: 530))
            .ignoresSafeArea().allowsHitTesting(false)
    }
}

struct ThemeEditor: View {
    @ObservedObject private var theme = MarsTheme.shared
    private func color(_ key: WritableKeyPath<MarsTheme.Palette, UInt32>) -> Binding<Color> {
        Binding(get: {
            let rgb = theme.palette[keyPath: key]
            return DesignTokens.adaptive(light: rgb, dark: rgb)
        }, set: { value in
            guard let rgb = NSColor(value).usingColorSpace(.sRGB) else { return }
            func byte(_ component: CGFloat) -> UInt32 { UInt32(min(255, max(0, (component * 255).rounded()))) }
            let red = byte(rgb.redComponent) << 16
            theme.palette[keyPath: key] = red | byte(rgb.greenComponent) << 8 | byte(rgb.blueComponent)
        })
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Theme", selection: $theme.state.style) {
                ForEach(MarsTheme.Style.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            Picker("Appearance", selection: $theme.palette.mode) {
                Text("System").tag("system")
                Text("Light").tag("light")
                Text("Dark").tag("dark")
            }.pickerStyle(.segmented)
            HStack {
                ColorPicker("Accent", selection: color(\.accent), supportsOpacity: false)
                ColorPicker("Glow", selection: color(\.glow), supportsOpacity: false)
            }
            HStack {
                ColorPicker("Background", selection: color(\.main), supportsOpacity: false)
                ColorPicker("Sidebar", selection: color(\.sidebar), supportsOpacity: false)
                ColorPicker("Composer", selection: color(\.composer), supportsOpacity: false)
            }
            Text("Surfaces outside the readable range use a safe light or dark fallback.")
                .font(.caption).foregroundColor(.secondary)
            Slider(value: $theme.palette.intensity, in: 0...0.16) { Text("Ambient glow") }
            Slider(value: $theme.palette.contrast, in: 0.82...1) { Text("Text contrast") }
            Slider(value: $theme.palette.density, in: 0.8...1.25) { Text("Interface spacing") }
            HStack {
                theme.sidebar.frame(width: 70)
                Text("Mars").foregroundColor(theme.text).padding(10 * theme.spacing)
                    .background(theme.composer, in: RoundedRectangle(cornerRadius: 10))
                Spacer()
            }.frame(height: 64).background(theme.background(welcome: true))
                .clipShape(RoundedRectangle(cornerRadius: 10))
            Button("Reset this theme") { theme.state.overrides.removeValue(forKey: theme.state.style.rawValue) }
        }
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
    static let prose = Font.system(size: 15)
    static let mono = Font.system(size: 12, design: .monospaced)
    static let heading = Font.system(size: 20, weight: .semibold)
    static let display = Font.system(size: 36, weight: .medium)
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
    var compact = false
    var action: () -> Void
    @ViewState private var hovering = false
    var body: some View {
        Button(action: action) {
            if compact {
                Image(systemName: symbol)
                    .font(.system(size: 16))
                    .foregroundColor(DesignTokens.primaryText.opacity(selected ? 1 : 0.8))
                    .frame(maxWidth: .infinity)
                    .frame(height: DesignTokens.rowHeight)
                    .background(selected ? DesignTokens.selected : (hovering ? DesignTokens.hover : Color.clear),
                                in: RoundedRectangle(cornerRadius: DesignTokens.rowRadius))
            } else {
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
        }
        .buttonStyle(.plain)
        .help(title)
        .onHover { hovering = $0 }
        .modifier(HoverMotion(hovering: hovering))
        .accessibilityLabel(title)
    }
}

struct ConversationRow<MenuContent: View>: View {
    let item: Runner.SessionItem
    let selected: Bool
    var running = false
    var compact = false
    var onSelect: () -> Void
    @ViewBuilder var menu: () -> MenuContent
    @ViewState private var hovering = false
    var body: some View {
        HStack(spacing: 2) {
        Button(action: onSelect) {
            HStack(spacing: 8) {
                if item.pinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 10))
                        .foregroundColor(DesignTokens.mutedText)
                }
                if compact {
                    Image(systemName: running ? "arrow.triangle.2.circlepath" : "bubble.left")
                        .font(.system(size: 13))
                } else {
                    Text(item.title.isEmpty ? item.id : item.title)
                        .font(.system(size: 13))
                        .foregroundColor(DesignTokens.primaryText)
                        .lineLimit(1)
                }
                Spacer()
                if running && !compact {
                    ProgressView().controlSize(.mini)
                }
            }
            .padding(.horizontal, compact ? 4 : 12)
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
        if !compact {
            Menu { menu() } label: { Image(systemName: "ellipsis").frame(width: 24, height: 24) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Actions for \(item.title)")
        }
        }
    }
}

struct ChatComposer<ToolsContent: View, Connection: View>: View {
    @ObservedObject private var theme = MarsTheme.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var text: String
    let isActive: Bool
    let canSend: Bool
    var focused: FocusState<Bool>.Binding
    var onSend: () -> Void
    var onStop: () -> Void
    var onAttach: () -> Void
    var onImage: () -> Void
    let selectedModel: String
    @Binding var showModels: Bool
    let verified: Bool
    @ViewBuilder var connection: () -> Connection
    @ViewBuilder var tools: () -> ToolsContent
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topLeading) {
                if text.isEmpty {
                    Text("Ask Mars anything...")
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
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: editorHeight)
                    .accessibilityLabel("Message")
                    .accessibilityIdentifier("mars.composer")
            }
            HStack(spacing: 12) {
                Button(action: onImage) {
                    Image(systemName: "photo").font(.system(size: 16, weight: .medium))
                        .frame(width: 32, height: 32).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isActive)
                .help("Add an image for a vision-capable model")
                .accessibilityLabel("Add image for model input")
                Button(action: onAttach) {
                    Image(systemName: "paperclip").font(.system(size: 16, weight: .medium))
                        .frame(width: 32, height: 32).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut("o", modifiers: [.command, .shift])
                .disabled(isActive)
                .help("Attach text, PDF text or image OCR")
                .accessibilityLabel("Attach a file for text review")
                Menu {
                    tools()
                } label: {
                    Image(systemName: "wrench.and.screwdriver").font(.system(size: 16, weight: .medium))
                }
                .menuStyle(.borderlessButton)
                .disabled(isActive)
                .help("Tools")
                .accessibilityLabel("Tools")
                .frame(width: 32, height: 32)
                Button { showModels = true } label: {
                    Image(systemName: verified ? "key.horizontal.fill" : "key.horizontal")
                        .font(.system(size: 16, weight: .medium))
                        .frame(width: 32, height: 32).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isActive)
                .help(selectedModel.isEmpty ? "Connect a provider" : selectedModel)
                .accessibilityLabel("Providers and models: \(selectedModel.isEmpty ? "Choose a model" : selectedModel)")
                .accessibilityIdentifier("mars.connection")
                .popover(isPresented: $showModels, arrowEdge: .top) { connection() }
                Spacer(minLength: 0)
                if isActive {
                    Button(action: onStop) {
                        Image(systemName: "stop.fill").font(.system(size: 16, weight: .bold))
                            .frame(width: 32, height: 32).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel("Stop generating")
                    .accessibilityIdentifier("mars.stop")
                    .help("Stop generating (Esc)")
                } else {
                    Button(action: onSend) {
                        Image(systemName: "arrow.up").font(.system(size: 16, weight: .semibold))
                            .frame(width: 32, height: 32)
                            .foregroundColor(canSend ? DesignTokens.onInk : DesignTokens.mutedText)
                            .background(canSend ? DesignTokens.ink : DesignTokens.hover, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!canSend)
                    .accessibilityLabel("Send message")
                    .accessibilityIdentifier("mars.send")
                    .help("Send message (⌘Return)")
                }
            }
        }
        .padding(14 * theme.spacing)
        .frame(maxWidth: DesignTokens.composerWidth)
        .background(theme.composer, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(alignment: .bottom) {
            Capsule().fill(theme.accent.opacity(focused.wrappedValue ? 0.65 : 0))
                .frame(width: 32, height: 2).padding(.bottom, 4)
        }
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
        GeometryReader { geometry in
            VStack(spacing: 12) {
                Spacer(minLength: 8)
                BrandMark(width: 48)
                Text("Welcome")
                    .font(.system(size: min(36, max(28, geometry.size.width * 0.045)), weight: .medium, design: .default))
                    .tracking(-0.8)
                    .foregroundStyle(Color.primary.opacity(0.85))
                    .multilineTextAlignment(.center).lineLimit(1).minimumScaleFactor(0.8)
                    .padding(.horizontal, 24)
                Spacer(minLength: 8)
                composer().padding(.bottom, 12)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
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
    @ViewState private var draft: String
    @ViewState private var pending: ReviewedChange?
    @ViewState private var status = ""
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
    @ViewState private var model = UserDefaults.standard.string(forKey: "lastModel").flatMap {
        ModelRoute.validModel($0) ? $0 : nil
    } ?? ""
    @ObservedObject private var theme = MarsTheme.shared
    @AppStorage("mars.follow") private var followDefault = true
    @AppStorage("mars.rememberModels") private var rememberModels = true
    @AppStorage("mars.favoriteModels") private var favorites = ""
    @SceneStorage("mars.section") private var section = "Chat"
    @SceneStorage("mars.project") private var project = "personal"
    @SceneStorage("mars.session") private var session = "first"
    @SceneStorage("mars.collapsed") private var collapsed = false
    @SceneStorage("mars.width") private var windowWidth = 0.0
    @ViewState private var dragStart: CGFloat?
    @ViewState private var liveWidth: CGFloat?
    @ViewState private var moveTarget: String?
    @ViewState private var moveProject = ""
    @ViewState private var reviewFiles = false
    @ViewState private var onboarding = false
    @AppStorage("sidebarWidth") private var storedSidebarWidth = 230.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @SceneStorage("mars.inspectorWidth") private var inspectorWidth = 420.0
    @ViewState private var inspectorStart: CGFloat?
    @ViewState private var compactSplit = false
    @ViewState private var showInspector = false
    @ViewState private var paletteIndex = 0
    @ViewState private var onboardingProvider = false
    @ViewState private var showPalette = false
    @ViewState private var commandSearch = ""
    @FocusState private var commandFocused: Bool
    @ViewState private var searchTerm = ""
    @FocusState private var searchFocused: Bool
    @FocusState private var composerFocused: Bool
    @ViewState private var followLatest = true
    @ViewState private var showArchived = false
    @ViewState private var showModelPopover = false
    @StateObject private var discovery = Runner()
    @StateObject private var authorization = RouterAuthorization()
    @StateObject private var assistant = Runner()
    @StateObject private var pluginRunner = Runner()
    @StateObject private var generator = Runner()
    @StateObject private var hubRunner = Runner()
    @StateObject private var downloadRunner = Runner()
    @ViewState private var marsianInput = ""
    @ViewState private var marsianInstructions = ""
    @ViewState private var showMarsianControls = false
    @ViewState private var showMarsianPermissions = false
    @AppStorage("marsian.model.everyday") private var marsianEveryday = ""
    @AppStorage("marsian.model.reasoning") private var marsianReasoning = ""
    @AppStorage("marsian.model.coding") private var marsianCoding = ""
    @AppStorage("marsian.model.vision") private var marsianVision = ""
    @AppStorage("marsian.model.background") private var marsianBackground = ""
    @AppStorage("marsian.queueOptIn.v1") private var marsianBackgroundOptIn = false
    @ViewState private var pluginPrompt = ""
    @ViewState private var pluginStage = ""
    @ViewState private var pluginReport = ""
    @ViewState private var pendingPluginManifest = ""
    @ViewState private var pendingPluginJSON = ""
    @ViewState private var installedPlugins: [PluginSummary] = []
    @ViewState private var pluginDetailID = ""
    @ViewState private var pluginRunText = ""
    @ViewState private var pluginRunResult = ""
    @ViewState private var pluginUpdatePrompt = ""
    @ViewState private var hubQuery = ""
    @ViewState private var hubResults: [HubSummary] = []
    @ViewState private var hubDetail: HubDetail?
    @ViewState private var hubCompatText = ""
    @ViewState private var hubPending = ""
    @ViewState private var modelTab = "Discover"
    @ViewState private var downloadProgress: [String: Double] = [:]
    @ViewState private var modelsRevision = 0
    @ViewState private var marsianReload = false
    @ViewState private var marsianMemoriesPending = false
    @ViewState private var marsianPrefsOpen = false
    @ViewState private var marsianMemoryOpen = true
    @ViewState private var marsianTasksOpen = true
    @ViewState private var confirmPluginInstall = false
    @ViewState private var confirmPluginRemove = false
    @ViewState private var pendingModelRemoval = ""
    @ViewState private var pendingPartialRemoval = ""
    @ViewState private var providerFilter = ""
    @ViewState private var connectionKey = ""
    @ViewState private var destination = ""
    @ViewState private var savedAddresses = Set<String>()
    @ViewState private var switching = false
    @ViewState private var replaceKey = false
    @ViewState private var manageConnection = false
    @ViewState private var pendingAccountModel: String?
    @ViewState private var modelIndex = 0
    @ViewState private var modelFilter = ""
    @FocusState private var modelFilterFocused: Bool
    @AppStorage("recentModels") private var recentModels = ""
    struct SectionItem { let name: String; let symbol: String }
    let sections = [
        SectionItem(name: "Marsian", symbol: "sparkles"),
        SectionItem(name: "Memory", symbol: "brain"),
        SectionItem(name: "Images", symbol: "photo.on.rectangle"),
        SectionItem(name: "New Projects", symbol: "folder.badge.plus"),
        SectionItem(name: "Plugins", symbol: "puzzlepiece.extension"),
        SectionItem(name: "Models", symbol: "cpu"),
    ]
    let legacySections = ["Local", "Research", "Tasks", "Code", "Downloads", "Settings"]
    @ViewState private var input = ""
    @ViewState private var field = ""
    @ViewState private var digest = ""
    @ViewState private var bytes = ""
    enum ChatMode: Hashable { case prompt, history, temporary }
    @ViewState private var mode: ChatMode = .prompt
    @ViewState private var agentMode = false
    @ViewState private var showAgentSettings = false
    @ViewState private var useInstructions = false
    @ViewState private var readOnlyAgent = true
    @ViewState private var agentSteps = 6
    @ViewState private var agentCalls = 12
    @ViewState private var sessionReadGrant = ""
    @ViewState private var restoring: Runner.Activity?
    @AppStorage("agentWorkspace") private var agentFolder = ""
    @AppStorage("mars.agent.localReadGrant") private var savedReadGrant = ""
    @ViewState private var confirmAttachment = false
    @ViewState private var confirmRemoval = false
    @ViewState private var projectEntry = ""
    @ViewState private var cancelTask: Int64?
    @ViewState private var taskScheduled = false
    @ViewState private var taskDate = Date()
    @ViewState private var taskPriority = 0
    @ViewState private var confirmForget = false
    @ViewState private var consent: Runner.CloudConsent?
    @ViewState private var folder = ""
    @ViewState private var localExecutable = ""
    @ViewState private var mlxPython = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".local/share/uv/tools/mlx-lm/bin/python").path
    @ViewState private var mlxFolder = ""
    @ViewState private var confirmMLX = false
    @ViewState private var requestMetal = false
    @ViewState private var confirmLocal = false
    @ViewState private var serverPort = ""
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
    @ViewState private var testVault: String?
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
        .foregroundColor(theme.text)
        .tint(theme.accent)
        .preferredColorScheme(theme.scheme)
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
            if !open { connectionKey = ""; providerFilter = "" }
            if open { savedAddresses = Set(Credentials.accountNames() ?? []) }
            if open && !discovery.active && !authorization.active {
                if !destination.isEmpty && !discovery.models.isEmpty && destination != provider { return }
                switching = model.isEmpty && local.contains(provider) && runner.models.isEmpty
                destination = provider
                discovery.slot = runner.slot
                discovery.clearCatalog()
                discovery.errorText = ""
                if !runner.models.isEmpty && (local.contains(provider) ||
                    runner.catalogAccount == ProviderAccount(provider, slot: runner.slot)) {
                    discovery.models = runner.models
                    discovery.modelInfo = runner.modelInfo
                    discovery.catalogAccount = runner.catalogAccount
                    discovery.catalogBinding = runner.catalogBinding
                } else if remote.contains(provider) { discovery.restoreModels(provider) }
            }
            if !open && section == "Chat" && !showPalette {
                DispatchQueue.main.async { composerFocused = true }
            }
        }
        .sheet(isPresented: $reviewFiles) { fileReview }
        .sheet(isPresented: $manageConnection) {
            VStack(alignment: .leading) {
                HStack {
                    Text("Providers & Accounts").font(DesignTokens.heading)
                    Spacer()
                    Button("Done") { manageConnection = false }.disabled(discovery.active)
                }
                ScrollView {
                    ProviderEditor(runner: discovery, provider: $destination, useModel: { id in
                        pickModel(id)
                        manageConnection = false
                    })
                    if destination == "openrouter" {
                        Link("Manage or revoke keys on OpenRouter",
                             destination: URL(string: "https://openrouter.ai/settings/keys")!)
                    }
                }
            }.padding(22).frame(width: 580, height: 460)
                .interactiveDismissDisabled(discovery.active)
        }
        .sheet(isPresented: $onboarding) { onboardingView }
        .alert("Move to an existing project", isPresented: Binding(
            get: { moveTarget != nil }, set: { if !$0 { moveTarget = nil } })) {
            TextField("Destination project", text: $moveProject)
            Button("Cancel", role: .cancel) { moveTarget = nil }
            Button("Move") {
                if let target = moveTarget { runner.run(db + ["move", target, moveProject]) }
                moveTarget = nil
            }.disabled(moveProject.isEmpty || moveProject == project)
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
            if section == "Marsian" && !assistant.active { loadMarsian() }
        }
        .onChange(of: [provider, model, project, session, section]) { _ in
            runner.reasoningEffort = ""
            runner.clearAttachment()
            runner.usage = ""
            if mode == .history { mode = .prompt }
            consent = nil
        }
        .onChange(of: input) { _ in consent = nil }
        .onChange(of: runner.stagedImages) { _ in consent = nil }
        .onChange(of: runner.copies) { _ in consent = nil }
        .onChange(of: mode) { _ in
            if !runner.active { runner.clearAttachment() }
            consent = nil
            if !runner.active { runner.output = ""; runner.showResult = false }
        }
        .onChange(of: session) { _ in
            runner.clearAgent()
            sessionReadGrant = ""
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
        .background(ScheduleClock(database: marsianDB, enabled: marsianBackgroundOptIn && vaultExists).id(vault))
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
            if CommandLine.arguments.contains("--footprint") {
                RunnerCheck.mountedRunner = runner
                return
            }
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
        .onDisappear { runner.stop(); discovery.stop(); authorization.cancel() }
    }
    static let greeting = "Welcome"

    private var onboardingView: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                BrandMark(width: 48)
                Text(Self.greeting).font(.system(size: 28, weight: .medium, design: .default)).tracking(-0.4)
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
    func sidebar(width: CGFloat) -> some View {
        let compact = width < 120
        return VStack(alignment: .leading, spacing: 6 * theme.spacing) {
            if compact {
                BrandMark(width: 24).frame(maxWidth: .infinity).padding(.bottom, 4)
            } else {
                HStack(spacing: 8) {
                    BrandMark(width: 24)
                    Text("Mars").font(.system(size: 15, weight: .semibold)).foregroundColor(DesignTokens.primaryText)
                    Spacer()
                }
                .padding(.bottom, 4)
            }
            SidebarRow(title: "New Chat", symbol: "square.and.pencil", compact: compact) { newSession() }
            ForEach(sections, id: \.name) { item in
                SidebarRow(title: item.name, symbol: item.symbol, selected: section == item.name, compact: compact) {
                    section = item.name
                }
            }
            if compact {
                Button { commitWidth(230) } label: {
                    Image(systemName: "magnifyingglass").font(.system(size: 15)).frame(maxWidth: .infinity, minHeight: DesignTokens.rowHeight)
                }
                .buttonStyle(.plain).help("Search conversations").accessibilityLabel("Search conversations")
            } else {
                TextField("Search conversations", text: $searchTerm)
                    .font(.system(size: 13))
                    .focused($searchFocused)
                    .accessibilityLabel("Search conversations in the current project")
                    .onSubmit { runSearch() }
                HStack(spacing: 6) {
                    Text(project).font(.system(size: 12, weight: .medium)).lineLimit(1)
                    Spacer()
                    Menu("Switch") {
                        Section("Projects") {
                            ForEach(runner.projectIDs, id: \.self) { name in
                                Button(name) { project = name }
                            }
                        }
                        Button("List projects") { runner.run(db + ["projects"]) }
                        Button("New project…") { section = "New Projects" }
                    }.menuStyle(.borderlessButton).controlSize(.small)
                }
            }
            if let matches = runner.matches {
                if !compact {
                    HStack {
                        Text("\(matches.count) matches").font(.caption)
                        Spacer()
                        Button("Clear") { runner.matches = nil; searchTerm = "" }
                    }
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(matches) { hit in
                            Button {
                                runner.matches = nil
                                searchTerm = ""
                                selectSession(hit.label)
                            } label: {
                                if compact {
                                    Image(systemName: "doc.text.magnifyingglass")
                                } else {
                                    Text(hit.excerpt).lineLimit(3).multilineTextAlignment(.leading)
                                }
                            }.buttonStyle(.plain).help(hit.excerpt)
                        }
                    }
                }
            } else if vaultExists || !runner.sessions.isEmpty {
                conversationList(compact: compact)
            }
            Spacer()
            settingsAccess(compact: compact).padding(compact ? 2 : 6)
        }
        .padding(compact ? 4 : 8)
        .background(theme.sidebar.ignoresSafeArea())
    }
    static func width(_ requested: CGFloat, available: CGFloat) -> CGFloat {
        let preferred: CGFloat = requested == 0 ? 230 : min(max(requested, 60), 420)
        return min(max(preferred, 60), max(60, min(420, available - 360)))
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
                    sidebar(width: width).frame(width: width).disabled(runner.active)
                    Rectangle().fill(theme.sidebar)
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
                    .onTapGesture(count: 2) { commitWidth(230) }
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
            .onAppear {
                if windowWidth == 0 { collapsed = false }
                compactSplit = geometry.size.width < width + 812
            }
            .onChange(of: geometry.size.width < width + 812) { compact in
                compactSplit = compact
                if compact && showInspector { collapsed = true }
            }
        }
    }
    @ViewBuilder func settingsAccess(compact: Bool) -> some View {
        if compact {
            Button { section = "Settings" } label: {
                Image(systemName: "gearshape").font(.system(size: 16)).frame(maxWidth: .infinity, minHeight: DesignTokens.rowHeight)
            }
            .buttonStyle(.plain).help("Settings").accessibilityLabel("Settings")
        } else if #available(macOS 14.0, *) {
            SettingsLink { Label("Settings", systemImage: "gearshape").frame(maxWidth: .infinity, alignment: .leading) }
                .buttonStyle(.plain)
        } else {
            Button { section = "Settings" } label: {
                Label("Settings", systemImage: "gearshape").frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
        }
    }
    func conversationList(compact: Bool = false) -> some View {
        let pinned = runner.sessions.filter { $0.pinned && !$0.archived }
        let active = runner.sessions.filter { !$0.pinned && !$0.archived }
        let archived = runner.sessions.filter { $0.archived }
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 3) {
                if !pinned.isEmpty {
                    if !compact { Text("Pinned").font(.caption.weight(.semibold)).foregroundColor(.secondary) }
                    ForEach(pinned) { item in sessionRow(item, compact: compact) }
                }
                if !active.isEmpty {
                    if !compact { Text("Conversations").font(.caption.weight(.semibold)).foregroundColor(.secondary) }
                    ForEach(active) { item in sessionRow(item, compact: compact) }
                }
                if !compact && !archived.isEmpty {
                    DisclosureGroup("Archived", isExpanded: $showArchived) {
                        ForEach(archived) { item in sessionRow(item) }
                    }
                }
            }
        }
    }
    func sessionRow(_ item: Runner.SessionItem, compact: Bool = false) -> some View {
        ConversationRow(item: item, selected: session == item.id,
                        running: item.id == session && runner.active, compact: compact,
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
            Button("Move to project…") { moveProject = ""; moveTarget = item.id }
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
    @ViewState private var pendingRemovalSession = ""
    @ViewState private var renameTarget: String?
    @ViewState private var renameText = ""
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
                } else if section == "Marsian" {
                    marsianPage
                } else if section == "Plugins" {
                    pluginsPage
                } else if section == "Models" {
                    modelHubPage
                } else if section == "Settings" {
                    settingsPage
                } else {
                    workspacePage
                }
            }

        }
        .background(theme.background(welcome: (section == "Chat" && runner.timeline.isEmpty && !runner.active) || (section == "Marsian" && assistant.timeline.isEmpty)))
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
        if !modelID.isEmpty { showModelPopover = false }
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
                    if matches.isEmpty { Text("No matching models").font(.callout) }
                    ForEach(matches.indices, id: \.self) { i in
                        let id = matches[i]
                        Button { pickModel(id) } label: {
                            HStack {
                                Text(verbatim: id).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                if id == model && destination == provider && discovery.slot == runner.slot {
                                    Image(systemName: "checkmark")
                                }
                            }.padding(.horizontal, 8).frame(minHeight: 36).contentShape(Rectangle())
                                .background(i == modelIndex ? DesignTokens.selected : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                        }.buttonStyle(.plain).help(discovery.modelInfo[id]?.description ?? id).id(i)
                    }
                }
            }.onChange(of: modelIndex) { proxy.scrollTo($0) }
        }.frame(height: 170)
    }
    private func pickModel(_ id: String) {
        guard !runner.active, !discovery.active, discovery.models.contains(id),
              ModelRoute.validModel(id), local.contains(destination) || destination == "opencode" ||
              (discovery.catalogAccount != nil &&
               discovery.catalogAccount == ProviderAccount(destination, slot: discovery.slot))
        else { return }
        chooseAccount(destination, discovery.slot, modelID: id)
        runner.models = discovery.models
        runner.modelInfo = discovery.modelInfo
        runner.catalogAccount = discovery.catalogAccount
        runner.catalogBinding = discovery.catalogBinding
        ModelRoute.remember(destination, id, slot: discovery.slot)
    }
    private var savedDestination: Bool {
        guard let identity = ProviderAccount(destination, slot: discovery.slot) else { return false }
        return savedAddresses.contains(identity.address)
    }
    private func targetProvider(_ name: String) {
        guard !discovery.active && !authorization.active else { return }
        if !connectionKey.isEmpty && !CredentialKind.classify(connectionKey).permits(name) { connectionKey = "" }
        destination = name
        providerFilter = ""
        modelFilter = ""
        switching = false
        discovery.errorText = ""
        discovery.clearCatalog()
        let slots = ProviderAccount.savedSlots(name, in: savedAddresses)
        discovery.slot = name == provider ? runner.slot : slots.first ?? .primary
        if savedDestination && connectionKey.isEmpty { discovery.restoreModels(name) }
    }
    private func connect(_ key: String?) {
        guard !discovery.active, !runner.active else { return }
        let route = destination
        guard local.contains(route) || remote.contains(route) else { return }
        if route == "opencode" {
            if let key {
                guard CredentialKind.classify(key).permits(route),
                      let account = ProviderAccount(route, slot: discovery.slot),
                      account.replace(key) == errSecSuccess else {
                    discovery.errorText = "Could not save the Console key."
                    return
                }
                savedAddresses.insert(account.address)
            }
            connectionKey = ""
            discovery.run(["models", route, "public"])
            return
        }
        if let key {
            guard remote.contains(route), CredentialKind.classify(key).permits(route) else { return }
        }
        connectionKey = ""
        modelFilter = ""
        discovery.run(["models", route, "details"], cloud: remote.contains(route) ? route : nil, candidate: key)
    }
    private var providerChooser: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Search providers", text: $providerFilter)
                .onSubmit {
                    let names = (remote + local).filter {
                        ModelRoute.display($0).localizedCaseInsensitiveContains(providerFilter)
                    }
                    if names.count == 1 { targetProvider(names[0]) }
                }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach((remote + local).filter { providerFilter.isEmpty ||
                        ModelRoute.display($0).localizedCaseInsensitiveContains(providerFilter) }, id: \.self) { name in
                        Button { targetProvider(name) } label: {
                            HStack {
                                Text(verbatim: ModelRoute.display(name)).lineLimit(1)
                                Spacer()
                                if !ProviderAccount.savedSlots(name, in: savedAddresses).isEmpty {
                                    Image(systemName: "key.horizontal")
                                }
                            }.padding(6).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
            }.frame(height: 154)
        }
    }
    private var keyEntry: some View {
        VStack(alignment: .leading, spacing: 10) {
            SecureField(savedDestination ? "New API key (optional)" : "API key", text: $connectionKey)
                .onChange(of: connectionKey) { key in
                    guard !key.isEmpty else { return }
                    let kind = CredentialKind.classify(key)
                    if let hint = ModelRoute.hint(key), !kind.permits(destination) || switching {
                        targetProvider(hint)
                    } else if kind == .sharedGoogle { targetProvider("gemini") }
                }
            if !switching && remote.contains(destination) {
                if connectionKey.isEmpty && !savedDestination &&
                    ModelRoute.definitions.contains(where: { $0.id == destination && $0.pkce }) {
                    Button("Sign in with OpenRouter…") {
                        authorization.start { key in
                            guard destination == "openrouter" else { return }
                            connect(key)
                        }
                    }
                }
                Button("Connect to \(ModelRoute.display(destination))") {
                    if (savedDestination || destination == "opencode") && !connectionKey.isEmpty {
                        replaceKey = true
                    } else { connect(connectionKey.isEmpty ? nil : connectionKey) }
                }
                .disabled(connectionKey.isEmpty ? !savedDestination :
                          !CredentialKind.classify(connectionKey).permits(destination))
                .confirmationDialog(destination == "opencode"
                    ? "Save this unverified key and load the public Console catalog?"
                    : "Replace the saved key after discovery?", isPresented: $replaceKey, titleVisibility: .visible) {
                    Button("Save key") { connect(connectionKey) }
                }
            }
        }
    }
    var modelPopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            if authorization.active {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Waiting for OpenRouter…")
                    Button("Cancel") { authorization.cancel() }
                }
            } else if discovery.active {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Checking \(ModelRoute.display(destination))…")
                    Button("Cancel") { discovery.stop() }
                }
            } else {
                if switching || destination.isEmpty {
                    providerChooser
                    keyEntry
                } else {
                    HStack {
                        Text(verbatim: ModelRoute.display(destination)).font(.headline).lineLimit(1)
                        Spacer()
                        Button("Switch provider") { switching = true; connectionKey = ""; discovery.errorText = "" }
                    }
                    if !discovery.models.isEmpty {
                        if destination == "opencode" {
                            Text("Public catalog · access unverified").font(.caption).foregroundColor(.secondary)
                        }
                        modelContent(discovery.models.filter {
                            modelFilter.isEmpty || $0.localizedCaseInsensitiveContains(modelFilter)
                        })
                    } else if local.contains(destination) {
                        Button("Load local models") { connect(nil) }
                    } else { keyEntry }
                }
                if !discovery.errorText.isEmpty {
                    Text(discovery.errorText).font(.caption).foregroundColor(DesignTokens.error)
                }
                if !authorization.error.isEmpty { Text(authorization.error).font(.caption) }
                Button("Manage connection…") {
                    showModelPopover = false
                    manageConnection = true
                }.buttonStyle(.link)
            }
        }
        .padding(16).frame(width: 348)
        .onChange(of: discovery.models) { ids in
            if !ids.isEmpty { switching = false; modelFilterFocused = true }
        }
    }
    private func modelContent(_ matches: [String]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Search models", text: $modelFilter)
                .onChange(of: modelFilter) { _ in modelIndex = 0 }
                .onChange(of: provider) { _ in modelIndex = 0 }
                .onMoveCommand { direction in
                    if direction == .down { modelIndex = min(max(0, matches.count - 1), modelIndex + 1) }
                    if direction == .up { modelIndex = max(0, modelIndex - 1) }
                }
                .focused($modelFilterFocused)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    let match = matches.indices.contains(modelIndex) ? matches[modelIndex] : matches.first
                    if let match { pickModel(match) }
                }
            modelResults(matches)
            if destination == provider && !model.isEmpty { Text(verbatim: model).lineLimit(1).font(.caption) }
            HStack {
                favoriteControls
                Spacer()
                Button { connect(nil) } label: { Image(systemName: "arrow.clockwise") }.help("Refresh models")
            }
            let recents = (rememberModels ? recentModels : "").split(separator: ",").map(String.init)
            if !recents.isEmpty {
                Menu("Recent models") {
                    ForEach(recents.prefix(8), id: \.self) { entry in
                        if let choice = ModelRoute.selection(entry) {
                            Button(choice.model + " · " + choice.route + " · " + choice.slot.rawValue) {
                                chooseAccount(choice.route, choice.slot, modelID: choice.model)
                            }
                        }
                    }
                }
            }
        }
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
                LazyVStack(alignment: .leading, spacing: 14 * theme.spacing) {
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
                    Text("\(runner.copies.count) text copies · review before sending").font(.system(size: 12))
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
                    Text("\(runner.stagedImages.count) original files for native input")
                        .font(.system(size: 12))
                    if let first = runner.stagedImages.first {
                        Text(first.name + (runner.stagedImages.count > 1 ? " +\(runner.stagedImages.count - 1)" : ""))
                            .font(.system(size: 12)).foregroundColor(DesignTokens.mutedText)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                    Button("Clear originals") { runner.clearImages(); consent = nil }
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
                    if runner.errorText == VaultKey.unavailable {
                        Button("Authorize vault…") {
                            Task {
                                if await VaultKey.authorize() {
                                    runner.errorText = ""
                                    loadConversation()
                                }
                            }
                        }.disabled(runner.active)
                    } else if runner.providerFailure?.kind == "authentication" {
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
            if remote.contains(provider) && !input.isEmpty && ModelRoute.validModel(model) {
                HStack {
                    Spacer()
                    if consent == nil {
                        Button("Approve send to \(ModelRoute.display(provider)) · \(runner.slot.rawValue)") {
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
                         onSend: sendFromComposer, onStop: { runner.stop() },
                         onAttach: attachText, onImage: chooseImage,
                         selectedModel: model.isEmpty ? "" : ModelRoute.display(provider) + " · " + model,
                         showModels: $showModelPopover, verified: runner.verifiedSelection(provider, model),
                         connection: { modelPopover }, tools: { toolsMenuContent })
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
    // A remembered local read grant is scoped to one selected folder identity,
    // project, route and model. Never derive a grant from a server response.
    private var localReadScope: String {
        guard local.contains(provider), !agentFolder.isEmpty,
              let info = try? FileManager.default.attributesOfItem(atPath: agentFolder),
              let device = info[.systemNumber] as? NSNumber,
              let inode = info[.systemFileNumber] as? NSNumber,
              let encoded = try? JSONEncoder().encode([project, provider, model, agentFolder,
                                                       device.stringValue, inode.stringValue]) else { return "" }
        return encoded.base64EncodedString()
    }
    private var approvedLocalReads: Bool {
        let scope = localReadScope
        return !scope.isEmpty && (savedReadGrant == scope || sessionReadGrant == scope)
    }
    private func agentLimits(marsian: Bool = false) -> String {
        let review = marsian || !approvedLocalReads
        return #"{"steps":\#(agentSteps),"calls":\#(agentCalls),"readOnly":\#(readOnlyAgent),"reviewReads":\#(review)}"#
    }
    private var agentSafety: some View {
        HStack {
            Toggle("Read only", isOn: $readOnlyAgent).onChange(of: readOnlyAgent) { _ in consent = nil }
            Menu("Run limits · \(agentSteps) steps · \(agentCalls) calls") {
                Stepper("Model steps · \(agentSteps)", value: $agentSteps, in: 1...12)
                Stepper("Tool calls · \(agentCalls)", value: $agentCalls, in: 1...32)
            }.fixedSize()
                .onChange(of: agentSteps) { _ in consent = nil }
                .onChange(of: agentCalls) { _ in consent = nil }
            if local.contains(provider) {
                Menu(approvedLocalReads ? "Local reads allowed" : "Review each read") {
                    Text("Applies to this project, folder and local model. Allows read-only research children.")
                    Button("Allow for this session") { savedReadGrant = ""; sessionReadGrant = localReadScope }
                    Button("Remember for this folder") { sessionReadGrant = ""; savedReadGrant = localReadScope }
                    Button("Revoke local reads") { sessionReadGrant = ""; savedReadGrant = "" }
                }.fixedSize().disabled(agentFolder.isEmpty)
            } else {
                Text("Each read requires approval. Model steps can incur charges.").foregroundColor(.secondary)
            }
        }.disabled(runner.active).font(.system(size: 12)).frame(maxWidth: DesignTokens.composerWidth)
    }

    @ViewBuilder var agentPanel: some View {
        agentSafety
        HStack {
            Toggle("Include root AGENTS.md", isOn: $useInstructions)
                .disabled(agentFolder.isEmpty)
                .onChange(of: useInstructions) { _ in consent = nil }
                .onChange(of: agentFolder) { _ in useInstructions = false; sessionReadGrant = ""; consent = nil }
            Spacer()
            Button("MCP & permissions…") { showAgentSettings = true }
                .disabled(runner.active || !vaultExists)
                .sheet(isPresented: $showAgentSettings) { AgentSettingsView(runner: runner, database: db) }
            Button("Load latest run") {
                runner.run(["agent", db[1], project, session, provider, model, "latest"])
            }.disabled(runner.active || !vaultExists)
        }.font(.system(size: 12)).frame(maxWidth: DesignTokens.composerWidth)
        if let report = runner.agent {
            let summary = "\(report.state.capitalized) · step \(report.step)/\(report.stepLimit ?? 12) · \(report.activity.count) tools"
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
                Button("Clear") { agentFolder = ""; savedReadGrant = ""; sessionReadGrant = ""; consent = nil }.font(.system(size: 12))
            }
            Button("Off") { agentMode = false; consent = nil }.font(.system(size: 12))
        }
        .frame(maxWidth: DesignTokens.composerWidth, alignment: .leading)
    }
    func approvalPanel(_ report: Runner.AgentReport) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Approval needed · \(report.workspace) · step \(report.step)")
                .font(.system(size: 12, weight: .semibold)).textSelection(.enabled)
            Text("One call only. Tool results and decisions continue to \(report.provider) / \(report.model).")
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
        guard let report = runner.agent, report.workspace == agentFolder,
              report.provider == provider, report.model == model,
              report.reviewReads != false || approvedLocalReads else {
            runner.errorText = "Select the original workspace, model and read permissions or cancel this run."
            return false
        }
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
        let pdfAllowed = provider == "anthropic" && runner.modelInfo[model]?.pdf == true
        panel.allowedContentTypes = pdfAllowed ? [.png, .jpeg, .webP, .gif, .pdf] : [.png, .jpeg, .webP, .gif]
        panel.message = pdfAllowed ? "Send the original image or PDF. Use Attach for local OCR or text extraction." :
            "Send the original image. Use Attach for local OCR or PDF text extraction."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        consent = nil
        runner.stageImage(url, document: pdfAllowed && url.pathExtension.lowercased() == "pdf")
    }
    private func chooseAttachments() -> Bool {
        guard !runner.active else { return false }
        let panel = NSOpenPanel()
        panel.resolvesAliases = false
        panel.allowsMultipleSelection = true
        panel.message = ""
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
                if ["Tasks", "Research", "Memory", "New Projects"].contains(section) { projectControls }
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
                DisclosureGroup("Appearance") { ThemeEditor().padding(.vertical, 10) }
                HStack {
                    Text("Local server · 127.0.0.1")
                    TextField("Port", text: $serverPort)
                    Button("Load models") {
                        guard let route = ModelRoute.loopback(serverPort) else { return }
                        selectProvider(route)
                        runner.run(["models", route, "details"])
                    }.disabled(runner.active || ModelRoute.loopback(serverPort) == nil)
                }
                if local.contains(provider) {
                    ForEach(runner.models, id: \.self) { id in
                        Button(id) { model = id; section = "Chat" }
                    }
                }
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
                 "\(runner.stagedImages.count) originals staged for native input.")
                .font(.caption).foregroundColor(.secondary)
            Text(runner.attachment == nil ? "No attachment staged." : "Attachment staged — review before sending.")
                .font(.caption).foregroundColor(.secondary)
            Spacer()
        }
        .padding(12)
        .accessibilityLabel("Inspector")
    }
    private var commandNames: [String] {
        let all = sections.map { $0.name } + legacySections + ["New conversation", "Toggle sidebar", "Toggle inspector", "Find conversations", "Choose model", "Focus message"]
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
        case "New Chat": newSession()
        default:
            if sections.contains(where: { $0.name == command }) || legacySections.contains(command) { section = command }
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
    @ViewState private var queuedPrompt: String?
    @ViewState private var reloadScope = false
    @ViewState private var pendingSessions = false
    @ViewState private var pendingDraft = false
    @ViewState private var pendingTimeline = false
    @ViewState private var didAutoSelect = false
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
                                useInstructions ? "start-guided" : "start", agentFolder, agentLimits()] :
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
        panel.message = engine ? "Choose a trusted llama-cli or llama-completion executable" :
            "Choose one GGUF or 2–8 quantizations of the same trusted model. Mars prioritizes context, then precision."
        panel.directoryURL = engine ? nil : home
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let path = url.resolvingSymlinksInPath()
        if engine {
            guard ["llama-cli", "llama-completion"].contains(path.lastPathComponent), FileManager.default.isExecutableFile(atPath: path.path) else {
                runner.output = "Choose an executable named llama-cli or llama-completion."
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
        Text("Bonsai PTQ1_0 requires a compatible llama-completion build, CPU mode and a prompt of at most 432 UTF-8 bytes.").font(.caption)
        Text("Temporary text completion. Only run a trusted llama-cli or llama-completion. It runs with your account permissions. No history or cloud fallback.")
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
            Button("Choose llama.cpp executable…") { chooseLocal(engine: true) }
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
        case "Images":
            HStack {
                Button("Add image…") { chooseImage() }.disabled(runner.active && section != "Images")
                Button("Clear originals") { runner.clearImages() }.disabled(runner.stagedImages.isEmpty)
            }
            ForEach(runner.stagedImages, id: \.name) { image in
                Text(image.name).lineLimit(1)
            }
            if runner.stagedImages.isEmpty { Text("No originals staged. Use Attach for local OCR or PDF text extraction.").font(.caption).foregroundColor(.secondary) }
        case "Downloads":
            Text("Paste a direct HTTPS GGUF link above. Redirects are refused. The file is verified before use.")
            TextField("Expected SHA-256", text: $digest)
            TextField("Exact bytes", text: $bytes)
            Button("Download and verify") { runner.run(["download",home.path,digest,bytes],input: input) }
                .disabled(!input.hasPrefix("https://") || digest.utf8.count != 64 || !digest.allSatisfy { $0.isHexDigit } || (UInt64(bytes) ?? 0) == 0)
        default: EmptyView()
        }
    }
    // MARK: - Marsian

    var marsianDB: [String] { ["db", vault, "marsian"] }

    func loadMarsian() {
        guard vaultExists, !assistant.active else { return }
        marsianMemoriesPending = true
        assistant.run(marsianDB + ["timeline", "marsian-main", String(Int64.max)])
    }

    func marsianRoute() -> (route: String, model: String, slot: ProviderAccount.Slot) {
        let preference = agentMode && !marsianCoding.isEmpty ? marsianCoding : marsianEveryday
        if !preference.isEmpty, let selected = ModelRoute.selection(preference) {
            return selected
        }
        return (provider, model, runner.slot)
    }

    func sendMarsian() {
        guard !assistant.active, vaultExists,
              !marsianInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let (route, mid, slot) = marsianRoute()
        guard ModelRoute.validModel(mid), local.contains(route) || remote.contains(route) else {
            assistant.errorText = "Choose a model in Chat, or set a Marsian model preference in Marsian controls."
            return
        }
        var consent: Runner.CloudConsent?
        if remote.contains(route) {
            guard let account = ProviderAccount(route, slot: slot),
                  let approval = Runner.CloudConsent(account) else {
                assistant.errorText = "Save a key for this account first."
                return
            }
            consent = approval
        }
        assistant.slot = slot
        marsianReload = true
        if agentMode {
            if remote.contains(route) { assistant.restoreModels(route) }
            else if route == provider { assistant.modelInfo = runner.modelInfo }
            guard Runner.supportsAgent(assistant.modelInfo[mid]) else {
                marsianReload = false
                assistant.errorText = "This model does not advertise agent tools. Turn off Agent mode in Marsian controls."
                return
            }
            guard !agentFolder.isEmpty else {
                marsianReload = false
                assistant.errorText = "Choose an agent workspace folder in Chat agent settings first."
                return
            }
            assistant.sendChat(["agent", vault, "marsian", "marsian-main", route, mid,
                                useInstructions ? "start-guided" : "start", agentFolder, agentLimits(marsian: true)],
                               prompt: marsianInput, cloud: remote.contains(route) ? route : nil,
                               approved: nil, consent: consent, images: [])
        } else {
            let prompt = marsianInstructions.isEmpty
                ? marsianInput : marsianInstructions + "\n\n" + marsianInput
            assistant.sendChat(["chat", vault, "marsian", "marsian-main", route, mid],
                               prompt: prompt, cloud: remote.contains(route) ? route : nil,
                               approved: nil, consent: consent, images: [])
        }
        if assistant.active { marsianInput = "" }
    }

    private func marsianDecision(_ operation: String, call: String? = nil) {
        guard let report = assistant.agent, !assistant.active else { return }
        let request = ["agent", vault, "marsian", "marsian-main", report.provider, report.model,
                       operation, report.run] + (call.map { [$0] } ?? [])
        if operation == "cancel" { assistant.run(request); return }
        let route = marsianRoute()
        guard report.workspace == agentFolder, report.provider == route.route,
              report.model == route.model, report.reviewReads == true else {
            assistant.errorText = "Choose the original model and workspace or cancel the run."
            return
        }
        assistant.slot = route.slot
        let cloud = remote.contains(route.route) ? route.route : nil
        let approval = cloud.flatMap { ProviderAccount($0, slot: route.slot) }.flatMap { Runner.CloudConsent($0) }
        guard cloud == nil || approval != nil else {
            assistant.errorText = "Authorize the original provider account to continue."
            return
        }
        marsianReload = true
        assistant.run(request, cloud: cloud, consent: approval)
    }
    @ViewBuilder private var marsianApprovals: some View {
        if let report = assistant.agent, ["running", "awaiting_approval"].contains(report.state) {
            VStack(alignment: .leading) {
                Text("\(report.workspace) · Results continue to \(report.provider) / \(report.model)").font(.caption)
                ScrollView {
                    ForEach(report.pending) { pending in
                        Text(pending.name).bold()
                        Text(verbatim: pending.diff).font(DesignTokens.mono).textSelection(.enabled)
                        HStack {
                            Button("Approve once") { marsianDecision("approve", call: pending.call_id) }
                            Button("Deny") { marsianDecision("deny", call: pending.call_id) }
                        }
                    }
                }.frame(maxHeight: report.pending.isEmpty ? 0 : 180)
                HStack {
                    if report.pending.isEmpty { Button("Resume") { marsianDecision("resume") } }
                    Button("Cancel run") { marsianDecision("cancel") }
                }
            }.padding(8).disabled(assistant.active)
        }
    }
    var marsianComposer: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextEditor(text: $marsianInput)
                .font(DesignTokens.prose).scrollContentBackground(.hidden).background(Color.clear)
                .frame(height: 54).accessibilityLabel("Message Marsian")
            if assistant.active {
                Button { assistant.stop() } label: {
                    Image(systemName: "stop.fill").font(.system(size: 15, weight: .bold))
                        .frame(width: 32, height: 32).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("Stop")
            } else {
                Button { sendMarsian() } label: {
                    Image(systemName: "arrow.up").font(.system(size: 16, weight: .semibold))
                        .frame(width: 32, height: 32)
                        .foregroundColor(DesignTokens.onInk)
                        .background(DesignTokens.ink, in: Circle())
                }.buttonStyle(.plain)
                .disabled(marsianInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .keyboardShortcut(.return, modifiers: .command)
                .accessibilityLabel("Send to Marsian").help("Send message (⌘Return)")
            }
        }
        .padding(14 * theme.spacing).frame(maxWidth: DesignTokens.composerWidth)
        .background(theme.composer, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    var marsianPage: some View {
        VStack(spacing: 0) {
            WorkspaceToolbar {
                Button { toggleSidebar() } label: { Image(systemName: "sidebar.left") }
                    .buttonStyle(.plain).accessibilityLabel("Toggle sidebar")
                Text("Marsian").font(.system(size: 15, weight: .semibold)).lineLimit(1)
                Spacer()
                Menu {
                    Button("Controls, memory and tasks…") { showMarsianControls = true }
                    Button("Permissions…") { showMarsianPermissions = true }
                    Button("Load latest agent run") {
                        let current = marsianRoute()
                        assistant.run(["agent", vault, "marsian", "marsian-main", current.route, current.model, "latest"])
                    }.disabled(assistant.active)
                    Toggle("Agent mode", isOn: $agentMode)
                } label: { Image(systemName: "slider.horizontal.3") }
                .menuStyle(.borderlessButton).help("Marsian controls").accessibilityLabel("Marsian controls")
            } trailing: {
                if !assistant.usage.isEmpty {
                    Text(assistant.usage).font(.system(size: 12)).foregroundColor(DesignTokens.mutedText)
                }
                Button { toggleInspector() } label: { Image(systemName: "sidebar.right") }
                    .buttonStyle(.plain).help("Inspector").accessibilityLabel("Toggle inspector")
            }
            marsianApprovals
            if assistant.timeline.isEmpty && !assistant.active && assistant.output.isEmpty {
                VStack(spacing: 12) {
                    Spacer(minLength: 8)
                    Text("Marsian").font(.system(size: 34, weight: .medium, design: .default))
                        .tracking(-0.8).foregroundStyle(Color.primary.opacity(0.85))
                    Spacer(minLength: 8)
                    marsianComposer.padding(.bottom, 12)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14 * theme.spacing) {
                        ForEach(assistant.timeline) { message in messageView(message) }
                        if assistant.active || !assistant.output.isEmpty {
                            MessageContent(source: assistant.output).font(DesignTokens.prose)
                                .lineSpacing(4).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }.padding(16).frame(maxWidth: DesignTokens.readingColumn, alignment: .leading)
                        .frame(maxWidth: .infinity)
                }
                marsianComposer.padding(.bottom, 14)
            }
            if !assistant.errorText.isEmpty {
                HStack(spacing: 8) {
                    Text(assistant.errorText).font(.system(size: 12)).lineLimit(3)
                    Spacer()
                    Button { assistant.errorText = "" } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).accessibilityLabel("Dismiss error")
                }.padding(10)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                .frame(maxWidth: DesignTokens.composerWidth)
            }
        }
        .onAppear { if assistant.timeline.isEmpty { loadMarsian() } }
        .onChange(of: assistant.runSerial) { _ in
            if let instructions = assistant.preferences.first(where: { $0.id == "instructions" }) {
                marsianInstructions = instructions.value
            }
            guard !assistant.active else { return }
            if marsianMemoriesPending {
                marsianMemoriesPending = false
                assistant.run(marsianDB + ["memories"])
                return
            }
            guard marsianReload else { return }
            marsianReload = false
            loadMarsian()
        }
        .sheet(isPresented: $showMarsianControls) { marsianControls }
        .sheet(isPresented: $showMarsianPermissions) {
            AgentSettingsView(runner: assistant, database: marsianDB)
        }
    }

    var marsianControls: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Marsian controls").font(DesignTokens.heading)
                    Spacer()
                    Button("Done") { showMarsianControls = false }
                }
                Text("Personal instructions").font(.headline)
                TextEditor(text: $marsianInstructions).frame(height: 90)
                    .accessibilityLabel("Marsian personal instructions")
                HStack {
                    Button("Save instructions") {
                        assistant.run(marsianDB + ["remember", "instructions"], input: marsianInstructions)
                    }.disabled(assistant.active)
                    Button("Reload") { assistant.run(marsianDB + ["memories"]) }.disabled(assistant.active)
                }
                Text("Saved instructions are stored only in the encrypted Marsian project.").font(.caption).foregroundColor(.secondary)
                DisclosureGroup("Model preferences", isExpanded: $marsianPrefsOpen) {
                    marsianPrefRow("Everyday", value: $marsianEveryday)
                    marsianPrefRow("Reasoning", value: $marsianReasoning)
                    marsianPrefRow("Coding", value: $marsianCoding)
                    marsianPrefRow("Vision", value: $marsianVision)
                    marsianPrefRow("Background", value: $marsianBackground)
                    Text("Format: provider|model, optionally |Work. Empty follows the model selected in Chat. Marsian never switches providers silently; it uses only a saved preference or your current Chat selection.").font(.caption).foregroundColor(.secondary)
                }
                DisclosureGroup("Memory", isExpanded: $marsianMemoryOpen) {
                    if assistant.preferences.isEmpty {
                        Text("No Marsian memories.").font(.caption).foregroundColor(.secondary)
                    }
                    ForEach(assistant.preferences) { preference in
                        HStack(alignment: .top) {
                            VStack(alignment: .leading) {
                                Text(preference.id).font(.headline)
                                Text(verbatim: preference.value).textSelection(.enabled)
                                Text(preference.source).font(.caption).foregroundColor(.secondary)
                            }
                            Spacer()
                            Button("Forget", role: .destructive) {
                                assistant.run(marsianDB + ["forget", preference.id])
                            }.disabled(assistant.active)
                        }
                    }
                }
                DisclosureGroup("Tasks and schedules", isExpanded: $marsianTasksOpen) {
                    HStack {
                        Button("Refresh tasks") { assistant.run(marsianDB + ["tasks"]) }
                        Button("Claim for review") { assistant.run(marsianDB + ["claim"]) }
                    }.disabled(assistant.active)
                    ForEach(assistant.tasks) { task in
                        HStack {
                            Text("#\(task.id) · \(task.label)").font(.caption)
                            Text(verbatim: task.excerpt).lineLimit(2)
                            Spacer()
                            if task.label == "waiting" || task.label == "running" {
                                Button("Cancel") {
                                    assistant.run(marsianDB + ["finish", String(task.id), "cancelled"], input: "User cancelled")
                                }
                            }
                        }
                    }
                    Divider()
                    ScheduleManager(database: marsianDB, composer: $marsianInput, enabled: $marsianBackgroundOptIn)
                        .id(vault)
                    if !assistant.output.isEmpty {
                        Text(verbatim: assistant.output).font(.caption).textSelection(.enabled)
                    }
                }
                Toggle("Agent mode (permission-controlled tools)", isOn: $agentMode)
                if !agentFolder.isEmpty { Text(agentFolder).font(.caption).textSelection(.enabled).lineLimit(1) }
            }.padding(20)
        }
        .frame(width: 520, height: 560)
        .onAppear {
            assistant.run(marsianDB + ["memories"])
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                if !assistant.active { assistant.run(marsianDB + ["tasks"]) }
            }
        }
        .onChange(of: assistant.runSerial) { _ in
            if let instructions = assistant.preferences.first(where: { $0.id == "instructions" }) {
                marsianInstructions = instructions.value
            }
        }
    }

    func marsianPrefRow(_ label: String, value: Binding<String>) -> some View {
        HStack {
            Text(label).frame(width: 90, alignment: .leading)
            TextField("provider|model (empty follows Chat)", text: value).font(.system(size: 12))
            Button("Clear") { value.wrappedValue = "" }.disabled(value.wrappedValue.isEmpty)
        }
    }

    // MARK: - Plugin Studio

    var pluginsRoot: String { home.appendingPathComponent("plugins").path }
    var modelsDirectory: URL { home.appendingPathComponent("models") }

    func pluginFixture(for manifest: String) -> String {
        let input: [String: Any] = manifest.contains("count_files")
            ? ["root": home.path]
            : ["text": "# Title\nHello Mars plugin test.\nSecond line of text."]
        let data = try? JSONSerialization.data(withJSONObject: input)
        return data.map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    func refreshPlugins() {
        pendingPluginJSON = "list"
        pluginRunner.run(["plugin-list", pluginsRoot])
    }

    func generatePlugin(from request: String, existing: String? = nil) {
        guard !generator.active, !pluginRunner.active, ModelRoute.validModel(model) else {
            pluginStage = "Choose a model in Chat first."
            return
        }
        var consent: Runner.CloudConsent?
        if remote.contains(provider) {
            guard let account = ProviderAccount(provider, slot: runner.slot),
                  let approval = Runner.CloudConsent(account) else {
                pluginStage = "Save a provider key first."
                return
            }
            consent = approval
        }
        pluginStage = "Designing…"
        pluginReport = ""
        var prompt = """
        You design a declarative Mars plugin. Output ONLY one JSON object with no markdown and no commentary, matching exactly these fields:
        {"id":"kebab-id","name":"Name","description":"Short description","version":"1.0.0","author":"Mars","runtime":"declarative-1","entry":"main","min_mars":"0.1.0","permissions":["files.read"],"tools":[{"name":"tool_name","description":"What it does","steps":[{"op":"count_files","extensions":["rs"],"max_depth":3}]}],"limits":{"max_output_bytes":65536}}
        Allowed permissions: files.read, text.transform, docs.analyze. Allowed steps only:
        {"op":"count_files","extensions":["rs"],"max_depth":3}
        {"op":"transform_text","operation":"uppercase|lowercase|trim_lines|replace|reverse_lines","from":"x","to":"y"}
        {"op":"analyze_text","operation":"word_count|headings|first_lines|reading_stats","limit":100}
        Request: \(request)
        """
        if let existing {
            prompt += "\nThis is an update to an existing plugin. Produce the complete new manifest:\n\(existing)"
        }
        generator.run(["ask", provider, model], input: prompt,
                      cloud: remote.contains(provider) ? provider : nil, consent: consent)
    }

    func extractManifest(_ output: String) -> String? {
        guard let start = output.firstIndex(of: "{"), let end = output.lastIndex(of: "}"), start < end else {
            return nil
        }
        return String(output[start...end])
    }

    var pluginsPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Plugins").font(DesignTokens.heading)
                TextEditor(text: $pluginPrompt)
                    .font(DesignTokens.prose).scrollContentBackground(.hidden)
                    .frame(height: 72).accessibilityLabel("Describe what you want to build")
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(DesignTokens.border))
                HStack {
                    if generator.active || pluginStage.contains("…") {
                        ProgressView().controlSize(.small)
                    }
                    Text(pluginStage.isEmpty ? "Describe what you want to build..." : pluginStage)
                        .font(.caption).foregroundColor(.secondary)
                    Spacer()
                    Button("Create a plugin") {
                        generatePlugin(from: pluginPrompt)
                    }.buttonStyle(.borderedProminent).tint(theme.accent)
                    .disabled(generator.active || pluginRunner.active ||
                              pluginPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if !pluginReport.isEmpty {
                    Text(pluginReport).font(.caption).textSelection(.enabled)
                        .padding(10).background(DesignTokens.well, in: RoundedRectangle(cornerRadius: 8))
                }
                if !pendingPluginManifest.isEmpty {
                    HStack {
                        Button("Install plugin…") { confirmPluginInstall = true }
                            .disabled(pluginRunner.active || generator.active)
                        Button("Discard") {
                            pendingPluginManifest = ""
                            pluginStage = ""
                            pluginReport = ""
                        }
                    }
                    .confirmationDialog("Install this declarative plugin?",
                                        isPresented: $confirmPluginInstall, titleVisibility: .visible) {
                        Button("Install") {
                            pendingPluginJSON = "install"
                            pluginStage = "Installing…"
                            pluginRunner.run(["plugin-install", pluginsRoot], input: pendingPluginManifest)
                        }
                    } message: {
                        Text(pluginReport.isEmpty ? "The manifest will be validated again before installation." : pluginReport)
                    }
                }
                if !pluginRunner.errorText.isEmpty {
                    Text(pluginRunner.errorText).font(.caption).foregroundColor(DesignTokens.error).lineLimit(3)
                }
                Divider()
                HStack {
                    Text("Installed").font(.headline)
                    Spacer()
                    Button("Refresh") { refreshPlugins() }.disabled(pluginRunner.active)
                    Button("Import…") { importPlugin() }.disabled(pluginRunner.active)
                }
                if installedPlugins.isEmpty {
                    Text("No plugins installed.").foregroundColor(.secondary)
                }
                ForEach(installedPlugins) { plugin in
                    HStack(spacing: 10) {
                        Image(systemName: "puzzlepiece.extension").foregroundColor(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(plugin.name).lineLimit(1)
                            Text(plugin.description).font(.caption).foregroundColor(.secondary).lineLimit(2)
                        }
                        Spacer()
                        Toggle("", isOn: Binding(
                            get: { plugin.enabled },
                            set: { enabled in setPluginEnabled(plugin, enabled) }))
                            .labelsHidden().disabled(pluginRunner.active)
                            .accessibilityLabel("Enable \(plugin.name)")
                        Button("Configure") { pluginDetailID = plugin.id }
                    }.padding(8).obsidianPanel()
                }
            }.padding(20).frame(maxWidth: 760, alignment: .leading).frame(maxWidth: .infinity)
        }
        .onAppear { refreshPlugins() }
        .onChange(of: generator.runSerial) { _ in
            guard !generator.active else { return }
            guard let manifest = extractManifest(generator.output) else {
                pluginStage = generator.errorText.isEmpty ? "The model did not return a plugin manifest." :
                    "Generation failed: \(generator.errorText)"
                return
            }
            pendingPluginManifest = manifest
            pluginStage = "Validating…"
            pendingPluginJSON = "validate"
            pluginRunner.run(["plugin-validate"], input: manifest)
        }
        .onChange(of: pluginRunner.runSerial) { _ in
            guard !pluginRunner.active else { return }
            switch pendingPluginJSON {
            case "list":
                installedPlugins = (try? JSONDecoder().decode([PluginSummary].self,
                    from: Data(pluginRunner.output.utf8))) ?? []
            case "validate" where pluginRunner.errorText.isEmpty:
                pluginReport = pluginRunner.output
                pluginStage = "Testing…"
                pendingPluginJSON = "test"
                let fixture = pluginFixture(for: pendingPluginManifest)
                pluginRunner.run(["plugin-test"],
                                 input: pendingPluginManifest + "\n" + fixture)
            case "test" where pluginRunner.errorText.isEmpty:
                pluginStage = "Ready to install"
                pluginReport += "\nTest: " + pluginRunner.output
            case "install" where pluginRunner.errorText.isEmpty:
                pluginStage = "Installed"
                pendingPluginManifest = ""
                pluginReport = pluginRunner.output
                refreshPlugins()
            default:
                if !pluginRunner.errorText.isEmpty && !pendingPluginJSON.isEmpty {
                    pluginStage = "Failed"
                    pluginReport = pluginRunner.errorText
                } else if pendingPluginJSON == "run" {
                    pluginRunResult = pluginRunner.output
                } else if pendingPluginJSON == "action" {
                    pluginStage = pluginRunner.errorText.isEmpty ? "Done" : "Failed"
                    refreshPlugins()
                }
            }
            if pendingPluginJSON != "list" { pendingPluginJSON = "" }
        }
        .sheet(isPresented: Binding(get: { !pluginDetailID.isEmpty },
                                     set: { if !$0 { pluginDetailID = "" } })) {
            if let plugin = installedPlugins.first(where: { $0.id == pluginDetailID }) {
                pluginInspector(plugin)
            }
        }
    }

    func setPluginEnabled(_ plugin: PluginSummary, _ enabled: Bool) {
        pendingPluginJSON = "action"
        pluginRunner.run(["plugin-set", pluginsRoot, plugin.id, enabled ? "true" : "false"])
    }

    func pluginManifestText(for plugin: PluginSummary) -> String? {
        let dir = home.appendingPathComponent("plugins/\(plugin.id)/v\(plugin.installedVersion ?? 1)/manifest.json")
        return try? String(contentsOf: dir, encoding: .utf8)
    }

    func importPlugin() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url,
              let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        pendingPluginManifest = text
        pluginStage = "Validating…"
        pendingPluginJSON = "validate"
        pluginRunner.run(["plugin-validate"], input: text)
    }

    func pluginInspector(_ plugin: PluginSummary) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(plugin.name).font(DesignTokens.heading)
                    Spacer()
                    Button("Done") { pluginDetailID = "" }
                }
                Text(plugin.description).foregroundColor(.secondary)
                LabeledContent("Version", value: plugin.version)
                if let permissions = plugin.permissions, !permissions.isEmpty {
                    LabeledContent("Permissions", value: permissions.joined(separator: ", "))
                }
                if let tools = plugin.tools, !tools.isEmpty {
                    LabeledContent("Tools", value: tools.joined(separator: ", "))
                }
                if let checksum = plugin.checksum {
                    LabeledContent("Checksum", value: String(checksum.prefix(12)) + "…")
                }
                Divider()
                Text("Run a tool").font(.headline)
                TextEditor(text: $pluginRunText).frame(height: 70)
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(DesignTokens.border))
                Text("Text input. For file-counting tools, leave empty to scan the Mars data folder read-only.").font(.caption).foregroundColor(.secondary)
                HStack {
                    ForEach(plugin.tools ?? [], id: \.self) { tool in
                        Button("Run \(tool)") {
                            let input: [String: Any] = pluginRunText.isEmpty
                                ? ["root": home.path] : ["text": pluginRunText]
                            let data = (try? JSONSerialization.data(withJSONObject: input)) ?? Data("{}".utf8)
                            pendingPluginJSON = "run"
                            pluginRunResult = ""
                            pluginRunner.run(["plugin-run", pluginsRoot, plugin.id, tool],
                                             input: String(decoding: data, as: UTF8.self))
                        }.disabled(pluginRunner.active)
                    }
                }
                if !pluginRunResult.isEmpty {
                    Text(pluginRunResult).font(.caption).textSelection(.enabled)
                }
                Divider()
                Text("Update with a prompt").font(.headline)
                TextField("e.g. Make this plugin support Swift files as well", text: $pluginUpdatePrompt)
                Button("Propose update") {
                    generatePlugin(from: pluginUpdatePrompt, existing: pluginManifestText(for: plugin))
                }.disabled(generator.active || pluginUpdatePrompt.isEmpty)
                if !pluginStage.isEmpty { Text(pluginStage).font(.caption).foregroundColor(.secondary) }
                if !pluginReport.isEmpty {
                    Text(pluginReport).font(.caption).textSelection(.enabled)
                    if !pendingPluginManifest.isEmpty {
                        Button("Install proposed update…") { confirmPluginInstall = true }
                    }
                }
                Divider()
                HStack {
                    Button("Rollback") {
                        pendingPluginJSON = "action"
                        pluginRunner.run(["plugin-rollback", pluginsRoot, plugin.id])
                    }.disabled(pluginRunner.active)
                    Button("Export…") { exportPlugin(plugin) }
                    Button("Remove…", role: .destructive) { confirmPluginRemove = true }
                        .confirmationDialog("Remove \(plugin.name)?", isPresented: $confirmPluginRemove) {
                            Button("Remove plugin", role: .destructive) {
                                pendingPluginJSON = "action"
                                pluginRunner.run(["plugin-remove", pluginsRoot, plugin.id])
                                pluginDetailID = ""
                            }
                        }
                }
            }.padding(20)
        }.frame(width: 520, height: 580)
    }

    func exportPlugin(_ plugin: PluginSummary) {
        guard let text = pluginManifestText(for: plugin) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(plugin.id).json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }

    // MARK: - Model Hub

    var modelHubPage: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Models").font(DesignTokens.heading)
                Spacer()
                Picker("Section", selection: $modelTab) {
                    Text("Discover").tag("Discover")
                    Text("Installed").tag("Installed")
                    Text("Downloads").tag("Downloads")
                }.pickerStyle(.segmented).frame(width: 300)
            }
            if modelTab == "Discover" {
                discoverTab
            } else if modelTab == "Installed" {
                installedTab
            } else {
                downloadsTab
            }
        }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: hubRunner.runSerial) { _ in
            guard !hubRunner.active else { return }
            switch hubPending {
            case "search":
                hubResults = (try? JSONDecoder().decode([HubSummary].self,
                    from: Data(hubRunner.output.utf8))) ?? []
            case "detail":
                hubDetail = try? JSONDecoder().decode(HubDetail.self, from: Data(hubRunner.output.utf8))
            case "compat":
                hubCompatText = hubRunner.output
            default: break
            }
            hubPending = ""
        }
        .onChange(of: downloadRunner.runSerial) { _ in
            if !downloadRunner.active { modelsRevision += 1 }
        }
    }

    var discoverTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                TextField("Search Hugging Face models", text: $hubQuery)
                    .onSubmit { searchHub() }.accessibilityLabel("Search models")
                Button("Search") { searchHub() }.disabled(hubRunner.active)
                if hubRunner.active { ProgressView().controlSize(.small) }
            }
            if !hubRunner.errorText.isEmpty {
                Text(hubRunner.errorText).font(.caption).foregroundColor(DesignTokens.error)
            }
            HStack(alignment: .top, spacing: 16) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(hubResults) { model in
                            Button { loadHubModel(model.id) } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(model.id).lineLimit(1)
                                        Text(model.pipeline ?? "").font(.caption).foregroundColor(.secondary)
                                    }
                                    Spacer()
                                    if let downloads = model.downloads {
                                        Text("\(downloads.formatted()) downloads").font(.caption).foregroundColor(.secondary)
                                    }
                                }.padding(.horizontal, 10).frame(minHeight: 40)
                                .background(hubDetail?.id == model.id ? DesignTokens.selected : Color.clear,
                                            in: RoundedRectangle(cornerRadius: 8))
                                .contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                        if hubResults.isEmpty && !hubRunner.active {
                            Text("Search for a model to see published metadata.").foregroundColor(.secondary)
                        }
                    }
                }.frame(maxWidth: .infinity)
                if let detail = hubDetail {
                    HubDetailView(detail: detail, compatText: hubCompatText,
                                  busy: downloadRunner.active,
                                  onCompat: { file in checkCompat(file) },
                                  onDownload: { file in startDownload(file, detail: detail) })
                    .frame(width: 340)
                }
            }
        }
    }

    func searchHub() {
        hubPending = "search"
        hubRunner.run(["hub-search", hubQuery])
    }

    func loadHubModel(_ id: String) {
        hubPending = "detail"
        hubDetail = nil
        hubCompatText = ""
        hubRunner.run(["hub-model", id])
    }

    func checkCompat(_ file: HubFile) {
        guard let size = file.size else { return }
        let memory = ProcessInfo.processInfo.physicalMemory
        let available = (try? FileManager.default.attributesOfFileSystem(forPath: home.path))?[.systemFreeSize] as? NSNumber
        hubPending = "compat"
        hubRunner.run(["hub-compat", String(size), String(memory),
                       String(available?.uint64Value ?? 0), "4096"])
    }

    func startDownload(_ file: HubFile, detail: HubDetail) {
        guard let sha = file.sha256, let size = file.size, let repo = detail.id,
              !downloadRunner.active else { return }
        try? FileManager.default.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)
        let url = "https://huggingface.co/\(repo)/resolve/main/\(file.name)"
        let sidecar: [String: Any] = ["url": url, "sha256": sha, "size": size,
                                      "repo": repo, "file": file.name]
        if let data = try? JSONSerialization.data(withJSONObject: sidecar) {
            try? data.write(to: modelsDirectory.appendingPathComponent("\(sha).json"), options: .atomic)
        }
        downloadProgress[file.name] = 0
        downloadRunner.run(["download", modelsDirectory.path, sha, String(size)], input: url)
        Task { @MainActor in
            while downloadRunner.active {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                let partial = modelsDirectory.appendingPathComponent("\(sha).partial")
                if let attrs = try? FileManager.default.attributesOfItem(atPath: partial.path),
                   let bytes = attrs[.size] as? NSNumber {
                    downloadProgress[file.name] = min(1, Double(bytes.uint64Value) / Double(size))
                }
            }
        }
    }

    func resumeDownload(_ sha: String) {
        guard !downloadRunner.active,
              let data = try? Data(contentsOf: modelsDirectory.appendingPathComponent("\(sha).json")),
              let sidecar = try? JSONDecoder().decode(HubSidecar.self, from: data) else { return }
        downloadRunner.run(["download", modelsDirectory.path, sidecar.sha256,
                            String(sidecar.size)], input: sidecar.url)
    }

    func localModelPaths() -> [String] {
        var paths = Set<String>()
        if let entries = try? FileManager.default.contentsOfDirectory(atPath: modelsDirectory.path) {
            for entry in entries where entry.lowercased().hasSuffix(".gguf") {
                paths.insert(modelsDirectory.appendingPathComponent(entry).path)
            }
        }
        for path in hubRunner.catalog?.models ?? [] { paths.insert(path) }
        return paths.sorted()
    }

    var installedTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button("Scan folder…") { hubRunner.chooseModelFolder() }
                Button("Refresh") { modelsRevision += 1 }
                Spacer()
                if hubRunner.active { ProgressView().controlSize(.small) }
            }
            let _ = modelsRevision
            let paths = localModelPaths()
            if paths.isEmpty {
                Text("No local GGUF models found. Download one from Discover or scan a folder.").foregroundColor(.secondary)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(paths, id: \.self) { path in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text((path as NSString).lastPathComponent).lineLimit(1)
                                Text(path).font(.caption).foregroundColor(.secondary).lineLimit(1).truncationMode(.middle)
                            }
                            Spacer()
                            Button("Plan") {
                                hubPending = "installed"
                                hubRunner.run(["gguf-plan", path, String(ProcessInfo.processInfo.physicalMemory)])
                            }
                            Button("Use") {
                                runner.localModel = path
                                section = "Local"
                            }
                            if path.hasPrefix(modelsDirectory.path + "/") {
                                Button("Remove…", role: .destructive) { pendingModelRemoval = path }
                                    .confirmationDialog("Remove this downloaded model file?",
                                                        isPresented: Binding(get: { pendingModelRemoval == path },
                                                                             set: { _ in pendingModelRemoval = "" })) {
                                        Button("Remove file", role: .destructive) {
                                            try? FileManager.default.removeItem(atPath: path)
                                            modelsRevision += 1
                                        }
                                    }
                            }
                        }.padding(8).obsidianPanel()
                        if hubPending.isEmpty && !hubRunner.output.isEmpty && path == paths.first {
                            Text(hubRunner.output).font(.caption).textSelection(.enabled)
                        }
                    }
                }
            }
        }
        .onAppear { modelsRevision += 1 }
    }

    var downloadsTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button("Refresh") { modelsRevision += 1 }
                if downloadRunner.active {
                    Button("Pause") { downloadRunner.stop() }
                }
                Spacer()
                if downloadRunner.active { ProgressView().controlSize(.small) }
            }
            let _ = modelsRevision
            let entries = (try? FileManager.default.contentsOfDirectory(atPath: modelsDirectory.path)) ?? []
            let partials = entries.filter { $0.hasSuffix(".partial") }
            let completed = entries.filter { $0.lowercased().hasSuffix(".gguf") }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(partials, id: \.self) { name in
                        let sha = String(name.dropLast(".partial".count))
                        HStack {
                            Text(name).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            if let progress = downloadProgress[sha] {
                                Text("\(Int(progress * 100))%")
                            }
                            Button("Resume") { resumeDownload(sha) }.disabled(downloadRunner.active)
                            Button("Delete…", role: .destructive) {
                                pendingPartialRemoval = sha
                            }
                            .confirmationDialog("Delete this partial download?", isPresented: Binding(
                                get: { pendingPartialRemoval == sha }, set: { _ in pendingPartialRemoval = "" })) {
                                Button("Delete partial file", role: .destructive) {
                                    try? FileManager.default.removeItem(at: modelsDirectory.appendingPathComponent(name))
                                    try? FileManager.default.removeItem(at: modelsDirectory.appendingPathComponent("\(sha).json"))
                                    modelsRevision += 1
                                }
                            }
                        }.padding(8).obsidianPanel()
                    }
                    ForEach(completed, id: \.self) { name in
                        HStack {
                            Text(name).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Button("Use") {
                                runner.localModel = modelsDirectory.appendingPathComponent(name).path
                                section = "Local"
                            }
                        }.padding(8).obsidianPanel()
                    }
                    if partials.isEmpty && completed.isEmpty {
                        Text("No downloads yet.").foregroundColor(.secondary)
                    }
                }
            }
        }
        .onAppear { modelsRevision += 1 }
    }

}

struct PluginSummary: Decodable, Identifiable {
    let id, name, description, version: String
    let enabled: Bool
    let checksum: String?
    let permissions: [String]?
    let tools: [String]?
    let installedVersion: Int?
    enum CodingKeys: String, CodingKey {
        case id, name, description, version, enabled, checksum, permissions, tools
        case installedVersion = "installed_version"
    }
}

struct HubSummary: Decodable, Identifiable {
    let id: String
    let author: String?
    let downloads: Int64?
    let likes: Int64?
    let pipeline: String?
    let license: String?
}

struct HubFile: Decodable, Identifiable {
    let name: String
    let size: Int64?
    let sha256: String?
    let paramsB: Double?
    var id: String { name }
    enum CodingKeys: String, CodingKey { case name, size, sha256, paramsB = "params_b" }
}

struct HubDetail: Decodable {
    let id: String?
    let author: String?
    let pipeline: String?
    let license: String?
    let description: String?
    let paramsB: Double?
    let files: [HubFile]?
    enum CodingKeys: String, CodingKey {
        case id, author, pipeline, license, description, files
        case paramsB = "params_b"
    }
}

struct HubSidecar: Decodable {
    let url, sha256: String
    let size: Int64
}

struct HubDetailView: View {
    let detail: HubDetail
    let compatText: String
    let busy: Bool
    var onCompat: (HubFile) -> Void
    var onDownload: (HubFile) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(detail.id ?? "Unknown").font(.headline).lineLimit(2)
            LabeledContent("Publisher", value: detail.author ?? "Unknown")
            LabeledContent("License", value: detail.license ?? "Unknown")
            if let params = detail.paramsB {
                LabeledContent("Parameters", value: String(format: "%.1fB", params))
            }
            if let pipeline = detail.pipeline {
                LabeledContent("Pipeline", value: pipeline)
            }
            if !compatText.isEmpty {
                Text(compatText).font(.caption).textSelection(.enabled)
            }
            Divider()
            Text("GGUF files").font(.headline)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(detail.files ?? []) { file in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(file.name).lineLimit(1).truncationMode(.middle)
                                if let size = file.size {
                                    Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                                        .font(.caption).foregroundColor(.secondary)
                                }
                            }
                            Spacer()
                            Button("Compatibility") { onCompat(file) }.disabled(file.size == nil)
                            Button("Download") { onDownload(file) }
                                .disabled(busy || file.sha256 == nil)
                        }.padding(6)
                    }
                }
            }
        }.padding(12).obsidianPanel()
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
    init() {
        signal(SIGPIPE, SIG_IGN)
        #if !MARS_UI_TEST
        ModelRoute.cleanSelections(.standard)
        #endif
    }
    var body: some Scene {
        WindowGroup(id: "workspace") {
            if let folder = try? Self.directory() {
                Workspace(home: folder)
                    .onReceive(NotificationCenter.default.publisher(
                        for: NSApplication.didResignActiveNotification)) { _ in
                        VaultKey.lock()
                    }
                    .onReceive(NSWorkspace.shared.notificationCenter.publisher(
                        for: NSWorkspace.willSleepNotification)) { _ in
                        VaultKey.lock()
                    }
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
