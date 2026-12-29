import Foundation

// xcrun swiftc -parse-as-library macos/Features/swiftinspection.swift tests/swiftinspectioncheck.swift -o target/swift-inspection-check
@main struct SwiftInspectionCheck {
    static func edit(_ start: Int, _ end: Int, _ replacement: String) -> [String: Any] {
        ["newText": replacement, "range": ["start": ["line": 0, "character": start], "end": ["line": 0, "character": end]]]
    }

    static func main() throws {
        let buffer = SwiftBuffer("a🌙bc\r\nnext")
        precondition(buffer.offset(SwiftLocation(line: 1, column: 0)) == 7)
        precondition(buffer.offset(SwiftLocation(line: 0, column: 2)) == nil)
        let changed = try buffer.applying([edit(3, 4, "-"), edit(0, 1, "+")])
        precondition(changed == "+🌙-c\r\nnext")
        for invalid in [[edit(-1, 1, "x")], [edit(1, 2, "x")], [edit(0, 3, "x"), edit(1, 4, "y")], [edit(0, 6, "z")]] {
            do {
                _ = try buffer.applying(invalid)
                fatalError("Accepted an invalid edit")
            } catch SwiftInspectionFailure.unsafeEdit {}
        }
        let source = "struct Planet{let title: String}\nlet p = Planet(title:\"test\")\nprint(p.title)\nlet bad: String = 83\n"
        let server = SwiftInspectionServer(source)
        defer { server.close() }
        try server.open()
        guard let scratch = server.root else { fatalError("No private workspace") }
        precondition(!FileManager.default.fileExists(atPath: scratch.appendingPathComponent("Buffer.swift").path))
        let outline = try server.outline()
        print(outline.map(\.name))
        guard let planet = outline.first(where: { $0.name == "Planet" }) else { fatalError("No symbol") }
        precondition(outline.contains { $0.name == "title" && $0.depth == 1 })
        let diagnostics = try server.issues()
        print(diagnostics.map(\.name))
        precondition(diagnostics.contains { $0.location.line == 3 && $0.severity == 1 })
        let usage = try server.lookup(.init(line: 1, column: 10))
        print(usage.description, usage.definitions, usage.occurrences)
        precondition(usage.description.contains("Planet") && usage.definitions.contains(planet.location))
        precondition(Set(usage.occurrences.map(\.line)) == [0, 1])
        let formatted = try server.formatted()
        print(formatted)
        precondition(formatted.contains("struct Planet {") && formatted.contains("title: \"test\""))
        let renamed = try server.renamed(planet.location, to: "CelestialBody")
        precondition(renamed == source.replacingOccurrences(of: "Planet", with: "CelestialBody"))
        precondition(server.buffer.text == source)
        server.cancel()
        do {
            _ = try server.issues()
            fatalError("A cancelled request ran")
        } catch is CancellationError {}
        server.close()
        precondition(server.root == nil && !FileManager.default.fileExists(atPath: scratch.path))
        print("Swift inspection and scratch cleanup passed")
    }
}
