import AppKit
import Foundation
import SwiftUI

// Existing timeline records do not retain attachment or agent provenance.
// Do not serialize timeline, filenames, tool traces, or account metadata.
// Only the owner's deliberately curated plain-text excerpt may be published.
enum ShareExcerpt {
    static func checked(_ text: String) -> String? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...24000).contains(value.utf8.count),
              !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) && $0.value != 10 && $0.value != 9 }) else { return nil }
        let suspicious = [
            #"(?i)\b(?:sk-|AIza|ghp_|gho_|github_pat_|gsk_|hf_|nvapi-|pplx-|xai-|AKIA)[A-Za-z0-9_\-]{8,}"#,
            #"(?i)\b(?:authorization\s*:\s*bearer|api[_ -]?key\s*[:=]|password\s*[:=]|token\s*[:=])"#,
            #"(?i)(?:file://|/Users/|/home/|/private/|/tmp/|/var/|/Volumes/|~/|[A-Z]:[\\/])"#,
            #"(?i)(?:^|[\s"'(])/(?:[^/\s]+/)+[^\s]*"#,
            #"-----BEGIN [A-Z ]*PRIVATE KEY-----"#,
            #"\beyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\b"#
        ]
        guard !suspicious.contains(where: { value.range(of: $0, options: .regularExpression) != nil }) else { return nil }
        return value
    }
}

struct PublicShare: Codable, Identifiable {
    let id: String
    var valid: Bool { AccountService.opaque(id, min: 22, max: 128) }
    var url: URL? {
        guard valid, let origin = AccountService.configured else { return nil }
        return origin.appendingPathComponent("s").appendingPathComponent(id)
    }
}

struct ShareChatSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var account = MarsAccount.shared
    let messages: [Runner.TimelineMessage]
    @ViewState private var draft = ""
    @ViewState private var preview: String?
    @ViewState private var published: [PublicShare] = []
    @ViewState private var selectedRevoke: PublicShare?
    @ViewState private var busy = false
    @ViewState private var status = ""
    @ViewState private var sourceOpen = false
    var canPublish: Bool { sharingEnabled && account.token != nil }
    var sharingEnabled: Bool { account.configured && account.sharingEnabled }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Share chat").font(.title2.weight(.semibold))
                    Text("Create a read-only snapshot of text you approve for public viewing.")
                        .foregroundColor(DesignTokens.secondaryText)
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
            }
            if let preview {
                Text("Public preview").font(.headline)
                ScrollView {
                    Text(verbatim: preview).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                }.frame(maxHeight: 210).obsidianPanel(radius: 10)
                Text("Anyone with the link can read this exact text. Recipients may keep copies after revocation.")
                    .font(.callout).foregroundColor(DesignTokens.secondaryText)
                HStack {
                    Button("Edit") { self.preview = nil }.disabled(busy)
                    Spacer()
                    Button("Publish link") { publish(preview) }.buttonStyle(.borderedProminent)
                        .disabled(busy || !canPublish)
                }
            } else {
                Text("Choose the public excerpt").font(.headline)
                Text("No conversation data, attachment contents or tool traces are included automatically. Copy only ordinary chat text you want to make public.")
                    .font(.callout).foregroundColor(DesignTokens.secondaryText)
                DisclosureGroup("Read conversation locally", isExpanded: $sourceOpen) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(messages.filter { $0.role == "user" || $0.role == "assistant" }) { message in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(message.role.capitalized).font(.caption.weight(.semibold))
                                    Text(verbatim: message.body).textSelection(.enabled)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }.padding(8)
                    }.frame(height: 120)
                }
                TextEditor(text: $draft).font(.body).scrollContentBackground(.hidden)
                    .padding(8).frame(minHeight: 120, maxHeight: 190).obsidianPanel(radius: 10)
                    .accessibilityLabel("Text to share publicly")
                HStack {
                    Text("\(draft.utf8.count) / 24000 bytes").font(.caption).foregroundColor(.secondary)
                    Spacer()
                    Button("Preview") {
                        preview = ShareExcerpt.checked(draft)
                        if preview == nil { status = "Remove credentials, local paths or oversized text before sharing." }
                        else { status = "" }
                    }.buttonStyle(.borderedProminent).disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            if !sharingEnabled {
                Label("Public sharing requires a deployed Mars account and sharing service. No URL has been created.", systemImage: "info.circle")
                    .font(.callout).foregroundColor(DesignTokens.secondaryText)
            } else if account.token == nil {
                Label("Sign in under Settings → Account to publish or revoke links.", systemImage: "lock")
                    .font(.callout)
            }
            if canPublish {
                Divider()
                HStack {
                    Text("Your public links").font(.headline)
                    Spacer()
                    Button("Refresh") { refresh() }.disabled(busy)
                }
                if published.isEmpty { Text("No links loaded.").font(.callout).foregroundColor(.secondary) }
                ScrollView {
                    ForEach(published) { share in
                        if let url = share.url {
                            HStack {
                                Text(url.absoluteString).font(.callout).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Button("Copy") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(url.absoluteString, forType: .string)
                                }
                                Button("Revoke", role: .destructive) { selectedRevoke = share }
                            }.disabled(busy)
                        }
                    }
                }.frame(maxHeight: 100)
            }
            if busy { ProgressView().controlSize(.small) }
            if !status.isEmpty { Text(status).font(.callout).foregroundColor(DesignTokens.secondaryText) }
        }
        .padding(24).frame(width: 580)
        .onAppear { account.restore() }
        .onChange(of: account.token) { _ in published = []; selectedRevoke = nil }
        .confirmationDialog("Revoke this public link?", isPresented: Binding(get: { selectedRevoke != nil }, set: { if !$0 { selectedRevoke = nil } }),
                            titleVisibility: .visible, presenting: selectedRevoke) { share in
            Button("Revoke link", role: .destructive) { revoke(share) }
        } message: { _ in Text("The service must disable future access. Copies already saved by recipients may remain.") }
    }
    func publish(_ approved: String) {
        guard !busy, let token = account.token, ShareExcerpt.checked(approved) == approved else { return }
        busy = true; status = ""
        Task {
            defer { busy = false }
            do {
                let data = try await AccountService.request("/v1/shares", method: "POST", token: token,
                                                           body: AccountService.json(["text": approved]))
                let share = try JSONDecoder().decode(PublicShare.self, from: data)
                guard share.valid, account.token == token else { throw AccountService.Failure.invalidResponse }
                published.removeAll { $0.id == share.id }; published.insert(share, at: 0)
                status = "Link published. Review or copy it below."
            } catch { status = "Publication could not be confirmed. Refresh links before retrying." }
        }
    }
    func refresh() {
        guard !busy, let token = account.token else { return }
        busy = true; status = ""
        Task {
            defer { busy = false }
            do {
                let data = try await AccountService.request("/v1/shares", method: "GET", token: token)
                let shares = try JSONDecoder().decode([PublicShare].self, from: data)
                guard shares.count <= 200, shares.allSatisfy(\.valid), Set(shares.map(\.id)).count == shares.count,
                      account.token == token else { throw AccountService.Failure.invalidResponse }
                published = shares
            } catch { status = "Unable to refresh public links." }
        }
    }
    func revoke(_ share: PublicShare) {
        guard !busy, share.valid, let token = account.token else { return }
        busy = true; status = ""
        Task {
            defer { busy = false }
            do {
                _ = try await AccountService.request("/v1/shares/" + share.id, method: "DELETE", token: token)
                guard account.token == token else { throw AccountService.Failure.invalidResponse }
                published.removeAll { $0.id == share.id }; status = "Link revoked."
            } catch { status = "Revocation could not be confirmed. Try again." }
        }
    }
}
