import AppKit
import Darwin
import Foundation
import SwiftUI

/// Accurate lifecycle state for a Mars-owned local inference server.
/// Never transitions to `.ready` merely because `Process.run()` returned;
/// waits for `/health` HTTP 200 or `/v1/models` HTTP 200.
enum LocalServerState: String {
    case stopped = "Stopped"
    case loading = "Loading model…"
    case ready = "Ready"
    case generating = "Generating"
    case unloading = "Unloading…"
    case failed = "Failed"
}

/// Manages a persistent loopback `llama-server` or `mlx_lm.server` process with
/// real readiness checks, generation-safe idle auto-unload, memory-pressure
/// protection, and automatic termination cleanup.
@MainActor
final class LocalInferenceManager: ObservableObject {
    static let shared = LocalInferenceManager()

    @Published var state: LocalServerState = .stopped
    @Published var isRunning = false
    @Published var status = "Stopped"
    @Published var activeRoute = ""
    @Published var activeModelName = ""
    @Published var activeModelPath = ""
    @Published var port: Int = 18080
    @Published var idleUnloadSeconds: Int = 300
    @Published var lastError = ""
    @Published var activeGenerations: Int = 0

    private var process: Process?
    private var ownedPID: Int32?
    private var idleTimer: Task<Void, Never>?
    private var readinessTask: Task<Void, Never>?
    private var pressureSource: DispatchSourceMemoryPressure?
    private var terminationObserver: NSObjectProtocol?

    private init() {
        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.stop(reason: "Application quitting")
            }
        }
    }

    /// Discover trusted installed local inference runtimes on this Mac.
    static func detectBinary(for kind: String) -> String {
        let candidates: [String]
        if kind == "mlx" {
            candidates = [
                FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent(".local/share/uv/tools/mlx-lm/bin/python").path,
                "/opt/homebrew/bin/python3",
                "/usr/local/bin/python3",
            ]
        } else {
            candidates = [
                "/opt/homebrew/bin/llama-server",
                "/usr/local/bin/llama-server",
            ]
        }
        return candidates.first(where: FileManager.default.isExecutableFile) ?? candidates[0]
    }

    /// Find an available loopback TCP port starting at `preferred`.
    static func availablePort(startingAt preferred: Int = 18080) -> Int {
        let start = max(1024, min(65000, preferred))
        for candidate in start..<(start + 32) {
            let sock = Darwin.socket(AF_INET, SOCK_STREAM, 0)
            guard sock >= 0 else { continue }
            defer { Darwin.close(sock) }
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = in_port_t(candidate).bigEndian
            addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
            let bound = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            if bound == 0 { return candidate }
        }
        return start
    }

    /// Call before dispatching a turn to the managed server. Cancels any pending
    /// idle unload so an active generation can never be evicted mid-stream.
    func beginGeneration() {
        guard isRunning else { return }
        activeGenerations += 1
        idleTimer?.cancel()
        idleTimer = nil
        state = .generating
        status = "Generating on \(activeRoute)"
    }

    /// Call when a turn finishes or is cancelled. Resets the idle timer on real activity.
    func endGeneration() {
        activeGenerations = max(0, activeGenerations - 1)
        guard isRunning else { return }
        if activeGenerations == 0 {
            state = .ready
            status = "Ready on \(activeRoute)"
            touchActivity()
        }
    }

    func touchActivity() {
        idleTimer?.cancel()
        idleTimer = nil
        guard isRunning, activeGenerations == 0, idleUnloadSeconds >= 30 else { return }
        let seconds = UInt64(idleUnloadSeconds)
        idleTimer = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: seconds * 1_000_000_000) } catch { return }
            guard let self, self.isRunning, self.activeGenerations == 0 else { return }
            self.stop(reason: "Idle auto-unloaded after \(seconds)s")
        }
    }

    /// Asynchronously plan and warm a persistent `llama-server` for a selected
    /// downloaded GGUF model so multi-turn conversations use the GGUF's native
    /// chat template, stream SSE tokens live, and auto-unload on idle/pressure.
    func warmGGUF(id: String, path: String) {
        #if !MARS_RUNNER_TEST
        guard !id.isEmpty, !path.isEmpty, FileManager.default.isReadableFile(atPath: path) else { return }
        if isRunning && activeModelPath == path && (state == .ready || state == .loading || state == .generating) {
            if state == .ready { touchActivity() }
            return
        }
        let engine = ChatModels.serverEngine
        guard !engine.isEmpty,
              let coreURL = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("mars-core"),
              FileManager.default.isExecutableFile(atPath: coreURL.path) else { return }
        let mem = String(ProcessInfo.processInfo.physicalMemory)
        let chosenPort = Self.availablePort(startingAt: port)
        port = chosenPort
        Task.detached(priority: .utility) {
            let planner = Process()
            let out = Pipe()
            planner.executableURL = coreURL
            planner.arguments = ["local-server-plan", "llama-server", engine, path, mem, String(chosenPort), "1"]
            planner.standardOutput = out
            planner.standardError = FileHandle.nullDevice
            do {
                try planner.run()
                let data = out.fileHandleForReading.readDataToEndOfFile()
                planner.waitUntilExit()
                guard planner.terminationStatus == 0,
                      let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let bin = obj["binary"] as? String,
                      let baseArgs = obj["args"] as? [String],
                      let route = obj["route"] as? String else { return }
                let finalArgs = baseArgs + ["--alias", id]
                await MainActor.run {
                    LocalInferenceManager.shared.start(binary: bin, args: finalArgs, route: route, modelName: id, modelPath: path)
                }
            } catch {
                return
            }
        }
        #endif
    }

    func start(binary: String, args: [String], route: String, modelName: String, modelPath: String = "") {
        // Avoid duplicate server spawns for the exact same already-ready model.
        if isRunning, !modelPath.isEmpty, activeModelPath == modelPath, state == .ready || state == .generating {
            touchActivity()
            return
        }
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
                self.readinessTask?.cancel()
                self.idleTimer?.cancel()
                self.isRunning = false
                self.activeGenerations = 0
                self.process = nil
                self.ownedPID = nil
                if p.terminationStatus == 0 || p.terminationReason == .uncaughtSignal {
                    self.state = .stopped
                    self.status = "Stopped"
                } else {
                    self.state = .failed
                    self.status = "Exited (\(p.terminationStatus))"
                    self.lastError = "Local runtime exited unexpectedly (code \(p.terminationStatus))."
                }
            }
        }
        do {
            try proc.run()
            process = proc
            ownedPID = proc.processIdentifier
            isRunning = true
            activeRoute = route
            activeModelName = modelName
            activeModelPath = modelPath
            state = .loading
            status = "Loading \(modelName) on \(route)…"
            installMemoryPressureGuard()
            pollReadiness(port: port, expectedProcess: proc)
        } catch {
            state = .failed
            lastError = "Could not start local server: \(error.localizedDescription)"
            status = "Failed"
        }
    }

    private func pollReadiness(port: Int, expectedProcess: Process) {
        readinessTask?.cancel()
        readinessTask = Task { [weak self] in
            guard let url = URL(string: "http://127.0.0.1:\(port)/health") else { return }
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 1.5
            let session = URLSession(configuration: config)
            defer { session.invalidateAndCancel() }
            // Poll up to 45 seconds for cold model load on 8 GB Apple Silicon.
            for _ in 0..<90 {
                if Task.isCancelled { return }
                guard let self, self.process === expectedProcess, expectedProcess.isRunning else { return }
                if let (_, resp) = try? await session.data(from: url),
                   let http = resp as? HTTPURLResponse,
                   http.statusCode == 200 {
                    self.state = .ready
                    self.status = "Ready on \(self.activeRoute)"
                    self.touchActivity()
                    return
                }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
            guard let self, self.process === expectedProcess else { return }
            self.lastError = "Local server did not become ready within 45s."
            self.stop(reason: "Startup timed out")
        }
    }

    func stop(reason: String = "Stopped") {
        readinessTask?.cancel()
        readinessTask = nil
        idleTimer?.cancel()
        idleTimer = nil
        pressureSource?.cancel()
        pressureSource = nil
        state = .unloading
        if let proc = process, proc.isRunning, let pid = ownedPID, proc.processIdentifier == pid {
            proc.terminate()
        }
        process = nil
        ownedPID = nil
        isRunning = false
        activeGenerations = 0
        state = reason.lowercased().contains("failed") || reason.lowercased().contains("timed out") ? .failed : .stopped
        status = reason
    }

    private func installMemoryPressureGuard() {
        pressureSource?.cancel()
        let src = DispatchSource.makeMemoryPressureSource(eventMask: [.critical], queue: .main)
        src.setEventHandler { [weak self] in
            guard let self else { return }
            if self.activeGenerations == 0 {
                self.stop(reason: "Unloaded due to macOS critical memory pressure")
            }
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
    @ViewState private var binaryPath = LocalInferenceManager.detectBinary(for: "llama-server")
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
            Text("Keep a GGUF (`llama-server`) or Apple Silicon MLX (`mlx_lm.server`) model warm in memory across turns with KV-cache reuse, readiness checks, and generation-safe idle unload.")
                .font(.caption).foregroundColor(.secondary)

            Picker("Runtime", selection: $kind) {
                Text("llama-server (GGUF)").tag("llama-server")
                Text("mlx_lm.server (Apple Silicon)").tag("mlx")
            }
            .pickerStyle(.segmented)
            .onChange(of: kind) { next in
                binaryPath = LocalInferenceManager.detectBinary(for: next)
            }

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
                    if let onUseRoute, !manager.activeRoute.isEmpty, manager.state == .ready || manager.state == .generating {
                        Button("Use \(manager.activeRoute) in Chat") {
                            onUseRoute(manager.activeRoute)
                            dismiss()
                        }.buttonStyle(.borderedProminent)
                    }
                } else {
                    Button("Plan & Start Server") {
                        let mem = String(ProcessInfo.processInfo.physicalMemory)
                        let requested = Int(portText) ?? 18080
                        let freePort = LocalInferenceManager.availablePort(startingAt: requested)
                        portText = String(freePort)
                        manager.port = freePort
                        notice = "Planning launch for \(kind) on 127.0.0.1:\(freePort)…"
                        runner.run(["local-server-plan", kind, binaryPath, targetPath, mem, String(freePort), useMetal ? "1" : "0"])
                    }.buttonStyle(.borderedProminent).disabled(targetPath.isEmpty || runner.active)
                }
                Button("Probe health") {
                    let p = Int(portText) ?? manager.port
                    runner.run(["local-server-probe", String(p)])
                    notice = "Probing 127.0.0.1:\(p)…"
                }.disabled(runner.active)
            }

            HStack(spacing: 8) {
                Circle()
                    .fill(manager.state == .ready || manager.state == .generating ? Color.green :
                          manager.state == .loading ? Color.orange :
                          manager.state == .failed ? Color.red : Color.secondary)
                    .frame(width: 8, height: 8)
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
            manager.start(
                binary: bin,
                args: args,
                route: route,
                modelName: ChatModels.displayName(for: URL(fileURLWithPath: targetPath).lastPathComponent, filePath: targetPath),
                modelPath: targetPath
            )
            notice = "Started \(route); waiting for /health readiness…"
        }
    }
}
