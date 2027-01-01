import AppKit
import Darwin
import Foundation
import SwiftUI
import Security
import CryptoKit
import UniformTypeIdentifiers

struct Workspace: View {
    @ViewState var marsianAgent = false
    @ViewState var marsianReadOnly = true
    @ViewState var marsianFolder = ""
    @StateObject var runner = Runner()
    @ObservedObject private var textSettings = TextSettings.shared
    @ObservedObject private var profile = LocalProfileStore.shared
    @ObservedObject private var updater = SoftwareUpdateManager.shared
    let home: URL
    @SceneStorage("mars.provider") var provider = UserDefaults.standard.string(forKey: "lastProvider") ?? "local"
    @ViewState var model = UserDefaults.standard.string(forKey: "lastModel").flatMap {
        ModelRoute.validModel($0) ? $0 : nil
    } ?? ""
    @ObservedObject var theme = MarsTheme.shared
    @AppStorage("mars.follow") var followDefault = true
    @AppStorage("mars.rememberModels") var rememberModels = true
    @AppStorage("mars.favoriteModels") var favorites = ""
    // Offscreen test windows have no scene, so SceneStorage writes are
    // dropped there; test builds use plain state (same initial value).
    #if MARS_RUNNER_TEST
    @ViewState var section = "Chat"
    #else
    @SceneStorage("mars.section") var section = "Chat"
    #endif
    @SceneStorage("mars.project") var project = "personal"
    @SceneStorage("mars.session") var session = "first"
    @SceneStorage("mars.collapsed") var collapsed = false
    @SceneStorage("mars.width") var windowWidth = 0.0
    @ViewState var dragStart: CGFloat?
    @ViewState var liveWidth: CGFloat?
    @ViewState var moveTarget: String?
    @ViewState var moveProject = ""
    @ViewState var reviewFiles = false
    @ViewState var onboarding = false
    @AppStorage("sidebarWidth") var storedSidebarWidth = 260.0
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @SceneStorage("mars.inspectorWidth") var inspectorWidth = 420.0
    @ViewState var inspectorStart: CGFloat?
    @ViewState var compactSplit = false
    @ViewState var showInspector = false
    @ViewState var paletteIndex = 0
    @ViewState var onboardingProvider = false
    @ViewState var showPalette = false
    @ViewState var commandSearch = ""
    @FocusState var commandFocused: Bool
    @ViewState var searchTerm = ""
    @FocusState var searchFocused: Bool
    @FocusState var composerFocused: Bool
    @ViewState var followLatest = true
    @ViewState var showArchived = false
    @ViewState var showModelPopover = false
    @StateObject var discovery = Runner()
    @StateObject var localDiscovery = Runner()
    @ViewState var refreshingLocal = false
    @ViewState var localRefreshTask: Task<Void, Never>?
    @StateObject var authorization = RouterAuthorization()
    @StateObject var repoStore = RepositoryAttachmentStore()
    @StateObject var threads = MarsianThreads()
    var assistant: Runner { threads.current }
    var marsianSession: String { threads.id }
    @ViewState var showMarsianFiles = false
    @ViewState var showMarsianSessions = false
    @ViewState var showMarsianContext = false
    @ViewState var showMarsianFolders = false
    @ViewState var libraryMode: LibraryKind?
    @ViewState var marsianLibrary: LibraryKind?
    @ViewState var marsianReview: MarsianReview?
    @ViewState var marsianHistory = false
    @ViewState var marsianError = ""
    @ViewState var marsianBefore = Int64.max
    @ViewState var marsianEarlier: [Int64] = []
    @ViewState var marsianFileSection = "folder"
    @ViewState var showMarsianModels = false
    @ViewState var showMarsianCommands = false
    @ViewState var showMarsianFilters = false
    @ViewState var marsianGuidance = false
    @ViewState var marsianContext: [ProjectExcerpt] = []
    @ViewState var marsianRestore: Runner.Activity?
    @ViewState var marsianDraftPending = false
    @ViewState var marsianBranchText: String?
    @ViewState var marsianActivity = false
    @StateObject var pluginRunner = Runner()
    @StateObject var generator = Runner()
    @StateObject var hubRunner = Runner()
    @StateObject var downloadRunner = Runner()
    @ViewState var marsianInput = ""
    @FocusState var marsianFocused: Bool
    @ViewState var marsianInstructions = ""
    @ViewState var showMarsianControls = false
    @ViewState var showMarsianPermissions = false
    @AppStorage("marsian.model.everyday") var marsianEveryday = ""
    @AppStorage("marsian.model.reasoning") var marsianReasoning = ""
    @AppStorage("marsian.model.coding") var marsianCoding = ""
    @AppStorage("marsian.model.vision") var marsianVision = ""
    @AppStorage("marsian.model.background") var marsianBackground = ""
    @AppStorage("marsian.queueOptIn.v1") var marsianBackgroundOptIn = false
    @ViewState var pluginPrompt = ""
    @ViewState var pluginStage = ""
    @ViewState var pluginReport = ""
    @ViewState var pendingPluginManifest = ""
    @ViewState var pendingPluginJSON = ""
    @ViewState var installedPlugins: [PluginSummary] = []
    @ViewState var pluginDetailID = ""
    @ViewState var pluginRunText = ""
    @ViewState var pluginRunResult = ""
    @ViewState var pluginUpdatePrompt = ""
    @ViewState var hubQuery = ""
    @ViewState var variants: [String: HubDetail] = [:]
    @ViewState var failedVariants = Set<String>()
    @ViewState var chosenDownload: HubChoice?
    @ViewState var hubResults: [HubSummary] = []
    @ViewState var hubDetail: HubDetail?
    @ViewState var hubPending = ""
    @ViewState var modelTab = "Discover"
    @ViewState var planningModel = ""
    @ViewState var downloadingModel = ""
    @ViewState var downloadNotice = ""
    @ViewState var modelNotice = ""
    @ViewState var modelsRevision = 0
    @ViewState var marsianReload = false
    @ViewState var marsianMemoriesPending = false
    @ViewState var marsianPrefsOpen = false
    @ViewState var marsianMemoryOpen = true
    @ViewState var marsianTasksOpen = true
    @ViewState var confirmPluginInstall = false
    @ViewState var confirmPluginRemove = false
    @ViewState var pendingModelRemoval = ""
    @ViewState var pendingPartialRemoval = ""
    @ViewState var providerFilter = ""
    @ViewState var connectionKey = ""
    @ViewState var destination = ""
    @ViewState var savedAddresses = Set<String>()
    @ViewState var switching = false
    @ViewState var connectingNew = false
    @ViewState var connectedCatalogs: [Runner.ConnectedCatalog] = []
    @ViewState var accountsUnavailable = false
    @ViewState var replaceKey = false
    @ViewState var manageConnection = false
    @ViewState var pendingAccountModel: String?
    @ViewState var modelIndex = 0
    @ViewState var modelFilter = ""
    @FocusState var modelFilterFocused: Bool
    @AppStorage("recentModels") var recentModels = ""
    struct SectionItem { let name: String; let symbol: String }
    let sections = [
        SectionItem(name: "Marsian", symbol: "sparkles"),
        SectionItem(name: "Memory", symbol: "brain"),
        SectionItem(name: "Files", symbol: "doc.on.doc"),
        SectionItem(name: "Projects", symbol: "folder.badge.plus"),
        SectionItem(name: "Plugins", symbol: "puzzlepiece.extension"),
        SectionItem(name: "Models", symbol: "cpu"),
        SectionItem(name: "Terminal", symbol: "terminal"),
    ]
    let legacySections = ["Local", "Research", "Tasks", "Code", "Downloads", "Settings"]
    @ViewState var input = ""
    @ViewState var field = ""
    @ViewState var digest = ""
    @ViewState var bytes = ""
    enum ChatMode: Hashable { case prompt, history, temporary }
    @ViewState var mode: ChatMode = .prompt
    @ViewState var agentMode = false
    @ViewState var showAgentSettings = false
    @ViewState var useInstructions = false
    @ViewState var readOnlyAgent = true
    @ViewState var agentSteps = 6
    @ViewState var agentCalls = 12
    @ViewState var sessionReadGrant = ""
    @ViewState var restoring: Runner.Activity?
    // A folder chosen in another project or window is never implicit consent.
    @ViewState var showUsage = false
    @ViewState var showSamplers = false
    @ViewState var showLocalServer = false
    @ViewState var showCheckpoints = false
    @ViewState var showSkillsStudio = false
    @ViewState var chatModelsExpanded = false
    @ViewState var showLocalApiRag = false
    @ViewState var showGitActions = false
    @ViewState var showDoctor = false
    @ViewState var showEcosystemBridge = false
    @ViewState var showPromptStash = false
    @ViewState var showBtw = false
    @ViewState var showBrowser = false
    @ViewState var showMemoryCodeMode = false
    @ViewState var showSiliconWizard = false
    @ViewState var showHandoff = false
    @ViewState var showSchedules = false
    @ViewState var showFileCommands = false
    @ViewState var showFolders = false
    @ViewState var agentFolder = ""
    @ViewState var projectExcerpt: ProjectExcerpt?
    @ViewState var showProjectContext = false
    @ViewState var inspectExcerpt = false
    @AppStorage("mars.agent.localReadGrant") var savedReadGrant = ""
    struct ReviewedSend: Equatable {
        let scope: [String]
        let text: String
        let attachment: String?
        let images: [Runner.StagedImage]
    }
    @ViewState var reviewedSend: ReviewedSend?
    @ViewState var confirmAttachment = false
    @ViewState var confirmRemoval = false
    @ViewState var projectEntry = ""
    @ViewState var cancelTask: Int64?
    @ViewState var taskDependency = ""
    @ViewState var taskScheduled = false
    @ViewState var taskDate = Date()
    @ViewState var taskPriority = 0
    @ViewState var confirmForget = false
    @ViewState var consent: Runner.CloudConsent?
    @ViewState var folder = ""
    @AppStorage("mars.chat.hidden") var hiddenChats = ""
    @AppStorage("mars.chat.default") var preferredChat = ""
    @ViewState var localExecutable = ChatModels.engine
    @ViewState var mlxPython = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".local/share/uv/tools/mlx-lm/bin/python").path
    @ViewState var mlxFolder = ""
    @ViewState var confirmMLX = false
    @ViewState var requestMetal = false
    @ViewState var confirmLocal = false
    var local: [String] {
        ["local", "ollama", "lmstudio", "vllm", "sglang", "gguf"] + (provider.hasPrefix("local:") ? [provider] : [])
    }
    func selectProvider(_ name: String, modelID: String = "") {
        guard !runner.active else { return }
        consent = nil
        modelFilter = ""
        runner.clearCatalog()
        runner.errorText = ""
        provider = name
        model = modelID
        runner.clearAgent()
        runner.restoreModels(name)
    }
    var providerSelection: Binding<String> {
        Binding(get: { provider }, set: { selectProvider($0) })
    }
    @AppStorage("mars.gatewayBases") var savedBases = ""
    var remote: [String] { ModelRoute.routes(provider, saved: savedBases) }
    @AppStorage("activeVault") var activeVault = "history.mars"
    var legacy: String { home.appendingPathComponent("history.sqlite").path }
    var vault: String {
        #if MARS_RUNNER_TEST
        if let testVault { return testVault }
        #endif
        return home.appendingPathComponent(Self.validVault(activeVault) ? activeVault : "history.mars").path
    }
    #if MARS_RUNNER_TEST
    @ViewState var testVault: String?
    /// Deterministic composer-submission probe input, consumed in onAppear
    /// where @State/@SceneStorage setters are effective.
    static var composerProbe: (text: String, provider: String, model: String, vault: String, project: String, session: String)?
    static var composerProbeFired = false
    static var composerProbeConsumed = false
    static var composerProbeRunner: Runner?
    static var composerProbeInputAfterSend: String?
    static var composerProbeRoute = ""
    static var forcedSection: String?
    var testRunner: Runner { runner }
    var testComposerText: String { input }
    #endif
    var vaultExists: Bool { FileManager.default.fileExists(atPath: vault) }
    var db: [String] { ["db", vault, project] }
    static func validVault(_ name: String) -> Bool {
        if name == "history.mars" { return true }
        guard name.hasPrefix("restored-"), name.hasSuffix(".mars") else { return false }
        return UUID(uuidString: String(name.dropFirst(9).dropLast(5))) != nil
    }
    var body: some View {
        workspaceSplit
        .marsFocus()
        .frame(minWidth: 920, minHeight: 620)
        .modifier(HiddenWindowTitle())
        .foregroundColor(theme.text)
        .preferredColorScheme(theme.scheme)
        .dynamicTypeSize(textSettings.size.dynamicTypeSize)
        .confirmationDialog("Remove \(pendingRemovalSession) from \(project)?", isPresented: $confirmRemoval, titleVisibility: .visible) {
            Button("Save a copy and remove…", role: .destructive) { exportSession(pendingRemovalSession, removing: true) }
        } message: {
            Text("Resolve any draft first. The recovery copy requires this Mac’s Keychain entry. Memories and other copies will remain.")
        }
        .sheet(isPresented: $showPalette) { palette }
        .onChange(of: showPalette) { open in
            // Sheet dismissal does not restore @FocusState; return keyboard
            // focus to the composer so typing goes where the user expects.
            if !open && section == "Chat" && !showModelPopover {
                DispatchQueue.main.async { composerFocused = true }
            }
        }
        .onChange(of: runner.slot) { _ in
            consent = nil
            modelFilter = ""
            if remote.contains(provider) { model = pendingAccountModel ?? "" }
            pendingAccountModel = nil
            mode = mode == .history ? .prompt : mode
        }
        .onChange(of: showModelPopover) { open in
            if !open {
                connectionKey = ""; providerFilter = ""
                localRefreshTask?.cancel(); localDiscovery.stop()
            }
            if open && !discovery.active && !authorization.active {
                connectingNew = false
                switching = false
                modelFilter = ""
                refreshConnectedCatalogs()
                if !Runner.knownLocalRoutes.isEmpty { refreshLocalConnections() }
            }
            if !open && section == "Chat" && !showPalette {
                DispatchQueue.main.async { composerFocused = true }
            }
        }
        .onChange(of: discovery.runSerial) { _ in
            if !discovery.active { refreshConnectedCatalogs() }
        }
        .sheet(isPresented: $reviewFiles) { fileReview }
        .sheet(isPresented: $showUsage) { UsagePanel(runner: runner, project: project) }
        .sheet(isPresented: $showSamplers) { SamplingSettingsSheet() }
        .sheet(isPresented: $showLocalServer) {
            LocalServerSheet(runner: discovery) { route in provider = route }
        }
        .sheet(isPresented: $showCheckpoints) {
            CheckpointsAndWorktreesSheet(runner: discovery, workspace: agentFolder) { path in
                agentFolder = path
            }
        }
        .sheet(isPresented: $showSkillsStudio) {
            SkillsStudioSheet(runner: discovery) { text in
                input = input.isEmpty ? text : input + "\n\n" + text
            }
        }
        .sheet(isPresented: $showLocalApiRag) {
            LocalApiAndRagSheet(runner: discovery, project: project, provider: provider, model: model) { ctx in
                input = input.isEmpty ? ctx : input + "\n\n" + ctx
            }
        }
        .sheet(isPresented: $showGitActions) {
            GitActionsSheet(runner: discovery, workspace: agentFolder) { comment in
                input = input.isEmpty ? comment : input + "\n\n" + comment
            }
        }
        .sheet(isPresented: $showDoctor) { DoctorAndResourceSheet(runner: discovery) }
        .sheet(isPresented: $showEcosystemBridge) {
            EcosystemBridgeSheet(runner: discovery, workspace: agentFolder)
        }
        .sheet(isPresented: $showPromptStash) {
            PromptStashSheet(composerText: $input)
        }
        .sheet(isPresented: $showBtw) {
            BtwSideChatSheet(runner: discovery, provider: provider, model: model)
        }
        .sheet(isPresented: $showBrowser) {
            EmbeddedBrowserSheet()
        }
        .sheet(isPresented: $showMemoryCodeMode) {
            MemoryAndCodeModeSheet(runner: discovery, workspace: agentFolder) { text in
                input = input.isEmpty ? text : input + "\n\n" + text
            }
        }
        .sheet(isPresented: $showSiliconWizard) {
            AppleSiliconOnboardingSheet(
                onOpenHub: { section = "Models" },
                onOpenLocalServer: { showLocalServer = true }
            )
        }
        .sheet(isPresented: $showSchedules) {
            ProjectSchedules(database: db, clock: false, composer: $input).id(db)
        }
        .sheet(item: $libraryMode) { kind in
            let scope = [vault, project, session]
            ProjectLibrary(database: db, messages: runner.timeline, mode: kind) { value in
                guard scope == [vault, project, session], !runner.active else { return }
                input += (input.isEmpty ? "" : "\n\n") + value
            } include: { item in
                guard scope == [vault, project, session], !runner.active, projectExcerpt == nil else { return }
                projectExcerpt = item
                consent = nil
                reviewedSend = nil
            }.id(scope)
        }
        .sheet(isPresented: $showHandoff) {
            let scope = db + [session,provider,model,runner.slot.rawValue]
            Handoff(destination: ModelRoute.display(provider) + " · " + model + " · " + runner.slot.rawValue,
                    messages: runner.timeline) { copy in
                guard scope == db + [session,provider,model,runner.slot.rawValue], !runner.active else { return }
                mode = .prompt
                agentMode = false
                projectExcerpt = copy
                consent = nil
                reviewedSend = nil
            }.id(scope)
        }
        .sheet(isPresented: $showFileCommands) {
            FileCommands(database: db, session: session, folder: agentFolder).id(db + [session,agentFolder])
        }
        .sheet(isPresented: $showFolders) {
            let scope = db
            DesktopFolders(database: scope, current: agentFolder) { path in
                guard db == scope, !runner.active else { return }
                agentFolder = path
                consent = nil
            }.id(scope)
        }
        .sheet(isPresented: $showProjectContext) {
            let scope = [vault,project,session,agentFolder]
            ProjectContextSheet(database: db, session: session, folder: agentFolder, prompt: input) { copy in
                guard scope == [vault,project,session,agentFolder] else { return }
                projectExcerpt = copy
                consent = nil
            }.id(scope)
        }
        .sheet(isPresented: $inspectExcerpt) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Included project context").font(.headline)
                ScrollView { Text(verbatim: projectExcerpt?.prompt ?? "").textSelection(.enabled).font(DesignTokens.mono) }
                Button("Done") { inspectExcerpt = false }.keyboardShortcut(.defaultAction)
            }.padding(20).frame(width: 560, height: 400)
        }
        .sheet(isPresented: $manageConnection) {
            VStack(alignment: .leading) {
                HStack {
                    Text("Providers & Accounts").font(DesignTokens.heading)
                    Spacer()
                    Button("Done") { manageConnection = false }.keyboardShortcut(.cancelAction).disabled(discovery.active)
                }
                ScrollView {
                    ProviderEditor(runner: discovery, provider: $destination, useModel: { id in
                        pickModel(id)
                        manageConnection = false
                    })
                    if destination == "openrouter" {
                        Link("Manage or revoke keys on OpenRouter",
                             destination: URL(string: "https://openrouter.ai/settings/keys")!)
                    }
                }
            }.padding(22).frame(width: 640, height: 520)
                .interactiveDismissDisabled(discovery.active)
        }
        .sheet(isPresented: $onboarding) { onboardingView }
        .alert("Move to an existing project", isPresented: Binding(
            get: { moveTarget != nil }, set: { if !$0 { moveTarget = nil } })) {
            TextField("Destination project", text: $moveProject)
            Button("Cancel", role: .cancel) { moveTarget = nil }
            Button("Move") {
                if let target = moveTarget { runner.run(db + ["move", target, moveProject]) }
                moveTarget = nil
            }.disabled(moveProject.isEmpty || moveProject == project)
        } message: { Text("All saved messages move together. Project preferences stay behind.") }
        .alert("Rename conversation", isPresented: Binding(
            get: { renameTarget != nil },
            set: { if !$0 { renameTarget = nil } }
        )) {
            TextField("Title", text: $renameText)
            Button("Cancel", role: .cancel) { renameTarget = nil }
            Button("Rename") {
                let title = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
                if let target = renameTarget, !title.isEmpty {
                    runner.run(db + ["rename", target, title])
                }
                renameTarget = nil
            }
        }
        .onChange(of: section) { _ in
            input = ""; field = ""; consent = nil; projectExcerpt = nil; reviewedSend = nil
            runner.catalog = nil
            runner.preferences = []
            runner.codePreview = nil
            runner.tasks = []
            runner.projectIDs = []
            projectEntry = ""
            runner.output = ""; runner.timeline = []; runner.resetDraft()
            if section == "Chat" && !runner.active { loadConversation() }
            if section == "Marsian" && !assistant.active { loadMarsian() }
        }
        .task(id: runner.sessions.map { $0.wake }) {
            let now = Date().timeIntervalSince1970
            if let next = runner.sessions.map({ Double($0.wake) }).filter({ $0 > now }).min() {
                do { try await Task.sleep(nanoseconds: UInt64(min(86401, next-now+1)*1_000_000_000)) }
                catch { return }
                if runner.active { pendingSessions = true } else { loadSessions() }
            }
        }
        .onChange(of: runner.slot.rawValue) { _ in
            if projectExcerpt?.kind == "handoff" { projectExcerpt = nil }
            consent = nil; reviewedSend = nil
        }
        .onChange(of: [provider, model, project, session]) { _ in
            projectExcerpt = nil; reviewedSend = nil; showProjectContext = false
            runner.reasoningEffort = ""
            runner.clearAttachment()
            runner.usage = ""
            if mode == .history { mode = .prompt }
            consent = nil
        }
        .onChange(of: input) { _ in consent = nil }
        .onChange(of: runner.stagedImages) { _ in consent = nil }
        .onChange(of: runner.copies) { _ in consent = nil }
        .onChange(of: mode) { _ in
            if !runner.active { runner.clearAttachment() }
            consent = nil
            if !runner.active { runner.output = ""; runner.showResult = false }
        }
        .onChange(of: session) { _ in
            runner.clearAgent()
            readOnlyAgent = true; useInstructions = false; projectExcerpt = nil
            sessionReadGrant = ""
            followLatest = followDefault
            runner.resetDraft()
            runner.errorText = ""
            if section == "Chat" { loadConversation() }
        }
        .onChange(of: agentFolder) { _ in
            projectExcerpt = nil; reviewedSend = nil; consent = nil; useInstructions = false; sessionReadGrant = ""
        }
        .onChange(of: project) { _ in
            agentFolder = ""; agentMode = false; readOnlyAgent = true; projectExcerpt = nil
            runner.resetScope()
            queuedPrompt = nil
            reloadScope = runner.active
            input = ""
            searchTerm = ""
            field = ""
            cancelTask = nil
            taskDependency = ""
            taskScheduled = false
            taskPriority = 0
            didAutoSelect = false
            session = "chat-" + UUID().uuidString
        }
        .onChange(of: activeVault) { _ in
            threads.reset()
            marsianAgent = false; marsianReadOnly = true; marsianFolder = ""
            marsianInput = ""; marsianInstructions = ""; marsianContext = []
            libraryMode = nil; marsianLibrary = nil; marsianReview = nil
            marsianError = ""; marsianEarlier = []; marsianBefore = Int64.max
            marsianHistory = false; marsianGuidance = false; marsianReload = false
            marsianDraftPending = false; marsianMemoriesPending = false
            agentFolder = ""; agentMode = false; readOnlyAgent = true; projectExcerpt = nil
            didAutoSelect = false
            searchTerm = ""
            field = ""
            cancelTask = nil
            projectEntry = ""
            confirmForget = false
            runner.resetScope()
            queuedPrompt = nil
            reloadScope = runner.active
            mode = .prompt
            consent = nil
            input = ""
            loadConversation()
        }
        .onReceive(NotificationCenter.default.publisher(for: .marsListChanged)) { notice in
            guard let scope = notice.object as? [String], scope == [vault,project] else { return }
            runner.matches = nil
            if runner.active { pendingSessions = true } else { loadSessions() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .marsSessionRemoved)) { notice in
            sessionRemoved(notice)
        }
        .background {
            if vaultExists && runner.vaultIssue == nil && db != marsianDB {
                ProjectSchedules(database: db, clock: true, composer: $input).id(db)
            }
        }
        .background(ScheduleClock(database: marsianDB, enabled: marsianBackgroundOptIn && vaultExists).id(vault))
        .onReceive(NotificationCenter.default.publisher(for: .marsVaultReady)) { _ in
            if section == "Chat" && !runner.active { loadConversation() }
        }
        .onChange(of: runner.chatRevision) { _ in
            runner.pendingUserText = nil
            if section == "Chat" { loadConversation() }
        }
        .onChange(of: runner.active) { active in
            // If the request ended without a timeline reload (failure before
            // persistence), drop the optimistic copy; draft recovery applies.
            if !active && runner.generation == .failed { runner.pendingUserText = nil }
        }
        .onChange(of: runner.runSerial) { _ in
            guard !runner.active else { return }
            if runner.vaultIssue != nil {
                pendingSessions = false; pendingDraft = false; pendingTimeline = false
                reloadScope = false
                return
            }
            if reloadScope {
                reloadScope = false
                loadConversation()
                return
            }
            if let selected = runner.openedProject {
                runner.openedProject = nil
                project = selected
                projectEntry = ""
                return
            }
            if let fork = runner.openedBranch {
                runner.openedBranch = nil
                didAutoSelect = true
                mode = .prompt
                consent = nil
                runner.clearAttachment()
                runner.timeline = []
                session = fork
                input = queuedPrompt ?? ""
                queuedPrompt = nil
                composerFocused = true
                return
            }
            queuedPrompt = nil
            // Resume the most recent non-empty conversation once per window
            // when the restored session is unknown. Never interrupt a chat in
            // progress or an unsent draft. The timeline is started directly
            // because a session change alone could be dropped while a helper
            // is active; the remaining loads drain on later completions.
            if !didAutoSelect, pendingDraft, !runner.active, input.isEmpty,
               !runner.sessions.contains(where: { $0.id == session }),
               let latest = runner.sessions.first(where: { !$0.archived && !$0.deferred && $0.messages > 0 }) {
                didAutoSelect = true
                pendingSessions = false
                pendingDraft = false
                session = latest.id
                loadTimeline()
                pendingSessions = true
                return
            }
            if pendingTimeline {
                pendingTimeline = false
                loadConversation()
                return
            }
            if pendingSessions {
                pendingSessions = false
                pendingDraft = true
                loadSessions()
            } else if pendingDraft {
                pendingDraft = false
                checkDraft()
            }
        }

        .onAppear {
            #if MARS_RUNNER_TEST
            if CommandLine.arguments.contains("--footprint") {
                RunnerCheck.mountedRunner = runner
                return
            }
            if CommandLine.arguments.contains("--snapshots") || CommandLine.arguments.contains("--ui-refresh-snapshots") {
                let requested = Self.forcedSection ?? "Chat"
                let file = home.appendingPathComponent("fixture.mars")
                try? Data([0]).write(to: file)
                testVault = file.path
                if requested == "Welcome" || requested == "WelcomeRepo" || requested == "StorageRecovery" {
                    mode = .prompt
                    if requested == "StorageRecovery" { runner.reportVaultIssue("Private storage unavailable.") }
                } else {
                    RunnerCheck.populate(runner)
                }
                if requested == "Collapsed" { collapsed = true }
                Task { @MainActor in
                    if requested == "WelcomeRepo" {
                        repoStore.configure(home: home)
                        let currentRepo = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
                        _ = await repoStore.attach(urls: [currentRepo], project: project, session: session)
                    }
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    section = ["Welcome", "WelcomeRepo", "StorageRecovery", "Collapsed"].contains(requested) ? "Chat" : requested
                    if requested == "Files" {
                        let file = home.appendingPathComponent("sample-notes.txt")
                        try? Data("Sample file upload".utf8).write(to: file)
                        runner.stage([file])
                    }
                    if requested == "Models" {
                        hubDetail = try? JSONDecoder().decode(HubDetail.self, from: Data(#"{"id":"Example/Local-GGUF","author":"Example","license":"MIT","pipeline":"text-generation","params_b":9,"files":[{"name":"model-Q2.gguf","size":1900000000,"sha256":"aaaa"},{"name":"model-Q8.gguf","size":10000000000,"sha256":"bbbb"}]}"#.utf8))
                    }
                }
                return
            }
            if let probe = Self.composerProbe, !Self.composerProbeConsumed {
                Self.composerProbeConsumed = true
                Self.composerProbeFired = true
                testVault = probe.vault
                // Scope-change handlers clear the composer, and loads started
                // above keep the runner busy briefly; submit once idle. All
                // routing state is set synchronously at dispatch time because
                // scene restoration can overwrite earlier assignments.
                Task { @MainActor in
                    for _ in 0..<50 {
                        if !runner.active {
                            project = probe.project
                            session = probe.session
                            provider = probe.provider
                            model = probe.model
                            testVault = probe.vault
                            input = probe.text
                            // Scene-storage restoration and scope-change
                            // handlers can overwrite routing state once
                            // during the first update cycles. Let them
                            // settle, re-assert, then submit.
                            try? await Task.sleep(nanoseconds: 300_000_000)
                            if runner.active { break }
                            project = probe.project
                            session = probe.session
                            provider = probe.provider
                            model = probe.model
                            testVault = probe.vault
                            if input.isEmpty { input = probe.text }
                            sendFromComposer()
                            Self.composerProbeRunner = runner
                            Self.composerProbeInputAfterSend = input
                            Self.composerProbeRoute = "vault=\(vault) project=\(project) session=\(session) provider=\(provider) model=\(model) mode=\(mode)"
                            break
                        }
                        try? await Task.sleep(nanoseconds: 200_000_000)
                    }
                }
            }
            #endif
            // Ephemeral intent never survives a launch: temporary mode bypasses
            // local storage, so it must always be an explicit per-request choice.
            mode = .prompt
            followLatest = followDefault
            onboarding = false
            repoStore.configure(home: home)
            if section == "Images" { section = "Files" }
            consent = nil
            loadConversation()
            updater.startBackgroundSchedule()
            DispatchQueue.main.async { composerFocused = true }
        }
        .onChange(of: runner.active) { active in
            let isLocal = provider == "local"
            UpdateActivityCoordinator.shared.set(.aiStreaming, active: active && !isLocal)
            UpdateActivityCoordinator.shared.set(.localInference, active: active && isLocal)
        }
        .onChange(of: marsianActivity) { active in
            UpdateActivityCoordinator.shared.set(.marsianTask, active: active || threads.current.active)
        }
        .onChange(of: pluginRunner.active) { active in
            UpdateActivityCoordinator.shared.set(.pluginOrMCP, active: active || generator.active)
        }
        .onChange(of: generator.active) { active in
            UpdateActivityCoordinator.shared.set(.pluginOrMCP, active: active || pluginRunner.active)
        }
        .onChange(of: CloudSyncCoordinator.shared.status) { status in
            UpdateActivityCoordinator.shared.set(.cloudSync, active: status == .synchronizing)
        }
        .onDisappear { runner.stop(); discovery.stop(); localRefreshTask?.cancel(); localDiscovery.stop(); authorization.cancel(); updater.stopBackgroundSchedule() }
    }
    static let greeting = "Welcome"

    var onboardingView: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                Text(Self.greeting).font(.system(.largeTitle, weight: .medium)).tracking(-0.4)
                Spacer()
                SidebarRow(title: "Private storage", symbol: "lock.shield", selected: !onboardingProvider) { onboardingProvider = false }
                SidebarRow(title: "Provider setup", symbol: "key", selected: onboardingProvider) { onboardingProvider = true }
            }.padding(20).frame(width: 240).background(DesignTokens.sidebar)
            Divider()
            VStack(alignment: .leading, spacing: 16) {
                ScrollView {
                    if onboardingProvider {
                        ProviderEditor(runner: runner, provider: providerSelection, useModel: { id in model = id; showModelPopover = false })
                    } else { VaultControlsView(runner: runner, home: home) }
                }
                Divider()
                HStack {
                    Spacer()
                    Button(vaultExists ? "Continue" : "Use temporary chat") {
                        mode = vaultExists ? .prompt : .temporary
                        onboarding = false
                    }.disabled(runner.active).buttonStyle(.borderedProminent).tint(DesignTokens.ink)
                }
            }.padding(24)
        }.frame(width: 820, height: 510).background(DesignTokens.workspace).interactiveDismissDisabled()
    }
    func sidebar(width: CGFloat) -> some View {
        let compact = width < 120
        return VStack(alignment: .leading, spacing: 6 * theme.spacing) {
            if compact {
                Text("Mars").font(.system(.caption, weight: .semibold)).foregroundColor(DesignTokens.primaryText)
                    .lineLimit(1).frame(maxWidth: .infinity, alignment: .center).padding(.bottom, 4)
            } else {
                HStack(spacing: 8) {
                    Text("Mars").font(.system(.title3, weight: .semibold)).foregroundColor(DesignTokens.primaryText)
                    Spacer()
                }
                .padding(.bottom, 6)
            }
            SidebarRow(title: "New Chat", symbol: "square.and.pencil", compact: compact) { newSession() }
            // Marsian stays prominent with New Chat; Library and Tools group cleanly below it.
            if let marsian = sections.first {
                SidebarRow(title: marsian.name, symbol: marsian.symbol, selected: section == marsian.name, compact: compact) {
                    section = marsian.name
                }
            }
            if !compact {
                Text("Library").font(.caption.weight(.semibold)).foregroundColor(DesignTokens.secondaryText)
                    .padding(.top, 4)
                Divider()
            }
            ForEach(sections.dropFirst().filter { $0.name != "Terminal" }, id: \.name) { item in
                SidebarRow(title: item.name, symbol: item.symbol, selected: section == item.name, compact: compact, prominent: false) {
                    section = item.name
                }
            }
            if let terminal = sections.first(where: { $0.name == "Terminal" }) {
                if !compact {
                    Text("Workspace").font(.caption.weight(.semibold)).foregroundColor(DesignTokens.secondaryText)
                        .padding(.top, 4)
                    Divider()
                }
                SidebarRow(title: terminal.name, symbol: terminal.symbol, selected: section == terminal.name, compact: compact, prominent: false) {
                    section = terminal.name
                }
            }
            if !compact {
                Text("Conversations").font(.caption.weight(.semibold)).foregroundColor(DesignTokens.secondaryText)
                    .padding(.top, 4)
                Divider()
            }
            if compact {
                SidebarCompactButton(title: "Search conversations", symbol: "magnifyingglass") { expandSearch() }
            } else {
                SidebarSearchField(text: $searchTerm, focused: $searchFocused,
                                   onSubmit: { runSearch() },
                                   onClear: { searchTerm = ""; runner.matches = nil })
            }
            if let matches = runner.matches {
                if !compact {
                    HStack {
                        Text("\(matches.count) matches").font(.caption)
                        Spacer()
                        Button("Clear") { runner.matches = nil; searchTerm = "" }
                    }
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(matches) { hit in
                            Button {
                                runner.matches = nil
                                searchTerm = ""
                                selectSession(hit.label)
                            } label: {
                                if compact {
                                    Image(systemName: "doc.text.magnifyingglass")
                                } else {
                                    Text(hit.excerpt).lineLimit(3).multilineTextAlignment(.leading)
                                }
                            }.buttonStyle(.plain).help(hit.excerpt)
                        }
                    }
                }
            } else if vaultExists || !runner.sessions.isEmpty {
                conversationList(compact: compact)
            } else if !compact {
                // First-run state: nothing stored yet.
                Text("No conversations yet. Connect a model below, then send your first message — it will appear here.")
                    .font(.caption).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
            }
            Spacer()
            SidebarUpdateIndicator(updater: updater, compact: compact)
            if compact {
                profileAccess(compact: true)
                settingsAccess(compact: true).padding(2)
            } else {
                HStack(alignment: .center, spacing: 6) {
                    profileAccess(compact: false).frame(maxWidth: .infinity, alignment: .leading)
                    SidebarCompactButton(title: "Settings", symbol: "gearshape") { section = "Settings" }
                        .frame(width: SidebarMetrics.iconColumn)
                }
            }
        }
        .padding(compact ? 4 : 8)
        .background(theme.sidebar.ignoresSafeArea())
    }
    func profileAccess(compact: Bool) -> some View {
        Group {
        if compact {
            LocalProfileSidebarRow(profile: profile.profile, compact: true) {
                if compactSplit { showInspector = false }
                section = "Settings"
            }
        } else {
            Menu {
                Section("Project") {
                    ForEach(runner.projectIDs, id: \.self) { name in
                        Button(name) { project = name }
                    }
                    Button("List projects") { runner.run(db + ["projects"]) }
                    Button("New project…") { section = "Projects" }
                }
                Divider()
                Button("Local account & backup…") {
                    if compactSplit { showInspector = false }
                    section = "Settings"
                }
            } label: {
                LocalProfileSidebarRow(profile: profile.profile, compact: false) {
                    if compactSplit { showInspector = false }
                    section = "Settings"
                }
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .help("Profile and project")
            .accessibilityLabel("Profile menu")
        }
        }
    }
    static func width(_ requested: CGFloat, available: CGFloat) -> CGFloat {
        let preferred: CGFloat = requested == 0 ? 260 : min(max(requested, 60), 420)
        return min(max(preferred, 60), max(60, min(420, available - 360)))
    }
    func commitWidth(_ value: CGFloat) {
        windowWidth = Double(value)
        storedSidebarWidth = Double(value)
        liveWidth = nil
        dragStart = nil
    }
    var workspaceSplit: some View {
        GeometryReader { geometry in
            let saved = CGFloat(windowWidth > 0 ? windowWidth : storedSidebarWidth)
            let width = Self.width(liveWidth ?? saved, available: geometry.size.width)
            HStack(spacing: 0) {
                if !collapsed {
                    // Navigation stays interactive during generation; only
                    // operations that mutate the active vault are scoped.
                    sidebar(width: width).frame(width: width)
                    Rectangle().fill(theme.sidebar)
                    .frame(width: 6).contentShape(Rectangle())
                    .onHover { inside in
                        if inside { NSCursor.resizeLeftRight.set() } else { NSCursor.arrow.set() }
                    }
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .onChanged { drag in
                            if dragStart == nil { dragStart = width }
                            liveWidth = Self.width((dragStart ?? width) + drag.translation.width, available: geometry.size.width)
                        }
                        .onEnded { _ in commitWidth(liveWidth ?? width) })
                    .onTapGesture(count: 2) { commitWidth(230) }
                    .accessibilityElement().accessibilityLabel("Sidebar width")
                    .accessibilityValue("\(Int(width)) points")
                    .accessibilityAdjustableAction { direction in
                        commitWidth(Self.width(width + (direction == .increment ? 16 : -16), available: geometry.size.width))
                    }
                }
                let room = geometry.size.width - (collapsed ? 0 : width + 6)
                detail.frame(maxWidth: .infinity, maxHeight: .infinity)
                if showInspector {
                    inspectorPanel(room: room)
                }
            }
            .onAppear {
                if windowWidth == 0 { collapsed = false }
                compactSplit = geometry.size.width < width + 812
            }
            .onChange(of: geometry.size.width < width + 812) { compact in
                compactSplit = compact
                if compact && showInspector { collapsed = true }
            }
        }
    }
    @ViewBuilder func settingsAccess(compact: Bool) -> some View {
        if compact {
            SidebarCompactButton(title: "Settings", symbol: "gearshape") { section = "Settings" }
        } else if #available(macOS 14.0, *) {
            SettingsLink { SidebarHoverRowLabel(title: "Settings", symbol: "gearshape") }
                .buttonStyle(.plain)
                .help("Settings")
                .accessibilityLabel("Settings")
        } else {
            Button { section = "Settings" } label: {
                SidebarHoverRowLabel(title: "Settings", symbol: "gearshape")
            }
            .buttonStyle(.plain)
            .help("Settings")
            .accessibilityLabel("Settings")
        }
    }
    func conversationList(compact: Bool = false) -> some View {
        let pinned = runner.sessions.filter { $0.pinned && !$0.archived && !$0.deferred }
        let active = runner.sessions.filter { !$0.pinned && !$0.archived && !$0.deferred }
        let later = runner.sessions.filter { !$0.archived && $0.deferred }
        let archived = runner.sessions.filter { $0.archived }
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 3) {
                if !pinned.isEmpty {
                    if !compact { Text("Pinned").font(.caption.weight(.semibold)).foregroundColor(.secondary) }
                    ForEach(pinned) { item in sessionRow(item, compact: compact) }
                }
                if !active.isEmpty {
                    ForEach(active) { item in sessionRow(item, compact: compact) }
                }
                if !compact && !later.isEmpty {
                    DisclosureGroup("Later and settled (\(later.count))") {
                        ForEach(later) { item in
                            sessionRow(item)
                            if item.wake == -1 { Text("Settled").font(.caption) }
                            else { Text(Date(timeIntervalSince1970: Double(item.wake)), style: .relative).font(.caption) }
                        }
                    }
                }
                if !compact && !archived.isEmpty {
                    DisclosureGroup("Archived", isExpanded: $showArchived) {
                        ForEach(archived) { item in sessionRow(item) }
                    }
                }
            }
        }
    }
    func sessionRow(_ item: Runner.SessionItem, compact: Bool = false) -> some View {
        ConversationRow(item: item, selected: section == "Chat" && session == item.id,
                        running: item.id == session && runner.active, compact: compact,
                        onSelect: { selectSession(item.id) }) {
            Button(item.pinned ? "Unpin" : "Pin") {
                runner.run(db + ["flags", item.id, item.pinned ? "false" : "true", item.archived ? "true" : "false"])
            }
            Button(item.archived ? "Unarchive" : "Archive") {
                runner.run(db + ["flags", item.id, item.pinned ? "true" : "false", item.archived ? "false" : "true"])
            }
            if item.deferred {
                Button("Return to conversations") { runner.run(db + ["focus",item.id,"wake"]) }
            } else if !item.archived {
                Button("Settle") { runner.run(db + ["focus",item.id,"settle"]) }
                Menu("Snooze") {
                    Button("One hour") { runner.run(db + ["focus",item.id,"hour"]) }
                    Button("24 hours") { runner.run(db + ["focus",item.id,"day"]) }
                }
            }
            Button("Rename…") {
                renameTarget = item.id
                renameText = item.title
            }
            Divider()
            Button("Duplicate") {
                runner.run(db + ["duplicate", item.id, "chat-" + UUID().uuidString.lowercased()])
            }.disabled(!input.isEmpty || runner.attachment != nil)
            Button("Move to project…") { moveProject = ""; moveTarget = item.id }
            Button("Copy conversation ID") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(item.id, forType: .string)
            }
            Button("Export…") { exportSession(item.id, removing: false) }
            Button("Delete with recovery copy…", role: .destructive) {
                confirmRemoval = true
                pendingRemovalSession = item.id
            }
        }
    }
    @ViewState var pendingRemovalSession = ""
    @ViewState var renameTarget: String?
    @ViewState var renameText = ""
    static func inspectorSize(_ preferred: CGFloat, room: CGFloat) -> CGFloat {
        min(max(preferred, 320), max(320, min(560, room - 486)))
    }
    func inspectorPanel(room: CGFloat) -> some View {
        let width = Self.inspectorSize(CGFloat(inspectorWidth), room: room)
        return HStack(spacing: 0) {
            DesignTokens.border.frame(width: 1).frame(width: 6).contentShape(Rectangle())
                .onHover { if $0 { NSCursor.resizeLeftRight.set() } else { NSCursor.arrow.set() } }
                .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { event in
                        if inspectorStart == nil { inspectorStart = width }
                        inspectorWidth = Double(Self.inspectorSize((inspectorStart ?? width) - event.translation.width, room: room))
                    }.onEnded { _ in inspectorStart = nil })
                .onTapGesture(count: 2) { inspectorWidth = 420 }
                .accessibilityElement().accessibilityLabel("Inspector width")
                .accessibilityValue("\(Int(width)) points")
                .accessibilityAdjustableAction { direction in
                    inspectorWidth = Double(Self.inspectorSize(width + (direction == .increment ? 16 : -16), room: room))
                }
            ScrollView { inspector }.frame(width: width)
        }.background(DesignTokens.sidebar)
    }
    var detail: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                shortcutButtons.disabled(runner.active)
                if runner.active {
                    Button("Abort") { runner.stop() }.keyboardShortcut(".", modifiers: .command)
                        .frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
                }
                if section != "Chat" && section != "Marsian" {
                    HStack {
                        Button { toggleSidebar() } label: { Image(systemName: "sidebar.left") }.accessibilityLabel("Toggle sidebar")
                        Button { section = "Chat" } label: { Label("Chat", systemImage: "chevron.left") }.disabled(runner.active)
                        Spacer()
                        Button { toggleInspector() } label: { Image(systemName: "sidebar.right") }.accessibilityLabel("Toggle inspector")
                    }.buttonStyle(.plain).padding(.horizontal, 16).frame(height: 44)
                    Divider()
                }
                if section == "Chat" {
                    conversationToolbar
                    if runner.timeline.isEmpty && !runner.draftAvailable &&
                        ((!runner.active && (!runner.showResult || runner.output.isEmpty)) || runner.vaultIssue != nil) {
                        EmptyConversationView { composerBlock }
                    } else {
                        conversationScroll
                        composerBlock
                            .padding(.bottom, 14)
                    }
                } else if section == "Marsian" {
                    marsianPage
                } else if section == "Plugins" {
                    pluginsPage
                } else if section == "Terminal" {
                    TerminalWorkspaceView(workingDirectory: agentFolder.isEmpty ? (marsianFolder.isEmpty ? NSTemporaryDirectory() : marsianFolder) : agentFolder)
                } else if section == "Models" {
                    modelHubPage
                } else if section == "Files" {
                    filesPage
                } else if section == "Settings" {
                    settingsPage
                } else {
                    workspacePage
                }
            }

        }
        .background(theme.background(welcome: (section == "Chat" && runner.timeline.isEmpty && !runner.active) || (section == "Marsian" && assistant.timeline.isEmpty)))
    }
    /// Clean Markdown transcript for the native share sheet: user/assistant
    /// messages only, no credentials, tool output or local paths.
    var shareText: String {
        let title = runner.sessions.first(where: { $0.id == session })?.title ?? "Conversation"
        let body = runner.timeline
            .filter { $0.role == "user" || $0.role == "assistant" }
            .map { $0.role == "user" ? "**You:** \($0.body)" : "\($0.body)" }
            .joined(separator: "\n\n")
        return body.isEmpty ? "" : "# \(title)\n\n\(body)"
    }
    var conversationToolbar: some View {
        WorkspaceToolbar {
            ToolbarIconButton(symbol: "sidebar.left", title: "Toggle sidebar") { toggleSidebar() }
            Text(runner.sessions.first(where: { $0.id == session })?.title ?? "New conversation")
                .font(.system(.callout, weight: .semibold)).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 4)
        } trailing: {
            if agentMode {
                Text(readOnlyAgent ? "Plan" : "Build").font(.body.weight(.medium))
            }
            if !runner.usage.isEmpty {
                Text(runner.usage).font(.system(.subheadline)).foregroundColor(DesignTokens.mutedText)
            }
            if !runner.timeline.isEmpty {
                ShareLink(item: shareText) {
                    Image(systemName: "square.and.arrow.up")
                }
                .buttonStyle(.plain)
                .help("Share conversation")
                .accessibilityLabel("Share conversation")
            }
        }

    }
    var favoriteList: [String] { favorites.split(separator: ",").map(String.init) }
    var favoriteID: String { ModelRoute.entry(provider, model, runner.slot) }
    func chooseAccount(_ route: String, _ slot: ProviderAccount.Slot, modelID: String = "") {
        guard !runner.active else { return }
        if runner.slot != slot {
            pendingAccountModel = modelID
            runner.slot = slot
        }
        selectProvider(route, modelID: modelID)
        if !modelID.isEmpty { showModelPopover = false }
    }
    var favoriteControls: some View {
        HStack {
            Menu("Favorites") {
                ForEach(favoriteList, id: \.self) { item in
                    if let choice = ModelRoute.selection(item) {
                        Button(choice.model + " · " + choice.route + " · " + choice.slot.rawValue) {
                            chooseAccount(choice.route, choice.slot, modelID: choice.model)
                        }
                    }
                }
            }.disabled(favoriteList.isEmpty)
            Button(favoriteList.contains(favoriteID) ? "Unstar" : "Star current") {
                var list = favoriteList
                if list.contains(favoriteID) { list.removeAll { $0 == favoriteID } }
                else { list.append(favoriteID) }
                favorites = list.joined(separator: ",")
            }.disabled(!ModelRoute.validModel(model))
        }
    }
    func modelResults(_ matches: [String]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if matches.isEmpty { Text("No matching models").font(.callout) }
                    ForEach(matches.indices, id: \.self) { i in
                        let id = matches[i]
                        Button { pickModel(id) } label: {
                            HStack {
                                Text(verbatim: id).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                if id == model && destination == provider && discovery.slot == runner.slot {
                                    Image(systemName: "checkmark")
                                }
                            }.padding(.horizontal, 8).frame(minHeight: 36).contentShape(Rectangle())
                                .background(i == modelIndex ? DesignTokens.selected : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                        }.buttonStyle(.plain).help(discovery.modelInfo[id]?.description ?? id).id(i)
                    }
                }
            }.onChange(of: modelIndex) { proxy.scrollTo($0) }
        }.frame(height: 170)
    }
    func pickModel(_ id: String) {
        guard !runner.active, !discovery.active, discovery.models.contains(id),
              ModelRoute.validModel(id), ModelRoute.localPort(destination) != nil || destination == "opencode" ||
              (discovery.catalogAccount != nil &&
               discovery.catalogAccount == ProviderAccount(destination, slot: discovery.slot))
        else { return }
        chooseAccount(destination, discovery.slot, modelID: id)
        runner.models = discovery.models
        runner.modelInfo = discovery.modelInfo
        runner.catalogRoute = discovery.catalogRoute
        runner.catalogAccount = discovery.catalogAccount
        runner.catalogBinding = discovery.catalogBinding
        ModelRoute.remember(destination, id, slot: discovery.slot)
    }
    var savedDestination: Bool {
        guard let identity = ProviderAccount(destination, slot: discovery.slot) else { return false }
        return savedAddresses.contains(identity.address)
    }
    func targetProvider(_ name: String) {
        guard !discovery.active && !authorization.active else { return }
        if !connectionKey.isEmpty && !CredentialKind.classify(connectionKey).permits(name) { connectionKey = "" }
        destination = name
        providerFilter = ""
        modelFilter = ""
        switching = false
        discovery.errorText = ""
        discovery.clearCatalog()
        let slots = ProviderAccount.savedSlots(name, in: savedAddresses)
        discovery.slot = name == provider ? runner.slot : slots.first ?? .primary
        if savedDestination && connectionKey.isEmpty { discovery.restoreModels(name) }
    }
    func connect(_ key: String?) {
        guard !discovery.active, !runner.active else { return }
        let route = destination
        guard local.contains(route) || remote.contains(route) else { return }
        if route == "opencode" {
            if let key {
                guard CredentialKind.classify(key).permits(route),
                      let account = ProviderAccount(route, slot: discovery.slot),
                      account.replace(key) == errSecSuccess else {
                    discovery.errorText = "Could not save the Console key."
                    return
                }
                savedAddresses.insert(account.address)
            }
            connectionKey = ""
            discovery.run(["models", route, "public"])
            return
        }
        if let key {
            guard remote.contains(route), CredentialKind.classify(key).permits(route) else { return }
        }
        connectionKey = ""
        modelFilter = ""
        discovery.run(["models", route, "details"], cloud: remote.contains(route) ? route : nil, candidate: key)
    }
    var providerChooser: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Search providers", text: $providerFilter)
                .onSubmit {
                    let names = (remote + local).filter {
                        ModelRoute.display($0).localizedCaseInsensitiveContains(providerFilter)
                    }
                    if names.count == 1 { targetProvider(names[0]) }
                }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach((remote + local).filter { providerFilter.isEmpty ||
                        ModelRoute.display($0).localizedCaseInsensitiveContains(providerFilter) }, id: \.self) { name in
                        Button { targetProvider(name) } label: {
                            HStack {
                                Text(verbatim: ModelRoute.display(name)).lineLimit(1)
                                Spacer()
                                if !ProviderAccount.savedSlots(name, in: savedAddresses).isEmpty {
                                    Image(systemName: "key.horizontal")
                                }
                            }.padding(6).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
            }.frame(height: 154)
        }
    }
    var keyEntry: some View {
        VStack(alignment: .leading, spacing: 10) {
            SecureField(savedDestination ? "New API key (optional)" : "API key", text: $connectionKey)
                .onChange(of: connectionKey) { key in
                    guard !key.isEmpty else { return }
                    let kind = CredentialKind.classify(key)
                    if let hint = ModelRoute.hint(key), !kind.permits(destination) || switching {
                        targetProvider(hint)
                    } else if kind == .sharedGoogle { targetProvider("gemini") }
                }
            if !switching && remote.contains(destination) {
                if connectionKey.isEmpty && !savedDestination &&
                    ModelRoute.definitions.contains(where: { $0.id == destination && $0.pkce }) {
                    Button("Sign in with OpenRouter…") {
                        authorization.start { key in
                            guard destination == "openrouter" else { return }
                            connect(key)
                        }
                    }
                }
                Button("Connect to \(ModelRoute.display(destination))") {
                    if (savedDestination || destination == "opencode") && !connectionKey.isEmpty {
                        replaceKey = true
                    } else { connect(connectionKey.isEmpty ? nil : connectionKey) }
                }
                .disabled(connectionKey.isEmpty ? (!savedDestination && !accountsUnavailable) :
                          !CredentialKind.classify(connectionKey).permits(destination))
                .confirmationDialog(destination == "opencode"
                    ? "Save this unverified key and load the public Console catalog?"
                    : "Replace the saved key after discovery?", isPresented: $replaceKey, titleVisibility: .visible) {
                    Button("Save key") { connect(connectionKey) }
                }
            }
        }
    }
    func refreshConnectedCatalogs() {
        let addresses = Credentials.accountNames()
        accountsUnavailable = addresses == nil
        savedAddresses = Set(addresses ?? [])
        connectedCatalogs = Runner.connectedCatalogs(addresses: savedAddresses, routes: remote)
        if remote.contains(provider),
           ProviderAccount.savedSlots(provider, in: savedAddresses).isEmpty,
           !connectedCatalogs.contains(where: { $0.route == provider && $0.slot == runner.slot }) {
            if let firstLocal = chatFiles.keys.sorted().first, let path = chatFiles[firstLocal] {
                provider = "gguf"
                model = firstLocal
                runner.localModel = path
            } else {
                model = ""
            }
        }
    }
    func refreshLocalConnections() {
        guard !refreshingLocal else { return }
        // Only loopback routes explicitly connected before, or the current
        // selected local route. No cloud requests, credential or prompt.
        var routes = Runner.knownLocalRoutes
        if ModelRoute.localPort(provider) != nil, !model.isEmpty, !routes.contains(provider) {
            routes.insert(provider, at: 0)
        }
        guard !routes.isEmpty else { return }
        refreshingLocal = true
        localRefreshTask = Task { @MainActor in
            defer { refreshingLocal = false }
            for route in routes.prefix(12) {
                guard !Task.isCancelled else { break }
                localDiscovery.run(["models", route, "details"])
                while localDiscovery.active && !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 150_000_000)
                }
                if !Task.isCancelled { refreshConnectedCatalogs() }
            }
        }
    }
    func selectConnected(_ catalog: Runner.ConnectedCatalog, _ id: String) {
        guard !discovery.active, !runner.active else { return }
        if catalog.route == "gguf" {
            if let path = chatFiles[id] { useFile(path) }
            return
        }
        destination = catalog.route
        discovery.slot = catalog.slot
        discovery.restoreModels(catalog.route)
        pickModel(id)
    }
    var connectedModelList: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Models").font(.headline)
                Spacer()
                Button("Manage") {
                    showModelPopover = false
                    chatModelsExpanded = true
                    section = "Settings"
                }.buttonStyle(.plain).foregroundColor(.secondary).font(.caption)
                Button("Connect…") {
                    localRefreshTask?.cancel(); localDiscovery.stop()
                    connectingNew = true
                    switching = true
                    destination = ""
                    providerFilter = ""
                    discovery.clearCatalog()
                    discovery.errorText = ""
                }.buttonStyle(.bordered)
            }
            let groups = visibleCatalogs
            if groups.isEmpty {
                Text("No visible chat models. Check Settings → Chat Models or download a GGUF in Models.")
                    .font(.callout).foregroundColor(DesignTokens.secondaryText)
            } else {
                TextField("Search models…", text: $modelFilter).textFieldStyle(.roundedBorder)
                    .focused($modelFilterFocused).onAppear { modelFilterFocused = true }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 5) {
                        ForEach(groups) { catalog in
                            let matches = catalog.models.filter {
                                modelFilter.isEmpty ||
                                $0.localizedCaseInsensitiveContains(modelFilter) ||
                                ChatModels.displayName(for: $0, filePath: chatFiles[$0]).localizedCaseInsensitiveContains(modelFilter) ||
                                ModelRoute.display(catalog.route).localizedCaseInsensitiveContains(modelFilter)
                            }
                            if !matches.isEmpty {
                                Text((catalog.route == "gguf" ? "On this Mac" : ModelRoute.display(catalog.route)) +
                                     (catalog.route != "gguf" && ModelRoute.localPort(catalog.route) == nil ? " · " + catalog.slot.rawValue : ""))
                                    .font(.caption.weight(.semibold)).foregroundColor(DesignTokens.secondaryText)
                                Text(catalog.status).font(.caption2).foregroundColor(DesignTokens.secondaryText)
                                ForEach(matches, id: \.self) { id in
                                    let display = ChatModels.displayName(for: id, filePath: chatFiles[id])
                                    Button { selectConnected(catalog, id) } label: {
                                        HStack {
                                            Text(verbatim: display).lineLimit(1).truncationMode(.middle)
                                            Spacer()
                                            if catalog.route == "gguf" {
                                                Text(LocalInferenceManager.shared.activeModelPath == chatFiles[id] && LocalInferenceManager.shared.state == .ready ? "Ready" : "Downloaded")
                                                    .font(.caption2).foregroundColor(DesignTokens.secondaryText)
                                            }
                                            if catalog.route == provider && catalog.slot == runner.slot && id == model {
                                                Image(systemName: "checkmark")
                                            }
                                        }.padding(6).contentShape(Rectangle())
                                    }.buttonStyle(.plain).help(id)
                                }
                                Divider()
                            }
                        }
                    }
                }.frame(maxHeight: 268)
            }
            if refreshingLocal {
                HStack { ProgressView().controlSize(.small); Text("Checking previous local servers…").font(.caption) }
            } else if !Runner.knownLocalRoutes.isEmpty || (ModelRoute.localPort(provider) != nil && !model.isEmpty) {
                Button("Refresh local connections") { refreshLocalConnections() }.buttonStyle(.link)
            }
            if accountsUnavailable {
                Text("Keychain could not list every saved account. Connect to check missing accounts.")
                    .font(.caption).foregroundColor(DesignTokens.secondaryText)
            }
            Text("Manage visibility and defaults in Settings → Chat Models.").font(.caption).foregroundColor(DesignTokens.secondaryText)
        }
    }
    var modelPopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            if authorization.active {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Waiting for OpenRouter…")
                    Button("Cancel") { authorization.cancel() }
                }
            } else if discovery.active {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Checking \(ModelRoute.display(destination))…")
                    Button("Cancel") { discovery.stop() }
                }
            } else if !connectingNew {
                connectedModelList
            } else {
                Button {
                    connectingNew = false; switching = false
                    connectionKey = ""; modelFilter = ""
                    refreshConnectedCatalogs()
                } label: { Label("Connected models", systemImage: "chevron.left") }.buttonStyle(.plain)
                if switching || destination.isEmpty {
                    Text("Connect a provider").font(.headline)
                    providerChooser
                    Text("Choose a supported route. Connection is checked when you submit the key or local port.").font(.callout)
                } else {
                    HStack {
                        Text(verbatim: ModelRoute.display(destination)).font(.headline).lineLimit(1)
                        Spacer()
                        Button("Choose provider") { switching = true; connectionKey = ""; discovery.errorText = "" }
                    }
                    if !discovery.models.isEmpty {
                        if destination == "opencode" {
                            Text("Public catalog · access unverified").font(.caption).foregroundColor(.secondary)
                        }
                        modelContent(discovery.models.filter {
                            modelFilter.isEmpty || $0.localizedCaseInsensitiveContains(modelFilter)
                        })
                    } else if local.contains(destination) {
                        Button("Test connection") { connect(nil) }
                    } else { keyEntry }
                }
                if !discovery.errorText.isEmpty {
                    Text(discovery.errorText).font(.caption).foregroundColor(DesignTokens.error)
                }
                if !authorization.error.isEmpty { Text(authorization.error).font(.caption) }
                Button("Provider setup and custom port…") {
                    showModelPopover = false
                    manageConnection = true
                }.buttonStyle(.link)
            }
        }
        .padding(16).frame(width: 348)
        .onChange(of: discovery.models) { ids in
            if !ids.isEmpty { switching = false; modelFilterFocused = true }
        }
    }
    func modelContent(_ matches: [String]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Search models", text: $modelFilter)
                .onChange(of: modelFilter) { _ in modelIndex = 0 }
                .onChange(of: provider) { _ in modelIndex = 0 }
                .onMoveCommand { direction in
                    if direction == .down { modelIndex = min(max(0, matches.count - 1), modelIndex + 1) }
                    if direction == .up { modelIndex = max(0, modelIndex - 1) }
                }
                .focused($modelFilterFocused)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    let match = matches.indices.contains(modelIndex) ? matches[modelIndex] : matches.first
                    if let match { pickModel(match) }
                }
            if matches.isEmpty { Text("No matching models. Try another search.").font(.callout) }
            modelResults(matches)
            if destination == provider && !model.isEmpty { Text(verbatim: model).lineLimit(1).font(.caption) }
            HStack {
                favoriteControls
                Spacer()
                Button { connect(nil) } label: { Image(systemName: "arrow.clockwise") }.help("Refresh models").accessibilityLabel("Refresh models")
            }
            let recents = (rememberModels ? recentModels : "").split(separator: ",").map(String.init)
            if !recents.isEmpty {
                Menu("Recent models") {
                    ForEach(recents.prefix(8), id: \.self) { entry in
                        if let choice = ModelRoute.selection(entry) {
                            Button(choice.model + " · " + choice.route + " · " + choice.slot.rawValue) {
                                chooseAccount(choice.route, choice.slot, modelID: choice.model)
                            }
                        }
                    }
                }
            }
        }
        .onAppear { DispatchQueue.main.async { modelFilterFocused = true } }
    }
    /// Single contextual error row under the affected user message.
    /// Retry reuses the existing failed prompt (no duplicate entry);
    /// recovery actions live inside Details.
    @ViewBuilder func draftErrorRow(_ draft: Runner.Draft) -> some View {
        let unavailable = runner.errorText.localizedCaseInsensitiveContains("503")
            || runner.errorText.localizedCaseInsensitiveContains("temporarily unavailable")
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.circle").foregroundColor(.orange)
                Text(unavailable ? "The model is temporarily unavailable."
                     : (runner.errorText.isEmpty ? "No reply was saved." : runner.errorText))
                    .font(.callout).foregroundColor(DesignTokens.secondaryText)
                Spacer()
                if let prompt = runner.retryPrompt {
                    Button("Retry") { prepareBranch(prompt, edit: true) }
                        .disabled(!input.isEmpty || runner.attachment != nil || runner.active)
                }
                Button("Change model") { showModelPopover = true }
                    .disabled(runner.active)
            }
            DisclosureGroup("Details") {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Draft \(draft.bytes) bytes · turn \(draft.turn)")
                        .font(.caption).foregroundColor(.secondary).textSelection(.enabled)
                    if !runner.errorText.isEmpty {
                        Text(runner.errorText).font(.caption).foregroundColor(.secondary).textSelection(.enabled)
                    }
                    HStack {
                        if draft.bytes > 0 {
                            Button("Keep reply") {
                                runner.run(db + ["recover", session, String(draft.turn), String(draft.bytes)])
                            }
                        }
                        Button("Discard draft", role: .destructive) {
                            runner.run(db + ["discard", session, String(draft.turn), String(draft.bytes)])
                        }
                    }
                }
            }
            .font(.caption)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
    }

    func prepareBranch(_ message: Runner.TimelineMessage, edit: Bool) {
        guard !runner.active, input.isEmpty, runner.attachment == nil else { return }
        let target = "chat-" + UUID().uuidString.lowercased()
        queuedPrompt = edit ? message.body : nil
        runner.run(db + [edit ? "fork-before" : "branch", session, target, String(message.id)])
        if !runner.active { queuedPrompt = nil }
    }

    @ViewBuilder func messageView(_ message: Runner.TimelineMessage, previous: Runner.TimelineMessage?) -> some View {
        let canAct = !runner.active && input.isEmpty && runner.attachment == nil
        MessageRow(
            message: message,
            onBranch: { prepareBranch(message, edit: false) },
            onEdit: message.role == "user" && !message.truncated ? { prepareBranch(message, edit: true) } : nil,
            onRegenerate: message.role == "assistant" && previous?.role == "user" && !(previous?.truncated ?? true)
                ? { if let previous { prepareBranch(previous, edit: true) } } : nil,
            actionsEnabled: canAct
        )
            .contextMenu {
                Button("Branch through this message") { prepareBranch(message, edit: false) }
                    .disabled(runner.active || !input.isEmpty || runner.attachment != nil)
                if message.role == "user" && !message.truncated {
                    Button("Edit in new branch…") { prepareBranch(message, edit: true) }
                        .disabled(runner.active || !input.isEmpty || runner.attachment != nil)
                } else if message.role == "assistant",
                          let previous,
                          previous.role == "user", !previous.truncated {
                    Button("Review prompt for regeneration…") { prepareBranch(previous, edit: true) }
                        .disabled(runner.active || !input.isEmpty || runner.attachment != nil)
                }
            }
    }
    var conversationScroll: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14 * theme.spacing) {
                    let visibleCount = min(runner.timeline.count, 120)
                    let startOffset = runner.timeline.count - visibleCount
                    ForEach(startOffset..<runner.timeline.count, id: \.self) { index in
                        let message = runner.timeline[index]
                        let previous = index > 0 ? runner.timeline[index - 1] : nil
                        messageView(message, previous: previous).id(message.id)
                    }
                    if let pending = runner.pendingUserText,
                       runner.timeline.last?.role != "user" || runner.timeline.last?.body != pending {
                        VStack(alignment: .trailing, spacing: 4) {
                            Text(verbatim: pending).font(DesignTokens.prose).lineSpacing(5)
                                .textSelection(.enabled).padding(.leading, 48)
                        }
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .id("pending-user")
                    }
                    if runner.draftAvailable, let draft = runner.draftState, draft.session == session {
                        draftErrorRow(draft)
                    }
                    if runner.active || runner.showResult || (runner.timeline.isEmpty && !runner.output.isEmpty) {
                        if !runner.output.isEmpty {
                            MessageContent(source: runner.output).font(DesignTokens.prose).lineSpacing(4)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id("streaming")
                        }
                        if runner.active {
                            ProgressView().controlSize(.small)
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 16)
                .padding(.bottom, 32)
                .frame(maxWidth: DesignTokens.readingColumn)
                .frame(maxWidth: .infinity)
            }
            .overlay(alignment: .bottomTrailing) {
                if !followLatest {
                    Button("Jump to latest") {
                        followLatest.toggle()
                        if followLatest {
                            if runner.showResult && !runner.output.isEmpty {
                                proxy.scrollTo("streaming", anchor: .bottom)
                            } else if let last = runner.timeline.last {
                                proxy.scrollTo(last.id, anchor: .bottom)
                            }
                        }
                    }.controlSize(.small).padding(8)
                }
            }
            .onChange(of: runner.timeline.last?.id) { _ in
                if followLatest, let last = runner.timeline.last {
                    withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
            .onChange(of: runner.output) { _ in
                guard followLatest && runner.showResult else { return }
                proxy.scrollTo("streaming", anchor: .bottom)
            }
        }
    }
    // Only a trailing, whitespace-delimited mention can open the system picker.
    // Never interpret a pasted path as permission to read a file.
    static func filePrefix(_ text: String) -> String? {
        let suffix = text.suffix(6)
        guard let at = suffix.lastIndex(of: "@"),
              at == text.startIndex || text[text.index(before: at)].isWhitespace,
              "@file".hasPrefix(text[at...].lowercased()) else { return nil }
        return String(text[..<at])
    }
    static func suggestions(for text: String) -> [String] {
        if text.first == "/", text.utf8.count <= 32 {
            return ["/model", "/attach", "/agent", "/library", "/compact", "/search", "/commands", "/temporary", "/history", "/prompt", "/review", "/sidebar", "/inspector"]
                .filter { $0.hasPrefix(text.lowercased()) }
        }
        if text.first == "@", text.utf8.count <= 8, !text.contains(where: { $0.isWhitespace }) {
            return ["@file", "@history"].filter { $0.hasPrefix(text.lowercased()) }
        }
        return filePrefix(text) == nil ? [] : ["@file"]
    }
    static func exactAction(_ text: String) -> String? {
        let suffix = text.suffix(10).lowercased()
        return suggestions(for: text).first { action in
            action == "@file" ? suffix.hasSuffix(action) : action == suffix
        }
    }
    func available(_ action: String) -> Bool {
        switch action {
        case "/library": return vaultExists && projectExcerpt == nil
        case "/compact": return vaultExists && projectExcerpt == nil && !runner.timeline.isEmpty
        case "@history", "/history", "/prompt": return vaultExists && runner.attachment == nil
        case "/temporary": return runner.attachment == nil
        case "/agent": return vaultExists && runner.agentAvailable(provider, model)
            && runner.attachment == nil && runner.stagedImages.isEmpty
        case "/review": return runner.attachment != nil
        default: return true
        }
    }
    func complete(_ action: String) {
        guard !runner.active, available(action), Self.suggestions(for: input).contains(action) else { return }
        if action == "@file" || action == "/attach" {
            let prefix = Self.filePrefix(input) ?? ""
            if chooseAttachments() { input = prefix }
            return
        }
        input = ""
        switch action {
        case "/library": libraryMode = .assistant
        case "/compact": compactConversation()
        case "/model": performCommand("Choose model")
        case "/agent": mode = .prompt; agentMode = true
        case "/search": revealSearch()
        case "/commands": showPalette = true
        case "@history", "/history": mode = .history
        case "/prompt": mode = .prompt
        case "/temporary": mode = .temporary
        case "/review": reviewFiles = true
        case "/sidebar": toggleSidebar()
        case "/inspector": toggleInspector()
        default: break
        }
    }
    @ViewBuilder var completions: some View {
        let items = Self.suggestions(for: input).filter { available($0) }
        if !items.isEmpty && !runner.active {
            ScrollView {
                ForEach(items, id: \.self) { action in
                    Button { complete(action) } label: {
                        HStack {
                            Text(action).font(DesignTokens.mono)
                            Spacer()
                            Text(action == "@history" ? "Include saved history on the next send" :
                                (action == "@file" || action == "/attach" ? "Choose files for review" : "Open"))
                                .foregroundColor(DesignTokens.secondaryText)
                        }.frame(height: 28).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }.frame(height: CGFloat(min(5, items.count)) * 36).padding(8).frame(maxWidth: DesignTokens.composerWidth).obsidianPanel()
        }
    }
    func storageRecovery(_ target: Runner, reload: @escaping () -> Void) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "lock.shield").foregroundColor(DesignTokens.secondaryText).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(vaultExists ? "Unlock private storage" : "Set up private storage").font(.callout.weight(.medium))
                Text(vaultExists ? "Your existing history is unchanged. Authorize its original key, or verify a backup in Settings." :
                    "Create an encrypted vault to save chats, or choose temporary chat from the tools menu.")
                    .font(.caption).foregroundColor(DesignTokens.secondaryText).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            if vaultExists {
                Button("Retry…") {
                    Task {
                        guard !target.active else { return }
                        if await VaultKey.authorize() {
                            target.retryVault()
                            reload()
                        } else { target.reportVaultIssue(VaultKey.unavailable) }
                    }
                }.disabled(target.active)
            }
            Button("Storage settings") { section = "Settings" }
        }.padding(10).background(DesignTokens.well, in: RoundedRectangle(cornerRadius: 10))
    }
    var composerBlock: some View {
        VStack(spacing: 6) {
            if (runner.vaultIssue != nil || !vaultExists) && mode != .temporary {
                storageRecovery(runner) { loadConversation() }
                    .frame(maxWidth: DesignTokens.composerWidth)
            }
            if runner.attachment != nil {
                HStack {
                    Image(systemName: "doc.text").foregroundColor(DesignTokens.secondaryText)
                    Text("\(runner.copies.count) text copies · review before sending").font(.system(.subheadline))
                    Spacer()
                    Button("Review") { reviewFiles = true }
                    Button("Remove") { runner.clearAttachment(); consent = nil }
                }
                .font(.system(.subheadline))
                .frame(maxWidth: DesignTokens.composerWidth)
            }
            if !runner.stagedImages.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "photo").foregroundColor(DesignTokens.secondaryText)
                    Text("\(runner.stagedImages.count) original files for native input")
                        .font(.system(.subheadline))
                    if let first = runner.stagedImages.first {
                        Text(first.name + (runner.stagedImages.count > 1 ? " +\(runner.stagedImages.count - 1)" : ""))
                            .font(.system(.subheadline)).foregroundColor(DesignTokens.mutedText)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                    Button("Clear originals") { runner.clearImages(); consent = nil }
                        .font(.system(.subheadline))
                }
                .frame(maxWidth: DesignTokens.composerWidth)
            }
            if runner.active && [.starting, .streaming, .cancelling].contains(runner.generation) {
                Text(runner.generation == .starting ? "Waiting for response…" :
                     (runner.generation == .cancelling ? "Stopping…" : "Receiving response…")).font(.caption)
            }
            if !runner.errorText.isEmpty && !Runner.isVaultFailure(runner.errorText) && !runner.draftAvailable {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: runner.providerFailure?.kind == "tool_blocked" ? "lock.shield.fill" : "exclamationmark.triangle.fill")
                        .accessibilityHidden(true)
                        .foregroundColor(.orange)
                        .font(.system(.subheadline))
                    Text(runner.errorText)
                        .font(.system(.subheadline))
                        .textSelection(.enabled)
                        .lineLimit(4)
                    Spacer()
                    if runner.errorText == VaultKey.unavailable {
                        Button("Authorize vault…") {
                            Task {
                                if await VaultKey.authorize() {
                                    runner.errorText = ""
                                    loadConversation()
                                }
                            }
                        }.disabled(runner.active)
                    } else if runner.providerFailure?.kind == "authentication" {
                        Button("Check \(ModelRoute.display(provider)) account") { showModelPopover = true }
                            .disabled(runner.active)
                    }
                    Button { runner.errorText = "" } label: {
                        Image(systemName: "xmark").font(.system(.footnote, weight: .semibold))
                    }
                    .buttonStyle(.plain)
                    .foregroundColor(DesignTokens.secondaryText)
                    .accessibilityLabel("Dismiss error")
                }
                .padding(10)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                .frame(maxWidth: DesignTokens.composerWidth)
            }
            if agentMode || projectExcerpt != nil || contextIssue != nil {
                projectContextBar
            }
            if let issue = contextIssue {
                Text(issue).font(.callout).foregroundColor(DesignTokens.error)
            }
            if agentMode && (runner.agent?.pending.isEmpty ?? true) { agentPanel }
            if let report = runner.agent, !report.pending.isEmpty { approvalPanel(report) }
            if !runner.active, let report = runner.agent, report.state == "running", report.pending.isEmpty {
                HStack {
                    Text("Agent run \(report.run) was interrupted.").font(.system(.subheadline))
                    Spacer()
                    Button("Resume") { resumeAgent() }.font(.system(.subheadline)).disabled(runner.active)
                    Button("Cancel run") { cancelAgent() }.font(.system(.subheadline)).disabled(runner.active)
                }.frame(maxWidth: DesignTokens.composerWidth, alignment: .leading)
            }
            completions
            ComposerQueueStrip { text in input = text }
            ChatComposer(text: $input, isActive: runner.active, canSend: Self.exactAction(input).map { available($0) } ?? canSend, focused: $composerFocused,
                         onSend: sendFromComposer, onStop: { runner.stop() },
                         onAttach: attachText, onImage: chooseImage,
                         onAttachRepository: {
                             repoStore.chooseAndAttach(project: project, session: session) { err in
                                 runner.errorText = err
                             }
                         },
                         attachedRepositories: repoStore.repositories(project: project, session: session),
                         onRemoveRepository: { root in
                             repoStore.remove(root: root, project: project, session: session)
                         },
                         onRefreshRepository: { root in
                             repoStore.refresh(root: root, project: project, session: session)
                         },
                         selectedModel: model.isEmpty ? "" : ChatModels.displayName(for: model, filePath: chatFiles[model]),
                         selectedProvider: provider == "gguf" ? "On this Mac" : ModelRoute.display(provider),
                         destination: (provider == "gguf" ? "On this Mac" : ModelRoute.display(provider)) + " · " + ChatModels.displayName(for: model, filePath: chatFiles[model]) + " · " + runner.slot.rawValue,
                         reasoningLevels: ComposerModel.efforts(route: provider, advertised: runner.canUseCatalog(provider) ? runner.modelInfo[model]?.efforts : nil),
                         reasoningEffort: $runner.reasoningEffort,
                         showModels: $showModelPopover, verified: runner.verifiedSelection(provider, model),
                         listed: provider == "gguf" || (runner.canUseCatalog(provider) && runner.models.contains(model)),
                         connection: { modelPopover.marsFocus() }, tools: { toolsMenuContent })
            .id([vault, project, session])
            .dropDestination(for: URL.self) { urls, _ in
                guard !runner.active, !urls.isEmpty else { return false }
                let dirs = urls.filter { url in
                    var isDir: ObjCBool = false
                    return url.isFileURL && FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
                }
                let files = urls.filter { !dirs.contains($0) }
                if !dirs.isEmpty {
                    Task {
                        if let err = await repoStore.attach(urls: dirs, project: project, session: session) {
                            runner.errorText = err
                        }
                    }
                }
                if !files.isEmpty {
                    consent = nil
                    runner.stage(files)
                }
                return !dirs.isEmpty || runner.active
            }
            .confirmationDialog("Send protected content to \(ModelRoute.display(provider)) / \(model)?",
                                isPresented: $confirmAttachment, titleVisibility: .visible) {
                Button("Send reviewed request") {
                    guard let reviewedSend, reviewedSend == captureReviewedSend() else {
                        consent = nil; self.reviewedSend = nil
                        runner.errorText = "The request changed. Review and send again."
                        return
                    }
                    let currentRoots = repoStore.repositories(project: project, session: session).map(\.root)
                    if remote.contains(provider), !currentRoots.isEmpty {
                        repoStore.recordCloudAuthorization(project: project, session: session, provider: provider, slot: runner.slot.rawValue, roots: currentRoots)
                    }
                    self.reviewedSend = nil
                    sendMessage(reviewedSend.attachment)
                }
                Button("Cancel", role: .cancel) { consent = nil; reviewedSend = nil }
            } message: {
                Text("This request includes reviewed files, attached repository context, original media, conversation history or agent context. The provider may retain transmitted content. Tool permissions remain separate.")
            }
            if !runner.contextEstimate.isEmpty {
                Text(runner.contextEstimate)
                    .font(.system(.footnote)).foregroundColor(DesignTokens.mutedText)
                    .frame(maxWidth: DesignTokens.composerWidth, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
    }
    var projectPrompt: String {
        input + (projectExcerpt.map { "\n\n" + $0.prompt } ?? "")
    }
    var contextIssue: String? {
        if projectExcerpt?.kind == "handoff" && (mode != .prompt || agentMode || runner.attachment != nil || !runner.stagedImages.isEmpty) {
            return "Use prompt-only chat without other attachments for a handoff."
        }
        if projectPrompt.utf8.count > 262144 { return "Shorten the prompt and project context to 256 KiB." }
        if agentMode && (runner.attachment != nil || !runner.stagedImages.isEmpty) {
            return "Remove attachments or turn off the coding agent. Use Project context for code."
        }
        return ProjectExcerpt.issue(input, copy: projectExcerpt)
    }
    var projectContextBar: some View {
        HStack(spacing: 8) {
            if let copy = projectExcerpt {
                Text(verbatim: copy.label).lineLimit(1).truncationMode(.middle)
                Text("\(copy.text.utf8.count) B" + (copy.limited ? " · Limited" : ""))
                Button("Review") { inspectExcerpt = true }
                Button("Remove") { projectExcerpt = nil; consent = nil }
            } else if agentFolder.isEmpty {
                Text("Choose a project folder to preview references.").foregroundColor(.secondary)
                if !agentMode { Button("Choose folder…") { chooseAgentFolder() } }
            } else {
                Button("Project context…") { showProjectContext = true }.disabled(!vaultExists || runner.vaultIssue != nil)
                Text("Use @file:path or @folder:path on its own line.").foregroundColor(.secondary)
            }
            Spacer(minLength: 0)
        }.font(.callout).disabled(runner.active).frame(maxWidth: DesignTokens.composerWidth)
    }
    var canSend: Bool {
        !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && contextIssue == nil && ModelRoute.validModel(model)
            && ((vaultExists && runner.vaultIssue == nil) || (!agentMode && mode == .temporary))
            && (mode == .temporary || !runner.draftAvailable)
            && (!agentMode || (runner.agentAvailable(provider, model) && !agentFolder.isEmpty
                && runner.attachment == nil && runner.stagedImages.isEmpty && mode != .temporary))
            && (runner.agent?.pending.isEmpty ?? true)
    }
    // A remembered local read grant is scoped to one selected folder identity,
    // project, route and model. Never derive a grant from a server response.
    var localReadScope: String {
        guard local.contains(provider), !agentFolder.isEmpty,
              let info = try? FileManager.default.attributesOfItem(atPath: agentFolder),
              let device = info[.systemNumber] as? NSNumber,
              let inode = info[.systemFileNumber] as? NSNumber,
              let encoded = try? JSONEncoder().encode([project, provider, model, agentFolder,
                                                       device.stringValue, inode.stringValue]) else { return "" }
        return encoded.base64EncodedString()
    }
    var approvedLocalReads: Bool {
        let scope = localReadScope
        return !scope.isEmpty && (savedReadGrant == scope || sessionReadGrant == scope)
    }
    func agentLimits(marsian: Bool = false) -> String {
        let review = marsian || !approvedLocalReads
        return #"{"steps":\#(agentSteps),"calls":\#(agentCalls),"readOnly":\#(marsian ? marsianReadOnly : readOnlyAgent),"reviewReads":\#(review)}"#
    }
    var agentSafety: some View {
        HStack {
            Picker("Agent mode", selection: $readOnlyAgent) {
                Text("Plan").tag(true)
                Text("Build").tag(false)
            }.pickerStyle(.segmented).labelsHidden().frame(width: 130)
                .accessibilityLabel("Agent mode").onChange(of: readOnlyAgent) { _ in consent = nil }
            Menu("Run limits · \(agentSteps) steps · \(agentCalls) calls") {
                Stepper("Model steps · \(agentSteps)", value: $agentSteps, in: 1...12)
                Stepper("Tool calls · \(agentCalls)", value: $agentCalls, in: 1...32)
            }.fixedSize()
                .onChange(of: agentSteps) { _ in consent = nil }
                .onChange(of: agentCalls) { _ in consent = nil }
            if local.contains(provider) {
                Menu(approvedLocalReads ? "Local reads allowed" : "Review each read") {
                    Text("Applies to this project, folder and local model. Allows read-only research children.")
                    Button("Allow for this session") { savedReadGrant = ""; sessionReadGrant = localReadScope }
                    Button("Remember for this folder") { sessionReadGrant = ""; savedReadGrant = localReadScope }
                    Button("Revoke local reads") { sessionReadGrant = ""; savedReadGrant = "" }
                }.fixedSize().disabled(agentFolder.isEmpty)
            } else {
                Text("Each read requires approval. Model steps can incur charges.").foregroundColor(.secondary)
            }
        }.disabled(runner.active).font(.system(.subheadline)).frame(maxWidth: DesignTokens.composerWidth)
    }

    @ViewBuilder var agentPanel: some View {
        agentSafety
        Text(readOnlyAgent ? "Plan · Read-only research and proposed steps. No edits or commands." :
                "Build · Review writes and commands individually. Restore applies to one checkpointed file.")
            .font(.callout).foregroundColor(DesignTokens.secondaryText)
        if runner.canOverride(provider, model) {
            Toggle("Manual override · Assume tool support for \(model) on \(provider)", isOn: Binding(
                get: { runner.manualTools(provider, model) },
                set: { runner.localToolChoice = $0 ? ModelRoute.entry(provider, model, .primary) : nil }
            )).disabled(runner.active)
            Text("The server did not report tool support. Enable only for a compatible model. Refreshing the list clears this choice. Tool approvals still apply.")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
        } else if !runner.agentAvailable(provider, model) {
            Text("Select a tool-capable model or refresh its capabilities.").font(.callout)
        }
        HStack {
            Toggle("Include root AGENTS.md", isOn: $useInstructions)
                .disabled(agentFolder.isEmpty)
                .onChange(of: useInstructions) { _ in consent = nil }
                .onChange(of: agentFolder) { _ in useInstructions = false; sessionReadGrant = ""; consent = nil }
            Spacer()
            Button("MCP & permissions…") { showAgentSettings = true }
                .disabled(runner.active || !vaultExists)
                .sheet(isPresented: $showAgentSettings) {
                    AgentSettingsView(runner: runner, database: db, attachPreview: { copy in
                        projectExcerpt = copy
                        consent = nil
                        reviewedSend = nil
                    })
                }
            Button("Load latest run") {
                runner.run(["agent", db[1], project, session, provider, model, "latest"])
            }.disabled(runner.active || !vaultExists)
        }.font(.system(.subheadline)).frame(maxWidth: DesignTokens.composerWidth)
        if let report = runner.agent {
            let summary = "\(report.state.replacingOccurrences(of: "_", with: " ").capitalized) · step \(report.step)/\(report.stepLimit ?? 12) · \(report.activity.count) tools"
            DisclosureGroup("\(summary) · ~\(report.estimated) input tokens") {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("\(report.provider) / \(report.model) · \(report.workspace)").textSelection(.enabled)
                        Text(report.readOnly == true ? "Recorded run · Plan" : "Recorded run · Build")
                        if !report.text.isEmpty { Text(verbatim: report.text).textSelection(.enabled) }
                        if report.compacted > 0 {
                            Text("\(report.compacted) earlier tool exchanges omitted from context")
                        }
                        if !report.instructions.isEmpty {
                            DisclosureGroup("AGENTS.md snapshot") { Text(report.instructions).textSelection(.enabled) }
                        }
                        ForEach(report.activity) { item in
                            HStack {
                                Image(systemName: item.name == "delegate" ? "arrow.triangle.branch" : "wrench")
                                let status = item.restored ? "restored" : item.state
                                Text("\(item.step) · \(item.name) · \(item.detail) · \(status)")
                                Spacer()
                                if item.rollback {
                                    Button("Restore…") { restoring = item }.disabled(runner.active)
                                }
                            }
                            if let command = item.command {
                                CommandReview(command: command, folder: report.workspace)
                            }
                            if !item.diff.isEmpty {
                                DisclosureGroup("Review diff") {
                                    DiffInspector(diff: item.diff) { comment in
                                        guard let text = ShareExcerpt.checked(comment) else {
                                            runner.errorText = "Remove private paths or credentials from the selected row and comment."
                                            return
                                        }
                                        projectExcerpt = ProjectExcerpt(kind: "diff", path: item.detail, query: "",
                                            text: text, limited: false, head: nil)
                                        consent = nil
                                        reviewedSend = nil
                                    }.id(item.callID).disabled(runner.active || projectExcerpt != nil)
                                }
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 180)
            }
            .font(.system(.subheadline)).frame(maxWidth: DesignTokens.composerWidth)
            .confirmationDialog("Restore this file from the checkpoint?", isPresented: Binding(
                get: { restoring != nil }, set: { if !$0 { restoring = nil } }
            ), titleVisibility: .visible, presenting: restoring) { item in
                Button("Restore \(item.detail)") {
                    runner.run(["agent", db[1], project, session, provider, model, "rollback",
                                report.run, String(item.step), item.callID])
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in Text("Restores only if the file still matches this edit. No provider request.") }
        }
        HStack(spacing: 8) {
            Image(systemName: "wrench.and.screwdriver").foregroundColor(DesignTokens.secondaryText)
            if agentFolder.isEmpty {
                Text("Choose a workspace folder for agent tools.").font(.system(.subheadline))
            } else {
                Text(agentFolder).font(.system(.subheadline)).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            if let info = runner.modelInfo[model], info.tools == true {
                Text("Tools supported").font(.callout).help(info.description).accessibilityHint(info.description)
            } else {
                Text(runner.manualTools(provider,model) ? "Manual tool override" : "Tool support unverified.").font(.system(.callout)).foregroundColor(.orange)
            }
            Button("Choose folder") { chooseAgentFolder() }.font(.system(.subheadline))
            if !agentFolder.isEmpty {
                Button("Clear") { agentFolder = ""; savedReadGrant = ""; sessionReadGrant = ""; consent = nil }.font(.system(.subheadline))
            }
            Button("Off") { agentMode = false; consent = nil }.font(.system(.subheadline))
        }
        .frame(maxWidth: DesignTokens.composerWidth, alignment: .leading)
    }
    func approvalPanel(_ report: Runner.AgentReport) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Approval needed · \(report.workspace) · step \(report.step)")
                .font(.system(.subheadline, weight: .semibold)).textSelection(.enabled)
            Text("One call only. Tool results and decisions continue to \(report.provider) / \(report.model).")
                .font(.system(.subheadline, weight: .semibold))
            ScrollView {
            ForEach(report.pending) { pending in
                VStack(alignment: .leading, spacing: 4) {
                    Text(pending.name + " · " + pending.call_id).font(DesignTokens.mono)
                    Text(pending.diff).font(DesignTokens.mono).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                    HStack {
                        Button(pending.name == "write_file" ? "Apply this edit" : "Approve once") { decideAgent(pending, approve: true) }
                        Button(pending.name == "write_file" ? "Reject edit" : "Deny", role: .destructive) { decideAgent(pending, approve: false) }
                    }.font(.system(.callout)).disabled(runner.active)
                }
            }
            }.frame(maxHeight: 220)
            Button("Cancel run") { cancelAgent() }.font(.system(.subheadline)).disabled(runner.active)
        }
        .padding(10)
        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
        .frame(maxWidth: DesignTokens.composerWidth, alignment: .leading)
    }
    func chooseAgentFolder(marsian: Bool = false) {
        guard marsian ? !assistant.active : !runner.active else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.resolvesAliases = false
        panel.message = "Choose the trusted workspace folder agents may read, and write only after approval. No shell is used."
        guard panel.runModal() == .OK, let url = panel.url, url.isFileURL,
              let resolved = Darwin.realpath(url.path, nil) else { return }
        defer { free(resolved) }
        guard let path = String(validatingUTF8: resolved), path != "/" else { return }
        if marsian { useMarsianFolder(path); return }
        agentFolder = path
        consent = nil
    }
    func agentConsent() -> Bool {
        guard let report = runner.agent, report.workspace == agentFolder,
              report.provider == provider, report.model == model,
              report.reviewReads != false || approvedLocalReads else {
            runner.errorText = "Select the original workspace, model and read permissions or cancel this run."
            return false
        }
        guard remote.contains(provider) else { return true }
        guard let account = ProviderAccount(provider, slot: runner.slot),
              let approval = Runner.CloudConsent(account) else {
            runner.errorText = "Save a key for this account or unlock Keychain first."
            return false
        }
        consent = approval
        return true
    }
    func decideAgent(_ pending: Runner.PendingApproval, approve: Bool) {
        guard !runner.active, let report = runner.agent, agentConsent() else { return }
        runner.run(["agent", db[1], project, session, provider, model,
                    approve ? "approve" : "deny", report.run, pending.call_id],
                   cloud: remote.contains(provider) ? provider : nil, consent: consent)
        consent = nil
    }
    func cancelAgent() {
        guard !runner.active, let report = runner.agent else { return }
        runner.run(["agent", db[1], project, session, provider, model, "cancel", report.run])
    }
    func resumeAgent() {
        guard !runner.active, let report = runner.agent, agentConsent() else { return }
        runner.run(["agent", db[1], project, session, provider, model, "resume", report.run],
                   cloud: remote.contains(provider) ? provider : nil, consent: consent)
        consent = nil
    }
    @ViewBuilder var toolsMenuContent: some View {
        Button { mode = mode == .history ? .prompt : .history } label: {
            Label("Include conversation history", systemImage: mode == .history ? "checkmark" : "")
        }.disabled(agentMode)
        Button { mode = mode == .temporary ? .prompt : .temporary } label: {
            Label("Temporary chat", systemImage: mode == .temporary ? "checkmark" : "")
        }.disabled(agentMode)
        Button("Project library…") { libraryMode = .assistant }
            .disabled(runner.active || projectExcerpt != nil || !vaultExists)
        Button("Summarize conversation…") { compactConversation() }
            .disabled(runner.active || runner.timeline.isEmpty || projectExcerpt != nil || !vaultExists)
        Button("Hand off selected messages…") { showHandoff = true }
            .disabled(runner.active || runner.timeline.isEmpty || projectExcerpt != nil || !ModelRoute.validModel(model))
        Button("Choose project folder…") { chooseAgentFolder() }
        Button("Saved project folders…") { showFolders = true }
            .disabled(runner.active || !vaultExists || runner.vaultIssue != nil)
        Button("File commands…") { showFileCommands = true }
            .disabled(agentFolder.isEmpty || !vaultExists || runner.vaultIssue != nil || runner.active)
        Button("Project context and Git…") { showProjectContext = true }
            .disabled(agentFolder.isEmpty || !vaultExists || runner.vaultIssue != nil)
        Button { agentMode.toggle(); mode = .prompt; readOnlyAgent = true; consent = nil } label: {
            Label("Coding agent · Plan or Build", systemImage: agentMode ? "checkmark" : "")
        }.disabled(!agentMode && mode == .temporary)
        Divider()
        ForEach(sections.filter { $0.name != "Chat" && $0.name != "Settings" }, id: \.name) { item in
            Button(item.name) { section = item.name }
        }
        Button("Project automation…") { showSchedules = true }
            .disabled(runner.active || !vaultExists || runner.vaultIssue != nil || db == marsianDB)
        Button("Sampling parameters…") { showSamplers = true }
        Button("Persistent local server…") { showLocalServer = true }
        Button("Checkpoints, worktrees & permissions…") { showCheckpoints = true }
        Button("Git actions & diff review…") { showGitActions = true }
        Button("SKILL.md studio…") { showSkillsStudio = true }
        Button("Local API server & RAG…") { showLocalApiRag = true }
        Button("Harnesses, remote pairing & gateways…") { showEcosystemBridge = true }
        Button("Prompt stash…") { showPromptStash = true }
        Button("Side question (/btw)…") { showBtw = true }
        Button("Memory files, Code Mode & web fetch…") { showMemoryCodeMode = true }
        Button("Embedded browser preview…") { showBrowser = true }
        Button("Apple Silicon setup & tray…") { showSiliconWizard = true }
        Button("Mars Doctor & resources…") { showDoctor = true }
        Button("Chat usage and pricing…") { showUsage = true }
        Button("Tasks and activity") { section = "Tasks" }
        Button("Load timeline") { loadTimeline() }
    }
    func captureReviewedSend() -> ReviewedSend {
        let repoScope = repoStore.repositories(project: project, session: session).map(\.root).sorted().joined(separator: ";")
        return ReviewedSend(scope: [vault, project, session, provider, model, runner.slot.rawValue, String(describing: mode),
                             String(agentMode), agentFolder, agentLimits(), String(useInstructions), runner.reasoningEffort, repoScope],
                     text: projectPrompt, attachment: runner.attachment, images: runner.stagedImages)
    }
    static func needsSendReview(cloud: Bool, textAttachment: Bool, media: Bool, history: Bool, agent: Bool) -> Bool {
        textAttachment || (cloud && (media || history || agent))
    }

    // Summarize the displayed page without sending text to a provider.
    nonisolated static func compactSummary(timeline: [Runner.TimelineMessage]) -> String {
        guard let first = timeline.first(where: { $0.role == "user" }) else { return "" }
        func compact(_ text: String, limit: Int) -> String {
            let flat = text.prefix(limit + 1).split(whereSeparator: { $0.isNewline }).joined(separator: " ")
            return String(flat.prefix(limit)) + (flat.count > limit ? "…" : "")
        }
        var lines = ["Request: " + compact(first.body, limit: 500)]
        var decisions = [String]()
        var tasks = [String]()
        var sampled = false
        for message in timeline.reversed() where message.role == "assistant" {
            // Bound per-response work. Include both the conclusion and the introduction.
            let body = message.body
            let large = body.utf8.count > 16384
            sampled = sampled || large
            let sample = large ? String(decoding: body.utf8.prefix(8192), as: UTF8.self) +
                "\n" + String(decoding: body.utf8.suffix(8192), as: UTF8.self) : body
            for raw in sample.split(whereSeparator: { $0.isNewline }).reversed() {
                let line = String(raw.prefix(240)).trimmingCharacters(in: .whitespaces)
                let lower = line.lowercased()
                if decisions.count < 5, ["decided", "we'll use", "we will use", "chosen", "decision:"].contains(where: lower.contains) {
                    decisions.append(compact(line, limit: 200))
                } else if tasks.count < 5, lower.hasPrefix("todo") || lower.contains("todo:") {
                    tasks.append(compact(line, limit: 200))
                }
            }
            if decisions.count == 5 && tasks.count == 5 { break }
        }
        if !decisions.isEmpty { lines.append("Decisions: " + decisions.reversed().joined(separator: " | ")) }
        if !tasks.isEmpty { lines.append("Tasks: " + tasks.reversed().joined(separator: " | ")) }
        if let last = timeline.last(where: { $0.role == "user" }), last.id != first.id {
            lines.append("Latest request: " + compact(last.body, limit: 300))
        }
        if let last = timeline.last, last.role == "assistant" {
            lines.append("Last reply: " + compact(last.body, limit: 480))
        }
        if sampled || timeline.contains(where: { $0.truncated }) { lines.append("[Long replies sampled]") }
        return String(lines.joined(separator: "\n\n").unicodeScalars.prefix(4000))
    }
    func compactConversation() {
        guard !runner.active, !runner.timeline.isEmpty, vaultExists, projectExcerpt == nil else {
            runner.errorText = "Open a saved conversation to summarize it."
            return
        }
        libraryMode = .summary
    }
    func sendFromComposer() {
        guard !runner.active else { return }
        if let action = Self.exactAction(input) {
            complete(action)
            return
        }
        guard !runner.active, canSend else { return }
        guard ChatModels.compatible(provider, model) else {
            runner.errorText = "This model uses a specialized API. Choose a chat model."
            showModelPopover = true
            return
        }
        if provider == "gguf" { runner.localModel = chatFiles[model] ?? "" }
        // A direct Send click is the explicit consent for ordinary typed text
        // to the displayed account. Bind the same key fingerprint used by the
        // existing transport; never grant consent from a background request.
        if remote.contains(provider) {
            guard let account = ProviderAccount(provider, slot: runner.slot),
                  let approval = Runner.CloudConsent(account) else {
                runner.errorText = "Save a key for this account or unlock Keychain first."
                return
            }
            consent = approval
        }
        let currentRepoRoots = repoStore.repositories(project: project, session: session).map(\.root)
        let repoNeedsCloudReview = remote.contains(provider) && !currentRepoRoots.isEmpty &&
            !repoStore.isCloudAuthorized(project: project, session: session, provider: provider, slot: runner.slot.rawValue, roots: currentRepoRoots)
        if repoNeedsCloudReview || Self.needsSendReview(cloud: remote.contains(provider), textAttachment: runner.attachment != nil || projectExcerpt != nil,
                                media: !runner.stagedImages.isEmpty, history: mode == .history, agent: agentMode) {
            reviewedSend = captureReviewedSend()
            confirmAttachment = true
        } else {
            reviewedSend = nil
            sendMessage(nil)
        }
    }
    var fileReview: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Review the exact text to be sent").font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(runner.copies.indices, id: \.self) { i in
                        Button("Remove file \(i + 1)") {
                            runner.removeCopy(i)
                            consent = nil
                            if runner.copies.isEmpty { reviewFiles = false }
                        }
                        Text(verbatim: runner.copies[i]).font(.body.monospaced()).textSelection(.enabled)
                        Divider()
                    }
                }
            }
            Button("Done") { reviewFiles = false }.keyboardShortcut(.defaultAction)
        }.padding(20).frame(width: 560, height: 430)
    }
    func attachText() { _ = chooseAttachments() }
    func chooseImage() {
        guard !runner.active else { return }
        let panel = NSOpenPanel()
        panel.resolvesAliases = false
        panel.allowsMultipleSelection = false
        let pdfAllowed = provider == "anthropic" && runner.modelInfo[model]?.pdf == true
        panel.allowedContentTypes = pdfAllowed ? [.png, .jpeg, .webP, .gif, .pdf] : [.png, .jpeg, .webP, .gif]
        panel.message = pdfAllowed ? "Send the original image or PDF. Use Attach for local OCR or text extraction." :
            "Send the original image. Use Attach for local OCR or PDF text extraction."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        consent = nil
        runner.stageImage(url, document: pdfAllowed && url.pathExtension.lowercased() == "pdf")
    }
    func chooseAttachments() -> Bool {
        guard !runner.active else { return false }
        let panel = NSOpenPanel()
        panel.resolvesAliases = false
        panel.allowsMultipleSelection = true
        panel.message = ""
        guard panel.runModal() == .OK else { return false }
        consent = nil
        if panel.urls.count == 1, let url = panel.urls.first, remote.contains(provider) {
            let ext = url.pathExtension.lowercased()
            let isImage = ["png", "jpg", "jpeg", "webp", "gif"].contains(ext)
            let isPDF = ext == "pdf" && provider == "anthropic" && runner.modelInfo[model]?.pdf == true
            if (isImage && runner.modelInfo[model]?.image == true) || isPDF {
                runner.stageImage(url, document: isPDF)
                return true
            }
        }
        runner.stage(panel.urls)
        return true
    }
    var projectControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(project == "personal" ? "Personal workspace" : "Project: \(project)",
                      systemImage: project == "personal" ? "person.crop.square" : "folder")
                    .font(.subheadline.weight(.medium))
                Spacer()
                Button("Refresh") { runner.run(db + ["projects"]) }
            }
            HStack {
                TextField("Project name", text: $projectEntry)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Project name")
                let trimmed = projectEntry.trimmingCharacters(in: .whitespacesAndNewlines)
                Button("Open") {
                    runner.run(["db", vault, trimmed, "open-project"])
                }.disabled(trimmed.isEmpty || projectEntry.utf8.count > 200 || !runner.projectIDs.contains(trimmed))
                Button("Create") {
                    runner.run(["db", vault, trimmed, "open-project"])
                }.buttonStyle(.borderedProminent).tint(DesignTokens.ink)
                .disabled(trimmed.isEmpty || projectEntry.utf8.count > 200)
            }
            if !runner.projectIDs.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Available projects").font(.caption.weight(.semibold)).foregroundColor(DesignTokens.secondaryText)
                    ForEach(runner.projectIDs, id: \.self) { name in
                        HStack {
                            Image(systemName: name == "personal" ? "person" : "folder")
                                .foregroundColor(DesignTokens.secondaryText)
                            Text(name == "personal" ? "Personal workspace" : name)
                                .font(.body)
                            Spacer()
                            if project == name {
                                Text("Active").font(.caption).foregroundColor(DesignTokens.success)
                            } else {
                                Button("Open") { project = name; projectEntry = "" }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
                .padding(10)
                .obsidianPanel()
            } else {
                Text("No named projects yet. Enter a name above to create one, or stay in your Personal workspace.")
                    .font(.caption).foregroundColor(DesignTokens.secondaryText)
            }
            if !vaultExists { Text("Create an encrypted vault in Settings first.").font(.caption) }
        }
        .disabled(runner.active || !vaultExists)
        .onAppear {
            #if MARS_RUNNER_TEST
            if CommandLine.arguments.contains("--snapshots") || CommandLine.arguments.contains("--ui-refresh-snapshots") { return }
            #endif
            if vaultExists && runner.projectIDs.isEmpty && !runner.active {
                runner.run(db + ["projects"])
            }
        }
    }

    var filesPage: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text("Files").font(DesignTokens.heading)
                Spacer()
                if !runner.copies.isEmpty {
                    Button("Review staged text…") { reviewFiles = true }
                }
                if !runner.stagedImages.isEmpty {
                    Button("Clear staged originals") { runner.clearImages() }.disabled(runner.active)
                }
                Button("Add files…") { attachText() }.disabled(runner.active)
            }
            if runner.uploadedFiles.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "doc.on.doc").font(.title).foregroundColor(DesignTokens.secondaryText)
                    Text("No files yet").font(.headline)
                    Text("Files, screenshots and documents you attach appear here.")
                        .font(.callout).foregroundColor(DesignTokens.secondaryText)
                    Button("Add files…") { attachText() }.buttonStyle(.borderedProminent).disabled(runner.active)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Text("Files added in this workspace session").font(.caption).foregroundColor(DesignTokens.secondaryText)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(runner.uploadedFiles.reversed()) { file in
                            HStack(spacing: 10) {
                                Image(systemName: file.kind == "Image" ? "photo" : "doc")
                                    .foregroundColor(DesignTokens.secondaryText)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(verbatim: file.name).lineLimit(1).truncationMode(.middle).help(file.name)
                                    Text(file.kind).font(.caption).foregroundColor(DesignTokens.secondaryText)
                                }
                                Spacer()
                                Text(ByteCountFormatter.string(fromByteCount: Int64(file.bytes), countStyle: .file))
                                    .font(.caption).foregroundColor(DesignTokens.secondaryText)
                            }.padding(.vertical, 10)
                            Divider()
                        }
                    }
                    .frame(maxWidth: DesignTokens.managementMaxWidth, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if !runner.errorText.isEmpty && !Runner.isVaultFailure(runner.errorText) {
                Text(runner.errorText).font(.callout).foregroundColor(DesignTokens.error)
            }
        }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    var workspacePage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(section).font(DesignTokens.heading)
                let needsStorage = ["Tasks", "Research", "Memory", "Projects"].contains(section)
                if needsStorage && (runner.vaultIssue != nil || !vaultExists) {
                    storageRecovery(runner) { loadConversation() }
                } else {
                    if section == "Projects" { projectControls }
                    else if section == "Memory" {
                        HStack {
                            Label(project == "personal" ? "Scope: Personal workspace" : "Scope: \(project)",
                                  systemImage: project == "personal" ? "person" : "folder")
                                .font(.caption).foregroundColor(DesignTokens.secondaryText)
                            Spacer()
                            Button("Switch project…") { section = "Projects" }.buttonStyle(.link).font(.caption)
                        }
                        .onAppear {
                            #if MARS_RUNNER_TEST
                            if CommandLine.arguments.contains("--snapshots") || CommandLine.arguments.contains("--ui-refresh-snapshots") { return }
                            #endif
                            if vaultExists && !runner.active {
                                runner.run(db + ["memories"])
                            }
                        }
                    } else if needsStorage { projectControls }
                    controls.disabled(runner.active)
                }
                if runner.active {
                    HStack { ProgressView().controlSize(.small); Button("Stop") { runner.stop() }.keyboardShortcut(.cancelAction) }
                }
                if !runner.output.isEmpty && section != "Memory" && !Runner.isVaultFailure(runner.output.trimmingCharacters(in: .whitespacesAndNewlines)) {
                    Text(verbatim: runner.output).font(section == "Code" ? DesignTokens.mono : DesignTokens.prose)
                        .textSelection(.enabled).padding(12).frame(maxWidth: .infinity, alignment: .leading).obsidianPanel(DesignTokens.well)
                }
            }
            .padding(20)
            .frame(maxWidth: 860, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    var settingsPage: some View {
        SettingsView(runner: runner, home: home, initialPage: chatModelsExpanded ? "Models" : "General", embedded: true)
            .onDisappear { chatModelsExpanded = false }
    }
    var inspector: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Inspector").font(.headline)
            LabeledContent("Provider", value: provider)
            LabeledContent("Model", value: model.isEmpty ? "Not set" : model)
            LabeledContent("Section", value: section)
            LabeledContent("Project", value: project)
            LabeledContent("Conversation", value: session)
            LabeledContent("Activity", value: runner.active ? "Working" : "Idle")
            if !runner.usage.isEmpty {
                Text(runner.usage).font(.caption).foregroundColor(.secondary)
            }
            if !runner.contextEstimate.isEmpty {
                Text(runner.contextEstimate).font(.caption).foregroundColor(.secondary)
            }
            Text(runner.stagedImages.isEmpty ? "No images for model input." :
                 "\(runner.stagedImages.count) originals staged for native input.")
                .font(.caption).foregroundColor(.secondary)
            Text(runner.attachment == nil ? "No attachment staged." : "Attachment staged — review before sending.")
                .font(.caption).foregroundColor(.secondary)
            Spacer()
        }
        .padding(12)
        .accessibilityLabel("Inspector")
    }
    var commandNames: [String] {
        let all = sections.map { $0.name } + legacySections + ["New conversation", "Toggle sidebar", "Toggle inspector", "Find conversations", "Choose model", "Focus message", "Compact conversation"]
        return all.filter { commandSearch.isEmpty || $0.localizedCaseInsensitiveContains(commandSearch) }
    }
    func expandSearch() {
        commitWidth(SidebarMetrics.expandWidth)
        DispatchQueue.main.async { searchFocused = true }
    }
    func revealSearch() {
        if compactSplit { showInspector = false }
        collapsed = false
        let current = liveWidth ?? CGFloat(windowWidth > 0 ? windowWidth : storedSidebarWidth)
        if current < 120 { commitWidth(SidebarMetrics.expandWidth) }
        DispatchQueue.main.async { searchFocused = true }
    }
    func performCommand(_ command: String) {
        showPalette = false
        switch command {
        case "New conversation": newSession()
        case "Toggle sidebar": toggleSidebar()
        case "Toggle inspector": toggleInspector()
        case "Compact conversation": compactConversation()
        case "Find conversations": revealSearch()
        case "Choose model", "Focus message":
            section = "Chat"
            DispatchQueue.main.async {
                if command == "Choose model" { showModelPopover = true }
                else { composerFocused = true }
            }
        case "New Chat": newSession()
        default:
            if sections.contains(where: { $0.name == command }) || legacySections.contains(command) { section = command }
        }
    }
    func adjacentConversation(_ offset: Int) {
        guard !runner.active, input.isEmpty, runner.attachment == nil else { return }
        let list = runner.sessions.filter { !$0.archived }
        guard !list.isEmpty else { return }
        let index = list.firstIndex(where: { $0.id == session }) ?? (offset > 0 ? -1 : list.count)
        let next = index + offset
        if list.indices.contains(next) { selectSession(list[next].id) }
    }
    var paletteSessions: [Runner.SessionItem] {
        guard input.isEmpty && runner.attachment == nil else { return [] }
        return Array(runner.sessions.lazy.filter { item in
            !item.archived && (commandSearch.isEmpty || item.title.localizedCaseInsensitiveContains(commandSearch))
        }.prefix(12))
    }
    func runPalette(_ index: Int) {
        let names = commandNames
        if names.indices.contains(index) { performCommand(names[index]); return }
        let sessions = paletteSessions
        if sessions.indices.contains(index - names.count) {
            showPalette = false
            selectSession(sessions[index - names.count].id)
        }
    }
    func paletteRow(_ title: String, icon: String, index: Int) -> some View {
        Button { runPalette(index) } label: {
            Label(title, systemImage: icon).lineLimit(1).padding(.horizontal, 8)
                .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
                .background(index == paletteIndex ? DesignTokens.selected : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).id(index)
    }
    var palette: some View {
        let names = commandNames
        let sessions = paletteSessions
        let total = names.count + sessions.count
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "magnifyingglass")
                TextField("Search commands and current project titles", text: $commandSearch)
                    .textFieldStyle(.plain).focused($commandFocused)
                    .onSubmit { runPalette(paletteIndex) }
                Button("Close") { showPalette = false }.keyboardShortcut(.cancelAction)
            }.frame(height: 36)
            Divider()
            if total == 0 { Text("No matching commands or conversations").foregroundColor(.secondary) }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(names.indices, id: \.self) { i in
                            paletteRow(names[i], icon: sections.first(where: { $0.name == names[i] })?.symbol ?? "command", index: i)
                        }
                        if !sessions.isEmpty { Text("Conversations · " + project).font(.headline).padding(8) }
                        ForEach(sessions.indices, id: \.self) { i in
                            paletteRow(sessions[i].title, icon: "bubble.left", index: names.count + i)
                        }
                    }
                }.onChange(of: paletteIndex) { proxy.scrollTo($0) }
            }
            Divider()
            Text("↑ ↓ Navigate    ↩ Open    Esc Close").font(DesignTokens.mono).foregroundColor(DesignTokens.secondaryText)
        }
        .padding(16).frame(width: 600, height: 390).background(DesignTokens.sidebar)
        .onMoveCommand { direction in
            if direction == .down { paletteIndex = min(max(0, total - 1), paletteIndex + 1) }
            if direction == .up { paletteIndex = max(0, paletteIndex - 1) }
        }
        .onChange(of: commandSearch) { _ in paletteIndex = 0 }
        .onAppear { commandSearch = ""; paletteIndex = 0; commandFocused = true }
    }
    var shortcutButtons: some View {
        Group {
            Group {
                Button("") { adjacentConversation(-1) }.keyboardShortcut(.upArrow, modifiers: .option)
                Button("") { adjacentConversation(1) }.keyboardShortcut(.downArrow, modifiers: .option)
                Button("") { if section == "Marsian" { showMarsianModels = true } else { performCommand("Choose model") } }.keyboardShortcut("m", modifiers: [.command, .shift])
                Button("") { if section == "Marsian" { newMarsian() } else { newSession() } }.keyboardShortcut("n", modifiers: .command)
                Button("") { toggleSidebar() }.keyboardShortcut("/", modifiers: .command)
                Button("") { toggleInspector() }.keyboardShortcut("\\", modifiers: .command)
            }
            Button("") { if section == "Marsian" { showMarsianCommands = true } else { showPalette = true } }.keyboardShortcut("k", modifiers: .command)
            Button("") { section = "Chat" }.keyboardShortcut("1", modifiers: .command)
            Button("") { section = "Code" }.keyboardShortcut("2", modifiers: .command)
            Button("") { section = "Research" }.keyboardShortcut("3", modifiers: .command)
            Button("") { section = "Tasks" }.keyboardShortcut("4", modifiers: .command)
            Button("") { toggleSidebar() }.keyboardShortcut("s", modifiers: [.command, .option])
            Button("") { toggleInspector() }.keyboardShortcut("i", modifiers: [.command, .option])
            Button("") { revealSearch() }.keyboardShortcut("f", modifiers: .command)
            Button("") { revealSearch() }.keyboardShortcut("f", modifiers: [.command, .shift])
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
    }
    func sessionRemoved(_ notice: Notification) {
        guard let removed = notice.object as? [String], removed.count == 3,
              removed[0] == vault, removed[1] == project else { return }
        runner.matches = nil
        runner.sessions.removeAll { $0.id == removed[2] }
        if session == removed[2] {
            didAutoSelect = true
            runner.resetScope()
            queuedPrompt = nil
            reloadScope = runner.active
            session = "chat-" + UUID().uuidString.lowercased()
        } else if runner.active {
            pendingSessions = true
        } else {
            loadSessions()
        }
    }
    func newSession() {
        guard !runner.active else { return }
        didAutoSelect = true
        runner.matches = nil
        chooseDefaultChat()
        session = "chat-" + UUID().uuidString.lowercased()
        input = ""
        runner.output = ""
        runner.timeline = []
        section = "Chat"
    }
    func selectSession(_ id: String) {
        guard !runner.active else { return }
        didAutoSelect = true
        if session == id && section == "Chat" { loadConversation(); return }
        session = id
        section = "Chat"
        runner.timeline = []
    }
    @ViewState var queuedPrompt: String?
    @ViewState var reloadScope = false
    @ViewState var pendingSessions = false
    @ViewState var pendingDraft = false
    @ViewState var pendingTimeline = false
    @ViewState var didAutoSelect = false
    func loadConversation() {
        guard vaultExists, runner.vaultIssue == nil else { return }
        // A load requested while a helper is running must not be dropped:
        // drain it on the next run completion instead.
        guard !runner.active else { pendingTimeline = true; return }
        pendingSessions = true
        loadTimeline()
    }
    func loadSessions() {
        guard vaultExists, runner.vaultIssue == nil, !runner.active else { return }
        runner.run(db + ["sidebar"])
    }
    func loadTimeline() {
        guard vaultExists, !runner.active else { return }
        runner.run(db + ["timeline", session, String(Int64.max)])
    }
    func checkDraft() {
        guard vaultExists, !runner.active else { return }
        runner.run(db + ["draft-state", session])
    }
    func runSearch() {
        let term = searchTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !runner.active, !term.isEmpty, vaultExists else { return }
        runner.run(db + ["find", term])
        if section != "Chat" { section = "Chat" }
    }
    var splitMotion: Animation? { reduceMotion ? nil : .timingCurve(0.2, 0, 0, 1, duration: 0.18) }
    func toggleSidebar() {
        withAnimation(splitMotion) {
            collapsed.toggle()
            if !collapsed && compactSplit { showInspector = false }
        }
    }
    func toggleInspector() {
        withAnimation(splitMotion) {
            showInspector.toggle()
            if showInspector && compactSplit { collapsed = true }
        }
    }
    func sendMessage(_ approved: String?) {
        guard !runner.active, canSend, local.contains(provider) || remote.contains(provider) else { return }
        guard !remote.contains(provider) || consent != nil else {
            runner.errorText = "Review the selected account and send again."
            return
        }
        let entry = ModelRoute.entry(provider, model, runner.slot)
        var entries = recentModels.split(separator: ",").map(String.init)
        entries.removeAll { old in
            guard let selected = ModelRoute.selection(old) else { return false }
            return ModelRoute.entry(selected.route, selected.model, selected.slot) == entry
        }
        if !model.contains(",") { entries.insert(entry, at: 0) }

        var dispatchProvider = provider
        var dispatchModel = model
        if provider == "gguf", let ggufPath = chatFiles[model] {
            runner.localModel = ggufPath
            let srv = LocalInferenceManager.shared
            if !agentMode, srv.state == .ready, !srv.activeRoute.isEmpty, srv.activeModelPath == ggufPath {
                dispatchProvider = srv.activeRoute
                dispatchModel = srv.activeModelName.isEmpty ? model : srv.activeModelName
            } else if srv.state == .stopped || srv.activeModelPath != ggufPath {
                srv.warmGGUF(id: model, path: ggufPath)
            }
        }

        runner.attachedRepoRoots = repoStore.repositories(project: project, session: session).map(\.root)
        let args = agentMode ? ["agent", db[1], project, session, dispatchProvider, dispatchModel,
                                useInstructions ? "start-guided" : "start", agentFolder, agentLimits()] :
            (mode == .temporary ? ["ask", dispatchProvider, dispatchModel] :
            ["chat", db[1], project, session, dispatchProvider, dispatchModel] + (mode == .history ? ["--history"] : []))
        runner.sendChat(args, prompt: projectPrompt, cloud: remote.contains(dispatchProvider) ? dispatchProvider : nil, approved: approved, consent: consent, images: agentMode ? [] : runner.stagedImages)
        consent = nil
        // The message is on its way; clear the composer so the next prompt
        // starts empty (a rejected send leaves the text intact).
        if runner.active {
            projectExcerpt = nil
            ModelRoute.remember(provider, model, slot: runner.slot)
            if rememberModels { recentModels = entries.prefix(8).joined(separator: ",") }
            input = ""
        }
        if mode == .history && runner.active { mode = .prompt }
    }
    func exportSession(_ target: String, removing: Bool) {
        let selection = ["db", vault, project, removing ? "remove-session" : "export", target]
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Mars-chat.mars"
        panel.message = removing ?
            "Choose a new recovery file. The conversation will be removed only after verification." :
            "Save committed messages in a new encrypted file. Your original Keychain entry is required to restore."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        runner.run(selection + [url.path])
    }
    @ViewBuilder var catalogControls: some View {
        HStack {
            Button("Scan local folder…") { runner.chooseModelFolder() }
            if let catalog = runner.catalog {
                #if arch(arm64)
                if !catalog.mlx.isEmpty {
                    Menu("MLX candidates") {
                        ForEach(catalog.mlx, id: \.self) { path in
                            Button(path) { mlxFolder = path }
                        }
                    }
                }
                #endif
                if !catalog.models.isEmpty {
                    Menu("Found models") {
                        ForEach(catalog.models, id: \.self) { path in
                            Button(path) {
                                runner.localModel = path
                                runner.run(["gguf-plan", path, String(ProcessInfo.processInfo.physicalMemory)])
                            }
                        }
                    }
                }
                if !catalog.tools.isEmpty {
                    Menu("Found tools") {
                        ForEach(catalog.tools, id: \.self) { path in
                            Button(path) { localExecutable = path }
                        }
                    }
                }
                Button("Clear list") { runner.catalog = nil }
            }
        }
    }

    func chooseLocal(engine: Bool) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = !engine
        panel.message = engine ? "Choose a trusted llama-cli or llama-completion executable" :
            "Choose one GGUF or 2–8 quantizations of the same trusted model. Mars prioritizes context, then precision."
        panel.directoryURL = engine ? nil : home
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let path = url.resolvingSymlinksInPath()
        if engine {
            guard ["llama-cli", "llama-completion"].contains(path.lastPathComponent), FileManager.default.isExecutableFile(atPath: path.path) else {
                runner.output = "Choose an executable named llama-cli or llama-completion."
                return
            }
            localExecutable = path.path
        } else {
            let files = panel.urls.map { $0.resolvingSymlinksInPath() }
            guard files.count <= 8, files.allSatisfy({ $0.pathExtension.lowercased() == "gguf" }) else {
                runner.output = "Choose a GGUF model."
                return
            }
            if files.count > 1 {
                runner.run(["gguf-select", String(ProcessInfo.processInfo.physicalMemory)] + files.map { $0.path })
                return
            }
            runner.localModel = path.path
        }
        runner.output = ""
    }
    @ViewBuilder var localControls: some View {
        let memory = String(ProcessInfo.processInfo.physicalMemory)
        Text("Bonsai PTQ1_0 requires a compatible llama-completion build, CPU mode and a prompt of at most 432 UTF-8 bytes.").font(.caption)
        Text("Temporary text completion. Only run a trusted llama-cli or llama-completion. It runs with your account permissions. No history or cloud fallback.")
            .font(.callout)
        catalogControls
        #if arch(arm64)
        if !mlxFolder.isEmpty {
            VStack(alignment: .leading) {
                Text("Apple MLX · offline · 2,048 tokens including 256 reserved for output").font(.callout)
                Text(mlxFolder).lineLimit(1).truncationMode(.middle)
                TextField("Trusted Python environment with mlx-lm", text: $mlxPython)
                HStack {
                    Button("Run MLX once…") { confirmMLX = true }
                        .disabled(runner.active || input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                                  input.utf8.count > 32768 || !FileManager.default.isExecutableFile(atPath: mlxPython))
                        .confirmationDialog("Run this trusted MLX runtime and model with your account permissions?",
                                            isPresented: $confirmMLX, titleVisibility: .visible) {
                            Button("Run once") { runner.run(["mlx-stdin", mlxPython, mlxFolder], input: input) }
                        } message: { Text(mlxPython + "\n" + mlxFolder) }
                    Button("Clear MLX selection") { mlxFolder = "" }
                }
            }.padding(8).obsidianPanel(DesignTokens.well)
        }
        #endif
        HStack {
            Button("Choose llama.cpp executable…") { chooseLocal(engine: true) }
            Text(localExecutable).lineLimit(1).truncationMode(.middle)
        }
        HStack {
            Button("Choose GGUF…") { chooseLocal(engine: false) }
            Text(runner.localModel).lineLimit(1).truncationMode(.middle)
        }
        HStack {
            Button("Estimate memory") { runner.run(["gguf-plan", runner.localModel, memory]) }
                .disabled(runner.localModel.isEmpty)
            #if arch(arm64)
            Toggle("Request Metal offload", isOn: $requestMetal)
            #endif
            Spacer()
            Button("Run locally…") { confirmLocal = true }
                .disabled(localExecutable.isEmpty || runner.localModel.isEmpty ||
                          input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || input.utf8.count > 262144)
                .confirmationDialog("Run this executable with the current prompt?", isPresented: $confirmLocal, titleVisibility: .visible) {
                    Button("Run once") {
                        runner.run(["gguf-stdin", localExecutable, runner.localModel, memory, requestMetal ? "metal" : "cpu"], input: input)
                    }
                } message: { Text(localExecutable + "\n" + runner.localModel) }
        }
    }
    @ViewBuilder var controls: some View {
        if let hint = ["Local":"Prompt for local inference", "Tasks":"Task description", "Memory":"What to remember", "Research":"Document text to store", "Downloads":"Direct HTTPS link to a GGUF file"][section] {
            Text(hint).font(.headline)
            TextEditor(text: $input).accessibilityLabel(hint).font(DesignTokens.prose)
                .scrollContentBackground(.hidden).frame(height: 100).padding(8).obsidianPanel(DesignTokens.well)
        }
        switch section {
        case "Local":
            localControls
        case "Chat":
            EmptyView()
        case "Memory":
            TextField("Memory label (e.g. Response style)", text: $field)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Memory label")
            HStack {
                Button("Refresh") { runner.run(db + ["memories"]) }
                Button("Save memory") { runner.run(db + ["remember",field], input: input) }
                    .buttonStyle(.borderedProminent).tint(DesignTokens.ink)
                    .disabled(field.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Delete…", role: .destructive) { confirmForget = true }.disabled(field.isEmpty)
                    .confirmationDialog("Delete this memory from \(project == "personal" ? "your Personal workspace" : project)?", isPresented: $confirmForget) {
                        Button("Delete memory", role: .destructive) { runner.run(db + ["forget",field]) }
                    }
            }
            if runner.preferences.isEmpty {
                Text("No saved memories yet. Mars can learn durable preferences from your chats, or you can add one above.")
                    .font(.callout).foregroundColor(DesignTokens.secondaryText)
                    .padding(.top, 6)
            } else {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(runner.preferences) { preference in
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: preference.id).font(.headline)
                                Text(verbatim: preference.value).lineLimit(6).textSelection(.enabled)
                                Text(verbatim: preference.source).font(DesignTokens.mono).foregroundColor(DesignTokens.secondaryText)
                            }
                            Spacer()
                            Button("Edit") { field = preference.id; input = preference.value }
                                .disabled(!input.isEmpty && input != preference.value)
                        }.padding(12).obsidianPanel()
                    }
                }
            }
        case "Research":
            TextField("Document title or search term", text: $field)
            HStack {
                Button("Store text") { runner.run(db + ["import",field], input: input) }
                    .disabled(field.isEmpty || input.isEmpty)
                Button("Find excerpts") { runner.run(db + ["cite",field]) }
            }
        case "Tasks":
            Text("Manual review queue. The due date sets eligibility for a claim. Tasks never run automatically.").font(.callout)
            Toggle("Schedule for later", isOn: $taskScheduled)
            if taskScheduled {
                DatePicker("Eligible after", selection: $taskDate, displayedComponents: [.date, .hourAndMinute])
            }
            TextField("Optional prerequisite task number", text: $taskDependency)
            Text("A prerequisite must finish successfully first. A manual review expires after five minutes.").font(.callout)
            Picker("Priority", selection: $taskPriority) {
                Text("Low").tag(-1)
                Text("Normal").tag(0)
                Text("High").tag(1)
            }.pickerStyle(.segmented)
            HStack {
                Button("Queue for review") {
                    let start = taskScheduled ? Int64(taskDate.timeIntervalSince1970) : 0
                    runner.run(db + ["schedule",String(start),String(taskPriority),taskDependency.isEmpty ? "-" : taskDependency],input: input)
                }
                    .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                              (!taskDependency.isEmpty && (Int64(taskDependency) ?? 0) <= 0))
                Button("Expire stale reviews") { runner.run(db + ["reap"]) }
                Button("Recent tasks") { runner.run(db + ["tasks"]) }
            }
            ForEach(runner.tasks) { task in
                HStack {
                    Text("#\(task.id) · \(task.label)").font(.caption)
                    Text(verbatim: task.excerpt).lineLimit(3)
                    Spacer()
                    Menu("Review") {
                        Button("Events") { runner.run(db + ["events", String(task.id)]) }
                        if task.label == "waiting" {
                            Button("Begin manual review") { runner.run(db + ["manual-review",String(task.id)]) }
                        } else if task.label == "running" {
                            Button("Mark reviewed") { runner.run(db + ["finish",String(task.id),"done"], input: "Reviewed manually") }
                            Button("Mark failed") { runner.run(db + ["finish",String(task.id),"failed"], input: "Failed manual review") }
                        }
                    }.fixedSize()
                    if task.label == "waiting" || task.label == "running" {
                        Button("Cancel…") { cancelTask = task.id }
                    }
                }
                .confirmationDialog("Cancel task #\(task.id)?", isPresented: Binding(
                    get: { cancelTask == task.id }, set: { if !$0 { cancelTask = nil } })) {
                    Button("Cancel task", role: .destructive) {
                        runner.run(db + ["finish", String(task.id), "cancelled"], input: "User cancelled")
                    }
                }
            }
        case "Code":
            Text("Review a UTF-8 file up to 64 KiB. Edits are temporary until you save a separate copy. Links and hidden files are refused.").font(.caption)
            Button("Choose project directory") {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true
                panel.canChooseFiles = false
                panel.resolvesAliases = false
                if panel.runModal() == .OK {
                    runner.codePreview = nil
                    folder = panel.url?.path ?? ""
                    field = ""
                    runner.output = ""
                }
            }
            Text(folder.isEmpty ? "Select a directory to enable file review." : folder).textSelection(.enabled)
            TextField("Relative file path", text: $field).onChange(of: field) { _ in if !runner.active { runner.codePreview = nil } }
            HStack {
                Button("Choose file…") {
                    let panel = NSOpenPanel()
                    panel.resolvesAliases = false
                    panel.directoryURL = URL(fileURLWithPath: folder)
                    guard panel.runModal() == .OK, let selected = panel.url else { return }
                    let prefix = folder.hasSuffix("/") ? folder : folder + "/"
                    guard selected.path.hasPrefix(prefix) else {
                        runner.output = "Choose a file inside the selected workspace."
                        return
                    }
                    let relative = String(selected.path.dropFirst(prefix.count))
                    field = relative
                    runner.run(["preview",folder,relative])
                }
                Button("Read file") { runner.run(["preview",folder,field]) }.disabled(field.isEmpty)
            }.disabled(folder.isEmpty)
            if let source = runner.codePreview {
                CodeReview(name: field, source: source).id(field)
            }
        case "Downloads":
            Text("Paste a direct HTTPS GGUF link above. Redirects are refused. The file is verified before use.")
            TextField("Expected SHA-256", text: $digest)
            TextField("Exact bytes", text: $bytes)
            Button("Download and verify") { runner.run(["download",home.path,digest,bytes],input: input) }
                .disabled(!input.hasPrefix("https://") || digest.utf8.count != 64 || !digest.allSatisfy { $0.isHexDigit } || (UInt64(bytes) ?? 0) == 0)
        default: EmptyView()
        }
    }
}
