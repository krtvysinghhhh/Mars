import AppKit
import Foundation
import SwiftUI
import WebKit

/// True Side-by-Side / Unified Diff row with aligned old/new line numbers.
struct SplitDiffRow: Identifiable {
    let id = UUID()
    let leftNumber: Int?
    let rightNumber: Int?
    let leftLine: String
    let rightLine: String
    let kind: String // "context", "removed", "added", "changed", "header"
}

struct SplitDiffSheet: View {
    let diffText: String
    var onAttachLineComment: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @ViewState private var sideBySide = true
    @ViewState private var hideTests = false
    @ViewState private var selectedLine = ""
    @ViewState private var comment = ""
    @ViewState private var copied = false

    private var rows: [SplitDiffRow] {
        var out = [SplitDiffRow]()
        var skipFile = false
        var leftNum = 0
        var rightNum = 0
        let lines = diffText.components(separatedBy: .newlines)
        var idx = 0
        while idx < lines.count {
            let raw = lines[idx]
            if raw.hasPrefix("diff --git ") {
                skipFile = hideTests && (raw.localizedCaseInsensitiveContains("test") || raw.localizedCaseInsensitiveContains("spec"))
            }
            if skipFile { idx += 1; continue }
            if raw.hasPrefix("@@") {
                // Parse `@@ -a,b +c,d @@` for aligned line numbers.
                let parts = raw.split(separator: " ")
                if parts.count >= 3 {
                    let oldStart = parts[1].dropFirst().split(separator: ",").first.flatMap { Int($0) } ?? 1
                    let newStart = parts[2].dropFirst().split(separator: ",").first.flatMap { Int($0) } ?? 1
                    leftNum = oldStart
                    rightNum = newStart
                }
                out.append(SplitDiffRow(leftNumber: nil, rightNumber: nil, leftLine: raw, rightLine: raw, kind: "header"))
                idx += 1
            } else if raw.hasPrefix("diff --git") || raw.hasPrefix("+++") || raw.hasPrefix("---") {
                out.append(SplitDiffRow(leftNumber: nil, rightNumber: nil, leftLine: raw, rightLine: raw, kind: "header"))
                idx += 1
            } else if raw.hasPrefix("-") {
                // Pair contiguous `-` and `+` blocks side-by-side for replacements.
                var removed = [(Int, String)]()
                while idx < lines.count, lines[idx].hasPrefix("-"), !lines[idx].hasPrefix("---") {
                    removed.append((leftNum, lines[idx]))
                    leftNum += 1
                    idx += 1
                }
                var added = [(Int, String)]()
                while idx < lines.count, lines[idx].hasPrefix("+"), !lines[idx].hasPrefix("+++") {
                    added.append((rightNum, lines[idx]))
                    rightNum += 1
                    idx += 1
                }
                let pairCount = max(removed.count, added.count)
                for p in 0..<pairCount {
                    let l = p < removed.count ? removed[p] : nil
                    let r = p < added.count ? added[p] : nil
                    let kind = (l != nil && r != nil) ? "changed" : (l != nil ? "removed" : "added")
                    out.append(SplitDiffRow(leftNumber: l?.0, rightNumber: r?.0, leftLine: l?.1 ?? "", rightLine: r?.1 ?? "", kind: kind))
                }
            } else if raw.hasPrefix("+") {
                out.append(SplitDiffRow(leftNumber: nil, rightNumber: rightNum, leftLine: "", rightLine: raw, kind: "added"))
                rightNum += 1
                idx += 1
            } else {
                out.append(SplitDiffRow(leftNumber: leftNum, rightNumber: rightNum, leftLine: raw, rightLine: raw, kind: "context"))
                leftNum += 1
                rightNum += 1
                idx += 1
            }
        }
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Diff Review").font(.title3.weight(.semibold))
                Spacer()
                Picker("Mode", selection: $sideBySide) {
                    Text("Side-by-Side").tag(true)
                    Text("Unified").tag(false)
                }.pickerStyle(.segmented).frame(width: 190)
                Toggle("Hide tests", isOn: $hideTests).controlSize(.small)
                Button(copied ? "Copied" : "Copy diff") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(diffText, forType: .string)
                    copied = true
                }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if diffText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("No diff changes to display.").font(.callout).foregroundColor(.secondary).frame(height: 120)
            } else {
                ScrollView([.vertical, .horizontal]) {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(rows) { row in
                            if sideBySide {
                                HStack(spacing: 6) {
                                    Text(row.leftNumber.map(String.init) ?? "")
                                        .font(.system(.caption2, design: .monospaced)).foregroundColor(.secondary)
                                        .frame(width: 34, alignment: .trailing)
                                    Text(verbatim: row.leftLine)
                                        .font(.system(.caption, design: .monospaced))
                                        .frame(minWidth: 320, maxWidth: .infinity, alignment: .leading)
                                        .background((row.kind == "removed" || row.kind == "changed") && !row.leftLine.isEmpty ? Color.red.opacity(0.14) : Color.clear)
                                    Divider()
                                    Text(row.rightNumber.map(String.init) ?? "")
                                        .font(.system(.caption2, design: .monospaced)).foregroundColor(.secondary)
                                        .frame(width: 34, alignment: .trailing)
                                    Text(verbatim: row.rightLine)
                                        .font(.system(.caption, design: .monospaced))
                                        .frame(minWidth: 320, maxWidth: .infinity, alignment: .leading)
                                        .background((row.kind == "added" || row.kind == "changed") && !row.rightLine.isEmpty ? Color.green.opacity(0.14) : Color.clear)
                                }
                                .padding(.vertical, 1)
                                .background(row.kind == "header" ? DesignTokens.hover : Color.clear)
                                .onTapGesture { selectedLine = row.rightLine.isEmpty ? row.leftLine : row.rightLine }
                            } else {
                                VStack(alignment: .leading, spacing: 1) {
                                    if !row.leftLine.isEmpty && row.kind != "context" && row.kind != "header" {
                                        Text(verbatim: row.leftLine)
                                            .font(.system(.caption, design: .monospaced))
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .background(Color.red.opacity(0.14))
                                    }
                                    if !row.rightLine.isEmpty {
                                        Text(verbatim: row.rightLine)
                                            .font(.system(.caption, design: .monospaced))
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .background(row.kind == "added" || row.kind == "changed" ? Color.green.opacity(0.14) : (row.kind == "header" ? DesignTokens.hover : Color.clear))
                                    }
                                }
                                .onTapGesture { selectedLine = row.rightLine.isEmpty ? row.leftLine : row.rightLine }
                            }
                        }
                    }
                }.frame(height: 340)
            }

            if !selectedLine.isEmpty {
                HStack {
                    Text("Line: \(selectedLine)").font(.caption).lineLimit(1).frame(maxWidth: 200, alignment: .leading)
                    TextField("Add inline review comment…", text: $comment).textFieldStyle(.roundedBorder)
                    Button("Attach to composer") {
                        onAttachLineComment("Inline diff comment on `\(selectedLine)`:\n\(comment)")
                        comment = ""
                        selectedLine = ""
                        dismiss()
                    }.buttonStyle(.borderedProminent).disabled(comment.isEmpty)
                }
            }
        }
        .padding(20)
        .frame(width: 820)
    }
}

@MainActor
final class MarsBrowserController: NSObject, ObservableObject, WKNavigationDelegate {
    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var isLoading = false
    @Published var errorText = ""
    weak var webView: WKWebView?

    func load(_ raw: String) {
        errorText = ""
        guard let url = URL(string: raw), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            errorText = "Enter an http:// or https:// URL."
            return
        }
        webView?.load(URLRequest(url: url))
    }

    func goBack() { webView?.goBack() }
    func goForward() { webView?.goForward() }
    func reload() { webView?.reload() }
    func stop() { webView?.stopLoading() }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        isLoading = true
        errorText = ""
        sync(webView)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoading = false
        sync(webView)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        isLoading = false
        errorText = error.localizedDescription
        sync(webView)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        isLoading = false
        errorText = error.localizedDescription
        sync(webView)
    }

    private func sync(_ webView: WKWebView) {
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
    }
}

/// Native macOS WKWebView wrapper for Embedded Browser Preview & HTML Artifacts.
struct MarsWebView: NSViewRepresentable {
    @ObservedObject var controller: MarsBrowserController
    let initialURL: String
    func makeNSView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.navigationDelegate = controller
        controller.webView = wv
        controller.load(initialURL)
        return wv
    }
    func updateNSView(_ webView: WKWebView, context: Context) {
        controller.webView = webView
    }
}

struct EmbeddedBrowserSheet: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var controller = MarsBrowserController()
    @ViewState private var urlInput = "http://127.0.0.1:3000"

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Embedded Browser Preview").font(.title3.weight(.semibold))
                Spacer()
                if controller.isLoading { ProgressView().controlSize(.small) }
                Button("Open Externally") {
                    if let url = URL(string: urlInput) { NSWorkspace.shared.open(url) }
                }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            HStack(spacing: 6) {
                Button { controller.goBack() } label: { Image(systemName: "chevron.left") }
                    .disabled(!controller.canGoBack).accessibilityLabel("Back")
                Button { controller.goForward() } label: { Image(systemName: "chevron.right") }
                    .disabled(!controller.canGoForward).accessibilityLabel("Forward")
                if controller.isLoading {
                    Button { controller.stop() } label: { Image(systemName: "xmark") }.accessibilityLabel("Stop")
                } else {
                    Button { controller.reload() } label: { Image(systemName: "arrow.clockwise") }.accessibilityLabel("Reload")
                }
                TextField("http://127.0.0.1:3000", text: $urlInput).textFieldStyle(.roundedBorder)
                    .onSubmit { controller.load(urlInput) }
                Button("Load") { controller.load(urlInput) }.buttonStyle(.borderedProminent)
            }
            if !controller.errorText.isEmpty {
                Text(controller.errorText).font(.caption).foregroundColor(DesignTokens.error)
            }
            MarsWebView(controller: controller, initialURL: urlInput)
                .frame(height: 420)
                .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .padding(20)
        .frame(width: 780)
    }
}

/// Frozen-Snapshot SOUL.md / MEMORY.md / USER.md Editor + Code Mode + Web Fetch + Independent /review.
struct MemoryAndCodeModeSheet: View {
    @ObservedObject var runner: Runner
    let workspace: String
    var onInsertText: ((String) -> Void)?
    @Environment(\.dismiss) private var dismiss
    @ViewState private var tab = 0
    @ViewState private var memKind = "memory"
    @ViewState private var memBody = ""
    @ViewState private var script = "import mars_tools\nprint(mars_tools.list_dir())"
    @ViewState private var fetchURL = "https://"
    @ViewState private var notice = ""
    @ViewState private var pendingSaveKind: String? = nil

    private var memRoot: String {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("MarsDevelopment/memories", isDirectory: true)
        if let base { try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true) }
        return base?.path ?? "/tmp/mars-memories"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Memory Files, Code Mode & Web Fetch").font(.title3.weight(.semibold))
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Picker("Tool", selection: $tab) {
                Text("SOUL / MEMORY / USER").tag(0)
                Text("Code Mode (PTC)").tag(1)
                Text("Web Fetch").tag(2)
            }.pickerStyle(.segmented)

            if tab == 0 {
                Text("Frozen session-start memory files keep prompt/KV caches warm even when updated mid-session.")
                    .font(.caption).foregroundColor(.secondary)
                HStack {
                    Picker("File", selection: $memKind) {
                        Text("MEMORY.md").tag("memory")
                        Text("USER.md").tag("user")
                        Text("SOUL.md").tag("soul")
                    }.pickerStyle(.segmented)
                    Button("Load Snapshot") {
                        pendingSaveKind = nil
                        notice = ""
                        runner.run(["memory-snapshot", memRoot])
                    }.disabled(runner.active)
                }
                TextEditor(text: $memBody).font(.system(.caption, design: .monospaced)).frame(height: 110)
                HStack {
                    Button("Save File") {
                        pendingSaveKind = memKind
                        notice = "Saving \(memKind.uppercased()).md…"
                        runner.run(["memory-save", memRoot, memKind], input: memBody)
                    }.buttonStyle(.borderedProminent).disabled(runner.active)
                    Button("Curate Stale Skills") {
                        pendingSaveKind = nil
                        notice = ""
                        let skillsDir = memRoot.replacingOccurrences(of: "/memories", with: "/skills")
                        runner.run(["skills-curate", skillsDir])
                    }.disabled(runner.active)
                }
            } else if tab == 1 {
                Text("Run a sandboxed, read-only Python 3 script confined to your selected project workspace (no network, 30s timeout, 50 KiB cap).")
                    .font(.caption).foregroundColor(.secondary)
                HStack(spacing: 6) {
                    Image(systemName: workspace.isEmpty ? "exclamationmark.triangle" : "folder")
                        .foregroundColor(workspace.isEmpty ? DesignTokens.warning : DesignTokens.secondaryText)
                    Text(workspace.isEmpty ? "No project workspace selected. Choose a project folder in Chat or Marsian first." : workspace)
                        .font(.caption)
                        .foregroundColor(workspace.isEmpty ? DesignTokens.warning : DesignTokens.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                TextEditor(text: $script).font(.system(.caption, design: .monospaced)).frame(height: 120)
                Button("Run Code Mode Script") {
                    pendingSaveKind = nil
                    notice = ""
                    runner.run(["codemode", workspace], input: script)
                }.buttonStyle(.borderedProminent).disabled(workspace.isEmpty || script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || runner.active)
            } else {
                Text("Fetch a public HTTPS URL through Mars's SSRF-safe PublicDns client and strip HTML to plain text.")
                    .font(.caption).foregroundColor(.secondary)
                HStack {
                    TextField("https://example.com/docs", text: $fetchURL).textFieldStyle(.roundedBorder)
                    Button("Fetch") {
                        pendingSaveKind = nil
                        notice = ""
                        runner.run(["web-fetch", fetchURL])
                    }.buttonStyle(.borderedProminent).disabled(fetchURL.count < 9 || runner.active)
                }
            }

            if !runner.errorText.isEmpty {
                Text(runner.errorText).font(.caption).foregroundColor(DesignTokens.error)
            } else if !notice.isEmpty {
                Text(notice).font(.caption).foregroundColor(.secondary)
            }
            if !runner.output.isEmpty {
                ScrollView {
                    Text(verbatim: runner.output).font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: 140)
                if let onInsertText {
                    Button("Insert output into prompt") {
                        onInsertText(runner.output)
                        dismiss()
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 600)
        .onChange(of: runner.runSerial) { _ in
            guard !runner.active, let savedKind = pendingSaveKind else { return }
            pendingSaveKind = nil
            if runner.errorText.isEmpty {
                notice = "Saved \(savedKind.uppercased()).md."
            } else {
                notice = ""
            }
        }
    }
}
