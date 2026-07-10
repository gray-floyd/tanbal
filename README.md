# Tanbal

Raspberry Pi Zero 2 W AV streaming server with Whisplay HAT and Camera Module 3.

## Hardware

- Raspberry Pi Zero 2 W (512MB RAM)
- Whisplay HAT (WM8960 audio codec, 1.69" LCD, dual mics, speaker)
- Raspberry Pi Camera Module 3 (imx708)

## Stack

- Camera: Picamera2 → WebRTC video track (H.264)
- Mic: ALSA whisplaysound → WebRTC audio track (Opus)
- Speaker: WebRTC audio from browser → ALSA whisplaysound
- Transport: aiortc + FastAPI + uvicorn

## Structure

```
tanbal/
├── cli.py              Entry point
├── server/
│   ├── server.py       FastAPI app and routes
│   ├── webrtc.py       Peer connection lifecycle and track wiring
│   ├── camera.py       CameraTrack — VideoStreamTrack over picamera2
│   └── audio.py        MicTrack + SpeakerSink over ALSA
└── frontend/           Built on Mac, served separately
```

## API

| Endpoint   | Method | Body                                         | Description              |
|------------|--------|----------------------------------------------|--------------------------|
| `/offer`   | POST   | `{sdp, type}`                                | WebRTC SDP handshake     |
| `/control` | POST   | `{camera?, device_mic?, device_speaker?}`    | Runtime toggle           |
| `/health`  | GET    | —                                            | Liveness check           |

## Run

```bash
python3 cli.py                        # defaults: 640x480 @ 15fps, port 8080
python3 cli.py --fps 30 --port 8080
```

## Setup (Pi)

```bash
sudo apt install -y python3-pyalsaaudio libopus-dev libvpx-dev
pip3 install aiortc fastapi uvicorn picamera2
```
