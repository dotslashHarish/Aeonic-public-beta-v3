#if os(iOS)
import AVFAudio
import Speech
import SwiftUI

// Speak instead of typing. Apple's dictation model runs on this iPhone: the sound is never saved and never leaves it.
// The first time, iOS may fetch the model for your language from Apple.

@MainActor
final class Dictation: ObservableObject {
    enum Phase { case idle, preparing, downloading, listening }
    struct Problem: Equatable { let field: UUID; let text: String; var settings = false }

    static let shared = Dictation()
    @Published private(set) var field: UUID?
    @Published private(set) var phase = Phase.idle
    @Published var problem: Problem?
    /// Store names, so "Edeka" isn't heard as something else.
    var names: () async -> [String] = { [] }

    private let engine = AVAudioEngine()
    private var run = UUID()
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    private var analyzer: SpeechAnalyzer?
    private var lastWord = Date()
    private var patience = Date()
    private var heard = ""

    func toggle(_ id: UUID, onText: @escaping (String, [String]) -> Void) {
        let same = field == id
        if same && phase == .listening { finish(); return }
        cancel()
        if same { return }
        let run = UUID()
        patience = .now + 20
        self.run = run; field = id; phase = .preparing; heard = ""; problem = nil
        Task {      // never a spinner without an end
            while self.run == run, phase == .preparing || phase == .downloading {
                if Date() > patience { fail("Dictation didn't start. Try again in a moment."); return }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
        Task {
            do { try await listen(run, onText) } catch {
                if self.run == run { fail("Dictation didn't start. Try again in a moment.") }
            }
        }
    }

    /// Stops at once, for example when the screen closes or you start typing.
    func cancel(_ id: UUID? = nil) {
        guard field != nil, id == nil || id == field else { return }
        let old = analyzer
        stopSound(); reset()
        Task { await old?.cancelAndFinishNow() }
    }

    /// Stops listening; the last words still arrive.
    private func finish() {
        guard phase == .listening, input != nil else { return }
        let run = run, analyzer = analyzer
        stopSound()
        Task {
            try? await analyzer?.finalizeAndFinishThroughEndOfInput()
            try? await Task.sleep(for: .milliseconds(150))
            if self.run == run { reset() }
        }
    }

    private func listen(_ run: UUID, _ onText: @escaping (String, [String]) -> Void) async throws {
        patience = .distantFuture       // while iOS asks you
        guard await AVAudioApplication.requestRecordPermission() else {
            if self.run == run { fail("Aeonic can't use the microphone. Turn it on in the Settings app, under Aeonic.", settings: true) }
            return
        }
        patience = .now + 20
        guard let locale = await Self.locale() else {
            if self.run == run { fail("This iPhone can't take dictation in your language.") }
            return
        }
        let words = DictationTranscriber(locale: locale, contentHints: [.shortForm], transcriptionOptions: [.punctuation], reportingOptions: [.volatileResults], attributeOptions: [])
        if let model = try await AssetInventory.assetInstallationRequest(supporting: [words]) {
            guard self.run == run else { return }
            patience = .now + 180; phase = .downloading
            do { try await model.downloadAndInstall() } catch {
                if self.run == run { fail("Your iPhone couldn't download the dictation language. Check your internet and try again.") }
                return
            }
        }
        guard self.run == run else { return }
        patience = .now + 20; phase = .preparing
        let context = AnalysisContext()
        context.contextualStrings[.general] = Array(await names().prefix(100))
        let analyzer = SpeechAnalyzer(modules: [words])
        try await analyzer.setContext(context)
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [words]) else { throw CocoaError(.featureUnsupported) }
        guard self.run == run else { return }

        let (stream, input) = AsyncStream<AnalyzerInput>.makeStream()
        self.input = input; self.analyzer = analyzer
        try AVAudioSession.sharedInstance().setCategory(.record, mode: .default)
        try AVAudioSession.sharedInstance().setActive(true)
        let from = engine.inputNode.outputFormat(forBus: 0)
        guard from.sampleRate > 0, from.channelCount > 0, let converter = AVAudioConverter(from: from, to: format) else { throw CocoaError(.featureUnsupported) }
        Self.tap(engine.inputNode, from, Self.feeder(from, format, converter, input))
        engine.prepare()
        try engine.start()
        try await analyzer.start(inputSequence: stream)
        guard self.run == run else { return }
        phase = .listening; lastWord = Date()
        watch(run)

        var done = "", steps: [String] = []
        for try await r in words.results {
            guard self.run == run else { return }
            let text = String(r.text.characters)
            if r.isFinal { done += text }
            let all = r.isFinal ? done : done + text
            guard !all.isEmpty, all != heard else { continue }
            heard = all; lastWord = Date(); steps.append(all)
            onText(all, steps)
        }
    }

    /// Stops by itself: two seconds after your last word, or after eight without any.
    private func watch(_ run: UUID) {
        Task {
            while self.run == run, phase == .listening, input != nil {
                try? await Task.sleep(for: .milliseconds(250))
                guard self.run == run, input != nil else { return }
                let quiet = Date().timeIntervalSince(lastWord)
                if heard.isEmpty ? quiet > 8 : quiet > 2 { finish(); return }
            }
        }
    }

    private func fail(_ text: String, settings: Bool = false) {
        guard let id = field else { return }
        stopSound(); reset()
        problem = Problem(field: id, text: text, settings: settings)
    }

    private func reset() { run = UUID(); field = nil; phase = .idle; analyzer = nil }

    private func stopSound() {
        input?.finish(); input = nil
        guard engine.isRunning else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)     // your music goes on
    }

    /// Your iPhone's language, or English when dictation doesn't know it.
    private static func locale() async -> Locale? {
        for id in Locale.preferredLanguages + ["en-US"] {
            if let l = await DictationTranscriber.supportedLocale(equivalentTo: Locale(identifier: id)) { return l }
        }
        return nil
    }

    /// Turns the microphone's sound into what the model wants. Runs on the sound thread, so it touches nothing of the screen's.
    nonisolated private static func feeder(_ from: AVAudioFormat, _ to: AVAudioFormat, _ converter: AVAudioConverter,
                                           _ out: AsyncStream<AnalyzerInput>.Continuation) -> (AVAudioPCMBuffer) -> Void {
        { buffer in
            let room = AVAudioFrameCount((Double(buffer.frameLength) * to.sampleRate / from.sampleRate).rounded(.up)) + 16
            guard let b = AVAudioPCMBuffer(pcmFormat: to, frameCapacity: room) else { return }
            var given = false
            let status = converter.convert(to: b, error: nil) { _, state in
                if given { state.pointee = .noDataNow; return nil }
                given = true; state.pointee = .haveData; return buffer
            }
            if status != .error, b.frameLength > 0 { out.yield(AnalyzerInput(buffer: b)) }
        }
    }

    nonisolated private static func tap(_ node: AVAudioInputNode, _ format: AVAudioFormat, _ feed: @escaping (AVAudioPCMBuffer) -> Void) {
        node.removeTap(onBus: 0)
        node.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in feed(buffer) }
    }
}

/// What a field takes: words after what's there, a new search each time, or an amount.
enum Dictated { case words, search, amount }

/// The small microphone next to a field. Tap to speak, tap again to stop; it also stops when you do.
struct MicButton: View {
    @Binding var text: String
    var kind = Dictated.words
    var fixed: UUID?
    var onTap: () -> Void = {}
    @ObservedObject private var dictation = Dictation.shared
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scene
    @State private var own = UUID()
    @State private var wrote: String?

    private var id: UUID { fixed ?? own }
    private var mine: Bool { dictation.field == id }
    private var broken: Binding<Bool> { Binding { dictation.problem?.field == id } set: { if !$0 { dictation.problem = nil } } }

    var body: some View {
        Button(action: tap) {
            ZStack {
                if mine && dictation.phase != .listening { ProgressView().controlSize(.small) }
                else {
                    Image(systemName: mine ? "waveform" : "mic").font(.body.weight(.medium))
                        .symbolEffect(.variableColor.iterative, options: .repeating, isActive: mine)
                        .foregroundStyle(mine ? Theme.accent : Color.secondary)
                        .contentTransition(.symbolEffect(.replace))
                }
            }
            .frame(width: 28, height: 28)
            .contentShape(Rectangle().inset(by: -8))
        }
        .buttonStyle(.plain)
        .popover(isPresented: Binding { mine && dictation.phase == .downloading } set: { if !$0 && dictation.phase == .downloading { dictation.cancel(id) } }) {
            Text("Your iPhone is downloading Apple's dictation. This happens only once.")
                .font(.footnote).multilineTextAlignment(.center).padding(14).frame(width: 240).presentationCompactAdaptation(.popover)
        }
        .accessibilityLabel(mine ? "Stop dictation" : kind == .amount ? "Say the amount" : "Dictate")
        .onChange(of: text) { _, new in if mine && wrote != new { dictation.cancel(id) } }       // you're typing, or it was sent
        .onChange(of: scene) { _, s in if s == .background { dictation.cancel(id) } }
        .onDisappear { dictation.cancel(id) }
        .alert("Dictation", isPresented: broken, presenting: dictation.problem) { p in
            if p.settings { Button("Open Settings") { if let u = URL(string: UIApplication.openSettingsURLString) { openURL(u) } } }
            Button("OK", role: .cancel) {}
        } message: { Text($0.text) }
    }

    private func tap() {
        if !mine { onTap() }
        let before = text
        wrote = before
        dictation.toggle(id) { said, steps in
            guard let new = kind == .amount ? Spoken.amount(said, steps: steps) : Spoken.joined(kind == .search ? "" : before, said) else { return }
            wrote = new
            text = new
        }
    }
}

extension View {
    /// The microphone beside the big amount on the cash screens, which have their own number keys.
    func saysAmount(_ text: Binding<String>) -> some View {
        frame(maxWidth: .infinity).overlay(alignment: .bottomTrailing) { MicButton(text: text, kind: .amount).padding(4).glassEffect(.regular.interactive(), in: Circle()).padding(.bottom, 16) }
    }
}

/// The amount being typed, so the bar above the number keys can offer the microphone for it.
private struct TypedAmountKey: FocusedValueKey { typealias Value = Binding<String> }
extension FocusedValues {
    var typedAmount: Binding<String>? { get { self[TypedAmountKey.self] } set { self[TypedAmountKey.self] = newValue } }
}
#endif

import SwiftUI

extension View {
    /// A microphone at the end of the field. (iPhone only.)
    @ViewBuilder func dictates(_ text: Binding<String>, search: Bool = false) -> some View {
        #if os(iOS)
        HStack(spacing: 8) {
            self
            if search && !text.wrappedValue.isEmpty {        // a spoken search has no keyboard to delete it with
                Button { text.wrappedValue = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).contentShape(Rectangle().inset(by: -8)) }
                    .buttonStyle(.plain).accessibilityLabel("Clear search")
            }
            MicButton(text: text, kind: search ? .search : .words)
        }
        #else
        self
        #endif
    }

    /// A search bar with the microphone next to it.
    @ViewBuilder func spokenSearch(text: Binding<String>, prompt: String) -> some View {
        #if os(iOS)
        searchable(text: text, prompt: prompt).toolbar {
            DefaultToolbarItem(kind: .search, placement: .bottomBar)
            ToolbarItem(placement: .bottomBar) { MicButton(text: text, kind: .search) }
        }
        #else
        searchable(text: text, prompt: prompt)
        #endif
    }

    /// For amounts: the number keys have no microphone, so it sits next to Done above them.
    @ViewBuilder func dictatesAmount(_ text: Binding<String>) -> some View {
        #if os(iOS)
        focusedValue(\.typedAmount, text)
        #else
        self
        #endif
    }
}
