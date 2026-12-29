import AppKit
import Darwin
import Foundation
import SwiftUI

// MARK: - PTY session (real pseudoterminal via forkpty)
//
// One session owns one shell child process attached to a PTY master fd.
// Environment is an explicit whitelist (no provider credentials or inherited
// secrets reach the shell). Cleanup kills the child's process group.

final class TerminalSession: ObservableObject, Identifiable {
    let id = UUID()
    @Published var name: String
    @Published var output = ""
    @Published var exited = false
    @Published var exitStatus: Int32 = 0
    private var masterFd: Int32 = -1
    private var pid: Int32 = -1
    private var readSource: DispatchSourceRead?
    let workingDirectory: String

    init(name: String, workingDirectory: String, shell: String = "/bin/zsh") {
        self.name = name
        self.workingDirectory = workingDirectory
        var master: Int32 = -1
        var winsize = Darwin.winsize(ws_row: 24, ws_col: 80, ws_xpixel: 0, ws_ypixel: 0)
        let child = forkpty(&master, nil, nil, &winsize)
        if child == 0 {
            // Child: session leader with the PTY slave as controlling terminal.
            _ = chdir(workingDirectory)
            var env: [String] = []
            for key in ["HOME", "PATH", "SHELL", "LANG", "LC_ALL", "USER", "LOGNAME"] {
                if let v = ProcessInfo.processInfo.environment[key] { env.append("\(key)=\(v)") }
            }
            env.append("TERM=xterm-256color")
            env.append("SHELL=\(shell)")
            var argv: [UnsafeMutablePointer<CChar>?] = [strdup(shell), strdup("-l"), nil]
            var envp: [UnsafeMutablePointer<CChar>?] = env.map { strdup($0) }
            envp.append(nil)
            execve(shell, &argv, &envp)
            _exit(127)
        }
        guard child > 0 else { _ = close(master); exited = true; return }
        pid = child
        masterFd = master
        startReading()
        Thread { [weak self] in
            guard let self else { return }
            var status: Int32 = 0
            _ = waitpid(self.pid, &status, 0)
            DispatchQueue.main.async {
                self.exited = true
                let stopped = status & 0x7f
                if stopped == 0 { self.exitStatus = (status >> 8) & 0xff }
                else if stopped != 0x7f { self.exitStatus = 128 + stopped }
                self.readSource?.cancel()
            }
        }.start()
    }

    private func startReading() {
        let source = DispatchSource.makeReadSource(fileDescriptor: masterFd, queue: .main)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            var buf = [CChar](repeating: 0, count: 8192)
            let n = read(self.masterFd, &buf, buf.count)
            if n > 0 {
                let data = Data(bytes: buf, count: n)
                let text = TerminalANSI.strip(String(decoding: data, as: UTF8.self))
                self.output += text
                if self.output.utf8.count > 262144 {
                    self.output = String(self.output.suffix(131072))
                }
            }
        }
        source.setCancelHandler { [weak self] in
            guard let self, self.masterFd >= 0 else { return }
            _ = close(self.masterFd); self.masterFd = -1
        }
        source.resume()
        readSource = source
    }

    func write(_ text: String) {
        guard !exited, masterFd >= 0 else { return }
        let bytes = [UInt8](text.utf8)
        bytes.withUnsafeBufferPointer { _ = Darwin.write(masterFd, $0.baseAddress, $0.count) }
    }

    func resize(rows: Int, cols: Int) {
        guard masterFd >= 0 else { return }
        var ws = Darwin.winsize(ws_row: UInt16(max(1, rows)), ws_col: UInt16(max(1, cols)), ws_xpixel: 0, ws_ypixel: 0)
        _ = ioctl(masterFd, TIOCSWINSZ, &ws)
        _ = kill(pid, SIGWINCH)
    }

    func terminate() {
        guard !exited, pid > 0 else { return }
        _ = killpg(pid, SIGTERM)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, !self.exited, self.pid > 0 else { return }
            _ = killpg(self.pid, SIGKILL)
        }
    }
    deinit { if !exited, pid > 0 { _ = killpg(pid, SIGKILL) } }
}

// Minimal ANSI/VT stripper: removes CSI/OSC sequences and BEL, keeps text,
// tabs, CR/LF. Color is intentionally not rendered (plain native text view);
// control behavior (echo, line editing) comes from the PTY itself.
enum TerminalANSI {
    static func strip(_ input: String) -> String {
        var out = ""
        let chars = Array(input)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "\u{1b}" {
                if i + 1 < chars.count, chars[i + 1] == "[" {
                    i += 2
                    while i < chars.count, !(chars[i] >= "@" && chars[i] <= "~") { i += 1 }
                    i += 1
                } else if i + 1 < chars.count, chars[i + 1] == "]" {
                    i += 2
                    while i < chars.count, chars[i] != "\u{07}" && chars[i] != "\u{1b}" { i += 1 }
                    i += 1
                } else { i += 2 }
                continue
            }
            if c == "\u{07}" { i += 1; continue }
            out.append(c); i += 1
        }
        return out
    }
}

final class TerminalTextView: NSTextView {
    var onInput: ((String) -> Void)?
    override func keyDown(with event: NSEvent) {
        if let s = event.characters, !s.isEmpty {
            // Map control combinations to terminal bytes.
            if event.modifierFlags.contains(.control), let scalar = s.first, scalar.isLetter {
                let v = UInt8(scalar.lowercased().unicodeScalars.first!.value) - 96
                onInput?(String(UnicodeScalar(v)))
                return
            }
            var text = s
            if event.keyCode == 36 || event.keyCode == 76 { text = "\r" }
            else if event.keyCode == 51 { text = "\u{7f}" }
            onInput?(text)
            return
        }
        super.keyDown(with: event)
    }
}

struct TerminalPane: NSViewRepresentable {
    @ObservedObject var session: TerminalSession
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let view = TerminalTextView()
        view.isEditable = true
        view.isSelectable = true
        view.isRichText = false
        view.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        view.backgroundColor = .textBackgroundColor
        view.textColor = .labelColor
        view.string = session.output
        view.onInput = { [weak session] text in session?.write(text) }
        context.coordinator.view = view
        scroll.documentView = view
        DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? TerminalTextView else { return }
        if view.string != session.output {
            let wasNearBottom = true
            view.string = session.output
            if wasNearBottom { view.scrollToEndOfDocument(nil) }
        }
        let cols = max(20, Int(max(0, (view.bounds.width - 8)) / 7.2))
        let rows = max(5, Int(max(0, view.bounds.height) / 15))
        session.resize(rows: rows, cols: cols)
    }
    final class Coordinator: NSObject { weak var view: TerminalTextView? }
    func makeCoordinator() -> Coordinator { Coordinator() }
}

@MainActor final class TerminalStore: ObservableObject {
    static let shared = TerminalStore()
    @Published var sessions: [TerminalSession] = []
    @Published var selectedID: UUID?
    func open(workingDirectory: String, shell: String = "/bin/zsh") -> TerminalSession {
        let n = sessions.count + 1
        let session = TerminalSession(name: "Terminal \(n)", workingDirectory: workingDirectory, shell: shell)
        sessions.append(session)
        selectedID = session.id
        return session
    }
    func close(_ session: TerminalSession) {
        session.terminate()
        sessions.removeAll { $0.id == session.id }
        if selectedID == session.id { selectedID = sessions.last?.id }
    }
    var selected: TerminalSession? { sessions.first { $0.id == selectedID } ?? sessions.first }
}

struct TerminalWorkspaceView: View {
    let workingDirectory: String
    @ObservedObject private var store = TerminalStore.shared
    @ViewState private var shellChoice = "/bin/zsh"
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Picker("Shell", selection: $shellChoice) {
                    Text("zsh").tag("/bin/zsh")
                    Text("bash").tag("/bin/bash")
                    Text("sh").tag("/bin/sh")
                }.pickerStyle(.segmented).frame(width: 210)
                Button("New terminal") { _ = store.open(workingDirectory: workingDirectory, shell: shellChoice) }
                if let current = store.selected {
                    Button("Terminate") { store.close(current) }
                    Text(current.exited ? "Exited (\(current.exitStatus))" : "Running")
                        .font(.caption).foregroundColor(.secondary)
                }
                Spacer()
            }
            if store.sessions.count > 1 {
                HStack(spacing: 6) {
                    ForEach(store.sessions) { session in
                        Button(session.name) { store.selectedID = session.id }
                            .buttonStyle(.plain)
                            .font(.callout.weight(store.selectedID == session.id ? .semibold : .regular))
                    }
                }
            }
            if let current = store.selected {
                TerminalPane(session: current)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 10) {
                    Text("No terminal session.").foregroundColor(.secondary)
                    Button("Open terminal in project") { _ = store.open(workingDirectory: workingDirectory, shell: shellChoice) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Text("Runs in \(workingDirectory). Agent tools cannot access this terminal.")
                .font(.caption).foregroundColor(.secondary).lineLimit(1)
        }
        .padding(12)
    }
}
