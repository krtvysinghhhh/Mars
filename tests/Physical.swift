// Compiled into the optimized, isolated benchmark only. No Keychain or cloud path.
import AppKit
import Darwin
import SwiftUI

extension RunnerCheck {
    private enum ProbeFailure: Error { case setup, timeout, workload }
    @MainActor private static var phase = "launch"

    @MainActor private static func mark(_ event: String, metrics: [String: Double] = [:]) {
        var fields: [String: Any] = [
            "phase": phase, "event": event, "thermal": ProcessInfo.processInfo.thermalState.rawValue,
            "metrics": metrics
        ]
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        if status == KERN_SUCCESS {
            fields["compressed"] = info.compressed
            fields["virtual"] = info.virtual_size
            fields["footprint"] = info.phys_footprint
        }
        var data = try! JSONSerialization.data(withJSONObject: fields)
        data.append(10)
        FileHandle.standardOutput.write(data)
    }

    @MainActor private static func begin(_ name: String) {
        phase = name
        mark("begin")
    }

    private static func uptime() -> Double { ProcessInfo.processInfo.systemUptime }

    @MainActor private static func settle(_ runner: Runner, seconds: Double = 25) async throws {
        guard runner.active else { throw ProbeFailure.workload }
        let deadline = uptime() + seconds
        while runner.active && uptime() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        if runner.active {
            runner.stop()
            throw ProbeFailure.timeout
        }
        guard runner.errorText.isEmpty else { throw ProbeFailure.workload }
    }

    @MainActor private static func run(_ runner: Runner, _ args: [String], _ input: String = "") async throws {
        runner.run(args, input: input)
        try await settle(runner)
    }

    @MainActor private static func infer(_ runner: Runner, route: String, model: String, cancel: Bool) async throws {
        begin(cancel ? "cancellation" : "inference")
        let start = uptime()
        let text = cancel ? "List the first 50 prime numbers with explanations." : "Write one short haiku about Mars."
        if route == "offline" {
            let args = CommandLine.arguments
            guard args.count == 9 else { throw ProbeFailure.setup }
            runner.run(["gguf-stdin", args[7], args[8], String(ProcessInfo.processInfo.physicalMemory), "cpu"], input: text)
        } else {
            runner.run(["ask", route, model], input: text)
        }
        while runner.active && runner.output.isEmpty && uptime() - start < 100 {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        let first = uptime()
        guard !runner.output.isEmpty else { runner.stop(); throw ProbeFailure.timeout }
        if cancel {
            guard runner.active && runner.generation == .streaming else { throw ProbeFailure.workload }
            runner.stop()
            while runner.active && uptime() - first < 10 { try await Task.sleep(nanoseconds: 5_000_000) }
            guard !runner.active && runner.generation == .cancelled else { throw ProbeFailure.timeout }
            mark("end", metrics: ["stop_ms": (uptime() - first) * 1000])
            runner.errorText = ""
        } else {
            if runner.active { try await settle(runner, seconds: 100) }
            guard runner.generation == .completed && runner.errorText.isEmpty else { throw ProbeFailure.workload }
            let elapsed = uptime() - start
            var metrics = ["first_visible_ms": (first - start) * 1000, "wall_ms": elapsed * 1000]
            // Use only provider-reported output counts, never bytes or pipe chunks.
            for part in runner.usage.components(separatedBy: " · ") where part.hasPrefix("output ") {
                if let tokens = Double(part.dropFirst(7)), tokens > 0 {
                    metrics["output_tokens"] = tokens
                    metrics["end_to_end_tokens_per_second"] = tokens / elapsed
                }
            }
            mark("end", metrics: metrics)
        }
    }

    @MainActor private static func protocols(_ runner: Runner, _ db: [String], _ root: URL, _ port: String) async throws {
        guard let route = ModelRoute.loopback(port) else { throw ProbeFailure.setup }
        begin("agent_fixture")
        runner.modelInfo["fixture"] = Runner.ModelInfo(context: 128000, input: nil, output: 1024,
            tools: true, structured: nil, reasoning: nil, image: nil, file: nil, efforts: nil)
        let args = ["agent", db[1], db[2], "agent", route, "fixture"]
        try await run(runner, args + ["start", root.path], "agent-cancel-run please")
        guard let agent = runner.agent, agent.state == "awaiting_approval",
              agent.pending.first?.name == "write_file" else { throw ProbeFailure.workload }
        try await run(runner, args + ["cancel", agent.run])
        guard runner.agent?.state == "cancelled",
              !FileManager.default.fileExists(atPath: root.appendingPathComponent("never.txt").path)
        else { throw ProbeFailure.workload }
        mark("end")
        begin("mcp_fixture")
        try await run(runner, db + ["mcp-add", "probe", "probe", "http", "http://127.0.0.1:" + port + "/mcp", "[]"])
        try await run(runner, db + ["mcp-check", "probe"])
        guard runner.agentStatus.contains("mcp__probe__second") else { throw ProbeFailure.workload }
        try await run(runner, db + ["mcp-remove", "probe"])
        mark("end")
    }

    @MainActor static func physical() async throws {
        do { try await measure() }
        catch {
            mark("failed")
            exit(1)
        }
    }

    @MainActor private static func measure() async throws {
        let args = CommandLine.arguments
        guard (args.count == 7 || args.count == 9), args[2] == "--footprint", let seconds = Int(args[3]),
              (0...3600).contains(seconds) else { throw ProbeFailure.setup }
        let fixture = args[4], port = args[5], model = args[6]
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.finishLaunching()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        guard let resolved = Darwin.realpath(root.path, nil) else { throw ProbeFailure.setup }
        defer { free(resolved) }
        let dir = URL(fileURLWithPath: String(cString: resolved))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 920, height: 620),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = NSHostingView(rootView: Workspace(home: dir))
        window.contentView = view
        for _ in 0..<300 {
            view.layoutSubtreeIfNeeded()
            if mountedRunner != nil { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        guard let runner = mountedRunner, !window.isVisible, !runner.active else { throw ProbeFailure.setup }
        mark("end")
        let heartbeat = Task { @MainActor in
            while !Task.isCancelled {
                let before = uptime()
                do { try await Task.sleep(nanoseconds: 500_000_000) } catch { return }
                mark("heartbeat", metrics: ["actor_gap_ms": (uptime() - before) * 1000])
            }
        }
        defer { heartbeat.cancel() }
        begin(port == "-" ? "idle" : "idle_with_server")
        try await Task.sleep(nanoseconds: 2_000_000_000)
        mark("end")
        begin("setup")
        let file = dir.appendingPathComponent("probe.mars").path
        let db = ["db", file, "bench"]
        let setup = Runner()
        try await run(setup, ["init", file])
        guard setup.output == "Encrypted storage created." else { throw ProbeFailure.setup }
        for id in ["left", "right", "agent"] {
            try await run(setup, db + ["create", id])
            try await run(setup, db + ["append", id, "user"], id)
        }
        let samples = try sampleDocuments()
        let pdf = dir.appendingPathComponent("sample.pdf"), png = dir.appendingPathComponent("sample.png")
        try samples.pdf.write(to: pdf)
        try samples.png.write(to: png)
        if port != "-" {
            guard let route = ModelRoute.loopback(port), ModelRoute.validModel(model),
                  model.lowercased().contains("bonsai") else { throw ProbeFailure.setup }
            try await run(runner, ["models", route])
            guard runner.models.contains(model) else { throw ProbeFailure.setup }
        }
        mark("end")
        let start = uptime()
        var cycle = 0
        repeat {
            cycle += 1
            begin("long_history")
            runner.timeline = try autoreleasepool {
                let rows: [[Any]] = (1...1000).map {
                    [$0, $0.isMultiple(of: 2) ? "assistant" : "user", String(repeating: "Example **content**. ", count: 16), false]
                }
                return try JSONDecoder().decode([Runner.TimelineMessage].self,
                    from: JSONSerialization.data(withJSONObject: rows))
            }
            for dark in [false, true, false] {
                window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                window.setContentSize(dark ? NSSize(width: 1280, height: 840) : NSSize(width: 920, height: 620))
                view.layoutSubtreeIfNeeded()
                try await Task.sleep(nanoseconds: 400_000_000)
                guard runner.timeline.count == 1000 && !window.isVisible else { throw ProbeFailure.workload }
            }
            mark("end")
            begin("switching")
            for id in ["left", "right", "left", "right"] {
                try await run(runner, db + ["timeline", id, String(Int64.max)])
                guard runner.timeline.count == 1 && runner.timeline.first?.body == id else { throw ProbeFailure.workload }
            }
            mark("end")
            for (name, url) in [("pdf", pdf), ("ocr", png)] {
                begin(name)
                runner.stage([url])
                do {
                    try await settle(runner)
                    guard runner.copies.count == 1 && runner.copies[0].localizedCaseInsensitiveContains("SAMPLE")
                    else { throw ProbeFailure.workload }
                    mark("end")
                } catch {
                    mark("failed")
                    guard !runner.active else { throw error }
                    runner.errorText = ""
                }
                runner.clearAttachment()
            }
            begin("automation")
            let id = "job-\(cycle)"
            try await run(runner, db + ["automation-create", id, id, "once", "60", "0", "UTC", "coalesce", "1", "true"], "Synthetic review")
            try await run(runner, db + ["automation-tick"])
            try await run(runner, db + ["tasks"])
            guard let task = runner.tasks.first, task.label == "waiting", task.excerpt == "Synthetic review"
            else { throw ProbeFailure.workload }
            try await run(runner, db + ["finish", String(task.id), "cancelled"], "Reviewed")
            try await run(runner, db + ["automation-remove", id])
            mark("end")
            if fixture != "-" { try await protocols(runner, db, dir, fixture) }
            if args.count == 9 {
                try await infer(runner, route: "offline", model: model, cancel: false)
                try await infer(runner, route: "offline", model: model, cancel: true)
            } else if let route = ModelRoute.loopback(port) {
                try await infer(runner, route: route, model: model, cancel: false)
                try await infer(runner, route: route, model: model, cancel: true)
            }
            begin("cleanup")
            try await run(runner, ["verify", file])
            guard runner.output == "Vault checks passed." else { throw ProbeFailure.workload }
            runner.timeline = []
            try await Task.sleep(nanoseconds: 1_000_000_000)
            mark("end")
            let remaining = Double(seconds) - (uptime() - start)
            if remaining > 0 {
                begin("idle_between_cycles")
                try await Task.sleep(nanoseconds: UInt64(min(30, remaining) * 1_000_000_000))
                mark("end")
            }
        } while uptime() - start < Double(seconds)
        phase = "shutdown"
        mark("finished", metrics: ["cycles": Double(cycle), "workload_seconds": uptime() - start])
    }
}
