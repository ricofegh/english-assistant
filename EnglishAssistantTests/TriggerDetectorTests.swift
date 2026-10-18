import Testing
@testable import EnglishAssistant

struct TriggerDetectorTests {
    let detector = TriggerDetector()

    private func words(_ s: String) -> [String] { s.split(separator: " ").map(String.init) }

    @Test(arguments: [
        "help in russian",
        "Help in Russian.",
        "help and russian",
        "help in rush in",
        "help in Russia",
        "helping russian",
    ])
    func matchesCommonMishearings(_ heard: String) {
        #expect(detector.find("help in russian", in: words(heard)) != nil)
    }

    @Test(arguments: ["help in english", "hello russian friends", "I help in many ways", "the russian help desk"])
    func ignoresOtherPhrases(_ heard: String) {
        #expect(detector.find("help in russian", in: words(heard)) == nil)
    }

    @Test func findsTriggerInsideSentence() throws {
        let match = try #require(detector.find("help in english", in: words("so basically help in english how do I")))
        #expect(match.firstWord == 2)
        #expect(match.endWord == 5)
    }

    @Test func endPhraseOnlyAtEnd() {
        #expect(detector.endsWith("done", words: words("how do I say it done")) != nil)
        #expect(detector.endsWith("done", words: words("done with the intro and then")) == nil)
        #expect(detector.endsWith("готово", words: words("как сказать это готово")) != nil)
    }
}
