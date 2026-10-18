import Foundation

/// Finds a spoken command like "help in russian" inside a transcript, tolerating
/// typical mishearings ("help and russian", "help in rush in").
struct TriggerDetector: Sendable {
    struct Match: Equatable, Sendable {
        /// Index of the first word that belongs to the trigger.
        var firstWord: Int
        /// Index one past the last trigger word.
        var endWord: Int
        var score: Double
    }

    var threshold = 0.8

    func find(_ phrase: String, in words: [String]) -> Match? {
        let target = Self.squash(phrase)
        let phraseCount = phrase.split(whereSeparator: \.isWhitespace).count
        guard !target.isEmpty, phraseCount > 0 else { return nil }

        let normalized = words.map(Self.squash)
        var best: Match?
        // Mishearings can split or merge words, so try windows a bit shorter and longer than the phrase.
        for length in max(1, phraseCount - 1)...(phraseCount + 2) {
            guard length <= normalized.count else { break }
            for start in 0...(normalized.count - length) {
                let candidate = normalized[start..<(start + length)].joined()
                guard !candidate.isEmpty else { continue }
                let score = Self.similarity(candidate, target)
                if score >= threshold, score > (best?.score ?? 0) {
                    best = Match(firstWord: start, endWord: start + length, score: score)
                }
            }
        }
        return best
    }

    /// True when the transcript ends with `phrase`, e.g. an end phrase like "done".
    func endsWith(_ phrase: String, words: [String]) -> Match? {
        guard let match = find(phrase, in: Array(words.suffix(phrase.split(separator: " ").count + 2))) else {
            return nil
        }
        let offset = max(0, words.count - (phrase.split(separator: " ").count + 2))
        let shifted = Match(firstWord: match.firstWord + offset, endWord: match.endWord + offset, score: match.score)
        return shifted.endWord == words.count ? shifted : nil
    }

    /// Lowercase letters and digits only, so punctuation and spacing don't matter.
    static func squash(_ text: String) -> String {
        String(text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    static func similarity(_ a: String, _ b: String) -> Double {
        let longest = max(a.count, b.count)
        guard longest > 0 else { return 1 }
        return 1 - Double(levenshtein(Array(a), Array(b))) / Double(longest)
    }

    static func levenshtein(_ a: [Character], _ b: [Character]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var previous = Array(0...b.count)
        var current = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            current[0] = i
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
            }
            swap(&previous, &current)
        }
        return previous[b.count]
    }
}
