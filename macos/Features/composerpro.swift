import AppKit
import Foundation
import SwiftUI

/// Named Prompt Stash (park half-written prompts and pop them back later).
struct StashedPrompt: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var title: String
    var body: String
    var created: Date = Date()
}

@MainActor
final class PromptStashStore: ObservableObject {
    static let shared = PromptStashStore()
    @Published var items: [StashedPrompt] = []
    private let key = "mars.prompt.stash.v1"

    private init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let decoded = try? JSONDecoder().decode([StashedPrompt].self, from: data) {
            items = decoded
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(items) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    func stash(_ body: String, title: String = "") {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let label = title.isEmpty ? String(trimmed.prefix(36)) : title
        items.insert(StashedPrompt(title: label, body: trimmed), at: 0)
        if items.count > 30 { items = Array(items.prefix(30)) }
        persist()
    }

    func remove(_ id: UUID) {
        items.removeAll { $0.id == id }
        persist()
    }
}

struct PromptStashSheet: View {
    @ObservedObject var store = PromptStashStore.shared
    @Binding var composerText: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Prompt Stash").font(.title3.weight(.semibold))
                Spacer()
                Button("Stash current draft") {
                    store.stash(composerText)
                    composerText = ""
                }.buttonStyle(.borderedProminent).disabled(composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if store.items.isEmpty {
                Text("No stashed prompts yet. Park a half-written draft here anytime.")
                    .font(.callout).foregroundColor(.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(store.items) { item in
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title).font(.callout.weight(.medium)).lineLimit(1)
                                    Text(item.body).font(.caption).foregroundColor(.secondary).lineLimit(2)
                                }
                                Spacer()
                                Button("Pop") {
                                    composerText = item.body
                                    store.remove(item.id)
                                    dismiss()
                                }
                                Button("Delete", role: .destructive) { store.remove(item.id) }
                            }
                            .padding(8)
                            .background(DesignTokens.hover, in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }.frame(height: 240)
            }
        }
        .padding(20)
        .frame(width: 500)
    }
}

/// Ephemeral `/btw` side-chat drawer that never pollutes the main thread history.
struct BtwSideChatSheet: View {
    @ObservedObject var runner: Runner
    let provider: String
    let model: String
    @Environment(\.dismiss) private var dismiss
    @ViewState private var question = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Side Question (/btw)").font(.title3.weight(.semibold))
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("Ask a quick one-shot question without adding it to your active conversation history.")
                .font(.caption).foregroundColor(.secondary)
            HStack {
                TextField("Quick side question…", text: $question).textFieldStyle(.roundedBorder)
                Button("Ask") {
                    let cloud = ModelRoute.localPort(provider) == nil ? provider : nil
                    runner.run(["ask", provider, model], input: question, cloud: cloud)
                }.buttonStyle(.borderedProminent).disabled(question.isEmpty || model.isEmpty || runner.active)
            }
            ScrollView {
                Text(verbatim: runner.output.isEmpty ? "Reply will appear here." : runner.output)
                    .font(.body).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: 220)
        }
        .padding(20)
        .frame(width: 520)
    }
}

/// Interactive Canvas Image Annotation Overlay (draw highlights/arrows before sending).
struct ImageAnnotationSheet: View {
    let image: NSImage
    var onSavePNG: (Data) -> Void
    @Environment(\.dismiss) private var dismiss
    @ViewState private var strokes: [[CGPoint]] = []
    @ViewState private var current: [CGPoint] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Annotate Screenshot").font(.title3.weight(.semibold))
                Spacer()
                Button("Clear") { strokes.removeAll(); current.removeAll() }
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save annotated PNG") {
                    if let png = renderAnnotatedPNG() {
                        onSavePNG(png)
                        dismiss()
                    }
                }.buttonStyle(.borderedProminent)
            }
            ZStack {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                Canvas { ctx, _ in
                    for line in strokes + [current] where line.count > 1 {
                        var path = Path()
                        path.addLines(line)
                        ctx.stroke(path, with: .color(.red), lineWidth: 3)
                    }
                }
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in current.append(value.location) }
                        .onEnded { _ in
                            if !current.isEmpty { strokes.append(current); current = [] }
                        }
                )
            }
            .frame(width: 560, height: 360)
            .clipped()
        }
        .padding(20)
    }

    private func renderAnnotatedPNG() -> Data? {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }
}

/// Collapsible Chain-of-Thought reasoning/tool card with live elapsed timer.
struct ChainOfThoughtCard: View {
    let title: String
    let bodyText: String
    let elapsedSeconds: Double
    @ViewState private var expanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            Text(verbatim: bodyText)
                .font(.system(.caption, design: .monospaced))
                .foregroundColor(.secondary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 4)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "brain")
                Text(title).font(.caption.weight(.medium))
                Spacer()
                Text(String(format: "%.1fs", elapsedSeconds)).font(.caption2).monospacedDigit().foregroundColor(.secondary)
            }
        }
        .padding(8)
        .background(DesignTokens.hover, in: RoundedRectangle(cornerRadius: 8))
    }
}

/// Inline message tree version switcher `< 1 / N >`.
struct MessageVersionSwitcher: View {
    let index: Int
    let count: Int
    var onPrevious: () -> Void
    var onNext: () -> Void

    var body: some View {
        if count > 1 {
            HStack(spacing: 4) {
                Button(action: onPrevious) { Image(systemName: "chevron.left").font(.caption2) }
                    .buttonStyle(.plain).disabled(index <= 0)
                Text("\(index + 1) / \(count)").font(.caption2).monospacedDigit()
                Button(action: onNext) { Image(systemName: "chevron.right").font(.caption2) }
                    .buttonStyle(.plain).disabled(index + 1 >= count)
            }
            .foregroundColor(.secondary)
        }
    }
}
