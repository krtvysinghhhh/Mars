import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers

extension Workspace {
    // MARK: - Plugin Studio

    var pluginsRoot: String { home.appendingPathComponent("plugins").path }
    var modelsDirectory: URL { home.appendingPathComponent("models") }

    func pluginFixture(for manifest: String) -> String {
        let input: [String: Any] = manifest.contains("count_files")
            ? ["root": home.path]
            : ["text": "# Title\nHello Mars plugin test.\nSecond line of text."]
        let data = try? JSONSerialization.data(withJSONObject: input)
        return data.map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    func refreshPlugins() {
        pendingPluginJSON = "list"
        pluginRunner.run(["plugin-list", pluginsRoot])
    }

    func generatePlugin(from request: String, existing: String? = nil) {
        guard !generator.active, !pluginRunner.active, ModelRoute.validModel(model) else {
            pluginStage = "Choose a model in Chat first."
            return
        }
        var consent: Runner.CloudConsent?
        if remote.contains(provider) {
            guard let account = ProviderAccount(provider, slot: runner.slot),
                  let approval = Runner.CloudConsent(account) else {
                pluginStage = "Save a provider key first."
                return
            }
            consent = approval
        }
        pluginStage = "Designing…"
        pluginReport = ""
        var prompt = """
        You design a declarative Mars plugin. Output ONLY one JSON object with no markdown and no commentary, matching exactly these fields:
        {"id":"kebab-id","name":"Name","description":"Short description","version":"1.0.0","author":"Mars","runtime":"declarative-1","entry":"main","min_mars":"0.1.0","permissions":["files.read"],"tools":[{"name":"tool_name","description":"What it does","steps":[{"op":"count_files","extensions":["rs"],"max_depth":3}]}],"limits":{"max_output_bytes":65536}}
        Allowed permissions: files.read, text.transform, docs.analyze. Allowed steps only:
        {"op":"count_files","extensions":["rs"],"max_depth":3}
        {"op":"transform_text","operation":"uppercase|lowercase|trim_lines|replace|reverse_lines","from":"x","to":"y"}
        {"op":"analyze_text","operation":"word_count|headings|first_lines|reading_stats","limit":100}
        Request: \(request)
        """
        if let existing {
            prompt += "\nThis is an update to an existing plugin. Produce the complete new manifest:\n\(existing)"
        }
        generator.run(["ask", provider, model], input: prompt,
                      cloud: remote.contains(provider) ? provider : nil, consent: consent)
    }

    func extractManifest(_ output: String) -> String? {
        guard let start = output.firstIndex(of: "{"), let end = output.lastIndex(of: "}"), start < end else {
            return nil
        }
        return String(output[start...end])
    }

    var pluginsPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Plugins").font(DesignTokens.heading)
                Text("Manage declarative plugins installed in this workspace. For external tool servers, configure MCP in Settings.")
                    .font(.callout).foregroundColor(DesignTokens.secondaryText)
                HStack {
                    Text("Installed").font(.headline)
                    Spacer()
                    Button("Refresh") { refreshPlugins() }.disabled(pluginRunner.active)
                    Button("Import…") { importPlugin() }.disabled(pluginRunner.active)
                }
                if installedPlugins.isEmpty {
                    Text("No plugins installed. Import a declarative JSON plugin manifest or create one below.")
                        .font(.callout).foregroundColor(DesignTokens.secondaryText)
                }
                ForEach(installedPlugins) { plugin in
                    HStack(spacing: 10) {
                        Image(systemName: "puzzlepiece.extension").foregroundColor(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(plugin.name).lineLimit(1)
                            Text(plugin.description).font(.caption).foregroundColor(.secondary).lineLimit(2)
                        }
                        Spacer()
                        Toggle("", isOn: Binding(
                            get: { plugin.enabled },
                            set: { enabled in setPluginEnabled(plugin, enabled) }))
                            .labelsHidden().disabled(pluginRunner.active)
                            .accessibilityLabel("Enable \(plugin.name)")
                        Button("Configure") { pluginDetailID = plugin.id }
                    }.padding(8).obsidianPanel()
                }
                Divider()
                DisclosureGroup("Create a plugin") {
                    VStack(alignment: .leading, spacing: 10) {
                        TextEditor(text: $pluginPrompt)
                            .font(DesignTokens.prose).scrollContentBackground(.hidden)
                            .frame(height: 72).accessibilityLabel("Describe what you want to build")
                            .overlay(RoundedRectangle(cornerRadius: 10).stroke(DesignTokens.border))
                        HStack {
                            if generator.active || pluginStage.contains("…") {
                                ProgressView().controlSize(.small)
                            }
                            Text(pluginStage.isEmpty ? "Describe what you want to build…" : pluginStage)
                                .font(.caption).foregroundColor(DesignTokens.secondaryText)
                            Spacer()
                            Button("Create plugin") {
                                generatePlugin(from: pluginPrompt)
                            }.buttonStyle(.borderedProminent).tint(DesignTokens.ink)
                            .disabled(generator.active || pluginRunner.active ||
                                      pluginPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                        if !pluginReport.isEmpty {
                            Text(pluginReport).font(.caption).textSelection(.enabled)
                                .padding(10).background(DesignTokens.well, in: RoundedRectangle(cornerRadius: 8))
                        }
                        if !pendingPluginManifest.isEmpty {
                            HStack {
                                Button("Install plugin…") { confirmPluginInstall = true }
                                    .disabled(pluginRunner.active || generator.active)
                                Button("Discard") {
                                    pendingPluginManifest = ""
                                    pluginStage = ""
                                    pluginReport = ""
                                }
                            }
                            .confirmationDialog("Install this declarative plugin?",
                                                isPresented: $confirmPluginInstall, titleVisibility: .visible) {
                                Button("Install") {
                                    pendingPluginJSON = "install"
                                    pluginStage = "Installing…"
                                    pluginRunner.run(["plugin-install", pluginsRoot], input: pendingPluginManifest)
                                }
                            } message: {
                                Text(pluginReport.isEmpty ? "The manifest will be validated again before installation." : pluginReport)
                            }
                        }
                        if !pluginRunner.errorText.isEmpty {
                            Text(pluginRunner.errorText).font(.caption).foregroundColor(DesignTokens.error).lineLimit(3)
                        }
                    }.padding(.top, 8)
                }
            }.padding(20).frame(maxWidth: DesignTokens.managementMaxWidth, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { refreshPlugins() }
        .onChange(of: generator.runSerial) { _ in
            guard !generator.active else { return }
            guard let manifest = extractManifest(generator.output) else {
                pluginStage = generator.errorText.isEmpty ? "The model did not return a plugin manifest." :
                    "Generation failed: \(generator.errorText)"
                return
            }
            pendingPluginManifest = manifest
            pluginStage = "Validating…"
            pendingPluginJSON = "validate"
            pluginRunner.run(["plugin-validate"], input: manifest)
        }
        .onChange(of: pluginRunner.runSerial) { _ in
            guard !pluginRunner.active else { return }
            switch pendingPluginJSON {
            case "list":
                installedPlugins = (try? JSONDecoder().decode([PluginSummary].self,
                    from: Data(pluginRunner.output.utf8))) ?? []
            case "validate" where pluginRunner.errorText.isEmpty:
                pluginReport = pluginRunner.output
                pluginStage = "Testing…"
                pendingPluginJSON = "test"
                let fixture = pluginFixture(for: pendingPluginManifest)
                pluginRunner.run(["plugin-test"],
                                 input: pendingPluginManifest + "\n" + fixture)
            case "test" where pluginRunner.errorText.isEmpty:
                pluginStage = "Ready to install"
                pluginReport += "\nTest: " + pluginRunner.output
            case "install" where pluginRunner.errorText.isEmpty:
                pluginStage = "Installed"
                pendingPluginManifest = ""
                pluginReport = pluginRunner.output
                refreshPlugins()
            default:
                if !pluginRunner.errorText.isEmpty && !pendingPluginJSON.isEmpty {
                    pluginStage = "Failed"
                    pluginReport = pluginRunner.errorText
                } else if pendingPluginJSON == "run" {
                    pluginRunResult = pluginRunner.output
                } else if pendingPluginJSON == "action" {
                    pluginStage = pluginRunner.errorText.isEmpty ? "Done" : "Failed"
                    refreshPlugins()
                }
            }
            if pendingPluginJSON != "list" { pendingPluginJSON = "" }
        }
        .sheet(isPresented: Binding(get: { !pluginDetailID.isEmpty },
                                     set: { if !$0 { pluginDetailID = "" } })) {
            if let plugin = installedPlugins.first(where: { $0.id == pluginDetailID }) {
                pluginInspector(plugin)
            }
        }
    }

    func setPluginEnabled(_ plugin: PluginSummary, _ enabled: Bool) {
        pendingPluginJSON = "action"
        pluginRunner.run(["plugin-set", pluginsRoot, plugin.id, enabled ? "true" : "false"])
    }

    func pluginManifestText(for plugin: PluginSummary) -> String? {
        let dir = home.appendingPathComponent("plugins/\(plugin.id)/v\(plugin.installedVersion ?? 1)/manifest.json")
        return try? String(contentsOf: dir, encoding: .utf8)
    }

    func importPlugin() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url,
              let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        pendingPluginManifest = text
        pluginStage = "Validating…"
        pendingPluginJSON = "validate"
        pluginRunner.run(["plugin-validate"], input: text)
    }

    func pluginInspector(_ plugin: PluginSummary) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(plugin.name).font(DesignTokens.heading)
                    Spacer()
                    Button("Done") { pluginDetailID = "" }
                }
                Text(plugin.description).foregroundColor(.secondary)
                LabeledContent("Version", value: plugin.version)
                if let permissions = plugin.permissions, !permissions.isEmpty {
                    LabeledContent("Permissions", value: permissions.joined(separator: ", "))
                }
                if let tools = plugin.tools, !tools.isEmpty {
                    LabeledContent("Tools", value: tools.joined(separator: ", "))
                }
                if let checksum = plugin.checksum {
                    LabeledContent("Checksum", value: String(checksum.prefix(12)) + "…")
                }
                Divider()
                Text("Run a tool").font(.headline)
                TextEditor(text: $pluginRunText).frame(height: 70)
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(DesignTokens.border))
                Text("Text input. For file-counting tools, leave empty to scan the Mars data folder read-only.").font(.caption).foregroundColor(.secondary)
                HStack {
                    ForEach(plugin.tools ?? [], id: \.self) { tool in
                        Button("Run \(tool)") {
                            let input: [String: Any] = pluginRunText.isEmpty
                                ? ["root": home.path] : ["text": pluginRunText]
                            let data = (try? JSONSerialization.data(withJSONObject: input)) ?? Data("{}".utf8)
                            pendingPluginJSON = "run"
                            pluginRunResult = ""
                            pluginRunner.run(["plugin-run", pluginsRoot, plugin.id, tool],
                                             input: String(decoding: data, as: UTF8.self))
                        }.disabled(pluginRunner.active)
                    }
                }
                if !pluginRunResult.isEmpty {
                    Text(pluginRunResult).font(.caption).textSelection(.enabled)
                }
                Divider()
                Text("Update with a prompt").font(.headline)
                TextField("e.g. Make this plugin support Swift files as well", text: $pluginUpdatePrompt)
                Button("Propose update") {
                    generatePlugin(from: pluginUpdatePrompt, existing: pluginManifestText(for: plugin))
                }.disabled(generator.active || pluginUpdatePrompt.isEmpty)
                if !pluginStage.isEmpty { Text(pluginStage).font(.caption).foregroundColor(.secondary) }
                if !pluginReport.isEmpty {
                    Text(pluginReport).font(.caption).textSelection(.enabled)
                    if !pendingPluginManifest.isEmpty {
                        Button("Install proposed update…") { confirmPluginInstall = true }
                    }
                }
                Divider()
                HStack {
                    Button("Rollback") {
                        pendingPluginJSON = "action"
                        pluginRunner.run(["plugin-rollback", pluginsRoot, plugin.id])
                    }.disabled(pluginRunner.active)
                    Button("Export…") { exportPlugin(plugin) }
                    Button("Remove…", role: .destructive) { confirmPluginRemove = true }
                        .confirmationDialog("Remove \(plugin.name)?", isPresented: $confirmPluginRemove) {
                            Button("Remove plugin", role: .destructive) {
                                pendingPluginJSON = "action"
                                pluginRunner.run(["plugin-remove", pluginsRoot, plugin.id])
                                pluginDetailID = ""
                            }
                        }
                }
            }.padding(20)
        }.frame(width: 520, height: 580)
    }

    func exportPlugin(_ plugin: PluginSummary) {
        guard let text = pluginManifestText(for: plugin) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(plugin.id).json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }
}

struct PluginSummary: Decodable, Identifiable {
    let id, name, description, version: String
    let enabled: Bool
    let checksum: String?
    let permissions: [String]?
    let tools: [String]?
    let installedVersion: Int?
    enum CodingKeys: String, CodingKey {
        case id, name, description, version, enabled, checksum, permissions, tools
        case installedVersion = "installed_version"
    }
}
