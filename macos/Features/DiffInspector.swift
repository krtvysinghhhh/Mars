import SwiftUI

// Display-only transformations. Approvals always show the unfiltered backend diff.
struct DiffInspector: View {
    let diff: String
    let annotate: (String) -> Void
    @ViewState private var search = ""
    @ViewState private var note = ""
    @ViewState private var row = 1
    @AppStorage("mars.diff.split") private var split = false
    @AppStorage("mars.diff.spaces") private var spaces = false
    @AppStorage("mars.diff.color") private var color = true

    private func display(_ text: String) -> String {
        spaces ? text.replacingOccurrences(of: " ", with: "·").replacingOccurrences(of: "\t", with: "⇥") : text
    }

    var body: some View {
        let lines = diff.components(separatedBy: "\n")
        let hits = lines.indices.filter { search.isEmpty || lines[$0].localizedCaseInsensitiveContains(search) }
        VStack(alignment: .leading) {
            HStack {
                TextField("Search diff", text: $search)
                Toggle("Split", isOn: $split)
                Toggle("Spaces", isOn: $spaces)
                Toggle("Color", isOn: $color)
            }.font(.callout)
            if hits.isEmpty { Text("No matching lines.") }
            if split {
                HStack { Text("Before").frame(maxWidth: .infinity); Text("After").frame(maxWidth: .infinity) }
            }
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(hits, id: \.self) { index in
                    let line = lines[index]
                    let added = line.hasPrefix("+")
                    let removed = line.hasPrefix("-")
                    let value = display(line)
                    HStack(alignment: .top) {
                        Button(String(index + 1)) { row = index + 1 }
                            .accessibilityLabel("Comment on diff row " + String(index + 1))
                        Text(verbatim: split && added ? "" : value).frame(maxWidth: .infinity, alignment: .leading)
                        if split {
                            Divider()
                            Text(verbatim: removed ? "" : value).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }.font(DesignTokens.mono).textSelection(.enabled)
                    .background(color && (added || removed) ? (added ? Color.green : Color.red).opacity(0.12) : .clear)
                }
            }
            HStack {
                TextField("Comment on diff row " + String(row), text: $note)
                Button("Attach comment") {
                    guard lines.indices.contains(row-1) else { return }
                    annotate("Diff row " + String(row) + "\n" + lines[row-1] + "\nComment · " + note)
                    note = ""
                }.disabled(note.isEmpty || note.utf8.count > 1024 || !lines.indices.contains(row-1) ||
                           (lines.indices.contains(row-1) && lines[row-1].utf8.count > 12000))
            }
        }
    }
}
