import AppKit
import Foundation
import SwiftUI

/// Follow-up queue, prompt history ring, clipboard image paste, and Continue helper.
enum FollowUpMode: String, CaseIterable {
    case queue = "Queue"
    case steer = "Steer"
}

struct QueuedPrompt: Identifiable, Equatable {
    let id = UUID()
    var text: String
}

@MainActor
final class ComposerQueueStore: ObservableObject {
    static let shared = ComposerQueueStore()

    @Published var mode: FollowUpMode = .queue
    @Published var queued: [QueuedPrompt] = []
    @Published private(set) var history: [String] = []
    private var historyIndex: Int?

    private init() {
        history = UserDefaults.standard.stringArray(forKey: "mars.prompt.history.v1") ?? []
    }

    func recordPrompt(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        history.removeAll { $0 == trimmed }
        history.append(trimmed)
        if history.count > 100 { history.removeFirst(history.count - 100) }
        UserDefaults.standard.set(history, forKey: "mars.prompt.history.v1")
        historyIndex = nil
    }

    func recallPrevious() -> String? {
        guard !history.isEmpty else { return nil }
        let next = historyIndex.map { max(0, $0 - 1) } ?? (history.count - 1)
        historyIndex = next
        return history[next]
    }

    func recallNext() -> String? {
        guard let idx = historyIndex else { return nil }
        if idx + 1 >= history.count {
            historyIndex = nil
            return ""
        }
        historyIndex = idx + 1
        return history[idx + 1]
    }

    func enqueue(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, queued.count < 8 else { return }
        queued.append(QueuedPrompt(text: trimmed))
    }

    func popNext() -> String? {
        guard !queued.isEmpty else { return nil }
        return queued.removeFirst().text
    }

    func remove(_ id: UUID) {
        queued.removeAll { $0.id == id }
    }

    func promote(_ id: UUID) {
        guard let idx = queued.firstIndex(where: { $0.id == id }), idx > 0 else { return }
        let item = queued.remove(at: idx)
        queued.insert(item, at: 0)
    }

    /// Read an image from the macOS clipboard as bounded PNG data (<= 8 MiB).
    static func clipboardImagePNG() -> Data? {
        let pb = NSPasteboard.general
        if let png = pb.data(forType: .png), png.count <= 8 * 1024 * 1024 {
            return png
        }
        if let tiff = pb.data(forType: .tiff),
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]),
           png.count <= 8 * 1024 * 1024 {
            return png
        }
        return nil
    }
}

struct ComposerQueueStrip: View {
    @ObservedObject var store = ComposerQueueStore.shared
    var onEdit: (String) -> Void

    var body: some View {
        if !store.queued.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: "text.line.first.and.arrowtriangle.forward")
                        .font(.caption)
                    Text("\(store.queued.count) queued follow-up\(store.queued.count == 1 ? "" : "s")")
                        .font(.caption.weight(.medium))
                    Spacer()
                    Picker("", selection: $store.mode) {
                        ForEach(FollowUpMode.allCases, id: \.self) { m in
                            Text(m.rawValue).tag(m)
                        }
                    }.pickerStyle(.segmented).frame(width: 120)
                }
                ForEach(store.queued) { item in
                    HStack(spacing: 8) {
                        Text(item.text).font(.caption).lineLimit(1).truncationMode(.tail)
                        Spacer()
                        Button("Up") { store.promote(item.id) }.buttonStyle(.plain).font(.caption2)
                        Button("Edit") {
                            store.remove(item.id)
                            onEdit(item.text)
                        }.buttonStyle(.plain).font(.caption2)
                        Button {
                            store.remove(item.id)
                        } label: {
                            Image(systemName: "xmark.circle.fill").font(.caption)
                        }.buttonStyle(.plain)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(DesignTokens.hover, in: RoundedRectangle(cornerRadius: 6))
                }
            }
            .padding(8)
            .frame(maxWidth: DesignTokens.composerWidth, alignment: .leading)
            .background(DesignTokens.selected.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
        }
    }
}
