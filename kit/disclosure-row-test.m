// SPDX-License-Identifier: LGPL-2.1-or-later
#import <LumenStep/LumenDisclosureRow.inc>
#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>

@interface LMRowHost : NSView {
@public
    int presses;
}
@end
@implementation LMRowHost
- (BOOL)isFlipped { return YES; }
- (void)toggle:(LMDisclosureRow *)row { presses++; [row setExpanded:![row isExpanded]]; }
@end
@interface LMRowMirrored : LMRowHost
@end
@implementation LMRowMirrored
- (NSUserInterfaceLayoutDirection)userInterfaceLayoutDirection { return NSUserInterfaceLayoutDirectionRightToLeft; }
@end

static NSAttributedString *words(NSString *text, CGFloat size) {
    return [[[NSAttributedString alloc] initWithString:text attributes:[NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(size, NO), NSFontAttributeName, LMColorInk(), NSForegroundColorAttributeName, nil]] autorelease];
}
static NSEvent *key(NSWindow *window, NSEventType type, NSString *typed, BOOL again) {
    return [NSEvent keyEventWithType:type location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:[window windowNumber]
        context:nil characters:typed charactersIgnoringModifiers:typed isARepeat:again keyCode:0];
}
// Columns of a drawn row that hold anything but its ground, from the first to the last.
static NSRange inked(NSView *view, CGFloat from, CGFloat to) {
    NSInteger wide = (NSInteger)NSWidth([view bounds]), high = (NSInteger)NSHeight([view bounds]);
    NSBitmapImageRep *image = [[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:wide pixelsHigh:high
        bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace
        bytesPerRow:0 bitsPerPixel:0] autorelease];
    [[view window] display];
    [view cacheDisplayInRect:[view bounds] toBitmapImageRep:image];
    NSInteger first = -1, last = -1;
    unsigned char *pixels = [image bitmapData], *ground = pixels + wide / 2 * 4;
    for (NSInteger x = (NSInteger)from; x < (NSInteger)to; x++)
        for (NSInteger y = 0; y < high; y++)
            if (abs(pixels[y * [image bytesPerRow] + x * 4] - ground[0]) > 50) {
                if (first < 0) first = x;
                last = x;
                break;
            }
    return first < 0 ? NSMakeRange(0, 0) : NSMakeRange(first, last - first + 1);
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"LumenReducedMotion"];
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 420, 200)
        styleMask:NSTitledWindowMask backing:NSBackingStoreBuffered defer:NO];
    LMRowHost *host = [[[LMRowHost alloc] initWithFrame:NSMakeRect(0, 100, 420, 100)] autorelease];
    LMRowMirrored *mirrored = [[[LMRowMirrored alloc] initWithFrame:NSMakeRect(0, 0, 420, 100)] autorelease];
    [[window contentView] addSubview:host];
    [[window contentView] addSubview:mirrored];
    [window orderFront:nil];

    LMDisclosureRow *row = [[[LMDisclosureRow alloc] initWithFrame:NSZeroRect] autorelease];
    [row setLabel:words(@"Ran 5 commands", LMTypeMetadataSize) suffix:words(@" · 1 failed", LMTypeMetadataSize) trailing:words(@"42 s", LMTypeCaptionSize)];
    [row setTarget:host];
    [row setAction:@selector(toggle:)];
    [row setFrame:NSMakeRect(10, 10, 400, [row rowHeight])];
    [host addSubview:row];

    // A target the pointer can hit, which grows with the text.
    assert([row rowHeight] >= LMSizeCompactRow && [row rowHeight] >= LMSizeTarget);
    CGFloat small = [row rowHeight], inset = [row labelInset];
    [row setTextScale:2];
    assert([row rowHeight] > small && [row labelInset] > inset);
    [row setTextScale:1];
    assert([row rowHeight] == small);

    // The name says what the line says, unless its owner knows better. The state is told apart.
    assert([[row accessibilityLabel] isEqual:@"Ran 5 commands"]);
    [row setSpoken:@"Ran 5 commands, 1 failed" help:@"Everything"];
    assert([[row accessibilityLabel] isEqual:@"Ran 5 commands, 1 failed"] && [[row toolTip] isEqual:@"Everything"]);
    assert(![row accessibilityExpanded] && ![row accessibilitySelected]);

    // Space, Return and a press send the action once. A held key does not repeat it.
    [window makeFirstResponder:row];
    [row keyDown:key(window, NSKeyDown, @"\r", NO)];
    assert(host->presses == 1 && [row isExpanded] && [row accessibilityExpanded]);
    [row keyDown:key(window, NSKeyDown, @"\r", YES)];
    assert(host->presses == 1);
    [row keyDown:key(window, NSKeyDown, @" ", NO)];
    [row keyUp:key(window, NSKeyUp, @" ", NO)];
    assert(host->presses == 2 && ![row isExpanded]);
    assert([row accessibilityPerformPress] && host->presses == 3 && [row isExpanded]);
    [row setExpanded:NO];
    [window makeFirstResponder:nil];

    // Only the label is cut, and the row says that it was.
    assert(![row isCut]);
    [row setFrameSize:NSMakeSize(150, small)];
    assert([row isCut]);
    [row setFrameSize:NSMakeSize(400, small)];
    assert(![row isCut]);
    NSAttributedString *path = words(@"/home/alex/Projects/lumenstep/desktop/NativeDock.inc", LMTypeCaptionSize);
    NSString *end = [lmRowTextCut(path, 120, YES) string], *start = [lmRowTextCut(path, 120, NO) string];
    assert([end hasPrefix:@"…"] && [end hasSuffix:@"Dock.inc"] && [start hasPrefix:@"/home"] && [start hasSuffix:@"…"]);
    assert([lmRowTextCut(path, 120, YES) size].width <= 121 && lmRowTextCut(path, 4000, YES) == path);
    // Never half a character, from either side.
    NSString *faces = @"🧑‍💻🧑‍💻🧑‍💻🧑‍💻🧑‍💻🧑‍💻";
    for (int side = 0; side < 2; side++) for (CGFloat room = 12; room < 90; room += 7) {
        NSString *kept = [[lmRowTextCut(words(faces, LMTypeCaptionSize), room, side) string]
            stringByReplacingOccurrencesOfString:@"…" withString:@""];
        if (![kept length]) continue;
        unichar first = [kept characterAtIndex:0], last = [kept characterAtIndex:[kept length] - 1];
        assert(side ? [faces hasSuffix:kept] : [faces hasPrefix:kept]);
        assert((first < 0xDC00 || first > 0xDFFF) && (last < 0xD800 || last > 0xDBFF));
    }

    // The chevron leads and how it went stands at the far edge. Both change sides in a mirrored window.
    NSRange chevron = inked(row, 0, inset), trailing = inked(row, 300, 400);
    assert(chevron.length && chevron.location >= LMSpace1 && trailing.length && NSMaxRange(trailing) <= 400 - LMSpace2 + 1);
    [row setShowsChevron:NO];
    assert(!inked(row, 0, inset).length);
    [row setShowsChevron:YES];
    [row removeFromSuperview];
    [mirrored addSubview:row];
    NSRange other = inked(row, 400 - inset, 400);
    assert(other.length && NSMaxRange(other) <= 400 - LMSpace1 + 1);
    assert(inked(row, 0, 100).location >= LMSpace2 - 1);

    [window close];
    [pool drain];
    printf("LMDisclosureRow tests passed\n");
    return 0;
}
