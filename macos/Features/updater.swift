import AppKit
import CryptoKit
import Foundation
import SwiftUI
#if canImport(Sparkle)
import Sparkle
#endif

// MARK: - Installation Source

enum MarsInstallSource: String, Equatable {
    case directDownload
    case homebrewCask
    case development

    var displayName: String {
        switch self {
        case .directDownload: return "Direct download"
        case .homebrewCask: return "Homebrew Cask"
        case .development: return "Development build"
        }
    }

    static func detect(
        bundlePath: String = Bundle.main.bundlePath,
        fileManager: FileManager = .default
    ) -> MarsInstallSource {
        let normalized = URL(fileURLWithPath: bundlePath).standardizedFileURL.path
        let caskRoots = [
            "/opt/homebrew/Caskroom/mars",
            "/usr/local/Caskroom/mars",
        ]
        let hasCaskroom = caskRoots.contains { fileManager.fileExists(atPath: $0) }
        if normalized == "/Applications/Mars.app" && hasCaskroom {
            return .homebrewCask
        }
        if normalized.contains("/target/") || normalized.contains("/tmp/") || normalized.contains("/T/") {
            return .development
        }
        return .directDownload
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

    static func satisfiesMinimumOS(_ minOS: String, current: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) -> Bool {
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
            if let sig = attributeDict["sparkle:edSignature"], !sig.isEmpty {
                edSignature = sig
            }
            if let v = attributeDict["sparkle:version"], let b = Int(v) {
                buildNumber = b
            }
            if let sv = attributeDict["sparkle:shortVersionString"], !sv.isEmpty {
                shortVersion = sv
            }
            if let os = attributeDict["sparkle:os"], !os.isEmpty, os != "macos" {
                architecture = os
            }
            if let arch = attributeDict["mars:arch"], !arch.isEmpty {
                architecture = arch
            }
            if let sum = attributeDict["mars:sha256"], !sum.isEmpty {
                sha256 = sum
            }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inItem {
            textBuffer += string
        }
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        if inItem, let str = String(data: CDATABlock, encoding: .utf8) {
            textBuffer += str
        }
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
        case "title":
            title = value
        case "sparkle:shortVersionString":
            if !value.isEmpty { shortVersion = value }
        case "sparkle:version":
            if let b = Int(value) { buildNumber = b }
        case "sparkle:minimumSystemVersion":
            if !value.isEmpty { minOS = value }
        case "sparkle:releaseNotesLink":
            releaseNotesLink = value
        case "mars:arch":
            if !value.isEmpty { architecture = value }
        case "mars:sha256":
            if !value.isEmpty { sha256 = value }
        case "description":
            releaseNotes = Self.stripHTML(value)
        case "pubDate":
            pubDate = value
        case "item":
            inItem = false
            if !shortVersion.isEmpty,
               buildNumber > 0,
               let url = URL(string: downloadURLString) {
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
        default:
            break
        }
        textBuffer = ""
    }

    private static func stripHTML(_ html: String) -> String {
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
        let lines = decoded
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Cryptographic Verification (EdDSA Curve25519 + SHA-256)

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

    static func currentArchitecture() -> String {
        #if arch(arm64)
        return "arm64"
        #else
        return "x86_64"
        #endif
    }
}

// MARK: - Download Progress Delegate

private final class UpdateDownloadSessionDelegate: NSObject, URLSessionDownloadDelegate {
    private let onProgress: (Int64, Int64) -> Void
    private var continuation: CheckedContinuation<URL, Error>?

    init(onProgress: @escaping (Int64, Int64) -> Void) {
        self.onProgress = onProgress
    }

    func awaitCompletion(task: URLSessionDownloadTask) async throws -> URL {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                self.continuation = cont
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        onProgress(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        if let response = downloadTask.response as? HTTPURLResponse,
           !(200...299).contains(response.statusCode) {
            let err = NSError(
                domain: "MarsUpdater",
                code: response.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "Download failed with HTTP \(response.statusCode)."]
            )
            continuation?.resume(throwing: err)
            continuation = nil
            return
        }
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent("mars-update-\(UUID().uuidString).zip")
        do {
            try FileManager.default.moveItem(at: location, to: dest)
            continuation?.resume(returning: dest)
        } catch {
            continuation?.resume(throwing: error)
        }
        continuation = nil
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = error {
            continuation?.resume(throwing: error)
            continuation = nil
        }
    }
}

// MARK: - Safe Update Installer

enum UpdateInstallerError: LocalizedError {
    case extractionFailed(String)
    case missingAppBundle
    case bundleIdentifierMismatch(String)
    case codeSignatureInvalid(String)
    case relaunchFailed(String)

    var errorDescription: String? {
        switch self {
        case .extractionFailed(let msg): return "Could not extract update archive: \(msg)"
        case .missingAppBundle: return "The update archive does not contain Mars.app."
        case .bundleIdentifierMismatch(let found): return "Update bundle identifier mismatch (\(found))."
        case .codeSignatureInvalid(let msg): return "Update code signature verification failed: \(msg)"
        case .relaunchFailed(let msg): return "Could not stage update installation: \(msg)"
        }
    }
}

struct UpdateStagedBundle {
    let stagingRoot: URL
    let appURL: URL
    let release: AppcastRelease
}

enum UpdateInstaller {
    static func stageAndValidate(
        archiveURL: URL,
        release: AppcastRelease,
        requireValidCodeSign: Bool = true
    ) throws -> UpdateStagedBundle {
        let fm = FileManager.default
        let stagingRoot = fm.temporaryDirectory.appendingPathComponent("mars-stage-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(
            at: stagingRoot,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )

        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-xk", archiveURL.path, stagingRoot.path]
        let errPipe = Pipe()
        ditto.standardError = errPipe
        try ditto.run()
        ditto.waitUntilExit()
        if ditto.terminationStatus != 0 {
            let errText = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            try? fm.removeItem(at: stagingRoot)
            throw UpdateInstallerError.extractionFailed(errText.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        let appURL = stagingRoot.appendingPathComponent("Mars.app", isDirectory: true)
        guard fm.fileExists(atPath: appURL.path) else {
            try? fm.removeItem(at: stagingRoot)
            throw UpdateInstallerError.missingAppBundle
        }

        let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
        guard let plistData = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
              let bundleID = plist["CFBundleIdentifier"] as? String else {
            try? fm.removeItem(at: stagingRoot)
            throw UpdateInstallerError.bundleIdentifierMismatch("unknown")
        }
        guard bundleID == "dev.mars.workspace" else {
            try? fm.removeItem(at: stagingRoot)
            throw UpdateInstallerError.bundleIdentifierMismatch(bundleID)
        }

        if requireValidCodeSign {
            let cs = Process()
            cs.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
            cs.arguments = ["--verify", "--strict", "--deep", appURL.path]
            let csPipe = Pipe()
            cs.standardError = csPipe
            try cs.run()
            cs.waitUntilExit()
            if cs.terminationStatus != 0 {
                let msg = String(data: csPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                try? fm.removeItem(at: stagingRoot)
                throw UpdateInstallerError.codeSignatureInvalid(msg.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }

        return UpdateStagedBundle(stagingRoot: stagingRoot, appURL: appURL, release: release)
    }

    /// Replaces the target app bundle safely after the current process exits,
    /// preserving a rollback copy until the swap succeeds, and relaunches Mars.
    static func launchDeferredReplacement(
        staged: UpdateStagedBundle,
        targetAppURL: URL,
        relaunch: Bool = true
    ) throws {
        let scriptURL = staged.stagingRoot.appendingPathComponent("apply_update.sh")
        let backupPath = staged.stagingRoot.appendingPathComponent("Mars.previous.app").path
        let pid = ProcessInfo.processInfo.processIdentifier
        let relaunchLine = relaunch ? "/usr/bin/open -n \"$TARGET\"" : ":"
        let script = """
        #!/bin/sh
        set -eu
        PID="$1"
        STAGED="$2"
        TARGET="$3"
        BACKUP="$4"
        ROOT="$5"
        i=0
        while kill -0 "$PID" 2>/dev/null && [ "$i" -lt 100 ]; do
            sleep 0.1
            i=$((i + 1))
        done
        if [ -e "$TARGET" ]; then
            mv "$TARGET" "$BACKUP"
        fi
        if mv "$STAGED" "$TARGET"; then
            rm -rf "$BACKUP"
            \(relaunchLine)
            rm -rf "$ROOT"
        else
            if [ -e "$BACKUP" ]; then
                mv "$BACKUP" "$TARGET"
            fi
            exit 1
        fi
        """
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)

        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = [scriptURL.path, "\(pid)", staged.appURL.path, targetAppURL.path, backupPath, staged.stagingRoot.path]
        helper.standardOutput = FileHandle.nullDevice
        helper.standardError = FileHandle.nullDevice
        try helper.run()
    }
}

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
    @Published var isBusy = false
    @Published var busyDescription: String?

    @AppStorage("mars.updates.autoCheck") var autoCheckEnabled = true
    @AppStorage("mars.updates.autoInstall") var autoInstallEnabled = true
    @AppStorage("mars.updates.lastCheck") var lastCheckTimestamp: Double = 0
    @AppStorage("mars.updates.dismissedVersion") var dismissedVersion = ""

    let installSource: MarsInstallSource
    let currentVersion: String
    let currentBuild: Int
    let feedURL: URL
    let publicEDKey: String
    let allowLoopbackHTTP: Bool

    private var stagedBundle: UpdateStagedBundle?
    private var activeCheckTask: Task<Void, Never>?
    private var activeDownloadTask: Task<Void, Never>?
    private var activeURLDownload: URLSessionDownloadTask?
    private var schedulerTask: Task<Void, Never>?

    #if canImport(Sparkle)
    private var sparkleController: SPUStandardUpdaterController?
    #endif

    init(
        installSource: MarsInstallSource = MarsInstallSource.detect(),
        currentVersion: String = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.3.1",
        currentBuild: Int = Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0") ?? 0,
        feedURL: URL? = nil,
        publicEDKey: String? = nil,
        allowLoopbackHTTP: Bool = false
    ) {
        self.installSource = installSource
        self.currentVersion = currentVersion
        self.currentBuild = currentBuild
        let infoFeed = Bundle.main.infoDictionary?["SUFeedURL"] as? String
        self.feedURL = feedURL
            ?? infoFeed.flatMap { URL(string: $0) }
            ?? URL(string: Self.defaultFeedURLString)!
        self.publicEDKey = publicEDKey
            ?? (Bundle.main.infoDictionary?["SUPublicEDKey"] as? String ?? "")
        self.allowLoopbackHTTP = allowLoopbackHTTP

        #if canImport(Sparkle)
        if installSource == .directDownload && !self.publicEDKey.isEmpty {
            self.sparkleController = SPUStandardUpdaterController(
                startingUpdater: false,
                updaterDelegate: nil,
                userDriverDelegate: nil
            )
        }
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

    func updateBusyState(active: Bool, reason: String? = nil) {
        isBusy = active
        busyDescription = active ? reason : nil
    }

    /// Starts non-blocking launch check and 6-hour background polling.
    func startBackgroundSchedule() {
        #if MARS_RUNNER_TEST
        return
        #else
        guard schedulerTask == nil else { return }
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
    }

    func checkForUpdates(userInitiated: Bool) async {
        // Single-flight: never overlap checks or interrupt an active download/install.
        if activeCheckTask != nil { return }
        switch state {
        case .checking, .downloading, .verifying, .installingHomebrew:
            return
        case .readyToRestart:
            if !userInitiated { return }
        default:
            break
        }

        if userInitiated {
            state = .checking
        }

        let task = Task { [weak self] in
            guard let self else { return }
            defer { self.activeCheckTask = nil }
            do {
                try UpdateSignatureVerifier.validateTransport(self.feedURL, allowLoopbackHTTP: self.allowLoopbackHTTP)
                var request = URLRequest(url: self.feedURL)
                request.cachePolicy = .reloadIgnoringLocalCacheData
                request.timeoutInterval = 20
                request.setValue("Mars/\(self.currentVersion) (macOS; \(UpdateSignatureVerifier.currentArchitecture()))", forHTTPHeaderField: "User-Agent")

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
                    self.state = .available(release)
                    if !userInitiated && self.autoInstallEnabled && self.installSource == .directDownload {
                        await self.downloadAndVerify(release: release, autoInstall: true)
                    }
                } else {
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

    func startUpdate(_ release: AppcastRelease) {
        if installSource == .homebrewCask {
            Task { await runHomebrewUpgrade(release: release) }
            return
        }
        Task { await downloadAndVerify(release: release, autoInstall: false) }
    }

    func cancelDownload() {
        activeURLDownload?.cancel()
        activeURLDownload = nil
        activeDownloadTask?.cancel()
        activeDownloadTask = nil
        if let rel = availableRelease {
            state = .available(rel)
        } else {
            state = .idle
        }
    }

    func downloadAndVerify(
        release: AppcastRelease,
        autoInstall: Bool,
        requireValidCodeSign: Bool = true
    ) async {
        guard activeDownloadTask == nil else { return }
        if installSource == .homebrewCask {
            state = .available(release)
            return
        }

        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                self.activeDownloadTask = nil
                self.activeURLDownload = nil
            }
            var downloadedFile: URL?
            do {
                try UpdateSignatureVerifier.validateTransport(release.downloadURL, allowLoopbackHTTP: self.allowLoopbackHTTP)
                try UpdateSignatureVerifier.validateEligibility(
                    release: release,
                    currentVersion: self.currentVersion,
                    currentBuild: self.currentBuild
                )

                self.state = .downloading(release, 0, 0, release.lengthBytes)

                let delegate = UpdateDownloadSessionDelegate { [weak self] written, expected in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        let total = expected > 0 ? expected : release.lengthBytes
                        let fraction = total > 0 ? min(1.0, max(0.0, Double(written) / Double(total))) : 0
                        self.state = .downloading(release, fraction, written, total)
                    }
                }
                let config = URLSessionConfiguration.ephemeral
                config.timeoutIntervalForRequest = 30
                config.timeoutIntervalForResource = 600
                let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
                defer { session.finishTasksAndInvalidate() }

                var request = URLRequest(url: release.downloadURL)
                request.setValue("Mars/\(self.currentVersion)", forHTTPHeaderField: "User-Agent")
                let downloadTask = session.downloadTask(with: request)
                self.activeURLDownload = downloadTask

                let fileURL = try await delegate.awaitCompletion(task: downloadTask)
                downloadedFile = fileURL

                self.state = .verifying(release)

                try await Task.detached(priority: .userInitiated) {
                    try UpdateSignatureVerifier.verifyArchive(
                        fileURL: fileURL,
                        edSignatureBase64: release.edSignature,
                        publicKeyBase64: self.publicEDKey,
                        expectedSHA256: release.sha256
                    )
                }.value

                let staged = try await Task.detached(priority: .userInitiated) {
                    try UpdateInstaller.stageAndValidate(
                        archiveURL: fileURL,
                        release: release,
                        requireValidCodeSign: requireValidCodeSign
                    )
                }.value

                if let prev = self.stagedBundle {
                    try? FileManager.default.removeItem(at: prev.stagingRoot)
                }
                self.stagedBundle = staged
                try? FileManager.default.removeItem(at: fileURL)

                let reason = self.isBusy ? (self.busyDescription ?? "Active work in progress") : nil
                self.state = .readyToRestart(release, deferredReason: reason)

                if autoInstall && !self.isBusy && self.installSource == .directDownload {
                    // Never terminate mid-session unexpectedly unless user explicitly clicks Restart;
                    // keeping readyToRestart guarantees zero interrupted user workflows.
                    self.state = .readyToRestart(release, deferredReason: nil)
                }
            } catch is CancellationError {
                if let file = downloadedFile { try? FileManager.default.removeItem(at: file) }
                self.state = .available(release)
            } catch let urlError as URLError where urlError.code == .cancelled {
                if let file = downloadedFile { try? FileManager.default.removeItem(at: file) }
                self.state = .available(release)
            } catch {
                if let file = downloadedFile { try? FileManager.default.removeItem(at: file) }
                self.state = .failed(Self.sanitizeError(error), release)
            }
        }
        activeDownloadTask = task
        await task.value
    }

    /// Installs a verified staged update and relaunches Mars.
    /// Refuses to interrupt active streaming, agent tasks, sync, or unsaved drafts unless `force == false` is satisfied.
    func restartAndInstall(targetAppURL: URL = Bundle.main.bundleURL, relaunch: Bool = true) -> Bool {
        guard let staged = stagedBundle else { return false }
        if isBusy {
            state = .readyToRestart(staged.release, deferredReason: busyDescription ?? "Finish active work before restarting.")
            return false
        }
        do {
            try UpdateInstaller.launchDeferredReplacement(
                staged: staged,
                targetAppURL: targetAppURL,
                relaunch: relaunch
            )
            stagedBundle = nil
            if relaunch {
                NSApplication.shared.terminate(nil)
            }
            return true
        } catch {
            state = .failed(Self.sanitizeError(error), staged.release)
            return false
        }
    }

    func runHomebrewUpgrade(release: AppcastRelease) async {
        guard installSource == .homebrewCask else { return }
        if isBusy {
            state = .failed("Finish active tasks before upgrading with Homebrew.", release)
            return
        }
        state = .installingHomebrew(release)

        let brewPath = FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/brew")
            ? "/opt/homebrew/bin/brew"
            : "/usr/local/bin/brew"
        guard FileManager.default.isExecutableFile(atPath: brewPath) else {
            state = .failed("Homebrew was not found. Run: brew upgrade --cask mars", release)
            return
        }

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

        if result.0 == 0 {
            state = .readyToRestart(release, deferredReason: nil)
        } else {
            let lastLine = result.1
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .last(where: { !$0.isEmpty }) ?? "Homebrew upgrade exited with code \(result.0)."
            state = .failed(lastLine, release)
        }
    }

    func copyHomebrewUpgradeCommand() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("brew upgrade --cask mars", forType: .string)
    }

    private static func sanitizeError(_ error: Error) -> String {
        if let localized = error as? LocalizedError, let desc = localized.errorDescription, !desc.isEmpty {
            return desc
        }
        let raw = error.localizedDescription
        if raw.count > 180 {
            return String(raw.prefix(180)) + "…"
        }
        return raw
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
            if updater.installSource == .homebrewCask {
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
                Text("Verifying signature and archive…")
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
                if let reason = deferredReason {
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

            Toggle("Automatically install updates", isOn: $updater.autoInstallEnabled)
                .disabled(updater.installSource == .homebrewCask)

            if updater.installSource == .homebrewCask {
                Text("Mars is managed by Homebrew Cask. Automatic in-app replacement is disabled to preserve Homebrew ownership. Use Update or run `brew upgrade --cask mars`.")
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
