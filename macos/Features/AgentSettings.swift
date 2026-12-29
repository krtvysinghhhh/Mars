import AppKit
import Darwin
import Foundation
import SwiftUI
import Security
import LocalAuthentication
import Network
import CryptoKit
import UniformTypeIdentifiers

struct AgentSettingsView: View {
    @ObservedObject var runner: Runner
    let database: [String]
    var attachPreview: ((ProjectExcerpt) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @ViewState private var name = ""
    @ViewState private var target = ""
    @ViewState private var transport = "http"
    @ViewState private var action = "write"
    @ViewState private var denied = ""
    @ViewState private var confirmServer = false
    @ViewState private var promptArguments = "{}"

    @ViewBuilder private var mcpBrowser: some View {
        if let catalog = runner.mcpCatalog {
            Divider()
            Text("\(catalog.source) · \(catalog.kind)").font(.headline)
            Text("Preview only. The selected server receives the item and arguments. No model request.").font(.caption)
            if catalog.kind == "prompts" {
                TextField("Prompt arguments as JSON", text: $promptArguments)
                Text("Use string values. Leave credentials and private content out.").font(.caption)
            }
            ForEach(catalog.items, id: \.self) { item in
                HStack {
                    Text(verbatim: item).textSelection(.enabled).font(DesignTokens.mono)
                    Spacer()
                    Button("Preview once") {
                        runner.run(database + ["mcp-preview", catalog.id, catalog.kind, catalog.pin, item],
                                   input: catalog.kind == "prompts" ? promptArguments : "{}")
                    }
                }
            }
            if let preview = runner.mcpPreview {
                if let attachPreview {
                    let checked = ShareExcerpt.checked(preview.text)
                    Button("Use as project context") {
                        guard let checked else { return }
                        attachPreview(ProjectExcerpt(kind: "MCP", path: "Reviewed server preview", query: "", text: checked, limited: false, head: nil))
                        dismiss()
                    }.disabled(checked == nil || preview.text.utf8.count > 16384)
                    if checked == nil || preview.text.utf8.count > 16384 {
                        Text("Only nonempty previews up to 16 KiB without detected secrets or local paths can be attached.").font(.callout)
                    }
                }
                Text("Untrusted server content · \(preview.source)").font(.headline)
                Text(verbatim: preview.key).font(.caption)
                Text(verbatim: preview.text).font(DesignTokens.mono).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func refresh() { runner.run(database + ["agent-settings"]) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("MCP & permissions").font(.headline)
                Spacer()
                if runner.active { Button("Stop") { runner.stop() } }
                Button("Refresh", action: refresh).disabled(runner.active)
                Button("Done") { dismiss() }
            }
            Text("Project: \(database[2]). Enabled servers share tool descriptions with the model. Approve each call.")
                .foregroundColor(DesignTokens.secondaryText)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let settings = runner.agentSettings {
                        ForEach(settings.servers) { server in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text("\(server.name) · \(server.transport)")
                                    Text(server.target).textSelection(.enabled).font(DesignTokens.mono)
                                }
                                Spacer()
                                if server.enabled {
                                    Menu("Browse") {
                                        Button("Check tools") { runner.run(database + ["mcp-check", server.id]) }
                                        Button("Resources") { promptArguments = "{}"; runner.run(database + ["mcp-browse", server.id, "resources"]) }
                                        Button("Prompts") { promptArguments = "{}"; runner.run(database + ["mcp-browse", server.id, "prompts"]) }
                                    }.fixedSize()
                                }
                                Button(server.enabled ? "Disable" : "Enable") {
                                    runner.run(database + ["mcp-set", server.id, String(!server.enabled)])
                                }
                                Button("Remove", role: .destructive) {
                                    runner.run(database + ["mcp-remove", server.id])
                                }
                            }
                        }
                    }
                    mcpBrowser
                    Picker("Transport", selection: $transport) {
                        Text("HTTP").tag("http")
                        Text("Sandboxed stdio").tag("stdio")
                    }.pickerStyle(.segmented)
                    if transport == "stdio" || runner.agentSettings?.servers.contains(where: { $0.transport == "stdio" }) == true {
                        Label("Use a standalone executable. The sandbox blocks external scripts, packages and subprocesses. Node and Python servers that need them cannot start.", systemImage: "lock.shield")
                            .font(.callout).fixedSize(horizontal: false, vertical: true)
                    }
                    TextField("Server name (lowercase)", text: $name)
                    TextField(transport == "http" ? "HTTPS or loopback URL, no credentials" :
                              "Absolute path to standalone executable", text: $target)
                    Button("Add and enable…") { confirmServer = true }
                        .disabled(name.isEmpty || target.isEmpty)
                        .confirmationDialog("Trust this server for discovery?",
                                            isPresented: $confirmServer, titleVisibility: .visible) {
                            Button("Add and enable") {
                                runner.run(database + ["mcp-add", UUID().uuidString, name, transport, target, "[]"])
                            }
                        } message: { Text("\(name) · \(transport)\n\(target)") }
                    Divider()
                    Text("Project restrictions").font(.headline)
                    Text("Block an exact target. Removing a block restores one-time review, not automatic execution.")
                    if let settings = runner.agentSettings {
                        ForEach(settings.rules.filter { $0.count == 3 }, id: \.self) { rule in
                            HStack {
                                Text("\(rule[0]) · \(rule[1]) · \(rule[2] == "deny" ? "blocked" : "review required")")
                                Spacer()
                                Button("Remove rule") { runner.run(database + ["policy-remove", rule[0], rule[1]]) }
                            }
                        }
                    }
                    Text("Blocks take priority. Use * to block an action for the whole project or src/** to block writes below src. Other operations still require their usual approvals.")
                        .font(.callout).foregroundColor(.secondary)
                    Picker("Action", selection: $action) {
                        Text("Write").tag("write")
                        Text("Command").tag("execute")
                        Text("MCP tool").tag("external")
                    }.pickerStyle(.segmented)
                    HStack {
                        TextField("Relative file, absolute binary or full MCP tool name", text: $denied)
                        Button("Block") { runner.run(database + ["policy-set", action, denied, "deny"]) }
                            .disabled(denied.isEmpty)
                    }
                }.disabled(runner.active).padding(10).obsidianPanel(DesignTokens.well)
            }
            if !runner.agentStatus.isEmpty { Text(runner.agentStatus).textSelection(.enabled) }
            if !runner.errorText.isEmpty { Text(runner.errorText).foregroundColor(.orange) }
        }.padding(18).frame(width: 600, height: 520).onAppear(perform: refresh)
    }
}
