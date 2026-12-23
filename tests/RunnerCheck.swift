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
        runner.run(db + ["export", "session", file + ".mars"])
        try await finish(runner)
        precondition(runner.output == "Exported 3 messages.")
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
