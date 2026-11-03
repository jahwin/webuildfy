@preconcurrency import AVFoundation

@MainActor
final class MobileVoiceAudio {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let playbackFormat = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!
    private var tapInstalled = false
    private var sessionActive = false

    func start(voiceProcessing: Bool = true, _ onAudio: @escaping @Sendable (Data) -> Void) throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(
            .playAndRecord, mode: voiceProcessing ? .voiceChat : .default,
            options: [.defaultToSpeaker, .allowBluetoothHFP]
        )
        try session.setActive(true)
        sessionActive = true
        let input = engine.inputNode
        if voiceProcessing { try input.setVoiceProcessingEnabled(true) }
        let format = input.outputFormat(forBus: 0)
        let pcm = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 24_000, channels: 1, interleaved: true)!
        guard format.sampleRate > 0, format.channelCount > 0,
              let converter = AVAudioConverter(from: format, to: pcm) else {
            throw MobileVoiceError("The iPhone microphone is unavailable.")
        }

        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: playbackFormat)
        input.installTap(onBus: 0, bufferSize: 1_024, format: format,
                         block: Self.microphoneTap(converter: converter, pcm: pcm, onAudio: onAudio))
        tapInstalled = true
        try engine.start()
        player.play()
    }

    private nonisolated static func microphoneTap(
        converter: AVAudioConverter, pcm: AVAudioFormat, onAudio: @escaping @Sendable (Data) -> Void
    ) -> AVAudioNodeTapBlock {
        { buffer, _ in
            let capacity = AVAudioFrameCount(ceil(Double(buffer.frameLength) * 24_000 / buffer.format.sampleRate)) + 32
            guard let output = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: capacity) else { return }
            var consumed = false
            var error: NSError?
            converter.convert(to: output, error: &error) { _, status in
                defer { consumed = true }
                status.pointee = consumed ? .noDataNow : .haveData
                return consumed ? nil : buffer
            }
            guard error == nil, output.frameLength > 0, let samples = output.int16ChannelData?[0] else { return }
            onAudio(Data(bytes: samples, count: Int(output.frameLength) * 2))
        }
    }

    func play(_ data: Data) {
        let frames = data.count / 2
        guard engine.isRunning, frames > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: playbackFormat, frameCapacity: AVAudioFrameCount(frames)),
              let samples = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = AVAudioFrameCount(frames)
        data.withUnsafeBytes { source in
            for index in 0..<frames {
                let sample = source.loadUnaligned(fromByteOffset: index * 2, as: Int16.self)
                samples[index] = Float(Int16(littleEndian: sample)) / 32768
            }
        }
        player.scheduleBuffer(buffer)
    }

    func interruptPlayback() {
        player.stop()
        if engine.isRunning { player.play() }
    }

    func stop() {
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        player.stop()
        engine.stop()
        if sessionActive {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            sessionActive = false
        }
    }
}
