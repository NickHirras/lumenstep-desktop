// SPDX-License-Identifier: GPL-2.0-or-later
// Two-tier RAM + private on-disk thumbnail cache, 3-lane off-thread generator,
// and unified HIG thumbnail renderer for Lumen Files.
//
// Design invariants:
// - Never blocks the main run loop on disk I/O, socket I/O, or decoding.
// - Zero timers / 0 wakeups/sec at rest (all worker lanes sleep on condvars).
// - Never touches rclone Google Drive FUSE file contents: Drive previews arrive
//   via the dedicated bounded remote lane over $LUMEN_RUN/library.sock.
// - Skips GVfs, SMB/SFTP/FTP/WebDAV mounts, symlinks, 0-byte local files,
//   virtual archive entries, and sensitive credential directories.
// - Disk cache ($XDG_CACHE_HOME/lumenstep/files-thumbnails/v1/XX/<sha256>.lth)
//   is strictly mode 0700/0600, atomic rename, keyed by canonical path (or
//   stable gdrive://<account>/<relPath> for Drive) + (size, mtimeMs),
//   with negative caching and bounded self-pruning.

#pragma once

#include <archive.h>
#include <archive_entry.h>
#include <cairo.h>
#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <gdk-pixbuf/gdk-pixbuf.h>
#include <jpeglib.h>
#include <math.h>
#include <png.h>
#include <poll.h>
#include <poppler.h>
#include <pthread.h>
#include <setjmp.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

static NSString *const FilesThumbnailsDidUpdateNotification = @"FilesThumbnailsDidUpdateNotification";

enum {
    FilesThumbMaxEdge = 256,
    FilesThumbMemBudgetBytes = 32 << 20,
    FilesThumbMemMaxCount = 512,
    FilesThumbDiskBudgetBytes = 128ULL << 20,
    FilesThumbDiskMaxFiles = 4000,
    FilesThumbDiskMaxPayload = 4U << 20,
    FilesThumbPruneEveryWrites = 64,
    FilesThumbPruneMinIntervalSec = 120,
    FilesThumbTextReadLimit = 16384,
    FilesThumbSVGLimit = 4U << 20,
    FilesThumbOfficeEntryLimit = 8U << 20,
    FilesThumbOfficeMaxEntries = 2000,
    FilesThumbVideoMaxBytes = 4ULL << 30,
    FilesThumbRemoteMaxWorkers = 3,
    FilesThumbRemoteMaxReplyBytes = 4U << 20,
    FilesThumbRemoteMaxBase64Bytes = 3U << 20,
    FilesThumbRemoteMaxImageBytes = 2U << 20,
    FilesThumbRemoteSendTimeoutMs = 4000,
    FilesThumbRemoteRecvTimeoutMs = 15000
};

typedef enum {
    FilesThumbRemoteOK = 0,
    FilesThumbRemoteNone = 1,
    FilesThumbRemoteUnavailable = 2
} FilesThumbRemoteResult;

typedef enum {
    FilesThumbNone = 0,
    FilesThumbImage = 1,
    FilesThumbDocument = 2,
    FilesThumbVideo = 3,
    FilesThumbAudioCover = 4,
    FilesThumbOfficeThumb = 5
} FilesThumbKind;

typedef struct __attribute__((packed)) {
    char magic[4];         // "LMTH"
    uint16_t version;      // 1
    uint8_t kind;          // FilesThumbKind
    uint8_t hasAlpha;      // 0 or 1
    uint16_t width;        // 1..256 (0 when kind == FilesThumbNone)
    uint16_t height;       // 1..256 (0 when kind == FilesThumbNone)
    uint64_t fileSize;     // source st_size
    int64_t mtimeMillis;   // source mtime in ms since epoch
    uint32_t payloadLen;   // fast PNG payload byte length (0 when None)
    uint64_t reserved;     // 0
} FilesThumbDiskHeader;

_Static_assert(sizeof(FilesThumbDiskHeader) == 40, "FilesThumbDiskHeader must be 40 bytes");

// ---- Timestamps, path classification & monotonic clock ----

static double filesThumbMonotonic(void)
{
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) == 0) {
        return (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
    }
    return 0.0;
}

static int64_t filesStatMtimeMillis(const struct stat *st)
{
    if (!st) return 0;
    return (int64_t)llround(((double)st->st_mtim.tv_sec + (double)st->st_mtim.tv_nsec * 1e-9) * 1000.0);
}

static int64_t filesNodeMtimeMillis(FSNode *node)
{
    NSDate *d = [node modificationDate];
    if (!d) return 0;
    return (int64_t)llround([d timeIntervalSince1970] * 1000.0);
}

static NSString *filesThumbCacheRoot(void)
{
    const char *xdg = getenv("XDG_CACHE_HOME");
    NSString *base = nil;
    if (xdg && xdg[0] == '/') {
        base = [NSString stringWithUTF8String:xdg];
    } else {
        NSString *home = NSHomeDirectory();
        if ([home length]) base = [home stringByAppendingPathComponent:@".cache"];
    }
    if (![base length]) return nil;
    return [[base stringByAppendingPathComponent:@"lumenstep"]
        stringByAppendingPathComponent:@"files-thumbnails/v1"];
}

static BOOL filesPathInDir(NSString *path, NSString *dir)
{
    if (![path length] || ![dir length]) return NO;
    NSString *normDir = [dir stringByStandardizingPath];
    if ([path isEqual:normDir]) return YES;
    return [path hasPrefix:[normDir hasSuffix:@"/"] ? normDir : [normDir stringByAppendingString:@"/"]];
}

static BOOL filesPathIsCredentialDir(NSString *path)
{
    if (![path length]) return NO;
    NSString *std = [path stringByStandardizingPath];
    NSString *home = NSHomeDirectory();
    if ([home length]) {
        NSArray *sensitive = [NSArray arrayWithObjects:
            [home stringByAppendingPathComponent:@".ssh"],
            [home stringByAppendingPathComponent:@".gnupg"],
            [home stringByAppendingPathComponent:@".local/share/keyrings"],
            [home stringByAppendingPathComponent:@".config/lumenstep/google-client.json"],
            nil];
        for (NSString *dir in sensitive) {
            if (filesPathInDir(std, dir)) return YES;
        }
    }
    if ([std rangeOfString:@"/.ssh/"].location != NSNotFound || [std hasSuffix:@"/.ssh"] ||
        [std rangeOfString:@"/.gnupg/"].location != NSNotFound || [std hasSuffix:@"/.gnupg"] ||
        [std rangeOfString:@"/.local/share/keyrings/"].location != NSNotFound) {
        return YES;
    }
    return NO;
}

static NSString *filesThumbDriveCacheKey(NSString *account, NSString *relPath)
{
    return [NSString stringWithFormat:@"gdrive://%@/%@", [account lowercaseString], relPath];
}

static NSString *filesThumbCacheKeyForPath(NSString *path)
{
    NSString *account = nil, *relPath = nil;
    if (rcloneDriveInfo(path, NULL, &account, NULL, &relPath) && [relPath length]) {
        return filesThumbDriveCacheKey(account, relPath);
    }
    return path;
}

static BOOL filesPathSkipsDiskCache(NSString *path)
{
    if (![path length] || LMArchiveIsVirtualPath(path)) return YES;
    if ([path hasPrefix:@"gdrive://"]) {
        if ([path rangeOfString:@"/.ssh/"].location != NSNotFound ||
            [path rangeOfString:@"/.gnupg/"].location != NSNotFound ||
            [path rangeOfString:@"/.local/share/keyrings/"].location != NSNotFound) {
            return YES;
        }
        return NO;
    }
    NSString *std = [path stringByStandardizingPath];
    if (filesPathIsCredentialDir(std)) return YES;
    if (isTrashDirectory(std)) return YES;
    const char *trashEnv = getenv("LUMEN_TRASH");
    if (trashEnv && trashEnv[0] == '/' && filesPathInDir(std, [NSString stringWithUTF8String:trashEnv])) return YES;
    if ([std rangeOfString:@"/.local/share/Trash/"].location != NSNotFound ||
        [std rangeOfString:@"/.Trash-"].location != NSNotFound) return YES;
    const char *histEnv = getenv("LUMEN_HISTORY_DIR");
    if (histEnv && histEnv[0] == '/' && filesPathInDir(std, [NSString stringWithUTF8String:histEnv])) return YES;
    if ([std rangeOfString:@"/.history/"].location != NSNotFound ||
        [std rangeOfString:@"/lumen-history/"].location != NSNotFound) return YES;
    return NO;
}

static BOOL filesExtensionIsHeavy(NSString *ext)
{
    return isPDFExtension(ext) || isSVGExtension(ext) || isVideoExtension(ext) || isAudioExtension(ext);
}

static BOOL filesExtensionSupportsThumbnail(NSString *ext)
{
    if (![ext length]) return NO;
    return isImageExtension(ext) || isSVGExtension(ext) || isPDFExtension(ext) ||
           isThumbnailTextExtension(ext) || isOfficeOrEbookExtension(ext) ||
           isVideoExtension(ext) || isAudioExtension(ext);
}

static BOOL filesDriveExtensionSupportsThumbnail(NSString *ext)
{
    if (![ext length]) return NO;
    if (filesExtensionSupportsThumbnail(ext)) return YES;
    return [[NSArray arrayWithObjects:@"url", @"heic", @"heif", @"doc", @"ppt", @"xls",
             @"psd", @"ai", @"eps", nil] containsObject:ext];
}

static BOOL filesNodeSupportsThumbnail(FSNode *node)
{
    if (!node || [node isDirectory] || [node isLink] || [node isVirtualArchiveEntry] ||
        [node awaitsDetails] ||
        ([node respondsToSelector:@selector(isHistoryEntry)] && [node isHistoryEntry])) return NO;
    NSString *path = [node path];
    if (![path length] || filesPathIsCredentialDir(path)) return NO;
    NSString *ext = extension(node);
    NSString *driveRel = nil;
    if (rcloneDriveInfo(path, NULL, NULL, NULL, &driveRel)) {
        if (![driveRel length]) return NO;
        if ([node fileSize] == 0 && ![ext isEqual:@"url"]) return NO;
        return filesDriveExtensionSupportsThumbnail(ext);
    }
    if ([node fileSize] == 0 || remoteRoot(path)) return NO;
    return filesExtensionSupportsThumbnail(ext);
}

// ---- Bounded no-follow file reading ----

static NSData *filesThumbReadBoundedFile(const char *cpath, unsigned long long maxBytes,
                                         struct stat *outStat, BOOL allowTruncate)
{
    if (!cpath || !cpath[0] || maxBytes == 0) return nil;
    int fd = open(cpath, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) return nil;
    struct stat st;
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size <= 0) {
        close(fd);
        return nil;
    }
    if (outStat) *outStat = st;
    unsigned long long fsize = (unsigned long long)st.st_size;
    if (!allowTruncate && fsize > maxBytes) {
        close(fd);
        return nil;
    }
    size_t toRead = (size_t)(fsize < maxBytes ? fsize : maxBytes);
    unsigned char *buf = (unsigned char *)malloc(toRead);
    if (!buf) {
        close(fd);
        return nil;
    }
    size_t total = 0;
    while (total < toRead) {
        ssize_t n = read(fd, buf + total, toRead - total);
        if (n < 0) {
            if (errno == EINTR) continue;
            free(buf);
            close(fd);
            return nil;
        }
        if (n == 0) break;
        total += (size_t)n;
    }
    close(fd);
    if (total == 0) {
        free(buf);
        return nil;
    }
    return [NSData dataWithBytesNoCopy:buf length:total freeWhenDone:YES];
}

// ---- Pixel buffer helpers ----

typedef struct {
    unsigned char *bytes;
    int width;
    int height;
    BOOL hasAlpha;
    FilesThumbKind kind;
} FilesThumbPixels;

static void filesThumbPixelsFree(FilesThumbPixels *px)
{
    if (px && px->bytes) {
        free(px->bytes);
        px->bytes = NULL;
    }
}

static BOOL filesThumbCompactAlphaIfOpaque(FilesThumbPixels *px)
{
    if (!px || !px->bytes || !px->hasAlpha || px->width <= 0 || px->height <= 0) return NO;
    size_t count = (size_t)px->width * (size_t)px->height;
    const unsigned char *src = px->bytes;
    for (size_t i = 0; i < count; i++) {
        if (src[i * 4 + 3] < 250) return NO;
    }
    unsigned char *rgb = (unsigned char *)malloc(count * 3);
    if (!rgb) return NO;
    for (size_t i = 0; i < count; i++) {
        rgb[i * 3 + 0] = src[i * 4 + 0];
        rgb[i * 3 + 1] = src[i * 4 + 1];
        rgb[i * 3 + 2] = src[i * 4 + 2];
    }
    free(px->bytes);
    px->bytes = rgb;
    px->hasAlpha = NO;
    return YES;
}

static void filesThumbBoxScaleAndTurn(const unsigned char *src, int sw, int sh, int stride,
                                      int spp, int turn, long maxEdge,
                                      FilesThumbPixels *out)
{
    memset(out, 0, sizeof(*out));
    if (!src || sw < 1 || sh < 1 || (spp != 3 && spp != 4)) return;
    double scale = (maxEdge > 0 && MAX(sw, sh) > maxEdge)
        ? ((double)maxEdge / (double)MAX(sw, sh)) : 1.0;
    int w = (int)MAX(1, lround(sw * scale));
    int h = (int)MAX(1, lround(sh * scale));
    BOOL onSide = (turn >= 5 && turn <= 8);
    int ow = onSide ? h : w;
    int oh = onSide ? w : h;
    unsigned char *dst = (unsigned char *)malloc((size_t)ow * (size_t)oh * (size_t)spp);
    if (!dst) return;

    if (w == sw && h == sh && turn <= 1) {
        for (int y = 0; y < h; y++) {
            memcpy(dst + (size_t)y * (size_t)w * (size_t)spp,
                   src + (size_t)y * (size_t)stride,
                   (size_t)w * (size_t)spp);
        }
    } else {
        for (int y = 0; y < h; y++) {
            int top = (int)((int64_t)y * sh / h);
            int bottom = (int)MAX(top + 1, (int64_t)(y + 1) * sh / h);
            if (bottom > sh) bottom = sh;
            for (int x = 0; x < w; x++) {
                int left = (int)((int64_t)x * sw / w);
                int right = (int)MAX(left + 1, (int64_t)(x + 1) * sw / w);
                if (right > sw) right = sw;
                uint64_t r = 0, g = 0, b = 0, a = 0;
                uint64_t count = (uint64_t)(bottom - top) * (uint64_t)(right - left);
                for (int row = top; row < bottom; row++) {
                    const unsigned char *p = src + (size_t)row * (size_t)stride + (size_t)left * (size_t)spp;
                    for (int col = left; col < right; col++, p += spp) {
                        r += p[0];
                        g += p[1];
                        b += p[2];
                        if (spp == 4) a += p[3];
                    }
                }
                int ox = x, oy = y;
                switch (turn) {
                    case 2: ox = w - 1 - x; break;
                    case 3: ox = w - 1 - x; oy = h - 1 - y; break;
                    case 4: oy = h - 1 - y; break;
                    case 5: ox = y; oy = x; break;
                    case 6: ox = h - 1 - y; oy = x; break;
                    case 7: ox = h - 1 - y; oy = w - 1 - x; break;
                    case 8: ox = y; oy = w - 1 - x; break;
                    default: break;
                }
                unsigned char *q = dst + ((size_t)oy * (size_t)ow + (size_t)ox) * (size_t)spp;
                q[0] = (unsigned char)(r / count);
                q[1] = (unsigned char)(g / count);
                q[2] = (unsigned char)(b / count);
                if (spp == 4) q[3] = (unsigned char)(a / count);
            }
        }
    }
    out->bytes = dst;
    out->width = ow;
    out->height = oh;
    out->hasAlpha = (spp == 4);
}

static BOOL filesThumbFromCairoARGB32(cairo_surface_t *surface, FilesThumbKind kind, FilesThumbPixels *out)
{
    memset(out, 0, sizeof(*out));
    if (!surface) return NO;
    cairo_surface_flush(surface);
    int w = cairo_image_surface_get_width(surface);
    int h = cairo_image_surface_get_height(surface);
    int stride = cairo_image_surface_get_stride(surface);
    const unsigned char *src = cairo_image_surface_get_data(surface);
    if (!src || w <= 0 || h <= 0) return NO;

    unsigned char *rgb = (unsigned char *)malloc((size_t)w * (size_t)h * 3);
    if (!rgb) return NO;
    for (int y = 0; y < h; y++) {
        const uint32_t *srow = (const uint32_t *)(src + (size_t)y * (size_t)stride);
        unsigned char *drow = rgb + (size_t)y * (size_t)w * 3;
        for (int x = 0; x < w; x++) {
            uint32_t px = srow[x];
            unsigned char r = (unsigned char)((px >> 16) & 0xff);
            unsigned char g = (unsigned char)((px >> 8) & 0xff);
            unsigned char b = (unsigned char)(px & 0xff);
            drow[x * 3 + 0] = r;
            drow[x * 3 + 1] = g;
            drow[x * 3 + 2] = b;
        }
    }
    out->bytes = rgb;
    out->width = w;
    out->height = h;
    out->hasAlpha = NO;
    out->kind = kind;
    return YES;
}

static NSImage *filesThumbImageFromPixels(const unsigned char *bytes, int width, int height, BOOL hasAlpha)
{
    if (!bytes || width <= 0 || height <= 0) return nil;
    int spp = hasAlpha ? 4 : 3;
    NSBitmapImageRep *rep = [[[NSBitmapImageRep alloc]
        initWithBitmapDataPlanes:NULL pixelsWide:width pixelsHigh:height
                   bitsPerSample:8 samplesPerPixel:spp hasAlpha:hasAlpha isPlanar:NO
                  colorSpaceName:NSCalibratedRGBColorSpace
                     bytesPerRow:width * spp bitsPerPixel:spp * 8] autorelease];
    unsigned char *dst = [rep bitmapData];
    if (!dst) return nil;
    memcpy(dst, bytes, (size_t)width * (size_t)height * (size_t)spp);
    NSImage *img = [[[NSImage alloc] initWithSize:NSMakeSize(width, height)] autorelease];
    [img setCacheMode:NSImageCacheNever];
    [img addRepresentation:rep];
    return img;
}

// ---- Fast PNG encoder/decoder for .lth cache + PNG thumbnails ----

typedef struct {
    const unsigned char *data;
    size_t len;
    size_t offset;
} FilesThumbPNGReadState;

static void filesThumbPNGReadFn(png_structp png, png_bytep out, png_size_t count)
{
    FilesThumbPNGReadState *st = (FilesThumbPNGReadState *)png_get_io_ptr(png);
    if (!st || st->offset + count > st->len) {
        png_error(png, "truncated PNG");
        return;
    }
    memcpy(out, st->data + st->offset, count);
    st->offset += count;
}

typedef struct {
    unsigned char *data;
    size_t len;
    size_t cap;
    BOOL failed;
} FilesThumbPNGWriteState;

static void filesThumbPNGWriteFn(png_structp png, png_bytep buf, png_size_t count)
{
    FilesThumbPNGWriteState *st = (FilesThumbPNGWriteState *)png_get_io_ptr(png);
    if (!st || st->failed) return;
    if (st->len + count > FilesThumbDiskMaxPayload) {
        st->failed = YES;
        png_error(png, "PNG exceeds cache limit");
        return;
    }
    if (st->len + count > st->cap) {
        size_t next = st->cap ? st->cap * 2 : 16384;
        while (next < st->len + count) next *= 2;
        unsigned char *grown = (unsigned char *)realloc(st->data, next);
        if (!grown) {
            st->failed = YES;
            png_error(png, "out of memory");
            return;
        }
        st->data = grown;
        st->cap = next;
    }
    memcpy(st->data + st->len, buf, count);
    st->len += count;
}

static void filesThumbPNGFlushFn(png_structp png) { (void)png; }

static BOOL filesThumbEncodeFastPNG(const FilesThumbPixels *px, NSData **outData)
{
    if (outData) *outData = nil;
    if (!px || !px->bytes || px->width <= 0 || px->height <= 0 || !outData) return NO;
    png_structp png = png_create_write_struct(PNG_LIBPNG_VER_STRING, NULL, NULL, NULL);
    if (!png) return NO;
    png_infop info = png_create_info_struct(png);
    if (!info) {
        png_destroy_write_struct(&png, NULL);
        return NO;
    }
    FilesThumbPNGWriteState state = { NULL, 0, 0, NO };
    png_bytep *rows = (png_bytep *)malloc((size_t)px->height * sizeof(png_bytep));
    if (!rows) {
        png_destroy_write_struct(&png, &info);
        return NO;
    }
    if (setjmp(png_jmpbuf(png))) {
        free(rows);
        free(state.data);
        png_destroy_write_struct(&png, &info);
        return NO;
    }
    png_set_write_fn(png, &state, filesThumbPNGWriteFn, filesThumbPNGFlushFn);
    png_set_compression_level(png, 1); // Z_BEST_SPEED for snappy cache writes
    png_set_filter(png, 0, PNG_FILTER_SUB);
    int colorType = px->hasAlpha ? PNG_COLOR_TYPE_RGBA : PNG_COLOR_TYPE_RGB;
    int spp = px->hasAlpha ? 4 : 3;
    png_set_IHDR(png, info, (png_uint_32)px->width, (png_uint_32)px->height, 8,
                 colorType, PNG_INTERLACE_NONE, PNG_COMPRESSION_TYPE_DEFAULT, PNG_FILTER_TYPE_DEFAULT);
    png_write_info(png, info);
    for (int y = 0; y < px->height; y++) {
        rows[y] = (png_bytep)(px->bytes + (size_t)y * (size_t)px->width * (size_t)spp);
    }
    png_write_image(png, rows);
    png_write_end(png, info);
    free(rows);
    png_destroy_write_struct(&png, &info);
    if (state.failed || !state.data || state.len == 0) {
        free(state.data);
        return NO;
    }
    *outData = [NSData dataWithBytesNoCopy:state.data length:state.len freeWhenDone:YES];
    return YES;
}

static BOOL filesThumbDecodePNG(const unsigned char *bytes, size_t len, long maxEdge,
                                BOOL compactOpaque, FilesThumbPixels *out)
{
    memset(out, 0, sizeof(*out));
    if (!bytes || len < 24 || png_sig_cmp(bytes, 0, 8) != 0) return NO;
    png_structp png = png_create_read_struct(PNG_LIBPNG_VER_STRING, NULL, NULL, NULL);
    if (!png) return NO;
    png_infop info = png_create_info_struct(png);
    if (!info) {
        png_destroy_read_struct(&png, NULL, NULL);
        return NO;
    }
    FilesThumbPNGReadState state = { bytes, len, 0 };
    unsigned char *volatile rawBuf = NULL;
    png_bytep *volatile rows = NULL;
    if (setjmp(png_jmpbuf(png))) {
        free((void *)rows);
        free((void *)rawBuf);
        png_destroy_read_struct(&png, &info, NULL);
        return NO;
    }
    png_set_read_fn(png, &state, filesThumbPNGReadFn);
    png_read_info(png, info);

    png_uint_32 w = 0, h = 0;
    int bitDepth = 0, colorType = 0;
    png_get_IHDR(png, info, &w, &h, &bitDepth, &colorType, NULL, NULL, NULL);
    LMPhotoFacts facts = { (long)w, (long)h, 1, NO };
    if (w < 1 || h < 1 || LMPhotoTooLarge(facts)) {
        png_destroy_read_struct(&png, &info, NULL);
        return NO;
    }

    if (bitDepth == 16) png_set_strip_16(png);
    if (colorType == PNG_COLOR_TYPE_PALETTE) png_set_palette_to_rgb(png);
    if (colorType == PNG_COLOR_TYPE_GRAY && bitDepth < 8) png_set_expand_gray_1_2_4_to_8(png);
    if (colorType == PNG_COLOR_TYPE_GRAY || colorType == PNG_COLOR_TYPE_GRAY_ALPHA)
        png_set_gray_to_rgb(png);
    if (png_get_valid(png, info, PNG_INFO_tRNS)) png_set_tRNS_to_alpha(png);
    png_read_update_info(png, info);

    int channels = (int)png_get_channels(png, info);
    png_size_t rowBytes = png_get_rowbytes(png, info);
    if ((channels != 3 && channels != 4) || rowBytes < (png_size_t)w * (png_size_t)channels) {
        png_destroy_read_struct(&png, &info, NULL);
        return NO;
    }
    size_t bufSize = (size_t)rowBytes * (size_t)h;
    unsigned char *raw = (unsigned char *)malloc(bufSize);
    png_bytep *rowPtrs = (png_bytep *)malloc((size_t)h * sizeof(png_bytep));
    if (!raw || !rowPtrs) {
        free(raw);
        free(rowPtrs);
        png_destroy_read_struct(&png, &info, NULL);
        return NO;
    }
    rawBuf = raw;
    rows = rowPtrs;
    for (png_uint_32 y = 0; y < h; y++) {
        rowPtrs[y] = raw + (size_t)y * (size_t)rowBytes;
    }
    png_read_image(png, rowPtrs);
    png_read_end(png, NULL);
    free(rowPtrs);
    rows = NULL;
    png_destroy_read_struct(&png, &info, NULL);

    filesThumbBoxScaleAndTurn(raw, (int)w, (int)h, (int)rowBytes, channels, 1, maxEdge, out);
    free(raw);
    if (!out->bytes) return NO;
    if (compactOpaque && out->hasAlpha) filesThumbCompactAlphaIfOpaque(out);
    out->kind = FilesThumbImage;
    return YES;
}

// ---- Fast libjpeg-turbo DCT-scaled JPEG decoder ----

typedef struct {
    struct jpeg_error_mgr pub;
    jmp_buf env;
} FilesThumbJPEGError;

static void filesThumbJPEGErrorExit(j_common_ptr cinfo)
{
    FilesThumbJPEGError *err = (FilesThumbJPEGError *)cinfo->err;
    longjmp(err->env, 1);
}

static void filesThumbJPEGOutputMsg(j_common_ptr cinfo) { (void)cinfo; }

static BOOL filesThumbDecodeJPEG(NSData *data, long maxEdge, FilesThumbPixels *out)
{
    memset(out, 0, sizeof(*out));
    if (!data || [data length] < 26) return NO;
    LMPhotoFacts facts = LMPhotoLook(data);
    if (facts.broken || LMPhotoTooLarge(facts)) return NO;

    struct jpeg_decompress_struct cinfo;
    FilesThumbJPEGError jerr;
    memset(&cinfo, 0, sizeof(cinfo));
    cinfo.err = jpeg_std_error(&jerr.pub);
    jerr.pub.error_exit = filesThumbJPEGErrorExit;
    jerr.pub.output_message = filesThumbJPEGOutputMsg;

    unsigned char *volatile rawBuf = NULL;
    BOOL started = NO;
    if (setjmp(jerr.env)) {
        free((void *)rawBuf);
        jpeg_destroy_decompress(&cinfo);
        return NO;
    }
    jpeg_create_decompress(&cinfo);
    jpeg_mem_src(&cinfo, (const unsigned char *)[data bytes], (unsigned long)[data length]);
    if (jpeg_read_header(&cinfo, TRUE) != JPEG_HEADER_OK) {
        jpeg_destroy_decompress(&cinfo);
        return NO;
    }
    unsigned int longest = MAX(cinfo.image_width, cinfo.image_height);
    if (cinfo.image_width < 1 || cinfo.image_height < 1) {
        jpeg_destroy_decompress(&cinfo);
        return NO;
    }
    cinfo.scale_num = 1;
    if (maxEdge > 0 && longest >= (unsigned int)(maxEdge * 8)) cinfo.scale_denom = 8;
    else if (maxEdge > 0 && longest >= (unsigned int)(maxEdge * 4)) cinfo.scale_denom = 4;
    else if (maxEdge > 0 && longest >= (unsigned int)(maxEdge * 2)) cinfo.scale_denom = 2;
    else cinfo.scale_denom = 1;

    cinfo.out_color_space = JCS_RGB;
    cinfo.dct_method = JDCT_FASTEST;
    jpeg_start_decompress(&cinfo);
    started = YES;

    int dw = (int)cinfo.output_width;
    int dh = (int)cinfo.output_height;
    int comps = cinfo.output_components;
    if (dw < 1 || dh < 1 || comps != 3 || (double)dw * (double)dh > LMPhotoMost) {
        jpeg_destroy_decompress(&cinfo);
        return NO;
    }
    size_t rowBytes = (size_t)dw * 3;
    unsigned char *raw = (unsigned char *)malloc(rowBytes * (size_t)dh);
    if (!raw) {
        jpeg_destroy_decompress(&cinfo);
        return NO;
    }
    rawBuf = raw;
    while (cinfo.output_scanline < cinfo.output_height) {
        JSAMPROW row = raw + (size_t)cinfo.output_scanline * rowBytes;
        if (jpeg_read_scanlines(&cinfo, &row, 1) < 1) break;
    }
    if (started && cinfo.output_scanline >= cinfo.output_height) {
        jpeg_finish_decompress(&cinfo);
    }
    jpeg_destroy_decompress(&cinfo);

    filesThumbBoxScaleAndTurn(raw, dw, dh, (int)rowBytes, 3, facts.turn, maxEdge, out);
    free(raw);
    if (!out->bytes) return NO;
    out->kind = FilesThumbImage;
    return YES;
}

// ---- Fallback decoder via LMPhotoMake (WebP, GIF, TIFF, BMP, ICO, ICNS) ----

static BOOL filesThumbDecodeViaLMPhoto(NSData *data, long maxEdge, FilesThumbPixels *out)
{
    memset(out, 0, sizeof(*out));
    if (!data || ![data length]) return NO;
    BOOL ok = NO;
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    @try {
        NSImage *img = LMPhotoMake(data, maxEdge, NULL);
        NSBitmapImageRep *rep = nil;
        for (NSImageRep *each in [img representations]) {
            if ([each isKindOfClass:[NSBitmapImageRep class]]) {
                rep = (NSBitmapImageRep *)each;
                break;
            }
        }
        if (rep) {
            int spp = (int)[rep samplesPerPixel];
            NSString *space = [rep colorSpaceName];
            if ([rep bitsPerSample] != 8 || [rep isPlanar] ||
                (spp != 3 && spp != 4) ||
                ([rep bitmapFormat] & ~NSAlphaNonpremultipliedBitmapFormat) ||
                !([space isEqual:NSCalibratedRGBColorSpace] || [space isEqual:NSDeviceRGBColorSpace])) {
                if ([rep respondsToSelector:@selector(_convertToFormatBitsPerSample:samplesPerPixel:hasAlpha:isPlanar:colorSpaceName:bitmapFormat:bytesPerRow:bitsPerPixel:)]) {
                    rep = [rep _convertToFormatBitsPerSample:8 samplesPerPixel:[rep hasAlpha] ? 4 : 3
                                                    hasAlpha:[rep hasAlpha] isPlanar:NO
                                              colorSpaceName:NSCalibratedRGBColorSpace bitmapFormat:0
                                                 bytesPerRow:0 bitsPerPixel:0];
                } else {
                    rep = nil;
                }
            }
            if (rep && [rep bitmapData] && [rep pixelsWide] > 0 && [rep pixelsHigh] > 0) {
                filesThumbBoxScaleAndTurn([rep bitmapData],
                                          (int)[rep pixelsWide], (int)[rep pixelsHigh],
                                          (int)[rep bytesPerRow], (int)[rep samplesPerPixel],
                                          1, maxEdge, out);
                if (out->bytes) {
                    if (out->hasAlpha) filesThumbCompactAlphaIfOpaque(out);
                    out->kind = FilesThumbImage;
                    ok = YES;
                }
            }
        }
    }
    @catch (NSException *ex) {
        (void)ex;
    }
    [pool drain];
    return ok;
}

static BOOL filesThumbDecodeImageBytes(NSData *data, long maxEdge, FilesThumbPixels *out)
{
    if (!data || [data length] < 16) return NO;
    const unsigned char *p = (const unsigned char *)[data bytes];
    size_t len = [data length];
    if (len >= 3 && p[0] == 0xff && p[1] == 0xd8 && p[2] == 0xff) {
        return filesThumbDecodeJPEG(data, maxEdge, out);
    }
    if (len >= 8 && !png_sig_cmp(p, 0, 8)) {
        return filesThumbDecodePNG(p, len, maxEdge, YES, out);
    }
    return filesThumbDecodeViaLMPhoto(data, maxEdge, out);
}

// ---- SVG / SVGZ via gdk-pixbuf-2.0 + librsvg ----

static void filesSVGSizePrepared(GdkPixbufLoader *loader, gint width, gint height, gpointer userData)
{
    long maxEdge = *(long *)userData;
    if (maxEdge <= 0) maxEdge = FilesThumbMaxEdge;
    if (width <= 0 || height <= 0) {
        gdk_pixbuf_loader_set_size(loader, (int)maxEdge, (int)maxEdge);
        return;
    }
    double scale = (double)maxEdge / (double)MAX(width, height);
    if (scale > 1.0 && MAX(width, height) >= 64) {
        gdk_pixbuf_loader_set_size(loader, width, height);
    } else {
        int tw = (int)MAX(1, lround((double)width * scale));
        int th = (int)MAX(1, lround((double)height * scale));
        gdk_pixbuf_loader_set_size(loader, tw, th);
    }
}

static BOOL filesThumbDecodeSVG(NSData *data, long maxEdge, FilesThumbPixels *out)
{
    memset(out, 0, sizeof(*out));
    if (!data || ![data length] || [data length] > FilesThumbSVGLimit) return NO;
    GError *err = NULL;
    GdkPixbufLoader *loader = gdk_pixbuf_loader_new_with_mime_type("image/svg+xml", &err);
    if (!loader) {
        if (err) g_error_free(err);
        return NO;
    }
    long edge = maxEdge > 0 ? maxEdge : FilesThumbMaxEdge;
    g_signal_connect(loader, "size-prepared", G_CALLBACK(filesSVGSizePrepared), &edge);
    gboolean wrote = gdk_pixbuf_loader_write(loader, (const guchar *)[data bytes], [data length], &err);
    gboolean closed = gdk_pixbuf_loader_close(loader, wrote ? &err : NULL);
    GdkPixbuf *pix = (wrote && closed) ? gdk_pixbuf_loader_get_pixbuf(loader) : NULL;
    BOOL ok = NO;
    if (pix) {
        int w = gdk_pixbuf_get_width(pix);
        int h = gdk_pixbuf_get_height(pix);
        int ch = gdk_pixbuf_get_n_channels(pix);
        int stride = gdk_pixbuf_get_rowstride(pix);
        const guchar *src = gdk_pixbuf_get_pixels(pix);
        if (w > 0 && h > 0 && (ch == 3 || ch == 4) && src) {
            filesThumbBoxScaleAndTurn(src, w, h, stride, ch, 1, edge, out);
            if (out->bytes) {
                if (out->hasAlpha) filesThumbCompactAlphaIfOpaque(out);
                out->kind = FilesThumbImage;
                ok = YES;
            }
        }
    }
    if (err) g_error_free(err);
    g_object_unref(loader);
    return ok;
}

static NSImage *filesRenderSVGPreviewData(NSData *data, long maxEdge)
{
    FilesThumbPixels px;
    if (!filesThumbDecodeSVG(data, maxEdge > 0 ? maxEdge : 512, &px)) return nil;
    NSImage *img = filesThumbImageFromPixels(px.bytes, px.width, px.height, px.hasAlpha);
    filesThumbPixelsFree(&px);
    return img;
}

// ---- PDF page-1 renderer via poppler-glib + cairo ----

static BOOL filesThumbDecodePDF(NSData *data, long maxEdge, FilesThumbPixels *out, NSInteger *outPageCount)
{
    memset(out, 0, sizeof(*out));
    if (outPageCount) *outPageCount = 0;
    if (!data || ![data length]) return NO;
    GBytes *gbytes = g_bytes_new_static([data bytes], [data length]);
    if (!gbytes) return NO;
    GError *err = NULL;
    PopplerDocument *doc = poppler_document_new_from_bytes(gbytes, NULL, &err);
    g_bytes_unref(gbytes);
    if (!doc) {
        if (err) g_error_free(err);
        return NO;
    }
    int nPages = poppler_document_get_n_pages(doc);
    if (outPageCount) *outPageCount = nPages;
    if (nPages < 1) {
        g_object_unref(doc);
        return NO;
    }
    PopplerPage *page = poppler_document_get_page(doc, 0);
    if (!page) {
        g_object_unref(doc);
        return NO;
    }
    double pw = 0, ph = 0;
    poppler_page_get_size(page, &pw, &ph);
    if (!isfinite(pw) || !isfinite(ph) || pw <= 1.0 || ph <= 1.0 || pw > 100000.0 || ph > 100000.0) {
        g_object_unref(page);
        g_object_unref(doc);
        return NO;
    }
    long edge = maxEdge > 0 ? maxEdge : FilesThumbMaxEdge;
    double scale = (double)edge / fmax(pw, ph);
    int w = (int)MAX(1, lround(pw * scale));
    int h = (int)MAX(1, lround(ph * scale));
    cairo_surface_t *surf = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, w, h);
    cairo_t *cr = cairo_create(surf);
    cairo_set_source_rgb(cr, 1.0, 1.0, 1.0);
    cairo_paint(cr);
    cairo_scale(cr, (double)w / pw, (double)h / ph);
    poppler_page_render(page, cr);
    cairo_destroy(cr);
    BOOL ok = filesThumbFromCairoARGB32(surf, FilesThumbDocument, out);
    cairo_surface_destroy(surf);
    g_object_unref(page);
    g_object_unref(doc);
    return ok;
}

static NSImage *filesRenderPDFPreviewData(NSData *data, long maxEdge, NSInteger *outPageCount)
{
    FilesThumbPixels px;
    if (!filesThumbDecodePDF(data, maxEdge > 0 ? maxEdge : 1024, &px, outPageCount)) return nil;
    NSImage *img = filesThumbImageFromPixels(px.bytes, px.width, px.height, NO);
    filesThumbPixelsFree(&px);
    return img;
}

// ---- Pure-C RTF, XML text extractors & Cairo miniature page renderer ----

static NSString *filesThumbStripRTF(NSData *data)
{
    if (!data || ![data length]) return nil;
    const unsigned char *s = (const unsigned char *)[data bytes];
    size_t len = [data length];
    if (len < 6 || memcmp(s, "{\\rtf", 5) != 0) return nil;

    NSMutableString *out = [NSMutableString stringWithCapacity:MIN((size_t)4096, len)];
    int depth = 0;
    int skipDepth = -1;
    BOOL pendingDest = NO;
    size_t i = 0;
    while (i < len && [out length] < 4096) {
        unsigned char c = s[i++];
        if (c == '{') {
            depth++;
            pendingDest = YES;
            continue;
        }
        if (c == '}') {
            if (skipDepth == depth) skipDepth = -1;
            if (depth > 0) depth--;
            pendingDest = NO;
            continue;
        }
        if (c == '\\') {
            if (i >= len) break;
            unsigned char nc = s[i];
            if (nc == '{' || nc == '}' || nc == '\\') {
                i++;
                if (skipDepth < 0) [out appendFormat:@"%c", (char)nc];
                pendingDest = NO;
                continue;
            }
            if (nc == '*') {
                i++;
                if (skipDepth < 0 && pendingDest) skipDepth = depth;
                pendingDest = NO;
                continue;
            }
            if (nc == '\'') {
                i++;
                if (i + 1 < len && isxdigit(s[i]) && isxdigit(s[i + 1])) {
                    char hex[3] = { (char)s[i], (char)s[i + 1], '\0' };
                    i += 2;
                    unsigned int byteVal = 0;
                    sscanf(hex, "%x", &byteVal);
                    if (skipDepth < 0 && byteVal >= 32) {
                        unichar uch = (unichar)byteVal;
                        [out appendString:[NSString stringWithCharacters:&uch length:1]];
                    }
                }
                pendingDest = NO;
                continue;
            }
            if (nc == '\n' || nc == '\r') {
                i++;
                if (skipDepth < 0) [out appendString:@"\n"];
                pendingDest = NO;
                continue;
            }
            if (!isalpha(nc)) {
                i++;
                pendingDest = NO;
                continue;
            }
            char word[36];
            size_t wl = 0;
            while (i < len && isalpha(s[i]) && wl + 1 < sizeof(word)) {
                word[wl++] = (char)s[i++];
            }
            word[wl] = '\0';
            BOOL hasParam = NO;
            int param = 0;
            int sign = 1;
            if (i < len && (s[i] == '-' || isdigit(s[i]))) {
                hasParam = YES;
                if (s[i] == '-') { sign = -1; i++; }
                while (i < len && isdigit(s[i])) {
                    if (param < 1000000) param = param * 10 + (s[i] - '0');
                    i++;
                }
                param *= sign;
            }
            if (i < len && s[i] == ' ') i++;
            if (pendingDest && (!strcmp(word, "fonttbl") || !strcmp(word, "colortbl") ||
                                !strcmp(word, "stylesheet") || !strcmp(word, "info") ||
                                !strcmp(word, "pict") || !strcmp(word, "object") ||
                                !strcmp(word, "header") || !strcmp(word, "footer"))) {
                if (skipDepth < 0) skipDepth = depth;
            }
            pendingDest = NO;
            if (skipDepth >= 0) continue;
            if (!strcmp(word, "par") || !strcmp(word, "line") || !strcmp(word, "row")) {
                [out appendString:@"\n"];
            } else if (!strcmp(word, "tab")) {
                [out appendString:@"    "];
            } else if (!strcmp(word, "u") && hasParam) {
                int cp = param < 0 ? (param + 65536) : param;
                if (cp >= 32 && cp <= 0xffff) {
                    unichar uch = (unichar)cp;
                    [out appendString:[NSString stringWithCharacters:&uch length:1]];
                }
                if (i < len) i++; // skip fallback char
            }
            continue;
        }
        pendingDest = NO;
        if (skipDepth >= 0) continue;
        if (c == '\r' || c == '\n') continue;
        if (c >= 32 && c < 127) {
            unichar uch = (unichar)c;
            [out appendString:[NSString stringWithCharacters:&uch length:1]];
        }
    }
    return out;
}

static NSString *filesThumbStripXMLText(NSData *data, BOOL isDOCX)
{
    if (!data || ![data length]) return nil;
    const unsigned char *s = (const unsigned char *)[data bytes];
    size_t len = [data length];
    NSMutableString *out = [NSMutableString stringWithCapacity:2048];
    size_t i = 0;
    BOOL inTag = NO;
    char tag[32];
    size_t tl = 0;
    while (i < len && [out length] < 4096) {
        unsigned char c = s[i++];
        if (c == '<') {
            inTag = YES;
            tl = 0;
            continue;
        }
        if (inTag) {
            if (c == '>') {
                inTag = NO;
                tag[tl] = '\0';
                if ((isDOCX && (!strcmp(tag, "/w:p") || !strcmp(tag, "w:br/") || !strcmp(tag, "w:br"))) ||
                    (!isDOCX && (!strcmp(tag, "/text:p") || !strcmp(tag, "/text:h") || !strcmp(tag, "text:line-break/")))) {
                    [out appendString:@"\n"];
                } else if ((isDOCX && (!strcmp(tag, "w:tab/") || !strcmp(tag, "w:tab"))) ||
                           (!isDOCX && (!strcmp(tag, "text:tab/") || !strcmp(tag, "text:tab")))) {
                    [out appendString:@"  "];
                }
            } else if (tl + 1 < sizeof(tag) && c != ' ') {
                tag[tl++] = (char)c;
            }
            continue;
        }
        if (c == '&') {
            char ent[16];
            size_t el = 0;
            size_t j = i;
            while (j < len && s[j] != ';' && el + 1 < sizeof(ent)) ent[el++] = (char)s[j++];
            if (j < len && s[j] == ';') {
                ent[el] = '\0';
                i = j + 1;
                if (!strcmp(ent, "amp")) [out appendString:@"&"];
                else if (!strcmp(ent, "lt")) [out appendString:@"<"];
                else if (!strcmp(ent, "gt")) [out appendString:@">"];
                else if (!strcmp(ent, "quot")) [out appendString:@"\""];
                else if (!strcmp(ent, "apos")) [out appendString:@"'"];
                else if (!strcmp(ent, "nbsp")) [out appendString:@" "];
                continue;
            }
        }
        if (c == '\r' || c == '\n') continue;
        if (c >= 32) {
            // Decode UTF-8 byte sequence safely by collecting contiguous text chunk
            size_t start = i - 1;
            while (i < len && s[i] != '<' && s[i] != '&' && s[i] != '\r' && s[i] != '\n') i++;
            NSString *chunk = [[[NSString alloc] initWithBytes:s + start length:i - start encoding:NSUTF8StringEncoding] autorelease];
            if (chunk) [out appendString:chunk];
        }
    }
    return out;
}

static BOOL filesThumbIsCodeExt(NSString *ext)
{
    return [[NSArray arrayWithObjects:@"m", @"h", @"c", @"cpp", @"cc", @"hpp", @"py", @"sh",
             @"json", @"plist", @"xml", @"html", @"htm", @"css", @"js", @"ts", @"tsx", @"jsx",
             @"rs", @"go", @"rb", @"java", @"sql", @"toml", @"yml", @"yaml", @"ini", @"cfg", @"conf", @"log", nil]
            containsObject:ext];
}

static void filesThumbCairoDrawTruncated(cairo_t *cr, const char *utf8, double x, double y, double maxW)
{
    if (!utf8 || !utf8[0] || maxW < 4.0) return;
    cairo_text_extents_t ext;
    cairo_text_extents(cr, utf8, &ext);
    if (ext.x_advance <= maxW) {
        cairo_move_to(cr, x, y);
        cairo_show_text(cr, utf8);
        return;
    }
    char buf[256];
    size_t len = strlen(utf8);
    if (len >= sizeof(buf)) len = sizeof(buf) - 1;
    memcpy(buf, utf8, len);
    buf[len] = '\0';
    while (len > 1) {
        len--;
        while (len > 0 && ((unsigned char)buf[len] & 0xc0) == 0x80) len--;
        buf[len] = '\0';
        cairo_text_extents(cr, buf, &ext);
        if (ext.x_advance <= maxW) break;
    }
    cairo_move_to(cr, x, y);
    cairo_show_text(cr, buf);
}

static BOOL filesThumbRenderTextPage(NSString *text, NSString *ext, FilesThumbPixels *out)
{
    memset(out, 0, sizeof(*out));
    if (![text length]) return NO;

    const int W = 198, H = 256;
    cairo_surface_t *surf = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, W, H);
    cairo_t *cr = cairo_create(surf);

    // Crisp white miniature paper sheet
    cairo_set_source_rgb(cr, 1.0, 1.0, 1.0);
    cairo_paint(cr);

    BOOL isMD = isMarkdownExtension(ext);
    BOOL isCode = !isMD && filesThumbIsCodeExt(ext);
    double padX = isCode ? 20.0 : 16.0;
    double maxW = W - padX - 12.0;

    if (isCode) {
        cairo_set_source_rgb(cr, 0.953, 0.961, 0.976);
        cairo_rectangle(cr, 0, 0, 15.0, H);
        cairo_fill(cr);
        cairo_set_source_rgb(cr, 0.87, 0.89, 0.93);
        cairo_rectangle(cr, 15.0, 0, 1.0, H);
        cairo_fill(cr);
    }

    NSString *normalized = [text stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"];
    normalized = [normalized stringByReplacingOccurrencesOfString:@"\r" withString:@"\n"];
    NSArray *lines = [normalized componentsSeparatedByString:@"\n"];

    double y = 18.0;
    BOOL inFence = NO;
    BOOL renderedAny = NO;
    NSUInteger lineIndex = 0;

    for (NSString *rawLine in lines) {
        if (y > H - 14.0) break;
        lineIndex++;
        NSString *line = [rawLine stringByReplacingOccurrencesOfString:@"\t" withString:@"  "];
        NSString *trimmed = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (![trimmed length]) {
            y += isCode ? 6.5 : 7.5;
            continue;
        }
        renderedAny = YES;

        if (isMD) {
            if ([trimmed hasPrefix:@"```"]) {
                inFence = !inFence;
                y += 4.0;
                continue;
            }
            if (inFence) {
                cairo_set_source_rgb(cr, 0.945, 0.957, 0.976);
                cairo_rectangle(cr, padX - 4.0, y - 8.0, maxW + 6.0, 11.0);
                cairo_fill(cr);
                cairo_select_font_face(cr, "monospace", CAIRO_FONT_SLANT_NORMAL, CAIRO_FONT_WEIGHT_NORMAL);
                cairo_set_font_size(cr, 7.6);
                cairo_set_source_rgb(cr, 0.17, 0.22, 0.31);
                filesThumbCairoDrawTruncated(cr, [line UTF8String], padX, y, maxW - 2.0);
                y += 11.0;
                continue;
            }
            if ([trimmed hasPrefix:@"### "]) {
                cairo_select_font_face(cr, "sans-serif", CAIRO_FONT_SLANT_NORMAL, CAIRO_FONT_WEIGHT_BOLD);
                cairo_set_font_size(cr, 9.2);
                cairo_set_source_rgb(cr, 0.11, 0.14, 0.20);
                filesThumbCairoDrawTruncated(cr, [[trimmed substringFromIndex:4] UTF8String], padX, y + 1.0, maxW);
                y += 13.5;
                continue;
            }
            if ([trimmed hasPrefix:@"## "]) {
                cairo_select_font_face(cr, "sans-serif", CAIRO_FONT_SLANT_NORMAL, CAIRO_FONT_WEIGHT_BOLD);
                cairo_set_font_size(cr, 10.6);
                cairo_set_source_rgb(cr, 0.10, 0.13, 0.19);
                filesThumbCairoDrawTruncated(cr, [[trimmed substringFromIndex:3] UTF8String], padX, y + 2.0, maxW);
                y += 15.5;
                continue;
            }
            if ([trimmed hasPrefix:@"# "]) {
                cairo_select_font_face(cr, "sans-serif", CAIRO_FONT_SLANT_NORMAL, CAIRO_FONT_WEIGHT_BOLD);
                cairo_set_font_size(cr, 13.0);
                cairo_set_source_rgb(cr, 0.08, 0.10, 0.15);
                filesThumbCairoDrawTruncated(cr, [[trimmed substringFromIndex:2] UTF8String], padX, y + 3.0, maxW);
                cairo_set_source_rgb(cr, 0.84, 0.87, 0.92);
                cairo_rectangle(cr, padX, y + 6.5, maxW, 1.0);
                cairo_fill(cr);
                y += 19.0;
                continue;
            }
            if ([trimmed hasPrefix:@"- "] || [trimmed hasPrefix:@"* "]) {
                cairo_set_source_rgb(cr, 0.259, 0.388, 0.922); // #4263EB accent bullet
                cairo_arc(cr, padX + 2.5, y - 2.6, 1.8, 0, 2.0 * M_PI);
                cairo_fill(cr);
                cairo_select_font_face(cr, "sans-serif", CAIRO_FONT_SLANT_NORMAL, CAIRO_FONT_WEIGHT_NORMAL);
                cairo_set_font_size(cr, 8.6);
                cairo_set_source_rgb(cr, 0.16, 0.20, 0.28);
                filesThumbCairoDrawTruncated(cr, [[trimmed substringFromIndex:2] UTF8String], padX + 9.0, y, maxW - 9.0);
                y += 11.8;
                continue;
            }
            cairo_select_font_face(cr, "sans-serif", CAIRO_FONT_SLANT_NORMAL, CAIRO_FONT_WEIGHT_NORMAL);
            cairo_set_font_size(cr, 8.6);
            cairo_set_source_rgb(cr, 0.16, 0.20, 0.28);
            filesThumbCairoDrawTruncated(cr, [trimmed UTF8String], padX, y, maxW);
            y += 11.5;
        } else if (isCode) {
            cairo_select_font_face(cr, "monospace", CAIRO_FONT_SLANT_NORMAL, CAIRO_FONT_WEIGHT_NORMAL);
            cairo_set_font_size(cr, 7.2);
            BOOL isComment = [trimmed hasPrefix:@"#"] || [trimmed hasPrefix:@"//"] ||
                             [trimmed hasPrefix:@"/*"] || [trimmed hasPrefix:@"*"];
            if (isComment) cairo_set_source_rgb(cr, 0.42, 0.47, 0.56);
            else cairo_set_source_rgb(cr, 0.12, 0.16, 0.24);
            filesThumbCairoDrawTruncated(cr, [line UTF8String], padX, y, maxW);
            y += 9.8;
        } else {
            BOOL titleLine = (lineIndex == 1 && [trimmed length] <= 42);
            cairo_select_font_face(cr, "sans-serif", CAIRO_FONT_SLANT_NORMAL,
                                   titleLine ? CAIRO_FONT_WEIGHT_BOLD : CAIRO_FONT_WEIGHT_NORMAL);
            cairo_set_font_size(cr, titleLine ? 10.6 : 8.5);
            cairo_set_source_rgb(cr, titleLine ? 0.08 : 0.16, titleLine ? 0.11 : 0.20, titleLine ? 0.16 : 0.28);
            filesThumbCairoDrawTruncated(cr, [trimmed UTF8String], padX, y + (titleLine ? 1.0 : 0.0), maxW);
            y += titleLine ? 14.5 : 11.2;
        }
    }

    BOOL ok = renderedAny && filesThumbFromCairoARGB32(surf, FilesThumbDocument, out);
    cairo_destroy(cr);
    cairo_surface_destroy(surf);
    return ok;
}

static BOOL filesThumbDecodeTextFile(const char *cpath, NSString *ext, FilesThumbPixels *out)
{
    memset(out, 0, sizeof(*out));
    NSData *data = filesThumbReadBoundedFile(cpath, FilesThumbTextReadLimit, NULL, YES);
    if (!data || ![data length]) return NO;
    NSString *text = [ext isEqual:@"rtf"] ? filesThumbStripRTF(data) : filesTextIn(data);
    if (![text length]) return NO;
    return filesThumbRenderTextPage(text, ext, out);
}

// ---- Office / EPUB embedded thumbnail or XML text fallback via libarchive ----

static NSData *filesThumbReadArchiveEntryBytes(struct archive *a, size_t maxBytes)
{
    NSMutableData *buf = [NSMutableData data];
    unsigned char chunk[16384];
    size_t total = 0;
    for (;;) {
        la_ssize_t n = archive_read_data(a, chunk, sizeof(chunk));
        if (n < 0) return nil;
        if (n == 0) break;
        if (total + (size_t)n > maxBytes) {
            size_t take = maxBytes - total;
            if (take > 0) [buf appendBytes:chunk length:take];
            break;
        }
        [buf appendBytes:chunk length:(size_t)n];
        total += (size_t)n;
    }
    return [buf length] ? buf : nil;
}

static BOOL filesThumbDecodeOfficeOrEPUB(const char *cpath, NSString *ext, volatile int *cancelFlag, FilesThumbPixels *out)
{
    memset(out, 0, sizeof(*out));
    struct stat st;
    NSData *zipData = filesThumbReadBoundedFile(cpath, FilesPictureLimit, &st, NO);
    if (!zipData || ![zipData length]) return NO;

    struct archive *a = archive_read_new();
    archive_read_support_format_zip(a);
    if (archive_read_open_memory(a, [zipData bytes], [zipData length]) != ARCHIVE_OK) {
        archive_read_free(a);
        return NO;
    }

    NSData *thumbData = nil;
    NSData *coverFallback = nil;
    NSData *xmlFallback = nil;
    BOOL isEPUB = [ext isEqual:@"epub"];
    BOOL isDOCX = [ext isEqual:@"docx"];
    BOOL isODT = [ext isEqual:@"odt"];

    struct archive_entry *entry = NULL;
    int seen = 0;
    while (seen++ < FilesThumbOfficeMaxEntries && archive_read_next_header(a, &entry) == ARCHIVE_OK) {
        if (cancelFlag && *cancelFlag) break;
        const char *nameRaw = archive_entry_pathname(entry);
        if (!nameRaw) continue;
        NSString *name = [[NSString stringWithUTF8String:nameRaw] lowercaseString];
        if (!name) continue;
        if ([name isEqual:@"docprops/thumbnail.jpeg"] ||
            [name isEqual:@"docprops/thumbnail.jpg"] ||
            [name isEqual:@"docprops/thumbnail.png"] ||
            [name isEqual:@"thumbnails/thumbnail.png"] ||
            [name isEqual:@"thumbnails/thumbnail.jpeg"] ||
            [name isEqual:@"thumbnails/thumbnail.jpg"]) {
            thumbData = filesThumbReadArchiveEntryBytes(a, FilesThumbOfficeEntryLimit);
            break;
        }
        if (isEPUB && !coverFallback) {
            NSString *base = [name lastPathComponent];
            NSString *eext = [base pathExtension];
            if ([base rangeOfString:@"cover"].location != NSNotFound &&
                ([eext isEqual:@"jpg"] || [eext isEqual:@"jpeg"] || [eext isEqual:@"png"])) {
                coverFallback = filesThumbReadArchiveEntryBytes(a, FilesThumbOfficeEntryLimit);
            }
        }
        if (!thumbData && !xmlFallback &&
            ((isDOCX && [name isEqual:@"word/document.xml"]) ||
             (isODT && [name isEqual:@"content.xml"]))) {
            xmlFallback = filesThumbReadArchiveEntryBytes(a, 32768);
        }
    }
    archive_read_free(a);

    if (cancelFlag && *cancelFlag) return NO;
    NSData *imageBytes = thumbData ?: coverFallback;
    if (imageBytes && filesThumbDecodeImageBytes(imageBytes, FilesThumbMaxEdge, out)) {
        out->kind = FilesThumbOfficeThumb;
        return YES;
    }
    if (xmlFallback && (isDOCX || isODT)) {
        NSString *plain = filesThumbStripXMLText(xmlFallback, isDOCX);
        NSString *trimmed = [plain stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if ([trimmed length] >= 8 && filesThumbRenderTextPage(plain, @"txt", out)) {
            out->kind = FilesThumbDocument;
            return YES;
        }
    }
    return NO;
}

// ---- Video poster & Audio cover art via GStreamer (Lane 3) ----

static double filesThumbMeanLuma(const unsigned char *rgb, int w, int h)
{
    if (!rgb || w <= 0 || h <= 0) return 0.0;
    size_t total = (size_t)w * (size_t)h;
    size_t step = total > 4096 ? (total / 4096) : 1;
    double sum = 0.0;
    size_t count = 0;
    for (size_t i = 0; i < total; i += step) {
        const unsigned char *p = rgb + i * 3;
        sum += 0.299 * p[0] + 0.587 * p[1] + 0.114 * p[2];
        count++;
    }
    return count ? (sum / (double)count) : 0.0;
}

static BOOL filesThumbDecodeMedia(const char *cpath, BOOL isVideo, volatile int *cancelFlag, FilesThumbPixels *out)
{
    memset(out, 0, sizeof(*out));
    struct stat st;
    if (!cpath || !cpath[0] || lstat(cpath, &st) != 0 || !S_ISREG(st.st_mode) ||
        st.st_size <= 0 || (unsigned long long)st.st_size > FilesThumbVideoMaxBytes) {
        return NO;
    }
    if (!lumenEnsureGStreamer()) return NO;
    gchar *uri = gst_filename_to_uri(cpath, NULL);
    if (!uri) return NO;
    GstElement *pb = gst_element_factory_make("playbin", "lumen-thumb-playbin");
    if (!pb) {
        g_free(uri);
        return NO;
    }
    g_object_set(pb, "uri", uri, NULL);
    g_free(uri);

    GstElement *asink = gst_element_factory_make("fakesink", NULL);
    if (asink) {
        g_object_set(asink, "sync", FALSE, NULL);
        g_object_set(pb, "audio-sink", asink, NULL);
    }

    LumenMediaFrameBuffer *fb = NULL;
    GstAppSink *appSink = NULL;
    if (isVideo) {
        fb = (LumenMediaFrameBuffer *)calloc(1, sizeof(LumenMediaFrameBuffer));
        pthread_mutex_init(&fb->lock, NULL);
        fb->active = YES;
        GstElement *vbin = lumenCreateVideoBin(fb, FilesThumbMaxEdge, FilesThumbMaxEdge, &appSink);
        if (vbin) {
            g_object_set(appSink, "sync", FALSE, NULL);
            g_object_set(pb, "video-sink", vbin, NULL);
        }
    } else {
        GstElement *vsink = gst_element_factory_make("fakesink", NULL);
        if (vsink) {
            g_object_set(vsink, "sync", FALSE, NULL);
            g_object_set(pb, "video-sink", vsink, NULL);
        }
        gint flags = 0;
        g_object_get(pb, "flags", &flags, NULL);
        flags &= ~(1 | 8);
        g_object_set(pb, "flags", flags, NULL);
    }

    GstBus *bus = gst_element_get_bus(pb);
    gst_element_set_state(pb, GST_STATE_PAUSED);

    NSData *coverData = nil;
    GstClockTime waitMs = isVideo ? 1200 : 800;
    GstClockTime deadline = gst_util_get_timestamp() + waitMs * GST_MSECOND;
    BOOL gotAsyncDone = NO;

    while (gst_util_get_timestamp() < deadline) {
        if (cancelFlag && *cancelFlag) break;
        GstClockTime rem = deadline - gst_util_get_timestamp();
        GstMessage *m = gst_bus_timed_pop(bus, MIN(rem, (GstClockTime)(50 * GST_MSECOND)));
        if (!m) {
            if (gotAsyncDone) break;
            continue;
        }
        if (!isVideo && GST_MESSAGE_TYPE(m) == GST_MESSAGE_TAG && !coverData) {
            GstTagList *tags = NULL;
            gst_message_parse_tag(m, &tags);
            if (tags) {
                coverData = lumenExtractCoverArtData(tags);
                gst_tag_list_unref(tags);
            }
        } else if (GST_MESSAGE_TYPE(m) == GST_MESSAGE_ASYNC_DONE) {
            gotAsyncDone = YES;
            gst_message_unref(m);
            GstMessage *tm = NULL;
            while (!isVideo && !coverData && (tm = gst_bus_pop(bus)) != NULL) {
                if (GST_MESSAGE_TYPE(tm) == GST_MESSAGE_TAG) {
                    GstTagList *tags = NULL;
                    gst_message_parse_tag(tm, &tags);
                    if (tags) {
                        coverData = lumenExtractCoverArtData(tags);
                        gst_tag_list_unref(tags);
                    }
                }
                gst_message_unref(tm);
            }
            break;
        } else if (GST_MESSAGE_TYPE(m) == GST_MESSAGE_ERROR) {
            gst_message_unref(m);
            break;
        }
        gst_message_unref(m);
    }

    BOOL ok = NO;
    if (isVideo && fb && !(cancelFlag && *cancelFlag)) {
        uint64_t initialSeq = 0;
        double luma = 0.0;
        pthread_mutex_lock(&fb->lock);
        if (fb->rgb && fb->width > 0 && fb->height > 0) {
            initialSeq = fb->seq;
            luma = filesThumbMeanLuma(fb->rgb, fb->width, fb->height);
        }
        pthread_mutex_unlock(&fb->lock);

        gint64 durNs = GST_CLOCK_TIME_NONE;
        if (initialSeq > 0 && luma < 16.0 &&
            gst_element_query_duration(pb, GST_FORMAT_TIME, &durNs) && durNs > 3 * GST_SECOND) {
            double durSec = (double)durNs / (double)GST_SECOND;
            double seekSec = fmin(5.0, durSec * 0.10);
            if (gst_element_seek_simple(pb, GST_FORMAT_TIME,
                    (GstSeekFlags)(GST_SEEK_FLAG_FLUSH | GST_SEEK_FLAG_KEY_UNIT),
                    (gint64)(seekSec * GST_SECOND))) {
                GstClockTime seekEnd = gst_util_get_timestamp() + 600 * GST_MSECOND;
                while (gst_util_get_timestamp() < seekEnd) {
                    if (cancelFlag && *cancelFlag) break;
                    GstMessage *m = gst_bus_timed_pop(bus, 50 * GST_MSECOND);
                    if (m) gst_message_unref(m);
                    pthread_mutex_lock(&fb->lock);
                    uint64_t curSeq = fb->seq;
                    pthread_mutex_unlock(&fb->lock);
                    if (curSeq > initialSeq) break;
                }
            }
        }

        pthread_mutex_lock(&fb->lock);
        fb->active = NO;
        fb->scaleCapsFilter = NULL;
        if (fb->rgb && fb->width > 0 && fb->height > 0) {
            filesThumbBoxScaleAndTurn(fb->rgb, fb->width, fb->height, fb->width * 3, 3, 1, FilesThumbMaxEdge, out);
            if (out->bytes) {
                out->kind = FilesThumbVideo;
                ok = YES;
            }
        }
        pthread_mutex_unlock(&fb->lock);
    } else if (!isVideo && coverData && !(cancelFlag && *cancelFlag)) {
        if (filesThumbDecodeImageBytes(coverData, FilesThumbMaxEdge, out)) {
            out->kind = FilesThumbAudioCover;
            ok = YES;
        }
    }

    if (appSink) {
        GstAppSinkCallbacks empty;
        memset(&empty, 0, sizeof(empty));
        gst_app_sink_set_callbacks(appSink, &empty, NULL, NULL);
    }
    gst_element_set_state(pb, GST_STATE_NULL);
    gst_object_unref(bus);
    if (appSink) gst_object_unref(appSink);
    gst_object_unref(pb);
    if (fb) {
        free(fb->rgb);
        pthread_mutex_destroy(&fb->lock);
        free(fb);
    }
    return ok;
}

// ---- Disk cache I/O & pruning ----

static NSString *filesThumbDiskPath(NSString *canonicalPath, NSString **outBucketDir)
{
    NSString *root = filesThumbCacheRoot();
    if (!root || ![canonicalPath length]) return nil;
    gchar *hex = g_compute_checksum_for_string(G_CHECKSUM_SHA256, [canonicalPath UTF8String], -1);
    if (!hex) return nil;
    NSString *hash = [NSString stringWithUTF8String:hex];
    g_free(hex);
    if ([hash length] < 4) return nil;
    NSString *bucket = [root stringByAppendingPathComponent:[hash substringToIndex:2]];
    if (outBucketDir) *outBucketDir = bucket;
    return [bucket stringByAppendingPathComponent:[hash stringByAppendingString:@".lth"]];
}

static BOOL filesThumbEnsureDir(NSString *dir)
{
    if (![dir length]) return NO;
    return [[NSFileManager defaultManager] createDirectoryAtPath:dir
                                     withIntermediateDirectories:YES
                                                      attributes:[NSDictionary dictionaryWithObject:[NSNumber numberWithUnsignedLong:0700]
                                                                                             forKey:NSFilePosixPermissions]
                                                           error:NULL];
}

static BOOL filesThumbReadDiskCache(NSString *canonicalPath, unsigned long long expectedSize,
                                    int64_t expectedMtimeMs, FilesThumbPixels *out, BOOL *outHit)
{
    if (outHit) *outHit = NO;
    memset(out, 0, sizeof(*out));
    if (filesPathSkipsDiskCache(canonicalPath)) return NO;
    NSString *filePath = filesThumbDiskPath(canonicalPath, NULL);
    if (!filePath) return NO;
    int fd = open([filePath fileSystemRepresentation], O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) return NO;
    FilesThumbDiskHeader hdr;
    ssize_t got = read(fd, &hdr, sizeof(hdr));
    if (got != (ssize_t)sizeof(hdr) ||
        memcmp(hdr.magic, "LMTH", 4) != 0 ||
        hdr.version != 1 ||
        hdr.fileSize != expectedSize ||
        hdr.mtimeMillis != expectedMtimeMs ||
        hdr.payloadLen > FilesThumbDiskMaxPayload) {
        close(fd);
        return NO;
    }
    if (hdr.kind == FilesThumbNone && hdr.payloadLen == 0) {
        close(fd);
        out->kind = FilesThumbNone;
        if (outHit) *outHit = YES;
        return YES;
    }
    if (hdr.payloadLen == 0 || hdr.width == 0 || hdr.height == 0 ||
        hdr.width > FilesThumbMaxEdge || hdr.height > FilesThumbMaxEdge) {
        close(fd);
        return NO;
    }
    unsigned char *payload = (unsigned char *)malloc(hdr.payloadLen);
    if (!payload) {
        close(fd);
        return NO;
    }
    size_t total = 0;
    while (total < hdr.payloadLen) {
        ssize_t n = read(fd, payload + total, hdr.payloadLen - total);
        if (n < 0) {
            if (errno == EINTR) continue;
            free(payload);
            close(fd);
            return NO;
        }
        if (n == 0) break;
        total += (size_t)n;
    }
    close(fd);
    if (total != hdr.payloadLen) {
        free(payload);
        return NO;
    }
    BOOL ok = filesThumbDecodePNG(payload, hdr.payloadLen, FilesThumbMaxEdge, NO, out);
    free(payload);
    if (!ok) return NO;
    out->kind = (FilesThumbKind)hdr.kind;
    out->hasAlpha = hdr.hasAlpha ? YES : NO;
    if (outHit) *outHit = YES;
    return YES;
}

static uint64_t gThumbTmpSeq = 0;
static int gThumbWritesSincePrune = 0;
static double gThumbLastPruneTime = 0.0;
static int gThumbPruneRunning = 0;

typedef struct {
    char *path;
    off_t size;
    time_t mtime;
} FilesThumbPruneEntry;

static int filesThumbComparePrune(const void *a, const void *b)
{
    const FilesThumbPruneEntry *ea = (const FilesThumbPruneEntry *)a;
    const FilesThumbPruneEntry *eb = (const FilesThumbPruneEntry *)b;
    if (ea->mtime < eb->mtime) return -1;
    if (ea->mtime > eb->mtime) return 1;
    return 0;
}

static void filesThumbPruneRun(void)
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSString *root = filesThumbCacheRoot();
    if (root) {
        const char *rootPath = [root fileSystemRepresentation];
        size_t rootLen = strlen(rootPath);
        DIR *top = opendir(rootPath);
        if (top) {
            size_t cap = 256, count = 0;
            unsigned long long totalBytes = 0;
            FilesThumbPruneEntry *list = (FilesThumbPruneEntry *)malloc(cap * sizeof(FilesThumbPruneEntry));
            struct dirent *bEnt;
            while (list && (bEnt = readdir(top)) != NULL) {
                if (bEnt->d_name[0] == '.') continue;
                size_t bl = strlen(bEnt->d_name);
                char bucketPath[PATH_MAX];
                if (rootLen + 1 + bl + 1 > sizeof(bucketPath)) continue;
                memcpy(bucketPath, rootPath, rootLen);
                bucketPath[rootLen] = '/';
                memcpy(bucketPath + rootLen + 1, bEnt->d_name, bl + 1);
                size_t bucketLen = rootLen + 1 + bl;
                DIR *sub = opendir(bucketPath);
                if (!sub) continue;
                struct dirent *fEnt;
                while ((fEnt = readdir(sub)) != NULL) {
                    size_t nl = strlen(fEnt->d_name);
                    if (nl < 5 || strcmp(fEnt->d_name + nl - 4, ".lth") != 0) continue;
                    char fp[PATH_MAX];
                    if (bucketLen + 1 + nl + 1 > sizeof(fp)) continue;
                    memcpy(fp, bucketPath, bucketLen);
                    fp[bucketLen] = '/';
                    memcpy(fp + bucketLen + 1, fEnt->d_name, nl + 1);
                    struct stat st;
                    if (lstat(fp, &st) != 0 || !S_ISREG(st.st_mode)) continue;
                    if (count == cap) {
                        cap *= 2;
                        FilesThumbPruneEntry *grown = (FilesThumbPruneEntry *)realloc(list, cap * sizeof(FilesThumbPruneEntry));
                        if (!grown) break;
                        list = grown;
                    }
                    list[count].path = strdup(fp);
                    list[count].size = st.st_size;
                    list[count].mtime = st.st_mtime;
                    totalBytes += (unsigned long long)st.st_size;
                    count++;
                }
                closedir(sub);
            }
            closedir(top);
            if (list && (count > FilesThumbDiskMaxFiles || totalBytes > FilesThumbDiskBudgetBytes)) {
                qsort(list, count, sizeof(FilesThumbPruneEntry), filesThumbComparePrune);
                unsigned long long targetBytes = (FilesThumbDiskBudgetBytes * 3) / 4;
                size_t targetCount = (FilesThumbDiskMaxFiles * 3) / 4;
                for (size_t i = 0; i < count && (count - i > targetCount || totalBytes > targetBytes); i++) {
                    if (list[i].path && unlink(list[i].path) == 0) {
                        totalBytes -= (unsigned long long)list[i].size;
                    }
                }
            }
            if (list) {
                for (size_t i = 0; i < count; i++) free(list[i].path);
                free(list);
            }
        }
    }
    [pool drain];
    __atomic_store_n(&gThumbPruneRunning, 0, __ATOMIC_SEQ_CST);
}

static void filesThumbSchedulePrune(void);

static void filesThumbWriteDiskCache(NSString *canonicalPath, unsigned long long fileSize,
                                     int64_t mtimeMs, const FilesThumbPixels *px)
{
    if (filesPathSkipsDiskCache(canonicalPath) || !px) return;
    NSString *bucket = nil;
    NSString *finalPath = filesThumbDiskPath(canonicalPath, &bucket);
    if (!finalPath || !bucket) return;
    if (!filesThumbEnsureDir(bucket)) return;
    chmod([bucket fileSystemRepresentation], 0700);
    chmod([[bucket stringByDeletingLastPathComponent] fileSystemRepresentation], 0700);

    NSData *payload = nil;
    if (px->kind != FilesThumbNone) {
        if (!filesThumbEncodeFastPNG(px, &payload) || !payload || [payload length] > FilesThumbDiskMaxPayload) return;
    }

    FilesThumbDiskHeader hdr;
    memset(&hdr, 0, sizeof(hdr));
    memcpy(hdr.magic, "LMTH", 4);
    hdr.version = 1;
    hdr.kind = (uint8_t)px->kind;
    hdr.hasAlpha = px->hasAlpha ? 1 : 0;
    hdr.width = (px->kind == FilesThumbNone) ? 0 : (uint16_t)px->width;
    hdr.height = (px->kind == FilesThumbNone) ? 0 : (uint16_t)px->height;
    hdr.fileSize = fileSize;
    hdr.mtimeMillis = mtimeMs;
    hdr.payloadLen = (uint32_t)[payload length];

    uint64_t seq = __atomic_add_fetch(&gThumbTmpSeq, 1, __ATOMIC_SEQ_CST);
    NSString *tmpPath = [bucket stringByAppendingPathComponent:
        [NSString stringWithFormat:@".tmp-%d-%lu-%llu", (int)getpid(), (unsigned long)pthread_self(), (unsigned long long)seq]];
    const char *tmpC = [tmpPath fileSystemRepresentation];
    int fd = open(tmpC, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (fd < 0) return;

    BOOL ok = YES;
    const unsigned char *hptr = (const unsigned char *)&hdr;
    size_t hleft = sizeof(hdr);
    while (hleft > 0) {
        ssize_t n = write(fd, hptr, hleft);
        if (n < 0) { if (errno == EINTR) continue; ok = NO; break; }
        hptr += n;
        hleft -= (size_t)n;
    }
    if (ok && [payload length] > 0) {
        const unsigned char *pptr = (const unsigned char *)[payload bytes];
        size_t pleft = [payload length];
        while (pleft > 0) {
            ssize_t n = write(fd, pptr, pleft);
            if (n < 0) { if (errno == EINTR) continue; ok = NO; break; }
            pptr += n;
            pleft -= (size_t)n;
        }
    }
    if (close(fd) != 0) ok = NO;
    if (!ok || rename(tmpC, [finalPath fileSystemRepresentation]) != 0) {
        unlink(tmpC);
        return;
    }

    int writes = __atomic_add_fetch(&gThumbWritesSincePrune, 1, __ATOMIC_SEQ_CST);
    double now = filesThumbMonotonic();
    if (writes >= FilesThumbPruneEveryWrites &&
        now - gThumbLastPruneTime >= FilesThumbPruneMinIntervalSec &&
        !__atomic_exchange_n(&gThumbPruneRunning, 1, __ATOMIC_SEQ_CST)) {
        __atomic_store_n(&gThumbWritesSincePrune, 0, __ATOMIC_SEQ_CST);
        gThumbLastPruneTime = now;
        filesThumbSchedulePrune();
    }
}

// ---- RAM LRU entry & async request objects ----

@interface FilesThumbEntry : NSObject {
@public
    NSString *path;
    unsigned long long fileSize;
    int64_t mtimeMs;
    FilesThumbKind kind;
    BOOL hasAlpha;
    NSImage *image;
    NSUInteger cost;
}
@end
@implementation FilesThumbEntry
- (void)dealloc
{
    [path release];
    [image release];
    [super dealloc];
}
@end

@interface FilesThumbRequest : NSObject {
@public
    NSString *path;
    NSString *cacheKey;
    NSString *ext;
    NSString *mount;
    BOOL isDrive;
    NSString *driveAccount;
    NSString *driveLabel;
    NSString *driveRelPath;
    unsigned long long fileSize;
    int64_t mtimeMs;
    int priority; // 2 = viewport, 1 = lookahead
    BOOL mayBeLate;
    volatile int cancelled;
}
@end
@implementation FilesThumbRequest
- (void)dealloc
{
    [path release];
    [cacheKey release];
    [ext release];
    [mount release];
    [driveAccount release];
    [driveLabel release];
    [driveRelPath release];
    [super dealloc];
}
@end

@interface FilesThumbPayload : NSObject {
@public
    NSString *path;
    unsigned long long fileSize;
    int64_t mtimeMs;
    FilesThumbKind kind;
    BOOL hasAlpha;
    int width;
    int height;
    NSData *pixels;
}
@end
@implementation FilesThumbPayload
- (void)dealloc
{
    [path release];
    [pixels release];
    [super dealloc];
}
@end

// ---- 3-lane thumbnail scheduler ----

static volatile int gThumbShutdown = 0;
static int gThumbWorkersActive = 0;

static void filesThumbOnExit(int status, void *unused)
{
    (void)unused;
    __atomic_store_n(&gThumbShutdown, 1, __ATOMIC_SEQ_CST);
    for (int i = 0; i < 15 && __atomic_load_n(&gThumbWorkersActive, __ATOMIC_SEQ_CST); i++) {
        usleep(10000);
    }
    if (__atomic_load_n(&gThumbWorkersActive, __ATOMIC_SEQ_CST)) {
        fflush(NULL);
        _exit(status);
    }
}

@interface FilesThumbnailManager : NSObject {
@public
    // Main-thread Tier-1 RAM LRU cache
    NSMutableDictionary *memByPath;
    NSMutableArray *memOrder; // oldest first, newest last
    NSUInteger memBytes;

    // Shared queues guarded by lock
    pthread_mutex_t lock;
    pthread_cond_t cacheCond;
    pthread_cond_t fastCond;
    pthread_cond_t heavyCond;
    pthread_cond_t remoteCond;
    BOOL workersStarted;
    BOOL remoteWorkersStarted;
    BOOL deliveryScheduled;
    BOOL updatePostScheduled;

    NSMutableDictionary *ownerDesired; // NSValue(owner) -> NSDictionary(cacheKey -> FilesThumbRequest)
    NSMutableDictionary *inFlight;     // cacheKey -> FilesThumbRequest
    NSMutableArray *cacheQueue;        // FilesThumbRequest
    NSMutableArray *fastQueue;         // FilesThumbRequest
    NSMutableArray *heavyQueue;        // FilesThumbRequest
    NSMutableArray *remoteQueue;       // FilesThumbRequest (Drive library.sock only)
    NSMutableArray *completedBatch;    // FilesThumbPayload
    NSMutableDictionary *slowMounts;   // mount -> NSNumber(expiry monotonic)
    NSMutableDictionary *remoteAccountBackoff; // lowercase account -> NSNumber(expiry monotonic)
    NSMutableDictionary *remoteItemBackoff;    // cacheKey -> NSNumber(expiry monotonic)
}
+ (FilesThumbnailManager *)shared;
- (FilesThumbEntry *)cachedEntryForNode:(FSNode *)node;
- (FilesThumbEntry *)cachedEntryForPath:(NSString *)path fileSize:(unsigned long long)size mtimeMs:(int64_t)mtimeMs;
- (void)updateRequests:(NSArray *)orderedRequests forOwner:(id)owner;
- (void)cancelOwner:(id)owner;
- (void)cancelUnder:(NSString *)rootPath;
- (void)clearRemoteBackoffForPath:(NSString *)rootPath;
- (void)invalidatePath:(NSString *)path;
- (void)shutdown;
- (BOOL)generateForRequest:(FilesThumbRequest *)req pixels:(FilesThumbPixels *)outPixels;
- (BOOL)generateSynchronouslyForPath:(NSString *)path pixels:(FilesThumbPixels *)outPixels;
- (void)cacheLaneLoop:(id)unused;
- (void)fastLaneLoop:(id)unused;
- (void)heavyLaneLoop:(id)unused;
- (void)remoteLaneLoop:(id)unused;
+ (void)pruneDiskCacheWorker:(id)unused;
@end

static void filesThumbSchedulePrune(void)
{
    [NSThread detachNewThreadSelector:@selector(pruneDiskCacheWorker:)
                             toTarget:[FilesThumbnailManager class]
                           withObject:nil];
}

static FilesThumbRequest *filesThumbPopHighest(NSMutableArray *queue)
{
    if (![queue count]) return nil;
    NSUInteger bestIdx = 0;
    int bestPri = ((FilesThumbRequest *)[queue objectAtIndex:0])->priority;
    for (NSUInteger i = 1; i < [queue count]; i++) {
        int pri = ((FilesThumbRequest *)[queue objectAtIndex:i])->priority;
        if (pri > bestPri) {
            bestPri = pri;
            bestIdx = i;
            if (bestPri >= 2) break;
        }
    }
    FilesThumbRequest *req = [[[queue objectAtIndex:bestIdx] retain] autorelease];
    [queue removeObjectAtIndex:bestIdx];
    return req;
}

static void filesThumbCacheRun(FilesThumbnailManager *mgr);
static void filesThumbRunGeneratorLane(FilesThumbnailManager *mgr, NSMutableArray *queue, pthread_cond_t *cond);
static void filesThumbRunRemoteLane(FilesThumbnailManager *mgr);

static FilesThumbKind filesThumbKindFromDriveHint(NSString *kindHint, NSString *ext)
{
    if ([kindHint isEqual:@"video"]) return FilesThumbVideo;
    if ([kindHint isEqual:@"audio"]) return FilesThumbAudioCover;
    if ([kindHint isEqual:@"office"]) return FilesThumbOfficeThumb;
    if ([kindHint isEqual:@"document"]) return FilesThumbDocument;
    if ([kindHint isEqual:@"image"]) return FilesThumbImage;
    if (isVideoExtension(ext)) return FilesThumbVideo;
    if (isAudioExtension(ext)) return FilesThumbAudioCover;
    if (isOfficeOrEbookExtension(ext)) return FilesThumbOfficeThumb;
    if (isPDFExtension(ext) || isThumbnailTextExtension(ext) || [ext isEqual:@"url"]) return FilesThumbDocument;
    return FilesThumbImage;
}

static BOOL filesThumbIsAccountWideReason(NSString *reason)
{
    return [reason isEqual:@"socket_error"] ||
           [reason isEqual:@"circuit_open"] ||
           [reason isEqual:@"offline"] ||
           [reason isEqual:@"auth"] ||
           [reason isEqual:@"rate_limited"] ||
           [reason isEqual:@"server_error"] ||
           [reason isEqual:@"not_mounted"] ||
           [reason isEqual:@"metered"];
}

static FilesThumbRemoteResult filesThumbQueryDriveSocket(FilesThumbRequest *req,
                                                         FilesThumbPixels *outPixels,
                                                         int *outRetryAfter,
                                                         BOOL *outAccountWide)
{
    memset(outPixels, 0, sizeof(*outPixels));
    if (outRetryAfter) *outRetryAfter = 15;
    if (outAccountWide) *outAccountWide = YES;

    const char *run = getenv("LUMEN_RUN");
    if (!run || run[0] != '/' || req->cancelled || __atomic_load_n(&gThumbShutdown, __ATOMIC_SEQ_CST)) {
        return FilesThumbRemoteUnavailable;
    }
    NSString *sockStr = [[NSString stringWithUTF8String:run] stringByAppendingPathComponent:@"library.sock"];
    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    const char *sockPath = [sockStr fileSystemRepresentation];
    if (!sockPath || strlen(sockPath) >= sizeof(addr.sun_path)) {
        return FilesThumbRemoteUnavailable;
    }
    strcpy(addr.sun_path, sockPath);

    NSDictionary *payload = [NSDictionary dictionaryWithObjectsAndKeys:
        @"drive", @"service",
        @"thumbnail", @"op",
        req->driveAccount ?: @"", @"account",
        req->driveLabel ?: @"", @"label",
        req->driveRelPath ?: @"", @"relPath",
        [NSNumber numberWithUnsignedLongLong:req->fileSize], @"fileSize",
        [NSNumber numberWithLongLong:req->mtimeMs], @"mtimeMs",
        [NSNumber numberWithInt:FilesThumbMaxEdge], @"maxEdge",
        nil];
    NSData *json = [NSJSONSerialization dataWithJSONObject:payload options:0 error:NULL];
    if (!json || ![json length]) return FilesThumbRemoteUnavailable;
    NSMutableData *outgoing = [NSMutableData dataWithData:json];
    [outgoing appendBytes:"\n" length:1];

    int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC | SOCK_NONBLOCK, 0);
    if (fd < 0) return FilesThumbRemoteUnavailable;

    double sendDeadline = filesThumbMonotonic() + (double)FilesThumbRemoteSendTimeoutMs / 1000.0;
    BOOL connected = NO;
    int rc = connect(fd, (struct sockaddr *)&addr, sizeof(addr));
    if (rc == 0) {
        connected = YES;
    } else if (errno == EINPROGRESS) {
        while (!req->cancelled && !__atomic_load_n(&gThumbShutdown, __ATOMIC_SEQ_CST)) {
            double rem = sendDeadline - filesThumbMonotonic();
            if (rem <= 0.0) break;
            struct pollfd pfd = { fd, POLLOUT, 0 };
            int waitMs = (int)MIN(200.0, MAX(1.0, rem * 1000.0));
            int pr = poll(&pfd, 1, waitMs);
            if (pr > 0) {
                int soErr = 0;
                socklen_t len = sizeof(soErr);
                if (getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &len) == 0 && soErr == 0) {
                    connected = YES;
                }
                break;
            }
            if (pr < 0 && errno != EINTR) break;
        }
    }
    if (!connected) {
        close(fd);
        return FilesThumbRemoteUnavailable;
    }

    const unsigned char *sendBuf = (const unsigned char *)[outgoing bytes];
    size_t sendLen = [outgoing length], sent = 0;
    BOOL sendOK = YES;
    while (sent < sendLen) {
        if (req->cancelled || __atomic_load_n(&gThumbShutdown, __ATOMIC_SEQ_CST)) {
            sendOK = NO;
            break;
        }
        double rem = sendDeadline - filesThumbMonotonic();
        if (rem <= 0.0) { sendOK = NO; break; }
        ssize_t n = send(fd, sendBuf + sent, sendLen - sent, MSG_NOSIGNAL);
        if (n > 0) {
            sent += (size_t)n;
            continue;
        }
        if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR)) {
            struct pollfd pfd = { fd, POLLOUT, 0 };
            poll(&pfd, 1, (int)MIN(200.0, MAX(1.0, rem * 1000.0)));
            continue;
        }
        sendOK = NO;
        break;
    }
    if (!sendOK) {
        close(fd);
        return FilesThumbRemoteUnavailable;
    }

    double recvDeadline = filesThumbMonotonic() + (double)FilesThumbRemoteRecvTimeoutMs / 1000.0;
    NSMutableData *incoming = [NSMutableData data];
    BOOL recvOK = NO;
    char buf[32768];
    while (!req->cancelled && !__atomic_load_n(&gThumbShutdown, __ATOMIC_SEQ_CST)) {
        double rem = recvDeadline - filesThumbMonotonic();
        if (rem <= 0.0) break;
        struct pollfd pfd = { fd, POLLIN, 0 };
        int pr = poll(&pfd, 1, (int)MIN(200.0, MAX(1.0, rem * 1000.0)));
        if (pr == 0) continue;
        if (pr < 0) {
            if (errno == EINTR) continue;
            break;
        }
        ssize_t n = recv(fd, buf, sizeof(buf), 0);
        if (n > 0) {
            if ([incoming length] + (NSUInteger)n > FilesThumbRemoteMaxReplyBytes) {
                if (outAccountWide) *outAccountWide = NO;
                break;
            }
            [incoming appendBytes:buf length:(NSUInteger)n];
            if (memchr(buf, '\n', (size_t)n) != NULL) {
                recvOK = YES;
                break;
            }
            continue;
        }
        if (n == 0) {
            if ([incoming length] > 0) recvOK = YES;
            break;
        }
        if (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR) continue;
        break;
    }
    close(fd);
    if (!recvOK || req->cancelled || __atomic_load_n(&gThumbShutdown, __ATOMIC_SEQ_CST)) {
        return FilesThumbRemoteUnavailable;
    }

    const unsigned char *bytes = (const unsigned char *)[incoming bytes];
    NSUInteger len = [incoming length];
    const unsigned char *nl = (const unsigned char *)memchr(bytes, '\n', len);
    NSData *jsonLine = nl ? [NSData dataWithBytes:bytes length:(NSUInteger)(nl - bytes)] : incoming;
    id parsed = [NSJSONSerialization JSONObjectWithData:jsonLine options:0 error:NULL];
    if (![parsed isKindOfClass:[NSDictionary class]]) {
        return FilesThumbRemoteUnavailable;
    }
    NSDictionary *reply = (NSDictionary *)parsed;
    NSString *status = [reply objectForKey:@"status"];
    if ([status isEqual:@"none"]) {
        return FilesThumbRemoteNone;
    }
    if ([status isEqual:@"ok"]) {
        NSString *b64 = [reply objectForKey:@"data"];
        if (![b64 isKindOfClass:[NSString class]] || ![b64 length] ||
            [b64 length] > FilesThumbRemoteMaxBase64Bytes) {
            if (outAccountWide) *outAccountWide = NO;
            if (outRetryAfter) *outRetryAfter = 60;
            return FilesThumbRemoteUnavailable;
        }
        const char *b64Str = [b64 UTF8String];
        if (!b64Str) {
            if (outAccountWide) *outAccountWide = NO;
            return FilesThumbRemoteUnavailable;
        }
        gsize decodedLen = 0;
        guchar *decoded = g_base64_decode(b64Str, &decodedLen);
        if (!decoded || decodedLen < 16 || decodedLen > FilesThumbRemoteMaxImageBytes) {
            if (decoded) g_free(decoded);
            if (outAccountWide) *outAccountWide = NO;
            if (outRetryAfter) *outRetryAfter = 60;
            return FilesThumbRemoteUnavailable;
        }
        NSData *rawData = [NSData dataWithBytes:decoded length:decodedLen];
        g_free(decoded);
        if (!filesThumbDecodeImageBytes(rawData, FilesThumbMaxEdge, outPixels)) {
            filesThumbPixelsFree(outPixels);
            if (outAccountWide) *outAccountWide = NO;
            if (outRetryAfter) *outRetryAfter = 60;
            return FilesThumbRemoteUnavailable;
        }
        NSString *kindHint = [reply objectForKey:@"kind"];
        outPixels->kind = filesThumbKindFromDriveHint(
            [kindHint isKindOfClass:[NSString class]] ? kindHint : nil, req->ext);
        if (outRetryAfter) *outRetryAfter = 0;
        if (outAccountWide) *outAccountWide = NO;
        return FilesThumbRemoteOK;
    }

    NSString *reason = [reply objectForKey:@"reason"];
    id retryObj = [reply objectForKey:@"retryAfter"];
    int retrySec = ([retryObj respondsToSelector:@selector(intValue)]) ? [retryObj intValue] : 30;
    if (retrySec < 1) retrySec = 15;
    if (retrySec > 300) retrySec = 300;
    if (outRetryAfter) *outRetryAfter = retrySec;
    if (outAccountWide) {
        *outAccountWide = [reason isKindOfClass:[NSString class]]
            ? filesThumbIsAccountWideReason(reason)
            : YES;
    }
    return FilesThumbRemoteUnavailable;
}

@implementation FilesThumbnailManager

+ (FilesThumbnailManager *)shared
{
    static FilesThumbnailManager *shared;
    if (!shared) {
        shared = [[self alloc] init];
        on_exit(filesThumbOnExit, NULL);
    }
    return shared;
}

- (id)init
{
    self = [super init];
    if (!self) return nil;
    memByPath = [NSMutableDictionary new];
    memOrder = [NSMutableArray new];
    ownerDesired = [NSMutableDictionary new];
    inFlight = [NSMutableDictionary new];
    cacheQueue = [NSMutableArray new];
    fastQueue = [NSMutableArray new];
    heavyQueue = [NSMutableArray new];
    remoteQueue = [NSMutableArray new];
    completedBatch = [NSMutableArray new];
    slowMounts = [NSMutableDictionary new];
    remoteAccountBackoff = [NSMutableDictionary new];
    remoteItemBackoff = [NSMutableDictionary new];
    pthread_mutex_init(&lock, NULL);
    pthread_cond_init(&cacheCond, NULL);
    pthread_cond_init(&fastCond, NULL);
    pthread_cond_init(&heavyCond, NULL);
    pthread_cond_init(&remoteCond, NULL);
    return self;
}

- (void)dealloc
{
    [memByPath release];
    [memOrder release];
    [ownerDesired release];
    [inFlight release];
    [cacheQueue release];
    [fastQueue release];
    [heavyQueue release];
    [remoteQueue release];
    [completedBatch release];
    [slowMounts release];
    [remoteAccountBackoff release];
    [remoteItemBackoff release];
    pthread_cond_destroy(&cacheCond);
    pthread_cond_destroy(&fastCond);
    pthread_cond_destroy(&heavyCond);
    pthread_cond_destroy(&remoteCond);
    pthread_mutex_destroy(&lock);
    [super dealloc];
}

- (void)startWorkers
{
    [NSThread detachNewThreadSelector:@selector(cacheLaneLoop:) toTarget:self withObject:nil];
    [NSThread detachNewThreadSelector:@selector(fastLaneLoop:) toTarget:self withObject:nil];
    [NSThread detachNewThreadSelector:@selector(fastLaneLoop:) toTarget:self withObject:nil];
    [NSThread detachNewThreadSelector:@selector(heavyLaneLoop:) toTarget:self withObject:nil];
}

- (void)startRemoteWorkersLocked
{
    if (remoteWorkersStarted || __atomic_load_n(&gThumbShutdown, __ATOMIC_SEQ_CST)) return;
    remoteWorkersStarted = YES;
    for (int i = 0; i < FilesThumbRemoteMaxWorkers; i++) {
        [NSThread detachNewThreadSelector:@selector(remoteLaneLoop:) toTarget:self withObject:nil];
    }
}

+ (void)pruneDiskCacheWorker:(id)unused
{
    (void)unused;
    filesThumbPruneRun();
}

- (void)cacheLaneLoop:(id)unused
{
    (void)unused;
    filesThumbCacheRun(self);
}

- (void)fastLaneLoop:(id)unused
{
    (void)unused;
    filesThumbRunGeneratorLane(self, fastQueue, &fastCond);
}

- (void)heavyLaneLoop:(id)unused
{
    (void)unused;
    filesThumbRunGeneratorLane(self, heavyQueue, &heavyCond);
}

- (void)remoteLaneLoop:(id)unused
{
    (void)unused;
    filesThumbRunRemoteLane(self);
}

- (double)driveAccountBackoffUntilLocked:(NSString *)account
{
    if (![account length]) return 0.0;
    NSString *key = [account lowercaseString];
    NSNumber *until = [remoteAccountBackoff objectForKey:key];
    if (!until) return 0.0;
    double val = [until doubleValue];
    if (filesThumbMonotonic() >= val) {
        [remoteAccountBackoff removeObjectForKey:key];
        return 0.0;
    }
    return val;
}

- (BOOL)isRemoteItemBackedOffLocked:(NSString *)cacheKey
{
    if (![cacheKey length]) return NO;
    NSNumber *until = [remoteItemBackoff objectForKey:cacheKey];
    if (!until) return NO;
    if (filesThumbMonotonic() >= [until doubleValue]) {
        [remoteItemBackoff removeObjectForKey:cacheKey];
        return NO;
    }
    return YES;
}

- (void)noteRemoteFailureLocked:(FilesThumbRequest *)req retryAfter:(int)retrySec accountWide:(BOOL)accountWide
{
    if (!req) return;
    if (retrySec < 1) retrySec = 15;
    if (retrySec > 300) retrySec = 300;
    double until = filesThumbMonotonic() + (double)retrySec;
    [remoteItemBackoff setObject:[NSNumber numberWithDouble:until] forKey:req->cacheKey];
    if (accountWide && [req->driveAccount length]) {
        [remoteAccountBackoff setObject:[NSNumber numberWithDouble:until]
                                 forKey:[req->driveAccount lowercaseString]];
    }
}

- (void)clearRemoteSuccessLocked:(FilesThumbRequest *)req
{
    if (!req) return;
    [remoteItemBackoff removeObjectForKey:req->cacheKey];
    if ([req->driveAccount length]) {
        [remoteAccountBackoff removeObjectForKey:[req->driveAccount lowercaseString]];
    }
}

- (void)clearRemoteBackoffForPath:(NSString *)rootPath
{
    NSString *account = nil;
    rcloneDriveInfo(rootPath, NULL, &account, NULL, NULL);
    pthread_mutex_lock(&lock);
    if ([account length]) {
        NSString *acctKey = [account lowercaseString];
        [remoteAccountBackoff removeObjectForKey:acctKey];
        NSString *prefix = [NSString stringWithFormat:@"gdrive://%@/", acctKey];
        for (NSString *k in [remoteItemBackoff allKeys]) {
            if ([k hasPrefix:prefix]) [remoteItemBackoff removeObjectForKey:k];
        }
    } else if (![rootPath length]) {
        [remoteAccountBackoff removeAllObjects];
        [remoteItemBackoff removeAllObjects];
    }
    pthread_mutex_unlock(&lock);
}

- (BOOL)isMountSlowLocked:(NSString *)mount
{
    if (![mount length]) return NO;
    NSNumber *until = [slowMounts objectForKey:mount];
    if (!until) return NO;
    if (filesThumbMonotonic() >= [until doubleValue]) {
        [slowMounts removeObjectForKey:mount];
        return NO;
    }
    return YES;
}

- (void)noteMountDuration:(NSString *)mount mayBeLate:(BOOL)mayBeLate elapsed:(double)elapsed
{
    if (!mayBeLate || ![mount length] || elapsed < 0.25) return;
    pthread_mutex_lock(&lock);
    [slowMounts setObject:[NSNumber numberWithDouble:filesThumbMonotonic() + 60.0] forKey:mount];
    pthread_mutex_unlock(&lock);
}

- (BOOL)isRequestStillWantedLocked:(FilesThumbRequest *)req
{
    if (!req || req->cancelled || __atomic_load_n(&gThumbShutdown, __ATOMIC_SEQ_CST)) return NO;
    if (!req->isDrive && [self isMountSlowLocked:req->mount]) return NO;
    for (NSDictionary *map in [ownerDesired allValues]) {
        FilesThumbRequest *d = [map objectForKey:req->cacheKey];
        if (d && d->fileSize == req->fileSize && d->mtimeMs == req->mtimeMs) return YES;
    }
    return NO;
}

- (void)finishRequest:(FilesThumbRequest *)req withPixels:(const FilesThumbPixels *)px
{
    FilesThumbPayload *payload = [[FilesThumbPayload new] autorelease];
    payload->path = [req->cacheKey copy];
    payload->fileSize = req->fileSize;
    payload->mtimeMs = req->mtimeMs;
    if (px && px->kind != FilesThumbNone && px->bytes && px->width > 0 && px->height > 0) {
        payload->kind = px->kind;
        payload->hasAlpha = px->hasAlpha;
        payload->width = px->width;
        payload->height = px->height;
        payload->pixels = [[NSData alloc] initWithBytes:px->bytes
                                                 length:(size_t)px->width * (size_t)px->height * (size_t)(px->hasAlpha ? 4 : 3)];
    } else {
        payload->kind = FilesThumbNone;
    }

    BOOL needDispatch = NO;
    pthread_mutex_lock(&lock);
    if ([inFlight objectForKey:req->cacheKey] == req) {
        [inFlight removeObjectForKey:req->cacheKey];
    }
    [completedBatch addObject:payload];
    if (!deliveryScheduled) {
        deliveryScheduled = YES;
        needDispatch = YES;
    }
    pthread_mutex_unlock(&lock);

    if (needDispatch) {
        [self performSelectorOnMainThread:@selector(deliverCompleted) withObject:nil waitUntilDone:NO];
    }
}

- (void)removeMemPath:(NSString *)path
{
    FilesThumbEntry *old = [memByPath objectForKey:path];
    if (!old) return;
    if (memBytes >= old->cost) memBytes -= old->cost;
    else memBytes = 0;
    [memOrder removeObjectIdenticalTo:old];
    [memByPath removeObjectForKey:path];
}

- (void)deliverCompleted
{
    NSArray *batch = nil;
    pthread_mutex_lock(&lock);
    deliveryScheduled = NO;
    if ([completedBatch count]) {
        batch = [[completedBatch copy] autorelease];
        [completedBatch removeAllObjects];
    }
    pthread_mutex_unlock(&lock);
    if (![batch count]) return;

    BOOL anyVisual = NO;
    for (FilesThumbPayload *pl in batch) {
        [self removeMemPath:pl->path];
        FilesThumbEntry *entry = [[FilesThumbEntry new] autorelease];
        entry->path = [pl->path copy];
        entry->fileSize = pl->fileSize;
        entry->mtimeMs = pl->mtimeMs;
        entry->kind = pl->kind;
        entry->hasAlpha = pl->hasAlpha;
        if (pl->kind != FilesThumbNone && [pl->pixels length] > 0 && pl->width > 0 && pl->height > 0) {
            entry->image = [filesThumbImageFromPixels((const unsigned char *)[pl->pixels bytes],
                                                      pl->width, pl->height, pl->hasAlpha) retain];
            entry->cost = (NSUInteger)pl->width * (NSUInteger)pl->height * (NSUInteger)(pl->hasAlpha ? 4 : 3);
            anyVisual = YES;
        } else {
            entry->cost = 64;
        }
        [memByPath setObject:entry forKey:entry->path];
        [memOrder addObject:entry];
        memBytes += entry->cost;
    }

    while ([memOrder count] > 1 && (memBytes > FilesThumbMemBudgetBytes || [memOrder count] > FilesThumbMemMaxCount)) {
        FilesThumbEntry *oldest = [memOrder objectAtIndex:0];
        if (memBytes >= oldest->cost) memBytes -= oldest->cost;
        else memBytes = 0;
        [memByPath removeObjectForKey:oldest->path];
        [memOrder removeObjectAtIndex:0];
    }

    if (anyVisual && !updatePostScheduled) {
        updatePostScheduled = YES;
        [self performSelector:@selector(postUpdateNotification) withObject:nil afterDelay:0.025];
    }
}

- (void)postUpdateNotification
{
    updatePostScheduled = NO;
    [[NSNotificationCenter defaultCenter] postNotificationName:FilesThumbnailsDidUpdateNotification object:self];
}

- (FilesThumbEntry *)cachedEntryForPath:(NSString *)path fileSize:(unsigned long long)size mtimeMs:(int64_t)mtimeMs
{
    if (![path length]) return nil;
    FilesThumbEntry *entry = [memByPath objectForKey:path];
    if (!entry) return nil;
    if (entry->fileSize != size || entry->mtimeMs != mtimeMs) {
        [self removeMemPath:path];
        return nil;
    }
    if ([memOrder lastObject] != entry) {
        [[entry retain] autorelease];
        [memOrder removeObjectIdenticalTo:entry];
        [memOrder addObject:entry];
    }
    return entry;
}

- (FilesThumbEntry *)cachedEntryForNode:(FSNode *)node
{
    if (!filesNodeSupportsThumbnail(node)) return nil;
    return [self cachedEntryForPath:filesThumbCacheKeyForPath([node path])
                           fileSize:[node fileSize]
                            mtimeMs:filesNodeMtimeMillis(node)];
}

- (void)updateRequests:(NSArray *)orderedRequests forOwner:(id)owner
{
    if (!owner) return;
    NSValue *ownerKey = [NSValue valueWithPointer:owner];
    NSMutableDictionary *desired = [NSMutableDictionary dictionary];
    NSMutableArray *fresh = [NSMutableArray array];

    for (FilesThumbRequest *req in orderedRequests) {
        if (!req || ![req->cacheKey length]) continue;
        FilesThumbRequest *existing = [desired objectForKey:req->cacheKey];
        if (existing) {
            if (req->priority > existing->priority) existing->priority = req->priority;
            continue;
        }
        FilesThumbEntry *cached = [self cachedEntryForPath:req->cacheKey fileSize:req->fileSize mtimeMs:req->mtimeMs];
        if (cached) continue;
        [desired setObject:req forKey:req->cacheKey];
        [fresh addObject:req];
    }

    pthread_mutex_lock(&lock);
    if ([desired count]) [ownerDesired setObject:desired forKey:ownerKey];
    else [ownerDesired removeObjectForKey:ownerKey];

    // Prune queued requests no longer desired by any window
    NSMutableArray *queues[4] = { cacheQueue, fastQueue, heavyQueue, remoteQueue };
    for (int qi = 0; qi < 4; qi++) {
        NSMutableArray *q = queues[qi];
        for (NSInteger i = (NSInteger)[q count] - 1; i >= 0; i--) {
            FilesThumbRequest *r = [q objectAtIndex:(NSUInteger)i];
            if (![self isRequestStillWantedLocked:r]) {
                r->cancelled = 1;
                if ([inFlight objectForKey:r->cacheKey] == r) [inFlight removeObjectForKey:r->cacheKey];
                [q removeObjectAtIndex:(NSUInteger)i];
            } else {
                // Keep priority in sync with highest active owner
                int bestPri = 1;
                for (NSDictionary *map in [ownerDesired allValues]) {
                    FilesThumbRequest *d = [map objectForKey:r->cacheKey];
                    if (d && d->priority > bestPri) bestPri = d->priority;
                }
                r->priority = bestPri;
            }
        }
    }
    for (FilesThumbRequest *r in [inFlight allValues]) {
        if (r->isDrive && ![self isRequestStillWantedLocked:r]) r->cancelled = 1;
    }

    BOOL added = NO;
    for (FilesThumbRequest *req in fresh) {
        if (!req->isDrive && [self isMountSlowLocked:req->mount]) continue;
        if (req->isDrive && [self isRemoteItemBackedOffLocked:req->cacheKey]) continue;
        FilesThumbRequest *cur = [inFlight objectForKey:req->cacheKey];
        if (cur) {
            if (!cur->cancelled && cur->fileSize == req->fileSize && cur->mtimeMs == req->mtimeMs) {
                if (req->priority > cur->priority) cur->priority = req->priority;
                continue;
            }
            cur->cancelled = 1;
        }
        [inFlight setObject:req forKey:req->cacheKey];
        [cacheQueue addObject:req];
        added = YES;
    }
    BOOL needWorkers = NO;
    if (added) {
        if (!workersStarted && !__atomic_load_n(&gThumbShutdown, __ATOMIC_SEQ_CST)) {
            workersStarted = YES;
            needWorkers = YES;
        }
        pthread_cond_signal(&cacheCond);
    }
    pthread_mutex_unlock(&lock);
    if (needWorkers) {
        [self startWorkers];
    }
}

- (void)cancelOwner:(id)owner
{
    if (!owner) return;
    NSValue *ownerKey = [NSValue valueWithPointer:owner];
    pthread_mutex_lock(&lock);
    [ownerDesired removeObjectForKey:ownerKey];
    NSMutableArray *queues[4] = { cacheQueue, fastQueue, heavyQueue, remoteQueue };
    for (int qi = 0; qi < 4; qi++) {
        NSMutableArray *q = queues[qi];
        for (NSInteger i = (NSInteger)[q count] - 1; i >= 0; i--) {
            FilesThumbRequest *r = [q objectAtIndex:(NSUInteger)i];
            if (![self isRequestStillWantedLocked:r]) {
                r->cancelled = 1;
                if ([inFlight objectForKey:r->cacheKey] == r) [inFlight removeObjectForKey:r->cacheKey];
                [q removeObjectAtIndex:(NSUInteger)i];
            }
        }
    }
    for (FilesThumbRequest *r in [inFlight allValues]) {
        if (r->isDrive && ![self isRequestStillWantedLocked:r]) r->cancelled = 1;
    }
    pthread_mutex_unlock(&lock);
}

- (void)cancelUnder:(NSString *)rootPath
{
    if (![rootPath length]) return;
    NSString *stdRoot = [rootPath stringByStandardizingPath];
    pthread_mutex_lock(&lock);
    for (NSValue *ownerKey in [ownerDesired allKeys]) {
        NSMutableDictionary *map = [ownerDesired objectForKey:ownerKey];
        for (NSString *k in [map allKeys]) {
            FilesThumbRequest *d = [map objectForKey:k];
            if (filesPathInDir(d->path, stdRoot)) [map removeObjectForKey:k];
        }
    }
    for (FilesThumbRequest *r in [inFlight allValues]) {
        if (filesPathInDir(r->path, stdRoot)) r->cancelled = 1;
    }
    NSMutableArray *queues[4] = { cacheQueue, fastQueue, heavyQueue, remoteQueue };
    for (int qi = 0; qi < 4; qi++) {
        NSMutableArray *q = queues[qi];
        for (NSInteger i = (NSInteger)[q count] - 1; i >= 0; i--) {
            FilesThumbRequest *r = [q objectAtIndex:(NSUInteger)i];
            if (filesPathInDir(r->path, stdRoot)) {
                r->cancelled = 1;
                if ([inFlight objectForKey:r->cacheKey] == r) [inFlight removeObjectForKey:r->cacheKey];
                [q removeObjectAtIndex:(NSUInteger)i];
            }
        }
    }
    pthread_mutex_unlock(&lock);
}

- (void)invalidatePath:(NSString *)path
{
    if (![path length]) return;
    [self removeMemPath:filesThumbCacheKeyForPath(path)];
}

- (void)shutdown
{
    __atomic_store_n(&gThumbShutdown, 1, __ATOMIC_SEQ_CST);
    pthread_mutex_lock(&lock);
    for (FilesThumbRequest *r in [inFlight allValues]) r->cancelled = 1;
    [cacheQueue removeAllObjects];
    [fastQueue removeAllObjects];
    [heavyQueue removeAllObjects];
    [remoteQueue removeAllObjects];
    [ownerDesired removeAllObjects];
    pthread_cond_broadcast(&cacheCond);
    pthread_cond_broadcast(&fastCond);
    pthread_cond_broadcast(&heavyCond);
    pthread_cond_broadcast(&remoteCond);
    pthread_mutex_unlock(&lock);
    for (int i = 0; i < 15 && __atomic_load_n(&gThumbWorkersActive, __ATOMIC_SEQ_CST); i++) {
        usleep(10000);
    }
}

- (BOOL)generateForRequest:(FilesThumbRequest *)req pixels:(FilesThumbPixels *)outPixels
{
    memset(outPixels, 0, sizeof(*outPixels));
    const char *cpath = [req->path fileSystemRepresentation];
    if (!cpath || !cpath[0] || req->cancelled) return NO;
    struct stat st;
    if (lstat(cpath, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size <= 0) return NO;
    if (req->fileSize > 0 && ((unsigned long long)st.st_size != req->fileSize ||
                              filesStatMtimeMillis(&st) != req->mtimeMs)) {
        return NO;
    }
    NSString *ext = req->ext;
    double t0 = filesThumbMonotonic();
    BOOL ok = NO;
    if (isImageExtension(ext)) {
        NSData *data = filesThumbReadBoundedFile(cpath, FilesPictureLimit, NULL, NO);
        if (data && !req->cancelled) {
            ok = filesThumbDecodeImageBytes(data, FilesThumbMaxEdge, outPixels);
        }
    } else if (isSVGExtension(ext)) {
        NSData *data = filesThumbReadBoundedFile(cpath, FilesThumbSVGLimit, NULL, NO);
        if (data && !req->cancelled) {
            ok = filesThumbDecodeSVG(data, FilesThumbMaxEdge, outPixels);
        }
    } else if (isPDFExtension(ext)) {
        NSData *data = filesThumbReadBoundedFile(cpath, FilesPictureLimit, NULL, NO);
        if (data && !req->cancelled) {
            ok = filesThumbDecodePDF(data, FilesThumbMaxEdge, outPixels, NULL);
        }
    } else if (isThumbnailTextExtension(ext)) {
        ok = filesThumbDecodeTextFile(cpath, ext, outPixels);
    } else if (isOfficeOrEbookExtension(ext)) {
        ok = filesThumbDecodeOfficeOrEPUB(cpath, ext, &req->cancelled, outPixels);
    } else if (isVideoExtension(ext)) {
        ok = filesThumbDecodeMedia(cpath, YES, &req->cancelled, outPixels);
    } else if (isAudioExtension(ext)) {
        ok = filesThumbDecodeMedia(cpath, NO, &req->cancelled, outPixels);
    }
    [self noteMountDuration:req->mount mayBeLate:req->mayBeLate elapsed:filesThumbMonotonic() - t0];
    return ok;
}

- (BOOL)generateSynchronouslyForPath:(NSString *)path pixels:(FilesThumbPixels *)outPixels
{
    memset(outPixels, 0, sizeof(*outPixels));
    struct stat st;
    if (![path length] || lstat([path fileSystemRepresentation], &st) != 0 || !S_ISREG(st.st_mode) || st.st_size <= 0) {
        return NO;
    }
    FilesThumbRequest *req = [[FilesThumbRequest new] autorelease];
    req->path = [path copy];
    req->cacheKey = [filesThumbCacheKeyForPath(path) copy];
    req->ext = [[[path pathExtension] lowercaseString] copy];
    req->fileSize = (unsigned long long)st.st_size;
    req->mtimeMs = filesStatMtimeMillis(&st);
    BOOL hit = NO;
    if (filesThumbReadDiskCache(req->cacheKey, req->fileSize, req->mtimeMs, outPixels, &hit) && hit) {
        return outPixels->kind != FilesThumbNone;
    }
    BOOL ok = [self generateForRequest:req pixels:outPixels];
    if (!ok) {
        filesThumbPixelsFree(outPixels);
        outPixels->kind = FilesThumbNone;
    }
    filesThumbWriteDiskCache(req->cacheKey, req->fileSize, req->mtimeMs, outPixels);
    return ok;
}

@end

// ---- Lane worker entry points ----

static void filesThumbCacheRun(FilesThumbnailManager *mgr)
{
    for (;;) {
        NSAutoreleasePool *pool = [NSAutoreleasePool new];
        pthread_mutex_lock(&mgr->lock);
        while (!__atomic_load_n(&gThumbShutdown, __ATOMIC_SEQ_CST) && ![mgr->cacheQueue count]) {
            pthread_cond_wait(&mgr->cacheCond, &mgr->lock);
        }
        if (__atomic_load_n(&gThumbShutdown, __ATOMIC_SEQ_CST)) {
            pthread_mutex_unlock(&mgr->lock);
            [pool drain];
            break;
        }
        FilesThumbRequest *req = [filesThumbPopHighest(mgr->cacheQueue) retain];
        if (!req || ![mgr isRequestStillWantedLocked:req]) {
            if (req && [mgr->inFlight objectForKey:req->cacheKey] == req) [mgr->inFlight removeObjectForKey:req->cacheKey];
            pthread_mutex_unlock(&mgr->lock);
            [req release];
            [pool drain];
            continue;
        }
        pthread_mutex_unlock(&mgr->lock);

        __atomic_add_fetch(&gThumbWorkersActive, 1, __ATOMIC_SEQ_CST);
        FilesThumbPixels px;
        BOOL hit = NO;
        BOOL readOK = filesThumbReadDiskCache(req->cacheKey, req->fileSize, req->mtimeMs, &px, &hit);
        if (readOK && hit) {
            [mgr finishRequest:req withPixels:&px];
            filesThumbPixelsFree(&px);
        } else {
            pthread_mutex_lock(&mgr->lock);
            if (![mgr isRequestStillWantedLocked:req]) {
                if ([mgr->inFlight objectForKey:req->cacheKey] == req) [mgr->inFlight removeObjectForKey:req->cacheKey];
            } else if (req->isDrive) {
                double acctUntil = [mgr driveAccountBackoffUntilLocked:req->driveAccount];
                if (acctUntil > 0.0) {
                    [mgr->remoteItemBackoff setObject:[NSNumber numberWithDouble:acctUntil] forKey:req->cacheKey];
                    if ([mgr->inFlight objectForKey:req->cacheKey] == req) [mgr->inFlight removeObjectForKey:req->cacheKey];
                } else {
                    [mgr->remoteQueue addObject:req];
                    [mgr startRemoteWorkersLocked];
                    pthread_cond_signal(&mgr->remoteCond);
                }
            } else if (filesExtensionIsHeavy(req->ext)) {
                [mgr->heavyQueue addObject:req];
                pthread_cond_signal(&mgr->heavyCond);
            } else {
                [mgr->fastQueue addObject:req];
                pthread_cond_signal(&mgr->fastCond);
            }
            pthread_mutex_unlock(&mgr->lock);
        }
        __atomic_sub_fetch(&gThumbWorkersActive, 1, __ATOMIC_SEQ_CST);
        [req release];
        [pool drain];
    }
}

static void filesThumbRunGeneratorLane(FilesThumbnailManager *mgr, NSMutableArray *queue, pthread_cond_t *cond)
{
    for (;;) {
        NSAutoreleasePool *pool = [NSAutoreleasePool new];
        pthread_mutex_lock(&mgr->lock);
        while (!__atomic_load_n(&gThumbShutdown, __ATOMIC_SEQ_CST) && ![queue count]) {
            pthread_cond_wait(cond, &mgr->lock);
        }
        if (__atomic_load_n(&gThumbShutdown, __ATOMIC_SEQ_CST)) {
            pthread_mutex_unlock(&mgr->lock);
            [pool drain];
            break;
        }
        FilesThumbRequest *req = [filesThumbPopHighest(queue) retain];
        if (!req || ![mgr isRequestStillWantedLocked:req]) {
            if (req && [mgr->inFlight objectForKey:req->cacheKey] == req) [mgr->inFlight removeObjectForKey:req->cacheKey];
            pthread_mutex_unlock(&mgr->lock);
            [req release];
            [pool drain];
            continue;
        }
        pthread_mutex_unlock(&mgr->lock);

        __atomic_add_fetch(&gThumbWorkersActive, 1, __ATOMIC_SEQ_CST);
        FilesThumbPixels px;
        BOOL ok = [mgr generateForRequest:req pixels:&px];
        if (!req->cancelled && !__atomic_load_n(&gThumbShutdown, __ATOMIC_SEQ_CST)) {
            if (!ok) {
                filesThumbPixelsFree(&px);
                px.kind = FilesThumbNone;
            }
            filesThumbWriteDiskCache(req->cacheKey, req->fileSize, req->mtimeMs, &px);
            [mgr finishRequest:req withPixels:&px];
        } else {
            pthread_mutex_lock(&mgr->lock);
            if ([mgr->inFlight objectForKey:req->cacheKey] == req) [mgr->inFlight removeObjectForKey:req->cacheKey];
            pthread_mutex_unlock(&mgr->lock);
        }
        filesThumbPixelsFree(&px);
        __atomic_sub_fetch(&gThumbWorkersActive, 1, __ATOMIC_SEQ_CST);
        [req release];
        [pool drain];
    }
}

static void filesThumbRunRemoteLane(FilesThumbnailManager *mgr)
{
    for (;;) {
        NSAutoreleasePool *pool = [NSAutoreleasePool new];
        pthread_mutex_lock(&mgr->lock);
        while (!__atomic_load_n(&gThumbShutdown, __ATOMIC_SEQ_CST) && ![mgr->remoteQueue count]) {
            pthread_cond_wait(&mgr->remoteCond, &mgr->lock);
        }
        if (__atomic_load_n(&gThumbShutdown, __ATOMIC_SEQ_CST)) {
            pthread_mutex_unlock(&mgr->lock);
            [pool drain];
            break;
        }
        FilesThumbRequest *req = [filesThumbPopHighest(mgr->remoteQueue) retain];
        if (!req || ![mgr isRequestStillWantedLocked:req]) {
            if (req && [mgr->inFlight objectForKey:req->cacheKey] == req) [mgr->inFlight removeObjectForKey:req->cacheKey];
            pthread_mutex_unlock(&mgr->lock);
            [req release];
            [pool drain];
            continue;
        }
        double acctUntil = [mgr driveAccountBackoffUntilLocked:req->driveAccount];
        if (acctUntil > 0.0) {
            [mgr->remoteItemBackoff setObject:[NSNumber numberWithDouble:acctUntil] forKey:req->cacheKey];
            if ([mgr->inFlight objectForKey:req->cacheKey] == req) [mgr->inFlight removeObjectForKey:req->cacheKey];
            pthread_mutex_unlock(&mgr->lock);
            [req release];
            [pool drain];
            continue;
        }
        pthread_mutex_unlock(&mgr->lock);

        __atomic_add_fetch(&gThumbWorkersActive, 1, __ATOMIC_SEQ_CST);
        FilesThumbPixels px;
        int retryAfter = 15;
        BOOL accountWide = NO;
        FilesThumbRemoteResult outcome = filesThumbQueryDriveSocket(req, &px, &retryAfter, &accountWide);
        if (!req->cancelled && !__atomic_load_n(&gThumbShutdown, __ATOMIC_SEQ_CST)) {
            if (outcome == FilesThumbRemoteOK) {
                pthread_mutex_lock(&mgr->lock);
                [mgr clearRemoteSuccessLocked:req];
                pthread_mutex_unlock(&mgr->lock);
                filesThumbWriteDiskCache(req->cacheKey, req->fileSize, req->mtimeMs, &px);
                [mgr finishRequest:req withPixels:&px];
            } else if (outcome == FilesThumbRemoteNone) {
                pthread_mutex_lock(&mgr->lock);
                [mgr clearRemoteSuccessLocked:req];
                pthread_mutex_unlock(&mgr->lock);
                filesThumbPixelsFree(&px);
                px.kind = FilesThumbNone;
                filesThumbWriteDiskCache(req->cacheKey, req->fileSize, req->mtimeMs, &px);
                [mgr finishRequest:req withPixels:&px];
            } else {
                // Transient failure: NEVER poison the disk negative cache or RAM entry.
                pthread_mutex_lock(&mgr->lock);
                [mgr noteRemoteFailureLocked:req retryAfter:retryAfter accountWide:accountWide];
                if ([mgr->inFlight objectForKey:req->cacheKey] == req) [mgr->inFlight removeObjectForKey:req->cacheKey];
                pthread_mutex_unlock(&mgr->lock);
            }
        } else {
            pthread_mutex_lock(&mgr->lock);
            if ([mgr->inFlight objectForKey:req->cacheKey] == req) [mgr->inFlight removeObjectForKey:req->cacheKey];
            pthread_mutex_unlock(&mgr->lock);
        }
        filesThumbPixelsFree(&px);
        __atomic_sub_fetch(&gThumbWorkersActive, 1, __ATOMIC_SEQ_CST);
        [req release];
        [pool drain];
    }
}

// ---- Request builder helper ----

static FilesThumbRequest *filesThumbRequestForNode(FSNode *node, int priority)
{
    if (!filesNodeSupportsThumbnail(node)) return nil;
    NSString *path = [node path];
    LMDisk *disk = [LMDisk shared];
    NSString *driveLabel = nil, *driveAccount = nil, *driveRelPath = nil;
    if (rcloneDriveInfo(path, &driveLabel, &driveAccount, NULL, &driveRelPath)) {
        const char *run = getenv("LUMEN_RUN");
        if (!run || run[0] != '/') return nil;
        if ([disk stateOfPath:path] == LMPlaceSilent) return nil;
        FilesThumbRequest *req = [[FilesThumbRequest new] autorelease];
        req->path = [path copy];
        req->cacheKey = [filesThumbDriveCacheKey(driveAccount, driveRelPath) copy];
        req->ext = [extension(node) copy];
        req->mount = [[disk placeOfPath:path] copy];
        req->isDrive = YES;
        req->driveAccount = [driveAccount copy];
        req->driveLabel = [driveLabel copy];
        req->driveRelPath = [driveRelPath copy];
        req->fileSize = [node fileSize];
        req->mtimeMs = filesNodeMtimeMillis(node);
        req->priority = priority;
        req->mayBeLate = NO;
        return req;
    }
    if ([disk stateOfPath:path] != LMPlacePrompt) return nil;
    FilesThumbRequest *req = [[FilesThumbRequest new] autorelease];
    req->path = [path copy];
    req->cacheKey = [path copy];
    req->ext = [extension(node) copy];
    req->mount = [[disk placeOfPath:path] copy];
    req->fileSize = [node fileSize];
    req->mtimeMs = filesNodeMtimeMillis(node);
    req->priority = priority;
    req->mayBeLate = [disk mayAnswerLate:path];
    return req;
}

// ---- Unified HIG Thumbnail Renderer ----

static void filesThumbDrawPlayBadge(NSRect dest, CGFloat size)
{
    CGFloat d = MIN(28.0, MAX(12.0, floor(size * 0.34)));
    NSRect badge = NSMakeRect(NSMidX(dest) - d * 0.5, NSMidY(dest) - d * 0.5, d, d);
    [[NSColor colorWithCalibratedRed:0.08 green:0.10 blue:0.14 alpha:0.74] setFill];
    [[NSBezierPath bezierPathWithOvalInRect:badge] fill];
    [[NSColor colorWithCalibratedWhite:1.0 alpha:0.28] setStroke];
    [[NSBezierPath bezierPathWithOvalInRect:NSInsetRect(badge, 0.5, 0.5)] stroke];
    CGFloat cx = NSMidX(badge) + d * 0.04, cy = NSMidY(badge);
    CGFloat s = d * 0.22;
    NSBezierPath *tri = [NSBezierPath bezierPath];
    [tri moveToPoint:NSMakePoint(cx - s * 0.7, cy - s)];
    [tri lineToPoint:NSMakePoint(cx + s * 1.0, cy)];
    [tri lineToPoint:NSMakePoint(cx - s * 0.7, cy + s)];
    [tri closePath];
    [[NSColor whiteColor] setFill];
    [tri fill];
}

static void drawNodeVisual(FSNode *node, CGFloat x, CGFloat y, CGFloat size, BOOL showPreviews, BOOL dimmed)
{
    if (!showPreviews || !node) {
        nodeIcon(node, x, y, size);
        return;
    }
    FilesThumbEntry *entry = [[FilesThumbnailManager shared] cachedEntryForNode:node];
    if (!entry || entry->kind == FilesThumbNone || !entry->image) {
        nodeIcon(node, x, y, size);
        return;
    }
    NSSize imgSz = [entry->image size];
    if (imgSz.width <= 0 || imgSz.height <= 0) {
        nodeIcon(node, x, y, size);
        return;
    }

    CGFloat scale = MIN(size / imgSz.width, size / imgSz.height);
    CGFloat dw = MAX(1.0, floor(imgSz.width * scale));
    CGFloat dh = MAX(1.0, floor(imgSz.height * scale));
    CGFloat dx = floor(x + (size - dw) * 0.5);
    // In Icons view bias slightly toward the bottom so mixed-aspect items sit cleanly above labels
    CGFloat dy = (size >= 40.0)
        ? floor(y + (size - dh) * 0.72)
        : floor(y + (size - dh) * 0.5);
    NSRect dest = NSMakeRect(dx, dy, dw, dh);
    LMPalette p = LMPaletteCurrent();
    BOOL isDoc = (entry->kind == FilesThumbDocument || entry->kind == FilesThumbOfficeThumb);
    CGFloat radius = isDoc
        ? (size >= 48.0 ? 3.5 : 2.0)
        : (size >= 48.0 ? 5.0 : (size >= 24.0 ? 3.0 : 2.0));
    CGFloat alpha = dimmed ? 0.55 : 1.0;

    if (isDoc && size >= 40.0) {
        // Subtle paper elevation shadow for miniature documents in Icons view
        [[NSColor colorWithCalibratedWhite:0.0 alpha:(p.dark ? 0.36 : 0.12) * alpha] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSOffsetRect(dest, 0, 1.5) xRadius:radius yRadius:radius] fill];
    }

    [NSGraphicsContext saveGraphicsState];
    NSBezierPath *clip = [NSBezierPath bezierPathWithRoundedRect:dest xRadius:radius yRadius:radius];
    [clip addClip];
    if (isDoc) {
        [[NSColor whiteColor] setFill];
        NSRectFill(dest);
    }
    [[NSGraphicsContext currentContext] setImageInterpolation:
        (imgSz.width <= 32 && imgSz.height <= 32) ? NSImageInterpolationNone : NSImageInterpolationHigh];
    [entry->image drawInRect:dest fromRect:NSZeroRect operation:NSCompositeSourceOver
                    fraction:alpha respectFlipped:YES hints:nil];
    [NSGraphicsContext restoreGraphicsState];

    if (isDoc) {
        NSColor *border = p.dark
            ? [NSColor colorWithCalibratedWhite:1.0 alpha:0.18 * alpha]
            : [NSColor colorWithCalibratedWhite:0.0 alpha:0.15 * alpha];
        [border setStroke];
        NSBezierPath *strokePath = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(dest, 0.5, 0.5)
                                                                   xRadius:MAX(0.5, radius - 0.5)
                                                                   yRadius:MAX(0.5, radius - 0.5)];
        [strokePath setLineWidth:1.0];
        [strokePath stroke];
    } else if (!entry->hasAlpha) {
        NSColor *border = p.dark
            ? [NSColor colorWithCalibratedWhite:1.0 alpha:0.14 * alpha]
            : [LMRawColor(p.border) colorWithAlphaComponent:alpha];
        [border setStroke];
        NSBezierPath *strokePath = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(dest, 0.5, 0.5)
                                                                   xRadius:MAX(0.5, radius - 0.5)
                                                                   yRadius:MAX(0.5, radius - 0.5)];
        [strokePath setLineWidth:1.0];
        [strokePath stroke];
    }

    if (entry->kind == FilesThumbVideo && size >= 26.0) {
        filesThumbDrawPlayBadge(dest, size);
    }

    if ([node nameMisleads]) {
        CGFloat badge = MAX(14, floor(size * .42));
        NSRect r = NSMakeRect(x + size - badge * .8, y + size - badge * .8, badge, badge);
        [LMRawColor(p.canvas) setFill];
        [[NSBezierPath bezierPathWithOvalInRect:NSInsetRect(r, -1, -1)] fill];
        LMDrawIcon(LMIconWarning, r, LMRawColor(p.critical), NO);
    }
}
