// SPDX-License-Identifier: GPL-2.0-or-later
#import "../kit/LumenBar.h"
#import "../kit/LumenIcons.h"
#import "../kit/LumenLayout.h"

static CGFloat ltScale(void) {
    return MAX(1, MIN(2, [[NSUserDefaults standardUserDefaults] doubleForKey:@"LumenTextScale"]));
}
static CGFloat ltControl(void) {
    return MAX(LMSizeTarget, ceil(LMTypeActionHeight * ltScale()) + LMSpace2);
}
static CGFloat ltBarHeight(void) { return ltControl() + 2*LMSpace2; }

@interface LMBarButton (LTAccessiblePress)
- (BOOL)accessibilityPerformPress;
@end

@interface LMBarMark (LTIntrospection)
- (BOOL)ltIsAnimating;
- (NSRect)ltPresentedRect;
- (NSRect)ltDestinationRect;
@end

@implementation LMBarMark (LTIntrospection)
- (BOOL)ltIsAnimating {
    return spring.left.end != 0 || spring.right.end != 0;
}
- (NSRect)ltPresentedRect {
    LMMarkAdvance(&spring, LMMotionNow());
    CGFloat start = round(spring.left.value);
    CGFloat width = MAX(0, round(spring.right.value) - start);
    return NSMakeRect(start, NSMaxY(destination) - LMStrokeFocus, width, LMStrokeFocus);
}
- (NSRect)ltDestinationRect {
    return destination;
}
@end

@interface LTTool : LMBarButton {
@public
    NSInteger icon;
}
- (unsigned)resolvedIconHex;
- (CGFloat)currentIconScale;
@end

@implementation LTTool
- (unsigned)resolvedIconHex {
    if (![self isEnabled]) return palette.disabledText;
    if (primary) return palette.onAccent;
    if (marked) return palette.accentText;
    return palette.ink;
}
- (CGFloat)currentIconScale {
    if (LMReducedMotion()) return 1.0;
    CGFloat press = MAX(0.0, motion.press.value);
    return 1.0 - LMSpringCompression * press;
}
- (void)drawRect:(NSRect)region {
    [super drawRect:region];
    if (icon < 0) return;
    NSRect b = [self bounds];
    BOOL rtl = [self userInterfaceLayoutDirection] == NSUserInterfaceLayoutDirectionRightToLeft;
    NSColor *tint = LMRawColor([self resolvedIconHex]);
    CGFloat scale = [self currentIconScale];
    CGFloat cx = NSMidX(b), cy = NSMidY(b);
    NSRect iconBox = NSMakeRect(round(cx - LMSizeIcon / 2.0), round(cy - LMSizeIcon / 2.0),
                                LMSizeIcon, LMSizeIcon);
    if (fabs(scale - 1.0) > 0.0005) {
        [NSGraphicsContext saveGraphicsState];
        NSAffineTransform *tx = [NSAffineTransform transform];
        [tx translateXBy:cx yBy:cy];
        [tx scaleBy:scale];
        [tx translateXBy:-cx yBy:-cy];
        [tx concat];
        LMDrawIcon((LMIcon)icon, iconBox, tint, rtl);
        [NSGraphicsContext restoreGraphicsState];
    } else {
        LMDrawIcon((LMIcon)icon, iconBox, tint, rtl);
    }
}
@end

static LTTool *ltTool(NSView *host, id owner, SEL action, NSString *name, NSString *text, NSInteger icon) {
    LTTool *button = [[[LTTool alloc] initWithFrame:NSZeroRect] autorelease];
    button->icon = icon;
    [button setTarget:owner];
    [button setAction:action];
    [button configure:name label:text selected:NO palette:LMPaletteCurrent()];
    [host addSubview:button];
    return button;
}

typedef enum {
    LTTabStatusRunning = 0,
    LTTabStatusElevated = 1,
    LTTabStatusExited = 2
} LTTabStatusKind;

@interface LTTabStripView : NSView {
    LTWindowController *controller;
    NSMutableDictionary *buttons;
    LMBarMark *mark;
    LTTool *add, *search, *list, *split, *smaller, *zoom, *larger;
    NSInteger first, drop;
    LTTerminalTab *draggingTab;
    CGFloat stride;
    BOOL rtl;
    CGFloat previousWidth;
    NSString *filter;
}
- (id)initWithFrame:(NSRect)frame controller:(LTWindowController *)ctrl;
- (LTWindowController *)controller;
- (LMBarMark *)selectionMark;
- (NSInteger)dropTargetIndex;
- (void)previewDropAtIndex:(NSInteger)slot;
- (void)refresh;
- (void)dragTab:(LTTerminalTab *)item event:(NSEvent *)event;
- (void)setFilter:(NSString *)query;
- (BOOL)matchesFilter:(NSString *)query;
- (NSArray *)visibleTabs;
@end

@interface LTTabButton : LMBarButton {
@public
    LTTerminalTab *item;
    LTTool *close;
    BOOL pointerDown;
    BOOL dragging;
    LTTabStatusKind lastStatus;
    BOOL statusInitialized;
    LMSpring statusPop;
    NSTimeInterval statusRequested;
}
- (void)setPointerDown:(BOOL)down dragging:(BOOL)isDragging;
- (BOOL)ltIsAnimating;
- (LTTabStatusKind)currentStatusKind;
@end

@implementation LTTabButton
- (void)dealloc { [item release]; [super dealloc]; }
- (LTTabStatusKind)currentStatusKind {
    if ([item hasExited]) return LTTabStatusExited;
    if ([item isElevated]) return LTTabStatusElevated;
    return LTTabStatusRunning;
}
- (void)setPointerDown:(BOOL)down dragging:(BOOL)isDragging {
    if (pointerDown == down && dragging == isDragging) return;
    pointerDown = down;
    dragging = isDragging;
    [self setNeedsDisplay:YES];
}
- (BOOL)ltIsAnimating {
    return motion.press.end != 0 || motion.wash.end != 0 || motion.thumb.end != 0 || statusPop.end != 0;
}
- (void)mouseDown:(NSEvent *)event {
    [(LTTabStripView *)[self superview] dragTab:item event:event];
}
- (void)otherMouseDown:(NSEvent *)event {
    if ([event buttonNumber] == 2) [close accessibilityPerformPress];
}
- (NSMenu *)menuForEvent:(NSEvent *)event {
    (void)event;
    LTTabStripView *strip = (LTTabStripView *)[self superview];
    if (![strip isKindOfClass:[LTTabStripView class]]) return nil;
    LTWindowController *ctrl = [strip controller];
    if (!ctrl || [ctrl isReviewing]) return nil;
    NSArray *tabs = [ctrl tabs];
    NSUInteger idx = [tabs indexOfObjectIdenticalTo:item];
    if (idx == NSNotFound) return nil;

    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Tab"] autorelease];
    NSMenuItem *leftItem = [[[NSMenuItem alloc] initWithTitle:@"Move Tab Left"
                                                       action:@selector(contextMoveLeft:)
                                                keyEquivalent:@""] autorelease];
    [leftItem setTarget:self];
    [leftItem setEnabled:(idx > 0)];
    [menu addItem:leftItem];

    NSMenuItem *rightItem = [[[NSMenuItem alloc] initWithTitle:@"Move Tab Right"
                                                        action:@selector(contextMoveRight:)
                                                 keyEquivalent:@""] autorelease];
    [rightItem setTarget:self];
    [rightItem setEnabled:(idx + 1 < [tabs count])];
    [menu addItem:rightItem];

    [menu addItem:[NSMenuItem separatorItem]];

    NSMenuItem *closeItem = [[[NSMenuItem alloc] initWithTitle:@"Close Tab"
                                                        action:@selector(contextCloseTab:)
                                                 keyEquivalent:@""] autorelease];
    [closeItem setTarget:self];
    [closeItem setEnabled:YES];
    [menu addItem:closeItem];
    return menu;
}
- (NSMenu *)lumenContextMenuForEvent:(NSEvent *)event {
    return [self menuForEvent:event];
}
- (void)contextMoveLeft:(id)sender {
    (void)sender;
    LTWindowController *ctrl = [(LTTabStripView *)[self superview] controller];
    NSUInteger idx = [[ctrl tabs] indexOfObjectIdenticalTo:item];
    if (idx != NSNotFound && idx > 0) [ctrl moveTab:item toIndex:(NSInteger)idx - 1];
}
- (void)contextMoveRight:(id)sender {
    (void)sender;
    LTWindowController *ctrl = [(LTTabStripView *)[self superview] controller];
    NSUInteger idx = [[ctrl tabs] indexOfObjectIdenticalTo:item];
    if (idx != NSNotFound && idx + 1 < [[ctrl tabs] count]) [ctrl moveTab:item toIndex:(NSInteger)idx + 1];
}
- (void)contextCloseTab:(id)sender {
    (void)sender;
    LTWindowController *ctrl = [(LTTabStripView *)[self superview] controller];
    NSUInteger idx = [[ctrl tabs] indexOfObjectIdenticalTo:item];
    if (idx != NSNotFound) [ctrl requestCloseTabAtIndex:(NSInteger)idx];
}
- (void)drawRect:(NSRect)region {
    (void)region;
    NSRect box = [self bounds];
    BOOL rtl = [self userInterfaceLayoutDirection] == NSUserInterfaceLayoutDirectionRightToLeft;
    BOOL down = held || pointerDown || [[self cell] isHighlighted];
    LMControlUpdate(&motion, self, [self isEnabled], hover || dragging, down, marked);

    LTTabStatusKind statusKind = [self currentStatusKind];
    NSTimeInterval now = LMMotionNow();
    if (!statusInitialized) {
        lastStatus = statusKind;
        statusInitialized = YES;
    } else if (statusKind != lastStatus) {
        lastStatus = statusKind;
        if (!LMReducedMotion()) {
            statusPop.value = 1.0;
            statusPop.velocity = 0.0;
            LMSpringTargetSpec(&statusPop, 0.0, now, LMSpringSpatialFast, NO);
        } else {
            statusPop = (LMSpring){.value = 0.0, .destination = 0.0, .spec = LMSpringSpatialFast};
        }
    }
    if (LMSpringAdvance(&statusPop, now)) {
        LMRequestFrame(self, &statusRequested);
    }

    NSRect face = NSInsetRect(box, LMStrokeFocus, LMStrokeFocus);
    CGFloat press = MAX(0.0, motion.press.value);
    CGFloat baseRadius = marked ? LMRadiusControlSelected : LMRadiusControl;
    CGFloat activeRadius = marked ? LMRadiusControl : LMRadiusControlPressed;
    CGFloat radius = LMInterpolateRadius(baseRadius, activeRadius, press);
    NSBezierPath *facePath = [NSBezierPath bezierPathWithRoundedRect:face xRadius:radius yRadius:radius];
    if (marked || dragging || motion.wash.value > 0.0) {
        if (marked) {
            [LMRawColor(palette.accentSoft) setFill];
            [facePath fill];
        }
        CGFloat wash = dragging ? MAX(motion.wash.value, LMOpacityHover * 1.5) : motion.wash.value;
        if (wash > 0.0) {
            [[LMRawColor(palette.ink) colorWithAlphaComponent:wash] setFill];
            [facePath fill];
        }
    }
    if ([[self window] isKeyWindow] && [[self window] firstResponder] == self) {
        [LMRawColor(palette.accentText) setStroke];
        [facePath setLineWidth:LMStrokeFocus];
        [facePath stroke];
    }

    // Expressive status indicator: green circle (running), red rounded square
    // (elevated), open ring (exited), with active tonal halo and press physics.
    CGFloat leadSlot = LMSpace5 + 2.0; // 22pt leading slot prevents any dot/label overlap
    NSRect statusSlot = LMLogicalRect(box, NSMakeRect(0, 0, leadSlot, NSHeight(box)), rtl);
    CGFloat cx = round(NSMinX(statusSlot) + (rtl ? leadSlot - 13.0 : 13.0));
    CGFloat cy = round(NSMidY(box));
    CGFloat glyphScale = LMReducedMotion()
        ? 1.0
        : (1.0 - LMSpringCompression * press + 0.16 * MAX(0.0, statusPop.value));
    CGFloat haloProgress = LMReducedMotion()
        ? ((marked || statusKind == LTTabStatusElevated) ? 1.0 : 0.0)
        : MAX(statusKind == LTTabStatusElevated ? 1.0 : 0.0, MIN(1.0, MAX(0.0, motion.thumb.value)));

    unsigned dotHex = (statusKind == LTTabStatusExited)
        ? (marked ? palette.mutedStrong : palette.outline)
        : ((statusKind == LTTabStatusElevated) ? palette.critical : palette.success);

    if (statusKind != LTTabStatusExited && haloProgress > 0.01) {
        CGFloat haloSize = 13.0 * glyphScale;
        NSRect haloRect = NSMakeRect(cx - haloSize * 0.5, cy - haloSize * 0.5, haloSize, haloSize);
        CGFloat haloAlpha = (statusKind == LTTabStatusElevated ? 0.20 : 0.16) * haloProgress;
        [[LMRawColor(dotHex) colorWithAlphaComponent:haloAlpha] setFill];
        if (statusKind == LTTabStatusElevated) {
            [[NSBezierPath bezierPathWithRoundedRect:haloRect xRadius:3.5 yRadius:3.5] fill];
        } else {
            [[NSBezierPath bezierPathWithOvalInRect:haloRect] fill];
        }
    }

    CGFloat d = 7.0 * glyphScale;
    NSRect dot = NSMakeRect(cx - d * 0.5, cy - d * 0.5, d, d);
    if (statusKind == LTTabStatusExited) {
        NSBezierPath *ring = [NSBezierPath bezierPathWithOvalInRect:NSInsetRect(dot, 0.5, 0.5)];
        [ring setLineWidth:1.5];
        [LMRawColor(dotHex) setStroke];
        [ring stroke];
    } else if (statusKind == LTTabStatusElevated) {
        [LMRawColor(dotHex) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:dot xRadius:2.0 yRadius:2.0] fill];
    } else {
        [LMRawColor(dotHex) setFill];
        [[NSBezierPath bezierPathWithOvalInRect:dot] fill];
    }

    unsigned ink = ![self isEnabled] ? palette.disabledText : (marked ? palette.accentText : palette.mutedStrong);
    NSRect textRect = LMLogicalRect(box,
        NSMakeRect(leadSlot, 0, MAX(0, NSWidth(box) - leadSlot - LMSpace1), NSHeight(box)), rtl);
    NSFont *font = marked ? LMFont([[self font] pointSize], YES) : [self font];
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        font, NSFontAttributeName,
        LMRawColor(ink), NSForegroundColorAttributeName, nil];
    NSString *fitted = LMFit([self title], MAX(0, NSWidth(textRect) - LMSpace1), attrs);
    NSSize size = [fitted sizeWithAttributes:attrs];
    CGFloat tx = rtl ? MAX(NSMinX(textRect), NSMaxX(textRect) - size.width) : NSMinX(textRect);
    [fitted drawAtPoint:NSMakePoint(round(tx), round(NSMidY(textRect) - size.height * 0.5))
         withAttributes:attrs];
}
@end

@implementation LTTabStripView
- (NSView *)hitTest:(NSPoint)point {
    return LMHeaderStripHit(self, [super hitTest:point]);
}
- (id)initWithFrame:(NSRect)frame controller:(LTWindowController *)ctrl {
    if (!(self = [super initWithFrame:frame])) return nil;
    controller = ctrl;
    drop = -1;
    buttons = [NSMutableDictionary new];
    add = ltTool(self, ctrl, @selector(newTab:), @"New Tab", @"", LMIconPlus);
    list = ltTool(self, ctrl, @selector(searchTabs:), @"Search Tabs", @"", LMIconList);
    search = ltTool(self, ctrl, @selector(toggleFindBar:), @"Find in Pane", @"", LMIconSearch);
    split = ltTool(self, ctrl, @selector(splitRight:), @"Split Right", @"", LMIconColumns);
    smaller = ltTool(self, ctrl, @selector(zoomOut:), @"Zoom Out", @"−", -1);
    zoom = ltTool(self, ctrl, @selector(zoomReset:), @"Reset Zoom", @"", -1);
    larger = ltTool(self, ctrl, @selector(zoomIn:), @"Zoom In", @"+", -1);
    mark = [[[LMBarMark alloc] initWithFrame:[self bounds]] autorelease];
    [self addSubview:mark];
    return self;
}
- (void)dealloc { [buttons release]; [filter release]; [super dealloc]; }
- (LTWindowController *)controller { return controller; }
- (LMBarMark *)selectionMark { return mark; }
- (NSInteger)dropTargetIndex { return drop; }
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NSMinY([self frame]) >= LMSizeHeader; }
- (void)drawRect:(NSRect)region {
    LMPalette p = LMPaletteCurrent();
    if ([self isOpaque]) {
        [LMRawColor(p.sidebarBg) setFill];
        NSRectFill(region);
    }
    if (drop >= first && stride > 0) {
        NSArray *tabs = [self visibleTabs];
        NSInteger active = (NSInteger)[tabs indexOfObjectIdenticalTo:[controller activeTab]];
        if (drop < (NSInteger)[tabs count] && drop != active) {
            NSRect b = [self bounds];
            CGFloat side = ltControl(), gap = LMSpace2;
            CGFloat x = gap + (drop - first) * stride;
            NSRect slotRect = LMLogicalRect(b, NSMakeRect(x, gap, stride - gap, side), rtl);
            NSRect face = NSInsetRect(slotRect, LMStrokeFocus, LMStrokeFocus);
            [[LMRawColor(p.accentText) colorWithAlphaComponent:LMOpacityHover] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:face xRadius:LMRadiusControl yRadius:LMRadiusControl] fill];
        }
    }
}
- (void)open:(LTTabButton *)sender {
    NSUInteger index = [[controller tabs] indexOfObjectIdenticalTo:sender->item];
    if (index == NSNotFound) return;
    [controller selectTabAtIndex:(NSInteger)index];
}
- (void)closeTab:(id)sender {
    for (LTTabButton *button in [buttons allValues])
        if (button->close == sender) {
            [controller requestCloseTabAtIndex:(NSInteger)[[controller tabs] indexOfObjectIdenticalTo:button->item]];
            return;
        }
}
- (void)previewDropAtIndex:(NSInteger)slot {
    NSInteger count = (NSInteger)[[controller tabs] count];
    NSInteger normalized = (slot >= 0 && slot < count && !filter) ? slot : -1;
    if (drop == normalized) return;
    drop = normalized;
    [self refresh];
}
- (void)setFilter:(NSString *)query {
    [filter release];
    filter = [query copy];
    [self refresh];
}
- (BOOL)matchesFilter:(NSString *)query { return [filter isEqual:query]; }
- (NSArray *)visibleTabs {
    if (![filter length]) return [controller tabs];
    NSMutableArray *matches = [NSMutableArray array];
    for (LTTerminalTab *item in [controller tabs])
        if ([[item displayTitle] rangeOfString:filter options:NSCaseInsensitiveSearch].location != NSNotFound)
            [matches addObject:item];
    return matches;
}
- (void)refresh {
    NSRect b = [self bounds];
    rtl = [self userInterfaceLayoutDirection] == NSUserInterfaceLayoutDirectionRightToLeft;
    CGFloat side = ltControl(), gap = LMSpace2, slot = side + gap;
    CGFloat end = NSWidth(b) - gap;
    CGFloat minimum = MIN(LMLayoutNavigationMin * ltScale(), MAX(2 * side, end - 3 * slot - gap));
    LMPalette colors = LMPaletteCurrent();
    NSArray *tools = [NSArray arrayWithObjects:search, list, add, split, larger, zoom, smaller, nil];
    BOOL showZoom = end >= minimum + 8 * slot + gap;
    for (LTTool *button in tools) {
        BOOL hide = button == split ? end < minimum + slot + gap :
            (button == larger || button == smaller || button == zoom) && !showZoom;
        [button setHidden:hide];
        if (hide) continue;
        CGFloat width = button == zoom ? 2 * side : side;
        end -= width;
        [button setFrame:LMLogicalRect(b, NSMakeRect(end, gap, width, side), rtl)];
        [button setFont:LMFont(LMTypeLabelSize * ltScale(), NO)];
        NSString *title = button == zoom ? [NSString stringWithFormat:@"%.0f%%", 100 * [controller fontSize] / LTBaseSize()] : [button title];
        [button configure:[button command] label:title selected:(button == search && [controller isFindVisible] && !filter)
            || (button == list && filter) palette:colors];
        end -= gap;
    }
    NSArray *tabs = [self visibleTabs];
    NSInteger count = (NSInteger)[tabs count];
    NSUInteger activeIdx = [tabs indexOfObjectIdenticalTo:[controller activeTab]];
    NSInteger active = (activeIdx == NSNotFound) ? -1 : (NSInteger)activeIdx;
    NSInteger capacity = MAX(1, (NSInteger)floor((end - gap) / minimum));
    stride = MIN(LMLayoutListMin, floor((end - gap) / MAX(1, MIN(count, capacity))));
    if (active < 0) first = 0;
    else first = MAX(0, MIN(MIN(first, active), count - capacity));
    if (active >= 0 && active >= first + capacity) first = active - capacity + 1;
    for (NSNumber *key in [buttons allKeys]) {
        LTTabButton *button = [buttons objectForKey:key];
        NSUInteger visIdx = [tabs indexOfObjectIdenticalTo:button->item];
        if (![[controller tabs] containsObject:button->item]) {
            [button->close removeFromSuperview];
            [button removeFromSuperview];
            [buttons removeObjectForKey:key];
        } else if (visIdx == NSNotFound ||
                   (NSInteger)visIdx < first ||
                   (NSInteger)visIdx >= first + capacity) {
            [button setHidden:YES];
            [button->close setHidden:YES];
        }
    }
    BOOL sameWidth = (previousWidth > 0 && previousWidth == NSWidth(b));
    NSInteger targetSlot = (drop >= 0 && drop < count) ? drop : active;
    [mark setFrame:b];
    [mark setHidden:targetSlot < first || targetSlot >= first + capacity];
    BOOL addedTab = NO;
    for (NSInteger i = first; i < MIN(count, first + capacity); i++) {
        LTTerminalTab *item = [tabs objectAtIndex:(NSUInteger)i];
        NSNumber *key = [NSNumber numberWithUnsignedInteger:[item tabNumber]];
        LTTabButton *button = [buttons objectForKey:key];
        if (!button) {
            button = [[[LTTabButton alloc] initWithFrame:NSZeroRect] autorelease];
            button->item = [item retain];
            [button setTarget:self];
            [button setAction:@selector(open:)];
            [button setTabDirty:NO];
            [self addSubview:button];
            button->close = ltTool(self, self, @selector(closeTab:), @"Close Tab", @"", LMIconClose);
            [buttons setObject:button forKey:key];
            addedTab = YES;
        }
        [button setHidden:NO];
        [button->close setHidden:NO];
        CGFloat x = gap + (i - first) * stride;
        NSRect rect = LMLogicalRect(b, NSMakeRect(x, gap, stride - gap, side), rtl);
        [button setFrame:LMLogicalRect(b, NSMakeRect(x, gap, MAX(0, stride - gap - side), side), rtl)];
        [button->close setFrame:LMLogicalRect(b, NSMakeRect(x + MAX(0, stride - gap - side), gap, side, side), rtl)];
        [button setFont:LMFont(LMTypeLabelSize * ltScale(), NO)];
        NSString *name = [NSString stringWithFormat:@"%@, %@, tab %ld of %ld", [item displayTitle],
            [item hasExited] ? @"exited" : [item isElevated] ? @"elevated" : @"running", (long)i + 1, (long)count];
        [button configure:name label:[item displayTitle] selected:i == active palette:colors];
        [button->close configure:[@"Close " stringByAppendingString:[item displayTitle]] label:@"" selected:NO palette:colors];
        if (i == targetSlot) {
            rect.origin.y += gap;
            // Glide smoothly on LMMarkEdges both on tab switches and dynamically
            // as drop target slot changes during dragTab:event: (0ms under Reduce Motion).
            [mark selectRect:rect color:colors.accentText animated:sameWidth];
        }
    }
    if (addedTab) {
        [mark retain];
        [mark removeFromSuperview];
        [self addSubview:mark];
        [mark release];
    }
    if (NSWidth(b) > 0) previousWidth = NSWidth(b);
    [self setNeedsDisplay:YES];
}
- (void)dragTab:(LTTerminalTab *)item event:(NSEvent *)event {
    NSPoint start = [event locationInWindow];
    LTTabButton *dragButton = [buttons objectForKey:[NSNumber numberWithUnsignedInteger:[item tabNumber]]];
    draggingTab = item;
    [dragButton setPointerDown:YES dragging:NO];
    [[self window] displayIfNeeded];

    BOOL draggingNow = NO;
    while (YES) {
        BOOL animating = !LMReducedMotion() && ([mark ltIsAnimating] || [dragButton ltIsAnimating]);
        NSDate *limit = animating
            ? [NSDate dateWithTimeIntervalSinceNow:1.0 / 60.0]
            : [NSDate distantFuture];
        NSEvent *next = [[self window] nextEventMatchingMask:NSLeftMouseDraggedMask | NSLeftMouseUpMask | NSKeyDownMask
                                                   untilDate:limit
                                                      inMode:NSEventTrackingRunLoopMode
                                                     dequeue:YES];
        if (!next) {
            if (animating) {
                [mark setNeedsDisplay:YES];
                [dragButton setNeedsDisplay:YES];
                [[self window] displayIfNeeded];
            }
            continue;
        }
        if ([next type] == NSKeyDown) {
            if ([[next charactersIgnoringModifiers] isEqual:@"\033"]) {
                [self previewDropAtIndex:-1];
                break;
            }
            continue;
        }
        NSPoint point = [self convertPoint:[next locationInWindow] fromView:nil];
        if (!filter && (draggingNow || fabs([next locationInWindow].x - start.x) >= LMDragThreshold)) {
            draggingNow = YES;
            [dragButton setPointerDown:YES dragging:YES];
            CGFloat x = rtl ? NSWidth([self bounds]) - point.x : point.x;
            NSInteger cand = first + (NSInteger)floor((x - LMSpace2) / MAX(1.0, stride));
            if (cand < 0 || cand >= (NSInteger)[[controller tabs] count] || !NSPointInRect(point, [self bounds]))
                cand = -1;
            [self previewDropAtIndex:cand];
            [[self window] displayIfNeeded];
        }
        if ([next type] == NSLeftMouseUp) {
            if (drop >= 0) {
                NSInteger destination = drop;
                drop = -1;
                [controller moveTab:item toIndex:destination];
            } else if (!draggingNow && NSPointInRect(point, [self bounds]) &&
                       fabs([next locationInWindow].x - start.x) < LMDragThreshold) {
                [dragButton setPointerDown:NO dragging:NO];
                [dragButton accessibilityPerformPress];
            }
            break;
        }
    }
    draggingTab = nil;
    [dragButton setPointerDown:NO dragging:NO];
    if (drop != -1) {
        drop = -1;
        [self refresh];
    } else {
        [self setNeedsDisplay:YES];
    }
}
@end

@interface LTFindBarView : NSView {
    LTWindowController *controller;
    LMBarField *queryField;
    NSTextField *status;
    LTTool *prev, *next, *close;
    BOOL searchingTabs;
}
- (id)initWithFrame:(NSRect)frame controller:(LTWindowController *)ctrl;
- (NSTextField *)queryField;
- (NSString *)queryText;
- (void)focusQueryField;
- (void)layoutControls;
- (void)setTabSearch:(BOOL)flag;
- (BOOL)searchingTabs;
- (void)updateStatus:(NSString *)message;
@end

@implementation LTFindBarView
- (id)initWithFrame:(NSRect)frame controller:(LTWindowController *)ctrl {
    if (!(self = [super initWithFrame:frame])) return nil;
    controller = ctrl;
    queryField = [[[LMBarField alloc] initWithFrame:NSZeroRect] autorelease];
    [queryField setDelegate:(id)self];
    [queryField setTarget:self];
    [queryField setAction:@selector(submit:)];
    [self addSubview:queryField];
    status = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
    [status setBezeled:NO];
    [status setEditable:NO];
    [status setSelectable:NO];
    [status setDrawsBackground:NO];
    [self addSubview:status];
    prev = ltTool(self, ctrl, @selector(findPrevious:), @"Previous Match", @"↑", -1);
    next = ltTool(self, ctrl, @selector(findNext:), @"Next Match", @"↓", -1);
    close = ltTool(self, ctrl, @selector(hideFindBar:), @"Close Find", @"", LMIconClose);
    [self setTabSearch:NO];
    return self;
}
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)region {
    LMPalette p = LMPaletteCurrent();
    [LMRawColor(p.headerBg) setFill];
    NSRectFill(region);
    NSRect b = [self bounds];
    if (NSHeight(b) >= LMStrokeRule) {
        [LMRawColor(p.border) setFill];
        NSRectFill(NSMakeRect(0, NSMaxY(b) - LMStrokeRule, NSWidth(b), LMStrokeRule));
    }
}
- (NSTextField *)queryField { return queryField; }
- (NSString *)queryText { return [queryField stringValue] ?: @""; }
- (BOOL)searchingTabs { return searchingTabs; }
- (void)setTabSearch:(BOOL)flag {
    if (flag != searchingTabs) [queryField setStringValue:@""];
    searchingTabs = flag;
    NSString *name = flag ? @"Search Tabs" : @"Find in Pane";
    [queryField setToolTip:name];
    [[queryField cell] setPlaceholderString:name];
}
- (void)focusQueryField { [queryField selectText:self]; }
- (void)layoutControls {
    NSRect b = [self bounds];
    CGFloat side = ltControl(), gap = LMSpace2, end = NSWidth(b) - gap;
    BOOL rtl = [self userInterfaceLayoutDirection] == NSUserInterfaceLayoutDirectionRightToLeft;
    LMPalette p = LMPaletteCurrent();
    for (LTTool *button in [NSArray arrayWithObjects:close, next, prev, nil]) {
        end -= side;
        [button setFrame:LMLogicalRect(b, NSMakeRect(end, gap, side, side), rtl)];
        [button setFont:LMFont(LMTypeLabelSize * ltScale(), NO)];
        [button configure:[button command] label:[button title] selected:NO palette:p];
        end -= gap;
    }
    CGFloat size = ltScale() * LMTypeLabelSize;
    CGFloat label = ceil(size * 7.5);
    BOOL wrap = NSHeight(b) > ltBarHeight() + LMSpace1;
    [status setFont:LMFont(size, NO)];
    [status setTextColor:LMRawColor(p.mutedStrong)];
    [status setAlignment:rtl ? NSLeftTextAlignment : NSRightTextAlignment];
    [status setFrame:LMLogicalRect(b,
        NSMakeRect(wrap ? gap : end - label,
                   wrap ? ltBarHeight() : gap + (side - size * 1.5) / 2,
                   wrap ? MAX(0, NSWidth(b) - 2 * gap) : label,
                   ceil(size * 1.5)),
        rtl)];
    [queryField setFont:LMFont(size, NO)];
    [queryField setTextColor:LMRawColor(p.ink)];
    [queryField setBackgroundColor:LMRawColor(p.canvas)];
    NSText *editor = [queryField currentEditor];
    if (editor) {
        [editor setTextColor:LMRawColor(p.ink)];
        [editor setBackgroundColor:LMRawColor(p.canvas)];
        if ([editor isKindOfClass:[NSTextView class]]) {
            [(NSTextView *)editor setInsertionPointColor:LMRawColor(p.accentText)];
        }
    }
    [queryField setFrame:LMLogicalRect(b, NSMakeRect(gap, gap, MAX(0, end - gap - (wrap ? 0 : label + gap)), side), rtl)];
    [self setNeedsDisplay:YES];
}
- (void)updateStatus:(NSString *)message {
    if (![[status stringValue] isEqual:message]) {
        [status setStringValue:message];
        NSAccessibilityPostNotificationWithUserInfo(status, NSAccessibilityAnnouncementRequestedNotification,
            [NSDictionary dictionaryWithObject:message forKey:NSAccessibilityAnnouncementKey]);
    }
}
- (void)controlTextDidChange:(NSNotification *)note {
    (void)note;
    [controller performFindWithText:[self queryText] backwards:NO];
}
- (void)submit:(id)sender {
    (void)sender;
    if (searchingTabs) [controller acceptTabResult];
    else [controller performFindWithText:[self queryText] backwards:([[NSApp currentEvent] modifierFlags] & NSShiftKeyMask) != 0];
}
- (BOOL)control:(NSControl *)control textView:(NSTextView *)textView doCommandBySelector:(SEL)cmd {
    (void)textView;
    if (sel_isEqual(cmd, @selector(cancelOperation:))) [controller hideFindBar:self];
    else if (sel_isEqual(cmd, @selector(insertNewline:))) [self submit:control];
    else if (sel_isEqual(cmd, @selector(moveUp:))) [controller findPrevious:self];
    else if (sel_isEqual(cmd, @selector(moveDown:))) [controller findNext:self];
    else return NO;
    return YES;
}
@end
