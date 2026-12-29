import SwiftUI

struct FilterPreview: Decodable {
    let review, pin: String
}

struct FileCommands: View {
    @StateObject private var reader = Runner()
    @Environment(\.dismiss) private var dismiss
    @ViewState private var program = "/usr/bin/wc"
    @ViewState private var path = ""
    let database: [String]
    let session, folder: String
    init(database: [String], session: String, folder: String, path: String = "") {
        self.database = database
        self.session = session
        self.folder = folder
        _path = ViewState(initialValue: path)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Local file commands").font(.title2.weight(.semibold))
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text(verbatim: database[2] + " · " + folder).lineLimit(2).textSelection(.enabled)
            Text("One reviewed file is supplied as standard input. Commands run in / for up to 10 seconds. Nothing is sent to a model.").foregroundColor(.secondary)
            HStack {
                Picker("Command", selection: $program) {
                    Text("Count").tag("/usr/bin/wc")
                    Text("First lines").tag("/usr/bin/head")
                    Text("Last lines").tag("/usr/bin/tail")
                    Text("Print").tag("/bin/cat")
                }.labelsHidden().accessibilityLabel("Command").frame(width: 150)
                TextField("Relative file path", text: $path)
            }.disabled(reader.active)
            .onChange(of: [program,path]) { _ in reader.clearFilter() }
            let args = database + ["desktop-filter",session,folder,program,path]
            if reader.active {
                HStack { ProgressView().controlSize(.small); Button("Stop") { reader.stop() } }
            } else if let preview = reader.filterPreview {
                Text(verbatim: preview.review).font(DesignTokens.mono).textSelection(.enabled)
                HStack {
                    Button("Run once") { reader.run(args + [preview.pin]) }.buttonStyle(.borderedProminent)
                    Button("Reject") { reader.clearFilter() }
                }
            } else {
                Button("Review command") { reader.run(args + ["preview"]) }.disabled(path.isEmpty)
            }
            if let error = reader.vaultIssue ?? (reader.errorText.isEmpty ? nil : reader.errorText) {
                Text(error).foregroundColor(DesignTokens.error)
            }
            if let result = reader.filterResult {
                Text(result.outcome).font(.headline)
                if result.exit == 71 && result.stderr.contains("sandbox_apply") {
                    Text("macOS refused to start the sandbox. The command did not run. Check host restrictions.")
                        .foregroundColor(DesignTokens.error)
                }
                ScrollView { CommandReview(command: result, folder: folder) }
            }
            Spacer(minLength: 0)
        }.padding(20).frame(width: 550, height: 450).onDisappear { reader.stop() }
    }
}
