import Foundation

// Compile with ProjectContextModels.swift to test without starting the app.
@main
struct ProjectContextCheck {
    static func main() throws {
        let copy = ProjectExcerpt(kind: "file", path: "src/my file.rs", query: "",
                                  text: "fn example() {}", limited: true, head: nil)
        let prompt = "Review this\r\n@file:src/my file.rs\r\n"
        precondition(ProjectExcerpt.issue(prompt, copy: nil) != nil)
        precondition(ProjectExcerpt.issue(prompt, copy: copy) == nil)
        precondition(ProjectExcerpt.issue("@folder:src/my file.rs", copy: copy) != nil)
        precondition(ProjectExcerpt.issue("@file:changed.rs", copy: copy) != nil)
        precondition(ProjectExcerpt.issue(prompt + "@folder:", copy: copy) != nil)
        precondition(ProjectExcerpt.issue("Explain @file: syntax", copy: nil) == nil)
        precondition(copy.prompt.contains("[limited]") && copy.prompt.hasSuffix(copy.text))
        let json = #"{"exit":0,"timedOut":true,"stdout":"","stderr":""}"#
        let command = try JSONDecoder().decode(CommandSummary.self, from: Data(json.utf8))
        precondition(command.outcome == "Timed out")
        print("Project reference and command state checks passed")
    }
}
