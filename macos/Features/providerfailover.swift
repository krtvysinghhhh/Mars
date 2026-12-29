import Foundation
import SwiftUI
import Security

/// Persisted sampling overrides sent via `--samplers=<json>` and sanitized per
/// provider/model dialect in `mars-core` (`src/provider/registry.rs`).
@MainActor
final class SamplingSettings: ObservableObject {
    static let shared = SamplingSettings()

    @Published var enabled: Bool { didSet { UserDefaults.standard.set(enabled, forKey: "mars.samplers.enabled") } }
    @Published var useTemperature: Bool { didSet { UserDefaults.standard.set(useTemperature, forKey: "mars.samplers.useTemp") } }
    @Published var temperature: Double { didSet { UserDefaults.standard.set(temperature, forKey: "mars.samplers.temp") } }
    @Published var useTopP: Bool { didSet { UserDefaults.standard.set(useTopP, forKey: "mars.samplers.useTopP") } }
    @Published var topP: Double { didSet { UserDefaults.standard.set(topP, forKey: "mars.samplers.topP") } }
    @Published var useTopK: Bool { didSet { UserDefaults.standard.set(useTopK, forKey: "mars.samplers.useTopK") } }
    @Published var topK: Int { didSet { UserDefaults.standard.set(topK, forKey: "mars.samplers.topK") } }
    @Published var usePresence: Bool { didSet { UserDefaults.standard.set(usePresence, forKey: "mars.samplers.usePresence") } }
    @Published var presencePenalty: Double { didSet { UserDefaults.standard.set(presencePenalty, forKey: "mars.samplers.presence") } }
    @Published var useFrequency: Bool { didSet { UserDefaults.standard.set(useFrequency, forKey: "mars.samplers.useFrequency") } }
    @Published var frequencyPenalty: Double { didSet { UserDefaults.standard.set(frequencyPenalty, forKey: "mars.samplers.frequency") } }
    @Published var seedText: String { didSet { UserDefaults.standard.set(seedText, forKey: "mars.samplers.seed") } }

    private init() {
        let d = UserDefaults.standard
        enabled = d.bool(forKey: "mars.samplers.enabled")
        useTemperature = d.object(forKey: "mars.samplers.useTemp") as? Bool ?? true
        temperature = d.object(forKey: "mars.samplers.temp") as? Double ?? 0.7
        useTopP = d.bool(forKey: "mars.samplers.useTopP")
        topP = d.object(forKey: "mars.samplers.topP") as? Double ?? 0.95
        useTopK = d.bool(forKey: "mars.samplers.useTopK")
        topK = d.object(forKey: "mars.samplers.topK") as? Int ?? 40
        usePresence = d.bool(forKey: "mars.samplers.usePresence")
        presencePenalty = d.object(forKey: "mars.samplers.presence") as? Double ?? 0.0
        useFrequency = d.bool(forKey: "mars.samplers.useFrequency")
        frequencyPenalty = d.object(forKey: "mars.samplers.frequency") as? Double ?? 0.0
        seedText = d.string(forKey: "mars.samplers.seed") ?? ""
    }

    func reset() {
        enabled = false
        useTemperature = true
        temperature = 0.7
        useTopP = false
        topP = 0.95
        useTopK = false
        topK = 40
        usePresence = false
        presencePenalty = 0.0
        useFrequency = false
        frequencyPenalty = 0.0
        seedText = ""
    }

    var encodedJSON: String? {
        guard enabled else { return nil }
        var obj = [String: Any]()
        if useTemperature { obj["temperature"] = (temperature * 100).rounded() / 100 }
        if useTopP { obj["top_p"] = (topP * 100).rounded() / 100 }
        if useTopK { obj["top_k"] = min(max(topK, 1), 500) }
        if usePresence { obj["presence_penalty"] = (presencePenalty * 100).rounded() / 100 }
        if useFrequency { obj["frequency_penalty"] = (frequencyPenalty * 100).rounded() / 100 }
        if let seed = UInt64(seedText.trimmingCharacters(in: .whitespacesAndNewlines)) {
            obj["seed"] = seed
        }
        guard !obj.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8),
              text.utf8.count <= 1024 else { return nil }
        return text
    }
}

struct SamplingSettingsSheet: View {
    @ObservedObject var settings = SamplingSettings.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Sampling parameters").font(.title3.weight(.semibold))
                Spacer()
                Button("Reset") { settings.reset() }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Toggle("Enable custom sampling overrides", isOn: $settings.enabled)
            Text("Mars automatically filters unsupported parameters per model dialect (for example, omitting temperature on reasoning models or top-p when Anthropic receives temperature).")
                .font(.caption).foregroundColor(.secondary)
            Group {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Toggle("Temperature", isOn: $settings.useTemperature)
                        Spacer()
                        Text(String(format: "%.2f", settings.temperature)).monospacedDigit().foregroundColor(.secondary)
                    }
                    Slider(value: $settings.temperature, in: 0...2, step: 0.05).disabled(!settings.useTemperature)
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Toggle("Top-P", isOn: $settings.useTopP)
                        Spacer()
                        Text(String(format: "%.2f", settings.topP)).monospacedDigit().foregroundColor(.secondary)
                    }
                    Slider(value: $settings.topP, in: 0...1, step: 0.05).disabled(!settings.useTopP)
                }
                HStack {
                    Toggle("Top-K", isOn: $settings.useTopK)
                    Spacer()
                    Stepper("\(settings.topK)", value: $settings.topK, in: 1...500, step: 5)
                        .disabled(!settings.useTopK)
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Toggle("Presence penalty", isOn: $settings.usePresence)
                        Spacer()
                        Text(String(format: "%.2f", settings.presencePenalty)).monospacedDigit().foregroundColor(.secondary)
                    }
                    Slider(value: $settings.presencePenalty, in: -2...2, step: 0.1).disabled(!settings.usePresence)
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Toggle("Frequency penalty", isOn: $settings.useFrequency)
                        Spacer()
                        Text(String(format: "%.2f", settings.frequencyPenalty)).monospacedDigit().foregroundColor(.secondary)
                    }
                    Slider(value: $settings.frequencyPenalty, in: -2...2, step: 0.1).disabled(!settings.useFrequency)
                }
                HStack {
                    Text("Seed (optional)")
                    TextField("Random", text: $settings.seedText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 140)
                }
            }.disabled(!settings.enabled)
        }
        .padding(20)
        .frame(width: 420)
    }
}

/// Manages Keychain-backed backup API keys (for pre-stream 401/403/429 rotation)
/// and per-provider ordered fallback models (for pre-stream 429/503 failover).
enum ProviderFailoverStore {
    static let maxBackupKeys = 4

    static func backupAddress(_ account: ProviderAccount, index: Int) -> String {
        "fallback.v1|\(index)|\(account.address)"
    }

    static func backupKeys(for account: ProviderAccount) -> [String] {
        var keys = [String]()
        for idx in 1...maxBackupKeys {
            if let key = Credentials.get(backupAddress(account, index: idx)),
               !key.isEmpty,
               CredentialKind.classify(key).permits(account.provider) {
                keys.append(key)
            }
        }
        return keys
    }

    static func backupKeyCount(for account: ProviderAccount) -> Int {
        guard let names = Credentials.accountNames() else { return 0 }
        let set = Set(names)
        return (1...maxBackupKeys).filter { set.contains(backupAddress(account, index: $0)) }.count
    }

    static func saveBackupKey(_ key: String, for account: ProviderAccount, index: Int) -> OSStatus {
        guard (1...maxBackupKeys).contains(index) else { return errSecParam }
        return Credentials.put(backupAddress(account, index: index), key)
    }

    private static func fallbackPrefKey(_ provider: String) -> String {
        "mars.failover.models." + provider
    }

    static func fallbackCSV(for provider: String) -> String {
        UserDefaults.standard.string(forKey: fallbackPrefKey(provider)) ?? ""
    }

    static func setFallbackCSV(_ csv: String, for provider: String) {
        let cleaned = csv
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .prefix(4)
            .joined(separator: ",")
        UserDefaults.standard.set(cleaned, forKey: fallbackPrefKey(provider))
    }
}

struct ProviderFailoverSection: View {
    @ObservedObject var runner: Runner
    let provider: String
    @ViewState private var backupKey = ""
    @ViewState private var backupSlot = 1
    @ViewState private var fallbackCSV = ""
    @ViewState private var notice = ""
    @ViewState private var savedBackupCount = 0

    private var account: ProviderAccount? { ProviderAccount(provider, slot: runner.slot) }

    private func refresh() {
        fallbackCSV = ProviderFailoverStore.fallbackCSV(for: provider)
        savedBackupCount = account.map { ProviderFailoverStore.backupKeyCount(for: $0) } ?? 0
    }

    var body: some View {
        DisclosureGroup("Failover & backup keys") {
            VStack(alignment: .leading, spacing: 10) {
                Text("Fallback models (same provider, comma-separated, max 4)")
                    .font(.caption.weight(.medium))
                HStack {
                    TextField("e.g. claude-sonnet-4-5, claude-haiku-4-5", text: $fallbackCSV)
                        .textFieldStyle(.roundedBorder)
                    Button("Save") {
                        ProviderFailoverStore.setFallbackCSV(fallbackCSV, for: provider)
                        fallbackCSV = ProviderFailoverStore.fallbackCSV(for: provider)
                        notice = fallbackCSV.isEmpty ? "Cleared fallback models." : "Saved fallback chain."
                    }
                }
                if let account {
                    Divider()
                    Text("Backup API keys in Keychain (\(savedBackupCount) saved) — rotated automatically on 401/403/429 before streaming begins.")
                        .font(.caption).foregroundColor(.secondary)
                    HStack {
                        Picker("Slot", selection: $backupSlot) {
                            ForEach(1...ProviderFailoverStore.maxBackupKeys, id: \.self) { i in
                                Text("Backup #\(i)").tag(i)
                            }
                        }.frame(width: 130)
                        SecureField("Paste backup API key", text: $backupKey)
                            .textFieldStyle(.roundedBorder)
                    }
                    HStack {
                        Button("Save backup key") {
                            guard CredentialKind.classify(backupKey).permits(provider) else {
                                notice = "Key format does not match \(provider)."
                                return
                            }
                            let st = ProviderFailoverStore.saveBackupKey(backupKey, for: account, index: backupSlot)
                            backupKey = ""
                            refresh()
                            notice = st == errSecSuccess ? "Saved backup key #\(backupSlot) in Keychain." : "Keychain error \(st)"
                        }.disabled(backupKey.isEmpty)
                        Button("Remove #\(backupSlot)", role: .destructive) {
                            let st = ProviderFailoverStore.saveBackupKey("", for: account, index: backupSlot)
                            refresh()
                            notice = (st == errSecSuccess || st == errSecItemNotFound)
                                ? "Removed backup key #\(backupSlot)."
                                : "Keychain error \(st)"
                        }
                    }
                }
                Divider()
                HStack {
                    Button("Sync model registry (models.dev)") {
                        let cacheDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
                            .appendingPathComponent("Mars", isDirectory: true)
                        if let cacheDir {
                            try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
                            runner.run(["catalog-sync", cacheDir.path])
                            notice = "Syncing model metadata catalog…"
                        }
                    }.disabled(runner.active)
                }
                if !notice.isEmpty {
                    Text(notice).font(.caption).foregroundColor(.secondary)
                }
            }.padding(.top, 6)
        }
        .onAppear(perform: refresh)
        .onChange(of: provider) { _ in backupKey = ""; notice = ""; refresh() }
        .onChange(of: runner.slot) { _ in backupKey = ""; notice = ""; refresh() }
    }
}
