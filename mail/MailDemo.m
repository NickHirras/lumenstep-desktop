// SPDX-License-Identifier: GPL-2.0-or-later
// App-specific presentation for the offline Debian GNUMail 1.4 demo.
#import "../kit/LumenKit.h"
#import "../kit/LumenIcons.h"
#import "../kit/LumenPeople.h"
#import "../kit/LumenMotion.h"
#import "../kit/LumenBar.inc"
#import "../kit/LumenSelection.inc"
#import "../kit/LumenRowList.inc"
#import "../kit/LumenProgress.inc"
#import "../kit/LumenForm.inc"
#import "../kit/GoogleView.h"
#import <objc/runtime.h>
#import <Pantomime/CWMessage.h>
#import <Pantomime/CWFlags.h>
#import <Pantomime/CWFolder.h>
#import <Pantomime/CWInternetAddress.h>

static const CGFloat kDemoHeaderH = LMSizeHeader; // 48.0 unified LumenHeader
static const CGFloat kDemoSidebarW = 205.0;
static const CGFloat kDemoListX = 206.0;
static const CGFloat kDemoListW = 337.0;
static const CGFloat kDemoDivider2X = 543.0;
static const CGFloat kDemoReaderX = 544.0;
static const CGFloat kDemoListHeaderH = 40.0;
static const CGFloat kDemoRowH = 92.0;

@interface NSObject (GNUMailDemoAPI)
+ (NSArray *)allMailWindows;
- (void)updateDataView;
- (NSTableView *)dataView;
- (NSTextView *)textView;
- (CWFolder *)folder;
- (NSArray *)allMessages;
- (CWMessage *)selectedMessage;
- (id)mailHeaderCell;
- (void)deleteMessage:(id)sender;
- (void)replyToMessage:(id)sender;
@end

// Match the dock artwork in desktop/art.py using AppKit's bottom-up coordinates.
// Uses NSCustomImageRep so it renders cleanly in any graphics context (including
// NSAlert/GSAlertPanel on Wayland before any window has locked focus).
@interface MailIconDrawer : NSObject
+ (void)drawMailIcon:(id)rep;
@end
@implementation MailIconDrawer
+ (void)drawMailIcon:(id)rep {
    (void)rep;
    NSBezierPath *tile = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(1, 1, 50, 50)
                                                         xRadius:12 yRadius:12];
    NSGradient *blue = [[[NSGradient alloc] initWithStartingColor:LMRawColor(0x145de2)
                                                      endingColor:LMRawColor(0x56c6ff)] autorelease];
    [blue drawInBezierPath:tile angle:90];
    NSBezierPath *envelope = [NSBezierPath bezierPathWithRect:NSMakeRect(9, 14, 34, 23)];
    [envelope moveToPoint:NSMakePoint(9, 37)];
    [envelope lineToPoint:NSMakePoint(26, 23)];
    [envelope lineToPoint:NSMakePoint(43, 37)];
    [envelope setLineWidth:3];
    [envelope setLineJoinStyle:NSRoundLineJoinStyle];
    [[NSColor whiteColor] setStroke];
    [envelope stroke];
}
@end

static NSImage *mailIcon(void) {
    NSImage *image = [[[NSImage alloc] initWithSize:NSMakeSize(52, 52)] autorelease];
    [image setCacheMode:NSImageCacheNever];
    NSCustomImageRep *rep = [[[NSCustomImageRep alloc]
        initWithDrawSelector:@selector(drawMailIcon:) delegate:[MailIconDrawer class]] autorelease];
    [rep setSize:NSMakeSize(52, 52)];
    [image addRepresentation:rep];
    return image;
}

@interface NSPanel (GNUMailAlertAPI)
- (void)sizePanelToFit;
@end

static NSInteger (*origAlertRunModal)(id, SEL) = NULL;

static NSInteger lmAlertRunModal(id self, SEL _cmd) {
    NSButton *cancel = nil, *save = nil, *discard = nil;
    NSTextField *title = nil;
    if ([NSThread isMainThread]) {
        for (NSView *v in [[self contentView] subviews]) {
            if ([v isKindOfClass:[NSButton class]]) {
                NSButton *b = (NSButton *)v;
                if ([b tag] == NSAlertDefaultReturn && [[b title] isEqualToString:@"Cancel"]) cancel = b;
                else if ([b tag] == NSAlertAlternateReturn && [[b title] isEqualToString:@"Save in Drafts"]) save = b;
                else if ([b tag] == NSAlertOtherReturn && [[b title] isEqualToString:@"No"]) discard = b;
            } else if ([v isKindOfClass:[NSTextField class]] &&
                       [[(NSTextField *)v stringValue] isEqualToString:@"Closing..."]) {
                title = (NSTextField *)v;
            }
        }
    }
    if (!cancel || !save || !discard || !title) return origAlertRunModal(self, _cmd);

    [title setStringValue:@"Save this draft?"];
    [title sizeToFit];
    [save setTitle:@"Save Draft"];
    [save sizeToFit];
    [discard setTitle:@"Discard"];
    [discard sizeToFit];
    [cancel sizeToFit];
    [self sizePanelToFit];
    NSRect right = [cancel frame];
    [cancel setFrame:[save frame]];
    [save setFrame:right];

    NSCellImagePosition imagePosition = [cancel imagePosition];
    [cancel setImagePosition:NSNoImage];
    [cancel setKeyEquivalent:@"\033"];
    [cancel setKeyEquivalentModifierMask:0];
    [save setKeyEquivalent:@"\r"];
    [save setKeyEquivalentModifierMask:0];
    [save setImagePosition:NSNoImage];
    [save setNextKeyView:discard];
    [discard setNextKeyView:cancel];
    [cancel setNextKeyView:save];
    [self makeFirstResponder:save];

    NSInteger result;
    @try {
        result = origAlertRunModal(self, _cmd);
    } @finally {
        [save setKeyEquivalent:@""];
        [cancel setKeyEquivalent:@"\r"];
        [cancel setImagePosition:imagePosition];
    }
    return result;
}

static void installAlertHook(void) {
    Method m = class_getInstanceMethod(NSClassFromString(@"GSAlertPanel"), @selector(runModal));
    if (!m || origAlertRunModal) return;
    origAlertRunModal = (NSInteger (*)(id, SEL))method_getImplementation(m);
    method_setImplementation(m, (IMP)lmAlertRunModal);
}

static NSString *senderName(CWMessage *m) {
    CWInternetAddress *a = [m from];
    return [a personal] ?: [a address] ?: @"Unknown";
}
static NSString *stamp(CWMessage *m, NSString *format) {
    return [[m receivedDate] descriptionWithCalendarFormat:format timeZone:[NSTimeZone localTimeZone] locale:nil];
}

// The demo seed consists of small UTF-8, 8-bit plain text messages.
static NSString *preview(CWMessage *m) {
    NSData *data = [m rawSource];
    if (![data length] || [data length] > 65536) return nil;
    NSString *raw = [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
    raw = [raw stringByReplacingOccurrencesOfString:@"\r" withString:@""];
    NSRange split = [raw rangeOfString:@"\n\n"];
    if (!raw || split.location == NSNotFound) return nil;
    NSString *body = [raw substringFromIndex:NSMaxRange(split)];
    return [[body componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]] componentsJoinedByString:@" "];
}

// Line icons on a 20-point grid. Each pair is a vertex, -1 starts a new stroke.
enum {
    MailSymNone = -1,
    MailSymInbox = 0,
    MailSymDrafts,
    MailSymSent,
    MailSymTrash,
    MailSymArchive,
    MailSymProjects,
    MailSymReceipts,
    MailSymCompose,
    MailSymReply,
    MailSymForward,
    MailSymFlag,
    MailSymUnread,
    MailSymSettings,
    MailSymRefresh,
    MailSymCheck
};

static void drawMailSymbol(int which, NSRect box, NSColor *strokeColor, BOOL rtl) {
    if (which == MailSymNone || NSIsEmptyRect(box)) return;
    if (which == MailSymRefresh) {
        LMDrawIcon(LMIconRefresh, box, strokeColor, rtl);
        return;
    }
    if (which == MailSymTrash) {
        LMDrawIcon(LMIconTrash, box, strokeColor, rtl);
        return;
    }
    if (which == MailSymCheck) {
        LMDrawIcon(LMIconCheck, box, strokeColor, rtl);
        return;
    }
    static const int paths[][48] = {
        {2,11,5,4,15,4,18,11,18,16,2,16,2,11,7,11,8,13,12,13,13,11,18,11,-2}, // Inbox
        {5,2,12,2,16,6,16,18,5,18,5,2,-1,12,2,12,6,16,6,-1,8,10,13,10,-1,8,13,12,13,-2}, // Drafts
        {2,8,18,2,12,18,9,11,2,8,-1,9,11,18,2,-2}, // Sent
        {3,5,17,5,-1,8,3,12,3,-1,5,5,6,18,14,18,15,5,-1,9,8,9,15,-1,11,8,11,15,-2}, // Trash
        {2,3,18,3,18,7,2,7,2,3,-1,4,7,4,17,16,17,16,7,-1,8,10,12,10,-2}, // Archive
        {2,5,8,5,10,7,18,7,18,17,2,17,2,5,-2}, // Projects
        {2,5,8,5,10,7,18,7,18,17,2,17,2,5,-2}, // Receipts
        {10,4,3,4,3,17,16,17,16,10,-1,8,12,9,9,16,2,18,4,11,11,8,12,-2}, // Compose
        {8,4,2,10,8,16,-1,2,10,12,10,15,11,17,13,18,16,-2}, // Reply
        {12,4,18,10,12,16,-1,18,10,8,10,5,11,3,13,2,16,-2}, // Forward
        {4,18,4,3,8,2,13,4,17,3,17,12,13,13,8,11,4,12,-2}, // Flag
        {2,5,18,5,18,16,2,16,2,5,10,11,18,5,-2}, // Unread
        {2,6,6,6,-1,10,6,18,6,-1,6,4,10,4,10,8,6,8,6,4,-1,2,14,11,14,-1,15,14,18,14,-1,11,12,15,12,15,16,11,16,11,12,-2} // Settings
    };
    if (which < 0 || which > MailSymSettings) return;
    CGFloat scale = MIN(NSWidth(box), NSHeight(box)) / 20.0;
    BOOL mirror = rtl && (which == MailSymReply || which == MailSymForward);
    NSBezierPath *p = [NSBezierPath bezierPath];
    BOOL move = YES;
    for (const int *a = paths[which]; *a != -2;) {
        if (*a == -1) { move = YES; a++; continue; }
        CGFloat px = mirror ? (20.0 - a[0]) : a[0];
        NSPoint q = NSMakePoint(NSMidX(box) - 10.0 * scale + px * scale,
                                NSMidY(box) - 10.0 * scale + a[1] * scale);
        a += 2;
        if (move) [p moveToPoint:q]; else [p lineToPoint:q];
        move = NO;
    }
    [p setLineWidth:1.65 * scale];
    [p setLineJoinStyle:NSRoundLineJoinStyle];
    [p setLineCapStyle:NSRoundLineCapStyle];
    [strokeColor setStroke];
    [p stroke];
}

// ============================================================================
// MailActionButton: tactile LMBarButton with custom symbols & star-pop spring
// ============================================================================

@interface MailActionButton : LMBarButton {
@public
    int mailSymbol;
    BOOL starMode;
    BOOL starFilled;
    LMSpring starPop;
    NSTimeInterval starPopReq;
}
- (void)setMailSymbol:(int)sym;
- (void)setStarMode:(BOOL)isStar filled:(BOOL)filled animated:(BOOL)animated;
@end

@implementation MailActionButton
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        mailSymbol = MailSymNone;
        [self setFont:LMFont(13.0, NO)];
    }
    return self;
}
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (void)setMailSymbol:(int)sym {
    mailSymbol = sym;
    [self setNeedsDisplay:YES];
}
- (void)setStarMode:(BOOL)isStar filled:(BOOL)filled animated:(BOOL)animated {
    BOOL popped = isStar && filled && !starFilled && animated;
    starMode = isStar;
    starFilled = filled;
    if (popped) {
        if (LMReducedMotion()) {
            starPop = (LMSpring){0};
        } else {
            starPop.value = 1.0;
            starPop.velocity = 6.0;
            LMSpringTargetSpec(&starPop, 0.0, LMMotionNow(), LMSpringSpatialFast, NO);
        }
    } else if (!filled || LMReducedMotion()) {
        starPop = (LMSpring){0};
    }
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirtyRect {
    NSRect box = [self bounds];
    LMPalette p = LMPaletteCurrent();
    palette = p;
    BOOL enabled = [self isEnabled];
    BOOL activeState = marked || (starMode && starFilled);
    LMControlUpdate(&motion, self, enabled, hover, held || [[self cell] isHighlighted], activeState);
    if (LMSpringAdvance(&starPop, LMMotionNow())) LMRequestFrame(self, &starPopReq);

    NSRect face = NSInsetRect(box, LMStrokeFocus, LMStrokeFocus);
    CGFloat press = MAX(0.0, motion.press.value);
    CGFloat baseRadius = activeState ? LMRadiusControlSelected : LMRadiusControl;
    CGFloat activeRadius = activeState ? LMRadiusControl : LMRadiusControlPressed;
    CGFloat radius = LMInterpolateRadius(baseRadius, activeRadius, press);
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:face xRadius:radius yRadius:radius];

    unsigned surfaceHex = p.controlBg;
    if (primary && enabled) {
        surfaceHex = barDestructive ? p.critical : p.accentFill;
        [LMRawColor(surfaceHex) setFill];
        [path fill];
        if (motion.wash.value > 0.001) {
            [[[NSColor blackColor] colorWithAlphaComponent:motion.wash.value] setFill];
            [path fill];
        }
    } else if (starMode && starFilled && enabled) {
        surfaceHex = LMMixHex(p.controlBg, p.star, p.dark ? 0.20 : 0.14);
        [LMRawColor(surfaceHex) setFill];
        [path fill];
        if (motion.wash.value > 0.001) {
            [[LMRawColor(p.ink) colorWithAlphaComponent:motion.wash.value] setFill];
            [path fill];
        }
        unsigned rim = LMEnsureContrast(LMMixHex(p.outline, p.star, 0.55), p.headerBg, p.dark, 2.2);
        [LMRawColor(rim) setStroke];
        [path setLineWidth:LMStrokeRule];
        [path stroke];
    } else {
        if (barOutlined && !(marked && !hideSelectedBg)) {
            surfaceHex = enabled ? p.controlBg : p.disabledButtonBg;
            [LMRawColor(surfaceHex) setFill];
            [path fill];
        } else if (marked && !hideSelectedBg) {
            surfaceHex = p.accentSoft;
            [LMRawColor(surfaceHex) setFill];
            [path fill];
        }
        if (motion.wash.value > 0.001) {
            unsigned washHex = barDestructive ? p.critical : p.ink;
            [[LMRawColor(washHex) colorWithAlphaComponent:motion.wash.value] setFill];
            [path fill];
        }
        if (barOutlined && !(marked && !hideSelectedBg)) {
            unsigned edgeHex = !enabled ? p.disabledButtonBorder :
                (barDestructive ? LMMixHex(p.outline, p.critical, 0.42) : p.outline);
            [LMRawColor(edgeHex) setStroke];
            [path setLineWidth:LMStrokeRule];
            [path stroke];
        }
    }

    if ([[self window] isKeyWindow] && [[self window] firstResponder] == self) {
        NSBezierPath *ring = primary
            ? [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(box, 1, 1)
                xRadius:LMRadiusControl yRadius:LMRadiusControl]
            : path;
        [LMRawColor(primary ? p.ink : (barDestructive ? p.critical : p.accentFocus)) setStroke];
        [ring setLineWidth:LMStrokeFocus];
        [ring stroke];
    }

    unsigned inkHex = !enabled ? p.disabledText :
        primary ? p.onAccent :
        barDestructive ? p.critical :
        (starMode && starFilled) ? LMEnsureContrast(p.star, surfaceHex, p.dark, 4.5) :
        marked ? p.accentText : p.ink;
    NSColor *inkColor = LMRawColor(inkHex);

    BOOL rtl = LMViewIsRTL(self);
    CGFloat compress = 1.0 - (LMReducedMotion() ? 0.0 : LMSpringCompression * press);
    CGFloat popBoost = (starMode && !LMReducedMotion()) ? (0.22 * starPop.value) : 0.0;
    CGFloat glyphScale = MAX(0.76, MIN(1.30, compress + popBoost));
    NSString *title = [self title] ?: @"";
    BOOL hasSymbol = starMode || mailSymbol != MailSymNone || barIcon >= 0;

    if (hasSymbol && ![title length]) {
        CGFloat side = 18.0 * glyphScale;
        NSRect iconBox = NSMakeRect(NSMidX(box) - side / 2.0, NSMidY(box) - side / 2.0, side, side);
        if (starMode) LMDrawStar(iconBox, starFilled, p, surfaceHex);
        else if (barIcon >= 0) LMDrawIcon((LMIcon)barIcon, iconBox, inkColor, rtl);
        else drawMailSymbol(mailSymbol, iconBox, inkColor, rtl);
        return;
    }

    NSFont *font = LMFont([[self font] pointSize], primary || activeState);
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        font, NSFontAttributeName, inkColor, NSForegroundColorAttributeName, nil];
    CGFloat symSlot = hasSymbol ? 18.0 : 0.0;
    CGFloat symGap = (hasSymbol && [title length]) ? 6.0 : 0.0;
    NSString *fit = LMFit(title, MAX(0.0, NSWidth(face) - symSlot - symGap - 10.0), attrs);
    NSSize sz = [fit sizeWithAttributes:attrs];
    CGFloat totalW = symSlot + symGap + sz.width;
    CGFloat startX = round(NSMidX(box) - totalW / 2.0);

    if (hasSymbol) {
        NSRect slot = LMLogicalRect(box, NSMakeRect(startX, NSMidY(box) - 9.0, 18.0, 18.0), rtl);
        CGFloat side = 18.0 * glyphScale;
        NSRect iconBox = NSMakeRect(NSMidX(slot) - side / 2.0, NSMidY(slot) - side / 2.0, side, side);
        if (starMode) LMDrawStar(iconBox, starFilled, p, surfaceHex);
        else if (barIcon >= 0) LMDrawIcon((LMIcon)barIcon, iconBox, inkColor, rtl);
        else drawMailSymbol(mailSymbol, iconBox, inkColor, rtl);
    }
    if ([fit length]) {
        NSRect tr = LMLogicalRect(box,
            NSMakeRect(startX + symSlot + symGap, round(NSMidY(box) - sz.height / 2.0), sz.width, sz.height), rtl);
        [fit drawAtPoint:tr.origin withAttributes:attrs];
    }
}
@end

// ============================================================================
// Message List Motion Tracker (spring hover, press wash, traveling accent bar, star-pop)
// ============================================================================

@interface MailListState : NSObject {
@public
    NSTableView *table;
    NSInteger hoveredRow;
    NSInteger pressedRow;
    LMSpring hoverWash;
    LMSpring pressWash;
    LMSpring markY;
    BOOL markReady;
    CWMessage *poppedMessage;
    LMSpring starPop;
    NSTimeInterval requested;
    NSTrackingRectTag tracking;
}
- (void)attachToTable:(NSTableView *)tv;
- (void)refreshTracking;
- (void)updateHoverWithPoint:(NSPoint)pt active:(BOOL)active;
- (void)triggerStarPopForMessage:(CWMessage *)msg;
@end

static MailListState *sharedListState(NSTableView *tv, BOOL create) {
    static NSMutableDictionary *states = nil;
    if (!tv) return nil;
    if (!states) states = [[NSMutableDictionary alloc] init];
    NSValue *key = [NSValue valueWithPointer:tv];
    MailListState *st = [states objectForKey:key];
    if (!st && create) {
        st = [[[MailListState alloc] init] autorelease];
        [states setObject:st forKey:key];
        [st attachToTable:tv];
    }
    return st;
}

@implementation MailListState
- (id)init {
    if ((self = [super init])) {
        hoveredRow = -1;
        pressedRow = -1;
    }
    return self;
}
- (void)attachToTable:(NSTableView *)tv {
    table = tv;
    [self refreshTracking];
}
- (void)refreshTracking {
    if (!table) return;
    if (tracking) { [table removeTrackingRect:tracking]; tracking = 0; }
    if ([table window] && !NSIsEmptyRect([table visibleRect])) {
        tracking = [table addTrackingRect:[table visibleRect] owner:self userData:NULL assumeInside:NO];
    }
}
- (void)updateHoverWithPoint:(NSPoint)pt active:(BOOL)active {
    if (!table) return;
    NSInteger next = -1;
    if (active && [[table window] isKeyWindow] && ![LMReview activeIn:[table window]]) {
        NSInteger r = [table rowAtPoint:pt];
        if (r >= 0 && r < [table numberOfRows]) next = r;
    }
    if (next != hoveredRow) {
        hoveredRow = next;
        LMSpringTargetSpec(&hoverWash, next >= 0 ? LMOpacityHover : 0.0,
                           LMMotionNow(), LMSpringEffectsFast, LMReducedMotion());
        [table setNeedsDisplay:YES];
    }
}
- (void)mouseEntered:(NSEvent *)e {
    if (!table) return;
    [self updateHoverWithPoint:[table convertPoint:[e locationInWindow] fromView:nil] active:YES];
}
- (void)mouseMoved:(NSEvent *)e {
    if (!table) return;
    [self updateHoverWithPoint:[table convertPoint:[e locationInWindow] fromView:nil] active:YES];
}
- (void)mouseExited:(NSEvent *)e {
    [self updateHoverWithPoint:NSMakePoint(-1, -1) active:NO];
}
- (void)triggerStarPopForMessage:(CWMessage *)msg {
    poppedMessage = msg;
    if (!msg || LMReducedMotion()) {
        starPop = (LMSpring){0};
    } else {
        starPop.value = 1.0;
        starPop.velocity = 6.0;
        LMSpringTargetSpec(&starPop, 0.0, LMMotionNow(), LMSpringSpatialFast, NO);
    }
    [table setNeedsDisplay:YES];
}
@end

@interface ConversationCell : NSTextFieldCell
@end
@implementation ConversationCell
- (void)drawWithFrame:(NSRect)r inView:(NSView *)v {
    NSTableView *t = (NSTableView *)v;
    NSInteger row = [t rowAtPoint:NSMakePoint(NSMidX(r), NSMidY(r))];
    NSArray *messages = [[t dataSource] allMessages];
    if (row < 0 || row >= (NSInteger)[messages count]) return;

    LMPalette p = LMPaletteCurrent();
    CWMessage *m = [messages objectAtIndex:row];
    BOOL selected = [t isRowSelected:row];
    BOOL keyWin = [[t window] isKeyWindow];
    BOOL focused = keyWin && [[t window] firstResponder] == t;
    BOOL rtl = LMViewIsRTL(t);
    MailListState *st = sharedListState(t, YES);

    [LMRawColor(p.windowBg) setFill];
    NSRectFill(r);

    NSRect card = NSInsetRect(r, 5.0, 2.0);
    unsigned rowSurface = p.windowBg;
    if (selected) {
        LMCollectionDrawSelection(card, YES, focused, p);
        rowSurface = LMSelectionOnSurface(&p, p.windowBg, keyWin);
    }

    NSTimeInterval now = LMMotionNow();
    BOOL moving = NO;
    if (st) {
        if (!selected && row == st->hoveredRow && keyWin && ![LMReview activeIn:[t window]]) {
            moving |= LMSpringAdvance(&st->hoverWash, now);
            if (st->hoverWash.value > 0.001) {
                [[LMRawColor(p.ink) colorWithAlphaComponent:st->hoverWash.value] setFill];
                [[NSBezierPath bezierPathWithRoundedRect:card xRadius:LMRadiusSelection yRadius:LMRadiusSelection] fill];
            }
        }
        if (row == st->pressedRow) {
            moving |= LMSpringAdvance(&st->pressWash, now);
            if (st->pressWash.value > 0.001) {
                [[LMRawColor(p.ink) colorWithAlphaComponent:st->pressWash.value] setFill];
                [[NSBezierPath bezierPathWithRoundedRect:card xRadius:LMRadiusSelection yRadius:LMRadiusSelection] fill];
            }
        }
        if (selected) {
            BOOL snap = !st->markReady || !keyWin || LMReducedMotion();
            st->markReady = YES;
            LMSpringTargetSpatial(&st->markY, NSMinY(card), now, LMSpringSpatialDefault, 0.25, snap);
            moving |= LMSpringAdvance(&st->markY, now);
            if (keyWin) {
                CGFloat inset = LMSpace2;
                CGFloat barH = MAX(LMStrokeFocus * 2, NSHeight(card) - 2 * inset);
                CGFloat barX = rtl ? NSMaxX(card) - LMStrokeFocus - 2 : NSMinX(card) + 2;
                NSRect bar = NSMakeRect(barX, round(st->markY.value) + inset, LMStrokeFocus, barH);
                [LMRawColor(p.accentText) setFill];
                [[NSBezierPath bezierPathWithRoundedRect:bar xRadius:LMStrokeFocus / 2.0 yRadius:LMStrokeFocus / 2.0] fill];
            }
        }
        if (st->poppedMessage == m) {
            moving |= LMSpringAdvance(&st->starPop, now);
        }
        if (moving) LMRequestFrame(t, &st->requested);
    }

    if (!selected) {
        [LMRawColor(p.border) setFill];
        NSRectFill(LMLogicalRect(r, NSMakeRect(26, NSMaxY(r) - 1, MAX(0, NSWidth(r) - 36), 1), rtl));
    }

    CGFloat y = NSMinY(r), w = NSWidth(r);
    BOOL unread = ![[m flags] contain:PantomimeSeen];
    BOOL flagged = [[m flags] contain:PantomimeFlagged];
    BOOL showStar = flagged || (st && st->hoveredRow == row && keyWin);

    if (unread) {
        [LMRawColor(p.accentFill) setFill];
        NSRect dot = LMLogicalRect(r, NSMakeRect(13, y + 16, 8, 8), rtl);
        [[NSBezierPath bezierPathWithOvalInRect:dot] fill];
    }

    NSColor *inkColor = LMRawColor(p.ink);
    NSColor *mutedColor = LMRawColor(selected ? p.mutedStrong : p.muted);
    NSColor *dateColor = LMRawColor(unread ? p.accentText : p.muted);

    NSString *dateStr = stamp(m, @"%b %d") ?: @"";
    NSFont *dateFont = LMFont(12, unread);
    CGFloat dateW = ceil([dateStr sizeWithAttributes:[NSDictionary dictionaryWithObject:dateFont forKey:NSFontAttributeName]].width) + 2;
    LMDrawLabel(dateStr, LMLogicalRect(r, NSMakeRect(w - 14 - dateW, y + 11, dateW + 2, 18), rtl), dateFont, dateColor);

    LMDrawLabel(senderName(m), LMLogicalRect(r, NSMakeRect(27, y + 9, MAX(40, w - 48 - dateW), 20), rtl),
                LMFont(14.5, unread || selected), inkColor);

    CGFloat starReserve = showStar ? 24.0 : 0.0;
    NSString *subj = [m subject];
    LMDrawLabel([subj length] ? subj : @"(No subject)",
                LMLogicalRect(r, NSMakeRect(27, y + 30, MAX(40, w - 41 - starReserve), 19), rtl),
                LMFont(13, unread), inkColor);

    if (showStar) {
        CGFloat pop = (st && st->poppedMessage == m && !LMReducedMotion()) ? (0.24 * st->starPop.value) : 0.0;
        CGFloat side = 16.0 * MAX(0.8, MIN(1.30, 1.0 + pop));
        NSRect slot = LMLogicalRect(r, NSMakeRect(w - 30, y + 31, 16, 16), rtl);
        NSRect starBox = NSMakeRect(NSMidX(slot) - side / 2.0, NSMidY(slot) - side / 2.0, side, side);
        LMDrawStar(starBox, flagged, p, rowSurface);
    }

    NSString *line = preview(m) ?: @"";
    NSFont *prevFont = LMFont(12.5, NO);
    NSDictionary *attrs = [NSDictionary dictionaryWithObject:prevFont forKey:NSFontAttributeName];
    CGFloat maxLineW = MAX(40, w - 42);
    NSUInteger n = 0, space = 0;
    while (n < [line length] && n < 110 && [[line substringToIndex:n + 1] sizeWithAttributes:attrs].width < maxLineW) {
        if ([line characterAtIndex:n] == ' ') space = n;
        n++;
    }
    if (n < [line length] && space) n = space;
    LMDrawLabel([line substringToIndex:n], LMLogicalRect(r, NSMakeRect(27, y + 50, maxLineW, 18), rtl), prevFont, mutedColor);
    if (n < [line length]) {
        LMDrawLabel([line substringFromIndex:n + 1], LMLogicalRect(r, NSMakeRect(27, y + 67, maxLineW, 18), rtl), prevFont, mutedColor);
    }
}
@end

// Specialize only this window's attachment. GNUMail still builds and owns the
// message text, including its original header for copying and forwarding.
static NSSize headerSize(id cell, SEL cmd) {
    id c = [cell valueForKey:@"controller"];
    return NSMakeSize(MAX(100, NSWidth([[c textView] bounds]) - 56), 114);
}
static void drawHeader(id cell, SEL cmd, NSRect r, NSView *view) {
    CWMessage *m = [[cell valueForKey:@"controller"] selectedMessage];
    if (!m) return;
    LMPalette p = LMPaletteCurrent();
    BOOL rtl = LMViewIsRTL(view);
    CGFloat x = r.origin.x, y = r.origin.y + 6, w = NSWidth(r);
    NSString *name = senderName(m);
    BOOL flagged = [[m flags] contain:PantomimeFlagged];

    LMDrawPersonAvatar(name, nil, LMLogicalRect(r, NSMakeRect(x, y + 2, 44, 44), rtl));

    NSString *dateStr = stamp(m, @"%b %d, %Y  %H:%M") ?: @"";
    NSFont *dateFont = LMFont(12, NO);
    CGFloat dateW = ceil([dateStr sizeWithAttributes:[NSDictionary dictionaryWithObject:dateFont forKey:NSFontAttributeName]].width) + 2;
    CGFloat trailPad = flagged ? 24.0 : 0.0;
    if (flagged) {
        NSRect starSlot = LMLogicalRect(r, NSMakeRect(x + w - 18, y + 2, 17, 17), rtl);
        LMDrawStar(starSlot, YES, p, p.canvas);
    }
    LMDrawLabel(dateStr, LMLogicalRect(r, NSMakeRect(x + w - trailPad - dateW, y + 3, dateW + 2, 18), rtl),
                dateFont, LMRawColor(p.muted));

    LMDrawLabel(name, LMLogicalRect(r, NSMakeRect(x + 56, y + 1, MAX(60, w - 68 - dateW - trailPad), 22), rtl),
                LMFont(15.5, YES), LMRawColor(p.ink));

    CWInternetAddress *to = [[m recipients] firstObject];
    NSString *toStr = [NSString stringWithFormat:@"To:  %@", [to personal] ?: [to address] ?: @"—"];
    LMDrawLabel(toStr, LMLogicalRect(r, NSMakeRect(x + 56, y + 24, MAX(60, w - 60), 19), rtl),
                LMFont(13, NO), LMRawColor(p.muted));

    NSString *subj = [m subject];
    LMDrawLabel([subj length] ? subj : @"(No subject)",
                LMLogicalRect(r, NSMakeRect(x, y + 58, w, 26), rtl),
                LMFont(19, YES), LMRawColor(p.ink));

    [LMRawColor(p.border) setFill];
    NSRectFill(NSMakeRect(x, y + 95, w, 1));
}
static void customizeHeader(id cell) {
    static Class headerCls = Nil;
    if (!cell) return;
    if (!headerCls) {
        Class base = object_getClass(cell);
        headerCls = objc_allocateClassPair(base, "LumenMessageHeader", 0);
        SEL size = @selector(cellSize), draw = @selector(drawWithFrame:inView:);
        class_addMethod(headerCls, size, (IMP)headerSize, method_getTypeEncoding(class_getInstanceMethod(base, size)));
        class_addMethod(headerCls, draw, (IMP)drawHeader, method_getTypeEncoding(class_getInstanceMethod(base, draw)));
        objc_registerClassPair(headerCls);
    }
    object_setClass(cell, headerCls);
}

// ============================================================================
// MailFolderList: LMRowList sidebar with spring hover & traveling accent bar
// ============================================================================

@class MailSurface;

@interface MailFolderList : LMRowList {
@public
    MailSurface *owner;
    NSArray *folderNames;
    NSArray *folderSymbols;
    NSString *activeFolder;
    NSUInteger activeUnread;
    NSUInteger pressedIndex;
    LMSpring pressWash;
    NSTimeInterval pressReq;
}
- (id)initWithFrame:(NSRect)frame surface:(MailSurface *)surface;
- (void)syncActiveFolder:(NSString *)name unread:(NSUInteger)unread;
@end

@interface MailSurface : NSView {
@public
    id controller;
    NSOutlineView *outline;
    NSScrollView *list, *reader;
    NSSearchField *search;
    MailFolderList *folderList;
    MailActionButton *prefsBtn, *refreshBtn, *composeBtn, *replyBtn, *forwardBtn, *flagBtn, *unreadBtn, *deleteBtn;
    LMProgress *syncProgress;
    NSString *folderName;
    BOOL loadingFolder;
    CWMessage *pendingDeleteMessage;
    LMSpring emptyNudge;
    NSTimeInterval nudgeReq;
}
- (void)install:(id)c;
- (void)openFolderNamed:(NSString *)name;
- (void)applyTheme;
- (void)restyleReaderText;
- (void)refresh;
@end

@implementation MailFolderList
- (id)initWithFrame:(NSRect)frame surface:(MailSurface *)surface {
    if ((self = [super initWithFrame:frame])) {
        owner = surface;
        pressedIndex = NSNotFound;
        folderNames = [[NSArray alloc] initWithObjects:
            @"Inbox", @"Drafts", @"Sent", @"Trash", @"Archive", @"Projects", @"Receipts", nil];
        folderSymbols = [[NSArray alloc] initWithObjects:
            [NSNumber numberWithInt:MailSymInbox],
            [NSNumber numberWithInt:MailSymDrafts],
            [NSNumber numberWithInt:MailSymSent],
            [NSNumber numberWithInt:MailSymTrash],
            [NSNumber numberWithInt:MailSymArchive],
            [NSNumber numberWithInt:MailSymProjects],
            [NSNumber numberWithInt:MailSymReceipts], nil];
        [self setTracksHoveredRow:YES];
        [self publishRows:folderNames selected:@"Inbox"];
    }
    return self;
}
- (void)dealloc {
    [folderNames release];
    [folderSymbols release];
    [activeFolder release];
    [super dealloc];
}
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (NSString *)accessibilityLabel { return @"Mailboxes"; }
- (NSRect)rectForRow:(NSUInteger)i {
    if (i >= [folderNames count]) return NSZeroRect;
    CGFloat y = 38.0 + i * 36.0 + (i >= 5 ? 38.0 : 0.0);
    return NSMakeRect(8.0, y, MAX(0.0, NSWidth([self bounds]) - 16.0), 34.0);
}
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    if (i >= [folderNames count]) return nil;
    NSString *name = [folderNames objectAtIndex:i];
    if ([name isEqualToString:activeFolder] && activeUnread > 0) {
        return [NSString stringWithFormat:@"%@, %lu unread", name, (unsigned long)activeUnread];
    }
    return name;
}
- (BOOL)selectRow:(NSUInteger)i {
    if (i >= [folderNames count]) return NO;
    [owner openFolderNamed:[folderNames objectAtIndex:i]];
    return YES;
}
- (BOOL)activateRow:(NSUInteger)i {
    return [self selectRow:i];
}
- (void)syncActiveFolder:(NSString *)name unread:(NSUInteger)unread {
    if (name && ![name isEqualToString:activeFolder]) {
        [activeFolder release];
        activeFolder = [name copy];
    }
    activeUnread = unread;
    [self publishRows:folderNames selected:activeFolder];
    [self setNeedsDisplay:YES];
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSUInteger hit = NSNotFound;
    for (NSUInteger i = 0; i < [folderNames count]; i++) {
        if (NSPointInRect(p, [self rectForRow:i])) { hit = i; break; }
    }
    if (hit == NSNotFound) return;
    pressedIndex = hit;
    LMSpringTargetSpec(&pressWash, LMOpacityPressed, LMMotionNow(), LMSpringEffectsFast, LMReducedMotion());
    [self setNeedsDisplay:YES];
}
- (void)mouseDragged:(NSEvent *)event {
    if (pressedIndex == NSNotFound) return;
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    BOOL inside = NSPointInRect(p, [self rectForRow:pressedIndex]);
    LMSpringTargetSpec(&pressWash, inside ? LMOpacityPressed : 0.0, LMMotionNow(), LMSpringEffectsFast, LMReducedMotion());
    [self setNeedsDisplay:YES];
}
- (void)mouseUp:(NSEvent *)event {
    if (pressedIndex == NSNotFound) return;
    NSUInteger target = pressedIndex;
    pressedIndex = NSNotFound;
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    LMSpringTargetSpec(&pressWash, 0.0, LMMotionNow(), LMSpringEffectsFast, LMReducedMotion());
    [self setNeedsDisplay:YES];
    if (NSPointInRect(p, [self rectForRow:target])) {
        [self selectRow:target];
    }
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    NSRect bounds = [self bounds];
    CGFloat w = NSWidth(bounds);
    BOOL rtl = LMViewIsRTL(self);

    [LMRawColor(p.sidebarBg) setFill];
    NSRectFill(bounds);

    NSFont *secFont = LMFont(11.0, YES);
    NSColor *secColor = LMRawColor(p.muted);
    LMDrawLabel(@"FAVORITES", LMLogicalRect(bounds, NSMakeRect(18, 14, w - 36, 16), rtl), secFont, secColor);
    LMDrawLabel(@"ON MY COMPUTER", LMLogicalRect(bounds, NSMakeRect(18, 232, w - 36, 16), rtl), secFont, secColor);

    BOOL pressMoving = LMSpringAdvance(&pressWash, LMMotionNow());
    if (pressMoving) LMRequestFrame(self, &pressReq);

    for (NSUInteger i = 0; i < [folderNames count]; i++) {
        NSRect row = [self rectForRow:i];
        [self drawSelectionForRow:i inRect:row];

        if (i == pressedIndex && pressWash.value > 0.001) {
            [[LMRawColor(p.ink) colorWithAlphaComponent:pressWash.value] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:row xRadius:LMRadiusSelection yRadius:LMRadiusSelection] fill];
        }

        NSString *title = [folderNames objectAtIndex:i];
        BOOL selected = [title isEqualToString:activeFolder];
        int sym = [[folderSymbols objectAtIndex:i] intValue];

        NSRect iconBox = LMLogicalRect(bounds, NSMakeRect(NSMinX(row) + 10, NSMidY(row) - 9, 18, 18), rtl);
        drawMailSymbol(sym, iconBox, LMRawColor(selected ? p.accentText : p.mutedStrong), rtl);

        NSUInteger badge = selected ? activeUnread : 0;
        CGFloat badgeReserve = 0.0;
        if (badge > 0) {
            NSString *bStr = badge > 99 ? @"99+" : [NSString stringWithFormat:@"%lu", (unsigned long)badge];
            NSFont *bFont = LMFont(11.0, YES);
            NSDictionary *bAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
                bFont, NSFontAttributeName, LMRawColor(p.accentText), NSForegroundColorAttributeName, nil];
            NSSize bSz = [bStr sizeWithAttributes:bAttrs];
            CGFloat pillW = MAX(22.0, ceil(bSz.width) + 12.0);
            NSRect pill = LMLogicalRect(bounds, NSMakeRect(NSMaxX(row) - 8 - pillW, NSMidY(row) - 9, pillW, 18), rtl);
            [LMRawColor(selected ? p.controlBg : p.accentSoft) setFill];
            [[NSBezierPath bezierPathWithRoundedRect:pill xRadius:9 yRadius:9] fill];
            [bStr drawAtPoint:NSMakePoint(round(NSMidX(pill) - bSz.width / 2.0),
                                          round(NSMidY(pill) - bSz.height / 2.0))
               withAttributes:bAttrs];
            badgeReserve = pillW + 10.0;
        }

        NSRect labelRect = LMLogicalRect(bounds,
            NSMakeRect(NSMinX(row) + 35, NSMidY(row) - 9, MAX(40, NSWidth(row) - 43 - badgeReserve), 20), rtl);
        LMDrawLabel(title, labelRect, LMFont(13.5, selected), LMRawColor(p.ink));
    }
}
@end

// ============================================================================
// Hook GNUMail table mouseDown for row star-toggle & press wash
// ============================================================================

static void (*origTableMouseDown)(id, SEL, NSEvent *) = NULL;
static NSHashTable *hookedTables = NULL;

@interface NSView (MailSurfaceLookup)
- (MailSurface *)enclosingMailSurface;
@end
@implementation NSView (MailSurfaceLookup)
- (MailSurface *)enclosingMailSurface {
    for (NSView *v = self; v; v = [v superview]) {
        if ([v isKindOfClass:[MailSurface class]]) return (MailSurface *)v;
    }
    return nil;
}
@end

static void lmTableMouseDown(id self, SEL _cmd, NSEvent *event) {
    NSTableView *tv = (NSTableView *)self;
    MailSurface *surface = [tv enclosingMailSurface];
    if (!surface) {
        origTableMouseDown(self, _cmd, event);
        return;
    }
    if ([LMReview activeIn:[tv window]]) return;

    NSPoint p = [tv convertPoint:[event locationInWindow] fromView:nil];
    NSInteger row = [tv rowAtPoint:p];
    MailListState *st = sharedListState(tv, YES);
    NSArray *messages = [[tv dataSource] allMessages];

    if (row >= 0 && row < (NSInteger)[messages count]) {
        NSRect rowRect = [tv rectOfRow:row];
        BOOL rtl = LMViewIsRTL(tv);
        NSRect starHit = LMLogicalRect(rowRect, NSMakeRect(NSMaxX(rowRect) - 38, NSMinY(rowRect) + 24, 32, 28), rtl);
        if (NSPointInRect(p, starHit)) {
            [tv selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)row] byExtendingSelection:NO];
            CWMessage *m = [messages objectAtIndex:(NSUInteger)row];
            CWFlags *flags = [m flags];
            if (flags) {
                BOOL willFlag = ![flags contain:PantomimeFlagged];
                [surface->flagBtn setTag:willFlag ? 1 : 2];
                [surface->controller performSelector:@selector(markMessageAsFlaggedOrUnflagged:) withObject:surface->flagBtn];
                if (willFlag && st) [st triggerStarPopForMessage:m];
                [surface refresh];
                NSLog(@"Flagged: %d", [[m flags] contain:PantomimeFlagged]);
                return;
            }
        }
        if (st) {
            st->pressedRow = row;
            LMSpringTargetSpec(&st->pressWash, LMOpacityPressed, LMMotionNow(), LMSpringEffectsFast, LMReducedMotion());
            [tv setNeedsDisplay:YES];
        }
    }

    origTableMouseDown(self, _cmd, event);

    if (st && st->pressedRow >= 0) {
        st->pressedRow = -1;
        LMSpringTargetSpec(&st->pressWash, 0.0, LMMotionNow(), LMSpringEffectsFast, LMReducedMotion());
        [tv setNeedsDisplay:YES];
    }
}

static void installTableHookFor(NSTableView *tv) {
    if (!tv) return;
    if (!hookedTables) hookedTables = [[NSHashTable alloc] initWithOptions:NSPointerFunctionsOpaqueMemory capacity:4];
    [hookedTables addObject:tv];
    if (origTableMouseDown) return;
    Method m = class_getInstanceMethod([tv class], @selector(mouseDown:));
    if (m) {
        origTableMouseDown = (void (*)(id, SEL, NSEvent *))method_getImplementation(m);
        method_setImplementation(m, (IMP)lmTableMouseDown);
    }
}

// ============================================================================
// MailSurface: 48px unified LumenHeader + 3-column expressive reader
// ============================================================================

@implementation MailSurface
- (BOOL)isFlipped { return YES; }
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [folderName release];
    [super dealloc];
}

- (MailActionButton *)makeAction:(int)symbol title:(NSString *)title tip:(NSString *)tip
                         primary:(BOOL)prim destructive:(BOOL)dest target:(id)tgt action:(SEL)act {
    MailActionButton *b = [[[MailActionButton alloc] initWithFrame:NSZeroRect] autorelease];
    [b setMailSymbol:symbol];
    [b setPrimary:prim];
    [b setOutlined:!prim];
    [b setDestructive:dest];
    [b configure:tip ?: title label:title selected:NO palette:LMPaletteCurrent()];
    [b setToolTip:tip ?: title];
    [b setTarget:tgt];
    [b setAction:act];
    [self addSubview:b];
    return b;
}

- (void)restyleReaderText {
    NSTextView *tv = [controller textView];
    if (![tv isKindOfClass:[NSTextView class]]) return;
    LMPalette p = LMPaletteCurrent();
    NSColor *canvas = LMRawColor(p.canvas);
    NSColor *ink = LMRawColor(p.ink);
    NSColor *muted = LMRawColor(p.muted);
    NSColor *linkColor = LMRawColor(p.accentText);

    [tv setDrawsBackground:YES];
    [tv setBackgroundColor:canvas];
    [tv setTextColor:ink];
    if ([tv respondsToSelector:@selector(setInsertionPointColor:)]) [tv setInsertionPointColor:ink];
    LMConfigureTextViewLinks(tv, p);

    NSTextStorage *ts = [tv textStorage];
    NSUInteger len = [ts length];
    if (len > 0) {
        NSString *str = [ts string];
        [ts beginEditing];
        NSUInteger pos = 0;
        while (pos < len) {
            NSRange lineRange = [str lineRangeForRange:NSMakeRange(pos, 0)];
            if (lineRange.length == 0) break;
            NSString *lineStr = [str substringWithRange:lineRange];
            NSString *trimmed = [lineStr stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
            BOOL isQuote = [trimmed hasPrefix:@">"];
            [ts addAttribute:NSForegroundColorAttributeName value:(isQuote ? muted : ink) range:lineRange];
            pos = NSMaxRange(lineRange);
        }
        pos = 0;
        while (pos < len) {
            NSRange eff = NSMakeRange(0, 0);
            id linkVal = [ts attribute:NSLinkAttributeName atIndex:pos effectiveRange:&eff];
            if (eff.length == 0) break;
            if (linkVal) {
                [ts addAttribute:NSForegroundColorAttributeName value:linkColor range:eff];
                [ts addAttribute:NSUnderlineStyleAttributeName value:[NSNumber numberWithInt:NSUnderlineStyleSingle] range:eff];
            }
            pos = NSMaxRange(eff);
        }
        // Detect plain URLs in message body so dark-mode link contrast (>=4.5:1) always holds.
        NSArray *schemes = [NSArray arrayWithObjects:@"https://", @"http://", nil];
        for (NSString *scheme in schemes) {
            NSRange searchRange = NSMakeRange(0, len);
            while (searchRange.length > 0) {
                NSRange hit = [str rangeOfString:scheme options:NSCaseInsensitiveSearch range:searchRange];
                if (hit.location == NSNotFound) break;
                NSUInteger end = NSMaxRange(hit);
                while (end < len) {
                    unichar ch = [str characterAtIndex:end];
                    if (ch <= 0x20 || ch == '<' || ch == '>' || ch == '"' || ch == '\'' || ch == ')') break;
                    end++;
                }
                while (end > NSMaxRange(hit)) {
                    unichar tail = [str characterAtIndex:end - 1];
                    if (tail == '.' || tail == ',' || tail == ';' || tail == ':') end--;
                    else break;
                }
                if (end > NSMaxRange(hit)) {
                    NSRange urlRange = NSMakeRange(hit.location, end - hit.location);
                    NSString *urlText = [str substringWithRange:urlRange];
                    NSURL *u = [NSURL URLWithString:urlText];
                    if (u) [ts addAttribute:NSLinkAttributeName value:u range:urlRange];
                    [ts addAttribute:NSForegroundColorAttributeName value:linkColor range:urlRange];
                    [ts addAttribute:NSUnderlineStyleAttributeName value:[NSNumber numberWithInt:NSUnderlineStyleSingle] range:urlRange];
                }
                searchRange = NSMakeRange(end, len - end);
            }
        }
        [ts endEditing];
    }
    [tv setNeedsDisplay:YES];
}

- (void)applyTheme {
    LMAppearanceRefresh();
    LMPalette p = LMPaletteCurrent();
    NSColor *winBg = LMRawColor(p.windowBg);
    NSColor *canvasBg = LMRawColor(p.canvas);
    NSColor *ctrlBg = LMRawColor(p.controlBg);
    NSColor *ink = LMRawColor(p.ink);

    if ([self window]) [[self window] setBackgroundColor:winBg];

    if (list) {
        [list setDrawsBackground:YES];
        [list setBackgroundColor:winBg];
        [[list contentView] setDrawsBackground:YES];
        [[list contentView] setBackgroundColor:winBg];
        [list setNeedsDisplay:YES];
    }
    NSTableView *tv = [controller dataView];
    if (tv) {
        [tv setBackgroundColor:winBg];
        [tv setNeedsDisplay:YES];
    }
    if (reader) {
        [reader setDrawsBackground:YES];
        [reader setBackgroundColor:canvasBg];
        [[reader contentView] setDrawsBackground:YES];
        [[reader contentView] setBackgroundColor:canvasBg];
        [reader setNeedsDisplay:YES];
    }
    if (search) {
        [search setFont:LMFont(13.0, NO)];
        [search setDrawsBackground:YES];
        [search setBackgroundColor:ctrlBg];
        [search setTextColor:ink];
        LMSyncTextFieldEditor(search);
        [search setNeedsDisplay:YES];
    }

    for (MailActionButton *b in [NSArray arrayWithObjects:
            prefsBtn, refreshBtn, composeBtn, replyBtn, forwardBtn, flagBtn, unreadBtn, deleteBtn, nil]) {
        if (b) [b configure:[b toolTip] ?: [b command] label:[b title] selected:NO palette:p];
    }

    [self restyleReaderText];
    [folderList setNeedsDisplay:YES];
    [self setNeedsDisplay:YES];
}

- (void)appearanceChanged:(NSNotification *)n {
    [self applyTheme];
}

- (void)refresh {
    LMPalette p = LMPaletteCurrent();
    NSString *name = [[[controller folder] name] lastPathComponent];
    if (name && ![name isEqualToString:folderName]) {
        [folderName release];
        folderName = [name copy];
    }
    NSUInteger unread = [[controller folder] numberOfUnreadMessages];
    [folderList syncActiveFolder:folderName ?: @"Inbox" unread:unread];

    NSUInteger count = [[controller allMessages] count];
    [list setHidden:(count == 0)];

    CWMessage *sel = [controller selectedMessage];
    BOOL hasSel = (sel != nil);
    BOOL isFlagged = hasSel && [[sel flags] contain:PantomimeFlagged];
    BOOL isUnread = hasSel && ![[sel flags] contain:PantomimeSeen];

    [replyBtn setEnabled:hasSel];
    [forwardBtn setEnabled:hasSel];
    [flagBtn setEnabled:hasSel];
    [unreadBtn setEnabled:hasSel];
    [deleteBtn setEnabled:hasSel];

    BOOL wide = NSWidth([self bounds]) >= 1140.0;
    [flagBtn setStarMode:YES filled:isFlagged animated:NO];
    [flagBtn configure:isFlagged ? @"Unstar Message" : @"Toggle Flag"
                 label:wide ? (isFlagged ? @"Starred" : @"Star") : @""
              selected:isFlagged palette:p];
    [unreadBtn setMailSymbol:isUnread ? MailSymCheck : MailSymUnread];
    [unreadBtn configure:isUnread ? @"Mark Read" : @"Toggle Read"
                   label:@"" selected:NO palette:p];

    MailListState *st = sharedListState([controller dataView], YES);
    if (st) [st refreshTracking];

    [self restyleReaderText];
    [self setNeedsDisplay:YES];
    [[controller dataView] setNeedsDisplay:YES];
}

- (void)changed:(NSNotification *)n {
    if ([n object] == search) LMSyncTextFieldEditor(search);
    [self performSelector:@selector(refresh) withObject:nil afterDelay:0.04];
}

- (void)finishManualSync {
    loadingFolder = NO;
    [syncProgress setWorkingDelayed:NO];
    [self refresh];
}

- (void)refreshMailbox:(id)sender {
    if ([LMReview activeIn:[self window]]) return;
    loadingFolder = YES;
    [syncProgress setCompleted:0 total:0 label:@"Checking mailbox"];
    [syncProgress setActive:YES];
    [syncProgress setWorking:YES];
    [controller updateDataView];
    [self refresh];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(finishManualSync) object:nil];
    [self performSelector:@selector(finishManualSync) withObject:nil afterDelay:0.42];
}

- (void)toggle:(MailActionButton *)sender {
    if ([LMReview activeIn:[self window]]) return;
    BOOL flag = (sender == flagBtn);
    CWMessage *msg = [controller selectedMessage];
    CWFlags *flags = [msg flags];
    if (!flags) return;
    BOOL wasSet = [flags contain:flag ? PantomimeFlagged : PantomimeSeen];
    // GNUMail 1.4 Constants.h uses 1 for setting and 2 for clearing both flags.
    [sender setTag:wasSet ? 2 : 1];
    [controller performSelector:flag ? @selector(markMessageAsFlaggedOrUnflagged:) : @selector(markMessageAsReadOrUnread:)
                     withObject:sender];
    if (flag) {
        BOOL nowFlagged = [[msg flags] contain:PantomimeFlagged];
        [flagBtn setStarMode:YES filled:nowFlagged animated:YES];
        MailListState *st = sharedListState([controller dataView], YES);
        if (nowFlagged && st) [st triggerStarPopForMessage:msg];
        NSLog(@"Flagged: %d", nowFlagged);
    }
    [self refresh];
}

- (void)requestDelete:(id)sender {
    if ([LMReview activeIn:[self window]]) return;
    CWMessage *msg = [controller selectedMessage];
    if (!msg) return;
    pendingDeleteMessage = msg;
    NSString *subj = [msg subject];
    NSString *detail = [NSString stringWithFormat:@"Move “%@” from %@ to Trash?",
                        [subj length] ? subj : @"(No subject)", senderName(msg)];
    LMReview *review = [LMReview presentIn:[self window] header:kDemoHeaderH
                                     title:@"Delete this message?"
                               explanation:detail
                                   confirm:@"Delete"
                                    target:self
                                    action:@selector(confirmDelete:)];
    [review setTextScale:1.0 touch:NO rightToLeft:LMViewIsRTL(self)];
}

- (void)confirmDelete:(LMReview *)review {
    CWMessage *target = pendingDeleteMessage;
    pendingDeleteMessage = nil;
    if (![review confirmed] || !target) return;
    if ([controller selectedMessage] != target) return;
    [controller deleteMessage:deleteBtn];
    [self refresh];
}

- (void)selectFirst {
    loadingFolder = NO;
    [syncProgress setWorkingDelayed:NO];
    NSTableView *t = [controller dataView];
    if ([t numberOfRows] > 0 && [t selectedRow] < 0) {
        [t selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
    }
    if ([t selectedRow] == 0) {
        [t scrollPoint:NSZeroPoint];
    }
    if ([t numberOfRows] == 0 && [[search stringValue] length] > 0) {
        LMSpringImpulse(&emptyNudge, 110.0, LMMotionNow(), LMReducedMotion());
    }
    [self refresh];
    NSLog(@"Mail view: %@, %ld visible", folderName, (long)[t numberOfRows]);
}

- (void)filter:(id)sender {
    if ([LMReview activeIn:[self window]]) return;
    [controller performSelector:@selector(doFind:) withObject:sender];
    [self selectFirst];
}

- (void)openFolderNamed:(NSString *)name {
    if ([LMReview activeIn:[self window]] || ![name length]) return;
    for (NSInteger i = 0; i < [outline numberOfRows]; i++) {
        if ([[[outline itemAtRow:i] name] isEqual:name]) {
            loadingFolder = YES;
            [syncProgress setCompleted:0 total:0 label:@"Loading mailbox"];
            [syncProgress setWorkingDelayed:YES];
            [self setNeedsDisplay:YES];
            [outline selectRowIndexes:[NSIndexSet indexSetWithIndex:i] byExtendingSelection:NO];
            [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(selectFirst) object:nil];
            [self performSelector:@selector(selectFirst) withObject:nil afterDelay:0.35];
            break;
        }
    }
}

- (void)openFolder:(NSButton *)sender {
    [self openFolderNamed:[sender title]];
}

- (BOOL)performKeyEquivalent:(NSEvent *)event {
    if ([LMReview activeIn:[self window]]) return [super performKeyEquivalent:event];
    NSUInteger mods = [event modifierFlags] & (NSCommandKeyMask | NSControlKeyMask | NSAlternateKeyMask | NSShiftKeyMask);
    NSString *chars = [[event charactersIgnoringModifiers] lowercaseString];
    if ((mods == NSCommandKeyMask || mods == NSControlKeyMask) && [chars length] == 1) {
        unichar c = [chars characterAtIndex:0];
        if (c == 'f') {
            [[self window] makeFirstResponder:search];
            return YES;
        }
        if (c == 'n') {
            [composeBtn acknowledgePress];
        } else if (c == 'r') {
            [replyBtn acknowledgePress];
        }
    }
    return [super performKeyEquivalent:event];
}

- (void)resizeSubviewsWithOldSize:(NSSize)old {
    if (LMHeaderClass()) [super resizeSubviewsWithOldSize:old];
    NSRect bounds = [self bounds];
    CGFloat w = NSWidth(bounds), h = NSHeight(bounds);
    if (w <= 0 || h <= 0) return;
    BOOL rtl = LMViewIsRTL(self);
    LMPalette p = LMPaletteCurrent();

    // 48px unified LumenHeader layout:
    // Leading reservation clears [8, 40) AppMenu chip and x = 48 "Mail" caption.
    // Trailing reservation clears LMHeaderControlsInset() + LMSizeDragMin = 164.
    CGFloat btnY = floor((kDemoHeaderH - LMSizeControl) / 2.0); // 8.0
    CGFloat trailLimit = w - (LMHeaderControlsInset() + LMSizeDragMin); // w - 164
    BOOL wide = w >= 1140.0;

    [prefsBtn setFrame:LMLogicalRect(bounds, NSMakeRect(108, btnY, 32, LMSizeControl), rtl)];
    [refreshBtn setFrame:LMLogicalRect(bounds, NSMakeRect(148, btnY, 32, LMSizeControl), rtl)];

    [composeBtn configure:@"New Message" label:@"Compose" selected:NO palette:p];
    [composeBtn setFrame:LMLogicalRect(bounds, NSMakeRect(216, btnY, 106, LMSizeControl), rtl)];
    [search setFrame:LMLogicalRect(bounds, NSMakeRect(332, floor((kDemoHeaderH - 30.0) / 2.0), 199, 30), rtl)];

    CGFloat rx = 556.0;
    CGFloat replyW = wide ? 82.0 : 34.0;
    CGFloat fwdW = wide ? 94.0 : 34.0;
    CGFloat starW = wide ? 96.0 : 34.0;
    CGFloat readW = 34.0;
    CGFloat delW = wide ? 84.0 : 34.0;
    if (rx + replyW + fwdW + starW + readW + delW + 32.0 > trailLimit) {
        wide = NO;
        replyW = fwdW = starW = readW = delW = 34.0;
    }

    CWMessage *sel = [controller selectedMessage];
    BOOL isFlagged = sel && [[sel flags] contain:PantomimeFlagged];
    [replyBtn configure:@"Reply" label:wide ? @"Reply" : @"" selected:NO palette:p];
    [replyBtn setFrame:LMLogicalRect(bounds, NSMakeRect(rx, btnY, replyW, LMSizeControl), rtl)];
    rx += replyW + 8.0;

    [forwardBtn configure:@"Forward" label:wide ? @"Forward" : @"" selected:NO palette:p];
    [forwardBtn setFrame:LMLogicalRect(bounds, NSMakeRect(rx, btnY, fwdW, LMSizeControl), rtl)];
    rx += fwdW + 8.0;

    [flagBtn configure:isFlagged ? @"Unstar Message" : @"Toggle Flag"
                 label:wide ? (isFlagged ? @"Starred" : @"Star") : @""
              selected:isFlagged palette:p];
    [flagBtn setFrame:LMLogicalRect(bounds, NSMakeRect(rx, btnY, starW, LMSizeControl), rtl)];
    rx += starW + 8.0;

    [unreadBtn configure:@"Toggle Read" label:@"" selected:NO palette:p];
    [unreadBtn setFrame:LMLogicalRect(bounds, NSMakeRect(rx, btnY, readW, LMSizeControl), rtl)];
    rx += readW + 8.0;

    [deleteBtn configure:@"Delete" label:wide ? @"Delete" : @"" selected:NO palette:p];
    [deleteBtn setFrame:LMLogicalRect(bounds, NSMakeRect(rx, btnY, delW, LMSizeControl), rtl)];

    // Three-pane body starting cleanly at y = 48 (LMSizeHeader)
    CGFloat bodyH = MAX(0.0, h - kDemoHeaderH);
    [folderList setFrame:LMLogicalRect(bounds, NSMakeRect(0, kDemoHeaderH, kDemoSidebarW, bodyH), rtl)];

    CGFloat listTop = kDemoHeaderH + kDemoListHeaderH;
    [syncProgress setFrame:LMLogicalRect(bounds,
        NSMakeRect(kDemoListX + 14, kDemoHeaderH + kDemoListHeaderH - LMSizeProgressHeight - 2,
                   kDemoListW - 28, LMSizeProgressHeight), rtl)];
    [list setFrame:LMLogicalRect(bounds, NSMakeRect(kDemoListX, listTop, kDemoListW, MAX(0.0, h - listTop)), rtl)];
    [reader setFrame:LMLogicalRect(bounds, NSMakeRect(kDemoReaderX, kDemoHeaderH, MAX(0.0, w - kDemoReaderX), bodyH), rtl)];

    NSTableView *tv = [controller dataView];
    [[tv tableColumnWithIdentifier:@"Subject"] setWidth:[list contentSize].width];
    MailListState *st = sharedListState(tv, NO);
    if (st) [st refreshTracking];
}

- (void)install:(id)c {
    controller = c;
    if ([self window]) [[self window] setAcceptsMouseMovedEvents:YES];

    outline = [c valueForKey:@"outlineView"];
    [outline reloadData];
    [outline expandItem:nil expandChildren:YES];

    folderList = [[[MailFolderList alloc] initWithFrame:NSZeroRect surface:self] autorelease];
    [self addSubview:folderList];

    id appDel = [NSApp delegate];
    prefsBtn = [self makeAction:MailSymSettings title:@"" tip:@"Preferences"
                        primary:NO destructive:NO target:appDel action:@selector(showPreferencesWindow:)];
    refreshBtn = [self makeAction:MailSymRefresh title:@"" tip:@"Check for New Mail"
                          primary:NO destructive:NO target:self action:@selector(refreshMailbox:)];
    [refreshBtn setIcon:LMIconRefresh];
    composeBtn = [self makeAction:MailSymCompose title:@"Compose" tip:@"New Message"
                          primary:YES destructive:NO target:appDel action:@selector(composeMessage:)];

    replyBtn = [self makeAction:MailSymReply title:@"Reply" tip:@"Reply"
                        primary:NO destructive:NO target:c action:@selector(replyToMessage:)];
    [replyBtn setTag:PantomimeNormalReplyMode];

    forwardBtn = [self makeAction:MailSymForward title:@"Forward" tip:@"Forward"
                          primary:NO destructive:NO target:appDel action:@selector(forwardMessage:)];
    [forwardBtn setTag:PantomimeInlineForwardMode];

    flagBtn = [self makeAction:MailSymNone title:@"Star" tip:@"Toggle Flag"
                       primary:NO destructive:NO target:self action:@selector(toggle:)];
    [flagBtn setStarMode:YES filled:NO animated:NO];

    unreadBtn = [self makeAction:MailSymUnread title:@"" tip:@"Toggle Read"
                         primary:NO destructive:NO target:self action:@selector(toggle:)];

    deleteBtn = [self makeAction:MailSymTrash title:@"Delete" tip:@"Delete"
                         primary:NO destructive:YES target:self action:@selector(requestDelete:)];
    [deleteBtn setIcon:LMIconTrash];

    syncProgress = [[[LMProgress alloc] initWithFrame:NSZeroRect] autorelease];
    [syncProgress setWavy:YES];
    [syncProgress setThickness:LMSizeProgressTrack];
    [syncProgress setCompleted:0 total:0 label:@"Loading mailbox"];
    [syncProgress setActive:NO];
    [self addSubview:syncProgress];

    search = [c valueForKey:@"searchField"];
    [[search cell] setPlaceholderString:@"Search mailbox"];
    [search setToolTip:@"Search mailbox"];
    [search setTarget:self];
    [search setAction:@selector(filter:)];
    [self addSubview:search];

    list = [c valueForKey:@"tableScrollView"];
    reader = [c valueForKey:@"textScrollView"];
    for (NSScrollView *v in [NSArray arrayWithObjects:list, reader, nil]) {
        [v retain];
        [v removeFromSuperview];
        [self addSubview:v];
        [v release];
        [v setBorderType:NSNoBorder];
        [v setHasHorizontalScroller:NO];
    }

    NSTableView *t = [c dataView];
    [t setHeaderView:nil];
    [t setCornerView:nil];
    [t setRowHeight:kDemoRowH];
    [t setIntercellSpacing:NSZeroSize];
    [t setDrawsGrid:NO];
    [[t tableColumnWithIdentifier:@"Subject"] setDataCell:[[[ConversationCell alloc] initTextCell:@""] autorelease]];
    installTableHookFor(t);
    sharedListState(t, YES);

    [[c textView] setTextContainerInset:NSMakeSize(22, 18)];
    customizeHeader([c mailHeaderCell]);

    [self resizeSubviewsWithOldSize:NSZeroSize];
    [self applyTheme];

    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self selector:@selector(changed:) name:NSTableViewSelectionDidChangeNotification object:t];
    [nc addObserver:self selector:@selector(changed:) name:NSControlTextDidChangeNotification object:search];
    [nc addObserver:self selector:@selector(appearanceChanged:) name:LMAppearanceDidChangeNotification object:nil];
    [nc addObserver:self selector:@selector(appearanceChanged:) name:@"GSThemeDidActivateNotification" object:nil];
    [nc addObserver:self selector:@selector(appearanceChanged:) name:NSSystemColorsDidChangeNotification object:nil];

    // A focused window may lose its initial folder when the outline reloads.
    if (![c folder]) [self openFolderNamed:@"Inbox"];
    [c updateDataView];
    [self refresh];
}

- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    NSRect bounds = [self bounds];
    CGFloat w = NSWidth(bounds), h = NSHeight(bounds);
    BOOL rtl = LMViewIsRTL(self);

    if (LMSpringAdvance(&emptyNudge, LMMotionNow())) LMRequestFrame(self, &nudgeReq);

    [LMRawColor(p.windowBg) setFill];
    NSRectFill(bounds);

    // Reading canvas
    NSRect readerBg = LMLogicalRect(bounds, NSMakeRect(kDemoReaderX, kDemoHeaderH, MAX(0, w - kDemoReaderX), MAX(0, h - kDemoHeaderH)), rtl);
    [LMRawColor(p.canvas) setFill];
    NSRectFill(readerBg);

    // Standalone 48px header fallback matching unified LumenHeader geometry
    if (!LMHeaderClass()) {
        NSRect hdr = NSMakeRect(0, 0, w, kDemoHeaderH);
        [LMRawColor(p.headerBg) setFill];
        NSRectFill(hdr);
        [LMRawColor(p.border) setFill];
        NSRectFill(NSMakeRect(0, kDemoHeaderH - 1, w, 1));

        NSRect chip = LMLogicalRect(bounds, NSMakeRect(11, 11, 26, 26), rtl);
        [[LMRawColor(p.accentText) colorWithAlphaComponent:p.dark ? 0.14 : 0.11] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:chip xRadius:8 yRadius:8] fill];
        drawMailSymbol(MailSymUnread, NSInsetRect(chip, 4, 4), LMRawColor(p.accentText), rtl);

        NSFont *hdrFont = LMFont(LMTypeActionSize, YES);
        CGFloat titleW = ceil([@"Mail" sizeWithAttributes:[NSDictionary dictionaryWithObject:hdrFont forKey:NSFontAttributeName]].width) + 2.0;
        LMDrawLabel(@"Mail", LMLogicalRect(bounds, NSMakeRect(LMHeaderLeadingInset(), 14, titleW, 20), rtl),
                    hdrFont, LMRawColor(p.ink));
    }

    // Message-list sub-header (y = 48..88)
    NSRect listHdr = LMLogicalRect(bounds, NSMakeRect(kDemoListX, kDemoHeaderH, kDemoListW, kDemoListHeaderH), rtl);
    [LMRawColor(p.headerBg) setFill];
    NSRectFill(listHdr);
    [LMRawColor(p.border) setFill];
    NSRectFill(LMLogicalRect(bounds, NSMakeRect(kDemoListX, kDemoHeaderH + kDemoListHeaderH - 1, kDemoListW, 1), rtl));

    NSUInteger count = [[controller allMessages] count];
    NSUInteger unread = [[controller folder] numberOfUnreadMessages];
    NSString *countStr = loadingFolder ? @"Updating…" :
        [NSString stringWithFormat:@"%lu %@ · %lu unread",
            (unsigned long)count, count == 1 ? @"message" : @"messages", (unsigned long)unread];
    NSFont *countFont = LMFont(11.5, NO);
    CGFloat countW = ceil([countStr sizeWithAttributes:[NSDictionary dictionaryWithObject:countFont forKey:NSFontAttributeName]].width) + 2;

    LMDrawLabel(countStr,
                LMLogicalRect(bounds, NSMakeRect(kDemoListX + kDemoListW - 14 - countW, kDemoHeaderH + 12, countW + 2, 16), rtl),
                countFont, LMRawColor(p.muted));
    LMDrawLabel(folderName ?: @"Inbox",
                LMLogicalRect(bounds, NSMakeRect(kDemoListX + 14, kDemoHeaderH + 10, MAX(60, kDemoListW - 34 - countW), 20), rtl),
                LMFont(15.0, YES), LMRawColor(p.ink));

    // Crisp 1-unit column rules below the 48px header
    [LMRawColor(p.border) setFill];
    NSRectFill(LMLogicalRect(bounds, NSMakeRect(kDemoSidebarW, kDemoHeaderH, 1, MAX(0, h - kDemoHeaderH)), rtl));
    NSRectFill(LMLogicalRect(bounds, NSMakeRect(kDemoDivider2X, kDemoHeaderH, 1, MAX(0, h - kDemoHeaderH)), rtl));

    // Calm empty / loading state (never flash "No messages" while loading)
    if (count == 0) {
        BOOL busy = loadingFolder || ![controller folder] || ![syncProgress isHidden];
        NSString *emptyTitle = busy ? @"Loading messages…" :
            ([[search stringValue] length] ? @"No matching messages" : @"No messages");
        NSString *emptyDetail = busy ? @"Checking local mailbox." :
            ([[search stringValue] length] ? @"Try a different search term." :
             [NSString stringWithFormat:@"%@ is empty.", folderName ?: @"This mailbox"]);
        CGFloat dx = LMReducedMotion() ? 0.0 : round(emptyNudge.value);
        NSFont *tFont = LMFont(15.0, YES);
        NSFont *dFont = LMFont(12.5, NO);
        CGFloat tw = ceil([emptyTitle sizeWithAttributes:[NSDictionary dictionaryWithObject:tFont forKey:NSFontAttributeName]].width);
        CGFloat dw = ceil([emptyDetail sizeWithAttributes:[NSDictionary dictionaryWithObject:dFont forKey:NSFontAttributeName]].width);
        CGFloat cx = kDemoListX + kDemoListW / 2.0 + dx;
        CGFloat cy = kDemoHeaderH + kDemoListHeaderH + 130.0;

        NSRect badge = LMLogicalRect(bounds, NSMakeRect(cx - 26, cy - 62, 52, 52), rtl);
        [LMRawColor(p.surfaceAltBg) setFill];
        [[NSBezierPath bezierPathWithOvalInRect:badge] fill];
        drawMailSymbol(busy ? MailSymRefresh : MailSymInbox, NSInsetRect(badge, 14, 14), LMRawColor(p.muted), rtl);

        LMDrawLabel(emptyTitle, LMLogicalRect(bounds, NSMakeRect(cx - tw / 2.0, cy, tw + 6, 22), rtl),
                    tFont, LMRawColor(p.ink));
        LMDrawLabel(emptyDetail, LMLogicalRect(bounds, NSMakeRect(cx - dw / 2.0, cy + 24, dw + 6, 18), rtl),
                    dFont, LMRawColor(p.muted));
    }
}
@end

@interface MailDemo : NSObject { NSInteger attempts; } @end

// ============================================================================
// Expressive Light/Dark Lumen Compose window for GNUMail EditWindowController
// ============================================================================

@interface NSObject (GNUMailComposeAPI)
- (BOOL)showCc;
- (BOOL)showBcc;
- (void)showCc:(id)sender;
- (void)showBcc:(id)sender;
- (void)sendMessage:(id)sender;
- (void)insertFile:(id)sender;
- (void)showAddressBook:(id)sender;
- (void)saveInDrafts:(id)sender;
- (void)_adjustWidgetsPosition;
- (void)_updateSizeLabel;
- (void)_loadAccessoryViews;
@end

enum {
    ComposeGlyphSend = 0,
    ComposeGlyphAttach,
    ComposeGlyphAddresses,
    ComposeGlyphDraft,
    ComposeGlyphLock,
    ComposeGlyphSign,
    ComposeGlyphNone = -1
};

static void drawComposeGlyph(int which, NSRect box, NSColor *strokeColor) {
    if (which == ComposeGlyphNone || NSIsEmptyRect(box)) return;
    CGFloat scale = MIN(NSWidth(box), NSHeight(box)) / 16.0;
    CGFloat x = NSMidX(box) - 8.0 * scale, y = NSMidY(box) - 8.0 * scale;
    NSBezierPath *p = [NSBezierPath bezierPath];
    [p setLineWidth:1.5 * scale];
    [p setLineJoinStyle:NSRoundLineJoinStyle];
    [p setLineCapStyle:NSRoundLineCapStyle];
#define CMOVE(a,b) [p moveToPoint:NSMakePoint(x+(a)*scale, y+(b)*scale)]
#define CLINE(a,b) [p lineToPoint:NSMakePoint(x+(a)*scale, y+(b)*scale)]
    switch (which) {
        case ComposeGlyphSend:
            CMOVE(1.5, 7.0); CLINE(14.5, 1.5); CLINE(9.8, 14.5); CLINE(7.3, 9.2); CLINE(1.5, 7.0);
            CMOVE(7.3, 9.2); CLINE(14.5, 1.5);
            break;
        case ComposeGlyphAttach:
            CMOVE(11.5, 4.5); CLINE(5.5, 10.5);
            [p curveToPoint:NSMakePoint(x+8.3*scale, y+13.3*scale)
              controlPoint1:NSMakePoint(x+4.2*scale, y+11.8*scale)
              controlPoint2:NSMakePoint(x+7.0*scale, y+14.6*scale)];
            CLINE(14.0, 7.6);
            [p curveToPoint:NSMakePoint(x+9.2*scale, y+2.8*scale)
              controlPoint1:NSMakePoint(x+16.0*scale, y+5.6*scale)
              controlPoint2:NSMakePoint(x+11.2*scale, y+0.8*scale)];
            CLINE(3.5, 8.5);
            [p curveToPoint:NSMakePoint(x+9.8*scale, y+14.8*scale)
              controlPoint1:NSMakePoint(x+1.0*scale, y+11.0*scale)
              controlPoint2:NSMakePoint(x+7.3*scale, y+17.3*scale)];
            break;
        case ComposeGlyphAddresses:
            [p appendBezierPathWithRoundedRect:NSMakeRect(x+2.5*scale, y+1.5*scale, 11.5*scale, 13.5*scale)
                                       xRadius:2*scale yRadius:2*scale];
            [p appendBezierPathWithOvalInRect:NSMakeRect(x+6.2*scale, y+4.2*scale, 4.0*scale, 4.0*scale)];
            CMOVE(5.0, 12.5); CLINE(5.5, 10.6); CLINE(11.0, 10.6); CLINE(11.5, 12.5);
            CMOVE(1.2, 5.0); CLINE(3.2, 5.0);
            CMOVE(1.2, 11.5); CLINE(3.2, 11.5);
            break;
        case ComposeGlyphDraft:
            CMOVE(3.5, 1.5); CLINE(10.5, 1.5); CLINE(13.5, 4.5); CLINE(13.5, 14.8); CLINE(3.5, 14.8); CLINE(3.5, 1.5);
            CMOVE(10.0, 1.5); CLINE(10.0, 5.0); CLINE(13.5, 5.0);
            CMOVE(6.0, 8.5); CLINE(11.0, 8.5);
            CMOVE(6.0, 11.5); CLINE(10.0, 11.5);
            break;
        case ComposeGlyphLock:
            [p appendBezierPathWithRoundedRect:NSMakeRect(x+3.0*scale, y+7.5*scale, 10.0*scale, 7.2*scale)
                                       xRadius:2*scale yRadius:2*scale];
            CMOVE(5.2, 7.5); CLINE(5.2, 5.2);
            [p curveToPoint:NSMakePoint(x+10.8*scale, y+5.2*scale)
              controlPoint1:NSMakePoint(x+5.2*scale, y+2.0*scale)
              controlPoint2:NSMakePoint(x+10.8*scale, y+2.0*scale)];
            CLINE(10.8, 7.5);
            break;
        case ComposeGlyphSign:
            [p appendBezierPathWithOvalInRect:NSMakeRect(x+2.0*scale, y+2.0*scale, 12.0*scale, 12.0*scale)];
            CMOVE(5.2, 8.2); CLINE(7.3, 10.4); CLINE(11.2, 5.8);
            break;
    }
#undef CMOVE
#undef CLINE
    [strokeColor setStroke];
    [p stroke];
}

@interface ComposeToolbarButton : LMBarButton {
@public
    int glyphId;
    BOOL toggled;
    BOOL iconOnly;
}
@end

@implementation ComposeToolbarButton
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        glyphId = ComposeGlyphNone;
        [self setFont:LMFont(12.5, NO)];
    }
    return self;
}
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    palette = p;
    NSRect box = [self bounds];
    BOOL enabled = [self isEnabled];
    BOOL pressed = held || [[self cell] isHighlighted];
    LMControlUpdate(&motion, self, enabled, hover, pressed, toggled);

    NSRect face = NSInsetRect(box, LMStrokeFocus, LMStrokeFocus);
    CGFloat press = MAX(0.0, motion.press.value);
    CGFloat baseRadius = toggled ? LMRadiusControlSelected : LMRadiusControl;
    CGFloat activeRadius = toggled ? LMRadiusControl : LMRadiusControlPressed;
    CGFloat radius = LMInterpolateRadius(baseRadius, activeRadius, press);
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:face xRadius:radius yRadius:radius];

    unsigned fgHex = p.ink;
    if (!enabled) {
        [LMRawColor(p.disabledButtonBg) setFill];
        [path fill];
        [LMRawColor(p.disabledButtonBorder) setStroke];
        [path setLineWidth:LMStrokeRule];
        [path stroke];
        fgHex = p.disabledText;
    } else if (primary) {
        [LMRawColor(p.accentFill) setFill];
        [path fill];
        if (motion.wash.value > 0.001) {
            [[[NSColor blackColor] colorWithAlphaComponent:motion.wash.value] setFill];
            [path fill];
        }
        fgHex = p.onAccent;
    } else if (toggled) {
        [LMRawColor(p.accentSoft) setFill];
        [path fill];
        if (motion.wash.value > 0.001) {
            [[LMRawColor(p.ink) colorWithAlphaComponent:motion.wash.value] setFill];
            [path fill];
        }
        [LMRawColor(p.accentBorder) setStroke];
        [path setLineWidth:LMStrokeRule];
        [path stroke];
        fgHex = p.accentText;
    } else {
        [LMRawColor(p.controlBg) setFill];
        [path fill];
        if (motion.wash.value > 0.001) {
            [[LMRawColor(p.ink) colorWithAlphaComponent:motion.wash.value] setFill];
            [path fill];
        }
        [LMRawColor(p.outline) setStroke];
        [path setLineWidth:LMStrokeRule];
        [path stroke];
        fgHex = p.ink;
    }

    if ([[self window] isKeyWindow] && [[self window] firstResponder] == self) {
        NSBezierPath *ring = primary
            ? [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(box, 1, 1)
                xRadius:LMRadiusControl yRadius:LMRadiusControl]
            : path;
        [LMRawColor(primary ? p.ink : p.accentFocus) setStroke];
        [ring setLineWidth:LMStrokeFocus];
        [ring stroke];
    }

    NSColor *fgColor = LMRawColor(fgHex);
    CGFloat gScale = 1.0 - (LMReducedMotion() ? 0.0 : LMSpringCompression * press);
    CGFloat side = 16.0 * gScale;

    if (iconOnly) {
        drawComposeGlyph(glyphId, NSMakeRect(NSMidX(box) - side / 2.0, NSMidY(box) - side / 2.0, side, side), fgColor);
        return;
    }

    NSString *title = [self title] ?: @"";
    NSFont *font = LMFont(12.5, primary || toggled);
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        font, NSFontAttributeName, fgColor, NSForegroundColorAttributeName, nil];
    CGFloat symW = (glyphId != ComposeGlyphNone ? 16.0 : 0.0);
    CGFloat gap = (glyphId != ComposeGlyphNone && [title length]) ? 6.0 : 0.0;
    NSString *fit = LMFit(title, MAX(0.0, NSWidth(face) - symW - gap - 8.0), attrs);
    NSSize sz = [fit sizeWithAttributes:attrs];
    CGFloat contentW = symW + gap + sz.width;
    CGFloat startX = round(NSMidX(box) - contentW / 2.0);
    if (glyphId != ComposeGlyphNone) {
        NSRect slot = NSMakeRect(startX + (16.0 - side) / 2.0, NSMidY(box) - side / 2.0, side, side);
        drawComposeGlyph(glyphId, slot, fgColor);
        startX += symW + gap;
    }
    [fit drawAtPoint:NSMakePoint(startX, round(NSMidY(box) - sz.height / 2.0)) withAttributes:attrs];
}
@end

@interface ComposeBackdropView : NSView {
@public
    CGFloat toolbarHeight;
    CGFloat statusTopY;
    CGFloat statusBottomY;
}
@end

@implementation ComposeBackdropView
- (BOOL)isFlipped { return NO; }
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    NSRect b = [self bounds];
    CGFloat w = NSWidth(b), h = NSHeight(b);
    [LMRawColor(p.windowBg) setFill];
    NSRectFill(b);
    [LMRawColor(p.headerBg) setFill];
    NSRectFill(NSMakeRect(0, h - toolbarHeight, w, toolbarHeight));
    [LMRawColor(p.border) setFill];
    NSRectFill(NSMakeRect(0, h - toolbarHeight, w, 1));
    if (statusTopY > statusBottomY && statusBottomY >= 0) {
        [LMRawColor(p.headerBg) setFill];
        NSRectFill(NSMakeRect(0, statusBottomY, w, statusTopY - statusBottomY));
        [LMRawColor(p.border) setFill];
        NSRectFill(NSMakeRect(0, statusTopY - 1, w, 1));
        NSRectFill(NSMakeRect(0, statusBottomY, w, 1));
    }
}
@end

static NSMutableDictionary *composeChromeMap(void) {
    static NSMutableDictionary *map = nil;
    if (!map) map = [[NSMutableDictionary alloc] init];
    return map;
}

@interface ComposeChrome : NSObject {
    id controller;
    NSWindow *window;
    ComposeBackdropView *backdrop;
    ComposeToolbarButton *sendBtn, *attachBtn, *ccBtn, *bccBtn, *addrBtn, *draftBtn;
    ComposeToolbarButton *pgpEncryptBtn, *pgpSignBtn;
    LMProgress *composeProgress;
    NSButton *origPgpEncrypt, *origPgpSign;
    NSTextField *fromLabel;
    BOOL pgpEncryptOn, pgpSignOn;
    BOOL relayoutGuard;
}
- (id)initWithController:(id)ewc;
- (void)syncAndHideStockToolbar;
- (void)relayout;
- (void)applyTheme;
- (void)refreshSizeLabelStyle;
@end

@implementation ComposeChrome
- (ComposeToolbarButton *)makeButton:(NSString *)title glyph:(int)g primary:(BOOL)prim iconOnly:(BOOL)ico
                             tooltip:(NSString *)tip target:(id)t action:(SEL)act {
    ComposeToolbarButton *b = [[[ComposeToolbarButton alloc] initWithFrame:NSZeroRect] autorelease];
    b->glyphId = g;
    b->iconOnly = ico;
    [b setPrimary:prim];
    [b setOutlined:!prim];
    [b configure:tip ?: title label:title selected:NO palette:LMPaletteCurrent()];
    [b setToolTip:tip ?: title];
    [b setTarget:t];
    [b setAction:act];
    [backdrop addSubview:b];
    return b;
}

- (void)dispatchSend:(id)sender {
    [sendBtn acknowledgePress];
    [composeProgress setCompleted:0 total:0 label:@"Sending message"];
    [composeProgress setActive:YES];
    [composeProgress setWorking:YES];
    @try {
        [controller sendMessage:sender];
    } @finally {
        [composeProgress setActive:NO];
    }
}

- (id)initWithController:(id)ewc {
    if ((self = [super init])) {
        controller = ewc;
        window = [ewc window];
        if (!window) { [self release]; return nil; }
        [window setAcceptsMouseMovedEvents:YES];

        NSRect screen = [[window screen] visibleFrame];
        CGFloat targetW = MIN(680.0, MAX(600.0, NSWidth(screen) - 80.0));
        CGFloat targetH = MIN(500.0, MAX(420.0, NSHeight(screen) - 120.0));
        [window setMinSize:NSMakeSize(606, 380)];
        [window setContentSize:NSMakeSize(targetW, targetH)];

        NSView *content = [window contentView];
        for (NSView *sub in [content subviews]) {
            if ([sub isKindOfClass:[NSBox class]]) {
                [sub setHidden:YES];
            } else if ([sub isKindOfClass:[NSTextField class]]) {
                NSTextField *tf = (NSTextField *)sub;
                if (![tf isEditable] && [[tf stringValue] hasPrefix:@"From"]) {
                    fromLabel = tf;
                }
            }
        }

        backdrop = [[[ComposeBackdropView alloc] initWithFrame:[content bounds]] autorelease];
        backdrop->toolbarHeight = kDemoHeaderH;
        [backdrop setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
        [content addSubview:backdrop positioned:NSWindowBelow relativeTo:nil];

        id appDel = [NSApp delegate];
        sendBtn = [self makeButton:@"Send" glyph:ComposeGlyphSend primary:YES iconOnly:NO
                           tooltip:@"Send message" target:self action:@selector(dispatchSend:)];
        attachBtn = [self makeButton:@"Attach" glyph:ComposeGlyphAttach primary:NO iconOnly:NO
                             tooltip:@"Attach file" target:controller action:@selector(insertFile:)];
        ccBtn = [self makeButton:@"Cc" glyph:ComposeGlyphNone primary:NO iconOnly:NO
                         tooltip:@"Toggle Cc field" target:controller action:@selector(showCc:)];
        bccBtn = [self makeButton:@"Bcc" glyph:ComposeGlyphNone primary:NO iconOnly:NO
                          tooltip:@"Toggle Bcc field" target:controller action:@selector(showBcc:)];
        addrBtn = [self makeButton:@"Addresses" glyph:ComposeGlyphAddresses primary:NO iconOnly:YES
                           tooltip:@"Open Address Book" target:appDel action:@selector(showAddressBook:)];
        draftBtn = [self makeButton:@"Save Draft" glyph:ComposeGlyphDraft primary:NO iconOnly:NO
                            tooltip:@"Save in Drafts" target:appDel action:@selector(saveInDrafts:)];

        composeProgress = [[[LMProgress alloc] initWithFrame:NSZeroRect] autorelease];
        [composeProgress setWavy:YES];
        [composeProgress setThickness:LMSizeProgressTrack];
        [composeProgress setActive:NO];
        [backdrop addSubview:composeProgress];

        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        [nc addObserver:self selector:@selector(windowDidResize:) name:NSWindowDidResizeNotification object:window];
        [nc addObserver:self selector:@selector(windowWillClose:) name:NSWindowWillCloseNotification object:window];
        [nc addObserver:self selector:@selector(appearanceChanged:) name:LMAppearanceDidChangeNotification object:nil];
        [nc addObserver:self selector:@selector(appearanceChanged:) name:@"GSThemeDidActivateNotification" object:nil];
        [nc addObserver:self selector:@selector(appearanceChanged:) name:NSSystemColorsDidChangeNotification object:nil];

        [self syncAndHideStockToolbar];
        [self relayout];
        [self applyTheme];
        [self performSelector:@selector(syncAndHideStockToolbar) withObject:nil afterDelay:0.0];
    }
    return self;
}

- (void)syncAndHideStockToolbar {
    if (!window) return;
    NSToolbar *tb = [window toolbar];
    if (tb) {
        BOOL addedPgp = NO;
        for (NSToolbarItem *ti in [tb items]) {
            if ([[ti itemIdentifier] isEqualToString:@"PGP"] && [ti view]) {
                for (NSView *sub in [[ti view] subviews]) {
                    if (![sub isKindOfClass:[NSButton class]]) continue;
                    NSButton *b = (NSButton *)sub;
                    if (!origPgpEncrypt && sel_isEqual([b action], @selector(encryptClicked:))) {
                        origPgpEncrypt = [b retain];
                        pgpEncryptOn = ([origPgpEncrypt state] == NSOnState);
                        pgpEncryptBtn = [self makeButton:@"Encrypt" glyph:ComposeGlyphLock primary:NO iconOnly:NO
                                                 tooltip:@"Toggle PGP encryption" target:self action:@selector(toggleEncrypt:)];
                        pgpEncryptBtn->toggled = pgpEncryptOn;
                        addedPgp = YES;
                    } else if (!origPgpSign && sel_isEqual([b action], @selector(signClicked:))) {
                        origPgpSign = [b retain];
                        pgpSignOn = ([origPgpSign state] == NSOnState);
                        pgpSignBtn = [self makeButton:@"Sign" glyph:ComposeGlyphSign primary:NO iconOnly:NO
                                              tooltip:@"Toggle PGP signature" target:self action:@selector(toggleSign:)];
                        pgpSignBtn->toggled = pgpSignOn;
                        addedPgp = YES;
                    }
                }
            }
        }
        if ([tb isVisible]) {
            [tb setVisible:NO];
            addedPgp = YES;
        }
        if (addedPgp) {
            [self relayout];
        }
    }
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [origPgpEncrypt release];
    [origPgpSign release];
    [super dealloc];
}

- (void)windowWillClose:(NSNotification *)note {
    [[self retain] autorelease];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    if (window) [composeChromeMap() removeObjectForKey:[NSValue valueWithPointer:window]];
}

- (void)windowDidResize:(NSNotification *)note {
    [self relayout];
}

- (void)appearanceChanged:(NSNotification *)note {
    [self applyTheme];
}

- (void)toggleEncrypt:(id)sender {
    if (!origPgpEncrypt) return;
    [origPgpEncrypt setNextState];
    if ([origPgpEncrypt target] && [origPgpEncrypt action]) {
        [[origPgpEncrypt target] performSelector:[origPgpEncrypt action] withObject:origPgpEncrypt];
    }
    pgpEncryptOn = !pgpEncryptOn;
    pgpEncryptBtn->toggled = pgpEncryptOn;
    [pgpEncryptBtn setNeedsDisplay:YES];
}

- (void)toggleSign:(id)sender {
    if (!origPgpSign) return;
    [origPgpSign setNextState];
    if ([origPgpSign target] && [origPgpSign action]) {
        [[origPgpSign target] performSelector:[origPgpSign action] withObject:origPgpSign];
    }
    pgpSignOn = !pgpSignOn;
    pgpSignBtn->toggled = pgpSignOn;
    [pgpSignBtn setNeedsDisplay:YES];
}

- (void)refreshSizeLabelStyle {
    NSTextField *sizeLabel = [controller valueForKey:@"sizeLabel"];
    if (!sizeLabel) return;
    [sizeLabel setFont:LMFont(11.5, NO)];
    [sizeLabel setTextColor:LMColorMuted()];
    [sizeLabel setDrawsBackground:NO];
    [sizeLabel setNeedsDisplay:YES];
}

- (void)relayout {
    if (relayoutGuard || !window) return;
    relayoutGuard = YES;
    NSView *content = [window contentView];
    NSRect bounds = [content bounds];
    CGFloat w = NSWidth(bounds), h = NSHeight(bounds);
    [backdrop setFrame:bounds];

    // 48px toolbar strip (backdrop is unflipped: y = h - 40, height = 32)
    CGFloat tbY = h - kDemoHeaderH + 8.0;
    CGFloat lx = 12.0;
    [sendBtn setFrame:NSMakeRect(lx, tbY, 88, LMSizeControl)]; lx += 96.0;
    [attachBtn setFrame:NSMakeRect(lx, tbY, 86, LMSizeControl)]; lx += 94.0;
    [ccBtn setFrame:NSMakeRect(lx, tbY, 46, LMSizeControl)]; lx += 52.0;
    [bccBtn setFrame:NSMakeRect(lx, tbY, 52, LMSizeControl)]; lx += 58.0;
    [addrBtn setFrame:NSMakeRect(lx, tbY, 34, LMSizeControl)]; lx += 42.0;
    [draftBtn setFrame:NSMakeRect(lx, tbY, 116, LMSizeControl)];

    CGFloat rx = w - 12.0;
    if (pgpSignBtn) {
        rx -= 72.0;
        [pgpSignBtn setFrame:NSMakeRect(rx, tbY, 72, LMSizeControl)];
        rx -= 6.0;
    }
    if (pgpEncryptBtn) {
        rx -= 94.0;
        [pgpEncryptBtn setFrame:NSMakeRect(rx, tbY, 94, LMSizeControl)];
    }

    BOOL showCc = [controller showCc];
    BOOL showBcc = [controller showBcc];
    ccBtn->toggled = showCc;
    bccBtn->toggled = showBcc;
    [ccBtn setNeedsDisplay:YES];
    [bccBtn setNeedsDisplay:YES];

    NSPopUpButton *acct = [controller valueForKey:@"accountPopUpButton"];
    NSTextField *toLabel = [controller valueForKey:@"toLabel"];
    NSTextField *toText = [controller valueForKey:@"toText"];
    NSTextField *ccLabel = [controller valueForKey:@"ccLabel"];
    NSTextField *ccText = [controller valueForKey:@"ccText"];
    NSTextField *bccLabel = [controller valueForKey:@"bccLabel"];
    NSTextField *bccText = [controller valueForKey:@"bccText"];
    NSTextField *subjLabel = [controller valueForKey:@"subjectLabel"];
    NSTextField *subjText = [controller valueForKey:@"subjectText"];
    NSTextField *sizeLabel = [controller valueForKey:@"sizeLabel"];
    NSScrollView *scrollView = [controller valueForKey:@"scrollView"];

    CGFloat labelX = 12.0, labelW = 62.0, fieldX = 82.0, fieldW = MAX(120.0, w - fieldX - 14.0);
    CGFloat rowH = 28.0, rowGap = 8.0;
    CGFloat y = h - backdrop->toolbarHeight - 10.0 - rowH;

    if (fromLabel) [fromLabel setFrame:NSMakeRect(labelX, y + 4, labelW, 20)];
    if (acct) [acct setFrame:NSMakeRect(fieldX, y, fieldW, rowH)];
    y -= (rowH + rowGap);

    if (toLabel) [toLabel setFrame:NSMakeRect(labelX, y + 4, labelW, 20)];
    if (toText) [toText setFrame:NSMakeRect(fieldX, y, fieldW, rowH)];
    y -= (rowH + rowGap);

    if (showCc) {
        if (ccLabel) [ccLabel setFrame:NSMakeRect(labelX, y + 4, labelW, 20)];
        if (ccText) [ccText setFrame:NSMakeRect(fieldX, y, fieldW, rowH)];
        y -= (rowH + rowGap);
    }
    if (showBcc) {
        if (bccLabel) [bccLabel setFrame:NSMakeRect(labelX, y + 4, labelW, 20)];
        if (bccText) [bccText setFrame:NSMakeRect(fieldX, y, fieldW, rowH)];
        y -= (rowH + rowGap);
    }

    if (subjLabel) [subjLabel setFrame:NSMakeRect(labelX, y + 4, labelW, 20)];
    if (subjText) [subjText setFrame:NSMakeRect(fieldX, y, fieldW, rowH)];

    CGFloat statusH = 26.0;
    CGFloat statusTop = y - 10.0;
    CGFloat statusBottom = MAX(80.0, statusTop - statusH);
    backdrop->statusTopY = statusBottom + statusH;
    backdrop->statusBottomY = statusBottom;

    if (sizeLabel) {
        [sizeLabel setFrame:NSMakeRect(16, statusBottom + 4, MAX(120.0, w - 190.0), 18)];
    }
    [composeProgress setFrame:NSMakeRect(MAX(140.0, w - 156.0), statusBottom + 7, 140.0, LMSizeProgressHeight)];
    if (scrollView) {
        [scrollView setFrame:NSMakeRect(0, 0, w, statusBottom)];
    }

    [backdrop setNeedsDisplay:YES];
    relayoutGuard = NO;
}

- (void)applyTheme {
    if (!window) return;
    LMAppearanceRefresh();
    LMPalette p = LMPaletteCurrent();
    NSColor *winBg = LMRawColor(p.windowBg);
    NSColor *surfaceBg = LMRawColor(p.controlBg);
    NSColor *canvasBg = LMRawColor(p.canvas);
    NSColor *inkColor = LMRawColor(p.ink);
    NSColor *mutedColor = LMRawColor(p.muted);
    [window setBackgroundColor:winBg];

    NSArray *labels = [NSArray arrayWithObjects:
        fromLabel ?: (id)[NSNull null],
        [controller valueForKey:@"toLabel"] ?: (id)[NSNull null],
        [controller valueForKey:@"ccLabel"] ?: (id)[NSNull null],
        [controller valueForKey:@"bccLabel"] ?: (id)[NSNull null],
        [controller valueForKey:@"subjectLabel"] ?: (id)[NSNull null], nil];
    for (id obj in labels) {
        if (![obj isKindOfClass:[NSTextField class]]) continue;
        NSTextField *lbl = (NSTextField *)obj;
        [lbl setFont:LMFont(12.5, YES)];
        [lbl setAlignment:NSRightTextAlignment];
        [lbl setDrawsBackground:NO];
        [lbl setTextColor:mutedColor];
        [lbl setNeedsDisplay:YES];
    }

    NSPopUpButton *acct = [controller valueForKey:@"accountPopUpButton"];
    if (acct) {
        [acct setFont:LMFont(12.5, NO)];
        [acct setNeedsDisplay:YES];
    }

    NSArray *fields = [NSArray arrayWithObjects:
        [controller valueForKey:@"toText"] ?: (id)[NSNull null],
        [controller valueForKey:@"ccText"] ?: (id)[NSNull null],
        [controller valueForKey:@"bccText"] ?: (id)[NSNull null],
        [controller valueForKey:@"subjectText"] ?: (id)[NSNull null], nil];
    for (id obj in fields) {
        if (![obj isKindOfClass:[NSTextField class]]) continue;
        NSTextField *tf = (NSTextField *)obj;
        [tf setFont:LMFont(13, NO)];
        [tf setDrawsBackground:YES];
        [tf setBackgroundColor:surfaceBg];
        [tf setTextColor:inkColor];
        LMSyncTextFieldEditor(tf);
        [tf setNeedsDisplay:YES];
    }

    [self refreshSizeLabelStyle];

    NSScrollView *sv = [controller valueForKey:@"scrollView"];
    if (sv) {
        [sv setBorderType:NSNoBorder];
        [sv setDrawsBackground:YES];
        [sv setBackgroundColor:canvasBg];
        NSClipView *clip = [sv contentView];
        if ([clip isKindOfClass:[NSClipView class]]) {
            [clip setDrawsBackground:YES];
            [clip setBackgroundColor:canvasBg];
        }
        [sv setNeedsDisplay:YES];
    }

    NSTextView *tv = [controller valueForKey:@"textView"];
    if ([tv isKindOfClass:[NSTextView class]]) {
        NSFont *bodyFont = LMFont(14, NO);
        [tv setDrawsBackground:YES];
        [tv setBackgroundColor:canvasBg];
        [tv setTextColor:inkColor];
        [tv setInsertionPointColor:inkColor];
        [tv setTextContainerInset:NSMakeSize(16, 12)];
        LMConfigureTextViewLinks(tv, p);
        NSMutableDictionary *typing = [NSMutableDictionary dictionaryWithDictionary:[tv typingAttributes] ?: [NSDictionary dictionary]];
        [typing setObject:inkColor forKey:NSForegroundColorAttributeName];
        if (![typing objectForKey:NSFontAttributeName]) [typing setObject:bodyFont forKey:NSFontAttributeName];
        [tv setTypingAttributes:typing];
        NSTextStorage *storage = [tv textStorage];
        if (storage && [storage length] > 0) {
            [storage addAttribute:NSForegroundColorAttributeName value:inkColor range:NSMakeRange(0, [storage length])];
        }
        [tv setNeedsDisplay:YES];
    }

    for (NSView *sub in [backdrop subviews]) [sub setNeedsDisplay:YES];
    [backdrop setNeedsDisplay:YES];
}
@end

static void (*origEditWindowDidLoad)(id, SEL);
static void (*origEditAdjustWidgets)(id, SEL);
static void (*origEditUpdateSizeLabel)(id, SEL);
static void (*origEditLoadAccessoryViews)(id, SEL);

static ComposeChrome *ensureComposeChrome(id ewc) {
    NSWindow *w = [ewc window];
    if (!w) return nil;
    NSValue *key = [NSValue valueWithPointer:w];
    NSMutableDictionary *map = composeChromeMap();
    ComposeChrome *chrome = [map objectForKey:key];
    if (!chrome) {
        chrome = [[[ComposeChrome alloc] initWithController:ewc] autorelease];
        if (chrome) [map setObject:chrome forKey:key];
    }
    return chrome;
}

static void lmEditWindowDidLoad(id self, SEL _cmd) {
    origEditWindowDidLoad(self, _cmd);
    ensureComposeChrome(self);
}

static void lmEditAdjustWidgets(id self, SEL _cmd) {
    origEditAdjustWidgets(self, _cmd);
    NSWindow *w = [self window];
    ComposeChrome *chrome = w ? [composeChromeMap() objectForKey:[NSValue valueWithPointer:w]] : nil;
    if (chrome) {
        [chrome relayout];
        [chrome applyTheme];
    }
}

static void lmEditUpdateSizeLabel(id self, SEL _cmd) {
    origEditUpdateSizeLabel(self, _cmd);
    NSWindow *w = [self window];
    ComposeChrome *chrome = w ? [composeChromeMap() objectForKey:[NSValue valueWithPointer:w]] : nil;
    if (chrome) [chrome refreshSizeLabelStyle];
}

static void lmEditLoadAccessoryViews(id self, SEL _cmd) {
    origEditLoadAccessoryViews(self, _cmd);
    ComposeChrome *chrome = ensureComposeChrome(self);
    if (chrome) [chrome syncAndHideStockToolbar];
}

static void installComposeHooks(void) {
    static BOOL installed = NO;
    if (installed) return;
    Class cls = NSClassFromString(@"EditWindowController");
    if (!cls) return;
    installed = YES;
    Method mLoad = class_getInstanceMethod(cls, @selector(windowDidLoad));
    if (mLoad) {
        origEditWindowDidLoad = (void (*)(id, SEL))method_getImplementation(mLoad);
        method_setImplementation(mLoad, (IMP)lmEditWindowDidLoad);
    }
    Method mAdj = class_getInstanceMethod(cls, @selector(_adjustWidgetsPosition));
    if (mAdj) {
        origEditAdjustWidgets = (void (*)(id, SEL))method_getImplementation(mAdj);
        method_setImplementation(mAdj, (IMP)lmEditAdjustWidgets);
    }
    Method mSize = class_getInstanceMethod(cls, @selector(_updateSizeLabel));
    if (mSize) {
        origEditUpdateSizeLabel = (void (*)(id, SEL))method_getImplementation(mSize);
        method_setImplementation(mSize, (IMP)lmEditUpdateSizeLabel);
    }
    Method mAcc = class_getInstanceMethod(cls, @selector(_loadAccessoryViews));
    if (mAcc) {
        origEditLoadAccessoryViews = (void (*)(id, SEL))method_getImplementation(mAcc);
        method_setImplementation(mAcc, (IMP)lmEditLoadAccessoryViews);
    }
}

@implementation MailDemo
- (id)init {
    if ((self = [super init])) {
        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        [nc addObserver:self selector:@selector(started:) name:NSApplicationDidFinishLaunchingNotification object:nil];
        [nc addObserver:self selector:@selector(windowDidBecomeKey:) name:NSWindowDidBecomeKeyNotification object:nil];
        installComposeHooks();
        installAlertHook();
    }
    return self;
}
- (void)windowDidBecomeKey:(NSNotification *)n {
    NSWindow *w = [n object];
    id wc = [w windowController];
    if (wc && [wc isKindOfClass:NSClassFromString(@"EditWindowController")]) {
        ComposeChrome *chrome = ensureComposeChrome(wc);
        [chrome syncAndHideStockToolbar];
        [chrome applyTheme];
    }
}
- (void)started:(NSNotification *)n {
    [NSApp setApplicationIconImage:mailIcon()];
    installComposeHooks();
    [self performSelector:@selector(loadInbox) withObject:nil afterDelay:0.25];
}
- (void)loadInbox {
    NSWindow *w = [[NSClassFromString(@"GNUMail") allMailWindows] firstObject];
    id c = [w windowController];
    if ((![c folder] || (!getenv("LUMEN_PERSONAL") && ![[c folder] countVisible])) && attempts++ < 40) {
        [self performSelector:@selector(loadInbox) withObject:nil afterDelay:0.15];
        return;
    }
    if (!w) return;
    BOOL native = getenv("LUMEN_NATIVE") != NULL;
    NSRect screen = [[w screen] visibleFrame];
    // The stock viewer maps before the folder title and layout are ready.
    // Map the finished native toplevel so labwc can match its title rule.
    if (native) [w orderOut:nil];
    [[w toolbar] setVisible:NO];
    [w setMinSize:NSMakeSize(1000, 540)];
    [w setFrame:NSMakeRect(0, 0, MIN(1290, NSWidth(screen) - 40), MIN(844, NSHeight(screen) - 100)) display:NO];
    [w center];
    NSView *root = [w contentView];
    for (NSView *v in [root subviews]) [v setHidden:YES];
    MailSurface *surface = [[[MailSurface alloc] initWithFrame:[root bounds]] autorelease];
    [surface setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [root addSubview:surface];
    [surface install:c];
    [LMGoogleView install:@"mail" title:@"Gmail Inbox"];
    [LMHeaderClass() attachTo:surface title:@"Mail"];
    if (native) {
        [w setInitialFirstResponder:[c dataView]];
        [w makeKeyAndOrderFront:nil];
    }
    [w makeFirstResponder:[c dataView]];
    NSLog(@"Demo: %ld rows, %ld selected", (long)[[c dataView] numberOfRows], (long)[[c dataView] selectedRow]);
}
@end
