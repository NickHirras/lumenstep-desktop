// SPDX-License-Identifier: LGPL-2.1-or-later
#import <LumenStep/LumenMeter.inc>
#include <assert.h>

static NSBitmapImageRep *drawn(LMMeter *meter) {
    NSBitmapImageRep *rep = [[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:(NSInteger)NSWidth([meter bounds])
        pixelsHigh:(NSInteger)NSHeight([meter bounds]) bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO
        colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0] autorelease];
    [[meter window] display];
    [meter cacheDisplayInRect:[meter bounds] toBitmapImageRep:rep];
    return rep;
}
static BOOL shows(NSBitmapImageRep *rep, NSInteger x, NSInteger y, unsigned hex) {
    unsigned char *c = [rep bitmapData] + y * [rep bytesPerRow] + x * 4;
    if (abs(c[0] - (int)(hex >> 16 & 255)) + abs(c[1] - (int)(hex >> 8 & 255)) + abs(c[2] - (int)(hex & 255)) < 12) return YES;
    fprintf(stderr, "%ld,%ld is #%02x%02x%02x and not #%06x\n", (long)x, (long)y, c[0], c[1], c[2], hex);
    return NO;
}
static void appearance(NSString *mode) {
    NSString *path = [[[[NSProcessInfo processInfo] environment] objectForKey:@"XDG_RUNTIME_DIR"]
        stringByAppendingPathComponent:@"lumen-appearance"];
    [[mode stringByAppendingString:@" 1766D8 0\n"] writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    LMAppearanceRefresh();
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    // The words of the HIG and the drawing change at the same figures.
    assert(LMMeterToneFor(100) == LMMeterPlenty && LMMeterToneFor(21) == LMMeterPlenty);
    assert(LMMeterToneFor(20) == LMMeterLow && LMMeterToneFor(11) == LMMeterLow);
    assert(LMMeterToneFor(10) == LMMeterCritical && LMMeterToneFor(0) == LMMeterCritical);
    // A battery's tone, and the names the services send.
    assert(LMMeterToneForBattery(60, NO, NO) == LMMeterPlenty && LMMeterToneForBattery(20, NO, NO) == LMMeterLow);
    assert(LMMeterToneForBattery(10, NO, NO) == LMMeterCritical && LMMeterToneForBattery(10, YES, NO) == LMMeterFilling);
    assert(LMMeterToneForBattery(10, NO, YES) == LMMeterToneHeld && LMMeterToneForBattery(60, YES, YES) == LMMeterToneHeld);
    NSString *names[] = { @"plenty", @"low", @"critical", @"filling", @"held" };
    LMMeterTone tones[] = { LMMeterPlenty, LMMeterLow, LMMeterCritical, LMMeterFilling, LMMeterToneHeld };
    for (int i = 0; i < 5; i++) {
        LMMeterTone tone = LMMeterPlenty;
        assert(LMMeterToneNamed([NSString stringWithString:names[i]], &tone) && tone == tones[i]);
    }
    LMMeterTone untouched = LMMeterLow;
    assert(!LMMeterToneNamed(@"none", &untouched) && !LMMeterToneNamed(@"", &untouched));
    assert(!LMMeterToneNamed(nil, &untouched) && untouched == LMMeterLow);
    // One percent is seen and so is one percent gone, in a long track and in one that is hardly there.
    NSSize wide = NSMakeSize(200, 6), narrow = NSMakeSize(8, 6);
    assert(LMMeterReach(0, wide) == 0 && LMMeterReach(-4, wide) == 0);
    assert(LMMeterReach(1, wide) == 6 && LMMeterReach(99, wide) == 194);
    assert(LMMeterReach(50, wide) == 100 && LMMeterReach(100, wide) == 200 && LMMeterReach(140, wide) == 200);
    assert(LMMeterReach(1, narrow) == 4 && LMMeterReach(99, narrow) == 4 && LMMeterReach(100, narrow) == 8);

    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(40, 40, 240, 40)
        styleMask:NSTitledWindowMask backing:NSBackingStoreBuffered defer:NO];
    [window setReleasedWhenClosed:NO];
    LMMeter *meter = [[[LMMeter alloc] initWithFrame:NSMakeRect(20, 10, 200, LMSizeMeterTrack)] autorelease];
    [[window contentView] addSubview:meter];
    [window orderFront:nil];
    // One value, read once. It takes no focus and no figure of its own to read twice.
    [meter setLabel:@"This week, 12% left, resets Sunday at 9:00 AM"];
    assert([[meter accessibilityLabel] isEqual:@"This week, 12% left, resets Sunday at 9:00 AM"]);
    assert([[meter accessibilityRole] isEqual:NSAccessibilityLevelIndicatorRole]);
    assert(![meter acceptsFirstResponder] && ![meter respondsToSelector:@selector(accessibilityValue)]);

    NSString *modes[] = { @"light", @"dark" };
    for (int i = 0; i < 2; i++) {
        appearance(modes[i]);
        LMPalette p = LMPaletteCurrent();
        assert(p.dark == (i == 1));
        struct { NSInteger left; unsigned hex; } looks[] = { { 60, p.accentFill }, { 20, p.warning }, { 10, p.critical } };
        for (int look = 0; look < 3; look++) {
            unsigned ink = LMEnsureContrast(looks[look].hex, p.track, p.dark, 3);
            assert(LMContrastRatio(ink, p.track) >= 3);
            [meter setRightToLeft:NO];
            [meter setLeft:looks[look].left];
            NSBitmapImageRep *rep = drawn(meter);
            assert(shows(rep, 8, 3, ink) && shows(rep, 190, 3, p.track));
            // Mirrored, it drains toward the leading edge, which is on the right.
            [meter setRightToLeft:YES];
            rep = drawn(meter);
            assert(shows(rep, 190, 3, ink) && shows(rep, 8, 3, p.track));
        }
        // Filling and held, on the view. An old reading is gray at every amount, with the same ends.
        unsigned filling = LMEnsureContrast(p.success, p.track, p.dark, 3);
        unsigned gray = LMEnsureContrast(p.muted, p.track, p.dark, 3);
        assert(LMContrastRatio(filling, p.track) >= 3 && LMContrastRatio(gray, p.track) >= 3);
        [meter setRightToLeft:NO];
        [meter setLeft:10];
        [meter setCharging:YES held:NO];
        assert([meter tone] == LMMeterFilling && shows(drawn(meter), 8, 3, filling));
        [meter setCharging:NO held:YES];
        NSInteger old[] = { 60, 10, 1, 99 };
        for (int k = 0; k < 4; k++) {
            [meter setLeft:old[k]];
            NSBitmapImageRep *held = drawn(meter);
            assert([meter tone] == LMMeterToneHeld && shows(held, 3, 3, gray));
            assert(shows(held, 199, 3, p.track));
        }
        // Held and empty is a bare track.
        [meter setLeft:0];
        NSBitmapImageRep *bare = drawn(meter);
        assert(shows(bare, 100, 3, p.track) && shows(bare, 100, 0, p.track));
        [meter setCharging:NO held:NO];

        // Empty is an outline in the color of danger, not a bare track.
        [meter setLeft:0];
        NSBitmapImageRep *rep = drawn(meter);
        assert(shows(rep, 100, 3, p.track));
        assert(shows(rep, 100, 0, LMEnsureContrast(p.critical, p.track, p.dark, 3)));
    }
    [window close];
    puts("LumenKit meter reach, tones, mirroring and spoken value passed");
    [pool drain];
    return 0;
}
