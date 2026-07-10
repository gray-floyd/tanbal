# Tanbal C++ server (GStreamer webrtcbin)

Production camera path for the Pi Zero 2 W: hardware H.264 encode + WebRTC,
offloading the CPU from the Python/aiortc software-VP8 path.

**Scope of this first cut: camera video only.** Audio (mic + speaker) is
intentionally left out — it slots in later as separate GStreamer branches so it
runs on its own threads and cannot stall video (see "Adding audio" below).

## Pipeline

```
libcamerasrc ! video/x-raw,format=NV12,640x480@15
            ! v4l2h264enc (hardware encoder, ~2 Mbit/s)
            ! h264parse ! rtph264pay ! webrtcbin
```

- Hardware H.264 via `v4l2h264enc` — encode offloads to the dedicated block, CPU stays free.
- `FrameDurationLimits` pins 15fps so low light can't drop the rate.
- One `webrtcbin` per viewer; the pipeline is torn down + rebuilt on each new
  `/offer`, so a browser reload can never stack multiple encoders (the fps-collapse fix, built in).

## Signaling API (unchanged from the Python server)

| Endpoint  | Method | Body            | Notes                     |
|-----------|--------|-----------------|---------------------------|
| `/offer`  | POST   | `{sdp, type}`   | non-trickle; returns answer |
| `/health` | GET    | —               |                           |

The existing Next.js frontend works unchanged — it just negotiates **H.264**
instead of VP8. (`/control` will return when audio lands.)

## Dependencies (Pi, Raspberry Pi OS Bookworm)

```bash
sudo apt install -y build-essential cmake pkg-config \
  libgstreamer1.0-dev libgstreamer-plugins-bad1.0-dev \
  gstreamer1.0-plugins-base gstreamer1.0-plugins-good \
  gstreamer1.0-plugins-bad gstreamer1.0-libcamera gstreamer1.0-nice
```

`webrtcbin` is in plugins-bad, `libcamerasrc` in gstreamer1.0-libcamera,
`v4l2h264enc` in plugins-good, ICE in gstreamer1.0-nice.
`cpp-httplib` and `nlohmann/json` are fetched at configure time by CMake.

## Build & run

```bash
cd ~/tanbal/cpp
./build.sh
./build/tanbal-cpp --port 8081 --width 640 --height 480 --fps 15
```

Runs on port 8081 so it can sit alongside the Python server (8080) during
migration. Point the frontend at it via `NEXT_PUBLIC_PI_URL`.

## Verify

```bash
# from the laptop, same probe as the Python server
.venv/bin/python fps_probe.py --url http://10.0.0.227:8081 --target 15 --window 20
```

## Adding audio later (design note)

Add two independent branches so audio never contends with the video path:
- **Mic → browser**: `alsasrc device=plughw:1,0 ! audioconvert ! audioresample ! opusenc ! rtpopuspay ! webrtc.`
- **Browser → speaker**: handle the inbound audio pad from `webrtcbin` (`pad-added`) → `rtpopusdepay ! opusdec ! audioconvert ! alsasink device=plughw:1,0`.

Because GStreamer runs each branch on its own thread(s) and there is no GIL,
adding these will not drop video frames — the core reason for the C++/GStreamer
rewrite.
