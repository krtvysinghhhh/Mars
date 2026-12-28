import AppKit
import Darwin
import Foundation
import SwiftUI
import Security
import LocalAuthentication
import Network
import CryptoKit
import UniformTypeIdentifiers

struct SidebarRow: View {
    let title: String
    let symbol: String
    var selected: Bool = false
    var compact = false
    var prominent = true
    var action: () -> Void
    @ViewState private var hovering = false
    var body: some View {
        Button(action: action) {
            if compact {
                Image(systemName: symbol)
                    .font(.system(.title3))
                    .foregroundColor(DesignTokens.primaryText.opacity(selected ? 1 : 0.8))
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: DesignTokens.rowHeight)
                    .background(selected ? DesignTokens.selected : (hovering ? DesignTokens.hover : Color.clear),
                                in: RoundedRectangle(cornerRadius: DesignTokens.rowRadius))
            } else {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(.title3))
                    .foregroundColor(DesignTokens.primaryText.opacity(0.8))
                    .frame(width: 20)
                Text(title)
                    .font(.system(.body, weight: prominent ? .semibold : .regular))
                    .foregroundColor(DesignTokens.primaryText)
                Spacer()
            }
            .padding(.horizontal, 12)
            .frame(minHeight: DesignTokens.rowHeight)
            .background(selected ? DesignTokens.selected : (hovering ? DesignTokens.hover : Color.clear),
                        in: RoundedRectangle(cornerRadius: DesignTokens.rowRadius))
            }
        }
        .buttonStyle(.plain)
        .help(title)
        .onHover { hovering = $0 }
        .modifier(HoverMotion(hovering: hovering))
        .accessibilityLabel(title)
    }
}

struct ConversationRow<MenuContent: View>: View {
    let item: Runner.SessionItem
    let selected: Bool
    var running = false
    var compact = false
    var onSelect: () -> Void
    @ViewBuilder var menu: () -> MenuContent
    @ViewState private var hovering = false
    @FocusState private var focused: Bool
    @FocusState private var menuFocused: Bool
    var body: some View {
        HStack(spacing: 2) {
        Button(action: onSelect) {
            HStack(spacing: 8) {
                // Reserved slot keeps every title's left edge aligned.
                Group {
                    if item.pinned {
                        Image(systemName: "pin.fill")
                            .font(.system(.footnote))
                            .foregroundColor(DesignTokens.mutedText)
                    }
                }.frame(width: compact ? 0 : 12)
                if compact {
                    Image(systemName: running ? "arrow.triangle.2.circlepath" : "bubble.left")
                        .font(.system(.body))
                } else {
                    Text(item.title.isEmpty ? item.id : item.title)
                        .font(.system(.body))
                        .foregroundColor(DesignTokens.primaryText)
                        .lineLimit(1)
                }
                Spacer()
                if running && !compact {
                    ProgressView().controlSize(.mini)
                }
            }
            .padding(.horizontal, compact ? 4 : 12)
            .frame(minHeight: DesignTokens.rowHeight)
            .background(selected ? DesignTokens.selected : (hovering ? DesignTokens.hover : Color.clear),
                        in: RoundedRectangle(cornerRadius: DesignTokens.rowRadius))
        }
        .buttonStyle(.plain)
        .focused($focused)
        .onHover { hovering = $0 }
        .modifier(HoverMotion(hovering: hovering))
        .contextMenu { menu() }
        .help(item.title.isEmpty ? item.id : item.title)
        .accessibilityLabel("Open conversation \(item.title)")
        if !compact {
            // Revealed on hover or keyboard focus. Opacity (not removal)
            // keeps the menu in the accessibility hierarchy for VoiceOver.
            Menu { menu() } label: { Image(systemName: "ellipsis").frame(width: 24, height: 24) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .focused($menuFocused)
                .opacity(hovering || focused || menuFocused ? 1 : 0)
                .accessibilityLabel("Actions for \(item.title)")
        }
        }
    }
}

// Display only the selected ID, not a fabricated marketing name. Preserve the
// original route/ID separately in the tooltip and accessibility label.
enum ComposerModel {
    static func label(_ id: String) -> String {
        let leaf = id.split(separator: "/").last.map(String.init) ?? id
        let words = leaf.split(whereSeparator: { $0 == "-" || $0 == "_" })
        let short = words.prefix(4).map { word in
            word.lowercased() == "gpt" ? "GPT" : String(word)
        }.joined(separator: " ")
        return words.count > 4 ? short + "…" : short
    }
    static func efforts(route: String, advertised: [String]?) -> [String] {
        guard route == "openrouter", let advertised else { return [] }
        return ["none", "minimal", "low", "medium", "high", "xhigh", "max"].filter { advertised.contains($0) }
    }
}

struct ReasoningControl: View {
    let levels: [String]
    @Binding var selection: String
    let disabled: Bool
    @ViewState private var open = false
    var body: some View {
        Button { open = true } label: {
            HStack(spacing: 4) {
                Image(systemName: "slider.horizontal.3")
                Text(levels.isEmpty ? "N/A" : selection.isEmpty ? "Auto" : selection == "xhigh" ? "X-high" : selection.capitalized)
                    .font(.callout).lineLimit(1)
            }.frame(minHeight: 32)
        }
        .buttonStyle(.plain)
        .disabled(disabled || levels.isEmpty)
        .help(levels.isEmpty ? "This model does not advertise adjustable reasoning" : "Reasoning intensity")
        .accessibilityLabel("Reasoning intensity")
        .accessibilityValue(levels.isEmpty ? "Unavailable" : (selection.isEmpty ? "Provider default" : selection))
        .popover(isPresented: $open, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Reasoning intensity").font(.headline)
                Text(selection.isEmpty ? "Provider default" : selection.capitalized).font(.body)
                if levels.count > 1 {
                    Slider(value: Binding(get: {
                        Double(levels.firstIndex(of: selection) ?? 0)
                    }, set: { value in
                        selection = levels[min(max(Int(value.rounded()), 0), levels.count - 1)]
                    }), in: 0...Double(levels.count - 1), step: 1)
                        .accessibilityLabel("Supported reasoning levels")
                        .accessibilityValue(selection.isEmpty ? "Provider default" : selection)
                    HStack {
                        Text(levels.first?.capitalized ?? "").font(.caption)
                        Spacer()
                        Text(levels.last?.capitalized ?? "").font(.caption)
                    }
                } else if let level = levels.first {
                    Button("Use " + level.capitalized) { selection = level }
                }
                Button("Use provider default") { selection = "" }
                Text("Only levels advertised by this model are available.").font(.caption).foregroundColor(.secondary)
            }.padding(16).frame(width: 260)
        }
    }
}

struct ChatComposer<ToolsContent: View, Connection: View>: View {
    @ObservedObject private var theme = MarsTheme.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var text: String
    let isActive: Bool
    let canSend: Bool
    var focused: FocusState<Bool>.Binding
    var onSend: () -> Void
    var onStop: () -> Void
    var onAttach: () -> Void
    var onImage: () -> Void
    let selectedModel: String
    let destination: String
    let reasoningLevels: [String]
    @Binding var reasoningEffort: String
    @Binding var showModels: Bool
    let verified: Bool
    let listed: Bool
    private var connectionState: String {
        if selectedModel.isEmpty { return "Choose model" }
        if verified { return "Chat verified" }
        return listed ? "Listed · untested" : "Not tested"
    }
    @ViewBuilder var connection: () -> Connection
    @ViewBuilder var tools: () -> ToolsContent
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topLeading) {
                if text.isEmpty {
                    Text("Ask anything...")
                        .font(DesignTokens.prose)
                        .foregroundColor(DesignTokens.mutedText)
                        .padding(.top, 1)
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $text)
                    .focused(focused)
                    .font(DesignTokens.prose)
                    .scrollContentBackground(.hidden)
                    .background(Color.clear)
                    .frame(height: editorHeight)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: editorHeight)
                    .accessibilityLabel("Message")
                    .accessibilityIdentifier("mars.composer")
            }
            HStack(spacing: 9) {
                Menu {
                    Button("Add files for text review…", action: onAttach)
                        .keyboardShortcut("o", modifiers: [.command, .shift])
                    Button("Add original image or supported PDF…", action: onImage)
                } label: {
                    Image(systemName: "paperclip").font(.system(.title3, weight: .medium))
                        .frame(width: 28, height: 32)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .disabled(isActive)
                .help("Add files, screenshots, or documents")
                .accessibilityLabel("Attach files")
                Menu {
                    tools()
                } label: {
                    Image(systemName: "wrench.and.screwdriver").font(.system(.title3, weight: .medium))
                }
                .menuStyle(.borderlessButton)
                .disabled(isActive)
                .help("Tools")
                .accessibilityLabel("Tools")
                .frame(width: 32, height: 32)
                Button { showModels = true } label: {
                    if selectedModel.isEmpty {
                        HStack(spacing: 6) {
                            Image(systemName: "key.horizontal")
                            Text("Connect a model").font(.callout.weight(.semibold))
                        }
                        .foregroundColor(DesignTokens.onInk)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 32)
                        .background(DesignTokens.ink, in: Capsule())
                        .contentShape(Capsule())
                    } else {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(verified ? Color.green : (listed ? Color.orange : Color.secondary))
                                .frame(width: 8, height: 8)
                                .accessibilityHidden(true)
                            Text(selectedModel).font(.body.weight(.medium)).lineLimit(1).truncationMode(.tail)
                            Image(systemName: "chevron.down").font(.caption)
                        }.frame(minHeight: 32).contentShape(Rectangle())
                    }
                }
                .buttonStyle(.plain)
                .disabled(isActive)
                .help(selectedModel.isEmpty ? "Connect a provider" : destination + " · " + connectionState)
                .accessibilityLabel("Providers and models: \(selectedModel.isEmpty ? "Choose a model" : destination)")
                .accessibilityValue(connectionState)
                .accessibilityIdentifier("mars.connection")
                .popover(isPresented: $showModels, arrowEdge: .top) { connection() }
                if !selectedModel.isEmpty {
                    ReasoningControl(levels: reasoningLevels, selection: $reasoningEffort, disabled: isActive)
                }
                Spacer(minLength: 0)
                if isActive {
                    Button(action: onStop) {
                        HStack(spacing: 5) {
                            Image(systemName: "stop.fill")
                            Text("Stop").font(.body.weight(.semibold))
                        }.padding(.horizontal, 12).frame(height: 34)
                            .foregroundColor(DesignTokens.onInk)
                            .background(DesignTokens.ink, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel("Stop generating")
                    .accessibilityIdentifier("mars.stop")
                    .help("Stop generating (Esc)")
                } else {
                    Button(action: onSend) {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.up").font(.system(.title3, weight: .semibold))
                            Text("Send").font(.body.weight(.semibold))
                        }
                        .padding(.horizontal, 12)
                        .frame(height: 34)
                        .foregroundColor(canSend ? DesignTokens.onInk : DesignTokens.mutedText.opacity(0.55))
                        .background(canSend ? DesignTokens.ink : DesignTokens.hover, in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!canSend)
                    .accessibilityLabel("Send message")
                    .accessibilityIdentifier("mars.send")
                    .help(canSend ? "Send to " + destination + " (⌘Return)" : "Select a model and type a message")
                }
            }
        }
        .padding(14 * theme.spacing)
        .frame(maxWidth: DesignTokens.composerWidth)
        .background(theme.composer, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(alignment: .bottom) {
            Capsule().fill(theme.accent.opacity(focused.wrappedValue ? 0.65 : 0))
                .frame(width: 32, height: 2).padding(.bottom, 4)
        }
    }
    var editorHeight: CGFloat {
        var lines = 1, column = 0
        for ch in text {
            if ch == "\n" { lines += 1; column = 0 }
            else { if column == 58 { lines += 1; column = 0 }; column += 1 }
            if lines >= 7 { return 154 }
        }
        return min(154, max(44, CGFloat(lines) * 22 + 6))
    }
}

struct EmptyConversationView<ComposerContent: View>: View {
    @ViewBuilder var composer: () -> ComposerContent
    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 12) {
                Spacer(minLength: 8)
                Text("Welcome")
                    .font(.system(.largeTitle, weight: .medium))
                    .tracking(-0.8)
                    .foregroundStyle(Color.primary.opacity(0.85))
                    .multilineTextAlignment(.center).lineLimit(1).minimumScaleFactor(0.8)
                    .padding(.horizontal, 24)
                Spacer(minLength: 8)
                composer().padding(.bottom, 12)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct WorkspaceToolbar<SelectorContent: View, TrailingContent: View>: View {
    @ViewBuilder var selector: () -> SelectorContent
    @ViewBuilder var trailing: () -> TrailingContent
    var body: some View {
        HStack(spacing: 8) {
            selector()
            trailing()
        }
        .padding(.horizontal, 16)
        .frame(height: 44)
    }
}
