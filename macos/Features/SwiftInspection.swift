import Darwin
import Foundation
import SwiftUI

struct SwiftLocation: Hashable {
    let line, column: Int
    var label: String { "\(line + 1):\(column + 1)" }
    var position: [String: Int] { ["line": line, "character": column] }
}

struct SwiftFinding: Identifiable {
    let id = UUID()
    let name: String
    let location: SwiftLocation
    var depth = 0
    var severity = 0
}

struct SwiftLookup {
    var description = ""
    var definitions: [SwiftLocation] = []
    var occurrences: [SwiftLocation] = []
}

enum SwiftInspectionFailure: LocalizedError {
    case unavailable, timedOut, malformed, unsafeEdit, unsupported, oversized
    var errorDescription: String? {
        switch self {
        case .unavailable: return "Couldn’t start SourceKit. Check that Xcode and the Swift toolchain are available."
        case .timedOut: return "SourceKit didn’t respond in time. Close this window and try again."
        case .malformed: return "SourceKit stopped or returned an unreadable response."
        case .unsafeEdit: return "The proposed change has invalid ranges or affects other files. The buffer is unchanged."
        case .unsupported: return "SourceKit couldn’t perform this operation in a standalone file."
        case .oversized: return "This file or the language server response exceeds the inspection limit."
        }
    }
}

// SourceKit positions are UTF-16 offsets into the original, unchanged text.
// Preserve CRLF as a single line break and reject positions inside a surrogate pair.
struct SwiftBuffer {
    let text: String
    private let lines: [NSRange]
    init(_ text: String) {
        self.text = text
        let units = Array(text.utf16)
        var start = 0, offset = 0, ranges = [NSRange]()
        while offset < units.count {
            if units[offset] == 10 || units[offset] == 13 {
                ranges.append(NSRange(location: start, length: offset - start))
                if units[offset] == 13, offset + 1 < units.count, units[offset + 1] == 10 { offset += 1 }
                start = offset + 1
            }
            offset += 1
        }
        ranges.append(NSRange(location: start, length: offset - start))
        lines = ranges
    }
    func offset(_ position: SwiftLocation) -> Int? {
        guard lines.indices.contains(position.line), (0...lines[position.line].length).contains(position.column) else { return nil }
        let i = lines[position.line].location + position.column
        let source = text as NSString
        if i < source.length, (0xdc00...0xdfff).contains(source.character(at: i)) { return nil }
        return i
    }
    func location(_ json: Any?) -> SwiftLocation? {
        guard let p = json as? [String: Int], let line = p["line"], let col = p["character"] else { return nil }
        let location = SwiftLocation(line: line, column: col)
        return offset(location) == nil ? nil : location
    }
    func applying(_ edits: [[String: Any]]) throws -> String {
        guard edits.count <= 16_384 else { throw SwiftInspectionFailure.oversized }
        var changes: [(Int, Int, String, Int)] = []
        for (index, edit) in edits.enumerated() {
            guard let replacement = edit["newText"] as? String,
                  let range = edit["range"] as? [String: Any],
                  let a = location(range["start"]), let b = location(range["end"]),
                  let start = offset(a), let end = offset(b), start <= end
            else { throw SwiftInspectionFailure.unsafeEdit }
            changes.append((start, end, replacement, index))
        }
        changes.sort { $0.0 == $1.0 ? $0.3 < $1.3 : $0.0 < $1.0 }
        var previous = 0
        let source = text as NSString
        var result = ""
        for (start, end, replacement, _) in changes {
            guard start >= previous else { throw SwiftInspectionFailure.unsafeEdit }
            result.append(source.substring(with: NSRange(location: previous, length: start - previous)))
            result.append(replacement)
            previous = end
        }
        result.append(source.substring(from: previous))
        guard result.utf8.count <= 131_072, !result.utf8.contains(0) else { throw SwiftInspectionFailure.oversized }
        return result
    }
}

// One serial worker owns the server for the lifetime of the inspection sheet.
// Only cancel() crosses threads. The project never becomes a workspace root.
final class SwiftInspectionServer: @unchecked Sendable {
    typealias Object = [String: Any]
    let buffer: SwiftBuffer
    let worker = DispatchQueue(label: "dev.mars.swift.inspection", qos: .userInitiated)
    private let lock = NSLock()
    private var cancelled = false
    private let process = Process()
    private let input = Pipe(), output = Pipe()
    private var incoming = Data()
    private var sequence = 0
    private(set) var root: URL?
    private var uri = ""
    private var deadline: TimeInterval = 0
    private var opened = false
    private var document: Object { ["uri": uri] }
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    init(_ source: String) { buffer = SwiftBuffer(source) }

    func cancel() { lock.withLock { cancelled = true } }
    private func ready(_ fd: Int32, _ events: Int16) throws {
        while now < deadline {
            if lock.withLock({ cancelled }) { throw CancellationError() }
            var poller = pollfd(fd: fd, events: events, revents: 0)
            let n = Darwin.poll(&poller, 1, 50)
            if n > 0 {
                guard poller.revents & events != 0 else { throw SwiftInspectionFailure.malformed }
                return
            }
            if n < 0 && errno != EINTR { throw SwiftInspectionFailure.malformed }
        }
        throw SwiftInspectionFailure.timedOut
    }

    private func send(_ payload: Object) throws {
        var message = payload
        message["jsonrpc"] = "2.0"
        let data = try JSONSerialization.data(withJSONObject: message)
        let frame = Data("Content-Length: \(data.count)\r\n\r\n".utf8) + data
        let fd = input.fileHandleForWriting.fileDescriptor
        try frame.withUnsafeBytes { bytes in
            var cursor = 0
            while cursor < bytes.count {
                try ready(fd, Int16(POLLOUT))
                let n = Darwin.write(fd, bytes.baseAddress!.advanced(by: cursor), bytes.count - cursor)
                if n > 0 { cursor += n }
                else if n == 0 || (errno != EINTR && errno != EAGAIN) { throw SwiftInspectionFailure.malformed }
            }
        }
    }

    private func receive() throws -> Object {
        let separator = Data("\r\n\r\n".utf8)
        var payloadStart = 0, size = 0
        while true {
            if payloadStart == 0 {
                if let range = incoming.range(of: separator) {
                    let header = String(decoding: incoming[..<range.lowerBound], as: UTF8.self)
                    let field = header.components(separatedBy: "\r\n").first { $0.lowercased().hasPrefix("content-length:") }
                    guard let value = field?.split(separator: ":").last, let length = Int(value.trimmingCharacters(in: .whitespaces)),
                          length > 0 else { throw SwiftInspectionFailure.malformed }
                    guard length <= 4_194_304 else { throw SwiftInspectionFailure.oversized }
                    payloadStart = range.upperBound
                    size = length
                } else if incoming.count > 4096 { throw SwiftInspectionFailure.malformed }
            }
            if payloadStart > 0 && incoming.endIndex >= payloadStart + size {
                let end = payloadStart + size
                guard let message = try JSONSerialization.jsonObject(with: incoming[payloadStart..<end]) as? Object
                else { throw SwiftInspectionFailure.malformed }
                incoming.removeSubrange(incoming.startIndex..<end)
                return message
            }
            let fd = output.fileHandleForReading.fileDescriptor
            try ready(fd, Int16(POLLIN))
            var bytes = [UInt8](repeating: 0, count: 32768)
            let n = Darwin.read(fd, &bytes, bytes.count)
            guard n > 0 else { throw SwiftInspectionFailure.malformed }
            incoming.append(contentsOf: bytes.prefix(n))
        }
    }

    private func request(_ method: String, _ params: Object) throws -> Any {
        sequence += 1
        try send(["method": method, "id": sequence, "params": params])
        while now < deadline {
            let message = try receive()
            if message["method"] != nil {
                // Do not grant workspace trust, perform edits or run commands
                // in response to unsolicited server requests.
                if let id = message["id"] {
                    try send(["id": id, "error": ["code": -32601, "message": "Unsupported request"]])
                }
                continue
            }
            guard message["id"] as? Int == sequence else { continue }
            if message["error"] != nil { throw SwiftInspectionFailure.unsupported }
            return message["result"] ?? NSNull()
        }
        throw SwiftInspectionFailure.timedOut
    }

    func open() throws {
        guard buffer.text.utf8.count <= 131_072 else { throw SwiftInspectionFailure.oversized }
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("mars-swift-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        root = scratch
        uri = scratch.appendingPathComponent("Buffer.swift").absoluteString
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = ["sourcekit-lsp", "--default-workspace-type", "compilationDatabase"]
        process.currentDirectoryURL = scratch
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": scratch.path,
                               "CFFIXED_USER_HOME": scratch.path, "TMPDIR": scratch.path,
                               "XDG_CONFIG_HOME": scratch.path, "XDG_CACHE_HOME": scratch.path, "LANG": "en_US.UTF-8"]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let writer = input.fileHandleForWriting.fileDescriptor
        guard fcntl(writer, F_SETNOSIGPIPE, 1) == 0,
              fcntl(writer, F_SETFL, O_NONBLOCK) == 0 else { throw SwiftInspectionFailure.unavailable }
        do { try process.run() } catch { throw SwiftInspectionFailure.unavailable }
        deadline = now + 15
        let features: Object = ["documentSymbol": ["hierarchicalDocumentSymbolSupport": true],
                                "diagnostic": Object(), "hover": ["contentFormat": ["plaintext"]]]
        do {
            _ = try request("initialize", ["processId": getpid(), "rootUri": scratch.absoluteString,
                                          "capabilities": ["textDocument": features]])
        } catch SwiftInspectionFailure.malformed { throw SwiftInspectionFailure.unavailable }
        try send(["method": "initialized", "params": Object()])
        try send(["method": "textDocument/didOpen", "params": ["textDocument":
                    ["uri": uri, "languageId": "swift", "version": 1, "text": buffer.text] as Object]])
        opened = true
    }

    func close() {
        guard let root else { return }
        defer {
            try? FileManager.default.removeItem(at: root)
            self.root = nil
        }
        if opened && process.isRunning {
            deadline = now + 0.5
            // The user may have cancelled an outstanding request. Shutdown
            // is bounded independently of that request.
            lock.withLock { cancelled = false }
            try? send(["method": "textDocument/didClose", "params": ["textDocument": document]])
            _ = try? request("shutdown", [:])
            try? send(["method": "exit"])
        }
        try? input.fileHandleForWriting.close()
        let limit = now + 0.4
        while process.isRunning && now < limit { usleep(10_000) }
        if process.isRunning { process.terminate() }
        let grace = now + 0.2
        while process.isRunning && now < grace { usleep(10_000) }
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        if process.processIdentifier > 0 { process.waitUntilExit() }
        try? output.fileHandleForReading.close()
    }

    func outline() throws -> [SwiftFinding] {
        deadline = now + 10
        let raw = try request("textDocument/documentSymbol", ["textDocument": document])
        var result: [SwiftFinding] = []
        func append(_ items: [Object], depth: Int) {
            guard depth < 64 else { return }
            for item in items {
                let location = item["location"] as? Object
                let range = (item["selectionRange"] ?? location?["range"] ?? item["range"]) as? Object
                if let name = item["name"] as? String, let position = buffer.location(range?["start"]) {
                    result.append(SwiftFinding(name: name, location: position, depth: depth))
                }
                if let children = item["children"] as? [Object] { append(children, depth: depth+1) }
            }
        }
        append(raw as? [Object] ?? [], depth: 0)
        return result
    }

    func issues() throws -> [SwiftFinding] {
        deadline = now + 15
        let raw = try request("textDocument/diagnostic", ["textDocument": document]) as? Object
        guard let messages = raw?["items"] as? [Object] else { throw SwiftInspectionFailure.unsupported }
        return messages.compactMap { item in
            guard let name = item["message"] as? String, let range = item["range"] as? Object,
                  let location = buffer.location(range["start"]) else { return nil }
            return SwiftFinding(name: name, location: location, severity: item["severity"] as? Int ?? 3)
        }
    }

    func lookup(_ position: SwiftLocation) throws -> SwiftLookup {
        deadline = now + 12
        guard buffer.offset(position) != nil else { throw SwiftInspectionFailure.unsupported }
        let params: Object = ["textDocument": document, "position": position.position]
        func query(_ method: String, extra: Object = [:]) throws -> Any {
            do { return try request("textDocument/" + method, params.merging(extra) { _, b in b }) }
            catch SwiftInspectionFailure.unsupported { return NSNull() }
        }
        func locations(_ response: Any, local: Bool = false) -> [SwiftLocation] {
            let items = response as? [Object] ?? (response as? Object).map { [$0] } ?? []
            return items.compactMap { item in
                guard local || (item["uri"] ?? item["targetUri"]) as? String == uri,
                      let range = (item["range"] ?? item["targetSelectionRange"]) as? Object else { return nil }
                return buffer.location(range["start"])
            }
        }
        let hover = try query("hover") as? Object
        var lookup = SwiftLookup()
        lookup.description = (hover?["contents"] as? Object)?["value"] as? String ?? hover?["contents"] as? String ?? ""
        lookup.definitions = locations(try query("definition"))
        let refs = locations(try query("references", extra: ["context": ["includeDeclaration": true]]))
        let highlights = locations(try query("documentHighlight"), local: true)
        lookup.occurrences = Array(Set(refs + highlights)).sorted { ($0.line,$0.column) < ($1.line,$1.column) }
        return lookup
    }

    func formatted() throws -> String {
        deadline = now + 10
        let result = try request("textDocument/formatting", ["textDocument": document, "options":
                                ["tabSize": 4, "insertSpaces": true] as Object])
        guard let edits = result as? [Object] else { throw SwiftInspectionFailure.unsupported }
        return try buffer.applying(edits)
    }

    func renamed(_ position: SwiftLocation, to name: String) throws -> String {
        deadline = now + 12
        guard buffer.offset(position) != nil, name.utf8.count <= 128, !name.isEmpty,
              name.first?.isNumber == false, name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" })
        else { throw SwiftInspectionFailure.unsupported }
        let result = try request("textDocument/rename", ["textDocument": document, "position": position.position, "newName": name])
        guard let response = result as? Object, response["documentChanges"] == nil,
              let changes = response["changes"] as? Object, changes.count == 1,
              let edits = changes[uri] as? [Object], !edits.isEmpty
        else { throw SwiftInspectionFailure.unsafeEdit }
        return try buffer.applying(edits)
    }
}

struct SwiftInspection: View {
    let source: String
    let writable: Bool
    let jump: (Int) -> Void
    let replace: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @SwiftUI.State private var server: SwiftInspectionServer?
    @SwiftUI.State private var outline = [SwiftFinding]()
    @SwiftUI.State private var diagnostics = [SwiftFinding]()
    @SwiftUI.State private var selected: SwiftFinding?
    @SwiftUI.State private var lookup: SwiftLookup?
    @SwiftUI.State private var busy = false
    @SwiftUI.State private var ready = false
    @SwiftUI.State private var problem = ""
    @SwiftUI.State private var warning = ""
    @SwiftUI.State private var filter = ""
    @SwiftUI.State private var issues = false
    @SwiftUI.State private var rename = ""
    @SwiftUI.State private var proposed: String?
    @SwiftUI.State private var showOriginal = false

    private func perform<T>(_ work: @escaping (SwiftInspectionServer) throws -> T, apply: @escaping (T) -> Void) {
        guard let session = server, !busy else { return }
        busy = true
        problem = ""
        session.worker.async {
            let result = Result { try work(session) }
            DispatchQueue.main.async {
                guard server === session else { return }
                busy = false
                switch result {
                case .success(let value): apply(value)
                case .failure(let error): problem = error.localizedDescription
                }
            }
        }
    }
    private func start() {
        guard server == nil else { return }
        server = SwiftInspectionServer(source)
        perform({ session in
            try session.open()
            let items = try session.outline()
            do { return (items, try session.issues(), "") }
            catch SwiftInspectionFailure.unsupported { return (items, [], "Diagnostics are unavailable in this toolchain.") }
        }) { result in
            outline = result.0
            diagnostics = result.1
            warning = result.2
            issues = !diagnostics.isEmpty
            ready = true
        }
    }
    private func stop() {
        guard let session = server else { return }
        server = nil
        session.cancel()
        session.worker.async { session.close() }
    }
    private func reveal(_ location: SwiftLocation) {
        jump(location.line + 1)
        dismiss()
    }
    private func preview(_ text: String) {
        if text.utf8.elementsEqual(source.utf8) { problem = "No changes to apply." }
        else { proposed = text; showOriginal = false }
    }
    private var matching: [SwiftFinding] {
        (issues ? diagnostics : outline).filter { filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter) }
    }
    private var navigator: some View {
        VStack(spacing: 10) {
            Picker("Results", selection: $issues) {
                Text("Outline · \(outline.count)").tag(false)
                Text("Issues · \(diagnostics.count)").tag(true)
            }.pickerStyle(.segmented).labelsHidden().onChange(of: issues) { _ in filter = ""; selected = nil; lookup = nil }
            TextField("Filter results", text: $filter)
            List(matching) { item in
                Button {
                    selected = item
                    rename = ""
                    lookup = nil
                    perform({ try $0.lookup(item.location) }) { lookup = $0 }
                } label: {
                    HStack(alignment: .firstTextBaseline) {
                        if issues {
                            Image(systemName: item.severity == 1 ? "xmark.octagon" : "exclamationmark.triangle")
                                .foregroundStyle(item.severity == 1 ? Color.red : Color.orange)
                        }
                        Text(verbatim: item.name).lineLimit(issues ? 3 : 1)
                        Spacer()
                        Text("\(item.location.line + 1)").foregroundStyle(.secondary).monospacedDigit()
                    }.padding(.leading, CGFloat(min(item.depth, 7)) * 10).padding(5)
                        .background(selected?.id == item.id ? Color.accentColor.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 5))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
            }.overlay {
                if ready && matching.isEmpty { Text(issues && !warning.isEmpty ? warning : "No matching results").foregroundStyle(.secondary).padding() }
            }
        }.frame(width: 272).disabled(busy)
    }
    @ViewBuilder private var detail: some View {
        if let selected {
            VStack(alignment: .leading, spacing: 12) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(verbatim: selected.name).font(.headline).textSelection(.enabled)
                        Button("Go to line \(selected.location.line + 1)") { reveal(selected.location) }
                        if let lookup {
                            Divider()
                            if !lookup.description.isEmpty {
                                Text(verbatim: lookup.description).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                            }
                            ForEach(lookup.definitions, id: \.self) { location in
                                Button("Definition · \(location.label)") { reveal(location) }
                            }
                            Text("Local occurrences · \(lookup.occurrences.count)").font(.subheadline.weight(.medium))
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 76))]) {
                                ForEach(lookup.occurrences, id: \.self) { location in
                                    Button(location.label) { reveal(location) }.monospacedDigit()
                                }
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                if writable && selected.severity == 0 {
                    HStack {
                        TextField("New identifier", text: $rename)
                        Button("Preview rename") {
                            let name = rename
                            perform({ try $0.renamed(selected.location, to: name) }, apply: preview)
                        }.disabled(rename.isEmpty || busy)
                    }
                }
            }.padding(.leading, 8)
        } else {
            VStack(spacing: 10) {
                Image(systemName: "swift").font(.largeTitle).foregroundStyle(.secondary)
                Text(busy ? "Inspecting Swift…" : "Select a symbol or issue").font(.headline)
                Text("Inspect types, definitions and occurrences in this buffer. Project imports may be unresolved.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 300)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Swift inspection", systemImage: "chevron.left.forwardslash.chevron.right").font(.title2.weight(.semibold))
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                if writable && proposed == nil {
                    Button("Preview formatting") { perform({ try $0.formatted() }, apply: preview) }.disabled(!ready || busy)
                }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if let proposed {
                Picker("Version", selection: $showOriginal) {
                    Text("Original").tag(true)
                    Text("Proposed").tag(false)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 220)
                ScrollView([.horizontal, .vertical]) {
                    Text(verbatim: showOriginal ? source : proposed).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                HStack {
                    Button("Discard preview") { self.proposed = nil }
                    Spacer()
                    Button("Apply to editor") { replace(proposed); dismiss() }.buttonStyle(.borderedProminent).disabled(showOriginal || !writable)
                }
            } else {
                HStack(spacing: 12) { navigator; Divider(); detail }
            }
            if !problem.isEmpty { Text(problem).foregroundStyle(.orange) }
            Text("Local SourceKit · One buffer only · Review and save edits separately in Files.").font(.caption).foregroundStyle(.secondary)
        }.padding(18).frame(width: 730, height: 460).onAppear(perform: start).onDisappear(perform: stop)
    }
}
