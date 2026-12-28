// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#include <stddef.h>
#include <stdint.h>
#include <string.h>

// These machine records include old/new versions, architectures and sources.
// Human-readable APT notices (including lock warnings) vary with privileges.
static inline int store_plan_record(const char *line) {
    return !strncmp(line, "Inst ", 5) || !strncmp(line, "Remv ", 5)
        || !strncmp(line, "Purg ", 5) || !strncmp(line, "Conf ", 5);
}
// Bound each helper invocation, not the number of changes Store can queue.
#define STORE_BATCH_LIMIT 64
#define STORE_STALE 42
// Another package manager held its lock for the whole wait. Nothing was changed.
#define STORE_BUSY 43
// The person cancelled while the helper was still waiting. Nothing was changed.
#define STORE_CANCELLED 44
// An earlier installation was cut off and has to be finished before any
// other change. Nothing was changed.
#define STORE_UNFINISHED 45

// A reviewed plan is named by the SHA-256 of its records, each followed by a
// newline, in APT's order. Store works it out from the simulation it showed
// and the helper from the simulation it runs as root, so a plan of any length
// crosses the privilege boundary as 64 characters and is never parsed there.
// SHA-256 as in FIPS 180-4. PlanProbe.c checks it against the standard's vectors.
struct store_sha256 {
    uint32_t state[8];
    uint64_t length;
    unsigned char block[64];
    size_t used;
};

static inline void store_sha256_init(struct store_sha256 *s) {
    static const uint32_t start[8] = {
        0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19
    };
    memcpy(s->state, start, sizeof(start));
    s->length = 0;
    s->used = 0;
}

static inline void store_sha256_block(struct store_sha256 *s, const unsigned char *p) {
    static const uint32_t k[64] = {
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
    };
#define STORE_ROTR(x, n) (((x) >> (n)) | ((x) << (32 - (n))))
    uint32_t w[64], v[8];
    for (int i = 0; i < 16; i++)
        w[i] = (uint32_t)p[4*i] << 24 | (uint32_t)p[4*i+1] << 16 | (uint32_t)p[4*i+2] << 8 | p[4*i+3];
    for (int i = 16; i < 64; i++) {
        uint32_t s0 = STORE_ROTR(w[i-15], 7) ^ STORE_ROTR(w[i-15], 18) ^ (w[i-15] >> 3);
        uint32_t s1 = STORE_ROTR(w[i-2], 17) ^ STORE_ROTR(w[i-2], 19) ^ (w[i-2] >> 10);
        w[i] = w[i-16] + s0 + w[i-7] + s1;
    }
    memcpy(v, s->state, sizeof(v));
    for (int i = 0; i < 64; i++) {
        uint32_t s1 = STORE_ROTR(v[4], 6) ^ STORE_ROTR(v[4], 11) ^ STORE_ROTR(v[4], 25);
        uint32_t t1 = v[7] + s1 + ((v[4] & v[5]) ^ (~v[4] & v[6])) + k[i] + w[i];
        uint32_t s0 = STORE_ROTR(v[0], 2) ^ STORE_ROTR(v[0], 13) ^ STORE_ROTR(v[0], 22);
        uint32_t t2 = s0 + ((v[0] & v[1]) ^ (v[0] & v[2]) ^ (v[1] & v[2]));
        v[7] = v[6]; v[6] = v[5]; v[5] = v[4]; v[4] = v[3] + t1;
        v[3] = v[2]; v[2] = v[1]; v[1] = v[0]; v[0] = t1 + t2;
    }
#undef STORE_ROTR
    for (int i = 0; i < 8; i++) s->state[i] += v[i];
}

static inline void store_sha256_update(struct store_sha256 *s, const void *data, size_t n) {
    const unsigned char *p = data;
    s->length += n;
    while (n) {
        size_t take = 64 - s->used < n ? 64 - s->used : n;
        memcpy(s->block + s->used, p, take);
        s->used += take; p += take; n -= take;
        if (s->used == 64) {
            store_sha256_block(s, s->block);
            s->used = 0;
        }
    }
}

// Ends the digest and writes it as 64 lowercase hexadecimal characters.
static inline void store_sha256_hex(struct store_sha256 *s, char out[65]) {
    uint64_t bits = s->length * 8;
    unsigned char pad[72] = { 0x80 };
    size_t fill = (s->used < 56 ? 56 : 120) - s->used;
    for (int i = 0; i < 8; i++) pad[fill + i] = (unsigned char)(bits >> (56 - 8*i));
    store_sha256_update(s, pad, fill + 8);
    for (int i = 0; i < 32; i++) {
        static const char hex[] = "0123456789abcdef";
        unsigned char byte = (unsigned char)(s->state[i/4] >> (24 - 8*(i%4)));
        out[2*i] = hex[byte >> 4];
        out[2*i+1] = hex[byte & 15];
    }
    out[64] = '\0';
}

// One record into the digest: the line without its newline, then one newline.
static inline void store_plan_add(struct store_sha256 *s, const char *line, size_t n) {
    while (n && line[n-1] == '\n') n--;
    store_sha256_update(s, line, n);
    store_sha256_update(s, "\n", 1);
}

// The digest of the records in a simulation's whole output.
static inline void store_plan_digest(const char *output, size_t n, char out[65]) {
    struct store_sha256 s;
    store_sha256_init(&s);
    for (const char *line = output, *end = output + n; line < end; ) {
        const char *stop = memchr(line, '\n', (size_t)(end - line));
        size_t length = (size_t)((stop ? stop : end) - line);
        // A record's prefix is five bytes, and the output may not end in a zero.
        if (length >= 5 && (!memcmp(line, "Inst ", 5) || !memcmp(line, "Remv ", 5) ||
                            !memcmp(line, "Purg ", 5) || !memcmp(line, "Conf ", 5)))
            store_plan_add(&s, line, length);
        line += length + 1;
    }
    store_sha256_hex(&s, out);
}
