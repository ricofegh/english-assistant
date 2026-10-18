import Foundation
import Testing
@testable import EnglishAssistant

/// Writes the exact prompts to a folder when EA_DUMP_DIR is set, for comparing against experiments.
struct PromptDumpTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["EA_DUMP_DIR"] != nil))
    func dumpPrompts() throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["EA_DUMP_DIR"]!)
        var settings = AppSettings()
        settings.dictionary = [DictionaryTerm(term: "Milota", soundsLike: "me lotta")]
        try Prompts.analysisSystem(settings).write(to: dir.appending(path: "analysis-system.txt"), atomically: true, encoding: .utf8)
        try Prompts.helpSystem(settings).write(to: dir.appending(path: "help-system.txt"), atomically: true, encoding: .utf8)
    }
}

final class CaptureProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var lastBody: Data?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        if let stream = request.httpBodyStream {
            stream.open()
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buffer, maxLength: buffer.count)
                if n <= 0 { break }
                data.append(buffer, count: n)
            }
            Self.lastBody = data
        } else {
            Self.lastBody = request.httpBody
        }
        let reply = Data(#"{"choices":[{"message":{"content":"{\"ok\":true,\"items\":[],\"better_version\":\"\"}"}}]}"#.utf8)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

extension PromptDumpTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["EA_DUMP_DIR"] != nil))
    func dumpRequestBody() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CaptureProtocol.self]
        let client = GatewayClient(apiKey: { "test" }, session: URLSession(configuration: config))
        var settings = AppSettings()
        settings.dictionary = [DictionaryTerm(term: "Milota", soundsLike: "me lotta")]
        _ = try await CoachService(client: client).analyze(sentence: "Yesterday I go to the shop and buy many breads.", context: [], settings: settings)
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["EA_DUMP_DIR"]!)
        try #require(CaptureProtocol.lastBody).write(to: dir.appending(path: "analysis-body.json"))
    }
}
