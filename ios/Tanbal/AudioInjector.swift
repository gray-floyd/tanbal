import AVFoundation

/// Plays TTS audio INTO the WebRTC upstream: a player node attached to the
/// capture engine's input mixer, so Tanbal's voice leaves through the same
/// audio track teleop uses and comes out of the doll's speaker. The device
/// stays a dumb peripheral.
///
/// NOTE: the node is attached per playback (connected with the file's own
/// format). A persistent pre-connected node crashes on schedule; the small
/// audible tick on the phone at attach time is the accepted trade-off.
final class AudioInjector {
    static let shared = AudioInjector()

    private weak var engine: AVAudioEngine?
    private weak var mixer: AVAudioNode?
    private var current: AVAudioPlayerNode?
    private(set) var isPlaying = false

    /// Called from ADMObserver whenever the engine input chain is (re)built.
    func attach(engine: AVAudioEngine, mixer: AVAudioNode) {
        self.engine = engine
        self.mixer = mixer
    }

    /// Play a WAV blob and wait until it has fully played out.
    func play(_ wav: Data) async {
        guard let engine, let mixer, engine.isRunning else {
            print("[inject] engine not ready")
            return
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("tanbal-tts.wav")
        do {
            try wav.write(to: url)
            let file = try AVAudioFile(forReading: url)
            guard file.length > 0 else { return }

            // Connect with the FILE's format — the mixer resamples per input.
            let node = AVAudioPlayerNode()
            engine.attach(node)
            engine.connect(node, to: mixer, format: file.processingFormat)
            current = node
            isPlaying = true

            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                node.scheduleFile(file, at: nil, completionCallbackType: .dataPlayedBack) { _ in
                    done.resume()
                }
                node.play()
            }
            node.stop()
            engine.detach(node)
        } catch {
            print("[inject] play failed: \(error)")
        }
        current = nil
        isPlaying = false
    }

    /// Teleop barge-in: human takes the doll's mouth immediately.
    func stop() {
        current?.stop()
        isPlaying = false
    }
}
