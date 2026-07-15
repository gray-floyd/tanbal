import AVFoundation
import LiveKitWebRTC
import SwiftUI

struct ContentView: View {
    @StateObject private var client = WebRTCClient()
    @StateObject private var transcript = TranscriptStore()
    @StateObject private var agent = TanbalAgent()
    @State private var videoTrack: LKRTCVideoTrack?
    @State private var teleop = false
    @State private var listenOn = false        // hear the doll on the phone
    @State private var robotMic = false        // doll's ears (device_mic) — default off
    @State private var robotSpeaker = false    // doll's voice (device_speaker) — default off
    @State private var tanbalOpen = false
    @State private var confirmShutdown = false

    private let zinc900 = Color(white: 0.09)
    private let zinc700 = Color(white: 0.24)
    private let zinc500 = Color(white: 0.42)
    private let zinc600 = Color(white: 0.32)

    var body: some View {
        VStack(spacing: 0) {
            // battery left; Tanbal (doll), Listen, power on the right
            HStack {
                BatteryView()
                Spacer()
                // Tanbal (doll) controls — AI, Speaker, Mic — behind the icon.
                Button {
                    tanbalOpen = true
                } label: {
                    Image(systemName: "teddybear.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(agent.enabled ? .orange : zinc500)
                        .frame(width: 32, height: 32)
                }
                // Listen = hear the doll on the phone. Headphones = "you", so it
                // never reads as the doll's speaker.
                Button {
                    listenOn.toggle()
                    client.setListenEnabled(listenOn)
                } label: {
                    Image(systemName: "headphones")
                        .font(.system(size: 16))
                        .foregroundStyle(listenOn ? .green : zinc500)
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

            // Heads-up when an action can't do anything because the doll side is off.
            if teleop && !robotSpeaker {
                warningBar("Doll speaker is off — you won't be heard") {
                    robotSpeaker = true; client.setDeviceSpeaker(true)
                }
            } else if listenOn && !robotMic {
                warningBar("Doll mic is off — nothing to hear") {
                    robotMic = true; client.setDeviceMic(true)
                }
            }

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
        .sheet(isPresented: $tanbalOpen) { tanbalSheet }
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
            // Sync the doll's mic/speaker to the current toggles (server defaults on).
            client.setDeviceMic(robotMic)
            client.setDeviceSpeaker(robotSpeaker)
        }
    }

    // Tanbal (doll) controls: AI reply mode + the doll's own mic/speaker.
    private var tanbalSheet: some View {
        VStack(spacing: 12) {
            Capsule().fill(zinc700).frame(width: 40, height: 4).padding(.top, 10)
            Text("Tanbal").font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
            toggleRow("AI", "Replies + speaks", isOn: $agent.enabled)
            toggleRow("Speaker", "Doll's voice",
                      isOn: Binding(get: { robotSpeaker },
                                    set: { robotSpeaker = $0; client.setDeviceSpeaker($0) }))
            toggleRow("Mic", "Doll's ears",
                      isOn: Binding(get: { robotMic },
                                    set: { robotMic = $0; client.setDeviceMic($0) }))
            Spacer()
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.ignoresSafeArea())
        .presentationDetents([.height(320)])
        .presentationBackground(Color.black)
    }

    // Amber, tappable heads-up shown only during a contradictory state.
    private func warningBar(_ text: String, fix: @escaping () -> Void) -> some View {
        Button(action: fix) {
            HStack(spacing: 6) {
                Circle().fill(.orange).frame(width: 6, height: 6)
                Text(text).font(.system(size: 12))
                Text("Turn on").font(.system(size: 12, weight: .semibold)).underline()
            }
            .foregroundStyle(.orange)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Capsule().fill(Color.orange.opacity(0.15)))
        }
        .padding(.bottom, 4)
    }

    private func toggleRow(_ title: String, _ sub: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 15, weight: .medium)).foregroundStyle(.white)
                Text(sub).font(.system(size: 12)).foregroundStyle(zinc500)
            }
        }
        .tint(.green)
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 12).fill(zinc900))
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
