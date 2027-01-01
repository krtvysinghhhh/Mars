import AppKit
import CryptoKit
import Foundation
import SwiftUI
#if canImport(Sparkle)
import Sparkle
#endif

// MARK: - Installation Source & Homebrew Receipt Verification

enum MarsInstallSource: Equatable {
    case directDownload
    case homebrewCask(installedVersion: String, caskroomPath: String)
    case development

    var isHomebrew: Bool {
        if case .homebrewCask = self { return true }
        return false
    }

    var displayName: String {
        switch self {
        case .directDownload:
            return "Direct download (Sparkle 2)"
        case .homebrewCask(let ver, _):
            return "Homebrew Cask (\(ver))"
        case .development:
            return "Development build"
        }
    }

    /// Proves genuine Homebrew Cask ownership by verifying BOTH:
    /// 1. `<caskroom>/mars/.metadata` receipt exists, AND
    /// 2. `<caskroom>/mars/<version>/Mars.app` is a symlink resolving to the
    ///    exact canonical bundle path of the running app.
    static func detect(
        bundlePath: String = Bundle.main.bundlePath,
        caskroomRoots: [String] = ["/opt/homebrew/Caskroom/mars", "/usr/local/Caskroom/mars"],
        fileManager: FileManager = .default
    ) -> MarsInstallSource {
        let canonicalBundle = URL(fileURLWithPath: bundlePath).resolvingSymlinksInPath().standardizedFileURL.path

        for root in caskroomRoots {
            let metadataPath = (root as NSString).appendingPathComponent(".metadata")
            guard fileManager.fileExists(atPath: metadataPath),
                  let entries = try? fileManager.contentsOfDirectory(atPath: root) else {
                continue
            }
            for entry in entries where !entry.hasPrefix(".") {
                let candidateLink = ((root as NSString).appendingPathComponent(entry) as NSString)
                    .appendingPathComponent("Mars.app")
                guard let dest = try? fileManager.destinationOfSymbolicLink(atPath: candidateLink) else {
                    continue
                }
                let resolvedDest = URL(fileURLWithPath: dest).resolvingSymlinksInPath().standardizedFileURL.path
                if resolvedDest == canonicalBundle {
                    return .homebrewCask(installedVersion: entry, caskroomPath: root)
                }
            }
        }

        if canonicalBundle.contains("/target/")
            || canonicalBundle.contains("/tmp/")
            || canonicalBundle.contains("/T/")
            || canonicalBundle.contains("/Build/Products/") {
            return .development
        }
        return .directDownload
    }
}

// MARK: - Activity Coordination (Safe-to-Quit Gate)

enum UpdateActivityKind: String, CaseIterable, Hashable {
    case aiStreaming = "AI response streaming"
    case marsianTask = "Marsian task or subagent"
    case terminalSession = "Active terminal session"
    case gitOperation = "Git operation"
    case fileWrite = "File write"
    case databaseTransaction = "Encrypted vault transaction"
    case unsavedDraft = "Unsaved composer draft"
    case backupRestore = "Vault backup or restore"
    case cloudSync = "Firebase cloud sync"
    case pluginOrMCP = "Plugin or MCP operation"
    case localInference = "Local model inference"
}

@MainActor
final class UpdateActivityCoordinator: ObservableObject {
    static let shared = UpdateActivityCoordinator()

    @Published private(set) var activeKinds: Set<UpdateActivityKind> = []

    var isBusy: Bool { !activeKinds.isEmpty }

    var primaryReason: String? {
        guard !activeKinds.isEmpty else { return nil }
        let ordered = UpdateActivityKind.allCases.filter { activeKinds.contains($0) }
        guard let first = ordered.first else { return nil }
        if ordered.count == 1 {
            return "\(first.rawValue) in progress"
        }
        return "\(first.rawValue) and \(ordered.count - 1) other active task(s)"
    }

    func set(_ kind: UpdateActivityKind, active: Bool) {
        if active {
            activeKinds.insert(kind)
        } else {
            activeKinds.remove(kind)
        }
    }
}

// MARK: - Semantic Version & Build Comparison

struct MarsSemVer: Comparable, Equatable {
    let major: Int
    let minor: Int
    let patch: Int
    let prerelease: String?

    init?(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let stripped = trimmed.hasPrefix("v") ? String(trimmed.dropFirst()) : trimmed
        let parts = stripped.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let core = parts[0].split(separator: ".")
        guard core.count >= 2, core.count <= 3,
              let maj = Int(core[0]),
              let min = Int(core[1]) else {
            return nil
        }
        let pat = core.count == 3 ? Int(core[2]) : 0
        guard let patVal = pat, maj >= 0, min >= 0, patVal >= 0 else { return nil }
        self.major = maj
        self.minor = min
        self.patch = patVal
        self.prerelease = parts.count > 1 && !parts[1].isEmpty ? String(parts[1]) : nil
    }

    static func < (lhs: MarsSemVer, rhs: MarsSemVer) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }
        switch (lhs.prerelease, rhs.prerelease) {
        case (nil, nil): return false
        case (_?, nil): return true
        case (nil, _?): return false
        case (let l?, let r?): return l.localizedStandardCompare(r) == .orderedAscending
        }
    }

    static func isNewer(
        candidateVersion: String,
        candidateBuild: Int,
        currentVersion: String,
        currentBuild: Int
    ) -> Bool {
        guard let cand = MarsSemVer(candidateVersion),
              let curr = MarsSemVer(currentVersion) else {
            return candidateBuild > currentBuild
        }
        if cand != curr {
            return cand > curr
        }
        return candidateBuild > currentBuild
    }

    static func satisfiesMinimumOS(
        _ minOS: String,
        current: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion
    ) -> Bool {
        guard !minOS.isEmpty else { return true }
        let parts = minOS.split(separator: ".").compactMap { Int($0) }
        guard !parts.isEmpty else { return true }
        let reqMajor = parts[0]
        let reqMinor = parts.count > 1 ? parts[1] : 0
        let reqPatch = parts.count > 2 ? parts[2] : 0
        if current.majorVersion != reqMajor { return current.majorVersion > reqMajor }
        if current.minorVersion != reqMinor { return current.minorVersion > reqMinor }
        return current.patchVersion >= reqPatch
    }
}

// MARK: - Appcast Model & Sparkle 2 XML Parser

struct AppcastRelease: Equatable, Identifiable {
    var id: String { "\(shortVersion)-\(buildNumber)" }
    let title: String
    let shortVersion: String
    let buildNumber: Int
    let minimumSystemVersion: String
    let architecture: String
    let downloadURL: URL
    let lengthBytes: Int64
    let edSignature: String
    let sha256: String
    let releaseNotes: String
    let releaseNotesURL: URL?
    let pubDate: String
}

final class SparkleAppcastParser: NSObject, XMLParserDelegate {
    private var releases: [AppcastRelease] = []
    private var inItem = false
    private var currentElement = ""
    private var textBuffer = ""

    private var title = ""
    private var shortVersion = ""
    private var buildNumber = 0
    private var minOS = "13.0"
    private var architecture = "arm64"
    private var downloadURLString = ""
    private var lengthBytes: Int64 = 0
    private var edSignature = ""
    private var sha256 = ""
    private var releaseNotes = ""
    private var releaseNotesLink = ""
    private var pubDate = ""

    static func parse(data: Data) throws -> [AppcastRelease] {
        let parser = SparkleAppcastParser()
        let xml = XMLParser(data: data)
        xml.delegate = parser
        xml.shouldProcessNamespaces = false
        guard xml.parse() else {
            throw NSError(
                domain: "MarsUpdater",
                code: 101,
                userInfo: [NSLocalizedDescriptionKey: "Invalid appcast XML feed."]
            )
        }
        return parser.releases
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        currentElement = elementName
        textBuffer = ""
        if elementName == "item" {
            inItem = true
            title = ""
            shortVersion = ""
            buildNumber = 0
            minOS = "13.0"
            architecture = "arm64"
            downloadURLString = ""
            lengthBytes = 0
            edSignature = ""
            sha256 = ""
            releaseNotes = ""
            releaseNotesLink = ""
            pubDate = ""
        } else if inItem && elementName == "enclosure" {
            downloadURLString = attributeDict["url"] ?? ""
            lengthBytes = Int64(attributeDict["length"] ?? "0") ?? 0
            if let sig = attributeDict["sparkle:edSignature"], !sig.isEmpty { edSignature = sig }
            if let v = attributeDict["sparkle:version"], let b = Int(v) { buildNumber = b }
            if let sv = attributeDict["sparkle:shortVersionString"], !sv.isEmpty { shortVersion = sv }
            if let arch = attributeDict["mars:arch"], !arch.isEmpty { architecture = arch }
            if let sum = attributeDict["mars:sha256"], !sum.isEmpty { sha256 = sum }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inItem { textBuffer += string }
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        if inItem, let str = String(data: CDATABlock, encoding: .utf8) { textBuffer += str }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        guard inItem else { return }
        let value = textBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        switch elementName {
        case "title": title = value
        case "sparkle:shortVersionString": if !value.isEmpty { shortVersion = value }
        case "sparkle:version": if let b = Int(value) { buildNumber = b }
        case "sparkle:minimumSystemVersion": if !value.isEmpty { minOS = value }
        case "sparkle:releaseNotesLink": releaseNotesLink = value
        case "mars:arch": if !value.isEmpty { architecture = value }
        case "mars:sha256": if !value.isEmpty { sha256 = value }
        case "description": releaseNotes = Self.stripHTML(value)
        case "pubDate": pubDate = value
        case "item":
            inItem = false
            if !shortVersion.isEmpty, buildNumber > 0, let url = URL(string: downloadURLString) {
                releases.append(
                    AppcastRelease(
                        title: title.isEmpty ? "Mars \(shortVersion)" : title,
                        shortVersion: shortVersion,
                        buildNumber: buildNumber,
                        minimumSystemVersion: minOS,
                        architecture: architecture,
                        downloadURL: url,
                        lengthBytes: lengthBytes,
                        edSignature: edSignature,
                        sha256: sha256,
                        releaseNotes: releaseNotes,
                        releaseNotesURL: URL(string: releaseNotesLink),
                        pubDate: pubDate
                    )
                )
            }
        default: break
        }
        textBuffer = ""
    }

    static func stripHTML(_ html: String) -> String {
        let withNewlines = html
            .replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: .regularExpression)
            .replacingOccurrences(of: "</(p|li|h[1-6]|div)>", with: "\n", options: .regularExpression)
            .replacingOccurrences(of: "<li>", with: "• ", options: .caseInsensitive)
        let stripped = withNewlines.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        let decoded = stripped
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
        return decoded
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }
}

// MARK: - Cryptographic & Archive Security Verification

enum UpdateVerificationError: LocalizedError, Equatable {
    case missingPublicKey
    case invalidPublicKey
    case missingSignature
    case invalidSignatureFormat
    case signatureMismatch
    case sha256Mismatch
    case insecureTransport
    case unsupportedArchitecture(String)
    case unsupportedOS(String)
    case downgradeRejected
    case unsafeArchiveEntry(String)

    var errorDescription: String? {
        switch self {
        case .missingPublicKey:
            return "This build does not have a configured Sparkle EdDSA public key."
        case .invalidPublicKey:
            return "The configured Sparkle EdDSA public key is invalid."
        case .missingSignature:
            return "The update metadata is missing a required EdDSA signature."
        case .invalidSignatureFormat:
            return "The update EdDSA signature could not be decoded."
        case .signatureMismatch:
            return "Update signature verification failed. The download was rejected."
        case .sha256Mismatch:
            return "Update checksum verification failed. The download may be corrupted."
        case .insecureTransport:
            return "Updates must be served over HTTPS."
        case .unsupportedArchitecture(let arch):
            return "This update targets \(arch) and is incompatible with Apple Silicon."
        case .unsupportedOS(let minOS):
            return "This update requires macOS \(minOS) or later."
        case .downgradeRejected:
            return "Update rejected because it is not newer than the installed version."
        case .unsafeArchiveEntry(let path):
            return "Archive rejected due to unsafe entry path: \(path)"
        }
    }
}

struct UpdateSignatureVerifier {
    static func validateTransport(_ url: URL, allowLoopbackHTTP: Bool = false) throws {
        guard let scheme = url.scheme?.lowercased() else {
            throw UpdateVerificationError.insecureTransport
        }
        if scheme == "https" { return }
        if allowLoopbackHTTP,
           scheme == "http",
           let host = url.host?.lowercased(),
           host == "127.0.0.1" || host == "localhost" || host == "::1" {
            return
        }
        throw UpdateVerificationError.insecureTransport
    }

    static func validateEligibility(
        release: AppcastRelease,
        currentVersion: String,
        currentBuild: Int,
        currentOS: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion,
        hostArch: String = Self.currentArchitecture()
    ) throws {
        guard MarsSemVer.isNewer(
            candidateVersion: release.shortVersion,
            candidateBuild: release.buildNumber,
            currentVersion: currentVersion,
            currentBuild: currentBuild
        ) else {
            throw UpdateVerificationError.downgradeRejected
        }
        if !release.architecture.isEmpty && release.architecture != "universal" && release.architecture != hostArch {
            throw UpdateVerificationError.unsupportedArchitecture(release.architecture)
        }
        if !MarsSemVer.satisfiesMinimumOS(release.minimumSystemVersion, current: currentOS) {
            throw UpdateVerificationError.unsupportedOS(release.minimumSystemVersion)
        }
    }

    static func verifyArchive(
        fileURL: URL,
        edSignatureBase64: String,
        publicKeyBase64: String,
        expectedSHA256: String
    ) throws {
        guard !publicKeyBase64.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw UpdateVerificationError.missingPublicKey
        }
        guard let keyData = Data(base64Encoded: publicKeyBase64.trimmingCharacters(in: .whitespacesAndNewlines)),
              let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData) else {
            throw UpdateVerificationError.invalidPublicKey
        }
        guard !edSignatureBase64.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw UpdateVerificationError.missingSignature
        }
        guard let sigData = Data(base64Encoded: edSignatureBase64.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw UpdateVerificationError.invalidSignatureFormat
        }

        let archiveData = try Data(contentsOf: fileURL, options: .mappedIfSafe)
        if !expectedSHA256.isEmpty {
            let digest = SHA256.hash(data: archiveData).map { String(format: "%02x", $0) }.joined()
            if digest.lowercased() != expectedSHA256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                throw UpdateVerificationError.sha256Mismatch
            }
        }
        guard publicKey.isValidSignature(sigData, for: archiveData) else {
            throw UpdateVerificationError.signatureMismatch
        }
    }

    /// Rejects zip archives containing `..` traversal or absolute paths.
    static func validateArchiveEntries(_ entryPaths: [String]) throws {
        for raw in entryPaths {
            if raw.hasPrefix("/") || raw.hasPrefix("\\") {
                throw UpdateVerificationError.unsafeArchiveEntry(raw)
            }
            let components = raw.split(separator: "/")
            if components.contains("..") {
                throw UpdateVerificationError.unsafeArchiveEntry(raw)
            }
        }
    }

    static func currentArchitecture() -> String {
        #if arch(arm64)
        return "arm64"
        #else
        return "x86_64"
        #endif
    }
}

// MARK: - Official Sparkle 2 User Driver & Updater Delegate

#if canImport(Sparkle)
@MainActor
final class MarsSparkleUpdaterDelegate: NSObject, SPUUpdaterDelegate {
    let buildChannel: String

    init(buildChannel: String) {
        self.buildChannel = buildChannel
    }

    func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        // Production stable builds use the default channel only.
        // Non-stable development builds opt into the "development" channel to stay isolated.
        if buildChannel == "stable" || buildChannel == "main" {
            return []
        }
        return ["development"]
    }
}

@MainActor
final class MarsSparkleUserDriver: NSObject, SPUUserDriver {
    weak var manager: SoftwareUpdateManager?
    private var pendingChoiceReply: ((SPUUserUpdateChoice) -> Void)?
    private var pendingInstallReply: ((SPUUserUpdateChoice) -> Void)?
    private var downloadCancelHandler: (() -> Void)?
    private var expectedBytes: Int64 = 0
    private var receivedBytes: Int64 = 0

    func triggerInstallChoice() {
        let reply = pendingChoiceReply
        pendingChoiceReply = nil
        reply?(.install)
    }

    func triggerDismissChoice() {
        let reply = pendingChoiceReply
        pendingChoiceReply = nil
        reply?(.dismiss)
    }

    func triggerCancelDownload() {
        let cancel = downloadCancelHandler
        downloadCancelHandler = nil
        cancel?()
    }

    func triggerInstallAndRelaunch() -> Bool {
        guard let reply = pendingInstallReply else { return false }
        pendingInstallReply = nil
        reply(.install)
        return true
    }

    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        let autoCheck = manager?.autoCheckEnabled ?? true
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: autoCheck, sendSystemProfile: false))
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        downloadCancelHandler = cancellation
        manager?.state = .checking
    }

    func showUpdateFound(
        with appcastItem: SUAppcastItem,
        state: SPUUserUpdateState,
        reply: @escaping (SPUUserUpdateChoice) -> Void
    ) {
        let release = AppcastRelease(
            title: appcastItem.title ?? "Mars \(appcastItem.displayVersionString)",
            shortVersion: appcastItem.displayVersionString,
            buildNumber: Int(appcastItem.versionString) ?? 0,
            minimumSystemVersion: appcastItem.minimumSystemVersion ?? "13.0",
            architecture: "arm64",
            downloadURL: appcastItem.fileURL ?? SoftwareUpdateManager.defaultReleasesPageURL,
            lengthBytes: Int64(appcastItem.contentLength),
            edSignature: "",
            sha256: "",
            releaseNotes: SparkleAppcastParser.stripHTML(appcastItem.itemDescription ?? ""),
            releaseNotesURL: appcastItem.releaseNotesURL,
            pubDate: appcastItem.dateString ?? ""
        )
        manager?.lastCheckTimestamp = Date().timeIntervalSince1970
        manager?.persistPendingRelease(release)

        if state.stage == .installing {
            pendingInstallReply = reply
            let reason = UpdateActivityCoordinator.shared.primaryReason
            manager?.state = .readyToRestart(release, deferredReason: reason)
            return
        }

        pendingChoiceReply = reply
        manager?.state = .available(release)
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {
        guard let text = String(data: downloadData.data, encoding: .utf8),
              let current = manager?.availableRelease else { return }
        let updated = AppcastRelease(
            title: current.title,
            shortVersion: current.shortVersion,
            buildNumber: current.buildNumber,
            minimumSystemVersion: current.minimumSystemVersion,
            architecture: current.architecture,
            downloadURL: current.downloadURL,
            lengthBytes: current.lengthBytes,
            edSignature: current.edSignature,
            sha256: current.sha256,
            releaseNotes: SparkleAppcastParser.stripHTML(text),
            releaseNotesURL: current.releaseNotesURL,
            pubDate: current.pubDate
        )
        if case .available = manager?.state {
            manager?.state = .available(updated)
        }
    }

    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: Error) {}

    func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) {
        manager?.lastCheckTimestamp = Date().timeIntervalSince1970
        manager?.clearPendingRelease()
        manager?.state = .upToDate
        acknowledgement()
    }

    func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
        manager?.state = .failed(error.localizedDescription, manager?.availableRelease)
        acknowledgement()
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        downloadCancelHandler = cancellation
        expectedBytes = 0
        receivedBytes = 0
        if let rel = manager?.availableRelease {
            manager?.state = .downloading(rel, 0, 0, rel.lengthBytes)
        }
    }

    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
        expectedBytes = Int64(expectedContentLength)
    }

    func showDownloadDidReceiveData(ofLength length: UInt64) {
        receivedBytes += Int64(length)
        if let rel = manager?.availableRelease {
            let total = expectedBytes > 0 ? expectedBytes : rel.lengthBytes
            let progress = total > 0 ? min(1.0, max(0.0, Double(receivedBytes) / Double(total))) : 0
            manager?.state = .downloading(rel, progress, receivedBytes, total)
        }
    }

    func showDownloadDidStartExtractingUpdate() {
        downloadCancelHandler = nil
        if let rel = manager?.availableRelease {
            manager?.state = .verifying(rel)
        }
    }

    func showExtractionReceivedProgress(_ progress: Double) {
        if let rel = manager?.availableRelease {
            manager?.state = .verifying(rel)
        }
    }

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        pendingInstallReply = reply
        if let rel = manager?.availableRelease {
            let reason = UpdateActivityCoordinator.shared.primaryReason
            manager?.state = .readyToRestart(rel, deferredReason: reason)
        }
    }

    func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool, retryTerminatingApplication: @escaping () -> Void) {
        if let rel = manager?.availableRelease {
            manager?.state = .verifying(rel)
        }
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        manager?.clearPendingRelease()
        acknowledgement()
    }

    func dismissUpdateInstallation() {
        downloadCancelHandler = nil
        pendingChoiceReply = nil
        pendingInstallReply = nil
    }
}
#endif

// MARK: - Software Update Manager

enum UpdateState: Equatable {
    case idle
    case checking
    case upToDate
    case available(AppcastRelease)
    case downloading(AppcastRelease, Double, Int64, Int64)
    case verifying(AppcastRelease)
    case readyToRestart(AppcastRelease, deferredReason: String?)
    case installingHomebrew(AppcastRelease)
    case failed(String, AppcastRelease?)
}

@MainActor
final class SoftwareUpdateManager: ObservableObject {
    static let shared = SoftwareUpdateManager()

    static let defaultFeedURLString = "https://marsbykrtvysingh.web.app/appcast.xml"
    static let defaultReleasesPageURL = URL(string: "https://github.com/krtvysinghhhh/Mars/releases")!
    static let checkIntervalSeconds: TimeInterval = 6 * 60 * 60 // 6 hours

    @Published var state: UpdateState = .idle

    @AppStorage("mars.updates.autoCheck") var autoCheckEnabled = true {
        didSet { syncSparklePreferences() }
    }
    @AppStorage("mars.updates.autoInstall") var autoInstallEnabled = true {
        didSet { syncSparklePreferences() }
    }
    @AppStorage("mars.updates.lastCheck") var lastCheckTimestamp: Double = 0
    @AppStorage("mars.updates.dismissedVersion") var dismissedVersion = ""
    @AppStorage("mars.updates.pendingVersion") var pendingVersion = ""
    @AppStorage("mars.updates.pendingBuild") var pendingBuild = 0

    let installSource: MarsInstallSource
    let currentVersion: String
    let currentBuild: Int
    let buildChannel: String
    let feedURL: URL
    let publicEDKey: String
    let allowLoopbackHTTP: Bool
    let activityCoordinator: UpdateActivityCoordinator

    private var activeCheckTask: Task<Void, Never>?
    private var schedulerTask: Task<Void, Never>?

    #if canImport(Sparkle)
    private var sparkleUpdater: SPUUpdater?
    private var sparkleDriver: MarsSparkleUserDriver?
    private var sparkleDelegate: MarsSparkleUpdaterDelegate?
    #endif

    init(
        installSource: MarsInstallSource = MarsInstallSource.detect(),
        currentVersion: String = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.3.1",
        currentBuild: Int = Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0") ?? 0,
        buildChannel: String = Bundle.main.infoDictionary?["MarsBuildChannel"] as? String ?? "development",
        feedURL: URL? = nil,
        publicEDKey: String? = nil,
        allowLoopbackHTTP: Bool = false,
        activityCoordinator: UpdateActivityCoordinator? = nil
    ) {
        self.installSource = installSource
        self.currentVersion = currentVersion
        self.currentBuild = currentBuild
        self.buildChannel = buildChannel
        let infoFeed = Bundle.main.infoDictionary?["SUFeedURL"] as? String
        self.feedURL = feedURL
            ?? infoFeed.flatMap { URL(string: $0) }
            ?? URL(string: Self.defaultFeedURLString)!
        self.publicEDKey = publicEDKey
            ?? (Bundle.main.infoDictionary?["SUPublicEDKey"] as? String ?? "")
        self.allowLoopbackHTTP = allowLoopbackHTTP
        self.activityCoordinator = activityCoordinator ?? .shared

        #if canImport(Sparkle) && !MARS_RUNNER_TEST && !MARS_UPDATER_TEST
        if installSource == .directDownload && !self.publicEDKey.isEmpty {
            let driver = MarsSparkleUserDriver()
            driver.manager = self
            let delegate = MarsSparkleUpdaterDelegate(buildChannel: buildChannel)
            let updater = SPUUpdater(
                hostBundle: Bundle.main,
                applicationBundle: Bundle.main,
                userDriver: driver,
                delegate: delegate
            )
            updater.automaticallyChecksForUpdates = autoCheckEnabled
            updater.automaticallyDownloadsUpdates = autoInstallEnabled
            updater.updateCheckInterval = Self.checkIntervalSeconds
            do {
                try updater.start()
                self.sparkleDriver = driver
                self.sparkleDelegate = delegate
                self.sparkleUpdater = updater
            } catch {
                // Sparkle refuses to start on misconfigured bundles (fail-closed).
                self.sparkleUpdater = nil
            }
        }
        #endif
    }

    var isBusy: Bool { activityCoordinator.isBusy }
    var busyDescription: String? { activityCoordinator.primaryReason }

    var usesSparkleEngine: Bool {
        #if canImport(Sparkle)
        return sparkleUpdater != nil
        #else
        return false
        #endif
    }

    var availableRelease: AppcastRelease? {
        switch state {
        case .available(let r),
             .downloading(let r, _, _, _),
             .verifying(let r),
             .readyToRestart(let r, _),
             .installingHomebrew(let r):
            return r
        case .failed(_, let r):
            return r
        case .idle, .checking, .upToDate:
            return nil
        }
    }

    var shouldShowSidebarIndicator: Bool {
        guard let release = availableRelease else { return false }
        if case .readyToRestart = state { return true }
        if case .downloading = state { return true }
        if case .verifying = state { return true }
        if case .installingHomebrew = state { return true }
        return dismissedVersion != release.shortVersion
    }

    var isUpdateReady: Bool {
        if case .readyToRestart = state { return true }
        return false
    }

    var lastCheckDate: Date? {
        lastCheckTimestamp > 0 ? Date(timeIntervalSince1970: lastCheckTimestamp) : nil
    }

    var lastCheckFormatted: String {
        guard let date = lastCheckDate else { return "Never" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: Date())
    }

    func persistPendingRelease(_ release: AppcastRelease) {
        pendingVersion = release.shortVersion
        pendingBuild = release.buildNumber
    }

    func clearPendingRelease() {
        pendingVersion = ""
        pendingBuild = 0
    }

    private func syncSparklePreferences() {
        #if canImport(Sparkle)
        sparkleUpdater?.automaticallyChecksForUpdates = autoCheckEnabled
        sparkleUpdater?.automaticallyDownloadsUpdates = installSource == .directDownload && autoInstallEnabled
        #endif
    }

    func startBackgroundSchedule() {
        #if MARS_RUNNER_TEST || MARS_UPDATER_TEST
        return
        #else
        guard schedulerTask == nil else { return }
        if usesSparkleEngine { return } // Sparkle's built-in scheduler owns background checks.
        schedulerTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            while !Task.isCancelled {
                guard let self else { return }
                if self.autoCheckEnabled {
                    await self.checkForUpdates(userInitiated: false)
                }
                try? await Task.sleep(nanoseconds: UInt64(Self.checkIntervalSeconds * 1_000_000_000))
            }
        }
        #endif
    }

    func stopBackgroundSchedule() {
        schedulerTask?.cancel()
        schedulerTask = nil
    }

    func dismissCurrentUpdate() {
        if let release = availableRelease {
            dismissedVersion = release.shortVersion
        }
        #if canImport(Sparkle)
        sparkleDriver?.triggerDismissChoice()
        #endif
    }

    func checkForUpdates(userInitiated: Bool) async {
        // Production direct-download path: delegate directly to official Sparkle 2.
        #if canImport(Sparkle)
        if let updater = sparkleUpdater, installSource == .directDownload {
            if userInitiated {
                updater.checkForUpdates()
            } else {
                updater.checkForUpdatesInBackground()
            }
            return
        }
        #endif

        // Single-flight guard for Homebrew Cask or test/dev feed checks.
        if activeCheckTask != nil { return }
        switch state {
        case .checking, .downloading, .verifying, .installingHomebrew:
            return
        case .readyToRestart:
            if !userInitiated { return }
        default:
            break
        }

        if userInitiated { state = .checking }

        let task = Task { [weak self] in
            guard let self else { return }
            defer { self.activeCheckTask = nil }
            do {
                if case .homebrewCask(let installedVer, _) = self.installSource {
                    try await self.checkHomebrewCaskUpdate(installedVersion: installedVer)
                    return
                }

                try UpdateSignatureVerifier.validateTransport(self.feedURL, allowLoopbackHTTP: self.allowLoopbackHTTP)
                var request = URLRequest(url: self.feedURL)
                request.cachePolicy = .reloadIgnoringLocalCacheData
                request.timeoutInterval = 20
                request.setValue(
                    "Mars/\(self.currentVersion) (macOS; \(UpdateSignatureVerifier.currentArchitecture()))",
                    forHTTPHeaderField: "User-Agent"
                )

                let (data, response) = try await URLSession.shared.data(for: request)
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    throw NSError(
                        domain: "MarsUpdater",
                        code: http.statusCode,
                        userInfo: [NSLocalizedDescriptionKey: "Update server returned HTTP \(http.statusCode)."]
                    )
                }

                let releases = try SparkleAppcastParser.parse(data: data)
                self.lastCheckTimestamp = Date().timeIntervalSince1970

                let eligible = releases.filter { rel in
                    (try? UpdateSignatureVerifier.validateEligibility(
                        release: rel,
                        currentVersion: self.currentVersion,
                        currentBuild: self.currentBuild
                    )) != nil
                }

                let newest = eligible.sorted { lhs, rhs in
                    MarsSemVer.isNewer(
                        candidateVersion: lhs.shortVersion,
                        candidateBuild: lhs.buildNumber,
                        currentVersion: rhs.shortVersion,
                        currentBuild: rhs.buildNumber
                    )
                }.first

                if let release = newest {
                    if self.dismissedVersion != release.shortVersion {
                        self.dismissedVersion = ""
                    }
                    self.persistPendingRelease(release)
                    self.state = .available(release)
                } else {
                    self.clearPendingRelease()
                    self.state = .upToDate
                }
            } catch {
                if userInitiated {
                    self.state = .failed(Self.sanitizeError(error), self.availableRelease)
                }
            }
        }
        activeCheckTask = task
        await task.value
    }

    /// Queries the actual published Homebrew Cask version (fixed argv, never sudo).
    private func checkHomebrewCaskUpdate(installedVersion: String) async throws {
        let brewPath = Self.locateBrewExecutable()
        guard let brewPath else {
            throw NSError(
                domain: "MarsUpdater",
                code: 201,
                userInfo: [NSLocalizedDescriptionKey: "Homebrew executable not found."]
            )
        }

        let (exitCode, data) = await Task.detached(priority: .userInitiated) { () -> (Int32, Data) in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: brewPath)
            proc.arguments = ["info", "--cask", "--json=v2", "krtvysinghhhh/mars/mars"]
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = FileHandle.nullDevice
            do {
                try proc.run()
                proc.waitUntilExit()
                return (proc.terminationStatus, pipe.fileHandleForReading.readDataToEndOfFile())
            } catch {
                return (-1, Data())
            }
        }.value

        guard exitCode == 0,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let casks = json["casks"] as? [[String: Any]],
              let cask = casks.first,
              let remoteVersion = cask["version"] as? String else {
            throw NSError(
                domain: "MarsUpdater",
                code: 202,
                userInfo: [NSLocalizedDescriptionKey: "Could not query Homebrew Cask version."]
            )
        }

        self.lastCheckTimestamp = Date().timeIntervalSince1970
        let isNewer = MarsSemVer.isNewer(
            candidateVersion: remoteVersion,
            candidateBuild: 1,
            currentVersion: installedVersion,
            currentBuild: 0
        )
        if isNewer {
            let release = AppcastRelease(
                title: "Mars \(remoteVersion)",
                shortVersion: remoteVersion,
                buildNumber: currentBuild + 1,
                minimumSystemVersion: "13.0",
                architecture: "arm64",
                downloadURL: Self.defaultReleasesPageURL,
                lengthBytes: 0,
                edSignature: "",
                sha256: "",
                releaseNotes: "Available via Homebrew Cask (krtvysinghhhh/mars/mars \(remoteVersion)).",
                releaseNotesURL: Self.defaultReleasesPageURL,
                pubDate: ""
            )
            persistPendingRelease(release)
            state = .available(release)
        } else {
            clearPendingRelease()
            state = .upToDate
        }
    }

    func startUpdate(_ release: AppcastRelease) {
        if installSource.isHomebrew {
            Task { await runHomebrewUpgrade(release: release) }
            return
        }
        #if canImport(Sparkle)
        if usesSparkleEngine {
            sparkleDriver?.triggerInstallChoice()
            return
        }
        #endif
        // Fail closed if direct-download build lacks a configured Sparkle EdDSA key.
        state = .failed(
            "In-app updates require a release build signed with a Sparkle EdDSA public key.",
            release
        )
    }

    func cancelDownload() {
        #if canImport(Sparkle)
        sparkleDriver?.triggerCancelDownload()
        #endif
        if let rel = availableRelease {
            state = .available(rel)
        } else {
            state = .idle
        }
    }

    /// Triggers Sparkle 2's native install-and-relaunch ONLY when no Mars activity is running.
    func restartAndInstall() -> Bool {
        if isBusy {
            if let rel = availableRelease {
                state = .readyToRestart(rel, deferredReason: busyDescription ?? "Finish active work before restarting.")
            }
            return false
        }
        #if canImport(Sparkle)
        if let driver = sparkleDriver, driver.triggerInstallAndRelaunch() {
            return true
        }
        #endif
        if installSource.isHomebrew {
            // Relaunch newly upgraded /Applications/Mars.app cleanly.
            let config = NSWorkspace.OpenConfiguration()
            config.createsNewApplicationInstance = true
            NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config) { _, _ in
                Task { @MainActor in NSApplication.shared.terminate(nil) }
            }
            return true
        }
        return false
    }

    func runHomebrewUpgrade(release: AppcastRelease) async {
        guard case .homebrewCask(let beforeVersion, let caskroomPath) = installSource else { return }
        if isBusy {
            state = .failed("Finish active tasks (\(busyDescription ?? "busy")) before upgrading with Homebrew.", release)
            return
        }
        guard let brewPath = Self.locateBrewExecutable() else {
            state = .failed("Homebrew was not found. Run: brew upgrade --cask mars", release)
            return
        }

        state = .installingHomebrew(release)

        let result: (Int32, String) = await Task.detached(priority: .userInitiated) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: brewPath)
            // Fixed arguments only — never interpolate remote metadata or invoke sudo.
            proc.arguments = ["upgrade", "--cask", "mars"]
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = pipe
            do {
                try proc.run()
                proc.waitUntilExit()
                let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                return (proc.terminationStatus, output)
            } catch {
                return (-1, error.localizedDescription)
            }
        }.value

        guard result.0 == 0 else {
            let lastLine = result.1
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .last(where: { !$0.isEmpty }) ?? "Homebrew upgrade exited with code \(result.0)."
            state = .failed(lastLine, release)
            return
        }

        // Verify the Caskroom actually contains a newer version than before — never claim false success.
        let afterSource = MarsInstallSource.detect(caskroomRoots: [caskroomPath])
        if case .homebrewCask(let afterVersion, _) = afterSource, afterVersion != beforeVersion {
            state = .readyToRestart(release, deferredReason: nil)
        } else {
            state = .failed(
                "Homebrew completed, but Caskroom version remained \(beforeVersion). Run `brew update && brew upgrade --cask mars`.",
                release
            )
        }
    }

    func copyHomebrewUpgradeCommand() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("brew upgrade --cask mars", forType: .string)
    }

    private static func locateBrewExecutable() -> String? {
        for path in ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"] {
            if FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        return nil
    }

    private static func sanitizeError(_ error: Error) -> String {
        if let localized = error as? LocalizedError, let desc = localized.errorDescription, !desc.isEmpty {
            return desc
        }
        let raw = error.localizedDescription
        return raw.count > 180 ? String(raw.prefix(180)) + "…" : raw
    }
}

// MARK: - Sidebar Update Indicator

struct SidebarUpdateIndicator: View {
    @ObservedObject var updater: SoftwareUpdateManager
    let compact: Bool
    @State private var showPopover = false

    var body: some View {
        if updater.shouldShowSidebarIndicator, let release = updater.availableRelease {
            Group {
                if compact {
                    compactButton(release: release)
                } else {
                    expandedRow(release: release)
                }
            }
            .popover(isPresented: $showPopover, arrowEdge: .trailing) {
                UpdatePopoverView(updater: updater, isPresented: $showPopover)
            }
        }
    }

    private func compactButton(release: AppcastRelease) -> some View {
        Button {
            showPopover.toggle()
        } label: {
            Image(systemName: updater.isUpdateReady ? "arrow.clockwise.circle" : "arrow.down.circle")
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(.primary)
                .frame(width: SidebarMetrics.iconColumn, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(updater.isUpdateReady ? "Update ready — Mars \(release.shortVersion)" : "Update available — Mars \(release.shortVersion)")
        .accessibilityLabel(updater.isUpdateReady ? "Update ready, Mars \(release.shortVersion)" : "Update available, Mars \(release.shortVersion)")
    }

    private func expandedRow(release: AppcastRelease) -> some View {
        Button {
            showPopover.toggle()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: updater.isUpdateReady ? "arrow.clockwise.circle" : "arrow.down.circle")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.secondary)
                    .frame(width: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(updater.isUpdateReady ? "Update ready" : "Update available")
                        .font(.caption.weight(.medium))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                    Text("v\(release.shortVersion)")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Text(updater.isUpdateReady ? "Restart" : "Update")
                    .font(.caption.weight(.medium))
                    .foregroundColor(.accentColor)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.primary.opacity(0.05))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(updater.isUpdateReady ? "Update ready" : "Update available"), Mars \(release.shortVersion)")
        .accessibilityHint("Opens software update details")
    }
}

// MARK: - Anchored Update Popover

struct UpdatePopoverView: View {
    @ObservedObject var updater: SoftwareUpdateManager
    @Binding var isPresented: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerSection
            Divider()
            releaseNotesSection
            statusAndActionsSection
        }
        .padding(16)
        .frame(minWidth: 310, idealWidth: 336, maxWidth: 360)
    }

    private var headerSection: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "arrow.down.circle")
                .font(.title2)
                .foregroundColor(.primary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Mars")
                    .font(.headline)
                if let release = updater.availableRelease {
                    Text("Version \(updater.currentVersion) → \(release.shortVersion)")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                    if release.lengthBytes > 0 {
                        Text(ByteCountFormatter.string(fromByteCount: release.lengthBytes, countStyle: .file))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                } else {
                    Text("Version \(updater.currentVersion)")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
            }
            Spacer()
        }
    }

    @ViewBuilder
    private var releaseNotesSection: some View {
        if let release = updater.availableRelease {
            VStack(alignment: .leading, spacing: 6) {
                Text("Release notes")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary)
                ScrollView {
                    Text(release.releaseNotes.isEmpty ? "Bug fixes and stability improvements." : release.releaseNotes)
                        .font(.callout)
                        .foregroundColor(.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .frame(maxHeight: 140)
            }
        }
    }

    @ViewBuilder
    private var statusAndActionsSection: some View {
        switch updater.state {
        case .available(let release):
            if updater.installSource.isHomebrew {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Installed via Homebrew Cask. Upgrade with Homebrew to keep package ownership intact.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    HStack {
                        Button("Later") {
                            updater.dismissCurrentUpdate()
                            isPresented = false
                        }
                        Spacer()
                        Button("Copy command") {
                            updater.copyHomebrewUpgradeCommand()
                        }
                        Button("Upgrade now") {
                            updater.startUpdate(release)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            } else {
                HStack {
                    Button("Later") {
                        updater.dismissCurrentUpdate()
                        isPresented = false
                    }
                    Spacer()
                    Button("Update now") {
                        updater.startUpdate(release)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }

        case .downloading(_, let progress, let written, let total):
            VStack(alignment: .leading, spacing: 8) {
                ProgressView(value: progress)
                HStack {
                    if total > 0 {
                        Text("\(ByteCountFormatter.string(fromByteCount: written, countStyle: .file)) of \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        Text("Downloading update…")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    Button("Cancel") {
                        updater.cancelDownload()
                    }
                }
            }

        case .verifying:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Verifying signature and extracting…")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

        case .installingHomebrew:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Running brew upgrade --cask mars…")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

        case .readyToRestart(_, let deferredReason):
            VStack(alignment: .leading, spacing: 8) {
                if let reason = deferredReason ?? updater.busyDescription {
                    Label(reason, systemImage: "clock")
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else {
                    Label("Verified and ready to install.", systemImage: "checkmark.circle")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                HStack {
                    Button("Later") {
                        isPresented = false
                    }
                    Spacer()
                    Button("Restart and update") {
                        _ = updater.restartAndInstall()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(updater.isBusy)
                }
            }

        case .failed(let message, let release):
            VStack(alignment: .leading, spacing: 8) {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Later") {
                        isPresented = false
                    }
                    Spacer()
                    if let rel = release {
                        Button("Retry") {
                            updater.startUpdate(rel)
                        }
                        .buttonStyle(.borderedProminent)
                    } else {
                        Button("Retry") {
                            Task { await updater.checkForUpdates(userInitiated: true) }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }

        case .checking:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Checking for updates…")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

        case .idle, .upToDate:
            HStack {
                Text("Mars is up to date.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer()
                Button("Close") { isPresented = false }
            }
        }
    }
}

// MARK: - Settings → General Integration

struct SoftwareUpdatesSettingsSection: View {
    @ObservedObject var updater = SoftwareUpdateManager.shared
    @State private var showPopover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Software Updates").font(.headline)

            Toggle("Automatically check for updates", isOn: $updater.autoCheckEnabled)

            Toggle("Automatically download and install updates", isOn: $updater.autoInstallEnabled)
                .disabled(updater.installSource.isHomebrew)

            if updater.installSource.isHomebrew {
                Text("Mars is managed by Homebrew Cask. Sparkle automatic replacement is disabled to preserve Homebrew ownership. Use Upgrade now or run `brew upgrade --cask mars`.")
                    .font(.caption)
                    .foregroundColor(DesignTokens.secondaryText)
            }

            HStack(spacing: 10) {
                Button("Check for updates now") {
                    Task { await updater.checkForUpdates(userInitiated: true) }
                }
                .disabled(updater.state == .checking)

                if let rel = updater.availableRelease {
                    Button(updater.isUpdateReady ? "Restart and update (\(rel.shortVersion))" : "View update (\(rel.shortVersion))") {
                        showPopover = true
                    }
                    .popover(isPresented: $showPopover, arrowEdge: .bottom) {
                        UpdatePopoverView(updater: updater, isPresented: $showPopover)
                    }
                }

                statusLabel
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Current version: \(updater.currentVersion) (build \(updater.currentBuild))")
                Text("Last checked: \(updater.lastCheckFormatted)")
                Text("Install source: \(updater.installSource.displayName)")
                Text("Update channel: \(updater.buildChannel)")
            }
            .font(.caption)
            .foregroundColor(DesignTokens.secondaryText)

            Link("Release notes", destination: SoftwareUpdateManager.defaultReleasesPageURL)
                .font(.caption)
        }
    }

    @ViewBuilder
    private var statusLabel: some View {
        switch updater.state {
        case .checking:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Checking…").font(.caption).foregroundColor(DesignTokens.secondaryText)
            }
        case .upToDate:
            Text("Mars is up to date.").font(.caption).foregroundColor(DesignTokens.secondaryText)
        case .failed(let message, _):
            Text(message).font(.caption).foregroundColor(.secondary).lineLimit(2)
        default:
            EmptyView()
        }
    }
}
