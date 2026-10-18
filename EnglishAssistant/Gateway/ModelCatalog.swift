import Foundation
import Observation

struct GatewayModel: Codable, Identifiable, Hashable, Sendable {
    struct Pricing: Codable, Hashable, Sendable {
        var input: String?
        var output: String?
        var transcriptionPerSecond: String?

        enum CodingKeys: String, CodingKey {
            case input, output
            case transcriptionPerSecond = "transcription_duration_cost_per_second"
        }
    }

    var id: String
    var name: String?
    var type: String?
    var tags: [String]?
    var pricing: Pricing?

    var displayName: String { name ?? id }
    var isStreamingTranscription: Bool { tags?.contains("websocket-transcription") == true }

    /// Dollars per million tokens, from the per-token strings the API returns.
    var inputPerMillion: Double? { pricing?.input.flatMap(Double.init).map { $0 * 1_000_000 } }
    var outputPerMillion: Double? { pricing?.output.flatMap(Double.init).map { $0 * 1_000_000 } }

    var priceLabel: String? {
        if let perSecond = pricing?.transcriptionPerSecond.flatMap(Double.init) {
            return String(format: "$%.2f/hour", perSecond * 3600)
        }
        guard let input = inputPerMillion, let output = outputPerMillion else { return nil }
        return String(format: "$%.2f in · $%.2f out per 1M tokens", input, output)
    }
}

/// The Gateway's public model list, cached for a day so Settings opens instantly.
@MainActor
@Observable
final class ModelCatalog {
    private(set) var models: [GatewayModel] = []
    private(set) var isLoading = false
    private(set) var lastError: String?

    private let cacheURL = URL.cachesDirectory.appending(path: "gateway-models.json")
    private let maxAge: TimeInterval = 24 * 3600

    var languageModels: [GatewayModel] {
        models.filter { $0.type == "language" && !$0.id.hasSuffix("-batch") }.sorted { $0.id < $1.id }
    }

    /// Streaming models first: they're the ones that can follow live speech.
    var transcriptionModels: [GatewayModel] {
        models.filter { $0.type == "transcription" }.sorted {
            if $0.isStreamingTranscription != $1.isStreamingTranscription { return $0.isStreamingTranscription }
            return $0.id < $1.id
        }
    }

    func model(id: String) -> GatewayModel? { models.first { $0.id == id } }

    func price(for usage: TokenUsage, model id: String) -> Double? {
        guard let model = model(id: id),
              let input = model.pricing?.input.flatMap(Double.init),
              let output = model.pricing?.output.flatMap(Double.init)
        else { return nil }
        return Double(usage.promptTokens) * input + Double(usage.completionTokens) * output
    }

    func load(force: Bool = false) async {
        if models.isEmpty, let cached = readCache() {
            models = cached.models
            if !force, Date().timeIntervalSince(cached.date) < maxAge { return }
        }
        isLoading = true
        defer { isLoading = false }
        do {
            let (data, _) = try await URLSession.shared.data(from: GatewayClient.baseURL.appending(path: "/v1/models"))
            let list = try JSONDecoder().decode(ModelList.self, from: data)
            models = list.data
            lastError = nil
            try? JSONEncoder().encode(CachedList(date: .now, models: list.data)).write(to: cacheURL)
        } catch {
            lastError = "Couldn't load the model list: \(error.localizedDescription)"
        }
    }

    private func readCache() -> CachedList? {
        guard let data = try? Data(contentsOf: cacheURL) else { return nil }
        return try? JSONDecoder().decode(CachedList.self, from: data)
    }

    private struct ModelList: Decodable { var data: [GatewayModel] }
    private struct CachedList: Codable { var date: Date; var models: [GatewayModel] }
}
