import AppKit
import Foundation
import SwiftUI

/// Native SKILL.md browser, progressive-disclosure viewer, security guard, and creator.
struct SkillsStudioSheet: View {
    @ObservedObject var runner: Runner
    var onInsertSkill: ((String) -> Void)?
    @Environment(\.dismiss) private var dismiss
    @ViewState private var newName = ""
    @ViewState private var newDesc = ""
    @ViewState private var newBody = "# Purpose\n\nDescribe the steps for this skill."
    @ViewState private var viewPath = ""
    @ViewState private var status = ""

    private var skillsRoot: String {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("MarsDevelopment/skills", isDirectory: true)
        if let base { try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true) }
        return base?.path ?? "/tmp/mars-skills"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("SKILL.md Studio").font(.title3.weight(.semibold))
                Spacer()
                Button("Refresh") {
                    runner.run(["skills-list", skillsRoot])
                    status = "Scanning \(skillsRoot)…"
                }.disabled(runner.active)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("Portable procedural skills with progressive disclosure and static security scanning.")
                .font(.caption).foregroundColor(.secondary)

            HStack {
                TextField("Skill folder name to inspect", text: $viewPath).textFieldStyle(.roundedBorder)
                Button("View SKILL.md") {
                    runner.run(["skills-view", skillsRoot, viewPath])
                }.disabled(viewPath.isEmpty || runner.active)
                if let onInsertSkill {
                    Button("Insert into prompt") {
                        if !runner.output.isEmpty {
                            onInsertSkill(runner.output)
                            dismiss()
                        }
                    }.disabled(runner.output.isEmpty)
                }
            }

            DisclosureGroup("Create new SKILL.md") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        TextField("slug-name", text: $newName).textFieldStyle(.roundedBorder).frame(width: 180)
                        TextField("Short description", text: $newDesc).textFieldStyle(.roundedBorder)
                    }
                    TextEditor(text: $newBody).font(.system(.caption, design: .monospaced)).frame(height: 84)
                    Button("Scan & Save Skill") {
                        runner.run(["skills-create", skillsRoot, newName, newDesc], input: newBody)
                        status = "Validating and saving \(newName)…"
                    }.buttonStyle(.borderedProminent).disabled(newName.isEmpty || newDesc.isEmpty || runner.active)
                }.padding(.top, 6)
            }

            if !status.isEmpty { Text(status).font(.caption).foregroundColor(.secondary) }
            if !runner.errorText.isEmpty {
                Text(runner.errorText).font(.caption).foregroundColor(DesignTokens.error)
            }
            ScrollView {
                Text(verbatim: runner.output.isEmpty ? "Click Refresh to list installed skills." : runner.output)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: 170)
        }
        .padding(20)
        .frame(width: 580)
        .onAppear {
            if !runner.active { runner.run(["skills-list", skillsRoot]) }
        }
    }
}

/// Built-in Local OpenAI/Anthropic API Server + Project SQLite RAG manager.
struct LocalApiAndRagSheet: View {
    @ObservedObject var runner: Runner
    let project: String
    let provider: String
    let model: String
    var onInsertContext: ((String) -> Void)?
    @Environment(\.dismiss) private var dismiss
    @ViewState private var tab = 0
    @ViewState private var apiPort = "1337"
    @ViewState private var corsEnabled = true
    @ViewState private var ragTitle = ""
    @ViewState private var ragBody = ""
    @ViewState private var ragQuery = ""
    @ViewState private var notice = ""

    private var ragDB: String {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("MarsDevelopment/rag.sqlite")
        return base?.path ?? "/tmp/mars-rag.sqlite"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Local API Server & Document RAG").font(.title3.weight(.semibold))
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Picker("Mode", selection: $tab) {
                Text("Local API Server").tag(0)
                Text("Project RAG").tag(1)
            }.pickerStyle(.segmented)

            if tab == 0 {
                Text("Expose OpenAI (`/v1/chat/completions`) and Anthropic (`/v1/messages`) compatible endpoints on 127.0.0.1 for Xcode, Claude Code, and local scripts.")
                    .font(.caption).foregroundColor(.secondary)
                HStack {
                    Text("Port").frame(width: 50, alignment: .leading)
                    TextField("1337", text: $apiPort).textFieldStyle(.roundedBorder).frame(width: 90)
                    Toggle("Enable CORS", isOn: $corsEnabled)
                    Spacer()
                }
                Text("Upstream: \(provider) · \(model.isEmpty ? "(select a model)" : model)")
                    .font(.caption).foregroundColor(.secondary)
                HStack {
                    Button("Copy Anthropic env snippet") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString("ANTHROPIC_BASE_URL=http://127.0.0.1:\(apiPort) claude", forType: .string)
                        notice = "Copied ANTHROPIC_BASE_URL snippet."
                    }
                    Button("Copy OpenAI curl") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(
                            "curl http://127.0.0.1:\(apiPort)/v1/models",
                            forType: .string
                        )
                        notice = "Copied curl health check."
                    }
                }
            } else {
                Text("Index project notes and documents into local SQLite chunks with cosine-similarity retrieval.")
                    .font(.caption).foregroundColor(.secondary)
                HStack {
                    TextField("Search indexed chunks…", text: $ragQuery).textFieldStyle(.roundedBorder)
                    Button("Search") {
                        runner.run(["rag-search", ragDB, project, "5"], input: ragQuery)
                    }.buttonStyle(.borderedProminent).disabled(ragQuery.isEmpty || runner.active)
                    Button("List docs") {
                        runner.run(["rag-list", ragDB, project])
                    }.disabled(runner.active)
                }
                DisclosureGroup("Index new document") {
                    VStack(alignment: .leading, spacing: 8) {
                        TextField("Document title", text: $ragTitle).textFieldStyle(.roundedBorder)
                        TextEditor(text: $ragBody).font(.system(.caption, design: .monospaced)).frame(height: 80)
                        Button("Chunk & Index") {
                            runner.run(["rag-index", ragDB, project, ragTitle], input: ragBody)
                            ragTitle = ""; ragBody = ""
                            notice = "Indexed document into project RAG store."
                        }.disabled(ragTitle.isEmpty || ragBody.isEmpty || runner.active)
                    }.padding(.top, 6)
                }
                if let onInsertContext, !runner.output.isEmpty {
                    Button("Insert retrieved chunks into prompt") {
                        onInsertContext(runner.output)
                        dismiss()
                    }
                }
            }

            if !notice.isEmpty { Text(notice).font(.caption).foregroundColor(.secondary) }
            if !runner.output.isEmpty {
                ScrollView {
                    Text(verbatim: runner.output).font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: 150)
            }
        }
        .padding(20)
        .frame(width: 580)
    }
}
