import AppKit
import Foundation
import SwiftUI

struct AttachedRepository: Identifiable, Codable, Equatable {
    var id: String { root }
    var name: String
    var root: String
    var branch: String
    var status: String
    var isWorktree: Bool
    var bookmarkData: Data?
}

private struct RepoInspectResponse: Decodable {
    let id: String
    let name: String
    let root: String
    let branch: String
    let status: String
    let is_worktree: Bool
}

@MainActor
final class RepositoryAttachmentStore: ObservableObject {
    @Published private(set) var byConversation: [String: [AttachedRepository]] = [:]
    private var storageURL: URL?
    private var scopedURLs: [String: URL] = [:]
    private var cloudApprovedScopes: Set<String> = []

    static func key(project: String, session: String) -> String {
        "\(project)|\(session)"
    }

    func configure(home: URL) {
        let target = home.appendingPathComponent("repositories.v1.json")
        guard storageURL != target else { return }
        stopAllSecurityScopes()
        storageURL = target
        loadFromDisk()
    }

    func repositories(project: String, session: String) -> [AttachedRepository] {
        byConversation[Self.key(project: project, session: session)] ?? []
    }

    func isCloudAuthorized(project: String, session: String, provider: String, slot: String, roots: [String]) -> Bool {
        guard !roots.isEmpty else { return true }
        let signature = "\(project)|\(session)|\(provider)|\(slot)|" + roots.sorted().joined(separator: ";")
        return cloudApprovedScopes.contains(signature)
    }

    func recordCloudAuthorization(project: String, session: String, provider: String, slot: String, roots: [String]) {
        guard !roots.isEmpty else { return }
        let signature = "\(project)|\(session)|\(provider)|\(slot)|" + roots.sorted().joined(separator: ";")
        cloudApprovedScopes.insert(signature)
    }

    func chooseAndAttach(project: String, session: String, onError: @escaping (String) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.resolvesAliases = false
        panel.prompt = "Attach"
        panel.message = "Select one or more local Git repositories"
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        let urls = panel.urls
        Task {
            if let err = await attach(urls: urls, project: project, session: session) {
                onError(err)
            }
        }
    }

    @discardableResult
    func attach(urls: [URL], project: String, session: String) async -> String? {
        let convKey = Self.key(project: project, session: session)
        var current = byConversation[convKey] ?? []
        var lastError: String?
        for url in urls where url.isFileURL {
            if current.count >= 8 {
                lastError = "Attach at most eight repositories per conversation."
                break
            }
            let startedScope = url.startAccessingSecurityScopedResource()
            let physicalPath = Self.normalizeTempAlias(url.path)
            switch await Self.inspect(path: physicalPath) {
            case .success(let inspected):
                let rootURL = URL(fileURLWithPath: inspected.root, isDirectory: true)
                let bookmark = Self.createBookmark(for: rootURL) ?? (startedScope ? Self.createBookmark(for: url) : nil)
                if startedScope && rootURL.path != url.path {
                    url.stopAccessingSecurityScopedResource()
                } else if startedScope {
                    scopedURLs[inspected.root] = url
                }
                if let bookmark {
                    _ = activateBookmark(bookmark, expectedRoot: inspected.root)
                }
                let entry = AttachedRepository(
                    name: inspected.name,
                    root: inspected.root,
                    branch: inspected.branch,
                    status: inspected.status,
                    isWorktree: inspected.is_worktree,
                    bookmarkData: bookmark
                )
                if let existingIndex = current.firstIndex(where: { $0.root == entry.root }) {
                    current[existingIndex] = entry
                } else {
                    current.append(entry)
                }
            case .failure(let err):
                if startedScope { url.stopAccessingSecurityScopedResource() }
                lastError = err.localizedDescription
            }
        }
        byConversation[convKey] = current
        saveToDisk()
        return lastError
    }

    func remove(root: String, project: String, session: String) {
        let convKey = Self.key(project: project, session: session)
        guard var current = byConversation[convKey] else { return }
        current.removeAll { $0.root == root }
        if current.isEmpty {
            byConversation.removeValue(forKey: convKey)
        } else {
            byConversation[convKey] = current
        }
        // Invalidate cloud consent signatures for this conversation when repository set changes.
        let prefix = "\(project)|\(session)|"
        cloudApprovedScopes = cloudApprovedScopes.filter { !$0.hasPrefix(prefix) }
        releaseSecurityScopeIfUnused(root: root)
        saveToDisk()
    }

    func refresh(root: String, project: String, session: String) {
        let convKey = Self.key(project: project, session: session)
        guard let list = byConversation[convKey],
              let existing = list.first(where: { $0.root == root }) else { return }
        if let bookmark = existing.bookmarkData {
            _ = activateBookmark(bookmark, expectedRoot: root)
        }
        Task {
            guard case .success(let inspected) = await Self.inspect(path: root) else { return }
            guard var updatedList = self.byConversation[convKey],
                  let idx = updatedList.firstIndex(where: { $0.root == root }) else { return }
            updatedList[idx].name = inspected.name
            updatedList[idx].branch = inspected.branch
            updatedList[idx].status = inspected.status
            updatedList[idx].isWorktree = inspected.is_worktree
            self.byConversation[convKey] = updatedList
            self.saveToDisk()
        }
    }

    func refreshConversation(project: String, session: String) {
        let repos = repositories(project: project, session: session)
        for repo in repos {
            refresh(root: repo.root, project: project, session: session)
        }
    }

    private func loadFromDisk() {
        guard let url = storageURL,
              let data = try? Data(contentsOf: url),
              data.count <= 1_048_576,
              let decoded = try? JSONDecoder().decode([String: [AttachedRepository]].self, from: data) else {
            byConversation = [:]
            return
        }
        var restored: [String: [AttachedRepository]] = [:]
        for (convKey, items) in decoded {
            var validItems: [AttachedRepository] = []
            for var item in items.prefix(8) {
                if let bookmark = item.bookmarkData,
                   let refreshedBookmark = activateBookmark(bookmark, expectedRoot: item.root) {
                    item.bookmarkData = refreshedBookmark
                }
                if FileManager.default.fileExists(atPath: item.root) {
                    validItems.append(item)
                }
            }
            if !validItems.isEmpty {
                restored[convKey] = validItems
            }
        }
        byConversation = restored
        // Asynchronously refresh live branch & status metadata after launch.
        for (convKey, items) in restored {
            let parts = convKey.split(separator: "|", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            for item in items {
                refresh(root: item.root, project: parts[0], session: parts[1])
            }
        }
    }

    private func saveToDisk() {
        guard let url = storageURL,
              let data = try? JSONEncoder().encode(byConversation) else { return }
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private static func createBookmark(for url: URL) -> Data? {
        if let scoped = try? url.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        ) {
            return scoped
        }
        return try? url.bookmarkData(
            options: [],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
    }

    /// Resolve a saved bookmark (security-scoped when available), start security-scoped
    /// resource access, and return refreshed bookmark bytes if the bookmark was stale.
    private func activateBookmark(_ data: Data, expectedRoot: String) -> Data? {
        var stale = false
        if let scopedURL = try? URL(
            resolvingBookmarkData: data,
            options: [.withSecurityScope, .withoutUI],
            relativeTo: nil,
            bookmarkDataIsStale: &stale
        ) {
            let resolvedPath = Self.normalizeTempAlias(scopedURL.path)
            if resolvedPath == expectedRoot {
                if scopedURLs[expectedRoot] == nil, scopedURL.startAccessingSecurityScopedResource() {
                    scopedURLs[expectedRoot] = scopedURL
                }
                return stale ? (Self.createBookmark(for: scopedURL) ?? data) : data
            }
        }
        stale = false
        if let plainURL = try? URL(
            resolvingBookmarkData: data,
            options: [.withoutUI],
            relativeTo: nil,
            bookmarkDataIsStale: &stale
        ) {
            let resolvedPath = Self.normalizeTempAlias(plainURL.path)
            if resolvedPath == expectedRoot {
                return stale ? (Self.createBookmark(for: plainURL) ?? data) : data
            }
        }
        return nil
    }

    private func releaseSecurityScopeIfUnused(root: String) {
        let stillReferenced = byConversation.values.contains { list in
            list.contains { $0.root == root }
        }
        if !stillReferenced, let active = scopedURLs.removeValue(forKey: root) {
            active.stopAccessingSecurityScopedResource()
        }
    }

    private func stopAllSecurityScopes() {
        for (_, url) in scopedURLs {
            url.stopAccessingSecurityScopedResource()
        }
        scopedURLs.removeAll()
    }

    private static func normalizeTempAlias(_ path: String) -> String {
        if path.hasPrefix("/var/") || path.hasPrefix("/tmp/") {
            return "/private" + path
        }
        return path
    }

    private struct InspectFailure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private static func inspect(path: String) async -> Result<RepoInspectResponse, Error> {
        guard let coreURL = Bundle.main.executableURL?
            .deletingLastPathComponent()
            .appendingPathComponent("mars-core"),
              FileManager.default.isExecutableFile(atPath: coreURL.path) else {
            return .failure(InspectFailure(message: "Mars repository inspector is unavailable."))
        }
        return await Task.detached(priority: .userInitiated) {
            let proc = Process()
            let out = Pipe()
            let err = Pipe()
            proc.executableURL = coreURL
            proc.arguments = ["repo-inspect", path]
            proc.standardOutput = out
            proc.standardError = err
            do {
                try proc.run()
                let outData = out.fileHandleForReading.readDataToEndOfFile()
                let errData = err.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit()
                guard proc.terminationStatus == 0 else {
                    let msg = String(data: errData, encoding: .utf8)?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    return .failure(InspectFailure(
                        message: msg.isEmpty ? "Selected folder is not inside a Git repository." : msg
                    ))
                }
                let decoded = try JSONDecoder().decode(RepoInspectResponse.self, from: outData)
                return .success(decoded)
            } catch {
                return .failure(InspectFailure(message: "Could not inspect selected Git repository."))
            }
        }.value
    }
}

struct RepositoryChipsStrip: View {
    let repositories: [AttachedRepository]
    var disabled: Bool = false
    var onRemove: (String) -> Void
    var onRefresh: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(repositories) { repo in
                    RepositoryChip(
                        repo: repo,
                        disabled: disabled,
                        onRemove: { onRemove(repo.root) },
                        onRefresh: { onRefresh(repo.root) }
                    )
                }
            }
            .padding(.vertical, 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Attached repositories")
    }
}

private struct RepositoryChip: View {
    let repo: AttachedRepository
    let disabled: Bool
    let onRemove: () -> Void
    let onRefresh: () -> Void
    @ViewState private var hovering = false

    private var tooltip: String {
        let wt = repo.isWorktree ? " · worktree" : ""
        return "\(repo.name) — \(repo.branch) (\(repo.status)\(wt))\n\(repo.root)"
    }

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "arrow.triangle.branch")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(DesignTokens.secondaryText)
                .accessibilityHidden(true)
            Text(verbatim: repo.name)
                .font(.caption.weight(.medium))
                .foregroundColor(DesignTokens.primaryText)
                .lineLimit(1)
            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundColor(DesignTokens.secondaryText)
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(disabled)
            .accessibilityLabel("Remove repository \(repo.name)")
            .help("Remove \(repo.name)")
        }
        .padding(.leading, 8)
        .padding(.trailing, 4)
        .frame(height: 24)
        .background(hovering ? DesignTokens.selected : DesignTokens.hover, in: Capsule())
        .overlay(Capsule().strokeBorder(DesignTokens.hairline, lineWidth: 1))
        .onHover { hovering = $0 }
        .help(tooltip)
        .contextMenu {
            Text("Branch: \(repo.branch) (\(repo.status))")
            Text(verbatim: repo.root)
            Divider()
            Button("Refresh Git status", action: onRefresh).disabled(disabled)
            Button("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: repo.root)])
            }
            Divider()
            Button("Remove repository", role: .destructive, action: onRemove).disabled(disabled)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Attached repository \(repo.name), branch \(repo.branch), \(repo.status)")
    }
}
