import asyncio
import logging

from aiortc import RTCPeerConnection, RTCSessionDescription, MediaStreamTrack
from aiortc.contrib.media import MediaRelay

from .camera import CameraTrack
from .audio import MicTrack, SpeakerSink

logger = logging.getLogger(__name__)


class WebRTCManager:
    def __init__(self, width: int = 640, height: int = 480, framerate: int = 15,
                 mic_gain: float = 2.0):
        self._camera = CameraTrack(width=width, height=height, framerate=framerate)
        self._mic = MicTrack(gain=mic_gain)
        self._relay = MediaRelay()
        self._peers: dict[str, RTCPeerConnection] = {}
        self._speaker_enabled = True

    async def handle_offer(self, sdp: str, sdp_type: str) -> dict:
        pc = RTCPeerConnection()
        peer_id = str(id(pc))
        self._peers[peer_id] = pc

        pc.addTrack(self._relay.subscribe(self._camera))
        pc.addTrack(self._relay.subscribe(self._mic))

        @pc.on("track")
        async def on_track(track: MediaStreamTrack):
            if track.kind == "audio":
                asyncio.ensure_future(_pipe_to_speaker(track, SpeakerSink(), lambda: self._speaker_enabled))

        @pc.on("connectionstatechange")
        async def on_state():
            state = pc.connectionState
            logger.info("peer %s → %s", peer_id, state)
            if state in ("failed", "closed"):
                await pc.close()
                self._peers.pop(peer_id, None)

        await pc.setRemoteDescription(RTCSessionDescription(sdp=sdp, type=sdp_type))
        answer = await pc.createAnswer()
        await pc.setLocalDescription(answer)
        return {"sdp": pc.localDescription.sdp, "type": pc.localDescription.type}

    async def apply_control(
        self,
        camera: bool | None = None,
        device_mic: bool | None = None,
        device_speaker: bool | None = None,
    ):
        if camera is not None:
            if camera:
                self._camera.enable()
            else:
                self._camera.stop()
        if device_mic is not None and not device_mic:
            self._mic.stop()
        if device_speaker is not None:
            self._speaker_enabled = device_speaker

    async def shutdown(self):
        for pc in list(self._peers.values()):
            await pc.close()
        self._camera.shutdown()
        self._mic.stop()


async def _pipe_to_speaker(track: MediaStreamTrack, sink: SpeakerSink, enabled):
    written = 0
    try:
        while True:
            frame = await track.recv()
            if not enabled():
                continue  # speaker muted — drop the (silent) frame
            await sink.write(frame)
            written += 1
            if written % 100 == 0:
                logger.info("wrote %d browser audio frames to speaker", written)
    except Exception as e:
        logger.exception("speaker pipe stopped after %d frames: %s", written, e)
    finally:
        sink.stop()
