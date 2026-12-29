import SwiftUI
import CryptoKit

struct UsageBucket {
    var replies = 0
    var missing = 0
    var input: Double = 0
    var output: Double = 0
    var cacheRead: Double = 0
    var cacheWrite: Double = 0
    var cacheReports = 0
    var total: Double = 0
    var totalReports = 0

    mutating func record(prompt: UInt64?, completion: UInt64?, reported: UInt64?, read: UInt64?, write: UInt64?) {
        replies += 1
        if let prompt, let completion {
            input += Double(prompt)
            output += Double(completion)
        } else { missing += 1 }
        if let reported { total += Double(reported); totalReports += 1 }
        if let read { cacheRead += Double(read); cacheReports += 1 }
        if let write { cacheWrite += Double(write) }
    }
}

private struct UsageRow: View {
    let name: String
    let bucket: UsageBucket
    @AppStorage private var inputPrice: String
    @AppStorage private var outputPrice: String
    init(name: String, bucket: UsageBucket) {
        self.name = name
        self.bucket = bucket
        let key = "mars.rates." + Data(SHA256.hash(data: Data(name.utf8))).base64EncodedString()
        _inputPrice = AppStorage(wrappedValue: "", key + ".in")
        _outputPrice = AppStorage(wrappedValue: "", key + ".out")
    }

    private func rate(_ field: Binding<String>) -> Binding<String> {
        Binding(get: { field.wrappedValue }, set: { text in
            if text.count <= 16 && text.allSatisfy({ "0123456789.".contains($0) }) {
                field.wrappedValue = text
            }
        })
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: name).font(.headline)
            Text("\(bucket.replies) replies · \(bucket.replies - bucket.missing) with input and output counts")
            if bucket.totalReports > 0 {
                Text("Reported total · \(bucket.total.formatted()) tokens across \(bucket.totalReports) replies")
            }
            if bucket.replies > bucket.missing {
                Text("Input \(bucket.input.formatted()) · Output \(bucket.output.formatted())")
                if bucket.cacheReports > 0 {
                    Text("Cache read · \(bucket.cacheRead.formatted()) tokens across \(bucket.cacheReports) reports")
                }
                if bucket.cacheWrite > 0 { Text("Cache write · \(bucket.cacheWrite.formatted()) tokens") }
                HStack {
                    TextField("USD / 1M input", text: rate($inputPrice))
                    TextField("USD / 1M output", text: rate($outputPrice))
                }
                if let a = Double(inputPrice), let b = Double(outputPrice),
                   (0...1000000).contains(a), (0...1000000).contains(b) {
                    let cost = (bucket.input*a + bucket.output*b)/1_000_000
                    Text("Estimated USD " + cost.formatted(.number.precision(.fractionLength(2...6))))
                } else {
                    Text("Enter both nonnegative rates to estimate cost.")
                }
            }
        }
    }
}

struct UsagePanel: View {
    @ObservedObject var runner: Runner
    @Environment(\.dismiss) private var dismiss
    let project: String
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Chat usage").font(.title2.weight(.semibold))
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text(verbatim: project + " · Current window since opening this project")
            Text("Saved chats only. Estimates use replies with both counts and your device rates. Cache discounts, subscription quotas and agent calls are excluded.")
                .foregroundColor(.secondary)
            ScrollView {
                if runner.usageBuckets.isEmpty { Text("Send a message in a saved chat to see usage.") }
                ForEach(runner.usageBuckets.keys.sorted(), id: \.self) { name in
                    if let bucket = runner.usageBuckets[name] {
                        UsageRow(name: name, bucket: bucket)
                        Divider()
                    }
                }
            }
        }.padding(20).frame(width: 540, height: 460)
    }
}
