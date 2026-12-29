import AppKit
import Darwin
import Foundation
import SwiftUI
import Security
import LocalAuthentication
import Network
import CryptoKit
import UniformTypeIdentifiers

extension Workspace {
    // MARK: - Marsian

    var marsianDB: [String] { ["db", vault, "marsian"] }

    func loadMarsian() {
        guard vaultExists, assistant.vaultIssue == nil, !assistant.active else { return }
        marsianMemoriesPending = true
        assistant.run(marsianDB + ["timeline", "marsian-main", String(Int64.max)])
    }

    func marsianRoute() -> (route: String, model: String, slot: ProviderAccount.Slot) {
        let preference = agentMode && !marsianCoding.isEmpty ? marsianCoding : marsianEveryday
        if !preference.isEmpty, let selected = ModelRoute.selection(preference) {
            return selected
        }
        return (provider, model, runner.slot)
    }

    func sendMarsian() {
        guard !assistant.active, vaultExists, assistant.vaultIssue == nil,
              !marsianInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let (route, mid, slot) = marsianRoute()
        guard ModelRoute.validModel(mid), local.contains(route) || remote.contains(route) else {
            assistant.errorText = "Choose a model in Chat, or set a Marsian model preference in Marsian controls."
            return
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
        if agentMode {
            if remote.contains(route) { assistant.restoreModels(route) }
            else {
                assistant.clearCatalog()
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
            guard !agentFolder.isEmpty else {
                marsianReload = false
                assistant.errorText = "Choose an agent workspace folder in Chat agent settings first."
                return
            }
            assistant.sendChat(["agent", vault, "marsian", "marsian-main", route, mid,
                                useInstructions ? "start-guided" : "start", agentFolder, agentLimits(marsian: true)],
                               prompt: marsianInput, cloud: remote.contains(route) ? route : nil,
                               approved: nil, consent: consent, images: [])
        } else {
            let prefix = marsianInstructions.isEmpty ? "" : marsianInstructions + "\n\n"
            assistant.sendChat(["chat", vault, "marsian", "marsian-main", route, mid,
                                "--marsian-prefix", String(prefix.utf8.count)],
                               prompt: prefix + marsianInput, cloud: remote.contains(route) ? route : nil,
                               approved: nil, consent: consent, images: [])
        }
        if assistant.active { marsianInput = "" }
    }

    private func marsianDecision(_ operation: String, call: String? = nil) {
        guard let report = assistant.agent, !assistant.active else { return }
        let request = ["agent", vault, "marsian", "marsian-main", report.provider, report.model,
                       operation, report.run] + (call.map { [$0] } ?? [])
        if operation == "cancel" { assistant.run(request); return }
        let route = marsianRoute()
        guard report.workspace == agentFolder, report.provider == route.route,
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
        HStack(alignment: .bottom, spacing: 10) {
            ComposerTextEditor(text: $marsianInput, focused: $marsianFocused,
                               canSend: vaultExists && !assistant.active && !marsianInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                               onSubmit: { sendMarsian() })
                .frame(height: 54).accessibilityLabel("Message Marsian")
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
                        .background(DesignTokens.ink, in: Circle())
                }.buttonStyle(.plain)
                .disabled(!vaultExists || assistant.active || marsianInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityLabel("Send to Marsian").help("Send message (Return) · Shift+Return for a new line")
            }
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
                Menu {
                    Button("Controls, memory and tasks…") { showMarsianControls = true }
                    Button("Permissions…") { showMarsianPermissions = true }
                    Button("Load latest agent run") {
                        let current = marsianRoute()
                        assistant.run(["agent", vault, "marsian", "marsian-main", current.route, current.model, "latest"])
                    }.disabled(assistant.active)
                    Toggle("Agent mode", isOn: $agentMode)
                } label: { Image(systemName: "slider.horizontal.3") }
                .menuStyle(.borderlessButton).help("Marsian controls").accessibilityLabel("Marsian controls")
            } trailing: {
                if !assistant.usage.isEmpty {
                    Text(assistant.usage).font(.system(.subheadline)).foregroundColor(DesignTokens.mutedText)
                }
                Button { toggleInspector() } label: { Image(systemName: "sidebar.right") }
                    .buttonStyle(.plain).help("Inspector").accessibilityLabel("Toggle inspector")
            }
            marsianApprovals
            if assistant.timeline.isEmpty && !assistant.active && assistant.output.isEmpty {
                VStack(spacing: 12) {
                    Spacer(minLength: 8)
                    Text("Marsian").font(.system(.largeTitle, weight: .medium))
                        .tracking(-0.8).foregroundStyle(Color.primary.opacity(0.85))
                    Spacer(minLength: 8)
                    if !vaultExists {
                        Text("Marsian needs encrypted storage for conversations and instructions.").font(.callout)
                        Button("Open Settings") { section = "Settings" }
                    } else if !ModelRoute.validModel(marsianRoute().model) {
                        Button("Choose a model in Chat") { section = "Chat"; showModelPopover = true }
                    }
                    marsianComposer.padding(.bottom, 12)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14 * theme.spacing) {
                        ForEach(assistant.timeline) { message in messageView(message) }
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
            if !assistant.errorText.isEmpty && !Runner.isVaultFailure(assistant.errorText) {
                HStack(spacing: 8) {
                    Text(assistant.errorText).font(.callout).foregroundColor(DesignTokens.error).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button { assistant.errorText = "" } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).accessibilityLabel("Dismiss error")
                }.padding(10)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                .frame(maxWidth: DesignTokens.composerWidth)
            }
        }
        .onAppear { if assistant.timeline.isEmpty { loadMarsian() } }
        .onChange(of: assistant.runSerial) { _ in
            if let instructions = assistant.preferences.first(where: { $0.id == "instructions" }) {
                marsianInstructions = instructions.value
            }
            guard !assistant.active else { return }
            if assistant.vaultIssue != nil { marsianMemoriesPending = false; marsianReload = false; return }
            if marsianMemoriesPending {
                marsianMemoriesPending = false
                assistant.run(marsianDB + ["memories"])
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
                Toggle("Agent mode (permission-controlled tools)", isOn: $agentMode)
                if !agentFolder.isEmpty { Text(agentFolder).font(.caption).textSelection(.enabled).lineLimit(1) }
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
