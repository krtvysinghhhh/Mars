import Foundation
import SwiftUI

struct ProjectContextSheet: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var reader = Runner()
    let database: [String]
    let session, folder, prompt: String
    let accept: (ProjectExcerpt) -> Void
    @ViewState private var kind = "folder"
    @ViewState private var path = ""
    @ViewState private var query = ""
    @ViewState private var find = ""
    @ViewState private var annotation = ""
    @ViewState private var line = 1
    @ViewState private var editCopy = false
    private var hasQuery: Bool { kind == "search" || kind == "glob" }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Project context").font(.title2.weight(.semibold))
                Spacer()
                Button("Close") { reader.stop(); dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text(verbatim: database[2] + " · " + (folder as NSString).lastPathComponent)
                .lineLimit(1).truncationMode(.middle)
            Picker("Source", selection: $kind) {
                Text("Folder").tag("folder")
                Text("File").tag("file")
                Text("Search").tag("search")
                Text("Glob").tag("glob")
                Text("Git diff").tag("git")
                Text("Skills").tag("skill")
            }.pickerStyle(.segmented).disabled(reader.active)
            if kind == "skill" {
                Text("Leave blank to find SKILL.md files. Enter a relative SKILL.md path to review one as text. No scripts run.").font(.callout)
            }
            HStack {
                TextField(kind == "skill" ? "Relative skill path" : kind == "git" ? "File path · blank for tracked changes" : kind == "file" ? "Relative file path" : "Relative folder · blank for root", text: $path)
                    .disabled(reader.active)
                if hasQuery { TextField(kind == "glob" ? "*.swift" : "Find text", text: $query).disabled(reader.active) }
                if reader.active {
                    ProgressView().controlSize(.small)
                    Button("Stop") { reader.stop() }
                } else {
                    Button("Preview") { load() }.keyboardShortcut(.defaultAction)
                        .disabled((kind == "file" && path.isEmpty) || (hasQuery && query.isEmpty))
                }
            }
            if let error = reader.vaultIssue {
                Text(error).foregroundColor(DesignTokens.error)
            } else if !reader.errorText.isEmpty {
                Text(reader.errorText).foregroundColor(DesignTokens.error)
            } else if let result = reader.projectExcerpt, !reader.active, result.path == path,
                      result.kind == kind, result.query == (hasQuery ? query : "") {
                if let head = result.head { Text(verbatim: head).font(.callout) }
                Text(result.text.isEmpty ? "No visible entries or matches." :
                     "\(result.text.utf8.count) bytes" + (result.limited ? " · Preview limit reached" : ""))
                    .foregroundColor(DesignTokens.secondaryText)
                let rows = result.text.components(separatedBy: "\n")
                let visible = rows.enumerated().compactMap { i, row in
                    find.isEmpty || row.localizedCaseInsensitiveContains(find) ? String(i+1) + "  " + row : nil
                }
                TextField("Filter preview lines · full preview is attached", text: $find)
                ScrollView {
                    Text(verbatim: visible.isEmpty ? "No matching lines" : visible.joined(separator: "\n")).font(DesignTokens.mono).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                }.obsidianPanel()
                HStack {
                    Stepper("Row \(line)", value: $line, in: 1...max(1,rows.count))
                    TextField("Optional comment on this preview row", text: $annotation)
                }
                if kind == "file" && !result.limited {
                    Button("Edit a copy…") { editCopy = true }
                        .sheet(isPresented: $editCopy) {
                            VStack {
                                CodeReview(name: result.path, source: result.text)
                                Button("Close") { editCopy = false }.keyboardShortcut(.cancelAction)
                            }.padding(18).frame(width: 590, height: 480)
                        }
                }
                Button("Use this preview") {
                    accept(result.annotated(row: line, comment: annotation))
                    dismiss()
                }
                    .buttonStyle(.borderedProminent).disabled(result.text.isEmpty || annotation.utf8.count > 1024 || line > rows.count)
            } else {
                Text("Preview locally before including any text. A folder lists names only.").foregroundColor(.secondary)
            }
            Spacer(minLength: 0)
            Text("One reference per turn · 16 KiB preview · up to 200 names or 40 matches in 500 entries. Check for secrets before sending.")
                .font(.callout).foregroundColor(DesignTokens.secondaryText)
        }.padding(20).frame(width: 610, height: 510)
        .onChange(of: [kind,path,query]) { _ in line = 1; find = ""; annotation = "" }
        .onAppear {
            if let ref = ProjectExcerpt.references(prompt).first { kind = ref.kind; path = ref.path }
            load()
        }.onDisappear { reader.stop() }
    }
    private func load() {
        guard !reader.active else { return }
        annotation = ""; line = 1
        reader.run(database + ["project-context", session, folder, kind, path, hasQuery ? query : ""])
    }
}

struct CommandReview: View {
    let command: CommandSummary
    let folder: String
    var body: some View {
        DisclosureGroup(command.outcome + (command.duration.map { " · \($0) ms" } ?? "")) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: "Input folder · " + folder + "\nWorking directory · /")
                Text(verbatim: ([command.program ?? "Unknown command"] + (command.args ?? [])).map { String(reflecting: $0) }.joined(separator: " "))
                if !command.stdout.isEmpty { Text(verbatim: command.stdout) }
                if !command.stderr.isEmpty { Text(verbatim: "stderr · " + command.stderr) }
                if command.limited == true { Text("Output shortened for review.") }
            }.font(DesignTokens.mono).textSelection(.enabled)
        }
    }
}
