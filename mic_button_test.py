#!/usr/bin/env python3
"""Minimal mic capture test mirroring Whisplay test.py's mic step, with
on-screen status feedback.

HOLD the Whisplay button, speak, then release. Recording runs while the
button is held; on release it saves the WAV and prints/says the peak
amplitude so we can tell if real audio was captured.

Screen: STARTED -> RECORDING -> SAVING -> DONE
Output: /tmp/mic_button.wav
"""
import os
import signal
import struct
import subprocess
import sys
import threading
import wave

import numpy as np
from PIL import Image, ImageDraw, ImageFont

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
RUNTIME_DIR = os.path.abspath(os.path.join(SCRIPT_DIR, "..", "Whisplay", "runtime"))
if RUNTIME_DIR not in sys.path:
    sys.path.append(RUNTIME_DIR)

from whisplay_client import create_whisplay_hardware  # noqa: E402

OUT_PATH = "/tmp/mic_button.wav"
CAPTURE_DEVICE = "plughw:CARD=whisplaysound"
MAX_SECONDS = 15


def _load_font(size):
    for path in (
        "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf",
        "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
    ):
        if os.path.exists(path):
            return ImageFont.truetype(path, size)
    return ImageFont.load_default()


def setup_mixer(card="1"):
    """Exact mixer setup from Whisplay test.py _setup_mixer."""
    cmds = [
        ["amixer", "-c", card, "cset", "name=speaker", "80"],
        ["amixer", "-c", card, "cset", "name=mic", "50"],
        ["amixer", "-c", card, "sset", "Left Output Mixer PCM", "on"],
        ["amixer", "-c", card, "sset", "Right Output Mixer PCM", "on"],
        ["amixer", "-c", card, "sset", "Speaker", "121"],
        ["amixer", "-c", card, "sset", "Playback", "230"],
        ["amixer", "-c", card, "sset", "Left Input Mixer Boost", "on"],
        ["amixer", "-c", card, "sset", "Right Input Mixer Boost", "on"],
        ["amixer", "-c", card, "sset", "Capture", "45"],
        ["amixer", "-c", card, "sset", "ADC PCM", "195"],
        ["amixer", "-c", card, "sset", "Left Input Boost Mixer LINPUT1", "2"],
        ["amixer", "-c", card, "sset", "Right Input Boost Mixer RINPUT1", "2"],
    ]
    for c in cmds:
        subprocess.run(c, check=False, capture_output=True, timeout=5)


class MicButtonTest:
    def __init__(self):
        self.board = create_whisplay_hardware(
            app_id="mic-button-test",
            display_name="Mic Test",
            icon="M",
            use_daemon_default_log=True,
        )
        self.board.set_backlight(80)
        self.w = self.board.LCD_WIDTH
        self.h = self.board.LCD_HEIGHT
        self.title_font = _load_font(34)
        self.sub_font = _load_font(18)
        self.proc = None
        self.lock = threading.Lock()
        self.done = threading.Event()
        self.recorded = False

    def show(self, title, subtitle="", bg=(20, 28, 40), fg=(255, 255, 255)):
        img = Image.new("RGB", (self.w, self.h), bg)
        draw = ImageDraw.Draw(img)
        tb = draw.textbbox((0, 0), title, font=self.title_font)
        draw.text(((self.w - (tb[2] - tb[0])) / 2, self.h / 2 - 40),
                  title, fill=fg, font=self.title_font)
        if subtitle:
            sb = draw.textbbox((0, 0), subtitle, font=self.sub_font)
            draw.text(((self.w - (sb[2] - sb[0])) / 2, self.h / 2 + 10),
                      subtitle, fill=(200, 210, 220), font=self.sub_font)
        arr = np.asarray(img, dtype=np.uint16)
        val = (((arr[:, :, 0] & 0xF8) << 8) |
               ((arr[:, :, 1] & 0xFC) << 3) |
               (arr[:, :, 2] >> 3)).astype(">u2")
        self.board.draw_image(0, 0, self.w, self.h, val.tobytes())

    def on_press(self):
        with self.lock:
            if self.proc is not None:
                return
            print(">>> button DOWN — recording (speak now)...")
            self.board.set_rgb(255, 0, 0)
            self.show("RECORDING", "speak now", bg=(120, 20, 20))
            self.proc = subprocess.Popen(
                ["arecord", "-D", CAPTURE_DEVICE, "-f", "S16_LE",
                 "-r", "48000", "-c", "2", "-t", "wav",
                 "-d", str(MAX_SECONDS), OUT_PATH],
                stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            )

    def on_release(self):
        with self.lock:
            if self.proc is None:
                return
            print("<<< button UP — saving.")
            self.board.set_rgb(255, 140, 0)
            self.show("SAVING", "", bg=(90, 60, 0))
            if self.proc.poll() is None:
                self.proc.send_signal(signal.SIGINT)
            self.proc.wait()
            self.proc = None
            self.recorded = True
        self.done.set()

    def run(self):
        setup_mixer()
        self.board.on_button_press(self.on_press)
        self.board.on_button_release(self.on_release)
        self.show("STARTED", "hold button + speak", bg=(20, 40, 80))
        print("Ready. HOLD the Whisplay button, speak, then release.")
        self.done.wait(timeout=120)
        if not self.recorded:
            self.show("TIMEOUT", "no button press", bg=(80, 30, 0))
            print("No button press detected within 120s.")
            return
        peak = report_peak(OUT_PATH)
        if peak is None:
            self.show("NO FILE", "", bg=(80, 30, 0))
        else:
            pct = round(peak / 32767 * 100, 1)
            if peak < 50:
                self.show("DONE", "SILENT (0%)", bg=(80, 30, 0))
            else:
                self.show("DONE", f"audio {pct}%", bg=(0, 100, 40))


def report_peak(path):
    if not os.path.exists(path) or os.path.getsize(path) <= 256:
        print("No usable recording file.")
        return None
    with wave.open(path, "rb") as w:
        n, ch = w.getnframes(), w.getnchannels()
        data = w.readframes(n)
    vals = struct.unpack("<" + str(len(data) // 2) + "h", data)
    peak = max((abs(v) for v in vals), default=0)
    print(f"saved {path}  frames={n} channels={ch}")
    print(f"PEAK={peak} ({round(peak / 32767 * 100, 1)}%)  "
          f"VERDICT: {'SILENT' if peak < 50 else 'AUDIO PRESENT'}")
    return peak


if __name__ == "__main__":
    MicButtonTest().run()
