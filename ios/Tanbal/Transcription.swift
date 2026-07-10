import AVFoundation
import Foundation
import LiveKitWebRTC
import Speech

enum Speaker: String, Hashable {
    case tanbal = "TANBAL"
    case other = "OTHER"
    case you = "YOU"
}

struct TranscriptEntry: Identifiable {
    let id = UUID()
    let speaker: Speaker
    var text: String
    var isFinal: Bool
}

@MainActor
final class TranscriptStore: ObservableObject {
    @Published var entries: [TranscriptEntry] = []

    /// Streaming update: replace the speaker's trailing volatile entry until a
    /// final result closes the utterance.
    func update(_ speaker: Speaker, text: String, isFinal: Bool) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let i = entries.lastIndex(where: { $0.speaker == speaker && !$0.isFinal }) {
            entries[i].text = trimmed
            entries[i].isFinal = isFinal
        } else {
            entries.append(TranscriptEntry(speaker: speaker, text: trimmed, isFinal: isFinal))
        }
    }

    /// For Tanbal's text feed (arrives as text, no STT involved).
    func append(_ speaker: Speaker, text: String) {
        entries.append(TranscriptEntry(speaker: speaker, text: text, isFinal: true))
    }
}

/// One on-device STT pipeline (Apple SpeechAnalyzer) fed by a WebRTC audio
/// track tap. `gate` implements half-duplex: buffers are dropped while it
/// returns false (e.g. "Other" is ignored while teleop speaks through the
/// doll's speaker).
final class SpeechStream: NSObject, LKRTCAudioRenderer {
    var gate: () -> Bool = { true }
    let name: String
    private var fedCount = 0
    private var droppedCount = 0
    private let onText: (String, Bool) -> Void

    private var analyzer: SpeechAnalyzer?
    private var transcriber: SpeechTranscriber?
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    private var analyzerFormat: AVAudioFormat?
    private var converter: AVAudioConverter?
    private var started = false

    init(name: String, onText: @escaping (String, Bool) -> Void) {
        self.name = name
        self.onText = onText
        super.init()
    }

    func start() {
        guard !started else { return }
        started = true
        Task.detached { [weak self] in
            await self?.setUp()
        }
    }

    private func setUp() async {
        do {
            let locale = Locale(identifier: "en-US")
            let transcriber = SpeechTranscriber(
                locale: locale,
                transcriptionOptions: [],
                reportingOptions: [.volatileResults],
                attributeOptions: [])
            self.transcriber = transcriber

            // Download the on-device model on first use.
            if let request = try await AssetInventory.assetInstallationRequest(
                supporting: [transcriber]) {
                try await request.downloadAndInstall()
            }

            analyzerFormat = await SpeechAnalyzer.bestAvailableAudioFormat(
                compatibleWith: [transcriber])

            let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
            input = continuation
            let analyzer = SpeechAnalyzer(modules: [transcriber])
            self.analyzer = analyzer
            // Load the model into memory now (app open) rather than lazily on
            // the first spoken words.
            try await analyzer.prepareToAnalyze(in: analyzerFormat)
            try await analyzer.start(inputSequence: stream)
            print("[stt:\(name)] analyzer ready, format=\(String(describing: analyzerFormat))")

            for try await result in transcriber.results {
                let text = String(result.text.characters)
                print("[stt:\(name)] result final=\(result.isFinal): \(text.prefix(60))")
                onText(text, result.isFinal)
            }
        } catch {
            print("[stt:\(name)] setup FAILED: \(error)")
        }
    }

    // MARK: LKRTCAudioRenderer — called on the WebRTC audio thread (remote tracks).

    func render(pcmBuffer: AVAudioPCMBuffer) {
        feed(pcmBuffer: pcmBuffer)
    }

    /// Feed audio from any source (remote track renderer or local capture tap).
    func feed(pcmBuffer: AVAudioPCMBuffer) {
        guard gate(), let input, let analyzerFormat else {
            droppedCount += 1
            if droppedCount % 500 == 1 {
                print("[stt:\(name)] dropping (gate=\(gate()) input=\(input != nil) fmt=\(analyzerFormat != nil)) n=\(droppedCount)")
            }
            return
        }
        fedCount += 1
        if fedCount % 500 == 1 {
            print("[stt:\(name)] fed buffers n=\(fedCount) inFmt=\(pcmBuffer.format.sampleRate)Hz/\(pcmBuffer.format.channelCount)ch")
        }

        if converter == nil || converter?.inputFormat != pcmBuffer.format {
            converter = AVAudioConverter(from: pcmBuffer.format, to: analyzerFormat)
            converter?.primeMethod = .none
        }
        guard let converter else { return }

        let ratio = analyzerFormat.sampleRate / pcmBuffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(pcmBuffer.frameLength) * ratio) + 16
        guard let out = AVAudioPCMBuffer(pcmFormat: analyzerFormat, frameCapacity: capacity)
        else { return }

        var served = false
        var err: NSError?
        converter.convert(to: out, error: &err) { _, status in
            if served {
                status.pointee = .noDataNow
                return nil
            }
            served = true
            status.pointee = .haveData
            return pcmBuffer
        }
        if err == nil, out.frameLength > 0 {
            input.yield(AnalyzerInput(buffer: out))
        }
    }
}

/// Local-mic tap. WebRTC never delivers *captured* audio to track renderers
/// (that path only exists for remote tracks), so the "You" stream is fed from
/// the audio-processing module's capture post-processing hook instead.
final class MicCaptureTap: NSObject, LKRTCAudioCustomProcessingDelegate {
    static let shared = MicCaptureTap()
    var stream: SpeechStream?
    private var format: AVAudioFormat?
    private var count = 0

    func audioProcessingInitialize(sampleRate sampleRateHz: Int, channels: Int) {
        print("[tap] capture init \(sampleRateHz)Hz \(channels)ch")
        format = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                               sampleRate: Double(sampleRateHz),
                               channels: AVAudioChannelCount(channels),
                               interleaved: false)
    }

    func audioProcessingProcess(audioBuffer: LKRTCAudioBuffer) {
        count += 1
        if count % 500 == 1 {
            print("[tap] capture buffers n=\(count) stream=\(stream != nil) fmt=\(format != nil)")
        }
        guard let stream, let format,
              let pcm = AVAudioPCMBuffer(pcmFormat: format,
                                         frameCapacity: AVAudioFrameCount(audioBuffer.frames))
        else { return }
        pcm.frameLength = AVAudioFrameCount(audioBuffer.frames)
        for ch in 0..<Int(format.channelCount) {
            memcpy(pcm.floatChannelData![ch],
                   audioBuffer.rawBuffer(forChannel: ch),
                   audioBuffer.frames * MemoryLayout<Float>.size)
        }
        stream.feed(pcmBuffer: pcm)
    }

    func audioProcessingRelease() {
        format = nil
    }
}

/// ADM observer: the audioEngine device module never invokes the APM capture
/// delegate, so tap the engine's input chain directly when it is configured.
final class ADMObserver: NSObject, LKRTCAudioDeviceModuleDelegate {
    static let shared = ADMObserver()

    func audioDeviceModule(_ audioDeviceModule: LKRTCAudioDeviceModule,
                           didReceiveSpeechActivityEvent speechActivityEvent: LKRTCSpeechActivityEvent) {}

    func audioDeviceModule(_ audioDeviceModule: LKRTCAudioDeviceModule,
                           didCreateEngine engine: AVAudioEngine) -> Int { 0 }

    func audioDeviceModule(_ audioDeviceModule: LKRTCAudioDeviceModule,
                           willEnableEngine engine: AVAudioEngine,
                           isPlayoutEnabled: Bool, isRecordingEnabled: Bool) -> Int { 0 }

    func audioDeviceModule(_ audioDeviceModule: LKRTCAudioDeviceModule,
                           willStartEngine engine: AVAudioEngine,
                           isPlayoutEnabled: Bool, isRecordingEnabled: Bool) -> Int { 0 }

    func audioDeviceModule(_ audioDeviceModule: LKRTCAudioDeviceModule,
                           didStopEngine engine: AVAudioEngine,
                           isPlayoutEnabled: Bool, isRecordingEnabled: Bool) -> Int { 0 }

    func audioDeviceModule(_ audioDeviceModule: LKRTCAudioDeviceModule,
                           didDisableEngine engine: AVAudioEngine,
                           isPlayoutEnabled: Bool, isRecordingEnabled: Bool) -> Int { 0 }

    func audioDeviceModule(_ audioDeviceModule: LKRTCAudioDeviceModule,
                           willReleaseEngine engine: AVAudioEngine) -> Int { 0 }

    func audioDeviceModule(_ audioDeviceModule: LKRTCAudioDeviceModule,
                           engine: AVAudioEngine,
                           configureInputFromSource source: AVAudioNode?,
                           toDestination destination: AVAudioNode,
                           format: AVAudioFormat,
                           context: [AnyHashable: Any]) -> Int {
        destination.removeTap(onBus: 0)
        destination.installTap(onBus: 0, bufferSize: 4800, format: nil) { buffer, _ in
            MicCaptureTap.shared.stream?.feed(pcmBuffer: buffer)
        }
        AudioInjector.shared.attach(engine: engine, mixer: destination)
        return 0
    }

    func audioDeviceModule(_ audioDeviceModule: LKRTCAudioDeviceModule,
                           engine: AVAudioEngine,
                           configureOutputFromSource source: AVAudioNode,
                           toDestination destination: AVAudioNode?,
                           format: AVAudioFormat,
                           context: [AnyHashable: Any]) -> Int { 0 }

    func audioDeviceModuleDidUpdateDevices(_ audioDeviceModule: LKRTCAudioDeviceModule) {}
}
