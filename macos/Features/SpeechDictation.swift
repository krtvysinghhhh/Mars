import AVFoundation
import Speech
import SwiftUI

@MainActor final class SpeechDictation: ObservableObject {
    enum Phase: String {
        case ready = "Ready"
        case requesting = "Waiting for permission…"
        case listening = "Listening…"
        case finishing = "Finishing transcript…"
        case review = "Review transcript"
    }

    @Published private(set) var phase: Phase = .ready
    @Published private(set) var issue = ""
    @Published var transcript = ""
    private var recognizer: SFSpeechRecognizer?
    private var engine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognition: SFSpeechRecognitionTask?
    private var deadline: Task<Void, Never>?
    private var generation = UUID()
    var busy: Bool { phase == .requesting || phase == .listening || phase == .finishing }

    static func localeID(_ preferences: [String], available: [String]) -> String {
        func tag(_ value: String) -> String {
            value.split(separator: "@").first.map(String.init)?.replacingOccurrences(of: "_", with: "-").lowercased() ?? ""
        }
        for candidate in preferences where !candidate.isEmpty {
            let key = tag(candidate)
            if let exact = available.first(where: { tag($0) == key }) { return exact }
            if let base = key.split(separator: "-").first,
               let sibling = available.first(where: { tag($0).hasPrefix(String(base) + "-") }) { return sibling }
        }
        return available.first(where: { tag($0) == "en-us" }) ?? available.first ?? ""
    }

    static func insert(_ fragment: String, into text: String) -> String {
        let clean = fragment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return text }
        let space = text.last.map { !$0.isWhitespace } == true && !",.!?;:".contains(clean.first!)
        return text + (space ? " " : "") + clean
    }

    func start(locale: String, vocabulary: String) {
        guard !busy else { return }
        issue = ""
        guard let device = SFSpeechRecognizer(locale: Locale(identifier: locale)),
              device.supportsOnDeviceRecognition, device.isAvailable else {
            issue = "On-device recognition is unavailable for this language. Choose another language or check Dictation in System Settings."
            return
        }
        guard Bundle.main.object(forInfoDictionaryKey: "NSSpeechRecognitionUsageDescription") != nil,
              Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") != nil else {
            issue = "Open the installed Mars app to dictate."
            return
        }
        phase = .requesting
        recognizer = device
        let id = UUID()
        generation = id
        SFSpeechRecognizer.requestAuthorization { [weak self] auth in
            Task { @MainActor in
                guard let self, self.generation == id else { return }
                guard auth == .authorized else {
                    self.complete("Allow speech recognition for Mars in Privacy & Security.")
                    return
                }
                let permitted = await AVCaptureDevice.requestAccess(for: .audio)
                guard self.generation == id else { return }
                guard permitted else {
                    self.complete("Allow microphone access for Mars in Privacy & Security.")
                    return
                }
                self.listen(id, vocabulary: vocabulary)
            }
        }
    }

    private func listen(_ id: UUID, vocabulary: String) {
        guard let recognizer, recognizer.isAvailable, recognizer.supportsOnDeviceRecognition,
              AVCaptureDevice.default(for: .audio) != nil else {
            complete("Check your input device and on-device language.")
            return
        }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            complete("Choose a working microphone in Sound settings.")
            return
        }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        request.contextualStrings = vocabulary.split(separator: ",").prefix(50)
            .map { String($0.prefix(80)).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        self.engine = engine
        self.request = request
        let previous = transcript
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak request] buffer, _ in
            request?.append(buffer)
        }
        do { try engine.start() }
        catch {
            complete("Could not start the microphone. Check the input device and try again.")
            return
        }
        phase = .listening
        recognition = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let final = result?.isFinal == true
            Task { @MainActor in
                guard let self, self.generation == id else { return }
                if let text, !text.isEmpty { self.transcript = Self.insert(text, into: previous) }
                if final { self.complete() }
                else if error != nil { self.complete("Recognition stopped. Check the transcript or try again.") }
            }
        }
        deadline = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 55_000_000_000)
            if !Task.isCancelled, self?.generation == id { self?.finish() }
        }
    }

    private func endAudio() {
        guard let engine else { return }
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        self.engine = nil
        request?.endAudio()
    }

    func finish() {
        guard phase == .listening else { return }
        phase = .finishing
        endAudio()
        deadline?.cancel()
        let id = generation
        deadline = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if !Task.isCancelled, self?.generation == id { self?.complete("Check the partial transcript before inserting.") }
        }
    }

    private func complete(_ message: String = "") {
        generation = UUID()
        deadline?.cancel()
        deadline = nil
        endAudio()
        recognition?.cancel()
        recognition = nil
        request = nil
        recognizer = nil
        phase = transcript.isEmpty ? .ready : .review
        issue = message
    }

    func cancel() { transcript = ""; complete() }
}

struct DictationButton: View {
    @Binding var text: String
    @ViewState private var presented = false
    var body: some View {
        Button { presented = true } label: {
            Image(systemName: "mic").frame(width: 26, height: 30).contentShape(Rectangle())
        }.buttonStyle(.plain).help("Dictate on this Mac").accessibilityLabel("Dictate")
            .popover(isPresented: $presented) { DictationPanel(text: $text) }
    }
}

private struct DictationPanel: View {
    @Binding var text: String
    @Environment(\.dismiss) private var dismiss
    @StateObject private var speech = SpeechDictation()
    @AppStorage("mars.speech.locale.v2") private var preferredLanguage = ""
    private var language: String {
        SpeechDictation.localeID([preferredLanguage] + Locale.preferredLanguages + [Locale.current.identifier],
                                 available: Self.languages)
    }
    @ViewState private var vocabulary = ""
    private static let languages = SFSpeechRecognizer.supportedLocales().map(\.identifier).sorted()
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(speech.phase.rawValue, systemImage: speech.phase == .listening ? "waveform" : "mic")
                    .font(.headline)
                Spacer()
                Button("Cancel") { speech.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
            }
            Picker("Language", selection: Binding(get: { language }, set: { preferredLanguage = $0 })) {
                ForEach(Self.languages, id: \.self) { id in
                    Text(Locale.current.localizedString(forIdentifier: id) ?? id).tag(id)
                }
            }.disabled(speech.busy)
            TextField("Names or terms, separated by commas", text: $vocabulary).disabled(speech.busy)
            TextEditor(text: $speech.transcript).font(.body).frame(height: 104)
                .disabled(speech.busy).accessibilityLabel("Transcript")
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.secondary.opacity(0.25)))
            if !speech.issue.isEmpty { Text(speech.issue).foregroundStyle(DesignTokens.error).fixedSize(horizontal: false, vertical: true) }
            Text("On-device only. Each take lasts up to 55 seconds. Insert adds text to your draft.").font(.caption)
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                if speech.phase == .listening {
                    Button("Finish recording") { speech.finish() }
                } else if speech.busy { ProgressView().controlSize(.small) }
                else {
                    Button(speech.transcript.isEmpty ? "Record" : "Continue recording") {
                        speech.start(locale: language, vocabulary: vocabulary)
                    }
                }
                Spacer()
                Button("Insert") {
                    text = SpeechDictation.insert(speech.transcript, into: text)
                    dismiss()
                }.buttonStyle(.borderedProminent)
                    .disabled(speech.busy || speech.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(16).frame(width: 350)
        .onDisappear { speech.cancel() }
    }
}

@MainActor final class SpeechPlayback: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    static let shared = SpeechPlayback()
    @Published private(set) var current: UUID?
    @Published private(set) var paused = false
    private lazy var voice: AVSpeechSynthesizer = {
        let synth = AVSpeechSynthesizer()
        synth.delegate = self
        return synth
    }()
    private var utterance: AVSpeechUtterance?

    func read(_ text: String, id: UUID) {
        stop()
        let item = AVSpeechUtterance(string: text)
        let locale = UserDefaults.standard.string(forKey: "mars.speech.locale.v2") ?? Locale.current.identifier
        item.voice = AVSpeechSynthesisVoice(language: locale.replacingOccurrences(of: "_", with: "-"))
        utterance = item
        current = id
        voice.speak(item)
    }
    func togglePause() {
        if paused { if voice.continueSpeaking() { paused = false } }
        else if voice.pauseSpeaking(at: .immediate) { paused = true }
    }
    func stop() {
        current = nil
        utterance = nil
        paused = false
        voice.stopSpeaking(at: .immediate)
    }
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in if self.utterance === utterance { self.stop() } }
    }
}

struct ReadMessage: View {
    let text: String
    @ViewState private var id = UUID()
    @ObservedObject private var speech = SpeechPlayback.shared
    var body: some View {
        HStack(spacing: 10) {
            if speech.current == id {
                Button { speech.togglePause() } label: { Image(systemName: speech.paused ? "play.fill" : "pause.fill") }
                    .accessibilityLabel(speech.paused ? "Resume reading" : "Pause reading")
                Button { speech.stop() } label: { Image(systemName: "stop.fill") }.accessibilityLabel("Stop reading")
            } else {
                Button { speech.read(text, id: id) } label: { Image(systemName: "speaker.wave.2") }
                    .help("Read aloud").accessibilityLabel("Read aloud")
            }
        }.buttonStyle(.plain).foregroundStyle(.secondary)
            .onDisappear { if speech.current == id { speech.stop() } }
    }
}
