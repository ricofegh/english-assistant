@preconcurrency import AVFoundation
import Foundation
import Testing
@testable import EnglishAssistant

/// Calls the real Gateway. Skipped unless the key is passed in:
///   TEST_RUNNER_AI_GATEWAY_API_KEY=… xcodebuild test …
/// (xcodebuild strips the TEST_RUNNER_ prefix.) Results go to stdout as "LIVE:" lines.
@Suite(.serialized, .enabled(if: LiveEnv.key != nil))
struct LiveGatewayTests {
    var settings: AppSettings {
        var settings = AppSettings()
        settings.analysisModel = LiveEnv["ANALYSIS_MODEL"] ?? settings.analysisModel
        settings.helpModel = LiveEnv["HELP_MODEL"] ?? settings.helpModel
        settings.fallbackModel = LiveEnv["FALLBACK_MODEL"] ?? settings.fallbackModel
        settings.dictionary = [DictionaryTerm(term: "Milota", soundsLike: "me lotta")]
        return settings
    }

    var coach: CoachService {
        let key = LiveEnv.key
        return CoachService(client: GatewayClient(apiKey: { key }))
    }

    @Test(arguments: [
        "I am agree that the mountains was very beautiful.",
        "Yesterday I go to the shop and buy many breads.",
        "Today I want to tell you about my trip to Italy.",
        "So, um, basically, like, the product is, you know, really good.",
        "Welcome to me lotta channel, where we talk about design.",
    ])
    func analyzesSentence(_ sentence: String) async throws {
        let clock = ContinuousClock()
        let started = clock.now
        let reply = try await coach.analyze(sentence: sentence, context: [], settings: settings)
        let elapsed = clock.now - started
        LiveEnv.log("analyze [\(reply.model)] \(elapsed.formatted(.units(allowed: [.milliseconds]))) \(reply.usage.map { "\($0.promptTokens)+\($0.completionTokens) tok" } ?? "") :: \(sentence)")
        for item in reply.value.items {
            LiveEnv.log("   \(item.kind.rawValue): \"\(item.original)\" → \"\(item.suggestion)\" (\(item.why))")
        }
        if !reply.value.betterVersion.isEmpty { LiveEnv.log("   better: \(reply.value.betterVersion)") }
        if reply.value.items.isEmpty { LiveEnv.log("   ok") }
    }

    @Test func plantedGrammarErrorIsCaught() async throws {
        let reply = try await coach.analyze(sentence: "I am agree with you.", context: [], settings: settings)
        #expect(reply.value.items.contains { $0.kind == .grammar })
    }

    @Test func cleanSentencePasses() async throws {
        let reply = try await coach.analyze(sentence: "Today I want to tell you about my trip to Italy.", context: [], settings: settings)
        #expect(reply.value.items.allSatisfy { $0.severity == .low })
    }

    @Test(arguments: [
        (HelpLanguage.russian, "как сказать что я был впечатлён но очень устал"),
        (HelpLanguage.english, "how do I say politely that I disagree with the previous guest"),
    ])
    func helpRequest(_ language: HelpLanguage, _ request: String) async throws {
        let clock = ContinuousClock()
        let started = clock.now
        let reply = try await coach.help(request: request, language: language, context: [], settings: settings)
        LiveEnv.log("help [\(reply.model)] \((clock.now - started).formatted(.units(allowed: [.milliseconds]))) :: \(request)")
        for phrasing in reply.value.phrasings { LiveEnv.log("   \(phrasing.tone.rawValue): \(phrasing.text)") }
        if !reply.value.note.isEmpty { LiveEnv.log("   note: \(reply.value.note)") }
        #expect(reply.value.phrasings.count >= 2)
    }

    @Test(.enabled(if: LiveEnv["TRANSCRIPTION_MODEL"]?.isEmpty == false && LiveEnv["EA_AUDIO_DIR"] != nil),
          arguments: [("en.aiff", TranscriptionLanguage.english), ("ru.aiff", TranscriptionLanguage.russian)])
    func streamsAudioToCloudTranscriber(_ file: String, _ language: TranscriptionLanguage) async throws {
        let model = LiveEnv["TRANSCRIPTION_MODEL"]!
        let url = URL(fileURLWithPath: LiveEnv["EA_AUDIO_DIR"]!).appending(path: file)
        let transcriber = GatewayStreamTranscriber(modelID: model, apiKey: LiveEnv.key!)
        let clock = ContinuousClock()
        let started = clock.now
        try await transcriber.prepare(TranscriberConfig(language: language, vocabulary: ["Milota"]))
        LiveEnv.log("transcribe [\(model)] connected at \(transcriber.audioFormat.sampleRate) Hz in \((clock.now - started).formatted(.units(allowed: [.milliseconds])))")

        let collector = Task {
            var finals: [String] = []
            var partials = 0
            do {
                for try await event in transcriber.events {
                    if event.isFinal {
                        finals.append(event.text)
                        LiveEnv.log("   final at \((clock.now - started).formatted(.units(allowed: [.milliseconds]))): \(event.text)")
                    } else { partials += 1 }
                }
            } catch {
                LiveEnv.log("   stream error: \(error.localizedDescription)")
            }
            return (finals, partials)
        }

        // Feed the file in 100 ms chunks at roughly real-time speed, like the microphone would.
        let audio = try AVAudioFile(forReading: url)
        let converter = BufferConverter(from: audio.processingFormat, to: transcriber.audioFormat)
        let chunkFrames = AVAudioFrameCount(audio.processingFormat.sampleRate / 10)
        var position: TimeInterval = 0
        while audio.framePosition < audio.length {
            let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: chunkFrames)!
            try audio.read(into: buffer, frameCount: chunkFrames)
            if let converted = converter.convert(buffer) { transcriber.append(converted, startTime: position) }
            position += Double(buffer.frameLength) / audio.processingFormat.sampleRate
            try await Task.sleep(for: .milliseconds(100))
        }
        // Trailing silence so the model finalizes the last segment.
        let silence = AVAudioPCMBuffer(pcmFormat: transcriber.audioFormat, frameCapacity: AVAudioFrameCount(transcriber.audioFormat.sampleRate / 10))!
        silence.frameLength = silence.frameCapacity
        for _ in 0..<25 {
            transcriber.append(silence, startTime: position)
            position += 0.1
            try await Task.sleep(for: .milliseconds(100))
        }
        await transcriber.stop()
        let (finals, partials) = await collector.value
        LiveEnv.log("   \(partials) partial updates; final: \(finals.joined(separator: " | "))")
        #expect(!finals.isEmpty)
    }
}

enum LiveEnv {
    static subscript(name: String) -> String? {
        let value = ProcessInfo.processInfo.environment[name]
        return value?.isEmpty == false ? value : nil
    }

    static var key: String? { self["AI_GATEWAY_API_KEY"] }

    static func log(_ line: String) {
        print("LIVE: \(line)")
    }
}
