# Tanbal

Tanbal (تنبل, "sloth") is a talking plush sloth doll. A Raspberry Pi Zero 2 W
inside the doll is a thin A/V peripheral — it streams camera + mic over WebRTC
and plays back whatever audio it receives. All of the intelligence
(transcription, the Tanbal AI, teleop, TTS) lives in the iOS app.

## Hardware

- Raspberry Pi Zero 2 W (512MB RAM)
- Whisplay HAT (WM8960 audio codec, 1.69" LCD, dual mics, speaker)
- Raspberry Pi Camera Module 3 (imx708)

## Layout

| Path                 | What it is                                                                 |
|----------------------|----------------------------------------------------------------------------|
| `cpp/`               | The on-robot WebRTC A/V server — GStreamer/`webrtcbin`, hardware H.264 video + Opus audio. This is the server. See `cpp/README.md` and `cpp/HANDOFF.md`. |
| `ios/`               | The app / the brain — SwiftUI + LiveKit WebRTC. On-device STT, Tanbal AI (OpenAI chat + TTS), push-to-talk teleop, battery, remote shutdown. |
| `tanbal-dev/`        | `tanbaldev` CLI — cross-build the server on the Mac and deploy the binary to the robot. Reuses `renadev.core` for fleet/ssh/remote-exec. |
| `tanbal-commission/` | On-robot CLI that mints and stores the robot's stable `robot_id`.          |
| `web/`               | Browser frontend (Next.js). Superseded by the iOS app.                     |
| `fps_probe.py`       | Laptop-side WebRTC fps probe for testing the C++ server (needs `.venv`).    |
| `camfps.py`, `mic_button_test.py` | On-robot diagnostics (raw camera fps; Whisplay mic/button check). |

## Server

The server is C++ (`cpp/`). It runs on the robot as the `tanbal-cpp` systemd
service on port 8081, streaming 640x480 @ 15fps H.264 + Opus. It exposes
`POST /offer` (WebRTC handshake), `GET /health`, `GET /battery`,
`POST /shutdown`, and `POST /control`. Build and API details are in
[`cpp/README.md`](cpp/README.md); the WebRTC/`webrtcbin` gotchas are in
[`cpp/HANDOFF.md`](cpp/HANDOFF.md).

## Deploy (dev on Mac → robot)

`tanbaldev` cross-compiles the binary on the Mac, rsyncs it to the robot, and
restarts the service. The target robot lives in `tanbal-dev/robots.yaml`
(LAN first, ngrok fallback); the build/artifact/restart steps are in
`tanbal-dev/deploy.yaml`.

```bash
# one-time: install alongside renadev.core (editable, not on PyPI)
uv pip install -e ~/rena-dev -e tanbal-dev

tanbaldev build                 # cross-build only (bash cpp/cross-compile.sh)
tanbaldev deploy                # build + push binary + restart tanbal-cpp
tanbaldev deploy --skip-build   # push the existing artifact without rebuilding
tanbaldev shell                 # interactive shell on the robot
tanbaldev exec -- <cmd>         # run a command on the robot
```
