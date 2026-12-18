// SPDX-License-Identifier: GPL-2.0-or-later
// Disposable decoder. Only stdin and stdout carry data. No paths, display,
// clipboard, other history, embedded profiles or metadata in the thumbnail.
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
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

static uint8_t *jpeg(const uint8_t *data, size_t n, uint32_t *size) {
    struct jpeg_decompress_struct c = {0};
    struct jpeg_error_mgr errors;
    c.err = jpeg_std_error(&errors);
    errors.error_exit = invalid;
    errors.emit_message = warning;
    jpeg_create_decompress(&c);
    jpeg_mem_src(&c, data, n);
    if (jpeg_read_header(&c, TRUE) != JPEG_HEADER_OK) return NULL;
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

int main(int argc, char **argv) {
    const rlim_t limit = 256*1024*1024;
    if (argc != 2 || setrlimit(RLIMIT_AS, &(struct rlimit){limit, limit}) ||
        setrlimit(RLIMIT_CPU, &(struct rlimit){2, 2})) return 1;
    alarm(4);
    size_t capacity = LMClipboardImageBytes + 1;
    uint8_t *data = malloc(capacity);
    if (!data) return 1;
    size_t n = fread(data, 1, capacity, stdin);
    if (!n || n == capacity || ferror(stdin)) return 1;
    uint32_t size[2];
    uint8_t *rgba = !strcmp(argv[1], "image/png") ? png(data, n, size) : jpeg(data, n, size);
    if (!rgba) return 1;
    // Area average in premultiplied color, bounded to a 2x 72 by 48 preview.
    unsigned w = size[0], h = size[1];
    double scale = 1;
    if (w > 144) scale = 144.0 / w;
    if (scale*h > 96) scale = 96.0 / h;
    unsigned tw = (unsigned)(scale*w+.5) ?: 1, th = (unsigned)(scale*h+.5) ?: 1;
    uint8_t preview[144*96*4];
    for (unsigned y = 0; y < th; y++) for (unsigned x = 0; x < tw; x++) {
        uint64_t sum[4] = {0};
        unsigned count = 0;
        for (unsigned v = y*h/th; v < (y+1)*h/th; v++)
            for (unsigned u = x*w/tw; u < (x+1)*w/tw; u++) {
                uint8_t *p = rgba + 4*(v*w+u);
                for (int i = 0; i < 3; i++) sum[i] += p[i]*p[3];
                sum[3] += p[3];
                count++;
            }
        uint8_t *dest = preview + 4*(y*tw+x);
        for (int i = 0; i < 3; i++) dest[i] = sum[3] ? sum[i]/sum[3] : 0;
        dest[3] = sum[3]/count;
    }
    png_image out = {.version = PNG_IMAGE_VERSION, .width = tw, .height = th, .format = PNG_FORMAT_RGBA};
    return fwrite(size, sizeof(size), 1, stdout) != 1 ||
        !png_image_write_to_stdio(&out, stdout, 0, preview, 0, NULL) || fflush(stdout);
}
