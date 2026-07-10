import AVFoundation
import LiveKitWebRTC
import SwiftUI

struct ContentView: View {
    @StateObject private var client = WebRTCClient()
    @StateObject private var transcript = TranscriptStore()
    @StateObject private var agent = TanbalAgent()
    @State private var videoTrack: LKRTCVideoTrack?
    @State private var teleop = false
    @State private var speakerOn = false
    @State private var confirmShutdown = false

    private let zinc900 = Color(white: 0.09)
    private let zinc700 = Color(white: 0.24)
    private let zinc500 = Color(white: 0.42)
    private let zinc600 = Color(white: 0.32)

    var body: some View {
        VStack(spacing: 0) {
            // battery top-left, speaker toggle top-right
            HStack {
                BatteryView()
                Spacer()
                // Tanbal AI: off = transcript only; on = replies + speaks.
                Button {
                    agent.enabled.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(agent.enabled ? Color.orange : zinc500)
                            .frame(width: 6, height: 6)
                        Text("Tanbal")
                            .font(.system(size: 13, weight: .semibold))
                        Text(agent.enabled ? "On" : "Off")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(agent.enabled ? .orange : zinc600)
                    }
                    .foregroundStyle(agent.enabled ? .orange : zinc500)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(agent.enabled ? Color.orange.opacity(0.15) : zinc900))
                }
                Spacer()
                Button {
                    speakerOn.toggle()
                    client.setSpeakerEnabled(speakerOn)
                } label: {
                    Image(systemName: speakerOn ? "speaker.wave.2.fill" : "speaker.slash.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(zinc500)
                        .frame(width: 32, height: 32)
                }
                Button {
                    confirmShutdown = true
                } label: {
                    Image(systemName: "power")
                        .font(.system(size: 15))
                        .foregroundStyle(zinc600)
                        .frame(width: 32, height: 32)
                }
                .confirmationDialog("Shut down Tanbal?", isPresented: $confirmShutdown,
                                    titleVisibility: .visible) {
                    Button("Shut Down", role: .destructive) {
                        Task {
                            var req = Config.request("shutdown")
                            req.httpMethod = "POST"
                            _ = try? await URLSession.shared.data(for: req)
                        }
                    }
                }
            }
            .padding(.bottom, 32)

            // 4:3 video frame with rounded corners
            ZStack {
                RoundedRectangle(cornerRadius: 12).fill(zinc900)
                VideoView(track: videoTrack)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                if client.state != .connected {
                    Text(client.state.rawValue)
                        .font(.system(size: 14))
                        .foregroundStyle(zinc500)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(zinc900)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
            }
            .aspectRatio(4.0 / 3.0, contentMode: .fit)

            // fps left, status dot + label right
            HStack {
                Text(client.state == .connected ? "\(client.fps) fps" : "—")
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(zinc600)
                Spacer()
                HStack(spacing: 6) {
                    Circle().fill(statusColor).frame(width: 6, height: 6)
                    Text(client.state.rawValue)
                        .font(.system(size: 12))
                        .foregroundStyle(zinc600)
                }
            }
            .padding(.horizontal, 4)
            .padding(.top, 6)

            transcriptPane
                .padding(.top, 12)

            // Push-to-talk: hold to speak through the doll, release to hand
            // back to the AI. Mic glyph + press feedback conveys the hold.
            HStack(spacing: 8) {
                Image(systemName: teleop ? "mic.fill" : "mic")
                    .font(.system(size: 16, weight: .semibold))
                Text(teleop ? "Teleoping" : "Teleop")
            }
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(teleop ? .white : zinc500)
            .padding(.horizontal, 28)
            .padding(.vertical, 14)
            .background(Capsule().fill(teleop ? Color.red.opacity(0.85) : zinc900))
            .scaleEffect(teleop ? 1.08 : 1.0)
            .animation(.spring(duration: 0.15), value: teleop)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard !teleop, client.state == .connected else { return }
                        teleop = true
                        client.setMicEnabled(true)
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    }
                    .onEnded { _ in
                        guard teleop else { return }
                        teleop = false
                        client.setMicEnabled(false)
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    }
            )
            .opacity(client.state != .connected ? 0.3 : 1)
            .padding(.vertical, 16)
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .frame(maxWidth: 390)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.ignoresSafeArea())
        .task {
            await Config.resolve()  // LAN direct or ngrok tunnel + auth
            client.onRemoteVideoTrack = { videoTrack = $0 }
            agent.store = transcript
            agent.client = client
            client.onOtherFinal = { _ in Task { @MainActor in agent.handleUtterance() } }
            _ = await withCheckedContinuation { c in
                AVAudioApplication.requestRecordPermission { c.resume(returning: $0) }
            }
            client.startTranscription(into: transcript)
            await client.connect()
        }
    }

    private var transcriptPane: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(transcript.entries) { entry in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.speaker.rawValue)
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(speakerColor(entry.speaker))
                            Text(entry.text)
                                .font(.system(size: 14))
                                .foregroundStyle(entry.isFinal ? .white : zinc500)
                        }
                        .id(entry.id)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(12)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 12).fill(zinc900.opacity(0.6)))
            .onChange(of: transcript.entries.last?.text) {
                if let last = transcript.entries.last {
                    withAnimation(.easeOut(duration: 0.15)) {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
        }
    }

    private func speakerColor(_ s: Speaker) -> Color {
        switch s {
        case .tanbal: return .orange
        case .other: return zinc500
        case .you: return .green
        }
    }

    private var statusColor: Color {
        switch client.state {
        case .idle: return zinc500
        case .connecting: return .yellow
        case .connected: return .green
        case .failed: return .red
        }
    }
}
