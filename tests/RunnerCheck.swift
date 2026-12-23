import Foundation
import Darwin

// Built separately from the app. Only a disposable database and loopback are used.
@main
struct RunnerCheck {
    @MainActor
    static func main() async throws {
        signal(SIGPIPE, SIG_IGN)
        let runner = Runner()
        let file = CommandLine.arguments[1]
        let db = ["db", file, "demo"]
        let provider = CommandLine.arguments[2]
        let chat = ["chat", file, "demo", "session", provider, "fixture"]
        runner.run(chat, input: "refuse", cloud: "openai")
        precondition(!runner.active && runner.output == "Provider does not match the selected credential.")
        runner.run(db + ["remember", "blocked"], input: "refuse", cloud: "openai")
        precondition(!runner.active && runner.output == "Unexpected provider credential.")
        runner.run(["init", file])
        try await finish(runner)
        precondition(runner.output == "Encrypted storage created.")
        runner.run(db + ["create", "session"])
        try await finish(runner)
        precondition(runner.output.trimmingCharacters(in: .whitespacesAndNewlines) == "true")
        runner.run(["models", provider])
        try await finish(runner)
        precondition(runner.models == ["fixture"])
        runner.run(chat, input: "one")
        try await finish(runner)
        precondition(runner.output == "reply 🌙")
        precondition(runner.usage == "Reported tokens · input 5 · output 3 · total 8")
        runner.run(chat + ["--history"], input: "two")
        for _ in 0..<500 {
            if runner.output == "partial" || !runner.active { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        precondition(runner.active && runner.output == "partial")
        runner.stop()
        try await finish(runner)
        runner.run(db + ["draft", "session"])
        try await finish(runner)
        precondition(runner.output.trimmingCharacters(in: .whitespacesAndNewlines) == "\"partial\"")
        runner.run(db + ["discard", "session"])
        try await finish(runner)
        let notes = URL(fileURLWithPath: file).deletingLastPathComponent().appendingPathComponent("notes.md")
        runner.run(["attachment", notes.deletingLastPathComponent().path, notes.lastPathComponent])
        try await finish(runner)
        guard let copy = runner.attachment else { fatalError("No preview") }
        precondition(runner.output == copy)
        try "mutated".write(to: notes, atomically: true, encoding: .utf8)
        let temporary = ["ask", provider, "fixture"]
        runner.sendChat(temporary, prompt: "review", approved: nil)
        precondition(!runner.active && runner.attachment == copy)
        runner.sendChat(temporary, prompt: "review", approved: copy)
        try await finish(runner)
        precondition(runner.attachment == nil && runner.output == "reply 🌙")
        precondition(runner.usage == "Reported tokens · input 5 · output 3 · total 8")
        runner.run(temporary, input: "whitespace")
        try await finish(runner)
        precondition(runner.output == "  indented 🌙\n\n")
        runner.run(db + ["export", "session", file + ".mars"])
        try await finish(runner)
        precondition(runner.output == "Exported 3 messages.")
        let dir = URL(fileURLWithPath: file).deletingLastPathComponent()
        let model = dir.appendingPathComponent("probe.gguf").path
        let executable = dir.appendingPathComponent("llama-cli").path
        let q4 = dir.appendingPathComponent("q4.gguf").path
        let q6 = dir.appendingPathComponent("q6.gguf").path
        runner.run(["gguf-select", "8589934592", q4, q6])
        try await finish(runner)
        precondition(runner.localModel == q6 && runner.output.contains("Q6_K"))
        runner.run(["gguf-select", "1024", q4, q6])
        try await finish(runner)
        precondition(runner.localModel.isEmpty)
        runner.run(["gguf-plan", model, "8589934592"])
        try await finish(runner)
        precondition(runner.output.contains("2048 tokens"))
        runner.run(["gguf-stdin", executable, model, "8589934592", "cpu"], input: "pipe only")
        for _ in 0..<500 {
            if runner.output == "worker-ready" || !runner.active { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        precondition(runner.active && runner.output == "worker-ready")
        let other = Runner()
        let next = ["gguf-stdin", executable, q6, "8589934592", "cpu"]
        other.run(next, input: "restart")
        precondition(!other.active && other.output.contains("another window"))
        runner.stop()
        try await finish(runner)
        other.run(next, input: "restart")
        try await finish(other)
        precondition(other.output == "restarted")
        runner.run(["verify", file])
        try await finish(runner)
        precondition(runner.output == "Vault checks passed.")
        print("Swift runner integration passed")
    }

    @MainActor
    static func finish(_ runner: Runner) async throws {
        for _ in 0..<800 {
            if !runner.active { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        runner.stop()
        fatalError("Timed out waiting for helper")
    }
}
