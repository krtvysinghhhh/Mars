import AppKit
import Foundation
import SwiftUI
import Security
import LocalAuthentication
import Network
import CryptoKit

// Use the deployable SwiftUI property wrapper on all SDKs. On newer
// toolchains @State also names a build-time compiler plugin.
typealias ViewState<Value> = SwiftUI.State<Value>

enum KeyServices {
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

    /// Map Keychain failures to distinct, actionable states (never retried
    /// automatically; the caller surfaces one reconnect action).
    static func failureKind(_ status: OSStatus) -> String {
        switch status {
        case errSecItemNotFound: return "missing"
        case errSecInteractionNotAllowed: return "locked-or-denied"
        case errSecAuthFailed: return "auth-failed"
        case errSecUserCanceled: return "cancelled"
        case errSecParam: return "invalid-request"
        default: return "unavailable-\(status)"
        }
    }

    /// Sanitized diagnostics (never secret content). Shown in Settings > Diagnostics.
    static var secretReadCount = 0
    static var cacheHitCount = 0
    static var joinedRequestCount = 0
    static var lastStatus: OSStatus = errSecSuccess

    static func read(_ item: [String: Any], interactive: Bool = false) -> (OSStatus, Data?) {
        secretReadCount += 1
        var query = interactive ? item : quiet(item)
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        lastStatus = status
        return (status, result as? Data)
    }

    @MainActor static var pending: Task<(OSStatus, Data?), Never>?
    @MainActor static var pendingAccount: String?
    @MainActor static func authorizeWithStatus(_ item: [String: Any]) async -> (OSStatus, Data?) {
        #if MARS_RUNNER_TEST || MARS_UI_TEST
        return (errSecInteractionNotAllowed, nil)
        #else
        guard let service = item[kSecAttrService as String] as? String,
              let account = item[kSecAttrAccount as String] as? String else { return (errSecParam, nil) }
        let address = service + "|" + account
        if let pending {
            if pendingAccount == address {
                joinedRequestCount += 1
                return await pending.value
            }
            return (errSecInteractionNotAllowed, nil)
        }
        guard NSApp.isActive else { return (errSecInteractionNotAllowed, nil) }
        let request = Task.detached(priority: .userInitiated) { () -> (OSStatus, Data?) in
            read(item, interactive: true)
        }
        pendingAccount = address
        pending = request
        defer { pending = nil; pendingAccount = nil }
        return await request.value
        #endif
    }

    @MainActor static func authorize(_ item: [String: Any]) async -> Data? {
        let (status, raw) = await authorizeWithStatus(item)
        return status == errSecSuccess ? raw : nil
    }
}

enum Credentials {
    static func query(_ name: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: KeyServices.namespace + ".provider",
         kSecAttrAccount as String: name]
    }

    private static let namesLock = NSLock()
    private static var cachedNames: (values: [String], expires: Date)?

    // Ask for account identifiers only. Never enumerate credential values.
    static func accountNames() -> [String]? {
        #if MARS_RUNNER_TEST || MARS_UI_TEST
        return []
        #else
        namesLock.lock()
        if let entry = cachedNames, entry.expires > Date() {
            let values = entry.values
            namesLock.unlock()
            return values
        }
        namesLock.unlock()
        var request = query("")
        request.removeValue(forKey: kSecAttrAccount as String)
        request[kSecReturnAttributes as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        let status = SecItemCopyMatching(KeyServices.quiet(request) as CFDictionary, &result)
        if status == errSecItemNotFound {
            namesLock.lock(); cachedNames = ([], Date().addingTimeInterval(15)); namesLock.unlock()
            return []
        }
        guard status == errSecSuccess, let rows = result as? [[String:Any]] else { return nil }
        let names = rows.compactMap { $0[kSecAttrAccount as String] as? String }
        namesLock.lock(); cachedNames = (names, Date().addingTimeInterval(15)); namesLock.unlock()
        return names
        #endif
    }

    static func valid(_ key: String) -> Bool {
        (1...8192).contains(key.utf8.count) && key.utf8.allSatisfy { (33...126).contains($0) }
    }

    static func put(_ name: String, _ key: String) -> OSStatus {
        guard key.isEmpty || valid(key) else { return errSecParam }
        return store(name, Data(key.utf8))
    }

    // Bounded process-memory cache of credential contents. Secret material is
    // read from Keychain at most once per account until it is replaced or
    // explicitly invalidated; metadata/availability checks use accountNames().
    private static let cacheLock = NSLock()
    private static var cache: [String: Data] = [:]
    static func invalidate(_ name: String? = nil) {
        cacheLock.lock()
        if let name { cache.removeValue(forKey: name) } else { cache.removeAll() }
        cacheLock.unlock()
        namesLock.lock(); cachedNames = nil; namesLock.unlock()
    }
    static var cachedCount: Int { cacheLock.lock(); defer { cacheLock.unlock() }; return cache.count }

    static func store(_ name: String, _ payload: Data) -> OSStatus {
        #if MARS_RUNNER_TEST || MARS_UI_TEST
        return errSecInteractionNotAllowed
        #else
        if !payload.isEmpty {
            cacheLock.lock()
            let unchanged = cache[name] == payload
            cacheLock.unlock()
            if unchanged { return errSecSuccess }
        }
        defer {
            namesLock.lock(); cachedNames = nil; namesLock.unlock()
            if payload.isEmpty { invalidate(name) } else { cacheLock.lock(); cache[name] = payload; cacheLock.unlock() }
        }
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
        cacheLock.lock(); let hit = cache[name]; cacheLock.unlock()
        if let hit {
            KeyServices.cacheHitCount += 1
            return hit
        }
        let (status, data) = KeyServices.read(query(name))
        guard status == errSecSuccess, let data else { return nil }
        cacheLock.lock(); cache[name] = data; cacheLock.unlock()
        return data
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

    enum AuthState: String {
        case uninitialized = "Uninitialized"
        case loading = "Loading"
        case available = "Available"
        case locked = "Locked"
        case authorizationRequired = "Authorization required"
        case authorizationDenied = "Authorization denied"
        case temporarilyUnavailable = "Temporarily unavailable"
    }

    @MainActor static private(set) var authState: AuthState = .uninitialized
    @MainActor private static var cached: Data?
    @MainActor private static var expiry: Task<Void, Never>?
    @MainActor private static var sleepObserverInstalled = false

    @MainActor private static func installSleepObserverIfNeeded() {
        #if !MARS_RUNNER_TEST && !MARS_UI_TEST && !MARS_KEYCHAIN_TEST
        guard !sleepObserverInstalled else { return }
        sleepObserverInstalled = true
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification] {
            nc.addObserver(forName: name, object: nil, queue: .main) { _ in
                Task { @MainActor in VaultKey.lock() }
            }
        }
        #endif
    }

    @MainActor static func lock() {
        expiry?.cancel()
        expiry = nil
        if var existing = cached {
            existing.resetBytes(in: 0..<existing.count)
        }
        cached = nil
        if authState == .available { authState = .locked }
    }

    @MainActor static func clearDenial() {
        if authState == .authorizationDenied { authState = .authorizationRequired }
    }

    /// Retain the authorized vault key for an active 30-minute sliding session
    /// window (cleared only on macOS sleep/screen lock, explicit lock, or termination —
    /// never on transient focus loss or OAuth browser transitions).
    @MainActor private static func remember(_ bytes: Data?) -> Data? {
        #if !MARS_KEYCHAIN_TEST
        if let bytes {
            installSleepObserverIfNeeded()
            cached = bytes
            authState = .available
            expiry?.cancel()
            expiry = Task {
                do { try await Task.sleep(nanoseconds: 1_800_000_000_000) } catch { return }
                lock()
            }
        }
        #endif
        return bytes
    }

    @MainActor static func authorize(userInitiated: Bool = true) async -> Bool {
        #if MARS_RUNNER_TEST || MARS_UI_TEST
        return false
        #else
        if cached != nil {
            KeyServices.cacheHitCount += 1
            authState = .available
            return true
        }
        if !userInitiated && authState == .authorizationDenied {
            return false
        }
        authState = .loading
        let (status, raw) = await KeyServices.authorizeWithStatus(item)
        if status == errSecSuccess, let normalized = raw.flatMap(normalize) {
            return remember(normalized) != nil
        }
        switch status {
        case errSecUserCanceled, errSecAuthFailed:
            authState = .authorizationDenied
        case errSecInteractionNotAllowed:
            authState = .authorizationRequired
        default:
            authState = .temporarilyUnavailable
        }
        return false
        #endif
    }

    @MainActor static func read(create: Bool) -> Data? {
        #if MARS_RUNNER_TEST || MARS_UI_TEST
        // Test builds never touch this Mac's Keychain.
        return Data(repeating: 35, count: 32)
        #else
        if let cached {
            KeyServices.cacheHitCount += 1
            return remember(cached)
        }
        if authState == .authorizationDenied || authState == .authorizationRequired { return nil }
        guard KeyServices.pending == nil else { return nil }
        let (status, value) = KeyServices.read(item)
        if status == errSecSuccess {
            return remember(value.flatMap(normalize))
        }
        switch status {
        case errSecInteractionNotAllowed:
            authState = .authorizationRequired
            return nil
        case errSecUserCanceled, errSecAuthFailed:
            authState = .authorizationDenied
            return nil
        case errSecItemNotFound:
            break
        default:
            authState = .temporarilyUnavailable
            return nil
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
        guard ModelRoute.isSupportedCloudRoute(provider) else { return nil }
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
        let category: String?
        let auth: String?
        let device_code: Bool?
        let requires_region: Bool?
        let requires_project: Bool?
        let requires_deployment: Bool?
        let requires_account_id: Bool?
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
    static func definition(for id: String) -> Definition? {
        let base = id.split(separator: "@", maxSplits: 1).first.map(String.init) ?? id
        return definitions.first { $0.id == base }
    }
    static func isSupportedCloudRoute(_ route: String) -> Bool {
        if cloud.contains(route) || gateway(route) == route { return true }
        for prefix in ["custom-responses:", "custom-claude:"] {
            if route.hasPrefix(prefix) {
                return gateway(String(route.dropFirst(prefix.count))) != nil
            }
        }
        if route.hasPrefix("custom-gemini:") {
            let base = String(route.dropFirst("custom-gemini:".count))
            return base.hasPrefix("https://") && base.hasSuffix("/v1beta") && !base.contains("..")
        }
        if let at = route.firstIndex(of: "@") {
            let base = String(route[..<at])
            let param = String(route[route.index(after: at)...])
            return cloud.contains(base) && !param.isEmpty && param.utf8.count <= 160
                && !param.contains("..")
                && param.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || "-_./".utf8.contains($0) }
        }
        return false
    }
    static func display(_ id: String) -> String {
        if let at = id.firstIndex(of: "@") {
            let base = String(id[..<at])
            let param = String(id[id.index(after: at)...])
            let name = definitions.first { $0.id == base }?.name ?? base
            return "\(name) · \(param)"
        }
        return definitions.first { $0.id == id }?.name ??
            ["local": "llama.cpp", "ollama": "Ollama", "lmstudio": "LM Studio", "vllm": "vLLM", "sglang": "SGLang"][id] ?? id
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
        if isSupportedCloudRoute(current) && !result.contains(current) {
            result.append(current)
        }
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
            && id.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || "-_.:/@".utf8.contains($0) }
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
    static func localPort(_ route: String) -> String? {
        if let port = ["local":"8080", "ollama":"11434", "lmstudio":"1234", "vllm":"8000", "sglang":"30000"][route] { return port }
        let port = String(route.dropFirst(6))
        return loopback(port) == route ? port : nil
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
        let local = ["local", "ollama", "lmstudio", "vllm", "sglang"].contains(route) ||
            (route.hasPrefix("local:") && loopback(String(route.dropFirst(6))) == route)
        guard local ? slot == .primary : ProviderAccount(route, slot: slot) != nil else { return nil }
        return (route, fields[1], slot)
    }
    // Legacy entries used a colon, which also occurs in ports and model tags.
    static func recent(_ entry: String) -> [String] {
        entry.split(separator: entry.contains("|") ? "|" : ":", maxSplits: 1).map(String.init)
    }
}
