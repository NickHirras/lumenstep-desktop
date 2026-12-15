// SPDX-License-Identifier: GPL-2.0-or-later
// Visual live-switching showcase exercising LumenTheme, LumenKit hardcoded-color
// surfaces, LumenHeader, native GNUstep controls, and preserved content regions
// (document paper, user image, dark terminal canvas).
#import <AppKit/AppKit.h>
#import <AppKit/NSSwitch.h>
#import <GNUstepGUI/GSTheme.h>
#import "../../kit/LumenKit.h"

#define R NSMakeRect

static NSImage *makeSamplePhoto(void) {
    NSImage *img = [[[NSImage alloc] initWithSize:NSMakeSize(160, 86)] autorelease];
    [img lockFocus];
    NSGradient *sky = [[[NSGradient alloc]
        initWithStartingColor:LMRawColor(0x284b8c)
                  endingColor:LMRawColor(0xf2a65a)] autorelease];
    [sky drawInRect:R(0, 0, 160, 86) angle:90];
    [LMRawColor(0xfff1c9) setFill];
    [[NSBezierPath bezierPathWithOvalInRect:R(112, 46, 26, 26)] fill];
    NSBezierPath *hill = [NSBezierPath bezierPath];
    [hill moveToPoint:NSMakePoint(0, 0)];
    [hill lineToPoint:NSMakePoint(0, 32)];
    [hill lineToPoint:NSMakePoint(56, 52)];
    [hill lineToPoint:NSMakePoint(110, 26)];
    [hill lineToPoint:NSMakePoint(160, 42)];
    [hill lineToPoint:NSMakePoint(160, 0)];
    [hill closePath];
    [LMRawColor(0x2a4d45) setFill];
    [hill fill];
    [img unlockFocus];
    return img;
}

@interface ShowcaseSurface : NSView <NSTableViewDataSource> {
    NSArray *rows;
    NSString *modeBadge;
}
- (void)setModeBadge:(NSString *)badge;
@end

@implementation ShowcaseSurface
- (id)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    rows = [[NSArray arrayWithObjects:@"Appearance Protocol", @"Unified Header", @"LumenKit Surfaces", @"Preserved Content", nil] retain];
    modeBadge = [@"Default Untinted Light" copy];
    return self;
}
- (void)dealloc {
    [rows release];
    [modeBadge release];
    [super dealloc];
}
- (void)setModeBadge:(NSString *)badge {
    [modeBadge release];
    modeBadge = [badge copy];
    [self setNeedsDisplay:YES];
}
- (BOOL)isFlipped { return YES; }

- (NSInteger)numberOfRowsInTableView:(NSTableView *)t { return (NSInteger)[rows count]; }
- (id)tableView:(NSTableView *)t objectValueForTableColumn:(NSTableColumn *)c row:(NSInteger)i {
    if ([[c identifier] isEqual:@"Item"]) return [rows objectAtIndex:(NSUInteger)i];
    return i == 0 ? @"Live" : @"OK";
}

- (void)drawRect:(NSRect)dirty {
    CGFloat w = NSWidth([self bounds]), h = NSHeight([self bounds]);
    CGFloat side = 220;

    // Deliberately use common legacy hardcoded light hexes from Files/Store/Mail/Calendar
    // to prove LumenKit adapts them cleanly without modifying apps.
    LMFill([self bounds], 0xf6f8fc, 0);                  // kCanvasBg
    LMFill(R(0, 0, side, h), 0xeef2f7, 0);               // sidebar rail
    LMFill(R(side, 0, w - side, 59), 0xf9fbfd, 0);       // unified header/toolbar strip
    LMFill(R(side, 0, 1, h), 0xe2e7ee, 0);               // vertical hairline
    LMFill(R(0, 59, w, 1), 0xe2e7ee, 0);                 // header hairline

    // Sidebar items (selected accent pill + white unread dot + normal items)
    LMLabel(@"WORKSPACES", 18, 76, 180, 10.5, YES, 0x697488);
    LMFill(R(12, 100, side - 24, 34), 0xe3edff, 8);
    LMLabel(@"Controls & Kit", 24, 108, 150, 13, YES, 0x2266e3);
    LMFill(R(12, 140, side - 24, 34), 0x087af5, 8);      // solid accent selected row (like Mail)
    LMFill(R(20, 153, 9, 9), 0xffffff, 4.5);             // tiny white unread dot
    LMLabel(@"Unread Mail", 36, 148, 155, 13, YES, 0xffffff); // white-on-accent
    LMLabel(@"Documents", 24, 188, 160, 13, NO, 0x242c39);
    LMLabel(@"Terminal", 24, 222, 160, 13, NO, 0x242c39);

    // Semantic status banners in sidebar (must stay green/red & readable)
    LMFill(R(14, 270, side - 28, 38), 0xe3f6ed, 8);
    LMLabel(@"Signed APT OK", 26, 281, side - 52, 12, YES, 0x1a8255);
    LMFill(R(14, 318, side - 28, 38), 0xfdebed, 8);
    LMLabel(@"Alert Semantic", 26, 329, side - 52, 12, YES, 0xc93549);

    // Solid semantic pill (white-on-red preserved)
    LMFill(R(14, 368, 92, 28), 0xc93549, 7);
    LMLabel(@"Destructive", 24, 374, 74, 12, YES, 0xffffff);
    // Solid accent pill (white-on-accent guaranteed >= 4.2:1)
    LMFill(R(114, 368, 92, 28), 0x2266e3, 7);
    LMLabel(@"Install App", 124, 374, 74, 12, YES, 0xffffff);

    // Toolbar title & mode badge
    LMLabel(@"Live Appearance", side + 20, 18, 220, 17, YES, 0x1e2636);
    LMFill(R(w - 245, 15, 225, 29), 0xe3edff, 8);
    LMLabel(modeBadge, w - 233, 21, 205, 12, YES, 0x2266e3);

    // Card 1: Native GNUstep controls
    LMFill(R(side + 20, 76, 360, 290), 0xe2e7f0, 12);
    LMFill(R(side + 21, 77, 358, 288), 0xffffff, 11);
    LMLabel(@"Native GNUstep Controls", side + 36, 90, 320, 14, YES, 0x1e2636);

    // Card 2: Table + TabView + Input
    LMFill(R(side + 396, 76, 344, 290), 0xe2e7f0, 12);
    LMFill(R(side + 397, 77, 342, 288), 0xffffff, 11);
    LMLabel(@"Table & Input Controls", side + 412, 90, 310, 14, YES, 0x1e2636);

    // Card 3: Preserved Content (Terminal + Document Paper + User Photo)
    LMFill(R(side + 20, 382, 720, 198), 0xe2e7f0, 12);
    LMFill(R(side + 21, 383, 718, 196), 0xffffff, 11);
    LMLabel(@"Preserved Content (Terminal, Document Paper, User Image)", side + 36, 396, 560, 14, YES, 0x1e2636);

    // Terminal canvas (0x141820 MUST stay dark in both light & dark modes)
    NSRect termR = R(side + 36, 424, 240, 138);
    LMFill(termR, 0x141820, 8);
    NSDictionary *tWhite = [NSDictionary dictionaryWithObjectsAndKeys:
        [NSFont userFixedPitchFontOfSize:11], NSFontAttributeName, LMRawColor(0xe6edf5), NSForegroundColorAttributeName, nil];
    NSDictionary *tGreen = [NSDictionary dictionaryWithObjectsAndKeys:
        [NSFont userFixedPitchFontOfSize:11], NSFontAttributeName, LMRawColor(0x57e389), NSForegroundColorAttributeName, nil];
    NSDictionary *tAmber = [NSDictionary dictionaryWithObjectsAndKeys:
        [NSFont userFixedPitchFontOfSize:11], NSFontAttributeName, LMRawColor(0xf8e45c), NSForegroundColorAttributeName, nil];
    [@"lumen@host:~$ " drawAtPoint:NSMakePoint(NSMinX(termR) + 10, NSMinY(termR) + 12) withAttributes:tGreen];
    [@"uname -s" drawAtPoint:NSMakePoint(NSMinX(termR) + 104, NSMinY(termR) + 12) withAttributes:tWhite];
    [@"Linux (ANSI preserved)" drawAtPoint:NSMakePoint(NSMinX(termR) + 10, NSMinY(termR) + 32) withAttributes:tWhite];
    [@"WARN: untouched canvas" drawAtPoint:NSMakePoint(NSMinX(termR) + 10, NSMinY(termR) + 52) withAttributes:tAmber];

    // Document paper (explicit white paper + black ink preserved)
    NSRect docR = R(side + 292, 424, 232, 138);
    [LMRawColor(0xd0d6e0) setFill];
    [[NSBezierPath bezierPathWithRoundedRect:docR xRadius:7 yRadius:7] fill];
    [LMRawColor(0xffffff) setFill];
    [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(docR, 1, 1) xRadius:6 yRadius:6] fill];
    NSDictionary *dTitle = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(13, YES), NSFontAttributeName, LMRawColor(0x111111), NSForegroundColorAttributeName, nil];
    NSDictionary *dBody = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(11, NO), NSFontAttributeName, LMRawColor(0x222222), NSForegroundColorAttributeName, nil];
    [@"FieldNotes.rtf" drawAtPoint:NSMakePoint(NSMinX(docR) + 12, NSMinY(docR) + 12) withAttributes:dTitle];
    [@"Document paper stays\nwhite with dark ink." drawInRect:R(NSMinX(docR) + 12, NSMinY(docR) + 36, 208, 80) withAttributes:dBody];

    // User image frame label
    LMLabel(@"User image", side + 542, 424, 140, 11, YES, 0x636e82);
}
@end

int main(int argc, char **argv) {
    if (argc < 3) {
        fprintf(stderr, "Usage: %s <Lumen.theme> <LumenHeader.bundle> [stateFile]\n", argv[0]);
        return 2;
    }
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [[NSUserDefaults standardUserDefaults] registerDefaults:
        [NSDictionary dictionaryWithObject:@"YES" forKey:@"GSSuppressAppIcon"]];
    [NSApplication sharedApplication];

    GSTheme *lumen = [[GSTheme loadThemeNamed:[NSString stringWithUTF8String:argv[1]]] retain];
    if (!lumen) { fprintf(stderr, "Failed to load theme\n"); return 3; }
    [GSTheme setTheme:lumen];

    NSWindow *win = [[NSWindow alloc] initWithContentRect:R(40, 40, 980, 600)
        styleMask:NSTitledWindowMask | NSClosableWindowMask | NSMiniaturizableWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    [win setTitle:@"Lumen Appearance Showcase"];

    ShowcaseSurface *surface = [[[ShowcaseSurface alloc] initWithFrame:R(0, 0, 980, 600)] autorelease];
    [win setContentView:surface];

    // Attach unified LumenHeader from isolated bundle
    Class hdr = [[NSBundle bundleWithPath:[NSString stringWithUTF8String:argv[2]]] principalClass];
    if (hdr) [hdr attachTo:surface title:@"Showcase" menuX:196];

    CGFloat side = 220;
    // Card 1 controls
    NSButton *primary = [[[NSButton alloc] initWithFrame:R(side + 36, 122, 102, 34)] autorelease];
    [primary setTitle:@"Primary"];
    [primary setKeyEquivalent:@"\r"]; // plain title — theme guarantees white-on-accent!
    [surface addSubview:primary];

    NSButton *secondary = [[[NSButton alloc] initWithFrame:R(side + 148, 122, 104, 34)] autorelease];
    [secondary setTitle:@"Secondary"];
    [surface addSubview:secondary];

    NSButton *disabled = [[[NSButton alloc] initWithFrame:R(side + 262, 122, 98, 34)] autorelease];
    [disabled setTitle:@"Disabled"];
    [disabled setEnabled:NO];
    [surface addSubview:disabled];

    NSButton *chkOn = [[[NSButton alloc] initWithFrame:R(side + 36, 168, 140, 26)] autorelease];
    [chkOn setButtonType:NSSwitchButton]; [chkOn setTitle:@"Checked"]; [chkOn setState:NSOnState];
    [surface addSubview:chkOn];

    NSButton *chkOff = [[[NSButton alloc] initWithFrame:R(side + 186, 168, 140, 26)] autorelease];
    [chkOff setButtonType:NSSwitchButton]; [chkOff setTitle:@"Unchecked"]; [chkOff setState:NSOffState];
    [surface addSubview:chkOff];

    NSButton *radOn = [[[NSButton alloc] initWithFrame:R(side + 36, 200, 140, 26)] autorelease];
    [radOn setButtonType:NSRadioButton]; [radOn setTitle:@"Selected"]; [radOn setState:NSOnState];
    [surface addSubview:radOn];

    NSSwitch *swOn = [[[NSSwitch alloc] initWithFrame:R(side + 190, 201, 44, 24)] autorelease];
    [swOn setEnabled:YES]; [swOn setState:NSOnState];
    [surface addSubview:swOn];

    NSSwitch *swOff = [[[NSSwitch alloc] initWithFrame:R(side + 246, 201, 44, 24)] autorelease];
    [swOff setEnabled:YES]; [swOff setState:NSOffState];
    [surface addSubview:swOff];

    NSSegmentedControl *seg = [[[NSSegmentedControl alloc] initWithFrame:R(side + 36, 238, 324, 34)] autorelease];
    [seg setSegmentCount:3];
    [seg setLabel:@"Light" forSegment:0]; [seg setWidth:108 forSegment:0];
    [seg setLabel:@"Auto" forSegment:1];  [seg setWidth:108 forSegment:1];
    [seg setLabel:@"Dark" forSegment:2];  [seg setWidth:108 forSegment:2];
    [seg setSelectedSegment:1];
    [surface addSubview:seg];

    NSSlider *slider = [[[NSSlider alloc] initWithFrame:R(side + 36, 286, 324, 24)] autorelease];
    [slider setMaxValue:100]; [slider setDoubleValue:68];
    [surface addSubview:slider];

    NSProgressIndicator *prog = [[[NSProgressIndicator alloc] initWithFrame:R(side + 36, 322, 260, 10)] autorelease];
    [prog setIndeterminate:NO]; [prog setMaxValue:100]; [prog setDoubleValue:68];
    [surface addSubview:prog];

    NSStepper *step = [[[NSStepper alloc] initWithFrame:R(side + 318, 312, 26, 34)] autorelease];
    [surface addSubview:step];

    // Card 2 controls
    NSTextField *tf = [[[NSTextField alloc] initWithFrame:R(side + 412, 122, 210, 34)] autorelease];
    [tf setStringValue:@"Editable text field"];
    [surface addSubview:tf];

    NSPopUpButton *pop = [[[NSPopUpButton alloc] initWithFrame:R(side + 630, 122, 94, 34)] autorelease];
    [pop addItemsWithTitles:[NSArray arrayWithObjects:@"Sort", @"Date", @"Size", nil]];
    [surface addSubview:pop];

    NSScrollView *sc = [[[NSScrollView alloc] initWithFrame:R(side + 412, 168, 312, 130)] autorelease];
    [sc setHasVerticalScroller:YES]; [sc setBorderType:NSBezelBorder];
    NSTableView *tv = [[[NSTableView alloc] initWithFrame:(NSRect){NSZeroPoint, [sc contentSize]}] autorelease];
    [tv setRowHeight:24];
    NSTableColumn *c1 = [[[NSTableColumn alloc] initWithIdentifier:@"Item"] autorelease];
    [[c1 headerCell] setStringValue:@"Component"]; [c1 setWidth:210]; [c1 setEditable:NO];
    NSTableColumn *c2 = [[[NSTableColumn alloc] initWithIdentifier:@"Status"] autorelease];
    [[c2 headerCell] setStringValue:@"State"]; [c2 setWidth:80]; [c2 setEditable:NO];
    [tv addTableColumn:c1]; [tv addTableColumn:c2];
    [tv setDataSource:surface]; [tv reloadData];
    [tv selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
    [sc setDocumentView:tv];
    [surface addSubview:sc];

    NSColorWell *well = [[[NSColorWell alloc] initWithFrame:R(side + 412, 308, 54, 42)] autorelease];
    [well setColor:LMRawColor(0x9141ac)];
    [surface addSubview:well];

    NSLevelIndicator *lvl = [[[NSLevelIndicator alloc] initWithFrame:R(side + 480, 318, 244, 20)] autorelease];
    [[lvl cell] setLevelIndicatorStyle:NSDiscreteCapacityLevelIndicatorStyle];
    [lvl setMaxValue:8]; [lvl setWarningValue:6]; [lvl setCriticalValue:8]; [lvl setDoubleValue:5];
    [surface addSubview:lvl];

    // User image view in Card 3
    NSImageView *photo = [[[NSImageView alloc] initWithFrame:R(side + 542, 444, 160, 86)] autorelease];
    [photo setImage:makeSamplePhoto()];
    [surface addSubview:photo];

    [win makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];

    // Keep modeBadge synchronized on appearance notifications via performSelector
    // (run loop stays alive until terminated by test harness)
    if (argc > 3 && strcmp(argv[3], "--watch-badge") == 0) {
        // Simple polling loop for badge label only (visual clarity in screenshots)
        while (YES) {
            NSAutoreleasePool *ip = [NSAutoreleasePool new];
            LMAppearance ap = LMAppearanceCurrent();
            NSString *desc = [NSString stringWithFormat:@"%s #%06X %s",
                ap.dark ? "Dark" : "Light", ap.accent, ap.tinted ? "Tinted" : "Untinted"];
            [surface setModeBadge:desc];
            [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
                                     beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
            [ip drain];
        }
    } else {
        [NSApp run];
    }

    [win release];
    [lumen release];
    [pool drain];
    return 0;
}
