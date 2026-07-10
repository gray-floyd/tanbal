#!/usr/bin/env python3
"""Measure raw picamera2 capture fps (no network, no encoding) and report
exposure — to check if low light is capping the frame rate."""
import time
from picamera2 import Picamera2

c = Picamera2()
c.configure(c.create_video_configuration(
    main={"size": (640, 480), "format": "RGB888"},
    controls={"FrameRate": 15.0},
    buffer_count=4,
))
c.start()

# warm up auto-exposure
for _ in range(5):
    c.capture_array()

t0 = time.time()
n = 0
while time.time() - t0 < 5:
    c.capture_array()
    n += 1
dt = time.time() - t0
print(f"RAW CAPTURE: {n} frames in {dt:.1f}s = {n/dt:.1f} fps")

md = c.capture_metadata()
exp = md.get("ExposureTime")
print(f"ExposureTime = {exp} us  (1/15s = 66667us; if exp is near/over this, fps is exposure-capped)")
print(f"AnalogueGain = {md.get('AnalogueGain')}  Lux = {md.get('Lux')}")
c.stop()
