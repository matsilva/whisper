// Minimal HTTP server for whisper.cpp tailored for light use

#include "common-whisper.h"
#include "whisper.h"
#include "httplib.h"
#include "json.hpp"

#include <mutex>
#include <string>
#include <thread>
#include <vector>
#include <sstream>
#include <cstdio>

using namespace httplib;
using json = nlohmann::ordered_json;

namespace {

struct server_cfg {
    std::string host = "127.0.0.1";
    int         port = 8080;
    int         read_timeout_s  = 600;
    int         write_timeout_s = 600;
};

struct infer_cfg {
    std::string model_path = "models/ggml-base.en.bin";
    std::string language   = "en";
    int         n_threads  = std::min(4, (int)std::thread::hardware_concurrency());
    int         best_of    = 1;
    int         beam_size  = 1;
    bool        no_context = true;
    bool        no_timestamps = false;
};

void print_usage(const char * argv0, const server_cfg & sc, const infer_cfg & ic) {
    fprintf(stderr, "\nusage: %s -m <model> [--host %s] [--port %d] [-t %d] [-bo %d] [-bs %d] [--no-context] [-nt]\n\n",
            argv0, sc.host.c_str(), sc.port, ic.n_threads, ic.best_of, ic.beam_size);
}

} // namespace

int main(int argc, char ** argv) {
    ggml_backend_load_all();

    server_cfg scfg;
    infer_cfg  icfg;

    // very small CLI parser
    for (int i = 1; i < argc; ++i) {
        std::string arg = argv[i];
        if (arg == "-h" || arg == "--help") {
            print_usage(argv[0], scfg, icfg);
            return 0;
        } else if (arg == "-m" || arg == "--model") {
            if (i + 1 < argc) icfg.model_path = argv[++i]; else { print_usage(argv[0], scfg, icfg); return 1; }
        } else if (arg == "--host") {
            if (i + 1 < argc) scfg.host = argv[++i]; else { print_usage(argv[0], scfg, icfg); return 1; }
        } else if (arg == "--port") {
            if (i + 1 < argc) scfg.port = std::stoi(argv[++i]); else { print_usage(argv[0], scfg, icfg); return 1; }
        } else if (arg == "-t" || arg == "--threads") {
            if (i + 1 < argc) icfg.n_threads = std::stoi(argv[++i]); else { print_usage(argv[0], scfg, icfg); return 1; }
        } else if (arg == "-bo" || arg == "--best-of") {
            if (i + 1 < argc) icfg.best_of = std::stoi(argv[++i]); else { print_usage(argv[0], scfg, icfg); return 1; }
        } else if (arg == "-bs" || arg == "--beam-size") {
            if (i + 1 < argc) icfg.beam_size = std::stoi(argv[++i]); else { print_usage(argv[0], scfg, icfg); return 1; }
        } else if (arg == "--no-context") {
            icfg.no_context = true;
        } else if (arg == "-nt" || arg == "--no-timestamps") {
            icfg.no_timestamps = true;
        } else {
            fprintf(stderr, "unknown arg: %s\n", arg.c_str());
            print_usage(argv[0], scfg, icfg);
            return 1;
        }
    }

    if (icfg.model_path.empty()) {
        print_usage(argv[0], scfg, icfg);
        return 1;
    }

    // init whisper context (single shared context, per-request states)
    whisper_context_params cparams = whisper_context_default_params();
    cparams.use_gpu = true;
    whisper_context * ctx = whisper_init_from_file_with_params(icfg.model_path.c_str(), cparams);
    if (!ctx) {
        fprintf(stderr, "error: failed to initialize whisper context\n");
        return 3;
    }

    std::mutex ctx_mutex;
    Server svr;
    svr.set_default_headers({{"Server", "whisper.cpp"}, {"Access-Control-Allow-Origin", "*"}});
    svr.set_read_timeout(scfg.read_timeout_s);
    svr.set_write_timeout(scfg.write_timeout_s);

    svr.Get("/health", [](const Request &, Response &res){
        res.set_content("{\"status\":\"ok\"}", "application/json");
    });

    svr.Post("/inference", [&](const Request & req, Response & res){
        if (!req.has_file("file")) {
            res.status = 400;
            res.set_content("{\"error\":\"missing 'file' field\"}", "application/json");
            return;
        }

        auto file = req.get_file_value("file");

        std::vector<float> pcmf32;
        std::vector<std::vector<float>> pcmf32s;
        if (!read_audio_data(file.content, pcmf32, pcmf32s, false)) {
            res.status = 400;
            res.set_content("{\"error\":\"failed to read audio data\"}", "application/json");
            return;
        }

        // per-request language / format
        std::string language = icfg.language;
        std::string response_format = "json";
        if (req.has_file("language")) {
            language = req.get_file_value("language").content;
        }
        if (req.has_file("response_format")) {
            response_format = req.get_file_value("response_format").content;
        }

        // build params
        whisper_full_params wparams = whisper_full_default_params(icfg.beam_size > 1 ? WHISPER_SAMPLING_BEAM_SEARCH : WHISPER_SAMPLING_GREEDY);
        wparams.n_threads        = icfg.n_threads;
        wparams.language         = language.c_str();
        wparams.translate        = false;
        wparams.no_context       = icfg.no_context;
        wparams.no_timestamps    = icfg.no_timestamps;
        wparams.token_timestamps = false;
        wparams.print_realtime   = false;
        wparams.print_progress   = false;
        wparams.greedy.best_of        = icfg.best_of;
        wparams.beam_search.beam_size = icfg.beam_size;

        // per-request state, protect context during compute
        std::lock_guard<std::mutex> lock(ctx_mutex);
        whisper_state * state = whisper_init_state(ctx);
        if (!state) {
            res.status = 500;
            res.set_content("{\"error\":\"failed to init state\"}", "application/json");
            return;
        }
        int rc = whisper_full_with_state(ctx, state, wparams, pcmf32.data(), (int)pcmf32.size());
        if (rc != 0) {
            whisper_free_state(state);
            res.status = 500;
            res.set_content("{\"error\":\"inference failed\"}", "application/json");
            return;
        }

        // build output
        std::stringstream text;
        const int n_segments = whisper_full_n_segments_from_state(state);
        for (int i = 0; i < n_segments; ++i) {
            text << whisper_full_get_segment_text_from_state(state, i);
        }

        if (response_format == "text") {
            res.set_content(text.str(), "text/plain; charset=utf-8");
        } else { // json (default)
            json j = json{{"text", text.str()}, {"language", language}};
            res.set_content(j.dump(-1, ' ', false, json::error_handler_t::replace), "application/json");
        }

        whisper_free_state(state);
    });

    if (!svr.bind_to_port(scfg.host, scfg.port)) {
        fprintf(stderr, "couldn't bind to %s:%d\n", scfg.host.c_str(), scfg.port);
        return 1;
    }

    printf("\nwhisper server listening at http://%s:%d\n\n", scfg.host.c_str(), scfg.port);
    if (!svr.listen_after_bind()) {
        return 1;
    }

    whisper_free(ctx);
    return 0;
}

