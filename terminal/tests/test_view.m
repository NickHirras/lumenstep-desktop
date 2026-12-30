// SPDX-License-Identifier: LGPL-2.1-or-later
// AppKit integration tests for LTTerminalView using ONLY its fixed public
// interface + notifications under Xvfb.
#import <AppKit/AppKit.h>
#import "../LTTerminalView.h"
#import "../LTSession.h"
#import "../../kit/LumenForm.h"

@interface LTTerminalView (SymbolTesting)
- (NSFont *)_font:(NSFont *)font forCharacter:(unichar)ch;
@end

@interface LTWheel : NSObject {
@public
    CGFloat detents;
}
@end
@implementation LTWheel
- (NSUInteger)lumenScrollSource { return 1; }
- (BOOL)lumenIsMouseWheel { return YES; }
- (BOOL)lumenIsMomentum { return NO; }
- (CGFloat)lumenDetentsY { return detents; }
- (NSUInteger)modifierFlags { return 0; }
@end

#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

static int gPassed = 0;
static int gFailed = 0;

#define LT_ASSERT(cond, msg, ...) do { \
    if (cond) { \
        gPassed++; \
    } else { \
        gFailed++; \
        fprintf(stderr, "FAIL [%s:%d]: " msg "\n", __FILE__, __LINE__, ##__VA_ARGS__); \
    } \
} while (0)

@interface ViewObserver : NSObject {
@public
    int titleNotifCount;
    int exitNotifCount;
    int elevatedNotifCount;
    id lastTitleObject;
    id lastExitObject;
    id lastElevatedObject;
    BOOL lastElevatedState;
    NSString *lastTitle;
}
- (void)onTitleChange:(NSNotification *)note;
- (void)onExit:(NSNotification *)note;
- (void)onElevatedChange:(NSNotification *)note;
@end

@implementation ViewObserver
- (void)dealloc {
    [lastTitle release];
    [super dealloc];
}
- (void)onTitleChange:(NSNotification *)note {
    titleNotifCount++;
    lastTitleObject = [note object];
    [lastTitle release];
    lastTitle = [[(LTTerminalView *)[note object] terminalTitle] copy];
}
- (void)onExit:(NSNotification *)note {
    exitNotifCount++;
    lastExitObject = [note object];
}
- (void)onElevatedChange:(NSNotification *)note {
    elevatedNotifCount++;
    lastElevatedObject = [note object];
    lastElevatedState = [(LTTerminalView *)[note object] isElevated];
}
@end

static void pumpRunLoopMs(int ms) {
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:(ms / 1000.0)];
    while ([until timeIntervalSinceNow] > 0) {
        NSAutoreleasePool *p = [[NSAutoreleasePool alloc] init];
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
                                 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.015]];
        [p release];
    }
}

static void sendSyntheticKey(LTTerminalView *view, NSWindow *win,
                             NSString *chars, NSString *unmod,
                             NSEventModifierFlags mods) {
    NSEvent *ev = [NSEvent keyEventWithType:NSKeyDown
                                   location:NSZeroPoint
                              modifierFlags:mods
                                  timestamp:0
                               windowNumber:[win windowNumber]
                                    context:nil
                                 characters:chars
                charactersIgnoringModifiers:unmod
                                  isARepeat:NO
                                    keyCode:0];
    [view keyDown:ev];
}

static void sendSyntheticText(LTTerminalView *view, NSWindow *win, NSString *text) {
    NSUInteger i;
    for (i = 0; i < [text length]; i++) {
        NSString *ch = [text substringWithRange:NSMakeRange(i, 1)];
        sendSyntheticKey(view, win, ch, ch, 0);
    }
}

static BOOL waitForTitle(LTTerminalView *view, NSString *expected, int timeoutMs) {
    int waited = 0;
    while (waited < timeoutMs) {
        if ([[view terminalTitle] isEqualToString:expected]) {
            return YES;
        }
        pumpRunLoopMs(30);
        waited += 30;
    }
    return [[view terminalTitle] isEqualToString:expected];
}

static void checkTouchSelection(LTTerminalView *view) {
    LTSession *session = [view valueForKey:@"session"];
    const char grid[] = "\033[2J\033[Htouch 界é word\r\nsecond line";
    [session feedOutputBytes:grid length:sizeof(grid) - 1];
    [view setScrollbackOffset:0];
    NSUInteger base = [session scrollbackCount] * [session cols];
    NSRect start = [view lumenTouchTextCaret:base];
    CGFloat width = NSMinX([view lumenTouchTextCaret:base + 1]) - NSMinX(start);
    NSPoint word = NSMakePoint(NSMinX(start) + 1.25 * width, NSMidY(start));
    LT_ASSERT([view lumenTextInputPurpose] == 13 && [view lumenTouchTextEnabled],
              "Terminal exposes touch selection and the terminal OSK layout");
    LT_ASSERT(NSHeight(start) > 0 && [view lumenTouchTextIndex:word] == base + 1,
              "Touch caret geometry and hit testing agree");
    [view lumenTouchTextTap:word count:2];
    LT_ASSERT(NSEqualRanges([view lumenTouchTextRange], NSMakeRange(base, 5)) &&
              [[view accessibilitySelectedText] isEqual:@"touch"], "Double tap selects the local word");

    [view lumenTouchTextSelect:NSMakeRange(base + 7, 2)];
    LT_ASSERT(NSEqualRanges([view lumenTouchTextRange], NSMakeRange(base + 6, 3)) &&
              [[view accessibilitySelectedText] isEqual:@"界é"], "Touch range keeps whole wide and combining glyphs");
    NSUInteger offset = 0;
    NSString *sample = [view lumenTouchTextSample:base + 9 caret:&offset];
    LT_ASSERT([sample hasPrefix:@"ouch 界é word"] && offset == [@"ouch 界é" length],
              "The lens sample uses a UTF-16 caret within one line");
    [view copy:nil];
    LT_ASSERT([[[NSPasteboard generalPasteboard] stringForType:NSStringPboardType] isEqual:@"界é"],
              "Copy uses the touch selection");

    [view lumenTouchTextTap:word count:3];
    NSRange line = [view lumenTouchTextRange];
    LT_ASSERT(NSEqualRanges(line, NSMakeRange(base, [session cols])) &&
              NSMinY([view lumenTouchTextCaret:NSMaxRange(line)]) == NSMinY(start),
              "Triple tap keeps the trailing handle on the selected line");
    [view selectAll:nil];
    LT_ASSERT([[view accessibilitySelectedText] containsString:@"second line"],
              "Select All includes multiple rows");
    [view lumenTouchTextScroll:-1];
    LT_ASSERT([view scrollbackOffset] == 1, "Handle autoscroll exposes older rows");
    [view lumenTouchTextScroll:1];
    LT_ASSERT([view scrollbackOffset] == 0, "Handle autoscroll returns to the live row");
    [view lumenTouchTextTap:word count:1];
    LT_ASSERT([view lumenTouchTextRange].location == NSNotFound, "Single tap clears the selection");
    [view lumenTouchTextTap:NSMakePoint(NSMinX(start) + 20 * width, NSMidY(start)) count:2];
    LT_ASSERT([view lumenTouchTextRange].location == NSNotFound, "Holding blank space leaves only Paste");

    // This shell owns the test's disposable PTY.
    sendSyntheticText(view, [view window],
        @"stty -echo; printf '\\033]0;TouchHidden\\007'; sleep 2; stty echo; printf '\\033]0;TouchReady\\007'\r");
    LT_ASSERT(waitForTitle(view, @"TouchHidden", 5000), "Started the echo-off fixture");
    offset = 42;
    LT_ASSERT(![view lumenTouchTextEnabled] &&
              [view lumenTouchTextRange].location == NSNotFound &&
              [view lumenTouchTextIndex:word] == NSNotFound &&
              ![view lumenTouchTextSample:base caret:&offset] && offset == 0,
              "Password entry exposes no range, hit index, or lens sample");
    LT_ASSERT(waitForTitle(view, @"TouchReady", 5000) && [view lumenTouchTextEnabled],
              "Touch selection returns after echo is restored");
}

// Check actual ink across row and column boundaries, not just font coverage.
static void checkBoxRules(LTTerminalView *view) {
    LTSession *session = [view valueForKey:@"session"];
    const char grid[] = "\033[97;40m┌───┐\r\n│   │\r\n├───┤\r\n│   │\r\n└───┘";
    [session feedOutputBytes:grid length:sizeof(grid) - 1];
    [view display];
    [view lockFocus];
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithFocusedViewRect:[view bounds]];
    [view unlockFocus];
    int w = [[view valueForKey:@"cellWidth"] intValue], h = [[view valueForKey:@"cellHeight"] intValue];
    int x = [[view valueForKey:@"padX"] intValue] + (w - 1) / 2;
    int y = [[view valueForKey:@"padY"] intValue] + (h - 1) / 2;
    BOOL vertical = YES, horizontal = YES;
    for (int i = 0; i <= 4*h; i++)
        vertical &= [[[rep colorAtX:x y:y+i] colorUsingColorSpaceName:NSCalibratedRGBColorSpace] redComponent] > .5;
    for (int i = 0; i <= 4*w; i++)
        horizontal &= [[[rep colorAtX:x+i y:y+2*h] colorUsingColorSpaceName:NSCalibratedRGBColorSpace] redComponent] > .5;
    LT_ASSERT(vertical && horizontal, "Continuous grid at %dx%d, vertical=%d horizontal=%d", w, h, vertical, horizontal);
    [rep release];
    const char reset[] = "\033[0m\033[2J\033[H";
    [session feedOutputBytes:reset length:sizeof(reset) - 1];
}

// Every pixel of a cell among its like: a block fills its part to the edge and nothing beyond.
static void checkBlocks(LTTerminalView *view) {
    static const struct { const char *text; int parts[2][4]; double ink; } blocks[] = {
        {"█", {{0, 0, 8, 8}}, 1}, {"▀", {{0, 0, 8, 4}}, 1}, {"▄", {{0, 4, 8, 8}}, 1}, {"▁", {{0, 7, 8, 8}}, 1},
        {"▆", {{0, 2, 8, 8}}, 1}, {"▌", {{0, 0, 4, 8}}, 1}, {"▐", {{4, 0, 8, 8}}, 1}, {"▎", {{0, 0, 2, 8}}, 1},
        {"▉", {{0, 0, 7, 8}}, 1}, {"▔", {{0, 0, 8, 1}}, 1}, {"▕", {{7, 0, 8, 8}}, 1}, {"▖", {{0, 4, 4, 8}}, 1},
        {"▝", {{4, 0, 8, 4}}, 1}, {"▚", {{0, 0, 4, 4}, {4, 4, 8, 8}}, 1}, {"▞", {{4, 0, 8, 4}, {0, 4, 4, 8}}, 1},
        {"▙", {{0, 0, 4, 8}, {4, 4, 8, 8}}, 1}, {"▟", {{4, 0, 8, 8}, {0, 4, 4, 8}}, 1},
        {"░", {{0, 0, 8, 8}}, .25}, {"▒", {{0, 0, 8, 8}}, .5}, {"▓", {{0, 0, 8, 8}}, .75}};
    LTSession *session = [view valueForKey:@"session"];
    int w = [[view valueForKey:@"cellWidth"] intValue], h = [[view valueForKey:@"cellHeight"] intValue];
    int padX = [[view valueForKey:@"padX"] intValue], padY = [[view valueForKey:@"padY"] intValue];
    const char hide[] = "\033[?25l\033[38;2;255;255;255;48;2;0;0;0m";
    [session feedOutputBytes:hide length:sizeof(hide) - 1];
    for (size_t n = 0; n < sizeof(blocks) / sizeof(*blocks); n++) {
        NSString *row = [@"" stringByPaddingToLength:3 withString:[NSString stringWithUTF8String:blocks[n].text] startingAtIndex:0];
        const char *grid = [[NSString stringWithFormat:@"\033[H%@\r\n%@\r\n%@", row, row, row] UTF8String];
        [session feedOutputBytes:grid length:strlen(grid)];
        [view display];
        [view lockFocus];
        NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithFocusedViewRect:NSMakeRect(0, 0, padX + 3*w, padY + 3*h)];
        [view unlockFocus];
        int wrong = 0;
        for (int y = 0; y < h; y++) for (int x = 0; x < w; x++) {
            double want = 0;
            for (int i = 0; i < 2; i++) {
                const int *p = blocks[n].parts[i];
                if (x >= round(w*p[0]/8.) && x < round(w*p[2]/8.) && y >= round(h*p[1]/8.) && y < round(h*p[3]/8.)) want = blocks[n].ink;
            }
            double got = [[[rep colorAtX:padX+w+x y:padY+h+y] colorUsingColorSpaceName:NSCalibratedRGBColorSpace] redComponent];
            wrong += fabs(got - want) > .02;
        }
        LT_ASSERT(!wrong, "%s has %d wrong pixels in a cell of %dx%d", blocks[n].text, wrong, w, h);
        [rep release];
    }
    const char reset[] = "\033[?25h\033[0m\033[2J\033[H";
    [session feedOutputBytes:reset length:sizeof(reset) - 1];
}

int main(void) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    // The shell's own prompt must not set the title these tests read. Ubuntu's does, for any account with its .bashrc.
    char home[] = "/tmp/lumen-terminal-XXXXXX";
    if (!mkdtemp(home)) return 1;
    setenv("HOME", home, 1);
    setenv("SHELL", "/bin/bash", 1);
    [NSApplication sharedApplication];

    NSRect winFrame = NSMakeRect(40, 40, 760, 480);
    NSWindow *win = [[NSWindow alloc]
        initWithContentRect:winFrame
                  styleMask:(NSTitledWindowMask | NSResizableWindowMask | NSClosableWindowMask)
                    backing:NSBackingStoreBuffered
                      defer:NO];
    [win setReleasedWhenClosed:NO];

    LTTerminalView *view = [[LTTerminalView alloc] initWithFrame:NSMakeRect(0, 0, 760, 480)];
    if (getenv("LUMEN_TEST_NERD_FONT") || [[NSFileManager defaultManager] fileExistsAtPath:@"/usr/share/fonts/truetype/lumenstep-terminal/GeistMonoNerdFontMono-Regular.otf"]) {
        NSDictionary *faces = [NSDictionary dictionaryWithObjectsAndKeys:
            @"GeistMonoNFM", @"regularFont", @"GeistMonoNFM-Bold", @"boldFont",
            @"GeistMonoNFM-Italic", @"italicFont", @"GeistMonoNFM-BoldItalic", @"boldItalicFont", nil];
        // NSFont widthOfString: reports ink bounds on Cairo, not the cell advance.
        NSDictionary *regular = [NSDictionary dictionaryWithObject:[view valueForKey:@"regularFont"] forKey:NSFontAttributeName];
        CGFloat advance = [@"M" sizeWithAttributes:regular].width;
        for (NSString *key in faces) {
            NSFont *face = [view valueForKey:key];
            LT_ASSERT([[face fontName] isEqual:[faces objectForKey:key]],
                      "Unexpected font %s", [[face fontName] UTF8String]);
            NSFont *meter = [view _font:face forCharacter:0x25a0];
            LT_ASSERT([[meter coveredCharacterSet] characterIsMember:0x25a0],
                      "Missing btop CPU meter square in %s", [[meter fontName] UTF8String]);
            LT_ASSERT([view _font:face forCharacter:0x2588] == face, "Keep native block glyphs");
            // Powerline separators, Git and file icons, braille spinners, bars and borders.
            NSDictionary *attrs = [NSDictionary dictionaryWithObject:face forKey:NSFontAttributeName];
            NSString *cells = @"Mi\ue0b0\ue0b2\ue725\uf07b\ue5ff\uea60\u280f\u28ff\u2588\u2581\u2500\u2502\u256d";
            for (NSUInteger i = 0; i < [cells length]; i++) {
                unichar cp = [cells characterAtIndex:i];
                LT_ASSERT([[face coveredCharacterSet] characterIsMember:cp],
                          "Missing U+%04x in %s", cp, [[face fontName] UTF8String]);
                CGFloat width = [[cells substringWithRange:NSMakeRange(i, 1)] sizeWithAttributes:attrs].width;
                LT_ASSERT(width == advance, "U+%04x in %s spans %.2f instead of %.2f", cp,
                          [[face fontName] UTF8String], width, advance);
            }
        }
    }
    [[win contentView] addSubview:view];
    [win makeFirstResponder:view];
    [win makeKeyAndOrderFront:nil];

    CGFloat originalSize = [[view valueForKey:@"regularFont"] pointSize];
    checkBoxRules(view);
    checkBlocks(view);
    [view setFontSize:18];
    checkBoxRules(view);
    checkBlocks(view);
    [view setFontSize:originalSize];
    ViewObserver *obs = [[ViewObserver alloc] init];
    [[NSNotificationCenter defaultCenter] addObserver:obs
                                             selector:@selector(onTitleChange:)
                                                 name:LTTerminalTitleDidChange
                                               object:view];
    [[NSNotificationCenter defaultCenter] addObserver:obs
                                             selector:@selector(onExit:)
                                                 name:LTTerminalDidExit
                                               object:view];
    [[NSNotificationCenter defaultCenter] addObserver:obs
                                             selector:@selector(onElevatedChange:)
                                                 name:LTTerminalElevatedDidChange
                                               object:view];

    // 1. Verify initial state before startShell
    LT_ASSERT([[view terminalTitle] isEqualToString:@"Terminal"],
              "Expected initial title 'Terminal', got '%s'", [[view terminalTitle] UTF8String]);
    LT_ASSERT(![view hasExited], "Expected hasExited=NO before startShell");
    LT_ASSERT(![view isElevated], "Expected isElevated=NO before startShell");

    // 2. Start real interactive shell
    [view startShell];
    pumpRunLoopMs(350);
    // Under Wayland the window stays key when a person goes to another app. Only the theme says that the keyboard left.
    [win makeFirstResponder:view];
    [[view valueForKey:@"session"] feedOutputBytes:"\033[?12h" length:6];
    [[NSNotificationCenter defaultCenter] postNotificationName:NSWindowDidBecomeKeyNotification object:win];
    LT_ASSERT([view valueForKey:@"blinkTimer"] != nil, "The cursor blinks where the keyboard is");
    [[NSNotificationCenter defaultCenter] postNotificationName:@"LumenKeyboardFocus" object:[NSNumber numberWithInt:0]];
    LT_ASSERT([view valueForKey:@"blinkTimer"] == nil && ![[view valueForKey:@"windowKey"] boolValue],
              "The cursor rests when the keyboard is in another app");
    [[NSNotificationCenter defaultCenter] postNotificationName:@"LumenKeyboardFocus"
                                                        object:[NSNumber numberWithInteger:[win windowNumber]]];
    LT_ASSERT([view valueForKey:@"blinkTimer"] != nil, "The cursor blinks again when the keyboard is back");
    LT_ASSERT([view isElevated] == (geteuid() == 0),
              "Expected isElevated=%d matching euid=%u", (geteuid() == 0), (unsigned)geteuid());

    // 3. Trigger OSC title change + ANSI color + Unicode via keyboard events
    sendSyntheticText(view, win,
        @"printf '\\033]0;LumenTerm-Live\\007\\033[1;36mHELLO_VIEW_42\\033[0m caf\\303\\251 \\342\\224\\214\\342\\224\\200\\342\\224\\220\\n'\r");
    LT_ASSERT(waitForTitle(view, @"LumenTerm-Live", 4000),
              "Expected terminalTitle 'LumenTerm-Live', got '%s'",
              [[view terminalTitle] UTF8String]);
    LT_ASSERT(obs->titleNotifCount >= 1 && obs->lastTitleObject == view,
              "Expected LTTerminalTitleDidChange notification with object==view");

    // 4. Test Ctrl+C via NSEvent interrupts sleep promptly
    sendSyntheticText(view, win, @"sleep 25\r");
    pumpRunLoopMs(200);
    sendSyntheticKey(view, win, @"\x03", @"c", NSControlKeyMask);
    pumpRunLoopMs(200);
    sendSyntheticText(view, win, @"printf '\\033]0;AfterCtrlC\\007'\r");
    LT_ASSERT(waitForTitle(view, @"AfterCtrlC", 4000),
              "Expected Ctrl+C NSEvent to interrupt sleep and allow next command, got '%s'",
              [[view terminalTitle] UTF8String]);

    // 5. Test font size change & window resize + pixel render verification
    [view setFontSize:15.0];
    [win setContentSize:NSMakeSize(840, 520)];
    [view setFrame:NSMakeRect(0, 0, 840, 520)];
    [view display];
    pumpRunLoopMs(150);

    [view lockFocus];
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithFocusedViewRect:[view bounds]];
    [view unlockFocus];
    LT_ASSERT(rep != nil && [rep pixelsWide] > 100 && [rep pixelsHigh] > 100,
              "Expected rendered bitmap capture from LTTerminalView");
    if (rep) {
        // Corner pixel should match modern dark canvas (#17191E)
        NSColor *bg = [rep colorAtX:2 y:2];
        CGFloat rr = 0, gg = 0, bb = 0, aa = 0;
        [[bg colorUsingColorSpaceName:NSCalibratedRGBColorSpace]
            getRed:&rr green:&gg blue:&bb alpha:&aa];
        LT_ASSERT(rr < 0.16 && gg < 0.16 && bb < 0.18,
                  "Expected dark modern background at corner, got (%.2f,%.2f,%.2f)", rr, gg, bb);
        // Ensure non-background foreground/colored pixels were actually rendered
        int nonBgCount = 0;
        NSInteger px, py;
        NSInteger w = [rep pixelsWide];
        NSInteger h = [rep pixelsHigh];
        for (py = 8; py < h - 8 && nonBgCount < 50; py += 2) {
            for (px = 8; px < w - 8 && nonBgCount < 50; px += 2) {
                NSColor *c = [[rep colorAtX:px y:py] colorUsingColorSpaceName:NSCalibratedRGBColorSpace];
                CGFloat cr = 0, cg = 0, cb = 0, ca = 0;
                [c getRed:&cr green:&cg blue:&cb alpha:&ca];
                if (cr > 0.25 || cg > 0.25 || cb > 0.25) {
                    nonBgCount++;
                }
            }
        }
        LT_ASSERT(nonBgCount >= 20, "Expected rendered terminal glyphs on dark canvas (found %d pixels)", nonBgCount);
        [rep release];
    }

    // 6. Emit scrollback lines + search + clear search + selection & copy:
    sendSyntheticText(view, win,
        @"for i in $(seq 1 40); do echo \"SCROLL_ROW_$i\"; done; echo COPY_TARGET_XYZ\r");
    pumpRunLoopMs(550);

    LTWheel *wheel = [LTWheel new];
    wheel->detents = 0.25;
    for (int i = 0; i < 4; i++) [view scrollWheel:(id)wheel];
    NSInteger rows = [[view valueForKey:@"scrollOffset"] integerValue];
    CGFloat line = [[view valueForKey:@"cellHeight"] doubleValue];
    LT_ASSERT(rows == (NSInteger)(LMScrollWheelStep/line), "Four quarter-detents move one notch");
    [view findText:@"SCROLL_ROW_5" backwards:YES];
    [view findText:@"" backwards:NO];
    LT_ASSERT([[view valueForKey:@"scrollOffset"] integerValue] == rows, "Clear Find restores scroll position");
    wheel->detents = -1;
    [view scrollWheel:(id)wheel];
    [wheel release];
    LT_ASSERT([[view valueForKey:@"scrollOffset"] integerValue] == 0, "Reversal consumes exact remainder");
    [view display];
    [view findText:@"COPY_TARGET_XYZ" backwards:NO];
    [view display];
    [view findText:@"" backwards:NO];
    [view display];

    // Simulate mouse drag selection across visible screen and verify copy:
    NSPoint p1 = [view convertPoint:NSMakePoint(14, 14) toView:nil];
    NSPoint p2 = [view convertPoint:NSMakePoint(500, 505) toView:nil];
    NSEvent *md = [NSEvent mouseEventWithType:NSLeftMouseDown
                                     location:p1
                                modifierFlags:0
                                    timestamp:0
                                 windowNumber:[win windowNumber]
                                      context:nil
                                  eventNumber:1
                                   clickCount:1
                                     pressure:1.0];
    NSEvent *mg = [NSEvent mouseEventWithType:NSLeftMouseDragged
                                     location:p2
                                modifierFlags:0
                                    timestamp:0
                                 windowNumber:[win windowNumber]
                                      context:nil
                                  eventNumber:2
                                   clickCount:1
                                     pressure:1.0];
    NSEvent *mu = [NSEvent mouseEventWithType:NSLeftMouseUp
                                     location:p2
                                modifierFlags:0
                                    timestamp:0
                                 windowNumber:[win windowNumber]
                                      context:nil
                                  eventNumber:3
                                   clickCount:1
                                     pressure:1.0];
    [view mouseDown:md];
    [view mouseDragged:mg];
    [view mouseUp:mu];
    [view display];

    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    [pb declareTypes:[NSArray arrayWithObject:NSStringPboardType] owner:nil];
    [pb setString:@"OLD_CLIPBOARD" forType:NSStringPboardType];
    [view copy:nil];
    NSString *copied = [pb stringForType:NSStringPboardType];
    LT_ASSERT(copied && [copied rangeOfString:@"COPY_TARGET_XYZ"].location != NSNotFound,
              "Expected copy: to include 'COPY_TARGET_XYZ', got '%s'",
              copied ? [copied UTF8String] : "(nil)");

    // Copy keeps the mouse selection and briefly flashes it.
    LT_ASSERT([[view valueForKey:@"copyFlash"] doubleValue] > 0.9, "Copy flashes the selection");
    [view display];
    pumpRunLoopMs(400);
    LT_ASSERT([[view valueForKey:@"copyFlash"] doubleValue] == 0.0, "Copy flash ends");
    LT_ASSERT([[view valueForKey:@"hasSelection"] boolValue], "Copy keeps the selection");

    // Shift+click and Shift+Left share the original drag anchor.
    CGFloat width = [[view valueForKey:@"cellWidth"] doubleValue];
    CGFloat inset = [[view valueForKey:@"padX"] doubleValue];
    NSPoint dragPoint = [view convertPoint:NSMakePoint(inset + 5.5 * width, 14) toView:nil];
    [view mouseDown:md];
    [view mouseDragged:[NSEvent mouseEventWithType:NSLeftMouseDragged location:dragPoint
        modifierFlags:0 timestamp:0 windowNumber:[win windowNumber]
        context:nil eventNumber:3 clickCount:1 pressure:1.0]];
    [view mouseUp:mu];
    NSString *stepLeft = [NSString stringWithFormat:@"%C", (unichar)NSLeftArrowFunctionKey];
    for (int col = 8; col >= 2; col -= 6) {
        NSPoint pt = [view convertPoint:NSMakePoint(inset + (col + 0.5) * width, 14) toView:nil];
        NSEvent *adjust = [NSEvent mouseEventWithType:NSLeftMouseDown location:pt
            modifierFlags:NSShiftKeyMask timestamp:0 windowNumber:[win windowNumber]
            context:nil eventNumber:4 clickCount:1 pressure:1.0];
        [view mouseDown:adjust];
        [view mouseUp:mu];
        sendSyntheticKey(view, win, stepLeft, stepLeft, NSShiftKeyMask);
        [view copy:nil];
        NSRange expected = NSMakeRange(0, col);
        LT_ASSERT([copied length] >= NSMaxRange(expected) &&
                  [[pb stringForType:NSStringPboardType] isEqual:[copied substringWithRange:expected]],
                  "Shift+Left adjusts the edge last moved by Shift+Click at %d", col);
    }

    for (int i=0; i<2; i++) sendSyntheticKey(view,win,stepLeft,stepLeft,NSShiftKeyMask);
    LT_ASSERT(![[view valueForKey:@"hasSelection"] boolValue], "Endpoints meet without forwarding a key");
    NSString *stepRight = [NSString stringWithFormat:@"%C",(unichar)NSRightArrowFunctionKey];
    sendSyntheticKey(view,win,stepRight,stepRight,NSShiftKeyMask);
    LT_ASSERT([[view accessibilitySelectedText] isEqual:[copied substringToIndex:1]], "Anchor survives collapse");
    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"LumenReducedMotion"];
    [view copy:nil];
    LT_ASSERT([[view valueForKey:@"copyCheck"] boolValue] && ![[view valueForKey:@"copyFlash"] boolValue],
        "Reduced motion uses a check instead of a pulse");
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"LumenReducedMotion"];

    sendSyntheticKey(view, win, stepRight, stepRight, NSShiftKeyMask|NSControlKeyMask);
    LT_ASSERT([[view accessibilitySelectedText] length] > 1, "Ctrl+Shift+Right moves by word");
    NSString *beforeZoom = [view accessibilitySelectedText];
    [view setFontSize:14];
    LT_ASSERT([[view accessibilitySelectedText] isEqual:beforeZoom], "Selection survives zoom");
    [view setFontSize:13];

    // Scrolling keeps it. Escape, typing and pasting dismiss it.
    NSString *pageUp = [NSString stringWithFormat:@"%C", (unichar)NSPageUpFunctionKey];
    NSString *end = [NSString stringWithFormat:@"%C", (unichar)NSEndFunctionKey];
    sendSyntheticKey(view, win, pageUp, pageUp, NSShiftKeyMask);
    sendSyntheticKey(view, win, end, end, NSShiftKeyMask);
    LT_ASSERT([[view valueForKey:@"hasSelection"] boolValue], "Scrolling keeps the selection");
    for (int way = 0; way < 3; way++) {
        [view mouseDown:md];
        [view mouseDragged:mg];
        [view mouseUp:mu];
        LT_ASSERT([[view valueForKey:@"hasSelection"] boolValue], "Mouse selection %d", way);
        [pb setString:@"x" forType:NSStringPboardType];
        if (way == 0) sendSyntheticKey(view, win, @"\033", @"\033", 0);
        else if (way == 1) sendSyntheticText(view, win, @"x");
        else [view paste:nil];
        LT_ASSERT(![[view valueForKey:@"hasSelection"] boolValue], "Mouse selection dismissed %d", way);
    }
    sendSyntheticKey(view, win, @"\x15", @"u", NSControlKeyMask);
    sendSyntheticText(view, win, @"printf '\\033]0;SelectionKeysOK\\007'\r");
    LT_ASSERT(waitForTitle(view, @"SelectionKeysOK", 2000), "Shell input works after dismissal");

    // With no selection, primary-screen apps receive Shift+Arrow directly.
    NSString *left = [NSString stringWithFormat:@"%C", (unichar)NSLeftArrowFunctionKey];
    NSString *right = [NSString stringWithFormat:@"%C", (unichar)NSRightArrowFunctionKey];
    NSString *up = [NSString stringWithFormat:@"%C", (unichar)NSUpArrowFunctionKey];
    NSString *down = [NSString stringWithFormat:@"%C", (unichar)NSDownArrowFunctionKey];
    sendSyntheticText(view, win,
        @"printf '\\033]0;PrimaryReady\\007'; read -rs -t 3 -n 6 key; "
         "if [ \"$key\" = \"$(printf '\\033[1;2A')\" ]; then "
         "printf '\\033]0;PrimaryPassed\\007'; fi\r");
    LT_ASSERT(waitForTitle(view, @"PrimaryReady", 2000), "Ready for primary Shift+Up");
    sendSyntheticKey(view, win, up, up, NSShiftKeyMask);
    LT_ASSERT(waitForTitle(view, @"PrimaryPassed", 4000), "Primary screen receives Shift+Up with no selection");

    // Once a mouse selection exists, Shift+Arrow adjusts it across columns and rows.
    [view mouseDown:md];
    [view mouseDragged:mg];
    [view mouseUp:mu];
    sendSyntheticKey(view, win, down, down, NSShiftKeyMask);
    [view copy:nil];
    LT_ASSERT([[pb stringForType:NSStringPboardType] containsString:@"\n"], "Shift+Down crosses rows on active selection");
    sendSyntheticKey(view, win, up, up, NSShiftKeyMask);
    sendSyntheticKey(view, win, right, right, NSShiftKeyMask);
    sendSyntheticKey(view, win, left, left, NSShiftKeyMask);
    sendSyntheticKey(view, win, @"\033", @"\033", 0);
    [pb setString:@"cleared" forType:NSStringPboardType];
    [view copy:nil];
    LT_ASSERT([[pb stringForType:NSStringPboardType] isEqual:@"cleared"], "Escape clears selection");

    // Alternate-screen applications must still receive the modified key.
    sendSyntheticText(view, win,
        @"printf '\\033[?1049h\\033]0;AltReady\\007'; read -rs -t 3 -n 6 key; "
         "printf '\\033[?1049l'; if [ \"$key\" = \"$(printf '\\033[1;2D')\" ]; then "
         "printf '\\033]0;AltPassed\\007'; fi\r");
    LT_ASSERT(waitForTitle(view, @"AltReady", 2000), "Entered alternate screen");
    sendSyntheticKey(view,win,left,left,NSShiftKeyMask);
    LT_ASSERT(waitForTitle(view, @"AltPassed", 4000), "Alternate screen receives Shift+Left");

    // 7. Test paste: (bash readline bracketed paste inserts command; Enter executes it)
    [pb declareTypes:[NSArray arrayWithObject:NSStringPboardType] owner:nil];
    [pb setString:@"printf '\\033]0;PastedTitleOK\\007'" forType:NSStringPboardType];
    [view paste:nil];
    pumpRunLoopMs(120);
    sendSyntheticText(view, win, @"\r");
    LT_ASSERT(waitForTitle(view, @"PastedTitleOK", 4000),
              "Expected paste: + Enter to update title to 'PastedTitleOK', got '%s'",
              [[view terminalTitle] UTF8String]);

    // 7b. Test Wayland-mapped Control keys (NSCommandKeyMask) for Ctrl+C, Ctrl+X, Ctrl+V
    sendSyntheticText(view, win, @"sleep 25\r");
    pumpRunLoopMs(200);
    sendSyntheticKey(view, win, @"c", @"c", NSCommandKeyMask);
    pumpRunLoopMs(200);
    sendSyntheticText(view, win, @"printf '\\033]0;WaylandCtrlCOK\\007'\r");
    LT_ASSERT(waitForTitle(view, @"WaylandCtrlCOK", 4000),
              "Expected Wayland NSCommandKeyMask Ctrl+C to interrupt sleep, got '%s'",
              [[view terminalTitle] UTF8String]);

    sendSyntheticText(view, win,
        @"stty raw -echo; b=$(dd bs=1 count=1 2>/dev/null | od -An -tx1 | tr -d ' \\n'); "
         "stty sane; printf \"\\033]0;CtrlX_${b}\\007\"\r");
    pumpRunLoopMs(200);
    sendSyntheticKey(view, win, @"x", @"x", NSCommandKeyMask);
    LT_ASSERT(waitForTitle(view, @"CtrlX_18", 4000),
              "Expected Wayland NSCommandKeyMask Ctrl+X to send 0x18 (^X), got '%s'",
              [[view terminalTitle] UTF8String]);
    pumpRunLoopMs(150);

    [pb declareTypes:[NSArray arrayWithObject:NSStringPboardType] owner:nil];
    [pb setString:@"SHOULD_NOT_PASTE" forType:NSStringPboardType];
    sendSyntheticText(view, win,
        @"stty raw -echo; b=$(dd bs=1 count=1 2>/dev/null | od -An -tx1 | tr -d ' \\n'); "
         "stty sane; printf \"\\033]0;CtrlV_${b}\\007\"\r");
    pumpRunLoopMs(200);
    sendSyntheticKey(view, win, @"v", @"v", NSCommandKeyMask);
    LT_ASSERT(waitForTitle(view, @"CtrlV_16", 4000),
              "Expected Wayland NSCommandKeyMask Ctrl+V to send 0x16 instead of pasting, got '%s'",
              [[view terminalTitle] UTF8String]);
    pumpRunLoopMs(150);

    // 7c. Test Shift+Insert paste
    [pb declareTypes:[NSArray arrayWithObject:NSStringPboardType] owner:nil];
    [pb setString:@"printf '\\033]0;ShiftInsOK\\007'" forType:NSStringPboardType];
    NSString *ins = [NSString stringWithFormat:@"%C", (unichar)NSInsertFunctionKey];
    sendSyntheticKey(view, win, ins, ins, NSShiftKeyMask | NSFunctionKeyMask);
    pumpRunLoopMs(120);
    sendSyntheticText(view, win, @"\r");
    LT_ASSERT(waitForTitle(view, @"ShiftInsOK", 4000),
              "Expected Shift+Insert + Enter to update title to 'ShiftInsOK', got '%s'",
              [[view terminalTitle] UTF8String]);

    // An image reaches a running program as one Ctrl+V. An idle shell gets an
    // explanation instead, because Ctrl+V would change its next key.
    [pb declareTypes:[NSArray arrayWithObject:@"image/png"] owner:nil];
    [pb setData:[@"png" dataUsingEncoding:NSUTF8StringEncoding] forType:@"image/png"];
    sendSyntheticText(view, win,
        @"python3 -c 'import os,select,tty; tty.setraw(0); print(\"\\033]0;ImageReady\\007\",end=\"\",flush=True); "
         "select.select([0],[],[],4); print(\"\\033]0;Image_\"+os.read(0,64).hex()+\"\\007\",end=\"\",flush=True)'; stty sane\r");
    LT_ASSERT(waitForTitle(view, @"ImageReady", 4000), "Image reader started");
    [view paste:nil];
    LT_ASSERT(waitForTitle(view, @"Image_16", 4000) && ![LMReview activeIn:win],
              "Expected an image paste to send only Ctrl+V, got '%s'", [[view terminalTitle] UTF8String]);
    pumpRunLoopMs(300);
    [view paste:nil];
    LT_ASSERT([LMReview activeIn:win] != nil, "An image paste at a shell prompt explains itself");
    [[LMReview activeIn:win] cancel:nil];
    sendSyntheticText(view, win, @"printf '\\033]0;PromptIntact\\007'\r");
    LT_ASSERT(waitForTitle(view, @"PromptIntact", 4000), "An image paste leaves the shell prompt untouched");

    // Text wins when a source offers both.
    [pb declareTypes:[NSArray arrayWithObjects:@"image/png", NSStringPboardType, nil] owner:nil];
    [pb setString:@"printf '\\033]0;TextWins\\007'" forType:NSStringPboardType];
    [view paste:nil];
    pumpRunLoopMs(120);
    sendSyntheticText(view, win, @"\r");
    LT_ASSERT(waitForTitle(view, @"TextWins", 4000), "Text is preferred over an image");

    // 7d. Test right-click in-window context menu -> Paste
    [pb declareTypes:[NSArray arrayWithObject:NSStringPboardType] owner:nil];
    [pb setString:@"printf '\\033]0;ContextPasteOK\\007'" forType:NSStringPboardType];
    NSPoint menuWinPt = [view convertPoint:NSMakePoint(120, 120) toView:nil];
    NSPoint pasteWinPt = [view convertPoint:NSMakePoint(160, 166) toView:nil];
    NSEvent *rmd = [NSEvent mouseEventWithType:NSRightMouseDown
                                      location:menuWinPt
                                 modifierFlags:0
                                     timestamp:0
                                  windowNumber:[win windowNumber]
                                       context:nil
                                   eventNumber:10
                                    clickCount:1
                                      pressure:1.0];
    [win sendEvent:rmd];
    LT_ASSERT([[[win contentView] subviews] count] == 2,
              "Expected context menu overlay subview on right-click (count=%lu)",
              (unsigned long)[[[win contentView] subviews] count]);
    [win display];
    NSEvent *lmd = [NSEvent mouseEventWithType:NSLeftMouseDown
                                      location:pasteWinPt
                                 modifierFlags:0
                                     timestamp:0
                                  windowNumber:[win windowNumber]
                                       context:nil
                                   eventNumber:11
                                    clickCount:1
                                      pressure:1.0];
    [win sendEvent:lmd];
    LT_ASSERT([[[win contentView] subviews] count] == 1,
              "Expected context menu overlay to dismiss after clicking Paste (count=%lu)",
              (unsigned long)[[[win contentView] subviews] count]);
    pumpRunLoopMs(120);
    sendSyntheticText(view, win, @"\r");
    LT_ASSERT(waitForTitle(view, @"ContextPasteOK", 4000),
              "Expected right-click Paste + Enter to update title to 'ContextPasteOK', got '%s'",
              [[view terminalTitle] UTF8String]);

    [pb declareTypes:[NSArray arrayWithObject:NSStringPboardType] owner:nil];
    // Default (LTConfirmMultilinePaste == NO): tabs and newlines paste directly
    // into bash's bracketed-paste buffer without an LMReview modal; pressing
    // Enter executes the buffered multiline command.
    [pb setString:@":\tfirst\nprintf '\\033]0;DirectMultiOK\\007'\n" forType:NSStringPboardType];
    [view paste:nil];
    LT_ASSERT(![LMReview activeIn:win] && ![view hasPendingPaste],
        "Default paste delivers tabs and newlines directly without an LMReview prompt");
    pumpRunLoopMs(120);
    sendSyntheticText(view, win, @"\r");
    LT_ASSERT(waitForTitle(view, @"DirectMultiOK", 4000),
        "Expected direct multiline+tab paste + Enter to update title, got '%s'",
        [[view terminalTitle] UTF8String]);

    [pb setString:@"\033[201~exit" forType:NSStringPboardType];
    [view paste:nil];
    LT_ASSERT([LMReview activeIn:win] && ![view hasPendingPaste],
        "Reject embedded bracket terminator even when multiline confirmation is off");
    [[LMReview activeIn:win] cancel:nil];

    // Opt-in (LTConfirmMultilinePaste == YES): plain tabs still paste directly,
    // multiline text opens the non-destructive review sheet with Paste default
    // and Always Paste permanent opt-out.
    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:LTConfirmMultilinePasteKey];
    [pb setString:@"printf '\\033]0;TabNoPrompt\\007\t'" forType:NSStringPboardType];
    [view paste:nil];
    LT_ASSERT(![LMReview activeIn:win] && ![view hasPendingPaste],
        "Plain tabs never trigger multiline paste review");
    sendSyntheticText(view, win, @"\r");
    LT_ASSERT(waitForTitle(view, @"TabNoPrompt", 4000),
        "Expected tab paste + Enter to update title, got '%s'",
        [[view terminalTitle] UTF8String]);

    [pb setString:@"echo unsafe\n" forType:NSStringPboardType];
    [view paste:nil];
    LMReview *pasteSheet = [LMReview activeIn:win];
    LT_ASSERT(pasteSheet && [view hasPendingPaste] && [[view valueForKey:@"pendingPaste"] isEqual:@"echo unsafe\n"],
        "Trailing newline is held for review when LTConfirmMultilinePaste=YES");
    LT_ASSERT([[pasteSheet accessibilityLabel] isEqual:@"Paste 1 line break?"],
        "Standalone unsplit paste review uses clean line-break title, got '%s'",
        [[pasteSheet accessibilityLabel] UTF8String]);
    NSResponder *defaultFocus = [win firstResponder];
    LT_ASSERT([defaultFocus isKindOfClass:[NSButton class]] &&
              [[(NSButton *)defaultFocus title] isEqual:@"Paste"] &&
              [win defaultButtonCell] == [(NSButton *)defaultFocus cell],
        "Paste is the safe primary default button (not Cancel or red Danger)");
    [pb setString:@"replacement" forType:NSStringPboardType];
    LT_ASSERT([[view valueForKey:@"pendingPaste"] isEqual:@"echo unsafe\n"], "Review freezes original data");
    [pasteSheet cancel:nil];
    LT_ASSERT(![view hasPendingPaste], "Cancel drops pending input");
    [[NSUserDefaults standardUserDefaults] setBool:NO forKey:LTConfirmMultilinePasteKey];

    // 7e. A mouse selection follows its text once the scrollback is full.
    sendSyntheticText(view, win,
        @"seq -f FILL_%g 10200; printf '\\033]0;Filled\\007'; sleep 1.5; seq -f MORE_%g 25; "
         "printf '\\033]0;More\\007'; sleep 1.5; seq -f LAST_%g 25; "
         "printf '\\033]0;Last\\007'; sleep 1.5; seq -f FLUSH_%g 10200; printf '\\033]0;Flushed\\007'\r");
    LT_ASSERT(waitForTitle(view, @"Filled", 8000), "Filled the scrollback");
    // Stop above the cursor row, which the next output overwrites.
    NSEvent *midDrag = [NSEvent mouseEventWithType:NSLeftMouseDragged
                                          location:[view convertPoint:NSMakePoint(500, 300) toView:nil]
                                     modifierFlags:0
                                         timestamp:0
                                      windowNumber:[win windowNumber]
                                           context:nil
                                       eventNumber:12
                                        clickCount:1
                                          pressure:1.0];
    [view mouseDown:md];
    [view mouseDragged:midDrag];
    [view mouseUp:mu];
    [view findText:@"FILL_10190" backwards:YES];
    NSInteger matchRow = [[view valueForKey:@"findMatchRow"] integerValue];
    LT_ASSERT([[view valueForKey:@"hasFindMatch"] boolValue], "Found a filled row");
    [view copy:nil];
    NSString *beforeScroll = [pb stringForType:NSStringPboardType];
    LT_ASSERT([beforeScroll containsString:@"FILL_"], "Selected filled rows");
    LT_ASSERT(waitForTitle(view, @"More", 4000), "Pushed more rows");
    [view copy:nil];
    LT_ASSERT([[pb stringForType:NSStringPboardType] isEqual:beforeScroll],
              "Mouse selection follows its text");
    LT_ASSERT([[view valueForKey:@"findMatchRow"] integerValue] == matchRow - 25,
              "Find highlight follows its text");

    // The anchor also follows while the button is still down.
    [view mouseDown:md];
    NSInteger anchorRow = [[view valueForKey:@"selAnchorRow"] integerValue];
    LT_ASSERT(waitForTitle(view, @"Last", 4000), "Pushed rows during a drag");
    LT_ASSERT([[view valueForKey:@"selAnchorRow"] integerValue] == anchorRow - 25,
              "Drag anchor follows its text");
    [view mouseDragged:mg];
    [view mouseUp:mu];
    LT_ASSERT([[view valueForKey:@"hasSelection"] boolValue], "Drag completes after output");
    LT_ASSERT(waitForTitle(view, @"Flushed", 8000), "Replaced the scrollback");
    LT_ASSERT(![[view valueForKey:@"hasSelection"] boolValue], "Selection ends when its text is gone");
    LT_ASSERT(![[view valueForKey:@"hasFindMatch"] boolValue], "Find highlight ends when its text is gone");
    [view findText:@"" backwards:NO];

    checkTouchSelection(view);

    // 8. Test clearScrollback:
    [view clearScrollback:nil];
    [view display];

    // 9. Test clean shell exit -> LTTerminalDidExit notification
    sendSyntheticText(view, win, @"exit\r");
    int wait = 0;
    while (wait < 4000 && obs->exitNotifCount == 0) {
        pumpRunLoopMs(30);
        wait += 30;
    }
    LT_ASSERT(obs->exitNotifCount == 1 && obs->lastExitObject == view,
              "Expected LTTerminalDidExit notification with object==view (count=%d)",
              obs->exitNotifCount);
    LT_ASSERT([view hasExited], "Expected hasExited=YES after shell exit");
    LT_ASSERT(![view isElevated], "Expected isElevated=NO after shell exit");

    // 10. Verify stopShell on an active second view tears down cleanly
    LTTerminalView *view2 = [[LTTerminalView alloc] initWithFrame:NSMakeRect(0, 0, 640, 400)];
    [view2 startShell];
    pumpRunLoopMs(200);
    [view2 stopShell];
    LT_ASSERT([view2 hasExited], "Expected hasExited=YES after stopShell");
    [view2 release];

    // 11. Verify direct command execution resolves bare PATH programs, titles, and clean/failed exit rules
    LTTerminalView *cmdOk = [[LTTerminalView alloc] initWithFrame:NSMakeRect(0, 0, 640, 400)];
    [cmdOk startCommand:@"sh"
              arguments:[NSArray arrayWithObjects:@"-c", @"exit 0", nil]
              directory:@"/tmp"
                  title:@"btop++"
                   hold:NO];
    LT_ASSERT([[cmdOk terminalTitle] isEqualToString:@"btop++"],
              "Expected explicit command title 'btop++', got '%s'", [[cmdOk terminalTitle] UTF8String]);
    wait = 0;
    while (wait < 4000 && ![cmdOk hasExited]) {
        pumpRunLoopMs(30);
        wait += 30;
    }
    LT_ASSERT([cmdOk hasExited] && [cmdOk shouldAutoCloseOnExit],
              "Expected zero-exit non-hold command to auto-close");
    [cmdOk release];

    LTTerminalView *cmdFail = [[LTTerminalView alloc] initWithFrame:NSMakeRect(0, 0, 640, 400)];
    [cmdFail startCommand:@"sh"
                arguments:[NSArray arrayWithObjects:@"-c", @"exit 7", nil]
                directory:@"/tmp"
                    title:nil
                     hold:NO];
    LT_ASSERT([[cmdFail terminalTitle] isEqualToString:@"sh"],
              "Expected fallback command title 'sh', got '%s'", [[cmdFail terminalTitle] UTF8String]);
    wait = 0;
    while (wait < 4000 && ![cmdFail hasExited]) {
        pumpRunLoopMs(30);
        wait += 30;
    }
    LT_ASSERT([cmdFail hasExited] && ![cmdFail shouldAutoCloseOnExit],
              "Expected non-zero exit command to stay open for inspection");
    [cmdFail release];

    [[NSNotificationCenter defaultCenter] removeObserver:obs];
    [obs release];
    [view removeFromSuperview];
    [view release];
    [win close];
    [win release];

    printf("LTTerminalView tests complete: %d passed, %d failed\n", gPassed, gFailed);
    [[NSFileManager defaultManager] removeItemAtPath:[NSString stringWithUTF8String:home] error:NULL];
    [pool release];
    return (gFailed == 0) ? 0 : 1;
}
