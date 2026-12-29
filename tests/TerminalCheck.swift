import AppKit
import Foundation
import SwiftUI

// swiftc -O -parse-as-library macos/Features/Terminal.swift tests/TerminalCheck.swift -o target/terminal-check
@main struct TerminalCheck {
    static let esc = "\u{1b}"
    static func screenChecks() {
        func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], text: String = "", app: Bool = false) -> String? {
            TerminalKeys.sequence(key: code, characters: text, unmodified: text, flags: flags, application: app)
        }
        precondition(key(126) == esc + "[A")
        precondition(key(123, app: true) == esc + "OD")
        precondition(key(124, .control) == esc + "[1;5C")
        precondition(key(8, .control, text: "c") == "\u{03}")
        precondition(key(8, .command, text: "c") == nil)
        precondition(key(0, .control, text: "汉") == "汉")
        precondition(key(36) == "\r" && key(117) == esc + "[3~")
        let screen = TerminalScreen()
        func send(_ s: String) { screen.feed(s.utf8) }
        send("Loading 0%\rDone\u{1b}[K")
        precondition(screen.text == "Done")
        send("\r\nabc\u{8}d")
        precondition(screen.text == "Done\nabd")
        send(esc + "[1;2H?\u{1b}[2;1H\u{1b}[P")
        precondition(screen.text == "D?ne\nbd")
        send(esc + "[?1049h")
        precondition(screen.text.isEmpty)
        let fragmented = "\u{1b}]52;c;clipboard-content\u{1b}\\\u{1b}[38;5;196m🚀e\u{301}界\u{1b}[m!"
        for byte in fragmented.utf8 { screen.feed([byte]) }
        precondition(screen.text == "🚀e\u{301}界!")
        var response = ""
        screen.reply = { response = $0 }
        send(esc + "[6n")
        precondition(response == esc + "[1;7R")
        send(esc + "[?1049l")
        precondition(screen.text == "D?ne\nbd")
        send(esc + "[?1;2004h")
        precondition(screen.applicationCursor && screen.bracketedPaste)
        send(esc + "[?1;2004l")
        precondition(!screen.applicationCursor && !screen.bracketedPaste)
        send("\u{1b}c")
        screen.resize(rows: 3, cols: 10)
        send("1234567890x\r\ny\r\nz")
        precondition(screen.text == "1234567890\nx\ny\nz")
        send(esc + "[3J")
        precondition(screen.text == "x\ny\nz")
        send(esc + "[2;3r\u{1b}[3;1H\n+")
        precondition(screen.text == "x\nz\n+")
        send(esc + "[999999999999999999999999999;7H")
        precondition(TerminalANSI.strip("\u{1b}[31mred\u{1b}[0m plain") == "red plain")
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let sample = "\u{1b}[38;2;12;34;56mA\u{1b}[1mB\u{1b}[48;5;196mC\u{1b}[mD"
        let rich = TerminalANSI.attributed(sample, baseFont: font, baseColor: .white)
        precondition(rich.string == "ABCD")
        for i in 0...2 {
            let color = (rich.attribute(.foregroundColor, at: i, effectiveRange: nil) as! NSColor).usingColorSpace(.sRGB)!
            precondition(abs(color.blueComponent * 255 - 56) < 0.1)
        }
        let bg = rich.attribute(.backgroundColor, at: 2, effectiveRange: nil) as! NSColor
        precondition(bg.redComponent == 1 && bg.blueComponent == 0)
        precondition(rich.attribute(.backgroundColor, at: 3, effectiveRange: nil) == nil)
        let colored = String(repeating: "\u{1B}[31mstatus\u{1B}[0m 1234567890\r\n", count: 80)
        var samples = [Double]()
        for _ in 0..<5 {
            let bench = TerminalScreen()
            let start = CFAbsoluteTimeGetCurrent()
            for _ in 0..<12 {
                bench.feed(colored.utf8)
                _ = bench.rendered(font: font, color: .white, cursor: false)
            }
            samples.append((CFAbsoluteTimeGetCurrent() - start) * 1000)
            let snapshot = bench.rendered(font: font, color: .white, cursor: false)
            precondition(snapshot.string == bench.text)
        }
        print("12 colored redraws, \(colored.utf8.count * 12) bytes, median \(samples.sorted()[2]) ms")
        let stress = TerminalScreen()
        let data = String(repeating: "0123456789\r\n", count: 30000)
        let start = CFAbsoluteTimeGetCurrent()
        stress.feed(data.utf8)
        let parsed = CFAbsoluteTimeGetCurrent()
        let rendered = stress.rendered(font: font, color: .white, cursor: true)
        let end = CFAbsoluteTimeGetCurrent()
        precondition(rendered.length <= 2025 * 11)
        print("PTY parser: \(data.utf8.count) bytes, \(Int((parsed-start)*1000)) ms parse, \(Int((end-parsed)*1000)) ms render, \(rendered.length) retained UTF-16 units")
    }

    @MainActor static func until(_ condition: () -> Bool, _ label: String) async throws {
        for _ in 0..<250 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        fatalError("Timed out: " + label)
    }

    @MainActor static func checkView(_ session: TerminalSession) async throws {
        var didMatch = false
        let pane = TerminalPane(session: session, searchQuery: "ISOLATED-654", findStep: 0) { didMatch = $0 }
        let host = NSHostingView(rootView: pane)
        let window = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: 740, height: 360),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        func locate(_ view: NSView) -> TerminalTextView? {
            if let output = view as? TerminalTextView { return output }
            for child in view.subviews {
                if let output = locate(child) { return output }
            }
            return nil
        }
        window.contentView?.layoutSubtreeIfNeeded()
        try await until({ didMatch }, "search existing output")
        guard let output = locate(host) else { fatalError("Missing terminal view") }
        precondition((output.string as NSString).substring(with: output.selectedRange()) == "isolated-654")
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.declareTypes([.string], owner: nil)
        precondition(output.writeSelection(to: board, type: .string))
        precondition(board.string(forType: .string) == "isolated-654")
        let before = session.screen.width
        window.setContentSize(NSSize(width: 510, height: 200))
        window.contentView?.layoutSubtreeIfNeeded()
        try await until({ session.screen.width < before }, "window resize propagation")
        precondition(session.screen.height < 24)
        window.contentView = nil
    }

    @MainActor static func main() async throws {
        let project = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: project) }
        let environment = ["HOME": project.path, "PATH": "/usr/bin:/bin", "MARS_PTY_TEST_PRIVATE": "test-value"]
        _ = NSApplication.shared
        screenChecks()
        let unavailable = TerminalSession(name: "Missing", workingDirectory: project.path + "/missing", shell: "/bin/sh", environment: environment)
        precondition(unavailable.exited && !unavailable.issue.isEmpty)
        let a = TerminalSession(name: "A", workingDirectory: project.path, shell: "/bin/sh", environment: environment)
        let b = TerminalSession(name: "B", workingDirectory: project.path, shell: "/bin/sh", environment: environment)
        defer { a.terminate(); b.terminate() }
        a.resize(rows: 31, cols: 180)
        b.resize(rows: 26, cols: 111)
        a.write("pwd -P; stty size; test -z \"$MARS_PTY_TEST_PRIVATE\" && test \"$HOME\" -ef . && printf 'foreground-%d\\n' 321\r")
        b.write("stty size; printf 'isolated-%d\\n' 654\r")
        try await until({ a.output.contains("foreground-321") && b.output.contains("isolated-654") }, "interactive shells")
        precondition(a.output.contains(project.lastPathComponent) && a.output.contains("31 180"))
        precondition(!a.output.contains("isolated-654") && !b.output.contains("foreground-321") && b.output.contains("26 111"))
        a.write(String(repeating: "q", count: 262145))
        precondition(!a.issue.isEmpty)
        let editor = project.appendingPathComponent("probe.txt")
        a.write("/usr/bin/vim -Nu NONE -i NONE -n probe.txt\r")
        try await until({ a.screen.applicationCursor || a.output.contains("[New]") }, "Vim startup")
        a.write("iNative terminal integration" + esc + ":wq\r")
        try await until({ (try? String(contentsOf: editor, encoding: .utf8)) == "Native terminal integration\n" }, "Vim edit")
        try await until({ a.output.contains("foreground-321") }, "alternate screen restoration")
        try await checkView(b)
        a.write("printf 'sleep-%d\\n' 999; /bin/sleep 20\r")
        try await until({ a.output.contains("sleep-999") }, "start job")
        try await Task.sleep(nanoseconds: 150_000_000)
        a.write("\u{03}")
        a.write("printf 'resumed-%d\\n' 77\r")
        try await until({ a.output.contains("resumed-77") }, "interrupt")
        a.write("printf 'last-%d\\n' 88; exit 17\r")
        b.terminate()
        try await until({ a.exited && b.exited }, "reap both children")
        precondition(a.output.contains("last-88") && a.exitStatus == 17)
        print("Terminal rendering, PTY isolation, resize, Ctrl-C, EOF and process cleanup passed")
    }
}
