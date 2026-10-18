import Foundation

enum FeedbackKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case grammar
    case wordChoice = "word_choice"
    case wording
    case filler
    case likelyMisheard = "likely_misheard"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .grammar: "Grammar"
        case .wordChoice: "Word choice"
        case .wording: "Better wording"
        case .filler: "Filler words"
        case .likelyMisheard: "Unclear words"
        }
    }
}

enum Strictness: String, Codable, CaseIterable, Sendable, Identifiable {
    case relaxed, balanced, strict
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

enum EnglishVariant: String, Codable, CaseIterable, Sendable, Identifiable {
    case american, british
    var id: String { rawValue }
    var title: String { self == .american ? "American" : "British" }
}

enum PronunciationMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case off, confidence
    var id: String { rawValue }
    var title: String { self == .off ? "Off" : "Based on recognition confidence" }
}

struct DictionaryTerm: Codable, Hashable, Sendable, Identifiable {
    var id = UUID()
    var term: String
    /// How the transcriber tends to mishear it, e.g. "mill ota". Helps the analysis model map it back.
    var soundsLike: String = ""
}

/// All user preferences. Persisted as one JSON blob so adding a field never needs a migration.
struct AppSettings: Codable, Equatable, Sendable {
    static let onDeviceEngineID = "apple/on-device"

    var transcriptionEngine = AppSettings.onDeviceEngineID
    var analysisModel = "anthropic/claude-haiku-5.5"
    var helpModel = "anthropic/claude-sonnet-5.5"
    var fallbackModel = "openai/gpt-6-luna"

    var dictionary: [DictionaryTerm] = []

    var russianTrigger = "help in russian"
    var englishTrigger = "help in english"
    var endPhrases = ["готово", "done"]
    /// Pause that ends a sentence in normal mode.
    var sentencePause: Double = 0.8
    /// Pause that ends a help request.
    var helpSilence: Double = 2.0

    var feedbackKinds = Set(FeedbackKind.allCases)
    var strictness = Strictness.balanced
    var englishVariant = EnglishVariant.american
    var pronunciation = PronunciationMode.confidence

    init() {}

    // Decode field by field with defaults, so older saved blobs keep working when fields are added.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings()
        transcriptionEngine = try c.decodeIfPresent(String.self, forKey: .transcriptionEngine) ?? d.transcriptionEngine
        analysisModel = try c.decodeIfPresent(String.self, forKey: .analysisModel) ?? d.analysisModel
        helpModel = try c.decodeIfPresent(String.self, forKey: .helpModel) ?? d.helpModel
        fallbackModel = try c.decodeIfPresent(String.self, forKey: .fallbackModel) ?? d.fallbackModel
        dictionary = try c.decodeIfPresent([DictionaryTerm].self, forKey: .dictionary) ?? d.dictionary
        russianTrigger = try c.decodeIfPresent(String.self, forKey: .russianTrigger) ?? d.russianTrigger
        englishTrigger = try c.decodeIfPresent(String.self, forKey: .englishTrigger) ?? d.englishTrigger
        endPhrases = try c.decodeIfPresent([String].self, forKey: .endPhrases) ?? d.endPhrases
        sentencePause = try c.decodeIfPresent(Double.self, forKey: .sentencePause) ?? d.sentencePause
        helpSilence = try c.decodeIfPresent(Double.self, forKey: .helpSilence) ?? d.helpSilence
        feedbackKinds = try c.decodeIfPresent(Set<FeedbackKind>.self, forKey: .feedbackKinds) ?? d.feedbackKinds
        strictness = try c.decodeIfPresent(Strictness.self, forKey: .strictness) ?? d.strictness
        englishVariant = try c.decodeIfPresent(EnglishVariant.self, forKey: .englishVariant) ?? d.englishVariant
        pronunciation = try c.decodeIfPresent(PronunciationMode.self, forKey: .pronunciation) ?? d.pronunciation
    }

    var isOnDeviceTranscription: Bool { transcriptionEngine == Self.onDeviceEngineID }
    var vocabulary: [String] { dictionary.map(\.term).filter { !$0.isEmpty } }
}
