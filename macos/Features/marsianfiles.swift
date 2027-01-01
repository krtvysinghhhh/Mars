import AppKit
import SwiftUI

struct ProjectFileResult: Decodable {
    let path, revision: String
    let text, diff, pin: String?
    let saved: Bool?
}

struct MarsianDocument: Identifiable {
    let id = UUID()
    let path: String
    var revision: String
    var original: String
    var buffer: String
    var checkpoints: [String] = []
    var dirty: Bool { !original.utf8.elementsEqual(buffer.utf8) }
    mutating func commit(revision next: String) {
        if !original.isEmpty {
            checkpoints.append(original)
            checkpoints = Array(checkpoints.suffix(8))
        }
        revision = next
        original = buffer
    }
}

// One NSTextView per visible file. Native Find, undo, and selection are local
// to this editor. Disable substitutions that corrupt code while typing.
private struct SourceEditor: NSViewRepresentable {
    @Binding var text: String
    let writable: Bool
    let jump: Int
    final class Coordinator: NSObject, NSTextViewDelegate {
        var value: Binding<String>
        var lastJump = -1
        init(_ value: Binding<String>) { self.value = value }
        func textDidChange(_ notification: Notification) {
            if let editor = notification.object as? NSTextView { value.wrappedValue = editor.string }
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator($text) }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        guard let editor = scroll.documentView as? NSTextView else { return scroll }
        editor.isRichText = false
        editor.allowsUndo = true
        editor.usesFindBar = true
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isContinuousSpellCheckingEnabled = false
        editor.isAutomaticLinkDetectionEnabled = false
        editor.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        editor.textContainerInset = NSSize(width: 12, height: 12)
        editor.string = text
        editor.setAccessibilityLabel("File contents")
        editor.delegate = context.coordinator
        return scroll
    }
    func updateNSView(_ view: NSScrollView, context: Context) {
        guard let editor = view.documentView as? NSTextView else { return }
        context.coordinator.value = $text
        editor.isEditable = writable
        if !editor.string.utf8.elementsEqual(text.utf8) { editor.string = text }
        if context.coordinator.lastJump != jump {
            context.coordinator.lastJump = jump
            guard jump > 0 else { return }
            let source = editor.string as NSString
            var offset = 0
            for _ in 1..<jump where offset < source.length {
                offset = NSMaxRange(source.lineRange(for: NSRange(location: offset, length: 0)))
            }
            let range = source.lineRange(for: NSRange(location: offset, length: 0))
            editor.setSelectedRange(range)
            editor.scrollRangeToVisible(range)
        }
    }
}

struct MarsianFiles: View {
    let database: [String]
    let session, folder: String
    let readOnly: Bool
    let initialSection: String
    let attach: (ProjectExcerpt) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var tree = Runner()
    @StateObject private var editor = Runner()
    @ViewState private var documents: [MarsianDocument] = []
    @ViewState private var selected: UUID?
    @ViewState private var jump = 0
    @ViewState private var pendingLine = 0
    @ViewState private var directory = ""
    @ViewState private var query = ""
    @ViewState private var kind = "folder"
    @ViewState private var newPath = ""
    @ViewState private var create = false
    @ViewState private var review: ProjectFileResult?
    @ViewState private var commands = false
    @ViewState private var inspectingSwift = false
    @ViewState private var gitChange: GitChange?
    @ViewState private var closing: UUID?
    @ViewState private var discard = false
    @ViewState private var note = ""
    private var current: Int? { documents.firstIndex { $0.id == selected } }
    private var dirty: Bool { documents.contains { $0.dirty } }
    private var searching: Bool { kind == "glob" || kind == "search" }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "folder")
                Text(verbatim: folder).truncationMode(.middle).lineLimit(1).help(folder)
                Spacer()
                Text(readOnly ? "Plan · Read only" : "Build · Review before saving").foregroundStyle(.secondary)
                Button("Done") { close(nil) }.keyboardShortcut(.cancelAction).disabled(editor.active)
            }.padding(12)
            Divider()
            HStack(spacing: 0) {
                navigator.frame(width: 226).background(DesignTokens.sidebar)
                Divider()
                VStack(spacing: 0) {
                    tabs
                    if let index = current {
                        document(index)
                    } else {
                        Spacer()
                        Image(systemName: "doc.text.magnifyingglass").font(.largeTitle)
                        Text(kind == "git" ? "Review a change" : "Open a project file").font(.headline).padding(.top, 10)
                        Text(kind == "git" ? "Choose a file to compare revisions and add comments." :
                                "Search by name or text, or browse the folder.").foregroundStyle(.secondary)
                        Spacer()
                    }
                    if editor.active { ProgressView().controlSize(.small).padding(6) }
                    if let issue = editor.vaultIssue ?? (editor.errorText.isEmpty ? nil : editor.errorText) {
                        Text(issue).foregroundColor(DesignTokens.error).padding(8)
                    } else if !note.isEmpty { Text(note).foregroundStyle(.secondary).padding(6) }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: 820, height: 510)
        .interactiveDismissDisabled(dirty || editor.active)
        .onAppear { if initialSection == kind { browse() } else { kind = initialSection } }
        .onDisappear { tree.stop(); editor.stop() }
        .onChange(of: editor.runSerial) { _ in receive() }
        .alert("Discard unsaved changes?", isPresented: $discard) {
            Button("Keep editing", role: .cancel) {}
            Button("Discard", role: .destructive) { finishClose(closing) }
        }
        .alert("Create text file", isPresented: $create) {
            TextField("Relative file path", text: $newPath)
            Button("Cancel", role: .cancel) {}
            Button("Create draft") { open(newPath, new: true) }.disabled(newPath.isEmpty)
        } message: { Text("The parent folder must already exist. Nothing is written until you review and save.") }
        .sheet(item: $gitChange) { change in
            GitReview(database: database, session: session, folder: folder, change: change,
                      attach: attach) { open(change.path) }
        }
        .sheet(isPresented: $commands) {
            if let current { FileCommands(database: database, session: session, folder: folder, path: documents[current].path) }
        }
        .sheet(isPresented: Binding(get: { review != nil }, set: { if !$0 { review = nil } })) {
            if let review, let pin = review.pin, let diff = review.diff, let index = current {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Review changes").font(.title2.weight(.semibold))
                    Text(verbatim: review.path).lineLimit(2)
                    ScrollView([.vertical,.horizontal]) {
                        Text(verbatim: diff).font(DesignTokens.mono).textSelection(.enabled)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    HStack {
                        Button("Keep editing") { self.review = nil }.keyboardShortcut(.cancelAction)
                        Spacer()
                        Button("Save to project") {
                            self.review = nil
                            write(index, approval: pin)
                        }.buttonStyle(.borderedProminent)
                    }
                }.padding(18).frame(width: 680, height: 450)
            }
        }
    }

    private var tabs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(documents) { file in
                    HStack(spacing: 6) {
                        Button((file.dirty ? "• " : "") + (file.path as NSString).lastPathComponent) {
                            selected = file.id; jump = 0; note = ""
                        }.help(file.path)
                        Button { close(file.id) } label: { Image(systemName: "xmark").font(.caption) }
                            .accessibilityLabel("Close " + file.path)
                    }.buttonStyle(.plain).padding(7)
                    .background(selected == file.id ? DesignTokens.selected : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                }
            }.padding(6)
        }.frame(height: 42).disabled(editor.active)
    }

    private func document(_ i: Int) -> some View {
        let file = documents[i]
        let id = file.id
        let value = Binding<String>(get: { documents.first { $0.id == id }?.buffer ?? "" }, set: { text in
            guard let n = documents.firstIndex(where: { $0.id == id }) else { return }
            documents[n].buffer = text
            note = ""
        })
        return VStack(spacing: 0) {
            SourceEditor(text: value, writable: !readOnly && !editor.active, jump: jump).id(id)
            Divider()
            Text(verbatim: file.path).font(.caption).lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.top, 6)
            HStack {
                Button("Attach") {
                    attach(ProjectExcerpt(kind: "file", path: file.path, query: "", text: file.buffer, limited: false, head: nil))
                    dismiss()
                }.disabled(dirty || file.buffer.isEmpty || file.buffer.utf8.count > 65536)
                    .help("Attach this saved snapshot to the next prompt. Save all tabs first. Maximum 64 KiB.")
                if file.path.lowercased().hasSuffix(".swift") {
                    Button("Inspect Swift…") { inspectingSwift = true }
                        .help("Inspect this buffer with the local Swift language server")
                        .sheet(isPresented: $inspectingSwift) {
                            SwiftInspection(source: file.buffer, writable: !readOnly, jump: { line in
                                jump = line
                                inspectingSwift = false
                            }, replace: { newValue in
                                guard !readOnly, !editor.active, selected == id,
                                      value.wrappedValue.utf8.elementsEqual(file.buffer.utf8) else { return }
                                value.wrappedValue = newValue
                                inspectingSwift = false
                                note = "Updated the draft. Review changes before saving."
                            })
                        }
                }
                if !readOnly { Button("Commands…") { commands = true }.disabled(file.dirty) }
                Spacer()
                if !readOnly {
                    Menu("Checkpoints") {
                        Button("Discard edits") { value.wrappedValue = file.original }.disabled(!file.dirty)
                        ForEach(file.checkpoints.indices.reversed(), id: \.self) { j in
                            Button("Load revision −\(file.checkpoints.count-j)") { value.wrappedValue = file.checkpoints[j] }
                        }
                    }.fixedSize().help("Restore to the editor, then review and save. Kept until the tab closes.")
                    Button("Review changes") { write(i, approval: "review") }
                        .disabled(!file.dirty || file.buffer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || file.buffer.utf8.count > 131072)
                        .keyboardShortcut("s")
                }
            }.disabled(editor.active).padding(10)
        }
    }

    private var navigator: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker("Browse", selection: $kind) {
                    Text("Files").tag("folder")
                    Text("File names").tag("glob")
                    Text("Search text").tag("search")
                    Text("Git changes").tag("git")
                    Text("Skills").tag("skill")
                }.labelsHidden().onChange(of: kind) { _ in directory = ""; query = ""; if !searching { browse() } }
                if !readOnly {
                    Button { newPath = directory.isEmpty ? "" : directory + "/"; create = true } label: {
                        Image(systemName: "doc.badge.plus")
                    }.accessibilityLabel("New file")
                }
                Button { browse() } label: { Image(systemName: "arrow.clockwise") }.accessibilityLabel("Refresh")
                    .disabled(searching && query.isEmpty)
            }.disabled(tree.active || editor.active)
            if searching {
                TextField(kind == "glob" ? "Pattern, e.g. *.swift" : "Search project", text: $query)
                    .onSubmit { browse() }.disabled(tree.active)
            } else if kind == "folder" && !directory.isEmpty {
                Button { directory = (directory as NSString).deletingLastPathComponent; browse() } label: {
                    Label(directory, systemImage: "arrow.up").lineLimit(1).truncationMode(.head)
                }.disabled(tree.active)
            }
            if tree.active { ProgressView().controlSize(.small) }
            if let issue = tree.vaultIssue ?? (tree.errorText.isEmpty ? nil : tree.errorText) {
                Text(issue).foregroundColor(DesignTokens.error)
            } else if let result = tree.projectExcerpt, result.kind == kind, result.query == query {
                if let branch = result.head { Text(verbatim: branch).font(.caption).lineLimit(1) }
                if result.limited { Text("Partial results").font(.caption) }
                if result.text.isEmpty { Text("No matches").foregroundStyle(.secondary) }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        let names = result.text.components(separatedBy: "\n")
                        ForEach(names.indices, id: \.self) { i in
                            if !names[i].isEmpty { entry(names[i]) }
                        }
                    }
                }.disabled(editor.active || tree.active)
            }
            Spacer(minLength: 0)
        }.padding(10)
    }

    @ViewBuilder private func entry(_ row: String) -> some View {
        if kind == "git" {
            if let change = GitChange(row) {
                Button { gitChange = change } label: {
                    HStack(spacing: 8) {
                        Image(systemName: change.symbol).foregroundColor(change.color).frame(width: 18)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: change.path).lineLimit(1).truncationMode(.middle)
                            Text(change.status).font(.caption).foregroundStyle(.secondary)
                        }
                    }.padding(.vertical, 4).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain).help(row).accessibilityLabel("Review " + row)
            } else {
                Text(verbatim: row).font(.caption).foregroundStyle(.secondary).padding(.vertical, 6)
            }
        } else {
            let dir = kind == "folder" && row.hasSuffix("/")
            Button {
                if dir {
                    directory = joined(String(row.dropLast()))
                    browse()
                } else if kind == "search" {
                    let parts = row.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
                    if parts.count == 3, let number = Int(parts[1]), (1...65536).contains(number) {
                        open(String(parts[0]), line: number)
                    } else { note = "Open this result from Files." }
                } else { open(joined(row)) }
            } label: {
                Label(row, systemImage: dir ? "folder" : "doc.text").lineLimit(kind == "search" ? 3 : 1)
                    .truncationMode(.middle).padding(.vertical, 4).frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).help(row)
        }
    }
    private func joined(_ name: String) -> String { directory.isEmpty ? name : directory + "/" + name }
    private func browse() {
        guard !tree.active, !searching || !query.isEmpty else { return }
        tree.run(database + ["project-context",session,folder,kind,directory,query])
    }
    private func open(_ path: String, line: Int = 0, new: Bool = false) {
        guard !editor.active else { return }
        note = ""
        pendingLine = line
        if let file = documents.first(where: { $0.path.utf8.elementsEqual(path.utf8) }) {
            selected = file.id
            jump = line
            return
        }
        guard documents.count < 12 else { note = "Close a tab before opening another file."; return }
        editor.run(database + ["project-file",session,folder,path,"-",new ? "new" : "open"])
    }
    private func write(_ i: Int, approval: String) {
        let file = documents[i]
        guard !readOnly, !editor.active else { return }
        editor.run(database + ["project-file",session,folder,file.path,file.revision,approval], input: file.buffer)
    }
    private func receive() {
        guard let result = editor.projectFile else { return }
        if let text = result.text {
            let file = MarsianDocument(path: result.path, revision: result.revision, original: text, buffer: text)
            documents.append(file)
            selected = file.id
            jump = pendingLine
        } else if let current, documents[current].path.utf8.elementsEqual(result.path.utf8) {
            if result.saved == true {
                documents[current].commit(revision: result.revision)
                note = "Saved to project"
                if kind == "folder" || kind == "git" { browse() }
            } else if result.revision == documents[current].revision { review = result }
        }
    }
    private func close(_ id: UUID?) {
        if documents.contains(where: { (id == nil || id == $0.id) && $0.dirty }) { closing = id; discard = true }
        else { finishClose(id) }
    }
    private func finishClose(_ id: UUID?) {
        guard let id else { dismiss(); return }
        documents.removeAll { $0.id == id }
        if selected == id { selected = documents.last?.id; jump = 0 }
    }
}

private struct GitChange: Identifiable {
    let id, status, path, symbol: String
    let color: Color
    var staged: Bool { status.hasPrefix("Staged ") }
    var removed: Bool { status == "Deleted" || status == "Staged deletion" }

    init?(_ row: String) {
        guard let separator = row.range(of: " · "), separator.upperBound < row.endIndex else { return nil }
        id = row
        status = String(row[..<separator.lowerBound])
        path = String(row[separator.upperBound...])
        switch status {
        case "Conflict": (symbol, color) = ("exclamationmark.triangle", .orange)
        case "Untracked", "Staged addition": (symbol, color) = ("plus.circle", .green)
        case "Deleted", "Staged deletion": (symbol, color) = ("minus.circle", .red)
        case "Modified", "Staged change": (symbol, color) = ("pencil.circle", .accentColor)
        default: return nil
        }
    }
}

private struct GitReview: View {
    let database: [String]
    let session, folder: String
    let change: GitChange
    let attach: (ProjectExcerpt) -> Void
    let open: () -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var reader = Runner()
    @ViewState private var warning = ""

    private func load() {
        warning = ""
        reader.run(database + ["project-context", session, folder, "git", change.path, change.staged ? "staged" : "working"])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: change.symbol).foregroundColor(change.color)
                Text(verbatim: change.path).font(.headline).lineLimit(1).truncationMode(.middle).help(change.path)
                Spacer()
                Button { load() } label: { Image(systemName: "arrow.clockwise") }
                    .accessibilityLabel("Refresh diff").disabled(reader.active)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text(change.staged ? "Staged changes · HEAD to index" : "Working changes · saved files on disk")
                .font(.callout).foregroundStyle(.secondary)
            Divider()
            if reader.active {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let issue = reader.vaultIssue ?? (reader.errorText.isEmpty ? nil : reader.errorText) {
                Text(issue).foregroundColor(DesignTokens.error)
                Spacer()
            } else if let result = reader.projectExcerpt {
                if result.limited {
                    Label("Partial diff · only the first 16 KiB are shown", systemImage: "info.circle").font(.callout)
                }
                ScrollView {
                    DiffInspector(diff: result.text) { comment in
                        guard let text = ShareExcerpt.checked(comment) else {
                            warning = "Remove private paths or credentials before adding a comment."
                            return
                        }
                        attach(ProjectExcerpt(kind: "git", path: result.path, query: result.query,
                                              text: text, limited: result.limited, head: result.head))
                        dismiss()
                    }.id(reader.runSerial)
                }
            }
            if !warning.isEmpty { Text(warning).foregroundColor(DesignTokens.error) }
            HStack {
                if !change.removed { Button("Open file") { dismiss(); open() } }
                Spacer()
                if let result = reader.projectExcerpt, !reader.active {
                    Button(result.limited ? "Attach partial diff" : "Attach diff") {
                        attach(result)
                        dismiss()
                    }.buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(16).frame(width: 730, height: 480)
        .onAppear { load() }
        .onDisappear { reader.stop() }
    }
}
