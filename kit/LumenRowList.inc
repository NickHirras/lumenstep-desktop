// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenRowList.h"

@interface NSObject (LMRowListReview)
+ (id)activeIn:(NSWindow *)window;
@end

static NSString *lmRowTitle(id owner, NSInteger index) { return [(LMRowList *)owner findTitleForRow:(NSUInteger)index]; }

@implementation LMRowList
- (NSUInteger)focusedRow { return [rowSelection focusIndex]; }
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        rowSelection = [LMSelection new];
        lmHoverRow = NSNotFound;
    }
    return self;
}
- (void)viewWillMoveToWindow:(NSWindow *)newWindow {
    if (!newWindow && lmHoverTracking) {
        [self removeTrackingRect:lmHoverTracking];
        lmHoverTracking = 0;
        lmHoverRow = NSNotFound;
    }
    [super viewWillMoveToWindow:newWindow];
}
- (void)dealloc {
    if (lmHoverTracking) [self removeTrackingRect:lmHoverTracking];
    LMTypeToFindReset(&lmFind);
    [rowSelection release];
    [super dealloc];
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)becomeFirstResponder { [self setNeedsDisplay:YES]; return YES; }
- (BOOL)resignFirstResponder { [self setNeedsDisplay:YES]; return YES; }
- (BOOL)tracksHoveredRow { return lmTracksHover; }
- (void)lmRefreshHoverTracking {
    if (lmHoverTracking) { [self removeTrackingRect:lmHoverTracking]; lmHoverTracking = 0; }
    if (lmTracksHover && [self window] && !NSIsEmptyRect([self bounds]))
        lmHoverTracking = [self addTrackingRect:[self bounds] owner:self userData:NULL assumeInside:NO];
}
- (void)setTracksHoveredRow:(BOOL)flag {
    if (lmTracksHover == flag) return;
    lmTracksHover = flag;
    lmHoverRow = NSNotFound;
    lmHoverWash = (LMSpring){0};
    [self lmRefreshHoverTracking];
    [self setNeedsDisplay:YES];
}
- (void)resetCursorRects {
    [super resetCursorRects];
    if (lmTracksHover) [self lmRefreshHoverTracking];
}
- (void)setFrame:(NSRect)frame {
    [super setFrame:frame];
    if (lmTracksHover && lmHoverTracking) [self lmRefreshHoverTracking];
}
- (void)setFrameSize:(NSSize)size {
    [super setFrameSize:size];
    if (lmTracksHover && lmHoverTracking) [self lmRefreshHoverTracking];
}
- (void)lmUpdateHoverFromEvent:(NSEvent *)event {
    if (!lmTracksHover) return;
    if (![[self window] isKeyWindow] || LMWindowHasActiveSheet([self window]) ||
        !LMViewAcceptsPointerAtWindowPoint(self, [event locationInWindow])) {
        if (lmHoverRow != NSNotFound) {
            lmHoverRow = NSNotFound;
            LMSpringTargetSpec(&lmHoverWash, 0, LMMotionNow(), LMSpringEffectsFast, LMReducedMotion());
            [self setNeedsDisplay:YES];
        }
        return;
    }
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSUInteger count = [[rowSelection keys] count], found = NSNotFound;
    for (NSUInteger i = 0; i < count; i++) {
        if (NSPointInRect(p, [self rectForRow:i])) { found = i; break; }
    }
    if (found != lmHoverRow) {
        lmHoverRow = found;
        LMSpringTargetSpec(&lmHoverWash, found == NSNotFound ? 0 : LMOpacityHover,
                           LMMotionNow(), LMSpringEffectsFast, LMReducedMotion());
        [self setNeedsDisplay:YES];
    }
}
- (void)mouseEntered:(NSEvent *)event { [self lmUpdateHoverFromEvent:event]; }
- (void)mouseMoved:(NSEvent *)event { [self lmUpdateHoverFromEvent:event]; }
- (void)mouseExited:(NSEvent *)event {
    if (!lmTracksHover || lmHoverRow == NSNotFound) return;
    lmHoverRow = NSNotFound;
    LMSpringTargetSpec(&lmHoverWash, 0, LMMotionNow(), LMSpringEffectsFast, LMReducedMotion());
    [self setNeedsDisplay:YES];
}
- (void)publishRows:(NSArray *)keys selected:(NSString *)key {
    BOOL changed = ![[rowSelection keys] isEqual:keys];
    [rowSelection publish:keys];
    NSUInteger i = key ? [keys indexOfObject:key] : NSNotFound;
    if ([[rowSelection indexes] firstIndex] != i) {
        if (key && i == NSNotFound) [rowSelection replaceSelection:[NSIndexSet indexSet]];
        else [rowSelection setIndexes:i == NSNotFound ? [NSIndexSet indexSet] : [NSIndexSet indexSetWithIndex:i]];
        changed = YES;
    }
    if (i == NSNotFound) markReady = NO;
    if (lmHoverRow != NSNotFound && lmHoverRow >= [keys count]) lmHoverRow = NSNotFound;
    [self setNeedsDisplay:YES];
    if (changed) LMAccessibilityCollectionDidChange(self);
}
- (void)requestFrame:(NSTimeInterval *)requested { LMRequestFrame(self, requested); }
- (void)drawSelectionForRow:(NSUInteger)i inRect:(NSRect)rect {
    BOOL selected = [[rowSelection indexes] containsIndex:i];
    BOOL keyWin = [[self window] isKeyWindow];
    BOOL focused = [[self window] firstResponder] == self && keyWin;
    LMPalette p = LMPaletteCurrent();
    LMCollectionDrawSelection(rect, selected, focused && [rowSelection focusIndex] == i, p);
    if (lmTracksHover && !selected && i == lmHoverRow && keyWin) {
        if (!LMWindowHasActiveSheet([self window])) {
            if (LMSpringAdvance(&lmHoverWash, LMMotionNow())) [self requestFrame:&lmHoverRequested];
            if (lmHoverWash.value > 0.001) {
                [[LMRawColor(p.ink) colorWithAlphaComponent:lmHoverWash.value] setFill];
                [[NSBezierPath bezierPathWithRoundedRect:rect xRadius:LMRadiusSelection yRadius:LMRadiusSelection] fill];
            }
        }
    }
    if (selected && NSWidth(rect) > NSHeight(rect) * 1.5) {
        NSTimeInterval now = LMMotionNow();
        BOOL snap = !markReady || fabs(markX - NSMinX(rect)) > 0.5 || fabs(markWidth - NSWidth(rect)) > 0.5
            || !keyWin || [self isHiddenOrHasHiddenAncestor] || LMReducedMotion();
        markX = NSMinX(rect);
        markWidth = NSWidth(rect);
        markReady = YES;
        LMSpringTargetSpatial(&markY, NSMinY(rect), now, LMSpringSpatialDefault, 0.25, snap);
        BOOL moving = LMSpringAdvance(&markY, now);
        if (keyWin) {
            BOOL rtl = LMViewIsRTL(self);
            CGFloat inset = MIN(LMSpace2, floor(NSHeight(rect) * 0.22));
            CGFloat h = MAX(LMStrokeFocus * 2, NSHeight(rect) - 2 * inset);
            CGFloat x = rtl ? NSMaxX(rect) - LMStrokeFocus - 2 : NSMinX(rect) + 2;
            NSRect bar = NSMakeRect(x, round(markY.value) + inset, LMStrokeFocus, h);
            [LMRawColor(p.accentText) setFill];
            [[NSBezierPath bezierPathWithRoundedRect:bar xRadius:LMStrokeFocus / 2.0 yRadius:LMStrokeFocus / 2.0] fill];
        }
        if (moving) [self requestFrame:&markRequested];
    }
}
- (NSString *)accessibilityLabel { return [self toolTip]; }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i { return nil; }
- (NSRect)rectForRow:(NSUInteger)i { return NSZeroRect; }
- (BOOL)selectRow:(NSUInteger)i { return NO; }
- (BOOL)activateRow:(NSUInteger)i { return [self selectRow:i]; }
- (BOOL)lumenAccessibilityAllowsMultipleSelection { return NO; }
- (NSArray *)lumenAccessibilityItemIDs { return [rowSelection keys]; }
- (NSIndexSet *)lumenAccessibilitySelection { return [rowSelection indexes]; }
- (NSUInteger)lumenAccessibilityFocusIndex { return [rowSelection focusIndex]; }
- (NSRect)lumenAccessibilityFrameAtIndex:(NSUInteger)i {
    if (i >= [[rowSelection keys] count]) return NSZeroRect;
    return NSIntersectionRect([self visibleRect], [self rectForRow:i]);
}
- (BOOL)lumenAccessibilitySetSelection:(NSIndexSet *)indexes {
    if (!indexes || [indexes count] > 1 || ([indexes count] && [indexes firstIndex] >= [[rowSelection keys] count])) return NO;
    return [self selectRow:[indexes firstIndex]];
}
- (BOOL)lumenAccessibilityFocusAtIndex:(NSUInteger)i {
    if (i >= [[rowSelection keys] count] || [self isHiddenOrHasHiddenAncestor] ||
        ![[self window] makeFirstResponder:self]) return NO;
    [rowSelection focusIndex:i];
    [self scrollRectToVisible:[self rectForRow:i]];
    [self setNeedsDisplay:YES];
    LMAccessibilityCollectionDidChange(self);
    return YES;
}
- (BOOL)lumenAccessibilityActivateAtIndex:(NSUInteger)i {
    return [self lumenAccessibilityFocusAtIndex:i] && [self activateRow:i];
}
- (NSString *)findTitleForRow:(NSUInteger)i { return nil; }
- (void)goToFoundRow:(NSUInteger)i {
    if ([self lumenAccessibilityFocusAtIndex:i]) [self selectRow:i];
}
- (BOOL)findByTyping:(NSEvent *)event {
    NSUInteger count = [[rowSelection keys] count], focus = [rowSelection focusIndex], named = 0;
    NSInteger from = focus == NSNotFound ? -1 : (NSInteger)focus;
    // Some rows can't be chosen. A list where none has a name leaves its letters alone.
    while (named < count && ![self findTitleForRow:named]) named++;
    if (named == count) return NO;
    BOOL used;
    NSInteger to = LMTypeToFindKey(&lmFind, event, from, count, lmRowTitle, self, &used);
    if (!used) LMTypeToFindReset(&lmFind);
    else if (to != from || (from >= 0 && ![[rowSelection indexes] containsIndex:from] &&
             LMFindRankOf(LMFindFold([self findTitleForRow:from]), LMFindFold(lmFind.typed)) >= LMFindWord)) [self goToFoundRow:to];
    return used;
}
- (void)keyDown:(NSEvent *)event {
    if ([self findByTyping:event]) return;
    NSString *chars = [event charactersIgnoringModifiers];
    unichar c = [chars length] == 1 ? [chars characterAtIndex:0] : 0;
    NSUInteger i = [rowSelection focusIndex];
    if (!([event modifierFlags] & (NSCommandKeyMask|NSAlternateKeyMask))) {
        if (c == NSUpArrowFunctionKey || c == NSDownArrowFunctionKey || c == NSHomeFunctionKey || c == NSEndFunctionKey) {
            LMCollectionLayout layout = { .columns = 1, .count = [[rowSelection keys] count] };
            NSUInteger next = LMCollectionMove(layout,i,c);
            if ([self lumenAccessibilityFocusAtIndex:next] && !([event modifierFlags] & NSControlKeyMask))
                [self selectRow:next];
            return;
        }
        if (c == '\r' || c == '\003') {
            if (i != NSNotFound && ![event isARepeat]) [self activateRow:i];
            return;
        }
    }
    [super keyDown:event];
}
@end
