import SwiftUI

enum MarsianCommand: String, CaseIterable, Identifiable {
    case new, sessions, plan, build, chat, files, find, changes, skills, context, commands
    case library, compact, folder, projects, model, tasks, permissions, memory, history, last, help
    var id: String { "/" + rawValue }
    var title: String {
        switch self {
        case .new: return "Start a new session"
        case .sessions: return "Find a session or message"
        case .plan: return "Research without writes or commands"
        case .build: return "Review each change before applying"
        case .chat: return "Return to conversation without tools"
        case .files: return "Browse and edit project files"
        case .find: return "Search project contents"
        case .changes: return "Inspect tracked changes"
        case .skills: return "Browse local skills"
        case .context: return "Review a reference to include"
        case .commands: return "Run a reviewed file command"
        case .library: return "Use a saved assistant, prompt or summary"
        case .compact: return "Summarize the loaded messages on this Mac"
        case .folder: return "Choose a project folder"
        case .projects: return "Open a saved folder"
        case .model: return "Choose a model for this mode"
        case .tasks: return "Tasks and schedules"
        case .permissions: return "Manage permissions and MCP"
        case .memory: return "Instructions and memory"
        case .history: return "Toggle history for the next chat message"
        case .last: return "Load the latest agent run"
        case .help: return "Browse commands"
        }
    }
    static func matches(_ text: String) -> [Self] {
        let filter = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return allCases.filter { filter.isEmpty || $0.id.localizedCaseInsensitiveContains(filter) ||
            $0.title.localizedCaseInsensitiveContains(filter) }
    }
}

struct MarsianPalette: View {
    let perform: (MarsianCommand) -> Void
    @Environment(\.dismiss) private var dismiss
    @ViewState private var query = ""
    @FocusState private var focused: Bool
    private func choose(_ item: MarsianCommand) {
        dismiss()
        DispatchQueue.main.async { perform(item) }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                TextField("Search Marsian commands", text: $query).focused($focused)
                    .onSubmit { if let first = MarsianCommand.matches(query).first { choose(first) } }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            List(MarsianCommand.matches(query)) { command in
                Button { choose(command) } label: {
                    HStack {
                        Text(command.id).font(DesignTokens.mono).frame(width: 108, alignment: .leading)
                        Text(command.title)
                        Spacer()
                    }.padding(.vertical, 3).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            Text("Type a command on its own, or put @file:path or @folder:path on a separate line to review a reference.").font(.caption)
        }.padding(16).frame(width: 500, height: 390).onAppear { focused = true }
    }
}

struct MarsianModelPicker: View {
    let choices: [String]
    let mode: String
    @Binding var preference: String
    @ViewState private var query = ""
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(mode + " model").font(DesignTokens.heading)
                Spacer()
                Button("Follow Chat") { preference = ""; dismiss() }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            TextField("Find a provider or model", text: $query)
            List(choices.filter { query.isEmpty || $0.localizedCaseInsensitiveContains(query) }, id: \.self) { item in
                if let choice = ModelRoute.selection(item) {
                    Button { preference = item; dismiss() } label: {
                        HStack {
                            Image(systemName: preference == item ? "checkmark.circle.fill" : "cpu")
                            Text(verbatim: choice.model).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(choice.route + " · " + choice.slot.rawValue).font(.caption).foregroundStyle(.secondary)
                        }.padding(.vertical, 4).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
            Text("Uses the current catalog, favorites, recent models and saved preferences. Choosing a model saves it for this mode. Tool support is checked before running.").font(.caption)
        }.padding(18).frame(width: 510, height: 400)
    }
}

extension Workspace {
    var marsianChoices: [String] {
        let catalog = runner.models.map { ModelRoute.entry(provider, $0, runner.slot) }
        let recents = rememberModels ? recentModels.split(separator: ",").map(String.init) : []
        let saved = [marsianCoding, marsianEveryday, marsianReasoning, marsianVision, marsianBackground]
        var seen = Set<String>()
        return ([favoriteID] + saved + favoriteList + recents + catalog).compactMap { item in
            guard let entry = ModelRoute.selection(item) else { return nil }
            let key = ModelRoute.entry(entry.route, entry.model, entry.slot)
            return seen.insert(key).inserted ? key : nil
        }
    }

    var missingReference: String? {
        for marker in ProjectExcerpt.references(marsianInput) {
            if !marsianContext.contains(where: { $0.kind == marker.kind && $0.path.utf8.elementsEqual(marker.path.utf8) }) {
                return "@" + marker.kind + ":" + marker.path
            }
        }
        return nil
    }

    func presentMarsianFiles(_ kind: String) {
        if marsianFolder.isEmpty { chooseAgentFolder(marsian: true) }
        guard !marsianFolder.isEmpty else { return }
        marsianFileSection = kind
        showMarsianFiles = true
    }

    func runMarsianCommand(_ action: MarsianCommand) {
        guard !assistant.active || [.sessions, .new, .help].contains(action) else {
            assistant.errorText = "Wait for this operation to finish first."
            return
        }
        switch action {
        case .new: newMarsian()
        case .sessions: showMarsianSessions = true
        case .plan, .build:
            if marsianFolder.isEmpty { chooseAgentFolder(marsian: true) }
            guard !marsianFolder.isEmpty else { return }
            marsianAgent = true
            marsianReadOnly = action == .plan
        case .chat: marsianAgent = false
        case .files: presentMarsianFiles("folder")
        case .find: presentMarsianFiles("search")
        case .changes: presentMarsianFiles("git")
        case .skills: presentMarsianFiles("skill")
        case .context:
            if marsianFolder.isEmpty { chooseAgentFolder(marsian: true) }
            if !marsianFolder.isEmpty { showMarsianContext = true }
        case .commands:
            guard marsianAgent && !marsianReadOnly && !marsianFolder.isEmpty else {
                assistant.errorText = "Select a folder and switch to Build to review file commands."
                return
            }
            showMarsianFilters = true
        case .library: marsianLibrary = .assistant
        case .compact: marsianLibrary = .summary
        case .folder: chooseAgentFolder(marsian: true)
        case .projects: showMarsianFolders = true
        case .model: showMarsianModels = true
        case .tasks, .memory:
            marsianTasksOpen = action == .tasks
            marsianMemoryOpen = action == .memory
            showMarsianControls = true
        case .permissions: showMarsianPermissions = true
        case .history:
            if marsianAgent { assistant.errorText = "History selection is available in chat mode." }
            else { marsianHistory.toggle() }
        case .last:
            let route = marsianRoute()
            assistant.run(["agent", vault, "marsian", marsianSession, route.route, route.model, "latest"])
        case .help: showMarsianCommands = true
        }
    }
}
