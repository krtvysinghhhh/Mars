import AppKit
import Foundation
import SwiftUI

/// Priority-ordered sidebar thread status indicators (inspired by T3 Code).
enum ThreadStatusKind {
    case pendingApproval
    case needsInput
    case working
    case planReady
    case unreadDone
    case idle

    var color: Color {
        switch self {
        case .pendingApproval: return .orange
        case .needsInput: return .indigo
        case .working: return .blue
        case .planReady: return .purple
        case .unreadDone: return .green
        case .idle: return .clear
        }
    }

    var label: String {
        switch self {
        case .pendingApproval: return "Pending approval"
        case .needsInput: return "Needs input"
        case .working: return "Working"
        case .planReady: return "Plan ready"
        case .unreadDone: return "Completed"
        case .idle: return ""
        }
    }
}

struct ThreadStatusDot: View {
    let kind: ThreadStatusKind
    var body: some View {
        if kind != .idle {
            Circle()
                .fill(kind.color)
                .frame(width: 7, height: 7)
                .help(kind.label)
                .accessibilityLabel(kind.label)
        }
    }
}

/// Thread snooze store: hide threads until a deadline with automatic wake.
@MainActor
final class ThreadSnoozeStore: ObservableObject {
    static let shared = ThreadSnoozeStore()
    @Published private(set) var snoozedUntil: [String: Date] = [:]
    private let key = "mars.threads.snoozed.v1"

    private init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let decoded = try? JSONDecoder().decode([String: Date].self, from: data) {
            snoozedUntil = decoded
        }
    }

    func snooze(_ sessionId: String, hours: Double) {
        snoozedUntil[sessionId] = Date().addingTimeInterval(hours * 3600)
        persist()
    }

    func wake(_ sessionId: String) {
        snoozedUntil.removeValue(forKey: sessionId)
        persist()
    }

    func isSnoozed(_ sessionId: String) -> Bool {
        guard let until = snoozedUntil[sessionId] else { return false }
        if until <= Date() {
            snoozedUntil.removeValue(forKey: sessionId)
            persist()
            return false
        }
        return true
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(snoozedUntil) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

/// Subtle deduped macOS system sound cues for turn completion, approvals, and errors.
enum MarsSoundCue {
    private static var lastPlayed = Date.distantPast
    static func play(_ kind: String) {
        guard UserDefaults.standard.bool(forKey: "mars.sounds.enabled") else { return }
        let now = Date()
        guard now.timeIntervalSince(lastPlayed) >= 1.5 else { return }
        lastPlayed = now
        let name: NSSound.Name
        switch kind {
        case "approval": name = NSSound.Name("Tink")
        case "error": name = NSSound.Name("Basso")
        default: name = NSSound.Name("Glass")
        }
        NSSound(named: name)?.play()
    }
}

/// Optional macOS menu-bar status item for background Local API Server / schedules keep-alive.
@MainActor
final class MarsTrayController: ObservableObject {
    static let shared = MarsTrayController()
    @Published var enabled = false
    private var statusItem: NSStatusItem?

    func setEnabled(_ on: Bool) {
        enabled = on
        if on {
            guard statusItem == nil else { return }
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            item.button?.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: "Mars")
            let menu = NSMenu()
            menu.addItem(withTitle: "Open Mars", action: #selector(openApp), keyEquivalent: "")
            menu.addItem(NSMenuItem.separator())
            menu.addItem(withTitle: "Quit Mars", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
            menu.items.first?.target = self
            item.menu = menu
            statusItem = item
        } else {
            if let item = statusItem { NSStatusBar.system.removeStatusItem(item) }
            statusItem = nil
        }
    }

    @objc private func openApp() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.windows.first?.makeKeyAndOrderFront(nil)
    }
}

/// First-run Apple Silicon Hardware Onboarding Wizard.
struct AppleSiliconOnboardingSheet: View {
    @Environment(\.dismiss) private var dismiss
    var onOpenHub: () -> Void
    var onOpenLocalServer: () -> Void

    private var ramGB: Int {
        Int(round(Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824.0))
    }

    private var recommendation: String {
        switch ramGB {
        case ..<12: return "8 GB Unified Memory detected — best fit: 3B–4B Q4_K_M GGUF or MLX 4-bit."
        case 12..<24: return "\(ramGB) GB Unified Memory detected — best fit: 7B–14B Q4_K_M GGUF or MLX 4-bit."
        case 24..<48: return "\(ramGB) GB Unified Memory detected — best fit: 14B–32B Q4_K_M or 8B Q8_0."
        default: return "\(ramGB) GB Unified Memory detected — best fit: 32B–70B Q4_K_M / MLX 4-bit."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Apple Silicon Setup Wizard").font(.title3.weight(.semibold))
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Label(recommendation, systemImage: "memorychip").font(.callout)
            Text("Mars runs local models privately via persistent `llama-server` or Apple Silicon MLX, or connects to 19+ cloud providers with Keychain-protected keys.")
                .font(.caption).foregroundColor(.secondary)
            HStack(spacing: 10) {
                Button("Browse Model Hub") { dismiss(); onOpenHub() }.buttonStyle(.borderedProminent)
                Button("Configure Local Server") { dismiss(); onOpenLocalServer() }
                Toggle("Menu-bar tray icon", isOn: Binding(
                    get: { MarsTrayController.shared.enabled },
                    set: { MarsTrayController.shared.setEnabled($0) }
                ))
            }
        }
        .padding(20)
        .frame(width: 540)
    }
}
