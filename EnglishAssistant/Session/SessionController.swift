import AVFoundation
import Observation
import UIKit

/// One analyzed sentence on the live screen.
struct FeedEntry: Identifiable, Sendable {
    enum Status: Sendable {
        case checking
        case done(SentenceAnalysis)
        case failed(String)
    }

    let id = UUID()
    var sentence: String
    var status: Status
    /// Words the recognizer was unsure about, by its own confidence.
    var unclearWords: [String] = []
}

enum HelpCard: Sendable {
    case listening(HelpLanguage)
    case thinking(HelpLanguage, request: String)
    case result(request: String, HelpResponse)
    case failed(String)
}

/// Runs a listening session: microphone → transcriber → state machine → models → screen.
@MainActor
@Observable
final class SessionController {
    enum Phase: Equatable {
        case idle
        case starting(String)
        case listening
    }

    private(set) var phase = Phase.idle
    private(set) var mode = SessionStateMachine.Mode.english
    /// The words being heard right now.
    private(set) var liveText = ""
    private(set) var feed: [FeedEntry] = []
    private(set) var helpCard: HelpCard?
    private(set) var errorMessage: String?
    private(set) var sessionCost: Double = 0
    /// Average recognizer confidence over recent words, 0...1. Nil until there's data.
    private(set) var clarity: Double?
    private(set) var inputLevel: Float = 0

    /// Set when a Gateway call needs a key that isn't saved (or was rejected). The UI shows the key sheet.
    var needsAPIKey = false

    private let settingsStore: SettingsStore
    private let catalog: ModelCatalog
    private let audio = AudioPipeline()
    private var machine = SessionStateMachine()
    private var transcriber: (any Transcriber)?
    /// Increments on every transcriber swap so late events from the old one are ignored.
    private var generation = 0
    private var tasks: [Task<Void, Never>] = []
    private var startedAt = ContinuousClock.now
    private var recentConfidences: [Double] = []
    private var unclearSinceLastSentence: [String] = []
    private var sentencesSinceHelp = 0
    /// Transcriber failures since the last recognized speech. Stops endless reconnects on a hard error.
    private var failuresInARow = 0

    init(settings: SettingsStore, catalog: ModelCatalog) {
        self.settingsStore = settings
        self.catalog = catalog
    }

    private var settings: AppSettings { settingsStore.settings }

    private var coach: CoachService {
        let key = settingsStore.secret(.gatewayAPIKey)
        return CoachService(client: GatewayClient(apiKey: { key }))
    }

    private var now: TimeInterval {
        let elapsed = ContinuousClock.now - startedAt
        return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
    }

    // MARK: Start / stop

    func start() async {
        guard phase == .idle else { return }
        errorMessage = nil
        failuresInARow = 0
        // Every session uses the Gateway for analysis, so ask for the key up front.
        guard settingsStore.hasGatewayKey else {
            needsAPIKey = true
            return
        }
        phase = .starting("Checking microphone access…")
        guard await AVAudioApplication.requestRecordPermission() else {
            fail(AudioError.permissionDenied)
            return
        }

        do {
            if settings.isOnDeviceTranscription {
                phase = .starting("Preparing speech models…")
                try await AppleTranscriber.preloadAssets(for: [.english, .russian])
            }
            machine = SessionStateMachine(config: .init(settings))
            mode = machine.mode
            feed = []
            helpCard = nil
            sessionCost = 0
            clarity = nil
            recentConfidences = []
            startedAt = .now

            try audio.start()
            try await switchTranscriber(to: .english, replayFrom: nil)
            phase = .listening
            UIApplication.shared.isIdleTimerDisabled = true
            startTicker()
        } catch {
            await stop()
            fail(error)
        }
    }

    func stop() async {
        tasks.forEach { $0.cancel() }
        tasks = []
        generation += 1
        audio.detach()
        await transcriber?.stop()
        transcriber = nil
        audio.stop()
        phase = .idle
        liveText = ""
        UIApplication.shared.isIdleTimerDisabled = false
    }

    /// The Done button on the help card while it's listening.
    func finishHelpRequest() {
        perform(machine.finishHelpNow())
    }

    func dismissHelpCard() {
        helpCard = nil
    }

    // MARK: Transcriber

    private func makeTranscriber() throws -> any Transcriber {
        if settings.isOnDeviceTranscription { return AppleTranscriber() }
        guard let key = settingsStore.secret(.gatewayAPIKey) else { throw GatewayError.missingKey }
        return GatewayStreamTranscriber(modelID: settings.transcriptionEngine, apiKey: key)
    }

    private func switchTranscriber(to language: TranscriptionLanguage, replayFrom: TimeInterval?) async throws {
        generation += 1
        let myGeneration = generation
        audio.detach()
        let old = transcriber
        transcriber = nil
        Task { await old?.stop() }

        let next = try makeTranscriber()
        try await next.prepare(TranscriberConfig(language: language, vocabulary: settings.vocabulary))
        // Another switch may have started while this one was preparing.
        guard myGeneration == generation else {
            await next.stop()
            return
        }
        transcriber = next
        // Audio kept flowing into the ring buffer while the new engine loaded; replay covers that gap.
        audio.attach(next, replayFrom: replayFrom ?? audio.currentTime)
        listen(to: next, generation: myGeneration)
    }

    private func listen(to transcriber: any Transcriber, generation myGeneration: Int) {
        tasks.append(Task { [weak self] in
            do {
                for try await event in transcriber.events {
                    guard let self, self.generation == myGeneration else { return }
                    if self.failuresInARow > 0 {
                        // Reconnected and hearing speech again, so the old error no longer applies.
                        self.failuresInARow = 0
                        self.errorMessage = nil
                    }
                    self.handle(event)
                }
            } catch {
                guard let self, self.generation == myGeneration, self.phase == .listening else { return }
                // Cloud sessions time out (Gemini: 10 min). Reconnect in the same language and replay the last second,
                // but give up if it keeps failing before anything is recognized.
                self.failuresInARow += 1
                guard self.failuresInARow < 3 else {
                    await self.stop()
                    self.errorMessage = "Transcription stopped after repeated errors. \(error.localizedDescription)"
                    return
                }
                self.errorMessage = error.localizedDescription
                try? await Task.sleep(for: .seconds(1))
                guard self.generation == myGeneration, self.phase == .listening else { return }
                var language = TranscriptionLanguage.english
                if case .help(let helpLanguage) = self.machine.mode { language = helpLanguage.transcription }
                try? await self.switchTranscriber(to: language, replayFrom: max(0, self.audio.currentTime - 1))
            }
        })
    }

    private func startTicker() {
        tasks.append(Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                guard let self else { return }
                self.inputLevel = self.audio.level
                self.perform(self.machine.tick(at: self.now))
            }
        })
    }

    // MARK: Events → actions

    private func handle(_ event: TranscriptEvent) {
        if event.isFinal, mode == .english { trackClarity(event.words) }
        perform(machine.receive(event, at: now))
        mode = machine.mode
        liveText = [machine.pendingText, machine.partialText].filter { !$0.isEmpty }.joined(separator: " ")
    }

    private func perform(_ actions: [SessionStateMachine.Action]) {
        for action in actions {
            switch action {
            case .analyze(let sentence):
                analyze(sentence)
            case .helpStarted(let language):
                helpCard = .listening(language)
            case .restartTranscriber(let language, let replayFrom):
                // Entering help: if the engine gave no word timing, replay a little to catch the first words.
                let from = replayFrom ?? (machine.mode == .english ? nil : max(0, audio.currentTime - 0.5))
                Task {
                    do { try await switchTranscriber(to: language, replayFrom: from) }
                    catch { fail(error) }
                }
            case .submitHelp(let language, let request):
                askForHelp(request, language: language)
            case .helpCancelled:
                helpCard = nil
            }
        }
        mode = machine.mode
        liveText = [machine.pendingText, machine.partialText].filter { !$0.isEmpty }.joined(separator: " ")
    }

    private func analyze(_ sentence: String) {
        let entry = FeedEntry(sentence: sentence, status: .checking, unclearWords: unclearSinceLastSentence)
        unclearSinceLastSentence = []
        let context = feed.suffix(3).map(\.sentence)
        feed.append(entry)
        if feed.count > 50 { feed.removeFirst(feed.count - 50) }

        // Reading a suggested phrasing out loud shouldn't hide it, so the card stays for two more sentences.
        if case .result = helpCard {
            sentencesSinceHelp += 1
            if sentencesSinceHelp > 2 { helpCard = nil }
        }

        let settings = self.settings
        let coach = self.coach
        Task {
            let status: FeedEntry.Status
            do {
                let reply = try await coach.analyze(sentence: sentence, context: context, settings: settings)
                addCost(reply.usage, model: reply.model)
                status = .done(reply.value)
            } catch {
                handleGatewayError(error)
                status = .failed(error.localizedDescription)
            }
            if let index = feed.firstIndex(where: { $0.id == entry.id }) {
                feed[index].status = status
            }
        }
    }

    private func askForHelp(_ request: String, language: HelpLanguage) {
        helpCard = .thinking(language, request: request)
        sentencesSinceHelp = 0
        let context = feed.suffix(3).map(\.sentence)
        let settings = self.settings
        let coach = self.coach
        Task {
            do {
                let reply = try await coach.help(request: request, language: language, context: context, settings: settings)
                addCost(reply.usage, model: reply.model)
                helpCard = .result(request: request, reply.value)
            } catch {
                handleGatewayError(error)
                helpCard = .failed(error.localizedDescription)
            }
        }
    }

    // MARK: Helpers

    private func trackClarity(_ words: [TranscriptWord]) {
        guard settings.pronunciation == .confidence else { return }
        for word in words {
            guard let confidence = word.confidence else { continue }
            recentConfidences.append(confidence)
            if confidence < 0.5 { unclearSinceLastSentence.append(word.text) }
        }
        recentConfidences = Array(recentConfidences.suffix(40))
        if !recentConfidences.isEmpty {
            clarity = recentConfidences.reduce(0, +) / Double(recentConfidences.count)
        }
    }

    private func addCost(_ usage: TokenUsage?, model: String) {
        guard let usage, let cost = catalog.price(for: usage, model: model) else { return }
        sessionCost += cost
    }

    private func handleGatewayError(_ error: Error) {
        if let error = error as? GatewayError, error == .invalidKey || error == .missingKey {
            needsAPIKey = true
        }
    }

    private func fail(_ error: Error) {
        phase = .idle
        if let error = error as? GatewayError, error == .missingKey || error == .invalidKey {
            needsAPIKey = true
        }
        errorMessage = error.localizedDescription
    }

    #if DEBUG
    /// Fills the screen with sample feedback, for checking the layout. Launch with `-demo` or `-demoHelp`.
    func loadDemo(help: Bool) {
        phase = .listening
        clarity = 0.72
        sessionCost = 0.0031
        liveText = "and that's why I started this channel"
        feed = [
            FeedEntry(sentence: "Today I want to tell you about my trip.", status: .done(SentenceAnalysis(ok: true, items: [], betterVersion: ""))),
            FeedEntry(sentence: "It was very interesting for me.", status: .done(SentenceAnalysis(ok: false, items: [
                FeedbackItem(kind: .wording, original: "very interesting for me", suggestion: "fascinating", why: "One strong word sounds more natural", severity: .low),
            ], betterVersion: ""))),
            FeedEntry(sentence: "I am agree that the mountains was beautiful.", status: .done(SentenceAnalysis(ok: false, items: [
                FeedbackItem(kind: .grammar, original: "I am agree", suggestion: "I agree", why: "‘Agree’ is a verb, so no ‘am’", severity: .medium),
                FeedbackItem(kind: .grammar, original: "mountains was", suggestion: "mountains were", why: "Plural subject takes ‘were’", severity: .medium),
            ], betterVersion: "I'd agree the mountains were beautiful."))),
            FeedEntry(sentence: "We stayed in a small hostel near the lake", status: .checking),
        ]
        if help {
            mode = .help(.russian)
            helpCard = .result(request: "как сказать что я был впечатлён но устал", HelpResponse(phrasings: [
                HelpPhrasing(text: "I was blown away, but honestly, exhausted.", tone: .casual),
                HelpPhrasing(text: "It was impressive, though it wore me out.", tone: .neutral),
                HelpPhrasing(text: "I was deeply impressed, if somewhat tired.", tone: .formal),
            ], note: "‘Wore me out’ is a natural way to say ‘tired me’."))
        }
    }
    #endif
}
