import AppKit
import Darwin
import Foundation
import SwiftUI

// Keep every shell on a private PTY. A selected tab is never an agent target.
final class TerminalSession: ObservableObject, Identifiable {
    let id = UUID()
    let name: String
    let workingDirectory: String
    let screen = TerminalScreen()
    @Published private(set) var revision = 0
    @Published private(set) var exited = false
    @Published private(set) var exitStatus: Int32 = 0
    @Published private(set) var issue = ""
    private var master: Int32 = -1
    private var pid: Int32 = -1
    private var reader: DispatchSourceRead?
    private var watcher: DispatchSourceProcess?
    private var writer: DispatchSourceWrite?
    private var pending = Data()
    private var refreshScheduled = false
    private var quitting: NSObjectProtocol?
    var output: String { screen.text }

    init(name: String, workingDirectory: String, shell: String = "/bin/zsh",
         environment inherited: [String: String] = ProcessInfo.processInfo.environment) {
        self.name = name
        self.workingDirectory = workingDirectory
        let dir = open(workingDirectory, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard dir >= 0 else {
            issue = "The folder is unavailable. Choose a different folder."
            exited = true
            exitStatus = 126
            return
        }
        defer { close(dir) }
        // Prepare the argument vectors before fork. Foundation calls, memory
        // allocation and Swift locks in the child can deadlock a multi-threaded app.
        var environment = ["HOME", "PATH", "LANG", "LC_ALL", "USER", "LOGNAME"].compactMap { key in
            inherited[key].map { key + "=" + $0 }
        }
        if inherited["LANG"] == nil { environment.append("LANG=en_US.UTF-8") }
        environment += ["TERM=xterm-256color", "COLORTERM=truecolor", "SHELL=" + shell]
        var envp = environment.map { strdup($0) } + [nil]
        var argv = [strdup(shell), strdup("-l"), nil]
        defer { for value in envp + argv { free(value) } }
        var size = winsize(ws_row: 24, ws_col: 80, ws_xpixel: 0, ws_ypixel: 0)
        var fd: Int32 = -1
        let child = argv.withUnsafeMutableBufferPointer { args in
            envp.withUnsafeMutableBufferPointer { env -> pid_t in
                let executable = args[0]!
                let arguments = args.baseAddress!
                let variables = env.baseAddress!
                let result = forkpty(&fd, nil, nil, &size)
                if result == 0 {
                    guard fchdir(dir) == 0 else { _exit(126) }
                    _ = signal(SIGPIPE, SIG_DFL)
                    _ = execve(executable, arguments, variables)
                    _exit(127)
                }
                return result
            }
        }
        guard child > 0 else {
            if fd >= 0 { close(fd) }
            issue = "Could not create a pseudoterminal."
            exited = true
            exitStatus = 127
            return
        }
        pid = child
        master = fd
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        screen.reply = { [weak self] in self?.write($0) }
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setEventHandler { [weak self] in self?.drain() }
        source.setCancelHandler { close(fd) }
        reader = source
        source.resume()
        quitting = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                                          object: nil, queue: .main) { [weak self] _ in
            self?.signalGroups(SIGKILL)
        }
        // Reap on the same queue as signal delivery so pid cannot be recycled
        // between the exited check and a delayed termination escalation.
        let process = DispatchSource.makeProcessSource(identifier: child, eventMask: .exit, queue: .main)
        process.setEventHandler { [weak self] in self?.finish() }
        watcher = process
        process.resume()
    }

    private func drain() {
        guard master >= 0 else { return }
        var buf = [UInt8](repeating: 0, count: 8192)
        // Yield after a small batch even when a command produces endless output.
        for _ in 0..<4 {
            let n = read(master, &buf, buf.count)
            if n > 0 {
                screen.feed(buf.prefix(n))
                refresh()
            } else if n < 0 && errno == EINTR {
                continue
            } else if n < 0 && errno == EAGAIN {
                return
            } else {
                closeIO()
                return
            }
        }
    }

    private func refresh() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(24)) { [weak self] in
            self?.revision &+= 1
            self?.refreshScheduled = false
        }
    }

    private func closeIO() {
        writer?.cancel()
        writer = nil
        pending = Data()
        reader?.cancel()
        reader = nil
        master = -1
    }

    private func finish() {
        guard pid > 0 else { return }
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
        pid = -1
        watcher?.cancel()
        watcher = nil
        drain()
        closeIO()
        exitStatus = status & 0x7f == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f)
        exited = true
        revision &+= 1
    }

    func write(_ text: String) {
        guard !exited, master >= 0, !text.isEmpty else { return }
        guard text.utf8.count <= 256 * 1024 - pending.count else {
            issue = "Input exceeds 256 KiB. Paste a smaller selection."
            return
        }
        if !issue.isEmpty { issue = "" }
        pending.append(contentsOf: text.utf8)
        flush()
    }

    private func flush() {
        guard master >= 0 else { return }
        while !pending.isEmpty {
            let n = pending.withUnsafeBytes { Darwin.write(master, $0.baseAddress!, $0.count) }
            if n > 0 { pending.removeFirst(n); continue }
            if n < 0 && errno == EINTR { continue }
            if n < 0 && errno == EAGAIN {
                if writer == nil {
                    let source = DispatchSource.makeWriteSource(fileDescriptor: master, queue: .main)
                    source.setEventHandler { [weak self] in self?.flush() }
                    writer = source
                    source.resume()
                }
                return
            }
            pending = Data()
            issue = "Could not send terminal input."
        }
        writer?.cancel()
        writer = nil
    }

    func resize(rows: Int, cols: Int) {
        guard master >= 0 else { return }
        let width = min(512, max(10, cols))
        let height = min(200, max(3, rows))
        guard width != screen.width || height != screen.height else { return }
        var size = winsize(ws_row: UInt16(height), ws_col: UInt16(width), ws_xpixel: 0, ws_ypixel: 0)
        // TIOCSWINSZ also sends SIGWINCH to the foreground process group.
        if ioctl(master, TIOCSWINSZ, &size) == 0 {
            screen.resize(rows: height, cols: width)
            refresh()
        }
    }

    private func signalGroups(_ signal: Int32) {
        guard pid > 0 else { return }
        if master >= 0 {
            let foreground = tcgetpgrp(master)
            if foreground > 1 && foreground != pid && foreground != getpgrp() {
                _ = killpg(foreground, signal)
            }
        }
        if killpg(pid, signal) != 0 { _ = kill(pid, signal) }
    }

    func terminate() {
        guard pid > 0 else { return }
        signalGroups(SIGHUP)
        // Keep this session alive until the shell is reaped, even when its tab closes.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [self] in signalGroups(SIGKILL) }
    }

    deinit {
        if let quitting { NotificationCenter.default.removeObserver(quitting) }
        signalGroups(SIGKILL)
        closeIO()
        watcher?.cancel()
        if pid > 0 {
            let child = pid
            DispatchQueue.global().async {
                var status: Int32 = 0
                while waitpid(child, &status, 0) < 0 && errno == EINTR {}
            }
        }
    }
}

private struct TerminalStyle: Equatable {
    var foreground: Int?
    var background: Int?
    var bold = false
    var italic = false
    var inverse = false
    var underline = false
    var strike = false

    private static func palette(_ index: Int) -> Int {
        let basic = [0x25262b, 0xd74449, 0x20964f, 0xbd8615, 0x4170da, 0xab51bd, 0x1194a1, 0xbebfc7,
                     0x797d88, 0xf9676c, 0x48c675, 0xe9ba4f, 0x729df8, 0xd775e3, 0x46c3d1, 0xf0f2f6]
        if index < 16 { return basic[index] }
        if index >= 232 { return (8 + (index - 232) * 10) * 0x010101 }
        let scale = [0, 95, 135, 175, 215, 255]
        let n = index - 16
        return scale[n / 36] << 16 | scale[n / 6 % 6] << 8 | scale[n % 6]
    }

    mutating func apply(_ codes: [Int]) {
        var i = 0
        while i < codes.count {
            let c = codes[i]
            switch c {
            case 0: self = Self()
            case 1, 22: bold = c == 1
            case 3, 23: italic = c == 3
            case 4, 24: underline = c == 4
            case 7, 27: inverse = c == 7
            case 9, 29: strike = c == 9
            case 30...37: foreground = Self.palette(c - 30)
            case 90...97: foreground = Self.palette(c - 90 + 8)
            case 39: foreground = nil
            case 40...47: background = Self.palette(c - 40)
            case 100...107: background = Self.palette(c - 100 + 8)
            case 49: background = nil
            case 38, 48:
                guard i + 2 < codes.count else { return }
                let rgb: Int
                if codes[i + 1] == 5 {
                    rgb = Self.palette(min(255, codes[i + 2]))
                    i += 2
                } else if codes[i + 1] == 2 && i + 4 < codes.count {
                    rgb = min(255, codes[i + 2]) << 16 | min(255, codes[i + 3]) << 8 | min(255, codes[i + 4])
                    i += 4
                } else { return }
                if c == 38 { foreground = rgb } else { background = rgb }
            default: break
            }
            i += 1
        }
    }

    func attributes(font: NSFont, color: NSColor) -> [NSAttributedString.Key: Any] {
        func rgb(_ value: Int) -> NSColor {
            NSColor(srgbRed: CGFloat(value >> 16) / 255, green: CGFloat(value >> 8 & 255) / 255,
                    blue: CGFloat(value & 255) / 255, alpha: 1)
        }
        let fg = foreground.map(rgb) ?? color
        let bg = background.map(rgb)
        var attrs: [NSAttributedString.Key: Any] = [
            .font: bold ? NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask) : font,
            .foregroundColor: inverse ? bg ?? NSColor.textBackgroundColor : fg,
            .ligature: 0
        ]
        if inverse { attrs[.backgroundColor] = fg }
        else if let bg { attrs[.backgroundColor] = bg }
        if underline { attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if strike { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if italic { attrs[.obliqueness] = 0.2 }
        return attrs
    }
}

// The parser persists across read boundaries. Screen coordinates are terminal
// cells, while text selection and search use the rendered UTF-16 string.
final class TerminalScreen {
    private struct Cell {
        var text = " "
        var style = TerminalStyle()
    }
    private typealias Row = [Cell]
    private struct Page {
        var lines: [Row] = [[]]
        var x = 0, y = 0
        var saved = (0, 0)
    }
    private var page = Page()
    private var normal: Page?
    private var history: [Row] = []
    private var historyCells = 0
    // Scrollback is immutable until eviction. Reusing its attributed runs keeps
    // an active prompt or progress meter from reformatting thousands of lines.
    private var cachedHistory = NSMutableAttributedString()
    private var cachedRows = 0
    private var cachedFont: NSFont?
    private var cachedColor: NSColor?

    private func invalidateHistory() {
        cachedRows = 0
        cachedHistory = NSMutableAttributedString()
    }
    private var style = TerminalStyle()
    private var top = 0, bottom = 23
    private(set) var width = 80, height = 24
    private(set) var applicationCursor = false
    private(set) var bracketedPaste = false
    private var wrap = true, cursorVisible = true, insert = false
    private enum Mode { case ground, escape, csi, string, stringEscape, charset }
    private var mode = Mode.ground
    private var params = ""
    private var utf8: [UInt8] = []
    private var expected = 0
    var reply: ((String) -> Void)?

    func feed<C: Collection>(_ bytes: C) where C.Element == UInt8 {
        for b in bytes {
            if expected > 0 {
                if b & 0xc0 == 0x80 {
                    utf8.append(b)
                    expected -= 1
                    if expected == 0 {
                        for scalar in String(decoding: utf8, as: UTF8.self).unicodeScalars { consume(scalar) }
                        utf8.removeAll(keepingCapacity: true)
                    }
                    continue
                }
                expected = 0
                utf8.removeAll(keepingCapacity: true)
                consume("\u{fffd}")
            }
            if b < 128 { consume(Unicode.Scalar(b)) }
            else if (0xc2...0xf4).contains(b) {
                utf8.append(b)
                expected = b < 0xe0 ? 1 : b < 0xf0 ? 2 : 3
            } else { consume("\u{fffd}") }
        }
    }

    private func consume(_ s: Unicode.Scalar) {
        if s == "\u{1b}" { mode = mode == .string ? .stringEscape : .escape; return }
        switch mode {
        case .ground:
            switch s.value {
            case 8: page.x = max(0, page.x - 1)
            case 9: page.x = min(width - 1, (page.x / 8 + 1) * 8)
            case 10...12: linefeed()
            case 13: page.x = 0
            case 32...126, 160...: put(s)
            default: break
            }
        case .escape:
            mode = .ground
            switch s {
            case "[": mode = .csi; params = ""
            case "]", "P", "^", "_", "X": mode = .string
            case "(", ")", "*", "+", "#", "%": mode = .charset
            case "7": page.saved = (page.x, page.y)
            case "8": (page.x, page.y) = page.saved
            case "D": linefeed()
            case "E": page.x = 0; linefeed()
            case "M":
                if page.y == top { scroll(down: true, count: 1, start: top) }
                else { page.y = max(0, page.y - 1) }
            case "c": reset()
            default: break
            }
        case .charset: mode = .ground
        case .string: if s.value == 7 || s.value == 156 { mode = .ground }
        case .stringEscape: mode = s == "\\" ? .ground : .string
        case .csi:
            if (64...126).contains(s.value) { mode = .ground; command(s) }
            else if params.utf8.count < 128 { params.unicodeScalars.append(s) }
        }
    }

    private func reset() {
        page = Page()
        normal = nil
        top = 0; bottom = height - 1
        wrap = true; cursorVisible = true; insert = false
        applicationCursor = false; bracketedPaste = false
        style = TerminalStyle()
        history = []; historyCells = 0; invalidateHistory()
    }

    private func ensureRow(_ row: Int) {
        while page.lines.count <= row { page.lines.append([]) }
    }

    private func scroll(down: Bool, count: Int, start: Int) {
        guard start <= bottom else { return }
        ensureRow(bottom)
        let n = min(count, bottom - start + 1)
        if !down && normal == nil && start == 0 && bottom == height - 1 {
            for line in page.lines.prefix(n) {
                history.append(line)
                historyCells += line.count
            }
            if history.count > 2000 || historyCells > 100_000 {
                let cut = max(1, history.count / 4)
                for row in history.prefix(cut) { historyCells -= row.count }
                history.removeFirst(cut)
                invalidateHistory()
            }
        }
        let from = down ? bottom + 1 - n : start
        page.lines.removeSubrange(from..<(from + n))
        page.lines.insert(contentsOf: repeatElement([], count: n), at: down ? start : bottom + 1 - n)
    }

    private func linefeed() {
        if page.y == bottom { scroll(down: false, count: 1, start: top) }
        else { page.y = min(height - 1, page.y + 1) }
        ensureRow(page.y)
    }

    private func put(_ s: Unicode.Scalar) {
        ensureRow(page.y)
        let v = s.value
        if v > 127 && page.x > 0 {
            var x = min(page.lines[page.y].count, page.x) - 1
            if x > 0 && page.lines[page.y][x].text.isEmpty { x -= 1 }
            if x >= 0 {
                let previous = page.lines[page.y][x].text
                if previous.utf8.count < 64 && (previous + String(s)).count == 1 {
                    page.lines[page.y][x].text.unicodeScalars.append(s)
                    return
                }
            }
        }
        let wide = s.properties.isEmojiPresentation || (0x1100...0x115f).contains(v)
            || (0x2e80...0xa4cf).contains(v) || (0xac00...0xd7a3).contains(v)
            || (0xf900...0xfaff).contains(v) || (0xff01...0xff60).contains(v)
            || (0x20000...0x3fffd).contains(v)
        let size = wide ? 2 : 1
        if page.x + size > width {
            if wrap { page.x = 0; linefeed() }
            else { page.x = width - size }
        }
        let x = page.x, y = page.y
        while page.lines[y].count < x { page.lines[y].append(Cell()) }
        if insert { page.lines[y].insert(contentsOf: repeatElement(Cell(), count: size), at: x) }
        while page.lines[y].count < x + size { page.lines[y].append(Cell()) }
        if x > 0 && page.lines[y][x].text.isEmpty { page.lines[y][x - 1] = Cell() }
        if page.lines[y].count > x + size && page.lines[y][x + size].text.isEmpty { page.lines[y][x + size] = Cell() }
        page.lines[y][x] = Cell(text: String(s), style: style)
        if wide { page.lines[y][x + 1] = Cell(text: "", style: style) }
        if page.lines[y].count > width { page.lines[y].removeSubrange(width...) }
        page.x += size
    }

    private func command(_ final: Unicode.Scalar) {
        let privateMode = params.first == "?"
        let values = params.dropFirst(privateMode ? 1 : 0)
            .replacingOccurrences(of: "::", with: ":").replacingOccurrences(of: ":", with: ";")
            .split(separator: ";", omittingEmptySubsequences: false)
            .map { min(65535, max(0, Int($0) ?? 0)) }
        let first = values.first ?? 0, n = max(1, first)
        let second = values.count > 1 ? max(1, values[1]) : 1
        let x = min(width - 1, page.x), y = page.y
        switch final {
        case "m": style.apply(values.isEmpty ? [0] : values)
        case "A": page.y = max(0, y - n)
        case "B", "e": page.y = min(height - 1, y + n)
        case "C", "a": page.x = min(width - 1, x + n)
        case "D": page.x = max(0, x - n)
        case "E": page.x = 0; page.y = min(height - 1, y + n)
        case "F": page.x = 0; page.y = max(0, y - n)
        case "G", "`": page.x = min(width, n) - 1
        case "d": page.y = min(height, n) - 1
        case "H", "f": page.x = min(width, second) - 1; page.y = min(height, n) - 1
        case "s": page.saved = (page.x, page.y)
        case "u": (page.x, page.y) = page.saved
        case "r":
            let end = values.count > 1 && values[1] > 0 ? min(values[1], height) : height
            if n < end { top = n - 1; bottom = end - 1; page.x = 0; page.y = 0 }
        case "J", "K":
            ensureRow(y)
            if final == "J" && first == 3 { history = []; historyCells = 0; invalidateHistory(); return }
            if first == 0 {
                if x < page.lines[y].count { page.lines[y].removeSubrange(x...) }
                if final == "J" { page.lines.removeSubrange((y + 1)...) }
            } else if first == 1 {
                for i in 0..<min(x + 1, page.lines[y].count) { page.lines[y][i] = Cell() }
                if final == "J" { for i in 0..<y { page.lines[i] = [] } }
            } else if first == 2 {
                if final == "J" { page.lines = [[]] } else { page.lines[y] = [] }
            }
        case "X", "@", "P":
            ensureRow(y)
            let end = min(page.lines[y].count, x + n)
            if x < end {
                if final == "P" { page.lines[y].removeSubrange(x..<end) }
                else if final == "X" { for i in x..<end { page.lines[y][i] = Cell() } }
                else {
                    page.lines[y].insert(contentsOf: repeatElement(Cell(), count: min(n, width - x)), at: x)
                    if page.lines[y].count > width { page.lines[y].removeSubrange(width...) }
                }
            }
        case "S", "T", "L", "M":
            scroll(down: final == "T" || final == "L", count: n, start: final == "S" || final == "T" ? top : y)
        case "n":
            if first == 6 { reply?("\u{1b}[\(y + 1);\(x + 1)R") }
            if first == 5 { reply?("\u{1b}[0n") }
        case "c": if params.isEmpty || params == "0" { reply?("\u{1b}[?1;2c") }
        case "h", "l":
            let on = final == "h"
            for code in values {
                if !privateMode { if code == 4 { insert = on }; continue }
                switch code {
                case 1: applicationCursor = on
                case 7: wrap = on
                case 25: cursorVisible = on
                case 2004: bracketedPaste = on
                case 47, 1047, 1049:
                    if on && normal == nil { normal = page; page = Page() }
                    else if !on, let saved = normal { page = saved; normal = nil }
                    top = 0; bottom = height - 1
                default: break
                }
            }
        default: break
        }
    }

    func resize(rows: Int, cols: Int) {
        height = max(3, min(200, rows))
        width = max(10, min(512, cols))
        top = 0; bottom = height - 1
        func fit(_ current: inout Page) {
            if current.y >= height {
                let cut = min(current.lines.count, current.y - height + 1)
                current.lines.removeFirst(cut)
                current.y = height - 1
            }
            current.x = min(current.x, width - 1)
            current.saved = (min(current.saved.0, width - 1), min(current.saved.1, height - 1))
            if current.lines.count > height { current.lines.removeSubrange(height...) }
            if current.lines.isEmpty { current.lines = [[]] }
        }
        fit(&page)
        if normal != nil { fit(&normal!) }
    }

    private var lines: [Row] { (normal == nil ? history : []) + page.lines }
    var text: String { lines.map { $0.map(\.text).joined() }.joined(separator: "\n") }

    func rendered(font: NSFont, color: NSColor, cursor: Bool) -> NSAttributedString {
        if cachedFont != font || cachedColor != color {
            invalidateHistory()
            cachedFont = font
            cachedColor = color
        }
        var result = cachedHistory
        var previous = TerminalStyle()
        var run = ""
        func flush() {
            if !run.isEmpty {
                result.append(NSAttributedString(string: run, attributes: previous.attributes(font: font, color: color)))
                run.removeAll(keepingCapacity: true)
            }
        }
        func draw(_ row: Row, highlight: Int = -1) {
            for x in 0..<max(row.count, highlight + 1) {
                var cell = x < row.count ? row[x] : Cell()
                if x == highlight { cell.style.inverse.toggle() }
                if cell.style != previous { flush(); previous = cell.style }
                run += cell.text
            }
        }
        if normal == nil {
            for row in history.dropFirst(cachedRows) {
                draw(row)
                run.append("\n")
            }
            flush()
            cachedRows = history.count
            result = cachedHistory.mutableCopy() as! NSMutableAttributedString
        } else {
            result = NSMutableAttributedString()
        }
        for y in 0..<max(page.lines.count, cursor && cursorVisible ? page.y + 1 : 0) {
            if y > 0 { run.append("\n") }
            let highlight = cursor && cursorVisible && y == page.y ? min(page.x, width - 1) : -1
            draw(y < page.lines.count ? page.lines[y] : [], highlight: highlight)
        }
        flush()
        return result
    }
}

enum TerminalANSI {
    static func strip(_ input: String) -> String {
        let screen = TerminalScreen()
        screen.feed(input.utf8)
        return screen.text
    }
    static func attributed(_ input: String, baseFont: NSFont, baseColor: NSColor) -> NSAttributedString {
        let screen = TerminalScreen()
        screen.feed(input.utf8)
        return screen.rendered(font: baseFont, color: baseColor, cursor: false)
    }
}

enum TerminalKeys {
    static func sequence(key: UInt16, characters: String, unmodified: String, flags: NSEvent.ModifierFlags,
                         application: Bool) -> String? {
        if flags.contains(.command) { return nil }
        let esc = "\u{1b}"
        let modifier = 1 + (flags.contains(.shift) ? 1 : 0) + (flags.contains(.option) ? 2 : 0) + (flags.contains(.control) ? 4 : 0)
        let arrows: [UInt16: String] = [123: "D", 124: "C", 125: "B", 126: "A", 115: "H", 119: "F"]
        if let suffix = arrows[key] {
            return esc + (modifier == 1 ? (application ? "O" : "[") : "[1;\(modifier)") + suffix
        }
        let tilde: [UInt16: Int] = [114: 2, 117: 3, 116: 5, 121: 6, 96: 15, 97: 17, 98: 18, 100: 19, 101: 20, 109: 21, 103: 23, 111: 24]
        if let code = tilde[key] { return esc + "[\(code)" + (modifier == 1 ? "" : ";\(modifier)") + "~" }
        if let function = [122: "P", 120: "Q", 99: "R", 118: "S"][Int(key)] {
            return esc + (modifier == 1 ? "O" : "[1;\(modifier)") + function
        }
        switch key {
        case 36, 76: return "\r"
        case 53: return esc
        case 51: return flags.contains(.option) ? esc + "\u{7f}" : "\u{7f}"
        case 48: return flags.contains(.shift) ? esc + "[Z" : "\t"
        default: break
        }
        if flags.contains(.control), let byte = unmodified.utf8.first, unmodified.utf8.count == 1 {
            if (64...95).contains(byte) || (97...122).contains(byte) || byte == 32 {
                return String(Unicode.Scalar(byte & 31))
            }
            if byte == 63 { return "\u{7f}" }
        }
        return characters.isEmpty ? nil : characters
    }
}

final class TerminalTextView: NSTextView {
    weak var session: TerminalSession?
    override func keyDown(with event: NSEvent) {
        if let input = TerminalKeys.sequence(key: event.keyCode, characters: event.characters ?? "",
                                             unmodified: event.charactersIgnoringModifiers ?? "",
                                             flags: event.modifierFlags, application: session?.screen.applicationCursor == true) {
            session?.write(input)
        } else {
            super.keyDown(with: event)
        }
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "v" {
            paste(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
    override func writeSelection(to board: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard type == .string else { return super.writeSelection(to: board, type: type) }
        let range = selectedRange()
        guard range.length > 0, NSMaxRange(range) <= (string as NSString).length else { return false }
        return board.setString((string as NSString).substring(with: range), forType: .string)
    }

    override func copy(_ sender: Any?) {
        guard selectedRange().length > 0 else { return }
        NSPasteboard.general.clearContents()
        _ = writeSelection(to: .general, type: .string)
    }

    override func paste(_ sender: Any?) {
        guard let session, !session.exited, let value = NSPasteboard.general.string(forType: .string) else { return }
        let text = value.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        // Pasted escape sequences can terminate bracketed paste early.
        guard !text.unicodeScalars.contains(where: { $0.value < 32 && $0.value != 9 && $0.value != 10 || (127...159).contains($0.value) }) else {
            NSSound.beep()
            return
        }
        if session.screen.bracketedPaste {
            session.write("\u{1b}[200~" + text + "\u{1b}[201~")
        } else {
            if text.contains("\n") {
                let alert = NSAlert()
                alert.messageText = "Paste multiple lines into this shell?"
                alert.informativeText = "The shell can run each line immediately."
                alert.addButton(withTitle: "Cancel")
                alert.addButton(withTitle: "Paste")
                guard alert.runModal() == .alertSecondButtonReturn else { return }
            }
            session.write(text)
        }
    }
}

private final class TerminalScroll: NSScrollView {
    static let terminalFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    private let cellWidth = ("0" as NSString).size(withAttributes: [.font: terminalFont]).width
    private let lineHeight = NSLayoutManager().defaultLineHeight(for: terminalFont)
    override func layout() {
        super.layout()
        guard let view = documentView as? TerminalTextView, let session = view.session else { return }
        let size = contentSize
        guard size.width > 60 && size.height > 40 else { return }
        let cols = Int((size.width - 2 * view.textContainerInset.width) / cellWidth)
        let rows = Int((size.height - 2 * view.textContainerInset.height) / lineHeight)
        session.resize(rows: rows, cols: cols)
    }
}

struct TerminalPane: NSViewRepresentable {
    @ObservedObject var session: TerminalSession
    let searchQuery: String
    let findStep: Int
    let onMatch: (Bool) -> Void

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = TerminalScroll()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        let view = TerminalTextView(frame: NSRect(origin: .zero, size: scroll.contentSize))
        view.session = session
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = true
        view.allowsUndo = false
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = true
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = false
        view.textContainer?.containerSize = view.maxSize
        view.textContainer?.lineFragmentPadding = 0
        view.textContainerInset = NSSize(width: 12, height: 10)
        view.font = TerminalScroll.terminalFont
        view.backgroundColor = .textBackgroundColor
        view.textColor = .labelColor
        view.setAccessibilityLabel("Terminal output and input")
        scroll.documentView = view
        DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? TerminalTextView, let storage = view.textStorage else { return }
        let cache = context.coordinator
        let changed = cache.revision != session.revision
        if changed {
            cache.revision = session.revision
            let selection = view.selectedRange()
            let follows = view.visibleRect.maxY >= view.bounds.maxY - 24 && selection.length == 0
            storage.setAttributedString(session.screen.rendered(font: TerminalScroll.terminalFont, color: .labelColor, cursor: !session.exited))
            if selection.length > 0 && NSMaxRange(selection) <= storage.length { view.setSelectedRange(selection) }
            if follows && searchQuery.isEmpty { view.scrollToEndOfDocument(nil) }
        }
        guard cache.query != searchQuery || findStep != cache.step || (changed && !cache.found) else { return }
        let backwards = findStep < cache.step
        let next = findStep != cache.step && cache.query == searchQuery
        let wasSearching = !cache.query.isEmpty
        cache.step = findStep
        cache.query = searchQuery
        if searchQuery.isEmpty {
            if wasSearching { view.setSelectedRange(NSRange(location: storage.length, length: 0)) }
            return
        }
        let string = storage.string as NSString
        let selection = view.selectedRange()
        let options: NSString.CompareOptions = backwards ? [.caseInsensitive, .backwards] : [.caseInsensitive]
        let all = NSRange(location: 0, length: string.length)
        var range = all
        if next && NSMaxRange(selection) <= string.length {
            range = backwards ? NSRange(location: 0, length: selection.location)
                : NSRange(location: NSMaxRange(selection), length: string.length - NSMaxRange(selection))
        }
        var match = string.range(of: searchQuery, options: options, range: range)
        if match.location == NSNotFound && next { match = string.range(of: searchQuery, options: options, range: all) }
        let found = match.location != NSNotFound
        if found {
            view.setSelectedRange(match)
            view.scrollRangeToVisible(match)
        } else if wasSearching { view.setSelectedRange(NSRange(location: storage.length, length: 0)) }
        cache.found = found
        DispatchQueue.main.async { onMatch(found) }
    }

    final class Coordinator {
        var revision = -1
        var step = 0
        var query = ""
        var found = true
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
}

@MainActor final class TerminalStore: ObservableObject {
    static let shared = TerminalStore()
    @Published var sessions: [TerminalSession] = []
    @Published var selectedID: UUID?
    private var serial = 0
    var canOpen: Bool { sessions.count < 8 }

    func open(workingDirectory: String, shell: String = "/bin/zsh") {
        guard canOpen else { return }
        serial += 1
        let session = TerminalSession(name: "Terminal \(serial)", workingDirectory: workingDirectory, shell: shell)
        sessions.append(session)
        selectedID = session.id
    }
    func close(_ session: TerminalSession) {
        session.terminate()
        sessions.removeAll { $0.id == session.id }
        if selectedID == session.id { selectedID = sessions.last?.id }
    }
    var selected: TerminalSession? { sessions.first { $0.id == selectedID } ?? sessions.first }
}

private struct TerminalTab: View {
    @ObservedObject var session: TerminalSession
    let selected: Bool
    let select: () -> Void
    let close: () -> Void
    var body: some View {
        HStack(spacing: 6) {
            Button(action: select) {
                Label(session.name, systemImage: session.exited ? "stop.circle" : "terminal")
                    .font(.callout.weight(selected ? .semibold : .regular))
            }.help(session.workingDirectory)
            Button(action: close) { Image(systemName: "xmark").font(.caption) }
                .accessibilityLabel("Close " + session.name)
        }.buttonStyle(.plain).padding(.horizontal, 9).padding(.vertical, 6)
            .background(selected ? Color.accentColor.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 7))
    }
}

private struct TerminalFooter: View {
    @ObservedObject var session: TerminalSession
    var body: some View {
        HStack(spacing: 8) {
            if !session.issue.isEmpty {
                Text(session.issue).foregroundColor(.red)
            } else {
                Text(session.exited ? "Exited (\(session.exitStatus))" : "Running")
                Text(verbatim: session.workingDirectory).lineLimit(1).truncationMode(.middle).help(session.workingDirectory)
            }
            Spacer()
            Text("\(session.screen.width) × \(session.screen.height)").monospacedDigit()
            if !session.exited {
                Button("Interrupt") { session.write("\u{03}") }.help("Send Control-C to the foreground command")
            }
        }.font(.caption).foregroundStyle(.secondary)
    }
}

struct TerminalWorkspaceView: View {
    let workingDirectory: String
    @ObservedObject private var store = TerminalStore.shared
    @TerminalViewState private var shellChoice = "/bin/zsh"
    @TerminalViewState private var folder: String?
    @TerminalViewState private var searchQuery = ""
    @TerminalViewState private var findStep = 0
    @TerminalViewState private var found = true
    @TerminalViewState private var closing: TerminalSession?
    @FocusState private var searching: Bool
    private var directory: String { folder ?? workingDirectory }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose folder"
        panel.message = "New terminals will start here. Existing shells stay in their current folders."
        if panel.runModal() == .OK, let url = panel.url { folder = url.resolvingSymlinksInPath().path }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                let isTempDir = directory == NSTemporaryDirectory() || directory.hasPrefix("/var/folders/")
                Button(action: chooseFolder) {
                    Label(isTempDir ? "Personal" : (directory as NSString).lastPathComponent, systemImage: "folder")
                        .lineLimit(1).truncationMode(.middle)
                }.accessibilityLabel("Choose terminal folder").help("New terminal folder: " + directory)
                if folder != nil {
                    Button { folder = nil } label: { Image(systemName: "arrow.uturn.backward") }
                        .accessibilityLabel("Use project folder")
                }
                Spacer()
                Picker("Shell", selection: $shellChoice) {
                    Text("zsh").tag("/bin/zsh")
                    Text("bash").tag("/bin/bash")
                    Text("sh").tag("/bin/sh")
                }.labelsHidden().fixedSize()
                Button { store.open(workingDirectory: directory, shell: shellChoice) } label: {
                    Label("New terminal", systemImage: "plus")
                }.disabled(!store.canOpen).help(store.canOpen ? "Start a shell" : "Close a tab before opening another terminal")
            }
            if let current = store.selected {
                HStack {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            ForEach(store.sessions) { session in
                                TerminalTab(session: session, selected: current.id == session.id) {
                                    store.selectedID = session.id
                                } close: {
                                    if session.exited { store.close(session) } else { closing = session }
                                }
                            }
                        }
                    }
                    TextField("Find", text: $searchQuery)
                        .textFieldStyle(.roundedBorder).frame(width: 118).focused($searching)
                        .onSubmit { findStep += 1 }.accessibilityLabel("Search terminal output")
                    if !searchQuery.isEmpty {
                        if !found { Text("No match").font(.caption) }
                        Button { findStep -= 1 } label: { Image(systemName: "chevron.up") }.accessibilityLabel("Previous match")
                        Button { findStep += 1 } label: { Image(systemName: "chevron.down") }.accessibilityLabel("Next match")
                        Button { searchQuery = ""; searching = false } label: { Image(systemName: "xmark.circle") }
                            .accessibilityLabel("Clear search")
                    }
                }.buttonStyle(.plain)
                TerminalPane(session: current, searchQuery: searchQuery, findStep: findStep) { found = $0 }
                    .id(current.id)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).stroke(.quaternary))
                TerminalFooter(session: current)
            } else {
                let isTemp = directory == NSTemporaryDirectory() || directory.hasPrefix("/var/folders/")
                let folderLabel = isTemp ? "Personal workspace (no project folder selected)" : URL(fileURLWithPath: directory).lastPathComponent
                VStack(spacing: 12) {
                    Image(systemName: "terminal").font(.system(size: 34, weight: .light)).foregroundStyle(.secondary)
                    Text("Start a shell").font(.title3.weight(.semibold))
                    Text(folderLabel)
                        .font(.callout).foregroundStyle(.secondary)
                        .help(directory)
                    Button(isTemp ? "Open terminal" : "Open terminal in project") {
                        store.open(workingDirectory: directory, shell: shellChoice)
                    }
                    .buttonStyle(.borderedProminent)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Text("Shells run with your account permissions. Agent tools cannot send input to these sessions.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(14)
        .confirmationDialog("Terminate this shell and its foreground job?", isPresented: Binding(
            get: { closing != nil }, set: { if !$0 { closing = nil } }), titleVisibility: .visible, presenting: closing) { session in
                Button("Terminate " + session.name, role: .destructive) { store.close(session) }
                Button("Cancel", role: .cancel) {}
        }
    }
}

private typealias TerminalViewState<Value> = SwiftUI.State<Value>
