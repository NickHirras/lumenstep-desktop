// SPDX-License-Identifier: GPL-2.0-or-later
// Both drawn collections subclass LMRowList and publish the same IDs and geometry used by commands.
@interface ContactCollection : LMRowList {
    ContactsSurface *surface;
    BOOL books;
    NSUInteger pressedRow;
    BOOL pressInside;
    LMControlMotion pressMotion;
    NSUInteger activePressRow;
}
- (id)initWithSurface:(ContactsSurface *)value books:(BOOL)navigation;
- (void)publish:(NSArray *)keys selected:(NSUInteger)index;
- (CGFloat)pressFractionForRow:(NSUInteger)i;
- (void)drawRowChrome:(NSUInteger)i inRect:(NSRect)rect;
@end

@implementation ContactCollection
- (id)initWithSurface:(ContactsSurface *)value books:(BOOL)navigation {
    if ((self = [super initWithFrame:NSZeroRect])) {
        surface = value;
        books = navigation;
        pressedRow = NSNotFound;
        activePressRow = NSNotFound;
        [self setTracksHoveredRow:YES];
    }
    return self;
}
- (BOOL)acceptsFirstResponder { return [surface canBrowse]; }
- (NSString *)accessibilityLabel { return books ? @"Address books and lists" : @"Contacts"; }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    return i < [[rowSelection keys] count] ? [surface labelAt:i books:books] : nil;
}
// Address books are a handful, and choosing one changes the page.
- (NSString *)findTitleForRow:(NSUInteger)i {
    return !books && i < [[rowSelection keys] count] ? [surface nameAt:i] : nil;
}
- (NSRect)rectForRow:(NSUInteger)i {
    return i < [[rowSelection keys] count] ? [surface frameAt:i books:books] : NSZeroRect;
}
- (NSUInteger)rowIndexAtPoint:(NSPoint)p {
    NSUInteger count = [[rowSelection keys] count];
    if (!count) return NSNotFound;
    if (books) {
        for (NSUInteger i = 0; i < count; i++) {
            if (NSPointInRect(p, [self rectForRow:i])) return i;
        }
        return NSNotFound;
    }
    NSUInteger start = [surface firstVisibleRowForY:p.y - 4];
    for (NSUInteger i = start; i < count; i++) {
        NSRect r = [self rectForRow:i];
        if (NSMinY(r) > p.y) break;
        if (NSPointInRect(p, r)) return i;
    }
    return NSNotFound;
}
- (void)lmUpdateHoverFromEvent:(NSEvent *)event {
    if (!lmTracksHover) return;
    if (![[self window] isKeyWindow] || ![surface canBrowse] || LMWindowHasActiveSheet([self window]) ||
        !LMViewAcceptsPointerAtWindowPoint(self, [event locationInWindow])) {
        if (lmHoverRow != NSNotFound) {
            lmHoverRow = NSNotFound;
            LMSpringTargetSpec(&lmHoverWash, 0, LMMotionNow(), LMSpringEffectsFast, LMReducedMotion());
            [self setNeedsDisplay:YES];
        }
        return;
    }
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSUInteger found = [self rowIndexAtPoint:p];
    if (found != lmHoverRow) {
        lmHoverRow = found;
        LMSpringTargetSpec(&lmHoverWash, found == NSNotFound ? 0 : LMOpacityHover,
                           LMMotionNow(), LMSpringEffectsFast, LMReducedMotion());
        [self setNeedsDisplay:YES];
    }
}
- (BOOL)lumenAccessibilityFocusAtIndex:(NSUInteger)i {
    if (![surface canBrowse] || [self isHiddenOrHasHiddenAncestor] || ![rowSelection focusIndex:i]) return NO;
    [[self window] makeFirstResponder:self];
    [self scrollRectToVisible:[self rectForRow:i]];
    [self setNeedsDisplay:YES];
    LMAccessibilityCollectionDidChange(self);
    return YES;
}
- (BOOL)selectRow:(NSUInteger)i {
    if (![surface canBrowse] || [self isHiddenOrHasHiddenAncestor]) return NO;
    if (books) {
        if (i >= [[rowSelection keys] count]) return NO;
        [rowSelection focusIndex:i];
        [surface selectIndex:i books:YES enter:YES];
        return YES;
    }
    if (i != NSNotFound && i >= [[rowSelection keys] count]) return NO;
    NSString *focus = [[rowSelection focusedKey] copy];
    [surface selectIndex:i books:NO enter:NO];
    if (focus) {
        NSUInteger fi = [[rowSelection keys] indexOfObject:focus];
        if (fi != NSNotFound) [rowSelection focusIndex:fi];
    }
    [focus release];
    [self setNeedsDisplay:YES];
    LMAccessibilityCollectionDidChange(self);
    return YES;
}
- (BOOL)activateRow:(NSUInteger)i {
    if (i >= [[rowSelection keys] count] || ![surface canBrowse]) return NO;
    activePressRow = i;
    LMControlActivate(&pressMotion, self);
    [surface selectIndex:i books:books enter:YES];
    return YES;
}
- (void)publish:(NSArray *)keys selected:(NSUInteger)i {
    if (!keys) keys = [NSArray array];
    BOOL same = [[rowSelection keys] isEqual:keys];
    if (same && [[rowSelection indexes] firstIndex] == i) return;
    NSString *priorFocus = [[rowSelection focusedKey] copy];
    BOOL keepFocus = !same && priorFocus && [keys containsObject:priorFocus];
    [rowSelection publish:keys];
    if (i == NSNotFound || i >= [keys count]) {
        [rowSelection replaceSelection:[NSIndexSet indexSet]];
        markReady = NO;
    } else if (keepFocus) {
        [rowSelection replaceSelection:[NSIndexSet indexSetWithIndex:i]];
        [rowSelection focusIndex:[keys indexOfObject:priorFocus]];
    } else {
        [rowSelection selectIndex:i extend:NO toggle:NO];
    }
    [priorFocus release];
    if (lmHoverRow != NSNotFound && lmHoverRow >= [keys count]) lmHoverRow = NSNotFound;
    if (activePressRow != NSNotFound && activePressRow >= [keys count]) {
        activePressRow = NSNotFound;
        pressMotion = (LMControlMotion){0};
    }
    if (!books && getenv("LUMEN_FIXTURE_LOG"))
        ContactLog(@"List state selection %@ focus %@",
                   i < [keys count] ? [keys objectAtIndex:i] : @"none",
                   [rowSelection focusedKey]);
    [self setNeedsDisplay:YES];
    LMAccessibilityCollectionDidChange(self);
}
- (CGFloat)pressFractionForRow:(NSUInteger)i {
    if (i != activePressRow || LMReducedMotion()) return 0.0;
    return MAX(0.0, MIN(1.0, pressMotion.press.value));
}
- (void)drawRowChrome:(NSUInteger)i inRect:(NSRect)rect {
    BOOL isPressed = (pressedRow == i && pressInside);
    if (activePressRow == i) {
        LMControlUpdate(&pressMotion, self, [surface canBrowse], lmHoverRow == i, isPressed, NO);
        if (!isPressed && pressMotion.wash.value <= 0.001 && pressMotion.press.value <= 0.001 &&
            !pressMotion.wash.end && !pressMotion.press.end) {
            activePressRow = NSNotFound;
        }
    }
    BOOL selected = [[rowSelection indexes] containsIndex:i];
    CGFloat pressWash = (activePressRow == i) ? pressMotion.wash.value : 0.0;
    if (selected && pressWash > 0.002) {
        // HIG: on a selected row, keep the leading stroke and focus ring and
        // replace the resting selection wash with the active press wash (never stack).
        LMPalette p = LMPaletteCurrent();
        BOOL keyWin = [[self window] isKeyWindow];
        BOOL focused = [[self window] firstResponder] == self && keyWin && [rowSelection focusIndex] == i;
        [[LMRawColor(p.ink) colorWithAlphaComponent:MAX(pressWash, LMOpacityHover)] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(rect, LMStrokeFocus / 2.0, LMStrokeFocus / 2.0)
            xRadius:LMRadiusSelection yRadius:LMRadiusSelection] fill];
        if (focused) LMCollectionDrawSelection(rect, NO, YES, p);
        if (NSWidth(rect) > NSHeight(rect) * 1.5) {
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
            if (moving) LMRequestFrame(self, &markRequested);
        }
        return;
    }
    [self drawSelectionForRow:i inRect:rect];
    if (!selected && pressWash > LMOpacityHover + 0.002 && [[self window] isKeyWindow]) {
        LMPalette p = LMPaletteCurrent();
        [[LMRawColor(p.ink) colorWithAlphaComponent:pressWash - (lmHoverRow == i ? lmHoverWash.value : 0)] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:rect xRadius:LMRadiusSelection yRadius:LMRadiusSelection] fill];
    }
}
- (void)drawRect:(NSRect)dirty {
    if (books) [surface renderSidebar];
    else [surface renderListInRect:dirty];
}
- (void)mouseDown:(NSEvent *)event {
    if (![surface canBrowse]) return;
    NSPoint point = [self convertPoint:[event locationInWindow] fromView:nil];
    [[self window] makeFirstResponder:self];
    NSUInteger hit = [self rowIndexAtPoint:point];
    if (hit == NSNotFound) {
        if (!books) [surface listClick:point];
        return;
    }
    pressedRow = hit;
    activePressRow = hit;
    pressInside = YES;
    [self setNeedsDisplay:YES];
}
- (void)mouseDragged:(NSEvent *)event {
    if (pressedRow == NSNotFound) return;
    NSPoint point = [self convertPoint:[event locationInWindow] fromView:nil];
    BOOL inside = NSPointInRect(point, [self rectForRow:pressedRow]);
    if (inside != pressInside) {
        pressInside = inside;
        [self setNeedsDisplay:YES];
    }
}
- (void)mouseUp:(NSEvent *)event {
    if (pressedRow == NSNotFound) return;
    NSUInteger targetRow = pressedRow;
    NSPoint point = [self convertPoint:[event locationInWindow] fromView:nil];
    BOOL fire = pressInside && NSPointInRect(point, [self rectForRow:targetRow]) && [surface canBrowse];
    pressedRow = NSNotFound;
    pressInside = NO;
    [self setNeedsDisplay:YES];
    if (!fire) return;
    [rowSelection focusIndex:targetRow];
    if (books) [surface selectIndex:targetRow books:YES enter:YES];
    else [surface listClick:point];
}
- (void)keyDown:(NSEvent *)event {
    if (![surface canBrowse]) { [super keyDown:event]; return; }
    // Space inside a name, before it is the command to open.
    if ([self findByTyping:event]) return;
    NSString *chars = [event charactersIgnoringModifiers];
    unichar key = [chars length] ? [chars characterAtIndex:0] : 0;
    NSInteger count = [[rowSelection keys] count], i = [rowSelection focusIndex];
    if (!count) { [super keyDown:event]; return; }
    if (key == '\r' || key == '\003' || key == ' ' || key == NSRightArrowFunctionKey) {
        if (i != NSNotFound && ![event isARepeat]) [self lumenAccessibilityActivateAtIndex:i];
        return;
    }
    if (i == NSNotFound) i = -1;
    if (key == NSHomeFunctionKey) i = 0;
    else if (key == NSEndFunctionKey) i = count - 1;
    else if (key == NSDownArrowFunctionKey) i++;
    else if (key == NSUpArrowFunctionKey) i--;
    else if (key == NSPageDownFunctionKey) i += 10;
    else if (key == NSPageUpFunctionKey) i -= 10;
    else { [super keyDown:event]; return; }
    i = MAX(0, MIN(count - 1, i));
    if ([self lumenAccessibilityFocusAtIndex:i] && !books &&
        !([event modifierFlags] & (NSCommandKeyMask | NSControlKeyMask)))
        [surface selectIndex:i books:NO enter:NO];
}
@end
