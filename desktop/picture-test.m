// SPDX-License-Identifier: GPL-2.0-or-later
// Pictures the shell is sent: none is kept larger than it is shown, and one
// made to fill the memory is drawn as nothing. Run by desktop/picture-test.
#define main shellMain
#import "LumenShell.m"
#undef main

static int failures;
#define CHECK(condition) do { if (!(condition)) { \
    failures++; fprintf(stderr, "%s:%d: %s\n", __FILE__, __LINE__, #condition); } } while (0)

static long pixels(NSImage *image) {
    long most = 0;
    for (NSImageRep *rep in [image representations]) most = MAX(most, MAX([rep pixelsWide], [rep pixelsHigh]));
    return most;
}

static int check(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    NSBitmapImageRep *rep = [[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:3000 pixelsHigh:1500
        bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace
        bytesPerRow:0 bitsPerPixel:0] autorelease];
    memset([rep bitmapData], 0xff, [rep bytesPerRow] * 1500);
    NSData *file = [rep representationUsingType:NSPNGFileType properties:nil];
    NSString *large = [file base64EncodedStringWithOptions:0];
    uint8_t header[33] = "\x89PNG\r\n\x1a\n\0\0\0\rIHDR\0\0\xff\xff\0\0\xff\xff\x08\x06";
    NSString *bomb = [[NSData dataWithBytes:header length:33] base64EncodedStringWithOptions:0];

    NSImage *icon = shellImage(large);
    CHECK(pixels(icon) == 512 && [icon size].width == 2 * [icon size].height);
    CHECK(shellImage(large) == icon);                 // Made once.
    CHECK([shellImage(bomb) size].width == 1);
    CHECK([shellImage(@"bm90IGEgcGljdHVyZQ==") size].width == 1);

    NSImage *shown = dialogImage([NSDictionary dictionaryWithObject:large forKey:@"image"]);
    CHECK(pixels(shown) == 1024 && [shown size].width == 2 * [shown size].height);
    CHECK([dialogImage([NSDictionary dictionaryWithObject:bomb forKey:@"image"]) size].width == 1);
    CHECK([dialogImage([NSDictionary dictionary]) size].width == 1);
    [pool drain];
    if (!failures) puts("Shell pictures: size limits passed");
    return failures != 0;
}

int main(void) {
    // An assertion ends the test. GNUstep would show it in an alert and wait.
    @try { return check(); }
    @catch (NSException *problem) { fprintf(stderr, "%s\n", [[problem description] UTF8String]); }
    return 1;
}
