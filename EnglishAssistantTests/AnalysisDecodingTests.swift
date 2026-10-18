import Foundation
import Testing
@testable import EnglishAssistant

struct AnalysisDecodingTests {
    @Test func decodesFencedReply() throws {
        let reply = """
        ```json
        {"ok": false, "items": [{"kind": "grammar", "original": "I am agree", "suggestion": "I agree", "why": "agree is a verb", "severity": "medium"}], "better_version": ""}
        ```
        """
        let analysis = try LenientJSON.decode(SentenceAnalysis.self, from: reply)
        #expect(analysis.items.first?.kind == .grammar)
        #expect(analysis.items.first?.suggestion == "I agree")
    }

    @Test func toleratesMissingFields() throws {
        let analysis = try LenientJSON.decode(SentenceAnalysis.self, from: #"{"items": []}"#)
        #expect(analysis.ok)
        #expect(analysis.betterVersion.isEmpty)
    }

    @Test func requestBodyIsValidJSON() throws {
        let data = Schemas.analysis.jsonData
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        #expect(object?["type"] as? String == "object")
    }

    /// The model fills schema fields in order. If "items" comes before "corrected",
    /// it tends to write an empty list before it has looked at the sentence.
    @Test func schemaKeepsFieldOrder() throws {
        let json = Schemas.analysis.serialized
        let corrected = try #require(json.range(of: "\"corrected\":{"))
        let items = try #require(json.range(of: "\"items\":{"))
        let better = try #require(json.range(of: "\"better_version\":{"))
        #expect(corrected.lowerBound < items.lowerBound)
        #expect(items.lowerBound < better.lowerBound)
    }

    @Test func serializerEscapesAndRoundTrips() throws {
        let value: JSONValue = ["text": "line\n\"quoted\" \\ таб\t", "n": 3.0, "x": 0.5, "flag": true, "list": [.null]]
        let decoded = try JSONSerialization.jsonObject(with: value.jsonData) as? [String: Any]
        #expect(decoded?["text"] as? String == "line\n\"quoted\" \\ таб\t")
        #expect(decoded?["n"] as? Int == 3)
        #expect(decoded?["x"] as? Double == 0.5)
        #expect(value.serialized.hasPrefix(#"{"text":"#))
    }

    @Test func settingsSurviveUnknownAndMissingFields() throws {
        let settings = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"analysisModel": "x/y", "someOldField": 1}"#.utf8))
        #expect(settings.analysisModel == "x/y")
        #expect(settings.helpModel == AppSettings().helpModel)
    }
}
