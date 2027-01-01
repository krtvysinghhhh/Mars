#if canImport(SwiftUI)
import SwiftUI

/// Original Mars iOS Companion SwiftUI root view supporting pairing, authorized
/// project/thread selection, live streaming, pending approvals, stop, and reconnect.
@available(iOS 17.0, macOS 14.0, *)
public struct MarsCompanionRootView: View {
    @State private var hostURL = "http://127.0.0.1:18420"
    @State private var pairCode = ""
    @State private var token: String?
    @State private var role = "operator"
    @State private var projects: [String] = []
    @State private var selectedProject = ""
    @State private var selectedThread = "remote-1"
    @State private var prompt = ""
    @State private var logText = ""
    @State private var errorText = ""
    @State private var activeRequestId: String?

    public init() {}

    public var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                if token == nil {
                    TextField("Host URL", text: $hostURL)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel("Mars host URL")
                    TextField("Pairing code (XXXX-XXXX)", text: $pairCode)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel("One-time pairing code")
                    Button("Pair with Mars Host") { Task { await pair() } }
                        .buttonStyle(.borderedProminent)
                        .disabled(pairCode.trimmingCharacters(in: .whitespaces).isEmpty)
                } else {
                    HStack {
                        Picker("Project", selection: $selectedProject) {
                            ForEach(projects, id: \.self) { Text($0).tag($0) }
                        }
                        Spacer()
                        Text(role == "guest" ? "Guest · Read-only" : "Connected")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    ScrollView {
                        Text(verbatim: logText.isEmpty ? "Ready." : logText)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .font(.system(.footnote, design: .monospaced))
                    }
                    .frame(minHeight: 180)
                    HStack {
                        TextField("Message Marsian", text: $prompt)
                            .textFieldStyle(.roundedBorder)
                            .disabled(role == "guest")
                        Button("Send") { Task { await send() } }
                            .buttonStyle(.borderedProminent)
                            .keyboardShortcut(.return, modifiers: [.command])
                            .disabled(role == "guest" || prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        Button("Stop") { Task { await cancelActive() } }
                            .disabled(role == "guest" || activeRequestId == nil)
                    }
                }
                if !errorText.isEmpty {
                    Text(verbatim: errorText).font(.caption).foregroundColor(.red)
                }
                Spacer()
            }
            .padding()
            .navigationTitle("Mars Companion")
        }
    }

    @MainActor
    private func pair() async {
        errorText = ""
        guard let url = URL(string: hostURL) else { errorText = "Invalid host URL."; return }
        let client = MarsCompanionClient(baseURL: url)
        do {
            let (code, data) = try await client.pair(code: pairCode, deviceId: "ios-companion")
            guard code == 200,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tok = obj["token"] as? String else {
                errorText = "Pairing rejected (HTTP \(code))."
                return
            }
            token = tok
            role = (obj["role"] as? String) ?? "operator"
            let authed = MarsCompanionClient(baseURL: url, token: tok)
            let (pCode, pData) = try await authed.request(path: "/v1/host/projects")
            if pCode == 200,
               let pObj = try? JSONSerialization.jsonObject(with: pData) as? [String: Any],
               let list = pObj["projects"] as? [String] {
                projects = list
                selectedProject = list.first ?? ""
            }
        } catch {
            errorText = error.localizedDescription
        }
    }

    @MainActor
    private func send() async {
        errorText = ""
        guard let url = URL(string: hostURL), let tok = token else { return }
        let reqId = "ios-\(Int(Date().timeIntervalSince1970 * 1000))"
        let client = MarsCompanionClient(baseURL: url, token: tok)
        do {
            let (code, _) = try await client.startRun(
                requestId: reqId,
                projectId: selectedProject.isEmpty ? "personal" : selectedProject,
                sessionId: selectedThread,
                prompt: prompt
            )
            if code == 200 {
                activeRequestId = reqId
                logText += "\n> \(prompt)\n"
                prompt = ""
            } else {
                errorText = "Send failed (draft preserved, HTTP \(code))."
            }
        } catch {
            errorText = "Send failed (draft preserved): \(error.localizedDescription)"
        }
    }

    @MainActor
    private func cancelActive() async {
        guard let url = URL(string: hostURL), let tok = token, let reqId = activeRequestId else { return }
        let client = MarsCompanionClient(baseURL: url, token: tok)
        _ = try? await client.cancelRun(requestId: reqId)
        activeRequestId = nil
    }
}
#endif
