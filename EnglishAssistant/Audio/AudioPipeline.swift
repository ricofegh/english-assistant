@preconcurrency import AVFoundation
import Synchronization

/// Captures the microphone, keeps the last few seconds in memory, and feeds the current transcriber.
/// Swapping transcribers replays recent audio into the new one, so nothing said during the switch is lost.
final class AudioPipeline: Sendable {
    private struct Chunk {
        var buffer: AVAudioPCMBuffer
        var startTime: TimeInterval
        var endTime: TimeInterval { startTime + Double(buffer.frameLength) / buffer.format.sampleRate }
    }

    private struct State {
        var history: [Chunk] = []
        var sink: (any Transcriber)?
        var converter: BufferConverter?
        var framesCaptured: AVAudioFramePosition = 0
        var level: Float = 0
    }

    private let engine = AVAudioEngine()
    private let state = Mutex(State())
    private let historyDuration: TimeInterval = 20

    /// Seconds of audio captured since `start`.
    var currentTime: TimeInterval {
        state.withLock { s in s.history.last?.endTime ?? 0 }
    }

    /// Recent input loudness, 0...1, for the "I can hear you" indicator.
    var level: Float { state.withLock { $0.level } }

    func start() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement, options: [])
        try session.setActive(true)

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0 else { throw AudioError.noMicrophone }

        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
            self?.receive(buffer)
        }
        engine.prepare()
        try engine.start()
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        state.withLock { s in
            s.sink = nil
            s.converter = nil
            s.history.removeAll()
            s.framesCaptured = 0
        }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Route audio to `transcriber`. If `replayFrom` is set, recent audio from that moment is sent first.
    func attach(_ transcriber: any Transcriber, replayFrom: TimeInterval?) {
        state.withLock { s in
            s.sink = transcriber
            s.converter = nil
            guard let replayFrom else { return }
            for chunk in s.history where chunk.endTime > replayFrom {
                Self.deliver(chunk, state: &s)
            }
        }
    }

    func detach() {
        state.withLock { s in
            s.sink = nil
            s.converter = nil
        }
    }

    private func receive(_ buffer: AVAudioPCMBuffer) {
        // The tap reuses its buffer, so keep a copy.
        guard let copy = buffer.copy() as? AVAudioPCMBuffer else { return }
        let level = Self.rmsLevel(copy)
        state.withLock { s in
            let chunk = Chunk(buffer: copy, startTime: Double(s.framesCaptured) / copy.format.sampleRate)
            s.framesCaptured += AVAudioFramePosition(copy.frameLength)
            s.history.append(chunk)
            let cutoff = chunk.endTime - historyDuration
            if let first = s.history.first, first.endTime < cutoff {
                s.history.removeAll { $0.endTime < cutoff }
            }
            s.level = s.level * 0.6 + level * 0.4
            Self.deliver(chunk, state: &s)
        }
    }

    private static func deliver(_ chunk: Chunk, state s: inout State) {
        guard let sink = s.sink else { return }
        if s.converter == nil || s.converter?.inputFormat != chunk.buffer.format {
            s.converter = BufferConverter(from: chunk.buffer.format, to: sink.audioFormat)
        }
        guard let converted = s.converter?.convert(chunk.buffer) else { return }
        sink.append(converted, startTime: chunk.startTime)
    }

    private static func rmsLevel(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        var sum: Float = 0
        for i in 0..<Int(buffer.frameLength) { sum += samples[i] * samples[i] }
        let rms = (sum / Float(buffer.frameLength)).squareRoot()
        // Map roughly -50 dB...-10 dB to 0...1.
        let db = 20 * log10(max(rms, 1e-6))
        return min(max((db + 50) / 40, 0), 1)
    }
}

enum AudioError: LocalizedError {
    case noMicrophone
    case permissionDenied

    var errorDescription: String? {
        switch self {
        case .noMicrophone: "No microphone input is available."
        case .permissionDenied: "Microphone access is off. Turn it on in Settings › Privacy › Microphone."
        }
    }
}

/// Resamples and converts sample format (e.g. 48 kHz float → 16 kHz Int16).
final class BufferConverter {
    let inputFormat: AVAudioFormat
    private let outputFormat: AVAudioFormat
    private let converter: AVAudioConverter?

    init(from input: AVAudioFormat, to output: AVAudioFormat) {
        inputFormat = input
        outputFormat = output
        converter = input == output ? nil : AVAudioConverter(from: input, to: output)
    }

    func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let converter else { return buffer }
        let ratio = outputFormat.sampleRate / inputFormat.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { return nil }

        nonisolated(unsafe) var consumed = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            if consumed {
                inputStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, error == nil, output.frameLength > 0 else { return nil }
        return output
    }
}
