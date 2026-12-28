import AppKit
import Darwin
import Foundation
import SwiftUI
import Security
import LocalAuthentication
import Network
import CryptoKit
import UniformTypeIdentifiers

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

struct CodeReview: View {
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
