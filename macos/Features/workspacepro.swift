import AppKit
import Foundation
import SwiftUI
import WebKit

/// True Side-by-Side Split Diff row parsed from unified diff output.
struct SplitDiffRow: Identifiable {
    let id = UUID()
    let leftLine: String
    let rightLine: String
    let kind: String // "context", "removed", "added", "header"
}

struct SplitDiffSheet: View {
    let diffText: String
    var onAttachLineComment: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @ViewState private var hideTests = false
    @ViewState private var selectedLine = ""
    @ViewState private var comment = ""

    private var rows: [SplitDiffRow] {
        var out = [SplitDiffRow]()
        var skipFile = false
        for raw in diffText.components(separatedBy: .newlines) {
            if raw.hasPrefix("diff --git ") {
                skipFile = hideTests && (raw.contains("test") || raw.contains("Test") || raw.contains("spec"))
            }
            if skipFile { continue }
            if raw.hasPrefix("@@") || raw.hasPrefix("diff --git") || raw.hasPrefix("+++") || raw.hasPrefix("---") {
                out.append(SplitDiffRow(leftLine: raw, rightLine: raw, kind: "header"))
            } else if raw.hasPrefix("-") {
                out.append(SplitDiffRow(leftLine: raw, rightLine: "", kind: "removed"))
            } else if raw.hasPrefix("+") {
                out.append(SplitDiffRow(leftLine: "", rightLine: raw, kind: "added"))
            } else {
                out.append(SplitDiffRow(leftLine: raw, rightLine: raw, kind: "context"))
            }
        }
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Side-by-Side Split Diff").font(.title3.weight(.semibold))
                Spacer()
                Toggle("Hide test files", isOn: $hideTests).controlSize(.small)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(rows) { row in
                        HStack(spacing: 8) {
                            Text(verbatim: row.leftLine)
                                .font(.system(.caption, design: .monospaced))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(row.kind == "removed" ? Color.red.opacity(0.14) : Color.clear)
                            Divider()
                            Text(verbatim: row.rightLine)
                                .font(.system(.caption, design: .monospaced))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(row.kind == "added" ? Color.green.opacity(0.14) : Color.clear)
                        }
                        .padding(.vertical, 1)
                        .background(row.kind == "header" ? DesignTokens.hover : Color.clear)
                        .onTapGesture {
                            selectedLine = row.rightLine.isEmpty ? row.leftLine : row.rightLine
                        }
                    }
                }
            }.frame(height: 320)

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
        .frame(width: 780)
    }
}

/// Native macOS WKWebView wrapper for Embedded Browser Preview & HTML Artifacts.
struct MarsWebView: NSViewRepresentable {
    let urlString: String
    func makeNSView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        return WKWebView(frame: .zero, configuration: cfg)
    }
    func updateNSView(_ webView: WKWebView, context: Context) {
        if let url = URL(string: urlString), webView.url?.absoluteString != urlString {
            webView.load(URLRequest(url: url))
        }
    }
}

struct EmbeddedBrowserSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ViewState private var urlInput = "http://127.0.0.1:3000"
    @ViewState private var activeURL = "http://127.0.0.1:3000"

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Embedded Browser Preview").font(.title3.weight(.semibold))
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            HStack {
                TextField("http://127.0.0.1:3000", text: $urlInput).textFieldStyle(.roundedBorder)
                Button("Load") { activeURL = urlInput }.buttonStyle(.borderedProminent)
            }
            MarsWebView(urlString: activeURL)
                .frame(height: 420)
                .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .padding(20)
        .frame(width: 760)
    }
}

/// Interactive macOS region SnapShot (`screencapture -i -c`) -> PNG data.
enum ScreenSnapShotHelper {
    @MainActor
    static func captureRegionToClipboard() -> Data? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        proc.arguments = ["-i", "-c"]
        do {
            try proc.run()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else { return nil }
            return ComposerQueueStore.clipboardImagePNG()
        } catch {
            return nil
        }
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
                    Button("Load Snapshot") { runner.run(["memory-snapshot", memRoot]) }.disabled(runner.active)
                }
                TextEditor(text: $memBody).font(.system(.caption, design: .monospaced)).frame(height: 110)
                HStack {
                    Button("Save File") {
                        runner.run(["memory-save", memRoot, memKind], input: memBody)
                        notice = "Saved \(memKind).md"
                    }.buttonStyle(.borderedProminent).disabled(runner.active)
                    Button("Curate Stale Skills") {
                        let skillsDir = memRoot.replacingOccurrences(of: "/memories", with: "/skills")
                        runner.run(["skills-curate", skillsDir])
                    }.disabled(runner.active)
                }
            } else if tab == 1 {
                Text("Run a bounded Python 3 script with `mars_tools` confined to your workspace (30s timeout, 50 KiB cap).")
                    .font(.caption).foregroundColor(.secondary)
                TextEditor(text: $script).font(.system(.caption, design: .monospaced)).frame(height: 120)
                Button("Run Code Mode Script") {
                    runner.run(["codemode", workspace.isEmpty ? NSHomeDirectory() : workspace], input: script)
                }.buttonStyle(.borderedProminent).disabled(script.isEmpty || runner.active)
            } else {
                Text("Fetch a public HTTPS URL through Mars's SSRF-safe PublicDns client and strip HTML to plain text.")
                    .font(.caption).foregroundColor(.secondary)
                HStack {
                    TextField("https://example.com/docs", text: $fetchURL).textFieldStyle(.roundedBorder)
                    Button("Fetch") {
                        runner.run(["web-fetch", fetchURL])
                    }.buttonStyle(.borderedProminent).disabled(fetchURL.count < 9 || runner.active)
                }
            }

            if !notice.isEmpty { Text(notice).font(.caption).foregroundColor(.secondary) }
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
    }
}
