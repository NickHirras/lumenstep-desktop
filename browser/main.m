// SPDX-License-Identifier: GPL-2.0-or-later
#import "LumenUtility.inc"
#import "LumenTabSidebar.inc"
#import "LumenProgress.inc"
#import "LumenMenu.h"
#import "Engine.h"

static BOOL expressiveCheck;

@interface WebTab : NSObject {
@public
    int key;
    NSString *title, *address, *message, *pending;
    NSImage *icon;
    NSCache *historyIcons;
    double progress;
    BOOL loading, canBack, canForward, loadCommitted, hasProgress, stopped;
}
@end
@implementation WebTab
- (void)dealloc {
    [icon release]; [historyIcons release];
    [title release]; [address release]; [message release]; [pending release];
    [super dealloc];
}
@end

@interface BrowserBarButton : LMBarButton
- (BOOL)isPressActive;
- (BOOL)isSymbolAnimating;
@end
@implementation BrowserBarButton
- (BOOL)isPressActive { return motion.press.end != 0 || motion.press.value > 0.001; }
- (BOOL)isSymbolAnimating { return motion.thumb.end != 0 || symbolPulse.end != 0; }
@end

// Wavy page-load indicator tucked cleanly along the navigation seam.
// Never shifts layout, intercepts pointer input, or dirties LMWebView.
@interface LMSeamProgress : LMProgress {
    LMSpring visibility;
    NSTimeInterval fadeRequested;
    BOOL showing;
    CGFloat baseThickness;
}
- (void)beginLoading;
- (void)updateFraction:(double)fraction determinate:(BOOL)determinate;
- (void)finishLoading:(BOOL)completed;
- (void)resetImmediately;
- (BOOL)isShowing;
@end

@implementation LMSeamProgress
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        baseThickness = 2.5;
        trackThickness = baseThickness;
        visibility = (LMSpring){.value = 0.0, .destination = 0.0, .spec = LMSpringEffectsDefault};
        [self setWavy:YES];
        [super setActive:NO];
    }
    return self;
}
- (NSView *)hitTest:(NSPoint)point { return nil; }
- (BOOL)isShowing { return showing; }
- (BOOL)canAnimateVisibility {
    NSWindow *win = [self window];
    return [win isKeyWindow] && [win isVisible] && ![win isMiniaturized] && !LMReducedMotion();
}
- (void)beginLoading {
    [self setHidden:NO];
    showing = YES;
    [self setWorking:YES];
    [self setCompleted:0 total:0 label:@"Loading page"];
    LMSpringTargetSpec(&visibility, 1.0, LMMotionNow(), LMSpringEffectsDefault, ![self canAnimateVisibility]);
    [self setNeedsDisplay:YES];
}
- (void)updateFraction:(double)fraction determinate:(BOOL)determinate {
    if (!showing || [self isHidden]) {
        [self setHidden:NO];
        showing = YES;
        LMSpringTargetSpec(&visibility, 1.0, LMMotionNow(), LMSpringEffectsDefault, ![self canAnimateVisibility]);
    }
    [self setWorking:YES];
    if (!determinate || fraction <= 0.0) {
        [self setCompleted:0 total:0 label:@"Loading page"];
    } else {
        NSUInteger pct = (NSUInteger)llround(MIN(1.0, MAX(0.01, fraction)) * 100.0);
        [self setCompleted:MIN((NSUInteger)99, MAX((NSUInteger)1, pct)) total:100 label:@"Loading page"];
    }
    [self setNeedsDisplay:YES];
}
- (void)finishLoading:(BOOL)completed {
    if (!showing && [self isHidden]) return;
    showing = NO;
    BOOL instant = ![self canAnimateVisibility];
    if (completed) [self setCompleted:100 total:100 label:@"Loading page"];
    [self setWorking:NO];
    LMSpringTargetSpec(&visibility, 0.0, LMMotionNow(), LMSpringEffectsDefault, instant);
    if (instant || visibility.value <= 0.015) {
        visibility.value = visibility.destination = 0.0;
        visibility.velocity = visibility.end = 0;
        trackThickness = baseThickness;
        [super setActive:NO];
    } else {
        [self setNeedsDisplay:YES];
    }
}
- (void)resetImmediately {
    showing = NO;
    visibility = (LMSpring){.value = 0.0, .destination = 0.0, .spec = LMSpringEffectsDefault};
    trackThickness = baseThickness;
    [self setWorking:NO];
    [super setActive:NO];
}
- (void)drawRect:(NSRect)dirty {
    NSRect bounds = [self bounds];
    if (NSWidth(bounds) <= 0 || NSHeight(bounds) <= 0) return;
    NSTimeInterval now = LMMotionNow();
    BOOL animate = [self canAnimateVisibility];
    if (!animate)
        LMSpringTargetSpec(&visibility, visibility.destination, now, LMSpringEffectsDefault, YES);
    BOOL visMoving = LMSpringAdvance(&visibility, now);
    double v = MIN(1.0, MAX(0.0, visibility.value));
    if (!showing && v <= 0.015) {
        trackThickness = baseThickness;
        [super setActive:NO];
        return;
    }
    trackThickness = MAX(0.8, baseThickness * v);
    CGFloat clipH = MAX(1.0, NSHeight(bounds) * v);
    NSRect clip = NSMakeRect(NSMinX(bounds), NSMidY(bounds) - clipH * 0.5, NSWidth(bounds), clipH);
    [NSGraphicsContext saveGraphicsState];
    [NSBezierPath clipRect:clip];
    [super drawRect:dirty];
    [NSGraphicsContext restoreGraphicsState];
    if (animate && visMoving) LMRequestFrame(self, &fadeRequested);
}
@end

@interface BrowserTabItem : BrowserBarButton {
    NSString *resultTitle, *resultDetail, *anchoredLabel;
    BOOL anchoredSidebarRow;
}
- (void)setResultTitle:(NSString *)title detail:(NSString *)detail;
- (void)setAnchoredLabel:(NSString *)label;
- (void)setAnchoredSidebarRow:(BOOL)flag;
@end

@implementation BrowserTabItem
- (void)dealloc {
    [resultTitle release];
    [resultDetail release];
    [anchoredLabel release];
    [super dealloc];
}
- (void)setResultTitle:(NSString *)title detail:(NSString *)detail {
    if (resultTitle != title) { [resultTitle release]; resultTitle = [title copy]; }
    if (resultDetail != detail) { [resultDetail release]; resultDetail = [detail copy]; }
}
- (void)setAnchoredLabel:(NSString *)label {
    if (anchoredLabel != label) { [anchoredLabel release]; anchoredLabel = [label copy]; }
}
- (void)setAnchoredSidebarRow:(BOOL)flag { anchoredSidebarRow = flag; }
- (BOOL)becomeFirstResponder {
    if ([[self target] respondsToSelector:@selector(focusChanged:)])
        [(LMTabSidebar *)[self target] focusChanged:YES];
    return [super becomeFirstResponder];
}
- (BOOL)resignFirstResponder {
    if ([[self target] respondsToSelector:@selector(focusChanged:)])
        [(LMTabSidebar *)[self target] focusChanged:NO];
    return [super resignFirstResponder];
}
- (void)keyDown:(NSEvent *)event {
    NSString *s = [event charactersIgnoringModifiers];
    unichar c = [s length] ? [s characterAtIndex:0] : 0;
    if ((c == NSUpArrowFunctionKey || c == NSDownArrowFunctionKey) &&
        [[self target] respondsToSelector:@selector(step:)]) {
        [(LMTabSidebar *)[self target] step:c == NSUpArrowFunctionKey ? -1 : 1];
    } else {
        [super keyDown:event];
    }
}
- (void)drawRect:(NSRect)rect {
    if (!anchoredSidebarRow) {
        [super drawRect:rect];
        return;
    }
    NSInteger savedIcon = barIcon;
    barIcon = -1;
    [super drawRect:rect];
    barIcon = savedIcon;

    NSRect box = [self bounds];
    BOOL enabled = [self isEnabled];
    BOOL isRTL = LMViewIsRTL(self);
    unsigned fgHex = !enabled ? palette.disabledText : primary ? palette.onAccent :
        barDestructive ? palette.critical : marked ? palette.accentText : palette.ink;

    if (resultTitle) {
        CGFloat width = MAX(0, NSWidth(box) - 2 * LMSpace2);
        CGFloat y = floor((NSHeight(box) - LMTypeLabelHeight - LMTypeCaptionHeight) * 0.5);
        NSRect titleRect = LMLogicalRect(box, NSMakeRect(LMSpace2, y, width, LMTypeLabelHeight), isRTL);
        NSRect detailRect = LMLogicalRect(box, NSMakeRect(LMSpace2, y + LMTypeLabelHeight, width, LMTypeCaptionHeight + 2), isRTL);
        LMDrawLabel(resultTitle, titleRect, LMFont(LMTypeLabelSize, marked),
                    LMRawColor(marked ? palette.accentText : palette.ink));
        LMDrawLabel(resultDetail, detailRect, LMFont(LMTypeCaptionSize, NO),
                    LMRawColor(palette.mutedStrong));
        return;
    }

    CGFloat press = LMReducedMotion() ? 0.0 : MAX(0.0, motion.press.value);
    CGFloat iconScale = 1.0 - LMSpringCompression * press;
    CGFloat baseSide = MIN(LMSizeIcon, MIN(NSWidth(box), NSHeight(box)));
    CGFloat leadX = round((LMSizeTarget - baseSide) * 0.5);
    NSRect baseSlot = LMLogicalRect(box,
        NSMakeRect(leadX, round(NSMidY(box) - baseSide * 0.5), baseSide, baseSide), isRTL);
    NSRect dest = (press > 0.001)
        ? NSInsetRect(baseSlot, baseSide * (1.0 - iconScale) * 0.5, baseSide * (1.0 - iconScale) * 0.5)
        : baseSlot;

    if (savedIcon >= 0) {
        LMDrawIcon((LMIcon)savedIcon, dest, LMRawColor(fgHex), isRTL);
    } else if ([self image]) {
        [[self image] drawInRect:dest fromRect:NSZeroRect operation:NSCompositeSourceOver
            fraction:1.0 respectFlipped:YES hints:nil];
    } else {
        LMDrawIcon(LMIconDocument, dest, LMColorMuted(), NO);
    }

    CGFloat textStart = leadX + baseSide + LMSpace2;
    CGFloat textWidth = NSWidth(box) - textStart - leadX;
    if ([anchoredLabel length] && textWidth > LMSpace2) {
        NSFont *font = marked ? LMFont([[self font] pointSize], YES) : [self font];
        NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
            font, NSFontAttributeName,
            LMRawColor(fgHex), NSForegroundColorAttributeName, nil];
        NSString *fitted = LMFit(anchoredLabel, textWidth, attrs);
        NSSize size = [fitted sizeWithAttributes:attrs];
        NSRect labelRect = LMLogicalRect(box,
            NSMakeRect(textStart, round(NSMidY(box) - size.height * 0.5), size.width, size.height), isRTL);
        [fitted drawAtPoint:labelRect.origin withAttributes:attrs];
    }
}
@end

@interface BrowserTabSidebar : LMTabSidebar {
    NSInteger lastActiveKey;
    CGFloat lastActiveY;
    BOOL lastSearching, inTransitionLayout;
}
- (LMBarField *)searchField;
- (BrowserBarButton *)createButton;
- (BrowserBarButton *)findButton;
- (BrowserBarButton *)pinButton;
- (LMBarMark *)selectionMark;
- (BOOL)isTransitionRunning;
- (void)syncAppearance;
@end

@implementation BrowserTabSidebar
- (LMBarButton *)buttonIn:(NSView *)parent action:(SEL)selector {
    BrowserTabItem *b = [[[BrowserTabItem alloc] initWithFrame:NSZeroRect] autorelease];
    [b setTarget:self];
    [b setAction:selector];
    [b setAnchoredSidebarRow:!sel_isEqual(selector, @selector(close:))];
    if (sel_isEqual(selector, @selector(choose:))) [b setDrawsSelectedBackground:NO];
    if (sel_isEqual(selector, @selector(close:))) [b setIcon:LMIconClose];
    [parent addSubview:b];
    return b;
}
- (id)initWithOwner:(id<LMTabSidebarDelegate>)delegate {
    if ((self = [super initWithOwner:delegate])) {
        lastActiveKey = NSNotFound;
        lastActiveY = -1.0;
        [mark removeFromSuperview];
        mark = [[[LMVerticalPillMark alloc] initWithFrame:NSZeroRect] autorelease];
        [list addSubview:mark positioned:NSWindowBelow relativeTo:nil];
        [create setIcon:LMIconPlus];
        [create setOutlined:YES];
        [find setIcon:LMIconSearch];
        [find setOutlined:YES];
        [pin setIcon:LMIconPin];
        [pin setOutlined:YES];
    }
    return self;
}
- (LMBarField *)searchField { return query; }
- (BrowserBarButton *)createButton { return (BrowserBarButton *)create; }
- (BrowserBarButton *)findButton { return (BrowserBarButton *)find; }
- (BrowserBarButton *)pinButton { return (BrowserBarButton *)pin; }
- (LMBarMark *)selectionMark { return mark; }
- (BOOL)isTransitionRunning { return [motion isRunning]; }
- (void)syncAppearance {
    LMPalette p = LMPaletteCurrent();
    [query setTextColor:LMRawColor(p.ink)];
    [query setBackgroundColor:LMRawColor(p.controlBg)];
    LMSyncTextFieldEditor(query);
    [summary setTextColor:LMRawColor(p.muted)];
    [self arrange];
}
- (void)create:(id)sender { [owner newTab:sender]; }
- (void)searchTabs:(id)sender {
    if (sender != find) [find acknowledgePress];
    if (searching && sender == find) { [self endSearch]; [self focusSelection]; return; }
    if (!searching) {
        savedScroll = [pane documentVisibleRect].origin;
        searching = YES;
        [self cancelDelay];
        expanded = YES;
        [self filterTabs];
        [motion setExpanded:YES animated:!LMReducedMotion()];
        [self revealSelection];
    }
    [[self window] makeFirstResponder:query];
    [query selectText:self];
    LMSyncTextFieldEditor(query);
}
- (void)togglePin:(id)sender {
    if (sender != pin) [pin acknowledgePress];
    [super togglePin:sender];
}
- (void)transition:(LMTransition *)sender layoutAtProgress:(CGFloat)progress {
    NSRect frame = area;
    CGFloat rawW = round(LMSizeHeader + (LMLayoutNavigationInitial - LMSizeHeader) * progress);
    frame.size.width = MIN(MAX(LMSizeHeader, NSWidth(area)), MAX(LMSizeHeader, rawW));
    if (rtl) frame.origin.x = NSMaxX(area) - NSWidth(frame);
    if (!NSEqualRects(frame, [self frame])) {
        if (tracking) [self removeTrackingRect:tracking];
        [[self superview] setNeedsDisplayInRect:[self frame]];
        [self setFrame:frame];
        tracking = [self addTrackingRect:[self bounds] owner:self userData:NULL assumeInside:inside];
    }
    inTransitionLayout = YES;
    [self arrange];
    inTransitionLayout = NO;
}
- (NSRect)layoutIn:(NSRect)bounds minimumPage:(CGFloat)minimum {
    BOOL firstLayout = NSIsEmptyRect(area);
    BOOL boundsChanged = !NSEqualRects(area, bounds);
    BOOL heightChanged = NSHeight(area) != NSHeight(bounds);
    area = bounds;
    rtl = LMViewIsRTL(self);
    CGFloat reserved = (pinned && NSWidth(area) >= minimum + LMLayoutNavigationInitial)
        ? LMLayoutNavigationInitial : LMSizeHeader;
    if (firstLayout || boundsChanged) {
        inTransitionLayout = YES;
        [motion setExpanded:expanded animated:NO];
        inTransitionLayout = NO;
    } else {
        [motion setExpanded:expanded animated:!LMReducedMotion()];
    }
    if (heightChanged) [self revealSelection];
    if (!rtl) bounds.origin.x += reserved;
    bounds.size.width -= reserved;
    return bounds;
}
- (void)arrange {
    CGFloat w = NSWidth([self bounds]), h = NSHeight([self bounds]);
    if (!w || !h) return;
    rtl = LMViewIsRTL(self);
    CGFloat inset = LMSpace2, size = LMSizeTarget;
    BOOL wide = w >= LMLayoutNavigationMin;
    LMPalette p = LMPaletteCurrent();

    [query setHidden:!searching];
    [summary setHidden:!searching];
    [create setHidden:searching];
    [query setTextColor:LMRawColor(p.ink)];
    [query setBackgroundColor:LMRawColor(p.controlBg)];
    LMSyncTextFieldEditor(query);
    if (searching) {
        [query setFrame:NSMakeRect(inset, inset, w - 2 * inset, size)];
        [summary setFrame:NSMakeRect(inset, LMSizeHeader, w - 2 * inset, LMTypeLabelHeight)];
        [summary setTextColor:LMRawColor(p.muted)];
    }

    [find setFrame:NSMakeRect(inset, h - LMSizeHeader - inset - size, w - 2 * inset, size)];
    NSString *searchAction = searching ? @"End Search" : @"Search Tabs";
    [find setIcon:searching ? LMIconClose : LMIconSearch];
    [(BrowserTabItem *)find setAnchoredLabel:searchAction];
    [find configure:searchAction label:@"" selected:searching palette:p];

    [create setFrame:NSMakeRect(inset, inset, w - 2 * inset, size)];
    [create setIcon:LMIconPlus];
    [(BrowserTabItem *)create setAnchoredLabel:@"New Tab"];
    [create configure:@"New Tab" label:@"" selected:NO palette:p];

    [pin setFrame:NSMakeRect(inset, h - inset - size, w - 2 * inset, size)];
    NSString *pinAction = pinned ? @"Collapse Tabs" : @"Pin Tabs Open";
    [pin setIcon:LMIconPin];
    [(BrowserTabItem *)pin setAnchoredLabel:pinAction];
    [pin configure:pinAction label:@"" selected:pinned palette:p];

    CGFloat top = LMSizeHeader + (searching ? LMTypeLabelHeight : 0);
    [pane setFrame:NSMakeRect(0, top, w, MAX(0, h - top - 2 * LMSizeHeader))];
    BOOL details = searching && [owner respondsToSelector:@selector(tabDetailForID:)];
    CGFloat rowHeight = details ? LMSizeHeader : LMSizeRow;
    CGFloat height = (searching ? [matches count] : [keys count]) * rowHeight;
    [list setFrameSize:NSMakeSize(w, height)];
    CGFloat width = [pane contentSize].width;
    [list setFrameSize:NSMakeSize(width, height)];
    [mark setFrame:[list bounds]];

    BOOL modeChanged = (searching != lastSearching);
    lastSearching = searching;

    NSInteger activeKey = NSNotFound;
    NSRect activeMain = NSZeroRect;
    NSUInteger visible = 0;
    BOOL canFetchIcons = [owner respondsToSelector:@selector(tabIconForID:)];
    for (NSUInteger i = 0; i < [keys count]; ++i) {
        NSNumber *key = [keys objectAtIndex:i];
        NSString *title = [titles objectAtIndex:i];
        BrowserTabItem *b = [buttons objectForKey:key];
        LMBarButton *x = [closers objectForKey:key];
        BOOL hidden = searching && ![matches containsObject:key];
        [b setHidden:hidden];
        [x setHidden:!wide || searching];
        if (hidden) continue;
        CGFloat y = visible++ * rowHeight;
        CGFloat gap = MIN(inset, MAX(0, (width - size) / 2));
        NSRect row = NSMakeRect(gap, y, width - 2 * gap, rowHeight);
        NSRect main = row;
        if (wide && !searching) {
            main.size.width -= size;
            if (rtl) main.origin.x += size;
        }
        [b setFrame:main];
        NSString *number = [NSString stringWithFormat:@"%lu", (unsigned long)i + 1];
        NSString *name = [NSString stringWithFormat:@"%@, %@ of %lu", title, number, (unsigned long)[keys count]];
        BOOL isActive = searching ? [candidate isEqual:key] : (selected == [key integerValue]);
        NSString *detail = details ? [owner tabDetailForID:[key integerValue]] : nil;
        if ([detail length]) name = [NSString stringWithFormat:@"%@, %@", name, detail];
        [b setResultTitle:[detail length] ? title : nil detail:detail];
        [b setImage:(!details && canFetchIcons) ? [owner tabIconForID:[key integerValue]] : nil];
        [b setAnchoredLabel:[detail length] ? nil : title];
        [b configure:name label:@"" selected:isActive palette:p];
        if (wide && !searching) {
            [x setFrame:NSMakeRect(rtl ? gap : NSMaxX(row) - size, y, size, LMSizeRow)];
            [x setIcon:LMIconClose];
            [x configure:[@"Close " stringByAppendingString:name] label:@"" selected:NO palette:p];
        }
        if (isActive) {
            activeKey = [key integerValue];
            activeMain = main;
        }
    }

    LMVerticalPillMark *pillMark = (LMVerticalPillMark *)mark;
    if (NSIsEmptyRect(activeMain)) {
        [mark setHidden:YES];
        lastActiveKey = NSNotFound;
        lastActiveY = -1.0;
    } else {
        [mark setHidden:NO];
        BOOL keyChanged = (lastActiveKey != NSNotFound && activeKey != lastActiveKey);
        BOOL slotMoved = (!inTransitionLayout && !modeChanged && lastActiveY >= 0 &&
                          fabs(NSMinY(activeMain) - lastActiveY) > 0.5);
        if (inTransitionLayout && !keyChanged && !modeChanged) {
            [pillMark syncHorizontalSpan:activeMain palette:p];
        } else {
            BOOL shouldAnimate = !modeChanged && (keyChanged || slotMoved) && !LMReducedMotion();
            [pillMark selectVerticalRect:activeMain palette:p animated:shouldAnimate];
        }
        lastActiveKey = activeKey;
        lastActiveY = NSMinY(activeMain);
    }
    [self setNeedsDisplay:YES];
}
@end

@class Surface;
static NSMutableArray *tabs;
static WebTab *active;
static Surface *surface;
static BrowserTabSidebar *sidebar;
static LMDocumentWindow *window;
static LMBarField *location;
static BrowserBarButton *back, *forward, *refresh, *siteInfo, *moreMenu;
static LMSeamProgress *loadProgress;
static NSTextField *status;
static void restoreAddress(void);
static void syncLoadProgress(void);

static int modifiers(NSEvent *event) {
    NSUInteger flags = [event modifierFlags];
    return ((flags & NSShiftKeyMask) ? Shift : 0) |
        ((flags & (NSControlKeyMask|NSCommandKeyMask)) ? Control : 0) |
        ((flags & NSAlternateKeyMask) ? Alt : 0);
}

@interface LMWebView : NSView {
@public
    NSBitmapImageRep *image, *overlay;
    NSRect popup;
    NSTrackingRectTag tracking;
}
@end
static LMWebView *web;

@implementation LMWebView
- (BOOL)isFlipped { return NO; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)becomeFirstResponder { if (!expressiveCheck) engineFocus(true); return YES; }
- (void)setFrame:(NSRect)frame {
    if (tracking) [self removeTrackingRect:tracking];
    [super setFrame:frame];
    tracking = [self addTrackingRect:[self bounds] owner:self userData:NULL assumeInside:NO];
}
- (void)mouseExited:(NSEvent *)e {
    if (!expressiveCheck) enginePointer(Leave,0,0,0,0,0,0);
    [[NSCursor arrowCursor] set];
}
- (BOOL)resignFirstResponder { if (!expressiveCheck) engineFocus(false); return YES; }
- (NSString *)accessibilityLabel { return @"Web page"; }
- (void)drawRect:(NSRect)dirty {
    [LMColorSurfaceBg() set]; NSRectFill(dirty);
    [image drawInRect:[self bounds]];
    [overlay drawInRect:popup];
    if (image && getenv("BROWSER_TEST")) fprintf(stderr,"Draw %.6f\n",LMMotionNow());
}
- (void)pointer:(NSEvent *)event type:(enum Pointer)type clicks:(int)clicks {
    if (expressiveCheck) return;
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    enginePointer(type,p.x,NSHeight([self bounds])-p.y,modifiers(event),clicks,
        type == Wheel ? round([event deltaX]*40) : 0,
        type == Wheel ? round([event deltaY]*40) : 0);
}
- (void)mouseDown:(NSEvent *)e {
    [sidebar endSearch];
    [window makeFirstResponder:self];
    restoreAddress();
    [self pointer:e type:Down clicks:[e clickCount]];
}
- (void)mouseUp:(NSEvent *)e { [self pointer:e type:Up clicks:[e clickCount]]; }
- (void)mouseMoved:(NSEvent *)e { [self pointer:e type:Move clicks:0]; }
- (void)mouseDragged:(NSEvent *)e { [self pointer:e type:Move clicks:1]; }
- (void)scrollWheel:(NSEvent *)e { [self pointer:e type:Wheel clicks:0]; }
- (void)key:(NSEvent *)e down:(BOOL)down {
    if (expressiveCheck) return;
    NSString *text = [e characters];
    if (![text length]) return;
    int c = [text characterAtIndex:0], key = toupper(c < 128 ? c : 0);
    // Chromium expects Windows virtual key codes even on Linux.
    switch (c) {
        case NSDeleteCharacter: case NSBackspaceCharacter: key = 8; c = 0; break;
        case NSDeleteFunctionKey: key = 46; c = 0; break;
        case NSUpArrowFunctionKey: key = 38; c = 0; break;
        case NSDownArrowFunctionKey: key = 40; c = 0; break;
        case NSLeftArrowFunctionKey: key = 37; c = 0; break;
        case NSRightArrowFunctionKey: key = 39; c = 0; break;
        case NSPageUpFunctionKey: key = 33; c = 0; break;
        case NSPageDownFunctionKey: key = 34; c = 0; break;
        case NSHomeFunctionKey: key = 36; c = 0; break;
        case NSEndFunctionKey: key = 35; c = 0; break;
        case NSBackTabCharacter: case NSTabCharacter: key = 9; c = 0; break;
        case NSNewlineCharacter: case NSCarriageReturnCharacter: key = c = 13; break;
        default: if (c >= 0xf700 && c <= 0xf8ff) return;
    }
    engineKey(down,modifiers(e),key,c);
}
- (void)keyDown:(NSEvent *)e { [self key:e down:YES]; }
- (void)keyUp:(NSEvent *)e { [self key:e down:NO]; }
- (void)copy:(id)sender { if (!expressiveCheck) engineAction(Copy); }
- (void)paste:(id)sender { if (!expressiveCheck) engineAction(Paste); }
- (void)cut:(id)sender { if (!expressiveCheck) engineAction(Cut); }
- (void)selectAll:(id)sender { if (!expressiveCheck) engineAction(SelectAll); }
- (void)undo:(id)sender { if (!expressiveCheck) engineAction(Undo); }
- (void)redo:(id)sender { if (!expressiveCheck) engineAction(Redo); }
@end

// CEF owns the source only during OnPaint. Reuse the destination between frames.
void pagePaint(const void *pixels, int w, int h, bool popup, int x, int y) {
    NSBitmapImageRep **rep = popup ? &web->overlay : &web->image;
    if (!pixels || [*rep pixelsWide] != w || [*rep pixelsHigh] != h) {
        [*rep release];
        *rep = pixels ? [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
            pixelsWide:w pixelsHigh:h bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES
            isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:w*4 bitsPerPixel:32] : nil;
    }
    if (popup) web->popup = NSMakeRect(x,NSHeight([web bounds])-y-h,w,h);
    const uint32_t *src = pixels;
    uint32_t *dst = (uint32_t *)[*rep bitmapData];
    if (dst) for (size_t i = 0; i < (size_t)w*h; i++) {
        uint32_t b = src[i];
        dst[i] = (b & 0xff00ff00) | ((b & 255)<<16) | ((b>>16)&255);
    }
    [web setNeedsDisplay:YES];
}

static WebTab *lookup(int key) {
    for (WebTab *item in tabs) if (item->key == key) return item;
    return nil;
}
static void publishTabs(void) {
    NSMutableArray *ids = [NSMutableArray array], *labels = [NSMutableArray array];
    for (WebTab *item in tabs) {
        [ids addObject:[NSNumber numberWithInt:item->key]];
        NSString *name = [item->title length] ? item->title : @"New Tab";
        if ([labels containsObject:name])
            name = [NSString stringWithFormat:@"%@ (%d)",name,item->key];
        [labels addObject:name];
    }
    [sidebar setIDs:ids titles:labels selected:active ? active->key : 0];
}
static void syncStatusColor(BOOL isError) {
    LMPalette p = LMPaletteCurrent();
    [status setTextColor:LMRawColor(isError ? p.critical : p.muted)];
}
static void restoreAddress(void) {
    if (!active) return;
    [location setStringValue:active->address ?: @""];
    syncStatusColor(active->message != nil);
    [status setStringValue:active->message ?: active->pending ?: active->title ?: @""];
}
static void syncLoadProgress(void) {
    if (!active || !loadProgress) return;
    if (active->loading || active->pending != nil) {
        if (active->hasProgress && active->progress > 0.0)
            [loadProgress updateFraction:active->progress determinate:YES];
        else
            [loadProgress updateFraction:0.0 determinate:NO];
    }
}
static void navigation(void) {
    LMPalette p = LMPaletteCurrent();
    [back setEnabled:active->canBack];
    [forward setEnabled:active->canForward];
    [back setIcon:LMIconBack];
    [back configure:@"Back" label:@"" selected:NO palette:p];
    [forward setIcon:LMIconForward];
    [forward configure:@"Forward" label:@"" selected:NO palette:p];
    [refresh setIcon:active->loading ? LMIconClose : LMIconRefresh];
    [refresh configure:active->loading ? @"Stop" : @"Reload" label:@"" selected:NO palette:p];
    [siteInfo setIcon:LMIconSliders];
    [siteInfo configure:@"Page Controls" label:@"" selected:[siteInfo isMenuOpen] palette:p];
    [moreMenu setIcon:LMIconEllipsis];
    [moreMenu configure:@"Browser Menu" label:@"" selected:[moreMenu isMenuOpen] palette:p];
    if (![location currentEditor]) restoreAddress();
}
void pageCursor(bool text, bool link) {
    NSCursor *cursor = text ? [NSCursor IBeamCursor] : link ? [NSCursor pointingHandCursor] : [NSCursor arrowCursor];
    [cursor set];
}
// A back/forward cache restore can omit the favicon notification. Only reuse
// an image for the exact address in this tab's own navigation history.
void pageIconStart(int key, const char *url, bool history) {
    WebTab *item = lookup(key);
    if (!item) return;
    item->loadCommitted = YES;
    if (item->progress > 0.0) item->hasProgress = YES;
    if (item == active && item->loading) syncLoadProgress();
    NSString *address = [NSString stringWithUTF8String:url];
    NSImage *image = history ? [item->historyIcons objectForKey:address] : nil;
    if (!history) [item->historyIcons removeObjectForKey:address];
    if (image == item->icon) return;
    [item->icon release]; item->icon = [image retain];
    if (getenv("BROWSER_TEST")) fprintf(stderr,"Icon %d %s\n",key,image ? "restored" : "cleared");
    publishTabs();
}
void pageIcon(int key, const void *rgba, int w, int h) {
    WebTab *item = lookup(key);
    if (!item || (!rgba && !item->icon)) return;
    [item->icon release]; item->icon = nil;
    if (rgba) {
        NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
            pixelsWide:w pixelsHigh:h bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES
            isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:w*4 bitsPerPixel:32];
        if ([rep bitmapData]) {
            memcpy([rep bitmapData],rgba,(size_t)w*h*4);
            item->icon = [[NSImage alloc] initWithSize:NSMakeSize(w,h)];
            [item->icon addRepresentation:rep];
        }
        [rep release];
    }
    if (item->address) {
        if (item->icon) [item->historyIcons setObject:item->icon forKey:item->address];
        else [item->historyIcons removeObjectForKey:item->address];
    }
    if (getenv("BROWSER_TEST")) fprintf(stderr,"Icon %d %dx%d\n",key,w,h);
    publishTabs();
}
void pageTitle(int key, const char *title) {
    WebTab *item = lookup(key);
    if (!item) return;
    [item->title release]; item->title = [[NSString alloc] initWithUTF8String:title];
    publishTabs();
    if (item == active && ![location currentEditor]) restoreAddress();
    if (getenv("BROWSER_TEST")) fprintf(stderr,"Title %s\n",title);
}
void pageAddress(int key, const char *url, bool isCommitted) {
    WebTab *item = lookup(key);
    if (!item) return;
    [item->message release]; item->message = nil;
    [item->pending release]; item->pending = nil;
    if (isCommitted) {
        [item->address release]; item->address = [[NSString alloc] initWithUTF8String:url];
        if ([sidebar isSearching]) publishTabs();
    } else {
        item->pending = [[NSString alloc] initWithFormat:@"Loading  %s",url];
        item->loadCommitted = NO;
        item->hasProgress = NO;
        item->progress = 0.0;
        item->stopped = NO;
    }
    if (item != active) return;
    if (!isCommitted) [loadProgress beginLoading];
    if ([location currentEditor]) {
        syncStatusColor(NO);
        [status setStringValue:item->address ?: @""];
    } else {
        restoreAddress();
    }
}
void pageProgress(int key, double value) {
    WebTab *item = lookup(key);
    if (!item) return;
    item->progress = MIN(1.0, MAX(0.0, value));
    if ((item->loadCommitted && item->progress > 0.0) || item->progress > 0.15)
        item->hasProgress = YES;
    if (item == active && (item->loading || item->pending != nil)) syncLoadProgress();
}
void pageError(int key, const char *message, const char *url) {
    WebTab *item = lookup(key);
    if (!item) return;
    [item->message release];
    item->message = [[NSString alloc] initWithFormat:@"%s  %s",message,url];
    item->stopped = YES;
    if (item == active) {
        syncStatusColor(YES);
        [status setStringValue:item->message];
        if (!item->loading) [loadProgress finishLoading:NO];
    }
    if (getenv("BROWSER_TEST")) fprintf(stderr,"Error %s\n",message);
}
void pageState(int key, bool loading, bool canBack, bool canForward) {
    WebTab *item = lookup(key);
    if (!item) return;
    BOOL wasLoading = item->loading;
    item->loading = loading; item->canBack = canBack; item->canForward = canForward;
    if (loading && !wasLoading) {
        item->stopped = NO;
        if (!item->loadCommitted) {
            item->hasProgress = NO;
            item->progress = 0.0;
        }
    }
    if (!loading) {
        [item->pending release]; item->pending = nil;
    }
    if (item == active) {
        navigation();
        if (loading) {
            syncLoadProgress();
        } else if (wasLoading || [loadProgress isShowing]) {
            BOOL completed = !item->stopped && !item->message;
            [loadProgress finishLoading:completed];
        }
    }
    if (!loading) {
        item->loadCommitted = NO;
        item->hasProgress = NO;
        item->progress = 0.0;
    }
}

@interface Surface : NSView {
@public
    CGFloat seamY, footerY, pageX, pageW;
    BOOL forceRTL;
}
@end
@implementation Surface
- (BOOL)isFlipped { return YES; }
- (NSUserInterfaceLayoutDirection)userInterfaceLayoutDirection {
    return forceRTL ? NSUserInterfaceLayoutDirectionRightToLeft : [super userInterfaceLayoutDirection];
}
- (void)drawRect:(NSRect)dirty {
    [LMColorHeaderBg() set]; NSRectFill(dirty);
    [LMColorBorder() set];
    CGFloat headerH = LMHeaderClass() ? LMSizeHeader : 0;
    if (seamY > headerH)
        NSRectFill(NSMakeRect(0, seamY - LMStrokeRule, NSWidth([self bounds]), LMStrokeRule));
    if (pageW > 0 && footerY > seamY)
        NSRectFill(NSMakeRect(pageX, footerY, pageW, LMStrokeRule));
}
@end

@interface Browser : NSObject <NSTextFieldDelegate, LMTabSidebarDelegate>
- (void)windowDidResize:(NSNotification *)note;
- (void)focus:(id)sender;
- (void)showPage:(id)sender;
- (void)stopLoading;
@end
@implementation Browser
- (NSString *)tabDetailForID:(NSInteger)key {
    WebTab *item = lookup(key);
    return item ? item->address : nil;
}
- (NSImage *)tabIconForID:(NSInteger)key {
    WebTab *item = lookup(key);
    return item ? item->icon : nil;
}
- (void)tabSidebarLayoutChanged:(LMTabSidebar *)sender { [self windowDidResize:nil]; }
- (void)selectTabID:(NSInteger)key {
    WebTab *item = lookup(key);
    if (!item) return;
    [sidebar endSearch];
    if (item == active) { [self showPage:self]; return; }
    BOOL editing = [location currentEditor] != nil;
    [window makeFirstResponder:nil];
    active = item;
    // Clear both surfaces before showing the next origin in the address field.
    pagePaint(NULL,0,0,false,0,0);
    pagePaint(NULL,0,0,true,0,0);
    if (!expressiveCheck) engineSelect(item->key);
    publishTabs(); navigation();
    if (item->loading || item->pending != nil) syncLoadProgress();
    else [loadProgress resetImmediately];
    if (editing) [self focus:nil]; else [self showPage:nil];
    if (getenv("BROWSER_TEST")) fprintf(stderr,"Active %ld of %lu id %d %s\n",
        (long)[tabs indexOfObject:item]+1,(unsigned long)[tabs count],item->key,
        [item->address UTF8String] ?: "");
}
- (void)openURL:(NSString *)url {
    static int serial;
    WebTab *item = [[[WebTab alloc] init] autorelease];
    item->key = ++serial;
    item->historyIcons = [NSCache new]; [item->historyIcons setCountLimit:32];
    [tabs insertObject:item atIndex:active ? [tabs indexOfObject:active]+1 : 0];
    if (!url && getenv("BROWSER_TEST"))
        url = [NSString stringWithFormat:@"http://127.0.0.1:8765/?tab=%d",item->key];
    NSString *target = url ?: @"https://lumenstep.org/apps/";
    if (expressiveCheck) {
        item->address = [target copy];
        item->title = @"New Tab";
    } else if (!engineOpen(item->key,[target UTF8String])) {
        [tabs removeObject:item]; publishTabs();
        syncStatusColor(YES);
        [status setStringValue:@"Could not create tab"];
        return;
    }
    [self selectTabID:item->key];
    if (url) [self showPage:self];
}
- (void)newTab:(id)sender {
    if (sender != [sidebar createButton]) [[sidebar createButton] acknowledgePress];
    [self openURL:nil];
    [self focus:self];
}
- (void)relaunch:(NSString *)url {
    if (url) [self openURL:url];
    if ([window isMiniaturized]) [window deminiaturize:self];
    [window makeKeyAndOrderFront:self];
    [NSApp activateIgnoringOtherApps:YES];
}
- (BOOL)lumenActivateWithOptions:(NSDictionary *)options {
    (void)options;
    if (!window) return NO;
    [self relaunch:nil];
    return YES;
}
- (BOOL)lumenOpenURLs:(NSArray *)urls action:(NSString *)action options:(NSDictionary *)options {
    (void)action; (void)options;
    if (!window) return NO;
    if (![urls count]) {
        [self relaunch:nil];
        return YES;
    }
    for (NSString *url in urls) {
        if ([url isKindOfClass:[NSString class]] && [url length])
            [self relaunch:url];
    }
    return YES;
}
- (void)closeTabID:(NSInteger)key {
    WebTab *item = lookup(key);
    if (!item) return;
    if ([tabs count] == 1) { [window performClose:self]; return; }
    NSInteger index = [tabs indexOfObject:item];
    if (active == item) {
        WebTab *next = [tabs objectAtIndex:index+1 < [tabs count] ? index+1 : index-1];
        [self selectTabID:next->key];
    }
    [tabs removeObject:item];
    publishTabs();
    if (!expressiveCheck) engineClose(key);
    if (getenv("BROWSER_TEST")) fprintf(stderr,"Closed %ld active %d\n",(long)key,active->key);
}
- (void)closeCurrent:(id)sender { [self closeTabID:active->key]; }
- (void)cycle:(NSInteger)delta {
    NSInteger count = [tabs count], pos = [tabs indexOfObject:active];
    WebTab *next = [tabs objectAtIndex:(pos+delta+count)%count];
    [self selectTabID:next->key];
}
- (void)moveTab:(NSInteger)delta {
    NSInteger pos = [tabs indexOfObject:active];
    if (pos+delta < 0 || pos+delta >= [tabs count]) return;
    [tabs exchangeObjectAtIndex:pos withObjectAtIndex:pos+delta];
    if (getenv("BROWSER_TEST")) fprintf(stderr,"Moved %d to %ld\n",active->key,(long)(pos+delta+1));
    publishTabs();
}
- (void)moveUp:(id)sender { [self moveTab:-1]; }
- (void)moveDown:(id)sender { [self moveTab:1]; }
- (void)controlTextDidBeginEditing:(NSNotification *)note {
    LMSyncTextFieldEditor(location);
    syncStatusColor(NO);
    [status setStringValue:active->address ?: @""];
}
- (void)focus:(id)sender {
    [sidebar endSearch];
    [window makeFirstResponder:location]; [location selectText:self];
    LMSyncTextFieldEditor(location);
    syncStatusColor(NO);
    [status setStringValue:active->address ?: @""];
}
- (void)showPage:(id)sender { [window makeFirstResponder:web]; restoreAddress(); }
- (void)go:(id)sender {
    NSString *url = [[location stringValue] stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![url length]) return;
    if ([url rangeOfString:@":"].location == NSNotFound) url = [@"https://" stringByAppendingString:url];
    [self showPage:nil];
    if (!expressiveCheck) engineLoad([url UTF8String]);
}
- (void)stopLoading {
    if (!active || !active->loading) return;
    active->stopped = YES;
    active->loading = NO;
    [active->pending release]; active->pending = nil;
    if (!expressiveCheck) engineAction(Stop);
    navigation();
    [loadProgress finishLoading:NO];
}
- (void)previous:(id)sender {
    if (sender != back) [back acknowledgePress];
    if (!expressiveCheck) engineAction(Back);
}
- (void)next:(id)sender {
    if (sender != forward) [forward acknowledgePress];
    if (!expressiveCheck) engineAction(Forward);
}
- (void)reload:(id)sender {
    if (sender != refresh) [refresh acknowledgePress];
    if (active->loading) [self stopLoading];
    else if (!expressiveCheck) engineAction(Reload);
}
- (void)copyAddress:(id)sender {
    NSString *addr = active ? active->address : nil;
    if (![addr length]) return;
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    [pb declareTypes:[NSArray arrayWithObject:NSStringPboardType] owner:nil];
    [pb setString:addr forType:NSStringPboardType];
}
- (void)openSiteControls:(id)sender {
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Page Controls"] autorelease];
    NSString *addr = (active && [active->address length]) ? active->address : @"New Tab";
    NSURL *parsed = [NSURL URLWithString:addr];
    NSString *host = [[parsed host] length] ? [parsed host] : addr;
    NSString *scheme = [[parsed scheme] lowercaseString];
    NSString *summary = [scheme isEqual:@"https"]
        ? [NSString stringWithFormat:@"Encrypted connection · %@", host]
        : [NSString stringWithFormat:@"Origin · %@", host];
    NSMenuItem *originItem = [menu addItemWithTitle:summary action:NULL keyEquivalent:@""];
    [originItem setEnabled:NO];
    [menu addItem:[NSMenuItem separatorItem]];
    [[menu addItemWithTitle:@"Copy Page Address" action:@selector(copyAddress:) keyEquivalent:@""] setTarget:self];
    [[menu addItemWithTitle:@"Edit Address…" action:@selector(focus:) keyEquivalent:@"l"] setTarget:self];
    [[menu addItemWithTitle:active && active->loading ? @"Stop Loading" : @"Reload Page"
                     action:@selector(reload:) keyEquivalent:@"r"] setTarget:self];
    [siteInfo showMenu:menu];
}
- (void)openBrowserMenu:(id)sender {
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Browser"] autorelease];
    [[menu addItemWithTitle:@"New Tab" action:@selector(newTab:) keyEquivalent:@"t"] setTarget:self];
    NSMenuItem *searchItem = [menu addItemWithTitle:@"Search Tabs" action:@selector(searchTabs:) keyEquivalent:@"a"];
    [searchItem setKeyEquivalentModifierMask:NSCommandKeyMask|NSShiftKeyMask];
    [searchItem setTarget:sidebar];
    [[menu addItemWithTitle:@"Pin or Collapse Tabs" action:@selector(togglePin:) keyEquivalent:@"b"] setTarget:sidebar];
    [menu addItem:[NSMenuItem separatorItem]];
    [[menu addItemWithTitle:@"Open Location…" action:@selector(focus:) keyEquivalent:@"l"] setTarget:self];
    [[menu addItemWithTitle:@"Close Tab" action:@selector(closeCurrent:) keyEquivalent:@"w"] setTarget:self];
    [moreMenu showMenu:menu];
}
- (void)pump:(NSTimer *)timer { if (!expressiveCheck) enginePump(); }
- (void)windowDidResize:(NSNotification *)note {
    if (!surface) return;
    NSRect r = [surface bounds];
    CGFloat w = NSWidth(r), h = NSHeight(r);
    BOOL rtl = LMViewIsRTL(surface);
    CGFloat gap = LMSpace2, size = LMSizeTarget;
    CGFloat top = LMHeaderClass() ? LMSizeHeader : 0;
    BOOL compact = w < LMLayoutNavigationInitial + LMLayoutDetailMin + LMSizeHeader;
    CGFloat y = compact ? top + gap : gap;
    CGFloat x = compact || !top ? gap : MAX(LMHeaderLeadingInset(), LMLayoutNavigationInitial);
    CGFloat trailing = compact || !top ? gap : (LMHeaderControlsInset() + LMSizeDragMin);
    CGFloat toolsW = 2 * size + LMSpace1 + gap;
    [back setFrame:LMLogicalRect(r, NSMakeRect(x, y, size, size), rtl)]; x += size + LMSpace1;
    [forward setFrame:LMLogicalRect(r, NSMakeRect(x, y, size, size), rtl)]; x += size + LMSpace1;
    [refresh setFrame:LMLogicalRect(r, NSMakeRect(x, y, size, size), rtl)]; x += size + gap;
    CGFloat locW = MAX(size, w - x - trailing - toolsW);
    [location setFrame:LMLogicalRect(r, NSMakeRect(x, y, locW, size), rtl)];
    CGFloat tx = x + locW + gap;
    [siteInfo setFrame:LMLogicalRect(r, NSMakeRect(tx, y, size, size), rtl)]; tx += size + LMSpace1;
    [moreMenu setFrame:LMLogicalRect(r, NSMakeRect(tx, y, size, size), rtl)];
    y += size + gap;
    NSRect page = [sidebar layoutIn:NSMakeRect(0, y, w, h - y) minimumPage:LMLayoutDetailMin];
    [loadProgress setFrame:NSMakeRect(NSMinX(page) + gap, y - LMSpace2,
                                      MAX(0, NSWidth(page) - 2 * gap), LMSizeProgressHeight)];
    [status setFrame:NSMakeRect(NSMinX(page) + gap, h - LMSpace6, NSWidth(page) - 2 * gap, LMSpace5)];
    page.size.height -= LMSpace6;
    surface->seamY = y;
    surface->footerY = NSMaxY(page);
    surface->pageX = NSMinX(page);
    surface->pageW = NSWidth(page);
    [web setFrame:page];
    [surface setNeedsDisplay:YES];
    if (getenv("BROWSER_TEST")) fprintf(stderr,"Viewport %.0fx%.0f\n",NSWidth([web bounds]),NSHeight([web bounds]));
    if (!expressiveCheck) engineResize(NSWidth([web bounds]),NSHeight([web bounds]));
}
- (BrowserBarButton *)button:(NSString *)name icon:(LMIcon)icon action:(SEL)action {
    BrowserBarButton *b = [[[BrowserBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [b setIcon:icon];
    [b setOutlined:YES];
    [b configure:name label:@"" selected:NO palette:LMPaletteCurrent()];
    [b setTarget:self]; [b setAction:action];
    [surface addSubview:b];
    return b;
}
- (void)appearance:(NSNotification *)note {
    LMAppearanceRefresh();
    LMPalette p = LMPaletteCurrent();
    if (active) navigation();
    else for (BrowserBarButton *b in [NSArray arrayWithObjects:back, forward, refresh, siteInfo, moreMenu, nil])
        [b configure:[b command] label:@"" selected:NO palette:p];
    [location setBackgroundColor:LMRawColor(p.controlBg)];
    [location setTextColor:LMRawColor(p.ink)];
    LMSyncTextFieldEditor(location);
    syncStatusColor(active && active->message != nil);
    [sidebar syncAppearance];
    publishTabs();
    [surface setNeedsDisplay:YES];
    if (!expressiveCheck) engineAppearance(p.dark);
}
- (void)runExpressiveCheck {
    @try {
        [window makeKeyWindow];

        // 1. 48-unit LumenHeader leading (48) & trailing (164) reservations + RTL mirroring.
        NSCAssert(LMHeaderLeadingInset() == 48, @"48 leading header inset");
        NSCAssert(LMHeaderControlsInset() + LMSizeDragMin == 164, @"164 trailing header reservation");
        if (LMHeaderClass()) {
            NSCAssert(NSEqualRects([back frame], NSMakeRect(224, 8, 32, 32)), @"Back button target");
            NSCAssert(NSEqualRects([forward frame], NSMakeRect(260, 8, 32, 32)), @"Forward button target");
            NSCAssert(NSEqualRects([refresh frame], NSMakeRect(296, 8, 32, 32)), @"Refresh button target");
            NSCAssert(NSMinX([location frame]) == 336 && 1040 - NSMaxX([moreMenu frame]) == 164,
                      @"48-unit drag space before trailing window controls");
            surface->forceRTL = YES;
            [self windowDidResize:nil];
            NSCAssert(LMViewIsRTL(location) && LMViewIsRTL(sidebar), @"LMViewIsRTL propagation");
            NSCAssert(NSMinX([moreMenu frame]) == 164, @"RTL mirrored 164 reservation");
            surface->forceRTL = NO;
            [self windowDidResize:nil];
        }

        // 2. Tactile LMBarButton vector icons, outlined secondary faces, and shortcut acknowledgePress.
        NSCAssert([back icon] == LMIconBack && [back isOutlined], @"Back LMIconBack + outlined");
        NSCAssert([forward icon] == LMIconForward && [forward isOutlined], @"Forward LMIconForward + outlined");
        NSCAssert([refresh icon] == LMIconRefresh && [refresh isOutlined], @"Reload LMIconRefresh + outlined");
        NSCAssert([siteInfo icon] == LMIconSliders && [siteInfo isOutlined], @"Page Controls LMIconSliders + outlined");
        NSCAssert([moreMenu icon] == LMIconEllipsis && [moreMenu isOutlined], @"Browser Menu LMIconEllipsis + outlined");
        NSCAssert([[sidebar createButton] icon] == LMIconPlus && [[sidebar createButton] isOutlined],
                  @"New Tab LMIconPlus + outlined");
        NSCAssert([[sidebar findButton] icon] == LMIconSearch && [[sidebar findButton] isOutlined],
                  @"Search Tabs LMIconSearch + outlined");
        NSCAssert([[sidebar pinButton] icon] == LMIconPin && [[sidebar pinButton] isOutlined],
                  @"Pin Tabs LMIconPin + outlined");

        [window displayIfNeeded];
        [siteInfo lumenMenuSetOpen:YES];
        [siteInfo displayIfNeeded];
        NSCAssert([siteInfo isSymbolAnimating], @"Site Controls sliders animate open on spatialFast");
        [siteInfo lumenMenuSetOpen:NO];
        [siteInfo displayIfNeeded];
        [moreMenu lumenMenuSetOpen:YES];
        [moreMenu displayIfNeeded];
        NSCAssert([moreMenu isSymbolAnimating], @"Browser Menu ellipsis blooms into Lumen star on spatialFast");
        [moreMenu lumenMenuSetOpen:NO];
        [moreMenu displayIfNeeded];

        pageState(1, false, true, true);
        [self previous:self];
        [self next:self];
        [self reload:self];
        [self newTab:self];
        NSCAssert([back isPressActive] && [forward isPressActive] &&
                  [refresh isPressActive] && [[sidebar createButton] isPressActive],
                  @"Shortcut acknowledgePress 6% compression active");

        // 3. Wavy LMProgress: indeterminate connecting -> determinate CEF progress -> smooth hide / Escape Stop.
        [self selectTabID:1];
        pageAddress(1, "http://127.0.0.1:8765/connecting", false);
        pageState(1, true, true, true);
        NSCAssert([refresh icon] == LMIconClose, @"Stop LMIconClose while loading");
        NSCAssert(![loadProgress isHidden] && [loadProgress isShowing], @"Seam progress visible while connecting");
        NSCAssert([loadProgress accessibilityValue] == nil &&
                  [[loadProgress accessibilityHelp] isEqual:@"Total unknown"],
                  @"Indeterminate wavy progress while connecting");
        pageIconStart(1, "http://127.0.0.1:8765/connecting", false);
        pageProgress(1, 0.45);
        NSCAssert(fabs([[loadProgress accessibilityValue] doubleValue] - 0.45) < 1e-6,
                  @"Determinate 45% progress reported");
        usleep(160000);
        [window displayIfNeeded];
        if (access("/out", W_OK) == 0) { int rc = system("grim /out/loading-light.png"); (void)rc; }
        [self stopLoading];
        NSCAssert([refresh icon] == LMIconRefresh, @"Stop restores Reload icon");
        NSCAssert(fabs([[loadProgress accessibilityValue] doubleValue] - 0.45) < 1e-6,
                  @"Stop freezes reached progress without false 100% credit");
        NSCAssert(![loadProgress isShowing] && ![loadProgress isHidden],
                  @"Smooth hide spring active after Escape/Stop");

        pageAddress(1, "http://127.0.0.1:8765/done", false);
        pageState(1, true, true, true);
        pageIconStart(1, "http://127.0.0.1:8765/done", false);
        pageProgress(1, 0.75);
        usleep(25000);
        [loadProgress displayIfNeeded];
        pageState(1, false, true, true);
        NSCAssert(fabs([[loadProgress accessibilityValue] doubleValue] - 1.0) < 1e-6,
                  @"Clean load finish completes to 100%");
        NSCAssert(![loadProgress isShowing] && ![loadProgress isHidden],
                  @"Smooth hide spring active on load complete");

        // 4. Live-synced LMBarField currentEditor across Light <-> Dark + GSThemeDidActivateNotification.
        const char *rtDir = getenv("XDG_RUNTIME_DIR");
        NSCAssert(rtDir && rtDir[0] == '/', @"XDG_RUNTIME_DIR present");
        NSString *apFile = [[NSString stringWithUTF8String:rtDir] stringByAppendingPathComponent:@"lumen-appearance"];
        [self focus:nil];
        NSText *locEditor = [location currentEditor];
        NSCAssert(locEditor != nil, @"Address LMBarField editor active");
        [@"dark 516ada 1\n" writeToFile:apFile atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        [[NSNotificationCenter defaultCenter] postNotificationName:GSThemeDidActivateNotification object:nil];
        NSCAssert(LMIsDark() && [[locEditor textColor] isEqual:[location textColor]] &&
                  [[locEditor backgroundColor] isEqual:[location backgroundColor]],
                  @"Address field editor live-synced to Dark on GSThemeDidActivateNotification");
        pageAddress(1, "http://127.0.0.1:8765/dark-connecting", false);
        pageState(1, true, true, true);
        [window displayIfNeeded];
        usleep(160000);
        [window displayIfNeeded];
        if (access("/out", W_OK) == 0) { int rc = system("grim /out/loading-dark.png"); (void)rc; }
        [self stopLoading];

        [sidebar searchTabs:nil];
        LMBarField *tabQuery = [sidebar searchField];
        NSText *queryEditor = [tabQuery currentEditor];
        NSCAssert(queryEditor != nil && [[sidebar findButton] icon] == LMIconClose,
                  @"Tab-search LMBarField editor active");
        [[NSFileManager defaultManager] removeItemAtPath:apFile error:NULL];
        [[NSNotificationCenter defaultCenter] postNotificationName:GSThemeDidActivateNotification object:nil];
        NSCAssert(!LMIsDark() && [[queryEditor textColor] isEqual:[tabQuery textColor]] &&
                  [[queryEditor backgroundColor] isEqual:[tabQuery backgroundColor]],
                  @"Tab-search field editor live-synced to Light on GSThemeDidActivateNotification");
        [sidebar dismiss];

        // 5. Smooth LMTabSidebar reveal/retract & active-tab traveling pill physics.
        [self selectTabID:2];
        NSCAssert([[sidebar selectionMark] isAnimating], @"Active-tab selection pill springs vertically");
        [sidebar togglePin:nil];
        NSCAssert([sidebar isTransitionRunning], @"Sidebar reveal springs smoothly");

        // 6. 0 ms instant settle with zero overshoot under LMReducedMotion().
        NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
        [ud setBool:YES forKey:@"LumenReducedMotion"];
        NSCAssert(LMReducedMotion(), @"LMReducedMotion active");
        [self selectTabID:1];
        NSCAssert(![[sidebar selectionMark] isAnimating], @"0 ms active-tab mark settle under LMReducedMotion");
        [sidebar togglePin:nil];
        NSCAssert(![sidebar isTransitionRunning] && NSWidth([sidebar frame]) == LMSizeHeader,
                  @"0 ms sidebar retract settle under LMReducedMotion");
        [siteInfo lumenMenuSetOpen:YES];
        [siteInfo displayIfNeeded];
        NSCAssert(![siteInfo isSymbolAnimating] && fabs([siteInfo symbolProgress] - 1.0) < 1e-6,
                  @"0 ms Site Controls settle under LMReducedMotion");
        [siteInfo lumenMenuSetOpen:NO];
        [siteInfo displayIfNeeded];
        [moreMenu lumenMenuSetOpen:YES];
        [moreMenu displayIfNeeded];
        NSCAssert(![moreMenu isSymbolAnimating] && fabs([moreMenu symbolProgress] - 1.0) < 1e-6,
                  @"0 ms Browser Menu star settle under LMReducedMotion");
        [moreMenu lumenMenuSetOpen:NO];
        [moreMenu displayIfNeeded];
        pageAddress(1, "http://127.0.0.1:8765/reduced", false);
        pageState(1, true, true, true);
        pageIconStart(1, "http://127.0.0.1:8765/reduced", false);
        pageProgress(1, 0.60);
        NSCAssert(fabs([loadProgress displayedFraction] - 0.60) < 1e-6,
                  @"0 ms determinate progress settle under LMReducedMotion");
        pageState(1, false, true, true);
        NSCAssert([loadProgress isHidden], @"0 ms progress hide under LMReducedMotion");

        [ud removeObjectForKey:@"LumenReducedMotion"];
        [ud synchronize];
        [[NSFileManager defaultManager] removeItemAtPath:apFile error:NULL];
        fprintf(stderr, "Expressive Browser HIG check passed\n");
        fflush(stderr);
        _exit(0);
    } @catch (NSException *ex) {
        fprintf(stderr, "Expressive Browser HIG check failed: %s\n", [[ex reason] UTF8String] ?: "unknown");
        fflush(stderr);
        _exit(1);
    }
}
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    NSMenu *menu = LMUtilityMenu(@"Browser",@"Navigate",YES);
    [[menu addItemWithTitle:@"Open Location…" action:@selector(focus:) keyEquivalent:@"l"] setTarget:self];
    [[menu addItemWithTitle:@"Back" action:@selector(previous:) keyEquivalent:@""] setTarget:self];
    [[menu addItemWithTitle:@"Forward" action:@selector(next:) keyEquivalent:@""] setTarget:self];
    [[menu addItemWithTitle:@"Reload" action:@selector(reload:) keyEquivalent:@"r"] setTarget:self];
    window = [[LMDocumentWindow alloc] initWithContentRect:NSMakeRect(0,0,1040,720)
        styleMask:NSTitledWindowMask|NSClosableWindowMask|NSMiniaturizableWindowMask|NSResizableWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    [window setTitle:@"Browser"]; [window setReleasedWhenClosed:NO];
    [window setContentMinSize:NSMakeSize(LMLayoutCompactMin,LMLayoutDetailMin)];
    [window setAcceptsMouseMovedEvents:YES];
    surface = [[[Surface alloc] initWithFrame:[[window contentView] bounds]] autorelease];
    [window setContentView:surface];
    if (LMHeaderClass()) [LMHeaderClass() attachTo:surface title:@"Browser" menuX:0];
    back = [self button:@"Back" icon:LMIconBack action:@selector(previous:)];
    forward = [self button:@"Forward" icon:LMIconForward action:@selector(next:)];
    refresh = [self button:@"Reload" icon:LMIconRefresh action:@selector(reload:)];
    location = [[[LMBarField alloc] initWithFrame:NSZeroRect] autorelease];
    [location setToolTip:@"Address"]; [[location cell] setScrollable:YES];
    [location setDelegate:self];
    [location setTarget:self]; [location setAction:@selector(go:)];
    [surface addSubview:location];
    siteInfo = [self button:@"Page Controls" icon:LMIconSliders action:@selector(openSiteControls:)];
    moreMenu = [self button:@"Browser Menu" icon:LMIconEllipsis action:@selector(openBrowserMenu:)];
    status = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
    [status setBezeled:NO]; [status setEditable:NO]; [status setBordered:NO]; [status setDrawsBackground:NO];
    [status setFont:LMFont(LMTypeLabelSize,NO)];
    [surface addSubview:status];
    web = [[LMWebView alloc] initWithFrame:NSZeroRect];
    [surface addSubview:web];
    loadProgress = [[[LMSeamProgress alloc] initWithFrame:NSZeroRect] autorelease];
    [surface addSubview:loadProgress];
    tabs = [NSMutableArray new];
    sidebar = [[BrowserTabSidebar alloc] initWithOwner:self];
    [surface addSubview:sidebar];
    NSMenu *tabMenu = LMSubmenu([NSApp mainMenu],@"Tabs");
    [[tabMenu addItemWithTitle:@"New Tab" action:@selector(newTab:) keyEquivalent:@"t"] setTarget:self];
    NSMenuItem *search = [tabMenu addItemWithTitle:@"Search Tabs" action:@selector(searchTabs:) keyEquivalent:@"a"];
    [search setKeyEquivalentModifierMask:NSCommandKeyMask|NSShiftKeyMask]; [search setTarget:sidebar];
    [[tabMenu addItemWithTitle:@"Close Tab" action:@selector(closeCurrent:) keyEquivalent:@""] setTarget:self];
    [[tabMenu addItemWithTitle:@"Move Tab Up" action:@selector(moveUp:) keyEquivalent:@""] setTarget:self];
    [[tabMenu addItemWithTitle:@"Move Tab Down" action:@selector(moveDown:) keyEquivalent:@""] setTarget:self];
    [[tabMenu addItemWithTitle:@"Pin or Collapse Tabs" action:@selector(togglePin:) keyEquivalent:@"b"] setTarget:sidebar];
    [window setDelegate:self]; [self windowDidResize:nil];
    [window center]; [window makeKeyAndOrderFront:self];
    const char *start = expressiveCheck ? NULL : engineInitialURL();
    [self openURL:start ? [NSString stringWithUTF8String:start] : nil];
    if (!active) { [NSApp terminate:nil]; return; }
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:self selector:@selector(appearance:) name:LMAppearanceDidChangeNotification object:nil];
    [center addObserver:self selector:@selector(appearance:) name:GSThemeDidActivateNotification object:nil];
    [center addObserver:self selector:@selector(appearance:) name:NSSystemColorsDidChangeNotification object:nil];
    [self appearance:nil];
    [self showPage:nil];
    if (expressiveCheck) {
        [self performSelector:@selector(runExpressiveCheck) withObject:nil afterDelay:0.02];
        return;
    }
    [NSTimer scheduledTimerWithTimeInterval:0.01 target:self selector:@selector(pump:)
        userInfo:nil repeats:YES];
}
- (void)applicationWillTerminate:(NSNotification *)note {
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    if (expressiveCheck) return;
    engineShutdown();
    fprintf(stderr,"CEF shutdown complete\n");
}
@end

// Defer creation until Chromium returns from the popup or relaunch callback.
void pageOpen(const char *url) {
    [[NSApp delegate] performSelector:@selector(relaunch:)
        withObject:url ? [NSString stringWithUTF8String:url] : nil afterDelay:0];
}

@interface BrowserApplication : NSApplication
@end
@implementation BrowserApplication
- (void)sendEvent:(NSEvent *)event {
    if ([event type] == NSLeftMouseDown && [sidebar isSearching] && [event window] == window &&
        !NSPointInRect([sidebar convertPoint:[event locationInWindow] fromView:nil],[sidebar bounds]))
        [sidebar endSearch];
    if ([event type] == NSMouseMoved) [sidebar trackPointer:event];
    if ([event type] == NSKeyDown && active) {
        NSString *key = [[event charactersIgnoringModifiers] lowercaseString];
        int mods = modifiers(event);
        unichar c = [key length] ? [key characterAtIndex:0] : 0;
        Browser *owner = [self delegate];
        if (mods == (Control|Shift) && c == 'a') { [sidebar searchTabs:self]; return; }
        if ([sidebar isSearching]) {
            if (c == 27) { [sidebar dismiss]; [owner showPage:self]; return; }
            if (mods == Control && c == 'w') { [sidebar dismiss]; [owner showPage:self]; return; }
            if (mods == (Control|Shift) && (c == NSUpArrowFunctionKey || c == NSDownArrowFunctionKey)) return;
            if (!mods && [sidebar handleSearchKey:event]) return;
        }
        if (c == NSF6FunctionKey) {
            if ([location currentEditor]) [owner showPage:self]; else [owner focus:self];
            return;
        }
        if (mods == Control && c == 'l') { [owner focus:self]; return; }
        if (mods == Control && c == 'r') { [owner reload:self]; return; }
        if (mods == Control && c == 't') { [owner newTab:self]; return; }
        if (mods == Control && c == 'w') { [owner closeCurrent:self]; return; }
        if (mods == (Control|Shift) && c == 'w') { [window performClose:self]; return; }
        if (mods == (Control|Shift) && c == 'l') { [sidebar focusSelection]; return; }
        if (mods == Control && c == 'b') { [sidebar togglePin:self]; return; }
        if ((mods & Control) && (c == NSTabCharacter || c == NSBackTabCharacter)) {
            [owner cycle:(mods & Shift) ? -1 : 1]; return;
        }
        if (mods == (Control|Shift) && (c == NSUpArrowFunctionKey || c == NSDownArrowFunctionKey)) {
            [owner moveTab:c == NSUpArrowFunctionKey ? -1 : 1]; return;
        }
        if (mods == Control && c == 'q') { [self terminate:self]; return; }
        if (c == 27 && (active->loading || [location currentEditor] || [sidebar isExpanded])) {
            if (active->loading) {
                [refresh acknowledgePress];
                [owner stopLoading];
            }
            [owner showPage:self]; [sidebar dismiss]; return;
        }
        if (mods == Alt && ![location currentEditor] && ![sidebar isSearching]) {
            if (c == NSLeftArrowFunctionKey) { [owner previous:self]; return; }
            if (c == NSRightArrowFunctionKey) { [owner next:self]; return; }
        }
    }
    [super sendEvent:event];
}
@end

int main(int argc, char **argv) {
    for (int i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "--expressive-check")) { expressiveCheck = YES; break; }
    }
    if (!expressiveCheck) {
        int result = engineStart(argc,argv);
        if (result >= 0) return result;
    }
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [BrowserApplication sharedApplication];
    Browser *delegate = [Browser new];
    [NSApp setDelegate:delegate];
    [NSApp run];
    [pool drain];
    return 0;
}
