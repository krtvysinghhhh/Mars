import AppKit
import Foundation
import SwiftUI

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

/// Bounded, memory-pressure-aware caches for parsed message blocks, inline Markdown,
/// and syntax-highlighted code so scrolling and streaming never re-parse unchanged turns.
private enum MessageRenderCache {
    final class BlockBox: NSObject {
        let blocks: [MessageBlock]
        init(_ blocks: [MessageBlock]) { self.blocks = blocks }
    }
    final class AttrBox: NSObject {
        let attributed: AttributedString
        init(_ attributed: AttributedString) { self.attributed = attributed }
    }

    static let blocks: NSCache<NSString, BlockBox> = {
        let cache = NSCache<NSString, BlockBox>()
        cache.countLimit = 256
        return cache
    }()

    static let inline: NSCache<NSString, AttrBox> = {
        let cache = NSCache<NSString, AttrBox>()
        cache.countLimit = 256
        return cache
    }()

    static let code: NSCache<NSString, AttrBox> = {
        let cache = NSCache<NSString, AttrBox>()
        cache.countLimit = 128
        return cache
    }()

    static func parsedBlocks(_ source: String) -> [MessageBlock] {
        let key = source as NSString
        if let hit = blocks.object(forKey: key) { return hit.blocks }
        let parsed = MessageBlock.parse(source)
        blocks.setObject(BlockBox(parsed), forKey: key)
        return parsed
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
        let key = text as NSString
        if let hit = MessageRenderCache.code.object(forKey: key) { return hit.attributed }
        var output = AttributedString()
        var word = ""
        var plain = ""
        func flushPlain() {
            guard !plain.isEmpty else { return }
            output.append(AttributedString(plain))
            plain.removeAll(keepingCapacity: true)
        }
        func flushWord() {
            guard !word.isEmpty else { return }
            if Self.keywords.contains(word) {
                flushPlain()
                var part = AttributedString(word)
                // Accent is reserved for primary actions/selection; keywords
                // are distinguished by weight instead of color.
                part.font = Font.system(.subheadline, weight: .semibold).monospaced()
                output.append(part)
            } else if word.allSatisfy({ $0.isNumber }) {
                flushPlain()
                var part = AttributedString(word)
                part.foregroundColor = Color.purple
                output.append(part)
            } else {
                plain.append(word)
            }
            word.removeAll(keepingCapacity: true)
        }
        for ch in text {
            if ch.isLetter || ch.isNumber || ch == "_" {
                word.append(ch)
            } else {
                flushWord()
                plain.append(ch)
            }
        }
        flushWord()
        flushPlain()
        MessageRenderCache.code.setObject(MessageRenderCache.AttrBox(output), forKey: key)
        return output
    }

    private func inline(_ value: String) -> AttributedString {
        if !value.contains(where: { "*_`[~\\".contains($0) }) {
            return AttributedString(value)
        }
        let key = value as NSString
        if let hit = MessageRenderCache.inline.object(forKey: key) { return hit.attributed }
        var result = (try? AttributedString(markdown: value, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(value)
        result.link = nil
        MessageRenderCache.inline.setObject(MessageRenderCache.AttrBox(result), forKey: key)
        return result
    }

    @ViewBuilder private func block(_ item: MessageBlock) -> some View {
        switch item {
        case .literal(let value):
            Text(verbatim: value)
        case .prose(let value):
            Text(inline(value))
        case .formula(let text):
            Text(verbatim: MessageBlock.math(text)).font(.system(.callout, design: .serif)).italic()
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
                                Text(verbatim: rows[r][c]).font(.system(.callout)).padding(4).fontWeight(r == 0 ? .semibold : .regular)
                            }
                        }
                        if r < rows.count - 1 { Divider().gridCellUnsizedAxes(.horizontal) }
                    }
                }
            }
        }
    }

    var body: some View {
        let blocks = MessageRenderCache.parsedBlocks(source)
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
    @FocusState private var actionsFocused: Bool
    var body: some View {
        Group {
            if message.role == "user" {
                // Clean, right-aligned text block with no bubble or border.
                // The eyebrow and alignment distinguish the user's turn while
                // long prompts stay left-aligned inside their reading measure.
                VStack(alignment: .trailing, spacing: 4) {
                    MessageContent(source: message.body).equatable().font(DesignTokens.prose).lineSpacing(5)
                        .multilineTextAlignment(.leading)
                        .textSelection(.enabled)
                        .padding(.leading, 48)
                    actions
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.top, 2)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    MessageContent(source: message.body).equatable().font(DesignTokens.prose).lineSpacing(5)
                        .multilineTextAlignment(.leading)
                        .textSelection(.enabled)
                    actions
                }
                .frame(maxWidth: .infinity, alignment: .leading)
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
            .focused($actionsFocused)
            .foregroundColor(.secondary)
            .help("Copy message")
            .accessibilityLabel("Copy message")
            ReadMessage(text: message.body)
            if let onBranch {
                Button(action: onBranch) {
                    Label("Branch", systemImage: "arrow.triangle.branch").labelStyle(.iconOnly)
                }
                .buttonStyle(.plain)
                .foregroundColor(.secondary)
                .disabled(!actionsEnabled)
                .focused($actionsFocused)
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
                .focused($actionsFocused)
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
                .focused($actionsFocused)
                .help("Review prompt for regeneration")
                .accessibilityLabel("Review prompt for regeneration")
            }
        }
        .opacity(hovering || actionsFocused ? 1 : 0)
    }
    func copy(_ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }
}
