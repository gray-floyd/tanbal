import AVFoundation
import Combine
import Foundation
import LiveKitWebRTC

enum ConnectionState: String {
    case idle = "Idle"
    case connecting = "Connecting…"
    case connected = "Live"
    case failed = "Failed"
}

/// Counts decoded frames alongside the on-screen renderer so the UI can show
/// real fps (mirrors the web frontend's currentTime-watcher).
final class FrameCounter: NSObject, LKRTCVideoRenderer {
    private var frames = 0
    private var windowStart = Date()
    var onFps: ((Int) -> Void)?

    func setSize(_ size: CGSize) {}

    func renderFrame(_ frame: LKRTCVideoFrame?) {
        guard frame != nil else { return }
        frames += 1
        let elapsed = Date().timeIntervalSince(windowStart)
        if elapsed >= 1.0 {
            let fps = Int((Double(frames) / elapsed).rounded())
            frames = 0
            windowStart = Date()
            DispatchQueue.main.async { [onFps] in onFps?(fps) }
        }
    }
}

final class WebRTCClient: NSObject, ObservableObject {
    @Published var state: ConnectionState = .idle
    @Published var fps: Int = 0

    let frameCounter = FrameCounter()
    private(set) var remoteVideoTrack: LKRTCVideoTrack?
    private var remoteAudioTrack: LKRTCAudioTrack?
    private var localAudioTrack: LKRTCAudioTrack?

    /// Set by the UI. Also drives transcription gating: while teleop speaks
    /// through the doll's speaker, the doll-mic ("Other") stream is discarded
    /// (half-duplex — the Whisplay has no echo cancellation).
    private(set) var teleopActive = false

    // Transcription taps (created in startTranscription).
    private var youStream: SpeechStream?
    private var otherStream: SpeechStream?

    // Capture post-processing is the only way to tap the LOCAL mic (track
    // renderers only fire for remote tracks) — it feeds the "You" transcriber.
    private static let audioProcessing = LKRTCDefaultAudioProcessingModule(
        config: nil,
        capturePostProcessingDelegate: MicCaptureTap.shared,
        renderPreProcessingDelegate: nil)

    private static let factory: LKRTCPeerConnectionFactory = {
        LKRTCInitializeSSL()
        return LKRTCPeerConnectionFactory(
            audioDeviceModuleType: .audioEngine,  // required: capture post-processing (mic tap) only runs in the AVAudioEngine ADM
            bypassVoiceProcessing: false,
            encoderFactory: LKRTCDefaultVideoEncoderFactory(),
            decoderFactory: LKRTCDefaultVideoDecoderFactory(),
            audioProcessingModule: audioProcessing)
    }()

    private var pc: LKRTCPeerConnection?
    private var gatheringDone: CheckedContinuation<Void, Never>?
    var onRemoteVideoTrack: ((LKRTCVideoTrack) -> Void)?
    /// Fires with each finalized utterance from the doll's mic (AI trigger).
    var onOtherFinal: ((String) -> Void)?

    override init() {
        super.init()
        frameCounter.onFps = { [weak self] in self?.fps = $0 }
        // Tap the engine input chain for the "You" transcriber (observer is a
        // weak property on the ADM; ADMObserver.shared keeps it alive).
        Self.factory.audioDeviceModule.observer = ADMObserver.shared
    }

    func connect() async {
        await MainActor.run { state = .connecting }
        do {
            configureAudioSession()

            let config = LKRTCConfiguration()
            config.sdpSemantics = .unifiedPlan
            config.iceServers = [LKRTCIceServer(urlStrings: ["stun:stun.l.google.com:19302"])]
            let pc = Self.factory.peerConnection(
                with: config,
                constraints: LKRTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil),
                delegate: self)!
            self.pc = pc

            // Same m-lines as the web client: audio sendrecv (mic both ways),
            // video recvonly.
            let audioSource = Self.factory.audioSource(
                with: LKRTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil))
            let mic = Self.factory.audioTrack(with: audioSource, trackId: "mic0")
            mic.isEnabled = false  // silence until teleop or TTS (see applyUpstream)
            localAudioTrack = mic
            Self.factory.audioDeviceModule.setMicrophoneMuted(true)
            let audioInit = LKRTCRtpTransceiverInit()
            audioInit.direction = .sendRecv
            pc.addTransceiver(with: mic, init: audioInit)

            let videoInit = LKRTCRtpTransceiverInit()
            videoInit.direction = .recvOnly
            pc.addTransceiver(of: .video, init: videoInit)

            let offer = try await pc.offer(
                for: LKRTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil))
            try await pc.setLocalDescription(offer)

            // Non-trickle server: wait for all ICE candidates first.
            if pc.iceGatheringState != .complete {
                await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                    gatheringDone = c
                }
            }

            guard let local = pc.localDescription else { throw URLError(.unknown) }
            let answer = try await postOffer(sdp: local.sdp)
            try await pc.setRemoteDescription(
                LKRTCSessionDescription(type: .answer, sdp: answer))
        } catch {
            print("connect failed: \(error)")
            await MainActor.run { state = .failed }
        }
    }

    /// Wire both STT taps into the given store. Call before connect().
    func startTranscription(into store: TranscriptStore) {
        let you = SpeechStream(name: "you") { text, isFinal in
            Task { @MainActor in store.update(.you, text: text, isFinal: isFinal) }
        }
        you.gate = { [weak self] in self?.teleopActive == true }
        you.start()
        youStream = you
        MicCaptureTap.shared.stream = you

        let other = SpeechStream(name: "other") { [weak self] text, isFinal in
            Task { @MainActor in
                store.update(.other, text: text, isFinal: isFinal)
                if isFinal { self?.onOtherFinal?(text) }
            }
        }
        // Half-duplex: ignore the doll mic while anyone speaks through the
        // doll's speaker (teleop or Tanbal's TTS) — it hears itself.
        other.gate = { [weak self] in
            self?.teleopActive == false && !AudioInjector.shared.isPlaying
        }
        other.start()
        otherStream = other

        remoteAudioTrack?.add(other)
    }

    private func postOffer(sdp: String) async throws -> String {
        var req = Config.request("offer")
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["sdp": sdp, "type": "offer"])
        req.timeoutInterval = 25
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let answer = json["sdp"] as? String else {
            throw URLError(.badServerResponse)
        }
        return answer
    }

    private func configureAudioSession() {
        let session = LKRTCAudioSession.sharedInstance()
        session.lockForConfiguration()
        try? session.setCategory(.playAndRecord, with: [.defaultToSpeaker, .allowBluetooth])
        try? session.setMode(.videoChat)
        session.unlockForConfiguration()
    }

    /// WebRTC reconfigures the audio session when its audio unit starts
    /// (voice-chat -> earpiece), so re-route to the loudspeaker after connect.
    func routeToSpeaker() {
        let session = LKRTCAudioSession.sharedInstance()
        session.lockForConfiguration()
        try? session.overrideOutputAudioPort(.speaker)
        session.unlockForConfiguration()
    }

    // MARK: controls

    /// PHONE side: whether you hear the doll on the phone (Listen). Off by
    /// default — the transcript is enough. Kept so teleop's temporary mute
    /// doesn't override the user's choice.
    private var listenWanted = false

    private var ttsActive = false

    func setMicEnabled(_ on: Bool) {  // teleop: phone mic -> doll speaker
        teleopActive = on
        if on { AudioInjector.shared.stop() }  // barge-in: human takes the doll's mouth
        applyUpstream()
        applyRemotePlayback()
        // The doll's speaker is its own toggle now (see setDeviceSpeaker); teleop
        // no longer forces it — if you muted the doll, teleop stays muted there.
    }

    /// Playback-only mute via source volume: disabling the track would also
    /// starve the transcription renderer. Muted while teleoping (the doll mic
    /// carries your own voice back — echo) or when Listen is off.
    private func applyRemotePlayback() {
        remoteAudioTrack?.source.volume = (listenWanted && !teleopActive) ? 1.0 : 0.0
    }

    /// Called by the agent around TTS playback.
    func setTTSActive(_ on: Bool) {
        ttsActive = on
        applyUpstream()
    }

    /// Hard rule: NOTHING is sent to the doll unless teleop is held or TTS is
    /// playing. Track-level disable guarantees silence (ADM mic mute alone can
    /// leak room audio picked up by the phone -> echo from the doll speaker).
    private func applyUpstream() {
        localAudioTrack?.isEnabled = teleopActive || ttsActive
        Self.factory.audioDeviceModule.setMicrophoneMuted(!teleopActive)
    }

    /// PHONE side: hear the doll on the phone (playback only — no device control).
    func setListenEnabled(_ on: Bool) {
        listenWanted = on
        applyRemotePlayback()
    }

    /// ROBOT side: the doll's own hardware (server mutes the matching branch).
    func setDeviceMic(_ on: Bool) { sendControl(["device_mic": on]) }
    func setDeviceSpeaker(_ on: Bool) { sendControl(["device_speaker": on]) }

    private func sendControl(_ payload: [String: Any]) {
        var req = Config.request("control")
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        URLSession.shared.dataTask(with: req).resume()  // best-effort
    }
}

extension WebRTCClient: LKRTCPeerConnectionDelegate {
    func peerConnection(_ peerConnection: LKRTCPeerConnection,
                        didChange newState: LKRTCIceGatheringState) {
        if newState == .complete {
            gatheringDone?.resume()
            gatheringDone = nil
        }
    }

    func peerConnection(_ peerConnection: LKRTCPeerConnection,
                        didChange newState: LKRTCPeerConnectionState) {
        let mapped: ConnectionState
        switch newState {
        case .new: mapped = .idle
        case .connecting: mapped = .connecting
        case .connected: mapped = .connected
        case .disconnected, .failed: mapped = .failed
        case .closed: mapped = .idle
        @unknown default: mapped = .idle
        }
        DispatchQueue.main.async {
            self.state = mapped
            if mapped == .connected {
                // after WebRTC's audio unit has claimed the session
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    self.routeToSpeaker()
                }
            }
        }
    }

    func peerConnection(_ peerConnection: LKRTCPeerConnection, didAdd rtpReceiver: LKRTCRtpReceiver,
                        streams mediaStreams: [LKRTCMediaStream]) {
        if let video = rtpReceiver.track as? LKRTCVideoTrack {
            remoteVideoTrack = video
            video.add(frameCounter)
            DispatchQueue.main.async { self.onRemoteVideoTrack?(video) }
        } else if let audio = rtpReceiver.track as? LKRTCAudioTrack {
            remoteAudioTrack = audio
            applyRemotePlayback()
            if let other = otherStream { audio.add(other) }
        }
    }

    // Unused delegate requirements.
    func peerConnection(_ peerConnection: LKRTCPeerConnection, didChange stateChanged: LKRTCSignalingState) {}
    func peerConnection(_ peerConnection: LKRTCPeerConnection, didAdd stream: LKRTCMediaStream) {}
    func peerConnection(_ peerConnection: LKRTCPeerConnection, didRemove stream: LKRTCMediaStream) {}
    func peerConnectionShouldNegotiate(_ peerConnection: LKRTCPeerConnection) {}
    func peerConnection(_ peerConnection: LKRTCPeerConnection, didChange newState: LKRTCIceConnectionState) {}
    func peerConnection(_ peerConnection: LKRTCPeerConnection, didGenerate candidate: LKRTCIceCandidate) {}
    func peerConnection(_ peerConnection: LKRTCPeerConnection, didRemove candidates: [LKRTCIceCandidate]) {}
    func peerConnection(_ peerConnection: LKRTCPeerConnection, didOpen dataChannel: LKRTCDataChannel) {}
}
