import Testing
@testable import EnglishAssistant

struct SessionStateMachineTests {
    private func words(_ text: String, endingAt end: Double = 1) -> TranscriptEvent {
        var event = TranscriptEvent(text: text, isFinal: true)
        for i in event.words.indices { event.words[i].end = end - Double(event.words.count - 1 - i) * 0.3 }
        return event
    }

    @Test func emitsCompleteSentencesImmediately() {
        var machine = SessionStateMachine()
        let actions = machine.receive(TranscriptEvent(text: "I am agree with you. And then", isFinal: true), at: 1)
        #expect(actions == [.analyze("I am agree with you.")])
        #expect(machine.pendingText == "And then")
    }

    @Test func flushesUnfinishedSentenceAfterPause() {
        var machine = SessionStateMachine()
        _ = machine.receive(TranscriptEvent(text: "so this is my channel", isFinal: true), at: 1)
        #expect(machine.tick(at: 1.5) == [])
        #expect(machine.tick(at: 2.0) == [.analyze("so this is my channel")])
        #expect(machine.tick(at: 3.0) == [])
    }

    @Test func doesNotFlushWhileStillSpeaking() {
        var machine = SessionStateMachine()
        _ = machine.receive(TranscriptEvent(text: "so this is", isFinal: true), at: 1)
        _ = machine.receive(TranscriptEvent(text: "my chan", isFinal: false), at: 1.2)
        #expect(machine.tick(at: 5) == [])
    }

    @Test func russianTriggerSwitchesLanguageAndReplaysFromTriggerEnd() {
        var machine = SessionStateMachine()
        _ = machine.receive(TranscriptEvent(text: "and the next", isFinal: true), at: 1)
        let actions = machine.receive(words("thing is help in russian", endingAt: 10), at: 10)
        #expect(actions == [
            .analyze("and the next thing is"),
            .helpStarted(.russian),
            .restartTranscriber(.russian, replayFrom: 10),
        ])
        #expect(machine.mode == .help(.russian))
    }

    @Test func triggerOnPartialResultReactsImmediately() {
        var machine = SessionStateMachine()
        let actions = machine.receive(TranscriptEvent(text: "help in english", isFinal: false), at: 2)
        #expect(actions.contains(.helpStarted(.english)))
        #expect(machine.mode == .help(.english))
    }

    @Test func helpRequestEndsOnSilence() {
        var machine = SessionStateMachine()
        _ = machine.receive(TranscriptEvent(text: "help in russian", isFinal: true), at: 1)
        _ = machine.receive(TranscriptEvent(text: "как сказать что я рад", isFinal: true), at: 3)
        #expect(machine.tick(at: 4) == [])
        #expect(machine.tick(at: 5.1) == [
            .submitHelp(.russian, request: "как сказать что я рад"),
            .restartTranscriber(.english, replayFrom: nil),
        ])
        #expect(machine.mode == .english)
    }

    @Test func helpRequestEndsOnEndPhrase() {
        var machine = SessionStateMachine()
        _ = machine.receive(TranscriptEvent(text: "help in english", isFinal: true), at: 1)
        let actions = machine.receive(TranscriptEvent(text: "how to say I am excited done", isFinal: true), at: 2)
        #expect(actions.first == .submitHelp(.english, request: "how to say I am excited"))
    }

    @Test func replayedTriggerIsDroppedFromRequest() {
        var machine = SessionStateMachine()
        _ = machine.receive(TranscriptEvent(text: "help in english", isFinal: true), at: 1)
        _ = machine.receive(TranscriptEvent(text: "help in english what is a good intro", isFinal: true), at: 2)
        #expect(machine.pendingText == "what is a good intro")
    }

    @Test func emptyHelpTimesOut() {
        var machine = SessionStateMachine()
        _ = machine.receive(TranscriptEvent(text: "help in english", isFinal: true), at: 1)
        #expect(machine.tick(at: 5) == [])
        #expect(machine.tick(at: 11.5) == [.helpCancelled, .restartTranscriber(.english, replayFrom: nil)])
    }

    @Test func doneButtonSubmitsPartialText() {
        var machine = SessionStateMachine()
        _ = machine.receive(TranscriptEvent(text: "help in english", isFinal: true), at: 1)
        _ = machine.receive(TranscriptEvent(text: "a nice way to end", isFinal: false), at: 2)
        #expect(machine.finishHelpNow().first == .submitHelp(.english, request: "a nice way to end"))
    }
}
