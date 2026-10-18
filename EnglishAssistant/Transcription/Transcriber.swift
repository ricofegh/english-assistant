import AVFoundation
import Foundation

/// One recognized word. Times are seconds since the listening session started.
struct TranscriptWord: Equatable, Sendable {
    var text: String
    var start: TimeInterval?
    var end: TimeInterval?
    /// 0...1, when the engine reports it.
    var confidence: Double?
}

struct TranscriptEvent: Equatable, Sendable {
    var words: [TranscriptWord]
    /// Final results won't change. Partial (volatile) ones are replaced by the next event.
    var isFinal: Bool

    var text: String { words.map(\.text).joined(separator: " ") }

    init(words: [TranscriptWord], isFinal: Bool) {
        self.words = words
        self.isFinal = isFinal
    }

    /// Convenience for tests and engines without word timing.
    init(text: String, isFinal: Bool) {
        self.init(
            words: text.split(whereSeparator: \.isWhitespace).map { TranscriptWord(text: String($0)) },
            isFinal: isFinal
        )
    }
}

enum TranscriptionLanguage: String, Sendable {
    case english = "en-US"
    case russian = "ru-RU"
    var locale: Locale { Locale(identifier: rawValue) }
}

struct TranscriberConfig: Sendable {
    var language: TranscriptionLanguage
    var vocabulary: [String]
}

/// A speech-to-text engine. The session feeds it audio and reads events.
/// Engines are restarted (not reconfigured) when the language changes.
protocol Transcriber: AnyObject, Sendable {
    /// Format the engine wants its buffers in. Available after `prepare`.
    var audioFormat: AVAudioFormat { get }
    var events: AsyncThrowingStream<TranscriptEvent, Error> { get }

    func prepare(_ config: TranscriberConfig) async throws
    /// Feed a buffer in `audioFormat`. `startTime` is seconds since session start.
    func append(_ buffer: AVAudioPCMBuffer, startTime: TimeInterval)
    /// Stop immediately and drop pending results.
    func stop() async
}
