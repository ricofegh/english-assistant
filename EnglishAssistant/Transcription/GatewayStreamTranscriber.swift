@preconcurrency import AVFoundation
import Foundation
import Synchronization

/// Streams microphone audio to a Gateway transcription model over a WebSocket.
/// Protocol (from @ai-sdk/gateway): auth via subprotocols, a JSON start frame,
/// binary PCM frames, then a JSON "audio-done" frame.
final class GatewayStreamTranscriber: Transcriber {
    let events: AsyncThrowingStream<TranscriptEvent, Error>

    private let modelID: String
    private let apiKey: String
    private let eventSink: AsyncThrowingStream<TranscriptEvent, Error>.Continuation
    private let outgoing: AsyncStream<URLSessionWebSocketTask.Message>.Continuation
    private let outgoingStream: AsyncStream<URLSessionWebSocketTask.Message>

    private enum Handshake {
        case waiting
        case accepted
        case rejected(String)
    }

    private struct State {
        var sampleRate: Double = 24_000
        var socket: URLSessionWebSocketTask?
        var tasks: [Task<Void, Never>] = []
        var handshake = Handshake.waiting
        var segments = SegmentAssembler()
    }
    private let state = Mutex(State())

    /// Sample rate each model accepted, so later connections (e.g. language switches) skip negotiation.
    private static let acceptedRates = Mutex<[String: Double]>([:])

    init(modelID: String, apiKey: String) {
        self.modelID = modelID
        self.apiKey = apiKey
        (events, eventSink) = AsyncThrowingStream.makeStream()
        (outgoingStream, outgoing) = AsyncStream.makeStream()
    }

    var audioFormat: AVAudioFormat {
        AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: state.withLock { $0.sampleRate }, channels: 1, interleaved: true)!
    }

    /// Providers accept different PCM rates and the Gateway doesn't advertise them,
    /// so try the likely one first and fall back if the start frame is rejected.
    private var candidateRates: [Double] {
        let known = Self.acceptedRates.withLock { $0[modelID] }
        let likely: Double = modelID.hasPrefix("openai/") ? 24_000 : 16_000
        var rates = [known, likely, 16_000, 24_000, 8_000].compactMap { $0 }
        var seen = Set<Double>()
        rates = rates.filter { seen.insert($0).inserted }
        return rates
    }

    func prepare(_ config: TranscriberConfig) async throws {
        var lastRejection = "no supported audio format"
        for rate in candidateRates {
            if let rejection = try await connect(rate: rate, config: config) {
                lastRejection = rejection
                continue
            }
            Self.acceptedRates.withLock { $0[modelID] = rate }
            let socket = state.withLock { $0.socket }!
            let sender = Task { [outgoingStream] in
                for await message in outgoingStream {
                    do { try await socket.send(message) } catch { break }
                }
            }
            // Promotes text that has stopped changing to final, for providers that only finalize at stream end.
            let ticker = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(250))
                    guard let self else { return }
                    let events = self.state.withLock { $0.segments.tick(at: ProcessInfo.processInfo.systemUptime) }
                    events.forEach { self.eventSink.yield($0) }
                }
            }
            state.withLock { $0.tasks += [sender, ticker] }
            return
        }
        throw TranscriberError.server(lastRejection)
    }

    /// Opens a socket at `rate`. Returns the server's message if it refused the audio format.
    private func connect(rate: Double, config: TranscriberConfig) async throws -> String? {
        var components = URLComponents(url: GatewayClient.baseURL.appending(path: "/v4/ai/transcription-model"), resolvingAgainstBaseURL: false)!
        components.scheme = "wss"
        components.queryItems = [URLQueryItem(name: "ai-model-id", value: modelID)]
        let socket = URLSession.shared.webSocketTask(
            with: components.url!,
            protocols: ["ai-gateway-transcription.v1", "ai-gateway-auth.\(apiKey)"]
        )
        state.withLock { s in
            s.sampleRate = rate
            s.handshake = .waiting
            s.socket = socket
        }
        socket.resume()

        let start: JSONValue = [
            "type": "transcription-stream.start",
            "inputAudioFormat": ["type": "audio/pcm", "rate": .number(rate)],
            "providerOptions": providerOptions(config),
        ]
        try await socket.send(.string(start.serialized))

        let receiver = Task { [weak self] in
            do {
                while !Task.isCancelled {
                    let message = try await socket.receive()
                    guard case .string(let text) = message else { continue }
                    if self?.handle(text) == false { break }
                }
            } catch {
                guard !Task.isCancelled, let self else { return }
                let failedEarly = self.state.withLock { s -> Bool in
                    guard case .waiting = s.handshake else { return false }
                    s.handshake = .rejected(error.localizedDescription)
                    return true
                }
                if !failedEarly { self.eventSink.finish(throwing: error) }
            }
        }
        state.withLock { $0.tasks = [receiver] }

        // A refused format comes back as an immediate error. Silence means the session is fine.
        for _ in 0..<50 {
            switch state.withLock({ $0.handshake }) {
            case .accepted:
                return nil
            case .rejected(let message):
                receiver.cancel()
                socket.cancel(with: .normalClosure, reason: nil)
                // Only a format complaint is worth retrying at another rate.
                guard message.localizedCaseInsensitiveContains("format") || message.localizedCaseInsensitiveContains("sample rate") else {
                    throw TranscriberError.server(message)
                }
                return message
            case .waiting:
                try await Task.sleep(for: .milliseconds(50))
            }
        }
        state.withLock { $0.handshake = .accepted }
        return nil
    }

    func append(_ buffer: AVAudioPCMBuffer, startTime: TimeInterval) {
        guard let channel = buffer.int16ChannelData?[0], buffer.frameLength > 0 else { return }
        let data = Data(bytes: channel, count: Int(buffer.frameLength) * MemoryLayout<Int16>.size)
        outgoing.yield(.data(data))
    }

    func stop() async {
        outgoing.yield(.string(#"{"type":"transcription-stream.audio-done"}"#))
        outgoing.finish()
        let (socket, tasks) = state.withLock { s in
            defer { s.socket = nil; s.tasks = [] }
            return (s.socket, s.tasks)
        }
        tasks.forEach { $0.cancel() }
        socket?.cancel(with: .normalClosure, reason: nil)
        eventSink.finish()
    }

    /// Only Google's options are documented for streaming; others get none rather than risk a rejected session.
    private func providerOptions(_ config: TranscriberConfig) -> JSONValue {
        guard modelID.hasPrefix("google/") else { return [:] }
        var google: [String: JSONValue] = ["languageCodes": [.string(config.language.rawValue)]]
        if !config.vocabulary.isEmpty {
            google["customVocabulary"] = .array(config.vocabulary.prefix(1000).map(JSONValue.string))
        }
        return ["google": .object(google)]
    }

    /// Returns false when the stream is over.
    private func handle(_ text: String) -> Bool {
        guard let data = text.data(using: .utf8),
              let part = try? JSONDecoder().decode(StreamPart.self, from: data)
        else { return true }

        let handledByHandshake = state.withLock { s -> Bool in
            guard case .waiting = s.handshake else { return false }
            if part.type == "error" {
                s.handshake = .rejected(part.error?.message ?? "unknown error")
                return true
            }
            s.handshake = .accepted
            return false
        }
        if handledByHandshake { return false }

        let now = ProcessInfo.processInfo.systemUptime
        let events: [TranscriptEvent]
        switch part.type {
        case "transcript-partial":
            events = state.withLock { $0.segments.partial(id: part.id, text: part.text ?? "", at: now) }
        case "transcript-delta":
            events = state.withLock { $0.segments.delta(id: part.id, delta: part.delta ?? "", at: now) }
        case "transcript-final":
            events = state.withLock { $0.segments.final(id: part.id, text: part.text ?? "", at: now) }
        case "error":
            eventSink.finish(throwing: TranscriberError.server(part.error?.message ?? "unknown error"))
            return false
        case "finish":
            eventSink.finish()
            return false
        default:
            events = []
        }
        events.forEach { eventSink.yield($0) }
        return true
    }

    private struct StreamPart: Decodable {
        struct ErrorInfo: Decodable { var message: String? }
        var type: String
        var id: String?
        var delta: String?
        var text: String?
        var error: ErrorInfo?
    }
}
