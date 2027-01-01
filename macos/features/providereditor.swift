import AppKit
import Foundation
import SwiftUI
import Security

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
    @ViewState private var providerSearch = ""
    @ViewState private var categoryFilter = "all"
    @ViewState private var param1 = ""
    @ViewState private var param2 = ""
    @ViewState private var customProtocol = "chat"

    @AppStorage("mars.gatewayBases") private var savedBases = ""
    private var providers: [String] { ModelRoute.routes(provider, saved: savedBases) }
    private var filteredProviders: [String] {
        providers.filter { id in
            let def = ModelRoute.definition(for: id)
            let matchesCat = categoryFilter == "all" || def?.category == categoryFilter || (categoryFilter == "custom" && def == nil)
            let matchesSearch = providerSearch.isEmpty ||
                id.localizedCaseInsensitiveContains(providerSearch) ||
                ModelRoute.display(id).localizedCaseInsensitiveContains(providerSearch)
            return matchesCat && matchesSearch
        }
    }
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
    @ViewState private var port = ""
    @ViewState private var filter = ""
    private var local: Bool { ModelRoute.localPort(provider) != nil }
    private func testLocal() {
        guard let route = ModelRoute.loopback(port), !runner.active else { return }
        let selected = port == ModelRoute.localPort(provider) ? provider : route
        if selected != provider { change(selected) }
        runner.slot = .primary
        revealModels = true
        status = ""
        filter = ""
        runner.run(["models", selected, "details"])
    }
    private var localSetup: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Local server · 127.0.0.1").font(.headline)
            Text("Start the server and enable its OpenAI-compatible API. You can enter a custom port.")
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Text("Port")
                TextField("1–65535", text: $port)
                    .accessibilityLabel("Local server port").frame(width: 90)
                    .onSubmit(testLocal)
                    .onChange(of: port) { _ in revealModels = false; status = "" }
                Button("Test connection", action: testLocal)
                    .disabled(ModelRoute.loopback(port) == nil).buttonStyle(.borderedProminent)
            }
            if ModelRoute.loopback(port) == nil {
                Text("Enter a port from 1 to 65535 without leading zeros.").foregroundColor(DesignTokens.error)
            }
        }
    }
    @ViewBuilder private var credentials: some View {
        let hasSavedKey = ProviderAccount(provider, slot: runner.slot).map {
            Set(Credentials.accountNames() ?? []).contains($0.address)
        } ?? false
        if providers.contains(provider) {
            Picker("Account", selection: $runner.slot) {
                ForEach(ProviderAccount.Slot.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.onChange(of: runner.slot) { _ in
                secret = ""
                status = ""
                revealModels = false
                runner.restoreModels(provider)
            }
            HStack(spacing: 6) {
                Image(systemName: hasSavedKey ? "checkmark.circle.fill" : "circle.dashed")
                    .foregroundColor(hasSavedKey ? DesignTokens.success : DesignTokens.secondaryText)
                Text(hasSavedKey ? "Saved credential in Keychain (\(runner.slot.rawValue))" :
                     "Not connected — enter a key to verify connection and discover models")
                    .foregroundColor(hasSavedKey ? DesignTokens.primaryText : DesignTokens.secondaryText)
            }
            .font(.caption)
        }
        SecureField(hasSavedKey ? "Replace saved API key…" : "Paste API key", text: $secret)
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
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                TextField("Search 74+ providers…", text: $providerSearch).textFieldStyle(.roundedBorder)
                Picker("Category", selection: $categoryFilter) {
                    Text("All").tag("all")
                    Text("Major").tag("major_direct")
                    Text("Cloud").tag("cloud_inference")
                    Text("Enterprise").tag("enterprise")
                    Text("Gateways").tag("gateway")
                    Text("Regional").tag("regional_variant")
                    Text("OAuth").tag("subscription_agent")
                }.frame(width: 140)
            }
            Picker("Provider", selection: target) {
                ForEach(["local","ollama","lmstudio","vllm","sglang"], id: \.self) { id in
                    Text(ModelRoute.display(id)).tag(id)
                }
                if provider.hasPrefix("local:") { Text("Custom local server").tag(provider) }
                if !local && !providers.contains(provider) { Text("Choose a provider").tag(provider) }
                if !local && !filteredProviders.contains(provider) && providers.contains(provider) {
                    Text(ModelRoute.display(provider)).tag(provider)
                }
                ForEach(filteredProviders, id: \.self) { Text(ModelRoute.display($0)).tag($0) }
            }
            if let def = ModelRoute.definition(for: provider),
               (def.requires_region == true || def.requires_project == true || def.requires_deployment == true || def.requires_account_id == true) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Endpoint Configuration").font(.subheadline.weight(.medium))
                    HStack {
                        if def.requires_project == true || def.requires_account_id == true {
                            TextField(def.id == "databricks" ? "Workspace host (e.g. dbc.cloud.databricks.com)" : (def.id == "github-copilot-enterprise" ? "Enterprise domain (e.g. corp.ghe.com)" : (def.requires_account_id == true ? "Account ID" : "Project / Resource")), text: $param1)
                                .textFieldStyle(.roundedBorder)
                        }
                        if def.requires_region == true || def.requires_deployment == true {
                            TextField(def.requires_deployment == true ? "Deployment / Gateway" : "Region (e.g. us-east-1)", text: def.requires_project == true || def.requires_account_id == true ? $param2 : $param1)
                                .textFieldStyle(.roundedBorder)
                        }
                        Button("Apply") {
                            let base = def.id
                            let combined = param2.isEmpty ? "\(base)@\(param1.trimmingCharacters(in: .whitespaces))" : "\(base)@\(param1.trimmingCharacters(in: .whitespaces))/\(param2.trimmingCharacters(in: .whitespaces))"
                            if ModelRoute.isSupportedCloudRoute(combined) { change(combined) }
                        }.disabled(param1.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    if def.auth == "aws-sigv4" {
                        Text("Use AWS access_key:secret_key[:session_token] or JSON credentials.").font(.caption).foregroundColor(.secondary)
                    } else if def.auth == "gcp-adc" {
                        Text("Paste a Google Cloud OAuth2 / ADC access token (`gcloud auth print-access-token`).").font(.caption).foregroundColor(.secondary)
                    } else if def.device_code == true {
                        Text("Supports Device Code OAuth or direct bearer token.").font(.caption).foregroundColor(.secondary)
                    }
                }.padding(10).obsidianPanel(DesignTokens.well)
            }
            if local { localSetup }
            else if providers.contains(provider) { credentials }
            DisclosureGroup("Custom cloud gateway (OpenAI / Responses / Anthropic / Gemini)") {
                Picker("Protocol", selection: $customProtocol) {
                    Text("OpenAI Chat (/v1)").tag("chat")
                    Text("OpenAI Responses (/v1)").tag("responses")
                    Text("Anthropic Messages (/v1)").tag("claude")
                    Text("Google Gemini (/v1beta)").tag("gemini")
                }.pickerStyle(.segmented)
                TextField(customProtocol == "gemini" ? "https://host.example/v1beta" : "https://host.example/v1", text: $customBase)
                Text("Enter a public HTTPS base ending in /v1 (or /v1beta for Gemini). Do not include a secret. Saving a key remembers the base address in local preferences.").font(.caption)
                Button("Use this gateway") {
                    let route: String?
                    switch customProtocol {
                    case "responses": route = ModelRoute.gateway(customBase).map { "custom-responses:" + $0 }
                    case "claude": route = ModelRoute.gateway(customBase).map { "custom-claude:" + $0 }
                    case "gemini": route = customBase.hasPrefix("https://") && customBase.hasSuffix("/v1beta") ? "custom-gemini:" + customBase : nil
                    default: route = ModelRoute.gateway(customBase)
                    }
                    guard let valid = route else { return }
                    secret = ""
                    change(valid)
                    customBase = ""
                }.disabled(customProtocol == "gemini" ? !(customBase.hasPrefix("https://") && customBase.hasSuffix("/v1beta")) : ModelRoute.gateway(customBase) == nil)
            }
            if providers.contains(provider) {
                if secret.isEmpty {
                    HStack {
                        Button("Test connection") {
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
                    }
                    HStack {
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
                            Button("Test and save…") { connecting = true }.buttonStyle(.borderedProminent)
                        }
                        Button("Save offline…") { saving = true }
                    }.disabled(!CredentialKind.classify(secret).permits(provider))
                }
                Text("Only \(provider) receives the key. A public catalog alone cannot verify credentials or chat access.")
                    .font(.caption).foregroundColor(.secondary)
                ProviderFailoverSection(runner: runner, provider: provider)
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
                    ProgressView("Testing connection…").controlSize(.small)
                } else if !runner.errorText.isEmpty {
                    Text(runner.errorText).foregroundColor(DesignTokens.error).fixedSize(horizontal: false, vertical: true)
                } else if runner.models.isEmpty {
                    Text("No eligible models returned.")
                } else {
                    if !runner.canUseCatalog(provider) {
                        Text("This list belongs to another provider or account. Test this connection to refresh it.")
                            .foregroundColor(DesignTokens.error).fixedSize(horizontal: false, vertical: true)
                    }
                    Text(runner.catalogStatus).font(.caption)
                    Text("\(runner.models.count) discovered models").font(.caption)
                    TextField("Filter models", text: $filter).textFieldStyle(.roundedBorder)
                    let matches = runner.models.filter { filter.isEmpty || $0.localizedCaseInsensitiveContains(filter) }
                    if matches.isEmpty { Text("No matching models. Try another filter.") }
                    ScrollView {
                        LazyVStack(alignment: .leading) {
                            ForEach(matches, id: \.self) { id in
                                HStack {
                                    Text(verbatim: id).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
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
                    }.frame(height: min(224, CGFloat(max(1, matches.count)) * 40 + 12))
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
        .confirmationDialog("Remove the \(runner.slot.rawValue) key for \(ModelRoute.display(provider)) from this Mac?", isPresented: $removing, titleVisibility: .visible) {
            Button("Remove saved key", role: .destructive) { write("") }
        } message: {
            Text("Removes only the saved \(runner.slot.rawValue) credential for \(ModelRoute.display(provider)) from Keychain on this Mac. Saved conversations, local models, and other accounts are kept.")
        }
        .onAppear { port = ModelRoute.localPort(provider) ?? "" }
        .onChange(of: provider) { name in
            filter = ""
            port = ModelRoute.localPort(name) ?? ""
            if name.hasPrefix("local:") && (runner.active || runner.catalogRoute == name) { return }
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
