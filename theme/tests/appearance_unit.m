// SPDX-License-Identifier: GPL-2.0-or-later
#import <AppKit/AppKit.h>
#import <AppKit/NSSwitch.h>
#import <GNUstepGUI/GSTheme.h>
#import "../../kit/LumenKit.h"
#import "../../kit/LumenViewport.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static int gFailures = 0;

#define CHECK(cond, fmt, ...) do { \
    if (!(cond)) { \
        fprintf(stderr, "FAIL [%s:%d]: " fmt "\n", __FILE__, __LINE__, ##__VA_ARGS__); \
        gFailures++; \
    } \
} while (0)

static void writeAtomicFile(const char *dir, const char *content, size_t len) {
    char tmp[640], dst[640];
    snprintf(tmp, sizeof(tmp), "%s/lumen-appearance.tmp.%d", dir, (int)getpid());
    snprintf(dst, sizeof(dst), "%s/lumen-appearance", dir);
    FILE *f = fopen(tmp, "wb");
    CHECK(f != NULL, "fopen tmp failed");
    if (!f) return;
    if (len > 0) fwrite(content, 1, len, f);
    fclose(f);
    CHECK(rename(tmp, dst) == 0, "rename failed");
}

static void removeAppearanceFile(const char *dir) {
    char dst[640];
    snprintf(dst, sizeof(dst), "%s/lumen-appearance", dir);
    unlink(dst);
}

static unsigned int colorToHex(NSColor *c) {
    NSColor *rgb = [c colorUsingColorSpaceName:NSCalibratedRGBColorSpace];
    if (!rgb) return 0;
    CGFloat r = 0, g = 0, b = 0, a = 0;
    [rgb getRed:&r green:&g blue:&b alpha:&a];
    return lmPackRgb(r, g, b);
}

static void testParser(void) {
    LMAppearance a;

    // Valid lines
    CHECK(LMAppearanceParseLine("dark 3465D8 1", 13, &a) && a.dark && a.tinted && a.accent == 0x3465d8,
          "parse 'dark 3465D8 1'");
    CHECK(LMAppearanceParseLine("dark 3465d8 1\n", 14, &a) && a.dark && a.tinted && a.accent == 0x3465d8,
          "parse lowercase with LF");
    CHECK(LMAppearanceParseLine("light 26A269 0\r\n", 16, &a) && !a.dark && !a.tinted && a.accent == 0x26a269,
          "parse light with CRLF");
    CHECK(LMAppearanceParseLine("  light\t000000  0  \n", 20, &a) && !a.dark && !a.tinted && a.accent == 0x000000,
          "parse whitespace-padded black");
    CHECK(LMAppearanceParseLine("dark FFFFFF 1", 13, &a) && a.dark && a.tinted && a.accent == 0xffffff,
          "parse white accent");

    // Invalid lines must reject cleanly
    const char *bad[] = {
        "",
        "\n",
        "dark #3465D8 1",
        "dark 0x3465D8 1",
        "dark 3465D 1",
        "dark 3465D89 1",
        "dark 3465DG 1",
        "auto 3465D8 1",
        "DARK 3465D8 1",
        "dark 3465D8 2",
        "dark 3465D8 true",
        "dark 3465D8",
        "dark 3465D8 1 extra",
        "dark 3465D8 1\nlight 4263EB 0\n",
        "dark 3465D8 1\n\n",
        "dark 3465D8 1 \xc3\xa9",
    };
    for (size_t i = 0; i < sizeof(bad) / sizeof(bad[0]); i++) {
        CHECK(!LMAppearanceParseLine(bad[i], strlen(bad[i]), &a),
              "invalid input #%zu should fail: '%s'", i, bad[i]);
    }
    const char withNul[] = "dark\0 3465D8 1";
    CHECK(!LMAppearanceParseLine(withNul, sizeof(withNul) - 1, &a), "NUL byte rejected");
}

static void testPaletteContrastAndTint(void) {
    // Default untinted light must preserve exact Lumen baseline colors
    LMPalette def = LMPaletteForAppearance(LMAppearanceDefault());
    CHECK(!def.dark && !def.tinted && def.accent == 0x4263eb, "default flags");
    CHECK(def.windowBg == 0xf6f8fc, "default windowBg=0x%06x", def.windowBg);
    CHECK(def.controlBg == 0xffffff, "default controlBg=0x%06x", def.controlBg);
    CHECK(def.ink == 0x202b43, "default ink=0x%06x", def.ink);
    CHECK(def.accentFill == 0x4263eb, "default accentFill=0x%06x", def.accentFill);
    CHECK(def.border == 0xcbd2e0, "default border=0x%06x", def.border);
    CHECK(def.track == 0xe5eaf3, "default track=0x%06x", def.track);

    unsigned int accents[] = {
        0x4263eb, 0x3465d8, 0x26a269, 0xe01b24, 0x9141ac,
        0xe66100, 0xf6d32d, 0x00ffff, 0xffffff, 0x000000
    };
    for (size_t i = 0; i < sizeof(accents) / sizeof(accents[0]); i++) {
        for (int dark = 0; dark <= 1; dark++) {
            for (int tinted = 0; tinted <= 1; tinted++) {
                LMAppearance a = { dark ? YES : NO, tinted ? YES : NO, accents[i] };
                LMPalette p = LMPaletteForAppearance(a);
                double inkCtrl = LMContrastRatio(p.ink, p.controlBg);
                double inkWin = LMContrastRatio(p.ink, p.windowBg);
                double mutedCtrl = LMContrastRatio(p.muted, p.controlBg);
                double whiteAcc = LMContrastRatio(p.onAccent, p.accentFill);
                double whitePressed = LMContrastRatio(p.onAccent, p.accentPressed);
                double accTextCtrl = LMContrastRatio(p.accentText, p.controlBg);
                double softInk = LMContrastRatio(p.ink, p.accentSoft);
                CHECK(inkCtrl >= 8.0, "ink/controlBg contrast %.2f (dark=%d tint=%d acc=%06x)",
                      inkCtrl, dark, tinted, accents[i]);
                CHECK(inkWin >= 8.0, "ink/windowBg contrast %.2f (dark=%d tint=%d acc=%06x)",
                      inkWin, dark, tinted, accents[i]);
                CHECK(mutedCtrl >= 4.5, "muted/controlBg contrast %.2f (dark=%d tint=%d acc=%06x)",
                      mutedCtrl, dark, tinted, accents[i]);
                CHECK(whiteAcc >= 4.5, "white/accentFill contrast %.2f (dark=%d tint=%d acc=%06x)",
                      whiteAcc, dark, tinted, accents[i]);
                CHECK(whitePressed >= 4.5, "white/accentPressed contrast %.2f (dark=%d tint=%d acc=%06x)",
                      whitePressed, dark, tinted, accents[i]);
                CHECK(accTextCtrl >= 4.5, "accentText/controlBg contrast %.2f (dark=%d tint=%d acc=%06x)",
                      accTextCtrl, dark, tinted, accents[i]);
                CHECK(softInk >= 4.5, "ink/accentSoft contrast %.2f (dark=%d tint=%d acc=%06x)",
                      softInk, dark, tinted, accents[i]);
            }
        }
    }

    // Verify tinted surfaces differ from untinted for chromatic accent (e.g. emerald)
    LMAppearance darkUntinted = { YES, NO, 0x26a269 };
    LMAppearance darkTinted = { YES, YES, 0x26a269 };
    LMPalette pu = LMPaletteForAppearance(darkUntinted);
    LMPalette pt = LMPaletteForAppearance(darkTinted);
    CHECK(pu.windowBg != pt.windowBg && pu.controlBg == pt.controlBg && pu.canvas == pt.canvas,
          "dark tint changes only window chrome and sidebar (untinted=%06x tinted=%06x)", pu.windowBg, pt.windowBg);
    CHECK(pt.sidebarBg == LMMixHex(pu.sidebarBg, pt.accent, LMAccentTintDark), "dark sidebar tint");

    LMAppearance lightUntinted = { NO, NO, 0xe01b24 };
    LMAppearance lightTinted = { NO, YES, 0xe01b24 };
    LMPalette lpu = LMPaletteForAppearance(lightUntinted);
    LMPalette lpt = LMPaletteForAppearance(lightTinted);
    CHECK(lpt.sidebarBg == LMMixHex(lpu.sidebarBg, lpt.accent, LMAccentTintLight) &&
          lpu.controlBg == lpt.controlBg && lpu.canvas == lpt.canvas, "light tint leaves work surfaces unchanged");
}

static void testHardcodedColorAdaptation(void) {
    // Untinted default light: pass-through
    LMPalette def = LMPaletteForAppearance(LMAppearanceDefault());
    CHECK(LMMapFillHexForPalette(0xffffff, NSMakeRect(0, 0, 100, 100), &def) == 0xffffff, "default fill passthrough");
    CHECK(LMMapFillHexForPalette(0x141820, NSMakeRect(0, 0, 100, 100), &def) == 0x141820, "default terminal passthrough");
    CHECK(LMMapForegroundHexForPalette(0x1e2636, &def) == 0x1e2636, "default fg passthrough");

    // Dark emerald tinted
    LMAppearance a = { YES, YES, 0x26a269 };
    LMPalette dk = LMPaletteForAppearance(a);

    // Terminal canvas NEVER inverted
    CHECK(LMMapFillHexForPalette(0x141820, NSMakeRect(0, 0, 800, 500), &dk) == 0x141820,
          "terminal canvas preserved in dark mode");

    // White surface adapts to dark controlBg, while tiny white unread dot stays white
    CHECK(LMMapFillHexForPalette(0xffffff, NSMakeRect(0, 0, 300, 200), &dk) == dk.controlBg,
          "white surface maps to dark controlBg");
    CHECK(LMMapFillHexForPalette(0xffffff, NSMakeRect(14, 19, 9, 9), &dk) == 0xffffff,
          "tiny white indicator preserved");

    // White foreground text/glyphs stay white (white-on-accent)
    CHECK(LMMapForegroundHexForPalette(0xffffff, &dk) == 0xffffff, "white label stays white");
    CHECK(LMMapDirectColorHexForPalette(0xffffff, &dk) == 0xffffff, "LMColor(white) stays white");
    CHECK(LMMapLineHexForPalette(0xffffff, &dk) == 0xffffff, "white checkmark line stays white");

    // Dark ink & muted labels become readable light tones
    unsigned int inkDark = LMMapForegroundHexForPalette(0x1e2636, &dk);
    unsigned int mutedDark = LMMapForegroundHexForPalette(0x636e82, &dk);
    CHECK(LMContrastRatio(inkDark, dk.controlBg) >= 8.0, "adapted ink contrast %.2f", LMContrastRatio(inkDark, dk.controlBg));
    CHECK(LMContrastRatio(mutedDark, dk.controlBg) >= 4.0, "adapted muted contrast %.2f", LMContrastRatio(mutedDark, dk.controlBg));

    // A color that already comes from the palette is drawn as it is: an icon in
    // the light ink of dark appearance must not turn into a dark divider.
    LMAppearance darks[] = { a, { YES, NO, LMDefaultAccentHex } };
    for (int i = 0; i < 2; i++) {
        LMPalette p = LMPaletteForAppearance(darks[i]);
        unsigned int text[] = { p.ink, p.headerInk, p.muted, p.disabledText, p.accentText, p.warning, p.critical, p.success };
        unsigned int line[] = { p.border, p.borderStrong, p.fieldBorder };
        for (size_t j = 0; j < sizeof text / sizeof *text; j++) {
            CHECK(LMMapForegroundHexForPalette(text[j], &p) == text[j], "palette text %06x stays (got %06x)", text[j], LMMapForegroundHexForPalette(text[j], &p));
            CHECK(LMMapLineHexForPalette(text[j], &p) == text[j], "palette icon line %06x stays (got %06x)", text[j], LMMapLineHexForPalette(text[j], &p));
            CHECK(LMMapDirectColorHexForPalette(text[j], &p) == text[j], "palette color %06x stays (got %06x)", text[j], LMMapDirectColorHexForPalette(text[j], &p));
        }
        for (size_t j = 0; j < sizeof line / sizeof *line; j++)
            CHECK(LMMapLineHexForPalette(line[j], &p) == line[j], "palette rule %06x stays (got %06x)", line[j], LMMapLineHexForPalette(line[j], &p));
        // The accent itself is a fill. As text it still takes its lighter tone.
        CHECK(LMMapForegroundHexForPalette(LMDefaultAccentHex, &p) == p.accentText, "accent as text takes the text tone");
        CHECK(LMContrastRatio(LMMapLineHexForPalette(p.ink, &p), p.controlBg) >= 8, "an ink line stands out in dark appearance");
    }

    // Untinted dark emerald: neutral off-white surfaces MUST stay neutral dark (NOT accentSoft!)
    LMAppearance untintedEmerald = { YES, NO, 0x26a269 };
    LMPalette udk = LMPaletteForAppearance(untintedEmerald);
    CHECK(LMMapFillHexForPalette(0xf6f8fc, NSMakeRect(0, 0, 800, 600), &udk) == udk.windowBg,
          "0xf6f8fc maps to neutral windowBg (got 0x%06x vs 0x%06x)",
          LMMapFillHexForPalette(0xf6f8fc, NSMakeRect(0, 0, 800, 600), &udk), udk.windowBg);
    CHECK(LMMapFillHexForPalette(0xeef2f7, NSMakeRect(0, 0, 220, 600), &udk) == udk.sidebarBg,
          "0xeef2f7 maps to neutral sidebarBg");
    CHECK(LMMapFillHexForPalette(0xf9fbfd, NSMakeRect(0, 0, 600, 59), &udk) == udk.headerBg,
          "0xf9fbfd maps to neutral headerBg");
    CHECK(LMMapFillHexForPalette(0xe3edff, NSMakeRect(0, 0, 200, 34), &udk) == udk.accentSoft,
          "0xe3edff maps to accentSoft");

    // Solid Lumen blue maps to emerald accent
    unsigned int mappedBlue = LMMapFillHexForPalette(0x2266e3, NSMakeRect(0, 0, 100, 32), &dk);
    CHECK(mappedBlue == dk.accentFill, "Lumen blue fill adapts to emerald accent");

    // Semantic red/green solid fills stay red/green; soft banners + text stay semantic and legible
    CHECK(LMMapFillHexForPalette(0xc93549, NSMakeRect(0, 0, 80, 28), &dk) == 0xc93549, "solid red preserved");
    CHECK(LMMapFillHexForPalette(0x1a8255, NSMakeRect(0, 0, 80, 28), &dk) == 0x1a8255, "solid green preserved");
    unsigned int redSoft = LMMapFillHexForPalette(0xfdebed, NSMakeRect(0, 0, 300, 40), &dk);
    unsigned int redText = LMMapForegroundHexForPalette(0xc93549, &dk);
    double rh, rs, rl;
    LMRgbToHsl(redSoft, &rh, &rs, &rl);
    CHECK(rl < 0.30 && (rh > 320.0 || rh < 25.0), "redSoft darkened keeping red hue h=%.1f l=%.2f", rh, rl);
    CHECK(LMContrastRatio(redText, redSoft) >= 4.5, "redText on redSoft contrast %.2f", LMContrastRatio(redText, redSoft));

    unsigned int greenSoft = LMMapFillHexForPalette(0xe3f6ed, NSMakeRect(0, 0, 300, 40), &dk);
    unsigned int greenText = LMMapForegroundHexForPalette(0x1a8255, &dk);
    double gh, gs, gl;
    LMRgbToHsl(greenSoft, &gh, &gs, &gl);
    CHECK(gl < 0.30 && gh > 110.0 && gh < 185.0, "greenSoft darkened keeping green hue h=%.1f l=%.2f", gh, gl);
    CHECK(LMContrastRatio(greenText, greenSoft) >= 4.5, "greenText on greenSoft contrast %.2f", LMContrastRatio(greenText, greenSoft));

    // LMColor must work with NSGradient and redComponent without exception
    NSColor *c = LMColor(0x1e2636);
    CHECK([c redComponent] >= 0.0, "LMColor redComponent works");
    NSGradient *g = [[[NSGradient alloc] initWithStartingColor:LMColor(0x1b52cf)
                                                   endingColor:LMColor(0x4b74f3)] autorelease];
    CHECK(g != nil, "NSGradient with LMColor works");
}

@interface RedrawProbeView : NSView {
    int drawCount;
    int notifyCount;
}
- (int)drawCount;
- (int)notifyCount;
- (void)resetCounts;
@end

@implementation RedrawProbeView
- (id)initWithFrame:(NSRect)f {
    self = [super initWithFrame:f];
    if (!self) return nil;
    [[NSNotificationCenter defaultCenter] addObserver:self
        selector:@selector(onAppearance:) name:LMAppearanceDidChangeNotification object:nil];
    return self;
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [super dealloc];
}
- (void)onAppearance:(NSNotification *)n { notifyCount++; [self setNeedsDisplay:YES]; }
- (void)drawRect:(NSRect)dirty {
    drawCount++;
    LMFill([self bounds], 0xffffff, 0);
    LMLabel(@"Live probe", 10, 10, 120, 13, YES, 0x1e2636);
}
- (int)drawCount { return drawCount; }
- (int)notifyCount { return notifyCount; }
- (void)resetCounts { drawCount = 0; notifyCount = 0; }
@end

static void spinRunLoop(double seconds) {
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while ([until timeIntervalSinceNow] > 0) {
        NSAutoreleasePool *pool = [NSAutoreleasePool new];
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
                                 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
        [pool drain];
    }
}

@interface ModalSwitcher : NSObject {
    const char *dir;
    BOOL sawDark;
}
- (id)initWithDirectory:(const char *)path;
- (void)switchDark:(NSTimer *)timer;
- (void)check:(NSTimer *)timer;
- (BOOL)sawDark;
@end

@implementation ModalSwitcher
- (id)initWithDirectory:(const char *)path {
    if ((self = [super init])) dir = path;
    return self;
}
- (void)switchDark:(NSTimer *)timer { writeAtomicFile(dir, "dark 4263EB 0\n", 14); }
- (void)check:(NSTimer *)timer {
    sawDark = LMIsDark() &&
        LMLuminance(colorToHex([[[NSApp modalWindow] backgroundColor]
            colorUsingColorSpaceName:NSCalibratedRGBColorSpace])) < 0.05;
    [NSApp stopModalWithCode:NSAlertDefaultReturn];
    // The modal loop only rechecks its state after an event.
    [NSApp postEvent:[NSEvent otherEventWithType:NSApplicationDefined location:NSZeroPoint
        modifierFlags:0 timestamp:0 windowNumber:0 context:nil subtype:0 data1:0 data2:0] atStart:NO];
}
- (BOOL)sawDark { return sawDark; }
@end

// An open alert runs its own loop mode and must still follow the desktop.
static void testModalAlertFollowsAppearance(const char *dir) {
    ModalSwitcher *probe = [[[ModalSwitcher alloc] initWithDirectory:dir] autorelease];
    NSRunLoop *loop = [NSRunLoop currentRunLoop];
    NSTimer *change = [NSTimer timerWithTimeInterval:0.2 target:probe
        selector:@selector(switchDark:) userInfo:nil repeats:NO];
    NSTimer *check = [NSTimer timerWithTimeInterval:0.9 target:probe
        selector:@selector(check:) userInfo:nil repeats:NO];
    [loop addTimer:change forMode:NSModalPanelRunLoopMode];
    [loop addTimer:check forMode:NSModalPanelRunLoopMode];
    CHECK(!LMIsDark(), "alert opens in light mode");
    NSRunAlertPanel(@"Closing...", @"Save this draft?", @"Yes", @"Cancel", @"No");
    CHECK([probe sawDark], "open alert switched to dark");
}

static void editingKey(NSWindow *window, NSString *key) {
    [NSApp sendEvent:[NSEvent keyEventWithType:NSKeyDown location:NSZeroPoint
        modifierFlags:NSControlKeyMask timestamp:0 windowNumber:[window windowNumber]
        context:nil characters:key charactersIgnoringModifiers:key isARepeat:NO keyCode:0]];
}

static void testTextEditing(NSWindow *win) {
    NSPasteboard *board = [NSPasteboard generalPasteboard];
    [board declareTypes:[NSArray arrayWithObject:NSStringPboardType] owner:nil];
    [board setString:@"sample" forType:NSStringPboardType];
    NSRect r = NSMakeRect(10, 100, 230, 36);
    NSSecureTextField *password = [[[NSSecureTextField alloc] initWithFrame:r] autorelease];
    [[win contentView] addSubview:password];
    [password setStringValue:@"private"];
    [win makeFirstResponder:password];
    editingKey(win, @"a");
    CHECK([[password currentEditor] selectedRange].length == 7, "select all in password editor");
    editingKey(win, @"c");
    editingKey(win, @"x");
    CHECK([[board stringForType:NSStringPboardType] isEqual:@"sample"], "password never copied");
    CHECK([[[password currentEditor] string] isEqual:@"private"], "password never cut");
    editingKey(win, @"v");
    CHECK([[[password currentEditor] string] isEqual:@"sample"], "paste into password editor");
    [win makeFirstResponder:nil];
    [password removeFromSuperview];

    NSTextView *text = [[[NSTextView alloc] initWithFrame:r] autorelease];
    [[win contentView] addSubview:text];
    [text setString:@"read only"];
    [text setEditable:NO];
    [text setSelectable:YES];
    [win makeFirstResponder:text];
    editingKey(win, @"a");
    editingKey(win, @"v");
    editingKey(win, @"x");
    CHECK([[text string] isEqual:@"read only"], "read-only text stays intact");
    editingKey(win, @"c");
    CHECK([[board stringForType:NSStringPboardType] isEqual:@"read only"], "copy from read-only text");
    [win makeFirstResponder:nil];
    [text removeFromSuperview];
}

static void testSearchGlyph(void) {
    NSSearchField *field = [[[NSSearchField alloc] initWithFrame:NSMakeRect(0, 0, 180, 32)] autorelease];
    NSSearchFieldCell *cell = [field cell];
    NSRect bounds = [field bounds];
    NSRect search = [cell searchButtonRectForBounds:bounds];
    NSRect text = [cell searchTextRectForBounds:bounds];
    NSRect cancel = [cell cancelButtonRectForBounds:bounds];
    CHECK(NSMinX(search) > NSMinX(bounds) && NSMaxX(cancel) < NSMaxX(bounds),
          "search and cancel buttons sit inside the bezel");
    CHECK(NSMaxX(search) <= NSMinX(text) && NSMaxX(text) <= NSMinX(cancel),
          "search editing area stays between button targets");
    NSImage *glass = [[cell searchButtonCell] image];
    CHECK([[[glass representations] lastObject] isKindOfClass:[NSCustomImageRep class]],
          "search icon is drawn from the live palette");
    CHECK([glass size].width <= 16, "search icon fits its 16-point column");
}

@interface SwitchProbe : NSObject {
@public
    NSUInteger actions;
}
@end
@implementation SwitchProbe
- (void)toggle:(id)sender { actions++; }
@end

static void testControlStates(NSWindow *win, NSButton *primary, NSButton *check) {
    CHECK([[primary keyEquivalent] isEqual:@"\r"] && ![primary image], "Return works without legacy artwork");
    CHECK([[primary cell] cellSize].height >= LMSizeTarget, "button intrinsic height");
    CHECK([[check image] size].width == LMSizeChoiceMark, "checkbox mark width");
    CHECK([[GSTheme theme] menuItemHeight] >= LMSizeTarget, "menu item target");
    [check setAllowsMixedState:YES];
    [check setState:NSMixedState];
    [check performClick:nil];
    CHECK([check state] == NSOnState, "mixed checks all");
    [check performClick:nil];
    CHECK([check state] == NSOffState, "checked toggles off");
    [check performClick:nil];
    CHECK([check state] == NSOnState, "mixed is never entered by toggling");

    SwitchProbe *probe = [[[SwitchProbe alloc] init] autorelease];
    NSSwitch *toggle = [[[NSSwitch alloc] initWithFrame:NSMakeRect(10,70,48,LMSizeTarget)] autorelease];
    [toggle setEnabled:YES];
    [toggle setTarget:probe];
    [toggle setAction:@selector(toggle:)];
    [[win contentView] addSubview:toggle];
    CHECK([win makeFirstResponder:toggle] && [toggle isAccessibilityFocused], "switch accepts keyboard focus");
    for (int repeat = 0; repeat <= 1; repeat++) {
        [NSApp sendEvent:[NSEvent keyEventWithType:NSKeyDown location:NSZeroPoint modifierFlags:0
            timestamp:0 windowNumber:[win windowNumber] context:nil characters:@" "
            charactersIgnoringModifiers:@" " isARepeat:repeat keyCode:0]];
    }
    CHECK([toggle state] == NSOnState && probe->actions == 1, "Space toggles once");
    CHECK([[toggle accessibilityValue] isEqual:@"1"], "switch announces enabled state");
    CHECK([toggle accessibilityPerformPress] && [toggle state] == NSOffState && probe->actions == 2,
          "assistive press uses target/action");
    [toggle setEnabled:NO];
    CHECK(![toggle accessibilityPerformPress] && [toggle state] == NSOffState && probe->actions == 2,
          "disabled switch cannot be activated");
    [win makeFirstResponder:nil];
    [toggle removeFromSuperview];
}

@interface OverlayRootView : NSView @end
@implementation OverlayRootView
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (void)drawRect:(NSRect)dirty { [[NSColor whiteColor] setFill]; NSRectFill(dirty); }
@end

@interface OverlayOpaqueChild : NSView {
@public
    int enters, exits;
    NSTrackingRectTag tag;
    NSColor *fillColor;
}
@end
@implementation OverlayOpaqueChild
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (void)dealloc { [fillColor release]; [super dealloc]; }
- (void)viewWillMoveToWindow:(NSWindow *)newWin {
    if (!newWin && tag) { [self removeTrackingRect:tag]; tag = 0; }
    [super viewWillMoveToWindow:newWin];
}
- (void)viewDidMoveToWindow {
    if ([self window] && !tag) tag = [self addTrackingRect:[self bounds] owner:self userData:NULL assumeInside:NO];
}
- (void)mouseEntered:(NSEvent *)e { (void)e; enters++; [self setNeedsDisplay:YES]; }
- (void)mouseExited:(NSEvent *)e { (void)e; exits++; [self setNeedsDisplay:YES]; }
- (void)drawRect:(NSRect)dirty { [(fillColor ?: [NSColor redColor]) setFill]; NSRectFill(dirty); }
@end

@interface OverlayCardView : NSView {
@public
    int draws;
}
@end
@implementation OverlayCardView
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    draws++;
    [[NSColor colorWithCalibratedWhite:0 alpha:0.5] setFill];
    NSRectFillUsingOperation([self bounds], NSCompositeSourceOver);
    [[NSColor whiteColor] setFill];
    NSRectFill(NSMakeRect(40, 80, 220, 100));
}
- (void)mouseDown:(NSEvent *)e { (void)e; }
- (void)rightMouseDown:(NSEvent *)e { (void)e; }
- (void)otherMouseDown:(NSEvent *)e { (void)e; }
- (void)scrollWheel:(NSEvent *)e { (void)e; }
- (void)mouseMoved:(NSEvent *)e { (void)e; }
@end

@interface NSView (LMPointerInsideProbe)
- (BOOL)lmPointerInside;
@end

static void sampleRGB(NSView *root, NSInteger x, NSInteger y, NSUInteger px[4]) {
    px[0] = px[1] = px[2] = px[3] = 0;
    [root lockFocus];
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithFocusedViewRect:NSMakeRect(x, y, 4, 4)];
    [root unlockFocus];
    [rep getPixel:px atX:1 y:1];
    [rep release];
}

static void testOverlayBleedThroughAndTrackingOcclusion(void) {
    NSRect bounds = NSMakeRect(0, 0, 360, 260);
    NSWindow *w = [[NSWindow alloc] initWithContentRect:bounds
        styleMask:NSTitledWindowMask backing:NSBackingStoreBuffered defer:NO];
    [w setReleasedWhenClosed:NO];
    OverlayRootView *root = [[[OverlayRootView alloc] initWithFrame:bounds] autorelease];
    [w setContentView:root];

    NSScrollView *sv = [[[NSScrollView alloc] initWithFrame:bounds] autorelease];
    [sv setDrawsBackground:YES];
    [sv setBackgroundColor:[NSColor blueColor]];
    [sv setHasVerticalScroller:YES];
    OverlayOpaqueChild *doc = [[[OverlayOpaqueChild alloc] initWithFrame:NSMakeRect(0, 0, 360, 600)] autorelease];
    doc->fillColor = [[NSColor colorWithCalibratedRed:1 green:0 blue:0 alpha:1] retain];
    OverlayOpaqueChild *shot = [[[OverlayOpaqueChild alloc] initWithFrame:NSMakeRect(60, 90, 100, 80)] autorelease];
    shot->fillColor = [[NSColor colorWithCalibratedRed:0 green:0 blue:1 alpha:1] retain];
    [doc addSubview:shot];
    NSTextField *tf = [[[NSTextField alloc] initWithFrame:NSMakeRect(180, 90, 70, 30)] autorelease];
    [tf setDrawsBackground:YES];
    [tf setBackgroundColor:[NSColor greenColor]];
    [doc addSubview:tf];
    [sv setDocumentView:doc];
    [root addSubview:sv];

    NSButton *coveredBtn = [[[NSButton alloc] initWithFrame:NSMakeRect(10, 10, 40, 30)] autorelease];
    [coveredBtn setTitle:@"Behind"];
    [root addSubview:coveredBtn];

    OverlayCardView *ov = [[[OverlayCardView alloc] initWithFrame:bounds] autorelease];
    [root addSubview:ov];
    [w orderFront:nil];
    [w displayIfNeeded];

    NSUInteger px[4];
    // 1. Opaque child redraw via setNeedsDisplay + displayIfNeeded must NOT bleed through white card.
    ov->draws = 0;
    [shot setNeedsDisplay:YES];
    [w displayIfNeeded];
    sampleRGB(root, 100, 120, px);
    CHECK(ov->draws >= 1 && px[0] > 240 && px[1] > 240 && px[2] > 240,
          "opaque child setNeedsDisplay stayed behind overlay (draws=%d rgb=%lu,%lu,%lu)",
          ov->draws, (unsigned long)px[0], (unsigned long)px[1], (unsigned long)px[2]);

    // 2. Direct [shot display] and [tf display] must NOT bleed through overlay.
    [shot display];
    sampleRGB(root, 100, 120, px);
    CHECK(px[0] > 240 && px[1] > 240 && px[2] > 240,
          "direct [shot display] stayed behind overlay (rgb=%lu,%lu,%lu)",
          (unsigned long)px[0], (unsigned long)px[1], (unsigned long)px[2]);
    [tf display];
    sampleRGB(root, 200, 105, px);
    CHECK(px[0] > 240 && px[1] > 240 && px[2] > 240,
          "direct [tf display] stayed behind overlay (rgb=%lu,%lu,%lu)",
          (unsigned long)px[0], (unsigned long)px[1], (unsigned long)px[2]);
    [shot setNeedsDisplay:YES];
    [shot displayIfNeeded];
    sampleRGB(root, 100, 120, px);
    CHECK(px[0] > 240 && px[1] > 240 && px[2] > 240,
          "direct [shot displayIfNeeded] stayed behind overlay (rgb=%lu,%lu,%lu)",
          (unsigned long)px[0], (unsigned long)px[1], (unsigned long)px[2]);

    // 3. NSScroller redraw behind overlay must repaint overlay too.
    ov->draws = 0;
    [[sv verticalScroller] setNeedsDisplay:YES];
    [w displayIfNeeded];
    CHECK(ov->draws >= 1, "opaque scroller setNeedsDisplay repainted overlay (%d)", ov->draws);

    // 4. NSClipView scrollToPoint with copiesOnScroll must NOT smear white card over scrim region.
    [[sv contentView] scrollToPoint:NSMakePoint(0, 40)];
    [w displayIfNeeded];
    sampleRGB(root, 100, 20, px); // above scrolled shot (red doc under 50% black scrim -> ~127,0,0)
    CHECK(px[0] > 100 && px[0] < 160 && px[1] < 20 && px[2] < 20,
          "scroll above shot kept red scrim (rgb=%lu,%lu,%lu)",
          (unsigned long)px[0], (unsigned long)px[1], (unsigned long)px[2]);
    sampleRGB(root, 100, 55, px); // scrolled shot (blue under 50% black scrim -> ~0,0,127)
    CHECK(px[0] < 20 && px[1] < 20 && px[2] > 100 && px[2] < 160,
          "scroll over shot kept blue scrim (rgb=%lu,%lu,%lu)",
          (unsigned long)px[0], (unsigned long)px[1], (unsigned long)px[2]);
    sampleRGB(root, 100, 120, px); // inside card (must stay white)
    CHECK(px[0] > 240 && px[1] > 240 && px[2] > 240,
          "scroll inside card kept white card (rgb=%lu,%lu,%lu)",
          (unsigned long)px[0], (unsigned long)px[1], (unsigned long)px[2]);

    // 5. Tracking-rect occlusion: moving over covered shot fires 0 enters/exits.
    shot->enters = shot->exits = 0;
    [w sendEvent:[NSEvent mouseEventWithType:NSMouseMoved location:NSMakePoint(10, 10)
        modifierFlags:0 timestamp:1 windowNumber:[w windowNumber] context:nil eventNumber:1 clickCount:0 pressure:0]];
    [w sendEvent:[NSEvent mouseEventWithType:NSMouseMoved location:NSMakePoint(110, 170)
        modifierFlags:0 timestamp:2 windowNumber:[w windowNumber] context:nil eventNumber:2 clickCount:0 pressure:0]];
    [w sendEvent:[NSEvent mouseEventWithType:NSMouseMoved location:NSMakePoint(10, 10)
        modifierFlags:0 timestamp:3 windowNumber:[w windowNumber] context:nil eventNumber:3 clickCount:0 pressure:0]];
    CHECK(shot->enters == 0 && shot->exits == 0,
          "occluded tracking rect stayed silent (enter=%d exit=%d)", shot->enters, shot->exits);

    // 6. Uncover shot -> move inside -> fires enter; cover again -> lumenRefreshOccludedTracking fires exit.
    [ov removeFromSuperview];
    // Reset scroll back to 0 so shot is at flipped y=90..170 -> unflipped window y=90..170.
    [[sv contentView] scrollToPoint:NSZeroPoint];
    [w sendEvent:[NSEvent mouseEventWithType:NSMouseMoved location:NSMakePoint(110, 130)
        modifierFlags:0 timestamp:4 windowNumber:[w windowNumber] context:nil eventNumber:4 clickCount:0 pressure:0]];
    CHECK(shot->enters == 1 && shot->exits == 0,
          "uncovered tracking rect fired enter (enter=%d exit=%d)", shot->enters, shot->exits);
    [root addSubview:ov];
    if ([w respondsToSelector:@selector(lumenRefreshOccludedTracking)])
        [w performSelector:@selector(lumenRefreshOccludedTracking)];
    CHECK(shot->enters == 1 && shot->exits == 1,
          "covering entered tracking rect fired exit via refresh (enter=%d exit=%d)", shot->enters, shot->exits);

    // 7. lmPointerInside returns NO on a covered button during redraw.
    [coveredBtn lockFocus];
    BOOL insideCovered = [coveredBtn lmPointerInside];
    [coveredBtn unlockFocus];
    CHECK(!insideCovered, "covered button lmPointerInside returned NO");

    // 8. LMViewport keeps overlays above scrollers added on resize.
    NSWindow *vpWin = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 500, 400)
        styleMask:NSTitledWindowMask backing:NSBackingStoreBuffered defer:NO];
    [vpWin setReleasedWhenClosed:NO];
    NSView *vpSurface = [[[NSView alloc] initWithFrame:NSMakeRect(0, 0, 500, 400)] autorelease];
    LMViewport *vp = [[[LMViewport alloc] initWithSurface:vpSurface minimum:NSMakeSize(420, 320) limit:0] autorelease];
    [vpWin setContentView:vp];
    OverlayCardView *vpOv = [[[OverlayCardView alloc] initWithFrame:NSMakeRect(0, 0, 500, 400)] autorelease];
    [vp addSubview:vpOv];
    [vpWin setContentSize:NSMakeSize(300, 220)];
    CHECK([[vp subviews] lastObject] == vpOv && [vp hasHorizontalScroller] && [vp hasVerticalScroller],
          "LMViewport kept overlay above dynamically added scrollers");
    [vpWin close];
    [vpWin release];

    [w close];
    [w release];
}

static void testLiveThemeWatcher(const char *themePath) {
    char tmpDir[] = "/tmp/lumen-appearance-test-XXXXXX";
    CHECK(mkdtemp(tmpDir) != NULL, "mkdtemp");
    setenv("XDG_RUNTIME_DIR", tmpDir, 1);

    [NSApplication sharedApplication];
    NSString *path = [NSString stringWithUTF8String:themePath];
    GSTheme *lumen = [[GSTheme loadThemeNamed:path] retain];
    CHECK(lumen != nil && [NSStringFromClass([lumen class]) isEqual:@"LumenTheme"],
          "loaded LumenTheme from %s (got %s)", themePath, lumen ? [NSStringFromClass([lumen class]) UTF8String] : "nil");
    if (!lumen) return;

    [GSTheme setTheme:lumen];

    // Window with native controls + LumenKit probe view
    NSWindow *win = [[NSWindow alloc] initWithContentRect:NSMakeRect(40, 40, 360, 220)
        styleMask:NSTitledWindowMask backing:NSBackingStoreBuffered defer:NO];
    [win setReleasedWhenClosed:NO];
    RedrawProbeView *probe = [[[RedrawProbeView alloc] initWithFrame:NSMakeRect(0, 0, 360, 220)] autorelease];
    NSButton *primary = [[[NSButton alloc] initWithFrame:NSMakeRect(20, 20, 100, 34)] autorelease];
    [primary setTitle:@"OK"];
    [primary setKeyEquivalent:@"\r"];
    [probe addSubview:primary];
    NSButton *check = [[[NSButton alloc] initWithFrame:NSMakeRect(140, 20, 120, 28)] autorelease];
    [check setButtonType:NSSwitchButton];
    [check setTitle:@"Enabled"];
    [check setState:NSOnState];
    [probe addSubview:check];
    [win setContentView:probe];
    [win makeKeyAndOrderFront:nil];
    [win display];

    // 1. No file -> default untinted light
    CHECK(!LMIsDark() && !LMIsTinted() && LMAccentHex() == 0x4263eb, "initial default untinted light");
    CHECK(colorToHex([NSColor windowBackgroundColor]) == 0xf6f8fc,
          "initial windowBackgroundColor=0x%06x", colorToHex([NSColor windowBackgroundColor]));
    CHECK(colorToHex([NSColor controlTextColor]) == 0x202b43,
          "initial controlTextColor=0x%06x", colorToHex([NSColor controlTextColor]));

    // 2. Atomic write -> live dark cobalt tinted via theme watcher (no manual refresh!)
    [probe resetCounts];
    writeAtomicFile(tmpDir, "dark 3465D8 1\n", 14);
    spinRunLoop(0.55);

    CHECK(LMIsDark() && LMIsTinted() && LMAccentHex() == 0x3465d8,
          "watcher picked up dark 3465D8 1 (dark=%d tint=%d acc=%06x)",
          LMIsDark(), LMIsTinted(), LMAccentHex());
    CHECK([probe notifyCount] >= 1, "received LMAppearanceDidChangeNotification (%d)", [probe notifyCount]);
    CHECK([probe drawCount] >= 1, "existing window redrawn (%d)", [probe drawCount]);
    unsigned int darkWin = colorToHex([NSColor windowBackgroundColor]);
    unsigned int darkText = colorToHex([NSColor controlTextColor]);
    unsigned int darkSel = colorToHex([NSColor selectedControlColor]);
    CHECK(LMLuminance(darkWin) < 0.05, "dark windowBackgroundColor=0x%06x", darkWin);
    CHECK(LMContrastRatio(darkText, darkWin) >= 9.0, "dark text contrast %.2f", LMContrastRatio(darkText, darkWin));
    CHECK(colorToHex([NSColor textBackgroundColor]) == LMPaletteDarkCanvas, "canvas is untinted");
    CHECK(colorToHex([NSColor selectedMenuItemTextColor]) == LMPaletteDarkInk, "menu highlight keeps ink");
    CHECK(darkSel == 0x3465d8, "dark selectedControlColor=0x%06x", darkSel);

    // 3. Atomic write -> live light emerald untinted
    [probe resetCounts];
    writeAtomicFile(tmpDir, "light 26A269 0\n", 15);
    spinRunLoop(0.55);

    CHECK(!LMIsDark() && !LMIsTinted() && LMAccentHex() == 0x26a269, "watcher picked up light 26A269 0");
    CHECK([probe drawCount] >= 1, "redrawn on dark->light switch");
    CHECK(colorToHex([NSColor windowBackgroundColor]) == 0xf6f8fc,
          "untinted light restored windowBg=0x%06x", colorToHex([NSColor windowBackgroundColor]));
    CHECK(colorToHex([NSColor selectedControlColor]) == LMAccentForWhiteText(0x26a269),
          "light emerald selectedControlColor=0x%06x", colorToHex([NSColor selectedControlColor]));

    // A second Folio may share the accent and still need a new surface.
    NSString *roles = [[NSString stringWithUTF8String:tmpDir] stringByAppendingPathComponent:@"lumen-folio"];
    [@"{\"surface\":\"#FFF7E3\",\"ink\":\"#402B20\",\"font\":\"Inter\",\"heading\":\"Inter\"}"
        writeToFile:roles atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    writeAtomicFile(tmpDir, "light 26A269 0\n", 15);
    spinRunLoop(0.55);
    LMPalette paper = LMPaletteCurrent();
    CHECK(paper.windowBg != 0xf6f8fc && paper.ink == 0x402b20, "Folio paper and ink");
    CHECK(LMContrastRatio(paper.ink, paper.windowBg) >= 4.5, "Folio text contrast");
    CHECK([[[LMFont(13, NO) familyName] lowercaseString] hasPrefix:@"inter"], "Folio font");
    unlink([roles fileSystemRepresentation]);

    // 4. Corrupt file -> safe fallback to default untinted light
    [probe resetCounts];
    writeAtomicFile(tmpDir, "bogus #123456 9\n", 16);
    spinRunLoop(0.55);
    CHECK(!LMIsDark() && !LMIsTinted() && LMAccentHex() == 0x4263eb, "corrupt file falls back to default");

    // 5. Remove file -> default untinted light
    writeAtomicFile(tmpDir, "dark E01B24 1\n", 14);
    spinRunLoop(0.55);
    CHECK(LMIsDark() && LMAccentHex() == 0xe01b24, "rose dark active before unlink");
    removeAppearanceFile(tmpDir);
    spinRunLoop(0.55);
    CHECK(!LMIsDark() && !LMIsTinted() && LMAccentHex() == 0x4263eb, "unlink restores default untinted light");

    // 6. Native search icon, modal alerts, and overlay bleed-through / tracking occlusion
    testControlStates(win, primary, check);
    testSearchGlyph();
    testTextEditing(win);
    testModalAlertFollowsAppearance(tmpDir);
    testOverlayBleedThroughAndTrackingOcclusion();
    removeAppearanceFile(tmpDir);
    spinRunLoop(0.55);

    // 7. Clean deactivation to stock GNUstep theme
    [GSTheme setTheme:nil];
    [win close];
    [win release];
    [lumen release];
    rmdir(tmpDir);
}

int main(int argc, char **argv) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    testParser();
    testPaletteContrastAndTint();
    testHardcodedColorAdaptation();
    if (argc > 1) {
        testLiveThemeWatcher(argv[1]);
    }
    if (gFailures == 0) {
        printf("ALL TESTS PASSED\n");
    } else {
        fprintf(stderr, "TOTAL FAILURES: %d\n", gFailures);
    }
    [pool drain];
    return gFailures == 0 ? 0 : 1;
}
