import asyncio
import fractions
import logging

import alsaaudio
import numpy as np
from av import AudioFrame
from av.audio.resampler import AudioResampler
from aiortc import AudioStreamTrack

logger = logging.getLogger(__name__)


SAMPLE_RATE = 48000
CHANNELS = 1
PERIOD_SIZE = 960  # 20ms at 48kHz — standard WebRTC frame size
ALSA_DEVICE = "plughw:1,0"


def setup_capture_mixer(card: str = "1"):
    """Balanced analog capture gain — moderate PGA with the noisy input-boost
    stage kept at the vendor default (+20dB), not maxed. Maxing the boost or
    the PGA amplifies the electret mic's noise floor into constant hiss. A
    small digital make-up gain is applied on top in MicTrack. Values track the
    vendor's own test.py reference. Safe to call on every startup."""
    import subprocess
    cmds = [
        ["amixer", "-c", card, "cset", "name=mic", "70"],
        ["amixer", "-c", card, "sset", "Left Input Mixer Boost", "on"],
        ["amixer", "-c", card, "sset", "Right Input Mixer Boost", "on"],
        ["amixer", "-c", card, "sset", "Capture", "48"],
        ["amixer", "-c", card, "sset", "Left Input Boost Mixer LINPUT1", "2"],
        ["amixer", "-c", card, "sset", "Right Input Boost Mixer RINPUT1", "2"],
    ]
    for c in cmds:
        try:
            subprocess.run(c, check=False, capture_output=True, timeout=5)
        except Exception as e:
            logger.warning("mixer setup cmd failed %s: %s", c, e)


class MicTrack(AudioStreamTrack):
    kind = "audio"

    def __init__(self, device: str = ALSA_DEVICE, gain: float = 2.0):
        super().__init__()
        self._device = device
        self._gain = gain
        self._capture: alsaaudio.PCM | None = None
        self._pts = 0

    def _open(self) -> alsaaudio.PCM:
        pcm = alsaaudio.PCM(alsaaudio.PCM_CAPTURE, alsaaudio.PCM_NORMAL, device=self._device)
        pcm.setchannels(CHANNELS)
        pcm.setrate(SAMPLE_RATE)
        pcm.setformat(alsaaudio.PCM_FORMAT_S16_LE)
        pcm.setperiodsize(PERIOD_SIZE)
        return pcm

    async def recv(self) -> AudioFrame:
        if self._capture is None:
            loop = asyncio.get_event_loop()
            self._capture = await loop.run_in_executor(None, self._open)

        loop = asyncio.get_event_loop()
        length, data = await loop.run_in_executor(None, self._capture.read)

        if length < 1 or not data:
            data = bytes(PERIOD_SIZE * 2)

        samples = np.frombuffer(data, dtype=np.int16)
        if self._gain != 1.0:
            # digital make-up gain (analog PGA is already near max); clip to int16
            samples = np.clip(samples.astype(np.int32) * self._gain, -32768, 32767).astype(np.int16)
        samples = samples.reshape(1, -1)
        frame = AudioFrame.from_ndarray(samples, format="s16", layout="mono")
        frame.sample_rate = SAMPLE_RATE
        frame.time_base = fractions.Fraction(1, SAMPLE_RATE)
        frame.pts = self._pts
        self._pts += frame.samples
        return frame

    def stop(self):
        if self._capture:
            self._capture.close()
            self._capture = None


class SpeakerSink:
    def __init__(self, device: str = ALSA_DEVICE):
        self._device = device
        self._playback: alsaaudio.PCM | None = None
        self._resampler: AudioResampler | None = None

    def _open(self) -> alsaaudio.PCM:
        pcm = alsaaudio.PCM(alsaaudio.PCM_PLAYBACK, alsaaudio.PCM_NORMAL, device=self._device)
        pcm.setchannels(CHANNELS)
        pcm.setrate(SAMPLE_RATE)
        pcm.setformat(alsaaudio.PCM_FORMAT_S16_LE)
        pcm.setperiodsize(PERIOD_SIZE)
        return pcm

    async def write(self, frame: AudioFrame):
        loop = asyncio.get_event_loop()
        if self._playback is None:
            self._playback = await loop.run_in_executor(None, self._open)
            logger.info("SpeakerSink opened %s", self._device)

        # Resample/format-convert incoming browser audio to our ALSA format.
        if self._resampler is None:
            self._resampler = AudioResampler(format="s16", layout="mono", rate=SAMPLE_RATE)
        frames = self._resampler.resample(frame)

        for f in frames:
            arr = f.to_ndarray()
            if arr.dtype != np.int16:
                arr = (arr * 32767).astype(np.int16)
            await loop.run_in_executor(None, self._playback.write, arr.tobytes())

    def stop(self):
        if self._playback:
            self._playback.close()
            self._playback = None
