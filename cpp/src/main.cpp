#include <gst/gst.h>

#include <atomic>
#include <csignal>
#include <cstdlib>
#include <cstring>
#include <string>
#include <thread>

#include <httplib.h>
#include <nlohmann/json.hpp>

#include "webrtc_pipeline.hpp"

using json = nlohmann::json;

namespace {
std::atomic<bool> g_stop{false};
WebRTCPipeline* g_pipeline = nullptr;

void onSignal(int) {
    g_stop = true;
    if (g_pipeline) g_pipeline->stop();
}

int argInt(int argc, char** argv, const char* flag, int fallback) {
    for (int i = 1; i < argc - 1; ++i)
        if (std::strcmp(argv[i], flag) == 0) return std::atoi(argv[i + 1]);
    return fallback;
}

const char* argStr(int argc, char** argv, const char* flag, const char* fallback) {
    for (int i = 1; i < argc - 1; ++i)
        if (std::strcmp(argv[i], flag) == 0) return argv[i + 1];
    return fallback;
}

// Balanced analog capture gain for the Whisplay wm8960 — same values as the
// Python server's setup_capture_mixer (server/audio.py): moderate PGA, vendor
// default input boost. Safe to run on every startup.
void setupCaptureMixer() {
    const char* cmds[] = {
        "amixer -c 1 cset name=mic 70",
        "amixer -c 1 sset 'Left Input Mixer Boost' on",
        "amixer -c 1 sset 'Right Input Mixer Boost' on",
        "amixer -c 1 sset Capture 48",
        "amixer -c 1 sset 'Left Input Boost Mixer LINPUT1' 2",
        "amixer -c 1 sset 'Right Input Boost Mixer RINPUT1' 2",
        "amixer -c 1 sset Speaker 100%",
    };
    for (const char* c : cmds) {
        std::string quiet = std::string(c) + " >/dev/null 2>&1";
        if (std::system(quiet.c_str()) != 0)
            g_printerr("mixer setup failed: %s\n", c);
    }
}
}  // namespace

int main(int argc, char** argv) {
    gst_init(&argc, &argv);

    WebRTCPipeline::Config cfg;
    cfg.width = argInt(argc, argv, "--width", 640);
    cfg.height = argInt(argc, argv, "--height", 480);
    cfg.fps = argInt(argc, argv, "--fps", 15);
    cfg.bitrate_bps = argInt(argc, argv, "--bitrate", 2'000'000);
    cfg.alsa_device = argStr(argc, argv, "--alsa", "plughw:1,0");
    cfg.stun = argStr(argc, argv, "--stun", "");  // e.g. stun://stun.l.google.com:19302
    const int port = argInt(argc, argv, "--port", 8081);

    setupCaptureMixer();

    WebRTCPipeline pipeline(cfg);
    g_pipeline = &pipeline;
    std::signal(SIGINT, onSignal);
    std::signal(SIGTERM, onSignal);

    // GLib main loop for GStreamer bus/async signals.
    std::thread loop_thread([&] { pipeline.runMainLoop(); });

    httplib::Server srv;
    srv.set_post_routing_handler([](const httplib::Request&, httplib::Response& res) {
        res.set_header("Access-Control-Allow-Origin", "*");
    });
    // NOTE: Access-Control-Allow-Origin comes from the post-routing handler
    // above for ALL responses — do not set it again here. Chrome rejects
    // responses carrying duplicate ACAO values ("Failed to fetch").
    srv.Options(R"(.*)", [](const httplib::Request&, httplib::Response& res) {
        res.set_header("Access-Control-Allow-Methods", "POST, GET, OPTIONS");
        res.set_header("Access-Control-Allow-Headers", "Content-Type");
    });

    srv.Get("/health", [](const httplib::Request&, httplib::Response& res) {
        res.set_content(R"({"ok":true})", "application/json");
    });

    // Battery status proxied from the local pisugar-server TCP API (:8423).
    srv.Get("/battery", [](const httplib::Request&, httplib::Response& res) {
        auto query = [](const char* q) -> std::string {
            std::string cmd = std::string("echo '") + q +
                              "' | nc -w 1 127.0.0.1 8423 2>/dev/null";
            FILE* f = popen(cmd.c_str(), "r");
            if (!f) return "";
            char buf[128] = {0};
            if (!fgets(buf, sizeof buf, f)) buf[0] = '\0';
            pclose(f);
            return buf;  // e.g. "battery: 84.2\n"
        };
        std::string b = query("get battery");
        double pct = -1;
        if (auto p = b.find(':'); p != std::string::npos)
            pct = std::atof(b.c_str() + p + 1);
        if (pct < 0) {
            res.status = 503;
            res.set_content(R"({"error":"battery unavailable"})", "application/json");
            return;
        }
        bool charging = query("get battery_charging").find("true") != std::string::npos;
        json out = {{"percent", (int)(pct + 0.5)}, {"charging", charging}};
        res.set_content(out.dump(), "application/json");
    });

    // Remote power-off (PiSugar cuts battery power after halt). Requires the
    // sudoers entry /etc/sudoers.d/tanbal-shutdown.
    srv.Post("/shutdown", [](const httplib::Request&, httplib::Response& res) {
        g_print("[shutdown] requested via API\n");
        res.set_content(R"({"ok":true})", "application/json");
        std::thread([] {
            std::this_thread::sleep_for(std::chrono::seconds(1));  // let the response flush
            std::system("sudo shutdown -h now");
        }).detach();
    });

    // device_mic  -> stream the doll's mic to the client (or send silence)
    // device_speaker -> play received audio on the doll (or stay silent)
    // camera is accepted for compatibility but not wired (no camera toggle in UI).
    srv.Post("/control", [&](const httplib::Request& req, httplib::Response& res) {
        g_print("[control] %s\n", req.body.c_str());
        try {
            auto body = json::parse(req.body);
            if (body.contains("device_mic"))
                pipeline.setDeviceMic(body.at("device_mic").get<bool>());
            if (body.contains("device_speaker"))
                pipeline.setDeviceSpeaker(body.at("device_speaker").get<bool>());
        } catch (const std::exception& e) {
            g_printerr("[control] parse error: %s\n", e.what());
        }
        res.set_content(R"({"ok":true})", "application/json");
    });

    srv.Post("/offer", [&](const httplib::Request& req, httplib::Response& res) {
        // Re-apply on every session: ALSA state restore (or late card init at
        // boot) can silently overwrite the values set at startup.
        setupCaptureMixer();
        std::string answer;
        try {
            auto body = json::parse(req.body);
            answer = pipeline.handleOffer(body.at("sdp").get<std::string>());
        } catch (const std::exception& e) {
            res.status = 400;
            res.set_content(std::string(R"({"error":")") + e.what() + "\"}", "application/json");
            return;
        }
        if (answer.empty()) {
            res.status = 500;
            res.set_content(R"({"error":"negotiation failed"})", "application/json");
            return;
        }
        json out = {{"sdp", answer}, {"type", "answer"}};
        res.set_content(out.dump(), "application/json");
    });

    g_print("tanbal-cpp listening on :%d  (%dx%d@%dfps, H.264 hw)\n",
            port, cfg.width, cfg.height, cfg.fps);

    std::thread http_thread([&] { srv.listen("0.0.0.0", port); });

    while (!g_stop) std::this_thread::sleep_for(std::chrono::milliseconds(100));

    srv.stop();
    pipeline.stop();
    if (http_thread.joinable()) http_thread.join();
    if (loop_thread.joinable()) loop_thread.join();
    return 0;
}
