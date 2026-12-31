import AppKit
import AuthenticationServices
import CryptoKit
import Foundation
import Security
import SwiftUI

// This is the explicitly configured Mars identity/share service, not a model
// provider. The unconfigured development bundle never contacts any service.
enum AccountService {
    static let providers = ["google", "github"]
    static let callbackScheme = "dev.mars.workspace.auth"
    static let callback = callbackScheme + "://callback/complete"
    static func origin(_ value: String?) -> URL? {
        guard let value, ModelRoute.gateway(value + "/v1") != nil,
              let url = URL(string: value), url.port == nil else { return nil }
        return url
    }
    static let configured = origin(Bundle.main.object(forInfoDictionaryKey: "MarsAccountOrigin") as? String)
    static func random() -> String? {
        var bytes = Data(count: 32)
        let status = bytes.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }
        guard status == errSecSuccess else { return nil }
        return bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    static func code(_ url: URL, state: String) -> String? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == callbackScheme, parts.host == "callback", parts.path == "/complete",
              parts.port == nil, parts.user == nil, parts.password == nil, parts.fragment == nil,
              let items = parts.queryItems, items.count == 2,
              items.filter({ $0.name == "state" }).count == 1,
              items.first(where: { $0.name == "state" })?.value == state,
              let code = items.first(where: { $0.name == "code" })?.value,
              opaque(code, min: 20, max: 256) else { return nil }
        return code
    }
    static func opaque(_ value: String, min: Int, max: Int) -> Bool {
        (min...max).contains(value.utf8.count) && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }
    enum Failure: Error { case unavailable, invalidResponse, keychain, signedOut }
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
    static func request(_ path: String, method: String, token: String? = nil, body: Data? = nil) async throws -> Data {
        guard let base = configured, path.hasPrefix("/v1/"), !path.contains(".."),
              let url = URL(string: base.absoluteString + path),
              url.host == base.host, url.scheme == "https" else { throw Failure.unavailable }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = path == "/v1/auth/providers" ? 90 : 15
        config.timeoutIntervalForResource = path == "/v1/auth/providers" ? 100 : 30
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCache = nil
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        if let body { request.httpBody = body; request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, response.url == url else { throw Failure.invalidResponse }
        if http.statusCode == 401 { throw Failure.signedOut }
        guard (200...299).contains(http.statusCode) else { throw Failure.invalidResponse }
        var result = Data()
        for try await byte in bytes {
            guard result.count < 65536 else { throw Failure.invalidResponse }
            result.append(byte)
        }
        return result
    }
    static func json(_ values: [String: String]) throws -> Data {
        try JSONEncoder().encode(values)
    }

    struct Session: Codable {
        let origin: String
        let token: String
        let provider: String
        let expires: TimeInterval
        func valid(for origin: URL, now: Date = Date()) -> Bool {
            self.origin == origin.absoluteString && AccountService.opaque(token, min: 32, max: 2048) &&
                AccountService.providers.contains(provider) && expires.isFinite &&
                expires > now.timeIntervalSince1970 && expires <= now.timeIntervalSince1970 + 90 * 86400
        }
    }
    // Distinct from all model provider and private-vault items. Sign-out writes
    // an inert marker rather than deleting or recreating a Keychain item.
    static func keychainItem(_ base: URL) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: KeyServices.namespace + ".identity",
         kSecAttrAccount as String: base.absoluteString,
         kSecAttrSynchronizable as String: false]
    }
    static func readSession(_ base: URL) -> Session? {
        #if MARS_RUNNER_TEST || MARS_UI_TEST || MARS_KEYCHAIN_TEST
        return nil
        #else
        guard let raw = KeyServices.read(keychainItem(base)).1, raw.count <= 8192,
              let value = try? JSONDecoder().decode(Session.self, from: raw), value.valid(for: base) else { return nil }
        return value
        #endif
    }
    static func writeSession(_ value: Session?, base: URL) -> Bool {
        #if MARS_RUNNER_TEST || MARS_UI_TEST || MARS_KEYCHAIN_TEST
        return false
        #else
        let data: Data
        if let value {
            guard value.valid(for: base), let encoded = try? JSONEncoder().encode(value) else { return false }
            data = encoded
        } else { data = Data("signed-out".utf8) }
        let item = keychainItem(base)
        let patch = [kSecValueData as String: data]
        let status = SecItemUpdate(KeyServices.quiet(item) as CFDictionary, patch as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        if value == nil { return true }
        var attrs = item.merging(patch) { _, new in new }
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(attrs as CFDictionary, nil) == errSecSuccess
        #endif
    }
}

@MainActor final class MarsAccount: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = MarsAccount()
    @Published private(set) var session: AccountService.Session?
    @Published private(set) var busy = false
    @Published private(set) var available = Set<String>()
    @Published private(set) var checking = false
    @Published private(set) var sharingEnabled = false
    var signingIn: Bool { attempt != nil }
    private var expiryTask: Task<Void, Never>?
    @Published var status = ""
    private var browser: ASWebAuthenticationSession?
    private var attempt: UUID?
    private var restored = false
    private let signedOutKey = "mars.identity.explicitlySignedOut.v1"
    var configured: Bool { AccountService.configured != nil }
    var token: String? {
        guard let base = AccountService.configured, let session, session.valid(for: base) else { return nil }
        return session.token
    }
    func restore() {
        guard !restored else { return }
        restored = true
        refresh()
    }
    private func activate(_ value: AccountService.Session) {
        expiryTask?.cancel()
        session = value
        let remaining = max(0, value.expires - Date().timeIntervalSince1970)
        expiryTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000)) }
            catch { return }
            self?.session = nil
            self?.status = "Session expired. Sign in again."
        }
    }
    func refresh() {
        guard !checking, !busy, let base = AccountService.configured else { return }
        checking = true
        status = ""
        Task {
            defer { checking = false }
            do {
                struct Providers: Decodable { let providers: [String]; let publicSharing: Bool? }
                struct Current: Decodable { let provider: String; let expires: TimeInterval }
                let data = try await AccountService.request("/v1/auth/providers", method: "GET")
                let capabilities = try JSONDecoder().decode(Providers.self, from: data)
                available = Set(capabilities.providers).intersection(AccountService.providers)
                sharingEnabled = capabilities.publicSharing == true
                if available.isEmpty { status = "No sign-in providers configured on this server." }
                guard !UserDefaults.standard.bool(forKey: signedOutKey),
                      let value = AccountService.readSession(base) else { return }
                let body = try await AccountService.request("/v1/auth/session", method: "GET", token: value.token)
                let current = try JSONDecoder().decode(Current.self, from: body)
                guard current.provider == value.provider, current.expires == value.expires,
                      value.valid(for: base) else { throw AccountService.Failure.signedOut }
                activate(value)
            } catch AccountService.Failure.signedOut {
                session = nil
                UserDefaults.standard.set(true, forKey: signedOutKey)
                status = "Session expired or revoked. Sign in again."
            } catch { status = "Could not reach the account service. Retry or continue locally." }
        }
    }
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        NSApp.keyWindow ?? NSApp.windows.first ?? ASPresentationAnchor()
    }
    func signIn(_ provider: String) {
        guard !busy, !checking, available.contains(provider), token == nil, let base = AccountService.configured,
              AccountService.providers.contains(provider),
              let state = AccountService.random(), let verifier = AccountService.random(),
              var url = URLComponents(url: base.appendingPathComponent("v1/auth/start"), resolvingAgainstBaseURL: false) else { return }
        url.queryItems = [.init(name: "provider", value: provider), .init(name: "state", value: state),
                          .init(name: "code_challenge", value: RouterAuthorization.challenge(verifier)),
                          .init(name: "code_challenge_method", value: "S256"),
                          .init(name: "redirect_uri", value: AccountService.callback)]
        guard let start = url.url else { return }
        session = nil
        let id = UUID()
        attempt = id; busy = true; status = ""
        let web = ASWebAuthenticationSession(url: start, callbackURLScheme: AccountService.callbackScheme) { [weak self] callback, error in
            Task { @MainActor in
                guard let self, self.attempt == id else { return }
                self.browser = nil
                guard error == nil, let callback, let code = AccountService.code(callback, state: state) else {
                    self.finish(id, "Sign-in cancelled or the callback could not be verified.")
                    return
                }
                do {
                    let body = try AccountService.json(["code": code, "code_verifier": verifier, "redirect_uri": AccountService.callback])
                    let data = try await AccountService.request("/v1/auth/exchange", method: "POST", body: body)
                    let value = try JSONDecoder().decode(AccountService.Session.self, from: data)
                    guard self.attempt == id, value.provider == provider, value.valid(for: base) else {
                        self.finish(id, "Sign-in response was invalid."); return
                    }
                    guard AccountService.writeSession(value, base: base) else {
                        self.finish(id, "Could not securely save this session in Keychain."); return
                    }
                    UserDefaults.standard.set(false, forKey: self.signedOutKey)
                    self.activate(value)
                    self.finish(id, "")
                } catch { self.finish(id, "Sign-in service unavailable. Try again.") }
            }
        }
        web.presentationContextProvider = self
        browser = web
        if !web.start() { browser = nil; finish(id, "Could not open secure browser sign-in.") }
    }
    private func finish(_ id: UUID, _ message: String) {
        guard attempt == id else { return }
        attempt = nil; busy = false; status = message
    }
    func cancel() {
        attempt = nil; browser?.cancel(); browser = nil; busy = false
    }
    func signOut() {
        guard !busy else { return }
        expiryTask?.cancel()
        let prior = token
        guard let base = AccountService.configured else { session = nil; return }
        UserDefaults.standard.set(true, forKey: signedOutKey)
        let cleared = AccountService.writeSession(nil, base: base)
        session = nil
        status = cleared ? "Signed out on this Mac." : "Signed out locally; Keychain could not be updated."
        if let prior {
            busy = true
            Task {
                defer { busy = false }
                do { _ = try await AccountService.request("/v1/auth/revoke", method: "POST", token: prior) }
                catch { status = "Signed out locally. Server revocation could not be confirmed." }
            }
        }
    }
}

struct AccountSignIn: View {
    @ObservedObject var account: MarsAccount
    var onLocal: (() -> Void)?
    var body: some View {
        VStack(spacing: 22) {
            Image(systemName: "person.crop.circle").font(.system(.largeTitle)).foregroundColor(DesignTokens.secondaryText)
            VStack(spacing: 8) {
                Text("Welcome to Mars").font(.largeTitle.weight(.semibold))
                Text("Sign in to your Mars account or continue on this Mac.")
                    .font(.body).foregroundColor(DesignTokens.secondaryText).multilineTextAlignment(.center)
            }
            VStack(spacing: 12) {
                ForEach(AccountService.providers, id: \.self) { provider in
                    Button { account.signIn(provider) } label: {
                        HStack {
                            Image(systemName: "person.crop.circle")
                            Spacer()
                            Text("Continue with " + (provider == "github" ? "GitHub" : provider.capitalized)).font(.body.weight(.medium))
                            Spacer()
                            Image(systemName: "arrow.up.right").font(.caption)
                        }.padding(12)
                        .background(DesignTokens.sidebar, in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(DesignTokens.border))
                    }.buttonStyle(.plain).disabled(!account.available.contains(provider) || account.busy || account.checking)
                }
                if account.checking { ProgressView("Checking sign-in options…").controlSize(.small) }
                else if account.busy { ProgressView().controlSize(.small) }
                if account.signingIn { Button("Cancel sign-in") { account.cancel() } }
                if account.configured && !account.checking && !account.busy && (!account.status.isEmpty || account.available.count < 2) {
                    Button("Refresh sign-in options") { account.refresh() }
                }
                if !account.configured {
                    Label("Cloud sign-in is unavailable because no Mars identity service is configured in this build. Your local profile works without signing in.", systemImage: "info.circle")
                        .font(.callout).foregroundColor(DesignTokens.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !account.status.isEmpty { Text(account.status).font(.callout).multilineTextAlignment(.center) }
            }.frame(maxWidth: 330)
            if let onLocal {
                Button("Continue on this Mac", action: onLocal).buttonStyle(.borderedProminent).disabled(account.busy)
                Text("Local chats and provider connections do not require an account.").font(.callout)
                    .foregroundColor(DesignTokens.secondaryText).multilineTextAlignment(.center)
            }
        }.padding(36).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct AccountSettings: View {
    @ObservedObject var account = MarsAccount.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Cloud Sign-In").font(.headline)
            if let session = account.session, account.token != nil {
                Label("Signed in with " + (session.provider == "github" ? "GitHub" : "Google"),
                      systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.medium))
                    .foregroundColor(DesignTokens.success)
                Text("This identity session is separate from your local vault and model provider API keys.")
                    .font(.callout).foregroundColor(DesignTokens.secondaryText)
                Button("Sign out", role: .destructive) { account.signOut() }.disabled(account.busy)
            } else {
                Text("Optional Google or GitHub sign-in for Mars identity features. Conversations, backups, and provider keys work independently on this Mac.")
                    .font(.callout).foregroundColor(DesignTokens.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    ForEach(AccountService.providers, id: \.self) { provider in
                        Button {
                            account.signIn(provider)
                        } label: {
                            Label("Continue with " + (provider == "github" ? "GitHub" : provider.capitalized),
                                  systemImage: "arrow.up.right.square")
                        }
                        .disabled(!account.available.contains(provider) || account.busy || account.checking)
                    }
                    if account.signingIn {
                        Button("Cancel sign-in") { account.cancel() }
                    } else if account.configured && !account.checking && !account.busy && (!account.status.isEmpty || account.available.count < 2) {
                        Button("Refresh options") { account.refresh() }
                    }
                }
                if account.checking {
                    ProgressView("Checking sign-in options…").controlSize(.small)
                } else if account.busy {
                    ProgressView().controlSize(.small)
                }
                if !account.configured {
                    Label("Cloud sign-in is disabled in this build because no MarsAccountOrigin HTTPS identity endpoint is configured. Your local profile above is active and complete.",
                          systemImage: "info.circle")
                        .font(.caption).foregroundColor(DesignTokens.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !account.status.isEmpty {
                    Text(account.status).font(.caption).foregroundColor(DesignTokens.secondaryText)
                }
            }
        }.onAppear { account.restore() }
    }
}

struct AccountGate<Content: View>: View {
    @ObservedObject var account = MarsAccount.shared
    @AppStorage("mars.identity.localWelcomeSeen.v1") private var localWelcomeSeen = false
    @ViewBuilder var content: () -> Content
    var body: some View {
        Group {
            if account.token != nil || localWelcomeSeen {
                content()
            } else {
                AccountSignIn(account: account, onLocal: { localWelcomeSeen = true })
                    .background(MarsTheme.shared.background(welcome: true))
                    .frame(minWidth: 920, minHeight: 620)
            }
        }.onAppear { account.restore() }
    }
}
