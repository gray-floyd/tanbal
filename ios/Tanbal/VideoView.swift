import LiveKitWebRTC
import SwiftUI

/// Metal-backed remote video renderer, aspect-fill like the web <video object-cover>.
struct VideoView: UIViewRepresentable {
    let track: LKRTCVideoTrack?

    func makeUIView(context: Context) -> LKRTCMTLVideoView {
        let view = LKRTCMTLVideoView()
        view.videoContentMode = .scaleAspectFill
        view.clipsToBounds = true
        return view
    }

    func updateUIView(_ view: LKRTCMTLVideoView, context: Context) {
        if let track, context.coordinator.attached !== track {
            context.coordinator.attached?.remove(view)
            track.add(view)
            context.coordinator.attached = track
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var attached: LKRTCVideoTrack?
    }
}
