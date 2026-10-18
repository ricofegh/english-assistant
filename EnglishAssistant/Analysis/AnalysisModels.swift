import Foundation

struct FeedbackItem: Codable, Hashable, Sendable {
    enum Severity: String, Codable, Sendable { case low, medium, high }

    var kind: FeedbackKind
    var original: String
    var suggestion: String
    var why: String
    var severity: Severity
}

struct SentenceAnalysis: Codable, Hashable, Sendable {
    /// The sentence with only its real mistakes fixed. Written first so the model works out the fix before listing it.
    var corrected: String
    var ok: Bool
    var items: [FeedbackItem]
    /// Empty when the sentence doesn't need a rewrite.
    var betterVersion: String

    enum CodingKeys: String, CodingKey {
        case corrected, ok, items
        case betterVersion = "better_version"
    }

    init(corrected: String = "", ok: Bool, items: [FeedbackItem], betterVersion: String) {
        self.corrected = corrected
        self.ok = ok
        self.items = items
        self.betterVersion = betterVersion
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        corrected = try c.decodeIfPresent(String.self, forKey: .corrected) ?? ""
        items = try c.decodeIfPresent([FeedbackItem].self, forKey: .items) ?? []
        ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? items.isEmpty
        betterVersion = try c.decodeIfPresent(String.self, forKey: .betterVersion) ?? ""
    }
}

struct HelpPhrasing: Codable, Hashable, Sendable {
    enum Tone: String, Codable, Sendable { case neutral, casual, formal }
    var text: String
    var tone: Tone
}

struct HelpResponse: Codable, Hashable, Sendable {
    var phrasings: [HelpPhrasing]
    /// One short tip, or empty.
    var note: String
}

enum Schemas {
    static let analysis: JSONValue = [
        "type": "object",
        "additionalProperties": false,
        "required": ["corrected", "items", "better_version"],
        "properties": [
            "corrected": ["type": "string"],
            "items": [
                "type": "array",
                "items": [
                    "type": "object",
                    "additionalProperties": false,
                    "required": ["kind", "original", "suggestion", "why", "severity"],
                    "properties": [
                        "original": ["type": "string"],
                        "suggestion": ["type": "string"],
                        "kind": ["type": "string", "enum": .array(FeedbackKind.allCases.map { .string($0.rawValue) })],
                        "why": ["type": "string"],
                        "severity": ["type": "string", "enum": ["low", "medium", "high"]],
                    ],
                ],
            ],
            "better_version": ["type": "string"],
        ],
    ]

    static let help: JSONValue = [
        "type": "object",
        "additionalProperties": false,
        "required": ["phrasings", "note"],
        "properties": [
            "phrasings": [
                "type": "array",
                "items": [
                    "type": "object",
                    "additionalProperties": false,
                    "required": ["text", "tone"],
                    "properties": [
                        "text": ["type": "string"],
                        "tone": ["type": "string", "enum": ["neutral", "casual", "formal"]],
                    ],
                ],
            ],
            "note": ["type": "string"],
        ],
    ]
}
