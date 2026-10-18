import Foundation

enum GatewayError: LocalizedError, Equatable {
    case missingKey
    case invalidKey
    case http(status: Int, message: String)
    case emptyResponse
    case badJSON(String)

    var errorDescription: String? {
        switch self {
        case .missingKey: "Add your Vercel AI Gateway key in Settings."
        case .invalidKey: "The Gateway rejected your API key. Paste a new one in Settings."
        case .http(let status, let message): "Gateway error \(status): \(message)"
        case .emptyResponse: "The model returned an empty response."
        case .badJSON(let raw): "The model's reply wasn't valid JSON: \(raw.prefix(120))"
        }
    }
}

struct ChatMessage: Encodable, Sendable {
    var role: String
    var content: String

    static func system(_ content: String) -> Self { .init(role: "system", content: content) }
    static func user(_ content: String) -> Self { .init(role: "user", content: content) }
}

struct TokenUsage: Decodable, Equatable, Sendable {
    var promptTokens: Int
    var completionTokens: Int

    enum CodingKeys: String, CodingKey {
        case promptTokens = "prompt_tokens"
        case completionTokens = "completion_tokens"
    }
}

struct ChatResult: Sendable {
    var content: String
    var model: String
    var usage: TokenUsage?
}

/// Calls Vercel AI Gateway directly with the key the user saved in Settings.
struct GatewayClient: Sendable {
    static let baseURL = URL(string: "https://ai-gateway.vercel.sh")!

    var apiKey: @Sendable () -> String?
    var session: URLSession = .shared

    /// OpenAI-compatible chat completion with a JSON-schema response.
    func chatJSON(
        model: String,
        fallbacks: [String] = [],
        messages: [ChatMessage],
        schemaName: String,
        schema: JSONValue,
        maxTokens: Int
    ) async throws -> ChatResult {
        var body: [String: JSONValue] = [
            "model": .string(model),
            "messages": .array(messages.map { .object(["role": .string($0.role), "content": .string($0.content)]) }),
            "response_format": .object([
                "type": "json_schema",
                "json_schema": .object(["name": .string(schemaName), "schema": schema]),
            ]),
            "max_tokens": .number(Double(maxTokens)),
            "temperature": 0.2,
            "stream": false,
            // Grammar fixes don't need thinking, and it adds latency.
            "reasoning": .object(["enabled": false]),
        ]
        let fallbackModels = fallbacks.filter { !$0.isEmpty && $0 != model }
        if !fallbackModels.isEmpty {
            body["providerOptions"] = .object(["gateway": .object(["models": .array(fallbackModels.map(JSONValue.string))])])
        }

        var request = try authorizedRequest(path: "/v1/chat/completions")
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = JSONValue.object(body).jsonData
        request.timeoutInterval = 30

        let data = try await send(request)
        let decoded = try JSONDecoder().decode(ChatCompletionResponse.self, from: data)
        guard let content = decoded.choices.first?.message.content, !content.isEmpty else {
            throw GatewayError.emptyResponse
        }
        return ChatResult(content: content, model: decoded.model ?? model, usage: decoded.usage)
    }

    /// Cheap authenticated call, used by "Test key".
    func credits() async throws -> Credits {
        let request = try authorizedRequest(path: "/v1/credits")
        return try JSONDecoder().decode(Credits.self, from: try await send(request))
    }

    struct Credits: Decodable, Sendable {
        var balance: String
        var totalUsed: String

        enum CodingKeys: String, CodingKey {
            case balance
            case totalUsed = "total_used"
        }

        init(from decoder: Decoder) throws {
            // The API documents strings but has been seen returning numbers.
            let c = try decoder.container(keyedBy: CodingKeys.self)
            func value(_ key: CodingKeys) throws -> String {
                if let string = try? c.decode(String.self, forKey: key) { return string }
                return try c.decode(Double.self, forKey: key).formatted()
            }
            balance = try value(.balance)
            totalUsed = try value(.totalUsed)
        }
    }

    // MARK: Plumbing

    func authorizedRequest(path: String) throws -> URLRequest {
        guard let key = apiKey() else { throw GatewayError.missingKey }
        var request = URLRequest(url: Self.baseURL.appending(path: path))
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        return request
    }

    func send(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch status {
        case 200..<300: return data
        case 401, 403: throw GatewayError.invalidKey
        default: throw GatewayError.http(status: status, message: Self.errorMessage(from: data))
        }
    }

    static func errorMessage(from data: Data) -> String {
        struct Envelope: Decodable { struct Inner: Decodable { var message: String? }; var error: Inner? }
        if let message = (try? JSONDecoder().decode(Envelope.self, from: data))?.error?.message {
            return message
        }
        return String(decoding: data.prefix(200), as: UTF8.self)
    }
}

private struct ChatCompletionResponse: Decodable {
    struct Choice: Decodable {
        struct Message: Decodable { var content: String? }
        var message: Message
    }
    var model: String?
    var choices: [Choice]
    var usage: TokenUsage?
}
