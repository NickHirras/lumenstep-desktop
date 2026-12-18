// SPDX-License-Identifier: LGPL-2.1-or-later
#import <LumenStep/LumenChart.h>

// Inspect the staged renderer, including both stroke and area across a gap.
static BOOL ink(NSBitmapImageRep *image, NSInteger x) {
    for (NSInteger y = 0; y < [image pixelsHigh]; y++) {
        NSColor *color = [[image colorAtX:x y:y] colorUsingColorSpaceName:NSDeviceWhiteColorSpace];
        if ([color whiteComponent] < .95) return YES;
    }
    return NO;
}

static NSBitmapImageRep *render(const double *values, NSUInteger count, BOOL filled) {
    NSImage *image = [[[NSImage alloc] initWithSize:NSMakeSize(100, 60)] autorelease];
    [image lockFocus];
    [[NSColor whiteColor] set];
    NSRectFill(NSMakeRect(0, 0, 100, 60));
    LMChartDraw(NSMakeRect(10, 10, 80, 40), values, count, 5, 10, [NSColor blackColor], filled);
    [image unlockFocus];
    return [NSBitmapImageRep imageRepWithData:[image TIFFRepresentation]];
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    double values[] = {8, 4, 7, NAN, 3, 6};
    for (int fill = 0; fill <= 1; fill++) {
        NSBitmapImageRep *image = render(values, 6, fill);
        NSCAssert(ink(image, 20) && ink(image, 80), @"Both measured spans must appear");
        NSCAssert(!ink(image, 40) && !ink(image, 50) && !ink(image, 60), @"Missing sample was bridged");
        image = render(values, 1, fill);
        NSCAssert(ink(image, 90) && !ink(image, 10), @"First sample must occupy the newest slot");
    }
    puts("LumenKit chart gaps, rollover and newest marker passed");
    [pool drain];
    return 0;
}
