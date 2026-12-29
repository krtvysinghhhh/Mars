import AppKit
import Foundation
import SwiftUI

/// Manages a persistent loopback `llama-server` or `mlx_lm.server` process with
/// idle auto-unload, memory-pressure termination, and live status telemetry.
@MainActor
final class LocalInferenceManager: ObservableObject {
    static let shared = LocalInferenceManager()

    @Published var isRunning = false
    @Published var status = "Stopped"
    @Published var activeRoute = ""
    @Published var activeModelName = ""
    @Published var port: Int = 18080
    @Published var idleUnloadSeconds: Int = 300
    @Published var lastError = ""

    private var process: Process?
    private var idleTimer: Task<Void, Never>?
    private var pressureSource: DispatchSourceMemoryPressure?

    func touchActivity() {
        idleTimer?.cancel()
        guard isRunning, idleUnloadSeconds >= 30 else { return }
        let seconds = UInt64(idleUnloadSeconds)
        idleTimer = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: seconds * 1_000_000_000) } catch { return }
            self?.stop(reason: "Idle auto-unloaded after \(seconds)s")
        }
    }

    func start(binary: String, args: [String], route: String, modelName: String) {
        stop(reason: "Restarting")
        lastError = ""
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: binary)
        proc.arguments = args
        proc.environment = ["PATH": "/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin"]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        proc.terminationHandler = { [weak self] p in
            Task { @MainActor in
                guard let self, self.process === p else { return }
                self.isRunning = false
                self.process = nil
                self.status = p.terminationStatus == 0 ? "Stopped" : "Exited (\(p.terminationStatus))"
            }
        }
        do {
            try proc.run()
            process = proc
            isRunning = true
            activeRoute = route
            activeModelName = modelName
            status = "Running on \(route)"
            installMemoryPressureGuard()
            touchActivity()
        } catch {
            lastError = "Could not start local server: \(error.localizedDescription)"
            status = "Failed"
        }
    }

    func stop(reason: String = "Stopped") {
        idleTimer?.cancel()
        idleTimer = nil
        pressureSource?.cancel()
        pressureSource = nil
        if let proc = process, proc.isRunning {
            proc.terminate()
        }
        process = nil
        isRunning = false
        status = reason
    }

    private func installMemoryPressureGuard() {
        pressureSource?.cancel()
        let src = DispatchSource.makeMemoryPressureSource(eventMask: [.critical], queue: .main)
        src.setEventHandler { [weak self] in
            self?.stop(reason: "Unloaded due to macOS critical memory pressure")
        }
        src.resume()
        pressureSource = src
    }
}

struct LocalServerSheet: View {
    @ObservedObject var runner: Runner
    @ObservedObject var manager = LocalInferenceManager.shared
    @Environment(\.dismiss) private var dismiss
    @ViewState private var kind = "llama-server"
    @ViewState private var binaryPath = "/opt/homebrew/bin/llama-server"
    @ViewState private var targetPath = ""
    @ViewState private var portText = "18080"
    @ViewState private var useMetal = true
    @ViewState private var notice = ""
    var onUseRoute: ((String) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Persistent Local Inference Server").font(.title3.weight(.semibold))
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("Keep a GGUF (`llama-server`) or Apple Silicon MLX (`mlx_lm.server`) model warm in memory across turns with KV-cache reuse and automatic idle unload.")
                .font(.caption).foregroundColor(.secondary)

            Picker("Runtime", selection: $kind) {
                Text("llama-server (GGUF)").tag("llama-server")
                Text("mlx_lm.server (Apple Silicon)").tag("mlx")
            }.pickerStyle(.segmented)

            HStack {
                Text("Binary").frame(width: 72, alignment: .leading)
                TextField("/opt/homebrew/bin/llama-server", text: $binaryPath).textFieldStyle(.roundedBorder)
            }
            HStack {
                Text("Model").frame(width: 72, alignment: .leading)
                TextField("/path/to/model.gguf or MLX folder", text: $targetPath).textFieldStyle(.roundedBorder)
            }
            HStack {
                Text("Port").frame(width: 72, alignment: .leading)
                TextField("18080", text: $portText).textFieldStyle(.roundedBorder).frame(width: 90)
                Toggle("Metal GPU", isOn: $useMetal)
                Spacer()
                Stepper("Idle unload: \(manager.idleUnloadSeconds)s", value: $manager.idleUnloadSeconds, in: 60...1800, step: 60)
            }

            HStack(spacing: 10) {
                if manager.isRunning {
                    Button("Stop server", role: .destructive) { manager.stop() }
                    if let onUseRoute, !manager.activeRoute.isEmpty {
                        Button("Use \(manager.activeRoute) in Chat") {
                            onUseRoute(manager.activeRoute)
                            dismiss()
                        }.buttonStyle(.borderedProminent)
                    }
                } else {
                    Button("Plan & Start Server") {
                        let mem = String(ProcessInfo.processInfo.physicalMemory)
                        let p = Int(portText) ?? 18080
                        manager.port = p
                        notice = "Planning launch for \(kind) on 127.0.0.1:\(p)…"
                        runner.run(["local-server-plan", kind, binaryPath, targetPath, mem, String(p), useMetal ? "1" : "0"])
                    }.buttonStyle(.borderedProminent).disabled(targetPath.isEmpty || runner.active)
                }
                Button("Probe health") {
                    let p = Int(portText) ?? manager.port
                    runner.run(["local-server-probe", String(p)])
                    notice = "Probing 127.0.0.1:\(p)…"
                }.disabled(runner.active)
            }

            HStack(spacing: 8) {
                Circle().fill(manager.isRunning ? Color.green : Color.secondary).frame(width: 8, height: 8)
                Text(manager.status).font(.callout)
            }
            if !manager.lastError.isEmpty {
                Text(manager.lastError).font(.caption).foregroundColor(DesignTokens.error)
            }
            if !notice.isEmpty {
                Text(notice).font(.caption).foregroundColor(.secondary)
            }
            if !runner.output.isEmpty && runner.output.hasPrefix("{") {
                ScrollView {
                    Text(verbatim: runner.output).font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: 100)
            }
        }
        .padding(20)
        .frame(width: 560)
        .onChange(of: runner.runSerial) { _ in
            guard let data = runner.output.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let bin = obj["binary"] as? String,
                  let args = obj["args"] as? [String],
                  let route = obj["route"] as? String else { return }
            manager.start(binary: bin, args: args, route: route, modelName: URL(fileURLWithPath: targetPath).lastPathComponent)
            notice = "Started \(route) with validated plan."
        }
    }
}
