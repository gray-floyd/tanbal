import asyncio
import fractions
import logging
import time

import numpy as np
from av import VideoFrame
from aiortc import VideoStreamTrack
from picamera2 import Picamera2

logger = logging.getLogger(__name__)

VIDEO_CLOCK_RATE = 90000


class CameraTrack(VideoStreamTrack):
    kind = "video"

    def __init__(self, width: int = 640, height: int = 480, framerate: int = 15):
        super().__init__()
        self.width = width
        self.height = height
        self.framerate = framerate
        self._interval = 1.0 / framerate
        self._pts_step = int(VIDEO_CLOCK_RATE / framerate)
        self._time_base = fractions.Fraction(1, VIDEO_CLOCK_RATE)
        self._camera: Picamera2 | None = None
        self._enabled = True
        self._black = np.zeros((height, width, 3), dtype=np.uint8)
        self._pts = 0
        self._next_frame_at: float | None = None

    def _open(self) -> Picamera2:
        cam = Picamera2()
        cam.configure(
            cam.create_video_configuration(
                main={"size": (self.width, self.height), "format": "RGB888"},
                controls={"FrameRate": float(self.framerate)},
                buffer_count=4,
            )
        )
        cam.start()
        return cam

    def _close_sync(self):
        if self._camera:
            try:
                self._camera.stop()
                self._camera.close()
            except Exception as e:
                logger.warning("Camera close error: %s", e)
            self._camera = None

    async def _pace(self):
        # Self-correcting frame pacing. Sleeps to hit the target frame interval,
        # but resyncs when behind so it can NEVER busy-spin (the bug that killed
        # us: next_timestamp's fixed 30fps clock drifted seconds behind wall-clock
        # while the camera captured slower, then spun at disable).
        now = time.monotonic()
        if self._next_frame_at is None:
            self._next_frame_at = now
        delay = self._next_frame_at - now
        if delay > 0:
            await asyncio.sleep(delay)
            self._next_frame_at += self._interval
        else:
            # behind schedule — resync instead of firing a burst
            self._next_frame_at = now + self._interval

    async def recv(self) -> VideoFrame:
        await self._pace()
        loop = asyncio.get_event_loop()

        if not self._enabled:
            if self._camera is not None:
                await loop.run_in_executor(None, self._close_sync)
            array = self._black
        else:
            if self._camera is None:
                self._camera = await loop.run_in_executor(None, self._open)
            try:
                array = await loop.run_in_executor(None, self._camera.capture_array)
            except Exception as e:
                logger.error("Camera capture error: %s", e)
                await loop.run_in_executor(None, self._close_sync)
                array = self._black

        frame = VideoFrame.from_ndarray(array, format="rgb24")
        frame.pts = self._pts
        frame.time_base = self._time_base
        self._pts += self._pts_step
        return frame

    def enable(self):
        self._enabled = True

    def stop(self):
        # Only flip the flag — camera closes safely on the next recv() call.
        self._enabled = False

    def shutdown(self):
        self._enabled = False
        self._close_sync()
