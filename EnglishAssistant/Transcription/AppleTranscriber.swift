@preconcurrency import AVFoundation
import Speech
import Synchronization

/// On-device transcription with SpeechAnalyzer. Free, private, and needs no API key.
final class AppleTranscriber: Transcriber {
    let events: AsyncThrowingStream<TranscriptEvent, Error>
    private let eventSink: AsyncThrowingStream<TranscriptEvent, Error>.Continuation

    private struct State {
        var format: AVAudioFormat?
        var input: AsyncStream<AnalyzerInput>.Continuation?
        var analyzer: SpeechAnalyzer?
        var resultsTask: Task<Void, Never>?
    }
    private let state = Mutex(State())

    init() {
        (events, eventSink) = AsyncThrowingStream.makeStream()
    }

    var audioFormat: AVAudioFormat {
        state.withLock { $0.format } ?? AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
    }

    func prepare(_ config: TranscriberConfig) async throws {
        let transcriber = try await Self.makeModule(for: config.language)
        let modules: [any SpeechModule] = [transcriber]
        try await Self.installAssets(for: modules, locale: transcriber.selectedLocales.first ?? config.language.locale)

        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: modules) else {
            throw TranscriberError.unsupportedLanguage(config.language)
        }
        let analyzer = SpeechAnalyzer(modules: modules, options: .init(priority: .userInitiated, modelRetention: .lingering))
        if !config.vocabulary.isEmpty {
            let context = AnalysisContext()
            context.contextualStrings[.general] = config.vocabulary
            try await analyzer.setContext(context)
        }
        try await analyzer.prepareToAnalyze(in: format)

        let (inputStream, inputContinuation) = AsyncStream.makeStream(of: AnalyzerInput.self)
        let sink = eventSink
        let resultsTask = Task {
            do {
                for try await result in transcriber.results {
                    sink.yield(Self.event(from: result))
                }
                sink.finish()
            } catch {
                sink.finish(throwing: error)
            }
        }
        state.withLock { s in
            s.format = format
            s.input = inputContinuation
            s.analyzer = analyzer
            s.resultsTask = resultsTask
        }
        try await analyzer.start(inputSequence: inputStream)
    }

    func append(_ buffer: AVAudioPCMBuffer, startTime: TimeInterval) {
        let start = CMTime(seconds: startTime, preferredTimescale: CMTimeScale(buffer.format.sampleRate))
        state.withLock { $0.input }?.yield(AnalyzerInput(buffer: buffer, bufferStartTime: start))
    }

    func stop() async {
        let (input, analyzer, task) = state.withLock { s in
            defer { s.input = nil; s.analyzer = nil; s.resultsTask = nil }
            return (s.input, s.analyzer, s.resultsTask)
        }
        input?.finish()
        await analyzer?.cancelAndFinishNow()
        task?.cancel()
        eventSink.finish()
    }

    // MARK: Assets

    /// Downloads speech models ahead of time so switching to Russian mid-session is instant.
    static func preloadAssets(for languages: [TranscriptionLanguage]) async throws {
        for language in languages {
            let module = try await makeModule(for: language)
            try await installAssets(for: [module], locale: module.selectedLocales.first ?? language.locale)
        }
    }

    private static func makeModule(for language: TranscriptionLanguage) async throws -> SpeechTranscriber {
        guard SpeechTranscriber.isAvailable,
              let locale = await SpeechTranscriber.supportedLocale(equivalentTo: language.locale)
        else { throw TranscriberError.unsupportedLanguage(language) }
        return SpeechTranscriber(
            locale: locale,
            transcriptionOptions: [],
            reportingOptions: [.volatileResults, .fastResults],
            attributeOptions: [.audioTimeRange, .transcriptionConfidence]
        )
    }

    private static func installAssets(for modules: [any SpeechModule], locale: Locale) async throws {
        let reserved = await AssetInventory.reservedLocales
        if !reserved.contains(where: { $0.identifier(.bcp47) == locale.identifier(.bcp47) }) {
            try await AssetInventory.reserve(locale: locale)
        }
        if await AssetInventory.status(forModules: modules) < .installed,
           let request = try await AssetInventory.assetInstallationRequest(supporting: modules) {
            try await request.downloadAndInstall()
        }
    }

    // MARK: Results → words

    static func event(from result: SpeechTranscriber.Result) -> TranscriptEvent {
        var words: [TranscriptWord] = []
        var current: TranscriptWord?

        func closeWord() {
            if let word = current, !word.text.isEmpty { words.append(word) }
            current = nil
        }

        for run in result.text.runs {
            let text = String(result.text[run.range].characters)
            let range = run.audioTimeRange
            let start = range.map { $0.start.seconds }
            let end = range.map { $0.end.seconds }
            let confidence = run.transcriptionConfidence

            // A run can hold several words, or part of one; split on whitespace and merge fragments.
            var piece = ""
            for character in text {
                if character.isWhitespace {
                    if !piece.isEmpty { current = merged(current, piece, start, end, confidence); piece = "" }
                    closeWord()
                } else {
                    piece.append(character)
                }
            }
            if !piece.isEmpty { current = merged(current, piece, start, end, confidence) }
        }
        closeWord()
        return TranscriptEvent(words: words, isFinal: result.isFinal)
    }

    private static func merged(
        _ word: TranscriptWord?, _ piece: String, _ start: Double?, _ end: Double?, _ confidence: Double?
    ) -> TranscriptWord {
        guard var word else { return TranscriptWord(text: piece, start: start, end: end, confidence: confidence) }
        word.text += piece
        word.end = end ?? word.end
        if let confidence { word.confidence = min(word.confidence ?? confidence, confidence) }
        return word
    }
}

enum TranscriberError: LocalizedError {
    case unsupportedLanguage(TranscriptionLanguage)
    case server(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedLanguage(let language):
            "On-device speech recognition doesn't support \(language.locale.localizedString(forIdentifier: language.rawValue) ?? language.rawValue) on this iPhone."
        case .server(let message):
            "Transcription error: \(message)"
        }
    }
}
