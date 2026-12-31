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

static NSImage *solid(NSColor *color) {
    NSImage *image = [[[NSImage alloc] initWithSize:NSMakeSize(80,60)] autorelease];
    [image lockFocus];
    [color set];
    NSRectFill(NSMakeRect(0,0,80,60));
    [image unlockFocus];
    return image;
}

// Hold the reveal halfway. The aperture and wipes should show both
// wallpapers. The dissolve and drift should mix the two in every pixel.
static void checkReveals(void) {
    NSImage *day = solid([NSColor whiteColor]), *night = solid([NSColor blackColor]);
    for (NSString *effect in [NSArray arrayWithObjects:@"light", @"iris", @"horizon", @"curtain",
                                                        @"dissolve", @"drift", nil]) {
        Wallpaper *wall = [[[Wallpaper alloc] initWithFrame:NSMakeRect(0,0,80,60)] autorelease];
        NSDictionary *reveal = [NSDictionary dictionaryWithObjectsAndKeys:effect, @"effect",
            [NSNumber numberWithDouble:.5], @"x", [NSNumber numberWithDouble:.5], @"y", nil];
        [wall setImage:night reveal:nil];
        [wall setImage:day reveal:reveal];
        NSImage *sample = solid([NSColor redColor]);
        [sample lockFocus];
        [wall paintReveal:.5];
        NSBitmapImageRep *frame = [[[NSBitmapImageRep alloc] initWithFocusedViewRect:[wall bounds]] autorelease];
        [sample unlockFocus];
        CGFloat sum = 0;
        for (int y=5; y<60; y+=10)
            for (int x=5; x<80; x+=10)
                sum += [[[frame colorAtX:x y:y] colorUsingColorSpaceName:NSCalibratedRGBColorSpace] greenComponent];
        CHECK(sum > 1 && sum < 47);
        [wall setImage:night reveal:reveal];
        CHECK([wall valueForKey:@"outgoing"] == nil);
    }
}

static int check(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    checkReveals();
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
