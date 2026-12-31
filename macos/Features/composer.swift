import AppKit
import Foundation
import SwiftUI

/// Shared geometry for the compact icon-only sidebar. Every row (navigation,
/// conversations, search and settings) uses the same centered icon column.
enum SidebarMetrics {
    static let rowHeight = DesignTokens.rowHeight
    static let iconColumn = DesignTokens.compactIconColumn
    static func compactIconFrame(containerWidth: CGFloat) -> CGRect {
        let width = min(iconColumn, max(0, containerWidth))
        return CGRect(x: (max(0, containerWidth) - width) / 2,
                      y: (rowHeight - width) / 2, width: width, height: width)
    }
    static let expandWidth: CGFloat = 260
}

struct CompactSidebarIcon: View {
    let symbol: String
    var selected = false
    var hovering = false
    var focused = false
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        Image(systemName: symbol)
            .font(.system(.body, weight: selected ? .semibold : .regular))
            .foregroundColor(DesignTokens.primaryText.opacity(selected ? 1 : 0.85))
            .frame(width: SidebarMetrics.iconColumn, height: SidebarMetrics.iconColumn)
            .frame(maxWidth: .infinity)
            .frame(height: SidebarMetrics.rowHeight)
            .background(selected ? DesignTokens.selected : (hovering && enabled ? DesignTokens.hover : Color.clear),
                        in: RoundedRectangle(cornerRadius: DesignTokens.rowRadius))
            .overlay(RoundedRectangle(cornerRadius: DesignTokens.rowRadius)
                .strokeBorder(DesignTokens.primaryText.opacity(focused && enabled ? 0.7 : 0), lineWidth: 2))
            .opacity(enabled ? 1 : 0.45)
            .contentShape(Rectangle())
    }
}

struct SidebarCompactButton: View {
    let title: String
    let symbol: String
    var selected = false
    var action: () -> Void
    @ViewState private var hovering = false
    @FocusState private var focused: Bool
    var body: some View {
        Button(action: action) {
            CompactSidebarIcon(symbol: symbol, selected: selected, hovering: hovering, focused: focused)
        }
        .buttonStyle(.plain)
        .focused($focused)
        .onHover { hovering = $0 }
        .modifier(HoverMotion(hovering: hovering))
        .help(title)
        .accessibilityLabel(title)
    }
}

struct SidebarSearchField: View {
    @Binding var text: String
    var focused: FocusState<Bool>.Binding
    var onSubmit: () -> Void
    var onClear: () -> Void
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(.body))
                .foregroundColor(DesignTokens.secondaryText)
                .accessibilityHidden(true)
            TextField("Search conversations", text: $text)
                .textFieldStyle(.plain)
                .font(.system(.body))
                .focused(focused)
                .onSubmit(onSubmit)
                .onExitCommand {
                    if text.isEmpty { focused.wrappedValue = false } else { onClear() }
                }
                .accessibilityLabel("Search conversations in the current project")
            if !text.isEmpty {
                Button(action: onClear) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(.callout))
                        .foregroundColor(DesignTokens.secondaryText)
                }
                .buttonStyle(.plain)
                .help("Clear search")
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(focused.wrappedValue ? DesignTokens.hover : Color.clear,
                    in: RoundedRectangle(cornerRadius: DesignTokens.rowRadius))
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(focused.wrappedValue ? DesignTokens.border : Color.clear)
                .frame(height: 1)
                .padding(.horizontal, 6)
        }
        .contentShape(Rectangle())
        .onTapGesture { focused.wrappedValue = true }
    }
}

struct SidebarHoverRowLabel: View {
    let title: String
    let symbol: String
    @ViewState private var hovering = false
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(.body))
                .foregroundColor(DesignTokens.primaryText.opacity(0.85))
                .frame(width: SidebarMetrics.iconColumn)
            Text(title)
                .font(.system(.body))
                .foregroundColor(DesignTokens.primaryText)
                .lineLimit(1)
            Spacer()
        }
        .padding(.horizontal, 10)
        .frame(height: SidebarMetrics.rowHeight)
        .background(hovering && enabled ? DesignTokens.hover : Color.clear,
                    in: RoundedRectangle(cornerRadius: DesignTokens.rowRadius))
        .opacity(enabled ? 1 : 0.45)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}

struct SidebarRow: View {
    let title: String
    let symbol: String
    var selected: Bool = false
    var compact = false
    var prominent = true
    var action: () -> Void
    @ViewState private var hovering = false
    @Environment(\.isEnabled) private var enabled
    @FocusState private var focused: Bool
    var body: some View {
        Button(action: action) {
            if compact {
                CompactSidebarIcon(symbol: symbol, selected: selected, hovering: hovering, focused: focused)
            } else {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(.body))
                    .foregroundColor(DesignTokens.primaryText.opacity(0.85))
                    .frame(width: SidebarMetrics.iconColumn)
                Text(title)
                    .font(.system(.body, weight: prominent ? .semibold : .regular))
                    .foregroundColor(DesignTokens.primaryText)
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 10)
            .frame(height: SidebarMetrics.rowHeight)
            .background(selected ? DesignTokens.selected : (hovering && enabled ? DesignTokens.hover : Color.clear),
                        in: RoundedRectangle(cornerRadius: DesignTokens.rowRadius))
            .overlay(RoundedRectangle(cornerRadius: DesignTokens.rowRadius)
                .strokeBorder(DesignTokens.primaryText.opacity(focused && enabled ? 0.7 : 0), lineWidth: 2))
            .opacity(enabled ? 1 : 0.45)
            }
        }
        .buttonStyle(.plain)
        .focused($focused)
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
    @Environment(\.isEnabled) private var enabled
    @FocusState private var focused: Bool
    @FocusState private var menuFocused: Bool
    var body: some View {
        HStack(spacing: 2) {
        Button(action: onSelect) {
            if compact {
                CompactSidebarIcon(symbol: running ? "arrow.triangle.2.circlepath" : "bubble.left",
                                   selected: selected, hovering: hovering, focused: focused)
            } else {
            HStack(spacing: 8) {
                // Reserved slot keeps every title's left edge aligned.
                Group {
                    if item.pinned {
                        Image(systemName: "pin.fill")
                            .font(.system(.footnote))
                            .foregroundColor(DesignTokens.mutedText)
                    }
                }.frame(width: 12)
                Text(item.title.isEmpty ? item.id : item.title)
                    .font(.system(.body))
                    .foregroundColor(DesignTokens.primaryText)
                    .lineLimit(1)
                Spacer()
                if running {
                    ProgressView().controlSize(.mini)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: SidebarMetrics.rowHeight)
            .background(selected ? DesignTokens.selected : (hovering && enabled ? DesignTokens.hover : Color.clear),
                        in: RoundedRectangle(cornerRadius: DesignTokens.rowRadius))
            .overlay(RoundedRectangle(cornerRadius: DesignTokens.rowRadius)
                .strokeBorder(DesignTokens.primaryText.opacity(focused && enabled ? 0.7 : 0), lineWidth: 2))
            .opacity(enabled ? 1 : 0.45)
            }
        }
        .buttonStyle(.plain)
        .focused($focused)
        .onHover { hovering = $0 }
        .modifier(HoverMotion(hovering: hovering))
        .contextMenu { menu() }
        .help(item.title.isEmpty ? item.id : item.title)
        .accessibilityLabel("Open conversation \(item.title.isEmpty ? item.id : item.title)")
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

enum ComposerKeyAction: Equatable { case send, newline, ignore, pass }

enum ComposerKey {
    /// Return sends; Shift+Return inserts a newline. Empty and in-flight
    /// submissions consume Return without sending.
    static func action(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, canSend: Bool) -> ComposerKeyAction {
        guard keyCode == 36 || keyCode == 76 else { return .pass }
        if modifiers.contains(.shift) { return .newline }
        if modifiers.contains(.command) || modifiers.contains(.option) || modifiers.contains(.control) { return .pass }
        return canSend ? .send : .ignore
    }
}

final class ComposerNSTextView: NSTextView {
    var onSubmit: (() -> Void)?
    var canSend: () -> Bool = { false }
    override func keyDown(with event: NSEvent) {
        // Never intercept Return while an input method is composing text.
        if hasMarkedText() { super.keyDown(with: event); return }
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        switch ComposerKey.action(keyCode: event.keyCode, modifiers: modifiers, canSend: canSend()) {
        case .send: onSubmit?()
        case .newline: insertNewline(nil)
        case .ignore: break
        case .pass: super.keyDown(with: event)
        }
    }
}

struct ComposerTextEditor: NSViewRepresentable {
    @Binding var text: String
    var focused: FocusState<Bool>.Binding
    let canSend: Bool
    var onSubmit: () -> Void
    @ObservedObject private var textSettings = TextSettings.shared

    static func font(for size: TextSize) -> NSFont {
        let point: CGFloat
        switch size {
        case .small: point = 12
        case .medium: point = 13
        case .large: point = 15
        case .extraLarge: point = 17
        }
        // Follow the system accessibility text size on top of the app setting.
        let systemBody = NSFont.preferredFont(forTextStyle: .body).pointSize
        let scale = max(0.8, min(2.0, systemBody / 13))
        return NSFont.systemFont(ofSize: point * scale, weight: .regular)
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        var focused: FocusState<Bool>.Binding
        var canSend: () -> Bool
        var onSubmit: () -> Void
        weak var textView: ComposerNSTextView?
        init(_ parent: ComposerTextEditor) {
            text = parent.$text
            focused = parent.focused
            canSend = { parent.canSend }
            onSubmit = parent.onSubmit
        }
        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            if text.wrappedValue != textView.string { text.wrappedValue = textView.string }
        }
        func textDidBeginEditing(_ notification: Notification) {
            if !focused.wrappedValue { focused.wrappedValue = true }
        }
        func textDidEndEditing(_ notification: Notification) {
            if focused.wrappedValue { focused.wrappedValue = false }
        }
        func submit() {
            guard canSend() else { return }
            onSubmit()
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        let view = ComposerNSTextView()
        view.delegate = context.coordinator
        view.drawsBackground = false
        view.isEditable = true
        view.isSelectable = true
        view.isRichText = false
        view.importsGraphics = false
        view.allowsUndo = true
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.textContainerInset = NSSize(width: 0, height: 3)
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.font = Self.font(for: textSettings.size)
        view.textColor = .labelColor
        view.insertionPointColor = .labelColor
        view.string = text
        view.onSubmit = { [weak coordinator = context.coordinator] in coordinator?.submit() }
        view.canSend = { [weak coordinator = context.coordinator] in coordinator?.canSend() ?? false }
        context.coordinator.textView = view
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? ComposerNSTextView else { return }
        context.coordinator.text = $text
        context.coordinator.focused = focused
        context.coordinator.canSend = { canSend }
        context.coordinator.onSubmit = onSubmit
        let font = Self.font(for: textSettings.size)
        if view.font != font {
            view.font = font
            view.typingAttributes[.font] = font
        }
        if view.string != text && !view.hasMarkedText() {
            let selection = view.selectedRange()
            view.string = text
            let length = (text as NSString).length
            view.setSelectedRange(NSRange(location: min(selection.location, length), length: 0))
        }
        if focused.wrappedValue && view.window?.firstResponder !== view {
            DispatchQueue.main.async {
                guard focused.wrappedValue, let window = view.window, window.firstResponder !== view else { return }
                window.makeFirstResponder(view)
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
        guard !route.isEmpty, let advertised else { return [] }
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
    @ObservedObject private var textSettings = TextSettings.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var text: String
    let isActive: Bool
    let canSend: Bool
    var focused: FocusState<Bool>.Binding
    var onSend: () -> Void
    var onStop: () -> Void
    var onAttach: () -> Void
    var onImage: () -> Void
    var onAttachRepository: () -> Void = {}
    var attachedRepositories: [AttachedRepository] = []
    var onRemoveRepository: (String) -> Void = { _ in }
    var onRefreshRepository: (String) -> Void = { _ in }
    let selectedModel: String
    let selectedProvider: String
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
    /// Presentation only: the stored model identifier is never rewritten.
    static func displayModel(_ identifier: String) -> String {
        identifier.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "_", with: " ")
            .split(separator: " ", omittingEmptySubsequences: true)
            .filter { token in
                let upper = token.uppercased()
                // Keep readable family/parameter names while trimming noisy quantization/build tags in the compact chip.
                return !["8K", "16K", "32K", "LC100K", "MIX1", "EP2", "Q4", "K", "M", "Q5", "Q6", "Q8", "GGUF"].contains(upper)
            }
            .joined(separator: " ")
            .uppercased()
    }
    private var modelLabel: String { Self.displayModel(selectedModel) }
    @ViewBuilder var connection: () -> Connection
    @ViewBuilder var tools: () -> ToolsContent
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !attachedRepositories.isEmpty {
                RepositoryChipsStrip(
                    repositories: attachedRepositories,
                    disabled: isActive,
                    onRemove: onRemoveRepository,
                    onRefresh: onRefreshRepository
                )
            }
            ZStack(alignment: .topLeading) {
                if text.isEmpty {
                    Text("Ask anything...")
                        .font(DesignTokens.prose)
                        .foregroundColor(DesignTokens.mutedText)
                        .padding(.top, 3)
                        .padding(.leading, 1)
                        .allowsHitTesting(false)
                }
                ComposerTextEditor(text: $text, focused: focused, canSend: canSend && !isActive,
                                   onSubmit: { if canSend && !isActive { onSend() } })
                    .frame(height: editorHeight)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: editorHeight)
                    .accessibilityLabel("Message")
                    .accessibilityIdentifier("mars.composer")
            }
            HStack(spacing: 9) {
                Menu {
                    Button("Add files or images…", action: onAttach)
                        .keyboardShortcut("o", modifiers: [.command, .shift])
                    Button("Attach repository…", action: onAttachRepository)
                    Divider()
                    Menu("Tools") { tools() }
                } label: {
                    Image(systemName: "paperclip").font(.system(.title3, weight: .medium))
                        .frame(width: 28, height: 32)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .disabled(isActive)
                .help("Add files, screenshots, or documents")
                .accessibilityLabel("Attach files")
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
                            if verified || listed {
                                Image(systemName: verified ? "checkmark.circle.fill" : "exclamationmark.circle")
                                    .font(.caption)
                                    .foregroundColor(verified ? DesignTokens.success : DesignTokens.warning)
                                    .accessibilityHidden(true)
                            }
                            Text(verbatim: modelLabel)
                                .font(.system(.callout, weight: .medium))
                                .tracking(0.4)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Image(systemName: "chevron.down").font(.caption)
                        }.frame(minHeight: 32).contentShape(Rectangle())
                    }
                }
                .buttonStyle(.plain)
                .disabled(isActive)
                .help(selectedModel.isEmpty ? "Connect a provider" :
                    "\(selectedProvider) · \(selectedModel) — \(connectionState)")
                .accessibilityLabel(selectedModel.isEmpty ? "Providers and models: Choose a model" :
                    "Selected model: \(modelLabel). Provider: \(selectedProvider)")
                .accessibilityValue(connectionState)
                .accessibilityIdentifier("mars.connection")
                .popover(isPresented: $showModels, arrowEdge: .top) { connection() }
                if !reasoningLevels.isEmpty {
                    ReasoningControl(levels: reasoningLevels, selection: $reasoningEffort, disabled: isActive)
                }
                Spacer(minLength: 0)
                DictationButton(text: $text).disabled(isActive)
                if isActive {
                    Button(action: onStop) {
                        Image(systemName: "stop.fill").font(.system(.body, weight: .semibold))
                            .frame(width: 32, height: 32)
                            .foregroundColor(DesignTokens.onInk)
                            .background(DesignTokens.ink, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel("Stop generating")
                    .accessibilityIdentifier("mars.stop")
                    .help("Stop generating (Esc)")
                } else {
                    Button(action: onSend) {
                        Image(systemName: "arrow.up").font(.system(.body, weight: .semibold))
                            .frame(width: 32, height: 32)
                            .foregroundColor(canSend ? DesignTokens.onInk : DesignTokens.secondaryText)
                            .background(canSend ? DesignTokens.ink : DesignTokens.hover, in: Circle())
                            .overlay(Circle().strokeBorder(canSend ? Color.clear : DesignTokens.hairline, lineWidth: 1))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSend)
                    .accessibilityLabel("Send message")
                    .accessibilityIdentifier("mars.send")
                    .help(canSend ? "Send message (Return) · Shift+Return for a new line" : "Type a message to enable Send")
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
        let lineHeight: CGFloat
        switch textSettings.size {
        case .small: lineHeight = 19
        case .medium: lineHeight = 22
        case .large: lineHeight = 25
        case .extraLarge: lineHeight = 28
        }
        let maximum = lineHeight * 7 + 6
        var lines = 1, column = 0
        for ch in text {
            if ch == "\n" { lines += 1; column = 0 }
            else { if column == 58 { lines += 1; column = 0 }; column += 1 }
            if lines >= 7 { return maximum }
        }
        return min(maximum, max(lineHeight + 8, CGFloat(lines) * lineHeight + 8))
    }
}

struct EmptyConversationView<ComposerContent: View>: View {
    @ObservedObject private var profile = LocalProfileStore.shared
    @ViewBuilder var composer: () -> ComposerContent
    var body: some View {
        VStack(spacing: 22) {
            Spacer()
            Text("How can I help, \(profile.profile.name)?")
                .font(.system(.largeTitle, weight: .medium))
                .tracking(-0.6)
                .foregroundStyle(DesignTokens.primaryText)
                .multilineTextAlignment(.center).lineLimit(1).minimumScaleFactor(0.8)
                .padding(.horizontal, 24)
            composer()
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Monochromatic toolbar icon button: neutral hover, keyboard-focus ring
/// only while focused (never a persistent filled/selection box).
struct ToolbarIconButton: View {
    let symbol: String
    let title: String
    var action: () -> Void
    @ViewState private var hovering = false
    @FocusState private var focused: Bool
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(.body))
                .foregroundColor(DesignTokens.primaryText.opacity(0.85))
                .frame(width: 28, height: 28)
                .background(hovering ? DesignTokens.hover : Color.clear,
                            in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(DesignTokens.primaryText.opacity(focused ? 0.6 : 0), lineWidth: 1.5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($focused)
        .onHover { hovering = $0 }
        .help(title)
        .accessibilityLabel(title)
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
