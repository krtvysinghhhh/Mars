import AppKit
import Darwin
import Foundation
import SwiftUI
import Security
import LocalAuthentication
import Network
import CryptoKit
import UniformTypeIdentifiers

private struct ScheduleBoard: Decodable {
    struct Schedule: Decodable, Identifiable {
        let id, name, kind, zone, missed: String
        let interval, due, retries: Int
        let enabled: Bool
        var next: String {
            guard enabled else { return "Inactive" }
            if kind == "wake" { return "On wake after the start time" }
            let formatter = DateFormatter()
            formatter.timeZone = TimeZone(identifier: zone) ?? TimeZone(secondsFromGMT: 0)
            formatter.dateStyle = .medium
            formatter.timeStyle = .short
            return formatter.string(from: Date(timeIntervalSince1970: Double(due))) + " " + zone
        }
    }
    struct Run: Decodable, Identifiable {
        let id, due, at, attempt: Int
        let name, state: String
        let task: Int?
        let retry: Bool
    }
    let schedules: [Schedule]
    let runs: [Run]
}

// Periodic work has its own helper. It can enqueue review items only.
// Multiple windows can wake together. SQLite serializes the due check.
struct ScheduleClock: View {
    let database: [String]
    let enabled: Bool
    @StateObject private var worker = Runner()
    @ViewState private var pendingWake = false
    func tick(_ wake: Bool) {
        guard enabled else { return }
        guard !worker.active else { pendingWake = pendingWake || wake; return }
        worker.run(database + [wake ? "automation-wake" : "automation-tick"])
    }
    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .task(id: enabled) {
                guard enabled else { return }
                while !Task.isCancelled {
                    tick(false)
                    do { try await Task.sleep(nanoseconds: 30_000_000_000) } catch { return }
                }
            }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in tick(true) }
            .onChange(of: worker.runSerial) { _ in
                if pendingWake { pendingWake = false; tick(true) }
            }
    }
}

struct ScheduleManager: View {
    let database: [String]
    @Binding var composer: String
    @Binding var enabled: Bool
    @StateObject private var worker = Runner()
    @ViewState private var board: ScheduleBoard?
    @ViewState private var editing: ScheduleBoard.Schedule?
    @ViewState private var removal: ScheduleBoard.Schedule?
    @ViewState private var name = ""
    @ViewState private var prompt = ""
    @ViewState private var kind = "once"
    @ViewState private var due = Date()
    @ViewState private var minutes = 60
    @ViewState private var retries = 0
    @ViewState private var missed = "coalesce"
    @ViewState private var active = true
    @ViewState private var operation = ""
    @ViewState private var review: String?
    @ViewState private var message = ""

    private func perform(_ args: [String], text: String = "") {
        guard !worker.active else { return }
        operation = args[0]
        worker.run(database + args, input: text)
    }
    private func refresh() { perform(["automation-dashboard"]) }
    private func reset() {
        editing = nil; prompt = ""; name = ""; due = Date()
        active = true; minutes = 60; kind = "once"; retries = 0; missed = "coalesce"
    }
    private func result() {
        guard worker.errorText.isEmpty else { message = worker.errorText; return }
        let data = Data(worker.output.utf8)
        let decoder = JSONDecoder()
        do {
            switch operation {
            case "automation-dashboard": board = try decoder.decode(ScheduleBoard.self, from: data)
            case "automation-prompt": prompt = try decoder.decode(String.self, from: data)
            case "automation-review":
                review = try decoder.decode(String.self, from: data)
                refresh()
            default:
                if worker.output.trimmingCharacters(in: .whitespacesAndNewlines) == "false" {
                    message = "The task or schedule changed. Check the latest state."
                } else {
                    if operation == "automation-create" || operation == "automation-edit" { reset() }
                    message = "Updated locally."
                }
                refresh()
            }
        } catch { message = "Unable to read the schedule result. Refresh before retrying." }
    }
    private var editor: some View {
        VStack(alignment: .leading) {
            Text(editing == nil ? "New schedule" : "Edit schedule").font(.headline)
            TextField("Name", text: $name)
            TextEditor(text: $prompt).frame(minHeight: 68)
            Button("Use composer text") { prompt = composer }.disabled(composer.isEmpty)
            Picker("Trigger", selection: $kind) {
                Text("Once").tag("once"); Text("Interval").tag("interval"); Text("Wake").tag("wake")
            }
            DatePicker("Starts", selection: $due)
            Text(TimeZone.current.identifier).font(.caption)
            if kind == "interval" { Stepper("Every \(minutes) min", value: $minutes, in: 1...525600) }
            if kind != "wake" {
                Picker("Missed runs", selection: $missed) {
                    Text("Queue the latest").tag("coalesce")
                    Text("Skip if a minute late").tag("skip")
                }
            }
            Stepper("Manual retries · \(retries)", value: $retries, in: 0...3)
            Toggle("Enabled", isOn: $active)
            HStack {
                Button(editing == nil ? "Create" : "Save") {
                    let args = [editing == nil ? "automation-create" : "automation-edit",
                                editing?.id ?? UUID().uuidString, name, kind, String(minutes * 60),
                                String(Int(due.timeIntervalSince1970)), TimeZone.current.identifier,
                                missed, String(retries), String(active)]
                    perform(args, text: prompt)
                }.disabled(prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                    name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                    name.utf8.count > 128 || prompt.utf8.count > 262144)
                if editing != nil { Button("Cancel edit") { reset() } }
            }
        }
    }
    private func row(_ item: ScheduleBoard.Schedule) -> some View {
        VStack(alignment: .leading) {
            Text(verbatim: item.name).bold()
            Text(item.next).font(.caption)
            HStack {
                Button("Edit") {
                    editing = item; name = item.name; prompt = ""; kind = item.kind
                    minutes = max(1, item.interval / 60); active = item.enabled
                    due = Date(timeIntervalSince1970: Double(item.due))
                    missed = item.missed; retries = item.retries
                    perform(["automation-prompt", item.id])
                }
                Button(item.enabled ? "Pause" : "Enable") {
                    perform(["automation-set", item.id, String(!item.enabled), "-"])
                }
                Button("Delete", role: .destructive) { removal = item }
            }
        }
    }
    private func history(_ item: ScheduleBoard.Run) -> some View {
        VStack(alignment: .leading) {
            Text(verbatim: "\(item.name) · \(item.state) · attempt \(item.attempt + 1)")
            Text(Date(timeIntervalSince1970: Double(item.at)).formatted()).font(.caption)
            if let id = item.task {
                HStack {
                    if item.state == "waiting" {
                        Button("Review") { perform(["automation-review", String(id)]) }
                    }
                    if item.state == "running" {
                        Button("Reviewed") { perform(["finish", String(id), "done"], text: "Review complete") }
                        Button("Failed") { perform(["finish", String(id), "failed"], text: "Review failed") }
                    }
                    if item.state == "running" || item.state == "waiting" {
                        Button("Cancel") { perform(["finish", String(id), "cancelled"], text: "Cancelled by user") }
                    }
                    if item.retry { Button("Queue retry") { perform(["automation-retry", String(id)]) } }
                }
            }
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("Queue due reviews while Mars is open", isOn: $enabled)
            Text("Requires an unlocked vault. No model calls or tools run automatically. Review expires after five minutes.").font(.caption)
            HStack {
                Button("Check now") { perform(["automation-tick"]) }
                Button("Refresh") { refresh() }
            }
            if !worker.errorText.isEmpty { Text(worker.errorText).foregroundColor(.orange) }
            else if !message.isEmpty { Text(message).font(.caption) }
            editor
            Text("Schedules").font(.headline)
            ForEach(board?.schedules ?? []) { row($0) }
            if let review {
                Text("Review only · nothing sent").font(.headline)
                Text(verbatim: review).textSelection(.enabled)
                Button("Copy to empty composer") { composer = review; self.review = nil }.disabled(!composer.isEmpty)
                Button("Dismiss review") { self.review = nil }
            }
            Text("Recent reviews").font(.headline)
            ForEach(board?.runs ?? []) { history($0) }
        }
        .disabled(worker.active)
        .onAppear { refresh() }
        .onChange(of: worker.runSerial) { _ in result() }
        .confirmationDialog("Delete schedule? Existing reviews and history are kept.", isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } })) {
            Button("Delete schedule", role: .destructive) {
                if let removal { perform(["automation-remove", removal.id]) }
                reset()
            }
        }
    }
}

// Share a per-project preference between its window clock and review sheet.
// The preferences key contains neither the vault path nor the project name.
struct ProjectSchedules: View {
    let database: [String]
    let clock: Bool
    @Binding var composer: String
    @AppStorage private var enabled: Bool
    @Environment(\.dismiss) private var dismiss

    init(database: [String], clock: Bool, composer: Binding<String>) {
        self.database = database
        self.clock = clock
        _composer = composer
        let scope = SHA256.hash(data: Data(database.joined(separator: "\0").utf8))
        _enabled = AppStorage(wrappedValue: false, "mars.review." + Data(scope).base64EncodedString())
    }

    var body: some View {
        if clock {
            ScheduleClock(database: database, enabled: enabled)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Automation").font(.title2.weight(.semibold))
                    Spacer()
                    Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                }
                Text(verbatim: database[2] + " · This Mac · Requires an open window on this project")
                ScrollView {
                    ScheduleManager(database: database, composer: $composer, enabled: $enabled)
                }
            }.padding(20).frame(width: 620, height: 510)
        }
    }
}
