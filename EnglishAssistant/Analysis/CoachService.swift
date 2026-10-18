import Foundation

/// Sends sentences and help requests to the models picked in Settings.
struct CoachService: Sendable {
    var client: GatewayClient

    struct Reply<Value: Sendable>: Sendable {
        var value: Value
        var model: String
        var usage: TokenUsage?
    }

    func analyze(sentence: String, context: [String], settings: AppSettings) async throws -> Reply<SentenceAnalysis> {
        let result = try await client.chatJSON(
            model: settings.analysisModel,
            fallbacks: [settings.fallbackModel],
            messages: [
                .system(Prompts.analysisSystem(settings)),
                .user(Prompts.analysisUser(sentence: sentence, context: context)),
            ],
            schemaName: "sentence_feedback",
            schema: Schemas.analysis,
            maxTokens: 400
        )
        var analysis = try LenientJSON.decode(SentenceAnalysis.self, from: result.content)
        // Models occasionally return kinds the user switched off; drop them here too.
        analysis.items.removeAll { !settings.feedbackKinds.contains($0.kind) }
        return Reply(value: analysis, model: result.model, usage: result.usage)
    }

    func help(request: String, language: HelpLanguage, context: [String], settings: AppSettings) async throws -> Reply<HelpResponse> {
        let result = try await client.chatJSON(
            model: settings.helpModel,
            fallbacks: [settings.analysisModel],
            messages: [
                .system(Prompts.helpSystem(settings)),
                .user(Prompts.helpUser(request: request, language: language, context: context)),
            ],
            schemaName: "help_phrasings",
            schema: Schemas.help,
            maxTokens: 500
        )
        return Reply(value: try LenientJSON.decode(HelpResponse.self, from: result.content), model: result.model, usage: result.usage)
    }
}
