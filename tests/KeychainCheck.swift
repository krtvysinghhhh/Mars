import Darwin
import Foundation
import Security

#if MARS_KEYCHAIN_TEST
@main
struct KeychainCheck {
    @MainActor
    static func perform(_ runner: Runner, _ args: [String], input: String = "") async throws -> String {
        runner.run(args, input: input)
        for _ in 0..<1000 {
            if !runner.active { return runner.output.trimmingCharacters(in: .whitespacesAndNewlines) }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        runner.stop()
        fatalError("Helper timeout")
    }

    @MainActor
    static func main() async throws {
        signal(SIGPIPE, SIG_IGN)
        let args = CommandLine.arguments
        precondition(args.count == 4 && UUID(uuidString: args[1]) != nil)
        precondition(ProcessInfo.processInfo.environment["RUNNER_ENVIRONMENT"] == "github-hosted")
        let root = URL(fileURLWithPath: args[2], isDirectory: true)
        let file = root.appendingPathComponent("vault.mars").path
        let backup = root.appendingPathComponent("backup.mars").path
        let restored = root.appendingPathComponent("restored.mars").path
        let runner = Runner()
        let token = "synthetic-" + args[1]
        let account = "test-" + args[1]
        let primary = ProviderAccount("openai", slot: .primary)!
        let work = ProviderAccount("openai", slot: .work)!
        let unrelated = ProviderAccount("anthropic", slot: .work)!
        switch args[3] {
        case "create":
            precondition(primary.replace(token) == errSecSuccess)
            precondition(work.replace(token + "-work") == errSecSuccess)
            let records = try JSONDecoder().decode([String:Runner.ModelInfo].self, from: Data(#"{"fixture":{"context":4096}}"#.utf8))
            precondition(Runner.Snapshot.save(records, for: primary, token: token))
            precondition(!Runner.Snapshot.save(records, for: work, token: token))
            precondition(Credentials.get(unrelated.address) == nil)
            precondition(VaultKey.read(create: false) == nil)
            precondition(Credentials.get(account) == nil)
            precondition(Credentials.put(account, token) == errSecSuccess)
            let initialized = try await perform(runner, ["init", file])
            precondition(initialized == "Encrypted storage created.")
            let created = try await perform(runner, ["db", file, "demo", "create", "fixture"])
            precondition(created == "true")
            let saved = try await perform(runner, ["db", file, "demo", "remember", "fixture"], input: token)
            precondition(saved == "Preference saved.")
            let copied = try await perform(runner, ["backup", file, backup])
            precondition(copied.hasPrefix("Encrypted backup verified."))
        case "reopen":
            let groups = ProviderAccount.grouped(Credentials.accountNames() ?? [])
            precondition(groups.count == 1 && groups.first?.1 == [primary, work])
            runner.slot = .primary
            runner.restoreModels("openai")
            precondition(runner.models == ["fixture"] && runner.modelInfo["fixture"]?.context == 4096)
            runner.slot = .work
            runner.restoreModels("openai")
            precondition(runner.models.isEmpty && Credentials.get(work.address) == token + "-work")
            guard let approval = Runner.CloudConsent(primary) else { fatalError("Approval failed") }
            precondition(approval.permits(primary, token: token))
            precondition(!approval.permits(work, token: token))
            precondition(primary.replace(token + "-rotated") == errSecSuccess)
            precondition(!approval.permits(primary, token: token + "-rotated"))
            precondition(Runner.Snapshot.read(primary) == nil && Credentials.get(work.address) == token + "-work")
            precondition(Credentials.get(account) == token)
            guard let key = VaultKey.read(create: false) else { fatalError("Key missing on restart") }
            precondition(key.count == 32 && key == VaultKey.read(create: true))
            let original = try await perform(runner, ["db", file, "demo", "recall", "fixture"])
            precondition(original == "\"\(token)\"")
            let status = try await perform(runner, ["restore", backup, restored])
            precondition(status.hasPrefix("Restored to a separate encrypted vault."))
            let recalled = try await perform(runner, ["db", restored, "demo", "recall", "fixture"])
            precondition(recalled == original)
            precondition(Credentials.put(account, token + "-updated") == errSecSuccess)
            precondition(Credentials.get(account) == token + "-updated")
        case "cleanup":
            for id in [primary, work] {
                precondition([errSecSuccess, errSecItemNotFound].contains(id.replace("")))
                precondition(Credentials.get(id.address) == nil && Credentials.data(id.catalog) == nil)
            }
            let providerStatus = Credentials.put(account, "")
            let vaultStatus = SecItemDelete(VaultKey.item as CFDictionary)
            precondition([errSecSuccess, errSecItemNotFound].contains(providerStatus))
            precondition([errSecSuccess, errSecItemNotFound].contains(vaultStatus))
            precondition(Credentials.get(account) == nil && VaultKey.read(create: false) == nil)
        default:
            fatalError("Unknown test operation")
        }
        print("Keychain check passed for " + args[3])
    }
}
#endif
