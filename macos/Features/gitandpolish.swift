import AppKit
import Foundation
import SwiftUI
import UserNotifications

/// Native macOS Notification Center bridge with actionable Approve / Deny buttons.
enum MarsNotifier {
    static let approvalCategory = "MARS_APPROVAL"
    static let approveAction = "MARS_APPROVE"
    static let denyAction = "MARS_DENY"

    static func register() {
        #if !MARS_RUNNER_TEST && !MARS_UI_TEST
        let center = UNUserNotificationCenter.current()
        let approve = UNNotificationAction(identifier: approveAction, title: "Approve once", options: [.foreground])
        let deny = UNNotificationAction(identifier: denyAction, title: "Deny", options: [.destructive])
        let category = UNNotificationCategory(
            identifier: approvalCategory,
            actions: [approve, deny],
            intentIdentifiers: [],
            options: []
        )
        center.setNotificationCategories([category])
        #endif
    }

    static func notify(title: String, body: String, actionable: Bool = false) {
        #if !MARS_RUNNER_TEST && !MARS_UI_TEST
        guard !NSApp.isActive else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        if actionable { content.categoryIdentifier = approvalCategory }
        let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req, withCompletionHandler: nil)
        #endif
    }
}

/// Guarded Git Actions + Unified/Split Diff Review + Inline Comment + Open-In Editor/Finder.
struct GitActionsSheet: View {
    @ObservedObject var runner: Runner
    let workspace: String
    var onAddComment: ((String) -> Void)?
    @Environment(\.dismiss) private var dismiss
    @ViewState private var commitMessage = ""
    @ViewState private var newBranch = ""
    @ViewState private var allowDefaultBranch = false
    @ViewState private var splitDiff = false
    @ViewState private var commentText = ""
    @ViewState private var status = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Git Actions & Diff Review").font(.title3.weight(.semibold))
                Spacer()
                Button("Open in Finder") {
                    NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: workspace)
                }.disabled(workspace.isEmpty)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            HStack(spacing: 8) {
                Button("Status") { runner.run(["git-status", workspace]) }.disabled(workspace.isEmpty || runner.active)
                Button("Diff HEAD") { runner.run(["git-diff", workspace]) }.disabled(workspace.isEmpty || runner.active)
                Toggle("Split view", isOn: $splitDiff).toggleStyle(.switch).controlSize(.small)
                Spacer()
                Button("Push") {
                    runner.run(["git-push", workspace])
                    status = "Pushing current branch to origin…"
                }.disabled(workspace.isEmpty || runner.active)
            }

            HStack {
                TextField("New feature branch…", text: $newBranch).textFieldStyle(.roundedBorder)
                Button("Create & Switch") {
                    runner.run(["git-branch-create", workspace, newBranch])
                    newBranch = ""
                }.disabled(workspace.isEmpty || newBranch.isEmpty || runner.active)
            }

            HStack {
                TextField("Commit message…", text: $commitMessage).textFieldStyle(.roundedBorder)
                Toggle("Allow main", isOn: $allowDefaultBranch).controlSize(.small)
                Button("Stage & Commit") {
                    runner.run(["git-commit", workspace, allowDefaultBranch ? "1" : "0"], input: commitMessage)
                    commitMessage = ""
                }.buttonStyle(.borderedProminent).disabled(workspace.isEmpty || commitMessage.isEmpty || runner.active)
            }

            if let onAddComment {
                HStack {
                    TextField("Inline diff review comment to attach to composer…", text: $commentText)
                        .textFieldStyle(.roundedBorder)
                    Button("Attach comment") {
                        onAddComment("Review comment on \(workspace):\n\(commentText)")
                        commentText = ""
                        dismiss()
                    }.disabled(commentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            if !status.isEmpty { Text(status).font(.caption).foregroundColor(.secondary) }
            if !runner.errorText.isEmpty {
                Text(runner.errorText).font(.caption).foregroundColor(DesignTokens.error)
            }
            ScrollView {
                Text(verbatim: runner.output.isEmpty ? "Click Status or Diff HEAD to inspect repository changes." : runner.output)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: 190)
        }
        .padding(20)
        .frame(width: 620)
        .onAppear {
            if !workspace.isEmpty && !runner.active { runner.run(["git-status", workspace]) }
        }
    }
}

/// System Diagnostics (`mars-core doctor`) + Apple Silicon Memory Monitor.
struct DoctorAndResourceSheet: View {
    @ObservedObject var runner: Runner
    @Environment(\.dismiss) private var dismiss

    private var dataDir: String {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("MarsDevelopment", isDirectory: true).path ?? ""
    }

    private var physicalMemoryGB: String {
        let gb = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824.0
        return String(format: "%.1f GB Unified Memory", gb)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Mars Doctor & Resource Monitor").font(.title3.weight(.semibold))
                Spacer()
                Button("Run Doctor") {
                    runner.run(dataDir.isEmpty ? ["doctor"] : ["doctor", dataDir])
                }.buttonStyle(.borderedProminent).disabled(runner.active)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            HStack(spacing: 16) {
                Label(physicalMemoryGB, systemImage: "memorychip")
                Label("\(ProcessInfo.processInfo.processorCount) cores", systemImage: "cpu")
                Label("Local server: \(LocalInferenceManager.shared.status)", systemImage: "bolt.horizontal")
            }.font(.callout).foregroundColor(.secondary)

            ScrollView {
                Text(verbatim: runner.output.isEmpty ? "Running diagnostic checks…" : runner.output)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: 220)
        }
        .padding(20)
        .frame(width: 580)
        .onAppear {
            if !runner.active { runner.run(dataDir.isEmpty ? ["doctor"] : ["doctor", dataDir]) }
        }
    }
}
