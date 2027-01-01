import AppKit
import Foundation
import SwiftUI

enum TextSize: String, CaseIterable, Codable {
    case small = "Small", medium = "Medium", large = "Large", extraLarge = "Extra Large"
    static let defaultsKey = "mars.textSize"
    static let defaultValue = TextSize.medium
    static func load(from prefs: UserDefaults) -> TextSize {
        guard let raw = prefs.string(forKey: defaultsKey), let value = TextSize(rawValue: raw) else { return .medium }
        return value
    }
    /// Native accessibility-scalable text styles. Medium is the default app size.
    var dynamicTypeSize: DynamicTypeSize {
        switch self {
        case .small: return .medium
        case .medium: return .large
        case .large: return .xLarge
        case .extraLarge: return .xxLarge
        }
    }
    var id: String { rawValue }
}

final class TextSettings: ObservableObject {
    static let shared = TextSettings()
    @Published var size: TextSize {
        didSet { if oldValue != size { prefs.set(size.rawValue, forKey: TextSize.defaultsKey) } }
    }
    private let prefs: UserDefaults
    init(prefs: UserDefaults = .standard) {
        self.prefs = prefs
        self.size = TextSize.load(from: prefs)
    }
    /// Re-read after a backup restore replaces stored preferences.
    func reload() {
        let stored = TextSize.load(from: prefs)
        if size != stored { size = stored }
    }
}

final class MarsTheme: ObservableObject {
    static let shared = MarsTheme()
    enum Style: String, Codable, CaseIterable {
        case system = "System", obsidian = "Obsidian", black = "Pure Black", moon = "Moonlight"
        case midnight = "Midnight Blue", rose = "Rose", light = "Soft Light", custom = "Custom"
        var defaults: Palette {
            switch self {
            case .system: return Palette(mode: "system")
            case .obsidian: return Palette(main: 0x131315, sidebar: 0x19191C, composer: 0x212125)
            case .black: return Palette(main: 0, sidebar: 0x060606, composer: 0x111111, intensity: 0)
            case .moon:
                return Palette(main: 0x1B1A27, sidebar: 0x222131, composer: 0x2A293B, accent: 0xAA9CF9, glow: 0x9986FF)
            case .midnight:
                return Palette(main: 0x0B1422, sidebar: 0x101D2E, composer: 0x162638, accent: 0x82B8FF, glow: 0x477FE9)
            case .rose:
                return Palette(main: 0x201519, sidebar: 0x271B20, composer: 0x302228, accent: 0xFF91A8, glow: 0xE95F84)
            case .light:
                return Palette(main: 0xFAF9F7, sidebar: 0xF2F0EE, composer: 0xFFFFFF, accent: 0xAD3954, mode: "light")
            case .custom: return Palette()
            }
        }
    }
    struct Palette: Codable {
        var main: UInt32 = 0x141313
        var sidebar: UInt32 = 0x191819
        var composer: UInt32 = 0x232124
        var accent: UInt32 = 0xE5677D
        var glow: UInt32 = 0xC64C77
        var intensity = 0.015
        var contrast = 0.92
        var density = 1.0
        var mode = "dark"
    }
    struct State: Codable {
        var style = Style.system
        var overrides = [String: Palette]()
    }
    private let prefs: UserDefaults
    @Published var state: State {
        didSet {
            if let data = try? JSONEncoder().encode(state) { prefs.set(data, forKey: "mars.theme.v1") }
        }
    }
    init(prefs: UserDefaults = .standard) {
        self.prefs = prefs
        var initial = State()
        if let data = prefs.data(forKey: "mars.theme.v1"), data.count < 32768,
           let saved = try? JSONDecoder().decode(State.self, from: data) {
            initial = saved
        } else if let old = prefs.string(forKey: "mars.appearance"), ["light", "dark"].contains(old) {
            initial.overrides[Style.system.rawValue] = Palette(mode: old)
        }
        state = initial
    }
    var palette: Palette {
        get { state.overrides[state.style.rawValue] ?? state.style.defaults }
        set { state.overrides[state.style.rawValue] = newValue }
    }
    var scheme: ColorScheme? {
        palette.mode == "light" ? .light : (palette.mode == "dark" ? .dark : nil)
    }
    /// Reload persisted theme state after a local account backup restore.
    func reload() {
        guard let data = prefs.data(forKey: "mars.theme.v1"), data.count < 32768,
              let saved = try? JSONDecoder().decode(State.self, from: data) else { return }
        state = saved
    }
    static func luminance(_ rgb: UInt32) -> Double {
        func linear(_ shift: Int) -> Double {
            let component = Double((rgb >> shift) & 255) / 255
            return component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
        }
        return linear(16) * 0.2126 + linear(8) * 0.7152 + linear(0) * 0.0722
    }
    private func surfacePair(_ value: UInt32, light: UInt32, dark: UInt32) -> (light: UInt32, dark: UInt32) {
        let level = Self.luminance(value)
        return (level >= 0.70 ? value : light, level <= 0.05 ? value : dark)
    }
    func surface(_ value: UInt32, light: UInt32, dark: UInt32) -> Color {
        let pair = surfacePair(value, light: light, dark: dark)
        return DesignTokens.adaptive(light: pair.light, dark: pair.dark)
    }
    var main: Color { surface(palette.main, light: 0xFCFBFA, dark: 0x141313) }
    var sidebar: Color { surface(palette.sidebar, light: 0xF5F3F2, dark: 0x191819) }
    var composer: Color { surface(palette.composer, light: 0xF2F0F1, dark: 0x222124) }
    var accent: Color {
        let value = palette.accent, level = Self.luminance(value)
        let surfaces = [surfacePair(palette.main, light: 0xFCFBFA, dark: 0x141313),
                        surfacePair(palette.sidebar, light: 0xF5F3F2, dark: 0x191819),
                        surfacePair(palette.composer, light: 0xF2F0F1, dark: 0x222124),
                        (light: DesignTokens.selectedLight, dark: DesignTokens.selectedDark)]
        let lightFloor = surfaces.map { Self.luminance($0.light) }.min()!
        let darkCeiling = surfaces.map { Self.luminance($0.dark) }.max()!
        // Accent is also used for text, so preserve a chosen hue only when it
        // meets 4.5:1 against every resolved base and selected surface.
        return DesignTokens.adaptive(light: (lightFloor + 0.05) / (level + 0.05) >= 4.5 ? value : 0xA43655,
                                     dark: (level + 0.05) / (darkCeiling + 0.05) >= 4.5 ? value : 0xFA8DA2)
    }
    var text: Color { Color.primary.opacity(min(1, max(0.82, palette.contrast))) }
    var spacing: CGFloat { min(1.25, max(0.8, palette.density)) }
    func background(welcome: Bool) -> some View {
        let rgb = palette.glow
        let glow = DesignTokens.adaptive(light: rgb, dark: rgb)
        let amount = min(0.08, max(0, palette.intensity)) * (welcome ? 1 : 0.35)
        return main.overlay(RadialGradient(colors: [glow.opacity(amount), .clear],
                                           center: UnitPoint(x: 0.52, y: 0.34), startRadius: 0, endRadius: 530))
            .ignoresSafeArea().allowsHitTesting(false)
    }
}

struct ThemeEditor: View {
    @ObservedObject private var theme = MarsTheme.shared
    @ObservedObject private var text = TextSettings.shared
    @ViewState private var showAdvanced = false
    private func color(_ key: WritableKeyPath<MarsTheme.Palette, UInt32>) -> Binding<Color> {
        Binding(get: {
            let rgb = theme.palette[keyPath: key]
            return DesignTokens.adaptive(light: rgb, dark: rgb)
        }, set: { value in
            guard let rgb = NSColor(value).usingColorSpace(.sRGB) else { return }
            func byte(_ component: CGFloat) -> UInt32 { UInt32(min(255, max(0, (component * 255).rounded()))) }
            let red = byte(rgb.redComponent) << 16
            theme.palette[keyPath: key] = red | byte(rgb.greenComponent) << 8 | byte(rgb.blueComponent)
        })
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            GroupBox("Appearance mode") {
                VStack(alignment: .leading, spacing: 10) {
                    Picker("Appearance", selection: $theme.palette.mode) {
                        Text("System").tag("system")
                        Text("Light").tag("light")
                        Text("Dark").tag("dark")
                    }.pickerStyle(.segmented)
                    Picker("Theme", selection: $theme.state.style) {
                        ForEach(MarsTheme.Style.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                }.padding(6)
            }
            GroupBox("Typography") {
                VStack(alignment: .leading, spacing: 8) {
                    Picker("Text size", selection: $text.size) {
                        ForEach(TextSize.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented)
                    Text("Applies to messages, sidebar, composer and settings. Medium is the default.")
                        .font(.caption).foregroundColor(DesignTokens.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }.padding(6)
            }
            GroupBox("Accent & colors") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 16) {
                        ColorPicker("Accent", selection: color(\.accent), supportsOpacity: false)
                        ColorPicker("Glow", selection: color(\.glow), supportsOpacity: false)
                    }
                    HStack(spacing: 16) {
                        ColorPicker("Background", selection: color(\.main), supportsOpacity: false)
                        ColorPicker("Sidebar", selection: color(\.sidebar), supportsOpacity: false)
                        ColorPicker("Composer", selection: color(\.composer), supportsOpacity: false)
                    }
                    Text("Surfaces outside the readable contrast range automatically use a safe light or dark fallback.")
                        .font(.caption).foregroundColor(DesignTokens.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }.padding(6)
            }
            DisclosureGroup("Advanced customization", isExpanded: $showAdvanced) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Slider(value: $theme.palette.intensity, in: 0...0.08) { Text("Ambient glow") }
                        Text("\(Int((theme.palette.intensity / 0.08 * 100).rounded()))%")
                            .font(.caption.monospacedDigit()).foregroundColor(DesignTokens.secondaryText).frame(width: 42, alignment: .trailing)
                    }
                    HStack {
                        Slider(value: $theme.palette.contrast, in: 0.82...1) { Text("Text contrast") }
                        Text("\(Int((theme.palette.contrast * 100).rounded()))%")
                            .font(.caption.monospacedDigit()).foregroundColor(DesignTokens.secondaryText).frame(width: 42, alignment: .trailing)
                    }
                    HStack {
                        Slider(value: $theme.palette.density, in: 0.8...1.25) { Text("Interface spacing") }
                        Text(String(format: "%.2fx", theme.palette.density))
                            .font(.caption.monospacedDigit()).foregroundColor(DesignTokens.secondaryText).frame(width: 42, alignment: .trailing)
                    }
                }.padding(.top, 6)
            }
            GroupBox("Preview") {
                HStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Mars").font(.caption.weight(.semibold)).foregroundColor(theme.text)
                        Text("New Chat").font(.caption2).foregroundColor(theme.text)
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(DesignTokens.selected, in: RoundedRectangle(cornerRadius: 4))
                        Text("Models").font(.caption2).foregroundColor(DesignTokens.secondaryText)
                            .padding(.horizontal, 6)
                        Spacer()
                    }
                    .padding(8)
                    .frame(width: 96)
                    .background(theme.sidebar)
                    Divider()
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Spacer()
                            Text("Summarize this file").font(.caption).foregroundColor(theme.text)
                        }
                        Text("Here is a concise summary of the key points.").font(.caption).foregroundColor(theme.text)
                        Spacer()
                        HStack {
                            Text("Ask anything…").font(.caption2).foregroundColor(DesignTokens.secondaryText)
                            Spacer()
                            Text("Send").font(.caption2.weight(.medium))
                                .padding(.horizontal, 8).padding(.vertical, 3)
                                .background(theme.accent, in: Capsule())
                                .foregroundColor(.white)
                        }
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .background(theme.composer, in: RoundedRectangle(cornerRadius: 8))
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(theme.background(welcome: false))
                }
                .frame(height: 120)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(DesignTokens.hairline))
            }
            HStack {
                Button("Reset this theme") { theme.state.overrides.removeValue(forKey: theme.state.style.rawValue) }
                Spacer()
            }
        }
    }
}

enum DesignTokens {
    static func adaptive(light: UInt32, dark: UInt32, contrast: Bool = false) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let darkMode = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let high = appearance.bestMatch(from: [.accessibilityHighContrastDarkAqua, .accessibilityHighContrastAqua, .darkAqua, .aqua])
            let boost = contrast && (high == .accessibilityHighContrastDarkAqua || high == .accessibilityHighContrastAqua)
            let value: UInt32 = boost ? (darkMode ? 0xA1A0A5 : 0x47464B) : (darkMode ? dark : light)
            return NSColor(
                srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
                green: CGFloat((value >> 8) & 0xFF) / 255,
                blue: CGFloat(value & 0xFF) / 255,
                alpha: 1
            )
        })
    }
    static let workspace = adaptive(light: 0xFFFFFF, dark: 0x141313)
    static let sidebar = adaptive(light: 0xF7F3F2, dark: 0x191819)
    static let well = adaptive(light: 0xFFFFFF, dark: 0x0E0E0E)
    static let elevated = sidebar
    static let hover = adaptive(light: 0xF1EDED, dark: 0x201F20)
    static let selectedLight: UInt32 = 0xEBE7E7
    static let selectedDark: UInt32 = 0x2B2A2A
    static let selected = adaptive(light: selectedLight, dark: selectedDark)
    // Essential boundaries have margin beyond 3:1 on the allowed base surface
    // luminance range. Decorative message bubbles still use the quieter hairline.
    static let border = adaptive(light: 0x77737A, dark: 0x918D93, contrast: true)
    // Decorative separators only (message bubbles): intentionally quieter.
    static let hairline = adaptive(light: 0xCBC6CD, dark: 0x514D53, contrast: true)
    static let primaryText = adaptive(light: 0x1C1B1C, dark: 0xE5E2E1)
    static let secondaryText = adaptive(light: 0x47464B, dark: 0xA1A0A5)
    static let mutedText = secondaryText
    static let ink = adaptive(light: 0x18181B, dark: 0xE4E1E6)
    static let onInk = adaptive(light: 0xFFFFFF, dark: 0x1B1B1E)
    static let error = adaptive(light: 0xBA1A1A, dark: 0xFFB4AB)
    static let warning = adaptive(light: 0x9A5B00, dark: 0xFFB95C)
    static let success = adaptive(light: 0x1B6E3A, dark: 0x6FD68E)
    static let readingColumn: CGFloat = 720
    static let composerWidth: CGFloat = 680
    static let managementMaxWidth: CGFloat = 780
    static let sectionSpacing: CGFloat = 18
    static let cardPadding: CGFloat = 14
    static let panelRadius: CGFloat = 10
    static let controlRadius: CGFloat = 8
    /// Body size is the default for conversation, composer and sidebar text.
    static let prose = Font.body
    static let mono = Font.system(.callout, design: .monospaced)
    static let heading = Font.title2.weight(.semibold)
    static let sectionHeading = Font.headline.weight(.semibold)
    static let display = Font.system(.largeTitle, weight: .medium)
    static let rowHeight: CGFloat = 32
    static let compactIconColumn: CGFloat = 28
    static let rowRadius: CGFloat = 6
}

extension View {
    func obsidianPanel(_ fill: Color = DesignTokens.sidebar, radius: CGFloat = 8,
                       border: Color = DesignTokens.border) -> some View {
        background(fill, in: RoundedRectangle(cornerRadius: radius))
            .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(border, lineWidth: 1))
    }
}

struct HoverMotion: ViewModifier {
    @Environment(\.accessibilityReduceMotion) var reduced
    let hovering: Bool
    func body(content: Content) -> some View {
        content.animation(reduced ? nil : .easeOut(duration: 0.08), value: hovering)
    }
}

struct BrandMark: View {
    #if MARS_RUNNER_TEST
    private static let artwork: NSImage? = Bundle.main.executableURL
        .map { $0.deletingLastPathComponent().appendingPathComponent("BrandMark.png") }
        .flatMap { NSImage(contentsOf: $0) }
    #else
    private static let artwork: NSImage? = Bundle.main.url(forResource: "BrandMark", withExtension: "png")
        .flatMap { NSImage(contentsOf: $0) }
    #endif
    var width: CGFloat = 100
    var body: some View {
        Group {
            if let image = Self.artwork {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: width)
            } else {
                Image(systemName: "circle.dotted")
                    .font(.system(size: width * 0.5))
                    .foregroundColor(DesignTokens.secondaryText)
            }
        }
        .accessibilityLabel("Mars")
    }
}
