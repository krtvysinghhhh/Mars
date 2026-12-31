import AppKit
import Foundation
import SwiftUI

extension Workspace {
    // MARK: - Marsian

    var marsianDB: [String] { ["db", vault, "marsian"] }

    func loadMarsian(before: Int64 = .max) {
        guard vaultExists, assistant.vaultIssue == nil, !assistant.active else { return }
        marsianBefore = before
        if before == .max { marsianEarlier = [] }
        marsianMemoriesPending = true
        assistant.run(marsianDB + ["timeline", marsianSession, String(before)])
    }

    func marsianRoute() -> (route: String, model: String, slot: ProviderAccount.Slot) {
        let preference = marsianAgent && !marsianCoding.isEmpty ? marsianCoding : marsianEveryday
        if !preference.isEmpty, let selected = ModelRoute.selection(preference) {
            return selected
        }
        return (provider, model, runner.slot)
    }

    func sendMarsian(reviewed: MarsianReview? = nil) {
        guard !assistant.active, vaultExists, assistant.vaultIssue == nil,
              !marsianInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        marsianError = ""
        assistant.errorText = ""
        let typed = marsianInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if typed.hasPrefix("/"), !typed.contains(where: { $0.isWhitespace }) {
            guard let command = MarsianCommand.allCases.first(where: { $0.id == typed.lowercased() }) else {
                showMarsianCommands = true
                return
            }
            marsianInput = ""
            runMarsianCommand(command)
            return
        }
        if missingReference != nil { runMarsianCommand(.context); return }
        if marsianBefore != .max {
            assistant.errorText = "Return to the latest messages before sending."
            return
        }
        let (route, mid, slot) = marsianRoute()
        guard ModelRoute.validModel(mid), ModelRoute.localPort(route) != nil || remote.contains(route) else {
            assistant.errorText = "Choose a model in Chat, or set a Marsian model preference in Marsian controls."
            return
        }
        let prompt = ([marsianInput] + marsianContext.map(\.prompt)).joined(separator: "\n\n")
        guard prompt.utf8.count + marsianInstructions.utf8.count + 2 <= 262144 else {
            assistant.errorText = "Shorten the message or remove a reference."
            return
        }
        if remote.contains(route) && (marsianAgent || marsianHistory || !marsianInstructions.isEmpty || !marsianContext.isEmpty) {
            let review = MarsianReview(scope: [vault, marsianSession, marsianFolder, agentLimits(marsian: true)],
                destination: [route, mid, slot.rawValue], prompt: prompt,
                instructions: marsianAgent ? "" : marsianInstructions, history: marsianHistory,
                agent: marsianAgent, guidance: marsianGuidance)
            guard let reviewed, reviewed.matches(review) else { marsianReview = review; return }
        }
        var consent: Runner.CloudConsent?
        if remote.contains(route) {
            guard let account = ProviderAccount(route, slot: slot),
                  let approval = Runner.CloudConsent(account) else {
                assistant.errorText = "Save a key for this account first."
                return
            }
            consent = approval
        }
        assistant.slot = slot
        marsianReload = true
        if marsianAgent {
            assistant.restoreModels(route)
            if !remote.contains(route) {
                if route == provider {
                    assistant.modelInfo = runner.modelInfo
                    assistant.localToolChoice = runner.localToolChoice
                }
            }
            guard assistant.agentAvailable(route, mid) else {
                marsianReload = false
                assistant.errorText = "This model does not advertise agent tools. Turn off Agent mode in Marsian controls."
                return
            }
            guard !marsianFolder.isEmpty else {
                marsianReload = false
                assistant.errorText = "Choose a trusted folder in the Marsian toolbar first."
                return
            }
            assistant.sendChat(["agent", vault, "marsian", marsianSession, route, mid,
                                marsianGuidance ? "start-guided" : "start", marsianFolder, agentLimits(marsian: true)],
                               prompt: prompt, cloud: remote.contains(route) ? route : nil,
                               approved: nil, consent: consent, images: [])
        } else {
            let prefix = marsianInstructions.isEmpty ? "" : marsianInstructions + "\n\n"
            assistant.sendChat(["chat", vault, "marsian", marsianSession, route, mid,
                                marsianHistory ? "--marsian-history" : "--marsian-prefix", String(prefix.utf8.count)],
                               prompt: prefix + prompt, cloud: remote.contains(route) ? route : nil,
                               approved: nil, consent: consent, images: [])
        }
        if assistant.active { assistant.pendingUserText = marsianInput; marsianInput = ""; marsianContext = []; marsianHistory = false }
        else { marsianReload = false }
    }

    private func marsianDecision(_ operation: String, call: String? = nil) {
        guard let report = assistant.agent, !assistant.active else { return }
        let request = ["agent", vault, "marsian", marsianSession, report.provider, report.model,
                       operation, report.run] + (call.map { [$0] } ?? [])
        if operation == "cancel" { assistant.run(request); return }
        let route = marsianRoute()
        guard report.workspace == marsianFolder, report.provider == route.route,
              report.model == route.model, report.reviewReads == true else {
            assistant.errorText = "Choose the original model and workspace or cancel the run."
            return
        }
        assistant.slot = route.slot
        let cloud = remote.contains(route.route) ? route.route : nil
        let approval = cloud.flatMap { ProviderAccount($0, slot: route.slot) }.flatMap { Runner.CloudConsent($0) }
        guard cloud == nil || approval != nil else {
            assistant.errorText = "Authorize the original provider account to continue."
            return
        }
        marsianReload = true
        assistant.run(request, cloud: cloud, consent: approval)
    }
    @ViewBuilder private var marsianApprovals: some View {
        if let report = assistant.agent, ["running", "awaiting_approval"].contains(report.state) {
            VStack(alignment: .leading) {
                Text("\(report.workspace) · Results continue to \(report.provider) / \(report.model)").font(.caption)
                ScrollView {
                    ForEach(report.pending) { pending in
                        Text(pending.name).bold()
                        Text(verbatim: pending.diff).font(DesignTokens.mono).textSelection(.enabled)
                        HStack {
                            Button("Approve once") { marsianDecision("approve", call: pending.call_id) }
                            Button("Deny") { marsianDecision("deny", call: pending.call_id) }
                        }
                    }
                }.frame(maxHeight: report.pending.isEmpty ? 0 : 180)
                HStack {
                    if report.pending.isEmpty { Button("Resume") { marsianDecision("resume") } }
                    Button("Cancel run") { marsianDecision("cancel") }
                }
            }.padding(8).disabled(assistant.active)
        }
    }
    var marsianComposer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if marsianInput.hasPrefix("/") && !marsianInput.contains(where: { $0.isWhitespace }) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(MarsianCommand.matches(marsianInput)) { item in
                            Button(item.id) { marsianInput = ""; runMarsianCommand(item) }.help(item.title)
                        }
                    }
                }.disabled(assistant.active)
            }
            HStack(alignment: .bottom, spacing: 10) {
            ZStack(alignment: .topLeading) {
                if marsianInput.isEmpty {
                    Text(marsianAgent ? "Describe a change or ask about this project…" : "Message Marsian or type / for commands…")
                        .font(DesignTokens.prose).foregroundStyle(.secondary).padding(.top, 3).allowsHitTesting(false)
                }
                ComposerTextEditor(text: $marsianInput, focused: $marsianFocused,
                               canSend: vaultExists && !assistant.active && !marsianInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                               onSubmit: { sendMarsian() })
                    .frame(height: 54).accessibilityLabel("Message Marsian")
            }
            if assistant.active {
                Button { assistant.stop() } label: {
                    Image(systemName: "stop.fill").font(.system(.body, weight: .bold))
                        .frame(width: 32, height: 32).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("Stop")
            } else {
                Button { sendMarsian() } label: {
                    Image(systemName: "arrow.up").font(.system(.body, weight: .semibold))
                        .frame(width: 32, height: 32)
                        .foregroundColor(DesignTokens.onInk)
                        .background(marsianInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? DesignTokens.hover : DesignTokens.ink, in: Circle())
                }.buttonStyle(.plain)
                .disabled(!vaultExists || assistant.active || marsianInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityLabel("Send to Marsian").help("Send message (Return) · Shift+Return for a new line")
            }
            }
            marsianReferences
        }
        .padding(14 * theme.spacing).frame(maxWidth: DesignTokens.composerWidth)
        .background(theme.composer, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    var marsianPage: some View {
        VStack(spacing: 0) {
            WorkspaceToolbar {
                Button { toggleSidebar() } label: { Image(systemName: "sidebar.left") }
                    .buttonStyle(.plain).accessibilityLabel("Toggle sidebar")
                Text("Marsian").font(.system(.body, weight: .semibold)).lineLimit(1)
                Spacer()
                Button { showMarsianSessions = true } label: { Image(systemName: "clock") }
                    .help("Sessions").accessibilityLabel("Marsian sessions")
                Button { newMarsian() } label: { Image(systemName: "square.and.pencil") }
                    .help("New session").accessibilityLabel("New Marsian session")
                Button {
                    presentMarsianFiles("folder")
                } label: { Label("Files", systemImage: "folder") }.disabled(!vaultExists)
                Menu {
                    Button("Saved project folders…") { showMarsianFolders = true }.disabled(assistant.active || !vaultExists)
                    Button("Add project context…") { showMarsianContext = true }.disabled(marsianFolder.isEmpty || !vaultExists)
                    Toggle("Use AGENTS.md for this run", isOn: $marsianGuidance).disabled(!marsianAgent || marsianFolder.isEmpty || assistant.active)
                    Divider()
                    Button("Controls, memory and tasks…") { showMarsianControls = true }
                    Button("Permissions…") { showMarsianPermissions = true }
                    Button("Load latest agent run") {
                        let current = marsianRoute()
                        assistant.run(["agent", vault, "marsian", marsianSession, current.route, current.model, "latest"])
                    }.disabled(assistant.active)
                    Toggle("Agent mode", isOn: $marsianAgent).disabled(assistant.active)
                    Button("Choose project folder…") {
                        chooseAgentFolder(marsian: true)

                    }.disabled(assistant.active)
                } label: { Image(systemName: "slider.horizontal.3") }
                .menuStyle(.borderlessButton).help("Marsian controls").accessibilityLabel("Marsian controls")
            } trailing: {
                if !assistant.usage.isEmpty {
                    Text(assistant.usage).font(.system(.subheadline)).foregroundColor(DesignTokens.mutedText)
                }
                Button { toggleInspector() } label: { Image(systemName: "sidebar.right") }
                    .buttonStyle(.plain).help("Inspector").accessibilityLabel("Toggle inspector")
            }
            if marsianAgent {
                HStack {
                    Button { chooseAgentFolder(marsian: true) } label: {
                        Label(marsianFolder.isEmpty ? "Choose folder…" : URL(fileURLWithPath: marsianFolder).lastPathComponent,
                              systemImage: "folder").lineLimit(1)
                    }.help(marsianFolder)
                    Picker("Agent mode", selection: $marsianReadOnly) {
                        Text("Plan").tag(true)
                        Text("Build").tag(false)
                    }.pickerStyle(.segmented).labelsHidden().frame(width: 126)
                    Text(marsianReadOnly ? "Read-only" : "Review each change").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Exit agent mode") { marsianAgent = false }
                }.disabled(assistant.active).padding(.horizontal, 16).padding(.vertical, 6)
            }
            marsianApprovals
            marsianRunHistory
            marsianRecovery
            if let first = assistant.timeline.first {
                HStack {
                    Button("Older") { marsianEarlier.append(marsianBefore); loadMarsian(before: first.id) }
                    if marsianBefore != .max { Button("Latest") { loadMarsian() } }
                }.disabled(assistant.active)
            } else if marsianBefore != .max {
                Button("Return to latest messages") { loadMarsian() }.disabled(assistant.active)
            }
            if let previous = marsianEarlier.last {
                Button("Newer") { marsianEarlier.removeLast(); loadMarsian(before: previous) }.disabled(assistant.active)
            }
            if assistant.timeline.isEmpty && !assistant.active && assistant.output.isEmpty {
                VStack(spacing: 20) {
                    Spacer(minLength: 24)
                    VStack(spacing: 8) {
                        Text("Marsian").font(.system(.largeTitle, weight: .medium))
                            .tracking(-0.6).foregroundStyle(DesignTokens.primaryText)
                        Text("Autonomous agent workspace for project tasks, file edits, and tool runs.")
                            .font(.callout).foregroundStyle(DesignTokens.secondaryText)
                            .multilineTextAlignment(.center)
                        HStack(spacing: 10) {
                            Label(marsianFolder.isEmpty ? "Personal workspace" : URL(fileURLWithPath: marsianFolder).lastPathComponent,
                                  systemImage: "folder")
                            Text("·").foregroundStyle(DesignTokens.secondaryText)
                            Label(marsianAgent ? (marsianReadOnly ? "Plan (read-only)" : "Build (review edits)") : "Chat & commands",
                                  systemImage: marsianAgent ? "hammer" : "sparkles")
                        }
                        .font(.caption)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .padding(.top, 2)
                    }
                    .padding(.horizontal, 24)
                    if !vaultExists {
                        Text("Marsian needs encrypted storage for conversations and instructions.").font(.callout)
                        Button("Open Settings") { section = "Settings" }
                    } else if !ModelRoute.validModel(marsianRoute().model) {
                        Button("Choose a model in Chat") { section = "Chat"; showModelPopover = true }
                    }
                    marsianComposer
                    Spacer(minLength: 36)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14 * theme.spacing) {
                        ForEach(assistant.timeline) { message in marsianMessage(message) }
                        if let pending = assistant.pendingUserText, assistant.active {
                            Text(verbatim: pending).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .trailing)
                        }
                        if assistant.active || !assistant.output.isEmpty {
                            MessageContent(source: assistant.output).font(DesignTokens.prose)
                                .lineSpacing(4).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }.padding(16).frame(maxWidth: DesignTokens.readingColumn, alignment: .leading)
                        .frame(maxWidth: .infinity)
                }
                marsianComposer.padding(.bottom, 14)
            }
            if assistant.vaultIssue != nil {
                storageRecovery(assistant) { loadMarsian() }.frame(maxWidth: DesignTokens.composerWidth)
            }
            let issue = assistant.errorText.isEmpty ? marsianError : assistant.errorText
            if !issue.isEmpty && !Runner.isVaultFailure(issue) {
                HStack(spacing: 8) {
                    Text(issue).font(.callout).foregroundColor(DesignTokens.error).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button { assistant.errorText = ""; marsianError = "" } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).accessibilityLabel("Dismiss error")
                }.padding(10)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                .frame(maxWidth: DesignTokens.composerWidth)
            }
        }
        .onChange(of: marsianAgent) { active in if !active { marsianReadOnly = true }; marsianHistory = false; marsianGuidance = false }
        .sheet(item: $marsianReview) { review in
            MarsianReviewSheet(review: review) {
                marsianReview = nil
                sendMarsian(reviewed: review)
            }
        }
        .sheet(item: $marsianLibrary) { kind in
            let scope = [vault, marsianSession]
            ProjectLibrary(database: marsianDB, messages: assistant.timeline, mode: kind) { value in
                guard scope == [vault, marsianSession], !assistant.active else { return }
                marsianInput += (marsianInput.isEmpty ? "" : "\n\n") + value
            } include: { item in
                guard scope == [vault, marsianSession], !assistant.active else { return }
                addMarsianContext(item)
            }.id(scope)
        }
        .sheet(isPresented: $showMarsianCommands) { MarsianPalette(perform: runMarsianCommand) }
        .sheet(isPresented: $showMarsianModels) {
            MarsianModelPicker(choices: marsianChoices, mode: marsianAgent ? "Coding" : "Everyday",
                               preference: marsianAgent ? $marsianCoding : $marsianEveryday)
        }
        .sheet(isPresented: $showMarsianFilters) {
            FileCommands(database: marsianDB, session: marsianSession, folder: marsianFolder)
        }
        .sheet(isPresented: $showMarsianSessions) {
            MarsianSessionList(database: marsianDB, selected: marsianSession, pending: threads.pending, running: threads.running) { switchMarsian($0, message: $1) }
        }
        .sheet(isPresented: $showMarsianFolders) {
            DesktopFolders(database: marsianDB, current: marsianFolder) { useMarsianFolder($0) }
        }
        .sheet(isPresented: $showMarsianFiles) {
            MarsianFiles(database: marsianDB, session: marsianSession, folder: marsianFolder,
                         readOnly: !marsianAgent || marsianReadOnly, initialSection: marsianFileSection, attach: addMarsianContext)
                .id(marsianDB + [marsianSession, marsianFolder])
        }
        .sheet(isPresented: $showMarsianContext) {
            ProjectContextSheet(database: marsianDB, session: marsianSession, folder: marsianFolder,
                                prompt: missingReference ?? marsianInput, accept: addMarsianContext)
        }
        .onAppear { if assistant.timeline.isEmpty { loadMarsian() } }
        .onChange(of: assistant.runSerial) { _ in
            guard !assistant.active else { return }
            if let branch = assistant.openedBranch {
                assistant.openedBranch = nil
                let restored = marsianBranchText
                marsianBranchText = nil
                switchMarsian(branch)
                if marsianSession == branch, let restored { marsianInput = restored }
                return
            }
            assistant.pendingUserText = nil
            if assistant.vaultIssue != nil { marsianMemoriesPending = false; marsianReload = false; return }
            if !assistant.errorText.isEmpty { marsianError = assistant.errorText }
            if marsianMemoriesPending {
                marsianMemoriesPending = false
                marsianDraftPending = true
                assistant.run(marsianDB + ["memories"])
                return
            }
            if marsianDraftPending {
                marsianDraftPending = false
                if assistant.errorText.isEmpty {
                    marsianInstructions = assistant.preferences.first(where: { $0.id == "instructions" })?.value ?? ""
                }
                assistant.output = ""
                assistant.run(marsianDB + ["draft-state",marsianSession])
                return
            }
            guard marsianReload else { return }
            marsianReload = false
            loadMarsian()
        }
        .sheet(isPresented: $showMarsianControls) { marsianControls }
        .sheet(isPresented: $showMarsianPermissions) {
            AgentSettingsView(runner: assistant, database: marsianDB)
        }
    }

    var marsianControls: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Marsian controls").font(DesignTokens.heading)
                    Spacer()
                    Button("Done") { showMarsianControls = false }.keyboardShortcut(.cancelAction)
                }
                Text("Personal instructions").font(.headline)
                TextEditor(text: $marsianInstructions).frame(height: 90)
                    .accessibilityLabel("Marsian personal instructions")
                HStack {
                    Button("Save instructions") {
                        assistant.run(marsianDB + ["remember", "instructions"], input: marsianInstructions)
                    }.disabled(assistant.active)
                    Button("Reload") { assistant.run(marsianDB + ["memories"]) }.disabled(assistant.active)
                }
                Text("Saved instructions are stored only in the encrypted Marsian project.").font(.caption).foregroundColor(.secondary)
                DisclosureGroup("Model preferences", isExpanded: $marsianPrefsOpen) {
                    marsianPrefRow("Everyday", value: $marsianEveryday)
                    marsianPrefRow("Reasoning", value: $marsianReasoning)
                    marsianPrefRow("Coding", value: $marsianCoding)
                    marsianPrefRow("Vision", value: $marsianVision)
                    marsianPrefRow("Background", value: $marsianBackground)
                    Text("Format: provider|model, optionally |Work. Empty follows the model selected in Chat. Marsian never switches providers silently; it uses only a saved preference or your current Chat selection.").font(.caption).foregroundColor(.secondary)
                }
                DisclosureGroup("Memory", isExpanded: $marsianMemoryOpen) {
                    if assistant.preferences.isEmpty {
                        Text("No Marsian memories.").font(.caption).foregroundColor(.secondary)
                    }
                    ForEach(assistant.preferences) { preference in
                        HStack(alignment: .top) {
                            VStack(alignment: .leading) {
                                Text(preference.id).font(.headline)
                                Text(verbatim: preference.value).textSelection(.enabled)
                                Text(preference.source).font(.caption).foregroundColor(.secondary)
                            }
                            Spacer()
                            Button("Forget", role: .destructive) {
                                assistant.run(marsianDB + ["forget", preference.id])
                            }.disabled(assistant.active)
                        }
                    }
                }
                DisclosureGroup("Tasks and schedules", isExpanded: $marsianTasksOpen) {
                    HStack {
                        Button("Refresh tasks") { assistant.run(marsianDB + ["tasks"]) }
                        Button("Claim for review") { assistant.run(marsianDB + ["claim"]) }
                    }.disabled(assistant.active)
                    ForEach(assistant.tasks) { task in
                        HStack {
                            Text("#\(task.id) · \(task.label)").font(.caption)
                            Text(verbatim: task.excerpt).lineLimit(2)
                            Spacer()
                            if task.label == "waiting" || task.label == "running" {
                                Button("Cancel") {
                                    assistant.run(marsianDB + ["finish", String(task.id), "cancelled"], input: "User cancelled")
                                }
                            }
                        }
                    }
                    Divider()
                    ScheduleManager(database: marsianDB, composer: $marsianInput, enabled: $marsianBackgroundOptIn)
                        .id(vault)
                    if !assistant.output.isEmpty {
                        Text(verbatim: assistant.output).font(.caption).textSelection(.enabled)
                    }
                }
                Toggle("Agent mode (permission-controlled tools)", isOn: $marsianAgent).disabled(assistant.active)
                if !marsianFolder.isEmpty { Text(marsianFolder).font(.caption).textSelection(.enabled).lineLimit(1) }
            }.padding(20)
        }
        .frame(width: 520, height: 560)
        .onAppear {
            assistant.run(marsianDB + ["memories"])
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                if !assistant.active { assistant.run(marsianDB + ["tasks"]) }
            }
        }
        .onChange(of: assistant.runSerial) { _ in
            if let instructions = assistant.preferences.first(where: { $0.id == "instructions" }) {
                marsianInstructions = instructions.value
            }
        }
    }

    func marsianPrefRow(_ label: String, value: Binding<String>) -> some View {
        HStack {
            Text(label).frame(width: 90, alignment: .leading)
            TextField("provider|model (empty follows Chat)", text: value).font(.system(.subheadline))
            Button("Clear") { value.wrappedValue = "" }.disabled(value.wrappedValue.isEmpty)
        }
    }
}
