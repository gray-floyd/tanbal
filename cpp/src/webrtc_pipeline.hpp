#pragma once

#include <gst/gst.h>
#include <gst/webrtc/webrtc.h>

#include <atomic>
#include <cstdint>
#include <mutex>
#include <string>
#include <vector>

// One camera/mic/speaker <-> webrtcbin pipeline per viewer. The pipeline is
// rebuilt on every offer, so a browser reload can never leave a second encoder
// running (single-viewer device).
class WebRTCPipeline {
public:
    struct Config {
        int width = 640;
        int height = 480;
        int fps = 15;
        int bitrate_bps = 2'000'000;
        std::string camera_device = "";  // libcamerasrc auto-selects if empty
        std::string alsa_device = "plughw:1,0";  // Whisplay wm8960 (mic + speaker)
        std::string stun = "";  // empty = host candidates only (LAN). Set for remote/NAT later.
    };

    explicit WebRTCPipeline(Config cfg);
    ~WebRTCPipeline();

    // Runs the GLib main loop (for bus messages / async signals) — call on a
    // dedicated thread. Returns when stop() is called.
    void runMainLoop();
    void stop();

    // Non-trickle offer/answer. Tears down any existing pipeline, builds a fresh
    // one shaped by the offer's m-lines, applies the remote offer, and returns
    // the full local answer SDP (with all ICE candidates gathered).
    // Thread-safe. Returns "" on failure.
    std::string handleOffer(const std::string& offer_sdp);

    // Toggle the doll's own hardware by muting the matching volume element:
    // mic = capture->client (micvol), speaker = client->playback (spkvol).
    // State persists across the per-offer pipeline rebuild. Thread-safe.
    void setDeviceMic(bool on);
    void setDeviceSpeaker(bool on);

private:
    // What the remote offer asks for, per m-line. webrtcbin does NOT adapt the
    // streams we feed it: the RTP caps on each sink pad must intersect the
    // offer's caps field-for-field (payload type, and for H.264 the exact
    // profile mapped from profile-level-id), so these are mirrored from the
    // offer into the pipeline.
    struct OfferPlan {
        int video_mline = -1;
        int video_pt = -1;
        std::string video_plid;
        int audio_mline = -1;
        int opus_pt = -1;
        bool audio_send = false;  // client wants to receive audio -> we send mic
        bool audio_recv = false;  // client sends audio -> we play it on the speaker
        bool empty() const { return video_mline < 0 && audio_mline < 0; }
    };
    static OfferPlan parseOffer(const std::string& offer_sdp);

    bool buildPipeline(const OfferPlan& plan);  // caller holds mutex_
    void teardown();                            // caller holds mutex_
    std::string negotiate(const std::string& offer_sdp);  // caller holds mutex_

    // Request webrtcbin's sink_<mline>, shape the transceiver webrtcbin binds
    // to it (direction + codec preferences), and link branch_src to it.
    // webrtcbin binds a transceiver to the pad AT REQUEST TIME; a transceiver
    // made via add-transceiver has no mline yet, so it would never be matched
    // to the pad and the stream would stay blocked forever.
    bool attachSendBranch(GstElement* branch, int mline,
                          GstWebRTCRTPTransceiverDirection direction,
                          const std::string& caps_str, bool do_nack);

    // Tear down when the peer connection dies (client closed the app) so the
    // camera/encoder don't keep running with no consumer until the next
    // offer. Scheduled on the GLib loop; the generation guard makes it a
    // no-op if a newer pipeline has replaced the failed one meanwhile.
    void scheduleTeardown();
    void teardownIfStale(uint64_t generation);
    friend void onConnStateChangedTrampoline(GstElement*, GParamSpec*, gpointer);

    // Wait until every requested sink pad has received caps. webrtcbin 1.22
    // only associates a caller-requested pad with the negotiated transceiver
    // if the pad already has caps when the local description is applied;
    // otherwise it silently wires the m-line to a fresh internal pad.
    bool waitForSinkCaps(int timeout_ms);

    std::string videoBranchDesc(const OfferPlan& plan) const;
    std::string audioBranchDesc(const OfferPlan& plan) const;

    void applyAudioMute();  // apply mic_on_/speaker_on_ to live elements; caller holds mutex_

    static void onIncomingPad(GstElement* webrtc, GstPad* pad, gpointer user_data);

    Config cfg_;
    GMainLoop* loop_ = nullptr;
    GstElement* pipeline_ = nullptr;
    GstElement* webrtc_ = nullptr;
    guint bus_watch_id_ = 0;
    std::atomic<uint64_t> generation_{0};  // bumped per buildPipeline
    std::vector<std::string> sink_pads_;  // requested sink pad names
    std::atomic<bool> mic_on_{false};      // doll mic streamed to client (default OFF)
    std::atomic<bool> speaker_on_{false};  // doll plays received audio (default OFF)
    std::mutex mutex_;
};
