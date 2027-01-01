import Foundation
import Darwin
import SwiftUI
import AppKit

func throwsBackup<T>(_ body: () throws -> T) -> AccountBackupError? {
    do { _ = try body(); return nil }
    catch let error as AccountBackupError { return error }
    catch { return nil }
}

// The default suite uses only a disposable database and loopback.
@main
struct RunnerCheck {
    @MainActor
    static func main() async throws {
        signal(SIGPIPE, SIG_IGN)
        precondition(!ChatModels.compatible("gemini", "antigravity-preview-05-2026"))
        precondition(!ChatModels.compatible("gemini", "deep-research-preview-04-2026"))
        precondition(ChatModels.compatible("gemini", "gemini-2.5-flash"))
        precondition(!ChatModels.compatible("openai", "text-embedding-3-small"))
        precondition(ChatModels.displayName(for: "GGUF-SmolLM2-135M-Q4_K_M-abcdef012345") == "SMOLLM2 135M Q4 K M")
        #if MARS_PHYSICAL
        if CommandLine.arguments.dropFirst().first == "--physical" {
            try await physical()
            return
        }
        #endif
        if CommandLine.arguments.dropFirst() == ["--contrast"] {
            try checkThemeContrast()
            return
        }
        try checkThemeContrast()
        let keyBytes = Data(0..<32)
        precondition(VaultKey.normalize(keyBytes) == keyBytes)
        precondition(VaultKey.normalize(VaultKey.hexString(keyBytes)) == keyBytes)
        precondition(VaultKey.normalize(Data(repeating: 43, count: 64)) == nil)
        precondition(VaultKey.normalize(Data(repeating: 48, count: 63)) == nil)
        precondition(Workspace.greeting == "Welcome")
        precondition(ComposerModel.label("google/gemini-hydrogen") == "gemini hydrogen")
        precondition(ComposerModel.label("openai/gpt-6-astra-release-test") == "GPT 6 astra release…")
        precondition(ComposerModel.efforts(route: "openrouter", advertised: ["max", "bogus", "low", "low"]) == ["low", "max"])
        precondition(ComposerModel.efforts(route: "gemini", advertised: ["low", "high"]) == ["low", "high"])
        precondition(ComposerModel.efforts(route: "", advertised: ["low", "high"]).isEmpty)
        precondition(!Workspace.needsSendReview(cloud: true, textAttachment: false, media: false, history: false, agent: false))
        precondition(Workspace.needsSendReview(cloud: true, textAttachment: false, media: true, history: false, agent: false))
        precondition(Workspace.needsSendReview(cloud: true, textAttachment: false, media: false, history: true, agent: false))
        precondition(Workspace.needsSendReview(cloud: true, textAttachment: false, media: false, history: false, agent: true))
        precondition(Workspace.needsSendReview(cloud: false, textAttachment: true, media: false, history: false, agent: false))
        precondition(AccountService.origin("https://example.com") != nil)
        precondition(AccountService.origin("http://example.com") == nil)
        precondition(AccountService.origin("https://localhost") == nil)
        precondition(AccountService.origin("https://example.com/path") == nil)
        precondition(AccountService.providers == ["google", "github"])
        let code = String(repeating: "a", count: 32)
        let state = String(repeating: "b", count: 43)
        let firebase = FirebaseIdentity(key: "test", client: "demo.apps.googleusercontent.com", scheme: "com.googleusercontent.apps.demo")
        let firebaseCallback = firebase.redirect + "?code=abcd&state=" + state
        precondition((try? firebase.googleCode(URL(string: firebaseCallback)!, state: state)) == "abcd")
        for bad in [firebaseCallback + "&state=evil", firebaseCallback + "&code=b", firebaseCallback + "#fragment", firebaseCallback + "&error=denied",
                    firebaseCallback.replacingOccurrences(of: "oauthredirect", with: "other")] {
            precondition((try? firebase.googleCode(URL(string: bad)!, state: state)) == nil)
        }
        precondition((try? firebase.googleCode(URL(string: firebaseCallback)!, state: "wrong")) == nil)
        precondition(FirebaseIdentity.form(["code":"a+b&c=d"]) == "code=a%2Bb%26c%3Dd")
        let startURL = firebase.googleStart(state: state, verifier: state)!
        precondition(startURL.host == "accounts.google.com" && startURL.absoluteString.contains("code_challenge_method=S256"))
        let redirect = AccountService.callback + "?code=" + code + "&state=" + state
        precondition(AccountService.code(URL(string: redirect)!, state: state) == code)
        precondition(AccountService.code(URL(string: redirect)!, state: "different") == nil)
        precondition(AccountService.code(URL(string: redirect + "&code=" + code)!, state: state) == nil)
        precondition(AccountService.code(URL(string: redirect.replacingOccurrences(of: "/complete", with: "/other"))!, state: state) == nil)
        precondition(AccountService.code(URL(string: redirect + "#fragment")!, state: state) == nil)
        let base = AccountService.origin("https://example.com")!
        let validSession = AccountService.Session(origin: base.absoluteString, token: String(repeating: "a", count: 64), provider: "google", expires: 1000)
        precondition(validSession.valid(for: base, now: Date(timeIntervalSince1970: 1)))
        precondition(!validSession.valid(for: base, now: Date(timeIntervalSince1970: 1001)))
        precondition(!validSession.valid(for: URL(string: "https://other.example.com")!, now: Date(timeIntervalSince1970: 1)))
        precondition(ShareExcerpt.checked("A harmless explanation.") == "A harmless explanation.")
        precondition(ShareExcerpt.checked("Credential: sk-" + String(repeating: "x", count: 32)) == nil)
        precondition(ShareExcerpt.checked("Open /Users/example/private.txt") == nil)
        precondition(ShareExcerpt.checked("Open /etc/config/file") == nil)
        precondition(ShareExcerpt.checked("password: secret") == nil)
        precondition(ShareExcerpt.checked(String(repeating: "a", count: 24001)) == nil)
        precondition(PublicShare(id: code).valid && !PublicShare(id: "../private").valid)
        print("Composer review gates, supported reasoning, validated auth callback and share content checks passed")

        precondition(HubFit.assess(size: 1_200_000_000, memory: 8_000_000_000, disk: 100_000_000_000).symbol == "checkmark.circle")
        precondition(HubFit.assess(size: 40_000_000_000, memory: 8_000_000_000, disk: 100_000_000_000).symbol == "xmark.circle")
        precondition(HubFit.assess(size: 1_000_000_000, memory: 8_000_000_000, disk: 10).label == "Not enough disk")
        precondition(HubFit.assess(size: nil, memory: 8_000_000_000, disk: nil).symbol == "questionmark.circle")
        precondition(Runner.isVaultFailure(VaultKey.unavailable))
        precondition(Runner.isVaultFailure("Private storage unavailable. Check the key, file integrity and destination."))
        precondition(!Runner.isVaultFailure("Provider unavailable"))
        precondition(Workspace.width(30, available: 1280) == 60)
        precondition(Workspace.width(230, available: 1280) == 230)
        precondition(Workspace.width(900, available: 1600) == 420)
        precondition(Workspace.width(0, available: 1280) == 260)
        let home = Workspace(home: FileManager.default.temporaryDirectory)
        precondition(home.sections.map(\.name) == ["Marsian", "Memory", "Files", "Projects", "Plugins", "Models", "Terminal"])
        precondition(home.sections.map(\.symbol) == ["sparkles", "brain", "doc.on.doc",
                                                     "folder.badge.plus", "puzzlepiece.extension", "cpu", "terminal"])
        let pluginJSON = #"[{"id":"source-stats","name":"Source Stats","description":"Counts","version":"1.0.0","installed_version":2,"enabled":true,"checksum":"abc","permissions":["files.read"],"tools":["count"]}]"#
        let plugins = try JSONDecoder().decode([PluginSummary].self, from: Data(pluginJSON.utf8))
        precondition(plugins.first?.installedVersion == 2 && plugins.first?.tools == ["count"])
        let hubJSON = #"{"id":"unsloth/Qwen3.5-2B-GGUF","author":"unsloth","license":"apache-2.0","params_b":2.0,"files":[{"name":"Qwen3.5-2B-Q4_K_M.gguf","size":1280835840,"sha256":"aaf4","params_b":2.0}]}"#
        let hub = try JSONDecoder().decode(HubDetail.self, from: Data(hubJSON.utf8))
        precondition(hub.files?.first?.size == 1_280_835_840 && hub.paramsB == 2.0)
        precondition(RouterAuthorization.challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk") ==
                     "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        let callback = "GET /mars/session?code=test HTTP/1.1\r\nHost: localhost:1234\r\n\r\n"
        precondition(RouterAuthorization.code(callback, port: 1234, state: "session") == "test")
        precondition(RouterAuthorization.code(callback, port: 1234, state: "wrong") == nil)
        precondition(RouterAuthorization.code(callback, port: 1235, state: "session") == nil)
        let duplicate = callback.replacingOccurrences(of: "test", with: "test&code=two")
        precondition(RouterAuthorization.code(duplicate, port: 1234, state: "session") == nil)
        await checkRedemption()
        try await checkRepositoryAttachments()
        let domain = "dev.mars.test." + UUID().uuidString
        let prefs = UserDefaults(suiteName: domain)!
        defer { prefs.removePersistentDomain(forName: domain) }
        prefs.set("fixture-model", forKey: "lastModel")
        prefs.set("local|fixture-model,ollama|fixture-model-v2", forKey: "recentModels")
        prefs.set("gemini|fixture-model|Work,openai|real", forKey: "mars.favoriteModels")
        ModelRoute.cleanSelections(prefs)
        precondition(prefs.string(forKey: "lastModel") == nil)
        precondition(prefs.string(forKey: "recentModels") == "ollama|fixture-model-v2")
        precondition(prefs.string(forKey: "mars.favoriteModels") == "openai|real")
        let theme = MarsTheme(prefs: prefs)
        theme.state.style = .custom
        theme.palette.density = 1.2
        theme.palette.glow = 0x1555FF
        theme.state.style = .black
        precondition(theme.palette.main == 0 && theme.palette.intensity == 0)
        theme.state.style = .custom
        let restored = MarsTheme(prefs: prefs)
        precondition(restored.spacing == 1.2 && restored.palette.glow == 0x1555FF)
        precondition(Set(ModelRoute.cloud).count == ModelRoute.cloud.count && ModelRoute.cloud.contains("gemini"))
        if CommandLine.arguments.count == 4 && CommandLine.arguments[1] == "--bonsai" {
            try await bonsai(port: CommandLine.arguments[2], model: CommandLine.arguments[3])
            return
        }
        if CommandLine.arguments.contains("--snapshots") || CommandLine.arguments.contains("--ui-refresh-snapshots") {
            try await snapshots()
            return
        }
        if CommandLine.arguments.contains("--footprint") {
            try await footprint()
            return
        }
        let runner = Runner()
        if CommandLine.arguments.dropFirst() == ["--public-openrouter"] {
            runner.run(["models", "openrouter", "public"])
            try await finish(runner)
            precondition(!runner.models.isEmpty && runner.errorText.isEmpty, runner.errorText)
            precondition(runner.catalogAccount == nil && runner.modelInfo.isEmpty)
            precondition(runner.catalogStatus.contains("unverified"))
            print("Public OpenRouter: \(runner.models.count) IDs; no account or capabilities attached.")
            return
        }
        runner.run(["models", "openrouter", "public"], cloud: "openrouter")
        precondition(!runner.active && runner.errorText.contains("no credentials"))
        runner.errorText = ""
        let sample = String(repeating: "Z", count: 28)
        precondition(CredentialKind.classify("sk-" + sample) == .ambiguous)
        let google = CredentialKind.classify("AIza" + sample)
        precondition(google == .sharedGoogle && google.permits("gemini"))
        precondition(!google.permits("https://models.example.org/v1") && !google.permits("openai"))
        let pplx = CredentialKind.classify("pplx-" + sample)
        precondition(pplx.permits("perplexity") && pplx.permits("perplexity-orchestrator"))
        precondition(!pplx.permits("openrouter"))
        let projectKey = CredentialKind.classify("sk-proj-" + sample)
        precondition(projectKey == .suggested("openai"))
        precondition(projectKey.permits("openai") && projectKey.permits("openai-responses"))
        precondition(!projectKey.permits("openrouter"))
        precondition(ProviderAccount("openai-responses", slot: .work)?.address == "account.v1|Work|openai-responses")
        precondition(!CredentialKind.classify("sk-ant-api03-" + sample).permits("openai"))
        precondition(!CredentialKind.classify("sk-ant-oat01-" + sample).permits("anthropic"))
        precondition(!CredentialKind.classify("Bearer " + sample).permits("openai"))
        precondition(ProviderAccount("local:8080", slot: .work) == nil)
        precondition(ProviderAccount("openai", slot: .primary)?.address == "openai")
        precondition(ProviderAccount.savedSlots("gemini", in: ["account.v1|Work|gemini"]) == [.work])
        precondition(ProviderAccount.savedSlots("gemini", in: ["catalog.v1|gemini"]).isEmpty)
        runner.run(["models", "openai", "details"], cloud: "openai", candidate: "gsk_" + sample)
        precondition(!runner.active && !runner.errorText.isEmpty && !runner.errorText.contains(sample))
        runner.run(["ask", "openai", "fixture"], cloud: "openai", candidate: sample)
        precondition(!runner.active && !runner.errorText.isEmpty)
        precondition(ModelRoute.hint("sk-" + String(repeating: "x", count: 24)) == nil)
        precondition(ModelRoute.hint("gsk_" + String(repeating: "x", count: 24)) == "groq")
        precondition(ModelRoute.validModel("vendor/name:tag") && !ModelRoute.validModel("sk-" + String(repeating: "x", count: 20)))
        let gateway = "https://models.example.org:8443/v1"
        precondition(ModelRoute.gateway(gateway) == gateway && ModelRoute.routes(gateway).contains(gateway))
        precondition(ModelRoute.routes("local", saved: gateway + ",http://bad," + gateway) == ModelRoute.cloud + [gateway])
        for rejected in ["http://models.example.org/v1","https://127.0.0.1/v1","https://user@models.example.org/v1","https://models.example.org/v1?token=fake","https://models.example.org/v1/"] {
            precondition(ModelRoute.gateway(rejected) == nil)
        }
        precondition(Workspace.width(90, available: 940) == 90)
        precondition(Workspace.width(400, available: 760) == 400)
        precondition(Workspace.width(800, available: 1200) == 420)
        precondition(Workspace.inspectorSize(720, room: 1280) == 560)
        precondition(Workspace.inspectorSize(420, room: 810) == 324)
        precondition(Workspace.suggestions(for: "/mo") == ["/model"])
        precondition(Workspace.exactAction("/temporary") == "/temporary")
        precondition(Workspace.exactAction("/MODEL") == "/model")
        precondition(Workspace.exactAction("/model abc") == nil)
        precondition(Workspace.exactAction("Review this @file") == "@file")
        precondition(Workspace.filePrefix("Review 🪐\n@fi") == "Review 🪐\n")
        precondition(Workspace.filePrefix("a@file") == nil)
        precondition(Workspace.filePrefix("Review @file/private") == nil)
        precondition(Workspace.suggestions(for: "@f") == ["@file"])
        precondition(Workspace.suggestions(for: "email@example.org").isEmpty)
        precondition(Workspace.suggestions(for: "/search\n").isEmpty)
        let catalogCheck = Runner()
        catalogCheck.catalogRoute = "openai"
        precondition(!catalogCheck.canUseCatalog("openai"))
        catalogCheck.catalogAccount = ProviderAccount("openai", slot: catalogCheck.slot)
        precondition(catalogCheck.canUseCatalog("openai"))
        precondition(!catalogCheck.canUseCatalog("opencode") && !catalogCheck.canUseCatalog("local"))
        catalogCheck.clearCatalog()
        precondition(!catalogCheck.canUseCatalog("openai"))
        precondition(Credentials.valid("fixture-key"))
        precondition(!Credentials.valid("fixture\nsecret") && !Credentials.valid(String(repeating: "A", count: 8193)))
        precondition(Credentials.get("fixture") == nil && Credentials.put("fixture", "fake") != 0)
        precondition(MessageBlock.parse("```swift\nlet x = 1") == [.code("swift", "let x = 1")])
        precondition(MessageBlock.parse("|A|B|\n|---|---|\n|1|2|") == [.table([["A","B"],["1","2"]])])
        precondition(MessageBlock.math("x^2 \\leq \\pi") == "x² ≤ π")
        let large = String(repeating: "a", count: 32769)
        precondition(MessageBlock.parse(large) == [.literal(large)])
        let unicode = Data("a🌙".utf8)
        for n in 1...4 { precondition(Runner.prefixEnd(Data(unicode.prefix(n)), from: 0) == 1) }
        precondition(Runner.prefixEnd(unicode, from: 1) == 5)
        precondition(Runner.prefixEnd(Data([255, 65]), from: 0) == 2)
        // Text size preference persistence and invalid-value fallback.
        let textSuite = "dev.mars.test.text." + UUID().uuidString
        let textPrefs = UserDefaults(suiteName: textSuite)!
        defer { textPrefs.removePersistentDomain(forName: textSuite) }
        let textSettings = TextSettings(prefs: textPrefs)
        precondition(textSettings.size == .medium)
        precondition(TextSize.medium.dynamicTypeSize == .large)
        precondition(TextSize.small.dynamicTypeSize == .medium)
        precondition(TextSize.extraLarge.dynamicTypeSize == .xxLarge)
        textSettings.size = .extraLarge
        precondition(textPrefs.string(forKey: TextSize.defaultsKey) == "Extra Large")
        precondition(TextSettings(prefs: textPrefs).size == .extraLarge)
        textPrefs.set("Gigantic", forKey: TextSize.defaultsKey)
        precondition(TextSettings(prefs: textPrefs).size == .medium)
        textSettings.reload()
        precondition(textSettings.size == .medium)

        // Return sends; Shift+Return inserts a newline; empty or in-flight
        // Return is consumed without sending.
        precondition(ComposerKey.action(keyCode: 36, modifiers: [], canSend: true) == .send)
        precondition(ComposerKey.action(keyCode: 76, modifiers: [], canSend: true) == .send)
        precondition(ComposerKey.action(keyCode: 36, modifiers: [], canSend: false) == .ignore)
        precondition(ComposerKey.action(keyCode: 36, modifiers: .shift, canSend: true) == .newline)
        precondition(ComposerKey.action(keyCode: 36, modifiers: .shift, canSend: false) == .newline)
        precondition(ComposerKey.action(keyCode: 36, modifiers: .command, canSend: true) == .pass)
        precondition(ComposerKey.action(keyCode: 36, modifiers: .option, canSend: true) == .pass)
        precondition(ComposerKey.action(keyCode: 51, modifiers: [], canSend: true) == .pass)

        // Model display is uppercase presentation only.
        precondition(ChatComposer<EmptyView, EmptyView>.displayModel("gpt-4o_mini") == "GPT 4O MINI")
        precondition(ChatComposer<EmptyView, EmptyView>.displayModel("gemini-4-hydrogen") == "GEMINI 4 HYDROGEN")
        // Extractive compaction preserves request/decisions/TODOs verbatim.
        let timeline = try JSONDecoder().decode([Runner.TimelineMessage].self, from: Data(
            #"[[1,"user","Build a parser",false],[2,"assistant","Decided: use a recursive descent parser.\nTODO: handle escapes",false],[3,"user","Now add tests",false]]"#.utf8))
        let summary = Workspace.compactSummary(timeline: timeline)
        precondition(summary.contains("Build a parser") && summary.contains("recursive descent") && summary.contains("TODO") && summary.contains("Now add tests"))
        precondition(Workspace.compactSummary(timeline: []).isEmpty)
        precondition(Workspace.exactAction("/compact") == "/compact" && Workspace.exactAction("/library") == "/library")
        precondition(SpeechDictation.insert("  world ", into: "hello") == "hello world")
        precondition(SpeechDictation.insert("word", into: "Line\n") == "Line\nword")
        precondition(SpeechDictation.insert("! ", into: "Hello") == "Hello!")
        let languages = ["ar-SA", "en-US", "en-IN"]
        precondition(SpeechDictation.localeID(["en_IN"], available: languages) == "en-IN")
        precondition(SpeechDictation.localeID(["ar-SA", "en-IN"], available: languages) == "ar-SA")
        precondition(SpeechDictation.localeID(["xx"], available: languages) == "en-US")
        let recorder = SpeechDictation()
        recorder.transcript = "Discard me"
        recorder.cancel()
        recorder.cancel()
        precondition(!recorder.busy && recorder.transcript.isEmpty)
        let digest = String(repeating: "a", count: 64)
        let metadata = HubSidecar(url: "https://huggingface.co/a/b/resolve/main/model.gguf", sha256: digest,
                                  size: 128, repo: "a/b", file: "model.gguf")
        let sampleHub = try JSONDecoder().decode(HubDetail.self, from: Data(#"{"id":"a/b","files":[{"name":"x-00001-of-00002.gguf","size":240,"sha256":"\#(digest)"},{"name":"x-Q4_K_M.gguf","size":3200000000,"sha256":"\#(digest)"},{"name":"x-Q8.gguf","size":9000000000,"sha256":"\#(digest)"}]}"#.utf8))
        for name in ["MTP/dflash-Qwen4-35B-A3B-Q4_K_M.gguf", "mtp-RVN.gguf", "Qwen4-LoRA.gguf",
                     "patch-unsloth/patch-all-5.gguf", "ngram/Qwen4-ngram-Q8_0.gguf", "mmproj-F16.gguf"] {
            precondition(!HubFile(name: name, size: 1000, sha256: digest, paramsB: nil).downloadable)
        }
        precondition(sampleHub.files?.first?.downloadable == false)
        precondition(sampleHub.suggested(memory: 8_000_000_000, disk: 30_000_000_000)?.name == "x-Q4_K_M.gguf")
        precondition(metadata.matches(digest) && !metadata.matches(String(repeating: "b", count: 64)))
        precondition(!HubSidecar.digest("../file") && !HubSidecar.digest(String(repeating: "x", count: 64)))
        let preview = MarsianReview(scope: ["A"], destination: ["test"], prompt: "é", instructions: "",
                                    history: false, agent: false, guidance: false)
        let changedPreview = MarsianReview(scope: ["A"], destination: ["test"], prompt: "e\u{301}", instructions: "",
                                          history: false, agent: false, guidance: false)
        precondition(preview.matches(preview) && !preview.matches(changedPreview))
        // Terminal ANSI stripping keeps text, drops escapes.
        precondition(TerminalANSI.strip("\u{1b}[31mred\u{1b}[0m plain") == "red plain")
        // Credential cache/failure mapping (test builds never touch Keychain).
        precondition(KeyServices.failureKind(errSecItemNotFound) == "missing")
        precondition(KeyServices.failureKind(errSecInteractionNotAllowed) == "locked-or-denied")
        precondition(KeyServices.failureKind(errSecUserCanceled) == "cancelled")
        precondition(KeyServices.failureKind(errSecAuthFailed) == "auth-failed")
        precondition(KeyServices.failureKind(errSecParam) == "invalid-request")
        Credentials.invalidate("fixture")
        precondition(Credentials.cachedCount == 0)
        precondition(ChatComposer<EmptyView, EmptyView>.displayModel("  model:tag ") == "MODEL:TAG")
        precondition(ChatComposer<EmptyView, EmptyView>.displayModel("   ").isEmpty)

        // Shared compact sidebar geometry keeps every icon on one axis.
        let compactFrame = SidebarMetrics.compactIconFrame(containerWidth: 44)
        precondition(compactFrame.midX == 22 && compactFrame.midY == SidebarMetrics.rowHeight / 2)
        precondition(compactFrame.width == SidebarMetrics.iconColumn &&
                     compactFrame.height == SidebarMetrics.iconColumn)
        precondition(SidebarMetrics.compactIconFrame(containerWidth: 0).width == 0)
        precondition(SidebarMetrics.expandWidth == 260)

        // Local profile validation and persistence.
        let profileSuite = "dev.mars.test.profile." + UUID().uuidString
        let profilePrefs = UserDefaults(suiteName: profileSuite)!
        defer { profilePrefs.removePersistentDomain(forName: profileSuite) }
        let profileStore = LocalProfileStore(prefs: profilePrefs)
        precondition(profileStore.profile.isValid && profileStore.profile.name == "Local Account")
        let originalID = profileStore.profile.id
        profileStore.rename("  padded  ")
        precondition(profileStore.profile.name == "Local Account")
        profileStore.rename("Work Laptop")
        precondition(profileStore.profile.name == "Work Laptop" && profileStore.profile.id == originalID)
        precondition(LocalProfileStore(prefs: profilePrefs).profile.name == "Work Laptop")
        profilePrefs.removeObject(forKey: LocalProfileStore.defaultsKey)
        let migrated = LocalProfileStore(prefs: profilePrefs)
        precondition(migrated.profile.isValid && migrated.profile.id != originalID)

        // Portable backup validation, integrity and atomic writes.
        let sampleProfile = LocalProfile(id: "local-profile-1", name: "Local Account", createdAt: 1_798_459_200)
        let sampleConversations = AccountConversations(
            schema: 7,
            projects: [.init(id: "personal", name: "personal")],
            sessions: [.init(id: "session-1", project: "personal", title: "Backup check", pinned: false, archived: false,
                             messages: [.init(id: 1, role: "user", body: "unique-payload-9271"),
                                        .init(id: 2, role: "assistant", body: "reply")])],
            memories: [.init(project: "personal", name: "editor", value: "monospace", source: "manual", expires: nil)])
        let samplePreferences: [String: JSONValue] = [
            "mars.textSize": .string("Large"), "mars.follow": .bool(false), "sidebarWidth": .number(230),
        ]
        let sampleBackup = AccountBackup.make(profile: sampleProfile, preferences: samplePreferences,
                                              conversations: sampleConversations)
        precondition(sampleBackup.checksum?.count == 64 && sampleBackup.checksum == sampleBackup.canonicalChecksum)
        let sealedData = try sampleBackup.encoded(includeChecksum: true)
        let decoded = try AccountBackup.decode(sealedData, fileExtension: "marsbackup")
        precondition(decoded == sampleBackup)
        precondition(decoded.conversations.messageCount == 2)
        let plainData = try sampleBackup.encoded(includeChecksum: false)
        let plain = try AccountBackup.decode(plainData, fileExtension: "json")
        precondition(plain.checksum == nil && plain.conversations == sampleConversations)
        precondition(throwsBackup { _ = try AccountBackup.decode(plainData, fileExtension: "marsbackup") } == .missingField("checksum"))
        precondition(throwsBackup { _ = try AccountBackup.decode(sealedData, fileExtension: "txt") } == .unsupportedExtension("txt"))
        precondition(throwsBackup { _ = try AccountBackup.decode(Data("{}".utf8), fileExtension: "json") } == .missingField("format"))
        precondition(throwsBackup { _ = try AccountBackup.decode(Data("nope".utf8), fileExtension: "json") } == .invalidJSON)
        var tampered = String(decoding: sealedData, as: UTF8.self)
        tampered = tampered.replacingOccurrences(of: "unique-payload-9271", with: "changed-payload-9271")
        precondition(throwsBackup { _ = try AccountBackup.decode(Data(tampered.utf8), fileExtension: "marsbackup") } == .invalidChecksum)
        var object = try JSONSerialization.jsonObject(with: sealedData) as! [String: Any]
        object["version"] = 2
        let futureData = try JSONSerialization.data(withJSONObject: object)
        precondition(throwsBackup { _ = try AccountBackup.decode(futureData, fileExtension: "json") } == .unsupportedVersion(2))
        object["version"] = 1
        object["format"] = "other.backup"
        let foreignData = try JSONSerialization.data(withJSONObject: object)
        precondition(throwsBackup { _ = try AccountBackup.decode(foreignData, fileExtension: "json") } == .unsupportedFormat)
        var missing = object
        missing.removeValue(forKey: "format")
        missing.removeValue(forKey: "checksum")
        let missingData = try JSONSerialization.data(withJSONObject: missing)
        precondition(throwsBackup { _ = try AccountBackup.decode(missingData, fileExtension: "json") } == .missingField("format"))

        // Conversation safety limits and path/control-character checks.
        func rejects(_ conversations: AccountConversations) -> Bool {
            do {
                var backup = sampleBackup
                backup.conversations = conversations
                backup.seal()
                _ = try AccountBackup.decode(try backup.encoded(includeChecksum: true), fileExtension: "marsbackup")
                return false
            } catch { return true }
        }
        var bad = sampleConversations
        bad.schema = 9
        precondition(rejects(bad))
        bad = sampleConversations
        bad.projects = [.init(id: "../escape", name: "bad")]
        precondition(rejects(bad))
        bad = sampleConversations
        bad.sessions = [.init(id: "s", project: "missing", title: "t", pinned: false, archived: false, messages: [])]
        precondition(rejects(bad))
        bad = sampleConversations
        bad.sessions = [.init(id: "s", project: "personal", title: "t", pinned: false, archived: false,
                              messages: [.init(id: 1, role: "root", body: "x")])]
        precondition(rejects(bad))
        bad = sampleConversations
        bad.sessions = [.init(id: "s", project: "personal", title: "t", pinned: false, archived: false, messages: []),
                        .init(id: "s", project: "personal", title: "u", pinned: false, archived: false, messages: [])]
        precondition(rejects(bad))
        bad = sampleConversations
        bad.memories = [.init(project: "personal", name: "k", value: "v\u{0}", source: "s", expires: nil)]
        precondition(rejects(bad))

        // Preference capture/apply uses a strict whitelist and never touches
        // credential secrets.
        precondition(throwsBackup { try AccountPreferences.validate(["openai_api_key": .string("secret")]) } ==
                     .unsupportedPreference("openai_api_key"))
        precondition(throwsBackup { try AccountPreferences.validate(["mars.textSize": .string("Huge")]) } ==
                     .invalidField("preferences.mars.textSize"))
        precondition(throwsBackup { try AccountPreferences.validate(["sidebarWidth": .number(10)]) } ==
                     .invalidField("preferences.sidebarWidth"))
        let applySuite = "dev.mars.test.apply." + UUID().uuidString
        let applyPrefs = UserDefaults(suiteName: applySuite)!
        defer { applyPrefs.removePersistentDomain(forName: applySuite) }
        let applied = try AccountPreferences.apply(samplePreferences, to: applyPrefs)
        precondition(applied == 3)
        precondition(applyPrefs.string(forKey: "mars.textSize") == "Large" &&
                     applyPrefs.bool(forKey: "mars.follow") == false &&
                     applyPrefs.double(forKey: "sidebarWidth") == 230)
        let captured = AccountPreferences.capture(from: applyPrefs)
        precondition(captured["mars.textSize"] == .string("Large") &&
                     captured["mars.follow"] == .bool(false) &&
                     captured["sidebarWidth"] == .number(230))
        let restoredText = TextSettings(prefs: applyPrefs)
        precondition(restoredText.size == .large)
        precondition(!Set(captured.keys).contains { $0.lowercased().contains("key") || $0.lowercased().contains("token") })
        let themeSourceSuite = "dev.mars.test.theme." + UUID().uuidString
        let themeSourcePrefs = UserDefaults(suiteName: themeSourceSuite)!
        defer { themeSourcePrefs.removePersistentDomain(forName: themeSourceSuite) }
        let sourceTheme = MarsTheme(prefs: themeSourcePrefs)
        sourceTheme.state.style = .custom
        sourceTheme.palette.glow = 0x112233
        let themeCapture = AccountPreferences.capture(from: themeSourcePrefs)
        precondition(themeCapture["mars.theme.v1"] != nil)
        let themeDestSuite = "dev.mars.test.theme.dest." + UUID().uuidString
        let themeDestPrefs = UserDefaults(suiteName: themeDestSuite)!
        defer { themeDestPrefs.removePersistentDomain(forName: themeDestSuite) }
        _ = try AccountPreferences.apply(themeCapture, to: themeDestPrefs)
        let restoredTheme = MarsTheme(prefs: themeDestPrefs)
        restoredTheme.reload()
        precondition(restoredTheme.palette.glow == 0x112233)

        // Atomic file export: owner-only permissions, supported extension
        // only, and readback of the complete document.
        let backupFolder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: backupFolder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: backupFolder) }
        let backupURL = backupFolder.appendingPathComponent("account.marsbackup")
        try sampleBackup.write(to: backupURL, includeChecksum: true)
        let permissions = try FileManager.default.attributesOfItem(atPath: backupURL.path)[.posixPermissions] as? NSNumber
        precondition(permissions?.intValue == 0o600)
        let loaded = try AccountBackup.load(from: backupURL)
        precondition(loaded == sampleBackup)
        var second = sampleBackup
        second.conversations.sessions[0].title = "Replaced"
        second.seal()
        try second.write(to: backupURL, includeChecksum: true)
        let replaced = try AccountBackup.load(from: backupURL)
        precondition(replaced.conversations.sessions[0].title == "Replaced")
        precondition(throwsBackup { try sampleBackup.write(to: backupFolder.appendingPathComponent("x.txt"), includeChecksum: true) } ==
                     .unsupportedExtension("txt"))
        let exportedNames = try FileManager.default.contentsOfDirectory(atPath: backupFolder.path)
        precondition(exportedNames == ["account.marsbackup"])

        if CommandLine.arguments.dropFirst() == ["--offline"] {
            let pool = MarsianThreads()
            let unsent = MarsianThreads.Draft(input: "Review this", folder: "/tmp/test", agent: true)
            let blank = pool.select("marsian-second", saving: unsent)
            precondition(blank?.input == "" && pool.pending == ["marsian-main"])
            let restoredDraft = pool.select("marsian-main", saving: .init())
            precondition(restoredDraft?.input == unsent.input && restoredDraft?.folder == unsent.folder)
            precondition(restoredDraft?.agent == true && pool.pending.isEmpty)
            pool.reset()
            precondition(pool.id == "marsian-main" && pool.pending.isEmpty)
            var document = MarsianDocument(path: "test", revision: "0", original: "é", buffer: "e\u{301}")
            precondition(document.dirty)
            for n in 1...10 {
                document.buffer = String(n)
                document.commit(revision: String(n))
            }
            precondition(!document.dirty && document.checkpoints == (2...9).map(String.init))
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: root) }
            let storageProbe = Runner()
            let rawRoot = root.path.hasPrefix("/var/") ? "/private" + root.path : root.path
            let broken = rawRoot + "/broken.mars"
            let before = Data(repeating: 0x42, count: 4096)
            try before.write(to: URL(fileURLWithPath: broken))
            storageProbe.run(["db", broken, "personal", "timeline", "first", String(Int64.max)])
            try await finish(storageProbe)
            precondition(storageProbe.vaultIssue != nil && storageProbe.output.isEmpty)
            let unchanged = try Data(contentsOf: URL(fileURLWithPath: broken))
            precondition(unchanged == before)
            let serial = storageProbe.runSerial
            storageProbe.run(["db", broken, "personal", "sessions"])
            precondition(!storageProbe.active && storageProbe.runSerial == serial)
            storageProbe.retryVault()
            storageProbe.run(["init", rawRoot + "/fresh.mars"])
            try await finish(storageProbe)
            storageProbe.run(["db", rawRoot + "/fresh.mars", "personal", "timeline", "first", String(Int64.max)])
            try await finish(storageProbe)
            precondition(storageProbe.vaultIssue == nil && storageProbe.output.isEmpty)
            print("Vault failure stays out of chat and valid disposable vault reopens")
            try await checkImageStaging(runner, root: root)
            let text = root.appendingPathComponent("notes.txt")
            try Data("sample upload".utf8).write(to: text)
            runner.stage([text])
            try await finish(runner)
            precondition(runner.uploadedFiles.last?.name == "notes.txt" && runner.copies.count == 1)
            runner.clearAttachment()
            precondition(runner.uploadedFiles.last?.name == "notes.txt")
            let samples = try sampleDocuments()
            let pdf = root.appendingPathComponent("review.pdf")
            try samples.pdf.write(to: pdf)
            runner.stageImage(pdf, document: true)
            try await finish(runner)
            precondition(runner.stagedImages.count == 1 && runner.stagedImages.first?.data == samples.pdf, runner.errorText)
            runner.run(["ask", "local:1", "fixture"], input: "look", images: runner.stagedImages)
            precondition(!runner.active && runner.errorText.contains("Native PDF unavailable"))
            runner.clearImages()
            try Data("%PDF-invalid".utf8).write(to: pdf)
            runner.stageImage(pdf, document: true)
            try await finish(runner)
            precondition(runner.stagedImages.isEmpty && !runner.errorText.isEmpty)
            print("Native PDF staging, unsupported routing and invalid document rejection passed")
            return
        }
        let file = CommandLine.arguments[1]
        let result = ReviewedChange("a\nb\nc", "a\nB\nc")!
        precondition(result.start == 2 && result.review.contains("- b\n+ B"))
        precondition(ReviewedChange("a", "a") == nil && ReviewedChange("a", "x\0x") == nil)
        precondition(ReviewedChange("", String(repeating: "x", count: 65537)) == nil)
        precondition(ReviewedChange("a", "a\n")?.review.hasSuffix("+ ") == true)
        let multiple = (0...20).map(String.init).joined(separator: "\n")
        let edited = multiple.replacingOccurrences(of: "1\n", with: "X\n")
        precondition(ReviewedChange(multiple, edited)?.review.components(separatedBy: "@@ -").count == 3)
        let spoof = ReviewedChange("a", "a\u{202E}")!
        precondition(spoof.hasBidi && spoof.review.contains("U+202E") && !spoof.review.contains("\u{202E}"))
        let copyURL = URL(fileURLWithPath: file + ".reviewed")
        try result.saveCopy(copyURL)
        do {
            try ReviewedChange("a", "overwrite")!.saveCopy(copyURL)
            fatalError("Overwrote an existing file")
        } catch {}
        let checked = try String(contentsOf: copyURL, encoding: .utf8)
        precondition(checked == result.proposed)
        let db = ["db", file, "demo"]
        let address = CommandLine.arguments[2]
        guard let provider = ModelRoute.loopback(String(address.dropFirst(6))) else { fatalError("Invalid port") }
        precondition(provider == address)
        let workEntry = ModelRoute.entry("groq", "model:tag", .work)
        precondition(ModelRoute.selection(workEntry)?.slot == .work)
        precondition(ModelRoute.selection("groq|test")?.slot == .primary)
        precondition(ModelRoute.selection("local:8643|model:tag")?.model == "model:tag")
        precondition(ModelRoute.selection("groq|model|bogus") == nil)
        precondition(ModelRoute.selection("groq|AIza" + sample) == nil)
        precondition(ModelRoute.recent(provider + "|model:tag") == [provider, "model:tag"])
        precondition(ModelRoute.recent("ollama:model:tag") == ["ollama", "model:tag"])
        for invalid in ["0", "65536", "-1", "127.0.0.1:80", "80/path", "+8080", ""] {
            precondition(ModelRoute.loopback(invalid) == nil)
        }
        let chat = ["chat", file, "demo", "session", provider, "fixture"]
        runner.run(chat, input: "refuse", cloud: "openai")
        precondition(!runner.active && runner.output == "Provider does not match the selected credential.")
        runner.run(db + ["remember", "blocked"], input: "refuse", cloud: "openai")
        precondition(!runner.active && runner.output == "Unexpected provider credential.")
        runner.run(["init", file])
        try await finish(runner)
        precondition(runner.output == "Encrypted storage created.")
        runner.run(db + ["open-project"])
        try await finish(runner)
        precondition(runner.openedProject == "demo")
        runner.openedProject = nil
        runner.run(db + ["projects"])
        try await finish(runner)
        precondition(runner.projectIDs == ["demo"])
        runner.run(db + ["library-change"], input: #"{"kind":"assistant","title":"Reviewer","text":"Review my code"}"#)
        try await finish(runner)
        guard let libraryItem = runner.library.first, libraryItem.kind == .assistant,
              libraryItem.text == "Review my code" else { fatalError("Assistant did not persist.") }
        runner.run(db + ["library-change"], input: #"{"kind":"assistant","title":"Reviewer","delete":true,"revision":"\#(libraryItem.revision)"}"#)
        try await finish(runner)
        precondition(runner.library.isEmpty && runner.errorText.isEmpty)
        runner.run(db + ["remember", "editor"], input: "monospace")
        try await finish(runner)
        runner.run(db + ["memories"])
        try await finish(runner)
        precondition(runner.preferences.contains { $0.id == "editor" && $0.value == "monospace" && $0.source == "manual" })
        runner.run(db + ["forget", "editor"])
        try await finish(runner)
        precondition(runner.preferences.isEmpty)
        runner.run(db + ["schedule", "0", "0", "-"], input: "review")
        try await finish(runner)
        runner.run(db + ["tasks"])
        try await finish(runner)
        guard let task = runner.tasks.first else { fatalError("Missing task") }
        precondition(task.label == "waiting" && task.excerpt == "review")
        runner.run(db + ["finish", String(task.id), "cancelled"], input: "User cancelled")
        try await finish(runner)
        precondition(runner.tasks.isEmpty && runner.output == "Task cancelled.")
        runner.run(db + ["events", String(task.id)])
        try await finish(runner)
        precondition(runner.output == "waiting → cancelled")
        runner.run(db + ["import", "note"], input: "source text")
        try await finish(runner)
        runner.run(db + ["cite", "source"])
        try await finish(runner)
        precondition(runner.output.contains("note\nsource text"))
        runner.run(db + ["create", "session"])
        try await finish(runner)
        precondition(runner.output.trimmingCharacters(in: .whitespacesAndNewlines) == "true")
        let projectRoot = (file as NSString).deletingLastPathComponent
        let edit = db + ["project-file", "session", projectRoot, "editor-probe.swift"]
        runner.run(edit + ["-", "new"])
        try await finish(runner)
        guard let revision = runner.projectFile?.revision, runner.projectFile?.text == "" else {
            fatalError("Create draft failed. " + runner.errorText)
        }
        let sampleSource = "let moon = \"🌙\"\n"
        runner.run(edit + [revision, "review"], input: sampleSource)
        try await finish(runner)
        guard let pin = runner.projectFile?.pin, runner.projectFile?.diff?.contains("🌙") == true else {
            fatalError("Review failed. " + runner.errorText)
        }
        precondition(!FileManager.default.fileExists(atPath: projectRoot + "/editor-probe.swift"))
        runner.run(edit + [revision, pin], input: sampleSource)
        try await finish(runner)
        precondition(runner.projectFile?.saved == true)
        runner.run(edit + ["-", "open"])
        try await finish(runner)
        precondition(runner.projectFile?.text == sampleSource && runner.projectFile?.revision != revision)
        runner.run(edit + [revision, pin], input: sampleSource + "changed")
        try await finish(runner)
        precondition(runner.projectFile == nil && !runner.errorText.isEmpty)
        runner.run(["models", provider])
        try await finish(runner)
        precondition(runner.models == ["fixture"])
        runner.run(["models", provider, "details"])
        try await finish(runner)
        precondition(runner.models == ["fixture"] && runner.modelInfo["fixture"]?.description == "Capabilities unknown")
        let connections = Runner.connectedCatalogs(addresses: [], routes: [])
        precondition(connections.contains { $0.route == provider && $0.models == ["fixture"] })
        let reopenedCatalog = Runner()
        reopenedCatalog.restoreModels(provider)
        precondition(reopenedCatalog.canUseCatalog(provider) && reopenedCatalog.models == ["fixture"])
        precondition(!reopenedCatalog.verifiedSelection(provider, "fixture")) // Catalog is not a chat test.
        runner.clearCatalog()
        precondition(runner.models.isEmpty && runner.modelInfo.isEmpty)
        runner.run(chat, input: "one")
        try await finish(runner)
        precondition(runner.generation == .completed && runner.output == "reply 🌙")
        precondition(runner.usage == "Reported tokens · input 5 · output 3 · total 8")
        runner.run(db + ["timeline", "session", String(Int64.max)])
        try await finish(runner)
        precondition(runner.timeline.count == 2 && runner.timeline.last?.body == "reply 🌙")
        precondition(!runner.usage.isEmpty)
        runner.run(db + ["find", "one"])
        try await finish(runner)
        precondition(runner.matches?.first?.label == "session")
        runner.run(db + ["fork-before", "session", "chat-fork", String(runner.timeline[0].id)])
        try await finish(runner)
        precondition(runner.openedBranch == "chat-fork")
        runner.openedBranch = nil
        runner.run(chat + ["--history"], input: "two")
        for _ in 0..<500 {
            if runner.output == "partial" || !runner.active { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        precondition(runner.active && runner.generation == .streaming && runner.output == "partial")
        runner.stop()
        try await finish(runner)
        precondition(runner.generation == .cancelled)
        runner.run(db + ["draft-state", "session"])
        try await finish(runner)
        guard let draft = runner.draftState else { fatalError("Missing interrupted turn") }
        precondition(draft.bytes == 7 && draft.turn > 0)
        runner.run(db + ["timeline", "session", String(Int64.max)])
        try await finish(runner)
        precondition(runner.retryPrompt?.body == "two")
        runner.run(db + ["fork-before", "session", "retry-branch", String(draft.turn)])
        try await finish(runner)
        precondition(runner.openedBranch == "retry-branch")
        runner.openedBranch = nil
        runner.run(db + ["discard", "session", String(draft.turn), String(draft.bytes)])
        try await finish(runner)
        let notes = URL(fileURLWithPath: file).deletingLastPathComponent().appendingPathComponent("notes.md")
        let codeFile = notes.deletingLastPathComponent().appendingPathComponent("example.swift")
        try "let count = 2".write(to: codeFile, atomically: true, encoding: .utf8)
        try await checkDocuments(runner, root: notes.deletingLastPathComponent())
        try await checkImageStaging(runner, root: notes.deletingLastPathComponent())
        runner.stage([notes, codeFile])
        try await finish(runner)
        precondition(runner.copies.count == 2 && runner.copies[1].contains("example.swift"))
        let before = runner.attachment
        runner.removeCopy(1)
        runner.sendChat(["ask", provider, "fixture"], prompt: "stale", approved: before)
        precondition(!runner.active && runner.copies.count == 1)
        runner.stage([codeFile.appendingPathExtension("missing")])
        try await finish(runner)
        precondition(runner.copies.count == 1 && !runner.errorText.isEmpty)
        runner.clearAttachment()
        runner.run(["attachment", notes.deletingLastPathComponent().path, notes.lastPathComponent])
        try await finish(runner)
        guard let copy = runner.attachment else { fatalError("No preview") }
        precondition(runner.output == copy)
        try "mutated".write(to: notes, atomically: true, encoding: .utf8)
        runner.sendChat(["ask", "invalid-fixture-provider", "fixture"], prompt: "review", approved: copy)
        try await finish(runner)
        precondition(!runner.errorText.isEmpty && runner.attachment == copy)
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
        runner.run(temporary, input: "tool block")
        try await finish(runner)
        precondition(runner.generation == .failed && runner.providerFailure?.kind == "tool_blocked")
        precondition(runner.providerFailure?.draft == false && runner.errorText.contains("No tool was run"))
        precondition(!runner.output.contains("private_test") && !runner.output.contains("secret_text"))
        runner.run(db + ["export", "session", file + ".mars"])
        try await finish(runner)
        precondition(runner.output == "Exported 3 messages.")
        let dir = URL(fileURLWithPath: file).deletingLastPathComponent()
        let model = dir.appendingPathComponent("probe.gguf").path
        let executable = dir.appendingPathComponent("llama-cli").path
        let q4 = dir.appendingPathComponent("q4.gguf").path
        let q6 = dir.appendingPathComponent("q6.gguf").path
        // Python passes a POSIX-canonical temporary directory. Compare against
        // that exact spelling, including /private on hosts that alias /var.
        let physical = (file as NSString).deletingLastPathComponent
        let alias = dir.appendingPathComponent("parent-alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: dir)
        for root in [dir.resolvingSymlinksInPath(), alias] {
            runner.scanFolder(root)
            try await finish(runner)
            guard let catalog = runner.catalog else { fatalError("Catalog unavailable: " + runner.output) }
            precondition(catalog.models.contains(physical + "/probe.gguf"), "Missing canonical model")
            precondition(catalog.tools.contains(physical + "/llama-cli"), "Missing canonical executable")
            precondition(catalog.mlx.isEmpty)
            precondition(!catalog.models.contains(where: { $0.contains("/parent-alias/") }))
        }
        runner.scanFolder(dir.appendingPathComponent("absent"))
        precondition(!runner.active && runner.catalog == nil)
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
        runner.run(db + ["timeline", "session", String(Int64.max)])
        runner.resetScope()
        try await finish(runner)
        precondition(runner.timeline.isEmpty && runner.output.isEmpty && runner.matches == nil)
        precondition(other.output == "restarted")
        runner.run(db + ["find", "one"])
        try await finish(runner)
        precondition(runner.matches?.map { $0.label } == ["retry-branch", "session"])
        // Renaming persists the normalized title; blank titles are refused.
        runner.run(db + ["rename", "session", "  Renamed   probe "])
        try await finish(runner)
        runner.run(db + ["sessions"])
        try await finish(runner)
        precondition(runner.sessions.first(where: { $0.id == "session" })?.title == "Renamed probe")
        runner.run(db + ["rename", "session", "   "])
        try await finish(runner)
        runner.run(db + ["sessions"])
        try await finish(runner)
        precondition(runner.sessions.first(where: { $0.id == "session" })?.title == "Renamed probe")
        runner.run(db + ["duplicate", "session", "second"])
        try await finish(runner)
        precondition(runner.openedBranch == "second")
        runner.openedBranch = nil
        let otherDB = ["db", file, "other"]
        runner.run(otherDB + ["open-project"])
        try await finish(runner)
        runner.run(db + ["move", "second", "other"])
        try await finish(runner)
        runner.run(otherDB + ["sessions"])
        try await finish(runner)
        precondition(runner.sessions.first?.id == "second")
        // A dead loopback provider fails the turn and surfaces the error
        // instead of leaving the conversation silently unchanged.
        guard let dead = ModelRoute.loopback("1") else { fatalError("Dead route") }
        runner.run(["chat", file, "demo", "probe-fail", dead, "fixture"], input: "nobody home")
        try await finish(runner)
        precondition(!runner.errorText.isEmpty)
        runner.run(db + ["discard", "probe-fail"])
        try await finish(runner)
        runner.run(db + ["remove-session", "session", file + ".recovery"])
        try await finish(runner)
        precondition(runner.matches == nil && runner.output.hasPrefix("Session removed"))
        // Deterministic native-composer submission: host the real workspace,
        // let onAppear prime the composer state, and run the real send handler.
        UserDefaults.standard.setVolatileDomain(["lastProvider": provider], forName: UserDefaults.argumentDomain)
        Workspace.composerProbe = ("composer probe", provider, "fixture", file, "personal", "first")
        let workspace = Workspace(home: dir)
        let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 920, height: 620),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let hosting = NSHostingView(rootView: workspace)
        hosting.frame = NSRect(x: 0, y: 0, width: 920, height: 620)
        window.contentView = hosting
        NSApp.setActivationPolicy(.prohibited)
        hosting.layoutSubtreeIfNeeded()
        for _ in 0..<200 {
            if Workspace.composerProbeRunner?.timeline.count == 2 || Workspace.composerProbeRunner?.output == "reply 🌙" { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        precondition(Workspace.composerProbeInputAfterSend == "", "Composer must clear after dispatch: \(Workspace.composerProbeInputAfterSend ?? "nil")")
        try await finish(Workspace.composerProbeRunner!)
        let personalDB = ["db", file, "personal"]
        runner.run(personalDB + ["sessions"])
        try await finish(runner)
        let personalSessions = runner.sessions.map { "\($0.id)|\($0.title)|\($0.messages)" }
        runner.run(db + ["sessions"])
        try await finish(runner)
        runner.run(personalDB + ["timeline", "first", String(Int64.max)])
        try await finish(runner)
        let personalFirst = runner.timeline.map { "\($0.role):\($0.body)" }
        precondition(personalSessions.contains("first|first|2") && personalFirst == ["user:composer probe", "assistant:reply 🌙"], "probe session missing: route=\(Workspace.composerProbeRoute) personal=\(personalSessions) personalFirst=\(personalFirst)")
        runner.run(personalDB + ["timeline", "first", String(Int64.max)])
        try await finish(runner)
        precondition(runner.timeline.count == 2 && runner.timeline.last?.body == "reply 🌙", "count=\(runner.timeline.count) last=\(runner.timeline.last?.body ?? "nil")")
        // Agent flow through the Swift bridge: read, approved write, deny, cancel.
        let agentWS = dir.appendingPathComponent("agent-ws")
        try FileManager.default.createDirectory(at: agentWS, withIntermediateDirectories: true)
        try "agent note\n".write(to: agentWS.appendingPathComponent("note.txt"), atomically: true, encoding: .utf8)
        runner.modelInfo["fixture"] = Runner.ModelInfo(
            context: 128000, input: nil, output: 1024, tools: true,
            structured: nil, reasoning: nil, image: nil, file: nil, efforts: nil)
        runner.run(db + ["create", "agent-session"])
        try await finish(runner)
        let agentArgs = ["agent", file, "demo", "agent-session", provider, "fixture"]
        runner.run(agentArgs + ["start", agentWS.path], input: "agent-write please")
        try await finish(runner)
        guard let startedAgent = runner.agent, let pendingWrite = startedAgent.pending.first else {
            fatalError("Agent did not pause for approval: " + runner.output + runner.errorText)
        }
        precondition(startedAgent.state == "awaiting_approval" && pendingWrite.name == "write_file")
        precondition(pendingWrite.diff.contains("+hello agent"))
        precondition(startedAgent.activity.map(\.name) == ["read_file", "write_file"])
        precondition(startedAgent.estimated > 0 && startedAgent.model == "fixture")
        runner.run(agentArgs + ["latest"])
        try await finish(runner)
        precondition(runner.agent?.run == startedAgent.run)
        precondition(!FileManager.default.fileExists(atPath: agentWS.appendingPathComponent("out.txt").path))
        runner.run(agentArgs + ["approve", startedAgent.run, pendingWrite.call_id])
        try await finish(runner)
        precondition(runner.agent?.state == "completed" && runner.output.contains("agent done"))
        let written = try String(contentsOf: agentWS.appendingPathComponent("out.txt"), encoding: .utf8)
        precondition(written == "hello agent\n")
        runner.run(agentArgs + ["start", agentWS.path], input: "agent-deny please")
        try await finish(runner)
        guard let deniedAgent = runner.agent, let pendingDeny = deniedAgent.pending.first else {
            fatalError("Deny run did not pause: " + runner.output + runner.errorText)
        }
        runner.run(agentArgs + ["deny", deniedAgent.run, pendingDeny.call_id])
        try await finish(runner)
        precondition(runner.agent?.state == "completed" && runner.output.contains("denied ok"))
        precondition(!FileManager.default.fileExists(atPath: agentWS.appendingPathComponent("denied.txt").path))
        runner.run(agentArgs + ["start", agentWS.path], input: "agent-cancel-run please")
        try await finish(runner)
        guard let cancelAgent = runner.agent else { fatalError("Cancel run missing: " + runner.output) }
        precondition(cancelAgent.state == "awaiting_approval")
        runner.run(agentArgs + ["cancel", cancelAgent.run])
        try await finish(runner)
        precondition(runner.agent?.state == "cancelled")
        let endpoint = "http://127.0.0.1:" + String(provider.dropFirst(6)) + "/mcp"
        runner.run(db + ["mcp-add", "probe", "probe", "http", endpoint, "[]"])
        try await finish(runner)
        runner.run(db + ["agent-settings"])
        try await finish(runner)
        precondition(runner.agentSettings?.servers.first?.enabled == true)
        runner.run(db + ["mcp-check", "probe"])
        try await finish(runner)
        precondition(runner.agentStatus.contains("mcp__probe__second"))
        runner.run(db + ["mcp-remove", "probe"])
        try await finish(runner)
        precondition(!FileManager.default.fileExists(atPath: agentWS.appendingPathComponent("never.txt").path))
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

// Hosted, disposable view capture. No existing user profile, providers or files.
extension RunnerCheck {
    @MainActor static weak var mountedRunner: Runner?
    @MainActor static func footprint() async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.finishLaunching()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 920, height: 620),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = NSHostingView(rootView: Workspace(home: root))
        window.contentView = view
        for phase in ["idle", "light", "dark", "resized"] {
            let dark = phase == "dark"
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.setContentSize(dark ? NSSize(width: 1280, height: 840) : NSSize(width: 920, height: 620))
            view.layoutSubtreeIfNeeded()
            try await Task.sleep(nanoseconds: 400_000_000)
            guard let runner = mountedRunner, !window.isVisible, !runner.active else {
                throw CocoaError(.fileReadUnknown)
            }
            precondition(runner.timeline.count == (phase == "idle" ? 0 : 1000))
            var info = task_vm_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
            let result = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
                }
            }
            precondition(result == KERN_SUCCESS)
            print("Offscreen physical footprint", phase, info.phys_footprint)
            if phase == "idle" {
                let rows: [[Any]] = (1...1000).map {
                    [$0, $0.isMultiple(of: 2) ? "assistant" : "user", String(repeating: "Example **content**. ", count: 16), false]
                }
                let data = try JSONSerialization.data(withJSONObject: rows)
                runner.timeline = try JSONDecoder().decode([Runner.TimelineMessage].self, from: data)
            }
        }
    }

    @MainActor static func checkRedemption() async {
        let auth = RouterAuthorization()
        var received = false
        let key = "sk-or-v1-" + String(repeating: "Z", count: 16)
        await auth.redeem("sample", verifier: "verification", transport: { request in
            precondition(request.url?.absoluteString == "https://openrouter.ai/api/v1/auth/keys")
            precondition(request.httpMethod == "POST")
            let fields = try JSONDecoder().decode([String: String].self, from: request.httpBody!)
            precondition(fields == ["code": "sample", "code_verifier": "verification", "code_challenge_method": "S256"])
            return try JSONEncoder().encode(["key": key])
        }, connected: { received = $0 == key }).value
        precondition(received && !auth.active && auth.error.isEmpty)
        for body in [Data("{}".utf8), Data(repeating: 32, count: 16385)] {
            await auth.redeem("sample", verifier: "verification", transport: { _ in body },
                              connected: { _ in fatalError("Invalid response accepted") }).value
            precondition(!auth.active && !auth.error.isEmpty)
        }
        await auth.redeem("sample", verifier: "verification", transport: { _ in throw URLError(.timedOut) },
                          connected: { _ in fatalError("Timeout accepted") }).value
        precondition(!auth.active && !auth.error.isEmpty)
        let task = auth.redeem("sample", verifier: "verification", transport: { _ in
            fatalError("Cancelled exchange ran")
        }, connected: { _ in fatalError("Cancelled response accepted") })
        auth.cancel()
        await task.value
        precondition(!auth.active && auth.error.isEmpty)
    }

    @MainActor static func checkRepositoryAttachments() async throws {
        let tempBase = FileManager.default.temporaryDirectory.appendingPathComponent("mars-repocheck-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: tempBase, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempBase) }
        guard let resolvedBase = realpath(tempBase.path, nil).map({ String(cString: $0) }) else {
            throw CocoaError(.fileNoSuchFile)
        }
        let homeDir = URL(fileURLWithPath: resolvedBase).appendingPathComponent("home", isDirectory: true)
        let repoOne = URL(fileURLWithPath: resolvedBase).appendingPathComponent("repo-one", isDirectory: true)
        let repoOneSub = repoOne.appendingPathComponent("src/deep", isDirectory: true)
        let repoTwo = URL(fileURLWithPath: resolvedBase).appendingPathComponent("repo-two", isDirectory: true)
        let nonGit = URL(fileURLWithPath: resolvedBase).appendingPathComponent("plain-dir", isDirectory: true)
        for d in [homeDir, repoOneSub, repoTwo, nonGit] {
            try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        }
        func git(_ cwd: URL, _ args: [String]) throws {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            p.currentDirectoryURL = cwd
            p.arguments = args
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try p.run()
            p.waitUntilExit()
            precondition(p.terminationStatus == 0)
        }
        try git(repoOne, ["init", "-b", "main"])
        try git(repoTwo, ["init", "-b", "feat/ui"])

        let store = RepositoryAttachmentStore()
        store.configure(home: homeDir)

        // Subdirectory resolves up to canonical Git root; multiple repos attach cleanly.
        let err1 = await store.attach(urls: [repoOneSub, repoTwo], project: "personal", session: "chat-a")
        precondition(err1 == nil, err1 ?? "")
        let attachedA = store.repositories(project: "personal", session: "chat-a")
        precondition(attachedA.count == 2)
        precondition(attachedA[0].name == "repo-one" && attachedA[0].root == repoOne.path && attachedA[0].branch == "main")
        precondition(attachedA[1].name == "repo-two" && attachedA[1].root == repoTwo.path && attachedA[1].branch == "feat/ui")
        precondition(attachedA[0].bookmarkData != nil && attachedA[1].bookmarkData != nil)

        // Non-Git folder rejected without corrupting attached list.
        let errNonGit = await store.attach(urls: [nonGit], project: "personal", session: "chat-a")
        precondition(errNonGit != nil && store.repositories(project: "personal", session: "chat-a").count == 2)

        // Conversation isolation: chat-b starts empty.
        precondition(store.repositories(project: "personal", session: "chat-b").isEmpty)

        // Restart persistence: a brand-new store instance restores saved associations and bookmarks.
        let restarted = RepositoryAttachmentStore()
        restarted.configure(home: homeDir)
        let restoredA = restarted.repositories(project: "personal", session: "chat-a")
        precondition(restoredA.count == 2 && restoredA[0].root == repoOne.path && restoredA[1].root == repoTwo.path)

        // Cloud consent resets when repository set changes; removal revokes conversation context.
        restarted.recordCloudAuthorization(project: "personal", session: "chat-a", provider: "openai", slot: "Primary", roots: restoredA.map(\.root))
        precondition(restarted.isCloudAuthorized(project: "personal", session: "chat-a", provider: "openai", slot: "Primary", roots: restoredA.map(\.root)))
        restarted.remove(root: repoOne.path, project: "personal", session: "chat-a")
        precondition(restarted.repositories(project: "personal", session: "chat-a").map(\.root) == [repoTwo.path])
        precondition(!restarted.isCloudAuthorized(project: "personal", session: "chat-a", provider: "openai", slot: "Primary", roots: [repoTwo.path]))
        restarted.remove(root: repoTwo.path, project: "personal", session: "chat-a")
        precondition(restarted.repositories(project: "personal", session: "chat-a").isEmpty)
        print("Repository attachments root discovery, bookmark persistence, isolation and removal passed")
    }

    @MainActor static func populate(_ runner: Runner) {
        let sessions = #"[["first","SwiftUI split view focus",true,false,2],["test","Keychain permissions",true,false,3],["design","Reading preferences",false,false,4],["build","Build diagnostics",false,false,6],["long","A very long conversation title that should truncate gracefully in the sidebar without clipping or pushing controls off screen at minimum width",false,false,9],["old","Earlier experiment",false,true,2]]"#
        let timeline = #"""
        [[1,"user","How can I keep the composer focused when I toggle a sidebar?",false],
         [2,"assistant","Keep the composer in the same view hierarchy. Use **FocusState** to restore focus after a layout change.\n\n```swift\n@FocusState private var composing: Bool\n\nButton(\"Focus message\") {\n    composing = true\n}\n```\n\nCheck keyboard navigation at both window sizes.",false]]
        """#
        runner.sessions = try! JSONDecoder().decode([Runner.SessionItem].self, from: Data(sessions.utf8))
        runner.timeline = try! JSONDecoder().decode([Runner.TimelineMessage].self, from: Data(timeline.utf8))
        runner.projectIDs = ["personal", "mars-macos", "compiler-notes"]
        runner.preferences = [
            Runner.Preference(id: "Response style", value: "Prefer concise SwiftUI and Rust explanations with runnable snippets.", source: "Learned from chat"),
            Runner.Preference(id: "Build target", value: "Native Apple Silicon arm64 on macOS 13+.", source: "Manual memory")
        ]
    }

    @MainActor static func checkThemeContrast() throws {
        let name = "dev.mars.contrast." + UUID().uuidString
        let prefs = UserDefaults(suiteName: name)!
        defer { prefs.removePersistentDomain(forName: name) }
        let theme = MarsTheme(prefs: prefs)
        func luminance(_ color: Color) -> Double {
            let c = NSColor(color).usingColorSpace(.sRGB)!
            func linear(_ v: CGFloat) -> Double {
                let n = Double(v)
                return n <= 0.04045 ? n / 12.92 : pow((n + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(c.redComponent) + 0.7152 * linear(c.greenComponent) + 0.0722 * linear(c.blueComponent)
        }
        func ratio(_ foreground: Color, _ surface: Color) -> Double {
            let a = luminance(foreground), b = luminance(surface)
            return (max(a,b) + 0.05) / (min(a,b) + 0.05)
        }
        var passed = true
        for style in MarsTheme.Style.allCases {
            theme.state = MarsTheme.State(style: style)
            for dark in [false, true] {
                NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
                    let surfaces = [theme.main, theme.sidebar, theme.composer, DesignTokens.selected, DesignTokens.well]
                    let primary = surfaces.map { ratio(DesignTokens.primaryText, $0) }.min()!
                    let secondary = surfaces.map { ratio(DesignTokens.secondaryText, $0) }.min()!
                    let border = surfaces.map { ratio(DesignTokens.border, $0) }.min()!
                    let accent = surfaces.map { ratio(theme.accent, $0) }.min()!
                    print(String(format: "Theme %@ %@: primary %.2f secondary %.2f boundary %.2f accent %.2f", style.rawValue, dark ? "dark" : "light", primary, secondary, border, accent))
                    passed = passed && primary >= 4.5 && secondary >= 4.5 && border >= 3 && accent >= 4.5
                }
            }
        }
        fflush(stdout)
        guard passed else { throw NSError(domain: "MarsThemeContrast", code: 1) }
    }

    @MainActor static func snapshots() async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let focused = CommandLine.arguments.contains("--ui-refresh-snapshots")
        let outDir = URL(fileURLWithPath: focused ? "target/ui-refresh-screens" : "target/step4")
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        // Every screen x light/dark x 920x620/1280x840, offscreen (window is
        // never ordered front). Long variants additionally seed a long model
        // name so chip truncation is exercised at both sizes.
        let sections = focused ? ["Chat", "Welcome", "SignIn", "Share"] :
            ["Chat", "Collapsed", "Welcome", "WelcomeRepo", "StorageRecovery", "Marsian", "Memory", "Files", "Projects", "Plugins", "Models", "Terminal"]
        for section in sections {
            for dark in [false, true] {
                for (w, h) in (focused ? [(920, 620)] : [(920, 620), (1280, 840)]) {
                    Workspace.forcedSection = section
                    UserDefaults.standard.set("local", forKey: "lastProvider")
                    UserDefaults.standard.set(section == "Chat" ? "Ternary-Bonsai-2-9B-PTQ1_0-very-long-variant-name-for-truncation-check" : "", forKey: "lastModel")
                    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
                    defer { try? FileManager.default.removeItem(at: root) }
                    let size = NSSize(width: w, height: h)
                    let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
                    window.isReleasedWhenClosed = false
                    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                    let content: AnyView
                    if section == "SignIn" {
                        content = AnyView(AccountSignIn(account: MarsAccount.shared, onLocal: {})
                            .background(DesignTokens.sidebar))
                    } else if section == "Share" {
                        content = AnyView(ShareChatSheet(messages: []).background(DesignTokens.sidebar))
                    } else {
                        content = AnyView(Workspace(home: root))
                    }
                    let view = NSHostingView(rootView: content
                        .environment(\.colorScheme, dark ? .dark : .light)
                        .frame(width: size.width, height: size.height))
                    window.contentView = view
                    try await Task.sleep(nanoseconds: 1_200_000_000)
                    view.layoutSubtreeIfNeeded()
                    view.displayIfNeeded()
                    guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw CocoaError(.fileWriteUnknown) }
                    view.cacheDisplay(in: view.bounds, to: bitmap)
                    guard let data = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
                    let name = "\(section.lowercased())-\(dark ? "dark" : "light")-\(w)x\(h)"
                    try data.write(to: outDir.appendingPathComponent(name + ".png"))
                    print("Native capture", name, bitmap.pixelsWide, bitmap.pixelsHigh, data.count)
                    window.close()
                }
            }
        }
        Workspace.forcedSection = nil
        if !focused {
            let settingsPages = ["General", "Appearance", "Account", "Connections", "Models",
                                 "Agents & Integrations", "Memory", "Privacy & Data", "Keyboard Shortcuts", "Advanced", "About"]
            for page in settingsPages {
                for dark in [false, true] {
                    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
                    defer { try? FileManager.default.removeItem(at: root) }
                    try? Data([0]).write(to: root.appendingPathComponent("history.mars"))
                    let size = NSSize(width: 820, height: 560)
                    let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
                    window.isReleasedWhenClosed = false
                    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                    let settingsRunner = Runner()
                    populate(settingsRunner)
                    let view = NSHostingView(rootView: SettingsView(runner: settingsRunner, home: root, initialPage: page)
                        .environment(\.colorScheme, dark ? .dark : .light)
                        .frame(width: size.width, height: size.height))
                    window.contentView = view
                    try await Task.sleep(nanoseconds: 250_000_000)
                    view.layoutSubtreeIfNeeded()
                    view.displayIfNeeded()
                    guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds),
                          let data = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
                    let slug = page.lowercased().replacingOccurrences(of: " & ", with: "-").replacingOccurrences(of: " ", with: "-")
                    let name = "settings-\(slug)-\(dark ? "dark" : "light")"
                    try data.write(to: outDir.appendingPathComponent(name + ".png"))
                    print("Native capture", name, bitmap.pixelsWide, bitmap.pixelsHigh, data.count)
                    window.close()
                }
            }
        }
    }
}

// Explicit physical regression against the user's already running loopback
// server. Test-only vault key, fresh directory, no discovery outside this port.
extension RunnerCheck {
    @MainActor static func bonsai(port: String, model: String) async throws {
        guard let route = ModelRoute.loopback(port), ModelRoute.validModel(model),
              model.lowercased().contains("bonsai") else { throw CocoaError(.fileReadInvalidFileName) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        // The vault core rejects non-canonical parent spellings (/var vs
        // /private/var); resolvingSymlinksInPath does not resolve that
        // firmlink here, so canonicalize with realpath.
        guard let canonicalRoot = realpath(root.path, nil).map({ String(cString: $0) }) else { throw CocoaError(.fileNoSuchFile) }
        let file = (canonicalRoot as NSString).appendingPathComponent("test.mars")
        // Workspace seeds its @SceneStorage provider from lastProvider at
        // launch; a stale value from an earlier suite run (ephemeral fake
        // server port) would otherwise win over the probe assignment.
        UserDefaults.standard.set(route, forKey: "lastProvider")
        UserDefaults.standard.set(model, forKey: "lastModel")
        UserDefaults.standard.set("Primary", forKey: "lastSlot")
        let probe = Runner()
        probe.run(["models", route, "details"])
        try await finish(probe)
        guard probe.models.contains(model) else { throw CocoaError(.fileNoSuchFile) }
        probe.run(["init", file])
        try await finish(probe)
        precondition(probe.output == "Encrypted storage created.", "init dest=\(file) output=\(probe.output) error=\(probe.errorText)")
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let prompt = "Write one short haiku about Mars. Only return the poem."
        Workspace.composerProbe = (prompt, route, model, file, "personal", "first")
        let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 1000, height: 700),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Workspace(home: root))
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        for _ in 0..<1200 {
            if let submitted = Workspace.composerProbeRunner, !submitted.active,
               [.completed, .failed, .cancelled].contains(submitted.generation) { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        guard let submitted = Workspace.composerProbeRunner, submitted.generation == .completed,
              Workspace.composerProbeInputAfterSend == "" else {
            let state = Workspace.composerProbeRunner.map { "generation=\($0.generation) output=\($0.output) error=\($0.errorText)" } ?? "no runner"
            Workspace.composerProbeRunner?.stop()
            throw NSError(domain: "RunnerCheck.bonsai", code: 1, userInfo: [NSLocalizedDescriptionKey: "composer probe incomplete: \(state) inputAfter=\(Workspace.composerProbeInputAfterSend ?? "nil") route=\(Workspace.composerProbeRoute)"])
        }
        let reopened = Runner()
        reopened.run(["db", file, "personal", "timeline", "first", String(Int64.max)])
        try await finish(reopened)
        let rows = reopened.timeline
        precondition(rows.count == 2 && rows[0].role == "user" && rows[0].body == prompt &&
                     rows[1].role == "assistant" && !rows[1].body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        print("Bonsai composer regression passed. Confirm the serving model separately on the physical Mac.")
    }
}

extension RunnerCheck {
    @MainActor static func checkImageStaging(_ runner: Runner, root: URL) async throws {
        let advertised = Runner.ModelInfo(context: 8192, input: nil, output: 1024,
                                          tools: nil, structured: nil, reasoning: nil,
                                          image: true, file: nil, efforts: nil)
        guard let limits = advertised.limitsJSON,
              let object = try JSONSerialization.jsonObject(with: Data(limits.utf8)) as? [String: Any] else {
            fatalError("Missing limits JSON")
        }
        precondition(object["context"] as? Int == 8192 && object["output"] as? Int == 1024)
        precondition(object["image"] as? Bool == true && object["input"] == nil && object["tools"] == nil)
        let unknown = Runner.ModelInfo(context: nil, input: nil, output: nil,
                                       tools: nil, structured: nil, reasoning: nil,
                                       image: nil, file: nil, efforts: nil)
        precondition(unknown.limitsJSON == nil)
        let localCheck = Runner()
        localCheck.modelInfo = ["fixture": unknown]
        localCheck.localToolChoice = ModelRoute.entry("ollama", "fixture", .primary)
        precondition(localCheck.agentAvailable("ollama", "fixture"))
        precondition(!localCheck.agentAvailable("openai", "fixture"))
        precondition(!localCheck.agentAvailable("lmstudio", "fixture"))
        precondition(unknown.limits(manualTools: true) == #"{"tools":true}"#)
        localCheck.clearCatalog()
        precondition(!localCheck.agentAvailable("ollama", "fixture"))
        precondition(!Runner.supportsAgent(unknown) && !Runner.supportsAgent(nil))
        let tooling = Runner.ModelInfo(context: nil, input: nil, output: nil,
                                       tools: true, structured: nil, reasoning: nil,
                                       image: nil, file: nil, efforts: nil)
        precondition(Runner.supportsAgent(tooling))
        let reportJSON = Data("""
        {"run":"run-1","state":"awaiting_approval","step":2,"text":"","error":"",
         "activity":[],"workspace":"/fixture","provider":"local","model":"fixture",
         "estimated":32,"compacted":0,"instructions":"",
         "pending":[{"step":2,"call_id":"call-1","name":"write_file","diff":"diff"}]}
        """.utf8)
        let report = try JSONDecoder().decode(Runner.AgentReport.self, from: reportJSON)
        precondition(report.state == "awaiting_approval" && report.pending.first?.call_id == "call-1")

        let png = root.appendingPathComponent("direct.png")
        let bytes = Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]) + Data("sample".utf8)
        try bytes.write(to: png)
        runner.stageImage(png)
        try await finish(runner)
        precondition(runner.stagedImages.count == 1 && runner.stagedImages[0].name == "direct.png")
        precondition(runner.uploadedFiles.last?.name == "direct.png")
        precondition(runner.stagedImages[0].mime == "image/png" && runner.stagedImages[0].data == bytes)
        let notImage = root.appendingPathComponent("direct.txt")
        try Data("not an image".utf8).write(to: notImage)
        runner.stageImage(notImage)
        try await finish(runner)
        precondition(runner.stagedImages.count == 1 && !runner.errorText.isEmpty)
        runner.sendChat(["ask", "local:1", "fixture"], prompt: "look", approved: nil,
                        images: runner.stagedImages)
        precondition(!runner.active && runner.errorText.contains("image input"))
        runner.clearImages()
        precondition(runner.stagedImages.isEmpty)
        print("Native direct image staging and capability preflight passed")
    }

    @MainActor static func sampleDocuments() throws -> (pdf: Data, png: Data) {
        let string = NSAttributedString(string: "MARS SAMPLE TEXT", attributes: [
            .font: NSFont.systemFont(ofSize: 48, weight: .bold), .foregroundColor: NSColor.black
        ])
        _ = NSApplication.shared
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 640, height: 128))
        view.textStorage?.setAttributedString(string)
        let pdf = view.dataWithPDF(inside: view.bounds)
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 640, pixelsHigh: 128,
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.white.setFill()
        NSBezierPath(rect: NSRect(x: 0, y: 0, width: 640, height: 128)).fill()
        string.draw(at: NSPoint(x: 40, y: 32))
        NSGraphicsContext.restoreGraphicsState()
        guard let png = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        return (pdf, png)
    }

    @MainActor static func checkDocuments(_ runner: Runner, root: URL) async throws {
        let pdf = root.appendingPathComponent("sample.pdf")
        let image = root.appendingPathComponent("sample.png")
        let samples = try sampleDocuments()
        try samples.pdf.write(to: pdf)
        runner.stage([pdf])
        try await finish(runner)
        precondition(runner.copies.count == 1 && runner.copies[0].contains("MARS SAMPLE TEXT"))
        precondition(!runner.copies[0].contains(root.path))
        let saved = runner.attachment
        let alias = root.appendingPathComponent("alias.pdf")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: pdf)
        runner.stage([alias])
        try await finish(runner)
        precondition(!runner.errorText.isEmpty && runner.attachment == saved)
        try Data("not an image".utf8).write(to: image)
        runner.stage([image])
        try await finish(runner)
        precondition(!runner.errorText.isEmpty && runner.attachment == saved)
        try samples.png.write(to: image)
        runner.stage([image])
        try await finish(runner)
        precondition(runner.copies.count == 2 && runner.copies[1].localizedCaseInsensitiveContains("SAMPLE"))
        runner.clearAttachment()
        print("Native PDF, OCR, alias rejection and staging recovery passed")
    }
}
