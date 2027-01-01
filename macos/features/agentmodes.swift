import Foundation
import SwiftUI

/// Four-tier agent permission policy matching `src/exec/guard.rs`.
enum AgentPermissionMode: String, CaseIterable {
    case supervised = "supervised"
    case autoEdits = "auto-edits"
    case auto = "auto"
    case fullAccess = "full-access"

    var label: String {
        switch self {
        case .supervised: return "Supervised"
        case .autoEdits: return "Auto-accept edits"
        case .auto: return "Auto"
        case .fullAccess: return "Full access"
        }
    }

    var symbol: String {
        switch self {
        case .supervised: return "lock"
        case .autoEdits: return "pencil.line"
        case .auto: return "checkmark.shield"
        case .fullAccess: return "shield.slash"
        }
    }

    var summary: String {
        switch self {
        case .supervised: return "Approve every file edit and command."
        case .autoEdits: return "Auto-approve workspace edits; ask before commands."
        case .auto: return "Auto-approve safe workspace commands; ask on network or risky ops."
        case .fullAccess: return "Auto-approve non-hardline actions (hardline destructive commands remain blocked)."
        }
    }
}

struct CheckpointsAndWorktreesSheet: View {
    @ObservedObject var runner: Runner
    let workspace: String
    var onSelectWorktree: ((String) -> Void)?
    @Environment(\.dismiss) private var dismiss
    @AppStorage("mars.agent.permissionMode") private var permMode = AgentPermissionMode.supervised.rawValue
    @ViewState private var tab = 0
    @ViewState private var label = ""
    @ViewState private var checkpointId = ""
    @ViewState private var newBranch = ""
    @ViewState private var commandToTest = ""
    @ViewState private var status = ""

    private var stateDir: String {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("MarsDevelopment", isDirectory: true).path ?? "/tmp"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Checkpoints, Worktrees & Permissions").font(.title3.weight(.semibold))
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Picker("Section", selection: $tab) {
                Text("Checkpoints").tag(0)
                Text("Git Worktrees").tag(1)
                Text("Permission Mode").tag(2)
            }.pickerStyle(.segmented)

            if tab == 0 {
                Text("Shadow-Git checkpoints snapshot your working tree without touching your real .git/index.")
                    .font(.caption).foregroundColor(.secondary)
                HStack {
                    TextField("Checkpoint label", text: $label).textFieldStyle(.roundedBorder)
                    Button("Capture") {
                        let name = label.trimmingCharacters(in: .whitespacesAndNewlines)
                        runner.run(["checkpoint-capture", stateDir, workspace, name.isEmpty ? "Manual snapshot" : name])
                        label = ""
                        status = "Capturing shadow checkpoint…"
                    }.buttonStyle(.borderedProminent).disabled(workspace.isEmpty || runner.active)
                    Button("List") {
                        runner.run(["checkpoint-list", stateDir, workspace])
                        status = "Loading checkpoints…"
                    }.disabled(workspace.isEmpty || runner.active)
                }
                HStack {
                    TextField("Checkpoint SHA to diff or restore", text: $checkpointId).textFieldStyle(.roundedBorder)
                    Button("Diff") {
                        runner.run(["checkpoint-diff", stateDir, workspace, checkpointId])
                    }.disabled(checkpointId.isEmpty || runner.active)
                    Button("Restore", role: .destructive) {
                        runner.run(["checkpoint-restore", stateDir, workspace, checkpointId])
                        status = "Restoring checkpoint (saving safety snapshot first)…"
                    }.disabled(checkpointId.isEmpty || runner.active)
                }
            } else if tab == 1 {
                Text("Create isolated Git worktrees for parallel Marsian coding sessions.")
                    .font(.caption).foregroundColor(.secondary)
                HStack {
                    TextField("New branch name (e.g. feat/auth)", text: $newBranch).textFieldStyle(.roundedBorder)
                    Button("Create worktree") {
                        let dest = stateDir + "/worktrees"
                        runner.run(["worktree-create", workspace, dest, newBranch])
                        status = "Creating worktree \(newBranch)…"
                        newBranch = ""
                    }.buttonStyle(.borderedProminent).disabled(workspace.isEmpty || newBranch.isEmpty || runner.active)
                    Button("List") {
                        runner.run(["worktree-list", workspace])
                    }.disabled(workspace.isEmpty || runner.active)
                }
            } else {
                Picker("Agent mode", selection: $permMode) {
                    ForEach(AgentPermissionMode.allCases, id: \.rawValue) { m in
                        Label(m.label, systemImage: m.symbol).tag(m.rawValue)
                    }
                }.pickerStyle(.radioGroup)
                if let current = AgentPermissionMode(rawValue: permMode) {
                    Text(current.summary).font(.caption).foregroundColor(.secondary)
                }
                Divider()
                HStack {
                    TextField("Test shell command against safety guard…", text: $commandToTest).textFieldStyle(.roundedBorder)
                    Button("Assess") {
                        runner.run(["exec-assess", permMode], input: commandToTest)
                    }.disabled(commandToTest.isEmpty || runner.active)
                }
            }

            if !status.isEmpty { Text(status).font(.caption).foregroundColor(.secondary) }
            if !runner.output.isEmpty {
                ScrollView {
                    Text(verbatim: runner.output).font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: 170)
            }
        }
        .padding(20)
        .frame(width: 580)
    }
}
