// SPDX-License-Identifier: GPL-2.0-or-later
// Reproduce the gsave used by a selection inside a clipped pane.
#import <AppKit/AppKit.h>

static void paint(NSRect rect, NSColor *color)
{
    [NSGraphicsContext saveGraphicsState];
    [color setFill];
    NSRectFill(rect);
    [NSGraphicsContext restoreGraphicsState];
}

int main(void)
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    NSRect bounds = NSMakeRect(0,0,60,20);
    NSImage *image = [[NSImage alloc] initWithSize:bounds.size];
    [image lockFocus];
    [[NSColor whiteColor] setFill];
    NSRectFill(bounds);

    // The search editor and the list do not intersect. No pixel may change.
    [NSGraphicsContext saveGraphicsState];
    NSRectClip(NSMakeRect(0,0,10,20));
    NSRectClip(NSMakeRect(30,0,10,20));
    paint(bounds,[NSColor blackColor]);
    [NSGraphicsContext restoreGraphicsState];

    // Two damaged strips form one clip. A saved state must keep both.
    NSBezierPath *strips = [NSBezierPath bezierPath];
    [strips appendBezierPathWithRect:NSMakeRect(10,0,10,20)];
    [strips appendBezierPathWithRect:NSMakeRect(40,0,10,20)];
    [strips addClip];
    paint(bounds,[NSColor blackColor]);
    [image unlockFocus];

    NSBitmapImageRep *bitmap = [NSBitmapImageRep imageRepWithData:[image TIFFRepresentation]];
    if (!bitmap) return 1;
    for (NSInteger i = 0; i < 6; i++) {
        NSColor *pixel = [[bitmap colorAtX:i*10+5 y:10] colorUsingColorSpaceName:NSDeviceRGBColorSpace];
        if (!pixel || ([pixel redComponent] < 0.5) != (i == 1 || i == 4)) {
            NSLog(@"Wrong saved graphics clip at strip %ld: %@",(long)i,pixel);
            return 1;
        }
    }
    [image release];
    [pool drain];
    puts("Verified empty and disjoint Cairo clips across nested graphics states.");
    return 0;
}
