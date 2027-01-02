// SPDX-License-Identifier: GPL-2.0-or-later
#import "LCWindow.h"
#import "LCPieceArt.h"
#import "../kit/LumenSegments.inc"
#import "../kit/LumenTransition.inc"
#import "../kit/LumenProgress.inc"
#import "../kit/LumenIcons.h"
#import "../kit/LumenUtilityPane.inc"
#import "../kit/LumenSelection.inc"
#import "../kit/LumenScroll.inc"
#import "../kit/LumenUtility.inc"
#import "../kit/LumenCheckpoint.inc"
#import "../kit/LumenLoad.inc"

enum {
    LCComputerSetupHeight = 88
};

@interface LCWindowController (InternalUI)
- (NSInteger)activeHighlightPly;
- (BOOL)isViewingHistory;
- (BOOL)isRequestingHint;
- (NSString *)transientBannerText;
- (LCPosition)displayedPosition;
- (void)showBanner:(NSString *)msg;
- (void)syncPlayerNames;
- (void)focusPane:(id)sender;
- (void)maybeTriggerComputerMove;
- (BOOL)restoreState:(NSDictionary *)state;
- (BOOL)importText:(NSString *)text error:(NSString **)outError;
- (void)cancelPendingEngine;
@end

static void drawSemanticLabel(NSString *s, NSRect r, CGFloat size, BOOL bold, unsigned inkHex, NSTextAlignment align) {
    if (![s length] || NSWidth(r) < 1 || NSHeight(r) < 1) return;
    NSFont *font = LMFont(size, bold);
    NSColor *color = LMRawColor(inkHex);
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        font, NSFontAttributeName, color, NSForegroundColorAttributeName, nil];
    NSString *fit = LMFit(s, NSWidth(r), attrs);
    if (![fit length]) return;
    NSSize sz = [fit sizeWithAttributes:attrs];
    CGFloat x = NSMinX(r);
    if (align == NSCenterTextAlignment) x = round(NSMidX(r) - sz.width * 0.5);
    else if (align == NSRightTextAlignment) x = round(NSMaxX(r) - sz.width);
    CGFloat drawW = MIN(NSMaxX(r) - x, ceil(sz.width) + 2.0);
    if (drawW < 1) return;
    LMDrawLabel(fit, NSMakeRect(x, round(NSMidY(r) - sz.height * 0.5), drawW, ceil(sz.height) + 2.0), font, color);
}

static void label(NSString *s, NSRect r, CGFloat size, BOOL bold, unsigned ink) {
    drawSemanticLabel(s, r, size, bold, ink, NSLeftTextAlignment);
}

static NSString *moveDescription(LCMoveRecord *record) {
    LCMove m = [record move];
    NSMutableString *s = [NSMutableString stringWithFormat:@"%d. %@ from %@ to %@",
        [record positionBefore].fullmoveNumber, LCPieceName([record movedPiece]),
        [LCChessGame squareName:m.from], [LCChessGame squareName:m.to]];
    if ([record capturedPiece]) [s appendFormat:@", captures %@", LCPieceName([record capturedPiece])];
    if (m.flags & LCMoveFlagEnPassant) [s appendString:@" en passant"];
    if (m.flags & LCMoveFlagCastleK) [s appendString:@", castles kingside"];
    if (m.flags & LCMoveFlagCastleQ) [s appendString:@", castles queenside"];
    if (m.promotion) [s appendFormat:@", promotes to %@",LCPieceName([record positionAfter].board[m.to])];
    if ([[record san] hasSuffix:@"+"]) [s appendString:@", check"];
    if ([[record san] hasSuffix:@"#"]) [s appendString:@", checkmate"];
    return s;
}

@interface LCMoveListView : NSView <LMAccessibleCollection> {
    LCWindowController *controller;
    LMSelection *selection;
    NSArray *records;
    NSUInteger offset;
    NSInteger highlighted;
    NSUInteger hoverIndex;
    LMSpring hoverWash;
    NSTimeInterval hoverRequested;
    NSTrackingRectTag hoverTracking;
}
- (id)initWithFrame:(NSRect)frame controller:(LCWindowController *)ctrl;
- (void)sync;
@end

@implementation LCMoveListView
- (id)initWithFrame:(NSRect)frame controller:(LCWindowController *)ctrl {
    if ((self = [super initWithFrame:frame])) {
        controller = ctrl;
        selection = [LMSelection new];
        hoverIndex = NSNotFound;
    }
    return self;
}
- (void)dealloc {
    if (hoverTracking) [self removeTrackingRect:hoverTracking];
    [selection release];
    [records release];
    [super dealloc];
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)becomeFirstResponder { [self setNeedsDisplay:YES]; return YES; }
- (BOOL)resignFirstResponder { [self setNeedsDisplay:YES]; return YES; }
- (void)refreshHoverTracking {
    if (hoverTracking) { [self removeTrackingRect:hoverTracking]; hoverTracking = 0; }
    if ([self window] && !NSIsEmptyRect([self bounds]))
        hoverTracking = [self addTrackingRect:[self bounds] owner:self userData:NULL assumeInside:NO];
}
- (void)resetCursorRects {
    [super resetCursorRects];
    [self refreshHoverTracking];
}
- (void)setFrame:(NSRect)frame {
    [super setFrame:frame];
    if (hoverTracking) [self refreshHoverTracking];
}
- (void)setFrameSize:(NSSize)size {
    [super setFrameSize:size];
    if (hoverTracking) [self refreshHoverTracking];
}
- (LMCollectionLayout)layout {
    CGFloat w = floor((NSWidth([self bounds])-LMSpace9)/2);
    return (LMCollectionLayout){{LMSpace9,0},{w,LMSizeRow},{w,LMSizeRow},2,[records count]+offset};
}
- (void)updateHoverFromEvent:(NSEvent *)event {
    if (![[self window] isKeyWindow]) {
        if (hoverIndex != NSNotFound) {
            hoverIndex = NSNotFound;
            LMSpringTargetSpec(&hoverWash, 0, LMMotionNow(), LMSpringEffectsFast, LMReducedMotion());
            [self setNeedsDisplay:YES];
        }
        return;
    }
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSUInteger slot = LMCollectionIndexAtPoint([self layout], p);
    NSUInteger found = (slot != NSNotFound && slot >= offset && (slot - offset) < [records count])
        ? (slot - offset) : NSNotFound;
    if (found != hoverIndex) {
        hoverIndex = found;
        LMSpringTargetSpec(&hoverWash, found == NSNotFound ? 0 : LMOpacityHover,
                           LMMotionNow(), LMSpringEffectsFast, LMReducedMotion());
        [self setNeedsDisplay:YES];
    }
}
- (void)mouseEntered:(NSEvent *)event { [self updateHoverFromEvent:event]; }
- (void)mouseMoved:(NSEvent *)event { [self updateHoverFromEvent:event]; }
- (void)mouseExited:(NSEvent *)event {
    if (hoverIndex == NSNotFound) return;
    hoverIndex = NSNotFound;
    LMSpringTargetSpec(&hoverWash, 0, LMMotionNow(), LMSpringEffectsFast, LMReducedMotion());
    [self setNeedsDisplay:YES];
}
- (void)sync {
    LCChessGame *game = [controller game];
    NSInteger ply = [controller activeHighlightPly];
    BOOL changed = ![records isEqual:[game moveHistory]];
    if (changed) {
        [records release];
        records = [[game moveHistory] copy];
        NSMutableArray *ids = [NSMutableArray array];
        for (LCMoveRecord *r in records) [ids addObject:[r identity]];
        [selection publish:ids];
        offset = [game positionAtPly:0].sideToMove == LCColorBlack;
    }
    if (hoverIndex != NSNotFound && hoverIndex >= [records count]) hoverIndex = NSNotFound;
    NSSize viewport = [[self superview] bounds].size;
    CGFloat height = (([records count]+offset+1)/2)*LMSizeRow;
    [self setFrameSize:NSMakeSize(viewport.width,MAX(height,viewport.height))];
    if (changed || ply != highlighted) {
        highlighted = ply;
        [selection setIndexes:ply ? [NSIndexSet indexSetWithIndex:ply-1] : [NSIndexSet indexSet]];
        if (!ply && [records count]) [selection focusIndex:0];
        if (ply) [self scrollRectToVisible:LMCollectionRect([self layout],ply-1+offset)];
        else [self scrollPoint:NSZeroPoint];
    }
    [self setNeedsDisplay:YES];
    LMAccessibilityCollectionDidChange(self);
}
- (NSString *)accessibilityLabel { return @"Move history. Escape returns to live play."; }
- (BOOL)lumenAccessibilityAllowsMultipleSelection { return NO; }
- (BOOL)lumenAccessibilityIsGrid { return YES; }
- (NSArray *)lumenAccessibilityItemIDs { return [selection keys]; }
- (NSUInteger)lumenAccessibilityFocusIndex { return [selection focusIndex]; }
- (NSIndexSet *)lumenAccessibilitySelection { return [selection indexes]; }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    return i < [records count] ? moveDescription([records objectAtIndex:i]) : nil;
}
- (NSRect)lumenAccessibilityFrameAtIndex:(NSUInteger)i {
    if (i >= [records count]) return NSZeroRect;
    return NSIntersectionRect([self visibleRect],LMCollectionRect([self layout],i+offset));
}
- (BOOL)lumenAccessibilityFocusAtIndex:(NSUInteger)i {
    if ([self isHiddenOrHasHiddenAncestor] || ![selection focusIndex:i]) return NO;
    [[self window] makeFirstResponder:self];
    [self scrollRectToVisible:LMCollectionRect([self layout],i+offset)];
    [self setNeedsDisplay:YES];
    LMAccessibilityCollectionDidChange(self);
    return YES;
}
- (BOOL)lumenAccessibilitySetSelection:(NSIndexSet *)indexes {
    if ([indexes count] > 1 || ![selection replaceSelection:indexes]) return NO;
    NSUInteger focus = [selection focusIndex];
    [controller inspectPly:[indexes count] ? [indexes firstIndex]+1 : 0];
    if ([selection focusIndex:focus]) {
        [self scrollRectToVisible:LMCollectionRect([self layout],focus+offset)];
        LMAccessibilityCollectionDidChange(self);
    }
    return YES;
}
- (BOOL)lumenAccessibilityActivateAtIndex:(NSUInteger)i {
    if (![self lumenAccessibilityFocusAtIndex:i]) return NO;
    [controller inspectPly:i+1];
    return YES;
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSUInteger i = LMCollectionIndexAtPoint([self layout],p);
    if (i != NSNotFound && i >= offset) [self lumenAccessibilityActivateAtIndex:i-offset];
}
- (void)keyDown:(NSEvent *)event {
    NSString *chars = [event charactersIgnoringModifiers];
    unichar key = [chars length] ? [chars characterAtIndex:0] : 0;
    NSUInteger i = [selection focusIndex], next;
    if (key == 27) [controller returnToLive:self];
    else if (key == ' ' || key == '\r') [self lumenAccessibilityActivateAtIndex:i];
    else if ([records count] && LMCollectionNavigate([self layout],i == NSNotFound ? i : i+offset,key,&next)) {
        next = MAX(next,offset)-offset;
        if ([event modifierFlags] & (NSControlKeyMask|NSCommandKeyMask)) [self lumenAccessibilityFocusAtIndex:next];
        else [self lumenAccessibilityActivateAtIndex:next];
    } else [super keyDown:event];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    [LMRawColor(p.canvas) setFill]; NSRectFill(dirty);
    BOOL keyWin = [[self window] isKeyWindow];
    BOOL focused = keyWin && [[self window] firstResponder] == self;
    NSTimeInterval now = LMMotionNow();
    if (LMReducedMotion())
        LMSpringTargetSpec(&hoverWash, (hoverIndex != NSNotFound && keyWin) ? LMOpacityHover : 0, now, LMSpringEffectsFast, YES);
    else if (LMSpringAdvance(&hoverWash, now))
        LMRequestFrame(self, &hoverRequested);

    if (![records count]) {
        label(@"Moves will appear here",NSInsetRect(NSMakeRect(0,8,NSWidth([self bounds]),LMSizeRow),12,0),
              LMTypeLabelSize,NO,p.mutedStrong);
        if (focused) LMCollectionDrawSelection([self visibleRect],NO,YES,p);
    }
    LMCollectionLayout grid = [self layout];
    for (NSUInteger i = 0; i < [records count]; i++) {
        NSRect cell = LMCollectionRect(grid,i+offset);
        if (!NSIntersectsRect(cell,dirty)) continue;
        LCMoveRecord *rec = [records objectAtIndex:i];
        if (!i || (i+offset)%2 == 0) {
            NSRect number = NSMakeRect(LMSpace2,NSMinY(cell),LMSpace8,LMSizeRow);
            label([NSString stringWithFormat:@"%d.",[rec positionBefore].fullmoveNumber],number,
                  LMTypeCaptionSize,NO,p.mutedStrong);
        }
        BOOL active = [[selection indexes] containsIndex:i];
        NSRect rowBox = NSInsetRect(cell, 1, 1);
        LMCollectionDrawSelection(rowBox, active, focused && [selection focusIndex]==i, p);
        if (!active && i == hoverIndex && keyWin && hoverWash.value > 0.001) {
            [[LMRawColor(p.ink) colorWithAlphaComponent:hoverWash.value] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:rowBox xRadius:LMRadiusSelection yRadius:LMRadiusSelection] fill];
        }
        label([rec san],NSInsetRect(cell,LMSpace3,0),LMTypeLabelSize,active,active ? p.accentText : p.ink);
    }
}
@end

@interface LCStatusField : NSTextField
@end
@implementation LCStatusField
- (BOOL)lumenAccessibilityStatus { return YES; }
- (void)drawRect:(NSRect)dirty {
    label([self stringValue],[self bounds],LMTypeLabelSize,YES,LMPaletteCurrent().ink);
}
- (NSString *)accessibilityLabel { return [self toolTip]; }
@end

typedef enum {
    New, Undo, Redo, Hint, Flip, SwitchPane,
    Slate, Walnut, Sage, First, Previous, Next, Live, Save, Open, Copy, Resign, ButtonCount
} LCButton;

@interface LCSideSegments : LMSegments
@end
@implementation LCSideSegments
- (void)drawSymbolAtIndex:(NSInteger)index inRect:(NSRect)rect color:(NSColor *)color {
    CGFloat alpha = [self isEnabled] ? 1.0 : LMOpacityDisabledInk;
    LCDrawChessPiece(LCPieceKing, index == 0 ? LCColorWhite : LCColorBlack, rect, NO, alpha);
}
@end

@interface LCStrengthButton : LMBarButton
@end
@implementation LCStrengthButton
- (NSInteger)levelIndex { return [self tag] - 100; }
- (void)keyDown:(NSEvent *)event {
    NSString *s = [event charactersIgnoringModifiers];
    unichar key = [s length] ? [s characterAtIndex:0] : 0;
    BOOL rtl = LMViewIsRTL(self);
    NSInteger horiz = rtl ? -1 : 1;
    NSInteger delta = (key == NSLeftArrowFunctionKey) ? -horiz :
                      (key == NSRightArrowFunctionKey) ? horiz :
                      (key == NSUpArrowFunctionKey) ? -1 :
                      (key == NSDownArrowFunctionKey) ? 1 : 0;
    if (delta) {
        NSInteger cur = [self levelIndex];
        NSInteger next = MIN(4, MAX(0, cur + delta));
        if (next != cur) {
            LMBarButton *b = (id)[[self superview] viewWithTag:100 + next];
            if (b && [b isEnabled]) {
                [[self window] makeFirstResponder:b];
                [b accessibilityPerformPress];
            }
        }
        return;
    }
    [super keyDown:event];
}
@end

@interface LCComputerSetupView : LMRevealView {
@public
    LCWindowController *controller;
    NSRect sideLabelRect, strengthTitleRect, strengthValueRect, strengthTrackRect;
}
@end
@implementation LCComputerSetupView
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    BOOL rtl = LMViewIsRTL(self);
    drawSemanticLabel(@"Play as", sideLabelRect, LMTypeLabelSize, NO, p.mutedStrong,
                      rtl ? NSRightTextAlignment : NSLeftTextAlignment);
    drawSemanticLabel(@"Strength", strengthTitleRect, LMTypeCaptionSize, NO, p.mutedStrong,
                      rtl ? NSRightTextAlignment : NSLeftTextAlignment);
    NSString *levelName = [LCUCIEngine displayNameForDifficulty:[controller difficulty]];
    drawSemanticLabel(levelName, strengthValueRect, LMTypeCaptionSize, YES, p.ink,
                      rtl ? NSLeftTextAlignment : NSRightTextAlignment);
    if (!NSIsEmptyRect(strengthTrackRect)) {
        [LMRawColor(p.segmentedBg) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:strengthTrackRect xRadius:LMRadiusControl yRadius:LMRadiusControl] fill];
    }
}
@end

// Keep AppKit activation, accessible names and motion on the bar control.
@interface LCChoiceButton : LMBarButton
@end
@implementation LCChoiceButton
- (void)drawRect:(NSRect)damage {
    [super drawRect:damage];
    NSInteger i = [self tag];
    NSRect r = [self bounds];
    BOOL rtl = LMViewIsRTL(self);
    CGFloat press = MAX(0, motion.press.value);
    CGFloat scale = 1.0 - (LMReducedMotion() ? 0.0 : LMSpringCompression * press);
    if (i == First) {
        CGFloat side = LMSizeIcon * scale;
        NSRect box = NSMakeRect(NSMidX(r) - side * 0.5, NSMidY(r) - side * 0.5, side, side);
        NSColor *ink = LMRawColor([self isEnabled] ? palette.ink : palette.disabledText);
        LMDrawIcon(LMIconBack, box, ink, rtl);
        [ink setFill];
        CGFloat barH = 12.0 * scale;
        CGFloat barX = rtl ? (NSMaxX(box) - 3.0 * scale - LMStrokeFocus) : (NSMinX(box) + 3.0 * scale);
        NSRectFill(NSMakeRect(barX, NSMidY(box) - barH * 0.5, LMStrokeFocus, barH));
    } else if (i >= Slate && i <= Sage) {
        NSString *shortName = [[NSArray arrayWithObjects:@"Slate", @"Walnut", @"Sage", nil] objectAtIndex:i - Slate];
        NSFont *font = LMFont(LMTypeCaptionSize, marked);
        NSColor *inkColor = LMRawColor(marked ? palette.accentText : palette.ink);
        NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
            font, NSFontAttributeName, inkColor, NSForegroundColorAttributeName, nil];
        CGFloat swBase = 14.0, gap = 6.0;
        NSString *fit = LMFit(shortName, MAX(0, NSWidth(r) - swBase - gap - LMSpace2), attrs);
        NSSize textSz = [fit sizeWithAttributes:attrs];
        CGFloat totalW = swBase + gap + textSz.width;
        CGFloat startX = MAX(LMSpace1, round(NSMidX(r) - totalW * 0.5));
        CGFloat swSide = swBase * scale;
        NSRect swSlot = LMLogicalRect(r, NSMakeRect(startX, round(NSMidY(r) - swBase * 0.5), swBase, swBase), rtl);
        NSRect swBox = NSMakeRect(NSMidX(swSlot) - swSide * 0.5, NSMidY(swSlot) - swSide * 0.5, swSide, swSide);
        [LCBoardView drawSwatch:(LCBoardTheme)(i - Slate) inRect:swBox];
        NSRect textSlot = LMLogicalRect(r, NSMakeRect(startX + swBase + gap,
                                                      round(NSMidY(r) - textSz.height * 0.5),
                                                      ceil(textSz.width) + 2.0,
                                                      ceil(textSz.height) + 2.0), rtl);
        LMDrawLabel(fit, textSlot, font, inkColor);
    }
}
- (void)keyDown:(NSEvent *)event {
    NSInteger i = [self tag];
    NSString *s = [event charactersIgnoringModifiers];
    unichar key = [s length] ? [s characterAtIndex:0] : 0;
    if (i >= Slate && i <= Sage &&
        (key == NSLeftArrowFunctionKey || key == NSRightArrowFunctionKey ||
         key == NSUpArrowFunctionKey || key == NSDownArrowFunctionKey)) {
        BOOL rtl = LMViewIsRTL(self);
        NSInteger horiz = rtl ? -1 : 1;
        NSInteger delta = (key == NSLeftArrowFunctionKey) ? -horiz :
                          (key == NSRightArrowFunctionKey) ? horiz :
                          (key == NSUpArrowFunctionKey) ? -1 : 1;
        NSInteger next = MIN((NSInteger)Sage, MAX((NSInteger)Slate, i + delta));
        if (i != next) {
            LMBarButton *b = (id)[[self superview] viewWithTag:next];
            [[self window] makeFirstResponder:b];
            [b accessibilityPerformPress];
        }
    } else [super keyDown:event];
}
@end

@interface LCContentView : NSView <LMTransitionLayout, LMUtilityPaneOwner> {
    LMUtilityPane *movesPane;
    LCWindowController *controller;
    LCBoardView *boardView;
    NSScrollView *historyScroll;
    LCMoveListView *historyList;
    LMBarButton *buttons[ButtonCount];
    LMSegments *modeSegments;
    LCSideSegments *sideSegments;
    LCComputerSetupView *computerReveal;
    LMDisclosure *computerDisclosure;
    LMPillMark *strengthMark;
    LCStrengthButton *strengthButtons[5];
    LMPillMark *themeMark;
    LMLoadingIndicator *engineProgress;
    LCStatusField *status;
    LMSpring compactSlide;
    NSTimeInterval compactRequested;
    BOOL compact, showingMoves, resizingSurface, disclosureReady;
    BOOL separateToolbarRow;
    NSRect pane, work, setup, themes, nav, toolsRect, historyCardRect;
    NSSize lastThemesSize, lastStrengthSize;
}
- (void)layoutSubviews;
- (void)focusPane:(id)sender;
- (void)focusBoard;
- (void)resetMovesPane:(id)sender;
- (void)setComputerExpanded:(BOOL)open animated:(BOOL)animated;
- (void)syncPonderingProgress;
- (void)refreshAppearance;
- (void)acknowledgeCommand:(LCButton)tag from:(id)sender;
- (LMLoadingIndicator *)engineProgress;
- (NSRect)toolbarFrame;
@end

@interface LCWindow : LMUtilityWindow
@end
@implementation LCWindow
// On native Wayland AppKit may match a lowercase z before checking Shift.
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    NSUInteger flags = [event modifierFlags];
    if ((flags & (NSCommandKeyMask|NSControlKeyMask)) && !(flags & NSAlternateKeyMask) &&
        [[[event charactersIgnoringModifiers] lowercaseString] isEqual:@"z"] &&
        ![[self firstResponder] isKindOfClass:[NSText class]] && ![NSApp modalWindow] && ![self attachedSheet]) {
        LCWindowController *ctrl = (id)[self delegate];
        if (flags & NSShiftKeyMask) [ctrl redoMove:self];
        else [ctrl undoMove:self];
        return YES;
    }
    return [super performKeyEquivalent:event];
}
- (void)sendEvent:(NSEvent *)event {
    if ([event type]==NSKeyDown && ![self attachedSheet] && ![NSApp modalWindow]) {
        NSString *chars = [event charactersIgnoringModifiers];
        unichar key = [chars length] ? [chars characterAtIndex:0] : 0;
        if (key == NSF6FunctionKey) { [(LCWindowController *)[self delegate] focusPane:self]; return; }
        if (key == '\t' || key == NSBackTabCharacter) {
            if (key == NSBackTabCharacter || ([event modifierFlags]&NSShiftKeyMask)) [self selectPreviousKeyView:nil];
            else [self selectNextKeyView:nil];
            return;
        }
    }
    [[LMLifetime shared] beginCommand];
    @try { [super sendEvent:event]; }
    @finally { [[LMLifetime shared] endCommand]; }
}
@end

@implementation LCContentView
- (BOOL)isFlipped { return YES; }
- (id)initWithFrame:(NSRect)frame controller:(LCWindowController *)ctrl boardView:(LCBoardView *)bv
      historyScroll:(NSScrollView *)hs historyList:(LCMoveListView *)hl {
    if (!(self = [super initWithFrame:frame])) return nil;
    controller = ctrl;
    boardView = bv;
    historyScroll = hs;
    historyList = hl;
    [self addSubview:bv];
    [self addSubview:hs];

    status = [[[LCStatusField alloc] initWithFrame:NSZeroRect] autorelease];
    [status setBordered:NO]; [status setEditable:NO]; [status setSelectable:NO]; [status setDrawsBackground:NO];
    [status setFont:LMFont(LMTypeLabelSize,YES)];
    [[status cell] setLineBreakMode:NSLineBreakByTruncatingTail];
    [self addSubview:status];

    engineProgress = [[[LMLoadingIndicator alloc] initWithFrame:NSMakeRect(0, 0, LMSizeLoading, LMSizeLoading)] autorelease];
    [engineProgress setLabel:@"Computer thinking"];
    [engineProgress setActive:NO];
    [self addSubview:engineProgress];

    modeSegments = [[[LMSegments alloc] initWithFrame:NSMakeRect(0, 0, 200, LMSizeControl)
                                               labels:[NSArray arrayWithObjects:@"Computer", @"2 Players", nil]
                                               target:self
                                               action:@selector(modeSegmentChanged:)] autorelease];
    [modeSegments setSegmentFont:LMFont(LMTypeActionSize, NO)];
    [self addSubview:modeSegments];

    computerReveal = [[[LCComputerSetupView alloc] initWithFrame:NSZeroRect] autorelease];
    computerReveal->controller = ctrl;
    [self addSubview:computerReveal];
    computerDisclosure = [[LMDisclosure alloc] initWithLayoutDelegate:self];

    sideSegments = [[[LCSideSegments alloc] initWithFrame:NSMakeRect(0, 0, 160, LMSizeControl)
                                                   labels:[NSArray arrayWithObjects:@"White", @"Black", nil]
                                                   target:self
                                                   action:@selector(sideSegmentChanged:)] autorelease];
    [sideSegments setSegmentFont:LMFont(LMTypeActionSize, NO)];
    [sideSegments setSymbolSize:16.0 aboveTitle:NO];
    [computerReveal addSubview:sideSegments];

    // Add LMPillMark before buttons in subview order so pill renders beneath button labels & washes
    strengthMark = [[[LMPillMark alloc] initWithFrame:NSZeroRect] autorelease];
    [computerReveal addSubview:strengthMark];
    for (int i = 0; i < 5; i++) {
        LCStrengthButton *sb = [[[LCStrengthButton alloc] initWithFrame:NSZeroRect] autorelease];
        [sb setTag:100 + i];
        [sb setFont:LMFont(LMTypeCaptionSize, NO)];
        [sb setDrawsSelectedBackground:NO];
        [sb setTarget:self];
        [sb setAction:@selector(strengthButtonPressed:)];
        strengthButtons[i] = sb;
        [computerReveal addSubview:sb];
    }

    themeMark = [[[LMPillMark alloc] initWithFrame:NSZeroRect] autorelease];
    [self addSubview:themeMark];

    for (int i = 0; i < ButtonCount; i++) {
        Class type = ((i >= Slate && i <= Sage) || i == First) ? [LCChoiceButton class] : [LMBarButton class];
        LMBarButton *b = [[[type alloc] initWithFrame:NSZeroRect] autorelease];
        buttons[i] = b;
        [b setTag:i];
        [b setTarget:self];
        [b setAction:@selector(perform:)];
        if (i >= Slate && i <= Sage) {
            [b setDrawsSelectedBackground:NO];
            [b setOutlined:NO];
        } else if (i != Live) {
            [b setOutlined:YES];
        }
        [self addSubview:b];
    }
    [buttons[New] setIcon:LMIconPlus];
    [buttons[Undo] setIcon:LMIconUndo];
    [buttons[Redo] setIcon:LMIconRedo];
    [buttons[Flip] setIcon:LMIconRefresh];
    [buttons[Previous] setIcon:LMIconBack];
    [buttons[Next] setIcon:LMIconForward];
    movesPane = [[[LMUtilityPane alloc] initWithOwner:self name:@"Moves" defaultsKey:@"MovesPane" open:YES] autorelease];
    return self;
}
- (void)dealloc {
    [computerDisclosure invalidate];
    [computerDisclosure release];
    computerDisclosure = nil;
    [super dealloc];
}
- (LMLoadingIndicator *)engineProgress { return engineProgress; }
- (NSRect)toolbarFrame { return toolsRect; }
- (void)acknowledgeCommand:(LCButton)tag from:(id)sender {
    if (tag < 0 || tag >= ButtonCount) return;
    LMBarButton *btn = buttons[tag];
    if (btn && sender != btn && ![btn isHidden] && [btn isEnabled]) {
        [btn acknowledgePress];
    }
}
- (void)modeSegmentChanged:(LMSegments *)sender {
    LCGameMode nextMode = ([sender selectedIndex] == 0) ? LCGameModeComputer : LCGameModeTwoPlayer;
    if (nextMode == LCGameModeTwoPlayer) {
        NSResponder *focus = [[self window] firstResponder];
        if ([focus isKindOfClass:[NSView class]] && [(NSView *)focus isDescendantOf:computerReveal]) {
            [[self window] makeFirstResponder:[modeSegments selectedButton]];
        }
    }
    [controller setGameMode:nextMode];
}
- (void)sideSegmentChanged:(LMSegments *)sender {
    [controller setHumanColor:([sender selectedIndex] == 0) ? LCColorWhite : LCColorBlack];
}
- (void)strengthButtonPressed:(LCStrengthButton *)sender {
    NSInteger level = [sender levelIndex];
    if (level >= 0 && level <= 4) [controller setDifficulty:(LCDifficulty)level];
}
- (void)setComputerExpanded:(BOOL)open animated:(BOOL)animated {
    CGFloat target = open ? (CGFloat)LCComputerSetupHeight : 0.0;
    [computerDisclosure setHeight:target animated:animated && !resizingSurface && !LMReducedMotion()];
}
- (void)transition:(LMTransition *)change layoutAtProgress:(CGFloat)progress {
    [self layoutSubviews];
}
- (void)syncPonderingProgress {
    BOOL show = [controller isEngineThinking] && [controller isPonderingProgressVisible];
    if (show) {
        NSString *op = [controller isRequestingHint] ? @"Finding a hint" : @"Computer thinking";
        [engineProgress setLabel:op];
        [engineProgress setWorking:YES];
        [engineProgress setActive:YES];
    } else {
        [engineProgress setWorking:NO];
        [engineProgress setActive:NO];
    }
    [self layoutSubviews];
}
- (void)refreshAppearance {
    [modeSegments setSelectedIndex:[modeSegments selectedIndex]];
    [[modeSegments buttonAtIndex:0] setToolTip:@"Play against computer"];
    [[modeSegments buttonAtIndex:1] setToolTip:@"Local two players"];
    [sideSegments setSelectedIndex:[sideSegments selectedIndex]];
    [[sideSegments buttonAtIndex:0] setToolTip:@"Play as White"];
    [[sideSegments buttonAtIndex:1] setToolTip:@"Play as Black"];
    [computerReveal setNeedsDisplay:YES];
    [self layoutSubviews];
}
- (void)startCompactSlide:(BOOL)toMoves {
    if (!compact || LMReducedMotion()) {
        compactSlide = (LMSpring){0};
        return;
    }
    NSTimeInterval now = LMMotionNow();
    double offset = toMoves ? 14.0 : -14.0;
    compactSlide = (LMSpring){.value = offset, .destination = offset};
    LMSpringTargetSpatial(&compactSlide, 0.0, now, LMSpringSpatialDefault, 0.25, NO);
}
- (void)utilityPaneResized:(BOOL)finished {
    [self layoutSubviews];
    if (finished && [[self window] firstResponder] == [self window]) [[self window] makeFirstResponder:boardView];
}
- (void)resetMovesPane:(id)sender { [movesPane reset]; }
- (void)toggleUtilityPane:(id)sender {
    if (compact) { [self focusPane:sender]; return; }
    [movesPane setOpen:![movesPane isOpen]];
    [self layoutSubviews];
}
- (void)focusBoard {
    BOOL wasShowingMoves = showingMoves;
    showingMoves = NO;
    if (compact && wasShowingMoves) [self startCompactSlide:NO];
    [self layoutSubviews];
    [[self window] makeFirstResponder:boardView];
}
- (void)focusPane:(id)sender {
    if (compact) [self acknowledgeCommand:SwitchPane from:sender];
    if (compact ? showingMoves : [[self window] firstResponder] == historyList) {
        [self focusBoard];
    } else {
        if (!compact) [movesPane setOpen:YES];
        BOOL wasShowingMoves = showingMoves;
        showingMoves = YES;
        if (compact && !wasShowingMoves) [self startCompactSlide:YES];
        [self layoutSubviews];
        [[self window] makeFirstResponder:historyList];
    }
}
- (void)perform:(id)sender {
    LCButton action = [sender tag];
    switch (action) {
        case New: [controller newGame:sender]; break;
        case Undo: [controller undoMove:sender]; break;
        case Redo: [controller redoMove:sender]; break;
        case Hint: [controller requestHint:sender]; break;
        case Flip: [controller flipBoard:sender]; break;
        case SwitchPane: [self focusPane:sender]; break;
        case Slate: case Walnut: case Sage: [controller setBoardTheme:(LCBoardTheme)(action - Slate)]; break;
        case First: [controller stepHistoryFirst:sender]; break;
        case Previous: [controller stepHistoryPrev:sender]; break;
        case Next: [controller stepHistoryNext:sender]; break;
        case Live: [controller returnToLive:sender]; break;
        case Save: [controller saveGamePanel:sender]; break;
        case Open: [controller openGamePanel:sender]; break;
        case Copy: [controller copyFEN:sender]; break;
        case Resign: [controller resignGame:sender]; break;
        default: break;
    }
}
- (void)layoutSubviews {
    NSRect b = [self bounds];
    CGFloat w = NSWidth(b), h = NSHeight(b);
    if (w < 1 || h < 1) return;
    LMPalette p = LMPaletteCurrent();
    BOOL rtl = LMViewIsRTL(self);
    BOOL computer = [controller gameMode] == LCGameModeComputer;
    CGFloat boardMinimum = LMLayoutCompactMin + (LMHeaderClass() ? LMSpace10 : 0);
    BOOL narrow = ![movesPane canDockWithMinimum:boardMinimum scale:1];

    // 48-unit LumenHeader reservations: LMHeaderLeadingInset() (48, plus title clearance)
    // on the leading edge and LMHeaderControlsInset() + LMSizeDragMin (164) on the trailing edge.
    CGFloat leadReserve = LMHeaderLeadingInset() + (LMHeaderClass() ? 72.0 : 0.0);
    CGFloat trailReserve = LMHeaderControlsInset() + LMSizeDragMin;
    CGFloat fullToolsW = 378.0;
    BOOL stripInHeader = !narrow && (w - leadReserve - trailReserve >= fullToolsW);
    separateToolbarRow = !stripInHeader;
    CGFloat top = LMSizeHeader + (separateToolbarRow ? LMSpace8 : 0.0);

    NSRect body = NSMakeRect(0, top, w, MAX(1.0, h - top));
    LMUtilityLayout split = [movesPane layoutIn:body minimum:boardMinimum expanded:boardMinimum
        scale:1 rtl:rtl progress:[movesPane isOpen] active:YES];
    NSResponder *focus = [[self window] firstResponder];
    if (narrow && !compact) {
        showingMoves = (focus == historyList) ||
            ([focus isKindOfClass:[NSView class]] &&
             ([(NSView *)focus isDescendantOf:modeSegments] || [(NSView *)focus isDescendantOf:computerReveal]));
        for (int i = Slate; i < ButtonCount; i++) if (focus == buttons[i]) showingMoves = YES;
        compactSlide = (LMSpring){0};
    } else if (!narrow && compact) {
        compactSlide = (LMSpring){0};
    }
    compact = narrow;

    if (resizingSurface || LMReducedMotion()) {
        compactSlide = (LMSpring){0};
    }
    CGFloat slideX = (compact && (compactSlide.end != 0 || fabs(compactSlide.value) >= 0.5))
        ? round(compactSlide.value) : 0.0;

    work = compact ? body : split.work;
    pane = compact ? body : split.pane;
    BOOL moves = compact ? showingMoves : [movesPane isOpen] || NSWidth(split.work)<NSWidth(body);
    [historyScroll setHidden:!moves];
    [boardView setHidden:compact && showingMoves];

    CGFloat statusHeight = moves ? 0.0 : LMSizeRow;
    CGFloat side = MIN(NSWidth(work) - LMSpace6, NSHeight(work) - 2 * LMSizeRow - statusHeight - LMSpace4);
    side = MAX(64.0, side);
    CGFloat boardX = floor(NSMinX(work) + (NSWidth(work) - side) * 0.5) + (!showingMoves ? slideX : 0.0);
    NSRect board = NSMakeRect(boardX, floor(NSMidY(work) + statusHeight * 0.5 - side * 0.5), side, side);
    [boardView setFrame:board];

    CGFloat paneX = NSMinX(pane) + (compact && showingMoves ? slideX : 0.0);
    CGFloat x = paneX + LMSpace3;
    CGFloat width = MAX(64.0, NSWidth(pane) - 2 * LMSpace3);
    CGFloat y = top + LMSpace2;

    // Calm engine-pondering LMLoadingIndicator shares the reserved status row with zero layout shift
    NSRect statusRow = NSMakeRect(moves ? x : LMSpace3, y, moves ? width : MAX(64.0, w - 2 * LMSpace3), LMTypeBodyHeight);
    BOOL showProgress = [controller isEngineThinking] && [controller isPonderingProgressVisible];
    if (showProgress) {
        CGFloat side = LMSizeLoading;
        NSRect progRect = LMLogicalRect(statusRow,
            NSMakeRect(NSMaxX(statusRow) - side,
                       NSMinY(statusRow) + floor((NSHeight(statusRow) - side) * 0.5),
                       side, side), rtl);
        NSRect textRect = LMLogicalRect(statusRow,
            NSMakeRect(NSMinX(statusRow), NSMinY(statusRow),
                       MAX(1.0, NSWidth(statusRow) - side - LMSpace2), NSHeight(statusRow)), rtl);
        [engineProgress setFrame:progRect];
        [status setFrame:textRect];
    } else {
        [status setFrame:statusRow];
    }
    [status setTextColor:LMRawColor(p.ink)];
    NSString *message = [controller transientBannerText] ?: [controller boardStatus];
    if (![[status stringValue] isEqual:message]) {
        [status setStringValue:message];
        [status setToolTip:message];
    }

    // Toolbar layout honoring 48 / 164 header reservations and smooth 320px compact icon adaptation
    NSRect rects[ButtonCount];
    memset(rects, 0, sizeof(rects));
    BOOL compactIconsOnly = NO;
    if (!separateToolbarRow) {
        NSRect rawTools = NSMakeRect(w - trailReserve - fullToolsW,
                                     floor((LMSizeHeader - LMSizeControl) * 0.5),
                                     fullToolsW, LMSizeControl);
        toolsRect = LMLogicalRect(b, rawTools, rtl);
        CGFloat widths[5] = {72.0, 78.0, 78.0, 62.0, 72.0};
        CGFloat cx = NSMinX(rawTools);
        for (int i = New; i <= Flip; i++) {
            rects[i] = LMLogicalRect(b, NSMakeRect(cx, NSMinY(rawTools), widths[i], LMSizeControl), rtl);
            cx += widths[i] + LMSpace1;
        }
    } else {
        CGFloat stripPad = LMSpace2;
        CGFloat availW = MAX(180.0, w - 2 * stripPad);
        CGFloat toolY = LMSizeHeader + floor((LMSpace8 - LMSizeControl) * 0.5);
        toolsRect = NSMakeRect(stripPad, toolY, availW, LMSizeControl);
        int count = compact ? 6 : 5;
        compactIconsOnly = (availW < (compact ? 456.0 : 378.0));
        if (compact && compactIconsOnly) {
            // At 320px (304px available): crisp 36px icon targets for New/Undo/Redo/Flip,
            // full "Hint" (56px), and full icon+label "Moves"/"Board" switch button.
            CGFloat iconW = MAX(LMSizeTarget, 36.0);
            CGFloat hintW = 54.0;
            CGFloat fixed = 4 * iconW + hintW + 5 * LMSpace1;
            CGFloat switchW = MAX(68.0, availW - fixed);
            if (fixed + switchW > availW) {
                iconW = LMSizeTarget;
                fixed = 4 * iconW + hintW + 5 * LMSpace1;
                switchW = MAX(56.0, availW - fixed);
            }
            CGFloat widths[6] = {iconW, iconW, iconW, hintW, iconW, switchW};
            CGFloat cx = NSMinX(toolsRect);
            for (int i = 0; i < 6; i++) {
                rects[i] = LMLogicalRect(b, NSMakeRect(cx, toolY, widths[i], LMSizeControl), rtl);
                cx += widths[i] + LMSpace1;
            }
        } else {
            for (int i = 0; i < count; i++) {
                NSRect cell = LMGridCell(toolsRect, count, 1, i, LMSpace1);
                rects[i] = LMLogicalRect(b, cell, rtl);
            }
        }
    }
    [buttons[SwitchPane] setIcon:showingMoves ? LMIconGrid : LMIconList];

    // Mode LMSegments ("Computer" | "2 Players")
    setup = NSMakeRect(x, y + LMSizeRow, width, LMSizeControl);
    [modeSegments setHidden:!moves];
    if (moves) {
        [modeSegments setFrame:setup];
        NSInteger wantMode = computer ? 0 : 1;
        if ([modeSegments selectedIndex] != wantMode) [modeSegments setSelectedIndex:wantMode];
        [[modeSegments buttonAtIndex:0] setToolTip:@"Play against computer"];
        [[modeSegments buttonAtIndex:1] setToolTip:@"Local two players"];
    }

    // Computer opponent disclosure (LCSideSegments + 5-level Strength LMPillMark)
    CGFloat targetCompH = computer ? (CGFloat)LCComputerSetupHeight : 0.0;
    if (!disclosureReady || resizingSurface || LMReducedMotion()) {
        disclosureReady = YES;
        [computerDisclosure setHeight:targetCompH animated:NO];
        [computerDisclosure settle];
    } else if (fabs([computerDisclosure destinationHeight] - targetCompH) > 0.5) {
        [computerDisclosure setHeight:targetCompH animated:YES];
    }
    CGFloat compH = [computerDisclosure height];
    BOOL showComp = moves && compH >= 1.0;
    [computerReveal setHidden:!showComp];
    [computerReveal setAcceptingInput:moves && computer];
    NSRect compFrame = NSMakeRect(x, NSMaxY(setup) + LMSpace2, width, compH);
    if (!NSEqualRects([computerReveal frame], compFrame)) [computerReveal setFrame:compFrame];

    NSRect localComp = NSMakeRect(0, 0, width, LCComputerSetupHeight);
    CGFloat labelW = 68.0;
    computerReveal->sideLabelRect = LMLogicalRect(localComp, NSMakeRect(0, 0, labelW - LMSpace1, LMSizeControl), rtl);
    NSRect sideRect = LMLogicalRect(localComp, NSMakeRect(labelW, 0, MAX(64.0, width - labelW), LMSizeControl), rtl);
    [sideSegments setFrame:sideRect];
    [sideSegments setEnabled:computer];
    NSInteger wantSide = ([controller humanColor] == LCColorWhite) ? 0 : 1;
    if ([sideSegments selectedIndex] != wantSide) [sideSegments setSelectedIndex:wantSide];
    [[sideSegments buttonAtIndex:0] setToolTip:@"Play as White"];
    [[sideSegments buttonAtIndex:1] setToolTip:@"Play as Black"];

    CGFloat strLabelY = LMSizeControl + LMSpace2 - 2.0;
    computerReveal->strengthTitleRect = LMLogicalRect(localComp, NSMakeRect(0, strLabelY, floor(width * 0.42), 16.0), rtl);
    computerReveal->strengthValueRect = LMLogicalRect(localComp, NSMakeRect(floor(width * 0.42), strLabelY, width - floor(width * 0.42), 16.0), rtl);
    NSRect strTrack = NSMakeRect(0, LCComputerSetupHeight - LMSizeControl, width, LMSizeControl);
    computerReveal->strengthTrackRect = strTrack;
    [strengthMark setFrame:strTrack];

    static NSString *const kStrengthShort[5] = {@"1", @"2", @"3", @"4", @"5"};
    int activeDiff = MIN(4, MAX(0, (int)[controller difficulty]));
    for (int i = 0; i < 5; i++) {
        int slot = rtl ? (4 - i) : i;
        NSRect cell = LMGridCell(strTrack, 5, 1, slot, 0);
        LCStrengthButton *sb = strengthButtons[i];
        [sb setFrame:cell];
        [sb setEnabled:computer];
        NSString *fullName = [NSString stringWithFormat:@"Strength %d of 5: %@", i + 1,
            [LCUCIEngine displayNameForDifficulty:(LCDifficulty)i]];
        [sb configure:fullName label:kStrengthShort[i] selected:(i == activeDiff) palette:p];
    }
    BOOL snapStrength = !NSEqualSizes(lastStrengthSize, strTrack.size) || resizingSurface || LMReducedMotion();
    lastStrengthSize = strTrack.size;
    NSRect chosenStr = [strengthButtons[activeDiff] frame];
    [strengthMark selectRect:NSMakeRect(NSMinX(chosenStr) - NSMinX(strTrack), 0, NSWidth(chosenStr), NSHeight(strTrack))
                     palette:p
                    animated:!snapStrength];
    [computerReveal setNeedsDisplay:YES];

    // Board Theme strip + traveling LMPillMark
    CGFloat afterSetupY = NSMaxY(setup) + (compH >= 1.0 ? LMSpace2 + compH : 0.0) + LMSpace2;
    themes = NSMakeRect(x, afterSetupY, width, LMSizeControl);
    for (int i = Slate; i <= Sage; i++) {
        int slot = rtl ? (2 - (i - Slate)) : (i - Slate);
        rects[i] = LMGridCell(themes, 3, 1, slot, 0);
    }
    [themeMark setHidden:!moves];
    [themeMark setFrame:themes];
    int activeTheme = MIN(2, MAX(0, (int)[controller boardTheme]));
    BOOL snapTheme = !NSEqualSizes(lastThemesSize, themes.size) || resizingSurface || LMReducedMotion();
    lastThemesSize = themes.size;
    NSRect chosenTheme = rects[Slate + activeTheme];
    if (moves && !NSIsEmptyRect(chosenTheme)) {
        [themeMark selectRect:NSMakeRect(NSMinX(chosenTheme) - NSMinX(themes), 0, NSWidth(chosenTheme), NSHeight(themes))
                      palette:p
                     animated:!snapTheme];
    }

    // Moves header & step navigation controls
    nav = NSMakeRect(x, NSMaxY(themes) + LMSpace3, width, LMSizeControl);
    CGFloat liveW = 64.0;
    CGFloat navStep = LMSizeTarget + 2.0;
    for (int i = First; i <= Next; i++) {
        NSRect raw = NSMakeRect(NSMaxX(nav) - liveW - LMSpace1 - (Next - i + 1) * navStep + 2.0,
                                NSMinY(nav), LMSizeTarget, LMSizeTarget);
        rects[i] = LMLogicalRect(nav, raw, rtl);
    }
    rects[Live] = LMLogicalRect(nav, NSMakeRect(NSMaxX(nav) - liveW, NSMinY(nav), liveW, LMSizeTarget), rtl);

    // Footer action controls (Save, Open, Copy, Resign)
    NSRect footer = NSMakeRect(x, h - LMSpace8, width, LMSizeControl);
    for (int i = Save; i <= Resign; i++) {
        int slot = rtl ? (3 - (i - Save)) : (i - Save);
        rects[i] = LMGridCell(footer, 4, 1, slot, LMSpace1);
    }

    CGFloat listTop = NSMaxY(nav) + LMSpace2;
    CGFloat listH = MAX(LMSizeRow, NSMinY(footer) - listTop - LMSpace2);
    historyCardRect = NSMakeRect(x, listTop, width, listH);
    if (moves) {
        [historyScroll setFrame:NSInsetRect(historyCardRect, 1.0, 1.0)];
        [historyList sync];
    }

    NSString *labels[] = {
        compactIconsOnly ? @"" : @"New",
        compactIconsOnly ? @"" : @"Undo",
        compactIconsOnly ? @"" : @"Redo",
        @"Hint",
        compactIconsOnly ? @"" : @"Flip",
        showingMoves ? @"Board" : @"Moves",
        @"", @"", @"",
        @"", @"", @"", @"Live",
        @"Save", @"Open", @"Copy", @"Resign"
    };
    NSString *names[] = {
        @"New game (Ctrl+N)", @"Undo (Ctrl+Z)", @"Redo (Ctrl+Shift+Z)", @"Hint (Ctrl+H)",
        @"Flip board (Ctrl+F)", showingMoves ? @"Show board (F6)" : @"Show moves (F6)",
        @"Lumen Slate", @"Warm Walnut", @"Tournament Sage",
        @"Starting position", @"Previous move (Page Up)", @"Next move (Page Down)",
        @"Return to live position (Escape)",
        @"Save game…", @"Open game…", @"Copy position", @"Resign"
    };

    for (int i = 0; i < ButtonCount; i++) {
        LMBarButton *button = buttons[i];
        BOOL hidden = NSIsEmptyRect(rects[i]) || (!moves && i >= Slate);
        [button setHidden:hidden];
        if (hidden) continue;
        [button setFrame:rects[i]];
        BOOL selected = (i >= Slate && i <= Sage && (i - Slate) == activeTheme);
        BOOL enabled = YES;
        switch (i) {
            case Hint: enabled = [controller canRequestHint]; break;
            case Undo: enabled = [controller canUndo]; break;
            case Redo: enabled = [controller canRedo]; break;
            case First: case Previous: enabled = [controller activeHighlightPly] > 0; break;
            case Live: case Next: enabled = [controller isViewingHistory]; break;
            case Resign: enabled = [controller canEndGame]; break;
            default: break;
        }
        [button setEnabled:enabled];
        [button configure:names[i] label:labels[i] selected:selected palette:p];
        if (i == Live) {
            [button setPrimary:enabled];
            [button setOutlined:!enabled];
        }
    }

    // Build single-stop-per-group Tab loop across visible, enabled controls
    NSMutableArray *chain = [NSMutableArray array];
    if (![boardView isHidden]) [chain addObject:boardView];
    for (int i = New; i <= SwitchPane; i++) {
        if (![buttons[i] isHidden] && [buttons[i] isEnabled]) [chain addObject:buttons[i]];
    }
    if (moves) {
        [chain addObject:[modeSegments selectedButton]];
        if (computer && showComp) {
            [chain addObject:[sideSegments selectedButton]];
            [chain addObject:strengthButtons[activeDiff]];
        }
        [chain addObject:buttons[Slate + activeTheme]];
        for (int i = First; i <= Live; i++) {
            if (![buttons[i] isHidden] && [buttons[i] isEnabled]) [chain addObject:buttons[i]];
        }
        [chain addObject:historyList];
        for (int i = Save; i <= Resign; i++) {
            if (![buttons[i] isHidden] && [buttons[i] isEnabled]) [chain addObject:buttons[i]];
        }
    }
    NSUInteger chainCount = [chain count];
    for (NSUInteger ci = 0; ci < chainCount; ci++) {
        [[chain objectAtIndex:ci] setNextKeyView:[chain objectAtIndex:(ci + 1) % chainCount]];
    }

    // Rescue focus if its control was hidden or disabled
    if (!moves && (focus == historyList || ([focus isKindOfClass:[NSView class]] &&
        [(NSView *)focus isDescendantOf:modeSegments]))) [[self window] makeFirstResponder:boardView];
    for (int i = 0; i < ButtonCount; i++) {
        if (focus == buttons[i] && ([buttons[i] isHidden] || ![buttons[i] isEnabled])) {
            [[self window] makeFirstResponder:[boardView isHidden] ? (NSView *)historyList : boardView];
        }
    }
    if ([focus isKindOfClass:[NSView class]] && [(NSView *)focus isDescendantOf:computerReveal] && (!moves || !computer)) {
        [[self window] makeFirstResponder:moves ? (NSView *)[modeSegments selectedButton] : (NSView *)boardView];
    }

    [self setNeedsDisplay:YES];
}
- (void)resizeSubviewsWithOldSize:(NSSize)oldSize {
    resizingSurface = YES;
    [super resizeSubviewsWithOldSize:oldSize];
    [self layoutSubviews];
    resizingSurface = NO;
}
- (void)drawPlayer:(LCColor)color in:(NSRect)r {
    LMPalette p = LMPaletteCurrent();
    LCPosition pos = [controller displayedPosition];
    BOOL computer = [controller gameMode]==LCGameModeComputer;
    BOOL opponent = computer && [controller humanColor]!=color;
    NSString *name = color==LCColorWhite ? @"White" : @"Black";
    if (computer) name = [name stringByAppendingString:opponent ? @" · Computer" : @" · You"];
    BOOL turn = pos.sideToMove==color && ([controller isViewingHistory] || ![[controller game] isGameOver]);
    LCDrawChessPiece(LCPieceKing,color,NSMakeRect(NSMinX(r),NSMinY(r)+4,28,28),NO,1);
    CGFloat titleW = MIN(172,NSWidth(r)-132);
    label(name,NSMakeRect(NSMinX(r)+32,NSMinY(r),titleW,LMSizeRow),LMTypeLabelSize,YES,p.ink);
    CGFloat x = NSMinX(r)+32+titleW;
    NSArray *records = [[controller game] moveHistory];
    int material[] = {0,1,3,3,5,9,0}, advantage = 0;
    for (int i=0; i<64; i++) {
        int8_t piece = pos.board[i];
        advantage += material[LCPieceTypeOf(piece)] * (LCPieceColorOf(piece)==color ? 1 : -1);
    }
    for (NSInteger i=0; i<[controller activeHighlightPly] && x<NSMaxX(r)-118; i++) {
        int8_t piece = [[records objectAtIndex:i] capturedPiece];
        if (piece && LCPieceColorOf(piece)!=color) {
            LCDrawChessPiece(LCPieceTypeOf(piece),LCPieceColorOf(piece),NSMakeRect(x,NSMinY(r)+8,20,20),NO,1);
            x += 14;
        }
    }
    if (advantage>0) label([NSString stringWithFormat:@"+%d",advantage],NSMakeRect(x+4,NSMinY(r),40,LMSizeRow),
                          LMTypeCaptionSize,YES,p.mutedStrong);
    if (turn) {
        drawSemanticLabel(opponent && [controller isEngineThinking] ? @"Thinking…" : @"To move",
                          NSMakeRect(NSMaxX(r)-82,NSMinY(r),82,LMSizeRow),
                          LMTypeLabelSize, YES, p.accentText, NSRightTextAlignment);
    }
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    BOOL rtl = LMViewIsRTL(self);
    if (compact && !LMReducedMotion() && LMSpringAdvance(&compactSlide, LMMotionNow())) {
        [self layoutSubviews];
        LMRequestFrame(self, &compactRequested);
    }
    [LMRawColor(p.windowBg) setFill];
    NSRectFill(dirty);

    if (separateToolbarRow) {
        CGFloat stripY = LMSizeHeader;
        [LMRawColor(p.headerBg) setFill];
        NSRectFill(NSMakeRect(0, stripY, NSWidth([self bounds]), LMSpace8));
        [LMRawColor(p.border) setFill];
        NSRectFill(NSMakeRect(0, stripY + LMSpace8 - 1.0, NSWidth([self bounds]), 1.0));
    }

    if (![boardView isHidden]) {
        NSRect r = [boardView frame];
        LCColor near = [controller isBoardFlipped] ? LCColorBlack : LCColorWhite;
        [self drawPlayer:LCOppositeColor(near) in:NSMakeRect(NSMinX(r),NSMinY(r)-LMSizeRow,NSWidth(r),LMSizeRow)];
        [self drawPlayer:near in:NSMakeRect(NSMinX(r),NSMaxY(r),NSWidth(r),LMSizeRow)];
    }
    if ([historyScroll isHidden]) return;
    [LMRawColor(p.sidebarBg) setFill];
    NSRectFill(pane);
    if (!compact) {
        CGFloat ruleX = rtl ? (NSMaxX(pane) - 1.0) : NSMinX(pane);
        [LMRawColor(p.border) setFill];
        NSRectFill(NSMakeRect(ruleX, NSMinY(pane), 1.0, NSHeight(pane)));
    }
    if (!NSIsEmptyRect(themes)) {
        [LMRawColor(p.segmentedBg) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:themes xRadius:LMRadiusControl yRadius:LMRadiusControl] fill];
    }
    if (!NSIsEmptyRect(historyCardRect)) {
        [LMRawColor(p.canvas) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:historyCardRect xRadius:LMRadiusControl yRadius:LMRadiusControl] fill];
        [LMRawColor(p.border) setStroke];
        NSBezierPath *cardBorder = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(historyCardRect, 0.5, 0.5)
                                                                   xRadius:LMRadiusControl - 0.5
                                                                   yRadius:LMRadiusControl - 0.5];
        [cardBorder setLineWidth:1.0];
        [cardBorder stroke];
    }
    NSRect movesTitle = LMLogicalRect(nav, NSMakeRect(NSMinX(nav), NSMinY(nav), MAX(48.0, NSWidth(nav) - 176.0), NSHeight(nav)), rtl);
    drawSemanticLabel(@"Moves", movesTitle, LMTypeHeadingSize, YES, p.ink,
                      rtl ? NSRightTextAlignment : NSLeftTextAlignment);
}
@end

@implementation LCWindowController

- (id)initWithDelegate:(id<LCWindowControllerDelegate>)aDelegate {
    self = [super init];
    if (!self) return nil;
    delegate = aDelegate;
    game = [[LCChessGame alloc] init];
    gameMode = LCGameModeComputer;
    humanColor = LCColorWhite;
    viewingPly = -1;

    uciEngine = [[LCUCIEngine alloc] initWithDelegate:self];
    [uciEngine setDifficulty:LCDifficultyClub];
    [uciEngine start];
    [self syncPlayerNames];

    NSUInteger style = NSTitledWindowMask | NSClosableWindowMask |
                       NSMiniaturizableWindowMask | NSResizableWindowMask;
    NSRect frame = NSMakeRect(140, 80, 1040, 720);
    window = [[LCWindow alloc] initWithContentRect:frame
                                         styleMask:style
                                           backing:NSBackingStoreBuffered
                                             defer:NO];
    [window setTitle:@"Chess"];
    [window setContentMinSize:NSMakeSize(LMLayoutCompactMin, 480)];
    [window setDelegate:self];
    [window setReleasedWhenClosed:NO];
    [window setAcceptsMouseMovedEvents:YES];

    boardView = [[LCBoardView alloc] initWithFrame:NSMakeRect(0, 0, 500, 500) delegate:self];

    historyListView = [[LCMoveListView alloc] initWithFrame:NSMakeRect(0, 0, 240, 180) controller:self];
    historyScroll = [[LMScrollView alloc] initWithFrame:NSMakeRect(0, 0, 260, 200)];
    [historyScroll setBorderType:NSNoBorder];
    [historyScroll setHasVerticalScroller:YES];
    [historyScroll setHasHorizontalScroller:NO];
    [historyScroll setAutohidesScrollers:YES];
    [historyScroll setDrawsBackground:YES];
    NSColor *canvasBg = LMRawColor(LMPaletteCurrent().canvas);
    [historyScroll setBackgroundColor:canvasBg];
    [[historyScroll contentView] setDrawsBackground:YES];
    [[historyScroll contentView] setBackgroundColor:canvasBg];
    [historyScroll setDocumentView:historyListView];

    LCContentView *root = [[LCContentView alloc] initWithFrame:NSMakeRect(0, 0, 1040, 720)
                                                    controller:self
                                                     boardView:boardView
                                                 historyScroll:historyScroll
                                                   historyList:(LCMoveListView *)historyListView];
    [root setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    surfaceView = root;
    [window setContentView:surfaceView];
    if (LMHeaderClass()) [LMHeaderClass() attachTo:surfaceView title:@"Chess"];
    [window setInitialFirstResponder:boardView];
    NSString *path = [NSHomeDirectory() stringByAppendingPathComponent:@".local/state/lumenstep/chess/session.plist"];
    NSData *data = [NSData dataWithContentsOfFile:path];
    NSDictionary *state = data ? [NSPropertyListSerialization propertyListWithData:data
        options:0 format:NULL error:NULL] : nil;
    if ([state isKindOfClass:[NSDictionary class]] && [self restoreState:state]) {
        id older = [state objectForKey:@"previous"];
        if ([older isKindOfClass:[NSDictionary class]]) previous = [older copy];
        [(LCWindow *)window restoreUtilityGeometry:[state objectForKey:@"geometry"]];
    } else if ([[NSFileManager defaultManager] fileExistsAtPath:path]) {
        // Keep an unreadable checkpoint intact for manual recovery.
        NSString *backup = [path stringByAppendingFormat:@".%@",[[NSUUID UUID] UUIDString]];
        if (![[NSFileManager defaultManager] moveItemAtPath:path toPath:backup error:NULL])
            path = [path stringByAppendingString:@".recovered"];
        [self showError:@"Could not reopen your last game. Its file was kept."];
    }
    checkpoint = [[LMCheckpoint alloc] initWithPath:path byteLimit:4*1024*1024];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(checkpointFinished:)
        name:LMCheckpointDidFinish object:checkpoint];

    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self selector:@selector(appearanceChanged:) name:LMAppearanceDidChangeNotification object:nil];
    [nc addObserver:self selector:@selector(appearanceChanged:) name:GSThemeDidActivateNotification object:nil];
    [nc addObserver:self selector:@selector(appearanceChanged:) name:NSSystemColorsDidChangeNotification object:nil];

    [(LCContentView *)surfaceView layoutSubviews];
    [self refreshUI];
    return self;
}

- (void)appearanceChanged:(NSNotification *)note {
    LMAppearanceRefresh();
    LMPalette p = LMPaletteCurrent();
    NSColor *bg = LMRawColor(p.canvas);
    [historyScroll setBackgroundColor:bg];
    [[historyScroll contentView] setBackgroundColor:bg];
    [[historyScroll verticalScroller] setNeedsDisplay:YES];
    [historyScroll setNeedsDisplay:YES];
    [historyListView setNeedsDisplay:YES];
    [boardView setNeedsDisplay:YES];
    [(LCContentView *)surfaceView refreshAppearance];
    [surfaceView setNeedsDisplay:YES];
    [window setViewsNeedDisplay:YES];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [self shutdown];
    [ponderingTimer invalidate];
    [ponderingTimer release];
    ponderingTimer = nil;
    [bannerTimer invalidate];
    [checkpoint release]; [previous release]; [failure release]; [savedPGN release];
    [transientBanner release];
    [boardView release];
    [historyListView release];
    [historyScroll release];
    [surfaceView release];
    [window release];
    [uciEngine release];
    [game release];
    [super dealloc];
}

- (NSWindow *)window { return window; }
- (LCBoardView *)boardView { return boardView; }
- (NSView *)moveListView { return historyListView; }
- (BOOL)isPonderingProgressVisible { return ponderingProgressVisible; }
- (LMLoadingIndicator *)ponderingProgressView { return [(LCContentView *)surfaceView engineProgress]; }
- (NSRect)toolbarFrame { return [(LCContentView *)surfaceView toolbarFrame]; }

- (void)focusPane:(id)sender { [(LCContentView *)surfaceView focusPane:sender]; }
- (void)toggleMovesPane:(id)sender { [(LCContentView *)surfaceView toggleUtilityPane:sender]; }
- (void)resetMovesPane:(id)sender { [(LCContentView *)surfaceView resetMovesPane:sender]; }

- (void)showWindow {
    started = YES;
    [[LMLifetime shared] handleTerminationOnMainThread];
    [window makeKeyAndOrderFront:nil];
    [window makeFirstResponder:boardView];
    [self maybeTriggerComputerMove];
    [self refreshUI];
    fprintf(stderr, "LumenChess ready (%s, engine=%s)\n",
            gameMode == LCGameModeComputer ? "computer" : "2p",
            [[self engineDisplayName] UTF8String]);
    fflush(stderr);
}

- (NSDictionary *)snapshot {
    return [NSDictionary dictionaryWithObjectsAndKeys:[game exportPGN],@"game",
        [NSNumber numberWithInt:gameMode],@"mode", [NSNumber numberWithInt:humanColor],@"side",
        [NSNumber numberWithBool:imported],@"imported", [NSNumber numberWithBool:[boardView isFlippedBoard]],@"flipped",
        [NSNumber numberWithInt:[boardView boardTheme]],@"theme", [NSNumber numberWithInt:[uciEngine difficulty]],@"level",
        [NSNumber numberWithBool:[boardView showLegalMoves]],@"legal", [NSNumber numberWithBool:[boardView showCoordinates]],@"coordinates",nil];
}
- (NSDictionary *)session {
    NSMutableDictionary *state = [NSMutableDictionary dictionaryWithDictionary:[self snapshot]];
    if (previous) [state setObject:previous forKey:@"previous"];
    [state setObject:[(LCWindow *)window utilityGeometry] forKey:@"geometry"];
    return state;
}
- (BOOL)restoreState:(NSDictionary *)state {
    NSString *pgn = [state objectForKey:@"game"];
    if (![pgn isKindOfClass:[NSString class]]) return NO;
    for (NSString *key in [@"mode side imported flipped theme level legal coordinates" componentsSeparatedByString:@" "])
        if (![[state objectForKey:key] isKindOfClass:[NSNumber class]]) return NO;
    if (![game loadPGNOrFEN:pgn error:NULL]) return NO;
    gameMode = [[state objectForKey:@"mode"] boolValue] ? LCGameModeTwoPlayer : LCGameModeComputer;
    humanColor = [[state objectForKey:@"side"] boolValue] ? LCColorBlack : LCColorWhite;
    imported = [[state objectForKey:@"imported"] boolValue];
    [boardView setFlippedBoard:[[state objectForKey:@"flipped"] boolValue]];
    [boardView setBoardTheme:MIN(2,[[state objectForKey:@"theme"] unsignedIntegerValue])];
    [uciEngine setDifficulty:MIN(4,[[state objectForKey:@"level"] unsignedIntegerValue])];
    [boardView setShowLegalMoves:[[state objectForKey:@"legal"] boolValue]];
    [boardView setShowCoordinates:[[state objectForKey:@"coordinates"] boolValue]];
    return YES;
}
- (void)checkpointFinished:(NSNotification *)note {
    [(LCContentView *)surfaceView layoutSubviews];
}
- (BOOL)canRestore { return previous != nil; }
- (void)restorePrevious:(id)sender {
    NSDictionary *current = [self snapshot];
    if (![self restoreState:previous]) { [self showError:@"Could not recover the previous game"]; return; }
    [self cancelPendingEngine];
    [previous release]; previous = [current copy];
    [failure release]; failure = nil;
    [boardView clearHint]; [boardView clearSelection]; [boardView cancelPromotion];
    [self showBanner:nil];
    viewingPly = -1;
    [self refreshUI];
    [self maybeTriggerComputerMove];
}
- (BOOL)prepareClose {
    if (closing || [checkpoint flush:[self session]]) return YES;
    if ([savedPGN isEqual:[game exportPGN]] || (![game plyCount] && !imported && ![game isGameOver])) return YES;
    [self showError:@"Could not keep this game. Save a copy before you close."];
    return NO;
}
- (BOOL)windowShouldClose:(id)sender { return [self prepareClose]; }
- (void)shutdown {
    if (closing) return;
    closing = YES;
    [self cancelPendingEngine];
    [uciEngine stopEngine];
    [bannerTimer invalidate]; bannerTimer = nil;
}

- (void)syncPlayerNames {
    if (imported) return;
    if (gameMode == LCGameModeComputer) {
        NSString *eng = [self engineDisplayName];
        if (humanColor == LCColorWhite) {
            [game setWhitePlayerName:@"White"];
            [game setBlackPlayerName:eng];
        } else {
            [game setWhitePlayerName:eng];
            [game setBlackPlayerName:@"Black"];
        }
    } else {
        [game setWhitePlayerName:@"White"];
        [game setBlackPlayerName:@"Black"];
    }
}

// ---- Accessors ----

- (LCChessGame *)game { return game; }
- (LCGameMode)gameMode { return gameMode; }
- (LCColor)humanColor { return humanColor; }
- (LCDifficulty)difficulty { return [uciEngine difficulty]; }
- (LCBoardTheme)boardTheme { return [boardView boardTheme]; }
- (BOOL)isBoardFlipped { return [boardView isFlippedBoard]; }
- (BOOL)showLegalMoves { return [boardView showLegalMoves]; }
- (BOOL)showCoordinates { return [boardView showCoordinates]; }
- (BOOL)canUndo {
    if ([self isViewingHistory]) return NO;
    if (gameMode == LCGameModeComputer && ![game hasDeclaredResult] && [game plyCount]==1 &&
        [game sideToMove]==humanColor) return NO;
    return [game canUndo];
}
- (BOOL)canEndGame { return ![self isViewingHistory] && ![game isGameOver]; }
- (BOOL)canRedo { return ![self isViewingHistory] && [game canRedo]; }
- (BOOL)canRequestHint { return [self canEndGame] && !engineThinking && ![boardView isPromotionPending]; }
- (NSString *)engineDisplayName {
    return [uciEngine isAvailable] ? [uciEngine engineName] : @"Computer";
}

- (NSInteger)activeHighlightPly {
    if (viewingPly >= 0) return viewingPly;
    return (NSInteger)[game plyCount];
}

- (BOOL)isViewingHistory {
    return viewingPly >= 0 && viewingPly < (NSInteger)[game plyCount];
}

- (BOOL)isEngineThinking { return engineThinking; }
- (BOOL)isRequestingHint { return requestingHint; }
- (NSString *)transientBannerText {
    if ([checkpoint failed]) return [savedPGN isEqual:[game exportPGN]] ?
        @"Saved. Chess can’t reopen this game by itself." : @"Could not keep this game. Save a copy.";
    return failure ?: transientBanner;
}
- (NSString *)boardStatus {
    if ([self isViewingHistory]) return [NSString stringWithFormat:@"Review · %ld of %lu",
        (long)viewingPly,(unsigned long)[game plyCount]];
    if ([boardView isPromotionPending]) return @"Promote · Q, R, B or N";
    if (requestingHint) return @"Finding a hint…";
    return [game statusText];
}
- (void)showError:(NSString *)reason {
    [failure release]; failure = [reason copy];
    [(LCContentView *)surfaceView layoutSubviews];
}

- (LCPosition)displayedPosition {
    if ([self isViewingHistory]) {
        return [game positionAtPly:(NSUInteger)viewingPly];
    }
    return [game position];
}

- (void)showBanner:(NSString *)msg {
    [bannerTimer invalidate];
    bannerTimer = nil;
    [transientBanner autorelease];
    transientBanner = [msg copy];
    if (msg) {
        bannerTimer = [NSTimer scheduledTimerWithTimeInterval:4
                                                       target:self
                                                     selector:@selector(clearBanner:)
                                                     userInfo:nil
                                                      repeats:NO];
    }
    [(LCContentView *)surfaceView layoutSubviews];
}

- (void)clearBanner:(NSTimer *)timer {
    bannerTimer = nil;
    [transientBanner release];
    transientBanner = nil;
    [(LCContentView *)surfaceView layoutSubviews];
}

- (void)refreshUI {
    if (started && !closing && ![self isViewingHistory]) [checkpoint enqueue:[self session]];
    LCPosition pos = [self displayedPosition];
    NSInteger dispPly = [self activeHighlightPly];

    int lmFrom = -1, lmTo = -1;
    if (dispPly > 0 && (NSUInteger)dispPly <= [game plyCount]) {
        LCMoveRecord *rec = [[game moveHistory] objectAtIndex:(NSUInteger)(dispPly - 1)];
        lmFrom = [rec move].from;
        lmTo = [rec move].to;
    }

    int chkSq = -1;
    if ([LCChessGame isKingInCheck:pos.sideToMove inPosition:&pos]) {
        int8_t kingP = LCPieceMake(LCPieceKing, pos.sideToMove);
        for (int i = 0; i < 64; i++) {
            if (pos.board[i] == kingP) { chkSq = i; break; }
        }
    }

    BOOL canMoveNow = ![game isGameOver] && ![self isViewingHistory] && !engineThinking;
    if (canMoveNow && gameMode == LCGameModeComputer && [game sideToMove] != humanColor) {
        canMoveNow = NO;
    }

    [boardView setPosition:pos lastMoveFrom:lmFrom lastMoveTo:lmTo checkSquare:chkSq];
    [boardView setInteractionEnabled:canMoveNow];

    [(LCContentView *)surfaceView layoutSubviews];
    [historyListView setNeedsDisplay:YES];
    [surfaceView setNeedsDisplay:YES];

    if ([delegate respondsToSelector:@selector(chessWindowDidUpdateState:)]) {
        [delegate chessWindowDidUpdateState:self];
    }
}

// ---- Computer Engine Scheduling ----

- (void)stopPonderingProgress {
    [ponderingTimer invalidate];
    [ponderingTimer release];
    ponderingTimer = nil;
    if (ponderingProgressVisible) {
        ponderingProgressVisible = NO;
        [(LCContentView *)surfaceView syncPonderingProgress];
    }
}

- (void)revealPonderingProgress:(NSTimer *)timer {
    [ponderingTimer invalidate];
    [ponderingTimer release];
    ponderingTimer = nil;
    if (!engineThinking || closing) return;
    ponderingProgressVisible = YES;
    [(LCContentView *)surfaceView syncPonderingProgress];
}

- (void)schedulePonderingProgress {
    [ponderingTimer invalidate];
    [ponderingTimer release];
    ponderingTimer = [[NSTimer scheduledTimerWithTimeInterval:LMTimeActivityDelay / 1000.0
                                                       target:self
                                                     selector:@selector(revealPonderingProgress:)
                                                     userInfo:nil
                                                      repeats:NO] retain];
    [[NSRunLoop currentRunLoop] addTimer:ponderingTimer forMode:NSEventTrackingRunLoopMode];
    [[NSRunLoop currentRunLoop] addTimer:ponderingTimer forMode:NSModalPanelRunLoopMode];
}

- (void)cancelPendingEngine {
    [uciEngine cancelSearch];
    [worker cancel];
    [worker release]; worker = nil;
    engineThinking = requestingHint = NO;
    pendingEngineTag = 0;
    [self stopPonderingProgress];
}

- (void)runFallback:(NSDictionary *)request {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    LCChessGame *copy = [LCChessGame new];
    LCMove best;
    if ([copy loadFEN:[request objectForKey:@"fen"] error:NULL] &&
        [copy computeFallbackBestMove:&best depth:[[request objectForKey:@"depth"] intValue]] &&
        ![[NSThread currentThread] isCancelled]) {
        NSArray *reply = [NSArray arrayWithObjects:[NSThread currentThread],[LCChessGame uciForMove:best],nil];
        [self performSelectorOnMainThread:@selector(fallbackFinished:) withObject:reply waitUntilDone:NO];
    }
    [copy release];
    [pool drain];
}

- (void)startFallback {
    int depth = requestingHint ? 3 : [LCUCIEngine fallbackDepthForDifficulty:[uciEngine difficulty]];
    NSDictionary *request = [NSDictionary dictionaryWithObjectsAndKeys:[game currentFEN],@"fen",
        [NSNumber numberWithInt:depth],@"depth",nil];
    worker = [[NSThread alloc] initWithTarget:self selector:@selector(runFallback:) object:request];
    [worker start];
}

- (void)beginSearch:(BOOL)hint {
    [self cancelPendingEngine];
    engineThinking = YES;
    requestingHint = hint;
    [self schedulePonderingProgress];
    [self showBanner:nil];
    [self refreshUI];
    if ([uciEngine isAvailable]) pendingEngineTag = [uciEngine requestMoveForInitialFEN:[game initialFEN]
        uciMoves:[game uciMovesListString] isHint:hint];
    if (!pendingEngineTag) [self startFallback];
}

- (void)maybeTriggerComputerMove {
    if (started && !closing && !engineThinking && gameMode == LCGameModeComputer &&
        ![game isGameOver] && ![self isViewingHistory] && [game sideToMove]!=humanColor)
        [self beginSearch:NO];
}

- (void)acceptReply:(NSString *)move builtin:(BOOL)builtin {
    BOOL legal = NO;
    LCPosition pos = [game position];
    LCMove candidates[256];
    int n = [LCChessGame generateLegalMovesForPosition:&pos outMoves:candidates maxMoves:256];
    LCMove best = {0};
    for (int i=0; i<n; i++) if ([[LCChessGame uciForMove:candidates[i]] isEqual:move]) {
        best = candidates[i]; legal = YES; break;
    }
    if (!legal && !builtin) { [self startFallback]; return; }
    BOOL hint = requestingHint;
    engineThinking = requestingHint = NO;
    [self stopPonderingProgress];
    if (!legal) { [self refreshUI]; [self showError:@"Could not find a move"]; return; }
    if (hint) {
        [self refreshUI];
        [boardView setHintFrom:best.from to:best.to];
        [self showBanner:[NSString stringWithFormat:@"Hint · %@ to %@",[LCChessGame squareName:best.from],
            [LCChessGame squareName:best.to]]];
        fprintf(stderr,"Hint suggested: %s\n",[move UTF8String]);
    } else if ([game makeUCIMove:move]) {
        fprintf(stderr,"%s played: %s\n",builtin ? "Fallback AI" : "Engine",[move UTF8String]);
        [self refreshUI];
        [boardView animateMove];
    }
}

- (void)fallbackFinished:(NSArray *)reply {
    if (!worker || worker != [reply firstObject]) return;
    [worker release]; worker = nil;
    [self acceptReply:[reply lastObject] builtin:YES];
}

- (void)uciEngine:(LCUCIEngine *)engine didBecomeReadyWithName:(NSString *)name {
    fprintf(stderr,"UCI engine ready: %s\n",[name UTF8String]);
    [self syncPlayerNames];
    [surfaceView setNeedsDisplay:YES];
}
- (void)uciEngine:(LCUCIEngine *)engine didReceiveBestMove:(NSString *)move forTag:(NSInteger)tag isHint:(BOOL)hint {
    if (!tag || tag!=pendingEngineTag || hint!=requestingHint || closing) return;
    pendingEngineTag = 0;
    [self acceptReply:move builtin:NO];
}
- (void)uciEngineDidFail:(LCUCIEngine *)engine reason:(NSString *)reason {
    [self syncPlayerNames];
    [self showBanner:@"Playing against the built-in opponent"];
    if (pendingEngineTag) { pendingEngineTag = 0; [self startFallback]; }
}

// ---- Board input ----
// ---- LCBoardViewDelegate ----

- (BOOL)boardView:(LCBoardView *)view canSelectSquare:(int)sq {
    if ([game isGameOver] || [self isViewingHistory] || engineThinking) return NO;
    if (gameMode == LCGameModeComputer && [game sideToMove] != humanColor) return NO;
    int8_t p = [game pieceAtSquare:sq];
    if (p == 0) return NO;
    return LCPieceColorOf(p) == [game sideToMove];
}

- (NSArray *)boardView:(LCBoardView *)view legalTargetsFromSquare:(int)sq {
    NSArray *moves = [game legalMovesFromSquare:sq];
    NSMutableArray *targets = [NSMutableArray array];
    for (NSValue *val in moves) {
        LCMove m;
        [val getValue:&m];
        NSNumber *num = [NSNumber numberWithInt:m.to];
        if (![targets containsObject:num]) [targets addObject:num];
    }
    return targets;
}

- (BOOL)boardView:(LCBoardView *)view isPromotionFrom:(int)fromSq to:(int)toSq {
    return [game isPromotionMoveFrom:fromSq to:toSq];
}

- (void)promotionChanged {
    [(LCContentView *)surfaceView layoutSubviews];
}

- (void)boardView:(LCBoardView *)view didCommitMoveFrom:(int)fromSq to:(int)toSq promotion:(LCPieceType)promo {
    if ([self boardView:view canSelectSquare:fromSq] && [game makeMoveFrom:fromSq to:toSq promotion:promo]) {
        viewingPly = -1;
        LCMoveRecord *rec = [[game moveHistory] lastObject];
        fprintf(stderr, "Move committed: %s (%s)\n", [[rec san] UTF8String], [[rec uci] UTF8String]);
        fflush(stderr);
        [self showBanner:nil];
        [self refreshUI];
        [boardView animateMove];
        [self maybeTriggerComputerMove];
    }
}

// ---- Game & View Actions ----

- (void)newMode:(LCGameMode)mode {
    [self cancelPendingEngine];
    if ([game plyCount] || [game isGameOver] || imported || !previous) {
        [previous release]; previous = [[self snapshot] copy];
    }
    [failure release]; failure = nil;
    imported = NO;
    gameMode = mode;
    [game resetToStart];
    [self syncPlayerNames];
    viewingPly = -1;
    [boardView clearSelection]; [boardView cancelPromotion]; [boardView clearHint];
    if (mode == LCGameModeComputer) [boardView setFlippedBoard:humanColor==LCColorBlack];
    [self showBanner:nil];
    [self refreshUI];
    [(LCContentView *)surfaceView focusBoard];
    [boardView resetFocus];
    [self maybeTriggerComputerMove];
}
- (void)newGame:(id)sender {
    [(LCContentView *)surfaceView acknowledgeCommand:New from:sender];
    [self newMode:gameMode];
}
- (void)newComputerGame:(id)sender {
    [(LCContentView *)surfaceView acknowledgeCommand:New from:sender];
    [self newMode:LCGameModeComputer];
}
- (void)newTwoPlayerGame:(id)sender {
    [(LCContentView *)surfaceView acknowledgeCommand:New from:sender];
    [self newMode:LCGameModeTwoPlayer];
}

- (void)setGameMode:(LCGameMode)mode {
    if (gameMode == mode) return;
    [self cancelPendingEngine];
    gameMode = mode;
    [(LCContentView *)surfaceView setComputerExpanded:(mode == LCGameModeComputer) animated:started];
    [self syncPlayerNames];
    [self showBanner:nil];
    [self refreshUI];
    if (mode == LCGameModeComputer) {
        [self maybeTriggerComputerMove];
    }
}

- (void)setHumanColor:(LCColor)color {
    if (humanColor == color) return;
    [self cancelPendingEngine];
    humanColor = color;
    [boardView setFlippedBoard:(color == LCColorBlack)];
    [self syncPlayerNames];
    [self showBanner:nil];
    [self refreshUI];
    [self maybeTriggerComputerMove];
}

- (void)setDifficulty:(LCDifficulty)diff {
    [uciEngine setDifficulty:diff];
    [self refreshUI];
}

- (void)setBoardTheme:(LCBoardTheme)theme {
    [boardView setBoardTheme:theme];
    [self refreshUI];
}

- (void)undoMove:(id)sender {
    if (![self canUndo]) return;
    [(LCContentView *)surfaceView acknowledgeCommand:Undo from:sender];
    [self cancelPendingEngine];
    BOOL pair = gameMode==LCGameModeComputer && ![game hasDeclaredResult] && [game sideToMove]==humanColor;
    [game undoMove];
    if (pair) [game undoMove];
    fprintf(stderr,"Undo performed (plies=%lu)\n",(unsigned long)[game plyCount]);
    [self showBanner:nil];
    [self refreshUI];
    [self maybeTriggerComputerMove];
}
- (void)redoMove:(id)sender {
    if (![self canRedo]) return;
    [(LCContentView *)surfaceView acknowledgeCommand:Redo from:sender];
    [self cancelPendingEngine];
    [game redoMove];
    if (gameMode==LCGameModeComputer && [game canRedo] && [game sideToMove]!=humanColor) [game redoMove];
    [self showBanner:nil];
    [self refreshUI];
    [self maybeTriggerComputerMove];
}
- (void)requestHint:(id)sender {
    if ([self canRequestHint]) {
        [(LCContentView *)surfaceView acknowledgeCommand:Hint from:sender];
        [self beginSearch:YES];
    }
}

- (void)flipBoard:(id)sender {
    [(LCContentView *)surfaceView acknowledgeCommand:Flip from:sender];
    [boardView setFlippedBoard:![boardView isFlippedBoard]];
    [self refreshUI];
}

- (void)toggleLegalMoves:(id)sender {
    [boardView setShowLegalMoves:![boardView showLegalMoves]];
    if ([delegate respondsToSelector:@selector(chessWindowDidUpdateState:)]) {
        [delegate chessWindowDidUpdateState:self];
    }
}

- (void)toggleCoordinates:(id)sender {
    [boardView setShowCoordinates:![boardView showCoordinates]];
    if ([delegate respondsToSelector:@selector(chessWindowDidUpdateState:)]) {
        [delegate chessWindowDidUpdateState:self];
    }
}

- (void)resignGame:(id)sender {
    if (![self canEndGame]) return;
    [(LCContentView *)surfaceView acknowledgeCommand:Resign from:sender];
    [self showBanner:nil];
    [self cancelPendingEngine];
    LCColor loser = (gameMode == LCGameModeComputer) ? humanColor : [game sideToMove];
    [game resignSide:loser];
    [self refreshUI];
}

- (void)offerDraw:(id)sender {
    if (![self canEndGame]) return;
    [self showBanner:nil];
    [self cancelPendingEngine];
    [game agreeDraw];
    [self refreshUI];
}

// ---- History Inspection ----

- (void)inspectPly:(NSInteger)ply {
    [self cancelPendingEngine];
    [self showBanner:nil];
    NSInteger maxP = (NSInteger)[game plyCount];
    if (ply < 0) ply = 0;
    if (ply >= maxP) {
        viewingPly = -1;
    } else {
        viewingPly = ply;
    }
    [self refreshUI];
    [self maybeTriggerComputerMove];
}

- (void)returnToLive:(id)sender {
    [(LCContentView *)surfaceView acknowledgeCommand:Live from:sender];
    if (requestingHint) [self cancelPendingEngine];
    [failure release]; failure = nil;
    viewingPly = -1;
    [self showBanner:nil];
    [self refreshUI];
    [(LCContentView *)surfaceView focusBoard];
    [self maybeTriggerComputerMove];
}

- (void)stepHistoryFirst:(id)sender {
    [(LCContentView *)surfaceView acknowledgeCommand:First from:sender];
    [self inspectPly:0];
}
- (void)stepHistoryPrev:(id)sender {
    [(LCContentView *)surfaceView acknowledgeCommand:Previous from:sender];
    [self inspectPly:[self activeHighlightPly] - 1];
}
- (void)stepHistoryNext:(id)sender {
    [(LCContentView *)surfaceView acknowledgeCommand:Next from:sender];
    [self inspectPly:[self activeHighlightPly] + 1];
}
- (void)stepHistoryLast:(id)sender { [self returnToLive:sender]; }

// ---- Save / Load / FEN Clipboard ----

- (NSString *)defaultGamesDirectory {
    NSString *docs = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents"];
    BOOL isDir = NO;
    if ([[NSFileManager defaultManager] fileExistsAtPath:docs isDirectory:&isDir] && isDir) {
        return docs;
    }
    return NSHomeDirectory();
}

- (BOOL)saveGameToFile:(NSString *)path error:(NSString **)outError {
    if (!path || [path length] == 0) return NO;
    BOOL isFEN = [[[path pathExtension] lowercaseString] isEqualToString:@"fen"];
    NSString *content = isFEN ? [[LCChessGame fenForPosition:[self displayedPosition]] stringByAppendingString:@"\n"] : [game exportPGN];
    NSError *err = nil;
    BOOL ok = [content writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:&err];
    if (!ok) {
        if (outError) *outError = [err localizedDescription] ?: @"Could not write file.";
        return NO;
    }
    if (!isFEN) { [savedPGN release]; savedPGN = [content copy]; }
    fprintf(stderr, "Saved game to %s\n", [path UTF8String]);
    fflush(stderr);
    [failure release]; failure = nil;
    [self showBanner:[NSString stringWithFormat:@"Saved %@", [path lastPathComponent]]];
    return YES;
}

// Many collections are older than UTF-8. Their names are in Latin-1.
static NSString *gameText(NSData *data) {
    NSString *text = data ? [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease] : nil;
    return text || !data ? text : [[[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding] autorelease];
}

- (BOOL)loadGameFromFile:(NSString *)path error:(NSString **)outError {
    if (!path || [path length] == 0) return NO;
    NSString *text = gameText([NSData dataWithContentsOfFile:path]);
    if (!text) {
        if (outError) *outError = @"Could not read file.";
        return NO;
    }
    if (![self importText:text error:outError]) return NO;
    fprintf(stderr,"Loaded game from %s (plies=%lu)\n",[path UTF8String],(unsigned long)[game plyCount]);
    return YES;
}

// A game someone chose may be on a drive that answers late: a reader thread
// fetches it, and the board stays as it is until then.
- (void)openGameFile:(NSString *)path {
    if (![path length]) return;
    [LMLoad open:path work:LMLoadBytes context:[NSNumber numberWithUnsignedLongLong:8ULL << 20] in:window
          target:self action:@selector(gameFileRead:)];
}

- (void)gameFileRead:(LMLoad *)load {
    if ([load isStopped]) return;
    NSData *data = [load result];
    NSString *text = gameText(data);
    NSString *err = data ? nil : [load failureMessage];
    if (err || ![self importText:text error:&err]) {
        [self showError:err ?: @"Load failed"];
        fprintf(stderr, "Failed to load %s: %s\n", [[load path] UTF8String], [(err ?: @"unknown error") UTF8String]);
        return;
    }
    fprintf(stderr,"Loaded game from %s (plies=%lu)\n",[[load path] UTF8String],(unsigned long)[game plyCount]);
}

- (BOOL)importText:(NSString *)text error:(NSString **)outError {
    BOOL preserve = [game plyCount] || [game isGameOver] || imported || !previous;
    NSDictionary *current = [self snapshot];
    if (![game loadPGNOrFEN:text error:outError]) return NO;
    if (preserve) {
        [previous release]; previous = [current copy];
    }
    [self cancelPendingEngine];
    imported = YES;
    viewingPly = -1;
    [boardView clearHint]; [boardView clearSelection]; [boardView cancelPromotion];
    [failure release]; failure = nil;
    [self showBanner:nil];
    [self refreshUI];
    [(LCContentView *)surfaceView focusBoard];
    [self maybeTriggerComputerMove];
    return YES;
}

- (void)saveGamePanel:(id)sender {
    [(LCContentView *)surfaceView acknowledgeCommand:Save from:sender];
    NSSavePanel *panel = [NSSavePanel savePanel];
    [panel setTitle:@"Save Chess Game"];
    [panel setAllowedFileTypes:[NSArray arrayWithObjects:@"pgn", @"fen", nil]];
    [panel setDirectory:[self defaultGamesDirectory]];
    if ([panel runModalForDirectory:[self defaultGamesDirectory] file:@"LumenChess.pgn"] == NSOKButton) {
        NSString *path = [panel filename];
        NSString *err = nil;
        if (![self saveGameToFile:path error:&err]) {
            [self showError:err ?: @"Save failed"];
        }
    }
}

- (void)openGamePanel:(id)sender {
    [(LCContentView *)surfaceView acknowledgeCommand:Open from:sender];
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setTitle:@"Open Chess Game"];
    [panel setCanChooseFiles:YES];
    [panel setCanChooseDirectories:NO];
    [panel setAllowsMultipleSelection:NO];
    NSArray *types = [NSArray arrayWithObjects:@"pgn", @"fen", @"txt", nil];
    if ([panel runModalForDirectory:[self defaultGamesDirectory] file:nil types:types] == NSOKButton) {
        NSArray *files = [panel filenames];
        if ([files count] > 0) [self openGameFile:[files objectAtIndex:0]];
    }
}

- (void)copyFEN:(id)sender {
    [(LCContentView *)surfaceView acknowledgeCommand:Copy from:sender];
    NSString *fen = [LCChessGame fenForPosition:[self displayedPosition]];
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    [pb declareTypes:[NSArray arrayWithObject:NSStringPboardType] owner:nil];
    [pb setString:fen forType:NSStringPboardType];
    fprintf(stderr, "Copied FEN: %s\n", [fen UTF8String]);
    fflush(stderr);
    [self showBanner:@"Position copied"];
}

- (void)pasteFEN:(id)sender {
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    NSString *text = [pb stringForType:NSStringPboardType];
    if (!text || [text length] == 0) {
        [self showError:@"Copy a game or a position first"];
        return;
    }
    NSString *err = nil;
    if (![self importText:text error:&err]) [self showError:err ?: @"This is not a chess game or position"];
}

// ---- NSWindowDelegate ----

- (void)windowWillClose:(NSNotification *)note {
    [self shutdown];
}

@end
