import Foundation

/// Turns a cloud model's stream parts into partial and final transcript events.
///
/// Providers differ: Gemini Live sends growing `transcript-partial`s, then the finished segment as one
/// `transcript-delta`, and `transcript-final` only when the audio stream is closed. OpenAI-style models
/// send small deltas. So a segment counts as final when the provider says so, when a delta follows
/// partials, or when its text stops changing for `stableAfter` seconds.
struct SegmentAssembler: Sendable {
    var stableAfter: TimeInterval = 1.6

    private var segmentID: String?
    private var text = ""
    /// How many letters/digits of the current segment were already emitted as final.
    private var committedChars = 0
    private var sawPartial = false
    private var lastChange: TimeInterval = 0

    mutating func partial(id: String?, text newText: String, at now: TimeInterval) -> [TranscriptEvent] {
        var events = startSegmentIfNeeded(id, at: now)
        sawPartial = true
        if newText != text { lastChange = now }
        text = newText
        events += partialEvent()
        return events
    }

    mutating func delta(id: String?, delta: String, at now: TimeInterval) -> [TranscriptEvent] {
        var events = startSegmentIfNeeded(id, at: now)
        lastChange = now
        if sawPartial {
            // After partials, a delta carries the finished segment.
            text = delta
            events += commit()
        } else {
            text += delta
            events += partialEvent()
        }
        return events
    }

    mutating func final(id: String?, text finalText: String, at now: TimeInterval) -> [TranscriptEvent] {
        var events = startSegmentIfNeeded(id, at: now)
        text = finalText
        events += commit()
        reset()
        return events
    }

    mutating func tick(at now: TimeInterval) -> [TranscriptEvent] {
        guard !remainder.isEmpty, now - lastChange >= stableAfter else { return [] }
        return commit()
    }

    // MARK: Private

    private mutating func startSegmentIfNeeded(_ id: String?, at now: TimeInterval) -> [TranscriptEvent] {
        guard let id, id != segmentID else { return [] }
        let events = segmentID == nil ? [] : commit()
        reset()
        segmentID = id
        lastChange = now
        return events
    }

    private mutating func reset() {
        segmentID = nil
        text = ""
        committedChars = 0
        sawPartial = false
    }

    private var words: [Substring] { text.split(whereSeparator: \.isWhitespace) }

    /// Words not yet emitted as final. Aligned by letters rather than words, because providers
    /// re-punctuate and re-split words between updates ("tell you" → "tellyou").
    private var remainder: String {
        var consumed = 0
        var rest: [Substring] = []
        for word in words {
            if consumed < committedChars {
                consumed += Self.letterCount(word)
            } else {
                rest.append(word)
            }
        }
        return rest.joined(separator: " ")
    }

    private static func letterCount(_ text: some StringProtocol) -> Int {
        text.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.count
    }

    private func partialEvent() -> [TranscriptEvent] {
        let rest = remainder
        return rest.isEmpty ? [] : [TranscriptEvent(text: rest, isFinal: false)]
    }

    private mutating func commit() -> [TranscriptEvent] {
        let rest = remainder
        committedChars = max(committedChars, Self.letterCount(text))
        return rest.isEmpty ? [] : [TranscriptEvent(text: rest, isFinal: true)]
    }
}
