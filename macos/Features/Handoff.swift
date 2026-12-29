import SwiftUI

struct Handoff: View {
    let destination: String
    let messages: [Runner.TimelineMessage]
    let accept: (ProjectExcerpt) -> Void
    @Environment(\.dismiss) private var dismiss
    @ViewState private var selected = Set<Int64>()
    private var excerpt: String {
        messages.filter { selected.contains($0.id) }.map { $0.role + "\n" + $0.body }.joined(separator: "\n\n")
    }

    var body: some View {
        let content = excerpt
        let checked = ShareExcerpt.checked(content)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Hand off selected messages").font(.title2.weight(.semibold))
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text(verbatim: destination).font(.headline)
            Text("Choose the destination model first. Only selected messages from the loaded page accompany your next prompt. Review for private information before sending.")
                .foregroundColor(.secondary)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(messages.filter { ["user","assistant"].contains($0.role) }) { message in
                        Toggle(message.role.capitalized + (message.truncated ? " · Incomplete" : ""), isOn: Binding(
                            get: { selected.contains(message.id) },
                            set: { flag in
                                if flag { selected.insert(message.id) } else { selected.remove(message.id) }
                            }
                        )).disabled(message.truncated || message.body.utf8.count > 16384)
                        Text(verbatim: message.body).lineLimit(selected.contains(message.id) ? nil : 3).textSelection(.enabled)
                        Divider()
                    }
                }
            }
            Text("\(selected.count) selected · \(content.utf8.count) / 16384 bytes")
            if !selected.isEmpty && (checked == nil || content.utf8.count > 16384) {
                Text("Remove oversized messages, credentials or private paths.").foregroundColor(DesignTokens.error)
            }
            Button("Attach selected messages") {
                if let checked {
                    accept(ProjectExcerpt(kind: "handoff", path: destination, query: "", text: checked, limited: false, head: nil))
                    dismiss()
                }
            }.disabled(checked == nil || content.utf8.count > 16384)
        }.padding(20).frame(width: 580, height: 500)
    }
}
