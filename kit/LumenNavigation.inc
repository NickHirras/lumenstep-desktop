// SPDX-License-Identifier: LGPL-2.1-or-later
// Imported once by the native theme. The backend owns the input sequence.
// Keep navigation local to the event window, including shell layer windows.
#import "LumenNavigation.h"
#import "LumenKit.h"
#import "LumenIcons.h"
#import "LumenMotion.h"

static BOOL LMIsNavigationOwner(id obj) {
    return [obj respondsToSelector:@selector(lumenNavigationTitle:at:)] &&
           [obj respondsToSelector:@selector(lumenNavigate:at:)];
}

static BOOL LMNavigationKeepsSwipe(NSView *view, NSPoint point) {
    if ([view isKindOfClass:[NSSlider class]] || [view isKindOfClass:[NSScroller class]] ||
        [view isKindOfClass:[NSStepper class]] || [view isKindOfClass:[NSPopUpButton class]] ||
        ([view isKindOfClass:[NSTextField class]] && [(NSTextField *)view isEditable]) ||
        ([view isKindOfClass:[NSText class]] && [(NSText *)view isEditable])) return YES;
    if ([view isKindOfClass:[NSScrollView class]]) {
        NSScrollView *scroll = (NSScrollView *)view;
        // Preview reserves the bar even at Fit. Only a document with real
        // horizontal travel owns the swipe, including at either end of a pan.
        if (NSWidth([[scroll documentView] frame]) > NSWidth([[scroll contentView] bounds]) + 1) return YES;
    }
    return [view respondsToSelector:@selector(lumenAllowsNavigationSwipeAt:)] &&
           ![view lumenAllowsNavigationSwipeAt:point];
}

static id LMNavigationOwner(NSWindow *window, NSPoint point, BOOL keyboard, BOOL swipe) {
    NSView *root = [window contentView];
    if (!root || [window attachedSheet] || LMWindowHasActiveSheet(window) ||
        ([NSApp modalWindow] && [NSApp modalWindow] != window)) return nil;
    NSResponder *focus = [window firstResponder];
    BOOL editing = [focus isKindOfClass:[NSText class]] && [(NSText *)focus isEditable];
    if (editing && (keyboard || ![focus respondsToSelector:@selector(lumenAllowsNavigationOutsideEditor)] ||
                    ![focus lumenAllowsNavigationOutsideEditor])) return nil;
    NSView *hit = root;
    if (keyboard) {
        if ([focus isKindOfClass:[NSView class]] && [(NSView *)focus isDescendantOf:root])
            hit = (NSView *)focus;
    } else {
        NSView *parent = [root superview];
        hit = [root hitTest:parent ? [parent convertPoint:point fromView:nil] : point];
        if (!hit || (editing && [hit isDescendantOf:(NSView *)focus])) return nil;
    }
    id owner = nil;
    for (NSView *view = hit; view; view = [view superview]) {
        if (swipe && LMNavigationKeepsSwipe(view,point)) return nil;
        if (!owner && LMIsNavigationOwner(view)) owner = view;
        if (view == root) break;
    }
    if (owner) return owner;
    if (LMIsNavigationOwner(window)) owner = window;
    else if (LMIsNavigationOwner([window delegate])) owner = [window delegate];
    else if (window == [NSApp mainWindow] && LMIsNavigationOwner([NSApp delegate])) owner = [NSApp delegate];
    if (swipe && [owner respondsToSelector:@selector(lumenAllowsNavigationSwipeAt:)] &&
        ![owner lumenAllowsNavigationSwipeAt:point]) return nil;
    return owner;
}

static BOOL LMRouteNavigation(NSWindow *window, NSInteger direction, NSPoint point, BOOL keyboard) {
    id owner = LMNavigationOwner(window, point, keyboard, NO);
    if (![[owner lumenNavigationTitle:direction at:point] length]) return NO;
    [owner lumenNavigate:direction at:point];
    return YES;
}

// A non-interactive child of the original surface. Removing the content
// automatically retires the cue. Never retain an owner through its own view.
@interface LMNavigationCue : NSView {
@public
    id owner, identity;
    NSRect area;
    NSPoint point;
    NSInteger direction;
    BOOL fromRight, armed;
    NSString *destination;
}
@end
@implementation LMNavigationCue
- (void)dealloc { [destination release]; [identity release]; [super dealloc]; }
- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)p { return nil; }
- (void)drawRect:(NSRect)dirty {
    LMPalette palette = LMPaletteCurrent();
    NSColor *ink = LMRawColor(armed ? palette.onAccent : palette.ink);
    NSRect r = NSInsetRect([self bounds], LMStrokeRule, LMStrokeRule);
    CGFloat radius = NSHeight(r) / 2;
    NSBezierPath *pill = [NSBezierPath bezierPathWithRoundedRect:r xRadius:radius yRadius:radius];
    [LMRawColor(armed ? palette.accentFill : palette.controlBg) setFill];
    [pill fill];
    [LMRawColor(armed ? palette.accentFill : palette.accentBorder) setStroke];
    [pill setLineWidth:LMStrokeRule]; [pill stroke];
    CGFloat x = fromRight ? NSMaxX(r)-LMSpace3-LMSizeIcon : NSMinX(r)+LMSpace3;
    LMDrawIcon(fromRight ? LMIconForward : LMIconBack,
        NSMakeRect(x, NSMidY(r)-LMSizeIcon/2, LMSizeIcon, LMSizeIcon),ink,NO);
    r = NSInsetRect(r, LMSpace3, 0);
    if (!fromRight) r.origin.x += LMSizeIcon + LMSpace2;
    r.size.width -= LMSizeIcon + LMSpace2;
    r.origin.y = round(NSMidY(r) - LMTypeLabelHeight / 2);
    LMDrawLabel(destination, r, LMFont(LMTypeLabelSize, YES), ink);
}
@end

static LMNavigationCue *LMCurrentNavigationCue(NSWindow *window) {
    for (NSView *v in [[[window contentView] subviews] reverseObjectEnumerator])
        if ([v isKindOfClass:[LMNavigationCue class]]) return (LMNavigationCue *)v;
    return nil;
}

static NSRect LMNavigationArea(NSWindow *window, id owner) {
    NSView *root = [window contentView];
    if (![owner respondsToSelector:@selector(lumenNavigationBounds)]) return [root bounds];
    return NSIntersectionRect([root bounds], [root convertRect:[owner lumenNavigationBounds] fromView:nil]);
}

@implementation NSWindow (LMNavigationInput)
- (NSInteger)lumenNavigationEdgeAt:(NSPoint)point {
    id owner = LMNavigationOwner(self, point, NO, YES);
    if (!owner) return 0;
    NSRect area = LMNavigationArea(self, owner);
    NSPoint p = [[self contentView] convertPoint:point fromView:nil];
    if (!NSPointInRect(p, area)) return 0;
    NSInteger edge = p.x <= NSMinX(area) + LMNavigationEdge ? -1 :
                     p.x >= NSMaxX(area) - LMNavigationEdge ? 1 : 0;
    NSInteger direction = LMViewIsRTL([self contentView]) ? -edge : edge;
    return edge && [[owner lumenNavigationTitle:direction at:point] length] ? edge : 0;
}

- (BOOL)lumenNavigationButton:(NSInteger)direction at:(NSPoint)point {
    return LMRouteNavigation(self,direction,point,NO);
}
- (BOOL)lumenBeginNavigation:(NSInteger)direction at:(NSPoint)point {
    NSView *root = [self contentView];
    if (LMCurrentNavigationCue(self)) return NO;
    id owner = LMNavigationOwner(self, point, NO, YES);
    if (!owner) return NO;
    BOOL fromRight = direction > 0;
    if (LMViewIsRTL(root)) direction = -direction;
    NSString *title = [owner lumenNavigationTitle:direction at:point];
    if (![title length]) return NO;
    LMNavigationCue *cue = [[LMNavigationCue alloc] initWithFrame:NSZeroRect];
    cue->owner = owner;
    cue->area = LMNavigationArea(self,owner);
    if ([owner respondsToSelector:@selector(lumenNavigationIdentity)])
        cue->identity = [[owner lumenNavigationIdentity] retain];
    cue->direction = direction;
    cue->fromRight = fromRight;
    cue->point = point;
    cue->destination = [title copy];
    [root addSubview:cue];
    [cue release];
    [self lumenUpdateNavigation:0];
    return YES;
}
- (BOOL)lumenBeginKeyboardDismissalFromRight:(BOOL)right {
    if (LMCurrentNavigationCue(self)) return NO;
    NSView *root = [self contentView];
    LMNavigationCue *cue = [[LMNavigationCue alloc] initWithFrame:NSZeroRect];
    cue->area = [root bounds];
    cue->fromRight = right;
    cue->destination = @"Hide Keyboard";
    [root addSubview:cue];
    [cue release];
    [self lumenUpdateNavigation:0];
    return YES;
}
- (void)lumenUpdateNavigation:(CGFloat)progress {
    LMNavigationCue *cue = LMCurrentNavigationCue(self);
    if (!cue) return;
    NSRect bounds = cue->area;
    CGFloat inset = LMSpace2;
    CGFloat text = ceil([cue->destination sizeWithAttributes:
        [NSDictionary dictionaryWithObject:LMFont(LMTypeLabelSize, YES) forKey:NSFontAttributeName]].width);
    CGFloat width = MIN(text + LMSizeIcon + LMSpace2 + 2*(LMSpace3+LMStrokeRule), LMNavigationCueMaxWidth);
    width = MIN(width, MAX(0, NSWidth(bounds)-2*inset));
    // Keep the full title stable on narrow panes. Each unit dragged moves
    // the cue one unit, until the commit point or the far margin.
    CGFloat travel = MAX(0, NSWidth(bounds) - width - 2 * inset);
    if (!LMReducedMotion()) inset += MIN(travel, LMNavigationDistance * MIN(1, MAX(0, progress)));
    CGFloat x = cue->fromRight ? NSMaxX(bounds)-width-inset : NSMinX(bounds)+inset;
    NSRect previous = [cue frame];
    [cue setFrame:NSMakeRect(round(x), round(NSMidY(bounds)-LMSizeControl/2), width, LMSizeControl)];
    // Moving a transparent view does not repaint the paper it uncovered.
    if (!NSIsEmptyRect(previous) && !NSEqualRects(previous,[cue frame]))
        [[cue superview] setNeedsDisplayInRect:previous];
    cue->armed = progress >= 1;
    [cue setNeedsDisplay:YES];
}
- (void)lumenEndNavigation:(BOOL)commit {
    LMNavigationCue *cue = [LMCurrentNavigationCue(self) retain];
    if (!cue) return;
    [[cue superview] setNeedsDisplayInRect:[cue frame]];
    [cue removeFromSuperview];
    if (commit && cue->armed && cue->owner) {
        id owner = LMNavigationOwner(self, cue->point, NO, YES);
        if (owner == cue->owner && NSEqualRects(cue->area, LMNavigationArea(self, owner)) &&
            (!cue->identity || [cue->identity isEqual:[owner lumenNavigationIdentity]]) &&
            [cue->destination isEqual:[owner lumenNavigationTitle:cue->direction at:cue->point]])
            [owner lumenNavigate:cue->direction at:cue->point];
    }
    [cue release];
}
@end
