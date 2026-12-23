import AppKit
import Darwin
import Foundation
import SwiftUI
import Security

enum Credentials {
    static func query(_ name: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "dev.mars.provider",
         kSecAttrAccount as String: name]
    }

    static func put(_ name: String, _ key: String) -> OSStatus {
        let search = query(name)
        if key.isEmpty { return SecItemDelete(search as CFDictionary) }
        let value = [kSecValueData as String: Data(key.utf8)]
        let status = SecItemUpdate(search as CFDictionary, value as CFDictionary)
        guard status == errSecItemNotFound else { return status }
        var attributes = search.merging(value) { _, new in new }
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(attributes as CFDictionary, nil)
    }

    static func get(_ name: String) -> String? {
        var q = query(name)
        q[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

@MainActor
final class Runner: ObservableObject {
    @Published var output = ""
    @Published var models: [String] = []
    @Published var active = false
    private var worker: Process?

    func stop() {
        if let process = worker, process.isRunning { process.terminate() }
    }

    func run(_ args: [String], input: String = "", cloud: String? = nil) {
        guard !active, input.utf8.count <= 262144 else { return }
        let discovering = args.first == "models"
        if discovering { models = [] }
        guard let executable = Bundle.main.executableURL?.deletingLastPathComponent()
            .appendingPathComponent("mars-core") else { output = "Core unavailable"; return }
        let process = Process()
        let send = Pipe()
        let receive = Pipe()
        process.executableURL = executable
        process.environment = [:]
        if let provider = cloud {
            guard let token = Credentials.get(provider) else { output = "Save a provider key first."; return }
            process.environment = ["MARS_" + provider.uppercased() + "_KEY": token]
        }
        process.arguments = args
        process.standardInput = send
        process.standardOutput = receive
        process.standardError = receive
        do { try process.run() } catch { output = error.localizedDescription; return }
        worker = process
        output = ""
        active = true
        let writer = send.fileHandleForWriting
        let reader = receive.fileHandleForReading
        DispatchQueue.global().async {
            try? writer.write(contentsOf: Data(input.utf8))
            try? writer.close()
        }
        Task {
            let data = await Task.detached(priority: .userInitiated) { [self] in
                var data = Data()
                var last = Date.distantPast
                // Read chunks off the UI thread. Await each refresh to bound queued work.
                let limit = args.first == "db" ? 6 * 1048576 + 1024 : 1048576 + 1
                while true {
                    let chunk = reader.availableData
                    if chunk.isEmpty { break }
                    if chunk.count > limit - data.count {
                        await self.stop()
                        data.append(Data("\nOutput limit reached.".utf8))
                        break
                    }
                    data.append(chunk)
                    if !discovering && Date().timeIntervalSince(last) > 0.08 {
                        let snapshot = String(decoding: data, as: UTF8.self)
                        await MainActor.run { self.output = snapshot }
                        last = Date()
                    }
                }
                try? reader.close()
                process.waitUntilExit()
                return data
            }.value
            output = String(decoding: data, as: UTF8.self)
            if process.terminationStatus != 0 {
                output += "\nStopped or failed."
            } else if args.first == "db", args.dropFirst(3).first == "export" {
                output = "Exported " + output.trimmingCharacters(in: .whitespacesAndNewlines) + " messages."
            } else if discovering {
                if let names = try? JSONDecoder().decode([String].self, from: data) {
                    models = names
                    output = names.isEmpty ? "No usable model IDs returned. Enter an ID manually." :
                        "Found \(names.count) IDs on the first page. Type part of an ID to filter. Chat support varies."
                } else { output = "Unable to read the model list." }
            }
            worker = nil
            active = false
        }
    }
}

struct Workspace: View {
    @StateObject private var runner = Runner()
    @State private var provider = "local"
    @State private var model = ""
    @State private var key = ""
    @State private var section = "Chat"
    @State private var project = "personal"
    @State private var session = "first"
    @State private var input = ""
    @State private var field = ""
    @State private var digest = ""
    @State private var bytes = ""
    enum ChatMode: Hashable { case prompt, history, temporary }
    @State private var mode: ChatMode = .prompt
    @State private var confirmDiscard = false
    @State private var network = false
    @State private var folder = ""
    let local = ["local", "ollama", "lmstudio"]
    let remote = ["anthropic","openai","gemini","xai","groq","deepseek","mistral","openrouter","together","fireworks","huggingface"]
    let home: URL
    var db: [String] { ["db", home.appendingPathComponent("history.sqlite").path, project] }
    var body: some View {
        VStack(alignment: .leading) {
            Group {
                Picker("Workspace", selection: $section) {
                    ForEach(["Chat","Memory","Research","Tasks","Code","Downloads","Settings"], id: \.self) { Text($0) }
                }.pickerStyle(.segmented)
                HStack { TextField("Project", text: $project); TextField("Session", text: $session) }
                if section == "Chat" || section == "Settings" {
                    HStack {
                        Picker("Provider", selection: $provider) {
                            ForEach(local + remote, id: \.self) { Text($0) }
                        }.onChange(of: provider) { _ in key = ""; network = false; model = ""; runner.models = [] }
                        TextField("Model ID", text: $model)
                        modelControls
                    }
                }
                if section == "Settings" {
                    Text("History is stored locally in plaintext. Use test data only.")
                    if remote.contains(provider) {
                        SecureField("API key", text: $key)
                        HStack {
                            Button("Save in Keychain") { save(key) }.disabled(key.isEmpty)
                            Button("Remove key") { save("") }
                        }
                    }
                } else {
                    controls
                }
            }.disabled(runner.active)
            HStack {
                if runner.active { ProgressView().controlSize(.small); Button("Stop") { runner.stop() }.keyboardShortcut(.cancelAction) }
                Spacer()
            }
            ScrollView { Text(runner.output).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                .frame(maxWidth: .infinity, minHeight: 140, maxHeight: .infinity)
        }.padding().frame(minWidth: 720, minHeight: 500)
        .onChange(of: section) { _ in input = ""; field = ""; key = ""; network = false; runner.output = "" }
        .onChange(of: [provider, model, project, session, section]) { _ in
            if mode == .history { mode = .prompt }
            network = false
        }
        .onChange(of: input) { _ in network = false }
        .onChange(of: mode) { _ in network = false }
        .onDisappear { runner.stop() }
    }
    @ViewBuilder var modelControls: some View {
        Button("List models") {
            network = false
            runner.run(["models", provider], cloud: remote.contains(provider) ? provider : nil)
        }.help("Contact \(provider) for model IDs. No prompt or conversation is sent.")
        if !runner.models.isEmpty {
            Menu("Choose") {
                let matches = runner.models.filter { model.isEmpty || $0.localizedCaseInsensitiveContains(model) }
                Button("Clear filter") { model = "" }
                Divider()
                ForEach(matches.prefix(30), id: \.self) { id in
                    Button(id) { model = id }
                }
                if matches.count > 30 { Text("Type to narrow the list") }
                if matches.isEmpty { Text("No matches") }
            }.fixedSize()
        }
    }
    func exportChat() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Mars-chat.jsonl"
        panel.message = "Save all committed messages as plaintext. Choose a new filename in a private folder."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        runner.run(db + ["export", session, url.path])
    }
    func save(_ value: String) {
        runner.models = []
        let status = Credentials.put(provider, value)
        runner.output = status == errSecSuccess ? "Keychain updated." : "Keychain error \(status)"
        key = ""
    }
    @ViewBuilder var controls: some View {
        if section != "Code" {
            TextEditor(text: $input).accessibilityLabel(section + " input").frame(height: 100).border(Color.secondary)
        }
        switch section {
        case "Chat":
            Picker("Next message", selection: $mode) {
                Text("Prompt only").tag(ChatMode.prompt)
                Text("Include history").tag(ChatMode.history)
                Text("Temporary").tag(ChatMode.temporary)
            }.pickerStyle(.segmented)
            Text(mode == .history ? "Send up to 12 recent exchanges from this session, including replies from other providers." :
                 mode == .temporary ? "Mars will skip local history. The provider may retain this request." :
                 "Send only this prompt and save the exchange locally.")
                .font(.callout).foregroundColor(.secondary)
            if remote.contains(provider) {
                Toggle(mode == .history ? "Send prompt and history to \(provider). Charges may apply." :
                       "Send prompt to \(provider). Charges may apply.", isOn: $network)
            }
            HStack {
                Group {
                    Button("Create") { runner.run(db + ["create", session]) }
                    Button("Export…") { exportChat() }
                    Button("History") { runner.run(db + ["history", session]) }
                    Button("Draft") { runner.run(db + ["draft", session]) }
                    Button("Keep partial reply") { runner.run(db + ["recover", session]) }
                    Button("Discard draft") { confirmDiscard = true }
                        .confirmationDialog("Discard the partial reply in \(session)?", isPresented: $confirmDiscard) {
                            Button("Discard reply", role: .destructive) { runner.run(db + ["discard", session]) }
                        }
                }.disabled(mode == .temporary)
                Spacer()
                Button("Send") {
                    let args = mode == .temporary ? ["ask", provider, model] :
                        ["chat", db[1], project, session, provider, model] + (mode == .history ? ["--history"] : [])
                    runner.run(args, input: input, cloud: remote.contains(provider) ? provider : nil)
                    network = false
                    if mode == .history { mode = .prompt }
                }.keyboardShortcut(.return, modifiers: .command)
                    .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                              input.utf8.count > 262144 || model.isEmpty || (remote.contains(provider) && !network))
            }
        case "Memory":
            TextField("Preference name", text: $field)
            HStack {
                Button("List") { runner.run(db + ["memories"]) }
                Button("Save") { runner.run(db + ["remember",field], input: input) }
                Button("Forget") { runner.run(db + ["forget",field]) }.disabled(field.isEmpty)
            }
        case "Research":
            TextField("Document title or search term", text: $field)
            HStack {
                Button("Store text") { runner.run(db + ["import",field], input: input) }
                Button("Find excerpts") { runner.run(db + ["cite",field]) }
            }
        case "Tasks":
            TextField("Task ID", text: $field)
            HStack {
                Button("Queue for review") { runner.run(db + ["schedule","0","0","-"],input: input) }
                Button("Events") { runner.run(db + ["events",field]) }
                Button("Cancel task") { runner.run(db + ["finish",field,"cancelled"],input: "User cancelled") }
            }
        case "Code":
            Button("Choose project directory") {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true
                panel.canChooseFiles = false
                if panel.runModal() == .OK { folder = panel.url?.path ?? "" }
            }
            Text(folder)
            TextField("Relative file path", text: $field)
            Button("Read file") { runner.run(["preview",folder,field]) }.disabled(folder.isEmpty)
        case "Downloads":
            Text("Paste a direct HTTPS GGUF link above. Redirects are refused.")
            TextField("Expected SHA-256", text: $digest)
            TextField("Exact bytes", text: $bytes)
            Button("Download and verify") { runner.run(["download",home.path,digest,bytes],input: input) }
        default: EmptyView()
        }
    }
}

#if !MARS_RUNNER_TEST
@main
struct MarsApp: App {
    init() { signal(SIGPIPE, SIG_IGN) }
    var body: some Scene {
        WindowGroup {
            if let folder = try? Self.directory() {
                Workspace(home: folder)
            } else { Text("Cannot open Mars data directory.") }
        }
    }
    static func directory() throws -> URL {
        let fm = FileManager.default
        let folder = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent("MarsDevelopment")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return folder
    }
}
#endif
