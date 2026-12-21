// SPDX-License-Identifier: GPL-2.0-or-later
// Warm persistent on-device Vulkan/CPU Whisper streaming worker.
// Communicates strictly over inherited stdin/stdout pipes (zero network sockets, zero temp files).

#include "whisper.h"
#include "ggml-backend.h"

#include <algorithm>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <sstream>
#include <string>
#include <thread>
#include <vector>

static void silent_log_cb(enum ggml_log_level level, const char * text, void * /*user_data*/) {
    if (level >= GGML_LOG_LEVEL_ERROR && text != nullptr) {
        std::fputs(text, stderr);
    }
}

static std::string json_escape(const std::string & s) {
    std::string out;
    out.reserve(s.size() + 8);
    for (unsigned char c : s) {
        switch (c) {
            case '"':  out += "\\\""; break;
            case '\\': out += "\\\\"; break;
            case '\b': out += "\\b";  break;
            case '\f': out += "\\f";  break;
            case '\n': out += "\\n";  break;
            case '\r': out += "\\r";  break;
            case '\t': out += "\\t";  break;
            default:
                if (c < 0x20) {
                    char buf[8];
                    std::snprintf(buf, sizeof(buf), "\\u%04x", (unsigned)c);
                    out += buf;
                } else {
                    out.push_back((char)c);
                }
                break;
        }
    }
    return out;
}

static bool read_exact(std::FILE * fp, uint8_t * dst, size_t nbytes) {
    size_t off = 0;
    while (off < nbytes) {
        size_t got = std::fread(dst + off, 1, nbytes - off, fp);
        if (got == 0) {
            return false;
        }
        off += got;
    }
    return true;
}

int main(int argc, char ** argv) {
    std::string model_path;
    std::string language = "en";
    int32_t n_threads = 8;
    bool use_gpu = true;

    for (int i = 1; i < argc; ++i) {
        std::string arg = argv[i];
        if ((arg == "-m" || arg == "--model") && i + 1 < argc) {
            model_path = argv[++i];
        } else if ((arg == "-l" || arg == "--language") && i + 1 < argc) {
            language = argv[++i];
        } else if ((arg == "-t" || arg == "--threads") && i + 1 < argc) {
            n_threads = std::max(1, std::min(16, std::atoi(argv[++i])));
        } else if (arg == "-ng" || arg == "--no-gpu") {
            use_gpu = false;
        }
    }

    if (model_path.empty()) {
        std::fprintf(stderr, "usage: %s -m <model.bin> [-t threads] [-l lang] [-ng]\n", argv[0]);
        return 1;
    }

    whisper_log_set(silent_log_cb, nullptr);
    ggml_backend_load_all();

    auto t_load0 = std::chrono::steady_clock::now();
    struct whisper_context_params cparams = whisper_context_default_params();
    cparams.use_gpu = use_gpu;
    cparams.flash_attn = true;

    struct whisper_context * ctx = whisper_init_from_file_with_params(model_path.c_str(), cparams);
    if (ctx == nullptr) {
        std::printf("{\"ready\":false,\"error\":\"failed to initialize whisper model\"}\n");
        std::fflush(stdout);
        return 2;
    }

    if (!whisper_is_multilingual(ctx)) {
        language = "en";
    }

    auto t_load1 = std::chrono::steady_clock::now();
    long load_ms = std::chrono::duration_cast<std::chrono::milliseconds>(t_load1 - t_load0).count();
    std::printf("{\"ready\":true,\"gpu\":%s,\"load_ms\":%ld}\n", use_gpu ? "true" : "false", load_ms);
    std::fflush(stdout);

    const int max_audio_ctx = whisper_n_audio_ctx(ctx);
    const size_t max_pcm_bytes = 60ULL * WHISPER_SAMPLE_RATE * sizeof(int16_t);
    std::vector<uint8_t> raw_buf;
    std::vector<float> pcmf32;

    char line_buf[256];
    while (std::fgets(line_buf, sizeof(line_buf), stdin) != nullptr) {
        std::string line(line_buf);
        while (!line.empty() && (line.back() == '\n' || line.back() == '\r')) {
            line.pop_back();
        }
        if (line.empty()) {
            continue;
        }
        if (line == "QUIT") {
            break;
        }
        if (line == "PING") {
            std::printf("{\"ok\":true,\"pong\":true}\n");
            std::fflush(stdout);
            continue;
        }
        if (line.rfind("DECODE ", 0) == 0) {
            std::istringstream iss(line.substr(7));
            size_t nbytes = 0;
            int final_pass = 0;
            if (!(iss >> nbytes)) {
                std::printf("{\"ok\":false,\"error\":\"invalid DECODE header\"}\n");
                std::fflush(stdout);
                continue;
            }
            if (!(iss >> final_pass)) {
                final_pass = 0;
            }
            if (nbytes > max_pcm_bytes || (nbytes & 1U) != 0U) {
                std::printf("{\"ok\":false,\"error\":\"invalid PCM byte length\"}\n");
                std::fflush(stdout);
                break;
            }
            raw_buf.resize(nbytes);
            if (nbytes > 0 && !read_exact(stdin, raw_buf.data(), nbytes)) {
                break;
            }
            const size_t n_samples = nbytes / sizeof(int16_t);
            if (n_samples < (size_t)(WHISPER_SAMPLE_RATE / 8)) {
                std::printf("{\"ok\":true,\"text\":\"\",\"ms\":0}\n");
                std::fflush(stdout);
                continue;
            }

            pcmf32.resize(n_samples);
            const int16_t * s16 = reinterpret_cast<const int16_t *>(raw_buf.data());
            for (size_t i = 0; i < n_samples; ++i) {
                pcmf32[i] = static_cast<float>(s16[i]) / 32768.0f;
            }

            auto t0 = std::chrono::steady_clock::now();
            whisper_full_params wparams = whisper_full_default_params(WHISPER_SAMPLING_GREEDY);
            wparams.print_progress   = false;
            wparams.print_special    = false;
            wparams.print_realtime   = false;
            wparams.print_timestamps = false;
            wparams.translate        = false;
            wparams.no_timestamps    = true;
            wparams.single_segment   = false;
            wparams.suppress_blank   = true;
            wparams.suppress_nst     = true;
            wparams.language         = language.c_str();
            wparams.n_threads        = n_threads;
            wparams.greedy.best_of   = final_pass ? 2 : 1;
            wparams.temperature      = 0.0f;
            wparams.temperature_inc  = final_pass ? 0.2f : 0.0f;
            wparams.no_context       = true;

            // Scale encoder context proportionally to utterance length (20 ms per encoder frame)
            // so short 1-10s streaming utterances run in ~30-80 ms on Vulkan GPU.
            if (max_audio_ctx > 0) {
                int frames = static_cast<int>((n_samples * 1000ULL) / WHISPER_SAMPLE_RATE / 20ULL);
                int pad = final_pass ? 160 : 112;
                int needed = ((frames + pad + 63) / 64) * 64;
                needed = std::max(256, std::min(max_audio_ctx, needed));
                wparams.audio_ctx = (needed < max_audio_ctx) ? needed : 0;
            }

            int rc = whisper_full(ctx, wparams, pcmf32.data(), static_cast<int>(pcmf32.size()));
            auto t1 = std::chrono::steady_clock::now();
            long elapsed_ms = std::chrono::duration_cast<std::chrono::milliseconds>(t1 - t0).count();

            if (rc != 0) {
                std::printf("{\"ok\":false,\"error\":\"whisper_full failed\",\"ms\":%ld}\n", elapsed_ms);
                std::fflush(stdout);
                continue;
            }

            std::string full_text;
            const int n_segments = whisper_full_n_segments(ctx);
            for (int i = 0; i < n_segments; ++i) {
                const char * seg = whisper_full_get_segment_text(ctx, i);
                if (seg != nullptr) {
                    full_text += seg;
                }
            }

            std::string escaped = json_escape(full_text);
            std::printf("{\"ok\":true,\"text\":\"%s\",\"ms\":%ld}\n", escaped.c_str(), elapsed_ms);
            std::fflush(stdout);
            continue;
        }

        std::printf("{\"ok\":false,\"error\":\"unknown command\"}\n");
        std::fflush(stdout);
    }

    // Zero sensitive PCM buffers before exit.
    if (!raw_buf.empty()) {
        std::fill(raw_buf.begin(), raw_buf.end(), 0);
    }
    if (!pcmf32.empty()) {
        std::fill(pcmf32.begin(), pcmf32.end(), 0.0f);
    }
    whisper_free(ctx);
    return 0;
}
