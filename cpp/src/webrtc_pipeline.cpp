#include "webrtc_pipeline.hpp"

#include <atomic>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <sstream>
#include <thread>

namespace {
constexpr int kIceGatherTimeoutMs = 10000;
constexpr int kPollStepMs = 20;

std::atomic<long> g_pay_buffers{0};

GstPadProbeReturn onPayBuffer(GstPad*, GstPadProbeInfo*, gpointer user_data) {
    auto* counter = static_cast<std::atomic<long>*>(user_data);
    long n = ++*counter;
    if (n == 1 || n % 150 == 0)
        g_print("[media] t=%.1fs rtph264pay pushed %ld buffers\n",
                g_get_monotonic_time() / 1e6, n);
    return GST_PAD_PROBE_OK;
}

void onIceStateChanged(GstElement* webrtc, GParamSpec*, gpointer) {
    GstWebRTCICEConnectionState s;
    g_object_get(webrtc, "ice-connection-state", &s, nullptr);
    g_print("[webrtc] ice-connection-state=%d\n", (int)s);
}

}  // namespace

void onConnStateChangedTrampoline(GstElement* webrtc, GParamSpec*, gpointer user_data) {
    GstWebRTCPeerConnectionState s;
    g_object_get(webrtc, "connection-state", &s, nullptr);
    g_print("[webrtc] connection-state=%d\n", (int)s);
    if (s == GST_WEBRTC_PEER_CONNECTION_STATE_DISCONNECTED ||
        s == GST_WEBRTC_PEER_CONNECTION_STATE_FAILED ||
        s == GST_WEBRTC_PEER_CONNECTION_STATE_CLOSED) {
        static_cast<WebRTCPipeline*>(user_data)->scheduleTeardown();
    }
}

namespace {

gboolean onBusMessage(GstBus*, GstMessage* msg, gpointer) {
    GError* err = nullptr;
    gchar* dbg = nullptr;
    switch (GST_MESSAGE_TYPE(msg)) {
        case GST_MESSAGE_ERROR:
            gst_message_parse_error(msg, &err, &dbg);
            g_printerr("[bus] ERROR from %s: %s\n  %s\n", GST_OBJECT_NAME(msg->src),
                       err->message, dbg ? dbg : "");
            break;
        case GST_MESSAGE_WARNING:
            gst_message_parse_warning(msg, &err, &dbg);
            g_printerr("[bus] WARNING from %s: %s\n", GST_OBJECT_NAME(msg->src), err->message);
            break;
        default:
            break;
    }
    g_clear_error(&err);
    g_free(dbg);
    return TRUE;
}
}  // namespace

WebRTCPipeline::WebRTCPipeline(Config cfg) : cfg_(std::move(cfg)) {
    loop_ = g_main_loop_new(nullptr, FALSE);
}

WebRTCPipeline::~WebRTCPipeline() {
    stop();
    {
        std::lock_guard<std::mutex> lk(mutex_);
        teardown();
    }
    if (loop_) g_main_loop_unref(loop_);
}

void WebRTCPipeline::runMainLoop() { g_main_loop_run(loop_); }

void WebRTCPipeline::stop() {
    if (loop_ && g_main_loop_is_running(loop_)) g_main_loop_quit(loop_);
}

std::string WebRTCPipeline::videoBranchDesc(const OfferPlan& plan) const {
    // Camera source ending in RTP-H.264 caps. Hardware H.264 via v4l2h264enc;
    // NV12 straight from libcamerasrc avoids a videoconvert.
    std::ostringstream ss;
    ss << "libcamerasrc";
    if (!cfg_.camera_device.empty()) ss << " camera-name=" << cfg_.camera_device;
    ss << " ! video/x-raw,format=NV12,width=" << cfg_.width
       << ",height=" << cfg_.height
       << ",framerate=" << cfg_.fps << "/1 "
       // Decouple the camera thread from the encoder: keep only the freshest
       // frame so downstream jitter drops a frame instead of back-pressuring
       // the capture and stalling the whole (single-threaded) chain.
       << "! queue max-size-buffers=1 leaky=downstream "
       << "! v4l2h264enc extra-controls=\"controls,frame_level_rate_control_enable=1,"
       << "video_bitrate=" << cfg_.bitrate_bps << ",h264_i_frame_period=" << cfg_.fps << "\" "
       << "! video/x-h264,level=(string)4,profile=(string)constrained-baseline "
       << "! h264parse config-interval=-1 "
       << "! rtph264pay name=pay pt=" << plan.video_pt
       << " config-interval=-1 aggregate-mode=zero-latency";
    // rtph264pay derives profile-level-id from the actual SPS (e.g. 42c028 for
    // constrained-baseline level 4). webrtcbin intersects these caps with the
    // offer's fmtp string verbatim, so override to the offer's exact value.
    // The SPS itself still describes the real stream; decoders go by the SPS.
    if (!plan.video_plid.empty())
        ss << " ! capssetter join=true replace=false caps=\"application/x-rtp,"
           << "profile-level-id=(string)" << plan.video_plid << "\"";
    // Absorb webrtcbin send-path jitter (DTLS/socket) off the encoder thread.
    ss << " ! queue max-size-buffers=0 max-size-bytes=0 max-size-time=200000000";
    return ss.str();
}

std::string WebRTCPipeline::audioBranchDesc(const OfferPlan& plan) const {
    // Whisplay mic -> Opus. 48kHz mono, 20ms frames — mirrors the Python
    // server (server/audio.py). inband-fec matches the client's useinbandfec=1.
    std::ostringstream ss;
    ss << "alsasrc device=" << cfg_.alsa_device
       << " ! queue max-size-time=200000000 leaky=downstream "
       << "! audioconvert ! audioresample "
       << "! audio/x-raw,rate=48000,channels=1 "
       << "! volume name=micvol "  // muted when the doll mic is toggled off
       << "! opusenc bitrate=32000 inband-fec=true "
       << "! rtpopuspay pt=" << plan.opus_pt
       << " ! queue max-size-buffers=0 max-size-bytes=0 max-size-time=200000000";
    return ss.str();
}

WebRTCPipeline::OfferPlan WebRTCPipeline::parseOffer(const std::string& offer_sdp) {
    OfferPlan plan;
    GstSDPMessage* sdp = nullptr;
    if (gst_sdp_message_new_from_text(offer_sdp.c_str(), &sdp) != GST_SDP_OK || !sdp)
        return plan;

    for (guint m = 0; m < gst_sdp_message_medias_len(sdp); ++m) {
        const GstSDPMedia* media = gst_sdp_message_get_media(sdp, m);
        const char* kind = gst_sdp_media_get_media(media);

        if (g_strcmp0(kind, "video") == 0 && plan.video_mline < 0) {
            // Collect H264 entries with their profile-level-id.
            struct Entry { int pt; std::string plid; };
            std::vector<Entry> entries;
            for (guint a = 0; a < gst_sdp_media_attributes_len(media); ++a) {
                const GstSDPAttribute* attr = gst_sdp_media_get_attribute(media, a);
                if (g_strcmp0(attr->key, "rtpmap") != 0 || !attr->value) continue;
                int pt = -1;
                char codec[64] = {0};
                if (sscanf(attr->value, "%d %63[^/]", &pt, codec) == 2 &&
                    g_ascii_strcasecmp(codec, "H264") == 0)
                    entries.push_back({pt, ""});
            }
            for (auto& e : entries) {
                for (guint a = 0; a < gst_sdp_media_attributes_len(media); ++a) {
                    const GstSDPAttribute* attr = gst_sdp_media_get_attribute(media, a);
                    if (g_strcmp0(attr->key, "fmtp") != 0 || !attr->value) continue;
                    int fpt = -1;
                    if (sscanf(attr->value, "%d", &fpt) != 1 || fpt != e.pt) continue;
                    if (const char* p = strstr(attr->value, "profile-level-id=")) {
                        p += strlen("profile-level-id=");
                        while (*p && *p != ';' && !g_ascii_isspace(*p)) e.plid += *p++;
                    }
                    break;
                }
            }
            if (entries.empty()) continue;
            // webrtcbin maps profile-level-id to a caps "profile" field and
            // requires it to match our encoder's constrained-baseline. Prefer
            // the entry with profile_idc 0x42 + constraint_set1 (0x40 in the
            // second byte) — that maps to constrained-baseline. A plid-less
            // entry also intersects. Else fall back to the first H264 entry.
            const Entry* chosen = &entries.front();
            for (const auto& e : entries) {
                if (e.plid.empty()) { chosen = &e; break; }
                if (e.plid.size() == 6 &&
                    g_ascii_strncasecmp(e.plid.c_str(), "42", 2) == 0) {
                    int b2 = (int)strtol(e.plid.substr(2, 2).c_str(), nullptr, 16);
                    if (b2 & 0x40) { chosen = &e; break; }
                }
            }
            plan.video_mline = (int)m;
            plan.video_pt = chosen->pt;
            plan.video_plid = chosen->plid;
        } else if (g_strcmp0(kind, "audio") == 0 && plan.audio_mline < 0) {
            for (guint a = 0; a < gst_sdp_media_attributes_len(media); ++a) {
                const GstSDPAttribute* attr = gst_sdp_media_get_attribute(media, a);
                if (g_strcmp0(attr->key, "rtpmap") != 0 || !attr->value) continue;
                int pt = -1;
                char codec[64] = {0};
                if (sscanf(attr->value, "%d %63[^/]", &pt, codec) == 2 &&
                    g_ascii_strcasecmp(codec, "opus") == 0) {
                    plan.audio_mline = (int)m;
                    plan.opus_pt = pt;
                    break;
                }
            }
            if (plan.audio_mline < 0) continue;
            // Direction is from the CLIENT's perspective. Default: sendrecv.
            plan.audio_send = plan.audio_recv = true;
            for (guint a = 0; a < gst_sdp_media_attributes_len(media); ++a) {
                const GstSDPAttribute* attr = gst_sdp_media_get_attribute(media, a);
                if (g_strcmp0(attr->key, "recvonly") == 0)
                    plan.audio_recv = false;  // client only receives -> no speaker
                else if (g_strcmp0(attr->key, "sendonly") == 0)
                    plan.audio_send = false;  // client only sends -> no mic out
            }
        }
    }
    gst_sdp_message_free(sdp);
    return plan;
}

bool WebRTCPipeline::attachSendBranch(GstElement* branch, int mline,
                                      GstWebRTCRTPTransceiverDirection direction,
                                      const std::string& caps_str, bool do_nack) {
    gst_bin_add(GST_BIN(pipeline_), branch);

    std::string pad_name = "sink_" + std::to_string(mline);
    GstPad* sinkpad = gst_element_request_pad_simple(webrtc_, pad_name.c_str());
    if (!sinkpad) {
        g_printerr("failed to request %s\n", pad_name.c_str());
        return false;
    }
    sink_pads_.push_back(pad_name);

    // Shape the transceiver webrtcbin just bound to the pad (it is the newest
    // entry in get-transceivers).
    GArray* transceivers = nullptr;
    g_signal_emit_by_name(webrtc_, "get-transceivers", &transceivers);
    if (transceivers && transceivers->len > 0) {
        GstWebRTCRTPTransceiver* trans = g_array_index(
            transceivers, GstWebRTCRTPTransceiver*, transceivers->len - 1);
        GstCaps* caps = gst_caps_from_string(caps_str.c_str());
        // do-nack enables RTX: a lost packet is retransmitted on NACK instead
        // of freezing the remote decoder until the next keyframe.
        g_object_set(trans, "direction", direction, "codec-preferences", caps,
                     "do-nack", do_nack ? TRUE : FALSE, nullptr);
        gst_caps_unref(caps);
    }
    if (transceivers) g_array_unref(transceivers);

    GstPad* srcpad = gst_element_get_static_pad(branch, "src");
    bool ok = srcpad && gst_pad_link(srcpad, sinkpad) == GST_PAD_LINK_OK;
    if (!ok) g_printerr("failed to link branch to %s\n", pad_name.c_str());
    if (srcpad) gst_object_unref(srcpad);
    gst_object_unref(sinkpad);
    return ok;
}

void WebRTCPipeline::onIncomingPad(GstElement* webrtc, GstPad* pad, gpointer user_data) {
    auto* self = static_cast<WebRTCPipeline*>(user_data);
    if (GST_PAD_DIRECTION(pad) != GST_PAD_SRC) return;

    GstElement* pipeline = GST_ELEMENT(gst_element_get_parent(webrtc));
    if (!pipeline) return;

    // Decide by media type; anything that is not audio goes to fakesink so the
    // pipeline never errors with not-linked.
    GstCaps* caps = gst_pad_get_current_caps(pad);
    bool is_audio = false;
    if (caps) {
        const GstStructure* s = gst_caps_get_structure(caps, 0);
        const gchar* media = gst_structure_get_string(s, "media");
        is_audio = media && g_strcmp0(media, "audio") == 0;
        gst_caps_unref(caps);
    }

    std::string desc =
        is_audio ? ("queue ! rtpopusdepay ! opusdec plc=true ! audioconvert ! audioresample "
                    "! volume name=spkvol "  // muted when the doll speaker is toggled off
                    "! alsasink device=" + self->cfg_.alsa_device + " sync=false")
                 : std::string("queue ! fakesink sync=false");
    g_print("[webrtc] incoming stream on %s -> %s\n", GST_PAD_NAME(pad),
            is_audio ? "speaker" : "fakesink");

    GError* err = nullptr;
    GstElement* sinkbin = gst_parse_bin_from_description(desc.c_str(), TRUE, &err);
    if (err || !sinkbin) {
        g_printerr("incoming-branch parse error: %s\n", err ? err->message : "unknown");
        g_clear_error(&err);
        gst_object_unref(pipeline);
        return;
    }
    gst_bin_add(GST_BIN(pipeline), sinkbin);
    gst_element_sync_state_with_parent(sinkbin);
    // Honor the current doll-speaker toggle on the freshly-created branch.
    if (GstElement* v = gst_bin_get_by_name(GST_BIN(sinkbin), "spkvol")) {
        g_object_set(v, "mute", self->speaker_on_.load() ? FALSE : TRUE, nullptr);
        gst_object_unref(v);
    }
    GstPad* sinkpad = gst_element_get_static_pad(sinkbin, "sink");
    if (gst_pad_link(pad, sinkpad) != GST_PAD_LINK_OK)
        g_printerr("failed to link incoming pad %s\n", GST_PAD_NAME(pad));
    gst_object_unref(sinkpad);
    gst_object_unref(pipeline);
}

bool WebRTCPipeline::buildPipeline(const OfferPlan& plan) {
    pipeline_ = gst_pipeline_new("tanbal");
    sink_pads_.clear();
    ++generation_;

    webrtc_ = gst_element_factory_make("webrtcbin", "webrtc");
    if (!webrtc_) {
        g_printerr("failed to create webrtcbin\n");
        teardown();
        return false;
    }
    g_object_set(webrtc_, "bundle-policy", 3 /* max-bundle */, "latency", 40, nullptr);
    if (!cfg_.stun.empty()) g_object_set(webrtc_, "stun-server", cfg_.stun.c_str(), nullptr);
    g_signal_connect(webrtc_, "notify::ice-connection-state",
                     G_CALLBACK(onIceStateChanged), nullptr);
    g_signal_connect(webrtc_, "notify::connection-state",
                     G_CALLBACK(onConnStateChangedTrampoline), this);
    g_signal_connect(webrtc_, "pad-added", G_CALLBACK(onIncomingPad), this);

    gst_bin_add(GST_BIN(pipeline_), webrtc_);
    gst_object_ref(webrtc_);  // keep our ref after bin add

    GstBus* bus = gst_element_get_bus(pipeline_);
    bus_watch_id_ = gst_bus_add_watch(bus, onBusMessage, nullptr);
    gst_object_unref(bus);

    GError* err = nullptr;

    if (plan.video_mline >= 0) {
        GstElement* branch =
            gst_parse_bin_from_description(videoBranchDesc(plan).c_str(), TRUE, &err);
        if (err || !branch) {
            g_printerr("video branch parse error: %s\n", err ? err->message : "unknown");
            g_clear_error(&err);
            teardown();
            return false;
        }
        GstElement* pay = gst_bin_get_by_name(GST_BIN(branch), "pay");
        if (pay) {
            g_pay_buffers = 0;
            GstPad* paysrc = gst_element_get_static_pad(pay, "src");
            gst_pad_add_probe(paysrc, GST_PAD_PROBE_TYPE_BUFFER, onPayBuffer,
                              &g_pay_buffers, nullptr);
            gst_object_unref(paysrc);
            gst_object_unref(pay);
        }
        std::string caps =
            "application/x-rtp,media=(string)video,encoding-name=(string)H264,"
            "clock-rate=(int)90000,payload=(int)" + std::to_string(plan.video_pt);
        if (!attachSendBranch(branch, plan.video_mline,
                              GST_WEBRTC_RTP_TRANSCEIVER_DIRECTION_SENDONLY, caps,
                              /*do_nack=*/true)) {
            teardown();
            return false;
        }
    }

    if (plan.audio_mline >= 0 && plan.audio_send) {
        GstElement* branch =
            gst_parse_bin_from_description(audioBranchDesc(plan).c_str(), TRUE, &err);
        if (err || !branch) {
            g_printerr("audio branch parse error: %s\n", err ? err->message : "unknown");
            g_clear_error(&err);
            teardown();
            return false;
        }
        std::string caps =
            "application/x-rtp,media=(string)audio,encoding-name=(string)OPUS,"
            "clock-rate=(int)48000,payload=(int)" + std::to_string(plan.opus_pt);
        auto dir = plan.audio_recv ? GST_WEBRTC_RTP_TRANSCEIVER_DIRECTION_SENDRECV
                                   : GST_WEBRTC_RTP_TRANSCEIVER_DIRECTION_SENDONLY;
        if (!attachSendBranch(branch, plan.audio_mline, dir, caps, /*do_nack=*/false)) {
            teardown();
            return false;
        }
    }
    // audio_recv without audio_send: no sink pad needed — webrtcbin creates a
    // recv transceiver from the SDP and onIncomingPad wires up the speaker.

    if (gst_element_set_state(pipeline_, GST_STATE_PLAYING) == GST_STATE_CHANGE_FAILURE) {
        g_printerr("failed to set pipeline PLAYING\n");
        teardown();
        return false;
    }
    applyAudioMute();  // carry mic/speaker toggle state onto the new pipeline
    return true;
}

void WebRTCPipeline::applyAudioMute() {  // caller holds mutex_
    if (!pipeline_) return;
    if (GstElement* v = gst_bin_get_by_name(GST_BIN(pipeline_), "micvol")) {
        g_object_set(v, "mute", mic_on_.load() ? FALSE : TRUE, nullptr);
        gst_object_unref(v);
    }
    if (GstElement* v = gst_bin_get_by_name(GST_BIN(pipeline_), "spkvol")) {
        g_object_set(v, "mute", speaker_on_.load() ? FALSE : TRUE, nullptr);
        gst_object_unref(v);
    }
}

void WebRTCPipeline::setDeviceMic(bool on) {
    mic_on_ = on;
    std::lock_guard<std::mutex> lock(mutex_);
    applyAudioMute();
}

void WebRTCPipeline::setDeviceSpeaker(bool on) {
    speaker_on_ = on;
    std::lock_guard<std::mutex> lock(mutex_);
    applyAudioMute();
}

void WebRTCPipeline::teardown() {
    if (bus_watch_id_) { g_source_remove(bus_watch_id_); bus_watch_id_ = 0; }
    if (webrtc_) { gst_object_unref(webrtc_); webrtc_ = nullptr; }
    if (pipeline_) {
        gst_element_set_state(pipeline_, GST_STATE_NULL);
        // Block until NULL is actually reached — libcamerasrc releases the
        // camera during teardown, and building the next pipeline while the old
        // one is still winding down fails with "camera already in use".
        gst_element_get_state(pipeline_, nullptr, nullptr, GST_CLOCK_TIME_NONE);
        gst_object_unref(pipeline_);
        pipeline_ = nullptr;
    }
    sink_pads_.clear();
}

bool WebRTCPipeline::waitForSinkCaps(int timeout_ms) {
    for (const auto& name : sink_pads_) {
        GstPad* pad = gst_element_get_static_pad(webrtc_, name.c_str());
        if (!pad) return false;
        bool ok = false;
        for (int waited = 0; waited <= timeout_ms; waited += kPollStepMs) {
            GstCaps* caps = gst_pad_get_current_caps(pad);
            if (caps) {
                gst_caps_unref(caps);
                ok = true;
                break;
            }
            std::this_thread::sleep_for(std::chrono::milliseconds(kPollStepMs));
        }
        gst_object_unref(pad);
        if (!ok) {
            g_printerr("no caps on %s within %dms\n", name.c_str(), timeout_ms);
            return false;
        }
    }
    return true;
}

std::string WebRTCPipeline::negotiate(const std::string& offer_sdp) {
    // Parse the remote offer.
    GstSDPMessage* sdp = nullptr;
    if (gst_sdp_message_new_from_text(offer_sdp.c_str(), &sdp) != GST_SDP_OK || !sdp) {
        g_printerr("failed to parse offer SDP\n");
        return "";
    }
    GstWebRTCSessionDescription* offer =
        gst_webrtc_session_description_new(GST_WEBRTC_SDP_TYPE_OFFER, sdp);

    // set-remote-description (wait).
    {
        GstPromise* p = gst_promise_new();
        g_signal_emit_by_name(webrtc_, "set-remote-description", offer, p);
        gst_promise_wait(p);
        gst_promise_unref(p);
    }
    gst_webrtc_session_description_free(offer);

    // create-answer (wait, read reply).
    GstWebRTCSessionDescription* answer = nullptr;
    {
        GstPromise* p = gst_promise_new();
        g_signal_emit_by_name(webrtc_, "create-answer", nullptr, p);
        gst_promise_wait(p);
        const GstStructure* reply = gst_promise_get_reply(p);
        gst_structure_get(reply, "answer", GST_TYPE_WEBRTC_SESSION_DESCRIPTION, &answer, nullptr);
        gst_promise_unref(p);
    }
    if (!answer) {
        g_printerr("create-answer produced no answer\n");
        return "";
    }

    // set-local-description (wait). Starts ICE gathering.
    {
        GstPromise* p = gst_promise_new();
        g_signal_emit_by_name(webrtc_, "set-local-description", answer, p);
        gst_promise_wait(p);
        gst_promise_unref(p);
    }
    gst_webrtc_session_description_free(answer);

    // Non-trickle: wait for ICE gathering to complete, then read the full
    // local-description (answer + candidates).
    int waited = 0;
    for (;;) {
        GstWebRTCICEGatheringState state = GST_WEBRTC_ICE_GATHERING_STATE_NEW;
        g_object_get(webrtc_, "ice-gathering-state", &state, nullptr);
        if (state == GST_WEBRTC_ICE_GATHERING_STATE_COMPLETE) break;
        if (waited >= kIceGatherTimeoutMs) {
            g_printerr("ICE gathering timed out; returning partial answer\n");
            break;
        }
        std::this_thread::sleep_for(std::chrono::milliseconds(kPollStepMs));
        waited += kPollStepMs;
    }

    GstWebRTCSessionDescription* local = nullptr;
    g_object_get(webrtc_, "local-description", &local, nullptr);
    if (!local) {
        g_printerr("no local-description available\n");
        return "";
    }
    gchar* text = gst_sdp_message_as_text(local->sdp);
    std::string result = text ? text : "";
    g_free(text);
    gst_webrtc_session_description_free(local);

    // webrtcbin sometimes emits "a=setup:actpass" in the ANSWER; per RFC an
    // answer must be active or passive. As the answerer we are the DTLS client
    // (active). Strict clients (aiortc) reject actpass, so rewrite it.
    for (size_t pos; (pos = result.find("a=setup:actpass")) != std::string::npos;)
        result.replace(pos, std::string("a=setup:actpass").size(), "a=setup:active");
    return result;
}

void WebRTCPipeline::scheduleTeardown() {
    // Called from webrtcbin's signal emission — defer to the GLib loop so we
    // never destroy webrtcbin from inside its own callback.
    struct Ctx { WebRTCPipeline* self; uint64_t gen; };
    auto* ctx = new Ctx{this, generation_.load()};
    g_idle_add(
        +[](gpointer data) -> gboolean {
            auto* c = static_cast<Ctx*>(data);
            c->self->teardownIfStale(c->gen);
            delete c;
            return G_SOURCE_REMOVE;
        },
        ctx);
}

void WebRTCPipeline::teardownIfStale(uint64_t generation) {
    std::lock_guard<std::mutex> lk(mutex_);
    if (generation != generation_ || !pipeline_) return;
    g_print("[webrtc] connection lost -> tearing down pipeline (camera released)\n");
    teardown();
}

std::string WebRTCPipeline::handleOffer(const std::string& offer_sdp) {
    std::lock_guard<std::mutex> lk(mutex_);
    teardown();  // single viewer: drop any previous session first

    const OfferPlan plan = parseOffer(offer_sdp);
    if (plan.empty()) {
        g_printerr("offer has no H264 video or Opus audio m-line; cannot answer\n");
        return "";
    }
    g_print("[offer] video mline=%d pt=%d plid=%s | audio mline=%d pt=%d send=%d recv=%d\n",
            plan.video_mline, plan.video_pt,
            plan.video_plid.empty() ? "(none)" : plan.video_plid.c_str(),
            plan.audio_mline, plan.opus_pt, (int)plan.audio_send, (int)plan.audio_recv);

    // The camera can take a moment to free up after a teardown (or after
    // another process used it) — retry instead of failing the offer.
    bool built = false;
    for (int attempt = 0; attempt < 6 && !built; ++attempt) {
        if (attempt > 0) std::this_thread::sleep_for(std::chrono::milliseconds(500));
        built = buildPipeline(plan);
    }
    if (!built) return "";

    // Negotiate only once every send branch's caps have reached its sink pad
    // (see waitForSinkCaps) — otherwise webrtcbin binds the transceiver to an
    // internal pad and our stream never unblocks.
    if (!waitForSinkCaps(7000)) {
        g_printerr("send branches produced no caps within 7s; aborting offer\n");
        teardown();
        return "";
    }

    std::string answer = negotiate(offer_sdp);

    // webrtcbin signals "could not match this stream" by answering with the
    // m-line rejected (port 0). Surface that as a failure, not a 200.
    if (answer.find("m=video 0 ") != std::string::npos ||
        answer.find("m=audio 0 ") != std::string::npos) {
        g_printerr("webrtcbin rejected an m-line; answer:\n%s\n", answer.c_str());
        teardown();
        return "";
    }
    return answer;
}
