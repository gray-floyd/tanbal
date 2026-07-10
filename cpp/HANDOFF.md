# Tanbal C++ WebRTC server — handoff

## Status: WORKING (2026-07-05)
GStreamer/webrtcbin C++ server streams camera + mic and plays received audio on
the Whisplay speaker. All verified end-to-end against the aiortc probes:

- **Camera**: stable **15.00 fps** (640x480, hw H.264) across many consecutive
  connections, measured with `fps_probe.py --window 20`.
- **Mic** (device → laptop): 880Hz tone played next to the device was detected
  in the WebRTC-received audio (Goertzel ratio ~5.7e7).
- **Speaker** (laptop → device): 440Hz tone streamed to the device was played
  on the Whisplay speaker and acoustically detected by the device's own mic.

## Build & run (unchanged)
- Cross-build on the Mac: `bash cpp/build-cross.sh` (kill `tanbal-cpp` on the
  Pi first — use `pkill -x tanbal-cpp`; `pkill -f` kills your own ssh shell).
- Run: `cd ~/tanbal/cpp && ./tanbal-cpp --port 8081 --fps 15`
  (flags: `--width --height --fps --bitrate --alsa plughw:1,0 --port`).
- Probes: `fps_probe.py` (video), scratchpad `audio_probe.py` (send/recv modes)
  from the debugging session.
- Do NOT run production with `GST_DEBUG` file logging — on the Pi Zero it
  costs ~4 fps.

## Root causes found (in order, each was masking the next)
1. **Payload type**: pipeline hardcoded `pt=96`; aiortc/browsers offer H264 as
   e.g. 99/101. webrtcbin does NOT remap pt — the RTP fed to `sink_%u` must
   already match the negotiated pt. → pt is parsed from each offer.
2. **profile-level-id**: webrtcbin converts the offer's fmtp plid into a caps
   `profile` field and intersects with the pad caps *strictly*
   (level-asymmetry-allowed notwithstanding). Our encoder (constrained-baseline
   L4 → plid 42c028) matched neither offered profile string. → pick the offer's
   H264 entry whose plid maps to constrained-baseline (profile_idc 0x42 with
   constraint_set1, e.g. 42e01f), and `capssetter` forces that exact plid onto
   the RTP caps.
3. **Pad↔transceiver binding**: webrtcbin binds a transceiver to a sink pad AT
   PAD-REQUEST TIME. An `add-transceiver` transceiver (mline unset) is never
   bound to a later-requested pad; negotiation then wires the m-line to an
   internal pad and the caller's stream blocks forever (the "1 buffer pushed,
   silence" symptom). → request `sink_<mline>` first, then set
   direction/codec-preferences on the transceiver webrtcbin bound to it
   (last entry of `get-transceivers`).
4. **Caps-before-negotiation**: webrtcbin 1.22 only associates a requested pad
   whose caps have already arrived when the local description is applied.
   → `waitForSinkCaps()` blocks negotiation until every send branch prerolled.
5. **NACK/RTX**: without retransmission, ONE lost packet froze aiortc for
   ~6.7s (its 128-packet jitter buffer at ~19 pkt/s) → bimodal 10/15 fps.
   → `do-nack=TRUE` on the video transceiver; client must keep `video/rtx` in
   its codec preferences (browsers do by default; probes updated).
6. **Camera-busy on reconnect**: teardown now waits for the pipeline to reach
   NULL, and pipeline build retries (camera can take ~1s to free).
7. Answer `a=setup:actpass` rewritten to `active` (aiortc rejects actpass);
   answers with a rejected m-line (`m=... 0`) now return HTTP 500, not 200.

## Audio design (ported from Python server/audio.py)
- Mic: `alsasrc plughw:1,0 → 48kHz mono → opusenc (32kbps, inband-fec) →
  rtpopuspay pt=<offer pt>`; wm8960 mixer set up at startup (same amixer
  values as Python).
- Speaker: `pad-added` → `rtpopusdepay → opusdec plc=true → alsasink sync=false`.
- Offer parsing decides per m-line: video sendonly; audio sendonly/recvonly/
  sendrecv following the client's direction. Audio and video m-lines map to
  `sink_<mline>` in offer order.

## Known limitations / notes
- Single viewer; pipeline rebuilt per offer (by design).
- aiortc probes must stay single-m-line (aiortc bundles with per-m-line
  ice-ufrag which webrtcbin max-bundle rejects). Browsers are fine — one ufrag.
- Full-duplex audio works at the ALSA level (wm8960), but mic+speaker together
  = acoustic echo (no AEC). Fine for push-to-talk style use.
- The old "mic records pure zeros" driver bug is GONE (verified 2026-07-05).
