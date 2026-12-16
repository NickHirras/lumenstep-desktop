// SPDX-License-Identifier: GPL-2.0-or-later
// Native GNUstep AppKit UI for LumenStep Screenshot & Screen Recording.
// Modeled after Ubuntu 26.10 / macOS floating capture HUDs; communicates with
// desktop/capture.py over the inherited private socket pair on fd 0.
#import "../kit/LumenChoice.h"
#include <errno.h>
#include <sys/socket.h>
#include <sys/stat.h>

static id field(NSDictionary *d, NSString *key) {
    id v = [d objectForKey:key];
    return v == [NSNull null] ? nil : v;
}
static int number(NSDictionary *d, NSString *key) { return [field(d, key) intValue]; }
static NSString *text(NSDictionary *d, NSString *key) { return field(d, key) ?: @""; }

static NSString *shortPath(NSString *path) {
    const char *envHome = getenv("HOME");
    NSString *home = (envHome && envHome[0]) ? [NSString stringWithUTF8String:envHome] : NSHomeDirectory();
    if ([path isEqualToString:home]) return @"~";
    NSString *prefix = [home stringByAppendingString:@"/"];
    if ([path hasPrefix:prefix]) {
        return [@"~/" stringByAppendingString:[path substringFromIndex:[prefix length]]];
    }
    return path;
}

static void drawModeGlyph(int idx, CGFloat cx, CGFloat cy, int color) {
    [NSGraphicsContext saveGraphicsState];
    [LMColor(color) setStroke];
    [LMColor(color) setFill];
    NSBezierPath *p = [NSBezierPath bezierPath];
    [p setLineWidth:1.8];
    [p setLineCapStyle:NSRoundLineCapStyle];
    [p setLineJoinStyle:NSRoundLineJoinStyle];
    if (idx == 0) {
        // Selection: dashed rectangle + corner crosshair
        CGFloat dash[2] = { 4.0, 3.0 };
        [p setLineDash:dash count:2 phase:0.0];
        [p appendBezierPathWithRoundedRect:NSMakeRect(cx - 14, cy - 10, 24, 18) xRadius:2 yRadius:2];
        [p stroke];
        NSBezierPath *cross = [NSBezierPath bezierPath];
        [cross setLineWidth:1.8];
        [cross setLineCapStyle:NSRoundLineCapStyle];
        [cross moveToPoint:NSMakePoint(cx + 10, cy + 4)];
        [cross lineToPoint:NSMakePoint(cx + 10, cy + 12)];
        [cross moveToPoint:NSMakePoint(cx + 6, cy + 8)];
        [cross lineToPoint:NSMakePoint(cx + 14, cy + 8)];
        [cross stroke];
    } else if (idx == 1) {
        // Window: rounded frame with top titlebar & window dots
        [p appendBezierPathWithRoundedRect:NSMakeRect(cx - 14, cy - 11, 28, 22) xRadius:3.5 yRadius:3.5];
        [p moveToPoint:NSMakePoint(cx - 14, cy - 4)];
        [p lineToPoint:NSMakePoint(cx + 14, cy - 4)];
        [p stroke];
        for (int i = 0; i < 3; i++) {
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - 11 + i * 4.2, cy - 8.8, 2.4, 2.4)] fill];
        }
    } else {
        // Full Screen: monitor with stand
        [p appendBezierPathWithRoundedRect:NSMakeRect(cx - 15, cy - 12, 30, 20) xRadius:2.5 yRadius:2.5];
        [p moveToPoint:NSMakePoint(cx, cy + 8)];
        [p lineToPoint:NSMakePoint(cx, cy + 12)];
        [p moveToPoint:NSMakePoint(cx - 7, cy + 12)];
        [p lineToPoint:NSMakePoint(cx + 7, cy + 12)];
        [p stroke];
    }
    [NSGraphicsContext restoreGraphicsState];
}

static void drawKindGlyph(BOOL recording, CGFloat cx, CGFloat cy, NSColor *color) {
    [NSGraphicsContext saveGraphicsState];
    [color setStroke];
    [color setFill];
    if (!recording) {
        NSBezierPath *p = [NSBezierPath bezierPath];
        [p setLineWidth:1.6];
        [p setLineCapStyle:NSRoundLineCapStyle];
        [p setLineJoinStyle:NSRoundLineJoinStyle];
        [p appendBezierPathWithRoundedRect:NSMakeRect(cx - 8, cy - 4.5, 16, 10.5) xRadius:2 yRadius:2];
        [p moveToPoint:NSMakePoint(cx - 3.5, cy - 4.5)];
        [p lineToPoint:NSMakePoint(cx - 2, cy - 7)];
        [p lineToPoint:NSMakePoint(cx + 2, cy - 7)];
        [p lineToPoint:NSMakePoint(cx + 3.5, cy - 4.5)];
        [p stroke];
        NSBezierPath *lens = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - 3, cy - 2.2, 6, 6)];
        [lens setLineWidth:1.5];
        [lens stroke];
    } else {
        NSBezierPath *ring = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - 7, cy - 7, 14, 14)];
        [ring setLineWidth:1.6];
        [ring stroke];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - 3.8, cy - 3.8, 7.6, 7.6)] fill];
    }
    [NSGraphicsContext restoreGraphicsState];
}

@interface CaptureView : NSView {
    NSDictionary *state;
    NSMutableData *pending;
    NSMutableArray *actions;
    BOOL waitingForMenu;
    BOOL hasSocket;
    NSRect modeRects[3];
    NSRect kindRects[2];
    NSRect delayRects[4];
    NSRect primaryRect;
    NSRect cancelRect;
    CGFloat footerY;
    CGFloat actionY;
}
- (void)send:(NSString *)key value:(id)value;
- (void)applyUpdates;
- (BOOL)handleKeyEvent:(NSEvent *)event;
- (void)render;
@end

@interface CaptureWindow : NSWindow
@end

@implementation CaptureWindow
- (void)sendEvent:(NSEvent *)event {
    if ([event type] == NSKeyDown && [(CaptureView *)[self contentView] handleKeyEvent:event]) {
        return;
    }
    [super sendEvent:event];
}
@end

@implementation CaptureView

- (BOOL)isFlipped { return YES; }

- (id)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    pending = [NSMutableData new];
    actions = [NSMutableArray new];

    struct stat st;
    hasSocket = (fstat(0, &st) == 0 && S_ISSOCK(st.st_mode));

    state = [[NSDictionary dictionaryWithObjectsAndKeys:
        @"screen", @"mode",
        @"screenshot", @"kind",
        [NSNumber numberWithBool:YES], @"pointer",
        [NSNumber numberWithBool:NO], @"deviceAudio",
        [NSNumber numberWithBool:NO], @"micAudio",
        [NSNumber numberWithBool:NO], @"webcam",
        [NSNumber numberWithInt:0], @"delay",
        [NSHomeDirectory() stringByAppendingPathComponent:@"Pictures"], @"picturesDir",
        [NSHomeDirectory() stringByAppendingPathComponent:@"Videos"], @"videosDir",
        [NSArray array], @"windows",
        [NSNumber numberWithInt:-1], @"windowIndex",
        [NSArray arrayWithObject:@"All displays"], @"outputs",
        [NSNumber numberWithInt:0], @"outputIndex",
        @"No audio output detected", @"deviceAudioLabel",
        @"No microphone detected", @"micAudioLabel",
        @"No webcam detected", @"webcamLabel",
        @"idle", @"state",
        nil] retain];

    [[NSNotificationCenter defaultCenter] addObserver:self
        selector:@selector(appearanceChanged:)
        name:LMAppearanceDidChangeNotification object:nil];

    if (hasSocket) {
        [[NSNotificationCenter defaultCenter] addObserver:self
            selector:@selector(received:)
            name:NSFileHandleReadCompletionNotification
            object:[NSFileHandle fileHandleWithStandardInput]];
        [[NSFileHandle fileHandleWithStandardInput] readInBackgroundAndNotify];
    }
    [self render];
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [state release];
    [pending release];
    [actions release];
    [super dealloc];
}

- (void)appearanceChanged:(NSNotification *)note {
    [self setNeedsDisplay:YES];
}

- (void)received:(NSNotification *)note {
    NSData *data = [[note userInfo] objectForKey:NSFileHandleNotificationDataItem];
    if (![data length]) { [NSApp terminate:nil]; return; }
    [pending appendData:data];
    [[note object] readInBackgroundAndNotify];
    if (!waitingForMenu) [self applyUpdates];
}

- (void)applyUpdates {
    if ([[[self window] firstResponder] isKindOfClass:[LMChoiceMenu class]]) {
        waitingForMenu = YES;
        [self performSelector:@selector(applyUpdates) withObject:nil afterDelay:0.1];
        return;
    }
    waitingForMenu = NO;
    while ([pending length]) {
        const char *p = [pending bytes];
        const char *end = memchr(p, '\n', [pending length]);
        if (!end) break;
        NSUInteger n = (NSUInteger)(end - p);
        NSDictionary *next = [NSJSONSerialization JSONObjectWithData:[pending subdataWithRange:NSMakeRange(0, n)] options:0 error:NULL];
        [pending replaceBytesInRange:NSMakeRange(0, n + 1) withBytes:NULL length:0];
        if (![next isKindOfClass:[NSDictionary class]]) continue;
        if (number(next, @"quit")) { [NSApp terminate:nil]; return; }
        [state release];
        state = [next retain];
        [self render];
    }
}

- (void)send:(NSString *)key value:(id)value {
    if (!hasSocket) {
        // Standalone local preview state update
        NSMutableDictionary *copy = [[state mutableCopy] autorelease];
        if ([key isEqualToString:@"mode"] || [key isEqualToString:@"kind"] ||
            [key isEqualToString:@"pointer"] || [key isEqualToString:@"clipboard"] || [key isEqualToString:@"deviceAudio"] ||
            [key isEqualToString:@"micAudio"] || [key isEqualToString:@"webcam"] ||
            [key isEqualToString:@"delay"]) {
            [copy setObject:value forKey:key];
            [state release];
            state = [copy retain];
            [self render];
        } else if ([key isEqualToString:@"cancel"]) {
            [NSApp terminate:nil];
        }
        return;
    }
    NSMutableData *data = [NSMutableData dataWithData:[NSJSONSerialization dataWithJSONObject:
        [NSArray arrayWithObjects:key, value ?: @"", nil] options:0 error:NULL]];
    [data appendBytes:"\n" length:1];
    NSUInteger offset = 0;
    while (offset < [data length]) {
        ssize_t n = send(0, (const char *)[data bytes] + offset, [data length] - offset, MSG_NOSIGNAL);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) { [NSApp terminate:nil]; return; }
        offset += (NSUInteger)n;
    }
}

- (NSButton *)addButton:(NSString *)title key:(NSString *)key frame:(NSRect)r {
    NSButton *b = [[[NSButton alloc] initWithFrame:r] autorelease];
    [b setTitle:title];
    [b setFont:LMFont(12.5, NO)];
    [b setTag:(NSInteger)[actions count]];
    [actions addObject:key];
    [b setTarget:self];
    [b setAction:@selector(controlAction:)];
    [self addSubview:b];
    return b;
}

- (NSButton *)addSwitch:(NSString *)title key:(NSString *)key on:(BOOL)on frame:(NSRect)r {
    NSButton *b = [[[NSButton alloc] initWithFrame:r] autorelease];
    [b setButtonType:NSSwitchButton];
    // An en space keeps the gap inside the clickable switch title.
    [b setTitle:[@"\u2002" stringByAppendingString:title]];
    [b setFont:LMFont(13, YES)];
    BOOL available=[key isEqualToString:@"pointer"] || number(state,[key stringByAppendingString:@"Available"]);
    [b setEnabled:available];
    on=on && available;
    [b setState:on ? NSOnState : NSOffState];
    [b setTag:(NSInteger)[actions count]];
    [actions addObject:key];
    [b setTarget:self];
    [b setAction:@selector(controlAction:)];
    [self addSubview:b];
    return b;
}

- (NSPopUpButton *)addChoice:(NSArray *)items index:(int)idx key:(NSString *)key frame:(NSRect)r {
    NSPopUpButton *b = [[[LMChoice alloc] initWithFrame:r] autorelease];
    for (NSString *item in items) {
        NSString *t = item;
        int n = 2;
        while ([b indexOfItemWithTitle:t] >= 0) {
            t = [NSString stringWithFormat:@"%@ (%d)", item, n++];
        }
        [b addItemWithTitle:t];
    }
    if ([items count] > 0 && idx >= 0 && idx < (int)[items count]) {
        [b selectItemAtIndex:idx];
    }
    [b setEnabled:[items count] > 0];
    [b setTag:(NSInteger)[actions count]];
    [actions addObject:key];
    [b setTarget:self];
    [b setAction:@selector(controlAction:)];
    [self addSubview:b];
    return b;
}

- (void)controlAction:(NSControl *)sender {
    NSInteger tag = [sender tag];
    if (tag < 0 || tag >= (NSInteger)[actions count]) return;
    NSString *key = [actions objectAtIndex:(NSUInteger)tag];
    if ([key isEqualToString:@"chooseFolder"]) {
        BOOL rec = [text(state, @"kind") isEqualToString:@"recording"];
        NSOpenPanel *panel = [NSOpenPanel openPanel];
        [panel setTitle:rec ? @"Choose Recordings Folder" : @"Choose Screenshots Folder"];
        [panel setCanChooseDirectories:YES];
        [panel setCanChooseFiles:NO];
        [panel setAllowsMultipleSelection:NO];
        NSString *dir = text(state, rec ? @"videosDir" : @"picturesDir");
        [panel setDirectory:[[NSFileManager defaultManager] fileExistsAtPath:dir] ? dir : NSHomeDirectory()];
        if ([panel runModal] == NSOKButton && [[panel filenames] count]) {
            [self send:rec ? @"videosDir" : @"picturesDir" value:[[panel filenames] firstObject]];
        }
        return;
    }
    if ([sender isKindOfClass:[NSPopUpButton class]]) {
        NSInteger idx = [(NSPopUpButton *)sender indexOfSelectedItem];
        if (idx >= 0) [self send:key value:[NSNumber numberWithInteger:idx]];
        return;
    }
    if ([sender isKindOfClass:[NSButton class]] &&
        ([key isEqualToString:@"pointer"] || [key isEqualToString:@"clipboard"] || [key isEqualToString:@"deviceAudio"] ||
         [key isEqualToString:@"micAudio"] || [key isEqualToString:@"webcam"])) {
        BOOL on = [(NSButton *)sender state] == NSOnState;
        [self send:key value:[NSNumber numberWithBool:on]];
        return;
    }
    [self send:key value:@""];
}

- (void)render {
    for (NSView *v in [[self subviews] copy]) {
        [v removeFromSuperview];
    }
    [actions removeAllObjects];

    BOOL rec = [text(state, @"kind") isEqualToString:@"recording"];
    NSString *mode = text(state, @"mode");

    // Mode cards (Selection | Window | Full Screen)
    for (int i = 0; i < 3; i++) {
        modeRects[i] = NSMakeRect(20 + i * 171, 18, 158, 76);
    }

    // Screenshot / Record segmented pill
    kindRects[0] = NSMakeRect(23, 109, 245, 32);
    kindRects[1] = NSMakeRect(272, 109, 245, 32);

    // Context target row (y = 156, h = 44)
    if ([mode isEqualToString:@"selection"]) {
        if (number(state, @"hasRegion")) {
            [self addButton:@"Select Area…" key:@"pickRegion" frame:NSMakeRect(326, 162, 114, 32)];
            [self addButton:@"Clear" key:@"clearRegion" frame:NSMakeRect(446, 162, 62, 32)];
        } else {
            [self addButton:@"Select Area…" key:@"pickRegion" frame:NSMakeRect(388, 162, 120, 32)];
        }
    } else if ([mode isEqualToString:@"window"]) {
        NSArray *wins = field(state, @"windows") ?: [NSArray array];
        [self addChoice:wins index:number(state, @"windowIndex") key:@"windowIndex"
                  frame:NSMakeRect(108, 162, 294, 32)];
        [self addButton:@"Pick…" key:@"pickWindow" frame:NSMakeRect(410, 162, 98, 32)];
    } else {
        NSArray *outs = field(state, @"outputs") ?: [NSArray arrayWithObject:@"All displays"];
        [self addChoice:outs index:number(state, @"outputIndex") key:@"outputIndex"
                  frame:NSMakeRect(108, 162, 400, 32)];
    }

    // Delay pills (y = 212, h = 44)
    for (int i = 0; i < 4; i++) {
        delayRects[i] = NSMakeRect(228 + i * 71, 219, 65, 30);
    }

    // Capture Mouse Pointer / Touches (y = 264, h = 44)
    [self addSwitch:@"Capture Mouse Pointer / Touches" key:@"pointer"
                 on:number(state, @"pointer") frame:NSMakeRect(34, 272, 290, 28)];
    if (!rec) {
        [self addSwitch:@"Copy to clipboard" key:@"clipboard"
                     on:number(state, @"clipboard") frame:NSMakeRect(332, 272, 178, 28)];
    }

    CGFloat y = 316;
    if (rec) {
        [self addSwitch:@"Capture Device Audio" key:@"deviceAudio"
                     on:number(state, @"deviceAudio") frame:NSMakeRect(34, y + 8, 224, 28)];
        y += 50;
        [self addSwitch:@"Capture Microphone Audio" key:@"micAudio"
                     on:number(state, @"micAudio") frame:NSMakeRect(34, y + 8, 236, 28)];
        y += 50;
        [self addSwitch:@"Capture Webcam Video" key:@"webcam"
                     on:number(state, @"webcam") frame:NSMakeRect(34, y + 8, 224, 28)];
        y += 52;
    } else {
        y += 4;
    }

    footerY = y;
    [self addButton:@"Folder…" key:@"chooseFolder" frame:NSMakeRect(426, footerY + 2, 82, 30)];

    actionY = footerY + 46;
    cancelRect = NSMakeRect(272, actionY, 92, 36);
    primaryRect = NSMakeRect(374, actionY, 146, 36);

    CGFloat desiredH = actionY + 56;
    if ([self window]) {
        NSSize cur = [[self window] contentRectForFrameRect:[[self window] frame]].size;
        if (fabs(cur.height - desiredH) > 1.0) {
            [[self window] setContentSize:NSMakeSize(540, desiredH)];
            [self setFrame:NSMakeRect(0, 0, 540, desiredH)];
        }
    }
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirty {
    [LMColorWindowBg() set];
    NSRectFill([self bounds]);

    BOOL rec = [text(state, @"kind") isEqualToString:@"recording"];
    NSString *mode = text(state, @"mode");
    NSArray *modeKeys = [NSArray arrayWithObjects:@"selection", @"window", @"screen", nil];
    NSArray *modeNames = [NSArray arrayWithObjects:@"Selection", @"Window", @"Full Screen", nil];
    LMPalette pal = LMPaletteCurrent();

    // 1. Mode selector cards
    for (int i = 0; i < 3; i++) {
        NSRect r = modeRects[i];
        BOOL on = [mode isEqualToString:[modeKeys objectAtIndex:(NSUInteger)i]];
        LMFill(NSInsetRect(r, -1, -1), on ? 0x1766d8 : 0xd3dbe8, 12);
        LMFill(r, on ? 0xdceafd : 0xffffff, 11);
        int selectedInk = pal.dark ? 0xffffff : 0x175da4;
        drawModeGlyph(i, NSMidX(r), NSMinY(r) + 30, on ? selectedInk : 0x52637e);
        NSString *title = [modeNames objectAtIndex:(NSUInteger)i];
        NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(13, on), NSFontAttributeName,
            LMColor(on ? selectedInk : 0x26354d), NSForegroundColorAttributeName, nil];
        NSSize sz = [title sizeWithAttributes:attrs];
        [title drawAtPoint:NSMakePoint(NSMidX(r) - sz.width / 2.0, NSMinY(r) + 50) withAttributes:attrs];
    }

    // 2. Screenshot / Record segmented pill
    LMFill(NSMakeRect(20, 106, 500, 38), 0xe6ecf5, 11);
    for (int i = 0; i < 2; i++) {
        BOOL active = (i == 1) ? rec : !rec;
        NSRect r = kindRects[i];
        if (active) {
            if (i == 1) {
                [LMRawColor(0xdc2626) setFill];
                [[NSBezierPath bezierPathWithRoundedRect:r xRadius:8 yRadius:8] fill];
            } else {
                LMFill(r, 0x1766d8, 8);
            }
        }
        NSColor *fg = active ? [NSColor whiteColor] : LMColor(0x3a4a64);
        NSString *label = i == 0 ? @"Screenshot" : @"Record";
        NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(13, active), NSFontAttributeName, fg, NSForegroundColorAttributeName, nil];
        NSSize sz = [label sizeWithAttributes:attrs];
        CGFloat totalW = 24 + sz.width;
        CGFloat sx = NSMidX(r) - totalW / 2.0;
        drawKindGlyph(i == 1, sx + 9, NSMidY(r), fg);
        [label drawAtPoint:NSMakePoint(sx + 24, NSMidY(r) - sz.height / 2.0) withAttributes:attrs];
    }

    // 3. Target context card
    LMFill(NSMakeRect(20, 156, 500, 44), 0xffffff, 9);
    if ([mode isEqualToString:@"selection"]) {
        LMLabel(@"Area", 34, 169, 64, 13, YES, 0x25354e);
        NSString *desc = number(state, @"hasRegion")
            ? text(state, @"regionText")
            : @"Drag an area on screen after clicking capture";
        LMLabel(desc, 100, 169, 224, 12.5, NO, 0x54637b);
    } else if ([mode isEqualToString:@"window"]) {
        LMLabel(@"Window", 34, 169, 70, 13, YES, 0x25354e);
    } else {
        LMLabel(@"Display", 34, 169, 70, 13, YES, 0x25354e);
    }

    // 4. Delay card
    LMFill(NSMakeRect(20, 212, 500, 44), 0xffffff, 9);
    LMLabel(@"Delay", 34, 225, 120, 13, YES, 0x25354e);
    int curDelay = number(state, @"delay");
    int delays[4] = { 0, 3, 5, 10 };
    NSArray *delayTitles = [NSArray arrayWithObjects:@"None", @"3s", @"5s", @"10s", nil];
    for (int i = 0; i < 4; i++) {
        BOOL on = (curDelay == delays[i]);
        NSRect r = delayRects[i];
        [(on ? LMColorAccent() : LMRawColor(pal.surfaceAltBg)) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:r xRadius:7 yRadius:7] fill];
        NSString *t = [delayTitles objectAtIndex:(NSUInteger)i];
        NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(12.5, on), NSFontAttributeName,
            (on ? LMColorOnAccent() : LMColorInk()), NSForegroundColorAttributeName, nil];
        NSSize sz = [t sizeWithAttributes:attrs];
        [t drawAtPoint:NSMakePoint(NSMidX(r) - sz.width / 2.0, NSMidY(r) - sz.height / 2.0) withAttributes:attrs];
    }

    // 5. Pointer / Touches card
    LMFill(NSMakeRect(20, 264, 500, 44), 0xffffff, 9);

    // 6. Recording-only toggles
    if (rec) {
        CGFloat y = 316;
        NSArray *keys = [NSArray arrayWithObjects:@"deviceAudioLabel", @"micAudioLabel", @"webcamLabel", nil];
        NSArray *avail = [NSArray arrayWithObjects:@"deviceAudioAvailable", @"micAudioAvailable", @"webcamAvailable", nil];
        for (int i = 0; i < 3; i++) {
            LMFill(NSMakeRect(20, y, 500, 44), 0xffffff, 9);
            NSString *sub = text(state, [keys objectAtIndex:(NSUInteger)i]);
            BOOL ok = number(state, [avail objectAtIndex:(NSUInteger)i]);
            NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
                LMFont(11.5, NO), NSFontAttributeName,
                (ok ? LMColorMuted() : LMRawColor(pal.disabledText)), NSForegroundColorAttributeName, nil];
            NSString *fit = LMFit(sub, 232, attrs);
            NSSize sz = [fit sizeWithAttributes:attrs];
            [fit drawAtPoint:NSMakePoint(508 - sz.width, y + 14) withAttributes:attrs];
            y += 50;
        }
    }

    // 7. Save destination strip
    NSString *dir = shortPath(text(state, rec ? @"videosDir" : @"picturesDir"));
    NSString *destLabel = rec
        ? [NSString stringWithFormat:@"Saves to %@  ·  MP4 Video", dir]
        : [NSString stringWithFormat:@"Saves to %@  ·  PNG", dir];
    LMLabel(destLabel, 24, footerY + 8, 396, 12.5, NO, 0x54637b);

    // 8. Action buttons & status note
    LMLine(20, footerY + 38, 520, footerY + 38, 0xd8dfea, 1.0);
    NSString *note = text(state, @"note");
    if (![note length]) {
        note = @"Esc to cancel  ·  Return to capture";
    }
    LMLabel(note, 22, actionY + 10, 244, 12, NO, 0x54637b);

    // Cancel button
    LMFill(NSInsetRect(cancelRect, -1, -1), 0xcfd7e4, 9);
    LMFill(cancelRect, 0xffffff, 8);
    {
        NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(13, NO), NSFontAttributeName,
            LMColor(0x27364d), NSForegroundColorAttributeName, nil];
        NSSize sz = [@"Cancel" sizeWithAttributes:attrs];
        [@"Cancel" drawAtPoint:NSMakePoint(NSMidX(cancelRect) - sz.width / 2.0,
                                           NSMidY(cancelRect) - sz.height / 2.0)
                withAttributes:attrs];
    }

    // Primary Capture / Record button
    if (rec) {
        [LMRawColor(0xdc2626) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:primaryRect xRadius:8 yRadius:8] fill];
    } else {
        [LMRawColor(pal.accentFill) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:primaryRect xRadius:8 yRadius:8] fill];
    }
    {
        NSString *pTitle = rec ? @"Start Recording" : @"Take Screenshot";
        NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(13, YES), NSFontAttributeName,
            [NSColor whiteColor], NSForegroundColorAttributeName, nil];
        NSSize sz = [pTitle sizeWithAttributes:attrs];
        [pTitle drawAtPoint:NSMakePoint(NSMidX(primaryRect) - sz.width / 2.0,
                                        NSMidY(primaryRect) - sz.height / 2.0)
             withAttributes:attrs];
    }
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSArray *modeKeys = [NSArray arrayWithObjects:@"selection", @"window", @"screen", nil];
    for (int i = 0; i < 3; i++) {
        if (NSPointInRect(p, modeRects[i])) {
            [self send:@"mode" value:[modeKeys objectAtIndex:(NSUInteger)i]];
            return;
        }
    }
    if (NSPointInRect(p, kindRects[0])) {
        [self send:@"kind" value:@"screenshot"];
        return;
    }
    if (NSPointInRect(p, kindRects[1])) {
        [self send:@"kind" value:@"recording"];
        return;
    }
    int delays[4] = { 0, 3, 5, 10 };
    for (int i = 0; i < 4; i++) {
        if (NSPointInRect(p, delayRects[i])) {
            [self send:@"delay" value:[NSNumber numberWithInt:delays[i]]];
            return;
        }
    }
    if (NSPointInRect(p, cancelRect)) {
        [self send:@"cancel" value:@""];
        return;
    }
    if (NSPointInRect(p, primaryRect)) {
        [self send:@"start" value:@""];
        return;
    }
}

- (BOOL)handleKeyEvent:(NSEvent *)event {
    if ([[[self window] firstResponder] isKindOfClass:[LMChoiceMenu class]]) {
        return NO;
    }
    NSString *chars = [event charactersIgnoringModifiers];
    if (![chars length]) return NO;
    unichar c = [chars characterAtIndex:0];
    if (c == 27) {
        [self send:@"cancel" value:@""];
        return YES;
    }
    if (c == '\r' || c == '\n') {
        [self send:@"start" value:@""];
        return YES;
    }
    if (c == '1') { [self send:@"mode" value:@"selection"]; return YES; }
    if (c == '2') { [self send:@"mode" value:@"window"]; return YES; }
    if (c == '3') { [self send:@"mode" value:@"screen"]; return YES; }
    if (c == 's' || c == 'S') { [self send:@"kind" value:@"screenshot"]; return YES; }
    if (c == 'r' || c == 'R') { [self send:@"kind" value:@"recording"]; return YES; }
    return NO;
}

@end

@interface CaptureApp : NSObject
@end

@implementation CaptureApp
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    NSRect r = NSMakeRect(0, 0, 540, 422);
    NSWindow *window = [[CaptureWindow alloc] initWithContentRect:r
        styleMask:NSTitledWindowMask | NSClosableWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    [window setTitle:@"Screenshot & Recording"];
    CaptureView *view = [[[CaptureView alloc] initWithFrame:r] autorelease];
    [window setContentView:view];
    [window center];
    [window makeKeyAndOrderFront:nil];
}
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)app { return YES; }
@end

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    CaptureApp *delegate = [CaptureApp new];
    [NSApp setDelegate:delegate];
    [NSApp run];
    [delegate release];
    [pool drain];
    return 0;
}
