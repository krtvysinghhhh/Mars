import Combine
import SwiftUI

/// Each running turn owns its helper and result stream, even off screen.
/// Persisted history and agent state remain in the vault. Unsent text stays in memory.
@MainActor final class MarsianThreads: ObservableObject {
    struct Draft {
        var input = ""
        var folder = ""
        var agent = false
        var references: [ProjectExcerpt] = []
    }
    @Published private(set) var id = "marsian-main"
    private(set) var current = Runner()
    private var observer: AnyCancellable?
    private var parked: [String: Runner] = [:]
    private var drafts: [String: Draft] = [:]
    private var folders: [(String, String, Bool)] = []
    var pending: [String] { Set(parked.keys).union(drafts.keys).sorted() }
    var running: [String] { parked.filter { $0.value.active }.keys.sorted() }
    init() { observe() }
    private func observe() {
        observer = current.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    }
    func select(_ next: String, saving draft: Draft) -> Draft? {
        guard id != next else { return nil }
        let keep = !draft.input.isEmpty || !draft.references.isEmpty
        if keep && drafts.count >= 12 && drafts[next] == nil {
            current.errorText = "Finish an unsent draft before opening another session."
            return nil
        }
        if running.count >= 3 && parked[next]?.active != true {
            current.errorText = "Stop a running session before switching again."
            return nil
        }
        if keep { drafts[id] = draft }
        folders.removeAll { $0.0 == id }
        if !draft.folder.isEmpty {
            folders.append((id, draft.folder, draft.agent))
            if folders.count > 100 { folders.removeFirst() }
        }
        parked = parked.filter { $0.value.active || $0.value.agent?.state == "awaiting_approval" || !$0.value.errorText.isEmpty }
        if parked.count >= 12 && parked[next] == nil && current.agent?.state == "awaiting_approval" {
            current.errorText = "Resolve a pending run before opening another session."
            return nil
        }
        if current.active || current.agent?.state == "awaiting_approval" { parked[id] = current }
        current = parked.removeValue(forKey: next) ?? Runner()
        id = next
        observe()
        if let draft = drafts.removeValue(forKey: next) { return draft }
        if let folder = folders.first(where: { $0.0 == next }) { return Draft(folder: folder.1, agent: folder.2) }
        return Draft()
    }
    func reset() {
        for runner in Array(parked.values) + [current] { runner.stop(); runner.resetScope() }
        parked.removeAll()
        drafts.removeAll()
        folders.removeAll()
        current = Runner()
        id = "marsian-main"
        observe()
    }
}

struct MarsianSessionList: View {
    let database: [String]
    let selected: String
    let pending, running: [String]
    let select: (String, Int64?) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var library = Runner()
    @ViewState private var query = ""
    @ViewState private var archived = false
    @ViewState private var findText = false
    @ViewState private var rename: Runner.SessionItem?
    @ViewState private var title = ""
    @ViewState private var refresh = false

    private func choose(_ id: String, _ message: Int64? = nil) { dismiss(); select(id, message) }
    private func search() {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard findText, !term.isEmpty, !library.active else { return }
        library.run(database + ["find", term])
    }
    private func update(_ operation: [String]) {
        refresh = true
        library.run(database + operation)
    }
    private var rows: [Runner.SessionItem] {
        library.sessions.filter { item in
            item.archived == archived && (query.isEmpty || item.title.localizedCaseInsensitiveContains(query))
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Marsian sessions").font(DesignTokens.heading)
                Spacer()
                Button("New session") { choose("marsian-" + UUID().uuidString.lowercased()) }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            HStack {
                Picker("Match", selection: $findText) {
                    Text("Titles").tag(false)
                    Text("Messages").tag(true)
                }.labelsHidden().fixedSize()
                TextField(findText ? "Search all messages" : "Filter recent titles", text: $query)
                    .onSubmit { search() }.onChange(of: query) { _ in library.matches = nil }
                    .disabled(findText && library.active)
                if findText { Button("Find") { search() }.disabled(library.active || query.isEmpty) }
                else { Toggle("Archived", isOn: $archived) }
            }
            if let error = library.vaultIssue ?? (library.errorText.isEmpty ? nil : library.errorText) {
                Text(error).foregroundColor(DesignTokens.error)
            }
            if findText {
                List(library.matches ?? []) { hit in
                    Button { choose(hit.label, hit.id) } label: {
                        VStack(alignment: .leading) {
                            Text(library.sessions.first(where: { $0.id == hit.label })?.title ?? hit.label).bold()
                            Text(verbatim: hit.excerpt).lineLimit(3)
                        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }.overlay {
                    if library.active { ProgressView() }
                    else if library.matches?.isEmpty == true { Text("No matching messages") }
                }
            } else {
            List {
                ForEach(pending.filter { id in !rows.contains { $0.id == id } }, id: \.self) { id in
                    Button { choose(id) } label: {
                        Label((running.contains(id) ? "Running" : "Resume") + " · " + String(id.suffix(6)), systemImage: "clock")
                    }
                }
                ForEach(rows) { item in
                    HStack {
                        Button { choose(item.id) } label: {
                            HStack {
                                Image(systemName: item.id == selected ? "checkmark.circle.fill" : item.pinned ? "pin.fill" : "bubble.left")
                                Text(verbatim: item.title).lineLimit(1)
                                Spacer()
                                Text(running.contains(item.id) ? "Running" : pending.contains(item.id) ? "Resume" : "\(item.messages)")
                                    .font(.caption).foregroundStyle(.secondary)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        Menu {
                            Button("Rename…") { title = item.title; rename = item }
                            Button(item.pinned ? "Unpin" : "Pin") {
                                update(["flags",item.id,String(!item.pinned),String(item.archived)])
                            }
                            Button("Duplicate") { update(["duplicate",item.id,"marsian-" + UUID().uuidString.lowercased()]) }
                            Button(item.archived ? "Restore" : "Archive") {
                                update(["flags",item.id,String(item.pinned),String(!item.archived)])
                            }
                        } label: { Image(systemName: "ellipsis") }
                        .fixedSize().disabled(library.active || running.contains(item.id))
                        .accessibilityLabel("Actions for " + item.title)
                    }
                }
            }.overlay {
                if library.active { ProgressView() }
                else if rows.isEmpty && pending.isEmpty { Text("No matching sessions").foregroundStyle(.secondary) }
            }
            }
            Text(findText ? "Up to 50 results including archived conversations." :
                    "Up to 100 recent sessions. Unsent drafts stay in this window until you close it.").font(.caption)
        }
        .padding(18).frame(width: 540, height: 410)
        .onAppear { library.run(database + ["sidebar"]) }
        .onChange(of: library.runSerial) { _ in
            if refresh && library.errorText.isEmpty {
                refresh = false
                library.run(database + ["sidebar"])
            }
        }
        .alert("Rename session", isPresented: Binding(get: { rename != nil }, set: { if !$0 { rename = nil } }), presenting: rename) { item in
            TextField("Session title", text: $title)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { update(["rename",item.id,title]) }.disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }
}

extension Workspace {
    func useMarsianFolder(_ path: String) {
        if path != marsianFolder { marsianContext = [] }
        marsianFolder = path
        marsianAgent = true
        marsianReadOnly = true
        marsianGuidance = false
    }
    func addMarsianContext(_ copy: ProjectExcerpt) {
        guard marsianContext.count < 8, marsianContext.reduce(copy.text.utf8.count, { $0 + $1.text.utf8.count }) <= 131072 else {
            assistant.errorText = "Use up to eight references totaling 128 KiB."
            return
        }
        if !marsianContext.contains(copy) { marsianContext.append(copy) }
    }
    func newMarsian() { switchMarsian("marsian-" + UUID().uuidString.lowercased()) }
    func switchMarsian(_ id: String, message: Int64? = nil) {
        if id == marsianSession {
            if let message, !assistant.active { marsianEarlier = []; loadMarsian(before: message + 1) }
            return
        }
        let saved = MarsianThreads.Draft(input: marsianInput, folder: marsianFolder, agent: marsianAgent, references: marsianContext)
        guard let next = threads.select(id, saving: saved) else { return }
        marsianInput = next.input
        marsianFolder = next.folder
        marsianContext = next.references
        marsianAgent = next.agent
        marsianReadOnly = true
        marsianGuidance = false
        marsianHistory = false
        marsianActivity = false
        marsianRestore = nil
        marsianBranchText = nil
        marsianDraftPending = false
        marsianMemoriesPending = false
        marsianReload = assistant.active
        marsianEarlier = []
        marsianBefore = Int64.max
        marsianError = assistant.errorText
        if !assistant.active { loadMarsian(before: message.map { $0 + 1 } ?? .max) }
    }

    @ViewBuilder var marsianReferences: some View {
        let canSendMarsian = vaultExists && !assistant.active && !marsianInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        HStack(spacing: 9) {
            let route = marsianRoute()
            Button { showMarsianCommands = true } label: {
                Label("Commands", systemImage: "command").font(.caption)
            }
            .help("Marsian slash commands (⌘K)").accessibilityLabel("Marsian commands")
            Button { showMarsianModels = true } label: {
                HStack(spacing: 5) {
                    Image(systemName: "cpu").font(.caption)
                    Text(route.model.isEmpty ? "Choose model" : ChatComposer<EmptyView, EmptyView>.displayModel(route.model))
                        .font(.system(.callout, weight: .medium)).tracking(0.3).lineLimit(1).truncationMode(.middle)
                    Image(systemName: "chevron.down").font(.caption2)
                }
                .frame(minHeight: 32).contentShape(Rectangle())
            }.help(route.route + " · " + route.slot.rawValue).disabled(assistant.active)
            Spacer(minLength: 0)
            Button { marsianLibrary = .assistant } label: {
                Label("Library", systemImage: "books.vertical").font(.caption)
            }
            .help("Project library files").accessibilityLabel("Project library").disabled(assistant.active || !vaultExists)
            if !marsianAgent {
                Toggle("Include history", isOn: $marsianHistory).toggleStyle(.checkbox).font(.caption)
                    .help("Include earlier messages from this session once when sending to the selected model")
            }
            if !marsianFolder.isEmpty {
                Button { showMarsianContext = true } label: { Image(systemName: "paperclip") }
                    .accessibilityLabel("Add project context").help("Attach task-specific project context").disabled(!vaultExists)
            }
            DictationButton(text: $marsianInput).disabled(assistant.active).id(marsianSession)
            if assistant.active {
                Button { assistant.stop() } label: {
                    Image(systemName: "stop.fill").font(.system(.body, weight: .semibold))
                        .frame(width: 32, height: 32)
                        .foregroundColor(DesignTokens.onInk)
                        .background(DesignTokens.ink, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Stop generating")
                .help("Stop generating (Esc)")
            } else {
                Button { sendMarsian() } label: {
                    Image(systemName: "arrow.up").font(.system(.body, weight: .semibold))
                        .frame(width: 32, height: 32)
                        .foregroundColor(canSendMarsian ? DesignTokens.onInk : DesignTokens.secondaryText)
                        .background(canSendMarsian ? DesignTokens.ink : DesignTokens.hover, in: Circle())
                        .overlay(Circle().strokeBorder(canSendMarsian ? Color.clear : DesignTokens.hairline, lineWidth: 1))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(!canSendMarsian)
                .accessibilityLabel("Send to Marsian")
                .help(canSendMarsian ? "Send message (Return) · Shift+Return for a new line" : "Type a message to enable Send")
            }
        }.buttonStyle(.plain)
        if !marsianContext.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(marsianContext.indices, id: \.self) { i in
                        let copy = marsianContext[i]
                        Menu(copy.label) {
                            Text("\(copy.text.utf8.count) bytes · included on send")
                            Button("Remove") { if marsianContext.indices.contains(i) { marsianContext.remove(at: i) } }
                        }.fixedSize()
                    }
                }
            }
        }
    }

    func marsianMessage(_ message: Runner.TimelineMessage) -> some View {
        let prior = assistant.timeline.last { $0.id < message.id }
        let canAct = !assistant.active && marsianInput.isEmpty && marsianContext.isEmpty
        return MessageRow(message: message, onBranch: { branchMarsian(message, edit: false) },
            onEdit: message.role == "user" && !message.truncated ? { branchMarsian(message, edit: true) } : nil,
            onRegenerate: message.role == "assistant" && prior?.role == "user" && prior?.truncated == false
                ? { if let prior { branchMarsian(prior, edit: true) } } : nil,
            actionsEnabled: canAct)
    }
    func branchMarsian(_ item: Runner.TimelineMessage, edit: Bool) {
        guard !assistant.active, marsianInput.isEmpty, marsianContext.isEmpty else { return }
        marsianBranchText = edit ? item.body : nil
        assistant.run(marsianDB + [edit ? "fork-before" : "branch", marsianSession,
                                   "marsian-" + UUID().uuidString.lowercased(), String(item.id)])
    }

    @ViewBuilder var marsianRecovery: some View {
        if let draft = assistant.draftState, draft.session == marsianSession, !assistant.active {
            HStack {
                Text("Interrupted reply · \(draft.bytes) bytes")
                Button("Keep reply") { resolveMarsian(draft, "recover") }.disabled(draft.bytes == 0)
                Button("Discard partial reply") { resolveMarsian(draft, "discard") }
                if let original = assistant.retryPrompt {
                    Button("Edit in new session") { branchMarsian(original, edit: true) }.disabled(!marsianInput.isEmpty || !marsianContext.isEmpty)
                }
            }.padding(8)
        }
    }
    private func resolveMarsian(_ draft: Runner.Draft, _ action: String) {
        marsianReload = true
        assistant.run(marsianDB + [action, marsianSession, String(draft.turn), String(draft.bytes)])
    }

    @ViewBuilder var marsianRunHistory: some View {
        if let report = assistant.agent, !report.activity.isEmpty {
            DisclosureGroup("\(report.state) · \(report.activity.count) tool calls · ~\(report.estimated) tokens", isExpanded: $marsianActivity) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(verbatim: report.workspace).textSelection(.enabled)
                        if report.compacted > 0 { Text("\(report.compacted) earlier exchanges omitted from context") }
                        ForEach(report.activity) { item in
                            HStack {
                                Label(item.name, systemImage: item.name == "delegate" ? "arrow.triangle.branch" : "wrench")
                                Text(verbatim: item.detail).lineLimit(2)
                                Spacer()
                                Text(item.restored ? "Restored" : item.state)
                                if item.rollback && !item.restored {
                                    Button("Restore…") { marsianRestore = item }
                                        .disabled(assistant.active || report.workspace != marsianFolder)
                                }
                            }
                            if let command = item.command { CommandReview(command: command, folder: report.workspace) }
                            if !item.diff.isEmpty {
                                DisclosureGroup("Review diff") {
                                    DiffInspector(diff: item.diff) { comment in
                                        guard let text = ShareExcerpt.checked(comment) else {
                                            assistant.errorText = "Remove private paths or credentials before adding this comment."
                                            return
                                        }
                                        addMarsianContext(ProjectExcerpt(kind: "diff", path: item.detail, query: "", text: text, limited: false, head: nil))
                                    }.id(item.id)
                                }
                            }
                        }
                    }
                }.frame(maxHeight: 170)
            }.padding(.horizontal, 16)
            .confirmationDialog("Restore the file only if it still matches this change?", isPresented: Binding(
                get: { marsianRestore != nil }, set: { if !$0 { marsianRestore = nil } }), titleVisibility: .visible, presenting: marsianRestore) { item in
                Button("Restore " + item.detail) {
                    assistant.run(["agent",vault,"marsian",marsianSession,report.provider,report.model,"rollback",
                                   report.run,String(item.step),item.callID])
                }
                Button("Cancel", role: .cancel) {}
            }
        }
    }
}
