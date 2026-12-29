// SPDX-License-Identifier: LGPL-2.1-or-later
// Photos upright and small: all eight ways a camera can be held, what a
// header says, and headers made to mislead.
#import "LumenPhoto.h"
#include <assert.h>
#include <stdio.h>

// A JPEG or TIFF header with an orientation, in either byte order.
static NSData *header(int turn, int wide, int high, BOOL little)
{
    uint8_t exif[26] = { 0 };
    memcpy(exif, little ? "II*\0\x08\0\0\0\x01\0\x12\x01\x03\0\x01\0\0\0" : "MM\0*\0\0\0\x08\0\x01\x01\x12\0\x03\0\0\0\x01", 18);
    exif[little ? 18 : 19] = (uint8_t)turn;
    NSMutableData *d = [NSMutableData dataWithBytes:"\xff\xd8\xff\xe1\0\x22" "Exif\0\0" length:12];
    [d appendBytes:exif length:26];
    uint8_t frame[] = { 0xff, 0xc0, 0, 11, 8, high >> 8, high, wide >> 8, wide, 1, 1, 0x11, 0 };
    [d appendBytes:frame length:sizeof frame];
    return d;
}

static NSBitmapImageRep *bitmap(int w, int h, int parts)
{
    NSBitmapImageRep *rep = [[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:w pixelsHigh:h
        bitsPerSample:8 samplesPerPixel:parts hasAlpha:parts == 4 isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace
        bytesPerRow:w * parts bitsPerPixel:parts * 8] autorelease];
    memset([rep bitmapData], 255, (size_t)(w * h * parts));
    return rep;
}

int main(void)
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    // Three by two, each pixel its own number. Rows of what each turn should show.
    static const char *upright[] = { "", "012345", "210543", "543210", "345012", "031425", "304152", "524130", "251403" };
    NSBitmapImageRep *six = bitmap(3, 2, 3);
    for (int i = 0; i < 6; i++) memset([six bitmapData] + i * 3, i * 10, 3);
    for (int turn = 1; turn <= 8; turn++) {
        NSBitmapImageRep *made = LMPhotoUpright(six, turn, 100);
        assert([made pixelsWide] == (turn < 5 ? 3 : 2) && [made pixelsHigh] == (turn < 5 ? 2 : 3));
        for (int i = 0; i < 6; i++) assert([made bitmapData][i * 3] == (upright[turn][i] - '0') * 10);
        for (int little = 0; little < 2; little++) {
            LMPhotoFacts said = LMPhotoLook(header(turn, 4000, 3000, little));
            assert(said.turn == turn && said.wide == (turn < 5 ? 4000 : 3000) && said.high == (turn < 5 ? 3000 : 4000));
        }
    }
    // Cut off anywhere, or with a length that runs past the end, it says less and reads no further.
    NSData *whole = header(6, 4000, 3000, YES);
    for (NSUInteger cut = 0; cut < [whole length]; cut++) {
        void *exact = malloc(cut ?: 1);
        memcpy(exact, [whole bytes], cut);
        LMPhotoLook([NSData dataWithBytesNoCopy:exact length:cut freeWhenDone:YES]);
    }
    NSMutableData *wrong = [NSMutableData dataWithData:whole];
    memset((uint8_t *)[wrong mutableBytes] + 16, 0xff, 4);      // The directory is said to be far away.
    assert(LMPhotoLook(wrong).turn == 1);
    // A small file that would fill the memory is refused by its header.
    uint8_t png[33] = "\x89PNG\r\n\x1a\n\0\0\0\rIHDR\0\0\xff\xff\0\0\xff\xff\x08\x06";
    LMPhotoFacts bomb;
    assert(!LMPhotoMake([NSData dataWithBytes:png length:33], 100, &bomb) && LMPhotoTooLarge(bomb) && bomb.wide == 65535);
    assert(!LMPhotoTooLarge((LMPhotoFacts){ 12000, 9000, 1 }));
    // The three kinds of WebP, and what may be read at all when someone else chose the file.
    static const struct { const char *bytes; long wide, high; BOOL plain; } webp[] = {
        { "RIFF\x40\0\0\0WEBPVP8 \x30\0\0\0\x30\x01\0\x9d\x01\x2a\x90\x01\x2c\x01", 400, 300, YES },
        { "RIFF\x40\0\0\0WEBPVP8L\x30\0\0\0\x2f\x8f\xc1\x4a\0\0\0\0\0\0", 400, 300, YES },
        { "RIFF\x40\0\0\0WEBPVP8X\x0a\0\0\0\x10\0\0\0\x8f\x01\0\x2b\x01\0", 400, 300, YES },
        { "RIFF\x40\0\0\0WEBPVP8X\x0a\0\0\0\x02\0\0\0\x8f\x01\0\x2b\x01\0", 400, 300, NO },
    };
    for (size_t i = 0; i < sizeof webp / sizeof *webp; i++) {
        NSData *file = [NSData dataWithBytes:webp[i].bytes length:30];
        LMPhotoFacts said = LMPhotoLook(file);
        assert(said.wide == webp[i].wide && said.high == webp[i].high && !said.broken);
        assert(LMPhotoIsPlain(file) == webp[i].plain);
    }
    assert(LMPhotoIsPlain([NSData dataWithBytes:png length:33]) && LMPhotoIsPlain(header(1, 40, 30, YES)));
    assert(!LMPhotoIsPlain([@"push graphic-context viewbox 0 0 640 480 image over 0,0" dataUsingEncoding:NSUTF8StringEncoding]));
    assert(!LMPhotoIsPlain([@"<svg xmlns='http://www.w3.org/2000/svg'/>" dataUsingEncoding:NSUTF8StringEncoding]) && !LMPhotoIsPlain(nil));
    // GNUstep would crash on a GIF without colors, or with an empty note before its picture.
    uint8_t gif[] = "GIF89a\2\0\2\0\0\0\0,\0\0\0\0\2\0\2\0\0\2\2\204Q\0;";
    uint8_t note[] = "GIF89a\2\0\2\0\200\0\0\0\0\0\377\377\377!\371\0,\0\0\0\0\2\0\2\0\0\2\2\204Q\0;";
    uint8_t good[] = "GIF89a\2\0\2\0\200\0\0\0\0\0\377\377\377!\371\4\0\0\0\0\0,\0\0\0\0\2\0\2\0\0\2\2\204Q\0;";
    uint8_t nothing[] = "GIF89a\2\0\2\0\0\0\0;             ";
    assert(!LMPhotoMake([NSData dataWithBytes:gif length:sizeof gif - 1], 100, NULL));
    assert(!LMPhotoMake([NSData dataWithBytes:note length:sizeof note - 1], 100, NULL));
    assert(!LMPhotoMake([NSData dataWithBytes:note length:22], 100, NULL));     // cut off in it
    note[3] = 'x';      // Its reader looks at three letters only.
    assert(!LMPhotoMake([NSData dataWithBytes:note length:sizeof note - 1], 100, NULL));
    good[6] = 0;
    assert(!LMPhotoMake([NSData dataWithBytes:good length:sizeof good - 1], 100, NULL));
    good[6] = 2;
    assert(!LMPhotoMake([NSData dataWithBytes:nothing length:sizeof nothing - 1], 100, NULL));
    assert([LMPhotoMake([NSData dataWithBytes:good length:sizeof good - 1], 100, NULL) size].width == 2);
    // Of a GIF that moves only the first picture is read, however many follow.
    NSMutableData *moving = [NSMutableData dataWithBytes:good length:sizeof good - 2];
    for (int i = 0; i < 40; i++) [moving appendBytes:good + 19 length:sizeof good - 2 - 19];
    [moving appendBytes:";" length:1];
    assert([LMPhotoStill(moving) isEqual:[NSData dataWithBytes:good length:sizeof good - 1]]);
    assert([LMPhotoMake(moving, 100, NULL) size].width == 2 && LMPhotoStill(whole) == whole);
    uint8_t wide[sizeof good];
    memcpy(wide, good, sizeof good);
    memset(wide + 32, 0xff, 4);     // a small screen with a frame to fill the memory
    assert(LMPhotoTooLarge(LMPhotoLook([NSData dataWithBytes:wide length:sizeof wide - 1])));
    for (size_t cut = 0; cut < sizeof good; cut++) {
        void *exact = malloc(cut ?: 1);
        memcpy(exact, good, cut);
        LMPhotoStill([NSData dataWithBytesNoCopy:exact length:cut freeWhenDone:YES]);
    }
    // Nor of a WebP, wherever it is cut. One frame can be larger than the picture says it is.
    static const uint8_t frame[] = "ANMF\x28\0\0\0\0\0\0\0\0\0\2\0\0\1\0\0\x28\0\0\0" "VP8L\x0f\0\0\0\x2f\2\x40\0\0\7\x10\xfd\x8f\xfe\7\x22\xa2\xff\1";
    moving = [NSMutableData dataWithBytes:"RIFF\0\0\0\0WEBPVP8X\x0a\0\0\0\2\0\0\0\2\0\0\1\0\0" "ANIM\6\0\0\0\0\0\0\0\0" length:44];
    for (int i = 0; i < 5000; i++) [moving appendBytes:frame length:sizeof frame];
    assert(LMPhotoMoves(moving) && !LMPhotoIsPlain(moving) && !LMPhotoMoves(LMPhotoStill(moving)) && [LMPhotoStill(moving) length] == 54);
    double since = [NSDate timeIntervalSinceReferenceDate];
    NSImage *first = LMPhotoMake(moving, 100, NULL);
    assert([first size].width == 3 && [first size].height == 2 && [NSDate timeIntervalSinceReferenceDate] - since < 0.5);
    for (size_t cut = 0; cut < 44 + sizeof frame; cut++) {
        void *exact = malloc(cut ?: 1);
        memcpy(exact, [moving bytes], cut);
        assert(cut < 30 || ![LMPhotoStill([NSData dataWithBytesNoCopy:exact length:cut freeWhenDone:YES]) length]);
        if (cut < 30) free(exact);
    }
    memset((uint8_t *)[moving mutableBytes] + 44 + 14, 0x7f, 6);
    assert(!LMPhotoTooLarge(LMPhotoLook(moving)) && !LMPhotoMake(moving, 100, NULL));
    // A large photo is kept small and says how large it is. Clear stays clear.
    NSBitmapImageRep *large = bitmap(3000, 1000, 4);
    memset([large bitmapData], 0, 3000 * 4 * 500);
    NSData *file = [large representationUsingType:NSPNGFileType properties:[NSDictionary dictionary]];
    NSImage *shown = LMPhotoMake(file, 300, NULL);
    NSBitmapImageRep *kept = [[shown representations] objectAtIndex:0];
    assert([shown size].width == 3000 && [shown size].height == 1000 && [kept pixelsWide] == 300 && [kept pixelsHigh] == 100);
    assert([kept bitmapData][3] == 0 && [kept bitmapData][99 * [kept bytesPerRow] + 3] == 255);
    assert(!LMPhotoMake([@"This is not a picture at all." dataUsingEncoding:NSUTF8StringEncoding], 100, NULL));
    puts("Photos upright, small, and headers that mislead passed");
    [pool drain];
    return 0;
}
