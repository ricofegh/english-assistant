import Testing
@testable import EnglishAssistant

struct SegmentAssemblerTests {
    private func finals(_ events: [TranscriptEvent]) -> [String] { events.filter(\.isFinal).map(\.text) }

    /// The sequence Gemini Live actually sent: growing partials, then the whole segment as a delta,
    /// then (only at stream end) a final with the same text.
    @Test func geminiDeltaAfterPartialsFinalizesOnce() {
        var assembler = SegmentAssembler()
        var events: [TranscriptEvent] = []
        events += assembler.partial(id: "google-segment-0", text: "Hello everyone.", at: 1)
        events += assembler.partial(id: "google-segment-0", text: "Hello everyone. Today I want", at: 2)
        #expect(events.last == TranscriptEvent(text: "Hello everyone. Today I want", isFinal: false))
        events += assembler.delta(id: "google-segment-0", delta: "Hello everyone, today I want to tell you.", at: 3)
        events += assembler.final(id: "google-segment-0", text: "Hello everyone, today I want to tell you.", at: 9)
        #expect(finals(events) == ["Hello everyone, today I want to tell you."])
    }

    @Test func stableTextBecomesFinal() {
        var assembler = SegmentAssembler()
        _ = assembler.partial(id: "s0", text: "so this is my channel", at: 1)
        #expect(assembler.tick(at: 1.5).isEmpty)
        #expect(finals(assembler.tick(at: 2.7)) == ["so this is my channel"])
        #expect(assembler.tick(at: 3).isEmpty)
        // The segment keeps growing after a pause: only the new words are final next time.
        _ = assembler.partial(id: "s0", text: "so this is my channel and welcome", at: 4)
        #expect(finals(assembler.tick(at: 5.7)) == ["and welcome"])
        #expect(finals(assembler.final(id: "s0", text: "So this is my channel, and welcome.", at: 9)).isEmpty)
    }

    /// Seen live: Gemini merged "tell you" into "tellyou" between updates, which used to repeat a word.
    @Test func rewrittenEarlierWordsDontDuplicate() {
        var assembler = SegmentAssembler()
        _ = assembler.partial(id: "s0", text: "Today I want to tell you about the mountains", at: 1)
        #expect(finals(assembler.tick(at: 3)) == ["Today I want to tell you about the mountains"])
        _ = assembler.partial(id: "s0", text: "Today I want to tellyou about the mountains was very beautiful.", at: 4)
        #expect(finals(assembler.tick(at: 6)) == ["was very beautiful."])
    }

    @Test func newSegmentCommitsThePreviousOne() {
        var assembler = SegmentAssembler()
        _ = assembler.partial(id: "s0", text: "first part", at: 1)
        let events = assembler.partial(id: "s1", text: "second", at: 1.3)
        #expect(events == [TranscriptEvent(text: "first part", isFinal: true), TranscriptEvent(text: "second", isFinal: false)])
    }

    @Test func incrementalDeltasAccumulate() {
        var assembler = SegmentAssembler()
        _ = assembler.delta(id: "i1", delta: "Hello ", at: 1)
        let events = assembler.delta(id: "i1", delta: "world", at: 1.1)
        #expect(events == [TranscriptEvent(text: "Hello world", isFinal: false)])
        #expect(finals(assembler.final(id: "i1", text: "Hello world.", at: 2)) == ["Hello world."])
    }
}
