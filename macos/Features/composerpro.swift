import AppKit
import Foundation
import SwiftUI

/// Named Prompt Stash stored in an owner-only (0600) private file under
/// `~/Library/Application Support/Mars/prompt-stash.json`, never in UserDefaults.
struct StashedPrompt: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var title: String
    var body: String
    var project: String = "personal"
    var created: Date = Date()
}

@MainActor
final class PromptStashStore: ObservableObject {
    static let shared = PromptStashStore()
    @Published var items: [StashedPrompt] = []
    private let legacyKey = "mars.prompt.stash.v1"

    private var storageURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return support.appendingPathComponent("Mars/prompt-stash.json")
    }

    private init() {
        load()
    }

    private func load() {
        if let data = try? Data(contentsOf: storageURL),
           let decoded = try? JSONDecoder().decode([StashedPrompt].self, from: data) {
            items = decoded
            return
        }
        // One-time migration out of legacy UserDefaults storage.
        if let legacy = UserDefaults.standard.data(forKey: legacyKey),
           let decoded = try? JSONDecoder().decode([StashedPrompt].self, from: legacy) {
            items = decoded
            persist()
            UserDefaults.standard.removeObject(forKey: legacyKey)
        }
    }

    private func persist() {
        let url = storageURL
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    func stash(_ body: String, title: String = "", project: String = "personal") {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let label = title.isEmpty ? String(trimmed.prefix(40)) : title
        items.insert(StashedPrompt(title: label, body: trimmed, project: project), at: 0)
        if items.count > 50 { items = Array(items.prefix(50)) }
        persist()
    }

    func rename(_ id: UUID, to newTitle: String) {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].title = trimmed
        persist()
    }

    func remove(_ id: UUID) {
        items.removeAll { $0.id == id }
        persist()
    }

    func clearAll() {
        items.removeAll()
        persist()
    }
}

struct PromptStashSheet: View {
    @ObservedObject var store = PromptStashStore.shared
    @Binding var composerText: String
    var project: String = "personal"
    @Environment(\.dismiss) private var dismiss
    @ViewState private var search = ""
    @ViewState private var titleDraft = ""

    private var filtered: [StashedPrompt] {
        store.items.filter {
            search.isEmpty ||
            $0.title.localizedCaseInsensitiveContains(search) ||
            $0.body.localizedCaseInsensitiveContains(search)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Prompt Stash").font(.title3.weight(.semibold))
                Spacer()
                Button("Stash current draft") {
                    store.stash(composerText, title: titleDraft, project: project)
                    composerText = ""
                    titleDraft = ""
                }.buttonStyle(.borderedProminent).disabled(composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            HStack(spacing: 8) {
                TextField("Search stashed drafts…", text: $search).textFieldStyle(.roundedBorder)
                TextField("Optional label", text: $titleDraft).textFieldStyle(.roundedBorder).frame(width: 160)
            }
            if filtered.isEmpty {
                Text(store.items.isEmpty
                     ? "No stashed prompts yet. Park a half-written draft here anytime."
                     : "No stashed prompts match your search.")
                    .font(.callout).foregroundColor(.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(filtered) { item in
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(item.title).font(.callout.weight(.medium)).lineLimit(1)
                                        Text(item.project).font(.caption2).foregroundColor(.secondary)
                                    }
                                    Text(item.body).font(.caption).foregroundColor(.secondary).lineLimit(2)
                                }
                                Spacer()
                                Button("Restore") {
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
            Text("Stored locally in a private 0600 file in Application Support, not in system preferences.")
                .font(.caption2).foregroundColor(.secondary)
        }
        .padding(20)
        .frame(width: 540)
    }
}

/// Ephemeral `/btw` side-chat drawer that never pollutes the main thread history
/// and properly authorizes cloud accounts with explicit `Runner.CloudConsent`.
struct BtwSideChatSheet: View {
    @ObservedObject var runner: Runner
    let provider: String
    let model: String
    @Environment(\.dismiss) private var dismiss
    @ViewState private var question = ""
    @ViewState private var localError = ""

    private var isLocalRoute: Bool {
        provider == "gguf" || provider == "local" || provider == "ollama" || provider == "lmstudio" || ModelRoute.localPort(provider) != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Side Question (/btw)").font(.title3.weight(.semibold))
                Spacer()
                Text(ChatModels.displayName(for: model)).font(.caption).foregroundColor(.secondary)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("Ask a quick one-shot question without adding it to your active conversation history.")
                .font(.caption).foregroundColor(.secondary)
            HStack {
                TextField("Quick side question…", text: $question).textFieldStyle(.roundedBorder)
                    .onSubmit { sendSideQuestion() }
                if runner.active {
                    Button("Stop", role: .destructive) { runner.stop() }
                } else {
                    Button("Ask", action: sendSideQuestion)
                        .buttonStyle(.borderedProminent)
                        .disabled(question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.isEmpty)
                }
            }
            if !localError.isEmpty {
                Text(localError).font(.caption).foregroundColor(DesignTokens.error)
            } else if !runner.errorText.isEmpty {
                Text(runner.errorText).font(.caption).foregroundColor(DesignTokens.error)
            }
            ScrollView {
                Text(verbatim: runner.output.isEmpty ? "Reply will appear here." : runner.output)
                    .font(.body).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: 220)
        }
        .padding(20)
        .frame(width: 540)
    }

    private func sendSideQuestion() {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !model.isEmpty, !runner.active else { return }
        localError = ""
        guard ChatModels.compatible(provider, model) else {
            localError = "This model does not support standard text chat. Choose a chat model."
            return
        }
        if isLocalRoute {
            runner.run(["ask", provider, model], input: trimmed)
        } else {
            guard let account = ProviderAccount(provider, slot: runner.slot),
                  let consent = Runner.CloudConsent(account) else {
                localError = "Connect and authorize this cloud account in Settings → Providers & Accounts first."
                return
            }
            runner.run(["ask", provider, model], input: trimmed, cloud: provider, consent: consent)
        }
    }
}

/// Interactive Canvas Image Annotation Overlay (freehand, rectangle, arrow, undo/redo)
/// that composites annotations onto a fresh PNG copy without mutating the original file.
struct ImageAnnotationSheet: View {
    enum Tool: String, CaseIterable {
        case pen = "Pen"
        case rectangle = "Box"
        case highlight = "Highlight"
    }

    struct AnnotationStroke {
        let tool: Tool
        let points: [CGPoint]
    }

    let image: NSImage
    var onSavePNG: (Data) -> Void
    @Environment(\.dismiss) private var dismiss
    @ViewState private var tool: Tool = .pen
    @ViewState private var strokes: [AnnotationStroke] = []
    @ViewState private var redoStack: [AnnotationStroke] = []
    @ViewState private var current: [CGPoint] = []
    private let canvasSize = CGSize(width: 560, height: 360)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Annotate Screenshot").font(.title3.weight(.semibold))
                Spacer()
                Picker("Tool", selection: $tool) {
                    ForEach(Tool.allCases, id: \.self) { t in Text(t.rawValue).tag(t) }
                }.pickerStyle(.segmented).frame(width: 210)
                Button("Undo") {
                    if let last = strokes.popLast() { redoStack.append(last) }
                }.disabled(strokes.isEmpty)
                Button("Redo") {
                    if let restored = redoStack.popLast() { strokes.append(restored) }
                }.disabled(redoStack.isEmpty)
                Button("Clear") { strokes.removeAll(); redoStack.removeAll(); current.removeAll() }
                    .disabled(strokes.isEmpty && current.isEmpty)
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Attach annotated PNG") {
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
                    for stroke in strokes {
                        draw(stroke, in: &ctx)
                    }
                    if current.count > 1 {
                        draw(AnnotationStroke(tool: tool, points: current), in: &ctx)
                    }
                }
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in current.append(value.location) }
                        .onEnded { _ in
                            if current.count > 1 {
                                strokes.append(AnnotationStroke(tool: tool, points: current))
                                redoStack.removeAll()
                            }
                            current = []
                        }
                )
            }
            .frame(width: canvasSize.width, height: canvasSize.height)
            .clipped()
            .background(Color.black.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        }
        .padding(20)
    }

    private func draw(_ stroke: AnnotationStroke, in ctx: inout GraphicsContext) {
        guard let first = stroke.points.first, let last = stroke.points.last else { return }
        switch stroke.tool {
        case .pen:
            var path = Path()
            path.addLines(stroke.points)
            ctx.stroke(path, with: .color(.red), lineWidth: 3)
        case .highlight:
            var path = Path()
            path.addLines(stroke.points)
            ctx.stroke(path, with: .color(.yellow.opacity(0.45)), lineWidth: 14)
        case .rectangle:
            let rect = CGRect(x: min(first.x, last.x), y: min(first.y, last.y),
                              width: abs(last.x - first.x), height: abs(last.y - first.y))
            ctx.stroke(Path(rect), with: .color(.red), lineWidth: 3)
        }
    }

    /// Composite the original image and all user annotations into a new PNG copy.
    private func renderAnnotatedPNG() -> Data? {
        let pixelW = max(1, Int(image.size.width > 0 ? image.size.width : canvasSize.width))
        let pixelH = max(1, Int(image.size.height > 0 ? image.size.height : canvasSize.height))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelW,
            pixelsHigh: pixelH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.current = ctx
        let targetRect = NSRect(x: 0, y: 0, width: pixelW, height: pixelH)
        image.draw(in: targetRect)

        // Map SwiftUI top-left canvas coordinates into fitted image coordinates.
        let scale = min(canvasSize.width / CGFloat(pixelW), canvasSize.height / CGFloat(pixelH))
        let fittedW = CGFloat(pixelW) * scale
        let fittedH = CGFloat(pixelH) * scale
        let originX = (canvasSize.width - fittedW) / 2
        let originY = (canvasSize.height - fittedH) / 2
        func mapPoint(_ p: CGPoint) -> NSPoint {
            let nx = (p.x - originX) / max(0.001, scale)
            let ny = CGFloat(pixelH) - ((p.y - originY) / max(0.001, scale))
            return NSPoint(x: nx, y: ny)
        }

        for stroke in strokes where stroke.points.count > 1 {
            let path = NSBezierPath()
            switch stroke.tool {
            case .pen:
                NSColor.systemRed.setStroke()
                path.lineWidth = max(2, 3 / max(0.1, scale))
                path.move(to: mapPoint(stroke.points[0]))
                for pt in stroke.points.dropFirst() { path.line(to: mapPoint(pt)) }
                path.stroke()
            case .highlight:
                NSColor.systemYellow.withAlphaComponent(0.45).setStroke()
                path.lineWidth = max(8, 14 / max(0.1, scale))
                path.move(to: mapPoint(stroke.points[0]))
                for pt in stroke.points.dropFirst() { path.line(to: mapPoint(pt)) }
                path.stroke()
            case .rectangle:
                let a = mapPoint(stroke.points[0])
                let b = mapPoint(stroke.points[stroke.points.count - 1])
                let rect = NSRect(x: min(a.x, b.x), y: min(a.y, b.y),
                                  width: abs(b.x - a.x), height: abs(b.y - a.y))
                NSColor.systemRed.setStroke()
                let box = NSBezierPath(rect: rect)
                box.lineWidth = max(2, 3 / max(0.1, scale))
                box.stroke()
            }
        }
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
