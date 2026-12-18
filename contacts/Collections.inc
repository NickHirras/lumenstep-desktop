// SPDX-License-Identifier: GPL-2.0-or-later
// Both drawn collections publish the same IDs and geometry used by commands.
@interface ContactCollection : NSView <LMAccessibleCollection> {
    ContactsSurface *surface;
    LMSelection *state;
    BOOL books;
    LMMarkSpring mark;
    NSTimer *timer;
}
- (id)initWithSurface:(ContactsSurface *)value books:(BOOL)navigation;
- (void)publish:(NSArray *)keys selected:(NSUInteger)index;
- (void)drawFocus;
@end

@implementation ContactCollection
- (id)initWithSurface:(ContactsSurface *)value books:(BOOL)navigation {
    if ((self = [super initWithFrame:NSZeroRect])) {
        surface = value;
        books = navigation;
        state = [LMSelection new];
    }
    return self;
}
- (void)dealloc {
    [state release];
    [super dealloc];
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return [surface canBrowse]; }
- (NSString *)accessibilityLabel { return books ? @"Address books and lists" : @"Contacts"; }
- (BOOL)lumenAccessibilityAllowsMultipleSelection { return NO; }
- (NSArray *)lumenAccessibilityItemIDs { return [state keys]; }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    return i < [[state keys] count] ? [surface labelAt:i books:books] : nil;
}
- (NSRect)row:(NSUInteger)i {
    return i < [[state keys] count] ? [surface frameAt:i books:books] : NSZeroRect;
}
- (NSRect)lumenAccessibilityFrameAtIndex:(NSUInteger)i {
    return NSIntersectionRect([self row:i], [self visibleRect]);
}
- (NSIndexSet *)lumenAccessibilitySelection { return [state indexes]; }
- (NSUInteger)lumenAccessibilityFocusIndex { return [state focusIndex]; }
- (void)changed {
    [self setNeedsDisplay:YES];
    LMAccessibilityCollectionDidChange(self);
}
- (BOOL)becomeFirstResponder { [self changed]; return YES; }
- (BOOL)resignFirstResponder { [self changed]; return YES; }
- (BOOL)lumenAccessibilityFocusAtIndex:(NSUInteger)i {
    if (![surface canBrowse] || [self isHiddenOrHasHiddenAncestor] || ![state focusIndex:i]) return NO;
    [[self window] makeFirstResponder:self];
    [self scrollRectToVisible:[self row:i]];
    [self changed];
    return YES;
}
- (BOOL)lumenAccessibilityActivateAtIndex:(NSUInteger)i {
    if (![self lumenAccessibilityFocusAtIndex:i]) return NO;
    [surface selectIndex:i books:books enter:YES];
    return YES;
}
- (BOOL)lumenAccessibilitySetSelection:(NSIndexSet *)indexes {
    if (![surface canBrowse] || [self isHiddenOrHasHiddenAncestor] || !indexes || [indexes count]>1) return NO;
    NSUInteger i = [indexes firstIndex];
    if (books || (i != NSNotFound && i >= [[state keys] count])) return NO;
    NSString *focus = [[state focusedKey] copy];
    [surface selectIndex:i books:NO enter:NO];
    if (focus) [state focusIndex:[[state keys] indexOfObject:focus]];
    [focus release];
    [self changed];
    return YES;
}
- (void)tick:(NSTimer *)clock {
    if (!LMMarkAdvance(&mark, LMMotionNow()) || ![[self window] isKeyWindow] || [self isHiddenOrHasHiddenAncestor]) {
        [timer invalidate]; timer = nil;
    }
    [self setNeedsDisplay:YES];
}
- (void)publish:(NSArray *)keys selected:(NSUInteger)i {
    BOOL same = [[state keys] isEqual:keys];
    if (same && [[state indexes] firstIndex] == i) return;
    BOOL keepFocus = !same && [state focusedKey] && [keys containsObject:[state focusedKey]];
    [state publish:keys];
    if (i == NSNotFound) [state replaceSelection:[NSIndexSet indexSet]];
    else if (keepFocus) [state replaceSelection:[NSIndexSet indexSetWithIndex:i]];
    else [state selectIndex:i extend:NO toggle:NO];
    if (!books && getenv("LUMEN_FIXTURE_LOG"))
        ContactLog(@"List state selection %@ focus %@", i < [keys count] ? [keys objectAtIndex:i] : @"none",[state focusedKey]);
    NSRect row = [self row:i];
    BOOL snap = !same || NSIsEmptyRect(row) || LMReducedMotion() ||
        ![[self window] isKeyWindow] || fabs(NSMinY(row)-mark.left.value)>NSHeight([self visibleRect]);
    LMMarkEdges(&mark, NSMinY(row)+8, NSMaxY(row)-8, LMMotionNow(), snap);
    if (!snap && !timer)
        timer = [NSTimer scheduledTimerWithTimeInterval:1.0/60 target:self selector:@selector(tick:) userInfo:nil repeats:YES];
    [self changed];
}
- (void)drawFocus {
    LMPalette p = LMPaletteCurrent();
    if ([[state indexes] count]) {
        NSRect row = [self row:[[state indexes] firstIndex]];
        CGFloat y = timer ? mark.left.value : NSMinY(row)+8;
        CGFloat end = timer ? mark.right.value : NSMaxY(row)-8;
        [LMRawColor(p.accentText) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(NSMinX(row),y,LMSpace1,MAX(1,end-y))
            xRadius:2 yRadius:2] fill];
    }
    if ([[self window] firstResponder] == self && [state focusIndex] != NSNotFound)
        LMCollectionDrawSelection(NSInsetRect([self row:[state focusIndex]],-2,-2), NO, YES, p);
}
- (void)drawRect:(NSRect)dirty {
    if (books) [surface renderSidebar];
    else [surface renderListInRect:dirty];
    [self drawFocus];
}
- (void)mouseDown:(NSEvent *)event {
    if (![surface canBrowse]) return;
    NSPoint point = [self convertPoint:[event locationInWindow] fromView:nil];
    [[self window] makeFirstResponder:self];
    if (books) {
        for (NSUInteger i=0; i<[[state keys] count]; i++)
            if (NSPointInRect(point,[self row:i])) {
                [state focusIndex:i];
                [surface selectIndex:i books:YES enter:YES];
                break;
            }
    } else [surface listClick:point];
}
- (void)keyDown:(NSEvent *)event {
    NSString *chars = [event charactersIgnoringModifiers];
    unichar key = [chars length] ? [chars characterAtIndex:0] : 0;
    NSInteger count = [[state keys] count], i = [state focusIndex];
    if (!count) { [super keyDown:event]; return; }
    if (key == '\r' || key == ' ' || key == NSRightArrowFunctionKey) {
        if (i!=NSNotFound) [self lumenAccessibilityActivateAtIndex:i];
        return;
    }
    if (i == NSNotFound) i = -1;
    if (key == NSHomeFunctionKey) i = 0;
    else if (key == NSEndFunctionKey) i = count-1;
    else if (key == NSDownArrowFunctionKey) i++;
    else if (key == NSUpArrowFunctionKey) i--;
    else if (key == NSPageDownFunctionKey) i += 10;
    else if (key == NSPageUpFunctionKey) i -= 10;
    else { [super keyDown:event]; return; }
    i = MAX(0,MIN(count-1,i));
    if ([self lumenAccessibilityFocusAtIndex:i] && !books &&
        !([event modifierFlags] & (NSCommandKeyMask|NSControlKeyMask)))
        [surface selectIndex:i books:NO enter:NO];
}
@end
