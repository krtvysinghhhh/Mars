import AppKit
import Darwin
import Foundation
import SwiftUI
import Security
import LocalAuthentication
import Network
import CryptoKit
import UniformTypeIdentifiers

// Review stays within the same 64 KiB input limits as policy.preview.
// Matching UTF-8 rather than canonical equivalence keeps whitespace and Unicode changes visible.
struct ReviewedChange {
    let original: String
    let proposed: String
    let start: Int
    let review: String
    let hasBidi: Bool
    private static func visible(_ line: String) -> String {
        line.unicodeScalars.map { scalar in
            switch scalar.value {
            case 0x061C, 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069:
                return String(format: "⟦BIDI U+%04X⟧", scalar.value)
            default: return String(scalar)
            }
        }.joined()
    }

    init?(_ before: String, _ after: String) {
        guard before.utf8.count <= 65536, after.utf8.count <= 65536,
              !after.utf8.contains(0), !before.utf8.elementsEqual(after.utf8) else { return nil }
        let a = before.components(separatedBy: "\n")
        let b = after.components(separatedBy: "\n")
        original = before
        proposed = after
        hasBidi = Self.visible(before) != before || Self.visible(after) != after
        // Keep the diff bounded even for tens of thousands of tiny lines.
        let left = a.map { Data($0.utf8) }, right = b.map { Data($0.utf8) }
        var rows = [(sign: String, text: String, old: Int, new: Int)]()
        var i = 0, j = 0
        while i < a.count || j < b.count {
            if i < a.count && j < b.count && left[i] == right[j] {
                rows.append((" ", a[i], i, j))
                i += 1
                j += 1
                continue
            }
            let deletion = j < b.count ? left[i..<min(i+64, a.count)].firstIndex(of: right[j]) : nil
            let insertion = i < a.count ? right[j..<min(j+64, b.count)].firstIndex(of: left[i]) : nil
            if i < a.count && (insertion == nil || (deletion ?? Int.max) - i <= (insertion ?? Int.max) - j) {
                rows.append(("-", a[i], i, j))
                i += 1
                if deletion != nil { continue }
            }
            if j < b.count {
                rows.append(("+", b[j], i, j))
                j += 1
            }
        }
        var groups = [Range<Int>]()
        for n in rows.indices where rows[n].sign != " " {
            let range = max(0, n-3)..<min(rows.count, n+4)
            if let last = groups.last, last.upperBound >= range.lowerBound {
                groups[groups.count-1] = last.lowerBound..<range.upperBound
            } else { groups.append(range) }
        }
        start = (rows.first { $0.sign != " " }?.old ?? 0) + 1
        var lines = [String]()
        for group in groups {
            let row = rows[group.lowerBound]
            lines.append("@@ -\(row.old+1) +\(row.new+1) @@")
            for item in rows[group] { lines.append(item.sign + " " + Self.visible(item.text)) }
        }
        review = lines.joined(separator: "\n")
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
                        if change.hasBidi {
                            Label("Bidirectional controls detected. Markers show Unicode values. The copy keeps the original characters.", systemImage: "exclamationmark.triangle")
                                .foregroundColor(DesignTokens.error).frame(maxWidth: 420, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                        }
                        Text(verbatim: change.review)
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
