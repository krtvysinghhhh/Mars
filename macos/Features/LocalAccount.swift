import AppKit
import Darwin
import Foundation
import SwiftUI
import UniformTypeIdentifiers
import CryptoKit

// MARK: - Local profile

struct LocalProfile: Codable, Equatable {
    static let currentVersion = 1
    var version: Int = LocalProfile.currentVersion
    var id: String
    var name: String
    var createdAt: Double

    static func makeDefault(name: String = "Local Account") -> LocalProfile {
        LocalProfile(id: UUID().uuidString.lowercased(), name: name, createdAt: Date().timeIntervalSince1970)
    }

    var isValid: Bool {
        guard version == LocalProfile.currentVersion else { return false }
        guard (1...128).contains(id.count),
              id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }) else { return false }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 80, name == trimmed else { return false }
        return !name.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }
}

final class LocalProfileStore: ObservableObject {
    static let shared = LocalProfileStore()
    static let defaultsKey = "mars.localProfile.v1"
    @Published var profile: LocalProfile {
        didSet { if profile != oldValue { persist() } }
    }
    private let prefs: UserDefaults
    init(prefs: UserDefaults = .standard) {
        self.prefs = prefs
        if let data = prefs.data(forKey: Self.defaultsKey),
           let saved = try? JSONDecoder().decode(LocalProfile.self, from: data), saved.isValid {
            profile = saved
        } else {
            // Migration: older builds had no profile; create one stable identity.
            profile = .makeDefault()
            persist()
        }
    }
    func persist() {
        if let data = try? JSONEncoder().encode(profile) { prefs.set(data, forKey: Self.defaultsKey) }
    }
    func rename(_ name: String) {
        var updated = profile
        updated.name = name
        guard updated.isValid else { return }
        profile = updated
    }
    func replace(with value: LocalProfile) {
        guard value.isValid else { return }
        profile = value
    }
    func reload() {
        if let data = prefs.data(forKey: Self.defaultsKey),
           let saved = try? JSONDecoder().decode(LocalProfile.self, from: data), saved.isValid,
           saved != profile {
            profile = saved
        }
    }
}

// MARK: - Portable backup format

enum JSONValue: Codable, Equatable {
    case string(String), number(Double), bool(Bool), object([String: JSONValue]), array([JSONValue]), null

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let value = try? c.decode(Bool.self) { self = .bool(value) }
        else if let value = try? c.decode(Double.self) { self = .number(value) }
        else if let value = try? c.decode(String.self) { self = .string(value) }
        else if let value = try? c.decode([JSONValue].self) { self = .array(value) }
        else if let value = try? c.decode([String: JSONValue].self) { self = .object(value) }
        else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "Unsupported JSON value") }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let value): try c.encode(value)
        case .number(let value): try c.encode(value)
        case .bool(let value): try c.encode(value)
        case .object(let value): try c.encode(value)
        case .array(let value): try c.encode(value)
        case .null: try c.encodeNil()
        }
    }
    var string: String? { if case .string(let value) = self { return value }; return nil }
    var bool: Bool? { if case .bool(let value) = self { return value }; return nil }
    var number: Double? { if case .number(let value) = self { return value }; return nil }
    var object: [String: JSONValue]? { if case .object(let value) = self { return value }; return nil }
}

struct AccountConversations: Codable, Equatable {
    struct Project: Codable, Equatable { var id: String; var name: String }
    struct Message: Codable, Equatable { var id: Int?; var role: String; var body: String }
    struct Session: Codable, Equatable {
        var id: String; var project: String; var title: String
        var pinned: Bool; var archived: Bool; var messages: [Message]
    }
    struct Memory: Codable, Equatable {
        var project: String; var name: String; var value: String; var source: String; var expires: Int?
    }
    var schema: Int
    var projects: [Project]
    var sessions: [Session]
    var memories: [Memory]
    var messageCount: Int { sessions.reduce(0) { $0 + $1.messages.count } }
}

enum AccountBackupError: LocalizedError, Equatable {
    case unsupportedExtension(String)
    case tooLarge
    case notRegularFile
    case invalidJSON
    case unsupportedFormat
    case missingField(String)
    case unsupportedVersion(Int)
    case invalidChecksum
    case invalidField(String)
    case unsupportedPreference(String)
    case unsupportedSchema(Int)
    case limit(String)
    case io(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedExtension(let ext):
            return "Unsupported backup file type “.\(ext)”. Choose a .marsbackup or .json file exported by Mars."
        case .tooLarge: return "This backup is larger than the 64 MiB limit."
        case .notRegularFile: return "Choose a regular backup file, not a folder or device."
        case .invalidJSON: return "This file is not valid JSON and cannot be restored."
        case .unsupportedFormat: return "This JSON file is not a Mars local account backup."
        case .missingField(let field): return "The backup is missing the required field “\(field)”."
        case .unsupportedVersion(let version):
            return "Backup version \(version) is newer than this version of Mars supports. Update Mars before restoring it."
        case .invalidChecksum: return "The backup checksum does not match its contents. The file may be damaged or edited."
        case .invalidField(let field): return "The backup contains an invalid value for “\(field)”."
        case .unsupportedPreference(let key): return "The backup contains an unsupported preference “\(key)”."
        case .unsupportedSchema(let schema): return "The backup conversation schema \(schema) is not supported."
        case .limit(let detail): return "The backup exceeds a safe limit: \(detail)."
        case .io(let detail): return "Could not use the backup file: \(detail)."
        }
    }
}

struct AccountBackup: Codable, Equatable {
    static let format = "mars.local-account.backup"
    static let currentVersion = 1
    static let maxBytes = 64 * 1024 * 1024
    static let supportedExtensions = ["marsbackup", "json"]
    var format: String = AccountBackup.format
    var version: Int = AccountBackup.currentVersion
    var exportedAt: String
    var profile: LocalProfile
    var preferences: [String: JSONValue]
    var conversations: AccountConversations
    var checksum: String?

    private struct Payload: Codable {
        let exportedAt: String
        let profile: LocalProfile
        let preferences: [String: JSONValue]
        let conversations: AccountConversations
    }

    var canonicalChecksum: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let payload = Payload(exportedAt: exportedAt, profile: profile,
                              preferences: preferences, conversations: conversations)
        guard let data = try? encoder.encode(payload) else { return "" }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    mutating func seal() { checksum = canonicalChecksum }

    func sealed(includeChecksum: Bool) -> AccountBackup {
        var copy = self
        copy.checksum = includeChecksum ? canonicalChecksum : nil
        return copy
    }

    static func make(profile: LocalProfile, preferences: [String: JSONValue],
                     conversations: AccountConversations, date: Date = Date()) -> AccountBackup {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        var backup = AccountBackup(exportedAt: formatter.string(from: date), profile: profile,
                                   preferences: preferences, conversations: conversations)
        backup.seal()
        return backup
    }

    func encoded(includeChecksum: Bool) throws -> Data {
        var copy = sealed(includeChecksum: includeChecksum)
        if includeChecksum { copy.checksum = canonicalChecksum }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(copy)
        guard data.count <= Self.maxBytes else { throw AccountBackupError.tooLarge }
        return data
    }

    /// Validate and decode a backup. The file extension selects the required
    /// integrity envelope: dedicated .marsbackup files must carry a checksum.
    static func decode(_ data: Data, fileExtension: String? = nil) throws -> AccountBackup {
        guard data.count <= maxBytes else { throw AccountBackupError.tooLarge }
        if let raw = fileExtension, !raw.isEmpty {
            let ext = raw.lowercased()
            guard supportedExtensions.contains(ext) else { throw AccountBackupError.unsupportedExtension(ext) }
        }
        let backup: AccountBackup
        do {
            backup = try JSONDecoder().decode(AccountBackup.self, from: data)
        } catch let error as DecodingError {
            switch error {
            case .keyNotFound(let key, _): throw AccountBackupError.missingField(key.stringValue)
            case .valueNotFound(let type, let context):
                throw AccountBackupError.missingField(context.codingPath.last?.stringValue ?? "\(type)")
            default: throw AccountBackupError.invalidJSON
            }
        } catch { throw AccountBackupError.invalidJSON }
        guard backup.format == AccountBackup.format else { throw AccountBackupError.unsupportedFormat }
        guard backup.version >= 1 else { throw AccountBackupError.invalidField("version") }
        guard backup.version <= AccountBackup.currentVersion else {
            throw AccountBackupError.unsupportedVersion(backup.version)
        }
        let migrated = try migrate(backup)
        let requireChecksum = fileExtension?.lowercased() == "marsbackup"
        try migrated.validate(requireChecksum: requireChecksum)
        return migrated
    }

    /// Explicit migration hook. Version 1 is the current documented format.
    private static func migrate(_ backup: AccountBackup) throws -> AccountBackup {
        switch backup.version {
        case 1: return backup
        default: throw AccountBackupError.unsupportedVersion(backup.version)
        }
    }

    static func load(from url: URL) throws -> AccountBackup {
        let ext = url.pathExtension.lowercased()
        guard supportedExtensions.contains(ext) else { throw AccountBackupError.unsupportedExtension(ext) }
        let values: URLResourceValues
        do {
            values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        } catch {
            throw AccountBackupError.io(error.localizedDescription)
        }
        if values.isSymbolicLink == true {
            // Resolve the chosen symlink only to a regular file.
            let resolved = url.resolvingSymlinksInPath()
            guard (try? resolved.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else {
                throw AccountBackupError.notRegularFile
            }
        }
        guard values.isRegularFile == true else { throw AccountBackupError.notRegularFile }
        if let size = values.fileSize, size > maxBytes { throw AccountBackupError.tooLarge }
        let data: Data
        do { data = try Data(contentsOf: url, options: .mappedIfSafe) } catch {
            throw AccountBackupError.io(error.localizedDescription)
        }
        return try decode(data, fileExtension: ext)
    }

    /// Atomic write into the chosen directory. Backup files contain private
    /// conversations, so they are created with 0600 permissions before rename.
    func write(to url: URL, includeChecksum: Bool) throws {
        let ext = url.pathExtension.lowercased()
        guard Self.supportedExtensions.contains(ext) else { throw AccountBackupError.unsupportedExtension(ext) }
        let data = try encoded(includeChecksum: includeChecksum)
        let directory = url.deletingLastPathComponent()
        let temporary = directory.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        defer { try? FileManager.default.removeItem(at: temporary) }
        do {
            guard FileManager.default.createFile(atPath: temporary.path, contents: data,
                                                 attributes: [.posixPermissions: 0o600]) else {
                throw AccountBackupError.io("could not create the backup file")
            }
            let handle = try FileHandle(forWritingTo: temporary)
            try handle.synchronize()
            try handle.close()
            guard rename(temporary.path, url.path) == 0 else {
                throw AccountBackupError.io(String(cString: strerror(errno)))
            }
        } catch let error as AccountBackupError {
            throw error
        } catch {
            throw AccountBackupError.io(error.localizedDescription)
        }
    }

    func validate(requireChecksum: Bool) throws {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        guard !exportedAt.isEmpty, exportedAt.count <= 64, formatter.date(from: exportedAt) != nil else {
            throw AccountBackupError.invalidField("exportedAt")
        }
        guard profile.isValid else { throw AccountBackupError.invalidField("profile") }
        if requireChecksum {
            guard let checksum, !checksum.isEmpty else { throw AccountBackupError.missingField("checksum") }
        }
        if let checksum {
            guard checksum.count == 64, checksum.lowercased() == canonicalChecksum else {
                throw AccountBackupError.invalidChecksum
            }
        }
        try AccountPreferences.validate(preferences)
        try conversations.validate()
    }
}

extension AccountConversations {
    func validate() throws {
        guard (1...8).contains(schema) else { throw AccountBackupError.unsupportedSchema(schema) }
        guard projects.count <= 1000 else { throw AccountBackupError.limit("more than 1000 projects") }
        guard sessions.count <= 10000 else { throw AccountBackupError.limit("more than 10,000 conversations") }
        guard memories.count <= 10000 else { throw AccountBackupError.limit("more than 10,000 memories") }
        func safeID(_ value: String, limit: Int = 200) -> Bool {
            !value.isEmpty && value.count <= limit && value != "." && value != ".."
                && !value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
                && !value.contains("/") && !value.contains("\\")
        }
        func text(_ value: String, limit: Int, allowEmpty: Bool = true) -> Bool {
            (allowEmpty || !value.isEmpty) && value.utf8.count <= limit
                && !value.unicodeScalars.contains { $0.value == 0 }
                && !value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) && $0.value != 10 && $0.value != 9 && $0.value != 13 }
        }
        var projectIDs = Set<String>()
        for project in projects {
            guard safeID(project.id) else { throw AccountBackupError.invalidField("project.id") }
            guard projectIDs.insert(project.id).inserted else {
                throw AccountBackupError.invalidField("duplicate project.id")
            }
            let trimmed = project.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed == project.name, project.name.count <= 200,
                  project.name.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else {
                throw AccountBackupError.invalidField("project.name")
            }
        }
        var sessionIDs = Set<String>()
        var totalMessages = 0
        var totalBytes = 0
        for session in sessions {
            guard safeID(session.id) else { throw AccountBackupError.invalidField("session.id") }
            guard sessionIDs.insert(session.id).inserted else {
                throw AccountBackupError.invalidField("duplicate session.id")
            }
            guard projectIDs.contains(session.project) else {
                throw AccountBackupError.invalidField("session.project")
            }
            guard text(session.title, limit: 262144) else { throw AccountBackupError.invalidField("session.title") }
            totalMessages += session.messages.count
            guard totalMessages <= 200000 else { throw AccountBackupError.limit("more than 200,000 messages") }
            for message in session.messages {
                guard ["user", "assistant", "tool", "system"].contains(message.role) else {
                    throw AccountBackupError.invalidField("message.role")
                }
                if let id = message.id, id <= 0 { throw AccountBackupError.invalidField("message.id") }
                guard text(message.body, limit: 4 * 1024 * 1024) else {
                    throw AccountBackupError.invalidField("message.body")
                }
                totalBytes += message.body.utf8.count
                guard totalBytes <= 48 * 1024 * 1024 else { throw AccountBackupError.limit("message text over 48 MiB") }
            }
        }
        for memory in memories {
            guard projectIDs.contains(memory.project) else {
                throw AccountBackupError.invalidField("memory.project")
            }
            guard (1...200).contains(memory.name.count), text(memory.name, limit: 800, allowEmpty: false) else {
                throw AccountBackupError.invalidField("memory.name")
            }
            guard (1...4096).contains(memory.value.count), text(memory.value, limit: 16384, allowEmpty: false) else {
                throw AccountBackupError.invalidField("memory.value")
            }
            guard text(memory.source, limit: 1024) else { throw AccountBackupError.invalidField("memory.source") }
        }
    }
}

// MARK: - Preferences whitelist

enum AccountPreferences {
    enum Kind { case string, bool, int, double, jsonData }
    static let specs: [(key: String, kind: Kind)] = [
        ("mars.textSize", .string),
        ("mars.theme.v1", .jsonData),
        ("mars.follow", .bool),
        ("mars.rememberModels", .bool),
        ("mars.context.margin", .int),
        ("mars.context.output", .int),
        ("mars.context.excerpts", .bool),
        ("recentModels", .string),
        ("mars.favoriteModels", .string),
        ("marsian.model.everyday", .string),
        ("marsian.model.reasoning", .string),
        ("marsian.model.coding", .string),
        ("marsian.model.vision", .string),
        ("marsian.model.background", .string),
        ("marsian.queueOptIn.v1", .bool),
        ("sidebarWidth", .double),
    ]
    static let allowedKeys = Set(specs.map(\.key))

    static func capture(from defaults: UserDefaults = .standard) -> [String: JSONValue] {
        var values = [String: JSONValue]()
        for spec in specs {
            guard defaults.object(forKey: spec.key) != nil else { continue }
            switch spec.kind {
            case .string:
                if let value = defaults.string(forKey: spec.key) { values[spec.key] = .string(value) }
            case .bool:
                values[spec.key] = .bool(defaults.bool(forKey: spec.key))
            case .int:
                values[spec.key] = .number(Double(defaults.integer(forKey: spec.key)))
            case .double:
                values[spec.key] = .number(defaults.double(forKey: spec.key))
            case .jsonData:
                if let data = defaults.data(forKey: spec.key),
                   let value = try? JSONDecoder().decode(JSONValue.self, from: data) {
                    values[spec.key] = value
                }
            }
        }
        return values
    }

    static func validate(_ values: [String: JSONValue]) throws {
        var total = 0
        for (key, value) in values {
            guard let spec = specs.first(where: { $0.key == key }) else {
                throw AccountBackupError.unsupportedPreference(key)
            }
            switch spec.kind {
            case .string:
                guard let string = value.string, string.utf8.count <= 1024 * 1024,
                      !string.unicodeScalars.contains(where: { $0.value == 0 }) else {
                    throw AccountBackupError.invalidField("preferences.\(key)")
                }
                if key == "mars.textSize", TextSize(rawValue: string) == nil {
                    throw AccountBackupError.invalidField("preferences.\(key)")
                }
                total += string.utf8.count
            case .bool:
                guard value.bool != nil else { throw AccountBackupError.invalidField("preferences.\(key)") }
            case .int:
                guard let number = value.number, number.isFinite, number.rounded() == number,
                      abs(number) <= 9_007_199_254_740_992 else {
                    throw AccountBackupError.invalidField("preferences.\(key)")
                }
                let integer = Int(number)
                if key == "mars.context.margin", !(0...25).contains(integer) {
                    throw AccountBackupError.invalidField("preferences.\(key)")
                }
                if key == "mars.context.output", !(64...8192).contains(integer) {
                    throw AccountBackupError.invalidField("preferences.\(key)")
                }
            case .double:
                guard let number = value.number, number.isFinite, number >= 60, number <= 600 else {
                    throw AccountBackupError.invalidField("preferences.\(key)")
                }
            case .jsonData:
                guard let object = value.object,
                      let data = try? JSONEncoder().encode(JSONValue.object(object)), data.count <= 32768,
                      (try? JSONDecoder().decode(MarsTheme.State.self, from: data)) != nil else {
                    throw AccountBackupError.invalidField("preferences.\(key)")
                }
                total += data.count
            }
            guard total <= 1024 * 1024 else { throw AccountBackupError.limit("preferences over 1 MiB") }
        }
    }

    @discardableResult
    static func apply(_ values: [String: JSONValue], to defaults: UserDefaults = .standard) throws -> Int {
        try validate(values)
        var applied = 0
        for spec in specs {
            guard let value = values[spec.key] else { continue }
            switch spec.kind {
            case .string:
                guard let string = value.string else { continue }
                defaults.set(string, forKey: spec.key)
            case .bool:
                guard let bool = value.bool else { continue }
                defaults.set(bool, forKey: spec.key)
            case .int:
                guard let number = value.number else { continue }
                defaults.set(Int(number), forKey: spec.key)
            case .double:
                guard let number = value.number else { continue }
                defaults.set(number, forKey: spec.key)
            case .jsonData:
                guard let data = try? JSONEncoder().encode(value) else { continue }
                defaults.set(data, forKey: spec.key)
            }
            applied += 1
        }
        return applied
    }
}

// MARK: - Local account UI

struct LocalProfileSidebarRow: View {
    let profile: LocalProfile
    let compact: Bool
    var action: () -> Void
    @ViewState private var hovering = false
    @Environment(\.isEnabled) private var enabled
    @FocusState private var focused: Bool
    var body: some View {
        Button(action: action) {
            if compact {
                CompactSidebarIcon(symbol: "person.crop.circle", hovering: hovering, focused: focused)
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "person.crop.circle")
                        .font(.system(.body))
                        .foregroundColor(DesignTokens.primaryText.opacity(0.85))
                        .frame(width: SidebarMetrics.iconColumn)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(profile.name).font(.system(.callout, weight: .medium))
                            .foregroundColor(DesignTokens.primaryText).lineLimit(1)
                        Text("Local account").font(.caption).foregroundColor(DesignTokens.secondaryText)
                            .lineLimit(1)
                    }
                    Spacer()
                }
                .padding(.horizontal, 10)
                .frame(height: SidebarMetrics.rowHeight)
                .background(hovering && enabled ? DesignTokens.hover : Color.clear,
                            in: RoundedRectangle(cornerRadius: DesignTokens.rowRadius))
                .overlay(RoundedRectangle(cornerRadius: DesignTokens.rowRadius)
                    .strokeBorder(DesignTokens.primaryText.opacity(focused && enabled ? 0.7 : 0), lineWidth: 2))
                .opacity(enabled ? 1 : 0.45)
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .focused($focused)
        .onHover { hovering = $0 }
        .help("Local account: \(profile.name). Manage backup and restore in Settings.")
        .accessibilityLabel("Local account \(profile.name). Open local account settings.")
    }
}

struct LocalAccountView: View {
    @ObservedObject var runner: Runner
    let home: URL
    let vault: String
    @ObservedObject private var profileStore = LocalProfileStore.shared
    @ObservedObject private var textSettings = TextSettings.shared
    @ViewState private var nameDraft = ""
    @ViewState private var status = ""
    @ViewState private var errorMessage = ""
    @ViewState private var pendingBackup: AccountBackup?
    @ViewState private var showRestoreReview = false
    // Pending export/import state lives on Runner (survives page switches).

    private var vaultExists: Bool { FileManager.default.fileExists(atPath: vault) }
    private var backupType: UTType { UTType(filenameExtension: "marsbackup") ?? .json }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Local Account").font(.headline)
            Text("This local profile owns conversations in the active encrypted vault and this app’s preferences. It works without a cloud sign-in.")
                .font(.callout).foregroundColor(DesignTokens.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Image(systemName: "person.crop.circle")
                    .font(.system(.title3))
                    .foregroundColor(DesignTokens.secondaryText)
                VStack(alignment: .leading, spacing: 2) {
                    Text(profileStore.profile.name).font(.system(.body, weight: .semibold))
                    Text("Profile ID \(profileStore.profile.id)").font(.caption).foregroundColor(DesignTokens.secondaryText)
                        .textSelection(.enabled)
                }
                Spacer()
                Text("Local only").font(.caption).foregroundColor(DesignTokens.secondaryText)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DesignTokens.sidebar, in: RoundedRectangle(cornerRadius: 8))
            HStack(spacing: 8) {
                TextField("Profile name", text: $nameDraft)
                    .textFieldStyle(.plain)
                    .font(.system(.body))
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(DesignTokens.hover, in: RoundedRectangle(cornerRadius: 6))
                    .accessibilityLabel("Profile name")
                Button("Save name") { saveName() }
                    .disabled(!validName)
                Button("Reset") { nameDraft = profileStore.profile.name }
                    .disabled(nameDraft == profileStore.profile.name)
            }
            Text("Created \(createdLabel). The profile name is local to this Mac and is included in backups.")
                .font(.caption).foregroundColor(DesignTokens.secondaryText)
            Divider()
            Text("Backup & Restore").font(.headline)
            Text("Complete backups use the versioned .marsbackup format. Plain JSON exports contain the same data for portability. Both include conversations, message metadata, project memories, the local profile and preferences such as theme and text size.")
                .font(.callout).foregroundColor(DesignTokens.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            Text("Never included: provider API keys, account tokens, Keychain items, local folder paths, MCP server configuration or other machine-specific settings.")
                .font(.callout).foregroundColor(DesignTokens.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("Export Backup…") { chooseExport(plainJSON: false) }
                Button("Export JSON…") { chooseExport(plainJSON: true) }
                Button("Restore from Backup…") { chooseRestore() }
                if runner.active { ProgressView().controlSize(.small) }
            }
            .disabled(runner.active || !vaultExists)
            if !vaultExists {
                Text("Create or initialize an encrypted vault in Privacy & Data before exporting or restoring conversations.")
                    .font(.callout).foregroundColor(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Restore merges conversations and project memories into this profile; existing conversations are kept. The backup’s profile name and preferences replace the current values. You will review the backup before anything is applied.")
                .font(.callout).foregroundColor(DesignTokens.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            if !status.isEmpty {
                Text(status).font(.callout).foregroundColor(DesignTokens.secondaryText)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !errorMessage.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.orange)
                    Text(errorMessage).font(.callout).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button { errorMessage = "" } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).accessibilityLabel("Dismiss error")
                }
            }
        }
        .onAppear { nameDraft = profileStore.profile.name }
        .onChange(of: profileStore.profile) { value in nameDraft = value.name }
        .onChange(of: runner.active) { active in
            if !active { finishPending() }
        }
        .sheet(isPresented: $showRestoreReview) {
            if let backup = pendingBackup { restoreReview(backup) }
        }
    }

    private var validName: Bool {
        var candidate = profileStore.profile
        candidate.name = nameDraft
        return candidate.isValid && nameDraft != profileStore.profile.name
    }
    private func saveName() {
        let trimmed = nameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        var candidate = profileStore.profile
        candidate.name = trimmed
        guard candidate.isValid else {
            errorMessage = "Enter a profile name with 1–80 characters and no control characters."
            return
        }
        profileStore.replace(with: candidate)
        nameDraft = trimmed
        errorMessage = ""
        status = "Profile name saved."
    }
    private var createdLabel: String {
        Date(timeIntervalSince1970: profileStore.profile.createdAt)
            .formatted(date: .abbreviated, time: .shortened)
    }

    private func chooseExport(plainJSON: Bool) {
        errorMessage = ""; status = ""
        guard vaultExists else { return }
        let panel = NSSavePanel()
        panel.title = plainJSON ? "Export Local Account JSON" : "Export Local Account Backup"
        panel.nameFieldStringValue = plainJSON ? "Mars-Local-Account.json" : "Mars-Local-Account.marsbackup"
        panel.allowedContentTypes = plainJSON ? [.json] : [backupType]
        panel.message = "Choose where to save this portable backup. Provider keys and Keychain items are never included."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        var chosen = url
        if chosen.pathExtension.lowercased() != (plainJSON ? "json" : "marsbackup") {
            chosen = chosen.appendingPathExtension(plainJSON ? "json" : "marsbackup")
        }
        runner.accountExportURL = chosen
        runner.accountExportChecksum = !plainJSON
        status = "Reading local conversations…"
        runner.accountPayload = nil
        runner.run(["db", vault, "personal", "account-export"])
        if !runner.active { finishPending() }
    }

    private func chooseRestore() {
        errorMessage = ""; status = ""
        let panel = NSOpenPanel()
        panel.title = "Restore Local Account Backup"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [backupType, .json]
        panel.message = "Choose a .marsbackup or .json backup exported by Mars Local Account."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let backup = try AccountBackup.load(from: url)
            pendingBackup = backup
            showRestoreReview = true
        } catch {
            errorMessage = (error as? AccountBackupError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func restoreReview(_ backup: AccountBackup) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Review backup before restoring").font(DesignTokens.heading)
            Text("Format \(backup.format) · version \(backup.version) · exported \(backup.exportedAt)")
                .font(.callout).foregroundColor(DesignTokens.secondaryText).textSelection(.enabled)
            VStack(alignment: .leading, spacing: 6) {
                LabeledContent("Profile", value: "\(backup.profile.name) (\(backup.profile.id))")
                LabeledContent("Projects", value: String(backup.conversations.projects.count))
                LabeledContent("Conversations", value: String(backup.conversations.sessions.count))
                LabeledContent("Messages", value: String(backup.conversations.messageCount))
                LabeledContent("Project memories", value: String(backup.conversations.memories.count))
                LabeledContent("Preferences", value: String(backup.preferences.count))
                LabeledContent("Integrity checksum", value: backup.checksum == nil ? "Not present (plain JSON)" : "Verified")
            }
            .font(.callout)
            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(DesignTokens.sidebar, in: RoundedRectangle(cornerRadius: 8))
            Text("Restore merges conversations and project memories; existing conversations stay. The backup’s profile name and preferences replace the current values. Provider keys and Keychain items are not touched. Existing data is preserved until the import transaction succeeds.")
                .font(.callout).foregroundColor(DesignTokens.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            if !vaultExists && (backup.conversations.sessions.isEmpty == false || backup.conversations.memories.isEmpty == false) {
                Text("This backup contains conversations but no vault exists. Create an encrypted vault in Privacy & Data first.")
                    .font(.callout).foregroundColor(.orange)
            }
            HStack {
                Spacer()
                Button("Cancel") { pendingBackup = nil; showRestoreReview = false }
                    .keyboardShortcut(.cancelAction)
                Button("Merge and Restore") { confirmRestore(backup) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(runner.active || (!vaultExists && (backup.conversations.sessions.isEmpty == false || backup.conversations.memories.isEmpty == false)))
            }
        }
        .padding(20).frame(width: 540)
    }

    private func confirmRestore(_ backup: AccountBackup) {
        showRestoreReview = false
        errorMessage = ""; status = ""
        let emptyVault = !vaultExists
        if emptyVault && backup.conversations.sessions.isEmpty && backup.conversations.memories.isEmpty {
            applyRestoredPreferences(backup, summary: "Restored profile and preferences. No conversations were in this backup.")
            pendingBackup = nil
            return
        }
        guard !emptyVault else {
            pendingBackup = nil
            errorMessage = "Create an encrypted vault in Privacy & Data before restoring conversations."
            return
        }
        do {
            let data = try JSONEncoder().encode(backup.conversations)
            let temp = FileManager.default.temporaryDirectory
                .appendingPathComponent("mars-account-import-\(UUID().uuidString).json")
            guard FileManager.default.createFile(atPath: temp.path, contents: data,
                                                 attributes: [.posixPermissions: 0o600]) else {
                throw AccountBackupError.io("could not create a temporary import file")
            }
            runner.accountImportBackup = backup
            runner.accountImportTemp = temp
            status = "Validating and merging conversations…"
            runner.run(["db", vault, "personal", "account-import", temp.path])
            if !runner.active { finishPending() }
        } catch {
            errorMessage = (error as? AccountBackupError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func finishPending() {
        if let url = runner.accountExportURL, let payload = runner.accountPayload {
            runner.accountExportURL = nil
            defer { runner.accountPayload = nil }
            do {
                let conversations = try JSONDecoder().decode(AccountConversations.self, from: Data(payload.utf8))
                try conversations.validate()
                let backup = AccountBackup.make(profile: profileStore.profile,
                                                preferences: AccountPreferences.capture(),
                                                conversations: conversations)
                try backup.write(to: url, includeChecksum: runner.accountExportChecksum)
                let kind = runner.accountExportChecksum ? "Backup" : "JSON export"
                status = "\(kind) saved to \(url.lastPathComponent). \(conversations.sessions.count) conversations, \(conversations.messageCount) messages, \(backup.preferences.count) preferences. No provider keys or Keychain items were included."
                errorMessage = ""
            } catch {
                errorMessage = (error as? AccountBackupError)?.errorDescription ?? error.localizedDescription
            }
            return
        }
        if let importBackup = runner.accountImportBackup, let importTemp = runner.accountImportTemp {
            runner.accountImportBackup = nil
            runner.accountImportTemp = nil
            let temp = importTemp
            defer { try? FileManager.default.removeItem(at: temp) }
            if !runner.errorText.isEmpty {
                errorMessage = runner.errorText
                status = ""
                pendingBackup = nil
                return
            }
            applyRestoredPreferences(importBackup, summary: runner.output.isEmpty ? "Backup restored." : runner.output)
            pendingBackup = nil
            return
        }
        if !runner.errorText.isEmpty {
            // Surface helper failures from an export/import started here.
            errorMessage = runner.errorText
            status = ""
            runner.accountExportURL = nil
            if let temp = runner.accountImportTemp { try? FileManager.default.removeItem(at: temp) }
            runner.accountImportTemp = nil
            runner.accountImportBackup = nil
        }
    }

    private func applyRestoredPreferences(_ backup: AccountBackup, summary: String) {
        do {
            _ = try AccountPreferences.apply(backup.preferences)
            profileStore.replace(with: backup.profile)
            NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: nil)
            TextSettings.shared.reload()
            MarsTheme.shared.reload()
            NotificationCenter.default.post(name: .marsVaultReady, object: nil)
            errorMessage = ""
            status = "Restored. \(summary) Existing conversations were kept; profile and preferences now match the backup. Provider keys and Keychain items were not touched."
        } catch {
            errorMessage = (error as? AccountBackupError)?.errorDescription ?? error.localizedDescription
        }
    }
}
