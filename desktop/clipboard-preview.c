// SPDX-License-Identifier: GPL-2.0-or-later
// Disposable decoder. Only stdin and stdout carry data. No paths, display,
// clipboard, other history, embedded profiles or metadata in the thumbnail.
// A camera’s photo comes out upright.
//   clipboard-preview TYPE         dimensions and a small PNG thumbnail
//   clipboard-preview TYPE stage   dimensions and a plain PNG for Assistant
//   clipboard-preview TYPE text    offline text recognition, as UTF-8
#define _GNU_SOURCE
#include <math.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/resource.h>
#include <unistd.h>
#include <jpeglib.h>
#include <png.h>
#include "../kit/LumenTokens.h"

static uint8_t *pixels(unsigned w, unsigned h) {
    if (!w || !h || w > LMClipboardImageEdge || h > LMClipboardImageEdge ||
        (uint64_t)w * h > LMClipboardImagePixels) return NULL;
    return malloc((size_t)w * h * 4);
}

static void invalid(j_common_ptr c) { _exit(1); }
static void warning(j_common_ptr c, int level) { if (level < 0) invalid(c); }

static unsigned number(const uint8_t *p, int n, int little) {
    unsigned value = 0;
    for (int i = 0; i < n; i++) value = value << 8 | p[little ? n-1-i : i];
    return value;
}

// How a camera was held, 1 to 8 as Exif has it. This is all that is read of the
// metadata, and anything malformed counts as upright.
static int orientation(jpeg_saved_marker_ptr marker) {
    for (; marker; marker = marker->next) {
        const size_t n = marker->data_length < 6 ? 0 : marker->data_length - 6;
        const uint8_t *p = marker->data + 6;
        if (n < 14 || memcmp(p-6, "Exif\0\0", 6)) continue;
        const int little = p[0] == 'I';
        if (memcmp(p, little ? "II" : "MM", 2) || number(p+2, 2, little) != 42) return 1;
        const size_t at = number(p+4, 4, little);
        if (at > n-2) return 1;
        const size_t count = number(p+at, 2, little);
        for (size_t i = 0; i < count && (i+1)*12 <= n-2-at; i++) {
            const uint8_t *entry = p + at + 2 + i*12;
            if (number(entry, 2, little) != 0x0112) continue;
            const unsigned held = number(entry+8, 2, little);
            return number(entry+2, 2, little) == 3 && held >= 1 && held <= 8 ? held : 1;
        }
        return 1;
    }
    return 1;
}

// w and h are the size once it is upright.
static uint8_t *upright(const uint8_t *rgba, unsigned w, unsigned h, int held) {
    const unsigned sw = held > 4 ? h : w, sh = held > 4 ? w : h;
    uint8_t *turned = malloc((size_t)w*h*4);
    if (!turned) return NULL;
    for (unsigned y = 0; y < h; y++) for (unsigned x = 0; x < w; x++) {
        unsigned u = held > 4 ? y : x, v = held > 4 ? x : y;
        if (held == 2 || held == 3 || held == 7 || held == 8) u = sw-1-u;
        if (held == 3 || held == 4 || held == 6 || held == 7) v = sh-1-v;
        memcpy(turned + 4*((size_t)y*w+x), rgba + 4*((size_t)v*sw+u), 4);
    }
    return turned;
}

static uint8_t *jpeg(const uint8_t *data, size_t n, uint32_t *size, int *held) {
    struct jpeg_decompress_struct c = {0};
    struct jpeg_error_mgr errors;
    c.err = jpeg_std_error(&errors);
    errors.error_exit = invalid;
    errors.emit_message = warning;
    jpeg_create_decompress(&c);
    jpeg_mem_src(&c, data, n);
    jpeg_save_markers(&c, JPEG_APP0+1, 0xffff);
    if (jpeg_read_header(&c, TRUE) != JPEG_HEADER_OK) return NULL;
    *held = orientation(c.marker_list);
    c.out_color_space = JCS_EXT_RGBA;
    size[0] = c.image_width;
    size[1] = c.image_height;
    uint8_t *rgba = pixels(size[0], size[1]);
    if (!rgba || !jpeg_start_decompress(&c)) return NULL;
    while (c.output_scanline < c.output_height) {
        JSAMPROW row = rgba + c.output_scanline * c.output_width * 4;
        if (jpeg_read_scanlines(&c, &row, 1) != 1) return NULL;
    }
    if (!jpeg_finish_decompress(&c)) return NULL;
    jpeg_destroy_decompress(&c);
    return rgba;
}

static uint8_t *png(const uint8_t *data, size_t n, uint32_t *size) {
    png_image in = {.version = PNG_IMAGE_VERSION};
    // The simplified reader can finish the pixels before reading IEND.
    static const uint8_t end[] = {0,0,0,0,'I','E','N','D',174,66,96,130};
    if (n < sizeof(end) || memcmp(data+n-sizeof(end), end, sizeof(end)) ||
        !png_image_begin_read_from_memory(&in, data, n)) return NULL;
    in.format = PNG_FORMAT_RGBA;
    size[0] = in.width;
    size[1] = in.height;
    uint8_t *rgba = pixels(in.width, in.height);
    if (!rgba || !png_image_finish_read(&in, NULL, rgba, 0, NULL)) return NULL;
    return rgba;
}

// Area average in premultiplied color.
static uint8_t *shrink(const uint8_t *rgba, unsigned w, unsigned h, unsigned tw, unsigned th) {
    uint8_t *small = malloc((size_t)tw*th*4);
    if (!small) return NULL;
    for (unsigned y = 0; y < th; y++) for (unsigned x = 0; x < tw; x++) {
        uint64_t sum[4] = {0};
        unsigned count = 0;
        for (unsigned v = (uint64_t)y*h/th; v < (uint64_t)(y+1)*h/th; v++)
            for (unsigned u = (uint64_t)x*w/tw; u < (uint64_t)(x+1)*w/tw; u++) {
                const uint8_t *p = rgba + 4*((size_t)v*w+u);
                for (int i = 0; i < 3; i++) sum[i] += p[i]*p[3];
                sum[3] += p[3];
                count++;
            }
        uint8_t *dest = small + 4*((size_t)y*tw+x);
        for (int i = 0; i < 3; i++) dest[i] = sum[3] ? sum[i]/sum[3] : 0;
        dest[3] = sum[3]/count;
    }
    return small;
}

// Become Tesseract with nothing but gray pixels on stdin. The limits and the
// alarm survive exec, and the image file itself never reaches its parsers.
static int recognize(const uint8_t *rgba, unsigned w, unsigned h) {
    enum { MARGIN = 16 };
    const unsigned zoom = w <= 1200 && h <= 1200 ? 2 : 1;  // Interface text is small.
    const unsigned pw = w*zoom + 2*MARGIN, ph = h*zoom + 2*MARGIN;
    uint8_t *gray = malloc((size_t)w*h), *page = malloc((size_t)pw*ph);
    if (!gray || !page) return 1;
    for (size_t i = 0; i < (size_t)w*h; i++) {
        const uint8_t *p = rgba + 4*i;
        unsigned luma = (77*p[0] + 150*p[1] + 29*p[2]) >> 8;
        gray[i] = (luma*p[3] + 255*(255-p[3])) / 255;
    }
    memset(page, gray[0], (size_t)pw*ph);
    for (unsigned y = 0; y < h*zoom; y++) for (unsigned x = 0; x < w*zoom; x++) {
        unsigned u = x/zoom, v = y/zoom;
        unsigned right = u + (x%zoom && u+1 < w), below = v + (y%zoom && v+1 < h);
        page[(size_t)(y+MARGIN)*pw + x+MARGIN] = (gray[(size_t)v*w+u] + gray[(size_t)v*w+right] +
            gray[(size_t)below*w+u] + gray[(size_t)below*w+right] + 2) / 4;
    }
    int fd = memfd_create("page", MFD_CLOEXEC);
    FILE *out = fd < 0 ? NULL : fdopen(fd, "wb");
    if (!out || fprintf(out, "P5 %u %u 255\n", pw, ph) < 0 ||
        fwrite(page, pw, ph, out) != ph || fflush(out) ||
        lseek(fd, 0, SEEK_SET) || dup2(fd, STDIN_FILENO) < 0) return 1;
    setenv("OMP_THREAD_LIMIT", "1", 1);
    setenv("LC_ALL", "C.UTF-8", 1);
    execlp("tesseract", "tesseract", "stdin", "stdout", "--oem", "1", "-l", "eng", "quiet", NULL);
    return 1;
}

int main(int argc, char **argv) {
    const char *task = argc == 3 ? argv[2] : "";
    const int text = !strcmp(task, "text"), stage = !strcmp(task, "stage");
    const rlim_t memory = (text ? 1024 : 256)*1024*1024, seconds = text || stage ? 4 : 2;
    if (argc < 2 || argc > 3 || (argc == 3 && !text && !stage) ||
        setrlimit(RLIMIT_AS, &(struct rlimit){memory, memory}) ||
        setrlimit(RLIMIT_CPU, &(struct rlimit){seconds, seconds})) return 1;
    signal(SIGALRM, SIG_DFL);
    alarm(4);
    if (text) setpriority(PRIO_PROCESS, 0, 10);
    size_t capacity = LMClipboardImageBytes + 1;
    uint8_t *data = malloc(capacity);
    if (!data) return 1;
    size_t n = fread(data, 1, capacity, stdin);
    if (!n || n == capacity || ferror(stdin)) return 1;
    uint32_t size[2];
    int held = 1;
    uint8_t *rgba = !strcmp(argv[1], "image/png") ? png(data, n, size) : jpeg(data, n, size, &held);
    if (!rgba) return 1;
    free(data);
    const char *fixture = text ? getenv("LUMEN_CLIPBOARD_OCR_FIXTURE") : NULL;
    if (fixture) return fputs(fixture, stdout) < 0 || fflush(stdout);
    const int sideways = held > 4;
    if (sideways) { const uint32_t w = size[0]; size[0] = size[1]; size[1] = w; }
    // A 2x 72 by 48 thumbnail, a long edge an assistant can read, or a page
    // small enough to recognize before the deadline.
    unsigned w = size[0], h = size[1];
    const double pixels = 8e6, edge = w > h ? w : h;
    double scale = 1;
    if (stage && edge > 2048) scale = 2048 / edge;
    if (text && (double)w*h > pixels) scale = sqrt(pixels / ((double)w*h));
    if (!text && !stage) {
        if (w > 144) scale = 144.0 / w;
        if (scale*h > 96) scale = 96.0 / h;
    }
    unsigned tw = (unsigned)(scale*w+.5) ?: 1, th = (unsigned)(scale*h+.5) ?: 1;
    uint8_t *small = tw == w && th == h ? rgba
        : sideways ? shrink(rgba, h, w, th, tw) : shrink(rgba, w, h, tw, th);
    if (!small) return 1;
    if (small != rgba) free(rgba);
    if (held > 1) {
        uint8_t *turned = upright(small, tw, th, held);
        if (!turned) return 1;
        free(small);
        small = turned;
    }
    if (text) return recognize(small, tw, th);
    if (stage) { size[0] = tw; size[1] = th; }
    png_image out = {.version = PNG_IMAGE_VERSION, .width = tw, .height = th, .format = PNG_FORMAT_RGBA};
    return fwrite(size, sizeof(size), 1, stdout) != 1 ||
        !png_image_write_to_stdio(&out, stdout, 0, small, 0, NULL) || fflush(stdout);
}
