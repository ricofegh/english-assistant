import Foundation

enum HelpLanguage: String, Equatable, Sendable {
    case russian, english

    var transcription: TranscriptionLanguage { self == .russian ? .russian : .english }
}

/// Pure logic for one listening session: turns transcript events and time into actions.
/// It never touches audio or the network, so it's fully unit-testable.
struct SessionStateMachine: Sendable {
    enum Mode: Equatable, Sendable {
        case english
        case help(HelpLanguage)
    }

    enum Action: Equatable, Sendable {
        /// A complete English sentence to analyze.
        case analyze(String)
        /// Restart the transcriber in `language`, replaying audio from `replayFrom` (session seconds) if known.
        case restartTranscriber(TranscriptionLanguage, replayFrom: TimeInterval?)
        case helpStarted(HelpLanguage)
        case submitHelp(HelpLanguage, request: String)
        /// Help mode ended without a request.
        case helpCancelled
    }

    struct Config: Sendable {
        var russianTrigger = "help in russian"
        var englishTrigger = "help in english"
        var endPhrases = ["готово", "done"]
        var sentencePause: TimeInterval = 0.8
        var helpSilence: TimeInterval = 2.0
        /// Leave help mode if nothing is said for this long after the trigger.
        var helpIdleTimeout: TimeInterval = 10

        init() {}

        init(_ settings: AppSettings) {
            russianTrigger = settings.russianTrigger
            englishTrigger = settings.englishTrigger
            endPhrases = settings.endPhrases
            sentencePause = settings.sentencePause
            helpSilence = settings.helpSilence
        }
    }

    private(set) var mode: Mode = .english
    /// What the transcriber is hearing right now but hasn't finalized.
    private(set) var partialText = ""
    /// Finalized text not yet sent anywhere: an unfinished English sentence, or the help request so far.
    private(set) var pendingText = ""

    var config: Config
    private let detector = TriggerDetector()
    private var lastActivity: TimeInterval = 0
    private var helpStartedAt: TimeInterval = 0

    init(config: Config = Config()) {
        self.config = config
    }

    // MARK: Inputs

    mutating func receive(_ event: TranscriptEvent, at now: TimeInterval) -> [Action] {
        lastActivity = now
        switch mode {
        case .english: return receiveEnglish(event, now: now)
        case .help(let language): return receiveHelp(event, language: language)
        }
    }

    mutating func tick(at now: TimeInterval) -> [Action] {
        let quiet = now - lastActivity
        switch mode {
        case .english:
            guard quiet >= config.sentencePause, partialText.isEmpty else { return [] }
            return flushEnglish()
        case .help(let language):
            let request = join(pendingText, partialText)
            if request.isEmpty {
                return now - helpStartedAt >= config.helpIdleTimeout ? cancelHelp() : []
            }
            return quiet >= config.helpSilence ? finishHelp(language, request: request) : []
        }
    }

    /// The on-screen Done button.
    mutating func finishHelpNow() -> [Action] {
        guard case .help(let language) = mode else { return [] }
        let request = join(pendingText, partialText)
        return request.isEmpty ? cancelHelp() : finishHelp(language, request: request)
    }

    // MARK: English mode

    private mutating func receiveEnglish(_ event: TranscriptEvent, now: TimeInterval) -> [Action] {
        let tokens = event.words.map(\.text)
        if let (language, match) = findTrigger(in: tokens) {
            var actions: [Action] = []
            let before = tokens[..<match.firstWord].joined(separator: " ")
            if let sentence = nonEmpty(join(pendingText, before)) {
                actions.append(.analyze(sentence))
            }
            // Words after the trigger are re-transcribed from the replayed audio in the right language.
            let replayFrom = event.words[match.endWord - 1].end
            mode = .help(language)
            pendingText = ""
            partialText = ""
            helpStartedAt = now
            actions.append(.helpStarted(language))
            actions.append(.restartTranscriber(language.transcription, replayFrom: replayFrom))
            return actions
        }

        guard event.isFinal else {
            partialText = event.text
            return []
        }
        partialText = ""
        let (sentences, rest) = Self.splitSentences(join(pendingText, event.text))
        pendingText = rest
        return sentences.map(Action.analyze)
    }

    private mutating func flushEnglish() -> [Action] {
        guard let sentence = nonEmpty(pendingText) else { return [] }
        pendingText = ""
        return [.analyze(sentence)]
    }

    private func findTrigger(in tokens: [String]) -> (HelpLanguage, TriggerDetector.Match)? {
        let candidates: [(HelpLanguage, TriggerDetector.Match)] = [
            detector.find(config.russianTrigger, in: tokens).map { (.russian, $0) },
            detector.find(config.englishTrigger, in: tokens).map { (.english, $0) },
        ].compactMap { $0 }
        return candidates.max { $0.1.score < $1.1.score }
    }

    // MARK: Help mode

    private mutating func receiveHelp(_ event: TranscriptEvent, language: HelpLanguage) -> [Action] {
        var tokens = event.words.map(\.text)
        // If replay started a little early, the trigger itself may be heard again. Drop it.
        if pendingText.isEmpty, let trigger = findTrigger(in: tokens), trigger.1.firstWord == 0 {
            tokens.removeFirst(trigger.1.endWord)
        }

        for phrase in config.endPhrases {
            if let match = detector.endsWith(phrase, words: tokens) {
                let request = join(pendingText, tokens[..<match.firstWord].joined(separator: " "))
                return request.isEmpty ? cancelHelp() : finishHelp(language, request: request)
            }
        }

        let text = tokens.joined(separator: " ")
        if event.isFinal {
            pendingText = join(pendingText, text)
            partialText = ""
        } else {
            partialText = text
        }
        return []
    }

    private mutating func finishHelp(_ language: HelpLanguage, request: String) -> [Action] {
        resetToEnglish()
        return [.submitHelp(language, request: request), .restartTranscriber(.english, replayFrom: nil)]
    }

    private mutating func cancelHelp() -> [Action] {
        resetToEnglish()
        return [.helpCancelled, .restartTranscriber(.english, replayFrom: nil)]
    }

    private mutating func resetToEnglish() {
        mode = .english
        pendingText = ""
        partialText = ""
    }

    // MARK: Text helpers

    /// Splits off complete sentences (ending in . ! ?). The unfinished tail is returned separately.
    static func splitSentences(_ text: String) -> (sentences: [String], rest: String) {
        var sentences: [String] = []
        var current = ""
        for character in text {
            current.append(character)
            if ".!?".contains(character) {
                let trimmed = current.trimmingCharacters(in: .whitespaces)
                if trimmed.count > 1 { sentences.append(trimmed) }
                current = ""
            }
        }
        return (sentences, current.trimmingCharacters(in: .whitespaces))
    }

    private func join(_ a: String, _ b: String) -> String {
        [a, b].map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    private func nonEmpty(_ s: String) -> String? {
        let trimmed = s.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }
}
