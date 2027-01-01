import AppKit
import Darwin
import Foundation
import SwiftUI
import Security
import CryptoKit

@MainActor
final class Runner: ObservableObject {
    @Published var vaultRevision = 0
    @Published private(set) var vaultIssue: String?
    static func isVaultFailure(_ detail: String) -> Bool {
        detail == VaultKey.unavailable || detail.hasPrefix("Private storage unavailable.")
    }
    func reportVaultIssue(_ detail: String) {
        vaultIssue = detail
        if Self.isVaultFailure(errorText) { errorText = "" }
    }
    func retryVault() {
        vaultIssue = nil
        if Self.isVaultFailure(errorText) { errorText = "" }
        if Self.isVaultFailure(output.trimmingCharacters(in: .whitespacesAndNewlines)) { output = "" }
    }
    @Published var output = ""
    /// Raw conversation snapshot from `db … account-export`, consumed by the
    /// local account backup UI instead of being shown in the transcript.
    var accountPayload: String?
    /// Pending local-account backup operation, owned by the runner so it
    /// survives Settings page switches that destroy the presenting view.
    var accountExportURL: URL?
    var accountExportChecksum = true
    var accountImportTemp: URL?
    var accountImportBackup: AccountBackup?
    @Published var codePreview: String?
    @Published private(set) var usageBuckets: [String:UsageBucket] = [:]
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
    @Published var attachedRepoRoots: [String] = []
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
    @Published private(set) var library: [LibraryEntry] = []
    private var scopeRevision = 0

    func resetScope() {
        preferences = []
        library = []
        codePreview = nil
        projectFile = nil
        projectExcerpt = nil
        pendingUserText = nil
        scopeRevision += 1
        usageBuckets = [:]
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
        uploadedFiles = []
        vaultIssue = nil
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
        let wake: Int64
        var deferred: Bool { wake == -1 || Double(wake) > Date().timeIntervalSince1970 }
        init(from decoder: Decoder) throws {
            var container = try decoder.unkeyedContainer()
            id = try container.decode(String.self)
            title = try container.decode(String.self)
            pinned = try container.decode(Bool.self)
            archived = try container.decode(Bool.self)
            messages = try container.decode(Int.self)
            wake = container.isAtEnd ? 0 : try container.decode(Int64.self)
        }
    }
    @Published private(set) var filterPreview: FilterPreview?
    @Published private(set) var filterResult: CommandSummary?
    func clearFilter() { filterPreview = nil; filterResult = nil; errorText = "" }
    @Published private(set) var locations: [DesktopFolder] = []
    @Published private(set) var openedLocation: DesktopFolder?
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
        let model_used: String?
        let key_index: Int?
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
            if let model_used, !model_used.isEmpty { parts.append("failover \(model_used)") }
            if let key_index, key_index > 0 { parts.append("backup key #\(key_index)") }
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
        var prompt_caching: Bool?
        var cost_input, cost_output, cost_cache_read, cost_cache_write: Double?
        var description: String {
            var labels = [String]()
            if let context { labels.append("Context \(context)") }
            if let input { labels.append("Input \(input)") }
            if let output { labels.append("Output \(output)") }
            if tools == true { labels.append("Tools") }
            if reasoning == true { labels.append("Reasoning") }
            if structured == true { labels.append("Structured output") }
            if prompt_caching == true { labels.append("Prompt cache") }
            if image == true { labels.append("Image") }
            if file == true { labels.append("File") }
            if pdf == true { labels.append("PDF") }
            if streaming == false { labels.append("No streaming") }
            if audio_input == true || audio_output == true { labels.append("Audio advertised") }
            if let cost_input, let cost_output, cost_input > 0 || cost_output > 0 {
                labels.append(String(format: "$%.2f / $%.2f per 1M", cost_input, cost_output))
            }
            return labels.isEmpty ? "Capabilities unknown" : labels.joined(separator: " · ")
        }
        /// Compact limits object for the backend's `--limits=` option. Absent
        /// fields stay unknown; no capability is inferred from a name.
        var limitsJSON: String? { limits(manualTools: false) }
        func limits(manualTools: Bool) -> String? {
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
            else if manualTools { object["tools"] = true }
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
    @Published var catalogRoute: String?
    func canUseCatalog(_ route: String) -> Bool {
        guard route == catalogRoute else { return false }
        if ModelRoute.localPort(route) != nil || route == "opencode" { return true }
        guard let selected = ProviderAccount(route, slot: slot) else { return false }
        return selected == catalogAccount
    }
    @Published var catalogAccount: ProviderAccount?
    var catalogBinding: Data?
    @Published private var lastStream: String?
    func verifiedSelection(_ route: String, _ id: String) -> Bool {
        !id.isEmpty && lastStream == ModelRoute.entry(route, id, slot)
    }
    struct ConnectedCatalog: Identifiable {
        let route: String
        let slot: ProviderAccount.Slot
        let models: [String]
        let status: String
        var id: String { route + "|" + slot.rawValue }
    }
    // A local catalog is discovered from a loopback server in this process.
    // Do not treat manual IDs or recents as evidence of a connection.
    private static var localCatalogs: [String: [String: ModelInfo]] = [:]
    static var knownLocalRoutes: [String] {
        let stored = UserDefaults.standard.stringArray(forKey: "mars.connectedLocalRoutes.v1") ?? []
        return Array(stored.filter { ModelRoute.localPort($0) != nil }.prefix(12))
    }
    private static func rememberLocalRoute(_ route: String) {
        #if !MARS_RUNNER_TEST && !MARS_UI_TEST
        let routes = [route] + knownLocalRoutes.filter { $0 != route }
        UserDefaults.standard.set(Array(routes.prefix(12)), forKey: "mars.connectedLocalRoutes.v1")
        #endif
    }
    private static var cloudCatalogs: [ProviderAccount: Snapshot] = [:]
    private static func knownSnapshot(_ account: ProviderAccount) -> Snapshot? {
        if let snapshot = cloudCatalogs[account], let key = Credentials.get(account.address),
           snapshot.binding == Snapshot.digest(key) { return snapshot }
        return Snapshot.read(account)
    }
    static func connectedCatalogs(addresses: Set<String>, routes: [String]) -> [ConnectedCatalog] {
        var result = localCatalogs.keys.sorted().compactMap { route -> ConnectedCatalog? in
            guard let entries = localCatalogs[route], !entries.isEmpty else { return nil }
            return ConnectedCatalog(route: route, slot: .primary, models: entries.keys.sorted(), status: "Listed this session")
        }
        // Metadata can fail independently of a specific account read.
        // Only surface cloud catalogs that actually have saved credentials
        // (or were explicitly discovered in this session), never orphaned
        // `catalog.v1|*` entries left behind without an active key.
        var accounts = Set(ProviderAccount.grouped(Array(addresses)).flatMap { $0.1 })
        accounts.formUnion(cloudCatalogs.keys)
        for account in accounts.sorted(by: { $0.address < $1.address }) {
            guard let snapshot = knownSnapshot(account), !snapshot.records.isEmpty else { continue }
            result.append(ConnectedCatalog(route: account.provider, slot: account.slot,
                models: snapshot.records.keys.sorted(), status: "Authenticated catalog · refresh to check access"))
        }
        return result
    }
    func restoreModels(_ provider: String) {
        guard !active else { return }
        clearCatalog()
        if let entries = Self.localCatalogs[provider], ModelRoute.localPort(provider) != nil {
            catalogRoute = provider
            modelInfo = entries
            models = entries.keys.sorted()
            catalogStatus = "Listed this session · refresh to check access"
            return
        }
        guard let account = ProviderAccount(provider, slot: slot), let snapshot = Self.knownSnapshot(account) else { return }
        catalogAccount = account
        catalogRoute = provider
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
    @Published private(set) var projectFile: ProjectFileResult?
    @Published private(set) var projectExcerpt: ProjectExcerpt?
    struct Activity: Decodable, Identifiable {
        let command: CommandSummary?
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
    @Published var localToolChoice: String?
    func canOverride(_ route: String, _ model: String) -> Bool {
        ModelRoute.localPort(route) != nil && ModelRoute.validModel(model) &&
            modelInfo[model] != nil && modelInfo[model]?.tools == nil
    }
    func manualTools(_ route: String, _ model: String) -> Bool {
        canOverride(route, model) && localToolChoice == ModelRoute.entry(route, model, .primary)
    }
    func agentAvailable(_ route: String, _ model: String) -> Bool {
        Self.supportsAgent(modelInfo[model]) || manualTools(route, model)
    }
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
            Self.cloudCatalogs[account] = Snapshot(binding: Snapshot.digest(token), records: filtered, fetched: Date())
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
        catalogRoute = nil
        localToolChoice = nil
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

    struct UploadedFile: Identifiable {
        let id = UUID()
        let name: String
        let kind: String
        let bytes: Int
    }
    // Session-only inventory of accepted attachments. Do not persist raw
    // contents, paths, or filenames outside encrypted conversation storage.
    @Published private(set) var uploadedFiles: [UploadedFile] = []
    private func recordUpload(_ name: String, kind: String, bytes: Int) {
        guard !name.isEmpty, name.utf8.count <= 255, !name.contains("/") else { return }
        uploadedFiles.append(UploadedFile(name: name, kind: kind, bytes: bytes))
        if uploadedFiles.count > 128 { uploadedFiles.removeFirst(uploadedFiles.count - 128) }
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

    /// Optimistic user message shown immediately after Send, before the
    /// persisted timeline reloads. Cleared when the timeline catches up
    /// (chatRevision changes) or the request terminates without persisting.
    @Published var pendingUserText: String?

    /// Sanitized send-cycle timings (milliseconds, monotonic clock) and
    /// Keychain secret-read count for the most recent chat request.
    struct SendTiming: Equatable {
        var firstTokenMs: Double?
        var totalMs: Double?
        var credentialReads = 0
    }
    @Published private(set) var lastSendTiming = SendTiming()
    private var sendStart: UInt64?
    private var sendCredentialBaseline = 0

    func sendChat(_ args: [String], prompt: String, cloud: String? = nil, approved: String?, consent: CloudConsent? = nil, images: [StagedImage] = []) {
        guard !active, approved == attachment else { return }
        let message = prompt + (approved.map { "\n\n" + $0 } ?? "")
        guard message.utf8.count <= 262144, images.count <= 4,
              images.reduce(0, { $0 + $1.data.count }) <= 12 * 1024 * 1024 else {
            errorText = "Shorten the prompt or remove the attachment."
            output = errorText
            return
        }
        sendStart = DispatchTime.now().uptimeNanoseconds
        sendCredentialBaseline = KeyServices.secretReadCount
        lastSendTiming = SendTiming()
        run(args, input: message, cloud: cloud, consent: consent, images: images)
        if active { pendingUserText = message }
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
            case "manual-review":
                tasks = []
                let text = try decoder.decode(String.self, from: data)
                return "Review task #" + args[4] + " · Nothing executed. Open Recent tasks to record the result.\n\n" + text
            case "reap":
                tasks = []
                let count = try decoder.decode(Int.self, from: data)
                return "Expired reviews marked failed · " + String(count)
            case "schedule":
                let id = try decoder.decode(Int64.self, from: data)
                tasks = []
                return "Task #\(id) queued for review. Nothing was executed."
            case "finish":
                tasks = []
                guard try decoder.decode(Bool.self, from: data) else {
                    return "No pending task changed."
                }
                switch args.indices.contains(5) ? args[5] : "" {
                case "cancelled": return "Task cancelled."
                case "done": return "Task completed."
                case "failed": return "Task marked failed."
                default: return "Task updated."
                }
            case "events":
                let states = try decoder.decode([String].self, from: data)
                return states.isEmpty ? "No events." : states.joined(separator: " → ")
            case "library", "library-change":
                guard let entries = try? decoder.decode([LibraryEntry].self, from: data) else {
                    errorText = "Could not read the project library."
                    return ""
                }
                library = entries
                return ""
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
        let accountExport = args.first == "db" && args.dropFirst(3).first == "account-export"
        if accountExport { accountPayload = nil }
        let auxiliary = args.first == "db" && ["timeline", "sessions", "sidebar", "draft-state"].contains(args.dropFirst(3).first ?? "")
        if auxiliary && vaultIssue != nil { return }
        if !auxiliary { errorText = ""; usage = ""; contextEstimate = ""; providerFailure = nil }
        let discovering = args.first == "models"
        let protocolV2 = ["chat", "ask", "agent"].contains(args.first ?? "")
        if args.first == "preview" { codePreview = nil }
        if args.first == "attachment" { clearAttachment() }
        if discovering {
            clearCatalog()
            if args.count > 1, ModelRoute.localPort(args[1]) != nil {
                Self.localCatalogs.removeValue(forKey: args[1])
            }
        }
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
        let requestSlot = slot.rawValue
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
        var childEnv = [String: String]()
        let op = args.first ?? ""
        let autoLearnDefault = UserDefaults.standard.object(forKey: "mars.memory.autoLearn") == nil
            ? true : UserDefaults.standard.bool(forKey: "mars.memory.autoLearn")
        if op == "chat" && autoLearnDefault {
            childEnv["MARS_LEARN"] = "1"
        }
        if (op == "chat" || op == "ask"), !attachedRepoRoots.isEmpty,
           let encodedRepos = try? JSONEncoder().encode(attachedRepoRoots),
           let jsonString = String(data: encodedRepos, encoding: .utf8) {
            childEnv["MARS_REPOS"] = jsonString
        }
        let directGGUF = (op == "chat" && args.count > 4 && args[4] == "gguf") ||
            (op == "ask" && args.count > 1 && args[1] == "gguf")
        if directGGUF {
            let engine = ChatModels.engine
            guard !engine.isEmpty else {
                errorText = "llama-completion not found. Install llama.cpp (brew install llama.cpp) or start a local server."
                return
            }
            guard !localModel.isEmpty, FileManager.default.isReadableFile(atPath: localModel) else {
                errorText = "Select a downloaded GGUF model first."
                return
            }
            childEnv["MARS_GGUF"] = localModel
            childEnv["MARS_LLAMA"] = engine
            childEnv["MARS_RAM"] = String(ProcessInfo.processInfo.physicalMemory)
        }
        process.environment = childEnv
        if op == "db", let operation = args.dropFirst(3).first,
           operation.hasPrefix("mcp-") || operation == "agent-settings" || operation.hasPrefix("policy-") {
            agentStatus = ""
            mcpPreview = nil
            if operation != "mcp-preview" { mcpCatalog = nil }
        }
        let filtering = op == "db" && args.count == 9 && args[3] == "desktop-filter"
        if filtering { clearFilter() }
        let inspectingProject = op == "db" && args.dropFirst(3).first == "project-context"
        if inspectingProject { projectExcerpt = nil }
        let editingFile = op == "db" && args.count == 9 && args[3] == "project-file"
        if editingFile { projectFile = nil }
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
                reportVaultIssue(VaultKey.unavailable)
                if !auxiliary { errorText = VaultKey.unavailable }
                return
            }
            flags.append("--vault")
            secrets.append(bytes)
            bytes.resetBytes(in: 0..<bytes.count)
        }
        let account = cloud.flatMap { ProviderAccount($0, slot: slot) }
        var binding: Data?
        var previous: Data?
        var backupKeyCount = 1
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
            if (op == "chat" || op == "ask"), candidate == nil {
                let backups = ProviderFailoverStore.backupKeys(for: account).filter { $0 != token }
                for extra in backups.prefix(ProviderFailoverStore.maxBackupKeys) {
                    var extraLen = UInt16(extra.utf8.count).bigEndian
                    withUnsafeBytes(of: &extraLen) { secrets.append(contentsOf: $0) }
                    secrets.append(contentsOf: extra.utf8)
                }
                backupKeyCount = 1 + min(backups.count, ProviderFailoverStore.maxBackupKeys)
            }
        }
        var envelope = [protocolV2 ? "mars.v2" : "mars.v1", cloud ?? ""]
        if op == "chat" || op == "ask" || op == "agent", !reasoningEffort.isEmpty {
            if cloud != nil {
                guard catalogAccount == account, args.indices.contains(modelIndex),
                      modelInfo[selectedModel]?.efforts?.contains(reasoningEffort) == true else {
                    errorText = "Refresh the model list and select a supported reasoning effort."
                    return
                }
            }
            envelope.append("--effort=" + reasoningEffort)
        }
        if protocolV2 {
            let override = op == "agent" && cloud == nil && args.count > 5 && manualTools(args[4], selectedModel)
            if let limits = advertised?.limits(manualTools: override) { envelope.append("--limits=" + limits) }
            if (op == "chat" || op == "ask" || op == "agent"),
               let samplers = SamplingSettings.shared.encodedJSON {
                envelope.append("--samplers=" + samplers)
            }
            if op == "chat" || op == "ask" {
                let routeProvider = cloud ?? (args.count > 4 ? args[4] : (args.count > 1 ? args[1] : ""))
                let fallback = ProviderFailoverStore.fallbackCSV(for: routeProvider)
                if !fallback.isEmpty { envelope.append("--fallback=" + fallback) }
            }
            if backupKeyCount > 1 { envelope.append("--keys=" + String(backupKeyCount)) }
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
        let targetsManagedServer = (op == "chat" || op == "ask" || op == "agent") &&
            !LocalInferenceManager.shared.activeRoute.isEmpty &&
            args.contains(LocalInferenceManager.shared.activeRoute)
        if targetsManagedServer {
            LocalInferenceManager.shared.beginGeneration()
        }
        Task { [weak self] in
            let timeout = Task { @MainActor [weak self] in
                guard let self, localWorker || extracting else { return }
                try? await Task.sleep(nanoseconds: extracting ? 20_000_000_000 : 180_000_000_000)
                if !Task.isCancelled && self.worker === process { self.stop() }
            }
            defer {
                timeout.cancel()
                pressure?.cancel()
                if targetsManagedServer {
                    LocalInferenceManager.shared.endGeneration()
                }
            }
            guard let self else { return }
            let data = await Task.detached(priority: .userInitiated) { [weak self] in
                var data = Data()
                var shown = ""
                var decoded = 0
                var lastFlushNs: UInt64 = 0
                let flushIntervalNs: UInt64 = 60_000_000
                // Read chunks off the UI thread. Await each refresh to bound queued work.
                let limit = accountExport ? 64 * 1048576 + 4096 :
                    (args.first == "db" ? 6 * 1048576 + 1024 :
                    (["image","document"].contains(args.first ?? "") ? 12 * 1048576 + 4096 :
                    (args.first == "agent" ? 8 * 1048576 + 4096 : 1048576 + 1)))
                while true {
                    let chunk = reader.availableData
                    if chunk.isEmpty { break }
                    if chunk.count > limit - data.count {
                        await self?.stop()
                        data.append(Data("\nOutput limit reached.".utf8))
                        break
                    }
                    data.append(chunk)
                    let nowNs = DispatchTime.now().uptimeNanoseconds
                    if streamText && (lastFlushNs == 0 || nowNs &- lastFlushNs >= flushIntervalNs) {
                        // Decode only newly arrived bytes. Hold back a trailing UTF-8
                        // scalar split across pipe chunks; the final value assigned
                        // after the loop is decoded from the complete buffer.
                        let end = Runner.prefixEnd(data, from: decoded)
                        if end > decoded {
                            shown += String(decoding: data[decoded..<end], as: UTF8.self)
                            decoded = end
                            let snapshot = shown
                            await MainActor.run { [weak self] in
                                guard let self, self.scopeRevision == scope else { return }
                                if self.generation == .starting {
                                    self.generation = .streaming
                                    if let start = self.sendStart {
                                        self.lastSendTiming.firstTokenMs =
                                            Double(DispatchTime.now().uptimeNanoseconds &- start) / 1_000_000
                                    }
                                }
                                self.output = snapshot
                            }
                        }
                        lastFlushNs = nowNs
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
                if let start = sendStart, streamText || op == "agent" {
                    lastSendTiming.totalMs = Double(DispatchTime.now().uptimeNanoseconds &- start) / 1_000_000
                    lastSendTiming.credentialReads = KeyServices.secretReadCount - sendCredentialBaseline
                    sendStart = nil
                }
            }
            if accountExport {
                // Assign before the scope guard so a mid-export scope change
                // cannot silently drop the payload; surface it as an error.
                if scopeRevision != scope {
                    accountPayload = nil
                    errorText = "The vault scope changed during backup. Nothing was written; try again."
                } else if process.terminationStatus == 0 {
                    accountPayload = String(decoding: data, as: UTF8.self)
                }
            }
            guard scopeRevision == scope else { return }
            if op == "chat" || op == "ask" {
                let route = args[op == "chat" ? 4 : 1]
                lastStream = process.terminationStatus == 0 && !data.isEmpty
                    ? ModelRoute.entry(route, selectedModel, slot) : nil
            }
            if stored && process.terminationStatus == 0 { retryVault() }
            let structured = editingFile || filtering || (op == "db" && args.dropFirst(3).first?.hasPrefix("location") == true) || inspectingProject || op == "local-catalog" || auxiliary || discovering || selecting || planning || op == "attachments" || op == "attachment" || (op == "image" || op == "document") || op == "agent"
                || (op == "db" && args.dropFirst(3).first == "find")
            output = structured ? "" : String(decoding: data, as: UTF8.self)
            if accountExport { output = "" }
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
                if stored && Self.isVaultFailure(detail) {
                    reportVaultIssue(detail)
                    // Storage failures belong to recovery controls, never the
                    // conversation transcript or a second toast.
                    output = ""
                    return
                }
                if !auxiliary { output += "\n" + (detail.isEmpty ? "Stopped or failed." : detail) }
                if op == "db", args.count == 7, ["recover", "discard"].contains(args[3]) {
                    errorText = "Could not update this draft. It may have changed in another window. Review it again."
                    resetDraft()
                    chatRevision += 1
                } else if op == "chat" || op == "ask" || op == "agent" || discovering || op == "attachments" || op == "attachment" || (op == "image" || op == "document") || op == "db" {
                    errorText = detail.isEmpty ? "The request did not complete." : detail
                    if op == "chat" { chatRevision += 1 }
                }
            } else if filtering {
                do {
                    if args[8] == "preview" { filterPreview = try JSONDecoder().decode(FilterPreview.self, from: data) }
                    else { filterResult = try JSONDecoder().decode(CommandSummary.self, from: data) }
                } catch { errorText = "Invalid command response. Review the file again." }
            } else if op == "db", args.count == 6, args[3] == "location-open" {
                guard let item = try? JSONDecoder().decode(DesktopFolder.self, from: data),
                      item.name == args[4], item.path == args[5] else {
                    errorText = "Folder response changed. Refresh and try again."
                    return
                }
                openedLocation = item
            } else if op == "db", ["locations","location-save","location-forget"].contains(args.dropFirst(3).first ?? "") {
                guard let rows = try? JSONDecoder().decode([DesktopFolder].self, from: data), rows.count <= 16 else {
                    errorText = "Could not read project folders."
                    return
                }
                locations = rows
            } else if editingFile {
                guard let file = try? JSONDecoder().decode(ProjectFileResult.self, from: data),
                      file.path.utf8.elementsEqual(args[6].utf8),
                      file.revision.count == 64 else {
                    errorText = "Could not verify file result. Reopen the file."
                    return
                }
                projectFile = file
            } else if inspectingProject {
                guard args.count == 9, let result = try? JSONDecoder().decode(ProjectExcerpt.self, from: data),
                      result.kind == args[6], result.path == args[7], result.query == args[8],
                      result.text.utf8.count <= 16384 else {
                    errorText = "Could not validate project context. Preview again."
                    return
                }
                projectExcerpt = result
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
                for (path, copy) in zip(args.dropFirst(), batch) {
                    recordUpload((path as NSString).lastPathComponent, kind: "Reviewed text", bytes: copy.utf8.count)
                }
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
                recordUpload(result.name, kind: result.mime == "application/pdf" ? "PDF" : "Image", bytes: raw.count)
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
                if op == "chat" {
                    let name = args[4] + " · " + selectedModel + " · " + requestSlot
                    usageBuckets[name, default: UsageBucket()].record(prompt: report?.input, completion: report?.output,
                        reported: report?.total, read: report?.cache_read, write: report?.cache_write)
                }
                usage = report?.usageLabel ?? ""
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
            } else if args.first == "db", ["sessions","sidebar"].contains(args.dropFirst(3).first ?? "") {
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
                || args.dropFirst(3).first == "rename" || args.dropFirst(3).first == "focus" {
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
                } else { errorText = "Unable to read the model list." }
                if errorText.isEmpty {
                    if models.isEmpty {
                        errorText = "Connected, but no usable models were returned. Load a model or check account access."
                    } else {
                        catalogRoute = args[1]
                        if args.last == "details", ModelRoute.localPort(args[1]) != nil {
                            Self.localCatalogs[args[1]] = modelInfo
                            Self.rememberLocalRoute(args[1])
                        }
                    }
                }
            }

        }
    }
}
