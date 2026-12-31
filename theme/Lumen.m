// SPDX-License-Identifier: LGPL-2.1-or-later
#define _GNU_SOURCE
#import <AppKit/AppKit.h>
#import <AppKit/NSSwitch.h>
#import <GNUstepGUI/GSTheme.h>
#import <GNUstepGUI/GSFontInfo.h>
#import <GNUstepGUI/GSTrackingRect.h>
#include <ctype.h>
#include <dirent.h>
#include <dlfcn.h>
#include <errno.h>
#include <execinfo.h>
#include <limits.h>
#include <spawn.h>
#include <sys/inotify.h>
#include <sys/wait.h>
#include <signal.h>
#import "../kit/LumenShortcut.h"
#import "../kit/LumenMotion.h"
#import "../kit/LumenScroll.h"
#import "../kit/LumenKit.h"
#import "../kit/LumenIcons.h"
#import "../kit/LumenFormats.h"
#import "../kit/LumenAccessibleCollection.h"
#import "../kit/LumenTypeToFind.h"
#import "../kit/LumenStall.h"
#import "../kit/LumenPhoto.h"
// The Open and Save panel asks the disk through the kit's broker. An app may
// compile the broker too, and this bundle is loaded into every app, so the
// theme's copy goes by names of its own.
#define LMDisk LMThemeDisk
#define LMDiskAsk LMThemeDiskAsk
#define LMDiskPlace LMThemeDiskPlace
#define LMDiskDidAnswerNotification LMThemeDiskDidAnswerNotification
#define LMDiskGrace LMThemeDiskGrace
#define LMDiskReuse LMThemeDiskReuse
#define LMDiskSilence LMThemeDiskSilence
#import "../kit/LumenDisk.inc"
#import "../kit/LumenWaiting.h"

#define R NSMakeRect

static NSColor *rgb(unsigned int n) {
    return LMRawColor(n);
}

static void pill(NSRect r, CGFloat radius, unsigned int fill, unsigned int edge, BOOL hasEdge) {
    if (NSIsEmptyRect(r)) return;
    radius = MIN(radius, MIN(NSWidth(r), NSHeight(r)) / 2.0);
    if (hasEdge) {
        [rgb(edge) set];
        [[NSBezierPath bezierPathWithRoundedRect:r xRadius:radius yRadius:radius] fill];
        r = NSInsetRect(r, LMStrokeRule, LMStrokeRule);
        if (NSIsEmptyRect(r)) return;
        radius = MAX(0, radius - LMStrokeRule);
    }
    [rgb(fill) set];
    [[NSBezierPath bezierPathWithRoundedRect:r xRadius:radius yRadius:radius] fill];
}

static void pillOpt(NSRect r, CGFloat radius, unsigned int fill, unsigned int edge) {
    pill(r, radius, fill, edge, edge != 0);
}

static BOOL lmHasVisibleOverlappingLaterSibling(NSView *node, NSRect rectInNode) {
    NSView *parent = [node superview];
    if (!parent) return NO;
    NSArray *subs = [parent subviews];
    NSUInteger count = [subs count];
    if (count < 2) return NO;
    NSUInteger idx = [subs indexOfObjectIdenticalTo:node];
    if (idx == NSNotFound || idx + 1 >= count) return NO;
    NSRect rectInParent = [node convertRect:rectInNode toView:parent];
    if (NSIsEmptyRect(rectInParent)) return NO;
    for (NSUInteger i = idx + 1; i < count; i++) {
        NSView *sib = [subs objectAtIndex:i];
        if (![sib isHidden] && NSIntersectsRect(rectInParent, [sib frame]))
            return YES;
    }
    return NO;
}

static BOOL lmViewOccludedInRect(NSView *view, NSRect rectInView) {
    if (!view || ![view window] || [view isHidden]) return NO;
    NSRect curRect = NSIntersectionRect(rectInView, [view visibleRect]);
    if (NSIsEmptyRect(curRect)) return NO;
    NSView *cur = view;
    while (cur) {
        NSView *parent = [cur superview];
        if (!parent) break;
        if (lmHasVisibleOverlappingLaterSibling(cur, curRect)) return YES;
        curRect = NSIntersectionRect([cur convertRect:curRect toView:parent], [parent bounds]);
        if (NSIsEmptyRect(curRect)) break;
        cur = parent;
    }
    return NO;
}

static BOOL lmViewUnoccludedAtWindowPoint(NSView *view, NSPoint winPt) {
    NSWindow *w = [view window];
    NSView *content = [w contentView];
    if (!content) return YES;
    NSView *frameView = [content superview] ?: content;
    NSPoint cpt = frameView ? [frameView convertPoint:winPt fromView:nil] : winPt;
    NSView *hit = [content hitTest:cpt];
    return hit != nil && (hit == view || [hit isDescendantOf:view]);
}

static BOOL lmViewContainsPtr(NSView *root, uintptr_t target) {
    if (!target || !root) return NO;
    if ((uintptr_t)root == target) return YES;
    for (NSView *sub in [root subviews]) {
        if (lmViewContainsPtr(sub, target)) return YES;
    }
    return NO;
}

#define LM_MAX_TRACK_WINS 64
typedef struct {
    NSInteger winNum;
    BOOL hasLast;
    NSPoint lastPt;
    uintptr_t lastHitPtr; // Identity only; validated with lmViewContainsPtr before casting.
} LMWinTrackState;

static LMWinTrackState lmTrackStates[LM_MAX_TRACK_WINS];

static LMWinTrackState *lmTrackStateForWindow(NSInteger winNum, BOOL create) {
    if (!winNum) return NULL;
    for (int i = 0; i < LM_MAX_TRACK_WINS; i++) {
        if (lmTrackStates[i].winNum == winNum) return &lmTrackStates[i];
    }
    if (!create) return NULL;
    for (int i = 0; i < LM_MAX_TRACK_WINS; i++) {
        if (lmTrackStates[i].winNum == 0) {
            lmTrackStates[i] = (LMWinTrackState){ .winNum = winNum };
            return &lmTrackStates[i];
        }
    }
    for (int i = 0; i < LM_MAX_TRACK_WINS; i++) {
        if (![NSApp windowWithWindowNumber:lmTrackStates[i].winNum]) {
            lmTrackStates[i] = (LMWinTrackState){ .winNum = winNum };
            return &lmTrackStates[i];
        }
    }
    lmTrackStates[0] = (LMWinTrackState){ .winNum = winNum };
    return &lmTrackStates[0];
}

static void lmClearTrackStateForWindow(NSInteger winNum) {
    if (!winNum) return;
    for (int i = 0; i < LM_MAX_TRACK_WINS; i++) {
        if (lmTrackStates[i].winNum == winNum) {
            lmTrackStates[i] = (LMWinTrackState){ 0 };
        }
    }
}

@interface LMTrackEntry : NSObject {
@public
    NSView *view;
    GSTrackingRect *rect;
    BOOL isCursor;
    BOOL sendEnter;
    BOOL sendExit;
}
@end
@interface NSTextView (LumenCaret)
- (void)_blink:(NSTimer *)timer;
- (void)_stopInsertionTimer;
@end
@implementation LMTrackEntry
- (void)dealloc {
    [view release];
    [rect release];
    [super dealloc];
}
@end

@interface NSView (LMTrackingOcclusion)
- (BOOL)lmContainsTrackingRect:(GSTrackingRect *)target cursor:(BOOL)isCursor;
- (void)lmCollectTrackingOcclusionForHit:(NSView *)hit
                                 lastHit:(NSView *)lastHit
                                   newPt:(NSPoint)newPt
                                  lastPt:(NSPoint)lastPt
                                 hasLast:(BOOL)hasLast
                               isWinExit:(BOOL)isWinExit
                                 disable:(BOOL)disable
                                 entries:(NSMutableArray *)entries;
@end

@implementation NSView (LMTrackingOcclusion)
- (BOOL)lmContainsTrackingRect:(GSTrackingRect *)target cursor:(BOOL)isCursor {
    NSArray *arr = isCursor ? _cursor_rects : _tracking_rects;
    return [arr indexOfObjectIdenticalTo:target] != NSNotFound;
}
- (void)lmCollectTrackingOcclusionForHit:(NSView *)hit
                                 lastHit:(NSView *)lastHit
                                   newPt:(NSPoint)newPt
                                  lastPt:(NSPoint)lastPt
                                 hasLast:(BOOL)hasLast
                               isWinExit:(BOOL)isWinExit
                                 disable:(BOOL)disable
                                 entries:(NSMutableArray *)entries {
    if ([self isHidden]) return;
    if ([_tracking_rects count] || [_cursor_rects count]) {
        BOOL unoccNow = (!isWinExit && hit != nil && (hit == self || [hit isDescendantOf:self]));
        BOOL unoccLast = (hasLast && lastHit != nil && (lastHit == self || [lastHit isDescendantOf:self]));
        NSPoint ptNow = [self convertPoint:newPt fromView:nil];
        NSPoint ptLast = hasLast ? [self convertPoint:lastPt fromView:nil] : NSZeroPoint;
        NSRect vis = [self visibleRect];
        for (int pass = 0; pass < 2; pass++) {
            BOOL isCursor = (pass == 1);
            NSArray *arr = isCursor ? _cursor_rects : _tracking_rects;
            for (GSTrackingRect *rect in arr) {
                if (!rect->flags.isValid || NSIsEmptyRect(rect->rectangle)) continue;
                NSRect eff = NSIntersectionRect(rect->rectangle, vis);
                BOOL inNow = (!isWinExit && !NSIsEmptyRect(eff) && NSPointInRect(ptNow, eff));
                BOOL inLast = (hasLast && !NSIsEmptyRect(eff) && NSPointInRect(ptLast, eff));
                BOOL shouldDisable = NO, sendEnter = NO, sendExit = NO;
                if (inNow && !unoccNow) {
                    if (inLast && unoccLast) sendExit = YES;
                    shouldDisable = disable;
                } else if (!inNow && inLast && !unoccLast) {
                    shouldDisable = disable;
                } else if (disable && inNow && unoccNow && inLast && !unoccLast) {
                    sendEnter = YES;
                    shouldDisable = YES;
                }
                if (!shouldDisable && !sendEnter && !sendExit) continue;
                LMTrackEntry *entry = [[LMTrackEntry alloc] init];
                entry->view = [self retain];
                entry->rect = [rect retain];
                entry->isCursor = isCursor;
                entry->sendEnter = sendEnter;
                entry->sendExit = sendExit;
                [entries addObject:entry];
                [entry release];
            }
        }
    }
    NSArray *subs = [self subviews];
    for (NSUInteger i = 0; i < [subs count]; i++) {
        [[subs objectAtIndex:i] lmCollectTrackingOcclusionForHit:hit
                                                         lastHit:lastHit
                                                           newPt:newPt
                                                          lastPt:lastPt
                                                         hasLast:hasLast
                                                       isWinExit:isWinExit
                                                         disable:disable
                                                         entries:entries];
    }
}
@end

static void lmDispatchTrackingEntries(NSWindow *window, NSMutableArray *entries,
                                      NSPoint pt, NSUInteger mods,
                                      NSTimeInterval ts, NSGraphicsContext *ctx) {
    for (LMTrackEntry *entry in entries) {
        if (!entry->sendEnter && !entry->sendExit) continue;
        if (![entry->view window] || [entry->view window] != window) continue;
        if (![entry->view lmContainsTrackingRect:entry->rect cursor:entry->isCursor]) continue;
        GSTrackingRect *rect = entry->rect;
        if (entry->sendExit) {
            rect->flags.inside = 0;
            if (rect->owner && [rect->owner respondsToSelector:@selector(mouseExited:)]) {
                NSEvent *exitEv = [NSEvent enterExitEventWithType:NSMouseExited
                    location:pt modifierFlags:mods timestamp:ts
                    windowNumber:[window windowNumber] context:ctx
                    eventNumber:0 trackingNumber:rect->tag userData:rect->user_data];
                [rect->owner mouseExited:exitEv];
            }
        } else if (entry->sendEnter) {
            rect->flags.inside = 1;
            if (rect->owner && [rect->owner respondsToSelector:@selector(mouseEntered:)]) {
                NSEvent *enterEv = [NSEvent enterExitEventWithType:NSMouseEntered
                    location:pt modifierFlags:mods timestamp:ts
                    windowNumber:[window windowNumber] context:ctx
                    eventNumber:0 trackingNumber:rect->tag userData:rect->user_data];
                [rect->owner mouseEntered:enterEv];
            }
        }
    }
}

// GNUstep sends tracking events synchronously, even when mouse-moved events
// are disabled. Keep the rectangle on the view so it dies with the control.
// A class owner outlives theme switches and never retains a view or its cell.
// The view already owns a tracking rectangle. Keep the visual state there
// so replacing a cell or destroying a window can never leave a stale map key.
@interface LMControlRect : GSTrackingRect {
@public
    LMControlMotion motion;
}
@end
@implementation LMControlRect @end
@interface LMControlTracking : NSObject
@end
@interface NSView (LMControlTracking)
- (BOOL)lmPointerInside;
- (LMControlMotion *)lmMotion;
- (void)lmPointerChanged:(BOOL)inside;
@end
@implementation LMControlTracking
+ (void)mouseEntered:(NSEvent *)event { [(NSView *)[event userData] lmPointerChanged:YES]; }
+ (void)mouseExited:(NSEvent *)event { [(NSView *)[event userData] lmPointerChanged:NO]; }
@end
@implementation NSView (LMControlTracking)
- (LMControlMotion *)lmMotion {
    for (LMControlRect *rect in _tracking_rects)
        if ([rect isKindOfClass:[LMControlRect class]]) return &rect->motion;
    return NULL;
}
- (void)lmPointerChanged:(BOOL)inside {
    for (GSTrackingRect *rect in _tracking_rects) {
        if ([rect owner] != [LMControlTracking class]) continue;
        [rect reset:[self bounds] inside:inside];
        [self setNeedsDisplay:YES];
        return;
    }
}
- (BOOL)lmPointerInside {
    if (![self window] || ![[NSGraphicsContext currentContext] isDrawingToScreen]) return NO;
    for (GSTrackingRect *rect in _tracking_rects) {
        if ([rect owner] != [LMControlTracking class]) continue;
        // Cell tracking can consume the drag that left this rectangle.
        // Recheck a hot view on redraw so a canceled press never sticks.
        if ([rect inside] || !NSEqualRects([rect rectangle], [self bounds])) {
            NSPoint winPt = [[self window] mouseLocationOutsideOfEventStream];
            NSPoint point = [self convertPoint:winPt fromView:nil];
            BOOL inside = lmViewUnoccludedAtWindowPoint(self, winPt) &&
                          [self mouse:point inRect:[self visibleRect]];
            [rect reset:[self bounds] inside:inside];
        }
        return [rect inside];
    }
    NSPoint winPt = [[self window] mouseLocationOutsideOfEventStream];
    NSPoint point = [self convertPoint:winPt fromView:nil];
    BOOL inside = lmViewUnoccludedAtWindowPoint(self, winPt) &&
                  [self mouse:point inRect:[self visibleRect]];
    NSTrackingRectTag number = [self addTrackingRect:[self bounds] owner:[LMControlTracking class]
                                            userData:self assumeInside:inside];
    // Keep AppKit's allocated tag and owner. GNUstep stores these in the
    // protected tracking array, which also owns removal and invalidation.
    for (NSUInteger i = 0; i < [_tracking_rects count]; i++) {
        GSTrackingRect *rect = [_tracking_rects objectAtIndex:i];
        if ([rect tag] != number || [rect owner] != [LMControlTracking class]) continue;
        LMControlRect *motion = [[LMControlRect alloc] initWithRect:[self bounds] tag:number
            owner:[rect owner] userData:self inside:inside];
        [_tracking_rects replaceObjectAtIndex:i withObject:motion];
        [motion release];
        break;
    }
    return inside;
}
@end

// Keep per-view subpixel remainders and momentum tokens inside NSView's own
// tracking-rect array so detaching or destroying a view cleans up automatically
// without storing raw NSView or NSWindow pointers globally.
@interface LMScrollStateRect : GSTrackingRect {
@public
    uint64_t scrollToken;
    NSPoint remainder, lastOrigin;
}
@end
@implementation LMScrollStateRect @end
@interface LMScrollPassiveTracking : NSObject
@end
@implementation LMScrollPassiveTracking
+ (void)mouseEntered:(NSEvent *)event { (void)event; }
+ (void)mouseExited:(NSEvent *)event { (void)event; }
@end
@interface NSView (LMScrollTracking)
- (LMScrollStateRect *)lmScrollStateCreating:(BOOL)create;
@end
@implementation NSView (LMScrollTracking)
- (LMScrollStateRect *)lmScrollStateCreating:(BOOL)create {
    for (LMScrollStateRect *rect in _tracking_rects)
        if ([rect isKindOfClass:[LMScrollStateRect class]]) return rect;
    if (!create || ![self window]) return nil;
    NSTrackingRectTag tag = [self addTrackingRect:NSZeroRect owner:[LMScrollPassiveTracking class]
                                         userData:nil assumeInside:NO];
    for (NSUInteger i = 0; i < [_tracking_rects count]; i++) {
        GSTrackingRect *rect = [_tracking_rects objectAtIndex:i];
        if ([rect tag] != tag || [rect owner] != [LMScrollPassiveTracking class]) continue;
        LMScrollStateRect *state = [[LMScrollStateRect alloc] initWithRect:NSZeroRect tag:tag
            owner:[rect owner] userData:nil inside:NO];
        [_tracking_rects replaceObjectAtIndex:i withObject:state];
        [state release];
        return state;
    }
    return nil;
}
@end

static NSInteger lmScrollWindowNumber;
static uint64_t lmScrollTargetToken, lmNextScrollToken;
static NSPoint lmScrollLocation;

static void lmClearScrollTarget(void) {
    lmScrollWindowNumber = 0;
    lmScrollTargetToken = 0;
}

#import "../kit/LumenNavigation.inc"

static NSView *lmResolveScrollTarget(NSWindow *window) {
    if (!window || LMReducedMotion() || !lmScrollTargetToken ||
        [window windowNumber] != lmScrollWindowNumber ||
        [window attachedSheet] || [window level] >= NSPopUpMenuWindowLevel)
        return nil;
    NSView *root = [window contentView];
    if (!root) return nil;
    NSView *frameView = [root superview];
    NSPoint pt = frameView ? [frameView convertPoint:lmScrollLocation fromView:nil] : lmScrollLocation;
    NSView *hit = [root hitTest:pt];
    for (NSView *v = hit; v; v = [v superview]) {
        if (([v respondsToSelector:@selector(lumenBlocksScrollMomentum)] && [v lumenBlocksScrollMomentum]) ||
            [v isKindOfClass:[NSSlider class]] || [v isKindOfClass:[NSStepper class]] ||
            [v isKindOfClass:[NSPopUpButton class]] || [v isKindOfClass:[NSComboBox class]])
            return nil;
        LMScrollStateRect *st = [v lmScrollStateCreating:NO];
        if (![v isKindOfClass:[NSScrollView class]] && st && st->scrollToken == lmScrollTargetToken) {
            if ([v isHiddenOrHasHiddenAncestor]) return nil;
            return (![v respondsToSelector:@selector(lumenCanScrollMomentumAtPoint:)] ||
                    [v lumenCanScrollMomentumAtPoint:lmScrollLocation]) ? v : nil;
        }
        if ([v isKindOfClass:[NSClipView class]]) {
            NSView *parent = [v superview];
            LMScrollStateRect *pst = [parent isKindOfClass:[NSScrollView class]]
                ? [parent lmScrollStateCreating:NO] : nil;
            return (pst && pst->scrollToken == lmScrollTargetToken && ![parent isHiddenOrHasHiddenAncestor])
                ? parent : nil;
        }
        if ([v isKindOfClass:[NSScrollView class]])
            return nil;
    }
    return nil;
}

@implementation NSWindow (LumenScrollDestination)
- (void)lumenTrackScrollView:(NSView *)view at:(NSPoint)point {
    if (!view || [view window] != self || [self level] >= NSPopUpMenuWindowLevel) return;
    LMScrollStateRect *st = [view lmScrollStateCreating:YES];
    if (!st) return;
    if (!st->scrollToken) st->scrollToken = ++lmNextScrollToken;
    lmScrollWindowNumber = [self windowNumber];
    lmScrollTargetToken = st->scrollToken;
    lmScrollLocation = point;
}
- (void)lumenTrackScroll:(NSScrollView *)pane at:(NSPoint)point {
    [self lumenTrackScrollView:pane at:point];
}
- (void)lumenForgetScroll:(NSView *)pane {
    LMScrollStateRect *st = [pane lmScrollStateCreating:NO];
    if (st && st->scrollToken && st->scrollToken == lmScrollTargetToken) lmClearScrollTarget();
    if (st) { st->scrollToken = 0; st->remainder = NSZeroPoint; }
}
- (BOOL)lumenCanContinueScrollAt:(NSPoint)point {
    return LMValidateScrollMomentumTarget(self, lmResolveScrollTarget(self), point);
}
- (BOOL)lumenAcceptsScrollMomentum {
    return lmResolveScrollTarget(self) != nil;
}
- (void)lumenRefreshOccludedTracking {
    NSInteger winNum = [self windowNumber];
    LMWinTrackState *st = lmTrackStateForWindow(winNum, NO);
    if (!st || !st->hasLast) return;
    NSView *content = [self contentView];
    if (!content) return;
    NSPoint pt = st->lastPt;
    NSView *frameView = [content superview] ?: content;
    NSPoint cpt = frameView ? [frameView convertPoint:pt fromView:nil] : pt;
    NSView *hit = [content hitTest:cpt];
    NSView *lastHit = lmViewContainsPtr(content, st->lastHitPtr) ? (NSView *)st->lastHitPtr : nil;
    NSMutableArray *entries = [NSMutableArray array];
    [content lmCollectTrackingOcclusionForHit:hit
                                      lastHit:lastHit
                                        newPt:pt
                                       lastPt:st->lastPt
                                      hasLast:YES
                                    isWinExit:NO
                                      disable:NO
                                      entries:entries];
    if ([entries count]) {
        lmDispatchTrackingEntries(self, entries, pt, 0, [[NSProcessInfo processInfo] systemUptime],
                                  [NSGraphicsContext currentContext]);
    }
    st->lastPt = pt;
    st->lastHitPtr = (uintptr_t)hit;
}
@end

// The kit's loader, where an app has one: see kit/LumenLoad.h.
@interface NSObject (LMLoadStops)
+ (BOOL)stopIn:(NSWindow *)window;
@end

@interface NSObject (LMExpressiveFieldGeometry)
- (BOOL)lmIsSearchField;
- (void)lmFieldCornerRadiiTopLeft:(CGFloat *)tl topRight:(CGFloat *)tr bottomRight:(CGFloat *)br bottomLeft:(CGFloat *)bl;
@end

static void pillAsym(NSRect r, CGFloat tl, CGFloat tr, CGFloat br, CGFloat bl,
                     unsigned int fill, unsigned int edge, BOOL hasEdge) {
    if (NSIsEmptyRect(r)) return;
    if (fabs(tl - tr) < 0.01 && fabs(tl - br) < 0.01 && fabs(tl - bl) < 0.01) {
        pill(r, tl, fill, edge, hasEdge);
        return;
    }
    if (hasEdge) {
        [rgb(edge) set];
        [LMAsymmetricRoundedRect(r, tl, tr, br, bl) fill];
        r = NSInsetRect(r, LMStrokeRule, LMStrokeRule);
        if (NSIsEmptyRect(r)) return;
        tl = MAX(0, tl - LMStrokeRule);
        tr = MAX(0, tr - LMStrokeRule);
        br = MAX(0, br - LMStrokeRule);
        bl = MAX(0, bl - LMStrokeRule);
    }
    [rgb(fill) set];
    [LMAsymmetricRoundedRect(r, tl, tr, br, bl) fill];
}

static void ringAsym(NSRect r, CGFloat tl, CGFloat tr, CGFloat br, CGFloat bl, unsigned color) {
    CGFloat half = LMStrokeFocus / 2.0;
    r = NSInsetRect(r, half, half);
    if (NSIsEmptyRect(r)) return;
    NSBezierPath *path = (fabs(tl - tr) < 0.01 && fabs(tl - br) < 0.01 && fabs(tl - bl) < 0.01)
        ? [NSBezierPath bezierPathWithRoundedRect:r xRadius:MAX(0, tl - half) yRadius:MAX(0, tl - half)]
        : LMAsymmetricRoundedRect(r, MAX(0, tl - half), MAX(0, tr - half), MAX(0, br - half), MAX(0, bl - half));
    [path setLineWidth:LMStrokeFocus];
    [rgb(color) setStroke];
    [path stroke];
}

static void ring(NSRect r, CGFloat radius, unsigned color) {
    ringAsym(r, radius, radius, radius, radius, color);
}

static void selection(NSRect r, NSView *view, unsigned base, const LMPalette *p) {
    BOOL active = [[view window] isKeyWindow];
    unsigned fill = LMSelectionOnSurface(p, base, active);
    pillOpt(r, LMRadiusSelection, fill, 0);
    if (active) {
        BOOL rtl = [view userInterfaceLayoutDirection] == NSUserInterfaceLayoutDirectionRightToLeft;
        CGFloat x = rtl ? NSMaxX(r)-LMStrokeFocus : NSMinX(r);
        NSRect mark = R(x, NSMinY(r)+LMSpace1, LMStrokeFocus, NSHeight(r)-2*LMSpace1);
        pillOpt(mark, LMStrokeFocus/2, LMEnsureContrast(p->accentText, fill, p->dark, 4.5), 0);
    }
}

static void choiceMark(NSRect r, BOOL radio, NSInteger state, BOOL enabled, CGFloat wash, BOOL flipped) {
    if (NSIsEmptyRect(r)) return;
    LMPalette p = LMPaletteCurrent();
    BOOL on = state != NSOffState;
    CGFloat side = MIN(NSWidth(r), NSHeight(r));
    CGFloat radius = radio ? side / 2.0 : (CGFloat)LMRadiusCheckbox;
    unsigned fill = on ? LMMixHex(p.accentFill, 0, wash) : LMMixHex(p.fieldBg, p.ink, wash);
    if (!enabled) fill = on ? LMMixHex(p.controlBg, p.ink, LMOpacityDisabledInk) : p.disabledButtonBg;
    unsigned edge = enabled ? (on ? p.accentFill : p.fieldBorder) : LMMixHex(p.disabledButtonBorder, p.border, 0.65);
    pill(r, radius, fill, edge, !on || LMContrastRatio(fill, p.controlBg) < 3);
    if (!on) return;
    unsigned foreground = enabled ? p.onAccent : p.controlBg;
    if (radio) {
        pillOpt(NSInsetRect(r, side*.29, side*.29), radius, foreground, 0);
        return;
    }
    NSBezierPath *path = LMCheckPath(r, flipped);
    if (state == NSMixedState) {
        [path removeAllPoints];
        [path moveToPoint:NSMakePoint(NSMidX(r)-side*.25, NSMidY(r))];
        [path lineToPoint:NSMakePoint(NSMidX(r)+side*.25, NSMidY(r))];
    }
    [path setLineWidth:LMStrokeFocus];
    [rgb(foreground) setStroke];
    [path stroke];
}

static NSImage *branchGlyph(BOOL selected, const LMPalette *p) {
    NSImage *image = [[[NSImage alloc] initWithSize:NSMakeSize(10, 12)] autorelease];
    [image lockFocus];
    [rgb(selected ? p->onAccent : p->mutedStrong) set];
    NSBezierPath *chevron = [NSBezierPath bezierPath];
    [chevron setLineWidth:1.6];
    [chevron moveToPoint:NSMakePoint(3, 9)];
    [chevron lineToPoint:NSMakePoint(7, 6)];
    [chevron lineToPoint:NSMakePoint(3, 3)];
    [chevron stroke];
    [image unlockFocus];
    return image;
}

// Dynamically draws checkboxes, radios and popup chevrons using the live palette.
// Uses the Class object as NSCustomImageRep's delegate so copied/transferred reps
// never hold a dangling instance pointer.
@interface LumenThemeImage : NSImage
+ (void)refreshNamedGlyphs;
+ (void)drawGlyphCheck:(id)rep;
+ (void)drawGlyphChecked:(id)rep;
+ (void)drawGlyphRadio:(id)rep;
+ (void)drawGlyphSelected:(id)rep;
+ (void)drawGlyphNibble:(id)rep;
+ (void)drawGlyphSearch:(id)rep;
@end

// GNUstep reads past the end of some damaged GIF files, and of a TIFF made for
// more than 4 GB, and the app crashes. Every app shows pictures from outside: a
// cover, a favicon, an avatar. So each of them looks at the header first.
@implementation NSBitmapImageRep (LMSoundPictures)
static id (*lmPicturesIn)(id, SEL, NSData *);
static id (*lmFirstPictureIn)(id, SEL, NSData *);
static BOOL lmPictureCrashes(NSData *data) {
    const char *p = [data bytes];
    size_t length = [data length];
    if (length < 4 || (memcmp(p, "GIF", 3) && memcmp(p, "II", 2) && memcmp(p, "MM", 2))) return NO;
    return LMPhotoLook(data).broken;
}
+ (NSArray *)lmSoundRepsWithData:(NSData *)data {
    return lmPictureCrashes(data) ? [NSArray array] : lmPicturesIn(self, @selector(imageRepsWithData:), data);
}
- (id)lmSoundInitWithData:(NSData *)data {
    if (!lmPictureCrashes(data)) return lmFirstPictureIn(self, @selector(initWithData:), data);
    [self release];
    return nil;
}
+ (void)load {
    Method theirs = class_getClassMethod(self, @selector(imageRepsWithData:));
    lmPicturesIn = (id (*)(id, SEL, NSData *))method_setImplementation(theirs,
        method_getImplementation(class_getClassMethod(self, @selector(lmSoundRepsWithData:))));
    theirs = class_getInstanceMethod(self, @selector(initWithData:));
    lmFirstPictureIn = (id (*)(id, SEL, NSData *))method_setImplementation(theirs,
        method_getImplementation(class_getInstanceMethod(self, @selector(lmSoundInitWithData:))));
}
@end

// The first time an image is asked for by name, GNUstep looks for its file in every folder of every bundle and
// leaves thousands of strings to the pool of whoever asked. While an app starts that is one pool for all of them,
// and the room it grew to is never given back. So each search has a pool of its own.
@implementation NSImage (LMSearchPool)
static NSImage *(*lmImageNamed)(id, SEL, NSString *);
+ (NSImage *)lmImageNamed:(NSString *)name {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSImage *image = [lmImageNamed(self, @selector(imageNamed:), name) retain];
    [pool drain];
    return [image autorelease];
}
+ (void)load {
    Method theirs = class_getClassMethod(self, @selector(imageNamed:));
    lmImageNamed = (NSImage *(*)(id, SEL, NSString *))method_setImplementation(theirs,
        method_getImplementation(class_getClassMethod(self, @selector(lmImageNamed:))));
}
@end

// GNUstep forgets Shift when it looks a shortcut up, so Ctrl+Shift+P could run
// what Ctrl+P does. A letter counts with Shift or without it, whatever Caps Lock
// says. On another key Shift may only be how its character is typed, as with +,
// so there a command that names Shift comes first and any other will do.
@interface NSMenu (LMPrivateMenu)
- (void)_autoenableItem:(NSMenuItem *)item;
- (BOOL)_isVisible;
@end

static NSMenuItem *lmShortcut(NSMenu *menu, NSString *key, NSUInteger modifiers, BOOL strict) {
    const NSUInteger chords = NSCommandKeyMask | NSAlternateKeyMask | NSControlKeyMask;
    // Menus that are not on screen are not kept up to date.
    if (strict && ![menu _isVisible] && [menu delegate]) [menu update];
    for (NSMenuItem *item in [menu itemArray]) {
        if ([item hasSubmenu]) {
            // The application asks the Services menu itself, after this one.
            if ([item submenu] == [NSApp servicesMenu]) continue;
            NSMenuItem *inside = lmShortcut([item submenu], key, modifiers, strict);
            if (inside) return inside;
            continue;
        }
        NSString *its = [item keyEquivalent];
        if (![its length] || [its caseInsensitiveCompare:key] != NSOrderedSame) continue;
        NSUInteger mask = [item keyEquivalentModifierMask];
        if ((mask & chords) != (modifiers & chords)) continue;
        BOOL shift = (mask & NSShiftKeyMask) != 0 || ![its isEqual:[its lowercaseString]];
        if (!strict || shift == ((modifiers & NSShiftKeyMask) != 0)) return item;
    }
    return nil;
}

@implementation NSMenu (LMShortcuts)
- (BOOL)lmPerformKeyEquivalent:(NSEvent *)event {
    NSString *key = [event charactersIgnoringModifiers];
    if (([event type] != NSKeyDown && [event type] != NSKeyUp) || ![key length]) return NO;
    unichar first = [key characterAtIndex:0];
    NSUInteger modifiers = [event modifierFlags];
    NSMenuItem *item = lmShortcut(self, key, modifiers, YES);
    BOOL typed = !(modifiers & NSFunctionKeyMask) && ![[NSCharacterSet letterCharacterSet] characterIsMember:first] &&
        ![[NSCharacterSet controlCharacterSet] characterIsMember:first];
    if (!item && typed) item = lmShortcut(self, key, modifiers, NO);
    if (!item) return NO;
    NSMenu *menu = [item menu];
    if (![menu _isVisible] && ![menu delegate]) [menu _autoenableItem:item];
    if ([item isEnabled])
        [[menu menuRepresentation] performActionWithHighlightingForItemAtIndex:[menu indexOfItem:item]];
    return YES;
}
+ (void)load {
    method_setImplementation(class_getInstanceMethod(self, @selector(performKeyEquivalent:)),
        method_getImplementation(class_getInstanceMethod(self, @selector(lmPerformKeyEquivalent:))));
}
@end

@implementation LumenThemeImage
static SEL selectorForThemeGlyph(NSString *path) {
    NSString *name = [[path lastPathComponent] stringByDeletingPathExtension];
    if ([name isEqual:@"Check"]) return @selector(drawGlyphCheck:);
    if ([name isEqual:@"Checked"]) return @selector(drawGlyphChecked:);
    if ([name isEqual:@"Radio"]) return @selector(drawGlyphRadio:);
    if ([name isEqual:@"Selected"]) return @selector(drawGlyphSelected:);
    if ([name isEqual:@"common_Nibble"]) return @selector(drawGlyphNibble:);
    if ([name isEqual:@"GSSearch"]) return @selector(drawGlyphSearch:);
    return NULL;
}

static void installDynamicGlyph(NSImage *image, SEL sel) {
    NSArray *existing = [NSArray arrayWithArray:[image representations]];
    for (NSImageRep *rep in existing) [image removeRepresentation:rep];
    [image setCacheMode:NSImageCacheNever];
    // NSSearchFieldCell gives its icon a 16-point column and never scales it.
    CGFloat side = sel_isEqual(sel, @selector(drawGlyphSearch:)) ? 16 :
        sel_isEqual(sel, @selector(drawGlyphNibble:)) ? 18 : LMSizeChoiceMark;
    [image setSize:NSMakeSize(side, side)];
    NSCustomImageRep *rep = [[[NSCustomImageRep alloc]
        initWithDrawSelector:sel delegate:[LumenThemeImage class]] autorelease];
    [rep setSize:NSMakeSize(side, side)];
    [image addRepresentation:rep];
}

// Images of GNUstep's own that every app with a menu or a scroll bar asks for as it starts. To find one, it tries
// every kind of file in every folder of every bundle, for up to 25 milliseconds and tens of thousands of strings.
// So say where the files are.
static void nameSlowImages(void) {
    static BOOL done;
    if (done) return;
    done = YES;
    NSString *names[][2] = {
        { @"GSMenuSelected", @"common_2DCheckMark" }, { @"GSMenuMixed", @"common_2DDash" },
        { @"GSMenuArrow", @"common_3DArrowRight" },
        { @"common_ArrowUp", @"common_ArrowUp" }, { @"common_ArrowUpH", @"common_ArrowUpH" },
        { @"common_ArrowDown", @"common_ArrowDown" }, { @"common_ArrowDownH", @"common_ArrowDownH" },
        { @"common_ArrowLeft", @"common_ArrowLeft" }, { @"common_ArrowLeftH", @"common_ArrowLeftH" },
        { @"common_ArrowRight", @"common_ArrowRight" }, { @"common_ArrowRightH", @"common_ArrowRightH" },
    };
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    for (size_t i = 0; i < sizeof(names) / sizeof(names[0]); i++) {
        NSString *path = [NSBundle pathForLibraryResource:names[i][1] ofType:@"tiff" inDirectory:@"Images"];
        // Kept for as long as the app runs, as GNUstep keeps what it finds. It refuses a name that is taken.
        NSImage *image = path ? [[LumenThemeImage alloc] initByReferencingFile:path] : nil;
        if (![image setName:names[i][0]]) [image release];
    }
    [pool drain];
}

// GNUstep keeps named images across theme changes and refills them from the
// theme's static files, so put the live glyphs back after each activation.
+ (void)refreshNamedGlyphs {
    nameSlowImages();
    struct { NSString *name; SEL sel; } glyphs[] = {
        { @"GSSwitch", @selector(drawGlyphCheck:) },
        { @"GSSwitchSelected", @selector(drawGlyphChecked:) },
        { @"GSRadio", @selector(drawGlyphRadio:) },
        { @"GSRadioSelected", @selector(drawGlyphSelected:) },
        { @"common_Nibble", @selector(drawGlyphNibble:) },
        { @"GSSearch", @selector(drawGlyphSearch:) },
    };
    for (size_t i = 0; i < sizeof(glyphs) / sizeof(glyphs[0]); i++) {
        NSImage *image = [NSImage imageNamed:glyphs[i].name];
        if (!image) continue;
        if (![[[image representations] lastObject] isKindOfClass:[NSCustomImageRep class]])
            installDynamicGlyph(image, glyphs[i].sel);
        [image recache];
    }
}

- (id)initByReferencingFile:(NSString *)fileName {
    self = [super initByReferencingFile:fileName];
    if (!self) return nil;
    SEL sel = selectorForThemeGlyph(fileName);
    if (sel) installDynamicGlyph(self, sel);
    return self;
}

- (id)initWithContentsOfFile:(NSString *)fileName {
    self = [super initWithContentsOfFile:fileName];
    if (!self) return nil;
    SEL sel = selectorForThemeGlyph(fileName);
    if (sel) installDynamicGlyph(self, sel);
    return self;
}

+ (void)drawGlyphCheck:(id)rep {
    choiceMark(R(0,0,LMSizeChoiceMark,LMSizeChoiceMark), NO, NSOffState, YES, 0, NO);
}

+ (void)drawGlyphChecked:(id)rep {
    choiceMark(R(0,0,LMSizeChoiceMark,LMSizeChoiceMark), NO, NSOnState, YES, 0, NO);
}

+ (void)drawGlyphRadio:(id)rep {
    choiceMark(R(0,0,LMSizeChoiceMark,LMSizeChoiceMark), YES, NSOffState, YES, 0, NO);
}

+ (void)drawGlyphSelected:(id)rep {
    choiceMark(R(0,0,LMSizeChoiceMark,LMSizeChoiceMark), YES, NSOnState, YES, 0, NO);
}

+ (void)drawGlyphNibble:(id)rep {
    LMPalette p = LMPaletteCurrent();
    NSBezierPath *arrows = [NSBezierPath bezierPath];
    [arrows setLineWidth:1.5];
    [arrows setLineCapStyle:NSRoundLineCapStyle];
    [arrows setLineJoinStyle:NSRoundLineJoinStyle];
    [arrows moveToPoint:NSMakePoint(5.0, 10.75)];
    [arrows lineToPoint:NSMakePoint(9.0, 14.5)];
    [arrows lineToPoint:NSMakePoint(13.0, 10.75)];
    [arrows moveToPoint:NSMakePoint(5.0, 7.25)];
    [arrows lineToPoint:NSMakePoint(9.0, 3.5)];
    [arrows lineToPoint:NSMakePoint(13.0, 7.25)];
    [rgb(p.mutedStrong) setStroke];
    [arrows stroke];
}

+ (void)drawGlyphSearch:(id)rep {
    LMPalette p = LMPaletteCurrent();
    NSBezierPath *glass = [NSBezierPath bezierPathWithOvalInRect:R(2.25, 5.25, 8.5, 8.5)];
    [glass setLineWidth:1.5];
    [glass setLineCapStyle:NSRoundLineCapStyle];
    [glass moveToPoint:NSMakePoint(9.5, 6.5)];
    [glass lineToPoint:NSMakePoint(13.5, 2.5)];
    [rgb(p.muted) setStroke];
    [glass stroke];
}
@end

static void markViewTreeNeedsDisplay(NSView *view) {
    if (!view) return;
    [view setNeedsDisplay:YES];
    if ([view isKindOfClass:[NSTableView class]]) {
        NSTableView *tv = (NSTableView *)view;
        [[tv headerView] setNeedsDisplay:YES];
        [[tv cornerView] setNeedsDisplay:YES];
    }
    NSArray *subs = [view subviews];
    for (NSUInteger i = 0; i < [subs count]; i++) {
        markViewTreeNeedsDisplay([subs objectAtIndex:i]);
    }
}

static NSString *lmFitMiddleLine(NSString *s, CGFloat width, NSDictionary *attrs) {
    if (![s length] || width < 1.0) return @"";
    if ([s sizeWithAttributes:attrs].width <= width) return s;
    NSString *structured = LMTabLabelFitStructured(s, width, 0.0, attrs);
    if (structured) return structured;
    CGFloat ellW = [@"…" sizeWithAttributes:attrs].width;
    if (width <= ellW + 4.0) return LMFit(s, width, attrs);
    NSUInteger len = [s length];
    CGFloat tailBudget = (width - ellW) * 0.45;
    NSUInteger right = len;
    while (right > 0) {
        NSUInteger prev = [s rangeOfComposedCharacterSequenceAtIndex:right - 1].location;
        if ([[s substringFromIndex:prev] sizeWithAttributes:attrs].width <= tailBudget) right = prev;
        else break;
    }
    NSString *tail = [s substringFromIndex:right];
    NSUInteger left = 0;
    while (left < right) {
        NSUInteger next = NSMaxRange([s rangeOfComposedCharacterSequenceAtIndex:left]);
        if (next >= right) break;
        NSString *trial = [NSString stringWithFormat:@"%@…%@", [s substringToIndex:next], tail];
        if ([trial sizeWithAttributes:attrs].width <= width) left = next;
        else break;
    }
    return left > 0 ? [NSString stringWithFormat:@"%@…%@", [s substringToIndex:left], tail]
                    : LMFit(s, width, attrs);
}

// Preserve AppKit's file handling, field editor, delegates and accessory views.
// Only the browser inside these two panels uses this cell.
@interface LMFileCell : NSBrowserCell
@end
@implementation LMFileCell
- (NSSize)cellSize {
    NSSize s = [super cellSize];
    s.height = MAX(LMSizeRow, [[self font] defaultLineHeightForFont] + LMSpace3);
    return s;
}
- (void)drawWithFrame:(NSRect)r inView:(NSView *)view {
    LMPalette p = LMPaletteCurrent();
    BOOL selected = [self isHighlighted] || [self state] == NSOnState;
    if (selected) selection(NSInsetRect(r,2,1), view, p.controlBg, &p);
    unsigned int ink = ![self isEnabled] ? p.disabledText : p.ink;
    CGFloat x = NSMinX(r)+10, y = floor(NSMidY(r));
    BOOL leaf = [self isLeaf];
    if (leaf) {
        pill(R(x+2,y-8,12,16),2,p.controlBg,p.muted,YES);
        [rgb(p.muted) set];
        NSRectFill(R(x+5,y-3,6,1)); NSRectFill(R(x+5,y+1,4,1));
    } else {
        pill(R(x,y-7,8,6),2,p.accentFill,0,NO);
        pill(R(x,y-5,16,12),2,p.accentFill,0,NO);
        [rgb(ink) set];
        NSBezierPath *arrow = [NSBezierPath bezierPath];
        [arrow setLineWidth:1.5];
        [arrow moveToPoint:NSMakePoint(NSMaxX(r)-14,y-3)];
        [arrow relativeLineToPoint:NSMakePoint(3,3)];
        [arrow relativeLineToPoint:NSMakePoint(-3,3)];
        [arrow stroke];
    }
    NSFont *font = LMFontWeight(13, selected ? LMTypeSemiBoldWeight : LMTypeRegularWeight);
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:font,NSFontAttributeName,
        rgb(ink),NSForegroundColorAttributeName,nil];
    CGFloat h = [font defaultLineHeightForFont];
    CGFloat availW = MAX(0.0, r.size.width - (leaf ? 40.0 : 51.0));
    NSString *fitted = lmFitMiddleLine([self stringValue] ?: @"", availW, attrs);
    [fitted drawAtPoint:NSMakePoint(x+23, y-floor(h/2)) withAttributes:attrs];
}
@end

enum {
    LMFilePanelPreviewWidth = 224,
    LMFilePanelPreviewGap = 12,
    LMFilePanelPreviewMinWidth = 620,
    LMFilePreviewThumbMaxEdge = 360,
    LMFilePreviewMaxImageBytes = 25 * 1024 * 1024,
    LMFilePreviewMaxSVGBytes = 2 * 1024 * 1024,
    LMFilePreviewMaxUnknownTextBytes = 128 * 1024,
    LMFilePreviewSnippetBytes = 1536,
    LMFilePreviewDirCountCap = 500
};

typedef enum {
    LMFilePreviewNone = 0,
    LMFilePreviewDirectory,
    LMFilePreviewImage,
    LMFilePreviewText,
    LMFilePreviewOther
} LMFilePreviewKind;

static NSString *lmNormalizeFilePanelPath(NSString *path) {
    if (![path length]) return nil;
    NSString *s = path;
    while ([s length] > 1 && [s hasSuffix:@"/"])
        s = [s substringToIndex:[s length] - 1];
    return [s length] ? s : nil;
}

static NSString *lmFormatFileBytes(off_t bytes) {
    if (bytes <= 0) return @"0 B";
    if (bytes < 1024) return [NSString stringWithFormat:@"%lld B", (long long)bytes];
    double kb = (double)bytes / 1024.0;
    if (kb < 10.0) {
        double tenths = round(kb * 10.0) / 10.0;
        if (fabs(tenths - round(tenths)) < 0.05)
            return [NSString stringWithFormat:@"%.0f KB", round(tenths)];
        return [NSString stringWithFormat:@"%.1f KB", tenths];
    }
    if (bytes < 1024LL * 1024LL)
        return [NSString stringWithFormat:@"%.0f KB", round(kb)];
    double mb = (double)bytes / (1024.0 * 1024.0);
    if (mb < 1024.0)
        return [NSString stringWithFormat:mb < 10.0 ? @"%.1f MB" : @"%.0f MB", mb];
    double gb = mb / 1024.0;
    return [NSString stringWithFormat:@"%.2f GB", gb];
}

static NSString *lmFormatModifiedDate(time_t sec) {
    static const char *const months[12] = {
        "Jan", "Feb", "Mar", "Apr", "May", "Jun",
        "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"
    };
    struct tm tmVal;
    if (!localtime_r(&sec, &tmVal) || tmVal.tm_mon < 0 || tmVal.tm_mon > 11)
        return @"";
    return [NSString stringWithFormat:@"Modified %s %d, %d",
            months[tmVal.tm_mon], tmVal.tm_mday, tmVal.tm_year + 1900];
}

static NSString *lmCompoundExtensionLower(NSString *name, NSString **outExt) {
    NSString *lower = [name lowercaseString];
    static NSString *const compounds[] = {
        @"tar.gz", @"tar.xz", @"tar.bz2", @"tar.zst"
    };
    for (size_t i = 0; i < sizeof(compounds) / sizeof(compounds[0]); i++) {
        NSString *dot = [@"." stringByAppendingString:compounds[i]];
        if ([lower length] > [dot length] && [lower hasSuffix:dot]) {
            if (outExt) *outExt = [[name pathExtension] lowercaseString];
            return compounds[i];
        }
    }
    NSString *ext = [[name pathExtension] lowercaseString];
    if (outExt) *outExt = ext;
    return ext;
}

static BOOL lmIsPreviewImageExtension(NSString *ext, NSString **outBadge) {
    if (![ext length]) return NO;
    static const struct { const char *ext; const char *badge; } table[] = {
        { "png", "PNG" }, { "jpg", "JPEG" }, { "jpeg", "JPEG" },
        { "webp", "WEBP" }, { "gif", "GIF" }, { "bmp", "BMP" },
        { "tif", "TIFF" }, { "tiff", "TIFF" }, { "svg", "SVG" }
    };
    const char *c = [ext UTF8String];
    if (!c) return NO;
    for (size_t i = 0; i < sizeof(table) / sizeof(table[0]); i++) {
        if (strcmp(c, table[i].ext) == 0) {
            if (outBadge) *outBadge = [NSString stringWithUTF8String:table[i].badge];
            return YES;
        }
    }
    return NO;
}

static BOOL lmIsKnownPreviewTextFile(NSString *ext, NSString *name, NSString **outKind) {
    static const struct { const char *ext; const char *kind; } table[] = {
        { "txt", "Plain text" }, { "text", "Plain text" },
        { "md", "Markdown" }, { "markdown", "Markdown" }, { "rst", "reStructuredText" },
        { "json", "JSON" }, { "jsonl", "JSON Lines" },
        { "py", "Python" }, { "m", "Objective-C" }, { "mm", "Objective-C++" },
        { "h", "Header" }, { "hpp", "C++ header" }, { "inc", "Source include" },
        { "c", "C source" }, { "cc", "C++ source" }, { "cpp", "C++ source" }, { "cxx", "C++ source" },
        { "rs", "Rust" }, { "go", "Go" }, { "js", "JavaScript" }, { "mjs", "JavaScript" },
        { "ts", "TypeScript" }, { "tsx", "TypeScript" }, { "jsx", "JavaScript" },
        { "sh", "Shell script" }, { "bash", "Shell script" }, { "zsh", "Shell script" },
        { "yml", "YAML" }, { "yaml", "YAML" }, { "toml", "TOML" },
        { "xml", "XML" }, { "plist", "Property list" },
        { "html", "HTML" }, { "htm", "HTML" }, { "css", "CSS" },
        { "csv", "CSV" }, { "tsv", "TSV" },
        { "ini", "Configuration" }, { "conf", "Configuration" }, { "cfg", "Configuration" },
        { "service", "Service unit" }, { "desktop", "Desktop entry" },
        { "log", "Log file" }, { "vcf", "Contact card" }, { "ics", "Calendar event" },
        { "sql", "SQL" }, { "rb", "Ruby" }, { "lua", "Lua" }, { "tex", "TeX" }
    };
    const char *c = [ext length] ? [ext UTF8String] : NULL;
    if (c) {
        for (size_t i = 0; i < sizeof(table) / sizeof(table[0]); i++) {
            if (strcmp(c, table[i].ext) == 0) {
                if (outKind) *outKind = [NSString stringWithUTF8String:table[i].kind];
                return YES;
            }
        }
    }
    NSString *lower = [name lowercaseString];
    if ([lower isEqual:@"makefile"] || [lower isEqual:@"gnumakefile"]) {
        if (outKind) *outKind = @"Makefile";
        return YES;
    }
    if ([lower isEqual:@"containerfile"] || [lower isEqual:@"dockerfile"]) {
        if (outKind) *outKind = @"Containerfile";
        return YES;
    }
    if ([lower isEqual:@"readme"] || [lower isEqual:@"license"] || [lower isEqual:@"copying"] ||
        [lower isEqual:@".gitignore"] || [lower isEqual:@".gitconfig"]) {
        if (outKind) *outKind = @"Plain text";
        return YES;
    }
    return NO;
}

static NSString *lmClassifyOtherFileKind(NSString *compoundExt, NSString *ext,
                                         LMIcon *outIcon, BOOL *outKnownCategory) {
    if (outKnownCategory) *outKnownCategory = YES;
    if ([compoundExt isEqual:@"pdf"]) {
        if (outIcon) *outIcon = LMIconDocument;
        return @"PDF document";
    }
    if ([compoundExt isEqual:@"rtf"]) {
        if (outIcon) *outIcon = LMIconDocument;
        return @"Rich Text document";
    }
    if ([compoundExt isEqual:@"doc"] || [compoundExt isEqual:@"docx"] ||
        [compoundExt isEqual:@"odt"] || [compoundExt isEqual:@"epub"]) {
        if (outIcon) *outIcon = LMIconDocument;
        return @"Document";
    }
    if ([compoundExt isEqual:@"zip"] || [compoundExt isEqual:@"tar"] ||
        [compoundExt isEqual:@"tar.gz"] || [compoundExt isEqual:@"tgz"] ||
        [compoundExt isEqual:@"tar.xz"] || [compoundExt isEqual:@"txz"] ||
        [compoundExt isEqual:@"tar.bz2"] || [compoundExt isEqual:@"tbz2"] ||
        [compoundExt isEqual:@"tar.zst"] || [compoundExt isEqual:@"tzst"] ||
        [compoundExt isEqual:@"7z"] || [compoundExt isEqual:@"rar"] ||
        [compoundExt isEqual:@"gz"] || [compoundExt isEqual:@"xz"] ||
        [compoundExt isEqual:@"bz2"] || [compoundExt isEqual:@"zst"]) {
        if (outIcon) *outIcon = LMIconArchive;
        return @"Archive";
    }
    if ([compoundExt isEqual:@"iso"] || [compoundExt isEqual:@"img"] ||
        [compoundExt isEqual:@"qcow2"] || [compoundExt isEqual:@"dmg"]) {
        if (outIcon) *outIcon = LMIconDrive;
        return @"Disk image";
    }
    if ([compoundExt isEqual:@"deb"]) {
        if (outIcon) *outIcon = LMIconPackage;
        return @"Debian package";
    }
    if ([compoundExt isEqual:@"rpm"] || [compoundExt isEqual:@"flatpak"] ||
        [compoundExt isEqual:@"appimage"]) {
        if (outIcon) *outIcon = LMIconPackage;
        return @"Software package";
    }
    if ([compoundExt isEqual:@"mp3"] || [compoundExt isEqual:@"flac"] ||
        [compoundExt isEqual:@"wav"] || [compoundExt isEqual:@"ogg"] ||
        [compoundExt isEqual:@"opus"] || [compoundExt isEqual:@"m4a"] ||
        [compoundExt isEqual:@"aac"] || [compoundExt isEqual:@"aiff"]) {
        if (outIcon) *outIcon = LMIconAudio;
        return @"Audio";
    }
    if ([compoundExt isEqual:@"mp4"] || [compoundExt isEqual:@"mkv"] ||
        [compoundExt isEqual:@"webm"] || [compoundExt isEqual:@"mov"] ||
        [compoundExt isEqual:@"avi"] || [compoundExt isEqual:@"m4v"]) {
        if (outIcon) *outIcon = LMIconVideo;
        return @"Video";
    }
    if ([compoundExt isEqual:@"ttf"] || [compoundExt isEqual:@"otf"] ||
        [compoundExt isEqual:@"woff"] || [compoundExt isEqual:@"woff2"]) {
        if (outIcon) *outIcon = LMIconDocument;
        return @"Font file";
    }
    if (outKnownCategory) *outKnownCategory = NO;
    if (outIcon) *outIcon = LMIconDocument;
    if ([ext length] > 0 && [ext length] <= 8)
        return [NSString stringWithFormat:@"%@ file", [ext uppercaseString]];
    return @"File";
}

// Open with O_NONBLOCK | O_CLOEXEC and verify S_ISREG via fstat on the open descriptor
// so FIFOs, sockets, device nodes and race-swapped symlinks can never block or stream endlessly.
static NSData *lmReadBoundedRegularFile(const char *fsPath, size_t maxBytes,
                                        struct stat *outSt, BOOL *outTruncated) {
    if (outTruncated) *outTruncated = NO;
    if (!fsPath || !*fsPath) return nil;
    int fd = open(fsPath, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) return nil;
    struct stat fst;
    if (fstat(fd, &fst) != 0 || !S_ISREG(fst.st_mode) || fst.st_size < 0) {
        close(fd);
        return nil;
    }
    if (outSt) *outSt = fst;
    size_t target = (size_t)fst.st_size;
    if (target > maxBytes) {
        target = maxBytes;
        if (outTruncated) *outTruncated = YES;
    }
    if (target == 0) {
        close(fd);
        return [NSData data];
    }
    NSMutableData *buf = [NSMutableData dataWithLength:target];
    if (!buf) {
        close(fd);
        return nil;
    }
    uint8_t *dst = (uint8_t *)[buf mutableBytes];
    size_t total = 0;
    while (total < target) {
        ssize_t n = read(fd, dst + total, target - total);
        if (n < 0) {
            if (errno == EINTR) continue;
            close(fd);
            return nil;
        }
        if (n == 0) break;
        total += (size_t)n;
    }
    close(fd);
    [buf setLength:total];
    return buf;
}

// Inspect header dimensions before passing bytes to NSImage so decompression bombs
// (> 16384 px edge or > 48 MP) are rejected before allocation.
static BOOL lmProbeRasterDimensions(const uint8_t *b, size_t len,
                                    NSInteger *outW, NSInteger *outH) {
    NSInteger w = 0, h = 0;
    if (len >= 24 && memcmp(b, "\x89PNG\r\n\x1a\n", 8) == 0 && memcmp(b + 12, "IHDR", 4) == 0) {
        uint32_t pw = ((uint32_t)b[16] << 24) | ((uint32_t)b[17] << 16) | ((uint32_t)b[18] << 8) | b[19];
        uint32_t ph = ((uint32_t)b[20] << 24) | ((uint32_t)b[21] << 16) | ((uint32_t)b[22] << 8) | b[23];
        w = (NSInteger)pw;
        h = (NSInteger)ph;
    } else if (len >= 10 && (memcmp(b, "GIF87a", 6) == 0 || memcmp(b, "GIF89a", 6) == 0)) {
        w = (NSInteger)(b[6] | ((uint16_t)b[7] << 8));
        h = (NSInteger)(b[8] | ((uint16_t)b[9] << 8));
    } else if (len >= 26 && b[0] == 'B' && b[1] == 'M') {
        int32_t bw = (int32_t)((uint32_t)b[18] | ((uint32_t)b[19] << 8) | ((uint32_t)b[20] << 16) | ((uint32_t)b[21] << 24));
        int32_t bh = (int32_t)((uint32_t)b[22] | ((uint32_t)b[23] << 8) | ((uint32_t)b[24] << 16) | ((uint32_t)b[25] << 24));
        w = bw > 0 ? bw : 0;
        h = bh < 0 ? -(NSInteger)bh : (NSInteger)bh;
    } else if (len >= 30 && memcmp(b, "RIFF", 4) == 0 && memcmp(b + 8, "WEBP", 4) == 0) {
        if (memcmp(b + 12, "VP8X", 4) == 0) {
            w = 1 + (NSInteger)(b[24] | ((uint32_t)b[25] << 8) | ((uint32_t)b[26] << 16));
            h = 1 + (NSInteger)(b[27] | ((uint32_t)b[28] << 8) | ((uint32_t)b[29] << 16));
        } else if (memcmp(b + 12, "VP8L", 4) == 0 && b[20] == 0x2f) {
            uint32_t bits = (uint32_t)b[21] | ((uint32_t)b[22] << 8) | ((uint32_t)b[23] << 16) | ((uint32_t)b[24] << 24);
            w = 1 + (NSInteger)(bits & 0x3fffU);
            h = 1 + (NSInteger)((bits >> 14) & 0x3fffU);
        } else if (memcmp(b + 12, "VP8 ", 4) == 0 && b[23] == 0x9d && b[24] == 0x01 && b[25] == 0x2a) {
            w = (NSInteger)((b[26] | ((uint16_t)b[27] << 8)) & 0x3fffU);
            h = (NSInteger)((b[28] | ((uint16_t)b[29] << 8)) & 0x3fffU);
        }
    } else if (len >= 4 && b[0] == 0xff && b[1] == 0xd8) {
        size_t pos = 2;
        while (pos + 9 < len) {
            if (b[pos] != 0xff) { pos++; continue; }
            while (pos < len && b[pos] == 0xff) pos++;
            if (pos >= len) break;
            uint8_t marker = b[pos++];
            if (marker == 0xd9 || marker == 0xda) break;
            if (marker == 0x01 || (marker >= 0xd0 && marker <= 0xd7)) continue;
            if (pos + 2 > len) break;
            uint16_t segLen = ((uint16_t)b[pos] << 8) | b[pos + 1];
            if (segLen < 2 || pos + segLen > len) break;
            if (marker >= 0xc0 && marker <= 0xcf && marker != 0xc4 && marker != 0xc8 && marker != 0xcc && segLen >= 7) {
                h = (NSInteger)(((uint16_t)b[pos + 3] << 8) | b[pos + 4]);
                w = (NSInteger)(((uint16_t)b[pos + 5] << 8) | b[pos + 6]);
                break;
            }
            pos += segLen;
        }
    }
    if (outW) *outW = w;
    if (outH) *outH = h;
    if (w > 0 && h > 0) {
        if (w > 16384 || h > 16384 || (uint64_t)w * (uint64_t)h > 48000000ULL)
            return NO;
    }
    return YES;
}

static void lmProbeSVGDimensions(const uint8_t *b, size_t len, NSInteger *outW, NSInteger *outH) {
    if (!b || !len) return;
    size_t scan = MIN(len, (size_t)4096);
    NSString *head = [[[NSString alloc] initWithBytes:b length:scan encoding:NSUTF8StringEncoding] autorelease];
    if (!head) head = [[[NSString alloc] initWithBytes:b length:scan encoding:NSISOLatin1StringEncoding] autorelease];
    if (!head) return;
    NSRange svgTag = [head rangeOfString:@"<svg" options:NSCaseInsensitiveSearch];
    if (svgTag.location == NSNotFound) return;
    NSString *tail = [head substringFromIndex:svgTag.location];
    NSRange endTag = [tail rangeOfString:@">"];
    if (endTag.location != NSNotFound) tail = [tail substringToIndex:endTag.location];
    NSRange vb = [tail rangeOfString:@"viewBox" options:NSCaseInsensitiveSearch];
    if (vb.location != NSNotFound) {
        NSString *after = [tail substringFromIndex:NSMaxRange(vb)];
        NSRange q1 = [after rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"\"'"]];
        if (q1.location != NSNotFound && q1.location + 1 < [after length]) {
            unichar quote = [after characterAtIndex:q1.location];
            NSString *val = [after substringFromIndex:q1.location + 1];
            NSRange q2 = [val rangeOfString:[NSString stringWithCharacters:&quote length:1]];
            if (q2.location != NSNotFound) {
                val = [[val substringToIndex:q2.location] stringByReplacingOccurrencesOfString:@"," withString:@" "];
                double x0 = 0, y0 = 0, vw = 0, vh = 0;
                if (sscanf([val UTF8String], "%lf %lf %lf %lf", &x0, &y0, &vw, &vh) == 4 && vw >= 1.0 && vh >= 1.0) {
                    if (outW) *outW = (NSInteger)llround(vw);
                    if (outH) *outH = (NSInteger)llround(vh);
                    return;
                }
            }
        }
    }
}

// Trim 1-3 trailing incomplete UTF-8 bytes when truncated at LMFilePreviewSnippetBytes,
// reject NUL bytes, and ensure printable UTF-8 content.
static size_t lmValidUTF8PrefixLength(const uint8_t *buf, size_t len, BOOL truncated, BOOL *outPrintable) {
    if (outPrintable) *outPrintable = NO;
    if (!buf || len == 0) {
        if (outPrintable) *outPrintable = YES;
        return 0;
    }
    if (memchr(buf, 0, len) != NULL) return 0;
    size_t i = 0, badCtrl = 0, validEnd = 0;
    while (i < len) {
        uint8_t c = buf[i];
        if (c < 0x80) {
            if (c < 0x20 && c != '\t' && c != '\n' && c != '\r' && c != '\f') badCtrl++;
            i++;
            validEnd = i;
            continue;
        }
        size_t need = 0;
        if ((c & 0xe0) == 0xc0) {
            if (c < 0xc2) return 0;
            need = 2;
        } else if ((c & 0xf0) == 0xe0) {
            need = 3;
        } else if ((c & 0xf8) == 0xf0) {
            if (c > 0xf4) return 0;
            need = 4;
        } else {
            return 0;
        }
        if (i + need > len) {
            if (truncated) break;
            return 0;
        }
        for (size_t k = 1; k < need; k++) {
            if ((buf[i + k] & 0xc0) != 0x80) return 0;
        }
        if (need == 3 && c == 0xe0 && buf[i + 1] < 0xa0) return 0;
        if (need == 3 && c == 0xed && buf[i + 1] >= 0xa0) return 0;
        if (need == 4 && c == 0xf0 && buf[i + 1] < 0x90) return 0;
        if (need == 4 && c == 0xf4 && buf[i + 1] >= 0x90) return 0;
        i += need;
        validEnd = i;
    }
    if (validEnd == 0 || badCtrl * 50 > validEnd) return 0;
    if (outPrintable) *outPrintable = YES;
    return validEnd;
}

static NSString *lmBuildTextSnippet(const uint8_t *buf, size_t validLen,
                                    BOOL truncated, NSUInteger *outLines) {
    if (outLines) *outLines = 0;
    if (!buf || validLen == 0) return @"";
    NSString *raw = [[[NSString alloc] initWithBytes:buf length:validLen encoding:NSUTF8StringEncoding] autorelease];
    if (!raw) return nil;
    raw = [raw stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"];
    raw = [raw stringByReplacingOccurrencesOfString:@"\r" withString:@"\n"];
    raw = [raw stringByReplacingOccurrencesOfString:@"\t" withString:@"  "];
    NSArray *lines = [raw componentsSeparatedByString:@"\n"];
    NSUInteger count = [lines count];
    if (count > 0 && [[lines lastObject] length] == 0 && !truncated)
        count--;
    if (outLines) *outLines = count;
    NSMutableArray *kept = [NSMutableArray arrayWithCapacity:12];
    NSUInteger limit = MIN([lines count], (NSUInteger)12);
    for (NSUInteger i = 0; i < limit; i++) {
        NSString *line = [lines objectAtIndex:i];
        if ([line length] > 64) {
            NSRange seq = [line rangeOfComposedCharacterSequenceAtIndex:60];
            line = [[line substringToIndex:NSMaxRange(seq)] stringByAppendingString:@"…"];
        }
        [kept addObject:line];
    }
    return [kept componentsJoinedByString:@"\n"];
}

// Wrap a filename or folder title cleanly across at most two lines, preserving its trailing extension.
static CGFloat lmDrawTwoLineFilename(NSString *name, CGFloat x, CGFloat y, CGFloat width,
                                     NSFont *font, NSColor *color) {
    if (![name length] || width < 8.0) return 0.0;
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        font, NSFontAttributeName, color, NSForegroundColorAttributeName, nil];
    CGFloat lineH = ceil([font defaultLineHeightForFont]) + 2.0;
    if ([name sizeWithAttributes:attrs].width <= width) {
        [name drawAtPoint:NSMakePoint(x, y) withAttributes:attrs];
        return lineH;
    }
    NSUInteger len = [name length], fitEnd = 0;
    while (fitEnd < len) {
        NSUInteger next = NSMaxRange([name rangeOfComposedCharacterSequenceAtIndex:fitEnd]);
        if ([[name substringToIndex:next] sizeWithAttributes:attrs].width <= width) fitEnd = next;
        else break;
    }
    if (fitEnd == 0) fitEnd = NSMaxRange([name rangeOfComposedCharacterSequenceAtIndex:0]);
    NSUInteger split = fitEnd;
    NSUInteger minBreak = (NSUInteger)(fitEnd * 0.52);
    for (NSUInteger i = fitEnd; i > minBreak; i--) {
        unichar ch = [name characterAtIndex:i - 1];
        if (ch == ' ' || ch == '-' || ch == '_' || ch == '.') {
            split = i;
            break;
        }
    }
    NSString *line1 = [[name substringToIndex:split] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    NSString *rest = [[name substringFromIndex:split] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    [line1 drawAtPoint:NSMakePoint(x, y) withAttributes:attrs];
    if (![rest length]) return lineH;
    NSString *line2 = lmFitMiddleLine(rest, width, attrs);
    [line2 drawAtPoint:NSMakePoint(x, y + lineH) withAttributes:attrs];
    return lineH * 2.0;
}

// Everything the preview needs from the disk, read on a reader thread: what
// the path is, how many items a folder holds, and the bytes of a picture or
// the start of a text. -lmShow:path: makes the preview from it on the main
// thread and decides the same way which bytes it wants.
static NSString *const LMPanelPreview = @"panel-preview";
static id lmPreviewWork(NSString *path, id context, LMDiskAsk *ask) {
    (void)context;
    const char *fsPath = [path fileSystemRepresentation];
    struct stat lst;
    if (!fsPath || !*fsPath || lstat(fsPath, &lst) != 0) { [ask fail:errno ?: ENOENT reason:nil]; return nil; }
    NSMutableDictionary *facts = [NSMutableDictionary dictionary];
    struct stat st = lst;
    if (S_ISLNK(lst.st_mode) && stat(fsPath, &st) != 0) {
        st = lst;
        [facts setObject:@"" forKey:@"broken"];
    }
    [facts setObject:[NSData dataWithBytes:&st length:sizeof st] forKey:@"stat"];
    if ([facts objectForKey:@"broken"]) return facts;
    if (S_ISDIR(st.st_mode)) {
        int dfd = open(fsPath, O_RDONLY | O_DIRECTORY | O_NONBLOCK | O_CLOEXEC);
        DIR *dir = dfd >= 0 ? fdopendir(dfd) : NULL;
        if (!dir) {
            if (dfd >= 0) close(dfd);
            return facts;
        }
        NSUInteger count = 0;
        struct dirent *ent;
        while (count <= LMFilePreviewDirCountCap && ![ask isCancelled] && (ent = readdir(dir)) != NULL) {
            if (ent->d_name[0] == '.' &&
                (ent->d_name[1] == '\0' || (ent->d_name[1] == '.' && ent->d_name[2] == '\0')))
                continue;
            count++;
        }
        closedir(dir);
        [facts setObject:[NSNumber numberWithUnsignedInteger:count] forKey:@"items"];
        return facts;
    }
    if (!S_ISREG(st.st_mode)) return facts;
    NSString *name = [path lastPathComponent], *ext = nil, *badge = nil, *textKind = nil;
    NSString *compoundExt = lmCompoundExtensionLower([name length] ? name : path, &ext);
    BOOL trunc = NO;
    if (lmIsPreviewImageExtension(ext, &badge)) {
        size_t cap = [ext isEqual:@"svg"] ? LMFilePreviewMaxSVGBytes : LMFilePreviewMaxImageBytes;
        if (st.st_size > 0 && (uint64_t)st.st_size <= (uint64_t)cap) {
            NSData *data = lmReadBoundedRegularFile(fsPath, cap, NULL, &trunc);
            if (data) [facts setObject:data forKey:@"image"];
        }
    } else {
        LMIcon icon = LMIconDocument;
        BOOL knownBinary = NO;
        BOOL knownText = lmIsKnownPreviewTextFile(compoundExt, name, &textKind);
        lmClassifyOtherFileKind(compoundExt, ext, &icon, &knownBinary);
        if (st.st_size > 0 && (knownText || (!knownBinary && st.st_size <= LMFilePreviewMaxUnknownTextBytes))) {
            NSData *head = lmReadBoundedRegularFile(fsPath, LMFilePreviewSnippetBytes, NULL, &trunc);
            if (head) [facts setObject:head forKey:@"text"];
        }
    }
    if (trunc) [facts setObject:@"" forKey:@"cut"];
    return facts;
}

// One picture made small for the preview, away from the main thread: a photo
// from a camera takes a third of a second to decode. It is not work for LMDisk,
// which would take the time for a sign that the disk is slow. One is decoded
// at a time, since each needs a hundred megabytes while it lasts.
@interface LMPreviewPicture : NSObject {
@public
    NSData *data;
    NSInteger wide, high;    // in pixels: from the header, or 0 until decoded
    NSImage *picture;        // nil when it could not be read
    NSConditionLock *done;
    volatile BOOL dropped;
}
- (BOOL)start;
- (BOOL)waitUntil:(NSDate *)limit;
@end
static pthread_mutex_t lmPreviewDecoding = PTHREAD_MUTEX_INITIALIZER;
static int lmPreviewPictures;
@implementation LMPreviewPicture
- (void)dealloc {
    [data release]; [picture release]; [done release];
    [super dealloc];
}
- (void)decode {
    LMPhotoFacts facts;
    NSImage *made = LMPhotoMake(data, LMFilePreviewThumbMaxEdge, &facts);
    if (!made) return;
    if (facts.wide > 0 && facts.high > 0) { wide = facts.wide; high = facts.high; }    // As a person sees it.
    if (wide <= 0 || high <= 0) {
        wide = (NSInteger)llround([made size].width);
        high = (NSInteger)llround([made size].height);
    }
    if (wide <= 0 || high <= 0 || wide > 16384 || high > 16384) return;
    CGFloat scale = MIN(1.0, (CGFloat)LMFilePreviewThumbMaxEdge / MAX(wide, high));
    [made setSize:NSMakeSize(MAX(1.0, round(wide * scale)), MAX(1.0, round(high * scale)))];
    picture = [made retain];
}
- (void)run:(id)unused {
    (void)unused;
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    pthread_mutex_lock(&lmPreviewDecoding);
    @try { if (!dropped) [self decode]; }
    @catch (NSException *problem) { NSLog(@"LMPanel: no preview: %@", problem); }
    [data release]; data = nil;
    [pool drain];
    pthread_mutex_unlock(&lmPreviewDecoding);
    __sync_fetch_and_sub(&lmPreviewPictures, 1);
    [done lock];
    [done unlockWithCondition:1];
}
// Whether it is made. A small one is worth a moment's wait, so that it does
// not come in after its name. Behind another picture there is no use waiting.
- (BOOL)start {
    done = [[NSConditionLock alloc] initWithCondition:0];
    BOOL alone = __sync_fetch_and_add(&lmPreviewPictures, 1) == 0;
    [NSThread detachNewThreadSelector:@selector(run:) toTarget:self withObject:nil];
    return alone ? [self waitUntil:[NSDate dateWithTimeIntervalSinceNow:LMDiskGrace]] : NO;
}
- (BOOL)waitUntil:(NSDate *)limit {
    if (![done lockWhenCondition:1 beforeDate:limit]) return NO;
    [done unlock];
    return YES;
}
@end

@interface LMFilePreviewView : NSView {
    NSString *_cachedPath;
    BOOL _hasCachedStat;
    dev_t _cachedDev;
    ino_t _cachedIno;
    mode_t _cachedMode;
    off_t _cachedSize;
    time_t _cachedMtimeSec;
    long _cachedMtimeNsec;

    LMFilePreviewKind _kind;
    LMIcon _icon;
    NSString *_title;
    NSString *_badge;
    NSString *_primaryMeta;
    NSString *_secondaryMeta;
    NSString *_dateMeta;
    NSImage *_previewImage;
    LMPreviewPicture *_making;   // The picture that is still being decoded.
    NSString *_textSnippet;
    BOOL _pending;   // The disk has not said yet what the file is.
}
- (void)setPreviewPath:(NSString *)path;
- (void)lmPoll;
- (void)lmLoad:(BOOL)ask;
- (void)lmShow:(NSDictionary *)facts path:(NSString *)path;
- (void)lmTakePicture;
- (void)invalidateStatCache;
- (LMFilePreviewKind)previewKind;
@end

@implementation LMFilePreviewView
- (BOOL)isFlipped { return YES; }
- (NSString *)accessibilityRole { return NSAccessibilityGroupRole; }
- (NSString *)accessibilityLabel { return @"File Preview"; }
- (NSString *)accessibilityValue {
    if (_kind == LMFilePreviewNone || ![_title length]) return @"Select a file to preview";
    NSMutableArray *parts = [NSMutableArray arrayWithObject:_title];
    if ([_badge length] && [_primaryMeta length])
        [parts addObject:[NSString stringWithFormat:@"%@ · %@", _badge, _primaryMeta]];
    else if ([_primaryMeta length])
        [parts addObject:_primaryMeta];
    if ([_secondaryMeta length]) [parts addObject:_secondaryMeta];
    if ([_dateMeta length]) [parts addObject:_dateMeta];
    return [parts componentsJoinedByString:@", "];
}

- (void)clearResolvedState {
    [_title release]; _title = nil;
    [_badge release]; _badge = nil;
    [_primaryMeta release]; _primaryMeta = nil;
    [_secondaryMeta release]; _secondaryMeta = nil;
    [_dateMeta release]; _dateMeta = nil;
    [_previewImage release]; _previewImage = nil;
    if (_making) _making->dropped = YES;
    [_making release]; _making = nil;
    [_textSnippet release]; _textSnippet = nil;
    _kind = LMFilePreviewNone;
    _icon = LMIconImage;
}

- (void)invalidateStatCache {
    _hasCachedStat = NO;
}

- (LMFilePreviewKind)previewKind {
    return _kind;
}

- (void)dealloc {
    [_cachedPath release];
    [self clearResolvedState];
    [super dealloc];
}

- (void)setPreviewPath:(NSString *)rawPath {
    NSString *path = lmNormalizeFilePanelPath(rawPath);
    if (_pending && ![path isEqual:_cachedPath])
        [[LMDisk shared] letGo:[[LMDisk shared] known:LMPanelPreview path:_cachedPath]];
    if (![path length]) {
        if (_kind == LMFilePreviewNone && !_cachedPath) return;
        [_cachedPath release]; _cachedPath = nil;
        _hasCachedStat = NO;
        _pending = NO;
        [self clearResolvedState];
        [self setNeedsDisplay:YES];
        return;
    }
    if (![path isEqual:_cachedPath]) {
        [_cachedPath release]; _cachedPath = [path copy];
        _hasCachedStat = NO;
    }
    [self lmLoad:YES];
}

// Called while an answer is awaited. The panel's own timer does it, since its
// modal loop is one a late answer may not be handed to.
- (void)lmPoll {
    if (_pending) [self lmLoad:NO];
    else if (_making && [_making waitUntil:[NSDate distantPast]]) [self lmTakePicture];
}

// Ask the disk about the file, or take the answer that has come. Until it
// has, the preview says the file's name and that it is loading.
- (void)lmLoad:(BOOL)ask {
    NSString *path = _cachedPath;
    if (!path) return;
    LMDiskAsk *answer = ask ? [[LMDisk shared] ask:LMPanelPreview path:path context:nil work:lmPreviewWork]
                            : [[LMDisk shared] known:LMPanelPreview path:path];
    if (!answer) return;
    _pending = ![answer isFinished];
    NSDictionary *facts = [answer answer];
    if (getenv("LUMEN_PANEL_TEST") && (ask || !_pending))
        NSLog(@"LMPanel: preview of %@ %@", [path lastPathComponent], facts ? @"shown" : _pending ? @"loading" : @"unavailable");
    if (!facts) {
        _hasCachedStat = NO;
        [self clearResolvedState];
        _kind = LMFilePreviewOther;
        _icon = LMIconDocument;
        _title = [[[path lastPathComponent] length] ? [path lastPathComponent] : path copy];
        _primaryMeta = [_pending ? @"Loading preview…" : @"Unavailable" retain];
        [self setNeedsDisplay:YES];
        return;
    }
    [self lmShow:facts path:path];
    // A photo is many megabytes, and an app keeps its panel for as long as it runs.
    if (!_pending && [facts objectForKey:@"image"]) [[LMDisk shared] letGo:answer];
}

- (void)lmTakePicture {
    LMPreviewPicture *made = [_making autorelease];
    _making = nil;
    _previewImage = [made->picture retain];
    if (_previewImage) _kind = LMFilePreviewImage;
    [_secondaryMeta release];
    _secondaryMeta = made->wide > 0 && made->high > 0
        ? [[NSString alloc] initWithFormat:@"%ld × %ld px", (long)made->wide, (long)made->high] : nil;
    [self setNeedsDisplay:YES];
}

- (void)lmShow:(NSDictionary *)facts path:(NSString *)path {
    struct stat st;
    [[facts objectForKey:@"stat"] getBytes:&st length:sizeof st];
    BOOL brokenLink = [facts objectForKey:@"broken"] != nil;
    if (!brokenLink && _hasCachedStat && _cachedPath && [_cachedPath isEqualToString:path] &&
        st.st_dev == _cachedDev && st.st_ino == _cachedIno &&
        st.st_mode == _cachedMode && st.st_size == _cachedSize &&
        st.st_mtim.tv_sec == _cachedMtimeSec && st.st_mtim.tv_nsec == _cachedMtimeNsec) {
        return;
    }

    _hasCachedStat = !brokenLink;
    _cachedDev = st.st_dev;
    _cachedIno = st.st_ino;
    _cachedMode = st.st_mode;
    _cachedSize = st.st_size;
    _cachedMtimeSec = st.st_mtim.tv_sec;
    _cachedMtimeNsec = st.st_mtim.tv_nsec;

    [self clearResolvedState];
    NSString *name = [path lastPathComponent];
    if (![name length]) name = path;
    _title = [name copy];
    _dateMeta = [lmFormatModifiedDate(st.st_mtim.tv_sec) copy];

    if (brokenLink) {
        _kind = LMFilePreviewOther;
        _icon = LMIconDocument;
        _primaryMeta = [@"Broken symbolic link" retain];
        [self setNeedsDisplay:YES];
        return;
    }

    if (S_ISDIR(st.st_mode)) {
        _kind = LMFilePreviewDirectory;
        _icon = LMIconFolder;
        NSNumber *items = [facts objectForKey:@"items"];
        if (!items) {
            _primaryMeta = [@"Folder" retain];
        } else {
            NSUInteger count = [items unsignedIntegerValue];
            BOOL capped = count > LMFilePreviewDirCountCap;
            if (capped)
                _primaryMeta = [[NSString alloc] initWithFormat:@"%d+ items", LMFilePreviewDirCountCap];
            else if (count == 1)
                _primaryMeta = [@"1 item" retain];
            else
                _primaryMeta = [[NSString alloc] initWithFormat:@"%lu items", (unsigned long)count];
            _secondaryMeta = [@"Folder" retain];
        }
        [self setNeedsDisplay:YES];
        return;
    }

    if (!S_ISREG(st.st_mode)) {
        _kind = LMFilePreviewOther;
        _icon = LMIconDocument;
        if (S_ISFIFO(st.st_mode)) _primaryMeta = [@"Named pipe (FIFO)" retain];
        else if (S_ISSOCK(st.st_mode)) _primaryMeta = [@"Socket" retain];
        else if (S_ISCHR(st.st_mode)) _primaryMeta = [@"Character device" retain];
        else if (S_ISBLK(st.st_mode)) _primaryMeta = [@"Block device" retain];
        else _primaryMeta = [@"Special file" retain];
        [self setNeedsDisplay:YES];
        return;
    }

    NSString *ext = nil;
    NSString *compoundExt = lmCompoundExtensionLower(name, &ext);
    NSString *sizeStr = lmFormatFileBytes(st.st_size);

    NSString *imgBadge = nil;
    if (lmIsPreviewImageExtension(ext, &imgBadge)) {
        size_t cap = [ext isEqual:@"svg"] ? LMFilePreviewMaxSVGBytes : LMFilePreviewMaxImageBytes;
        _badge = [imgBadge copy];
        _primaryMeta = [sizeStr copy];
        _icon = LMIconImage;
        if (st.st_size > 0 && (uint64_t)st.st_size <= (uint64_t)cap) {
            BOOL trunc = [facts objectForKey:@"cut"] != nil;
            NSData *data = [facts objectForKey:@"image"];
            if (data && [data length] > 0 && !trunc) {
                const uint8_t *bytes = (const uint8_t *)[data bytes];
                NSInteger pxW = 0, pxH = 0;
                if ([ext isEqual:@"svg"])
                    lmProbeSVGDimensions(bytes, [data length], &pxW, &pxH);
                if (lmProbeRasterDimensions(bytes, [data length], pxW > 0 ? NULL : &pxW, pxH > 0 ? NULL : &pxH) &&
                    (![ext isEqual:@"svg"] || [[NSImage imageFileTypes] containsObject:@"svg"])) {
                    _making = [LMPreviewPicture new];
                    _making->data = [data retain];
                    _making->wide = pxW;
                    _making->high = pxH;
                }
                if (LMPhotoLook(data).turn >= 5) { NSInteger side = pxW; pxW = pxH; pxH = side; }    // Taken upright.
                if (pxW > 0 && pxH > 0)
                    _secondaryMeta = [[NSString alloc] initWithFormat:@"%ld × %ld px", (long)pxW, (long)pxH];
            }
        }
        _kind = LMFilePreviewOther;
        if ([_making start]) [self lmTakePicture];
        [self setNeedsDisplay:YES];
        return;
    }

    NSString *textKind = nil;
    BOOL knownText = lmIsKnownPreviewTextFile(compoundExt, name, &textKind);
    LMIcon otherIcon = LMIconDocument;
    BOOL knownBinaryCategory = NO;
    NSString *otherKind = lmClassifyOtherFileKind(compoundExt, ext, &otherIcon, &knownBinaryCategory);
    BOOL tryUnknownText = (!knownText && !knownBinaryCategory &&
        st.st_size > 0 && st.st_size <= LMFilePreviewMaxUnknownTextBytes);
    if (knownText || tryUnknownText) {
        if (st.st_size == 0 && knownText) {
            _kind = LMFilePreviewText;
            _textSnippet = [@"" retain];
            _primaryMeta = [[NSString alloc] initWithFormat:@"%@ · 0 B", textKind ?: @"Plain text"];
            _secondaryMeta = [@"Empty file" retain];
            [self setNeedsDisplay:YES];
            return;
        }
        if (st.st_size > 0) {
            BOOL trunc = [facts objectForKey:@"cut"] != nil;
            NSData *head = [facts objectForKey:@"text"];
            if (head && [head length] > 0) {
                BOOL printable = NO;
                size_t validLen = lmValidUTF8PrefixLength((const uint8_t *)[head bytes],
                                                          [head length], trunc, &printable);
                if (printable && validLen > 0) {
                    NSUInteger lines = 0;
                    NSString *snippet = lmBuildTextSnippet((const uint8_t *)[head bytes],
                                                           validLen, trunc, &lines);
                    if (snippet) {
                        _kind = LMFilePreviewText;
                        _textSnippet = [snippet copy];
                        NSString *label = textKind ?: ([ext length] > 0 && [ext length] <= 6
                            ? [NSString stringWithFormat:@"%@ text", [ext uppercaseString]]
                            : @"Plain text");
                        _primaryMeta = [[NSString alloc] initWithFormat:@"%@ · %@", label, sizeStr];
                        if (!trunc)
                            _secondaryMeta = [[NSString alloc] initWithFormat:lines == 1 ? @"1 line" : @"%lu lines",
                                              (unsigned long)lines];
                        [self setNeedsDisplay:YES];
                        return;
                    }
                }
            }
        }
    }

    _kind = LMFilePreviewOther;
    _icon = otherIcon;
    _primaryMeta = [otherKind copy];
    _secondaryMeta = [sizeStr copy];
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    LMPalette p = LMPaletteCurrent();
    NSRect b = [self bounds];
    if (NSWidth(b) < 40 || NSHeight(b) < 40) return;

    pill(b, LMRadiusControl, p.controlBg, p.border, YES);
    [NSGraphicsContext saveGraphicsState];
    [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b, 1, 1)
                                     xRadius:MAX(0, LMRadiusControl - 1)
                                     yRadius:MAX(0, LMRadiusControl - 1)] addClip];

    if (_kind == LMFilePreviewNone) {
        CGFloat iconBox = 52.0;
        CGFloat cy = floor(NSMidY(b) - 18.0);
        NSRect badgeRect = R(floor(NSMidX(b) - iconBox * 0.5), cy - floor(iconBox * 0.5), iconBox, iconBox);
        pill(badgeRect, 12.0, p.surfaceAltBg, p.border, YES);
        LMDrawIcon(LMIconImage, R(NSMidX(badgeRect) - 13.0, NSMidY(badgeRect) - 13.0, 26.0, 26.0),
                   rgb(p.muted), [self userInterfaceLayoutDirection] == NSUserInterfaceLayoutDirectionRightToLeft);
        NSFont *emptyFont = LMFontWeight(12.5, LMTypeMediumWeight);
        NSDictionary *emptyAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            emptyFont, NSFontAttributeName, rgb(p.muted), NSForegroundColorAttributeName, nil];
        NSString *msg = @"Select a file to preview";
        NSSize msz = [msg sizeWithAttributes:emptyAttrs];
        [msg drawAtPoint:NSMakePoint(floor(NSMidX(b) - msz.width * 0.5), NSMaxY(badgeRect) + 12.0)
          withAttributes:emptyAttrs];
        [NSGraphicsContext restoreGraphicsState];
        return;
    }

    CGFloat pad = 14.0;
    CGFloat innerW = MAX(40.0, NSWidth(b) - 2.0 * pad);
    CGFloat metaReserve = 118.0;
    CGFloat stageH = MAX(80.0, MIN(224.0, NSHeight(b) - pad - metaReserve));
    NSRect stageRect = R(pad, pad, innerW, stageH);

    if (_kind == LMFilePreviewImage && _previewImage) {
        pill(stageRect, 6.0, p.surfaceAltBg, p.border, YES);
        NSRect avail = NSInsetRect(stageRect, 8.0, 8.0);
        NSSize imgSz = [_previewImage size];
        if (imgSz.width > 0.5 && imgSz.height > 0.5 && !NSIsEmptyRect(avail)) {
            CGFloat scale = MIN(1.0, MIN(NSWidth(avail) / imgSz.width, NSHeight(avail) / imgSz.height));
            CGFloat dw = MAX(1.0, round(imgSz.width * scale));
            CGFloat dh = MAX(1.0, round(imgSz.height * scale));
            NSRect imgRect = R(round(NSMidX(avail) - dw * 0.5),
                               round(NSMidY(avail) - dh * 0.5), dw, dh);
            pillOpt(imgRect, 2.0, p.canvas, 0);
            [NSGraphicsContext saveGraphicsState];
            [[NSGraphicsContext currentContext] setImageInterpolation:NSImageInterpolationHigh];
            [_previewImage drawInRect:imgRect
                             fromRect:NSZeroRect
                            operation:NSCompositeSourceOver
                             fraction:1.0
                       respectFlipped:YES
                                hints:nil];
            [NSGraphicsContext restoreGraphicsState];
            NSBezierPath *hairline = [NSBezierPath bezierPathWithRect:NSInsetRect(imgRect, -0.5, -0.5)];
            [hairline setLineWidth:1.0];
            [rgb(LMMixHex(p.border, p.outline, 0.32)) setStroke];
            [hairline stroke];
        }
    } else if (_kind == LMFilePreviewText) {
        pill(stageRect, 6.0, p.canvas, p.border, YES);
        NSRect paperIn = NSInsetRect(stageRect, 9.0, 8.0);
        if (![_textSnippet length]) {
            NSFont *ef = LMFontWeight(11.5, LMTypeRegularWeight);
            NSDictionary *ea = [NSDictionary dictionaryWithObjectsAndKeys:
                ef, NSFontAttributeName, rgb(p.muted), NSForegroundColorAttributeName, nil];
            NSString *em = @"Empty file";
            NSSize esz = [em sizeWithAttributes:ea];
            [em drawAtPoint:NSMakePoint(floor(NSMidX(stageRect) - esz.width * 0.5),
                                        floor(NSMidY(stageRect) - esz.height * 0.5))
             withAttributes:ea];
        } else {
            [NSGraphicsContext saveGraphicsState];
            NSRectClip(paperIn);
            NSFont *mono = LMCodeFont(10.0, NO);
            NSColor *codeInk = [rgb(p.ink) colorWithAlphaComponent:0.85];
            NSDictionary *ca = [NSDictionary dictionaryWithObjectsAndKeys:
                mono, NSFontAttributeName, codeInk, NSForegroundColorAttributeName, nil];
            CGFloat lh = MAX(13.0, ceil([mono defaultLineHeightForFont]) + 1.0);
            NSArray *lines = [_textSnippet componentsSeparatedByString:@"\n"];
            CGFloat ly = NSMinY(paperIn);
            for (NSString *line in lines) {
                if (ly + lh > NSMaxY(paperIn) + 2.0) break;
                [LMFit(line, NSWidth(paperIn), ca) drawAtPoint:NSMakePoint(NSMinX(paperIn), ly) withAttributes:ca];
                ly += lh;
            }
            [NSGraphicsContext restoreGraphicsState];
        }
    } else {
        pill(stageRect, 6.0, p.surfaceAltBg, p.border, YES);
        NSRect iconRect = R(floor(NSMidX(stageRect) - 26.0), floor(NSMidY(stageRect) - 26.0), 52.0, 52.0);
        LMDrawFileIcon(_icon, iconRect);
    }

    CGFloat y = NSMaxY(stageRect) + 12.0;
    NSFont *titleFont = LMFontWeight(13.5, LMTypeSemiBoldWeight);
    y += lmDrawTwoLineFilename(_title ?: @"", pad, y, innerW, titleFont, rgb(p.ink));
    y += 6.0;

    NSFont *metaFont = LMFontWeight(12.0, LMTypeRegularWeight);
    NSDictionary *metaAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
        metaFont, NSFontAttributeName, rgb(p.mutedStrong), NSForegroundColorAttributeName, nil];
    CGFloat metaLineH = ceil([metaFont defaultLineHeightForFont]) + 2.0;

    if ([_badge length]) {
        NSFont *badgeFont = LMFontWeight(10.5, LMTypeSemiBoldWeight);
        NSDictionary *badgeAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            badgeFont, NSFontAttributeName, rgb(p.accentText), NSForegroundColorAttributeName, nil];
        NSSize bsz = [_badge sizeWithAttributes:badgeAttrs];
        CGFloat bw = ceil(bsz.width) + 10.0, bh = 17.0;
        NSRect pillRect = R(pad, y + floor((metaLineH - bh) * 0.5), bw, bh);
        pillOpt(pillRect, 4.0, p.accentSoft, 0);
        [_badge drawAtPoint:NSMakePoint(pad + 5.0, NSMinY(pillRect) + floor((bh - bsz.height) * 0.5))
             withAttributes:badgeAttrs];
        if ([_primaryMeta length]) {
            NSString *tail = [@"· " stringByAppendingString:_primaryMeta];
            CGFloat rx = NSMaxX(pillRect) + 5.0;
            [LMFit(tail, MAX(0.0, pad + innerW - rx), metaAttrs)
                drawAtPoint:NSMakePoint(rx, y) withAttributes:metaAttrs];
        }
        y += metaLineH + 2.0;
    } else if ([_primaryMeta length]) {
        [LMFit(_primaryMeta, innerW, metaAttrs) drawAtPoint:NSMakePoint(pad, y) withAttributes:metaAttrs];
        y += metaLineH + 2.0;
    }

    NSDictionary *subAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
        metaFont, NSFontAttributeName, rgb(p.muted), NSForegroundColorAttributeName, nil];
    if ([_secondaryMeta length] && y + metaLineH <= NSHeight(b) - 10.0) {
        [LMFit(_secondaryMeta, innerW, subAttrs) drawAtPoint:NSMakePoint(pad, y) withAttributes:subAttrs];
        y += metaLineH + 2.0;
    }

    if ([_dateMeta length]) {
        NSFont *dateFont = LMFontWeight(11.5, LMTypeRegularWeight);
        NSDictionary *dateAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            dateFont, NSFontAttributeName, rgb(p.muted), NSForegroundColorAttributeName, nil];
        CGFloat dh = ceil([dateFont defaultLineHeightForFont]) + 2.0;
        if (y + dh <= NSHeight(b) - 6.0)
            [LMFit(_dateMeta, innerW, dateAttrs) drawAtPoint:NSMakePoint(pad, y) withAttributes:dateAttrs];
    }

    [NSGraphicsContext restoreGraphicsState];
}
@end

@interface NSSavePanel (LMPrivateHooks)
- (void)_resetDefaults;
- (void)_setDefaultDirectory;
- (void)_setFileName:(NSString *)filename;
@end

static NSRange lmFilenameStemRange(NSString *filename) {
    if (![filename length]) return NSMakeRange(0, 0);
    NSString *ext = nil;
    NSString *compound = lmCompoundExtensionLower(filename, &ext);
    NSUInteger extLen = [compound length] ? [compound length] : [ext length];
    if (extLen > 0 && [filename length] > extLen + 1)
        return NSMakeRange(0, [filename length] - extLen - 1);
    return NSMakeRange(0, [filename length]);
}

static void layoutFilePanelViews(NSSavePanel *panel, NSBrowser *browser, NSForm *form,
                                 NSButton *ok, LMFilePreviewView *preview) {
    NSView *top = [browser superview], *bottom = [form superview];
    if (!top || !bottom) return;

    NSRect tb = [top bounds];
    CGFloat tx = NSMinX(tb), ty = NSMinY(tb), topW = NSWidth(tb), topH = NSHeight(tb);
    BOOL canPreviewFiles = ![panel isKindOfClass:[NSOpenPanel class]] || [(NSOpenPanel *)panel canChooseFiles];
    if (preview && canPreviewFiles) {
        BOOL showPreview = (topW >= (CGFloat)LMFilePanelPreviewMinWidth);
        if (showPreview) {
            NSRect pFrame = R(tx + topW - 14.0 - LMFilePanelPreviewWidth,
                              ty + 6.0,
                              LMFilePanelPreviewWidth,
                              MAX(40.0, topH - 12.0));
            NSRect bFrame = R(tx + 14.0,
                              ty + 6.0,
                              MAX(176.0, topW - 28.0 - LMFilePanelPreviewWidth - LMFilePanelPreviewGap),
                              MAX(40.0, topH - 12.0));
            [preview setHidden:NO];
            if (!NSEqualRects([preview frame], pFrame))
                [preview setFrame:pFrame];
            [browser setMinColumnWidth:176];
            if (!NSEqualRects([browser frame], bFrame)) {
                [browser setFrame:bFrame];
                [browser tile];
            }
        } else {
            [preview setHidden:YES];
            NSRect bFrame = NSInsetRect(tb, 14.0, 6.0);
            [browser setMinColumnWidth:176];
            if (!NSEqualRects([browser frame], bFrame)) {
                [browser setFrame:bFrame];
                [browser tile];
            }
        }
    } else {
        if (preview) [preview setHidden:YES];
        NSRect area = NSInsetRect(tb, 14.0, 6.0);
        [browser setMinColumnWidth:196];
        if (!NSEqualRects([browser frame], area)) {
            [browser setFrame:area];
            [browser tile];
        }
    }

    NSRect bb = [bottom bounds];
    CGFloat bx = NSMinX(bb), by = NSMinY(bb), w = NSWidth(bb);
    CGFloat fw = MAX(120.0, w - 32.0);
    NSRect formFrame = R(bx + 16.0, by + 40.0, fw, 24.0);
    if (!NSEqualRects([form frame], formFrame) || fabs([form cellSize].width - fw) > 0.5) {
        [form setFrame:formFrame];
        [form setCellSize:NSMakeSize(fw, 24.0)];
        [form setEntryWidth:fw];
        [form calcSize];
        [form setNeedsDisplay:YES];
    }
    NSInteger tags[] = {
        NSFileHandlingPanelHomeButton,
        NSFileHandlingPanelDiskButton,
        NSFileHandlingPanelDiskEjectButton
    };
    for (int i = 0; i < 3; i++) {
        NSButton *b = (NSButton *)[bottom viewWithTag:tags[i]];
        if (!b) continue;
        NSRect bf = R(bx + 14.0 + i * 76.0, by + 6.0, 70.0, 29.0);
        if (!NSEqualRects([b frame], bf)) [b setFrame:bf];
    }

    CGFloat okW = 92.0;
    if (ok && [ok cell]) {
        CGFloat intrinsic = ceil([[ok cell] cellSize].width);
        if (intrinsic > okW) okW = MIN(164.0, intrinsic);
    }
    NSRect okFrame = R(bx + w - 14.0 - okW, by + 6.0, okW, 29.0);
    NSRect cancelFrame = R(NSMinX(okFrame) - 10.0 - 92.0, by + 6.0, 92.0, 29.0);
    NSButton *cancel = (NSButton *)[bottom viewWithTag:NSFileHandlingPanelCancelButton];
    if (cancel && !NSEqualRects([cancel frame], cancelFrame))
        [cancel setFrame:cancelFrame];
    if (ok && !NSEqualRects([ok frame], okFrame))
        [ok setFrame:okFrame];
    (void)panel;
}

static void styleFilePanel(NSSavePanel *panel, NSBrowser *browser, NSForm *form,
                           NSButton *ok, LMFilePreviewView *preview) {
    BOOL isOpen = [panel isKindOfClass:[NSOpenPanel class]];
    NSView *top = [browser superview], *bottom = [form superview];
    for (NSView *v in [top subviews]) {
        if (v != browser && v != preview && ([v isKindOfClass:[NSBox class]] ||
            [v tag] == NSFileHandlingPanelImageButton || [v tag] == NSFileHandlingPanelTitleField))
            [v setHidden:YES];
    }
    [panel setContentMinSize:NSMakeSize(470, 310)];
    [panel setContentSize:isOpen ? NSMakeSize(860, 480) : NSMakeSize(680, 440)];
    [browser setAutoresizingMask:NSViewNotSizable];
    if (preview) [preview setAutoresizingMask:NSViewNotSizable];
    [browser setCellClass:[LMFileCell class]];
    [browser setMaxVisibleColumns:3];
    [form setAutoresizingMask:NSViewNotSizable];
    NSArray *names = [NSArray arrayWithObjects:@"Home", @"Mount", @"Eject", nil];
    NSInteger tags[] = {
        NSFileHandlingPanelHomeButton,
        NSFileHandlingPanelDiskButton,
        NSFileHandlingPanelDiskEjectButton
    };
    for (int i = 0; i < 3; i++) {
        NSButton *b = (NSButton *)[bottom viewWithTag:tags[i]];
        [b setImagePosition:NSNoImage];
        [b setTitle:[names objectAtIndex:i]];
        [b setAutoresizingMask:NSViewMaxXMargin];
    }
    NSButton *cancel = (NSButton *)[bottom viewWithTag:NSFileHandlingPanelCancelButton];
    [cancel setAutoresizingMask:NSViewMinXMargin];
    [ok setAutoresizingMask:NSViewMinXMargin];
    [ok setImagePosition:NSNoImage];
    [ok setTitle:isOpen ? @"Open" : @"Save"];
    [top setPostsFrameChangedNotifications:YES];
    [bottom setPostsFrameChangedNotifications:YES];
    layoutFilePanelViews(panel, browser, form, ok, preview);
}

// ---- The file panel never waits for a disk ------------------------------------
// GNUstep's panel lists a folder, tells files from folders and checks a name
// before saving, all on the main thread. On a drive that is asleep, failing
// or online any of those takes seconds, and the app stops answering while it
// does. Both panels ask through the disk broker instead, show a folder when
// it has answered and say meanwhile what Files says. See the HIG, "Never wait
// for a disk".

@interface NSSavePanel (LMGNUstepPrivate)
- (void)_setDefaultDirectory;
- (void)_updateDefaultDirectory;
- (void)_selectCellName:(NSString *)title;
- (void)_setFileName:(NSString *)name;
- (BOOL)_shouldShowExtension:(NSString *)extension;
- (NSComparisonResult)_compareFilename:(NSString *)n1 with:(NSString *)n2;
- (BOOL)_browser:(NSBrowser *)sender selectCellWithString:(NSString *)title inColumn:(NSInteger)column;
- (void)_setupForDirectory:(NSString *)path file:(NSString *)name;
- (void)_selectText:(id)sender;
@end

@interface NSBrowser (LMGNUstepPrivate)
- (void)_performLoadOfColumn:(NSInteger)column;
@end

static NSString *const LMPanelList = @"panel-list", *const LMPanelKind = @"panel-kind";
static NSString *const LMPanelNames = @"names", *const LMPanelFolders = @"folders", *const LMPanelHidden = @"hidden";

// The panel runs its own modal loop, which the default mode's timers never reach.
static NSArray *lmPanelModes(void) {
    return [NSArray arrayWithObjects:NSDefaultRunLoopMode, NSModalPanelRunLoopMode, NSEventTrackingRunLoopMode, nil];
}

// A path as typed or handed over, tidied without asking the disk about it.
static NSString *lmPanelTidyPath(NSString *path) {
    if (![path length]) return nil;
    path = [path stringByExpandingTildeInPath];
    if (![path isAbsolutePath]) return nil;
    NSMutableArray *kept = [NSMutableArray array];
    for (NSString *part in [path pathComponents]) {
        if ([part isEqual:@"/"] || [part isEqual:@"."] || ![part length]) continue;
        if ([part isEqual:@".."]) { [kept removeLastObject]; continue; }
        [kept addObject:part];
    }
    return [@"/" stringByAppendingString:[kept componentsJoinedByString:@"/"]];
}

static NSString *lmPanelColumnFolder(NSBrowser *browser, NSInteger column) {
    return lmPanelTidyPath([browser pathToColumn:column]) ?: @"/";
}

// One folder for a column: its names, and which of them are folders. The
// folder's own entries say what most of them are. Only a link, or a disk that
// does not say, takes a second question, and a link to nothing is left out.
static id lmPanelListWork(NSString *path, id context, LMDiskAsk *ask) {
    (void)context;
    DIR *dir = opendir([path fileSystemRepresentation]);
    if (!dir) { [ask fail:errno reason:nil]; return nil; }
    NSFileManager *fm = [NSFileManager defaultManager];
    NSMutableArray *names = [NSMutableArray array];
    NSMutableSet *folders = [NSMutableSet set];
    BOOL listsHidden = NO;
    struct dirent *entry;
    errno = 0;
    while (![ask isCancelled] && (entry = readdir(dir))) {
        const char *n = entry->d_name;
        if (n[0] == '.' && (!n[1] || (n[1] == '.' && !n[2]))) continue;
        BOOL folder = entry->d_type == DT_DIR;
        if (entry->d_type == DT_LNK || entry->d_type == DT_UNKNOWN) {
            struct stat st;
            if (fstatat(dirfd(dir), n, &st, 0)) { errno = 0; continue; }
            folder = S_ISDIR(st.st_mode);
        }
        NSString *name = [fm stringWithFileSystemRepresentation:n length:strlen(n)];
        if ([name length]) {
            [names addObject:name];
            if (folder) [folders addObject:name];
            if (!strcmp(n, ".hidden")) listsHidden = YES;
        }
        errno = 0;
    }
    int problem = errno;
    closedir(dir);
    if (problem) { [ask fail:problem reason:nil]; return nil; }
    NSString *hidden = listsHidden ? [NSString stringWithContentsOfFile:[path stringByAppendingPathComponent:@".hidden"]] : nil;
    return [NSDictionary dictionaryWithObjectsAndKeys:names, LMPanelNames, folders, LMPanelFolders,
        hidden ? [hidden componentsSeparatedByString:@"\n"] : [NSArray array], LMPanelHidden, nil];
}

static id lmPanelKindWork(NSString *path, id context, LMDiskAsk *ask) {
    (void)context;
    struct stat st;
    if (stat([path fileSystemRepresentation], &st)) { [ask fail:errno reason:nil]; return nil; }
    return S_ISDIR(st.st_mode) ? @"folder" : @"file";
}

// A panel may start in a folder its place says is one, and in a folder whose
// place has not said yet: the panel goes there and says how the wait stands.
static BOOL lmPanelMayStartIn(NSString *folder) {
    if (![folder length]) return NO;
    LMDiskAsk *ask = [[LMDisk shared] ask:LMPanelKind path:folder context:nil work:lmPanelKindWork];
    return ![ask isFinished] || [[ask answer] isEqual:@"folder"];
}

// Where a panel starts when the app names no folder: where one was last used, then Documents, then Home.
static NSString *lmDefaultFilePanelDirectory(void) {
    NSString *saved = [[NSUserDefaults standardUserDefaults] stringForKey:@"NSDefaultOpenDirectory"];
    if (lmPanelMayStartIn(saved)) return saved;
    const char *envHome = getenv("HOME");
    NSString *home = (envHome && envHome[0] == '/') ? [NSString stringWithUTF8String:envHome] : NSHomeDirectory();
    NSString *documents = [home stringByAppendingPathComponent:@"Documents"];
    if (lmPanelMayStartIn(documents)) return documents;
    if (lmPanelMayStartIn(home)) return home;
    return [[NSFileManager defaultManager] currentDirectoryPath];
}

// Before a name is used for saving: what its folder is, and whether the name
// is taken. context: the file, then the number of this check.
static id lmPanelSaveWork(NSString *folder, id context, LMDiskAsk *ask) {
    struct stat st;
    NSString *is = @"folder";
    if (stat([folder fileSystemRepresentation], &st)) {
        if (errno != ENOENT && errno != ENOTDIR) { [ask fail:errno reason:nil]; return nil; }
        is = @"missing";
    } else if (!S_ISDIR(st.st_mode)) is = @"file";
    BOOL taken = !stat([[context objectAtIndex:0] fileSystemRepresentation], &st);
    return [NSArray arrayWithObjects:is, [NSNumber numberWithBool:taken], nil];
}

static id lmPanelMakeFolderWork(NSString *folder, id context, LMDiskAsk *ask) {
    (void)context;
    if (![[NSFileManager defaultManager] createDirectoryAtPath:folder withIntermediateDirectories:YES
                                                    attributes:nil error:NULL]) {
        [ask fail:EIO reason:nil];
        return nil;
    }
    return @"made";
}

static NSComparisonResult lmPanelCompareNames(id a, id b, void *panel) {
    return [(NSSavePanel *)panel _compareFilename:a with:b];
}

// Over the last column while its folder has not answered, or has refused.
// It is the last subview of that column: GNUstep paints overlapping siblings
// in the order they were added, and a browser asks to be painted again every
// time it paints, so a view beside the browser is painted over at once.
@interface LMPanelWaitView : NSView {
@public
    NSString *heading, *hint;
    NSButton *again, *leave;
    NSProgressIndicator *bar;
}
- (void)say:(NSString *)newHeading hint:(NSString *)newHint again:(BOOL)offerAgain leave:(NSString *)leaveTitle
    working:(BOOL)working;
@end

@implementation LMPanelWaitView
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        bar = [[NSProgressIndicator alloc] initWithFrame:NSZeroRect];
        [bar setStyle:NSProgressIndicatorBarStyle];
        [bar setIndeterminate:YES];
        [bar setHidden:YES];
        [self addSubview:bar];
        NSButton **buttons[] = { &again, &leave };
        for (int i = 0; i < 2; i++) {
            NSButton *button = [[NSButton alloc] initWithFrame:NSZeroRect];
            [button setButtonType:NSMomentaryPushInButton];
            [button setBezelStyle:NSRoundedBezelStyle];
            [button setHidden:YES];
            [self addSubview:button];
            *buttons[i] = button;
        }
        [again setTitle:@"Try Again"];
    }
    return self;
}
- (void)dealloc {
    [heading release]; [hint release];
    [again release]; [leave release]; [bar release];
    [super dealloc];
}
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (NSString *)accessibilityRole { return NSAccessibilityGroupRole; }
- (NSString *)accessibilityLabel { return heading ?: @""; }
- (NSString *)accessibilityValue { return [hint stringByReplacingOccurrencesOfString:@"\n" withString:@" "] ?: @""; }

- (NSDictionary *)attributes:(BOOL)forHeading palette:(LMPalette)p {
    return [NSDictionary dictionaryWithObjectsAndKeys:
        forHeading ? LMFontWeight(13, LMTypeSemiBoldWeight) : LMFont(LMTypeCaptionSize, NO), NSFontAttributeName,
        rgb(forHeading ? p.ink : p.muted), NSForegroundColorAttributeName, nil];
}

- (CGFloat)height:(NSString *)text heading:(BOOL)forHeading width:(CGFloat)width {
    if (![text length]) return 0;
    NSRect box = [text boundingRectWithSize:NSMakeSize(width, 10000) options:NSStringDrawingUsesLineFragmentOrigin
                                 attributes:[self attributes:forHeading palette:LMPaletteCurrent()]];
    return ceil(NSHeight(box)) + 2;
}

- (void)lmArrange {
    NSRect b = [self bounds];
    CGFloat pad = 14, width = MAX(40, NSWidth(b) - 2 * pad);
    [bar setFrame:R(pad, 12, width, 6)];
    CGFloat y = 30 + [self height:heading heading:YES width:width];
    if ([hint length]) y += 6 + [self height:hint heading:NO width:width];
    y += 14;
    CGFloat each = 96, x = pad;
    BOOL stacked = width < 2 * each + 8;
    for (NSButton *button in [NSArray arrayWithObjects:again, leave, nil]) {
        if ([button isHidden]) continue;
        [button setFrame:R(x, y, MIN(each, width), 29)];
        if (stacked) y += 29 + 8; else x += each + 8;
    }
}

- (void)say:(NSString *)newHeading hint:(NSString *)newHint again:(BOOL)offerAgain leave:(NSString *)leaveTitle
    working:(BOOL)working {
    BOOL changed = ![newHeading isEqual:heading];
    // Asked ten times a second while a place is silent: nothing to do when nothing is new.
    if (!changed && (newHint == hint || [newHint isEqual:hint]) && [again isHidden] == !offerAgain &&
        [leave isHidden] == !leaveTitle && (!leaveTitle || [[leave title] isEqual:leaveTitle]) && [bar isHidden] == !working)
        return;
    [heading autorelease]; heading = [newHeading copy];
    [hint autorelease]; hint = [newHint copy];
    [again setHidden:!offerAgain];
    [leave setHidden:!leaveTitle];
    if (leaveTitle) [leave setTitle:leaveTitle];
    [bar setHidden:!working];
    [self lmArrange];
    [self setNeedsDisplay:YES];
    if (changed && [heading length]) NSAccessibilityPostNotificationWithUserInfo(self,
        NSAccessibilityAnnouncementRequestedNotification,
        [NSDictionary dictionaryWithObject:heading forKey:NSAccessibilityAnnouncementKey]);
}

- (void)setFrame:(NSRect)frame {
    [super setFrame:frame];
    [self lmArrange];
}

- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    LMPalette p = LMPaletteCurrent();
    NSRect b = [self bounds];
    [[NSColor windowBackgroundColor] set];
    NSRectFill(b);
    CGFloat pad = 14, width = MAX(40, NSWidth(b) - 2 * pad), y = 30;
    CGFloat h = [self height:heading heading:YES width:width];
    [heading drawInRect:R(pad, y, width, h) withAttributes:[self attributes:YES palette:p]];
    if ([hint length])
        [hint drawInRect:R(pad, y + h + 6, width, [self height:hint heading:NO width:width])
          withAttributes:[self attributes:NO palette:p]];
}
@end

// What one panel is waiting for. Open and Save panels do not share a class
// of their own, so each keeps one of these.
@interface LMPanelWait : NSObject {
@public
    NSSavePanel *panel;            // Not retained. Cleared when the panel goes.
    LMPanelWaitView *view;
    NSMutableDictionary *shown;    // folder of a column to the listing its rows were made from
    NSString *wanted, *wantedFile; // where the app or the person asked to go, until the columns are there
    LMDiskAsk *check;              // Save: the question about the name, while it is out
    SEL checked;                   // what the answer to it is sent to
    NSUInteger checks;             // counts them, so an answer to an earlier one is not acted on
    NSString *typed;               // Open: a whole path typed as the name
    LMDiskAsk *kind;               // what that is, while and after it is asked
    NSTimer *timer;
    CGFloat width;                 // of the panel when the pane was last placed
    BOOL checking, following, loading, walked;
}
- (void)forgetTyped;
- (void)tick:(NSTimer *)sender;
- (void)stop;
@end

@interface NSSavePanel (LMNeverWaits)
- (LMPanelWait *)lmWait;
- (void)lmWatch;
- (void)lmWatchSoon;
- (void)lmFollowWanted;
- (void)lmWant:(NSString *)folder file:(NSString *)file;
- (void)lmFillColumn:(NSInteger)column matrix:(NSMatrix *)matrix;
- (void)lmGoToDirectory:(NSString *)path;
- (void)lmPersonActed:(BOOL)moved;
- (void)lmStartOver;
- (void)lmTyped:(NSString *)text;
- (BOOL)lmTypedWaits;
- (void)lmKeysFromHiddenColumn;
- (void)lmSaveOk:(id)sender;
- (void)lmSaveFinish;
- (BOOL)lmDropped:(id<NSDraggingInfo>)sender;
@end

@implementation LMPanelWait
- (id)init {
    if ((self = [super init])) shown = [NSMutableDictionary new];
    return self;
}
- (void)tick:(NSTimer *)sender {
    (void)sender;
    if (panel && [panel isVisible]) [panel lmWatch];
    else [self stop];
}
- (void)run {
    if (timer) return;
    timer = [[NSTimer timerWithTimeInterval:0.1 target:self selector:@selector(tick:) userInfo:nil repeats:YES] retain];
    for (NSString *mode in lmPanelModes()) [[NSRunLoop currentRunLoop] addTimer:timer forMode:mode];
}
- (void)stop {
    [timer invalidate];
    [timer release]; timer = nil;
}
- (void)forgetTyped {
    DESTROY(typed);
    DESTROY(kind);
}
- (void)dealloc {
    [self stop];
    [self forgetTyped];
    [view removeFromSuperview];
    [view release]; [shown release]; [wanted release]; [wantedFile release]; [check release];
    [super dealloc];
}
@end

@implementation NSSavePanel (LMNeverWaits)
- (LMPanelWait *)lmWait { return nil; }

// A folder package, which the browser shows as a file. NSWorkspace asks the
// disk whether the path is a folder first. The column already knows.
- (BOOL)lmIsPackage:(NSString *)extension {
    if (![extension length]) return NO;
    if ([extension isEqual:@"app"] || [extension isEqual:@"debug"] || [extension isEqual:@"profile"] ||
        [extension isEqual:@"bundle"])
        return YES;
    return [[NSWorkspace sharedWorkspace] getBestAppInRole:nil forExtension:extension] != nil;
}

// The rows of one column, from what its folder last said. A folder that has
// not answered yet shows none, and -lmWatch fills it when the answer comes.
- (void)lmFillColumn:(NSInteger)column matrix:(NSMatrix *)matrix {
    LMPanelWait *w = [self lmWait];
    NSString *folder = lmPanelColumnFolder(_browser, column);
    LMDiskAsk *ask = [[LMDisk shared] known:LMPanelList path:folder];
    if (!w->loading) {
        // Gone to again after it refused: the drive may have been put back, or the network be up.
        if ([ask isFinished] && [ask failureCode]) [[LMDisk shared] forget:folder];
        ask = [[LMDisk shared] ask:LMPanelList path:folder context:nil work:lmPanelListWork];
    }
    NSDictionary *listing = [ask answer];
    [w->shown setObject:listing ?: (id)[NSNull null] forKey:folder];
    [self lmWatchSoon];
    if (!listing) return;
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSSet *folders = [listing objectForKey:LMPanelFolders];
    NSArray *hidden = [listing objectForKey:LMPanelHidden];
    NSString *directory = _directory ?: @"", *wanted = w->wanted ?: @"";
    NSArray *names = [[listing objectForKey:LMPanelNames] sortedArrayUsingFunction:lmPanelCompareNames context:self];
    NSUInteger rows = 0;
    for (NSString *name in names) {
        NSString *path = [folder stringByAppendingPathComponent:name], *extension = [name pathExtension];
        NSString *below = [path stringByAppendingString:@"/"];
        BOOL isFolder = [folders containsObject:name], show = YES;
        // The folder the panel is on or on its way to and its parents are
        // always shown, even when they are hidden or packages or the app's
        // filter would leave them out. An online drive is mounted in a hidden
        // folder, and a document from there is saved there.
        BOOL onTheWay = isFolder && ([directory isEqual:path] || [directory hasPrefix:below] ||
                                     [wanted isEqual:path] || [wanted hasPrefix:below]);
        if (!onTheWay && !_showsHiddenFiles && ([name hasPrefix:@"."] || [hidden containsObject:name])) continue;
        if (!onTheWay) {
            if (isFolder && !_treatsFilePackagesAsDirectories &&
                ([self lmIsPackage:extension] || [_allowedFileTypes containsObject:extension]))
                isFolder = NO;
            if (_delegateHasShowFilenameFilter) show = [_delegate panel:self shouldShowFilename:path];
            if (show && !isFolder) show = [self _shouldShowExtension:extension];
        }
        if (!show) continue;
        if (rows == 0) [matrix addColumn];
        else [matrix insertRow:rows withCells:nil];
        NSBrowserCell *cell = [matrix cellAtRow:rows column:0];
        [cell setStringValue:name];
        [cell setLeaf:!isFolder];
        rows++;
    }
    if (getenv("LUMEN_PANEL_TEST")) NSLog(@"LMPanel: listed %@, %lu shown", folder, (unsigned long)rows);
    [pool release];
}

- (void)lmWatchSoon {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(lmWatch) object:nil];
    [self performSelector:@selector(lmWatch) withObject:nil afterDelay:0 inModes:lmPanelModes()];
}

// Make a column's rows again from an answer that has come, keeping what was
// selected in it and the columns after it.
- (void)lmReloadColumn:(NSInteger)column {
    LMPanelWait *w = [self lmWait];
    NSMutableArray *selected = [NSMutableArray array];
    for (NSCell *cell in [[_browser matrixInColumn:column] selectedCells]) [selected addObject:[cell stringValue]];
    BOOL last = column == [_browser lastColumn];
    [self lmKeysFromHiddenColumn];
    w->loading = YES;   // The answer is here: this is not the moment to ask again.
    if (last || ![_browser respondsToSelector:@selector(_performLoadOfColumn:)]) [_browser reloadColumn:column];
    else [_browser _performLoadOfColumn:column];
    w->loading = NO;
    NSMatrix *matrix = [_browser matrixInColumn:column];
    BOOL found = NO;
    for (NSInteger row = 0; row < [matrix numberOfRows] && [selected count]; row++) {
        if (![selected containsObject:[[matrix cellAtRow:row column:0] stringValue]]) continue;
        if (!found || [_browser allowsMultipleSelection]) [matrix selectCellAtRow:row column:0];
        if (!found) [matrix scrollCellToVisibleAtRow:row column:0];
        found = YES;
    }
    if (!last && !found) [_browser setLastColumn:column];
    [_browser setNeedsDisplay:YES];
}

// GNUstep takes the keys from a view when it leaves the window. A column
// scrolled out of sight has left it already, so its matrix would be freed
// still holding them, and the next key or reload would reach freed memory.
// Before columns are made again, the panel takes the keys from such a view.
- (void)lmKeysFromHiddenColumn {
    id holder = [self firstResponder];
    if ([holder isKindOfClass:[NSView class]] && [(NSView *)holder window] != self) [self makeFirstResponder:self];
}

// Go as far towards the wanted folder as the folders on the way have answered.
- (void)lmFollowWanted {
    LMPanelWait *w = [self lmWait];
    if (!w->wanted || w->following) return;
    [self lmKeysFromHiddenColumn];
    LMDisk *disk = [LMDisk shared];
    LMDiskAsk *last = [disk known:LMPanelList path:lmPanelColumnFolder(_browser, [_browser lastColumn])];
    // Nothing new since the last step: the column on the way is still unanswered.
    if (w->walked && last && ![last isFinished] && ![last answer]) return;
    w->walked = w->following = YES;
    // A column made before this was asked for leaves a hidden folder on the way out. Make it again.
    for (NSInteger column = 0; column <= [_browser lastColumn]; column++) {
        NSString *folder = lmPanelColumnFolder(_browser, column);
        NSString *below = [folder isEqual:@"/"] ? folder : [folder stringByAppendingString:@"/"];
        if (![w->wanted hasPrefix:below]) break;
        NSString *next = [[[w->wanted substringFromIndex:[below length]] pathComponents] firstObject];
        NSDictionary *listing = [[disk known:LMPanelList path:folder] answer];
        if (![next length] || ![[listing objectForKey:LMPanelFolders] containsObject:next]) continue;
        BOOL there = NO;
        for (NSCell *cell in [[_browser matrixInColumn:column] cells]) there = there || [[cell stringValue] isEqual:next];
        if (!there) [self lmReloadColumn:column];
    }
    NSString *target = w->wantedFile ? [w->wanted stringByAppendingPathComponent:w->wantedFile] : w->wanted;
    BOOL there = [_browser setPath:target];
    NSString *reached = lmPanelColumnFolder(_browser, [_browser lastColumn]);
    last = [disk known:LMPanelList path:reached];
    // There, or as near as it gets: the name is not in a folder that has
    // answered. A folder alone is reached as soon as its column is up.
    BOOL atFolder = [reached isEqual:w->wanted] || [reached hasPrefix:[w->wanted stringByAppendingString:@"/"]];
    BOOL arrived = there || (last && [last isFinished]) || (!w->wantedFile && atFolder);
    // Until then the panel's folder is the one asked for, so running it again goes on from here.
    ASSIGN(_directory, arrived ? reached : w->wanted);
    if (arrived) {
        NSString *file = [[w->wantedFile retain] autorelease];
        DESTROY(w->wanted);
        DESTROY(w->wantedFile);
        if (file) {
            [self _setFileName:file];
            [self _browser:_browser selectCellWithString:[[_browser selectedCell] stringValue]
                  inColumn:[_browser selectedColumn]];
        } else if ([[[_form cellAtIndex:0] stringValue] length]) {
            [self _selectCellName:[[_form cellAtIndex:0] stringValue]];
        }
    }
    w->following = NO;
}

- (void)lmWant:(NSString *)folder file:(NSString *)file {
    LMPanelWait *w = [self lmWait];
    ASSIGN(w->wanted, lmPanelTidyPath(folder));
    ASSIGN(w->wantedFile, [file length] ? file : nil);
    w->walked = NO;
    [self lmFollowWanted];
    [self lmWatchSoon];
}

// -setDirectory: asks whether the path is a folder before going there. When
// the place is late with that, go as far as is known: the columns say the rest.
- (void)lmGoToDirectory:(NSString *)path {
    NSString *folder = lmPanelTidyPath(path);
    if (!folder) return;
    LMDiskAsk *ask = [[LMDisk shared] ask:LMPanelKind path:folder context:nil work:lmPanelKindWork];
    int refused = [ask isFinished] ? [ask failureCode] : 0;
    if (refused && refused != ENOENT && refused != ENOTDIR) {
        // The place refused, which it may not do now: ask it again, and let the column say how that goes.
        [[LMDisk shared] forget:folder];
    } else if ([ask isFinished] && ![[ask answer] isEqual:@"folder"]) return;
    [self lmWant:folder file:nil];
}

// The person did something. A check before saving is about a name they may
// have changed, so it is dropped. When they went somewhere else, so is the
// folder the panel was still on its way to.
- (void)lmPersonActed:(BOOL)moved {
    LMPanelWait *w = [self lmWait];
    if (moved) {
        DESTROY(w->wanted);
        DESTROY(w->wantedFile);
        [w forgetTyped];
    }
    if (w->checking) {
        w->checking = NO;
        DESTROY(w->check);
        [_okButton setEnabled:YES];
    }
    [self lmWatchSoon];
}

// The panel is one object that every Open or Save in the app shows again.
- (void)lmStartOver {
    LMPanelWait *w = [self lmWait];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(lmWatch) object:nil];
    DESTROY(w->wanted);
    DESTROY(w->wantedFile);
    DESTROY(w->check);
    [w forgetTyped];
    w->checking = NO;
    [w->view setHidden:YES];
    [w stop];
}

// Only an Open panel has to know what a typed path is. Saving asks when it is time to save.
- (void)lmTyped:(NSString *)text { (void)text; }
- (BOOL)lmTypedWaits { return NO; }

- (void)lmWaitAgain:(id)sender {
    (void)sender;
    NSInteger column = [_browser lastColumn];
    [[LMDisk shared] forget:lmPanelColumnFolder(_browser, column)];
    [_browser reloadColumn:column];
    [self lmWatch];
}

- (void)lmWaitLeave:(id)sender {
    (void)sender;
    LMPanelWait *w = [self lmWait];
    BOOL wasChecking = w->checking;
    [self lmPersonActed:YES];
    NSInteger column = [_browser lastColumn];
    if (!wasChecking && column > 0) {
        [[_browser matrixInColumn:column - 1] deselectAllCells];
        [_browser setLastColumn:column - 1];
        ASSIGN(_directory, lmPanelColumnFolder(_browser, column - 1));
    }
    // The keys go to the column gone back to. The browser would hand them to the
    // column of the selection, which may be scrolled out of sight.
    NSMatrix *back = [_browser matrixInColumn:[_browser lastColumn]];
    [self makeFirstResponder:[back window] == self ? (id)back : (id)self];
    [self lmWatch];
}

// Show answers that have come, and say what the last column is waiting for.
- (void)lmWatch {
    LMPanelWait *w = [self lmWait];
    if (!w || w->following) return;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(lmWatch) object:nil];
    LMDisk *disk = [LMDisk shared];
    BOOL pending = NO;
    NSMutableSet *onScreen = [NSMutableSet set];
    for (NSInteger column = 0; column <= [_browser lastColumn]; column++) {
        NSString *folder = lmPanelColumnFolder(_browser, column);
        [onScreen addObject:folder];
        LMDiskAsk *ask = [disk known:LMPanelList path:folder];
        if (!ask) continue;
        if (![ask isFinished]) pending = YES;
        id rows = [w->shown objectForKey:folder], answer = [ask answer] ?: (id)[NSNull null];
        if (rows && ![rows isEqual:answer]) [self lmReloadColumn:column];
    }
    for (NSString *folder in [w->shown allKeys])
        if (![onScreen containsObject:folder]) [w->shown removeObjectForKey:folder];
    [self lmFollowWanted];
    if ([self lmTypedWaits]) pending = YES;

    NSInteger column = [_browser lastColumn];
    NSString *folder = w->checking && w->check ? [w->check path] : lmPanelColumnFolder(_browser, column);
    LMWaitPhase phase = LMWaitReady;
    int failure = 0;
    NSTimeInterval waited = 0;
    if (w->checking && w->check && [w->check isFinished]) {
        // The answer is in. Take it here: a modal loop may not hand it over.
        [self performSelector:w->checked withObject:[[w->check retain] autorelease]];
        return;
    }
    if (w->checking && w->check) {
        waited = [w->check waited];
        phase = LMWaitPhaseAfter(waited);
        pending = YES;
    } else {
        LMDiskAsk *ask = [disk known:LMPanelList path:folder];
        if (ask && ![ask isFinished] && ![ask answer]) {
            waited = [ask waited];
            phase = LMWaitPhaseAfter(waited);
        } else if (ask && [ask isFinished] && [ask failureCode]) {
            phase = LMWaitFailed;
            failure = [ask failureCode];
        }
    }
    if (pending || w->wanted) [w run]; else [w stop];
    if (phase == LMWaitReady || phase == LMWaitQuiet) {
        if (w->view && ![w->view isHidden]) {
            [w->view setHidden:YES];
            if (getenv("LUMEN_PANEL_TEST")) NSLog(@"LMPanel: ready");
        }
        return;
    }
    if (!w->view) {
        w->view = [[LMPanelWaitView alloc] initWithFrame:NSZeroRect];
        [w->view->again setTarget:self];
        [w->view->again setAction:@selector(lmWaitAgain:)];
        [w->view->leave setTarget:self];
        [w->view->leave setAction:@selector(lmWaitLeave:)];
    }
    // A panel made narrower leaves its last column out of sight. What that column says is why
    // nothing else is happening, so it is brought back, once for each width.
    if (w->width != NSWidth([self frame])) {
        w->width = NSWidth([self frame]);
        if (column > [_browser lastVisibleColumn]) [_browser scrollColumnToVisible:column];
    }
    NSView *host = [[_browser matrixInColumn:column] enclosingScrollView] ?: (NSView *)_browser;
    if ([w->view superview] != host || [[host subviews] lastObject] != w->view) {
        [w->view removeFromSuperview];
        [host addSubview:w->view];
    }
    LMWaitReach reach = LMWaitAttached;
    NSString *place = LMWaitPlaceName(folder, &reach), *name = LMWaitNameOf(folder);
    NSString *heading = LMWaitHeading(phase, failure, name, place, YES);
    NSString *hint = LMWaitHint(phase, failure, place, reach, LMWaitAppName(), YES, @"go back");
    NSString *leave = phase == LMWaitOpening || column == 0 ? nil : @"Go Back";
    if (w->checking && w->check) {
        if (phase == LMWaitOpening)
            heading = [NSString stringWithFormat:@"Checking “%@”…", [[self filename] lastPathComponent] ?: name];
        else hint = [NSString stringWithFormat:@"Nothing has been saved yet. %@ is still asking whether the "
            @"name is free.\nYou can wait, stop and save somewhere else, or cancel.", LMWaitAppName()];
        leave = phase == LMWaitOpening ? nil : @"Stop";
    }
    NSRect frame = host == _browser ? [_browser frameOfColumn:column] : [host bounds];
    if (!NSEqualRects(frame, [w->view frame])) [w->view setFrame:frame];
    BOOL wasHidden = [w->view isHidden];
    NSString *said = [[w->view->heading retain] autorelease];
    [w->view say:heading hint:hint again:phase == LMWaitFailed leave:leave working:phase == LMWaitOpening];
    [w->view setHidden:NO];
    if (phase == LMWaitOpening && !LMReducedMotion()) [w->view->bar animate:nil];
    if (getenv("LUMEN_PANEL_TEST") && (wasHidden || ![heading isEqual:said])) {
        // Where the pane and its buttons are, from the top left of the window, for a test's pointer.
        NSRect pane = [w->view convertRect:[w->view bounds] toView:nil];
        NSMutableString *line = [NSMutableString stringWithFormat:@"LMPanel: %@ {%dx%d+%d+%d}", heading,
            (int)NSWidth(pane), (int)NSHeight(pane), (int)NSMinX(pane), (int)(NSHeight([self frame]) - NSMaxY(pane))];
        for (NSButton *button in [NSArray arrayWithObjects:w->view->again, w->view->leave, nil]) {
            if ([button isHidden]) continue;
            NSRect in = [button convertRect:[button bounds] toView:nil];
            [line appendFormat:@" [%@ %d %d]", [button title], (int)NSMidX(in), (int)(NSHeight([self frame]) - NSMidY(in))];
        }
        NSLog(@"%@", line);
    }
}

// Save. GNUstep's own -ok: asks the disk about the folder and the name right
// there. This asks first and goes on when the answer is in, so a drive that
// stops answering leaves the panel alive, and Cancel still cancels.
- (void)lmSaveOk:(id)sender {
    LMPanelWait *w = [self lmWait];
    if (w->checking) return;
    NSMatrix *matrix = [_browser matrixInColumn:[_browser lastColumn]];
    NSBrowserCell *selectedCell = [matrix selectedCell];
    if (selectedCell && ![selectedCell isLeaf]) {
        [[_form cellAtIndex:0] setStringValue:@""];
        [_browser doClick:matrix];
        [_form selectTextAtIndex:0];
        [_form setNeedsDisplay:YES];
        [self lmWatchSoon];
        return;
    }
    ASSIGN(_directory, [_browser pathToColumn:[_browser lastColumn]]);
    NSString *filename = [[_form cellAtIndex:0] stringValue];
    if (![filename isAbsolutePath]) filename = [_directory stringByAppendingPathComponent:filename];
    ASSIGN(_fullFileName, lmPanelTidyPath(filename) ?: filename);
    if (_delegateHasUserEnteredFilename) {
        filename = [_delegate panel:self userEnteredFilename:_fullFileName confirmed:YES];
        if (!filename) return;
        if (![_fullFileName isEqual:filename]) {
            ASSIGN(_directory, [filename stringByDeletingLastPathComponent]);
            ASSIGN(_fullFileName, filename);
            [_browser setPath:_fullFileName];
            [self _setFileName:[_fullFileName lastPathComponent]];
        }
    }
    // Warn when another extension than the document's was typed.
    if (_allowedFileTypes && [_allowedFileTypes indexOfObject:@""] == NSNotFound) {
        NSString *fileType = [_fullFileName pathExtension];
        if ([fileType length] && [_allowedFileTypes indexOfObject:fileType] == NSNotFound) {
            NSString *requiredType = [self requiredFileType], *altType = fileType;
            NSString *message = @"You have used the extension '.%@'.\nThe standard extension is '.%@'.'";
            if (![self allowsOtherFileTypes]) {
                message = @"You cannot save this document with extension '.%@'.\nThe required extension is '.%@'.";
                altType = [fileType stringByAppendingPathExtension:requiredType];
            }
            NSInteger result = NSRunAlertPanel(@"Save", message, [NSString stringWithFormat:@"Use .%@", requiredType],
                @"Cancel", [NSString stringWithFormat:@"Use .%@", altType], fileType, requiredType);
            if (result == NSAlertDefaultReturn)
                filename = [[_fullFileName stringByDeletingPathExtension] stringByAppendingPathExtension:requiredType];
            else if (result == NSAlertOtherReturn)
                filename = altType != fileType ? [_fullFileName stringByAppendingPathExtension:requiredType] : _fullFileName;
            else return;
            if (![filename isEqual:_fullFileName]) {
                ASSIGN(_fullFileName, filename);
                [_browser setPath:_fullFileName];
                [self _setFileName:[_fullFileName lastPathComponent]];
            }
        }
    }
    (void)sender;
    w->checking = YES;
    [_okButton setEnabled:NO];
    NSArray *context = [NSArray arrayWithObjects:[self filename], [NSNumber numberWithUnsignedInteger:++w->checks], nil];
    LMDiskAsk *ask = [[LMDisk shared] carryOut:lmPanelSaveWork path:[_fullFileName stringByDeletingLastPathComponent]
                                       context:context target:self then:@selector(lmSaveChecked:)];
    // A place that answers at once has been through -lmSaveChecked: by now.
    if (w->checking && !w->check) { ASSIGN(w->check, ask); w->checked = @selector(lmSaveChecked:); }
    [self lmWatch];
}

// YES when this answer is to the check the panel is still waiting for.
- (BOOL)lmSaveTakes:(LMDiskAsk *)ask {
    LMPanelWait *w = [self lmWait];
    if (!w->checking || [[ask->context objectAtIndex:1] unsignedIntegerValue] != w->checks) return NO;
    w->checking = NO;
    DESTROY(w->check);
    [_okButton setEnabled:YES];
    [self lmWatch];
    return YES;
}

- (void)lmSaveRefused:(LMDiskAsk *)ask {
    LMWaitReach reach = LMWaitAttached;
    NSString *folder = [ask path], *place = LMWaitPlaceName(folder, &reach);
    NSString *heading = LMWaitHeading(LMWaitFailed, [ask failureCode], LMWaitNameOf(folder), place, YES);
    NSString *hint = LMWaitHint(LMWaitFailed, [ask failureCode], place, reach, LMWaitAppName(), YES, @"cancel");
    NSRunAlertPanel(@"Save", @"%@", @"Dismiss", nil, nil,
        [hint length] ? [NSString stringWithFormat:@"%@. %@", heading, hint] : heading);
}

- (void)lmSaveChecked:(LMDiskAsk *)ask {
    LMPanelWait *w = [self lmWait];
    if (![self lmSaveTakes:ask]) return;
    if ([ask failureCode]) { [self lmSaveRefused:ask]; return; }
    NSString *folder = [ask path], *is = [[ask answer] objectAtIndex:0];
    if ([is isEqual:@"missing"]) {
        if (NSRunAlertPanel(@"Save", @"The directory '%@' does not exist, do you want to create it?",
                            @"Yes", @"No", nil, folder) == NSAlertDefaultReturn) {
            w->checking = YES;
            [_okButton setEnabled:NO];
            NSArray *context = [NSArray arrayWithObjects:[self filename],
                [NSNumber numberWithUnsignedInteger:++w->checks], nil];
            LMDiskAsk *making = [[LMDisk shared] carryOut:lmPanelMakeFolderWork path:folder context:context
                                                   target:self then:@selector(lmSaveFolderMade:)];
            if (w->checking && !w->check) { ASSIGN(w->check, making); w->checked = @selector(lmSaveFolderMade:); }
            [self lmWatch];
            return;
        }
    } else if ([is isEqual:@"file"]) {
        NSRunAlertPanel(@"Save", @"The path '%@' is not a directory.", @"Dismiss", nil, nil, folder);
        return;
    }
    if ([[[ask answer] objectAtIndex:1] boolValue] &&
        NSRunAlertPanel(@"Save", @"The file '%@' in '%@' exists. Replace it?", @"Replace", @"Cancel", nil,
                        [[self filename] lastPathComponent], _directory) != NSAlertDefaultReturn)
        return;
    [self lmSaveFinish];
}

- (void)lmSaveFolderMade:(LMDiskAsk *)ask {
    if (![self lmSaveTakes:ask]) return;
    if ([ask failureCode]) {
        NSRunAlertPanel(@"Save", @"The directory '%@' could not be created.", @"Dismiss", nil, nil, [ask path]);
        return;
    }
    [self lmSaveFinish];
}

- (void)lmSaveFinish {
    if (_delegateHasValidNameFilter && ![_delegate panel:self isValidFilename:[self filename]]) return;
    [self _updateDefaultDirectory];
    [NSApp stopModalWithCode:NSOKButton];
    [_okButton setEnabled:NO];
    [self close];
}

// A file or folder dragged onto the panel.
- (BOOL)lmDropped:(id<NSDraggingInfo>)sender {
    NSPasteboard *pb = [sender draggingPasteboard];
    if (![[pb types] containsObject:NSFilenamesPboardType]) return NO;
    NSString *file = lmPanelTidyPath([[pb propertyListForType:NSFilenamesPboardType] lastObject]);
    if (!file) return NO;
    [self lmPersonActed:YES];
    LMDiskAsk *ask = [[LMDisk shared] ask:LMPanelKind path:file context:nil work:lmPanelKindWork];
    BOOL folder = [ask isFinished] && [[ask answer] isEqual:@"folder"];
    [self lmWant:folder ? file : [file stringByDeletingLastPathComponent] file:folder ? nil : [file lastPathComponent]];
    return YES;
}
@end

// The same in both panels: where GNUstep's own methods would ask the disk.
#define LM_PANEL_NEVER_WAITS \
- (LMPanelWait *)lmWait { \
    if (!_wait) { _wait = [LMPanelWait new]; _wait->panel = self; } \
    return _wait; \
} \
- (void)browser:(NSBrowser *)sender createRowsForColumn:(NSInteger)column inMatrix:(NSMatrix *)matrix { \
    (void)sender; \
    [self lmFillColumn:column matrix:matrix]; \
} \
- (void)setDirectory:(NSString *)path { [self lmGoToDirectory:path]; } \
- (void)_setupForDirectory:(NSString *)path file:(NSString *)name { \
    [self lmKeysFromHiddenColumn]; \
    if (!path && !_directory) [self _setDefaultDirectory]; \
    NSString *folder = [[(path ?: _directory) retain] autorelease]; \
    [super _setupForDirectory:path file:name]; \
    [self lmWant:folder file:name]; \
} \
- (void)_selectText:(id)sender { \
    [self lmPersonActed:YES]; \
    [super _selectText:sender]; \
} \
- (void)controlTextDidChange:(NSNotification *)note { \
    [self lmPersonActed:NO]; \
    [super controlTextDidChange:note]; \
    [self lmTyped:[[[note userInfo] objectForKey:@"NSFieldEditor"] string]]; \
} \
- (void)cancel:(id)sender { \
    [self lmStartOver]; \
    [super cancel:sender]; \
} \
- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender { return [self lmDropped:sender]; }

@class LMOpenPanel;
@interface LMOpenPanelTimerProxy : NSObject {
@public
    LMOpenPanel *panel; // Non-retained owner; cleared synchronously on stop/dealloc.
}
- (void)tick:(NSTimer *)timer;
@end

@interface LMOpenPanel : NSOpenPanel {
    LMFilePreviewView *_previewView;
    LMOpenPanelTimerProxy *_timerProxy;
    NSTimer *_previewTimer;
    NSString *_lastPolledPath;
    BOOL _layingOut;
    LMPanelWait *_wait;
}
- (NSString *)lmResolvedPreviewPath;
- (BOOL)lmKnows:(NSString *)path;
- (void)lmLayoutNow;
- (void)lmRefreshPreview;
- (void)lmStartPreviewTimer;
- (void)lmStopPreviewTimer;
- (LMFilePreviewView *)lmPreviewView;
@end

@implementation LMOpenPanelTimerProxy
- (void)tick:(NSTimer *)timer {
    (void)timer;
    if (!panel) return;
    if (![panel isVisible]) {
        [panel lmStopPreviewTimer];
        return;
    }
    [panel lmRefreshPreview];
}
@end

@interface LMSavePanel : NSSavePanel {
    BOOL _layingOut;
    LMPanelWait *_wait;
}
- (void)lmLayoutNow;
@end

@implementation LMOpenPanel
LM_PANEL_NEVER_WAITS

- (id)init {
    if ((self = [super init])) {
        NSView *top = [_browser superview], *bottom = [_form superview];
        _previewView = [[LMFilePreviewView alloc] initWithFrame:NSZeroRect];
        [top addSubview:_previewView];
        styleFilePanel(self, _browser, _form, _okButton, _previewView);
        _originalSize = [[self contentView] frame].size;
        _originalMinSize = [self minSize];
        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        [nc addObserver:self selector:@selector(lmFrameChanged:)
                   name:NSViewFrameDidChangeNotification object:top];
        [nc addObserver:self selector:@selector(lmFrameChanged:)
                   name:NSViewFrameDidChangeNotification object:bottom];
        [nc addObserver:self selector:@selector(lmFrameChanged:)
                   name:NSWindowDidResizeNotification object:self];
        [nc addObserver:self selector:@selector(lmWindowWillClose:)
                   name:NSWindowWillCloseNotification object:self];
        [nc addObserver:self selector:@selector(lmWindowDidBecomeKey:)
                   name:NSWindowDidBecomeKeyNotification object:self];
        [nc addObserver:self selector:@selector(lmAppearanceChanged:)
                   name:LMAppearanceDidChangeNotification object:nil];
    }
    return self;
}

- (void)dealloc {
    [self lmStopPreviewTimer];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    if (_wait) _wait->panel = nil;
    [_wait release];
    [_lastPolledPath release];
    [_previewView release];
    [super dealloc];
}

- (LMFilePreviewView *)lmPreviewView {
    return _previewView;
}

- (void)_setDefaultDirectory {
    NSString *dir = lmDefaultFilePanelDirectory();
    if (_directory != dir) {
        [_directory release];
        _directory = [dir copy];
    }
}

- (void)_resetDefaults {
    [self lmKeysFromHiddenColumn];
    [super _resetDefaults];
    [self lmStartOver];
    [_okButton setTitle:@"Open"];
    [_lastPolledPath release]; _lastPolledPath = nil;
    [_previewView invalidateStatCache];
    NSSize target = [self canChooseFiles] ? NSMakeSize(860, 480) : NSMakeSize(680, 440);
    if (!NSEqualSizes([[self contentView] frame].size, target))
        [self setContentSize:target];
    _originalSize = [[self contentView] frame].size;
    [self lmLayoutNow];
}

- (void)setCanChooseFiles:(BOOL)flag {
    BOOL prev = [self canChooseFiles];
    [super setCanChooseFiles:flag];
    if (prev != flag) {
        NSSize target = flag ? NSMakeSize(860, 480) : NSMakeSize(680, 440);
        [self setContentSize:target];
        _originalSize = [[self contentView] frame].size;
        [self lmLayoutNow];
    }
}

- (void)lmLayoutNow {
    if (_layingOut) return;
    _layingOut = YES;
    layoutFilePanelViews(self, _browser, _form, _okButton, _previewView);
    _layingOut = NO;
    if (_wait) [self lmWatchSoon];
}

- (void)lmFrameChanged:(NSNotification *)note {
    (void)note;
    [self lmLayoutNow];
}

- (void)lmAppearanceChanged:(NSNotification *)note {
    (void)note;
    if (![[self backgroundColor] isEqual:[NSColor windowBackgroundColor]])
        [self setBackgroundColor:[NSColor windowBackgroundColor]];
    [_previewView setNeedsDisplay:YES];
}

// GNUstep looks for what is typed among the rows, where a whole path never is,
// and so leaves Open disabled. The disk says what the path is, off the main thread.
- (void)lmTyped:(NSString *)text {
    LMPanelWait *w = [self lmWait];
    [w forgetTyped];
    text = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![text hasPrefix:@"/"] && ![text hasPrefix:@"~"]) return;
    ASSIGN(w->typed, lmPanelTidyPath(text));
    if (w->typed) ASSIGN(w->kind, [[LMDisk shared] ask:LMPanelKind path:w->typed context:nil work:lmPanelKindWork]);
    [self lmTypedWaits];
}

- (BOOL)lmTypedWaits {
    LMPanelWait *w = [self lmWait];
    if (!w->typed) return NO;
    BOOL may = [[w->kind answer] isEqual:@"folder"];
    if ([[w->kind answer] isEqual:@"file"])
        may = [self _shouldShowExtension:[w->typed pathExtension]] &&
            (!_delegateHasShowFilenameFilter || [_delegate panel:self shouldShowFilename:w->typed]);
    [_okButton setEnabled:may];
    return ![w->kind isFinished];
}

- (NSArray *)filenames {
    LMPanelWait *w = [self lmWait];
    return [w->kind answer] ? [NSArray arrayWithObject:w->typed] : [super filenames];
}

- (void)ok:(id)sender {
    LMPanelWait *w = [self lmWait];
    if (!w->typed) { [super ok:sender]; return; }
    BOOL folder = [[w->kind answer] isEqual:@"folder"];
    if (folder && ![self canChooseDirectories]) {
        // As with a folder's row, Open goes into it.
        NSString *path = [[w->typed retain] autorelease];
        [self lmPersonActed:YES];
        [[_form cellAtIndex:0] setStringValue:@""];
        [self lmWant:path file:nil];
        [_form selectTextAtIndex:0];
        [_okButton setEnabled:NO];
        return;
    }
    ASSIGN(_directory, folder ? w->typed : [w->typed stringByDeletingLastPathComponent]);
    ASSIGN(_fullFileName, w->typed);
    [self lmSaveFinish];
}

- (NSString *)lmResolvedPreviewPath {
    if (!_browser) return nil;
    LMPanelWait *w = [self lmWait];
    if ([w->kind answer]) return w->typed;
    NSString *dirPath = lmNormalizeFilePanelPath([self directory]);
    NSString *formText = [[[_form cellAtIndex:0] stringValue]
        stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];

    NSString *bPath = nil;
    NSInteger selCol = [_browser selectedColumn];
    if (selCol >= 0) {
        NSArray *cells = [_browser selectedCells];
        NSCell *cell = [cells count] ? [cells lastObject] : [_browser selectedCellInColumn:selCol];
        NSString *title = [cell stringValue];
        if ([title length]) {
            NSString *prefix = [_browser pathToColumn:selCol];
            if (![prefix length]) prefix = @"/";
            bPath = [prefix stringByAppendingPathComponent:title];
        }
    }
    if (![bPath length]) bPath = [_browser path];
    bPath = lmNormalizeFilePanelPath(bPath);

    if ([bPath length]) {
        if (!dirPath || ![bPath isEqualToString:dirPath])
            return bPath;
        if ([formText length]) {
            if ([formText isEqualToString:[dirPath lastPathComponent]])
                return bPath;
            NSString *typed = [formText hasPrefix:@"/"]
                ? lmNormalizeFilePanelPath(formText)
                : lmNormalizeFilePanelPath([dirPath stringByAppendingPathComponent:formText]);
            if ([self lmKnows:typed]) return typed;
        }
        return nil;
    }

    if ([formText length]) {
        NSString *typed = [formText hasPrefix:@"/"]
            ? lmNormalizeFilePanelPath(formText)
            : ([dirPath length] ? lmNormalizeFilePanelPath([dirPath stringByAppendingPathComponent:formText]) : nil);
        if ([self lmKnows:typed]) return typed;
    }
    return nil;
}

// Whether a typed name is a file or folder, from what its folder has already
// said. The preview asks many times a second, so it never asks the disk here.
- (BOOL)lmKnows:(NSString *)path {
    if (![path length]) return NO;
    LMDiskAsk *kind = [[LMDisk shared] known:LMPanelKind path:path];
    if (kind && [kind isFinished] && [kind answer]) return YES;
    NSDictionary *listing = [[[LMDisk shared] known:LMPanelList path:[path stringByDeletingLastPathComponent]] answer];
    return [[listing objectForKey:LMPanelNames] containsObject:[path lastPathComponent]];
}

- (void)lmRefreshPreview {
    if (!_previewView || [_previewView isHidden]) return;
    NSString *next = [self lmResolvedPreviewPath];
    if ((next == nil && _lastPolledPath == nil) ||
        (next != nil && _lastPolledPath != nil && [next isEqualToString:_lastPolledPath])) {
        [_previewView lmPoll];
        return;
    }
    [_lastPolledPath release];
    _lastPolledPath = [next copy];
    [_previewView setPreviewPath:next];
}

- (void)lmStartPreviewTimer {
    [self lmLayoutNow];
    [_lastPolledPath release];
    _lastPolledPath = nil;
    [_previewView invalidateStatCache];
    [self lmRefreshPreview];
    if (_previewTimer) return;
    _timerProxy = [[LMOpenPanelTimerProxy alloc] init];
    _timerProxy->panel = self;
    _previewTimer = [[NSTimer timerWithTimeInterval:0.09
                                             target:_timerProxy
                                           selector:@selector(tick:)
                                           userInfo:nil
                                            repeats:YES] retain];
    NSRunLoop *rl = [NSRunLoop currentRunLoop];
    [rl addTimer:_previewTimer forMode:NSDefaultRunLoopMode];
    [rl addTimer:_previewTimer forMode:NSRunLoopCommonModes];
    [rl addTimer:_previewTimer forMode:NSModalPanelRunLoopMode];
    [rl addTimer:_previewTimer forMode:NSEventTrackingRunLoopMode];
}

- (void)lmStopPreviewTimer {
    if (_timerProxy) {
        _timerProxy->panel = nil;
        [_timerProxy release];
        _timerProxy = nil;
    }
    if (_previewTimer) {
        [_previewTimer invalidate];
        [_previewTimer release];
        _previewTimer = nil;
    }
}

- (void)orderWindow:(NSWindowOrderingMode)place relativeTo:(NSInteger)otherWin {
    if (place != NSWindowOut)
        [self lmLayoutNow];
    [super orderWindow:place relativeTo:otherWin];
    if (place == NSWindowOut || ![self isVisible])
        [self lmStopPreviewTimer];
    else
        [self lmStartPreviewTimer];
}

- (void)lmWindowDidBecomeKey:(NSNotification *)note {
    (void)note;
    if ([self isVisible]) [self lmStartPreviewTimer];
}

- (void)lmWindowWillClose:(NSNotification *)note {
    (void)note;
    [self lmStopPreviewTimer];
}
@end

@implementation LMSavePanel
LM_PANEL_NEVER_WAITS

- (void)ok:(id)sender {
    // Nothing in the tree gives the panel a block to call. One that does keeps GNUstep's own way.
    if (_completionHandler) [super ok:sender];
    else [self lmSaveOk:sender];
}

- (id)init {
    if ((self = [super init])) {
        NSView *top = [_browser superview], *bottom = [_form superview];
        styleFilePanel(self, _browser, _form, _okButton, nil);
        _originalSize = [[self contentView] frame].size;
        _originalMinSize = [self minSize];
        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        [nc addObserver:self selector:@selector(lmFrameChanged:)
                   name:NSViewFrameDidChangeNotification object:top];
        [nc addObserver:self selector:@selector(lmFrameChanged:)
                   name:NSViewFrameDidChangeNotification object:bottom];
        [nc addObserver:self selector:@selector(lmFrameChanged:)
                   name:NSWindowDidResizeNotification object:self];
        [nc addObserver:self selector:@selector(lmAppearanceChanged:)
                   name:LMAppearanceDidChangeNotification object:nil];
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    if (_wait) _wait->panel = nil;
    [_wait release];
    [super dealloc];
}

- (void)_setDefaultDirectory {
    NSString *dir = lmDefaultFilePanelDirectory();
    if (_directory != dir) {
        [_directory release];
        _directory = [dir copy];
    }
}

- (void)_resetDefaults {
    [self lmKeysFromHiddenColumn];
    [super _resetDefaults];
    [self lmStartOver];
    [_okButton setTitle:@"Save"];
    [self lmLayoutNow];
}

- (void)lmSelectFilenameStem {
    if (!_form) return;
    NSText *editor = [_form currentEditor];
    if (!editor && [self isVisible]) {
        [_form selectTextAtIndex:0];
        editor = [_form currentEditor];
    }
    if (!editor) return;
    NSString *s = [editor string] ?: @"";
    NSUInteger len = [s length];
    if (!len) return;
    NSRange full = NSMakeRange(0, len);
    if (!NSEqualRanges([editor selectedRange], full)) return;
    NSRange stem = lmFilenameStemRange(s);
    if (!NSEqualRanges(stem, full))
        [editor setSelectedRange:stem];
}

- (void)_setFileName:(NSString *)filename {
    [super _setFileName:filename];
    [self lmSelectFilenameStem];
}

- (void)lmLayoutNow {
    if (_layingOut) return;
    _layingOut = YES;
    layoutFilePanelViews(self, _browser, _form, _okButton, nil);
    _layingOut = NO;
    if (_wait) [self lmWatchSoon];
}

- (void)lmFrameChanged:(NSNotification *)note {
    (void)note;
    [self lmLayoutNow];
}

- (void)lmAppearanceChanged:(NSNotification *)note {
    (void)note;
    if (![[self backgroundColor] isEqual:[NSColor windowBackgroundColor]])
        [self setBackgroundColor:[NSColor windowBackgroundColor]];
}

- (void)orderWindow:(NSWindowOrderingMode)place relativeTo:(NSInteger)otherWin {
    BOOL wasVisible = [self isVisible];
    if (place != NSWindowOut)
        [self lmLayoutNow];
    [super orderWindow:place relativeTo:otherWin];
    if (!wasVisible && place != NSWindowOut && [self isVisible])
        [self lmSelectFilenameStem];
}
@end

// Keep GNUstep's native font list, selection callbacks and custom font filtering.
@interface LMFontRow : NSBrowserCell
@end
@implementation LMFontRow
- (NSSize)cellSize {
    NSSize size = [super cellSize];
    size.height = MAX(LMSizeRow,size.height);
    return size;
}
- (void)drawWithFrame:(NSRect)frame inView:(NSView *)view {
    LMPalette p = LMPaletteCurrent();
    BOOL selected = [self isHighlighted] || [self state] == NSOnState;
    if (selected) selection(NSInsetRect(frame,2,1), view, p.controlBg, &p);
    NSFont *font = LMFontWeight(13, selected ? LMTypeSemiBoldWeight : LMTypeRegularWeight);
    NSMutableParagraphStyle *style = [[[NSMutableParagraphStyle alloc] init] autorelease];
    [style setLineBreakMode:NSLineBreakByTruncatingTail];
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:font,NSFontAttributeName,
        rgb(p.ink),NSForegroundColorAttributeName,style,NSParagraphStyleAttributeName,nil];
    CGFloat h = [font defaultLineHeightForFont];
    [[self stringValue] drawInRect:R(NSMinX(frame)+9,floor(NSMidY(frame)-h/2),MAX(0,NSWidth(frame)-16),h+2)
                   withAttributes:attrs];
}
@end

@interface NSFontPanel (LumenPanel)
- (void)lmStyleFonts;
@end
@implementation NSFontPanel (LumenPanel)
- (void)lmStyleFonts {
    NSFontPanel *panel = self;
    NSView *content = [panel contentView];
    NSButton *apply = (NSButton *)[content viewWithTag:NSFPSetButton];
    if (!apply) return;
    [panel setContentMinSize:NSMakeSize(430,300)];
    [panel setContentSize:NSMakeSize(560,390)];
    _originalSize = [content frame].size;
    _originalMinSize = [panel minSize];
    NSInteger tags[] = {NSFPFamilyBrowser,NSFPFaceBrowser,NSFPSizeBrowser};
    for (int i=0;i<3;i++) {
        NSBrowser *list = (NSBrowser *)[content viewWithTag:tags[i]];
        [list setCellClass:[LMFontRow class]];
        [list loadColumnZero];
    }
    CGFloat x = NSWidth([[apply superview] bounds])-100;
    for (NSView *view in [[apply superview] subviews]) {
        if (![view isKindOfClass:[NSButton class]]) continue;
        NSButton *b = (NSButton *)view;
        if (sel_isEqual([b action],@selector(characterPanel:))) {
            [b setTitle:@"Characters"];
            [b setFrame:R(10,5,106,30)];
        } else if ([b tag] == NSFPSetButton) {
            [b setImagePosition:NSNoImage];
            [b setTitle:@"Apply"];
            [b setFrame:R(x,5,90,30)];
        } else if ([b tag] == NSFPPreviewButton) [b setFrame:R(x-98,5,90,30)];
        else if ([b tag] == NSFPRevertButton) [b setFrame:R(x-196,5,90,30)];
    }
}
@end

@interface LMHexField : NSTextField {
    pid_t sample;
    NSFileHandle *sampleOutput;
    NSButton *sampleButton;
}
- (void)cancelSample:(NSNotification *)note;
- (void)refresh:(NSNotification *)note;
@end
@implementation LMHexField
- (void)dealloc {
    [self cancelSample:nil];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [super dealloc];
}
- (void)refresh:(NSNotification *)note {
    [self setStringValue:LMHexFromColor([(NSColorPanel *)[self window] color]) ?: @""];
}
- (void)applyHex:(id)sender {
    NSColor *color = LMColorFromHex([self stringValue]);
    if (!color) {
        NSBeep();
        [self refresh:nil];
        return;
    }
    NSColorPanel *panel = (NSColorPanel *)[self window];
    [panel setColor:[color colorWithAlphaComponent:[panel alpha]]];
    [self refresh:nil];
}

// The stock magnifier waits for events from other clients, which Wayland
// never delivers. Let the session's capture service own the pointer grab.
- (void)cancelSample:(NSNotification *)note {
    if (!sample) return;
    [[NSNotificationCenter defaultCenter] removeObserver:self
        name:NSFileHandleReadToEndOfFileCompletionNotification object:sampleOutput];
    if ([note object] != sampleOutput)
        kill(sample, SIGTERM);
    while (waitpid(sample, NULL, 0)<0 && errno==EINTR) {}
    sample = 0;
    [sampleOutput release]; sampleOutput = nil;
    [sampleButton setEnabled:YES];
    [sampleButton release]; sampleButton = nil;
}
- (void)sampleDone:(NSNotification *)note {
    NSColorPanel *panel = (NSColorPanel *)[self window];
    NSData *data = [[note userInfo] objectForKey:NSFileHandleNotificationDataItem];
    NSDictionary *reply = [data length] ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
    NSButton *button = [[sampleButton retain] autorelease];
    [self cancelSample:note];
    if (![panel isVisible]) return;
    NSColor *color = LMColorFromHex([reply objectForKey:@"color"]);
    if (color) [panel setColor:[color colorWithAlphaComponent:[panel alpha]]];
    else if (![[reply objectForKey:@"cancelled"] boolValue]) {
        [button setTitle:@"Retry"];
        [button setToolTip:[reply objectForKey:@"error"] ?: @"Screen sampling unavailable"];
        NSBeep();
    }
}
- (void)pick:(id)sender {
    if (sample) return;
    // Repeated NSTask launches interfere with GNUstep's background reads
    // from stdin (including the Settings service socket). Isolate the child.
    NSPipe *pipe = [NSPipe pipe];
    posix_spawn_file_actions_t actions;
    if (!pipe || posix_spawn_file_actions_init(&actions)) { NSBeep(); return; }
    char *args[] = {"/usr/bin/lumen-capture", "pick-color", "--json", NULL};
    int error = posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        || posix_spawn_file_actions_adddup2(&actions, [[pipe fileHandleForWriting] fileDescriptor], STDOUT_FILENO)
        || posix_spawn_file_actions_addclosefrom_np(&actions, 3)
        || posix_spawn(&sample, args[0], &actions, NULL, args, environ);
    posix_spawn_file_actions_destroy(&actions);
    [[pipe fileHandleForWriting] closeFile];
    if (error) { sample = 0; NSBeep(); return; }
    sampleButton = [sender retain];
    [sender setTitle:@"Sample"];
    [sender setToolTip:@"Pick a color from the screen"];
    [sender setEnabled:NO];
    sampleOutput = [[pipe fileHandleForReading] retain];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(sampleDone:)
        name:NSFileHandleReadToEndOfFileCompletionNotification object:sampleOutput];
    [sampleOutput readToEndOfFileInBackgroundAndNotify];
}
@end

// Match picker classes rather than assuming plugins load in a fixed order.
@interface NSColorPanel (LumenPanel)
- (void)lmStyleColors;
@end
@implementation NSColorPanel (LumenPanel)
- (void)lmStyleColors {
    if (!_pickerMatrix || !_colorWell) return;
    for (NSView *v in [_topView subviews]) if ([v isKindOfClass:[LMHexField class]]) return;
    [self setContentMinSize:NSMakeSize(324,320)];
    [self setContentSize:NSMakeSize(360,400)];
    CGFloat w = NSWidth([_topView bounds]), y = NSMaxY([_topView bounds])-40;
    LMHexField *hex = [[[LMHexField alloc] initWithFrame:R(w-106,y,96,30)] autorelease];
    if (getenv("WAYLAND_DISPLAY")) {
        [_magnifyButton setTarget:hex];
        [_magnifyButton setAction:@selector(pick:)];
        [_magnifyButton setEnabled:[[NSFileManager defaultManager] isExecutableFileAtPath:@"/usr/bin/lumen-capture"]];
        NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
        [center addObserver:hex selector:@selector(cancelSample:) name:NSWindowWillCloseNotification object:self];
        [center addObserver:hex selector:@selector(cancelSample:) name:NSApplicationWillTerminateNotification object:nil];
    }
    [_magnifyButton setImagePosition:NSNoImage];
    [_magnifyButton setTitle:@"Sample"];
    [_magnifyButton setToolTip:[_magnifyButton isEnabled] ? @"Pick a color from the screen" : @"Requires LumenStep screen capture"];
    [_magnifyButton setFrame:R(10,y,78,30)];
    [_colorWell setFrame:R(96,y,w-210,30)];
    [_colorWell setBordered:YES];
    [hex setAutoresizingMask:NSViewMinXMargin|NSViewMinYMargin];
    [hex setAlignment:NSCenterTextAlignment];
    [hex setFont:LMCodeFont(13, NO)];
    [hex setToolTip:@"Enter a color as #RRGGBB"];
    [hex setTarget:hex];
    [hex setAction:@selector(applyHex:)];
    [_topView addSubview:hex];
    [[NSNotificationCenter defaultCenter] addObserver:hex selector:@selector(refresh:)
        name:NSColorPanelColorDidChangeNotification object:self];
    [hex refresh:nil];
    NSDictionary *labels = [NSDictionary dictionaryWithObjectsAndKeys:@"Wheel",@"GSWheelColorPicker",
        @"Sliders",@"GSStandardColorPicker",@"Named",@"GSNamedColorPicker",nil];
    for (NSButtonCell *cell in [_pickerMatrix cells]) {
        if ((NSUInteger)[cell tag] >= [_pickers count]) continue;
        NSString *label = [labels objectForKey:NSStringFromClass([[_pickers objectAtIndex:[cell tag]] class])];
        if (!label) continue;
        [cell setImagePosition:NSNoImage];
        [cell setTitle:label];
        [cell setAlternateTitle:label];
        [cell setFont:LMFontWeight(13, LMTypeRegularWeight)];
    }
    [_pickerMatrix setIntercellSpacing:NSMakeSize(5,0)];
    [_pickerMatrix setFrame:R(10,y-38,w-20,30)];
    for (NSView *row in [_splitView subviews]) {
        NSUInteger i=0;
        for (NSView *v in [row subviews]) if ([v isKindOfClass:[NSColorWell class]]) {
            [v setFrame:R(10+22*i++,5,18,18)];
        }
    }
}
@end

@interface LumenTheme : GSTheme {
    NSColorList *palette;
    LMAppearance appearance;
    NSDictionary *folio;
    BOOL hasAppearance;
    BOOL active;
    BOOL refreshing;
    NSTimer *watcher;    // Only while a folder cannot be watched.
    int changes;         // The kernel's notes about the files below, or -1.
    struct { int id; char folder[PATH_MAX], name[NAME_MAX + 1]; } watched[4];
}
- (LMPalette)currentPalette;
- (uint32_t)lumenAppearancePacked;
- (uint32_t)lumenRefreshAppearance;
- (void)checkAppearance:(NSTimer *)timer;
- (void)checkTimeZone;
- (void)stopWatcher;
- (void)redrawAllWindows;
@end

// An app may opt into a local appearance, accent seed and tint while keeping
// HIG contrast guarantees through LMPaletteForAppearance. The normal watcher
// and LMAppearanceRefresh() update native controls and headers live.
static LMAppearance applicationAppearance(void) {
    LMAppearance appearance = LMAppearanceReadCached(YES);
    NSUserDefaults *defs = [NSUserDefaults standardUserDefaults];
    NSString *mode = [defs stringForKey:@"LumenApplicationAppearance"];
    if ([mode isEqual:@"Dark"] || [mode isEqual:@"Light"])
        appearance.dark = [mode isEqual:@"Dark"];
    NSString *accentStr = [defs stringForKey:@"LumenApplicationAccent"];
    if ([accentStr isKindOfClass:[NSString class]]) {
        NSString *s = [accentStr stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if ([s hasPrefix:@"#"]) s = [s substringFromIndex:1];
        if ([s length] == 6) {
            unsigned int hex = 0;
            BOOL ok = YES;
            for (NSUInteger i = 0; i < 6; i++) {
                unichar ch = [s characterAtIndex:i];
                int v = ch < 128 ? lmHexVal((unsigned char)ch) : -1;
                if (v < 0) { ok = NO; break; }
                hex = (hex << 4) | (unsigned int)v;
            }
            if (ok) appearance.accent = hex;
        }
    }
    id tintedObj = [defs objectForKey:@"LumenApplicationTinted"];
    if (tintedObj && [tintedObj respondsToSelector:@selector(boolValue)])
        appearance.tinted = [tintedObj boolValue];
    return appearance;
}

// A document renderer can opt in to the standard read-only selection menu.
@interface NSView (LMDocumentSelection)
- (BOOL)lumenSelectableDocument;
- (NSMenu *)lumenTextMenuForEvent:(NSEvent *)event;
- (NSMenu *)lumenContextMenuForEvent:(NSEvent *)event;
- (NSMenu *)lumenDocumentMenuForEvent:(NSEvent *)event;
- (NSRect)lumenContextMenuAnchor;
@end

static BOOL selectableDocument(NSView *view) {
    return [view respondsToSelector:@selector(lumenSelectableDocument)] && [view lumenSelectableDocument];
}

static BOOL ownsTextMenu(NSView *view, Class stock) {
    return [view menu] != [stock defaultMenu] ||
        [view methodForSelector:@selector(menuForEvent:)] != [stock instanceMethodForSelector:@selector(menuForEvent:)] ||
        [view methodForSelector:@selector(rightMouseDown:)] != [stock instanceMethodForSelector:@selector(rightMouseDown:)];
}

// A stock field editor can sit inside a field with an application-owned menu.
static BOOL standardEditor(NSTextView *editor) {
    if (selectableDocument(editor)) return YES;
    if (![editor isKindOfClass:[NSTextView class]] || ![editor isSelectable] ||
        [editor respondsToSelector:@selector(lumenTextMenuForEvent:)]) return NO;
    if ([editor isFieldEditor] && [[editor delegate] isKindOfClass:[NSTextField class]] &&
        ownsTextMenu((id)[editor delegate], [NSTextField class])) return NO;
    return !ownsTextMenu(editor, [NSTextView class]);
}

static BOOL protectedEditor(NSTextView *editor) {
    id field = [editor delegate];
    if ([field isKindOfClass:[NSSecureTextField class]] ||
        ([field isKindOfClass:[NSControl class]] && [[field cell] isKindOfClass:[NSSecureTextFieldCell class]]) ||
        [editor isKindOfClass:NSClassFromString(@"NSSecureTextView")]) return YES;
    for (NSView *v = editor; v; v = [v superview])
        if ([v isKindOfClass:[NSSecureTextField class]]) return YES;
    return NO;
}

// GNUstep stores the moving end in the selection affinity. Its keyboard
// commands use it, but mouse tracking reuses the affinity of the last edit.
static NSUInteger textEnd(NSTextView *editor, BOOL moving) {
    NSRange r = [editor selectedRange];
    return ([editor selectionAffinity] == NSSelectionAffinityUpstream) == moving
        ? r.location : NSMaxRange(r);
}

static NSRect textCaret(NSTextView *editor) {
    NSRect rect = [[editor layoutManager] insertionPointRectForCharacterIndex:textEnd(editor, YES)
                                                          inTextContainer:[editor textContainer]];
    NSPoint origin = [editor textContainerOrigin];
    return NSOffsetRect(rect, origin.x, origin.y);
}

// GNUstep's composed sequences handle surrogate pairs and combining marks
// but split joined emoji. Use Debian's libunistring for extended clusters.
static NSRange textCluster(NSString *string, NSUInteger index) {
    static void (*breaks)(const uint16_t *, size_t, char *);
    static BOOL checked;
    if (!checked) {
        void *lib = dlopen("libunistring.so.5", RTLD_LAZY | RTLD_LOCAL);
        if (lib) breaks = dlsym(lib, "u16_grapheme_breaks");
        checked = YES;
    }
    NSRange cluster = [string rangeOfComposedCharacterSequenceAtIndex:index];
    if (!breaks || [string characterAtIndex:cluster.location] < 128) return cluster;
    NSRange line = [string lineRangeForRange:cluster];
    NSMutableData *storage = [NSMutableData dataWithLength:line.length * (sizeof(unichar)+1)];
    unichar *chars = [storage mutableBytes];
    char *boundary = (char *)(chars + line.length);
    [string getCharacters:chars range:line];
    breaks(chars, line.length, boundary);
    NSUInteger start = index-line.location, end = start+1;
    while (start && !boundary[start]) start--;
    while (end < line.length && !boundary[end]) end++;
    return NSMakeRange(line.location+start, end-start);
}

static NSUInteger textIndexAt(NSTextView *editor, NSPoint p, NSRange selection) {
    NSPoint origin = [editor textContainerOrigin];
    p.x -= origin.x;
    p.y -= origin.y;
    NSLayoutManager *layout = [editor layoutManager];
    NSUInteger length = [[editor string] length];
    if (!length || ([layout extraLineFragmentTextContainer] == [editor textContainer] &&
                    p.y >= NSMinY([layout extraLineFragmentRect]))) return length;
    CGFloat fraction = 0;
    NSUInteger glyph = [layout glyphIndexForPoint:p inTextContainer:[editor textContainer]
                        fractionOfDistanceThroughGlyph:&fraction];
    if (glyph >= [layout numberOfGlyphs]) return length;
    NSUInteger i = [layout characterIndexForGlyphAtIndex:glyph];
    if (i >= length) return length;
    // Both halves of the final selected glyph are inside the highlight.
    if (NSLocationInRange(i, selection) && fraction < 1) return NSNotFound;
    NSRange cluster = textCluster([editor string], i);
    return fraction > .5 && [[editor string] characterAtIndex:i] != '\n'
        ? NSMaxRange(cluster) : cluster.location;
}

static NSUInteger textHit(NSTextView *editor, NSEvent *event, NSRange selection) {
    return textIndexAt(editor, [editor convertPoint:[event locationInWindow] fromView:nil], selection);
}

// GNUstep implements these actions without declaring them in NSResponder.h.
@interface NSTextView (LMSelectionActions)
- (void)moveToBeginningOfDocumentAndModifySelection:(id)sender;
- (void)moveToEndOfDocumentAndModifySelection:(id)sender;
- (void)moveToBeginningOfLineAndModifySelection:(id)sender;
- (void)moveToEndOfLineAndModifySelection:(id)sender;
@end

static BOOL extendText(NSTextView *editor, unichar c, BOOL control) {
    if (c == NSHomeFunctionKey) {
        if (control) [editor moveToBeginningOfDocumentAndModifySelection:nil];
        else [editor moveToBeginningOfLineAndModifySelection:nil];
    } else if (c == NSEndFunctionKey) {
        if (control) [editor moveToEndOfDocumentAndModifySelection:nil];
        else [editor moveToEndOfLineAndModifySelection:nil];
    } else if (!control && c == NSUpArrowFunctionKey) [editor moveUpAndModifySelection:nil];
    else if (!control && c == NSDownArrowFunctionKey) [editor moveDownAndModifySelection:nil];
    else if (c == NSLeftArrowFunctionKey || c == NSRightArrowFunctionKey) {
        BOOL left = c == NSLeftArrowFunctionKey;
        if (control) {
            if (left) [editor moveWordLeftAndModifySelection:nil];
            else [editor moveWordRightAndModifySelection:nil];
            return YES;
        }
        NSParagraphStyle *style = [[editor typingAttributes] objectForKey:NSParagraphStyleAttributeName];
        if ([style baseWritingDirection] == NSWritingDirectionRightToLeft) left = !left;
        NSUInteger anchor = textEnd(editor, NO), end = textEnd(editor, YES);
        NSString *s = [editor string];
        if (left && end) end = textCluster(s, end-1).location;
        if (!left && end < [s length]) end = NSMaxRange(textCluster(s, end));
        [editor setSelectedRange:NSMakeRange(MIN(anchor,end), MAX(anchor,end)-MIN(anchor,end))
                       affinity:end < anchor ? NSSelectionAffinityUpstream : NSSelectionAffinityDownstream
                 stillSelecting:NO];
        [editor scrollRangeToVisible:NSMakeRange(end, 0)];
    } else return NO;
    return YES;
}

// NSTextView otherwise forwards field edits to the window's document
// manager and clears that history on resignation. Keep one per session.
@interface LMFieldUndo : NSUndoManager {
    NSTextView *editor; // Session identity only. The window owns its field editor.
}
+ (void)detach:(NSTextView *)view;
- (void)end:(NSNotification *)note;
@end
@implementation LMFieldUndo
static NSMutableDictionary *fieldHistories;
+ (NSUndoManager *)historyFor:(NSTextView *)view {
    if (![view window] || ![view delegate] || protectedEditor(view)) return nil;
    // GNUstep compares nonretained-object keys by messaging their referents.
    // A field session needs pointer identity, even during editor teardown.
    NSValue *key = [NSValue valueWithPointer:view];
    if (!fieldHistories) fieldHistories = [NSMutableDictionary new];
    LMFieldUndo *history = [fieldHistories objectForKey:key];
    if (!history) {
        history = [[[self alloc] init] autorelease];
        history->editor = view;
        [fieldHistories setObject:history forKey:key];
        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        [nc addObserver:history selector:@selector(end:) name:NSTextDidEndEditingNotification object:view];
        [nc addObserver:history selector:@selector(end:) name:NSWindowWillCloseNotification object:[view window]];
    }
    return history;
}
+ (void)detach:(NSTextView *)view {
    if ([fieldHistories count])
        [[fieldHistories objectForKey:[NSValue valueWithPointer:view]] end:nil];
}
- (void)end:(NSNotification *)note {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [fieldHistories removeObjectForKey:[NSValue valueWithPointer:editor]];
}
@end

@interface LMCopyMark : NSView
@end
@implementation LMCopyMark
- (NSView *)hitTest:(NSPoint)point { return nil; }
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    pillOpt([self bounds], LMRadiusSelection, p.accentFill, 0);
    LMDrawIcon(LMIconCheck, NSInsetRect([self bounds], LMSpace1, LMSpace1), rgb(p.onAccent), NO);
}
@end

// Feedback changes only the selection wash. Restore the exact attributes
// supplied by the client and never compound the tint on repeated Copy.
@interface LMCopyCue : NSObject {
    NSTextView *view;
    NSDictionary *base, *shown;
    NSView *check;
    NSTimer *timer;
    NSTimeInterval started;
}
@end

static LMCopyCue *copyCue;
@implementation LMCopyCue
- (void)stop:(NSNotification *)note {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [check removeFromSuperview];
    [check release];
    if (shown && [view selectedTextAttributes] == shown) {
        [view setSelectedTextAttributes:base];
        [view setNeedsDisplay:YES];
    }
    [shown release];
    [base release];
    [view release];
    copyCue = nil;
    [timer invalidate];
}
- (void)tick:(NSTimer *)sender {
    double t = (LMMotionNow() - started) * 1000 / LMMotionCopyPulse.milliseconds;
    if (t >= 1 || (shown && [view selectedTextAttributes] != shown)) { [self stop:nil]; return; }
    NSColor *color = [base objectForKey:NSBackgroundColorAttributeName] ?: [NSColor selectedTextBackgroundColor];
    LMPalette palette = LMPaletteCurrent();
    // Source-over already includes the resting selection. Add percentage
    // points of accent coverage without compounding the previous tick.
    double rest = palette.dark ? LMAccentSelectionDark : LMAccentSelectionLight;
    double pulse = LMClipboardPulseAlphaIncrement * (1 - LMMotionProgress(LMMotionCopyPulse, t));
    color = [color blendedColorWithFraction:pulse/(1-rest) ofColor:rgb(palette.accent)];
    NSMutableDictionary *attrs = [NSMutableDictionary dictionaryWithDictionary:base];
    [attrs setObject:color forKey:NSBackgroundColorAttributeName];
    [shown release];
    shown = [attrs copy];
    [view setSelectedTextAttributes:shown];
    [view setNeedsDisplay:YES];
}
+ (void)showIn:(NSView *)source anchor:(NSRect)anchor {
    NSTextView *editor = [source isKindOfClass:[NSTextView class]] ? (id)source : nil;
    [copyCue stop:nil];
    LMCopyCue *cue = [[[self alloc] init] autorelease];
    copyCue = cue;
    cue->view = [(id)source retain];
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    for (NSString *name in [NSArray arrayWithObjects:NSTextViewDidChangeSelectionNotification,
                            NSTextDidChangeNotification, NSTextDidEndEditingNotification, nil])
        [nc addObserver:cue selector:@selector(stop:) name:name object:source];
    [nc addObserver:cue selector:@selector(stop:) name:NSWindowWillCloseNotification object:[source window]];
    if (LMReducedMotion() || !editor || !NSIsEmptyRect(anchor)) {
        NSView *host = [[source window] contentView];
        NSRect caret = [host convertRect:editor && NSIsEmptyRect(anchor) ? textCaret(editor) : anchor fromView:source];
        NSRect bounds = [host bounds];
        CGFloat w = LMSizeIcon;
        CGFloat x = MAX(NSMinX(bounds), MIN(NSMinX(caret), NSMaxX(bounds)-w));
        CGFloat y = [host isFlipped] ? NSMaxY(caret) : NSMinY(caret)-w;
        if (y < NSMinY(bounds) || y+w > NSMaxY(bounds))
            y = [host isFlipped] ? NSMinY(caret)-w : NSMaxY(caret);
        cue->check = [[LMCopyMark alloc] initWithFrame:R(x, y, w, w)];
        [host addSubview:cue->check];
        cue->timer = [NSTimer scheduledTimerWithTimeInterval:LMTimeCopyCheck/1000. target:cue
            selector:@selector(stop:) userInfo:nil repeats:NO];
    } else {
        cue->base = [[editor selectedTextAttributes] retain];
        cue->started = LMMotionNow();
        cue->timer = [NSTimer scheduledTimerWithTimeInterval:1./60 target:cue
            selector:@selector(tick:) userInfo:nil repeats:YES];
        [cue tick:nil];
    }
}
@end

static BOOL canEditText(NSTextView *editor, SEL action) {
    if (sel_isEqual(action, @selector(selectAll:))) return [[editor string] length] > 0;
    if (selectableDocument(editor))
        return sel_isEqual(action, @selector(copy:)) && [editor selectedRange].length > 0;
    BOOL paste = sel_isEqual(action, @selector(paste:));
    if (protectedEditor(editor) && !paste) return NO;
    if (sel_isEqual(action, @selector(lumenPasteFromHistory:)))
        return [editor isEditable] && [editor respondsToSelector:action];
    if (paste || sel_isEqual(action, @selector(pasteAsPlainText:))) {
        if (![editor isEditable]) return NO;
        NSArray *types = paste && [editor isRichText] ? [editor readablePasteboardTypes] :
            [NSArray arrayWithObject:NSStringPboardType];
        return [[NSPasteboard generalPasteboard] availableTypeFromArray:types] != nil;
    }
    if (sel_isEqual(action, @selector(copy:))) return [editor selectedRange].length > 0;
    if (![editor isEditable]) return NO;
    if (sel_isEqual(action, @selector(cut:))) return [editor selectedRange].length > 0;
    if (sel_isEqual(action, @selector(undo:))) return [editor allowsUndo] && [[editor undoManager] canUndo];
    if (sel_isEqual(action, @selector(redo:))) return [editor allowsUndo] && [[editor undoManager] canRedo];
    return NO;
}

static void performTextAction(NSTextView *editor, SEL action) {
    if (!canEditText(editor, action)) return;
    if (sel_isEqual(action, @selector(undo:)) || sel_isEqual(action, @selector(redo:))) {
        [editor breakUndoCoalescing];
        if (sel_isEqual(action, @selector(undo:))) [[editor undoManager] undo];
        else [[editor undoManager] redo];
        [editor scrollRangeToVisible:[editor selectedRange]];
    } else [editor performSelector:action withObject:nil];
}

static BOOL textShortcut(NSWindow *window, NSEvent *event) {
    NSUInteger flags = [event modifierFlags];
    BOOL control = (flags & (NSCommandKeyMask | NSControlKeyMask)) != 0;
    BOOL shift = (flags & NSShiftKeyMask) != 0;
    NSTextView *editor = (id)[window firstResponder];
    if (!standardEditor(editor)) return NO;
    BOOL document = selectableDocument(editor);
    if (!document && [editor isFieldEditor] && ![editor allowsUndo] && !protectedEditor(editor))
        [editor setAllowsUndo:YES];
    if ((!control && !shift) || (flags & NSAlternateKeyMask) || (!document && [editor hasMarkedText])) return NO;
    NSString *key = [[event charactersIgnoringModifiers] lowercaseString];
    if (shift && !document && [key length] == 1 && extendText(editor, [key characterAtIndex:0], control)) return YES;
    if (!control) return NO;
    SEL action = NULL;
    if (!shift && [key isEqual:@"a"]) action = @selector(selectAll:);
    if (!shift && [key isEqual:@"c"]) action = @selector(copy:);
    if (!shift && [key isEqual:@"x"]) action = @selector(cut:);
    if ([key isEqual:@"v"]) action = shift ? @selector(pasteAsPlainText:) : @selector(paste:);
    if ([key isEqual:@"z"] && !document && [editor isEditable])
        action = shift ? @selector(redo:) : @selector(undo:);
    if (!action) return NO;
    performTextAction(editor, action);
    return YES;
}

// Keep context menus in the editor's Wayland surface. Each column retains its
// own scroll position, highlight and original AppKit targets for validation.
enum { LMMenuCheck = 26, LMMenuRow = LMSizeTarget, LMMenuRule = 2*LMSpace1 + LMStrokeRule, LMMenuPad = LMSpace1 + LMStrokeRule };
static const NSTimeInterval LMMenuHover = LMTimeSubmenuHover/1000.0,
    LMMenuGrace = LMTimeSubmenuGrace/1000.0;

@interface LMTextMenuPane : NSView {
@public
    NSMenu *menu;
    NSArray *items, *commands, *commandIDs; // commands omits separators
    NSInteger hot;
    CGFloat offset, height;
    BOOL opensLeft;
}
- (void)changed;
@end

@implementation LMTextMenuPane
- (BOOL)isFlipped { return YES; }
- (NSUInteger)lumenTouchScrollAxes {
    return height > NSHeight([self bounds]) ? 1 : 0;
}
- (BOOL)lumenDefersTouchClick { return YES; }
- (BOOL)lumenCanScrollMomentumAtPoint:(NSPoint)point { return [self lumenTouchScrollAxes] != 0; }
- (void)scrollWheel:(NSEvent *)event {
    LMTrackFingerScroll(self,event);
    CGFloat delta = LMScrollIsPrecise(event) ? [event lumenSurfaceDeltaY] : LMMenuRow*[event deltaY];
    if (!delta) return;
    offset = MAX(0, MIN(height-NSHeight([self bounds]), offset-delta));
    hot = -1;
    [self changed];
}
- (void)viewWillMoveToWindow:(NSWindow *)window {
    if (!window) [[self window] lumenForgetScroll:self];
    [super viewWillMoveToWindow:window];
}
- (NSString *)accessibilityRole { return NSAccessibilityMenuRole; }
- (NSArray *)accessibilityChildren { return items; }
- (NSArray *)accessibilitySelectedChildren {
    return hot < 0 ? [NSArray array] : [NSArray arrayWithObject:[items objectAtIndex:hot]];
}
- (void)dealloc {
    [menu release];
    [items release];
    [commands release];
    [commandIDs release];
    [super dealloc];
}
- (void)setItems:(NSArray *)list {
    NSMutableArray *found = [NSMutableArray array];
    for (NSMenuItem *item in list) if (![item isSeparatorItem]) [found addObject:item];
    items = [list copy];
    commands = [found copy];
    commandIDs = [LMAccessibilityMenuItemIDs(found) copy];
}
- (CGFloat)rowY:(NSInteger)index {
    CGFloat y = LMMenuPad - offset;
    for (NSInteger i=0; i<index; i++)
        y += [[items objectAtIndex:i] isSeparatorItem] ? LMMenuRule : LMMenuRow;
    return y;
}
- (NSMenuItem *)enabledItem:(NSInteger)i {
    if (i < 0 || i >= [items count]) return nil;
    NSMenuItem *item = [items objectAtIndex:i];
    return ![item isSeparatorItem] && [item isEnabled] ? item : nil;
}
- (NSInteger)rowAt:(CGFloat)point {
    CGFloat y = LMMenuPad - offset;
    for (NSInteger i=0; i<[items count]; i++) {
        BOOL separator = [[items objectAtIndex:i] isSeparatorItem];
        if (!separator && point >= y && point < y+LMMenuRow) return i;
        y += separator ? LMMenuRule : LMMenuRow;
    }
    return -1;
}
- (void)changed {
    [self setNeedsDisplay:YES];
    [[NSNotificationCenter defaultCenter] postNotificationName:LMAccessibilityCollectionChangedNotification object:self];
}
- (void)highlight:(NSInteger)index reveal:(BOOL)reveal {
    if (hot == index && !reveal) return;
    hot = index;
    if (reveal && hot >= 0) {
        CGFloat y = [self rowY:hot];
        offset += MAX(y+LMMenuRow+LMMenuPad-NSHeight([self bounds]), MIN(0, y-LMMenuPad));
    }
    [self changed];
}
- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    [self changed];
}
static NSString *paneTitle(id owner, NSInteger index) { return [[(LMTextMenuPane *)owner enabledItem:index] title]; }
- (void)step:(NSInteger)step from:(NSInteger)start {
    NSInteger count = [items count];
    for (NSInteger i=0; i<count; ++i) {
        start = (start + step + count) % count;
        if ([self enabledItem:start]) {
            [self highlight:start reveal:YES];
            break;
        }
    }
}
- (NSString *)shortcutFor:(NSMenuItem *)item {
    NSString *desktop=LMMenuDesktopShortcut([item action]);
    if (desktop) return [desktop length] ? desktop : nil;
    NSString *key = [item keyEquivalent];
    if (![key length]) return nil;
    BOOL shift = ![key isEqual:[key lowercaseString]];
    return [(shift ? @"Ctrl+Shift+" : @"Ctrl+") stringByAppendingString:[key uppercaseString]];
}
- (CGFloat)trailingFor:(NSMenuItem *)item {
    if ([item submenu]) return 26;
    NSString *shortcut = [self shortcutFor:item];
    if (!shortcut) return 26;
    NSDictionary *attrs=[NSDictionary dictionaryWithObject:LMFontWeight(LMTypeCaptionSize,LMTypeRegularWeight)
                                                    forKey:NSFontAttributeName];
    return MAX(64,ceil([shortcut sizeWithAttributes:attrs].width)+LMSpace4);
}
// The width that shows every title in full, in the heavier weight of a highlighted row.
- (CGFloat)fittingWidth {
    NSDictionary *attrs = [NSDictionary dictionaryWithObject:LMFontWeight(14, LMTypeMediumWeight) forKey:NSFontAttributeName];
    CGFloat width = 0;
    for (NSMenuItem *item in commands)
        width = MAX(width, ceil([[item title] sizeWithAttributes:attrs].width) + LMMenuCheck + [self trailingFor:item] + LMSpace1);
    return width;
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    NSRect b = [self bounds];
    pill(b, LMRadiusOverlay, p.controlBg, p.border, YES);
    [NSGraphicsContext saveGraphicsState];
    NSRectClip(NSInsetRect(b, 0, LMMenuPad-1));
    CGFloat y = LMMenuPad - offset, w = NSWidth(b);
    NSInteger i = 0;
    for (NSMenuItem *item in items) {
        BOOL selected = hot == i++ && [item isEnabled];
        if ([item isSeparatorItem]) {
            [rgb(p.border) setFill];
            NSRectFill(R(LMSpace3, y+LMSpace1, w-2*LMSpace3, LMStrokeRule));
            y += LMMenuRule;
            continue;
        }
        if (selected) pillOpt(R(LMMenuPad,y,w-2*LMMenuPad,LMMenuRow),
                              LMRadiusSelection, p.accentSoft, 0);
        unsigned int color = [item isEnabled] ? p.ink : p.disabledText;
        CGFloat left = menu ? LMMenuCheck : 15, right = [self trailingFor:item];
        if ([item state] == NSOnState)
            LMDrawIcon(LMIconCheck, R(8, y+(LMMenuRow-14)/2, 14, 14), rgb(color), NO);
        NSString *shortcut = [self shortcutFor:item];
        if ([item submenu]) LMLabel(opensLeft ? @"‹" : @"›", w-22, y+4, 17, 17, NO, color);
        else if (shortcut) {
            unsigned int scColor = selected ? p.ink : [item isEnabled] ? p.muted : p.disabledText;
            LMDrawLabel(shortcut, R(w-right, y+8, right-6, LMTypeCaptionSize+6),
                        LMFontWeight(LMTypeCaptionSize, LMTypeRegularWeight), rgb(scColor));
        }
        LMDrawLabel([item title], R(left, y+6, w-left-right, 14+6),
                    LMFontWeight(14, selected ? LMTypeMediumWeight : LMTypeRegularWeight), rgb(color));
        y += LMMenuRow;
    }
    [NSGraphicsContext restoreGraphicsState];
}
@end

@interface NSView (LMMenuOpenState)
- (void)lumenMenuSetOpen:(BOOL)open;
- (BOOL)lumenTakesKey:(NSEvent *)event;
- (BOOL)lumenWantsPhysicalKeys;
- (BOOL)lumenWantsFunctionKeys;
@end

// A flipped overlay keeps pointer coordinates independent of the host's
// orientation. The editor remains first responder for the whole cascade.
@interface LMTextMenu : NSView {
    NSTextView *editor;
    NSResponder *originalFocus;
    LMTextMenuPane *pending;
    NSInteger pendingRow;
    NSPoint lastPoint;
    LMTypeToFind find;
    BOOL wasTracking, pressed;
}
- (void)open:(NSArray *)commands editor:(NSTextView *)view event:(NSEvent *)event;
- (void)open:(NSArray *)commands editor:(NSTextView *)view event:(NSEvent *)event documentMenu:(NSMenu *)documentMenu;
- (void)trimAfter:(LMTextMenuPane *)pane;
- (void)activate:(LMTextMenuPane *)pane keyboard:(BOOL)keyboard;
- (BOOL)consume:(NSEvent *)event;
@end

static LMTextMenu *activeTextMenu;
@implementation LMTextMenu
- (BOOL)isFlipped { return YES; }
- (void)dealloc {
    if (activeTextMenu == self) activeTextMenu = nil;
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    LMTypeToFindReset(&find);
    [editor release];
    [originalFocus release];
    [super dealloc];
}
- (void)cancelHover {
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    pending = nil;
}
- (void)dismiss:(NSNotification *)notification {
    if (activeTextMenu != self) return;
    activeTextMenu = nil;
    if ([editor respondsToSelector:@selector(lumenMenuSetOpen:)])
        [(NSView *)editor lumenMenuSetOpen:NO];
    if ([originalFocus isKindOfClass:[NSTextView class]] && [[self window] firstResponder] == originalFocus)
        [(NSTextView *)originalFocus updateInsertionPointStateAndRestartTimer:YES];
    [self cancelHover];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [[self window] setAcceptsMouseMovedEvents:wasTracking];
    [NSCursor pop];
    [self removeFromSuperview];
}
- (void)trimAfter:(LMTextMenuPane *)pane {
    [self cancelHover];
    while ([[self subviews] count] && [[self subviews] lastObject] != pane)
        [[[self subviews] lastObject] removeFromSuperview];
}
- (LMTextMenuPane *)addMenu:(NSMenu *)menu commands:(NSArray *)commands at:(NSPoint)point {
    [menu update];
    LMTextMenuPane *pane = [[[LMTextMenuPane alloc] initWithFrame:NSZeroRect] autorelease];
    pane->menu = [menu retain];
    [pane setItems:commands ?: [menu itemArray]];
    pane->hot = -1;
    pane->height = [pane rowY:[pane->items count]] + LMMenuPad;
    NSRect b = NSInsetRect([self bounds], 8, 8);
    BOOL cascade = [[self subviews] count] > 0;
    for (NSMenuItem *item in [menu itemArray]) if ([item submenu]) cascade = YES;
    // A flat menu widens for long titles. Cascading columns share one width so that a child fits beside its parent.
    CGFloat column = cascade ? LMSizeSubmenuColumn : MAX(LMSizeSubmenuColumn, MIN([pane fittingWidth], LMSizeMenuMax));
    CGFloat w = menu ? MIN(column, cascade ? floor(NSWidth(b)/2) : NSWidth(b)) :
        MIN([commands count] > 2 ? LMSizeSubmenuColumn + LMSpace4 : LMSizeTextMenu, NSWidth(b));
    CGFloat h = MIN(pane->height, NSHeight(b));
    CGFloat x = MAX(NSMinX(b), MIN(point.x, NSMaxX(b)-w));
    CGFloat y = MAX(NSMinY(b), MIN(point.y, NSMaxY(b)-h));
    // Reserve a full neighboring column, even for a central click in a
    // compact window. Never shift the parent when a child is revealed.
    BOOL rtl = menu && [editor userInterfaceLayoutDirection] == NSUserInterfaceLayoutDirectionRightToLeft;
    if (![[self subviews] count] && cascade && x-NSMinX(b) < w && NSMaxX(b)-x < 2*w)
        x = rtl ? NSMinX(b)+w : NSMaxX(b)-2*w;
    pane->opensLeft = rtl ? x-NSMinX(b) >= w : NSMaxX(b)-x < 2*w;
    [pane setFrame:R(x,y,w,h)];
    [self addSubview:pane];
    return pane;
}
- (void)open:(NSArray *)commands editor:(NSTextView *)view event:(NSEvent *)event {
    [self open:commands editor:view event:event documentMenu:nil];
}
- (void)open:(NSArray *)commands editor:(NSTextView *)view event:(NSEvent *)event documentMenu:(NSMenu *)documentMenu {
    BOOL context = [view respondsToSelector:@selector(lumenContextMenuForEvent:)];
    NSMenu *menu = documentMenu;
    if (!commands && !menu) {
        menu = context ? [view lumenContextMenuForEvent:event] : [view lumenTextMenuForEvent:event];
        if (![menu numberOfItems]) return;
    }
    NSWindow *window = [view window];
    if (activeTextMenu && activeTextMenu != self) [activeTextMenu dismiss:nil];
    NSView *host = [window contentView];
    editor = [view retain];
    originalFocus = [[window firstResponder] retain];
    [self setFrame:[host bounds]];
    [host addSubview:self];
    activeTextMenu = self;
    if ([editor respondsToSelector:@selector(lumenMenuSetOpen:)])
        [(NSView *)editor lumenMenuSetOpen:YES];
    // GNUstep blinks the caret directly into the window. Suspend it while
    // an overlay borrows input without resigning the field or committing it.
    if ([originalFocus isKindOfClass:[NSTextView class]])
        [(NSTextView *)originalFocus updateInsertionPointStateAndRestartTimer:YES];
    wasTracking = [window acceptsMouseMovedEvents];
    [window setAcceptsMouseMovedEvents:YES];
    [[NSCursor arrowCursor] push];
    NSPoint anchor = [self convertPoint:[event locationInWindow] fromView:nil];
    if ([event type] == NSKeyDown) {
        BOOL document = selectableDocument(view);
        NSRect caret = context && [view respondsToSelector:@selector(lumenContextMenuAnchor)]
            ? [view lumenContextMenuAnchor] : (document || context ? [view visibleRect] : textCaret(view));
        anchor = [self convertPoint:NSMakePoint(NSMinX(caret), document ? NSMinY(caret) : NSMaxY(caret))
                           fromView:view];
    }
    LMTextMenuPane *pane = [self addMenu:menu commands:commands at:anchor];
    if ([event type] == NSKeyDown) [pane step:1 from:-1];
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    for (NSString *name in [NSArray arrayWithObjects:NSWindowDidResignKeyNotification, NSWindowDidResizeNotification,
                             NSWindowWillCloseNotification, nil])
        [nc addObserver:self selector:@selector(dismiss:) name:name object:window];
    [nc addObserver:self selector:@selector(dismiss:) name:NSTextDidEndEditingNotification object:view];
}
- (void)expand:(LMTextMenuPane *)pane keyboard:(BOOL)keyboard {
    NSMenu *submenu = [[pane enabledItem:pane->hot] submenu];
    if (!submenu) return;
    [self trimAfter:pane];
    NSRect frame = [pane frame];
    NSPoint p = NSMakePoint(pane->opensLeft ? NSMinX(frame)-NSWidth(frame) : NSMaxX(frame),
                            NSMinY(frame)+[pane rowY:pane->hot]-LMMenuPad);
    LMTextMenuPane *child = [self addMenu:submenu commands:nil at:p];
    if (keyboard) [child step:1 from:-1];
}
- (void)revealHover:(id)sender {
    LMTextMenuPane *pane = pending;
    if (!pane) return;
    if ([[self window] firstResponder] != originalFocus) { [self dismiss:nil]; return; }
    [self trimAfter:pane];
    [pane highlight:pendingRow reveal:NO];
    [self expand:pane keyboard:NO];
}
- (void)hover:(LMTextMenuPane *)pane row:(NSInteger)row point:(NSPoint)p {
    BOOL hasChild = pane != [[self subviews] lastObject];
    BOOL approaching = NO;
    if (hasChild && NSPointInRect(lastPoint, [pane frame]) && p.x != lastPoint.x) {
        // Project the pointer's path onto the facing edge of the child.
        NSUInteger index = [[self subviews] indexOfObjectIdenticalTo:pane];
        NSRect child = [[[self subviews] objectAtIndex:index+1] frame];
        CGFloat edge = pane->opensLeft ? NSMaxX(child) : NSMinX(child);
        CGFloat t = (edge - p.x) / (p.x - lastPoint.x);
        CGFloat y = p.y + t * (p.y - lastPoint.y);
        approaching = t >= 0 && y >= NSMinY(child) && y <= NSMaxY(child);
    }
    lastPoint = p;
    if (pending == pane && pendingRow == row) return;
    [self cancelHover];
    if (hasChild && (row < 0 || pane->hot == row)) return;
    if (!hasChild) {
        [pane highlight:row reveal:NO];
        if (![[pane enabledItem:row] submenu]) return;
    }
    pending = pane;
    pendingRow = row;
    [self performSelector:@selector(revealHover:) withObject:nil afterDelay:approaching ? LMMenuGrace : LMMenuHover];
}
- (void)activate:(LMTextMenuPane *)pane keyboard:(BOOL)keyboard {
    NSMenuItem *item = [pane enabledItem:pane->hot];
    if (!item) return;
    if ([item submenu]) { [self expand:pane keyboard:keyboard]; return; }
    [pane->menu update];
    if (![item isEnabled]) return;
    [self dismiss:nil];
    if (pane->menu) {
        NSInteger index = [pane->menu indexOfItem:item];
        if (index >= 0) [pane->menu performActionForItemAtIndex:index];
    } else {
        performTextAction(editor, [item action]);
    }
}
- (BOOL)key:(NSEvent *)event {
    [self cancelHover];
    LMTextMenuPane *pane = [[self subviews] lastObject];
    NSString *key = [event charactersIgnoringModifiers];
    unichar c = [key length] ? [key characterAtIndex:0] : 0;
    BOOL typed;
    NSInteger found = LMTypeToFindKey(&find, event, pane->hot, [pane->items count], paneTitle, pane, &typed);
    if (typed) {
        if (found >= 0) [pane highlight:found reveal:YES];
        return YES;
    }
    LMTypeToFindReset(&find);
    if (c == 27 || c == NSLeftArrowFunctionKey || c == NSRightArrowFunctionKey) {
        NSUInteger count = [[self subviews] count];
        LMTextMenuPane *parent = count > 1 ? [[self subviews] objectAtIndex:count-2] : nil;
        BOOL left = c == NSLeftArrowFunctionKey;
        if (parent && (c == 27 || left != parent->opensLeft)) [pane removeFromSuperview];
        else if (c == 27) [self dismiss:nil];
        else if (left == pane->opensLeft) [self expand:pane keyboard:YES];
    } else if (c == NSDownArrowFunctionKey || c == NSUpArrowFunctionKey || c == NSHomeFunctionKey || c == NSEndFunctionKey) {
        NSInteger step = c == NSUpArrowFunctionKey || c == NSEndFunctionKey ? -1 : 1;
        NSInteger from = c == NSHomeFunctionKey || c == NSEndFunctionKey ? -1 : pane->hot;
        [pane step:step from:from < 0 && step < 0 ? 0 : from];
    } else if (c == '\r' || c == ' ') {
        [self activate:pane keyboard:YES];
    } else if (!LMFindText(event) && !LMFindIsBackspace(event)) {
        [self dismiss:nil];
        return NO;
    }
    return YES;
}
- (BOOL)consume:(NSEvent *)event {
    if ([editor window] != [self window] || [[self window] firstResponder] != originalFocus) {
        [self dismiss:nil]; return NO;
    }
    NSEventType type = [event type];
    if (type == NSKeyDown) return [self key:event];
    if (type == NSLeftMouseUp) {
        if (!pressed) return YES;
        pressed = NO;
    }
    if (type == NSLeftMouseDown) lmClearScrollTarget();
    if (type == NSScrollWheel) {
        if (LMScrollIsPrecise(event) && [event lumenIsMomentum]) {
            // The regular momentum dispatcher delivers to the original pane.
            return NO;
        }
        pressed = NO;
        lmClearScrollTarget();
    }
    if (type == NSRightMouseDown) { [self dismiss:nil]; return NO; }
    if (type == NSRightMouseUp) return YES;
    BOOL move = type == NSMouseMoved || type == NSRightMouseDragged || type == NSLeftMouseDragged;
    if (!move && type != NSLeftMouseDown && type != NSLeftMouseUp && type != NSScrollWheel) return NO;
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    for (LMTextMenuPane *pane in [[self subviews] reverseObjectEnumerator]) {
        if ([event window] != [self window] || !NSPointInRect(p, [pane frame])) continue;
        NSInteger row = [pane rowAt:p.y-NSMinY([pane frame])];
        if (move) { [self hover:pane row:row point:p]; return YES; }
        if (type != NSScrollWheel && pane != [[self subviews] lastObject] && pane->hot == row) {
            [self cancelHover];
            return YES;
        }
        [self trimAfter:pane];
        if (type == NSScrollWheel) {
            if ([pane lumenTouchScrollAxes]) [pane scrollWheel:event];
        } else {
            [pane highlight:row reveal:NO];
            if (type == NSLeftMouseDown) pressed = YES;
            else [self activate:pane keyboard:NO];
        }
        return YES;
    }
    [self cancelHover];
    if (type == NSLeftMouseDown || type == NSScrollWheel) [self dismiss:nil];
    return YES;
}
@end

// Assistive technology drives the same highlight and commands as the keyboard.
@interface LMTextMenuPane (Accessible) <LMAccessibleCollection>
@end
@implementation LMTextMenuPane (Accessible)
- (NSString *)accessibilityLabel { return [[menu title] length] ? [menu title] : (menu ? @"Menu" : @"Edit"); }
- (NSArray *)lumenAccessibilityItemIDs { return commandIDs; }
- (NSMenuItem *)lumenAccessibilityMenuItemAtIndex:(NSUInteger)i { return [commands objectAtIndex:i]; }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i { return [[commands objectAtIndex:i] title]; }
- (NSInteger)lumenRowOfCommand:(NSUInteger)i {
    return i < [commands count] ? (NSInteger)[items indexOfObjectIdenticalTo:[commands objectAtIndex:i]] : -1;
}
- (NSRect)lumenAccessibilityFrameAtIndex:(NSUInteger)i {
    NSRect b = NSInsetRect([self bounds], LMMenuPad, LMMenuPad);
    return NSIntersectionRect(b, R(NSMinX(b), [self rowY:[self lumenRowOfCommand:i]], NSWidth(b), LMMenuRow));
}
- (NSUInteger)lumenAccessibilityFocusIndex {
    NSMenuItem *item = [self enabledItem:hot];
    return item ? [commands indexOfObjectIdenticalTo:item] : NSNotFound;
}
- (NSIndexSet *)lumenAccessibilitySelection {
    NSUInteger i = [self lumenAccessibilityFocusIndex];
    return i == NSNotFound ? [NSIndexSet indexSet] : [NSIndexSet indexSetWithIndex:i];
}
- (BOOL)lumenAccessibilityAllowsMultipleSelection { return NO; }
- (BOOL)lumenAccessibilitySetSelection:(NSIndexSet *)indexes {
    if ([indexes count]) return [self lumenAccessibilityFocusAtIndex:[indexes firstIndex]];
    [(LMTextMenu *)[self superview] trimAfter:self];
    [self highlight:-1 reveal:NO];
    return YES;
}
- (BOOL)lumenAccessibilityFocusAtIndex:(NSUInteger)i {
    NSInteger row = [self lumenRowOfCommand:i];
    LMTextMenu *popup = (LMTextMenu *)[self superview];
    if (!popup || ![self enabledItem:row]) return NO;
    [popup trimAfter:self];
    [self highlight:row reveal:YES];
    return YES;
}
- (BOOL)lumenAccessibilityActivateAtIndex:(NSUInteger)i {
    // Activation closes the menu, which can release both views.
    [[self retain] autorelease];
    LMTextMenu *popup = [[(LMTextMenu *)[self superview] retain] autorelease];
    [menu update];
    if (!popup || activeTextMenu != popup || ![self lumenAccessibilityFocusAtIndex:i]) return NO;
    [popup activate:self keyboard:YES];
    return YES;
}
@end

static void addTextItem(NSMutableArray *items, NSTextView *editor, NSString *title, SEL action, NSString *key) {
    NSMenuItem *item = [[[NSMenuItem alloc] initWithTitle:title action:action keyEquivalent:key] autorelease];
    [items addObject:item];
    [item setEnabled:action && canEditText(editor, action)];
}

static BOOL textMenu(NSWindow *window, NSEvent *event) {
    NSView *content = [window contentView];
    NSPoint point = [[content superview] convertPoint:[event locationInWindow] fromView:nil];
    NSView *hit = [event type] == NSKeyDown ? (id)[window firstResponder] : [content hitTest:point];
    // The caption is a drag surface. Keep the caret in the document while
    // its menu borrows input, and fall through for ordinary header clicks.
    if ([event type] == NSRightMouseDown && [hit respondsToSelector:@selector(lumenDocumentMenuForEvent:)]) {
        NSMenu *menu = [(id)hit lumenDocumentMenuForEvent:event];
        if (![menu numberOfItems]) return NO;
        LMTextMenu *popup = [[[LMTextMenu alloc] initWithFrame:NSZeroRect] autorelease];
        [popup open:nil editor:(id)hit event:event documentMenu:menu];
        return YES;
    }
    NSTextView *editor = nil;
    BOOL entering = NO;
    if ([hit respondsToSelector:@selector(lumenContextMenuForEvent:)]) {
        editor = (id)hit;
    } else if ([hit isKindOfClass:[NSTextField class]]) {
        NSTextField *field = (id)hit;
        if (![field isEnabled] || ![field isSelectable] || ownsTextMenu(field, [NSTextField class])) return NO;
        entering = ![field currentEditor];
        if (entering && ![window makeFirstResponder:field]) return NO;
        editor = (id)[field currentEditor];
    } else if ([hit isKindOfClass:[NSTextView class]] || selectableDocument(hit)) {
        editor = (id)hit;
    }
    BOOL custom = [editor respondsToSelector:@selector(lumenTextMenuForEvent:)] ||
                  [editor respondsToSelector:@selector(lumenContextMenuForEvent:)];
    if (!custom && !standardEditor(editor)) return NO;
    if ([window firstResponder] != editor && ![window makeFirstResponder:editor]) return NO;
    LMTextMenu *popup = [[[LMTextMenu alloc] initWithFrame:NSZeroRect] autorelease];
    if (custom) {
        [popup open:nil editor:editor event:event];
        return YES;
    }
    BOOL document = selectableDocument(editor);
    BOOL secure = !document && protectedEditor(editor);
    BOOL editable = !document && [editor isEditable];
    if (editable && !secure && [editor isFieldEditor]) [editor setAllowsUndo:YES];
    if (!document && [event type] == NSRightMouseDown) {
        // Focusing an inactive field can select all its text. Only a
        // selection that existed before the click should survive it.
        NSRange selection = entering ? NSMakeRange(0,0) : [editor selectedRange];
        NSUInteger i = textHit(editor, event, selection);
        if (i != NSNotFound) [editor setSelectedRange:NSMakeRange(i,0)];
    }
    NSMutableArray *menu = [NSMutableArray array];
    if (editable && !secure) {
        addTextItem(menu, editor, @"Undo", @selector(undo:), @"z");
        addTextItem(menu, editor, @"Redo", @selector(redo:), @"Z");
        [menu addObject:[NSMenuItem separatorItem]];
        addTextItem(menu, editor, @"Cut", @selector(cut:), @"x");
    }
    if (!secure) addTextItem(menu, editor, @"Copy", @selector(copy:), @"c");
    if (editable) addTextItem(menu, editor, @"Paste", @selector(paste:), @"v");
    if (editable && !secure) {
        addTextItem(menu, editor, @"Paste as Plain Text", @selector(pasteAsPlainText:), @"V");
        addTextItem(menu, editor, @"Paste from History…", @selector(lumenPasteFromHistory:), @"");
        [menu addObject:[NSMenuItem separatorItem]];
    }
    addTextItem(menu, editor, @"Select All", @selector(selectAll:), @"a");
    [popup open:menu editor:editor event:event];
    return YES;
}

#import "../kit/LumenTouchText.inc"

// Loading the theme explicitly after GNUstep has already activated it can
// make overriddenMethod:for: return the override itself. Keep the initial IMP.
static IMP applicationSendEvent, buttonDrawTitle, buttonDrawImage, buttonCellSize, fieldBackground, fieldSetFont;
static IMP segmentedDrawSegment;
static IMP textMouseDown, textUndoManager, textCopy, textCut, textPaste, textDidMoveToWindow, textShouldDrawInsertionPoint, textBlink;
static IMP scrollViewWheel, scrollViewSetDoc;
static IMP viewOpaqueAncestor, viewDisplayRect, viewDisplayIfNeededInRect, clipViewScrollToPoint, windowSendEvent;

static NSView *lmOpaqueAncestorForRect(NSView *view, NSRect rectInView) {
    NSView *opaque = ((NSView *(*)(id, SEL))viewOpaqueAncestor)(view, @selector(opaqueAncestor));
    if (!opaque || ![view window] || [view isHidden]) return opaque;
    NSRect curRect = NSIntersectionRect(rectInView, [view visibleRect]);
    if (NSIsEmptyRect(curRect)) curRect = NSIntersectionRect(rectInView, [view bounds]);
    if (NSIsEmptyRect(curRect)) return opaque;
    NSView *requiredMin = opaque;
    NSView *cur = view;
    BOOL seenOpaque = (view == opaque);
    while (cur) {
        NSView *parent = [cur superview];
        if (!parent) break;
        if (lmHasVisibleOverlappingLaterSibling(cur, curRect)) requiredMin = parent;
        curRect = NSIntersectionRect([cur convertRect:curRect toView:parent], [parent bounds]);
        if (NSIsEmptyRect(curRect)) break;
        cur = parent;
        if (cur == opaque) seenOpaque = YES;
    }
    if (requiredMin == opaque && seenOpaque) return opaque;
    return ((NSView *(*)(id, SEL))viewOpaqueAncestor)(requiredMin, @selector(opaqueAncestor));
}

static BOOL lmIsLumenUIFont(NSFont *font) {
    if (!font) return YES;
    NSString *name = [font fontName];
    NSString *family = [font familyName];
    // LMFontWeight has no italics to put in its place.
    if ([[NSFontManager sharedFontManager] traitsOfFont:font] & NSItalicFontMask) return NO;
    if ([name hasPrefix:@"GoogleSansFlex-"] || [family isEqual:@"Google Sans Flex"]) return YES;
    NSFont *sys = [NSFont systemFontOfSize:[font pointSize] > 0 ? [font pointSize] : (CGFloat)LMTypeActionSize];
    return sys && family && [family isEqual:[sys familyName]];
}

static int lmFontWeightFromFont(NSFont *font) {
    if (!font) return LMTypeRegularWeight;
    NSString *name = [font fontName] ?: @"";
    if ([name rangeOfString:@"SemiBold" options:NSCaseInsensitiveSearch].location != NSNotFound)
        return LMTypeSemiBoldWeight;
    if ([name rangeOfString:@"Bold" options:NSCaseInsensitiveSearch].location != NSNotFound)
        return LMTypeBoldWeight;
    if ([name rangeOfString:@"Medium" options:NSCaseInsensitiveSearch].location != NSNotFound)
        return LMTypeMediumWeight;
    if (([[NSFontManager sharedFontManager] traitsOfFont:font] & NSBoldFontMask) != 0)
        return LMTypeSemiBoldWeight;
    return LMTypeRegularWeight;
}
// The arrows, which the cell keeps as its item’s image.
@interface NSPopUpButtonCell (LumenArrows)
- (NSImage *)_currentArrowImage;
@end
@implementation LumenTheme
// This theme draws and has no pictures to put together. GNUstep would look for each in every folder of every bundle.
- (GSDrawTiles *)tilesNamed:(NSString *)name state:(GSThemeControlState)state { return nil; }
- (void)lumenOpenMenuFrom:(NSView *)source {
    NSWindow *window = [source window];
    if (!window || ![window makeFirstResponder:source]) return;
    NSEvent *anchor = [NSEvent keyEventWithType:NSKeyDown location:NSZeroPoint modifierFlags:0
        timestamp:0 windowNumber:[window windowNumber] context:nil characters:@"" charactersIgnoringModifiers:@""
        isARepeat:NO keyCode:0];
    LMTextMenu *popup = [[[LMTextMenu alloc] initWithFrame:NSZeroRect] autorelease];
    [popup open:nil editor:(id)source event:anchor];
}
- (void)lumenOpenDocumentMenu:(NSMenu *)menu from:(NSView *)source {
    NSWindow *window = [source window];
    if (!window || ![menu numberOfItems]) return;
    BOOL viaKey = ([window firstResponder] == source);
    NSPoint pt = [source convertPoint:NSMakePoint(0, [source isFlipped] ? NSHeight([source bounds]) + 4 : -4) toView:nil];
    NSEvent *anchor = [NSEvent mouseEventWithType:NSRightMouseDown location:pt modifierFlags:0
        timestamp:0 windowNumber:[window windowNumber] context:nil eventNumber:0 clickCount:1 pressure:1.0];
    LMTextMenu *popup = [[[LMTextMenu alloc] initWithFrame:NSZeroRect] autorelease];
    [popup open:nil editor:(id)source event:anchor documentMenu:menu];
    if (viaKey && [[popup subviews] count]) [(LMTextMenuPane *)[[popup subviews] objectAtIndex:0] step:1 from:-1];
}
- (void)lumenShowCopyCue:(NSView *)source anchor:(NSRect)anchor {
    [LMCopyCue showIn:source anchor:anchor];
}
+ (void)initialize {
    if (self != [LumenTheme class]) return;
    textShouldDrawInsertionPoint = [NSTextView instanceMethodForSelector:@selector(shouldDrawInsertionPoint)];
    textBlink = [NSTextView instanceMethodForSelector:@selector(_blink:)];
    textMouseDown = [NSTextView instanceMethodForSelector:@selector(mouseDown:)];
    textUndoManager = [NSTextView instanceMethodForSelector:@selector(undoManager)];
    textDidMoveToWindow = [NSTextView instanceMethodForSelector:@selector(viewDidMoveToWindow)];
    textCopy = [NSTextView instanceMethodForSelector:@selector(copy:)];
    textCut = [NSTextView instanceMethodForSelector:@selector(cut:)];
    textPaste = [NSTextView instanceMethodForSelector:@selector(paste:)];
    scrollViewWheel = [NSScrollView instanceMethodForSelector:@selector(scrollWheel:)];
    scrollViewSetDoc = [NSScrollView instanceMethodForSelector:@selector(setDocumentView:)];
    viewOpaqueAncestor = [NSView instanceMethodForSelector:@selector(opaqueAncestor)];
    viewDisplayRect = [NSView instanceMethodForSelector:@selector(displayRect:)];
    viewDisplayIfNeededInRect = [NSView instanceMethodForSelector:@selector(displayIfNeededInRect:)];
    clipViewScrollToPoint = [NSClipView instanceMethodForSelector:@selector(scrollToPoint:)];
    windowSendEvent = [NSWindow instanceMethodForSelector:@selector(sendEvent:)];
    fieldSetFont = [NSTextFieldCell instanceMethodForSelector:@selector(setFont:)];
    segmentedDrawSegment = [NSSegmentedCell instanceMethodForSelector:@selector(drawSegment:inFrame:withView:)];
}

- (NSView *)_overrideNSViewMethod_opaqueAncestor {
    NSView *view = (NSView *)self;
    return lmOpaqueAncestorForRect(view, [view bounds]);
}

- (void)_overrideNSViewMethod_displayRect:(NSRect)aRect {
    if (![NSPrintOperation currentOperation]) {
        NSView *view = (NSView *)self;
        NSView *anc = lmOpaqueAncestorForRect(view, aRect);
        if (anc && anc != view) {
            [anc displayRectIgnoringOpacity:[anc convertRect:aRect fromView:view]];
            return;
        }
    }
    ((void (*)(id, SEL, NSRect))viewDisplayRect)(self, @selector(displayRect:), aRect);
}

- (void)_overrideNSViewMethod_displayIfNeededInRect:(NSRect)aRect {
    if (![NSPrintOperation currentOperation]) {
        NSView *view = (NSView *)self;
        if ([view needsDisplay]) {
            NSView *anc = lmOpaqueAncestorForRect(view, aRect);
            if (anc && anc != view) {
                NSRect ancRect = [anc convertRect:aRect fromView:view];
                [anc setNeedsDisplayInRect:ancRect];
                [anc displayIfNeededInRectIgnoringOpacity:ancRect];
                return;
            }
        }
    }
    ((void (*)(id, SEL, NSRect))viewDisplayIfNeededInRect)(self, @selector(displayIfNeededInRect:), aRect);
}

- (void)_overrideNSClipViewMethod_scrollToPoint:(NSPoint)pt {
    NSClipView *clip = (NSClipView *)self;
    BOOL hadCopy = [clip copiesOnScroll];
    BOOL occluded = hadCopy && lmViewOccludedInRect(clip, [clip bounds]);
    if (occluded) [clip setCopiesOnScroll:NO];
    ((void (*)(id, SEL, NSPoint))clipViewScrollToPoint)(self, @selector(scrollToPoint:), pt);
    if (occluded) [clip setCopiesOnScroll:YES];
}

// Let each window handle its own shortcuts first. In particular, Reader uses
// F10 for More and a terminal or guest needs to pass it to the program inside.
static BOOL lmFocusAppMenu(NSWindow *window, NSEvent *event) {
    if ([event modifierFlags] & (NSShiftKeyMask|NSControlKeyMask|NSCommandKeyMask|NSAlternateKeyMask)) return NO;
    NSString *key = [event charactersIgnoringModifiers];
    if ([key length] != 1 || [key characterAtIndex:0] != NSF10FunctionKey) return NO;
    id focus = [window firstResponder];
    if (![window isKeyWindow] || ![NSApp mainMenu] || !NSClassFromString(@"LumenMenus") ||
        [NSApp modalWindow] || [window attachedSheet] || [window sheetParent] || LMWindowHasActiveSheet(window) ||
        ([focus respondsToSelector:@selector(lumenWantsFunctionKeys)] && [focus lumenWantsFunctionKeys]) ||
        ([focus respondsToSelector:@selector(lumenWantsPhysicalKeys)] && [focus lumenWantsPhysicalKeys]) ||
        [focus respondsToSelector:@selector(lumenAccessibilityMenuOwner)]) return NO;
    if ([event isARepeat]) return YES;

    // The compositor publishes the focused surface first in lumen-active.
    // Bind the request to it so a switch to another window cancels the key.
    const char *runtime = getenv("XDG_RUNTIME_DIR");
    if (!runtime) return NO;
    NSString *snapshot = [[NSString stringWithUTF8String:runtime] stringByAppendingPathComponent:@"lumen-active"];
    int fd = open([snapshot fileSystemRepresentation], O_RDONLY|O_NONBLOCK|O_NOFOLLOW|O_CLOEXEC);
    if (fd < 0) return NO;
    char surface[64], prefix[32];
    ssize_t n = read(fd, surface, sizeof(surface));
    close(fd);
    char *end = n > 0 ? memchr(surface, 0, n) : NULL;
    snprintf(prefix, sizeof(prefix), "wl-%d-", getpid());
    if (!end || strncmp(surface, prefix, strlen(prefix))) return NO;
    NSString *out = [NSString stringWithUTF8String:getenv("LUMEN_OUT") ?: "/out"];
    return [[NSData dataWithBytes:surface length:end-surface]
        writeToFile:[out stringByAppendingPathComponent:@"focus-app-menu"] atomically:YES];
}

- (void)_overrideNSWindowMethod_sendEvent:(NSEvent *)event {
    NSWindow *win = (NSWindow *)self;
    NSEventType t = [event type];
    if (t == NSKeyDown && lmFocusAppMenu(win, event)) return;
    BOOL filterTracking = (t == NSMouseMoved || t == NSLeftMouseDragged ||
                           t == NSRightMouseDragged || t == NSOtherMouseDragged ||
                           t == NSMouseEntered || t == NSMouseExited);
    if (!filterTracking) {
        ((void (*)(id, SEL, id))windowSendEvent)(self, @selector(sendEvent:), event);
        return;
    }
    LMWinTrackState *st = lmTrackStateForWindow([win windowNumber], YES);
    NSView *content = [win contentView];
    NSView *frameView = [content superview] ?: content;
    NSPoint pt = [event locationInWindow];
    NSView *hit = nil;
    if (t != NSMouseExited && content) {
        NSPoint cpt = frameView ? [frameView convertPoint:pt fromView:nil] : pt;
        hit = [content hitTest:cpt];
    }
    NSView *lastHit = (st && st->hasLast && content && lmViewContainsPtr(content, st->lastHitPtr))
        ? (NSView *)st->lastHitPtr : nil;
    NSMutableArray *entries = nil;
    if (content) {
        entries = [NSMutableArray array];
        [content lmCollectTrackingOcclusionForHit:hit
                                          lastHit:lastHit
                                            newPt:pt
                                           lastPt:st ? st->lastPt : NSZeroPoint
                                          hasLast:st ? st->hasLast : NO
                                        isWinExit:(t == NSMouseExited)
                                          disable:YES
                                          entries:entries];
        for (LMTrackEntry *entry in entries) entry->rect->flags.isValid = 0;
        lmDispatchTrackingEntries(win, entries, pt, [event modifierFlags],
                                  [event timestamp], [event context]);
    }
    ((void (*)(id, SEL, id))windowSendEvent)(self, @selector(sendEvent:), event);
    for (LMTrackEntry *entry in entries) {
        if ([entry->view lmContainsTrackingRect:entry->rect cursor:entry->isCursor]) {
            entry->rect->flags.isValid = 1;
        }
    }
    if (st) {
        if (t == NSMouseExited) {
            st->hasLast = NO;
            st->lastHitPtr = 0;
        } else {
            st->hasLast = YES;
            st->lastPt = pt;
            st->lastHitPtr = (uintptr_t)hit;
        }
    }
}

// The keyboard is in another app. AppKit still has a key window here, and would blink its caret there.
static BOOL lmKeyboardAway;
// Not every way to the timer asks whether there is a caret to show. The first blink without one is the last.
- (void)_overrideNSTextViewMethod__blink:(NSTimer *)timer {
    NSTextView *tv = (NSTextView *)self;
    if (!lmKeyboardAway) { ((void (*)(id,SEL,id))textBlink)(self, @selector(_blink:), timer); return; }
    [tv _stopInsertionTimer];
    [tv setNeedsDisplay:YES];
}
- (BOOL)_overrideNSTextViewMethod_shouldDrawInsertionPoint {
    if (lmKeyboardAway) return NO;
    NSTextView *tv = (NSTextView *)self;
    if (activeTextMenu && [activeTextMenu window] == [tv window]) return NO;
    if (!((BOOL (*)(id,SEL))textShouldDrawInsertionPoint)(self, @selector(shouldDrawInsertionPoint)))
        return NO;
    NSRect caret = textCaret(tv);
    if (NSIsEmptyRect(caret)) caret = [tv visibleRect];
    return !lmViewOccludedInRect(tv, caret);
}

- (void)_overrideNSTextViewMethod_viewDidMoveToWindow {
    ((void (*)(id,SEL))textDidMoveToWindow)(self, @selector(viewDidMoveToWindow));
    // Discarded panels can detach editors without ending editing or closing.
    if (![(NSTextView *)self window]) [LMFieldUndo detach:(NSTextView *)self];
}

- (NSUndoManager *)_overrideNSTextViewMethod_undoManager {
    NSTextView *editor = (id)self;
    if ([editor isFieldEditor] && standardEditor(editor) &&
        ![[editor delegate] respondsToSelector:@selector(undoManagerForTextView:)])
        return [LMFieldUndo historyFor:editor];
    return ((id (*)(id,SEL))textUndoManager)(self, @selector(undoManager));
}

- (void)_overrideNSTextViewMethod_mouseDown:(NSEvent *)event {
    NSTextView *editor = (id)self;
    BOOL standard = standardEditor(editor) && !selectableDocument(editor);
    NSUInteger anchor = 0;
    if (standard) {
        if ([event modifierFlags] & NSShiftKeyMask) {
            anchor = textEnd(editor, NO);
            // GNUstep extends from the nearer edge. Give it a fixed anchor
            // while it tracks the drag, preserving the pre-drag range.
            [editor setSelectedRange:NSMakeRange(anchor,0) affinity:[editor selectionAffinity] stillSelecting:YES];
        } else anchor = textHit(editor, event, NSMakeRange(0,0));
    }
    ((void (*)(id,SEL,id))textMouseDown)(self, @selector(mouseDown:), event);
    if (!standard || [[editor window] firstResponder] != editor) return;
    NSRange r = [editor selectedRange];
    if (!r.length) {
        if (r.location && r.location < [[editor string] length]) {
            NSRange cluster = textCluster([editor string], r.location);
            if (cluster.location < r.location) [editor setSelectedRange:NSMakeRange(cluster.location,0)];
        }
        return;
    }
    NSSelectionAffinity affinity = anchor > r.location + r.length/2 ?
        NSSelectionAffinityUpstream : NSSelectionAffinityDownstream;
    NSSelectionGranularity granularity = [editor selectionGranularity];
    NSRange whole = NSUnionRange(textCluster([editor string], r.location),
                                 textCluster([editor string], NSMaxRange(r)-1));
    if (affinity != [editor selectionAffinity] || !NSEqualRanges(r, whole)) {
        [editor setSelectedRange:whole affinity:affinity stillSelecting:NO];
        [editor setSelectionGranularity:granularity];
    }
}

static void publishText(NSTextView *editor, BOOL cut, id sender) {
    SEL action = cut ? @selector(cut:) : @selector(copy:);
    if (protectedEditor(editor)) return;
    if (!standardEditor(editor) || selectableDocument(editor)) {
        ((void (*)(id,SEL,id))(cut ? textCut : textCopy))(editor, action, sender);
        return;
    }
    if (!canEditText(editor, action)) return;
    [copyCue stop:nil];
    NSRange r = [editor selectedRange];
    NSMutableArray *types = [NSMutableArray arrayWithObject:NSStringPboardType];
    if ([editor isRichText]) [types addObject:NSRTFPboardType];
    if ([editor importsGraphics]) [types addObject:NSRTFDPboardType];
    BOOL ok = [editor writeSelectionToPasteboard:[NSPasteboard generalPasteboard] types:types];
    if (ok && NSEqualRanges(r, [editor selectedRange])) {
        if (cut) {
            [editor setSelectionGranularity:NSSelectByCharacter];
            [editor delete:nil];
        } else [LMCopyCue showIn:editor anchor:NSZeroRect];
    }
    if (!ok || !cut) NSAccessibilityPostNotificationWithUserInfo(editor,
        NSAccessibilityAnnouncementRequestedNotification,
        [NSDictionary dictionaryWithObject:ok ? @"Copied" : @"Could not copy text" forKey:NSAccessibilityAnnouncementKey]);
}

- (void)_overrideNSTextViewMethod_copy:(id)sender { publishText((id)self, NO, sender); }
- (void)_overrideNSTextViewMethod_paste:(id)sender {
    // A password field knows more than an unmarked source. Ask the seat to
    // forget its current offer without sending the password or changing Paste.
    if (getenv("LUMEN_DESKTOP") && protectedEditor((NSTextView *)self)) {
        const char *runtime = getenv("LUMEN_RUN") ?: getenv("XDG_RUNTIME_DIR");
        if (runtime) {
            NSString *directory = [NSString stringWithUTF8String:runtime];
            NSString *marker = [directory stringByAppendingPathComponent:@"clipboard-private"];
            int fd = open([marker fileSystemRepresentation], O_CREAT|O_EXCL|O_WRONLY|O_CLOEXEC, 0600);
            if (fd >= 0) { close(fd); unlink([marker fileSystemRepresentation]); }
        }
    }
    ((void (*)(id,SEL,id))textPaste)(self, @selector(paste:), sender);
}
- (void)_overrideNSTextViewMethod_cut:(id)sender { publishText((id)self, YES, sender); }

// When a person last used each window, on LMMotionNow's clock: a key, a button, the pointer or the
// wheel. LumenKit's camera reads it, to turn itself off in a window that is left alone. Assistive
// technology that acts without a key or a pointer is reported by the accessibility bridge.
enum { LMInputWindows = 8 };
static struct { NSInteger window; NSTimeInterval at; } lmInputs[LMInputWindows];
static void lmNoteInput(NSInteger window) {
    if (window <= 0) return;
    int slot = 0;
    for (int i = 0; i < LMInputWindows; i++) {
        if (lmInputs[i].window == window) { slot = i; break; }
        if (lmInputs[i].at < lmInputs[slot].at) slot = i;
    }
    lmInputs[slot].window = window;
    lmInputs[slot].at = LMMotionNow();
}
static BOOL lmIsInput(NSEvent *event) {
    switch ([event type]) {
        case NSKeyDown: case NSKeyUp: case NSFlagsChanged: case NSMouseMoved:
        case NSLeftMouseDown: case NSLeftMouseUp: case NSLeftMouseDragged:
        case NSRightMouseDown: case NSRightMouseUp: case NSRightMouseDragged:
        case NSOtherMouseDown: case NSOtherMouseUp: case NSOtherMouseDragged:
            return YES;
        case NSScrollWheel:
            // Coasting after the fingers have left is nobody's hand.
            return !([event respondsToSelector:@selector(lumenIsMomentum)] && [event lumenIsMomentum]);
        default:
            return NO;
    }
}

- (void)lumenNoteInputInWindow:(NSWindow *)window { lmNoteInput([window windowNumber]); }
- (NSTimeInterval)lumenInputTimeInWindow:(NSWindow *)window {
    NSInteger number = [window windowNumber];
    for (int i = 0; i < LMInputWindows; i++)
        if (number > 0 && lmInputs[i].window == number) return lmInputs[i].at;
    return 0;
}
- (void)_overrideNSApplicationMethod_sendEvent:(NSEvent *)event {
    if (lmIsInput(event)) lmNoteInput([event windowNumber]);
    if ([event type] == NSKeyDown || [event type] == NSLeftMouseDown ||
        [event type] == NSRightMouseDown || [event type] == NSScrollWheel)
        [LMTouchControls([event window] ?: [NSApp keyWindow]) dismiss];
    // AppKit can keep a key window after the Wayland seat has left the process.
    if (getenv("LUMEN_NATIVE") && [event type] == NSAppKitDefined &&
        ([event subtype] == GSAppKitWindowFocusIn || [event subtype] == GSAppKitWindowFocusOut)) {
        lmKeyboardAway = [event subtype] == GSAppKitWindowFocusOut;
        NSResponder *focus = [[NSApp keyWindow] firstResponder];
        if ([focus isKindOfClass:[NSTextView class]])
            [(NSTextView *)focus updateInsertionPointStateAndRestartTimer:YES];
        [[NSNotificationCenter defaultCenter] postNotificationName:@"LumenKeyboardFocus"
            object:[NSNumber numberWithInteger:[event subtype] == GSAppKitWindowFocusIn ? [event windowNumber] : 0]];
    }
    // A first-responder change need not redraw or update the window.
    NSEventType type = [event type];
    if (type == NSKeyDown || type == NSKeyUp || type == NSLeftMouseDown || type == NSLeftMouseUp ||
        (type == NSAppKitDefined && ([event subtype] == GSAppKitWindowFocusIn || [event subtype] == GSAppKitWindowFocusOut)))
        [NSClassFromString(@"LumenAccessibility") performSelector:@selector(inputEvent:)
            withObject:type == NSAppKitDefined ? event : nil];
    if (activeTextMenu) {
        LMTextMenu *popup = [activeTextMenu retain];
        BOOL consumed = [popup consume:event];
        [popup release];
        if (consumed) return;
    }
    // An open list of choices has the keys (kit/LumenChoice.h). A window with commands on bare keys, such as F or
    // Space, would act on them in its own sendEvent: before the list sees them.
    id focus = type == NSKeyDown ? [[event window] firstResponder] : nil;
    if ([focus respondsToSelector:@selector(lumenTakesKey:)] && [focus lumenTakesKey:event]) {
        [focus keyDown:event];
        return;
    }
    if (type == NSScrollWheel) {
        if ([event respondsToSelector:@selector(lumenIsMomentum)] && [event lumenIsMomentum]) {
            NSWindow *win = [event window] ?: [NSApp windowWithWindowNumber:lmScrollWindowNumber];
            if (lmScrollTargetToken) {
                NSView *target = lmResolveScrollTarget(win);
                if (target) [target scrollWheel:event];
                else lmClearScrollTarget();
                return;
            }
            if (!win || [win methodForSelector:@selector(lumenAcceptsScrollMomentum)] ==
                        [NSWindow instanceMethodForSelector:@selector(lumenAcceptsScrollMomentum)])
                return;
        } else {
            lmClearScrollTarget();
            if (LMRouteZoomWheel([event window], event)) return;
        }
    } else if (type == NSLeftMouseDown || type == NSRightMouseDown ||
               type == NSOtherMouseDown || type == NSKeyDown) {
        lmClearScrollTarget();
    }
    if ([event type] == NSKeyDown) {
        NSInteger direction = LMNavigationKey(event);
        if (direction && LMRouteNavigation([event window] ?: [NSApp keyWindow], direction,
                                           NSMakePoint(-1,-1), YES)) return;
        NSString *key = [event charactersIgnoringModifiers];
        unichar c = [key length] ? [key characterAtIndex:0] : 0;
        if ((c == NSMenuFunctionKey || (c == NSF10FunctionKey && ([event modifierFlags] & NSShiftKeyMask))) &&
            textMenu([event window], event)) return;
        // Escape stops a document that is still being read into this window
        // (kit/LumenLoad.h), whatever in the window holds the keys: a text
        // view would keep Escape for itself.
        if (c == 0x1b && !([event modifierFlags] & (NSShiftKeyMask | NSControlKeyMask | NSAlternateKeyMask | NSCommandKeyMask))) {
            Class loads = NSClassFromString(@"LMLoad");
            if ([loads respondsToSelector:@selector(stopIn:)] && [loads stopIn:[event window]]) return;
        }
        if (textShortcut([event window], event)) return;
    }
    if ([event type] == NSRightMouseDown && textMenu([event window], event)) return;
    NSInteger trackedWin = type == NSLeftMouseDown ? [event windowNumber] : 0;
    ((void (*)(id,SEL,id))applicationSendEvent)(self, @selector(sendEvent:), event);
    if (trackedWin) {
        NSMutableArray *stack = [NSMutableArray array];
        NSView *root = [[(NSApplication *)self windowWithWindowNumber:trackedWin] contentView];
        if (root) [stack addObject:root];
        while ([stack count]) {
            NSView *v = [stack lastObject];
            [stack removeLastObject];
            LMControlMotion *m = [v lmMotion];
            if (m && (m->wash.end || m->press.end || m->thumb.end)) {
                m->requested = 0;
                [v setNeedsDisplay:YES];
            }
            NSArray *subs = [v subviews];
            if ([subs count]) [stack addObjectsFromArray:subs];
        }
    }
}

- (id)_overrideNSFontPanelMethod_init {
    IMP init = [[GSTheme theme] overriddenMethod:@selector(init) for:self];
    NSFontPanel *panel = ((id (*)(id,SEL))init)(self,@selector(init));
    [panel lmStyleFonts];
    return panel;
}
- (id)_overrideNSColorPanelMethod_init {
    IMP init = [[GSTheme theme] overriddenMethod:@selector(init) for:self];
    NSColorPanel *panel = ((id (*)(id,SEL))init)(self,@selector(init));
    [panel lmStyleColors];
    return panel;
}
- (Class)openPanelClass { return [LMOpenPanel class]; }
- (Class)savePanelClass { return [LMSavePanel class]; }

static NSUncaughtExceptionHandler *lmPreviousExceptionHandler = NULL;

static void lmWriteLiteral(int fd, const char *s) {
    if (!s) return;
    size_t len = strlen(s), off = 0;
    while (off < len) {
        ssize_t n = write(fd, s + off, len - off);
        if (n <= 0) break;
        off += (size_t)n;
    }
}

static void lmWriteSignalNumber(int fd, int sig) {
    char buf[16];
    int i = (int)sizeof(buf) - 1;
    buf[i] = '\0';
    unsigned int v = sig < 0 ? (unsigned int)(-sig) : (unsigned int)sig;
    do {
        buf[--i] = (char)('0' + (v % 10u));
        v /= 10u;
    } while (v && i > 1);
    if (sig < 0) buf[--i] = '-';
    lmWriteLiteral(fd, buf + i);
}

static void lmCrashSignalHandler(int sig) {
    void *frames[48];
    lmWriteLiteral(STDERR_FILENO, "\n=== LUMEN_NATIVE_CRASH signal=");
    lmWriteSignalNumber(STDERR_FILENO, sig);
    lmWriteLiteral(STDERR_FILENO, " ===\n");
    int count = backtrace(frames, 48);
    if (count > 0) backtrace_symbols_fd(frames, count, STDERR_FILENO);
    lmWriteLiteral(STDERR_FILENO, "=== END_LUMEN_NATIVE_CRASH ===\n");
    raise(sig);
}

static void lmUncaughtExceptionHandler(NSException *exception) {
    void *frames[48];
    const char *name = [[exception name] UTF8String];
    lmWriteLiteral(STDERR_FILENO, "\n=== LUMEN_NATIVE_EXCEPTION name=");
    lmWriteLiteral(STDERR_FILENO, (name && *name) ? name : "NSException");
    lmWriteLiteral(STDERR_FILENO, " ===\n");
    int count = backtrace(frames, 48);
    if (count > 0) backtrace_symbols_fd(frames, count, STDERR_FILENO);
    lmWriteLiteral(STDERR_FILENO, "=== END_LUMEN_NATIVE_CRASH ===\n");
    if (lmPreviousExceptionHandler && lmPreviousExceptionHandler != lmUncaughtExceptionHandler) {
        lmPreviousExceptionHandler(exception);
    }
}

static void lmInstallCrashBacktraceOnce(void) {
    static int installed = 0;
    if (installed || geteuid() < 1000) return;
    installed = 1;
    static const int signals[] = { SIGSEGV, SIGABRT, SIGILL, SIGFPE, SIGBUS };
    for (size_t i = 0; i < sizeof(signals) / sizeof(signals[0]); i++) {
        struct sigaction sa;
        memset(&sa, 0, sizeof(sa));
        sa.sa_handler = lmCrashSignalHandler;
        sigemptyset(&sa.sa_mask);
        sa.sa_flags = SA_RESETHAND | SA_NODEFER;
        sigaction(signals[i], &sa, NULL);
    }
    NSUncaughtExceptionHandler *prev = NSGetUncaughtExceptionHandler();
    if (prev != lmUncaughtExceptionHandler) {
        lmPreviousExceptionHandler = prev;
        NSSetUncaughtExceptionHandler(lmUncaughtExceptionHandler);
    }
}

- (NSDictionary *)lumenFolio { return active ? folio : nil; }

// The shell replaces this small record before signalling the existing
// appearance watcher. Drawing never reads a document or touches the disk.
- (BOOL)readFolio {
    const char *dir = getenv("XDG_RUNTIME_DIR");
    if (!dir || *dir != '/') return NO;
    NSString *path = [[NSString stringWithUTF8String:dir] stringByAppendingPathComponent:@"lumen-folio"];
    NSData *data = [NSData dataWithContentsOfFile:path];
    id next = [data length] && [data length] <= 2048 ?
        [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:NULL] : nil;
    if (![next isKindOfClass:[NSMutableDictionary class]]) next = nil;
    for (NSString *key in [NSArray arrayWithObjects:@"font", @"heading", @"surface", @"ink", nil]) {
        if (![[next objectForKey:key] isKindOfClass:[NSString class]]) next = nil;
    }
    id warmth = [next objectForKey:@"warmth"];
    if (warmth && (![warmth isKindOfClass:[NSNumber class]] || !(fabs([warmth doubleValue]) <= 1))) next = nil;
    if (next) {
        unsigned paper = 0, ink = 0;
        if (sscanf([[next objectForKey:@"surface"] UTF8String], "#%6x", &paper) == 1 &&
            sscanf([[next objectForKey:@"ink"] UTF8String], "#%6x", &ink) == 1) {
            [next setObject:[NSNumber numberWithUnsignedInt:paper] forKey:@"paperRGB"];
            [next setObject:[NSNumber numberWithUnsignedInt:ink] forKey:@"inkRGB"];
        } else next = nil;
    }
    if (folio == next || [folio isEqual:next]) return NO;
    NSString *before = [folio objectForKey:@"fontSet"] ?: @"";
    NSString *after = [next objectForKey:@"fontSet"] ?: @"";
    if (getenv("LUMEN_FOLIO_CONFIG") && [after isKindOfClass:[NSString class]] &&
        ![before isEqual:after]) {
        int (*reload)(void) = dlsym(RTLD_DEFAULT, "FcInitReinitialize");
        if (reload && reload()) [[GSFontEnumerator sharedEnumerator] enumerateFontsAndFamilies];
    }
    [folio release];
    folio = [next copy];
    return YES;
}

- (id)initWithBundle:(NSBundle *)bundle {
    self = [super initWithBundle:bundle];
    if (!self) return nil;
    lmInstallCrashBacktraceOnce();
    [self readFolio];
    appearance = applicationAppearance();
    hasAppearance = YES;
    changes = -1;
    return self;
}

- (void)dealloc {
    [self stopWatcher];
    [folio release];
    [palette release];
    [super dealloc];
}

- (LMPalette)currentPalette {
    return LMPaletteCurrent();
}

- (uint32_t)lumenAppearancePacked {
    if (!active) return 0u;
    if (!hasAppearance) {
        appearance = applicationAppearance();
        hasAppearance = YES;
    }
    return LMAppearancePack(appearance);
}

- (uint32_t)lumenRefreshAppearance {
    [self checkAppearance:nil];
    return [self lumenAppearancePacked];
}

// The appearance, the time zone and the account's formats are small files that
// something else replaces. The kernel says when, so an app with nothing to do
// sleeps. The folder is watched and not the file, which may not be there yet.
static NSArray *lmWatchModes(void) {
    // An open alert or menu changes its colors along with the compositor.
    return [NSArray arrayWithObjects:NSDefaultRunLoopMode, NSModalPanelRunLoopMode, NSEventTrackingRunLoopMode, nil];
}

- (void)watch:(const char *)path at:(int)place {
    const char *slash = strrchr(path, '/');
    if (!slash || strlen(slash + 1) > NAME_MAX || slash - path >= PATH_MAX) return;
    snprintf(watched[place].folder, PATH_MAX, "%.*s", slash == path ? 1 : (int)(slash - path), path);
    snprintf(watched[place].name, NAME_MAX + 1, "%s", slash + 1);
}

// Whether all the folders are watched. Asking again is cheap, and finds one
// that has been made or replaced.
- (BOOL)watchFolders {
    if (changes < 0) return NO;
    BOOL all = YES;
    for (int i = 0; i < 4; i++) {
        if (!watched[i].folder[0]) continue;
        watched[i].id = inotify_add_watch(changes, watched[i].folder, IN_CREATE | IN_MOVED_TO | IN_CLOSE_WRITE |
            IN_DELETE | IN_MOVED_FROM | IN_DELETE_SELF | IN_MOVE_SELF | IN_ONLYDIR);
        all = all && watched[i].id >= 0;
    }
    return all;
}

// Look now, and four times a second for as long as a folder cannot be watched.
- (void)checkAll:(id)unused {
    (void)unused;
    BOOL all = [self watchFolders];
    [self checkAppearance:nil];
    if (all) {
        [watcher invalidate];
        [watcher release];
        watcher = nil;
    } else if (!watcher) {
        watcher = [[NSTimer timerWithTimeInterval:0.25 target:self
            selector:@selector(checkAll:) userInfo:nil repeats:YES] retain];
        for (NSString *mode in lmWatchModes()) [[NSRunLoop currentRunLoop] addTimer:watcher forMode:mode];
    }
}

// Defaults may be changed on any thread, and by an action that is still under way.
- (void)checkSoon:(NSNotification *)note {
    if (![NSThread isMainThread]) {
        [self performSelectorOnMainThread:_cmd withObject:note waitUntilDone:NO];
        return;
    }
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(checkAll:) object:nil];
    [self performSelector:@selector(checkAll:) withObject:nil afterDelay:0 inModes:lmWatchModes()];
}

- (void)startWatcher {
    if (changes >= 0 || watcher) return;
    char path[PATH_MAX];
    const char *runtime = getenv("XDG_RUNTIME_DIR"), *zone = getenv("LUMEN_LOCALTIME");
    memset(watched, 0, sizeof watched);
    if (runtime && runtime[0] == '/') {
        snprintf(path, sizeof path, "%s/lumen-appearance", runtime);
        [self watch:path at:0];
    }
    [self watch:zone && *zone ? zone : "/etc/localtime" at:1];
    LMFormatsSettingsPath(path, sizeof path, "LUMEN_FORMATS_FILE", "lumenstep-formats.conf");
    [self watch:path at:2];
    LMFormatsSettingsPath(path, sizeof path, NULL, "lumenstep-clock.json");
    [self watch:path at:3];
    changes = inotify_init1(IN_NONBLOCK | IN_CLOEXEC);
    if (changes >= 0)
        for (NSString *mode in lmWatchModes())
            [[NSRunLoop currentRunLoop] addEvent:(void *)(intptr_t)changes type:ET_RDESC watcher:(id<RunLoopEvents>)self forMode:mode];
    // An app may choose its own appearance, and one of the files may lead to another place.
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:self selector:@selector(checkSoon:) name:NSUserDefaultsDidChangeNotification object:nil];
    [center addObserver:self selector:@selector(checkSoon:) name:NSApplicationDidBecomeActiveNotification object:nil];
    [self checkAll:nil];
}

- (void)receivedEvent:(void *)data type:(RunLoopEventType)type extra:(void *)extra forMode:(NSString *)mode {
    (void)data; (void)type; (void)extra; (void)mode;
    char buffer[8192] __attribute__((aligned(__alignof__(struct inotify_event))));
    BOOL ours = NO;
    ssize_t count;
    while ((count = read(changes, buffer, sizeof buffer)) > 0) {
        for (char *at = buffer; at < buffer + count;) {
            const struct inotify_event *event = (const struct inotify_event *)at;
            // The folder itself went, or there were too many notes to keep: look at everything.
            if (event->mask & (IN_Q_OVERFLOW | IN_IGNORED | IN_DELETE_SELF | IN_MOVE_SELF)) ours = YES;
            for (int i = 0; i < 4 && event->len; i++)
                ours = ours || (event->wd == watched[i].id && !strcmp(event->name, watched[i].name));
            at += sizeof *event + event->len;
        }
    }
    if (ours) [self checkAll:nil];
}

- (void)stopWatcher {
    [watcher invalidate];
    [watcher release];
    watcher = nil;
    if (changes < 0) return;
    for (NSString *mode in lmWatchModes())
        [[NSRunLoop currentRunLoop] removeEvent:(void *)(intptr_t)changes type:ET_RDESC forMode:mode all:YES];
    close(changes);
    changes = -1;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(checkAll:) object:nil];
    [[NSNotificationCenter defaultCenter] removeObserver:self name:NSUserDefaultsDidChangeNotification object:nil];
    [[NSNotificationCenter defaultCenter] removeObserver:self name:NSApplicationDidBecomeActiveNotification object:nil];
}

- (void)redrawAllWindows {
    [LumenThemeImage refreshNamedGlyphs];
    if (!NSApp) return;
    NSArray *windows = [NSArray arrayWithArray:[NSApp windows]];
    for (NSUInteger i = 0; i < [windows count]; i++) {
        NSWindow *w = [windows objectAtIndex:i];
        NSView *content = [w contentView];
        NSView *root = [content superview] ?: content;
        markViewTreeNeedsDisplay(root);
        [w setViewsNeedDisplay:YES];
        if ([w isVisible]) [w displayIfNeeded];
    }
    NSMenu *mainMenu = [NSApp mainMenu];
    if (mainMenu && [[mainMenu menuRepresentation] isKindOfClass:[NSView class]]) {
        [(NSView *)[mainMenu menuRepresentation] setNeedsDisplay:YES];
    }
}

// The system's time zone can change while an app runs: System Settings asks
// timedated, which points /etc/localtime at another zone. The C library and
// Foundation each read the zone once, so tell both and draw every clock again.
// Apps that keep their own times learn of it through
// NSSystemTimeZoneDidChangeNotification. A test or nested desktop names a
// stand-in for the link in LUMEN_LOCALTIME. That session's own /etc/localtime
// never moves, so the stand-in's zone becomes this app's: through TZ for the
// C library, and as the default zone for Foundation, which read its
// environment when the app started.
- (void)checkTimeZone {
    static char seen[256];
    static BOOL known;
    const char *given = getenv("LUMEN_LOCALTIME");
    BOOL standIn = given && *given;
    char target[sizeof seen];
    ssize_t length = readlink(standIn ? given : "/etc/localtime", target, sizeof target - 1);
    if (length <= 0) return;    // A copied file or none at all says nothing about a change.
    target[length] = '\0';
    if (known && !strcmp(seen, target)) return;
    BOOL first = !known;
    known = YES;
    memcpy(seen, target, length + 1);
    if (standIn) {
        // "America/Chicago" from ".../zoneinfo/America/Chicago", and nothing that is not a zone's name.
        const char *zone = NULL;
        for (const char *at = target; (at = strstr(at, "zoneinfo/")); at += 9) zone = at + 9;
        if (!zone || !*zone || strlen(zone) > 64 || strstr(zone, "..") || zone[0] == '/') return;
        for (const char *c = zone; *c; c++)
            if (!isalnum((unsigned char)*c) && !strchr("_+-/", *c)) return;
        NSTimeZone *named = [NSTimeZone timeZoneWithName:[NSString stringWithUTF8String:zone]];
        if (!named) return;
        setenv("TZ", zone, 1);
        [NSTimeZone setDefaultTimeZone:named];
    } else if (first) return;   // The app started in this zone.
    tzset();
    [NSTimeZone resetSystemTimeZone];
    [self redrawAllWindows];
}

// The account's formats and its clock can change while an app runs: System
// Settings has the shell write the choice (desktop/account_formats.py,
// desktop/clock_format.py). kit/LumenFormats.h reads either again as soon as
// it changes, so drawing every window again shows the new dates, times and
// numbers. An app that keeps text it wrote earlier listens for
// LMFormatsDidChangeNotification, which comes first.
- (void)checkFormats {
    static LMFormatsStamp formats, clock;
    static BOOL known;
    char path[PATH_MAX];
    LMFormatsSettingsPath(path, sizeof path, "LUMEN_FORMATS_FILE", "lumenstep-formats.conf");
    BOOL changed = LMFormatsChanged(path, &formats);
    LMFormatsSettingsPath(path, sizeof path, NULL, "lumenstep-clock.json");
    changed = LMFormatsChanged(path, &clock) || changed;
    if (!known) { known = YES; return; }    // The app started with these.
    if (!changed) return;
    [[NSNotificationCenter defaultCenter] postNotificationName:LMFormatsDidChangeNotification object:nil];
    [self redrawAllWindows];
}

- (void)checkAppearance:(NSTimer *)timer {
    if (!active || refreshing) return;
    [self checkTimeZone];
    [self checkFormats];
    LMAppearance next = applicationAppearance();
    if ([self readFolio] || !hasAppearance || !LMAppearanceEqual(appearance, next)) {
        appearance = next;
        hasAppearance = YES;
        refreshing = YES;
        [palette release];
        palette = nil;
        [self colorFlush:nil state:-1];
        [self deactivate];
        [self activate];
        refreshing = NO;
    }
}

// Keep application-supplied icons and the alert's original actions and shortcuts.
- (void)stylePanel:(NSNotification *)note {
    NSWindow *window = [note object];
    if (![window isKindOfClass:[NSPanel class]]) return;
    NSString *kind = NSStringFromClass([window class]);
    BOOL print = [kind isEqual:@"GSPrintPanel"], page = [kind isEqual:@"GSPageLayout"];
    BOOL info = [kind isEqual:@"GSInfoPanel"];
    BOOL alert = [window isKindOfClass:NSClassFromString(@"GSAlertPanel")];
    if (!print && !page && !info && !alert) return;
    // Sheets copy a lightened, fixed color from their parent window.
    if (alert && ![[window backgroundColor] isEqual:[NSColor windowBackgroundColor]]) {
        [window setBackgroundColor:[NSColor windowBackgroundColor]];
        markViewTreeNeedsDisplay([[window contentView] superview]);
    }
    for (NSView *view in [[window contentView] subviews]) {
        NSRect r = [view frame];
        if (info && [view isKindOfClass:[NSImageView class]] && ![view isHidden] &&
            NSEqualRects(r,[[window contentView] bounds])) [view setHidden:YES];
        // Move the stock CUPS printer fields together when Progress overlaps Copies.
        if (print && [view isKindOfClass:[NSTextField class]] && NSEqualRects(r,R(10,168,65,18))) {
            for (NSView *field in [[window contentView] subviews]) {
                NSRect f = [field frame];
                if (([field isKindOfClass:[NSTextField class]] || [field isKindOfClass:[NSPopUpButton class]]) &&
                    NSMinY(f) >= NSMinY(r) && NSMaxY(f) < 274)
                    [field setFrameOrigin:NSMakePoint(f.origin.x,f.origin.y+26)];
            }
            [[window contentView] setNeedsDisplay:YES];
        }
        if (page && [view isKindOfClass:[NSTabView class]]) {
            for (NSTabViewItem *item in [(NSTabView *)view tabViewItems]) {
                if ([[item label] isEqual:@"Page Attributes"]) [item setLabel:@"Page"];
                if ([[item label] isEqual:@"Custom Paper Size"]) [item setLabel:@"Custom Size"];
            }
        }
        BOOL imageView = [view isKindOfClass:[NSImageView class]];
        if (!imageView && ![view isKindOfClass:[NSButton class]]) continue;
        NSButton *button = (NSButton *)view;
        BOOL printerIcon = print && !imageView && NSEqualRects(r,R(6,283,64,64));
        if (!imageView && !printerIcon) {
            if ([[button keyEquivalent] isEqual:@"\r"] && [button imagePosition]!=NSNoImage &&
                [button image] == [NSImage imageNamed:@"common_ret"]) [button setImagePosition:NSNoImage];
            if ([button imagePosition] != NSImageOnly || ([button isEnabled] && !info)) continue;
        }
        // NSApplication copies the stock icon but shares its bitmap representations.
        NSImageRep *stock = [[[NSImage imageNamed:@"GNUstep"] representations] firstObject];
        if (!printerIcon && (!stock || [[[button image] representations] indexOfObjectIdenticalTo:stock] == NSNotFound)) continue;
        if (printerIcon) {
            [button setFrame:R(8,291,48,48)];
            [button setImagePosition:NSImageOnly];
        }
        LMPalette p = [self currentPalette];
        NSImage *badge = [[[NSImage alloc] initWithSize:NSMakeSize(48,48)] autorelease];
        [badge lockFocus];
        pill(R(3,3,42,42),12,p.accentFill,0,NO);
        [rgb(p.onAccent) set];
        NSBezierPath *spark = [NSBezierPath bezierPath];
        [spark moveToPoint:NSMakePoint(24,39)];
        [spark curveToPoint:NSMakePoint(39,24) controlPoint1:NSMakePoint(26,29) controlPoint2:NSMakePoint(29,26)];
        [spark curveToPoint:NSMakePoint(24,9) controlPoint1:NSMakePoint(29,22) controlPoint2:NSMakePoint(26,19)];
        [spark curveToPoint:NSMakePoint(9,24) controlPoint1:NSMakePoint(22,19) controlPoint2:NSMakePoint(19,22)];
        [spark curveToPoint:NSMakePoint(24,39) controlPoint1:NSMakePoint(19,26) controlPoint2:NSMakePoint(22,29)];
        [spark fill];
        [badge unlockFocus];
        [button setImage:badge];
    }
}

static void refreshActiveControls(NSView *view) {
    if ([view isKindOfClass:[NSTableView class]] || [view isKindOfClass:[NSMatrix class]] ||
        [view isKindOfClass:[NSSwitch class]] || [view isKindOfClass:[NSTextField class]])
        [view setNeedsDisplay:YES];
    for (NSView *child in [view subviews]) refreshActiveControls(child);
}

- (void)windowWillClose:(NSNotification *)notification {
    NSWindow *w = [notification object];
    if (w) lmClearTrackStateForWindow([w windowNumber]);
}

- (void)keyWindowChanged:(NSNotification *)notification {
    if ([[notification name] isEqual:NSWindowDidResignKeyNotification] &&
        [[notification object] windowNumber] == lmScrollWindowNumber)
        lmClearScrollTarget();
    refreshActiveControls([[notification object] contentView]);
}

- (void)activate {
    if (!applicationSendEvent) {
        applicationSendEvent = [NSApplication instanceMethodForSelector:@selector(sendEvent:)];
        // GSTheme's overriddenMethod:for: only matches exact classes. Preserve
        // the original implementations for app-supplied cell subclasses too.
        fieldBackground = [NSTextFieldCell instanceMethodForSelector:@selector(_drawBackgroundWithFrame:inView:)];
        buttonCellSize = [NSButtonCell instanceMethodForSelector:@selector(cellSize)];
        buttonDrawTitle = [NSButtonCell instanceMethodForSelector:@selector(drawTitle:withFrame:inView:)];
        buttonDrawImage = [NSButtonCell instanceMethodForSelector:@selector(drawImage:withFrame:inView:)];
    }
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(stylePanel:)
        name:NSWindowDidBecomeKeyNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(stylePanel:)
        name:NSWindowDidUpdateNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(keyWindowChanged:)
        name:NSWindowDidBecomeKeyNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(keyWindowChanged:)
        name:NSWindowDidResignKeyNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(windowWillClose:)
        name:NSWindowWillCloseNotification object:nil];
    if (!refreshing) {
        appearance = applicationAppearance();
        hasAppearance = YES;
    }
    active = YES;
    [palette release];
    palette = nil;
    [self colorFlush:nil state:-1];
    [super activate];
    // The shell renders other apps' menus. It has no application menu to
    // export, so don't start a second D-Bus bridge and its 25 Hz timer.
    if (getenv("LUMEN_DESKTOP") && ![[[NSProcessInfo processInfo] processName] isEqualToString:@"LumenShell"]) {
        Class menus = [[NSBundle bundleWithPath:(getenv("LUMEN_INSTALLED") ? @"/usr/lib/lumenstep/opt/LumenMenus.bundle" : @"/opt/LumenMenus.bundle")] principalClass];
        [menus performSelector:@selector(start)];
    }
    if ((getenv("LUMEN_DESKTOP") || getenv("LUMEN_INSTALLED")) && getenv("DBUS_SESSION_BUS_ADDRESS")) {
        NSString *path = getenv("LUMEN_INSTALLED") ? @"/usr/lib/lumenstep/opt/LumenAccessibility.bundle" : @"/opt/LumenAccessibility.bundle";
        [[[NSBundle bundleWithPath:path] principalClass] performSelector:@selector(start)];
    }
    [self startWatcher];
    // For tests: every app that wears the theme can be measured for stalls.
    LMStallWatchStart();
    [[NSNotificationCenter defaultCenter] postNotificationName:LMAppearanceDidChangeNotification object:self];
    [self redrawAllWindows];
}

- (void)deactivate {
    [activeTextMenu dismiss:nil];
    [[NSNotificationCenter defaultCenter] removeObserver:self name:NSWindowDidBecomeKeyNotification object:nil];
    [[NSNotificationCenter defaultCenter] removeObserver:self name:NSWindowDidResignKeyNotification object:nil];
    [[NSNotificationCenter defaultCenter] removeObserver:self name:NSWindowDidUpdateNotification object:nil];
    [[NSNotificationCenter defaultCenter] removeObserver:self name:NSWindowWillCloseNotification object:nil];
    memset(lmTrackStates, 0, sizeof(lmTrackStates));
    if (!refreshing) {
        active = NO;
        [self stopWatcher];
    }
    [palette release];
    palette = nil;
    [self colorFlush:nil state:-1];
    [super deactivate];
    if (!refreshing) {
        [[NSNotificationCenter defaultCenter] postNotificationName:LMAppearanceDidChangeNotification object:self];
    }
}

- (Class)imageClass {
    return [LumenThemeImage class];
}

- (NSColorList *)colors {
    if (!palette) {
        LMPalette p = [self currentPalette];
        palette = [[NSColorList alloc] initWithName:@"System"];
        [palette setColor:rgb(p.windowBg) forKey:@"windowBackgroundColor"];
        [palette setColor:rgb(p.headerBg) forKey:@"windowFrameColor"];
        [palette setColor:rgb(p.ink) forKey:@"windowFrameTextColor"];
        [palette setColor:rgb(p.windowBg) forKey:@"controlColor"];
        [palette setColor:rgb(p.controlBg) forKey:@"controlBackgroundColor"];
        [palette setColor:rgb(p.canvas) forKey:@"textBackgroundColor"];
        [palette setColor:rgb(p.ink) forKey:@"controlTextColor"];
        [palette setColor:rgb(p.ink) forKey:@"textColor"];
        [palette setColor:rgb(p.ink) forKey:@"labelColor"];
        [palette setColor:rgb(p.muted) forKey:@"secondaryLabelColor"];
        [palette setColor:rgb(p.disabledText) forKey:@"tertiaryLabelColor"];
        [palette setColor:rgb(p.border) forKey:@"quaternaryLabelColor"];
        [palette setColor:rgb(p.disabledText) forKey:@"disabledControlTextColor"];
        [palette setColor:rgb(LMSelectionOnSurface(&p, p.canvas, YES)) forKey:@"selectedTextBackgroundColor"];
        [palette setColor:rgb(p.ink) forKey:@"selectedTextColor"];
        [palette setColor:rgb(p.accentFill) forKey:@"selectedControlColor"];
        [palette setColor:rgb(p.onAccent) forKey:@"selectedControlTextColor"];
        [palette setColor:rgb(p.accentFill) forKey:@"alternateSelectedControlColor"];
        [palette setColor:rgb(p.onAccent) forKey:@"alternateSelectedControlTextColor"];
        [palette setColor:rgb(p.accentSoft) forKey:@"secondarySelectedControlColor"];
        [palette setColor:rgb(p.accentSoft) forKey:@"selectedMenuItemColor"];
        [palette setColor:rgb(p.ink) forKey:@"selectedMenuItemTextColor"];
        [palette setColor:rgb(p.headerCellBg) forKey:@"headerColor"];
        [palette setColor:rgb(p.headerText) forKey:@"headerTextColor"];
        [palette setColor:rgb(p.border) forKey:@"gridColor"];
        [palette setColor:rgb(p.scrollerBg) forKey:@"scrollBarColor"];
        [palette setColor:rgb(p.scrollerKnob) forKey:@"knobColor"];
        [palette setColor:rgb(p.scrollerKnobActive) forKey:@"selectedKnobColor"];
        [palette setColor:rgb(p.surfaceAltBg) forKey:@"controlHighlightColor"];
        [palette setColor:rgb(p.controlBg) forKey:@"controlLightHighlightColor"];
        [palette setColor:rgb(p.border) forKey:@"controlShadowColor"];
        [palette setColor:rgb(p.borderStrong) forKey:@"controlDarkShadowColor"];
        [palette setColor:rgb(p.controlBg) forKey:@"highlightColor"];
        [palette setColor:rgb(p.dark ? 0x0b0d12 : 0xb8c0d0) forKey:@"shadowColor"];
        [palette setColor:rgb(p.dark ? p.surfaceAltBg : 0xffffff) forKey:@"toolTipColor"];
        [palette setColor:rgb(p.ink) forKey:@"toolTipTextColor"];
        [palette setColor:rgb(p.accentFocus) forKey:@"keyboardFocusIndicatorColor"];
    }
    return palette;
}

// NSButtonCell stores the shortcut itself. Skip GNUstep's decorative Return
// bitmap, which displaces the title and can replace an app's own artwork.
- (void)setKeyEquivalent:(NSString *)key forButtonCell:(NSButtonCell *)cell {
    if (![key isEqual:@"\r"] && ![key isEqual:@"\n"])
        [super setKeyEquivalent:key forButtonCell:cell];
}

// A button that names its role keeps it whichever button Return presses.
static LMButtonRole buttonRole(NSCell *cell, NSView *view) {
    if (![cell isKindOfClass:[NSButtonCell class]] || ![cell isBordered]) return LMButtonRoleSecondary;
    if ([view respondsToSelector:@selector(lmButtonRole)]) return [view lmButtonRole];
    NSString *key = [(NSButtonCell *)cell keyEquivalent];
    return [[view window] defaultButtonCell] == cell || [key isEqual:@"\r"] || [key isEqual:@"\n"]
        ? LMButtonRolePrimary : LMButtonRoleSecondary;
}
// The one filled button of a view: accent, or red where it confirms a permanent loss.
static BOOL primaryButton(NSCell *cell, NSView *view) {
    LMButtonRole role = buttonRole(cell, view);
    return role == LMButtonRolePrimary || role == LMButtonRoleDestructiveConfirm;
}

static CGFloat buttonWash(NSCell *cell, NSView *view) {
    BOOL interactive = [view isKindOfClass:[NSButton class]] && [cell isEnabled];
    BOOL hover = interactive && [view lmPointerInside];
    LMControlMotion *motion = [view lmMotion];
    if (motion && [[NSGraphicsContext currentContext] isDrawingToScreen]) {
        LMControlUpdate(motion, view, interactive, hover, [cell isHighlighted], NO);
        return motion->wash.value;
    }
    return [cell isEnabled] && [cell isHighlighted] ? LMOpacityPressed : 0;
}

- (void)drawButton:(NSRect)r in:(NSCell *)cell view:(NSView *)view style:(int)style state:(GSThemeControlState)s {
    (void)style; (void)s;
    LMPalette p = [self currentPalette];
    CGFloat wash = buttonWash(cell, view);
    LMControlMotion *motion = [view lmMotion];
    CGFloat press = motion ? MAX(0, motion->press.value) : 0;
    BOOL enabled = [cell isEnabled];
    if ([view isKindOfClass:[NSComboBox class]]) {
        NSRect badge = NSInsetRect(r, 2.0, 3.0);
        if (NSWidth(badge) >= 12.0 && NSHeight(badge) >= 12.0) {
            pillOpt(badge, MIN(7.0, MIN(NSWidth(badge), NSHeight(badge)) * 0.5),
                    enabled ? LMMixHex(p.buttonBg, p.ink, wash) : p.disabledButtonBg, 0);
            CGFloat cx = NSMidX(badge), cy = NSMidY(badge);
            CGFloat d = [view isFlipped] ? 1.0 : -1.0;
            NSBezierPath *chev = [NSBezierPath bezierPath];
            [chev setLineWidth:1.6];
            [chev setLineCapStyle:NSRoundLineCapStyle];
            [chev setLineJoinStyle:NSRoundLineJoinStyle];
            [chev moveToPoint:NSMakePoint(cx - 3.5, cy - d * 1.5)];
            [chev lineToPoint:NSMakePoint(cx, cy + d * 2.0)];
            [chev lineToPoint:NSMakePoint(cx + 3.5, cy - d * 1.5)];
            [rgb(enabled ? p.mutedStrong : p.disabledText) setStroke];
            [chev stroke];
        }
        return;
    }
    BOOL isPopup = [cell isKindOfClass:[NSPopUpButtonCell class]];

    // Choice menus / pop-ups use a 10-unit squircle on a raised surface with a
    // trailing tonal chevron capsule—visually distinct from both pill action
    // buttons and recessed 8-unit text input wells.
    if (isPopup) {
        CGFloat choiceR = LMInterpolateRadius(LMRadiusChoice, LMRadiusControl, press);
        if (press > 0 && enabled) {
            CGFloat inset = MIN(NSWidth(r), NSHeight(r)) * (LMSpringCompression * 0.3) * press;
            r = NSInsetRect(r, inset, inset);
        }
        if (!enabled) {
            pillOpt(r, LMRadiusChoice, p.disabledButtonBg, p.disabledButtonBorder);
        } else {
            unsigned fill = LMMixHex(p.controlBg, p.ink, wash);
            unsigned edge = LMMixHex(p.buttonBorder, p.fieldBorder, 0.45);
            pillOpt(r, choiceR, fill, edge);
            if (NSWidth(r) >= 56 && NSHeight(r) >= 24) {
                BOOL rtl = view && LMViewIsRTL(view);
                CGFloat badgeH = MIN(22.0, MAX(16.0, NSHeight(r) - 10.0));
                CGFloat badgeW = 20.0;
                CGFloat bx = rtl ? (NSMinX(r) + 5.0) : (NSMaxX(r) - badgeW - 5.0);
                NSRect badge = R(bx, round(NSMidY(r) - badgeH * 0.5), badgeW, badgeH);
                pillOpt(badge, MIN(6.0, badgeH * 0.5), LMMixHex(p.buttonBg, p.ink, wash * 0.6), 0);
            }
        }
        return;
    }

    BOOL primary = enabled && primaryButton(cell, view);
    BOOL selected = enabled && !primary && [cell state] != NSOffState && [cell isKindOfClass:[NSButtonCell class]]
        && [(NSButtonCell *)cell showsStateBy];
    CGFloat pillR = MIN((CGFloat)LMRadiusButton, MIN(NSWidth(r), NSHeight(r)) * 0.5);
    CGFloat pressTarget = MIN(pillR, (CGFloat)LMRadiusButtonPressed);
    CGFloat radius = selected
        ? LMInterpolateRadius(MIN(pillR, (CGFloat)LMRadiusControlSelected), pressTarget, press)
        : LMInterpolateRadius(pillR, pressTarget, press);
    if (press > 0 && enabled) {
        CGFloat inset = MIN(NSWidth(r), NSHeight(r)) * (LMSpringCompression * 0.4) * press;
        r = NSInsetRect(r, inset, inset);
    }
    if (!enabled) {
        pillOpt(r, pillR, p.disabledButtonBg, p.disabledButtonBorder);
    } else if (primary) {
        BOOL loss = buttonRole(cell, view) == LMButtonRoleDestructiveConfirm;
        unsigned fill = LMMixHex(loss ? p.criticalFill : p.accentFill, 0, wash);
        pill(r, radius, fill, p.outline, LMContrastRatio(fill, p.controlBg) < 3);
    } else {
        // GNUstep reports a pressed push button as 'selected' and a latched
        // on/off button as 'highlighted'. Read the actual cell state instead.
        BOOL loss = buttonRole(cell, view) == LMButtonRoleDestructiveAlternative;
        if (selected) {
            unsigned fill = LMMixHex(p.accentSoft, p.ink, wash);
            pillOpt(r, radius, fill, p.accentBorder);
        } else if (loss) {
            unsigned fill = LMMixHex(p.controlBg, p.critical, (p.dark ? 0.14 : 0.07) + wash);
            unsigned edge = LMMixHex(p.buttonBorder, p.critical, 0.48);
            pillOpt(r, radius, fill, edge);
        } else {
            unsigned fill = LMMixHex(p.buttonBg, p.ink, wash);
            unsigned edge = wash > 0.01 ? LMMixHex(p.buttonBorder, p.fieldBorder, 0.35) : p.buttonBorder;
            pillOpt(r, radius, fill, edge);
        }
    }
}

// Apply HIG minima to intrinsic sizes only. Existing Gorm archives and small
// controls keep their assigned frames and all of their available text space.
- (NSSize)_overrideNSButtonCellMethod_cellSize {
    NSButtonCell *cell = (id)self;
    NSSize size = ((NSSize(*)(id, SEL))buttonCellSize)(cell, @selector(cellSize));
    if ([cell isMemberOfClass:[NSButtonCell class]] &&
        ([cell isBordered] || [cell image] == [NSImage imageNamed:@"NSSwitch"] ||
         [cell image] == [NSImage imageNamed:@"NSRadioButton"])) {
        if ([cell isBordered] && [cell imagePosition] == NSNoImage) {
            NSAttributedString *attrTitle = [cell attributedTitle];
            NSFont *baseFont = [cell font] ?: LMFont(LMTypeActionSize, NO);
            CGFloat pt = [baseFont pointSize] > 0 ? [baseFont pointSize] : (CGFloat)LMTypeActionSize;
            CGFloat w = ceil([attrTitle size].width);
            if (lmIsLumenUIFont(baseFont) && [[attrTitle string] length])
                w = MAX(w, LMStableTextWidth([attrTitle string], pt, LMTypeSemiBoldWeight));
            size.width = MAX(size.width, w + 2 * LMSizeButtonPad);
            if ([[attrTitle string] length] >= 2)
                size.width = MAX(size.width, LMSizeButtonMinWidth);
        }
        if ([cell imagePosition] == NSImageLeft || [cell imagePosition] == NSImageRight)
            size.width += LMSpace2 - GSCellTextImageXDist;
        size.width = MAX(size.width, LMSizeTarget);
        size.height = MAX(size.height, LMSizeTarget);
    }
    return size;
}

- (NSRect)_overrideNSButtonCellMethod_drawTitle:(NSAttributedString *)title
                                      withFrame:(NSRect)frame
                                         inView:(NSView *)view {
    if ([view isKindOfClass:[NSComboBox class]]) return NSZeroRect;
    NSButtonCell *cell = (id)self;
    BOOL primary = primaryButton(cell, view);
    BOOL borderedPush = [cell isBordered] && ![cell isKindOfClass:[NSPopUpButtonCell class]];
    BOOL selected = [cell isEnabled] && !primary && borderedPush && [cell state] != NSOffState
        && [(NSButtonCell *)cell showsStateBy];
    BOOL hovered = [view isKindOfClass:[NSButton class]] && [cell isEnabled] && borderedPush
        && [view lmPointerInside];
    if ([title length]) {
        NSMutableAttributedString *copy = nil;
        NSFont *baseFont = [title attribute:NSFontAttributeName atIndex:0 effectiveRange:NULL] ?: [cell font];
        if (borderedPush && lmIsLumenUIFont(baseFont)) {
            CGFloat pt = baseFont && [baseFont pointSize] > 0 ? [baseFont pointSize] : (CGFloat)LMTypeActionSize;
            int baseW = lmFontWeightFromFont(baseFont);
            int targetW = (primary || selected) ? MAX(baseW, LMTypeSemiBoldWeight)
                : (hovered ? MAX(baseW, LMTypeMediumWeight) : baseW);
            NSFont *resolved = LMFontWeight(pt, targetW);
            if (resolved && ![resolved isEqual:baseFont]) {
                copy = [[title mutableCopy] autorelease];
                [copy addAttribute:NSFontAttributeName value:resolved range:NSMakeRange(0, [copy length])];
            }
        }
        BOOL loss = borderedPush && buttonRole(cell, view) == LMButtonRoleDestructiveAlternative;
        if (primary || selected || loss || ![cell isEnabled] || ([cell isHighlighted] && [cell isBordered])) {
            LMPalette p = LMPaletteCurrent();
            unsigned ink = ![cell isEnabled] ? p.disabledText
                : primary ? p.onAccent
                : selected ? p.accentText : loss ? p.critical : p.ink;
            if (!copy) copy = [[title mutableCopy] autorelease];
            [copy addAttribute:NSForegroundColorAttributeName value:rgb(ink) range:NSMakeRange(0, [copy length])];
        }
        if (copy) title = copy;
    }
    if ([cell image] && ([cell imagePosition] == NSImageLeft || [cell imagePosition] == NSImageRight)) {
        CGFloat space = MIN(LMSpace2-GSCellTextImageXDist, MAX(0, NSWidth(frame)-ceil([title size].width)));
        if ([cell imagePosition] == NSImageLeft) frame.origin.x += space;
        frame.size.width -= space;
    }
    if ([cell isKindOfClass:[NSPopUpButtonCell class]] && [title length] && NSWidth(frame) > 12 &&
        [title size].width > NSWidth(frame) && [[title string] rangeOfString:@"\n"].location == NSNotFound) {
        NSDictionary *attrs = [title attributesAtIndex:0 effectiveRange:NULL];
        NSString *fitted = LMFit([title string], NSWidth(frame), attrs);
        title = [[[NSAttributedString alloc] initWithString:fitted attributes:attrs] autorelease];
    }
    // GNUstep keeps a title to one line. A sheet makes a button taller where its words need two, as in large text.
    if (borderedPush && [cell wraps] && ![cell image] && [title size].width > NSWidth(frame)) {
        CGFloat h = ceil(NSHeight([title boundingRectWithSize:NSMakeSize(NSWidth(frame), 1e4)
            options:NSStringDrawingUsesLineFragmentOrigin]));
        if (h > [title size].height && h <= NSHeight(frame)) {
            [title drawInRect:NSMakeRect(NSMinX(frame), floor(NSMidY(frame) - h / 2), NSWidth(frame), h)];
            return frame;
        }
    }
    return ((NSRect(*)(id, SEL, id, NSRect, id))buttonDrawTitle)(cell, @selector(drawTitle:withFrame:inView:),
                                                               title, frame, view);
}

- (NSInteger)_overrideNSButtonCellMethod_nextState {
    NSButtonCell *cell = (id)self;
    if ([cell allowsMixedState] && [cell image] == [NSImage imageNamed:@"NSSwitch"])
        return [cell state] == NSOnState ? NSOffState : NSOnState;
    IMP base = [NSCell instanceMethodForSelector:@selector(nextState)];
    return ((NSInteger(*)(id, SEL))base)(cell, @selector(nextState));
}

- (void)_overrideNSButtonCellMethod_drawImage:(NSImage *)image withFrame:(NSRect)frame inView:(NSView *)view {
    if ([view isKindOfClass:[NSComboBox class]]) return;
    NSButtonCell *cell = (id)self;
    BOOL radio = image == [NSImage imageNamed:@"NSRadioButton"] || image == [NSImage imageNamed:@"NSHighlightedRadioButton"];
    if (radio || image == [NSImage imageNamed:@"NSSwitch"] || image == [NSImage imageNamed:@"NSHighlightedSwitch"]) {
        CGFloat size = MIN(LMSizeChoiceMark, MIN(NSWidth(frame), NSHeight(frame)));
        NSRect mark = R(floor(NSMidX(frame)-size/2), floor(NSMidY(frame)-size/2), size, size);
        CGFloat wash = buttonWash(cell, view);
        LMControlMotion *motion = [view lmMotion];
        if (motion) {
            CGFloat inset = size * LMSpringCompression * motion->press.value / 2;
            mark = NSInsetRect(mark, inset, inset);
        }
        choiceMark(mark, radio, [cell state], [cell isEnabled], wash, [view isFlipped]);
        return;
    }
    // GNUstep draws a pop-up's arrows at the right, also where its badge is at the left.
    if (view && LMViewIsRTL(view) && [cell isKindOfClass:[NSPopUpButtonCell class]] &&
        image == [(NSPopUpButtonCell *)cell _currentArrowImage])
        frame.origin.x = NSMinX([view bounds]) + NSMaxX([view bounds]) - NSMaxX(frame);
    ((void(*)(id, SEL, id, NSRect, id))buttonDrawImage)(cell, @selector(drawImage:withFrame:inView:),
                                                      image, frame, view);
}

- (void)drawFocusFrame:(NSRect)r view:(NSView *)view {
    LMPalette p = [self currentPalette];
    unsigned color = p.accentFocus;
    CGFloat radius = LMRadiusSelection;
    if ([view isKindOfClass:[NSButton class]]) {
        NSButtonCell *cell = [(NSButton *)view cell];
        if (![cell isEnabled]) return;
        r = [view bounds];
        if ([cell isBordered]) {
            BOOL isPopup = [cell isKindOfClass:[NSPopUpButtonCell class]];
            BOOL selected = !isPopup && !primaryButton(cell, view) && [cell state] != NSOffState && [cell showsStateBy];
            r = NSInsetRect(r, LMStrokeFocusGap, LMStrokeFocusGap);
            if (isPopup) radius = MAX(4.0, LMRadiusChoice - LMStrokeFocusGap);
            else if (selected) radius = MAX(4.0, LMRadiusControlSelected - LMStrokeFocusGap);
            else radius = MIN((CGFloat)LMRadiusButton, MIN(NSWidth(r), NSHeight(r)) * 0.5);
        }
        if (primaryButton(cell, view)) color = p.onAccent;
    }
    ring(r, radius, color);
}

// GNUstep normally draws the text field bezel between the two buttons.
// Share the inset geometry with tracking, cursor placement and field editing.
static NSRect searchContentBounds(NSSearchFieldCell *cell, NSRect bounds) {
    if (![cell isBezeled] || NSWidth(bounds) < 60) return bounds;
    return NSInsetRect(bounds, NSWidth(bounds) >= 76 ? 10 : 6, 0);
}

- (NSRect)_overrideNSSearchFieldCellMethod_searchButtonRectForBounds:(NSRect)bounds {
    NSRect button, rest;
    NSDivideRect(searchContentBounds((id)self, bounds), &button, &rest, 16, NSMinXEdge);
    return button;
}

- (NSRect)_overrideNSSearchFieldCellMethod_cancelButtonRectForBounds:(NSRect)bounds {
    NSRect button, rest;
    NSDivideRect(searchContentBounds((id)self, bounds), &button, &rest, 16, NSMaxXEdge);
    return button;
}

- (NSRect)_overrideNSSearchFieldCellMethod_searchTextRectForBounds:(NSRect)bounds {
    NSSearchFieldCell *cell = (id)self;
    NSRect text = searchContentBounds(cell, bounds), button;
    if ([cell searchButtonCell]) NSDivideRect(text, &button, &text, 16, NSMinXEdge);
    if ([cell cancelButtonCell]) NSDivideRect(text, &button, &text, 16, NSMaxXEdge);
    return text;
}

- (void)_overrideNSSearchFieldCellMethod_drawWithFrame:(NSRect)frame inView:(NSView *)view {
    NSSearchFieldCell *cell = (id)self;
    if (![cell isBezeled]) {
        SEL sel = @selector(drawWithFrame:inView:);
        IMP original = [[GSTheme theme] overriddenMethod:sel for:cell];
        if (original) ((void(*)(id, SEL, NSRect, id))original)(cell, sel, frame, view);
        return;
    }
    [[GSTheme theme] drawBorderType:NSBezelBorder frame:frame view:view];
    [[cell searchButtonCell] drawWithFrame:[cell searchButtonRectForBounds:frame] inView:view];
    [cell drawInteriorWithFrame:[cell searchTextRectForBounds:frame] inView:view];
    if ([[cell stringValue] length])
        [[cell cancelButtonCell] drawWithFrame:[cell cancelButtonRectForBounds:frame] inView:view];
}

// GNUstep inserts and removes a field editor (often in a clip view)
// without invalidating the surrounding bezel. Refresh it on both edges,
// including cancellation before the first keystroke.
- (void)_overrideNSTextFieldMethod_didAddSubview:(NSView *)child {
    IMP base = [NSControl instanceMethodForSelector:@selector(didAddSubview:)];
    ((void(*)(id, SEL, id))base)(self, @selector(didAddSubview:), child);
    [(NSTextField *)self setNeedsDisplay:YES];
}

- (void)_overrideNSTextFieldMethod_willRemoveSubview:(NSView *)child {
    IMP base = [NSControl instanceMethodForSelector:@selector(willRemoveSubview:)];
    ((void(*)(id, SEL, id))base)(self, @selector(willRemoveSubview:), child);
    [(NSTextField *)self setNeedsDisplay:YES];
}

// Upgrade Lumen UI text labels at >= LMTypeOpticalDisplayMin (20 pt) to Google Sans Flex Display.
- (void)_overrideNSTextFieldCellMethod_setFont:(NSFont *)font {
    if (font && [font pointSize] >= (CGFloat)LMTypeOpticalDisplayMin &&
        lmIsLumenUIFont(font) && ![[font familyName] isEqual:@"Google Sans Flex Display"]) {
        NSFont *display = LMFontWeight([font pointSize], lmFontWeightFromFont(font));
        if (display) font = display;
    }
    ((void(*)(id, SEL, id))fieldSetFont)(self, @selector(setFont:), font);
}

- (void)_overrideNSComboBoxMethod_setFrame:(NSRect)frame {
    IMP base = [NSTextField instanceMethodForSelector:@selector(setFrame:)];
    ((void(*)(id, SEL, NSRect))base)(self, @selector(setFrame:), frame);
}

- (NSSize)_overrideNSComboBoxCellMethod_cellSize {
    NSComboBoxCell *cell = (id)self;
    IMP base = [NSTextFieldCell instanceMethodForSelector:@selector(cellSize)];
    NSSize size = ((NSSize(*)(id, SEL))base)(cell, @selector(cellSize));
    NSView *cv = [cell controlView];
    CGFloat minH = (cv && NSHeight([cv bounds]) >= LMSizeTarget) ? NSHeight([cv bounds]) : (CGFloat)LMSizeTarget;
    size.height = MAX(size.height, minH);
    return size;
}

static void lmFieldRadiiForView(NSView *v, NSRect r, CGFloat *tl, CGFloat *tr, CGFloat *br, CGFloat *bl) {
    if ([v isKindOfClass:[NSComboBox class]]) {
        *tl = *tr = *br = *bl = (CGFloat)LMRadiusChoice;
        return;
    }
    BOOL isSearch = [v isKindOfClass:[NSSearchField class]] ||
        ([v respondsToSelector:@selector(lmIsSearchField)] && [(id)v lmIsSearchField]);
    if (isSearch) {
        CGFloat pill = MIN(NSWidth(r), NSHeight(r)) * 0.5;
        *tl = *tr = *br = *bl = pill;
        return;
    }
    if ([v respondsToSelector:@selector(lmFieldCornerRadiiTopLeft:topRight:bottomRight:bottomLeft:)]) {
        [(id)v lmFieldCornerRadiiTopLeft:tl topRight:tr bottomRight:br bottomLeft:bl];
        return;
    }
    *tl = *tr = *br = *bl = (CGFloat)LMRadiusField;
}

static BOOL lmIsNeutralFieldBackground(NSColor *bg, const LMPalette *p) {
    if (!bg) return YES;
    NSColor *c = [bg colorUsingColorSpaceName:NSCalibratedRGBColorSpace];
    if (!c) return YES;
    if ([c alphaComponent] < 0.05) return YES;
    unsigned hex = lmPackRgb([c redComponent], [c greenComponent], [c blueComponent]);
    return hex == p->canvas || hex == p->controlBg || hex == p->fieldBg ||
           hex == p->windowBg || hex == p->surfaceAltBg || hex == p->disabledButtonBg;
}

// AppKit fills a square inset after drawing the bezel. For standard neutral
// fields, drawBorderType: already painted the recessed tonal well (fieldBg at
// rest, canvas on active focus), so skip overwriting it with a square canvas
// rectangle while keeping custom chromatic field tints clipped to the corners.
- (void)_overrideNSTextFieldCellMethod__drawBackgroundWithFrame:(NSRect)r inView:(NSView *)view {
    NSTextFieldCell *cell = (id)self;
    BOOL clip = [cell isBezeled] && [cell drawsBackground] && [view isKindOfClass:[NSTextField class]];
    if (clip) {
        LMPalette p = LMPaletteCurrent();
        if (lmIsNeutralFieldBackground([cell backgroundColor], &p)) {
            NSText *ed = [(NSTextField *)view currentEditor];
            if (ed) [ed setBackgroundColor:rgb(p.canvas)];
            return;
        }
        [NSGraphicsContext saveGraphicsState];
        CGFloat d = LMStrokeFocus;
        CGFloat tl = LMRadiusField, tr = LMRadiusField, br = LMRadiusField, bl = LMRadiusField;
        lmFieldRadiiForView(view, r, &tl, &tr, &br, &bl);
        [LMAsymmetricRoundedRect(NSInsetRect(r, d, d),
            MAX(0, tl - d), MAX(0, tr - d), MAX(0, br - d), MAX(0, bl - d)) addClip];
    }
    ((void(*)(id, SEL, NSRect, id))fieldBackground)(cell, @selector(_drawBackgroundWithFrame:inView:), r, view);
    if (clip) [NSGraphicsContext restoreGraphicsState];
}

- (NSRect)_overrideNSTextFieldCellMethod_titleRectForBounds:(NSRect)r {
    NSTextFieldCell *cell = (NSTextFieldCell *)self;
    typedef NSRect (*RectMethod)(id, SEL, NSRect);
    RectMethod base = (RectMethod)[NSCell instanceMethodForSelector:@selector(titleRectForBounds:)];
    NSRect text = base(cell, @selector(titleRectForBounds:), r);
    if ([cell isMemberOfClass:[NSTextFieldCell class]] && [[cell controlView] isKindOfClass:[NSTableView class]]
        && ![cell wraps] && NSHeight(r) >= LMSizeTarget) {
        CGFloat dy = MAX(0, floor((NSHeight(text) - [[cell font] defaultLineHeightForFont])/2));
        text = NSInsetRect(text, NSWidth(text) > 2*LMSizeTarget ? LMSpace1 : 0, dy);
    }
    if ([cell isBezeled] && NSHeight(r) >= LMSizeTarget-2 &&
        NSHeight(r) <= MAX(LMSpace8, [[cell font] defaultLineHeightForFont]+LMSpace5)) {
        CGFloat inset = MAX(0, floor((NSHeight(text) - [[cell font] defaultLineHeightForFont] - 2) / 2));
        CGFloat pad = NSWidth(r) > 2*LMSizeTarget ? MAX(0, LMSpace3 - (NSMinX(text)-NSMinX(r))) : 0;
        text = NSInsetRect(text, pad, inset);
    }
    return text;
}

- (void)drawBorderType:(NSBorderType)t frame:(NSRect)r view:(NSView *)v {
    if (t == NSNoBorder) return;
    if ([v isKindOfClass:[NSTextField class]] || [v isKindOfClass:[NSDatePicker class]]) {
        if ([v isKindOfClass:[NSComboBox class]]) r = [v bounds];
        LMPalette p = [self currentPalette];
        BOOL enabled = ![v isKindOfClass:[NSControl class]] || [(NSControl *)v isEnabled];
        BOOL editable = ![v isKindOfClass:[NSTextField class]] || [(NSTextField *)v isEditable];
        BOOL focus = enabled && [[v window] isKeyWindow] && [v isKindOfClass:[NSTextField class]]
            && [(NSTextField *)v currentEditor];
        BOOL hover = enabled && editable && !focus && [v lmPointerInside];
        CGFloat tl = LMRadiusField, tr = LMRadiusField, br = LMRadiusField, bl = LMRadiusField;
        lmFieldRadiiForView(v, r, &tl, &tr, &br, &bl);
        unsigned well = !enabled ? p.disabledButtonBg
            : focus ? p.canvas
            : !editable ? LMMixHex(p.fieldBg, p.windowBg, 0.5)
            : hover ? LMMixHex(p.fieldBg, p.canvas, 0.45)
            : p.fieldBg;
        unsigned rim = !enabled ? p.disabledButtonBorder
            : hover ? LMMixHex(p.fieldBorder, p.accentFocus, 0.35)
            : p.fieldBorder;
        pillAsym(r, tl, tr, br, bl, well, rim, YES);
        if ([v isKindOfClass:[NSComboBox class]] && NSWidth(r) >= 56.0 && NSHeight(r) >= 18.0) {
            BOOL rtl = LMViewIsRTL(v);
            CGFloat bw = MIN(22.0, MAX(16.0, NSHeight(r) - 4.0));
            CGFloat bh = MAX(14.0, NSHeight(r) - 6.0);
            CGFloat bx = rtl ? (NSMinX(r) + 3.0) : (NSMaxX(r) - bw - 3.0);
            NSRect badge = R(bx, round(NSMidY(r) - bh * 0.5), bw, bh);
            pillOpt(badge, MIN(7.0, MIN(bw, bh) * 0.5), enabled ? p.buttonBg : p.disabledButtonBg, 0);
            CGFloat cx = NSMidX(badge), cy = NSMidY(badge);
            CGFloat d = [v isFlipped] ? 1.0 : -1.0;
            NSBezierPath *chev = [NSBezierPath bezierPath];
            [chev setLineWidth:1.5];
            [chev setLineCapStyle:NSRoundLineCapStyle];
            [chev setLineJoinStyle:NSRoundLineJoinStyle];
            [chev moveToPoint:NSMakePoint(cx - 3.2, cy - d * 1.4)];
            [chev lineToPoint:NSMakePoint(cx, cy + d * 1.8)];
            [chev lineToPoint:NSMakePoint(cx + 3.2, cy - d * 1.4)];
            [rgb(enabled ? p.mutedStrong : p.disabledText) setStroke];
            [chev stroke];
        }
        if (focus) {
            NSText *ed = [(NSTextField *)v currentEditor];
            if (ed && lmIsNeutralFieldBackground([(NSTextField *)v backgroundColor], &p))
                [ed setBackgroundColor:rgb(p.canvas)];
            ringAsym(r, tl, tr, br, bl, p.accentFocus);
        }
    } else if ([v isKindOfClass:[NSScrollView class]]) {
        LMPalette p = [self currentPalette];
        pillOpt(r, LMRadiusField, p.canvas, p.border);
    } else [super drawBorderType:t frame:r view:v];
}

// GNUstep 0.32 only toggles NSSwitch on mouseDown. Its accessibility press
// and value are stubs. Route Space and assistive activation to the same
// target/action as the pointer, and let the responder chain handle other keys.
- (BOOL)_overrideNSSwitchMethod_acceptsFirstResponder {
    return [(NSSwitch *)self isEnabled];
}

- (BOOL)_overrideNSSwitchMethod_becomeFirstResponder {
    [(NSSwitch *)self setNeedsDisplay:YES];
    return YES;
}

- (BOOL)_overrideNSSwitchMethod_resignFirstResponder {
    [(NSSwitch *)self setNeedsDisplay:YES];
    return YES;
}

- (BOOL)_overrideNSSwitchMethod_isAccessibilityFocused {
    NSSwitch *control = (id)self;
    return [[control window] firstResponder] == control;
}

- (NSString *)_overrideNSSwitchMethod_accessibilityValue {
    return [(NSSwitch *)self stringValue];
}

- (BOOL)_overrideNSSwitchMethod_accessibilityPerformPress {
    NSSwitch *control = (id)self;
    if (![control isEnabled]) return NO;
    [control setState:[control state] == NSOnState ? NSOffState : NSOnState];
    if ([control action]) [control sendAction:[control action] to:[control target]];
    return YES;
}

- (void)_overrideNSSwitchMethod_keyDown:(NSEvent *)event {
    NSSwitch *control = (id)self;
    if ([[event characters] isEqual:@" "] && !([event modifierFlags] & (NSCommandKeyMask|NSControlKeyMask|NSAlternateKeyMask))) {
        if (![event isARepeat]) [control accessibilityPerformPress];
    } else {
        IMP base = [NSControl instanceMethodForSelector:@selector(keyDown:)];
        ((void(*)(id, SEL, id))base)(control, @selector(keyDown:), event);
    }
}

- (void)drawSwitchInRect:(NSRect)r forState:(NSControlStateValue)s enabled:(BOOL)e {
    LMPalette p = [self currentPalette];
    CGFloat scale = MIN(1, MIN(NSHeight(r)/LMSizeSwitchHeight, NSWidth(r)/LMSizeSwitchWidth));
    CGFloat h = scale*LMSizeSwitchHeight, w = scale*LMSizeSwitchWidth;
    NSRect b = R(floor(NSMidX(r)-w/2), floor(NSMidY(r)-h/2), w, h);
    NSView *v = [NSView focusView];
    BOOL interactive = e && [v isKindOfClass:[NSSwitch class]];
    if (interactive && [[v window] isKeyWindow] && [[v window] firstResponder] == v)
        ring(NSInsetRect(b, -3, -3), h/2 + 3, p.accentFocus);
    BOOL hover = interactive && [v lmPointerInside];
    BOOL held = interactive && [[(NSControl *)v cell] isHighlighted];
    LMControlMotion *motion = interactive ? [v lmMotion] : NULL;
    CGFloat fraction = s ? 1 : 0;
    if (motion) {
        LMControlUpdate(motion, v, e, hover, held, s != NSOffState);
        fraction = motion->thumb.value;
    }
    CGFloat clamped = MIN(1.0, MAX(0.0, fraction));
    unsigned track = LMMixHex(p.track, p.accentFill, clamped);
    unsigned edge = LMMixHex(p.fieldBorder, p.accentFill, clamped);
    if (motion && motion->wash.value > 0) track = LMMixHex(track, p.ink, motion->wash.value * (1.0 - 0.5 * clamped));
    if (!e) {
        track = p.disabledButtonBg;
        edge = p.disabledButtonBorder;
    }
    pill(b, h/2, track, edge, !e || clamped < 0.85 || LMContrastRatio(track, p.controlBg) < 3);

    // Thumb expands smoothly from LMSizeThumbOff (12) when off to LMSizeThumb (16) when on,
    // stretching horizontally on press or mid-flight velocity, and revealing a crisp checkmark.
    CGFloat thumbD = scale * (LMSizeThumbOff + (LMSizeThumb - LMSizeThumbOff) * clamped);
    CGFloat pressVal = motion ? MAX(0.0, motion->press.value) : 0.0;
    if (pressVal > 0.0 && clamped < 0.5) thumbD += scale * 2.0 * pressVal;
    CGFloat stretch = motion ? scale * LMSizeThumbStretch * MIN(1.0, pressVal + fabs(motion->thumb.velocity) * 0.06) : 0;
    CGFloat tw = thumbD + round(stretch);
    CGFloat minPad = scale * 3.0;
    CGFloat travelSpan = MAX(0.0, w - 2.0 * minPad - tw);
    CGFloat tx = NSMinX(b) + minPad + clamped * travelSpan;
    tx = MIN(NSMaxX(b) - 2.0 - tw, MAX(NSMinX(b) + 2.0, tx));
    CGFloat ty = NSMidY(b) - thumbD * 0.5;
    unsigned thumbColor = !e ? p.disabledText
        : LMMixHex(p.fieldBorder, p.onAccent, MIN(1.0, clamped * 1.15));
    NSRect thumbRect = R(round(tx), round(ty), tw, thumbD);
    pillOpt(thumbRect, thumbD * 0.5, thumbColor, 0);

    if (clamped > 0.42 && thumbD >= 10.0) {
        CGFloat alpha = MIN(1.0, (clamped - 0.42) / 0.45);
        CGFloat cx = NSMidX(thumbRect), cy = NSMidY(thumbRect);
        CGFloat d = (v && [v isFlipped]) ? -1.0 : 1.0;
        CGFloat u = thumbD * 0.22;
        NSBezierPath *chk = [NSBezierPath bezierPath];
        [chk setLineWidth:MAX(1.3, 1.65 * scale)];
        [chk setLineCapStyle:NSRoundLineCapStyle];
        [chk setLineJoinStyle:NSRoundLineJoinStyle];
        [chk moveToPoint:NSMakePoint(cx - u * 1.05, cy - d * u * 0.05)];
        [chk lineToPoint:NSMakePoint(cx - u * 0.25, cy - d * u * 0.85)];
        [chk lineToPoint:NSMakePoint(cx + u * 1.15, cy + d * u * 0.90)];
        [[rgb(e ? p.accentFill : p.controlBg) colorWithAlphaComponent:alpha] setStroke];
        [chk stroke];
    }
}

- (void)_overrideNSSegmentedCellMethod_drawSegment:(NSInteger)segment inFrame:(NSRect)r withView:(NSView *)v {
    NSSegmentedCell *cell = (id)self;
    if ([cell imageForSegment:segment]) {
        ((void(*)(id, SEL, NSInteger, NSRect, id))segmentedDrawSegment)(
            cell, @selector(drawSegment:inFrame:withView:), segment, r, v);
        return;
    }
    // Let GNUstep's implementation update private segment hit-test frames without painting its stock label.
    [NSGraphicsContext saveGraphicsState];
    NSRectClip(NSZeroRect);
    ((void(*)(id, SEL, NSInteger, NSRect, id))segmentedDrawSegment)(
        cell, @selector(drawSegment:inFrame:withView:), segment, r, v);
    [NSGraphicsContext restoreGraphicsState];

    BOOL enabled = [cell isEnabled] && [cell isEnabledForSegment:segment];
    BOOL selected = [cell isSelectedForSegment:segment];
    BOOL focused = [[v window] isKeyWindow] && [[v window] firstResponder] == v;
    GSThemeControlState state = !enabled ? GSThemeDisabledState
        : (selected ? (focused ? GSThemeSelectedFirstResponderState : GSThemeSelectedState) : GSThemeNormalState);
    [[GSTheme theme] drawSegmentedControlSegment:cell withFrame:r inView:v
        style:[cell segmentStyle] state:state
        roundedLeft:(segment == 0) roundedRight:(segment == [cell segmentCount] - 1)];
    NSString *label = [cell labelForSegment:segment];
    if (![label length]) return;
    LMPalette p = LMPaletteCurrent();
    NSFont *baseFont = [cell font] ?: LMFont(LMTypeActionSize, NO);
    CGFloat pt = [baseFont pointSize] > 0 ? [baseFont pointSize] : (CGFloat)LMTypeActionSize;
    int weight = selected ? LMTypeSemiBoldWeight : LMTypeRegularWeight;
    NSFont *resolved = lmIsLumenUIFont(baseFont) ? LMFontWeight(pt, weight) : baseFont;
    unsigned ink = !enabled ? p.disabledText : (selected ? p.accentText : p.ink);
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        resolved, NSFontAttributeName, rgb(ink), NSForegroundColorAttributeName, nil];
    NSString *fitted = LMFit(label, MAX(0, NSWidth(r) - LMSpace2), attrs);
    NSSize sz = [fitted sizeWithAttributes:attrs];
    [fitted drawAtPoint:NSMakePoint(round(NSMidX(r) - sz.width * 0.5), round(NSMidY(r) - sz.height * 0.5))
         withAttributes:attrs];
}

- (void)drawSegmentedControlSegment:(NSCell *)cell withFrame:(NSRect)r inView:(NSView *)v
     style:(NSSegmentStyle)style state:(GSThemeControlState)s roundedLeft:(BOOL)l roundedRight:(BOOL)right {
    (void)cell; (void)v; (void)style;
    LMPalette p = [self currentPalette];
    [NSGraphicsContext saveGraphicsState];
    NSRectClip(r);
    CGFloat trackR = MIN((CGFloat)LMRadiusButton, NSHeight(r) * 0.5);
    CGFloat pad = MAX(trackR, 18.0);
    pillOpt(R(NSMinX(r) - (l ? 0 : pad), NSMinY(r), NSWidth(r) + (l ? 0 : pad) + (right ? 0 : pad), NSHeight(r)),
            trackR, p.segmentedBg, p.border);
    if (s == GSThemeSelectedState || s == GSThemeSelectedFirstResponderState) {
        NSRect sel = NSInsetRect(r, 3, 3);
        pillOpt(sel, MIN((CGFloat)LMRadiusButton, NSHeight(sel) * 0.5),
                p.segmentedSelectedBg,
                s == GSThemeSelectedFirstResponderState ? p.accentFocus : p.segmentedSelectedBorder);
    }
    [NSGraphicsContext restoreGraphicsState];
}

- (void)drawSliderBorderAndBackground:(NSBorderType)t frame:(NSRect)r inCell:(NSCell *)c isHorizontal:(BOOL)h {
    if ([(NSSliderCell *)c sliderType] != NSLinearSlider)
        [super drawSliderBorderAndBackground:t frame:r inCell:c isHorizontal:h];
}

- (void)drawBarInside:(NSRect)r inCell:(NSCell *)c flipped:(BOOL)f {
    LMPalette p = [self currentPalette];
    NSRect k = [(NSSliderCell *)c knobRectFlipped:f];
    BOOL vert = NSHeight(r) > NSWidth(r);
    BOOL enabled = [c isEnabled];
    CGFloat d = LMSizeSliderTrack / 2.0;
    CGFloat gap = LMSizeThumb * 0.5 + 3.0;
    unsigned activeColor = enabled ? p.accentFill : p.disabledText;
    if (!vert) {
        CGFloat kx = NSMidX(k);
        CGFloat y = NSMidY(r) - d;
        CGFloat activeW = MAX(0.0, MIN(NSWidth(r), kx - gap - NSMinX(r)));
        if (activeW > 1.5) pillOpt(R(NSMinX(r), y, activeW, LMSizeSliderTrack), d, activeColor, 0);
        CGFloat trailX = MAX(NSMinX(r), kx + gap);
        CGFloat trailW = NSMaxX(r) - trailX;
        if (trailW > 1.5) {
            pillOpt(R(trailX, y, trailW, LMSizeSliderTrack), d, p.track, 0);
            if (enabled && trailW > LMSizeSliderTrack * 2.0) {
                pillOpt(R(NSMaxX(r) - LMSizeSliderTrack + 1.0, y + 1.0, LMSizeSliderTrack - 2.0, LMSizeSliderTrack - 2.0),
                        d, p.accentBorder, 0);
            }
        }
    } else {
        CGFloat ky = NSMidY(k);
        CGFloat x = NSMidX(r) - d;
        if (f) {
            CGFloat activeY = MAX(NSMinY(r), ky + gap);
            CGFloat activeH = NSMaxY(r) - activeY;
            if (activeH > 1.5) pillOpt(R(x, activeY, LMSizeSliderTrack, activeH), d, activeColor, 0);
            CGFloat trailH = MAX(0.0, MIN(NSHeight(r), ky - gap - NSMinY(r)));
            if (trailH > 1.5) pillOpt(R(x, NSMinY(r), LMSizeSliderTrack, trailH), d, p.track, 0);
        } else {
            CGFloat activeH = MAX(0.0, MIN(NSHeight(r), ky - gap - NSMinY(r)));
            if (activeH > 1.5) pillOpt(R(x, NSMinY(r), LMSizeSliderTrack, activeH), d, activeColor, 0);
            CGFloat trailY = MAX(NSMinY(r), ky + gap);
            CGFloat trailH = NSMaxY(r) - trailY;
            if (trailH > 1.5) pillOpt(R(x, trailY, LMSizeSliderTrack, trailH), d, p.track, 0);
        }
    }
}

- (void)drawKnobInCell:(NSCell *)c {
    LMPalette p = [self currentPalette];
    NSView *cv = [c controlView];
    NSRect k = [(NSSliderCell *)c knobRectFlipped:[cv isFlipped]];
    BOOL enabled = [c isEnabled];
    BOOL hot = enabled && cv && [cv lmPointerInside];
    CGFloat side = LMSizeThumb + (hot ? 2.0 : 0.0);
    CGFloat radius = side / 2.0;
    NSRect b = R(round(NSMidX(k) - radius), round(NSMidY(k) - radius), side, side);
    if (hot) {
        NSRect halo = NSInsetRect(b, -3.0, -3.0);
        [[rgb(p.accentFill) colorWithAlphaComponent:p.dark ? 0.22 : 0.14] setFill];
        [[NSBezierPath bezierPathWithOvalInRect:halo] fill];
    }
    pillOpt(b, radius, enabled ? p.accentFill : p.disabledText, 0);
    pillOpt(NSInsetRect(b, 3.0, 3.0), MAX(1.0, radius - 3.0), p.controlBg, 0);
}

- (void)drawProgressIndicator:(NSProgressIndicator *)pi withBounds:(NSRect)b withClip:(NSRect)clip
                      atCount:(int)count forValue:(double)value {
    (void)clip;
    LMPalette p = [self currentPalette];
    unsigned int activeHex = p.dark ? p.accentText : p.accentFill;
    if ([pi style] == NSProgressIndicatorSpinningStyle) {
        BOOL animate = !LMReducedMotion() && [[pi window] isKeyWindow];
        LMDrawLoadingShape(b, rgb(activeHex), count * 0.16, animate);
        return;
    }
    CGFloat w = NSWidth(b), h = MIN(NSHeight(b), MAX(LMSizeProgressTrack, NSHeight(b) * 0.55));
    CGFloat y = NSMidY(b) - h * 0.5, r = h * 0.5, gap = LMSizeProgressGap;
    if ([pi isIndeterminate]) {
        CGFloat minSpan = MIN(w * 0.26, MAX(h * 3, 36));
        if (LMReducedMotion() || w < h * 5) {
            pillOpt(R(0, y, minSpan, h), r, activeHex, 0);
            if (minSpan + gap + r < w) pillOpt(R(minSpan + gap, y, w - minSpan - gap, h), r, p.track, 0);
            return;
        }
        double t = fmod((count >= 0 ? count : 0) / 28.0, 1.0);
        CGFloat span = minSpan + MIN(w * 0.16, 48) * sin(M_PI * t);
        CGFloat lead = w * t;
        if (lead + span <= w) {
            if (lead > gap + r) pillOpt(R(0, y, lead - gap, h), r, p.track, 0);
            pillOpt(R(lead, y, span, h), r, activeHex, 0);
            if (lead + span + gap + r < w) pillOpt(R(lead + span + gap, y, w - lead - span - gap, h), r, p.track, 0);
        } else {
            CGFloat wrap = (lead + span) - w;
            if (wrap > r) pillOpt(R(0, y, wrap, h), r, activeHex, 0);
            CGFloat midStart = wrap > 0.5 ? wrap + gap : 0, midEnd = lead - gap;
            if (midEnd - midStart > r) pillOpt(R(midStart, y, midEnd - midStart, h), r, p.track, 0);
            if (w - lead > r) pillOpt(R(lead, y, w - lead, h), r, activeHex, 0);
        }
        return;
    }
    CGFloat end = MAX(0, MIN(w, w * value));
    if (end > 0.5) pillOpt(R(0, y, end, h), MIN(r, end * 0.5), activeHex, 0);
    CGFloat trackStart = end > 0.5 ? end + gap : 0;
    if (trackStart < w) pillOpt(R(trackStart, y, w - trackStart, h), MIN(r, (w - trackStart) * 0.5), p.track, 0);
    if (value < 0.995 && trackStart + h <= w && w >= h * 4)
        pillOpt(R(w - h, y, h, h), r, p.accentText, 0);
}

- (void)drawStepperCell:(NSCell *)c withFrame:(NSRect)r inView:(NSView *)v highlightUp:(BOOL)up highlightDown:(BOOL)down {
    (void)v;
    LMPalette p = [self currentPalette];
    BOOL enabled = [c isEnabled];
    CGFloat rad = MIN((CGFloat)LMRadiusButton, MIN(NSWidth(r), NSHeight(r)) * 0.5);
    pillOpt(r, rad, enabled ? p.buttonBg : p.disabledButtonBg, enabled ? p.buttonBorder : p.disabledButtonBorder);
    if (enabled && (up || down)) {
        [NSGraphicsContext saveGraphicsState];
        [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r, 1, 1) xRadius:MAX(0, rad - 1) yRadius:MAX(0, rad - 1)] addClip];
        NSRect half = R(NSMinX(r), up ? NSMinY(r) : NSMidY(r), NSWidth(r), NSHeight(r) * 0.5);
        [[rgb(p.ink) colorWithAlphaComponent:LMOpacityPressed] setFill];
        NSRectFill(half);
        [NSGraphicsContext restoreGraphicsState];
    }
    if (NSWidth(r) > 10) {
        [rgb(p.buttonBorder) setFill];
        NSRectFill(R(NSMinX(r) + 4, floor(NSMidY(r)), NSWidth(r) - 8, LMStrokeRule));
    }
    CGFloat x = NSMidX(r);
    for (int i = -1; i <= 1; i += 2) {
        CGFloat y = NSMidY(r) + i * NSHeight(r) / 4;
        [rgb(!enabled ? p.disabledText : (i < 0 ? up : down) ? p.accentText : p.ink) set];
        NSBezierPath *path = [NSBezierPath bezierPath];
        [path setLineWidth:1.7];
        [path setLineCapStyle:NSRoundLineCapStyle];
        [path setLineJoinStyle:NSRoundLineJoinStyle];
        [path moveToPoint:NSMakePoint(x - 3, y - i)];
        [path lineToPoint:NSMakePoint(x, y + 2 * i)];
        [path lineToPoint:NSMakePoint(x + 3, y - i)];
        [path stroke];
    }
}

// Keep AppKit's indexes, row geometry, editing, and column selection intact.
// Compose against the table's actual background, including alternating rows.
- (void)highlightTableViewSelectionInClipRect:(NSRect)clip inView:(NSView *)view selectingColumns:(BOOL)columns {
    if (columns) {
        [super highlightTableViewSelectionInClipRect:clip inView:view selectingColumns:YES];
        return;
    }
    NSTableView *table = (NSTableView *)view;
    NSIndexSet *indexes = [table selectedRowIndexes];
    if (![indexes count]) return;
    NSRange rows = [table rowsInRect:NSIntersectionRect(clip, [table bounds])];
    if (rows.location == NSNotFound || !rows.length) return;
    LMPalette p = [self currentPalette];
    NSArray *stripes = [table usesAlternatingRowBackgroundColors] ? [NSColor controlAlternatingRowBackgroundColors] : nil;
    [NSGraphicsContext saveGraphicsState];
    NSRectClip(clip);
    for (NSUInteger i = [indexes indexGreaterThanOrEqualToIndex:rows.location];
         i != NSNotFound && i < NSMaxRange(rows); i = [indexes indexGreaterThanIndex:i]) {
        NSColor *base = [stripes count] ? [stripes objectAtIndex:i % [stripes count]] : [table backgroundColor];
        base = [base colorUsingColorSpaceName:NSCalibratedRGBColorSpace];
        unsigned surface = base ? lmPackRgb([base redComponent], [base greenComponent], [base blueComponent]) : p.canvas;
        selection(NSInsetRect([table rectOfRow:i], 0, LMStrokeRule), view, surface, &p);
    }
    [NSGraphicsContext restoreGraphicsState];
}

- (NSColor *)colorNamed:(NSString *)name state:(GSThemeControlState)state {
    LMPalette p = [self currentPalette];
    if ([name isEqual:@"highlightedTableRowBackgroundColor"]) return rgb(p.accentSoft);
    if ([name isEqual:@"highlightedTableRowTextColor"]) return rgb(p.ink);
    return [super colorNamed:name state:state];
}

- (NSColor *)tableHeaderTextColorForState:(GSThemeControlState)state {
    return rgb([self currentPalette].headerText);
}

- (NSColor *)browserHeaderTextColor {
    return rgb([self currentPalette].headerText);
}

- (NSRect)browserHeaderDrawingRectForCell:(NSTableHeaderCell *)cell withFrame:(NSRect)frame {
    return NSInsetRect(frame, 6, 0);
}

- (void)drawBrowserHeaderCell:(NSTableHeaderCell *)cell withFrame:(NSRect)frame inView:(NSView *)view {
    // GSBrowserTitleCell caches its initial color across appearance changes.
    LMPalette p = [self currentPalette];
    [cell setTextColor:rgb(p.headerText)];
    pillOpt(frame, 5, p.headerCellBg, 0);
}

- (void)drawTableCornerView:(NSView *)cornerView withClip:(NSRect)aRect {
    pillOpt(aRect, 0, [self currentPalette].headerCellBg, 0);
}

- (BOOL)browserUseBezels { return NO; }

// The stock browser fills selected cells with selectedControlColor even
// though it keeps the unselected title color. Supply the same wash as tables
// and leave image layout, text editing and custom cell highlights to AppKit.
- (void)drawBrowserInteriorWithFrame:(NSRect)frame withCell:(NSBrowserCell *)cell inView:(NSView *)view
                         withImage:(NSImage *)image alternateImage:(NSImage *)alternate
                     isHighlighted:(BOOL)highlight state:(int)state isLeaf:(BOOL)leaf {
    if ((highlight || state) && [cell isMemberOfClass:[NSBrowserCell class]]) {
        LMPalette p = [self currentPalette];
        selection(frame, view, p.windowBg, &p);
        image = alternate ?: image;
        highlight = NO;
        state = NSOffState;
    }
    [super drawBrowserInteriorWithFrame:frame withCell:cell inView:view withImage:image
        alternateImage:alternate isHighlighted:highlight state:state isLeaf:leaf];
}

- (NSImage *)branchImage {
    LMPalette p = [self currentPalette];
    return branchGlyph(NO, &p);
}

- (NSImage *)highlightedBranchImage {
    LMPalette p = [self currentPalette];
    return branchGlyph(YES, &p);
}

- (NSRect)drawColorWellBorder:(NSColorWell *)w withBounds:(NSRect)b withClip:(NSRect)c {
    if (![w isBordered]) return b;
    LMPalette p = [self currentPalette];
    pillOpt(b, LMRadiusControl, p.controlBg, [w isActive] ? p.accentFocus : p.border);
    return NSInsetRect(b, 5, 5);
}

- (void)drawScrollViewRect:(NSRect)clip inView:(NSView *)view {
    NSScrollView *sc = (NSScrollView *)view;
    LMPalette p = [self currentPalette];
    NSRect bounds = [sc bounds];
    BOOL border = [sc borderType] != NSNoBorder;
    if (border) pillOpt(bounds, LMRadiusControl, p.canvas, p.border);
    else if ([sc drawsBackground]) { [[sc backgroundColor] set]; NSRectFill(clip); }

    // NSScrollView leaves a one-point gap beside each scroller. Blend it into
    // the track so an app's fixed background color cannot show as an outline.
    [NSGraphicsContext saveGraphicsState];
    if (border) {
        bounds = NSInsetRect(bounds, 1, 1);
        [[NSBezierPath bezierPathWithRoundedRect:bounds xRadius:LMRadiusControl-1 yRadius:LMRadiusControl-1] addClip];
    }
    [rgb(p.scrollerBg) set];
    for (int i = 0; i < 2; i++) {
        NSScroller *s = i ? [sc horizontalScroller] : [sc verticalScroller];
        if (!(i ? [sc hasHorizontalScroller] : [sc hasVerticalScroller]) || [s superview] != sc || [s isHidden]) continue;
        NSRect lane = NSInsetRect([s frame], -1, -1);
        // Reach the border. The content view covers the overlap.
        if (border) lane = NSInsetRect(lane, -1, -1);
        NSRectFill(NSIntersectionRect(lane, bounds));
    }
    [NSGraphicsContext restoreGraphicsState];
}

- (float)defaultScrollerWidth { return LMSpace4; }

- (void)drawScrollerRect:(NSRect)r inView:(NSView *)v hitPart:(NSScrollerPart)part isHorizontal:(BOOL)h {
    LMPalette p = [self currentPalette];
    NSScroller *s = (NSScroller *)v;
    pillOpt([s bounds], 0, p.scrollerBg, 0);
    if (![s isEnabled]) return;
    NSRect k = [s rectForPart:NSScrollerKnob];
    BOOL engaged = part == NSScrollerKnob || [v lmPointerInside];
    CGFloat inset = engaged ? LMSpace1/2 : LMSpace1;
    NSRect thumb = NSInsetRect(k, h ? LMStrokeRule : inset, h ? inset : LMStrokeRule);
    pillOpt(thumb, MIN(NSWidth(thumb), NSHeight(thumb))/2,
            engaged ? p.scrollerKnobActive : p.scrollerKnob, 0);
    for (int i = 0; i < 2; i++) {
        NSRect a = [s rectForPart:i ? NSScrollerIncrementLine : NSScrollerDecrementLine];
        if (NSIsEmptyRect(a)) continue;
        CGFloat x = NSMidX(a), y = NSMidY(a), d = i ? 1 : -1;
        BOOL pressed = part == (i ? NSScrollerIncrementLine : NSScrollerDecrementLine);
        if (pressed) pillOpt(a, LMRadiusSelection, LMMixHex(p.scrollerBg, p.ink, LMOpacityPressed), 0);
        [rgb(pressed ? p.ink : p.scrollerArrow) set];
        NSBezierPath *path = [NSBezierPath bezierPath];
        [path setLineWidth:LMStrokeIcon];
        [path setLineCapStyle:NSRoundLineCapStyle];
        [path setLineJoinStyle:NSRoundLineJoinStyle];
        [path moveToPoint:NSMakePoint(x - (h ? d : 3), y - (h ? 3 : d))];
        [path lineToPoint:NSMakePoint(x + (h ? 2 * d : 0), y + (h ? 0 : 2 * d))];
        [path lineToPoint:NSMakePoint(x + (h ? -d : 3), y + (h ? 3 : -d))];
        [path stroke];
    }
}

- (CGFloat)tabHeightForType:(NSTabViewType)t {
    return t == NSTopTabsBezelBorder ? 32 : [super tabHeightForType:t];
}

- (void)drawTabViewRect:(NSRect)r inView:(NSView *)v withItems:(NSArray *)items selectedItem:(NSTabViewItem *)selected {
    NSFont *baseFont = [(NSTabView *)v font] ?: LMFont(LMTypeActionSize, NO);
    CGFloat pt = [baseFont pointSize] > 0 ? [baseFont pointSize] : (CGFloat)LMTypeActionSize;
    BOOL useLumen = lmIsLumenUIFont(baseFont);
    CGFloat needed = 0;
    for (NSTabViewItem *item in items) {
        CGFloat lw = useLumen
            ? MAX([item sizeOfLabel:NO].width, LMStableTextWidth([item label], pt, LMTypeSemiBoldWeight))
            : [item sizeOfLabel:NO].width;
        needed += lw + 24;
    }
    if ([(NSTabView *)v tabViewType] != NSTopTabsBezelBorder || needed > NSWidth([v bounds])) {
        [super drawTabViewRect:r inView:v withItems:items selectedItem:selected]; return;
    }
    LMPalette p = [self currentPalette];
    pillOpt([v bounds], 8, p.controlBg, p.border);
    CGFloat x = 0;
    for (NSTabViewItem *item in items) {
        CGFloat lw = useLumen
            ? MAX([item sizeOfLabel:NO].width, LMStableTextWidth([item label], pt, LMTypeSemiBoldWeight))
            : [item sizeOfLabel:NO].width;
        CGFloat width = lw + 24;
        BOOL isSel = (item == selected);
        if (isSel) pillOpt(R(x + 2, 2, width - 4, 28), 6, p.accentSoft, 0);
        if (useLumen) {
            NSFont *font = LMFontWeight(pt, isSel ? LMTypeSemiBoldWeight : LMTypeRegularWeight);
            NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
                font, NSFontAttributeName,
                rgb(isSel ? p.accentText : p.ink), NSForegroundColorAttributeName, nil];
            NSString *lbl = LMFit([item label] ?: @"", MAX(0, width - 12), attrs);
            NSSize sz = [lbl sizeWithAttributes:attrs];
            [lbl drawAtPoint:NSMakePoint(round(x + (width - sz.width) * 0.5), round((32 - sz.height) * 0.5))
              withAttributes:attrs];
        } else {
            [item drawLabel:NO inRect:R(x + 12, 0, width - 12, 32)];
        }
        x += width;
    }
}

// GSTheme 0.32 has no level-indicator drawing hook. Its documented
// method override mechanism restores the stock renderer on deactivation.
- (void)_overrideNSLevelIndicatorCellMethod_drawInteriorWithFrame:(NSRect)r inView:(NSView *)v {
    NSLevelIndicatorCell *c = (NSLevelIndicatorCell *)self;
    double span = [c maxValue] - [c minValue];
    NSLevelIndicatorStyle style = [c style];
    if (span <= 0 || span > 100 || NSHeight(r) > NSWidth(r) || [c numberOfTickMarks] ||
        style == NSRelevancyLevelIndicatorStyle || [c image]) {
        SEL sel = @selector(drawInteriorWithFrame:inView:);
        IMP original = [[GSTheme theme] overriddenMethod:sel for:c];
        if (original) ((void(*)(id, SEL, NSRect, id))original)(c, sel, r, v);
        return;
    }
    LMPalette p = LMPaletteCurrent();
    double val = [c doubleValue], ratio = MAX(0, MIN(1, (val - [c minValue]) / span));
    unsigned int tint = p.accentFill;
    if ([c warningValue] > [c minValue] && val >= [c warningValue]) tint = p.warning;
    if ([c criticalValue] > [c minValue] && val >= [c criticalValue]) tint = p.critical;
    if (style == NSContinuousCapacityLevelIndicatorStyle) {
        r = NSInsetRect(r, 0, MAX(0, (NSHeight(r) - 10) / 2));
        pillOpt(r, 5, p.track, 0); r.size.width *= ratio; pillOpt(r, 5, tint, 0); return;
    }
    NSInteger count = MAX(1, round(span));
    CGFloat width = NSWidth(r) / count;
    for (int i = 0; i < count; i++) {
        BOOL on = i < round(ratio * count);
        if (style == NSRatingLevelIndicatorStyle) {
            double radius = MIN(NSHeight(r) / 2, width * .45);
            NSBezierPath *star = [NSBezierPath bezierPath];
            for (int j = 0; j < 10; j++) {
                double a = j * M_PI / 5, d = j % 2 ? radius * .48 : radius;
                NSPoint point = NSMakePoint(NSMinX(r) + MIN(width, 30) * (i + .5) + d * sin(a),
                    NSMidY(r) + ([v isFlipped] ? -1 : 1) * d * cos(a));
                if (j) [star lineToPoint:point]; else [star moveToPoint:point];
            }
            [rgb(on ? p.star : p.track) set]; [star fill];
        } else pillOpt(R(NSMinX(r) + i * width, NSMinY(r), width - MIN(4, width * .15), NSHeight(r)),
                       4, on ? tint : p.track, 0);
    }
}

- (void)_overrideNSScrollViewMethod_setDocumentView:(NSView *)doc {
    NSScrollView *sc = (NSScrollView *)self;
    if ([sc window]) [[sc window] lumenForgetScroll:sc];
    ((void (*)(id,SEL,id))scrollViewSetDoc)(self, @selector(setDocumentView:), doc);
}

- (void)_overrideNSScrollViewMethod_scrollWheel:(NSEvent *)event {
    NSScrollView *sc = (NSScrollView *)self;
    if (![event respondsToSelector:@selector(lumenScrollSource)]) {
        if ([sc window]) [[sc window] lumenForgetScroll:sc];
        ((void (*)(id,SEL,id))scrollViewWheel)(self, @selector(scrollWheel:), event);
        return;
    }
    LMScrollStateRect *st = [sc lmScrollStateCreating:YES];
    CGFloat scale = MAX(1.0, MIN(2.0, [[NSUserDefaults standardUserDefaults] doubleForKey:@"LumenTextScale"]));
    BOOL tracked = NO;
    if (!LMScrollApplyToScrollView(sc, event, scale,
                                   st ? &st->remainder : NULL,
                                   st ? &st->lastOrigin : NULL,
                                   &tracked)) {
        if ([sc window]) [[sc window] lumenForgetScroll:sc];
        if (![event lumenIsMomentum]) [[sc nextResponder] scrollWheel:event];
        return;
    }
    if (tracked && [sc window])
        [[sc window] lumenTrackScrollView:sc at:[event locationInWindow]];
}

- (void)_overrideNSScrollerMethod_drawKnobSlotInRect:(NSRect)rect highlight:(BOOL)flag {
    LMPalette p = LMPaletteCurrent();
    // A disabled scroller passes an inset rect, leaving an unpainted rim.
    NSScroller *scroller = (NSScroller *)self;
    if (![scroller isEnabled]) rect = [scroller bounds];
    pillOpt(rect, 0, flag ? p.track : p.scrollerBg, 0);
}

// GNUstep normally reinstalls a menu row whenever the active app changes.
// A unified header lets the user toggle that row explicitly with setMenu:.
- (void)updateMenu:(NSMenu *)menu forWindow:(NSWindow *)window {
    if (menu && NSClassFromString(@"LumenMenus")) return;
    [super updateMenu:menu forWindow:window];
}

- (CGFloat)menuItemHeight { return LMMenuRow; }
- (CGFloat)menuSeparatorHeight { return LMMenuRule; }
- (CGFloat)menuSeparatorInset { return LMSpace3; }

- (void)drawBorderAndBackgroundForMenuItemCell:(NSMenuItemCell *)cell withFrame:(NSRect)r
                                        inView:(NSView *)view state:(GSThemeControlState)state
                                  isHorizontal:(BOOL)horizontal {
    LMPalette p = [self currentPalette];
    [rgb(horizontal ? p.headerBg : p.controlBg) set];
    NSRectFill(r);
    if ([cell isEnabled] && [cell isHighlighted])
        pillOpt(NSInsetRect(r, LMStrokeRule, LMStrokeRule), LMRadiusSelection, p.accentSoft, 0);
}

- (NSColor *)menuBackgroundColor { return rgb([self currentPalette].controlBg); }
- (NSColor *)menuItemBackgroundColor { return rgb([self currentPalette].controlBg); }
- (NSColor *)menuBarBackgroundColor { return rgb([self currentPalette].headerBg); }
- (NSColor *)menuBarBorderColor { return rgb([self currentPalette].border); }
- (NSColor *)menuBorderColor { return rgb([self currentPalette].border); }
- (NSColor *)menuSeparatorColor { return rgb([self currentPalette].border); }
- (NSColor *)toolbarBackgroundColor { return rgb([self currentPalette].headerBg); }
- (NSColor *)toolbarBorderColor { return rgb([self currentPalette].border); }

- (void)drawTableHeaderCell:(NSTableHeaderCell *)c withFrame:(NSRect)r inView:(NSView *)v state:(GSThemeControlState)s {
    pillOpt(r, 0, [self currentPalette].headerCellBg, 0);
    // NSTableHeaderCell draws its own label after this background hook.
}
@end
