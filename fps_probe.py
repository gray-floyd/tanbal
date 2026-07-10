#!/usr/bin/env python3
"""Laptop-side WebRTC probe: subscribe to the Pi's video track only, wait until
it ramps to ~15fps, then measure average fps over a 20s window and print a
summary. Includes network transport (unlike the on-device raw camera test).

Usage: python3 fps_probe.py [--url http://10.0.0.227:8080] [--target 15] [--window 20]
"""
import argparse
import asyncio
import json
import time
import urllib.request

from aiortc import RTCPeerConnection, RTCSessionDescription, RTCRtpReceiver


async def post_offer(url: str, sdp: str, sdp_type: str) -> dict:
    body = json.dumps({"sdp": sdp, "type": sdp_type}).encode()
    req = urllib.request.Request(url + "/offer", data=body,
                                 headers={"Content-Type": "application/json"})
    loop = asyncio.get_event_loop()
    resp = await loop.run_in_executor(None, lambda: urllib.request.urlopen(req, timeout=15).read())
    return json.loads(resp)


async def wait_ice(pc: RTCPeerConnection):
    if pc.iceGatheringState == "complete":
        return
    done = asyncio.Event()
    @pc.on("icegatheringstatechange")
    def _():
        if pc.iceGatheringState == "complete":
            done.set()
    await done.wait()


async def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--url", default="http://10.0.0.227:8080")
    ap.add_argument("--target", type=float, default=15.0, help="fps to reach before measuring")
    ap.add_argument("--window", type=float, default=20.0, help="measurement duration (s)")
    args = ap.parse_args()

    pc = RTCPeerConnection()
    tx = pc.addTransceiver("video", direction="recvonly")  # video-only (C++ server is camera-only)
    # Force H.264 so the offer matches the server's hardware H.264 sender (else
    # webrtcbin picks VP8 and marks the m-line inactive).
    caps = RTCRtpReceiver.getCapabilities("video")
    h264 = [c for c in caps.codecs if c.mimeType in ("video/H264", "video/rtx")]
    if h264:
        tx.setCodecPreferences(h264)

    video_track = None
    got = asyncio.Event()

    @pc.on("track")
    def on_track(track):
        nonlocal video_track
        if track.kind == "video" and video_track is None:
            video_track = track
            got.set()

    offer = await pc.createOffer()
    await pc.setLocalDescription(offer)
    await wait_ice(pc)
    answer = await post_offer(args.url, pc.localDescription.sdp, pc.localDescription.type)
    import os
    if os.environ.get("DUMP_SDP"):
        print("--- ANSWER SDP ---\n" + answer.get("sdp", "")[:1200] + "\n--- END ---")
    await pc.setRemoteDescription(RTCSessionDescription(sdp=answer["sdp"], type=answer["type"]))

    print(f"connected to {args.url}; waiting for video track...")
    await asyncio.wait_for(got.wait(), timeout=15)
    print("video track received. Warming up until >= "
          f"{args.target - 1:.0f} fps, then measuring {args.window:.0f}s...\n")

    ramp_target = args.target - 1.0  # accept within 1fps of target to start
    win_frames = 0
    win_start = time.monotonic()
    measuring = False
    m_frames = 0
    m_start = 0.0

    while True:
        await video_track.recv()
        now = time.monotonic()

        if not measuring:
            win_frames += 1
            elapsed = now - win_start
            if elapsed >= 1.0:
                fps = win_frames / elapsed
                print(f"  warmup: {fps:5.1f} fps")
                if fps >= ramp_target:
                    measuring = True
                    m_start = now
                    m_frames = 0
                    print(f"\n>>> reached {fps:.1f} fps — measuring for {args.window:.0f}s <<<\n")
                win_frames = 0
                win_start = now
        else:
            m_frames += 1
            elapsed = now - m_start
            # per-second progress
            if m_frames % int(args.target) == 0:
                print(f"  t={elapsed:4.1f}s  running avg {m_frames/elapsed:5.2f} fps")
            if elapsed >= args.window:
                avg = m_frames / elapsed
                print("\n====================================")
                print(f" SUMMARY: {m_frames} frames in {elapsed:.1f}s")
                print(f" AVERAGE FPS = {avg:.2f}   (target {args.target:.0f})")
                print("====================================")
                break

    await pc.close()


if __name__ == "__main__":
    asyncio.run(main())
