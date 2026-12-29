import SwiftUI

enum LibraryKind: String, Codable, CaseIterable, Identifiable {
    case assistant, prompt, summary
    var id: String { rawValue }
    var label: String {
        switch self {
        case .assistant: return "Assistants"
        case .prompt: return "Prompts"
        case .summary: return "Summaries"
        }
    }
    var symbol: String {
        switch self {
        case .assistant: return "person.crop.circle"
        case .prompt: return "text.bubble"
        case .summary: return "doc.text"
        }
    }
    var placeholder: String {
        switch self {
        case .assistant: return "Describe the role, constraints and response style for your assistant."
        case .prompt: return "Write a reusable prompt to insert in the composer."
        case .summary: return "Summarize the loaded messages, then edit the result before using it."
        }
    }
}

struct LibraryEntry: Decodable, Identifiable {
    let kind: LibraryKind
    let title, text, revision: String
    var id: String { revision }
}

struct ProjectLibrary: View {
    let database: [String]
    let messages: [Runner.TimelineMessage]
    let insert: (String) -> Void
    let include: (ProjectExcerpt) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var store = Runner()
    @ViewState private var kind: LibraryKind
    @ViewState private var selected: LibraryEntry?
    @ViewState private var title = ""
    @ViewState private var content = ""
    @ViewState private var filter = ""
    @ViewState private var calculating = false
    @ViewState private var saving = false
    @ViewState private var deleting = false
    @ViewState private var confirmDiscard = false
    @ViewState private var pendingSelection: LibraryEntry?
    @ViewState private var nextKind: LibraryKind?
    @ViewState private var closing = false
    @ViewState private var notice = ""

    init(database: [String], messages: [Runner.TimelineMessage], mode: LibraryKind,
         insert: @escaping (String) -> Void, include: @escaping (ProjectExcerpt) -> Void) {
        self.database = database
        self.messages = messages
        self.insert = insert
        self.include = include
        _kind = ViewState(initialValue: mode)
    }

    private var dirty: Bool {
        title != (selected?.title ?? "") || !content.utf8.elementsEqual((selected?.text ?? "").utf8)
    }
    private var ready: Bool { !store.active && !calculating }
    private var name: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var valid: Bool {
        !name.isEmpty && name.utf8.count <= 120 && !name.contains(where: { $0.isNewline }) &&
            content.unicodeScalars.count <= 4096 && !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    private var items: [LibraryEntry] {
        store.library.filter { item in
            item.kind == kind && (filter.isEmpty || item.title.localizedCaseInsensitiveContains(filter)
                                    || item.text.localizedCaseInsensitiveContains(filter))
        }
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("Project library", systemImage: "books.vertical").font(DesignTokens.heading)
                Spacer()
                if !ready { ProgressView().controlSize(.small) }
                Button("Done") { navigate(close: true) }.keyboardShortcut(.cancelAction).disabled(store.active)
            }.padding(16)
            Divider()
            HStack(spacing: 0) {
                navigator.frame(width: 218).background(DesignTokens.sidebar)
                Divider()
                editor
            }.disabled(!ready)
        }
        .frame(width: 710, height: 455)
        .interactiveDismissDisabled(dirty || store.active)
        .onAppear {
            store.run(database + ["library"])
            if kind == .summary && !messages.isEmpty { summarize() }
        }
        .onChange(of: store.runSerial) { _ in
            guard saving else { return }
            saving = false
            guard store.errorText.isEmpty, store.vaultIssue == nil else { return }
            let match = store.library.first { $0.kind == kind && $0.title == name }
            load(match)
            notice = match == nil ? "Deleted" : "Saved in encrypted storage"
        }
        .alert("Delete this item?", isPresented: $deleting) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { save(remove: true) }
        }
        .alert("Discard unsaved changes?", isPresented: $confirmDiscard) {
            Button("Keep editing", role: .cancel) {}
            Button("Discard", role: .destructive) { continueNavigation() }
        }
    }
    private var navigator: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Collection", selection: Binding(get: { kind }, set: { navigate(to: $0) })) {
                ForEach(LibraryKind.allCases) { value in Label(value.label, systemImage: value.symbol).tag(value) }
            }.labelsHidden()
            TextField("Filter by name or text", text: $filter)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    ForEach(items) { item in
                        Button { navigate(item: item) } label: {
                            Text(verbatim: item.title).lineLimit(2).multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                                .background(item.id == selected?.id ? DesignTokens.selected : .clear,
                                            in: RoundedRectangle(cornerRadius: 7))
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                    if items.isEmpty && ready {
                        Text(filter.isEmpty ? "Nothing saved yet" : "No matches").foregroundStyle(.secondary).padding(.top, 6)
                    }
                }
            }
            HStack {
                Button { navigate() } label: { Label("New", systemImage: "plus") }
                Spacer()
                Button { store.run(database + ["library"]) } label: { Image(systemName: "arrow.clockwise") }
                    .accessibilityLabel("Refresh saved items")
            }
        }.padding(12)
    }
    private var editor: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("Name", text: $title).font(.title3.weight(.medium)).textFieldStyle(.plain)
                .disabled(selected != nil)
            Divider()
            ZStack(alignment: .topLeading) {
                TextEditor(text: $content).font(.body).scrollContentBackground(.hidden)
                    .accessibilityLabel(kind.label + " text")
                if content.isEmpty {
                    Text(kind.placeholder).foregroundStyle(.secondary).padding(.leading, 5).allowsHitTesting(false)
                }
            }
            if kind == .summary {
                HStack {
                    Button("Summarize loaded page") { summarize() }.disabled(!content.isEmpty || messages.isEmpty)
                    Text("\(messages.count) messages · local excerpts").font(.caption).foregroundStyle(.secondary)
                }
            }
            let error = store.vaultIssue ?? store.errorText
            if !error.isEmpty { Text(error).foregroundStyle(DesignTokens.error).font(.caption) }
            else if !notice.isEmpty { Text(notice).foregroundStyle(.secondary).font(.caption) }
            HStack {
                Text("Project · " + database[2]).lineLimit(1)
                Spacer()
                Text("\(content.unicodeScalars.count) / 4096").monospacedDigit()
            }.font(.caption).foregroundStyle(.secondary)
            Divider()
            HStack {
                if selected != nil {
                    Button(role: .destructive) { deleting = true } label: { Image(systemName: "trash") }
                        .accessibilityLabel("Delete library item")
                }
                Button("Save") { save(remove: false) }.disabled(!dirty || !valid).keyboardShortcut("s")
                Spacer()
                Button(kind == .prompt ? "Insert in draft" : "Use on next send") {
                    if kind == .prompt { insert(content) }
                    else {
                        guard let checked = ShareExcerpt.checked(content), ShareExcerpt.checked(name) != nil else {
                            notice = "Remove credentials or private paths before attaching."
                            return
                        }
                        include(ProjectExcerpt(kind: kind.rawValue, path: name, query: "", text: checked, limited: false, head: nil))
                    }
                    dismiss()
                }.disabled(!valid && !(kind == .prompt && !content.isEmpty && content.unicodeScalars.count <= 4096))
                    .buttonStyle(.borderedProminent)
            }
        }.padding(18)
    }
    private func navigate(to target: LibraryKind? = nil, item: LibraryEntry? = nil, close: Bool = false) {
        nextKind = target
        pendingSelection = item
        closing = close
        if dirty { confirmDiscard = true } else { continueNavigation() }
    }
    private func continueNavigation() {
        if closing { dismiss(); return }
        if let nextKind { kind = nextKind; filter = "" }
        load(pendingSelection)
    }
    private func load(_ item: LibraryEntry?) {
        selected = item
        title = item?.title ?? ""
        content = item?.text ?? ""
        notice = ""
        store.errorText = ""
    }
    private func save(remove: Bool) {
        var fields: [String: Any] = ["kind":kind.rawValue, "title":name]
        if let selected { fields["revision"] = selected.revision }
        if remove { fields["delete"] = true } else { fields["text"] = content }
        guard let bytes = try? JSONSerialization.data(withJSONObject: fields) else { return }
        store.run(database + ["library-change"], input: String(decoding: bytes, as: UTF8.self))
        saving = store.active
    }
    private func summarize() {
        calculating = true
        let page = messages
        Task {
            let result = await Task.detached(priority: .userInitiated) { Workspace.compactSummary(timeline: page) }.value
            calculating = false
            guard !result.isEmpty, let last = page.last else { notice = "Load a page containing a request."; return }
            title = "Conversation · \(last.id)"
            content = result
        }
    }
}
