// SPDX-License-Identifier: LGPL-2.1-or-later
// A picture as a person expects it: the right way up, and no larger in
// memory than it is shown. A camera stores a portrait photo lying on its side
// with a note (EXIF orientation) that says how to turn it, which GNUstep does
// not read. And a photo that takes 4 MB on the disk takes 40 once decoded.
//
//     LMPhotoFacts facts = LMPhotoLook(data);          // from the header, decodes nothing
//     if (facts.broken || LMPhotoTooLarge(facts)) ...  // a file made to fill the memory, or a poster
//     NSImage *image = LMPhotoMake(data, 2048, &facts); // off the main thread
//
// The image has the size in pixels of the whole picture, upright, whatever it
// was reduced to. Everything read here is checked against the end of the data.
#pragma once
#import <AppKit/AppKit.h>
#include <stdint.h>
#include <string.h>

typedef struct {
    long wide, high;   // in pixels, as a person sees it. 0 when the header does not say.
    int turn;          // EXIF orientation, 1 to 8. 1 is upright.
    BOOL broken;       // must not be given to GNUstep, which would crash
} LMPhotoFacts;

// The most pixels worth decoding: a phone's 108 megapixels, with some to spare.
static const double LMPhotoMost = 130e6;

static inline uint32_t lmPhotoNumber(const uint8_t *p, int bytes, BOOL little)
{
    uint32_t value = 0;
    for (int i = 0; i < bytes; i++) value |= (uint32_t)p[little ? i : bytes - 1 - i] << (8 * i);
    return value;
}

// The first directory of a TIFF file, which is also what EXIF is.
static inline void lmPhotoDirectory(const uint8_t *p, size_t length, LMPhotoFacts *facts, BOOL sizes)
{
    if (length < 8 || (memcmp(p, "II*\0", 4) && memcmp(p, "EP*\0", 4) && memcmp(p, "MM\0*", 4))) return;
    BOOL little = p[0] != 'M';
    size_t at = lmPhotoNumber(p + 4, 4, little);
    if (at > length - 2) return;
    unsigned entries = lmPhotoNumber(p + at, 2, little);
    at += 2;
    for (unsigned i = 0; i < entries && at + 12 <= length; i++, at += 12) {
        unsigned tag = lmPhotoNumber(p + at, 2, little), type = lmPhotoNumber(p + at + 2, 2, little);
        if (type != 3 && type != 4) continue;
        uint32_t value = lmPhotoNumber(p + at + 8, type == 3 ? 2 : 4, little);
        if (tag == 0x112 && value >= 1 && value <= 8) facts->turn = (int)value;
        if (sizes && tag == 0x100) facts->wide = value;
        if (sizes && tag == 0x101) facts->high = value;
    }
}

static inline void lmPhotoLookInJPEG(const uint8_t *p, size_t length, LMPhotoFacts *facts)
{
    size_t at = 2;
    while (at + 4 <= length) {
        if (p[at] != 0xff) return;
        uint8_t marker = p[at + 1];
        if (marker == 0xff) { at++; continue; }
        if (marker == 0x01 || (marker >= 0xd0 && marker <= 0xd8)) { at += 2; continue; }
        if (marker == 0xd9 || marker == 0xda) return;
        size_t size = lmPhotoNumber(p + at + 2, 2, NO);
        if (size < 2 || size > length - at - 2) return;
        const uint8_t *body = p + at + 4;
        if (marker == 0xe1 && size >= 8 && !memcmp(body, "Exif\0\0", 6)) lmPhotoDirectory(body + 6, size - 8, facts, NO);
        if (marker >= 0xc0 && marker <= 0xcf && marker != 0xc4 && marker != 0xc8 && marker != 0xcc) {
            if (size >= 7) {
                facts->high = lmPhotoNumber(body + 1, 2, NO);
                facts->wide = lmPhotoNumber(body + 3, 2, NO);
            }
            return;
        }
        at += 2 + size;
    }
}

// Where the first picture of a GIF starts, or 0 when what comes before it is
// not all there. GNUstep takes it for granted that the picture has a size, that
// a frame has colors and that a note on how to show it is not empty.
static inline size_t lmPhotoFrameOfGIF(const uint8_t *p, size_t length)
{
    if (!lmPhotoNumber(p + 6, 2, YES) || !lmPhotoNumber(p + 8, 2, YES)) return 0;
    BOOL colors = (p[10] & 0x80) != 0;
    size_t at = 13 + (colors ? (size_t)6 << (p[10] & 7) : 0);
    while (at < length && p[at] == 0x21) {
        if (at + 2 >= length || (p[at + 1] == 0xf9 && p[at + 2] < 4)) return 0;
        for (at += 2; at < length && p[at]; at += p[at] + 1);
        at++;
    }
    if (at + 9 >= length || p[at] != 0x2c || !(colors || (p[at + 9] & 0x80))) return 0;
    return at;
}

// A GIF that moves, as its first picture. GNUstep decodes every picture of one
// before it shows the first, and a few kilobytes can hold a hundred large ones.
static inline NSData *LMPhotoStill(NSData *data)
{
    const uint8_t *p = [data bytes];
    size_t length = [data length], at = length >= 26 && !memcmp(p, "GIF", 3) ? lmPhotoFrameOfGIF(p, length) : 0;
    if (!at) return data;
    at += 10 + ((p[at + 9] & 0x80) ? (size_t)6 << (p[at + 9] & 7) : 0) + 1;
    while (at < length && p[at]) at += p[at] + 1;
    if (at + 2 >= length) return data;
    NSMutableData *still = [NSMutableData dataWithBytes:p length:at + 1];
    [still appendBytes:";" length:1];
    return still;
}

static inline BOOL lmPhotoIsWebP(const uint8_t *p, size_t length)
{
    return length >= 30 && !memcmp(p, "RIFF", 4) && !memcmp(p + 8, "WEBP", 4);
}

static inline void lmPhotoLookInWebP(const uint8_t *p, LMPhotoFacts *facts)
{
    if (!memcmp(p + 12, "VP8X", 4)) {
        facts->wide = lmPhotoNumber(p + 24, 3, YES) + 1;
        facts->high = lmPhotoNumber(p + 27, 3, YES) + 1;
    } else if (!memcmp(p + 12, "VP8L", 4) && p[20] == 0x2f) {
        uint32_t both = lmPhotoNumber(p + 21, 4, YES);
        facts->wide = (both & 0x3fff) + 1;
        facts->high = (both >> 14 & 0x3fff) + 1;
    } else if (!memcmp(p + 12, "VP8 ", 4) && !memcmp(p + 23, "\x9d\x01\x2a", 3)) {
        facts->wide = lmPhotoNumber(p + 26, 2, YES) & 0x3fff;
        facts->high = lmPhotoNumber(p + 28, 2, YES) & 0x3fff;
    }
}

// One still PNG, JPEG, GIF or WebP by its first bytes, whatever its name says.
// GNUstep hands everything it does not know to ImageMagick, which also reads
// kinds that run commands of their own or fetch other files. Ask this first
// for a file that someone else chose. A WebP that moves is read whole, so it
// is not one either.
static inline BOOL LMPhotoIsPlain(NSData *data)
{
    const uint8_t *p = [data bytes];
    size_t length = [data length];
    if (length < 26) return NO;
    if (lmPhotoIsWebP(p, length)) return memcmp(p + 12, "VP8X", 4) || !(p[20] & 2);
    return !memcmp(p, "\x89PNG\r\n\x1a\n", 8) || !memcmp(p, "\xff\xd8\xff", 3) ||
        !memcmp(p, "GIF87a", 6) || !memcmp(p, "GIF89a", 6);
}

static inline LMPhotoFacts LMPhotoLook(NSData *data)
{
    LMPhotoFacts facts = { 0, 0, 1, NO };
    const uint8_t *p = [data bytes];
    size_t length = [data length];
    if (length < 26) {
        facts.broken = YES;     // No picture is this small.
        return facts;
    }
    if (p[0] == 0xff && p[1] == 0xd8) lmPhotoLookInJPEG(p, length, &facts);
    else if (!memcmp(p, "\x89PNG\r\n\x1a\n", 8)) {
        facts.wide = lmPhotoNumber(p + 16, 4, NO);
        facts.high = lmPhotoNumber(p + 20, 4, NO);
    } else if (!memcmp(p, "GIF", 3)) {
        // The frame has a size of its own, and either may be the one that fills the memory.
        size_t at = lmPhotoFrameOfGIF(p, length);
        facts.broken = !at;
        facts.wide = MAX(lmPhotoNumber(p + 6, 2, YES), at ? lmPhotoNumber(p + at + 5, 2, YES) : 0);
        facts.high = MAX(lmPhotoNumber(p + 8, 2, YES), at ? lmPhotoNumber(p + at + 7, 2, YES) : 0);
    } else if (lmPhotoIsWebP(p, length)) {
        lmPhotoLookInWebP(p, &facts);
    } else if (!memcmp(p, "BM", 2)) {
        facts.wide = labs((long)(int32_t)lmPhotoNumber(p + 18, 4, YES));
        facts.high = labs((long)(int32_t)lmPhotoNumber(p + 22, 4, YES));
    } else if ((p[0] == 'I' && p[1] == 'I' && p[2] == 43) || (p[0] == 'M' && p[1] == 'M' && p[3] == 43)) {
        facts.broken = YES;     // A TIFF for more than 4 GB. Its sizes are not read here, so nothing vouches for them.
    } else lmPhotoDirectory(p, length, &facts, YES);
    if (facts.turn >= 5) { long wide = facts.wide; facts.wide = facts.high; facts.high = wide; }
    return facts;
}

static inline BOOL LMPhotoTooLarge(LMPhotoFacts facts)
{
    return (double)facts.wide * (double)facts.high > LMPhotoMost || facts.wide > 32768 || facts.high > 32768;
}

@interface NSBitmapImageRep (LMPhoto)   // GNUstep's own, which its backends draw with.
- (NSBitmapImageRep *)_convertToFormatBitsPerSample:(NSInteger)bps samplesPerPixel:(NSInteger)spp hasAlpha:(BOOL)alpha
    isPlanar:(BOOL)planar colorSpaceName:(NSString *)space bitmapFormat:(NSBitmapFormat)format
    bytesPerRow:(NSInteger)rowBytes bitsPerPixel:(NSInteger)pixelBits;
@end

// The bitmap averaged down to fit in `edge` pixels and turned upright, or nil
// for one laid out in a way this does not read.
static inline NSBitmapImageRep *lmPhotoReduce(NSBitmapImageRep *from, int turn, long edge)
{
    NSInteger parts = [from samplesPerPixel], sw = [from pixelsWide], sh = [from pixelsHigh];
    NSString *space = [from colorSpaceName];
    if ([from bitsPerSample] != 8 || [from isPlanar] || parts != ([from hasAlpha] ? 4 : 3) || sw < 1 || sh < 1 ||
        ([from bitmapFormat] & ~NSAlphaNonpremultipliedBitmapFormat) ||
        !([space isEqual:NSCalibratedRGBColorSpace] || [space isEqual:NSDeviceRGBColorSpace])) return nil;
    double scale = MIN(1.0, (double)edge / MAX(sw, sh));
    NSInteger w = MAX(1, lround(sw * scale)), h = MAX(1, lround(sh * scale));
    BOOL onSide = turn >= 5;
    NSInteger ow = onSide ? h : w, oh = onSide ? w : h;
    // Without clear parts three bytes are enough.
    NSBitmapImageRep *to = [[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:ow pixelsHigh:oh
        bitsPerSample:8 samplesPerPixel:parts hasAlpha:parts == 4 isPlanar:NO colorSpaceName:space
        bytesPerRow:ow * parts bitsPerPixel:parts * 8] autorelease];
    const uint8_t *in = [from bitmapData];
    uint8_t *out = [to bitmapData];
    if (!in || !out) return nil;
    BOOL plain = ([from bitmapFormat] & NSAlphaNonpremultipliedBitmapFormat) != 0;
    NSInteger stride = [from bytesPerRow], step = [from bitsPerPixel] / 8;
    for (NSInteger y = 0; y < h; y++) {
        NSInteger top = y * sh / h, bottom = MAX(top + 1, (y + 1) * sh / h);
        for (NSInteger x = 0; x < w; x++) {
            NSInteger left = x * sw / w, right = MAX(left + 1, (x + 1) * sw / w);
            uint64_t r = 0, g = 0, b = 0, a = 0, n = (uint64_t)((bottom - top) * (right - left));
            for (NSInteger row = top; row < bottom; row++) {
                const uint8_t *px = in + row * stride + left * step;
                for (NSInteger column = left; column < right; column++, px += step) {
                    unsigned alpha = parts == 4 ? px[3] : 255, weight = plain ? alpha : 255;
                    r += px[0] * weight; g += px[1] * weight; b += px[2] * weight; a += alpha;
                }
            }
            NSInteger ox = x, oy = y;
            switch (turn) {
                case 2: ox = w - 1 - x; break;
                case 3: ox = w - 1 - x; oy = h - 1 - y; break;
                case 4: oy = h - 1 - y; break;
                case 5: ox = y; oy = x; break;
                case 6: ox = h - 1 - y; oy = x; break;
                case 7: ox = h - 1 - y; oy = w - 1 - x; break;
                case 8: ox = y; oy = w - 1 - x; break;
            }
            uint8_t *put = out + (oy * ow + ox) * parts;
            put[0] = (uint8_t)(r / (n * 255));
            put[1] = (uint8_t)(g / (n * 255));
            put[2] = (uint8_t)(b / (n * 255));
            if (parts == 4) put[3] = (uint8_t)(a / n);
        }
    }
    return to;
}

// The same for any bitmap. One that needs neither is handed back as it is.
static inline NSBitmapImageRep *LMPhotoUpright(NSBitmapImageRep *rep, int turn, long edge)
{
    if (!rep || (turn <= 1 && [rep pixelsWide] <= edge && [rep pixelsHigh] <= edge)) return rep;
    NSBitmapImageRep *made = lmPhotoReduce(rep, turn, edge);
    // Gray, 16-bit, indexed and print colors go through the usual kind first. Alpha is only asked
    // for where there is some: GNUstep fills in what is missing as all but clear.
    if (!made && [rep respondsToSelector:@selector(_convertToFormatBitsPerSample:samplesPerPixel:hasAlpha:isPlanar:colorSpaceName:bitmapFormat:bytesPerRow:bitsPerPixel:)])
        made = lmPhotoReduce([rep _convertToFormatBitsPerSample:8 samplesPerPixel:[rep hasAlpha] ? 4 : 3
            hasAlpha:[rep hasAlpha] isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace bitmapFormat:0
            bytesPerRow:0 bitsPerPixel:0], turn, edge);
    return made ?: rep;
}

// nil when it is no picture, or too large to try.
static inline NSImage *LMPhotoMake(NSData *data, long edge, LMPhotoFacts *said)
{
    LMPhotoFacts facts = LMPhotoLook(data);
    if (said) *said = facts;
    if (![data length] || facts.broken || LMPhotoTooLarge(facts)) return nil;
    NSImage *image = [[[NSImage alloc] initWithData:LMPhotoStill(data)] autorelease];
    NSImageRep *rep = nil;
    for (NSImageRep *each in [image representations])
        if ([each pixelsWide] * [each pixelsHigh] > [rep pixelsWide] * [rep pixelsHigh]) rep = each;
    if (![rep isKindOfClass:[NSBitmapImageRep class]]) return [image size].width >= 1 && [image size].height >= 1 ? image : nil;
    NSSize whole = facts.turn >= 5 ? NSMakeSize([rep pixelsHigh], [rep pixelsWide]) : NSMakeSize([rep pixelsWide], [rep pixelsHigh]);
    if (said) { said->wide = (long)whole.width; said->high = (long)whole.height; }
    NSBitmapImageRep *made = LMPhotoUpright((NSBitmapImageRep *)rep, facts.turn, edge);
    NSImage *shown = [[[NSImage alloc] initWithSize:whole] autorelease];
    [made setSize:whole];
    [shown addRepresentation:made];
    return shown;
}
