import SwiftUI

struct MarsianReview: Identifiable {
    let id = UUID()
    let scope, destination: [String]
    let prompt, instructions: String
    let history, agent, guidance: Bool

    func matches(_ other: Self) -> Bool {
        let left = scope + destination + [prompt, instructions]
        let right = other.scope + other.destination + [other.prompt, other.instructions]
        return history == other.history && agent == other.agent && guidance == other.guidance &&
            left.elementsEqual(right, by: { $0.utf8.elementsEqual($1.utf8) })
    }
}

struct MarsianReviewSheet: View {
    let review: MarsianReview
    let send: () -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Review cloud request", systemImage: "arrow.up.right.circle").font(DesignTokens.heading)
            Text(verbatim: review.destination.joined(separator: " · ")).font(.headline)
            if review.history { Text("Previous messages may accompany this request within the model’s context budget.") }
            if review.agent { Text("Agent context may include earlier exchanges. Tool requests require your review.") }
            if review.guidance { Text("Includes project guidance from AGENTS.md.") }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if !review.instructions.isEmpty {
                        Text("Personal instructions").font(.headline)
                        Text(verbatim: review.instructions)
                    }
                    Text("Message and references").font(.headline)
                    Text(verbatim: review.prompt)
                }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            }
            Divider()
            HStack {
                Button("Keep editing") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Send once", action: send).buttonStyle(.borderedProminent)
            }
        }.padding(20).frame(width: 570, height: 440)
    }
}
