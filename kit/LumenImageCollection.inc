// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenImageCollection.h"

@implementation LMImageCollection
- (void)dealloc { [selection release]; [super dealloc]; }
- (void)useSelection:(LMSelection *)model {
    [model retain]; [selection release]; selection = model;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)becomeFirstResponder { [self setNeedsDisplay:YES]; return YES; }
- (BOOL)resignFirstResponder { [self setNeedsDisplay:YES]; return YES; }
- (void)layoutInViewport:(NSSize)v filmstrip:(BOOL)horizontal
                minWidth:(CGFloat)minimum captionHeight:(CGFloat)caption {
    NSUInteger count = [[selection keys] count];
    CGFloat gap = LMSpace2;
    strip = horizontal;
    NSUInteger cols = strip ? MAX(1,count) : MAX(1,floor((v.width-gap)/(MAX(minimum,LMSizeTarget)+gap)));
    CGFloat w = strip ? minimum : floor((v.width-gap)/cols)-gap;
    CGFloat h = strip ? v.height-2*gap : round((w-2*gap)*2/3)+2*gap+caption;
    CGFloat width = strip ? MAX(v.width, count*(w+gap)+gap) : v.width;
    CGFloat x = strip ? MAX(gap,floor((width-count*(w+gap)+gap)/2)) : gap;
    layout = (LMCollectionLayout){NSMakePoint(x,gap),NSMakeSize(w+gap,h+gap),
        NSMakeSize(w,h),cols,count};
    [self setFrameSize:NSMakeSize(width,MAX(v.height,((count+cols-1)/cols)*(h+gap)+gap))];
    [self setNeedsDisplay:YES];
}
- (void)revealFocus {
    NSRect rect = LMCollectionRect(layout,[selection focusIndex]);
    if (!NSIsEmptyRect(rect)) [self scrollRectToVisible:rect];
}
- (void)selectionChanged {
    [self revealFocus];
    [self setNeedsDisplay:YES];
    LMAccessibilityCollectionDidChange(self);
}
- (NSString *)accessibilityLabel { return @"Images"; }
- (BOOL)lumenAccessibilityIsGrid { return !strip; }
- (NSArray *)lumenAccessibilityItemIDs { return [selection keys]; }
- (NSIndexSet *)lumenAccessibilitySelection { return [selection indexes]; }
- (NSUInteger)lumenAccessibilityFocusIndex { return [selection focusIndex]; }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i { return nil; }
- (NSRect)lumenAccessibilityFrameAtIndex:(NSUInteger)i {
    return NSIntersectionRect([self visibleRect],LMCollectionRect(layout,i));
}
- (BOOL)lumenAccessibilitySetSelection:(NSIndexSet *)indexes {
    if (![selection replaceSelection:indexes]) return NO;
    [self selectionChanged]; return YES;
}
- (BOOL)lumenAccessibilityFocusAtIndex:(NSUInteger)i {
    if (i >= layout.count || [self isHiddenOrHasHiddenAncestor] || ![[self window] makeFirstResponder:self] || ![selection focusIndex:i]) return NO;
    [self selectionChanged]; return YES;
}
- (BOOL)lumenAccessibilityActivateAtIndex:(NSUInteger)i {
    return [self lumenAccessibilityFocusAtIndex:i] && [self openImageAtIndex:i];
}
- (BOOL)openImageAtIndex:(NSUInteger)i { return NO; }
- (void)drawImageAtIndex:(NSUInteger)i inRect:(NSRect)rect selected:(BOOL)selected {}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    NSIndexSet *selected = [selection indexes];
    NSUInteger focus = [selection focusIndex];
    BOOL active = [[self window] firstResponder] == self && [[self window] isKeyWindow];
    for (NSUInteger i=0; i<layout.count; i++) {
        NSRect r = LMCollectionRect(layout,i);
        if (!NSIntersectsRect(dirty,r)) continue;
        BOOL marked = [selected containsIndex:i];
        LMCollectionDrawSelection(NSInsetRect(r,LMStrokeFocus,LMStrokeFocus),marked,
                                  (active || strip) && i==focus,p);
        [self drawImageAtIndex:i inRect:NSInsetRect(r,LMSpace2,LMSpace2) selected:marked];
    }
}
- (void)choose:(NSUInteger)i flags:(NSUInteger)flags pointer:(BOOL)pointer {
    BOOL ctrl = (flags & (NSControlKeyMask|NSCommandKeyMask))!=0;
    BOOL extend = (flags & NSShiftKeyMask)!=0;
    if (!extend && !pointer && (ctrl || strip)) [selection focusIndex:i];
    else [selection selectIndex:i extend:extend toggle:ctrl];
    [self selectionChanged];
}
- (void)mouseDown:(NSEvent *)event {
    [[self window] makeFirstResponder:self];
    NSUInteger i = LMCollectionIndexAtPoint(layout,[self convertPoint:[event locationInWindow] fromView:nil]);
    if (i==NSNotFound) return;
    [self choose:i flags:[event modifierFlags] pointer:!strip || ([event modifierFlags] & (NSControlKeyMask|NSCommandKeyMask))];
    if ([event clickCount]==2) [self openImageAtIndex:i];
}
- (void)keyDown:(NSEvent *)event {
    NSString *chars = [event charactersIgnoringModifiers];
    unichar key = [chars length] ? [chars characterAtIndex:0] : 0;
    NSUInteger i = [selection focusIndex];
    if ((key>=NSUpArrowFunctionKey && key<=NSRightArrowFunctionKey) ||
        key==NSHomeFunctionKey || key==NSEndFunctionKey) {
        [self choose:LMCollectionMove(layout,i,key) flags:[event modifierFlags] pointer:NO];
    } else if (key==' ' && i<layout.count) {
        if (![event isARepeat]) { [selection selectIndex:i extend:NO toggle:YES]; [self selectionChanged]; }
    } else if ((key=='\r' || key==3) && i<layout.count) {
        if (![event isARepeat]) [self openImageAtIndex:i];
    } else [super keyDown:event];
}
@end
