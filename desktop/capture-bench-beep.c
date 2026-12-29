// SPDX-License-Identifier: GPL-2.0-or-later
// The sound of the screen recording bench: silence with a short 1 kHz burst
// heard at each multiple of the period on CLOCK_MONOTONIC, the same moments the
// picture flashes (capture-bench --flash-period).
//
// The burst is 60 ms long and centred on the multiple. Each row of the log
// gives the multiple (intended_ns) and, for the first sample of the burst, when
// it was written and how long until it is heard: write_ns + latency_us.
#define _GNU_SOURCE
#include <getopt.h>
#include <math.h>
#include <pulse/error.h>
#include <pulse/simple.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>

#define RATE 48000
#define CHUNK 240                   // 5 ms
#define BURST (RATE * 60 / 1000)
#define HALF_BURST_NS 30000000LL

static volatile sig_atomic_t stopping;

static void on_signal(int sig) {
    (void)sig;
    stopping = 1;
}

static int64_t monotonic_ns(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (int64_t)ts.tv_sec * 1000000000LL + ts.tv_nsec;
}

int main(int argc, char **argv) {
    static const struct option options[] = {
        {"period", required_argument, 0, 'p'},
        {"log", required_argument, 0, 'l'},
        {0, 0, 0, 0},
    };
    double period = 2.0;
    const char *log_path = NULL;
    int option;
    while ((option = getopt_long(argc, argv, "", options, NULL)) != -1) {
        if (option == 'p') period = atof(optarg);
        else if (option == 'l') log_path = optarg;
        else goto usage;
    }
    if (!log_path || period < 0.2) goto usage;

    FILE *log = fopen(log_path, "w");
    if (!log) {
        perror("capture-bench-beep");
        return 1;
    }
    setvbuf(log, NULL, _IOLBF, 0);
    fprintf(log, "k,intended_ns,write_ns,latency_us\n");

    struct sigaction action = { .sa_handler = on_signal };
    sigaction(SIGINT, &action, NULL);
    sigaction(SIGTERM, &action, NULL);

    pa_sample_spec spec = { .format = PA_SAMPLE_S16LE, .rate = RATE, .channels = 1 };
    pa_buffer_attr attr = {
        .maxlength = (uint32_t)-1,
        .tlength = RATE / 100 * 2,  // 10 ms
        .prebuf = (uint32_t)-1,
        .minreq = CHUNK * 2,
        .fragsize = (uint32_t)-1,
    };
    int error = 0;
    pa_simple *stream = pa_simple_new(NULL, "capture-bench-beep", PA_STREAM_PLAYBACK, NULL, "beep", &spec,
                                      NULL, &attr, &error);
    if (!stream) {
        fprintf(stderr, "capture-bench-beep: %s\n", pa_strerror(error));
        return 1;
    }

    const int64_t period_ns = (int64_t)(period * 1e9);
    const int64_t started = monotonic_ns();
    int64_t last_k = -1;
    int burst_at = -1;              // samples of the burst already written
    int16_t samples[CHUNK];
    int status = 0;
    while (!stopping) {
        int64_t now = monotonic_ns();
        pa_usec_t latency = pa_simple_get_latency(stream, &error);
        if (latency == (pa_usec_t)-1) {
            fprintf(stderr, "capture-bench-beep: %s\n", pa_strerror(error));
            status = 1;
            break;
        }
        // When the first sample of this chunk is heard.
        int64_t heard = now + (int64_t)latency * 1000;
        int start = -1;             // where in this chunk a burst begins
        if (burst_at < 0 && now - started > 500000000LL) {
            int64_t k = (heard - HALF_BURST_NS) / period_ns + 1;
            int64_t onset = k * period_ns - HALF_BURST_NS;
            if (k > last_k && onset < heard + CHUNK * 1000000000LL / RATE) {
                start = onset > heard ? (int)((onset - heard) * RATE / 1000000000LL) : 0;
                if (start >= CHUNK) start = CHUNK - 1;
                long long offset_us = (long long)start * 1000000 / RATE;
                fprintf(log, "%lld,%lld,%lld,%lld\n", (long long)k, (long long)(k * period_ns),
                        (long long)now, (long long)latency + offset_us);
                last_k = k;
                burst_at = 0;
            }
        }
        for (int i = 0; i < CHUNK; i++) {
            samples[i] = 0;
            if (burst_at >= 0 && (start < 0 || i >= start)) {
                // A cosine, so that the first sample is already loud.
                samples[i] = (int16_t)lrint(16384 * cos(2 * M_PI * 1000 * burst_at / RATE));
                if (++burst_at == BURST) burst_at = -1;
            }
        }
        if (pa_simple_write(stream, samples, sizeof(samples), &error) < 0) {
            fprintf(stderr, "capture-bench-beep: %s\n", pa_strerror(error));
            status = 1;
            break;
        }
    }
    pa_simple_free(stream);
    fclose(log);
    return status;

usage:
    fprintf(stderr, "usage: capture-bench-beep --log FILE [--period SECONDS]\n");
    return 2;
}
