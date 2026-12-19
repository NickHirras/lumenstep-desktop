// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenBar.h"
#import <GNUstepGUI/GSTheme.h>

@interface GSTheme (LMBarMenu)
- (void)lumenOpenMenuFrom:(NSView *)source;
@end

@implementation LMBarField
- (NSString *)accessibilityLabel { return [self toolTip] ?: [[self cell] placeholderString]; }
@end

@implementation LMBarButton
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        [self setBordered:NO];
        [self setButtonType:NSMomentaryChangeButton];
        [self setFont:LMFont(LMTypeActionSize,NO)];
    }
    return self;
}
- (void)dealloc { [command release]; [super dealloc]; }
- (void)configure:(NSString *)name label:(NSString *)label selected:(BOOL)selected palette:(LMPalette)colors {
    if (![name isEqual:command]) { [command release]; command = [name copy]; [self setToolTip:name]; }
    if (![label isEqual:[self title]]) [self setTitle:label];
    marked = selected;
    palette = colors;
    [self setNeedsDisplay:YES];
}
- (void)setPrimary:(BOOL)flag { primary = flag; [self setNeedsDisplay:YES]; }
- (NSString *)command { return command; }
- (void)setTabDirty:(BOOL)modified { tab = YES; dirty = modified; }
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return [self isEnabled]; }
- (BOOL)becomeFirstResponder { [self setNeedsDisplay:YES]; return YES; }
- (BOOL)resignFirstResponder { held = NO; [self setNeedsDisplay:YES]; return YES; }
- (NSString *)accessibilityLabel { return [self toolTip] ?: command; }
- (BOOL)accessibilitySelected { return marked; }
- (BOOL)accessibilityPerformPress {
    if (![self isEnabled] || [self isHiddenOrHasHiddenAncestor]) return NO;
    LMControlActivate(&motion,self);
    return [self sendAction:[self action] to:[self target]];
}
- (void)keyDown:(NSEvent *)event {
    NSString *key = [event charactersIgnoringModifiers];
    if ([key isEqual:@" "]) { held = YES; [self setNeedsDisplay:YES]; }
    else if ([key isEqual:@"\r"] || [key isEqual:@"\003"]) {
        if (![event isARepeat]) [self accessibilityPerformPress];
    } else [super keyDown:event];
}
- (void)keyUp:(NSEvent *)event {
    if (held && [[event charactersIgnoringModifiers] isEqual:@" "]) {
        held = NO;
        [self accessibilityPerformPress];
    } else [super keyUp:event];
}
- (void)resetCursorRects {
    [super resetCursorRects];
    if (tracking) [self removeTrackingRect:tracking];
    tracking = [self addTrackingRect:[self bounds] owner:self userData:NULL assumeInside:NO];
    hover = NO;
}
- (void)mouseEntered:(NSEvent *)event { hover = YES; [self setNeedsDisplay:YES]; }
- (void)mouseExited:(NSEvent *)event { hover = NO; [self setNeedsDisplay:YES]; }
- (NSMenu *)lumenContextMenuForEvent:(NSEvent *)event { return [self menu]; }
- (NSRect)lumenContextMenuAnchor { return [self bounds]; }
- (void)showMenu:(NSMenu *)menu {
    GSTheme *theme = [GSTheme theme];
    [self setMenu:menu];
    if ([theme respondsToSelector:@selector(lumenOpenMenuFrom:)]) [theme lumenOpenMenuFrom:self];
    else [NSMenu popUpContextMenu:menu withEvent:[NSApp currentEvent] forView:self];
    // The popup retains its own command list. Drop any references to old tabs.
    [self setMenu:nil];
}
- (void)drawRect:(NSRect)dirtyRect {
    NSRect box = [self bounds];
    LMControlUpdate(&motion,self,[self isEnabled],hover,held || [[self cell] isHighlighted],marked);
    NSRect face = NSInsetRect(box,LMStrokeFocus,LMStrokeFocus);
    CGFloat press = MAX(0, motion.press.value);
    CGFloat baseRadius = marked ? LMRadiusControlSelected : LMRadiusControl;
    CGFloat activeRadius = marked ? LMRadiusControl : LMRadiusControlPressed;
    CGFloat radius = LMInterpolateRadius(baseRadius, activeRadius, press);
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:face xRadius:radius yRadius:radius];
    if (primary && [self isEnabled]) {
        [LMRawColor(palette.accentFill) set]; [path fill];
        [[[NSColor blackColor] colorWithAlphaComponent:motion.wash.value] set]; [path fill];
    } else if (marked || motion.wash.value) {
        if (marked) { [LMRawColor(palette.accentSoft) set]; [path fill]; }
        [[LMRawColor(palette.ink) colorWithAlphaComponent:motion.wash.value] set]; [path fill];
    }
    if ([[self window] isKeyWindow] && [[self window] firstResponder] == self) {
        if (primary) path = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(box,1,1)
            xRadius:LMRadiusControl yRadius:LMRadiusControl];
        [LMRawColor(primary ? palette.ink : palette.accentText) set]; [path setLineWidth:LMStrokeFocus]; [path stroke];
    }
    unsigned ink = ![self isEnabled] ? palette.disabledText : primary ? palette.onAccent : marked ? palette.accentText :
        tab ? palette.mutedStrong : palette.ink;
    if (tab) {
        if (dirty) {
            [LMRawColor(palette.accentText) setFill];
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(LMSpace2,NSMidY(box)-3,6,6)] fill];
        }
        CGFloat lead = dirty ? LMSpace5 : LMSpace3;
        box.origin.x += lead;
        box.size.width = MAX(0,NSWidth(box)-lead-LMSpace1);
    }
    NSFont *font = marked ? LMFont([[self font] pointSize],YES) : [self font];
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:font,NSFontAttributeName,
        LMRawColor(ink),NSForegroundColorAttributeName,nil];
    NSString *s = LMFit([self title],MAX(0,NSWidth(box)-LMSpace1),attrs);
    NSSize size = [s sizeWithAttributes:attrs];
    [s drawAtPoint:NSMakePoint(tab ? NSMinX(box) : round(NSMidX(box)-size.width/2),
                               round(NSMidY(box)-size.height/2)) withAttributes:attrs];
}
@end

@implementation LMBarMark
- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)point { return nil; }
- (void)selectRect:(NSRect)rect color:(unsigned)color animated:(BOOL)animated {
    BOOL snap = !animated || NSIsEmptyRect(destination) || LMReducedMotion();
    destination = rect;
    ink = color;
    LMMarkEdges(&spring,NSMinX(rect),NSMaxX(rect),LMMotionNow(),snap);
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    if (LMMarkAdvance(&spring,LMMotionNow())) LMRequestFrame(self,&requested);
    [LMRawColor(ink) set];
    CGFloat start = round(spring.left.value);
    NSRectFill(NSMakeRect(start,NSMaxY(destination)-LMStrokeFocus,
                          MAX(0,round(spring.right.value)-start),LMStrokeFocus));
}
@end
