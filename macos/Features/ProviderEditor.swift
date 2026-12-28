import AppKit
import Darwin
import Foundation
import SwiftUI
import Security
import LocalAuthentication
import Network
import CryptoKit
import UniformTypeIdentifiers

struct ProviderEditor: View {
    @ObservedObject var runner: Runner
    @Binding var provider: String
    var useModel: ((String) -> Void)? = nil
    @ViewState private var secret = ""
    @ViewState private var secretDestination: String?
    @ViewState private var connecting = false
    @ViewState private var customBase = ""
    @ViewState private var removing = false
    @ViewState private var saving = false
    @ViewState private var status = ""
    @ViewState private var revealModels = false

    @AppStorage("mars.gatewayBases") private var savedBases = ""
    private var providers: [String] { ModelRoute.routes(provider, saved: savedBases) }
    private var target: Binding<String> {
        Binding(get: { provider }, set: { next in
            if providers.contains(provider) { secret = "" }
            change(next)
        })
    }
    private func change(_ next: String) {
        status = ""
        revealModels = false
        provider = next
        runner.clearCatalog()
    }
    private func write(_ value: String) {
        guard let identity = ProviderAccount(provider, slot: runner.slot) else { return }
        let result = identity.replace(value)
        if let base = ModelRoute.gateway(provider),
           result == errSecSuccess || (value.isEmpty && result == errSecItemNotFound) {
            var bases = savedBases.split(separator: ",").map(String.init).filter { $0 != base }
            if !value.isEmpty || ProviderAccount.Slot.allCases.contains(where: { slot in
                guard let id = ProviderAccount(base, slot: slot) else { return false }
                return Credentials.get(id.address) != nil
            }) { bases.insert(base, at: 0) }
            savedBases = bases.prefix(32).joined(separator: ",")
        }
        secret = ""
        runner.clearCatalog()
        revealModels = false
        status = result == errSecSuccess ? (value.isEmpty ? "Removed from this Mac." : "Saved in Keychain. Check the connection to load models.") : "Keychain error \(result)"
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SecureField("Paste API key", text: $secret)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Provider API key")
                .onChange(of: secret) { value in
                    secretDestination = value.isEmpty || !providers.contains(provider) ? nil : provider
                    if !value.isEmpty { status = ""; revealModels = false }
                }
            if !secret.isEmpty && CredentialKind.classify(secret) == .invalid {
                Text("Use an API key without whitespace or a URL. Session and admin tokens are unsupported.").font(.caption)
            } else if CredentialKind.classify(secret) == .sharedGoogle {
                Text("Google key format. Confirm it was issued for Gemini before connecting.").font(.caption)
                if provider != "gemini" { Button("Choose Gemini") { change("gemini") } }
            } else if CredentialKind.classify(secret) == .perplexity {
                Text("Select your Perplexity API. Each route uses a separate saved key.").font(.caption)
                HStack {
                    Button("Sonar") { change("perplexity") }
                    Button("Orchestrator") { change("perplexity-orchestrator") }
                }
            } else if ModelRoute.hint(secret) == "openai" {
                HStack {
                    Button("Chat Completions") { change("openai") }
                    Button("Responses") { change("openai-responses") }
                }
            } else if let hint = ModelRoute.hint(secret), hint != provider {
                Button("Use suggested provider · \(hint)") { change(hint) }
            } else if !secret.isEmpty && ModelRoute.hint(secret) == nil {
                Text("Select the provider manually. The key format is ambiguous.").font(.caption)
            }
            Picker("Provider", selection: target) {
                if !providers.contains(provider) { Text("Choose a cloud provider").tag(provider) }
                ForEach(providers, id: \.self) { Text($0).tag($0) }
            }
            if providers.contains(provider) {
                Picker("Account", selection: $runner.slot) {
                    ForEach(ProviderAccount.Slot.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.onChange(of: runner.slot) { _ in
                    secret = ""
                    status = ""
                    revealModels = false
                    runner.restoreModels(provider)
                }
            }
            DisclosureGroup("Custom OpenAI-compatible gateway") {
                TextField("https://host.example/v1", text: $customBase)
                Text("Enter a public HTTPS base ending in /v1. Do not include a secret. Saving a key remembers the base address in local preferences. Changing gateways clears the unsaved key.").font(.caption)
                Button("Use this gateway") {
                    guard let base = ModelRoute.gateway(customBase) else { return }
                    secret = ""
                    change(base)
                    customBase = ""
                }.disabled(ModelRoute.gateway(customBase) == nil)
            }
            if providers.contains(provider) {
                if secret.isEmpty {
                    HStack {
                        Button("Check & list models") {
                            status = ""
                            revealModels = true
                            if provider == "opencode" {
                                runner.run(["models", provider, "public"])
                            } else { runner.run(["models", provider, "details"], cloud: provider) }
                        }
                        Button("Saved models") {
                            runner.restoreModels(provider)
                            revealModels = true
                        }
                        Button("Authorize…") {
                            guard let account = ProviderAccount(provider, slot: runner.slot) else { return }
                            Task {
                                let raw = await KeyServices.authorize(Credentials.query(account.address))
                                guard account == ProviderAccount(provider, slot: runner.slot) else { return }
                                status = raw == nil ? "Access denied or key unavailable." : "Access granted."
                            }
                        }
                        Button("Remove…") { removing = true }
                    }
                } else {
                    HStack {
                        if provider != "opencode" {
                            Button("Connect…") { connecting = true }.buttonStyle(.borderedProminent)
                        }
                        Button("Save offline…") { saving = true }
                    }.disabled(!CredentialKind.classify(secret).permits(provider))
                }
                Text("Only \(provider) receives the key. A public catalog alone cannot verify credentials or chat access.")
                    .font(.caption).foregroundColor(.secondary)
            }
            if provider == "openai-responses" {
                Text("OpenAI Responses · Text only. Requests disable response storage. Provider retention rules still apply.").font(.caption)
            } else if provider == "perplexity" {
                Text("Sonar uses the original chat endpoint. If listing is unavailable, save offline and enter the exact Sonar model ID.").font(.caption)
            } else if provider == "perplexity-orchestrator" {
                Text("Orchestrator routes requests through Perplexity to the selected model provider. Choose a text chat model.").font(.caption)
            }
            if !status.isEmpty { Text(status).font(.callout) }
            if revealModels {
                if runner.active {
                    ProgressView().controlSize(.small)
                } else if !runner.errorText.isEmpty {
                    Text(runner.errorText).foregroundColor(.red)
                } else if runner.models.isEmpty {
                    Text("No eligible models returned.")
                } else {
                    if !runner.canUseCatalog(provider) {
                        Text("This list belongs to another provider or account. Test this connection to refresh it.")
                            .foregroundColor(DesignTokens.error).fixedSize(horizontal: false, vertical: true)
                    }
                    Text(runner.catalogStatus).font(.caption)
                    Text("\(runner.models.count) discovered models").font(.caption)
                    ScrollView {
                        LazyVStack(alignment: .leading) {
                            ForEach(runner.models, id: \.self) { id in
                                HStack {
                                    Text(verbatim: id).textSelection(.enabled)
                                    Spacer()
                                    Button("Use") {
                                        guard runner.canUseCatalog(provider) else {
                                            status = "Account changed. Test this connection again."
                                            return
                                        }
                                        ModelRoute.remember(provider, id, slot: runner.slot)
                                        if let useModel { useModel(id); status = "Selected " + id }
                                        else { status = "Selected for new windows." }
                                    }
                                    .disabled(!runner.canUseCatalog(provider))
                                    .accessibilityLabel("Use model \(id)")
                                }
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 110)
                }
            }
        }
        .disabled(runner.active)
        .confirmationDialog("Connect \(runner.slot.rawValue) to \(provider)?", isPresented: $connecting, titleVisibility: .visible) {
            Button("Check catalog and save key") {
                guard CredentialKind.classify(secret).permits(provider) else { return }
                revealModels = true
                runner.run(["models", provider, "details"], cloud: provider, candidate: secret)
                secret = ""
            }
        } message: {
            Text("Send this key only to the selected provider. Replace the saved key if usable model IDs return. A public list does not establish chat access. No prompt will be sent.")
        }
        .onChange(of: runner.catalogAccount) { identity in
            if let identity, let base = ModelRoute.gateway(identity.provider) {
                let rest = savedBases.split(separator: ",").map(String.init).filter { $0 != base }
                savedBases = ([base] + rest).prefix(32).joined(separator: ",")
            }
        }
        .confirmationDialog("Save or replace the \(provider) key for \(runner.slot.rawValue) without checking?", isPresented: $saving, titleVisibility: .visible) {
            Button("Save in Keychain") { if CredentialKind.classify(secret).permits(provider) { write(secret) } }
        }
        .confirmationDialog("Remove the \(runner.slot.rawValue) key for \(provider) from this Mac?", isPresented: $removing) {
            Button("Remove local key", role: .destructive) { write("") }
        }
        .onChange(of: provider) { name in
            if !secret.isEmpty {
                let kind = CredentialKind.classify(secret)
                if kind != .ambiguous && kind.permits(name) { secretDestination = name }
                else if let bound = secretDestination, bound != name { secret = "" }
                else if providers.contains(name) { secretDestination = name }
            }
            revealModels = false
            status = ""
        }
        .onDisappear { secret = ""; customBase = "" }
    }
}
