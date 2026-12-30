// SPDX-License-Identifier: GPL-2.0-or-later
#import "LEEditor.h"
#import "../kit/LumenScroll.h"
#import "../kit/LumenLayout.h"
#import "../kit/LumenIcons.h"
#import "../kit/LumenTabStrip.h"
#import "../kit/LumenProgress.inc"
#import "../kit/LumenClipboard.h"
NSArray *LEZooms(void) {
    return [@"50 67 75 80 90 100 110 125 150 175 200 250 300 400" componentsSeparatedByString:@" "];
}
CGFloat LEStep(CGFloat zoom, NSInteger direction) {
    return LMZoomTextScale(LMZoomBySteps(zoom/100,direction))*100;
}
static void Fill(NSRect r, unsigned color, CGFloat radius) {
    if (NSIsEmptyRect(r)) return;
    [LMRawColor(color) setFill];
    if (radius)
        [[NSBezierPath bezierPathWithRoundedRect:r xRadius:radius yRadius:radius] fill];
    else
        NSRectFill(r);
}
static void FontLabel(NSString *s, NSRect r, NSFont *font, unsigned color, int align) {
    if (![s length] || r.size.width <= 0) return;
    NSDictionary *attrs =
        [NSDictionary dictionaryWithObjectsAndKeys:font, NSFontAttributeName, LMRawColor(color),
                                                   NSForegroundColorAttributeName, nil];
    s = LMFit(s, r.size.width, attrs);
    NSSize z = [s sizeWithAttributes:attrs];
    [s drawAtPoint:NSMakePoint(floor(r.origin.x + align * (r.size.width - z.width) / 2),
                               floor(NSMidY(r) - z.height / 2))
        withAttributes:attrs];
}
static void Label(NSString *s, NSRect r, CGFloat size, BOOL bold, unsigned color, int align) {
    FontLabel(s, r, LMFont(size, bold), color, align);
}

static void LEDrawGlyph(LEButtonIcon kind, NSRect box, NSColor *color, CGFloat scale,
                        CGFloat disclosureProgress, BOOL rtl) {
    if (NSIsEmptyRect(box) || kind == LEIconNone) return;
    [NSGraphicsContext saveGraphicsState];
    NSPoint center = NSMakePoint(NSMidX(box), NSMidY(box));
    NSAffineTransform *xf = [NSAffineTransform transform];
    [xf translateXBy:center.x yBy:center.y];
    [xf scaleBy:scale];
    [xf translateXBy:-center.x yBy:-center.y];
    [xf concat];
    [color setStroke];
    [color setFill];
    if (kind == LEIconClose || kind == LEIconPlus) {
        CGFloat side = MIN(NSWidth(box), NSHeight(box));
        NSRect r = NSMakeRect(center.x - side/2, center.y - side/2, side, side);
        LMDrawIcon(kind == LEIconClose ? LMIconClose : LMIconPlus, r, color, rtl);
    } else if (kind == LEIconUp || kind == LEIconDown) {
        CGFloat side = MIN(NSWidth(box), NSHeight(box));
        NSBezierPath *path = LMIconPath(LMIconUp,
            NSMakeRect(center.x - side/2, center.y - side/2, side, side), rtl);
        if (kind == LEIconDown) {
            NSAffineTransform *flip = [NSAffineTransform transform];
            [flip translateXBy:0 yBy:center.y];
            [flip scaleXBy:1 yBy:-1];
            [flip translateXBy:0 yBy:-center.y];
            [path transformUsingAffineTransform:flip];
        }
        [path stroke];
    } else if (kind == LEIconChevronDown) {
        CGFloat span = MIN(NSWidth(box), NSHeight(box)) * 0.28;
        NSBezierPath *p = [NSBezierPath bezierPath];
        [p setLineWidth:LMStrokeIcon];
        [p setLineCapStyle:NSRoundLineCapStyle];
        [p setLineJoinStyle:NSRoundLineJoinStyle];
        [p moveToPoint:NSMakePoint(center.x - span, center.y - span * 0.5)];
        [p lineToPoint:NSMakePoint(center.x, center.y + span * 0.55)];
        [p lineToPoint:NSMakePoint(center.x + span, center.y - span * 0.5)];
        [p stroke];
    } else if (kind == LEIconDisclosure) {
        CGFloat t = MIN(1.0, MAX(0.0, disclosureProgress));
        if (NSWidth(box) >= 13.5) {
            // Compact +/- morph: horizontal bar stays anchored while vertical bar folds smoothly.
            CGFloat arm = 5.0;
            NSBezierPath *p = [NSBezierPath bezierPath];
            [p setLineWidth:LMStrokeIcon];
            [p setLineCapStyle:NSRoundLineCapStyle];
            [p moveToPoint:NSMakePoint(center.x - arm, center.y)];
            [p lineToPoint:NSMakePoint(center.x + arm, center.y)];
            CGFloat vArm = arm * (1.0 - t);
            if (vArm > 0.35) {
                [p moveToPoint:NSMakePoint(center.x, center.y - vArm)];
                [p lineToPoint:NSMakePoint(center.x, center.y + vArm)];
            }
            [p stroke];
        } else {
            // Labeled disclosure chevron rotating 0 -> 180 deg on LMSpringSpatialFast.
            NSAffineTransform *rot = [NSAffineTransform transform];
            [rot translateXBy:center.x yBy:center.y];
            [rot rotateByDegrees:180.0 * t];
            [rot translateXBy:-center.x yBy:-center.y];
            [rot concat];
            CGFloat span = 3.6;
            NSBezierPath *p = [NSBezierPath bezierPath];
            [p setLineWidth:1.6];
            [p setLineCapStyle:NSRoundLineCapStyle];
            [p setLineJoinStyle:NSRoundLineJoinStyle];
            [p moveToPoint:NSMakePoint(center.x - span, center.y - 1.8)];
            [p lineToPoint:NSMakePoint(center.x, center.y + 1.8)];
            [p lineToPoint:NSMakePoint(center.x + span, center.y - 1.8)];
            [p stroke];
        }
    } else if (kind == LEIconEllipsis) {
        for (int i = -1; i <= 1; i++) {
            [[NSBezierPath bezierPathWithOvalInRect:
                NSMakeRect(center.x + i * 5.0 - 1.5, center.y - 1.5, 3.0, 3.0)] fill];
        }
    }
    [NSGraphicsContext restoreGraphicsState];
}

@implementation LEBarButton
- (void)acknowledge { LMControlActivate(&motion, self); }
- (CGFloat)currentPress { return motion.press.value; }
- (CGFloat)currentWash { return motion.wash.value; }
- (void)setFrame:(NSRect)frame {
    BOOL changed = !NSEqualSizes([self frame].size, frame.size);
    [super setFrame:frame];
    if (changed || !tracking) {
        if (tracking) [self removeTrackingRect:tracking];
        tracking = [self addTrackingRect:[self bounds] owner:self userData:NULL assumeInside:NO];
        hover = NO;
    }
}
- (void)viewWillMoveToWindow:(NSWindow *)newWindow {
    if (!newWindow && tracking) {
        [self removeTrackingRect:tracking];
        tracking = 0;
        hover = held = NO;
    }
    [super viewWillMoveToWindow:newWindow];
}
- (void)keyDown:(NSEvent *)event {
    if (modeSegment && segmentPeer && [segmentPeer isEnabled]) {
        NSString *s = [event charactersIgnoringModifiers];
        unichar ch = [s length] ? [s characterAtIndex:0] : 0;
        if (ch == NSLeftArrowFunctionKey || ch == NSRightArrowFunctionKey ||
            ch == NSUpArrowFunctionKey || ch == NSDownArrowFunctionKey) {
            [segmentPeer accessibilityPerformPress];
            [[self window] makeFirstResponder:segmentPeer];
            return;
        }
    }
    [super keyDown:event];
}
- (void)drawRect:(NSRect)dirtyRect {
    NSRect box = [self bounds];
    BOOL enabled = [self isEnabled];
    BOOL down = held || [[self cell] isHighlighted];
    LMControlUpdate(&motion, self, enabled, hover, down, marked);
    BOOL rtl = [Preferences boolForKey:@"LumenRightToLeft"] ||
        [self userInterfaceLayoutDirection] == NSUserInterfaceLayoutDirectionRightToLeft;
    CGFloat press = MAX(0.0, motion.press.value);
    CGFloat glyphScale = 1.0 - LMSpringCompression * press;
    NSRect face = compactIcon ? NSInsetRect(box, LMSpace1, LMSpace1)
                              : NSInsetRect(box, LMStrokeFocus, LMStrokeFocus);
    BOOL pureText = (icon == LEIconNone && !trailingChevron && !tab && !modeSegment);
    if (pureText && press > 0.001) {
        CGFloat squeeze = NSHeight(face) * LMSpringCompression * press * 0.5;
        face = NSInsetRect(face, squeeze, squeeze);
    }
    BOOL latched = marked && !tab && !modeSegment;
    CGFloat pillR = (tab || modeSegment) ? (CGFloat)LMRadiusControl
                                         : MIN((CGFloat)LMRadiusButton, MIN(NSWidth(face), NSHeight(face)) * 0.5);
    CGFloat baseRadius = latched ? MIN(pillR, (CGFloat)LMRadiusControlSelected) : pillR;
    CGFloat activeRadius = latched ? LMRadiusControl : MIN(baseRadius, (CGFloat)((tab || modeSegment) ? LMRadiusControlPressed : LMRadiusButtonPressed));
    CGFloat radius = LMInterpolateRadius(baseRadius, activeRadius, press);
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:face xRadius:radius yRadius:radius];
    if (primary && enabled) {
        [LMRawColor(LMAccentForWhiteText(palette.accentFill)) setFill];
        [path fill];
        if (motion.wash.value > 0) {
            [[[NSColor blackColor] colorWithAlphaComponent:motion.wash.value] setFill];
            [path fill];
        }
    } else if (latched || motion.wash.value > 0) {
        if (latched) {
            [LMRawColor(palette.accentSoft) setFill];
            [path fill];
        }
        if (motion.wash.value > 0) {
            [[LMRawColor(palette.ink) colorWithAlphaComponent:motion.wash.value] setFill];
            [path fill];
        }
    }
    if ([[self window] isKeyWindow] && [[self window] firstResponder] == self) {
        NSRect ringRect = primary ? NSInsetRect(box, 1, 1) : NSInsetRect(box, LMStrokeFocus, LMStrokeFocus);
        CGFloat ringRadius = primary ? LMRadiusControl : radius;
        NSBezierPath *ring = [NSBezierPath bezierPathWithRoundedRect:ringRect xRadius:ringRadius yRadius:ringRadius];
        [LMRawColor(primary ? palette.ink : palette.accentText) setStroke];
        [ring setLineWidth:LMStrokeFocus];
        [ring stroke];
    }
    unsigned ink = !enabled ? palette.disabledText
                 : primary ? palette.onAccent
                 : marked ? palette.accentText
                 : tab ? palette.mutedStrong
                 : (compactIcon && motion.wash.value < 0.01) ? palette.mutedStrong
                 : palette.ink;
    NSColor *fgColor = LMRawColor(ink);

    if (icon != LEIconNone && ![[self title] length]) {
        CGFloat side = compactIcon ? 14.0 : 16.0;
        NSRect iconBox = NSMakeRect(NSMidX(box) - side/2, NSMidY(box) - side/2, side, side);
        LEDrawGlyph(icon, iconBox, fgColor, glyphScale, motion.thumb.value, rtl);
        return;
    }

    if (tab) {
        if (dirty) {
            CGFloat dotSide = 6.0 * glyphScale;
            CGFloat dotCenterX = rtl ? (NSMaxX(box) - LMSpace2 - 3.0) : (NSMinX(box) + LMSpace2 + 3.0);
            [LMRawColor(palette.accentText) setFill];
            [[NSBezierPath bezierPathWithOvalInRect:
                NSMakeRect(dotCenterX - dotSide/2, NSMidY(box) - dotSide/2, dotSide, dotSide)] fill];
        }
        CGFloat lead = dirty ? LMSpace5 : LMSpace3;
        NSRect textBox = NSMakeRect(rtl ? (NSMinX(box) + LMSpace1) : (NSMinX(box) + lead),
                                    NSMinY(box),
                                    MAX(0, NSWidth(box) - lead - LMSpace1),
                                    NSHeight(box));
        NSFont *font = marked ? LMFont([[self font] pointSize], YES) : [self font];
        FontLabel([self title], textBox, font, ink, rtl ? 2 : 0);
        return;
    }

    NSFont *font = (marked || primary) ? LMFont([[self font] pointSize], YES) : [self font];
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        font, NSFontAttributeName, fgColor, NSForegroundColorAttributeName, nil];
    BOOL hasTrailing = trailingChevron || (icon == LEIconDisclosure && [[self title] length] > 0);
    CGFloat iconSlot = hasTrailing ? 14.0 : 0.0;
    NSString *s = LMFit([self title], MAX(0, NSWidth(box) - LMSpace2 - iconSlot), attrs);
    NSSize size = [s sizeWithAttributes:attrs];
    CGFloat totalW = size.width + (hasTrailing ? (4.0 + 10.0) : 0.0);
    CGFloat startX = round(NSMidX(box) - totalW / 2.0);
    CGFloat textX = hasTrailing && rtl ? (startX + 14.0) : startX;
    [s drawAtPoint:NSMakePoint(textX, round(NSMidY(box) - size.height / 2.0)) withAttributes:attrs];
    if (hasTrailing) {
        CGFloat gx = rtl ? startX : (startX + size.width + 4.0);
        NSRect chevronBox = NSMakeRect(gx, NSMidY(box) - 5.0, 10.0, 10.0);
        LEDrawGlyph(icon == LEIconDisclosure ? LEIconDisclosure : LEIconChevronDown,
                    chevronBox, fgColor, glyphScale, motion.thumb.value, rtl);
    }
}
@end

@implementation LEBarMark
- (void)selectRect:(NSRect)rect color:(unsigned)color animated:(BOOL)animated {
    CGFloat w = NSWidth([self bounds]);
    BOOL resized = trackWidth != w;
    trackWidth = w;
    BOOL snap = !animated || resized || NSIsEmptyRect(destination) || LMReducedMotion();
    destination = rect;
    ink = color;
    LMMarkEdges(&spring, NSMinX(rect), NSMaxX(rect), LMMotionNow(), snap);
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    if (LMMarkAdvance(&spring, LMMotionNow())) LMRequestFrame(self, &requested);
    CGFloat limit = NSWidth([self bounds]);
    CGFloat start = MAX(0, round(spring.left.value));
    CGFloat end = MIN(limit, round(spring.right.value));
    if (end <= start) return;
    [LMRawColor(ink) setFill];
    NSRectFill(NSMakeRect(start, NSMaxY(destination) - LMStrokeFocus, end - start, LMStrokeFocus));
}
@end

@interface LEEditor (LEDocumentMenuActions)
- (BOOL)canRevealTab:(LETab *)target;
- (void)revealTab:(LETab *)target;
@end

@interface LETabButton : LMTabItemButton {
  @public
    LETab *tabItem;
    LEPanel *stripPanel;
}
@end
@implementation LETabButton
- (void)dealloc {
    [tabItem release];
    [super dealloc];
}
- (NSRect)lumenContextMenuAnchor { return [self bounds]; }
- (NSMenu *)menuForEvent:(NSEvent *)event {
    (void)event;
    LEEditor *editor = stripPanel ? stripPanel->owner : nil;
    if (!editor || !tabItem || ![editor->tabs containsObject:tabItem] ||
        LMWindowHasActiveSheet(editor->window) || editor->comparison) return nil;
    NSUInteger idx = [editor->tabs indexOfObjectIdenticalTo:tabItem];
    NSUInteger count = [editor->tabs count];
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Tab"] autorelease];
    NSMenuItem *newItem = [menu addItemWithTitle:@"New Tab" action:@selector(tabAction:) keyEquivalent:@""];
    [newItem setTarget:self];
    [newItem setRepresentedObject:tabItem];
    [menu addItem:[NSMenuItem separatorItem]];
    for (NSString *name in List(@"Open Beside", @"Move Tab Left", @"Move Tab Right",
                                @"Move Tab to New Window", @"Version History…",
                                @"Save a Copy…", @"Reveal in Files")) {
        NSMenuItem *entry = [menu addItemWithTitle:name action:@selector(tabAction:) keyEquivalent:@""];
        [entry setTarget:self];
        [entry setRepresentedObject:tabItem];
        if ([name isEqual:@"Move Tab Left"]) [entry setEnabled:(idx > 0)];
        else if ([name isEqual:@"Move Tab Right"]) [entry setEnabled:(idx + 1 < count)];
        else if ([name isEqual:@"Move Tab to New Window"]) [entry setEnabled:(count > 1)];
        else if ([name isEqual:@"Reveal in Files"]) [entry setEnabled:[editor canRevealTab:tabItem]];
    }
    [menu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *closeItem = [menu addItemWithTitle:@"Close Tab" action:@selector(tabAction:) keyEquivalent:@""];
    [closeItem setTarget:self];
    [closeItem setRepresentedObject:tabItem];
    return menu;
}
- (void)tabAction:(id)sender {
    LEEditor *editor = stripPanel ? stripPanel->owner : nil;
    LETab *item = [sender representedObject];
    if (!editor || ![editor->tabs containsObject:item] ||
        LMWindowHasActiveSheet(editor->window) || editor->comparison) return;
    NSString *cmd = [sender title];
    NSUInteger idx = [editor->tabs indexOfObjectIdenticalTo:item];
    if ([cmd isEqual:@"New Tab"]) {
        [editor activate:item];
        [editor command:@"New Tab"];
    } else if ([cmd isEqual:@"Close Tab"]) {
        [editor requestClose:List(item)];
    } else if ([cmd isEqual:@"Move Tab Left"] && idx > 0) {
        [editor moveTab:item to:idx - 1];
    } else if ([cmd isEqual:@"Move Tab Right"] && idx + 1 < [editor->tabs count]) {
        [editor moveTab:item to:idx + 1];
    } else if ([cmd isEqual:@"Version History…"] || [cmd isEqual:@"Version History"]) {
        [editor activate:item];
        [editor showHistory];
    } else if ([cmd isEqual:@"Save a Copy…"]) {
        [editor activate:item];
        [editor command:@"Save a Copy…"];
    } else if ([cmd isEqual:@"Reveal in Files"]) {
        [editor revealTab:item];
    } else {
        [editor openWindowFor:item beside:[cmd isEqual:@"Open Beside"]];
    }
}
@end

@implementation LEPanel
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        tabHovered = -1;
        tabDrop = -1;
    }
    return self;
}
- (BOOL)isRTL {
    return [Preferences boolForKey:@"LumenRightToLeft"] ||
        [super userInterfaceLayoutDirection] == NSUserInterfaceLayoutDirectionRightToLeft;
}
- (NSUserInterfaceLayoutDirection)userInterfaceLayoutDirection {
    return [Preferences boolForKey:@"LumenRightToLeft"]
        ? NSUserInterfaceLayoutDirectionRightToLeft
        : [super userInterfaceLayoutDirection];
}
- (void)setHidden:(BOOL)flag {
    if (flag && !([self isHidden])) {
        markPresented = NO;
        tabHovered = -1;
        tabDrop = -1;
    }
    [super setHidden:flag];
}
- (BOOL)cancelTabDrag {
    BOOL canceled = NO;
    for (LETabButton *button in tabButtons)
        if ([button cancelActiveDrag]) canceled = YES;
    return canceled;
}
- (NSView *)hitTest:(NSPoint)point {
    NSView *hit = [super hitTest:point];
    return owner && self == owner->strip ? LMHeaderStripHit(self,hit) : hit;
}
- (BOOL)isFlipped { return YES; }
- (void)dealloc {
    [buttons release];
    [order release];
    [tabButtons release];
    [tabCloseButtons release];
    [info release];
    [super dealloc];
}
- (void)resizeSubviewsWithOldSize:(NSSize)size {
    [super resizeSubviewsWithOldSize:size];
    if (owner && self == owner->surface && !NSEqualSizes(size, [self bounds].size)) {
        owner->inResize = YES;
        [owner layout];
        owner->inResize = NO;
    }
}
- (void)acknowledge:(NSString *)key {
    LEBarButton *b = [buttons objectForKey:key];
    if ([b isKindOfClass:[LEBarButton class]] && ![b isHiddenOrHasHiddenAncestor] && [b isEnabled])
        [b acknowledge];
}
- (LEBarButton *)add:(NSString *)key label:(NSString *)label x:(CGFloat)x y:(CGFloat)y
               width:(CGFloat)width on:(BOOL)on {
    LEBarButton *button = [buttons objectForKey:key];
    if (!button) {
        button = [[[LEBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [self addSubview:button];
        [buttons setObject:button forKey:key];
        [button setTarget:self];
        [button setAction:@selector(invoke:)];
    }
    button->icon = LEIconNone;
    button->modeSegment = NO;
    button->segmentPeer = nil;
    button->trailingChevron = NO;
    button->compactIcon = NO;
    [button setPrimary:NO];
    [button setHidden:NO];
    NSRect logical = NSMakeRect(x, y, width, LMSizeTarget);
    [button setFrame:LMLogicalRect([self bounds], logical, [self isRTL])];
    [button configure:key label:label selected:on palette:owner->palette];
    [order addObject:button];
    return button;
}
- (void)chooseTab:(id)sender {
    LETab *item = [sender representedObject];
    if (!LMWindowHasActiveSheet(owner->window) && [owner->tabs containsObject:item]) [owner activate:item];
}
- (void)tabButtonPressed:(LETabButton *)sender {
    if (LMWindowHasActiveSheet(owner->window) || owner->comparison) return;
    if (sender->tabItem && [owner->tabs containsObject:sender->tabItem])
        [owner activate:sender->tabItem];
}
- (void)tabClosePressed:(LMBarButton *)sender {
    if (LMWindowHasActiveSheet(owner->window) || owner->comparison) return;
    NSInteger idx = [sender tag];
    if (idx >= 0 && (NSUInteger)idx < [owner->tabs count])
        [owner requestClose:List([owner->tabs objectAtIndex:(NSUInteger)idx])];
}
- (void)newTabPressed:(id)sender {
    (void)sender;
    if (!LMWindowHasActiveSheet(owner->window) && !owner->comparison)
        [owner command:@"New Tab"];
}
- (void)openAllTabsMenu:(id)sender {
    (void)sender;
    if (LMWindowHasActiveSheet(owner->window) || owner->comparison) return;
    NSMenu *menu = [owner options:@"All Tabs"];
    NSMenuItem *newEntry = [menu addItemWithTitle:@"New Tab" action:@selector(newTabPressed:) keyEquivalent:@""];
    [newEntry setTarget:self];
    if ([owner->tabs count] > 0) {
        [menu addItem:[NSMenuItem separatorItem]];
        for (LETab *item in owner->tabs) {
            NSString *title = [owner titleForTab:item];
            if (item->doc->dirty) title = [@"• " stringByAppendingString:title];
            NSMenuItem *entry = [menu addItemWithTitle:title action:@selector(chooseTab:) keyEquivalent:@""];
            [entry setTarget:self];
            [entry setRepresentedObject:item];
            [entry setState:item == owner->tab ? NSOnState : NSOffState];
        }
    }
    [allTabsBtn showMenu:menu];
}
- (void)invoke:(LMBarButton *)button {
    if (LMWindowHasActiveSheet(owner->window)) return;
    NSString *key = [button command];
    if ([key hasPrefix:@"All Tabs"]) {
        [self openAllTabsMenu:button];
    } else if ([List(@"Markdown",@"Find Options",@"Zoom",@"Encoding",@"Line Endings",@"Language",@"Document") containsObject:key]) {
        [button showMenu:[owner options:key]];
    } else if ([key isEqual:@"Retry"]) {
        if (owner->root->recoveryError) [owner checkpoint];
        else if (owner->historyError) [owner showHistory];
        else [owner command:@"Save"];
    }
    else [owner command:key];
}
- (CGFloat)pinnedStripTrailingWidthForCount:(NSUInteger)count {
    CGFloat width = LMSpace3 + LMSizeTarget + LMSpace1;
    if (count > 1) {
        CGFloat allW = allTabsBtn ? [allTabsBtn preferredWidthForScale:1.0] : (CGFloat)LMSizeTarget;
        width += MAX((CGFloat)LMSizeTarget, allW) + LMSpace1;
    }
    return width;
}
- (void)syncTabFadeSurface {
    if (!tabScroll || !owner) return;
    BOOL integrated = (LMHeaderClass() && NSMinY([self frame]) < LMSizeHeader);
    LMPalette p = owner->palette;
    if (!integrated) {
        [tabScroll setFadeSurfaceColor:LMRawColor(p.headerBg)];
    } else {
        BOOL keyWin = [owner->window isKeyWindow];
        unsigned hdr = LMMixHex(p.headerBg, p.accent, keyWin ? LMOpacityHeaderTint : 0.0);
        [tabScroll setFadeSurfaceColor:LMRawColor(hdr)];
    }
}
- (LMTabScrollView *)tabStripScrollViewForButton:(LMTabItemButton *)button {
    (void)button;
    return tabScroll;
}
- (CGFloat)tabStripStrideForButton:(LMTabItemButton *)button {
    (void)button;
    return tabStride;
}
- (NSUInteger)tabStripCountForButton:(LMTabItemButton *)button {
    (void)button;
    return [owner->tabs count];
}
- (BOOL)tabStripCanInteractWithButton:(LMTabItemButton *)button {
    (void)button;
    return owner && !LMWindowHasActiveSheet(owner->window) && !owner->comparison;
}
- (BOOL)tabStripCanReorderButton:(LMTabItemButton *)button {
    (void)button;
    return [owner->tabs count] > 1;
}
- (BOOL)tabStripCanDetachButton:(LMTabItemButton *)button {
    (void)button;
    return [owner->tabs count] > 1;
}
- (void)tabStripDetachButton:(LMTabItemButton *)button {
    LETabButton *tb = (LETabButton *)button;
    if (tb->tabItem && [owner->tabs containsObject:tb->tabItem] && [owner->tabs count] > 1)
        [owner openWindowFor:tb->tabItem beside:NO];
}
- (void)tabStripMoveButton:(LMTabItemButton *)button toIndex:(NSUInteger)index {
    LETabButton *tb = (LETabButton *)button;
    if (tb->tabItem && [owner->tabs containsObject:tb->tabItem])
        [owner moveTab:tb->tabItem to:index];
}
- (void)tabStripPreviewDropIndex:(NSInteger)slot forButton:(LMTabItemButton *)button {
    (void)button;
    NSInteger count = (NSInteger)[owner->tabs count];
    NSInteger next = (slot >= 0 && slot < count) ? slot : -1;
    if (tabDrop == next) return;
    tabDrop = next;
    [self arrange];
}
- (void)tabStripButton:(LMTabItemButton *)button hovered:(BOOL)hovered {
    NSUInteger idx = [tabButtons indexOfObjectIdenticalTo:button];
    NSInteger next = (hovered && idx != NSNotFound)
        ? (NSInteger)idx
        : ((idx != NSNotFound && tabHovered == (NSInteger)idx) ? -1 : tabHovered);
    if (tabHovered == next) return;
    tabHovered = next;
    if (tabDoc && owner) {
        NSUInteger activeIdx = [owner->tabs indexOfObjectIdenticalTo:owner->tab];
        [tabDoc setDividerSlots:[owner->tabs count]
                         stride:tabStride
                            gap:LMSpace1
                    activeIndex:(activeIdx == NSNotFound ? -1 : (NSInteger)activeIdx)
                   hoveredIndex:tabHovered
                      dropIndex:tabDrop
                            rtl:[self isRTL]
                        palette:owner->palette];
    }
}
- (void)ensureTabStripViews {
    if (tabScroll) return;
    tabButtons = [NSMutableArray new];
    tabCloseButtons = [NSMutableArray new];
    tabScroll = [[[LMTabScrollView alloc] initWithFrame:NSZeroRect] autorelease];
    tabDoc = (LMTabDocumentView *)[tabScroll documentView];
    [self addSubview:tabScroll];
    mark = [[[LMPillMark alloc] initWithFrame:NSZeroRect] autorelease];
    [tabDoc addSubview:mark positioned:NSWindowBelow relativeTo:nil];
    tabAddBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [tabAddBtn setIcon:LMIconPlus];
    [tabAddBtn setTonal:YES];
    [tabAddBtn setTarget:self];
    [tabAddBtn setAction:@selector(newTabPressed:)];
    [self addSubview:tabAddBtn];
    allTabsBtn = [[[LMTabOverflowButton alloc] initWithFrame:NSZeroRect] autorelease];
    [allTabsBtn setTarget:self];
    [allTabsBtn setAction:@selector(openAllTabsMenu:)];
    [self addSubview:allTabsBtn];
}
- (void)tabs:(CGFloat)w {
    [self ensureTabStripViews];
    LEEditor *c = owner;
    BOOL rtl = [self isRTL];
    NSRect bounds = [self bounds];
    CGFloat h = NSHeight(bounds);
    NSUInteger n = [c->tabs count];
    NSUInteger index = [c->tabs indexOfObjectIdenticalTo:c->tab];
    if (!n || w <= 0 || h <= 0) return;

    BOOL addedTab = NO;
    while ([tabButtons count] < n) {
        LETabButton *tb = [[[LETabButton alloc] initWithFrame:NSZeroRect] autorelease];
        tb->stripPanel = self;
        [tb setDragDelegate:self];
        [tb setTarget:self];
        [tb setAction:@selector(tabButtonPressed:)];
        [tabDoc addSubview:tb];
        [tabButtons addObject:tb];

        LMTabCloseButton *cb = [[[LMTabCloseButton alloc] initWithFrame:NSZeroRect] autorelease];
        [cb setTarget:self];
        [cb setAction:@selector(tabClosePressed:)];
        [tb setCloseControl:cb];
        [tabDoc addSubview:cb];
        [tabCloseButtons addObject:cb];
        addedTab = YES;
    }
    while ([tabButtons count] > n) {
        [[tabButtons lastObject] removeFromSuperview];
        [tabButtons removeLastObject];
        [[tabCloseButtons lastObject] removeFromSuperview];
        [tabCloseButtons removeLastObject];
    }
    if (addedTab) {
        [mark retain];
        [mark removeFromSuperview];
        [tabDoc addSubview:mark positioned:NSWindowBelow relativeTo:nil];
        [mark release];
    }

    BOOL standaloneRow = !LMHeaderClass() || NSMinY([self frame]) >= LMSizeHeader;
    CGFloat leadPad = standaloneRow ? LMSpace2 : LMSpace1;
    CGFloat trailPad = standaloneRow ? LMSpace2 : LMSpace1;
    CGFloat side = LMSizeTarget;
    CGFloat buttonY = floor((h - side) * 0.5);
    BOOL showAll = (n > 1);
    CGFloat allReserve = 0.0;
    if (showAll) {
        [allTabsBtn configureTabCount:n overflowing:NO active:NO palette:c->palette textScale:1.0];
        allReserve = side + LMSpace1;
    }

    CGFloat avail = MAX(0.0, w - leadPad - trailPad - LMSpace3 - side - allReserve);
    LMTabStripMetrics m = LMTabStripMeasure(avail, n, 1.0);
    if (showAll && m.overflows) {
        [allTabsBtn configureTabCount:n overflowing:YES active:NO palette:c->palette textScale:1.0];
        allReserve = [allTabsBtn preferredWidthForScale:1.0] + LMSpace1;
        avail = MAX(0.0, w - leadPad - trailPad - LMSpace3 - side - allReserve);
        m = LMTabStripMeasure(avail, n, 1.0);
    }
    tabStride = m.stride;

    [tabScroll setRTL:rtl];
    [self syncTabFadeSurface];
    [tabScroll setFrame:LMLogicalRect(bounds, NSMakeRect(leadPad, 0.0, m.viewportWidth, h), rtl)];
    CGFloat docW = MAX(m.viewportWidth, m.contentWidth);
    [tabDoc setFrameSize:NSMakeSize(docW, h)];
    NSRect docBounds = [tabDoc bounds];

    NSInteger activeSlot = (index == NSNotFound) ? -1 : (NSInteger)index;
    NSInteger targetSlot = (tabDrop >= 0 && (NSUInteger)tabDrop < n) ? tabDrop : activeSlot;
    [tabDoc setDividerSlots:n
                     stride:m.stride
                        gap:m.gap
                activeIndex:activeSlot
               hoveredIndex:tabHovered
                  dropIndex:tabDrop
                        rtl:rtl
                    palette:c->palette];

    NSRect activeRect = NSZeroRect;
    NSRect targetRect = NSZeroRect;
    for (NSUInteger i = 0; i < n; i++) {
        LETab *item = [c->tabs objectAtIndex:i];
        LETabButton *tb = [tabButtons objectAtIndex:i];
        LMTabCloseButton *cb = [tabCloseButtons objectAtIndex:i];
        if (tb->tabItem != item) {
            [tb->tabItem release];
            tb->tabItem = [item retain];
        }
        [tb setTag:(NSInteger)i];
        [cb setTag:(NSInteger)i];
        NSString *title = [c titleForTab:item];
        NSString *tip = F(@"%@, %lu of %lu%@", title, (unsigned long)i + 1, (unsigned long)n,
                          item->doc->dirty ? @", unsaved" : @"");
        CGFloat x = (CGFloat)i * m.stride;
        NSRect slotRect = LMLogicalRect(docBounds, NSMakeRect(x, buttonY, m.tabWidth, side), rtl);
        NSRect closeRect = LMLogicalRect(docBounds,
            NSMakeRect(x + MAX(0.0, m.tabWidth - side - 2.0), buttonY, side, side), rtl);
        [tb setHidden:NO];
        [tb setTabDirty:item->doc->dirty];
        [tb setReservesCloseSlot:YES];
        [tb setFrame:slotRect];
        [tb configure:tip label:title selected:(i == index) palette:c->palette];
        [tb setToolTip:tip];
        [cb setHidden:NO];
        [cb setTabActive:(i == index)];
        [cb setTextScale:1.0];
        [cb setFrame:closeRect];
        [cb configure:F(@"Close %@", title) label:@"" selected:NO palette:c->palette];
        [order addObject:tb];
        [order addObject:cb];
        if ((NSInteger)i == activeSlot) activeRect = slotRect;
        if ((NSInteger)i == targetSlot) targetRect = slotRect;
    }

    CGFloat afterScroll = leadPad + m.viewportWidth + LMSpace3;
    [tabAddBtn setHidden:NO];
    [tabAddBtn configure:@"New Tab" label:@"" selected:NO palette:c->palette];
    [tabAddBtn setToolTip:@"New Tab"];
    NSRect addRect = LMLogicalRect(bounds,
        NSMakeRect(MIN(MAX(0.0, w - trailPad - side), afterScroll), buttonY, side, side), rtl);
    [tabAddBtn setFrame:addRect];
    [order addObject:tabAddBtn];

    [allTabsBtn setHidden:!showAll];
    if (showAll) {
        CGFloat allW = m.overflows ? [allTabsBtn preferredWidthForScale:1.0] : side;
        CGFloat allX = MIN(MAX(0.0, w - trailPad - allW), afterScroll + side + LMSpace1);
        [allTabsBtn setFrame:LMLogicalRect(bounds, NSMakeRect(allX, buttonY, allW, side), rtl)];
        [order addObject:allTabsBtn];
    }

    BOOL sameWidth = (lastWidth > 0 && fabs(lastWidth - w) < 0.5);
    [mark setFrame:docBounds];
    if (!NSIsEmptyRect(targetRect)) {
        [mark setHidden:NO];
        BOOL shouldAnimate = markPresented && !c->inResize && !c->suppressMotion &&
            [c->window isVisible] && sameWidth &&
            ((NSUInteger)targetSlot != activeIndex || !NSEqualRects(targetRect, active));
        [(LMPillMark *)mark selectRect:targetRect palette:c->palette animated:shouldAnimate];
        active = targetRect;
        activeIndex = (NSUInteger)targetSlot;
        markPresented = YES;
    } else {
        [mark setHidden:YES];
    }

    [tabScroll clampScrollOffset];
    BOOL shouldReveal = (c->tab != lastActiveTab) || (n != lastTabCount) || !sameWidth || (tabDrop >= 0);
    if (shouldReveal) {
        NSRect revealRect = (tabDrop >= 0 && !NSIsEmptyRect(targetRect)) ? targetRect : activeRect;
        if (!NSIsEmptyRect(revealRect)) {
            BOOL animReveal = markPresented && !c->inResize && !c->suppressMotion &&
                [c->window isVisible] && sameWidth && ((c->tab != lastActiveTab) || (n != lastTabCount));
            [tabScroll revealRect:revealRect animated:animReveal];
        }
    }
    lastActiveTab = c->tab;
    lastTabCount = n;
    lastWidth = w;
}
- (void)formatting:(CGFloat)w {
    if (w < 760) {
        LEBarButton *fmt = [self add:@"Markdown" label:@"Format" x:8 y:6 width:88 on:NO];
        fmt->trailingChevron = YES;
    } else {
        CGFloat x = 8;
        for (NSString *key in LEMarkdownCommands()) {
            if ([key isEqual:@"Nested List"]) continue;
            BOOL bold = [key isEqual:@"Bold"], italic = [key isEqual:@"Italic"];
            BOOL bullet = [key isEqual:@"Bulleted List"], numbered = [key isEqual:@"Numbered List"];
            if (bullet || [key isEqual:@"Link"]) x += LMSpace3;
            NSString *label = bullet ? @"•  List" : numbered ? @"1.  List" : key;
            CGFloat width = [key isEqual:@"Heading"] ? 88 : 68;
            LEBarButton *b = [self add:key label:label x:x y:6 width:width on:NO];
            [b setFont:LMFont(LMTypeActionSize, NO)];
            if (bold) [b setFont:LMFont(LMTypeActionSize, YES)];
            if (italic) [b setFont:LMItalicFont(LMTypeActionSize, NO)];
            x += width;
        }
    }
    BOOL source = owner->tab->sourceView;
    LEBarButton *a = [self add:@"Formatted" label:@"Formatted" x:w-198 y:6 width:108 on:!source];
    LEBarButton *b = [self add:@"Source" label:@"Source" x:w-90 y:6 width:82 on:source];
    a->modeSegment = b->modeSegment = YES;
    a->segmentPeer = b;
    b->segmentPeer = a;
    segmentTrack = NSUnionRect([a frame], [b frame]);
    segmentTarget = NSInsetRect([source ? b : a frame], LMStrokeFocus, LMStrokeFocus);
}
- (void)search:(CGFloat)w {
    LEEditor *c = owner;
    BOOL rtl = [self isRTL];
    NSRect bounds = [self bounds];
    BOOL showJumping = c->showFind ? c->jumping : c->lastJumping;
    BOOL showReplacing = c->showFind ? c->replacing : c->lastReplacing;
    [c->query setHidden:showJumping];
    [c->jump setHidden:!showJumping];
    [c->replacement setHidden:!showReplacing || showJumping];
    if (showJumping) {
        NSRect jumpRect = LMLogicalRect(bounds, NSMakeRect(104, 6, MIN(144, w-220), LMSizeTarget), rtl);
        [c->jump setFrame:jumpRect];
        [order addObject:c->jump];
        info = [@"Go to line" copy];
        caption = LMLogicalRect(bounds, NSMakeRect(12, 6, 90, LMSizeTarget), rtl);
        LEBarButton *goBtn = [self add:@"Go" label:@"Go" x:104 + MIN(144, w-220) + 8 y:6 width:52 on:NO];
        [goBtn setPrimary:YES];
    } else {
        CGFloat width = MIN(420,w-184);
        CGFloat fieldEnd = width+12;
        [c->query setFrame:LMLogicalRect(bounds, NSMakeRect(8, 6, width, LMSizeTarget), rtl)];
        [order addObject:c->query];
        CGFloat x = width+12;
        LEBarButton *prev = [self add:@"Previous" label:@"" x:x y:6 width:32 on:NO];
        prev->icon = LEIconUp;
        [prev setToolTip:@"Previous match (Shift+Return)"];
        LEBarButton *next = [self add:@"Next" label:@"" x:x+32 y:6 width:32 on:NO];
        next->icon = LEIconDown;
        [next setToolTip:@"Next match (Return)"];
        [self add:@"Find Options" label:@"Aa" x:x+64 y:6 width:36 on:(c->flags != LEWrap)];
        BOOL wide = w >= 760;
        LEBarButton *repToggle = [self add:@"Toggle Replace" label:wide ? @"Replace" : @""
            x:x+100 y:6 width:wide ? 84 : 32 on:showReplacing];
        repToggle->icon = LEIconDisclosure;
        [repToggle setToolTip:showReplacing ? @"Hide Replace" : @"Show Replace (Ctrl+H)"];
        if (wide) x += 52;
        if (w >= x+216) {
            caption = LMLogicalRect(bounds, NSMakeRect(x+144, 6, w-x-190, LMSizeTarget), rtl);
            if (!c->showSearchProgress) info = [c->notice copy];
        }
        if (showReplacing) {
            CGFloat y = 6+LMSizeTouchTarget;
            [c->replacement setFrame:LMLogicalRect(bounds, NSMakeRect(8, y, width, LMSizeTarget), rtl)];
            [order addObject:c->replacement];
            [self add:@"Replace" label:@"Replace" x:fieldEnd y:y width:78 on:NO];
            [self add:@"Replace All" label:@"Replace All" x:fieldEnd+78 y:y width:94 on:NO];
        }
    }
    LEBarButton *hideBtn = [self add:@"Hide Find" label:@"" x:w-40 y:6 width:32 on:NO];
    hideBtn->icon = LEIconClose;
    [hideBtn setToolTip:@"Close Find (Escape)"];
    if (c->searchProgress) {
        BOOL showBar = c->showFind && !showJumping && c->showSearchProgress && !NSIsEmptyRect(caption);
        if (showBar) {
            CGFloat side = MIN(LMSizeLoading, NSWidth(caption));
            CGFloat barX = rtl ? (NSMaxX(caption) - side) : NSMinX(caption);
            [c->searchProgress setFrame:NSMakeRect(barX,
                round(NSMidY(caption) - side / 2.0), side, side)];
            [c->searchProgress setLabel:@"Searching"];
            [c->searchProgress setWorking:YES];
            [c->searchProgress setActive:YES];
        } else {
            [c->searchProgress setActive:NO];
        }
    }
}
- (void)details:(CGFloat)w {
    LEEditor *c = owner;
    LETab *t = c->tab;
    BOOL rtl = [self isRTL];
    NSRect bounds = [self bounds];
    CGFloat y = (LMSizeRow-LMSizeTarget)/2;
    if (c->root->recoveryError || c->historyError || t->doc->saveError) {
        NSString *problem = c->root->recoveryError ?: c->historyError ?: t->doc->saveError;
        // Trying again cannot help here. The same button leads to the choice.
        BOOL changed = [problem isEqual:LEChangedOnDisk], missing = [problem isEqual:LEMissingOnDisk];
        BOOL copy = !c->root->recoveryError && !t->doc->pendingBinding && !changed && !missing;
        LEBarButton *retryBtn = [self add:@"Retry" label:changed ? @"Choose…" : missing ? @"Save As…" : @"Retry"
            x:w-92 y:y width:84 on:NO];
        [retryBtn setPrimary:YES];
        if (copy) [self add:@"Save a Copy…" label:w < LMLayoutDetailMin ? @"Copy…" : @"Save a Copy…"
            x:w-92-(w < LMLayoutDetailMin ? 72 : 120) y:y width:w < LMLayoutDetailMin ? 72 : 120 on:NO];
        info = [problem copy];
        [self setToolTip:problem];
        caption = LMLogicalRect(bounds,
            NSMakeRect(12, y, w-112-(copy ? (w < LMLayoutDetailMin ? 72 : 120) : 0), LMSizeTarget), rtl);
        return;
    }
    if ([self toolTip]) [self setToolTip:nil];
    NSUInteger line = [t->doc->buffer lineAt:t->selection.location];
    NSString *position = F(@"Ln %lu, Col %lu",(unsigned long)line+1,
        (unsigned long)(t->selection.location-[t->doc->buffer startOfLine:line])+1);
    BOOL compact = w < 650;
    // How the text is stored is shown when it is out of the ordinary. The View menu always has it.
    BOOL ordinary = [t->doc->buffer.encoding isEqual:@"UTF-8"] && [t->doc->buffer.eol isEqual:@"LF"];
    CGFloat stored = ordinary ? 0 : 92+54;
    CGFloat x = w-LMSpace2-56-68-(compact ? 36 : stored+108);
    BOOL searchInFlight = c->showFind && !c->jumping && (c->searchPending || c->busy);
    if (w < LMLayoutDetailMin && c->showFind && (c->notice || c->showSearchProgress)) {
        caption = LMLogicalRect(bounds, NSMakeRect(12, y, x-16, LMSizeTarget), rtl);
        info = [(c->notice ?: @"Searching…") copy];
    } else {
        [self add:@"Go to Line…" label:position x:4 y:y width:124 on:c->showFind && c->jumping];
        if (x > 170) {
            caption = LMLogicalRect(bounds, NSMakeRect(140, y, x-148, LMSizeTarget), rtl);
            if (!c->showFind || w < 648) {
                if (c->notice) info = [c->notice copy];
                else if (searchInFlight && c->showSearchProgress) info = [@"Searching…" copy];
            }
            if (!info && t->selection.length)
                info = [F(@"%lu selected",(unsigned long)t->selection.length) copy];
            if (!info && c->detached) {
                NSUInteger viewLine = [t->doc->buffer lineAt:t->base] + 1;
                info = [F(@"Viewing Ln %lu · %@ characters",
                    (unsigned long)viewLine, LMFormatInteger([t->doc->buffer length])) copy];
            }
            if (!info) {
                NSUInteger length = [t->doc->buffer length];
                info = [F(@"%@ character%@",LMFormatInteger(length),length == 1 ? @"" : @"s") copy];
            }
        }
    }
    [self add:@"Find…" label:@"Find" x:x y:y width:56 on:c->showFind && !c->jumping];
    x += 56;
    [self add:@"Zoom" label:LMZoomLabel(t->zoom/100) x:x y:y width:68 on:NO];
    x += 68;
    if (compact) {
        LEBarButton *docBtn = [self add:@"Document" label:@"" x:x y:y width:36 on:NO];
        docBtn->icon = LEIconEllipsis;
        [docBtn setToolTip:@"Document options"];
    } else {
        if (!ordinary) {
            [self add:@"Encoding" label:t->doc->buffer.encoding x:x y:y width:92 on:NO];
            [self add:@"Line Endings" label:t->doc->buffer.eol x:x+92 y:y width:54 on:NO];
        }
        [self add:@"Language" label:(c->mode ?: @"Plain Text") x:x+stored y:y width:108 on:NO];
    }
}
- (void)arrange {
    if (!owner->tab || [self isHidden]) return;
    if (!buttons) { buttons = [NSMutableDictionary new]; order = [NSMutableArray new]; }
    [order removeAllObjects];
    [info release]; info = nil;
    caption = NSZeroRect;
    segmentTrack = segmentTarget = NSZeroRect;
    CGFloat w = NSWidth([self bounds]);
    if (self == owner->strip) [self tabs:w];
    if (self == owner->toolbar) [self formatting:w];
    if (self == owner->find) [self search:w];
    if (self == owner->status) [self details:w];
    for (LMBarButton *button in [buttons allValues])
        if (![order containsObject:button]) [button setHidden:YES];
    [self setNeedsDisplay:YES];
}
- (void)numbers {
    LEEditor *c = owner;
    LETab *t = c->tab;
    LEText *v = c->text;
    BOOL rtl = [self isRTL];
    NSPoint o = [v textContainerOrigin];
    NSRect visible = [v visibleRect];
    NSLayoutManager *lm = [v layoutManager];
    NSUInteger len = [[v string] length];
    NSUInteger first = len ? [lm glyphIndexForPoint:NSMakePoint(0, MAX(0, NSMinY(visible) - o.y))
                                    inTextContainer:[v textContainer]]
                           : 0;
    first = first < [lm numberOfGlyphs] ? [lm characterIndexForGlyphAtIndex:first] : len;
    NSUInteger line = [t->doc->buffer lineAt:t->base + MIN(first, len)],
               current = [t->doc->buffer lineAt:t->selection.location];
    for (; line < [t->doc->buffer lineCount]; line++) {
        NSUInteger start = [t->doc->buffer startOfLine:line];
        if (start < t->base) continue;
        NSUInteger i = start - t->base;
        if (i > len) break;
        NSRect r = [v lineRectAt:i];
        r.origin.y -= NSMinY(visible);
        if (r.origin.y > NSHeight([self bounds])) break;
        r.size.width = MAX(0, NSWidth([self bounds]) - 10);
        r.origin.x = rtl ? 10 : 0;
        Label(F(@"%lu", (unsigned long)line + 1), r, MIN(16, MAX(8, [[v font] pointSize] * .82)),
              line == current, line == current ? c->palette.accentText : c->palette.muted, rtl ? 0 : 2);
    }
}
- (void)drawModeSegments:(LMPalette)p {
    if (NSIsEmptyRect(segmentTrack) || NSIsEmptyRect(segmentTarget)) return;
    NSRect trackBox = NSInsetRect(segmentTrack, 0, 1);
    [LMRawColor(p.segmentedBg) setFill];
    [[NSBezierPath bezierPathWithRoundedRect:trackBox xRadius:LMRadiusControl yRadius:LMRadiusControl] fill];
    NSRect pill = LMSegmentMarkRect(&segmentMark, self, segmentTrack, segmentTarget);
    if (NSIsEmptyRect(pill)) return;
    CGFloat targetW = MAX(1.0, NSWidth(segmentTarget));
    CGFloat stretch = MAX(0.0, (NSWidth(pill) - targetW) / targetW);
    CGFloat radius = LMInterpolateRadius(LMRadiusSelection, LMRadiusControlSelected, MIN(1.0, stretch * 2.5));
    NSBezierPath *pillPath = [NSBezierPath bezierPathWithRoundedRect:pill xRadius:radius yRadius:radius];
    [LMRawColor(p.segmentedSelectedBg) setFill];
    [pillPath fill];
    [LMRawColor(p.accentBorder) setStroke];
    [pillPath setLineWidth:LMStrokeRule];
    [pillPath stroke];
    CGFloat cueW = MIN(LMSpace6, MAX(0.0, NSWidth(pill) - LMSpace2));
    if (cueW > 2.0) {
        [LMRawColor(p.accentText) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:
            NSMakeRect(floor(NSMidX(pill) - cueW / 2.0), NSMaxY(pill) - LMStrokeFocus, cueW, LMStrokeFocus)
            xRadius:1.0 yRadius:1.0] fill];
    }
}
- (void)drawRect:(NSRect)dirty {
    if (!owner || !owner->tab) return;
    LMPalette p = owner->palette;
    if (self == owner->gutter) {
        Fill([self bounds],p.controlBg,0);
        [self numbers];
        return;
    }
    BOOL integratedStrip = (self == owner->strip && NSMinY([self frame]) < LMSizeHeader && LMHeaderClass());
    if (!integratedStrip) {
        Fill([self bounds],p.headerBg,0);
    }
    if (self == owner->surface) return;
    if (self == owner->strip) {
        if (integratedStrip) return;
    }
    if (self == owner->toolbar) [self drawModeSegments:p];
    CGFloat ruleY = self == owner->status ? 0 : NSHeight([self bounds]) - 1;
    if ((self == owner->toolbar || self == owner->find) && [self superview]) {
        CGFloat clipBottom = NSMaxY([[self superview] bounds]);
        if (clipBottom > 0) ruleY = MIN(ruleY, clipBottom - 1);
    }
    Fill(NSMakeRect(0, ruleY, NSWidth([self bounds]), 1), p.border, 0);
    if (info) Label(info,caption,LMTypeActionSize,NO,p.mutedStrong,[self isRTL] ? 2 : 0);
}
@end
@interface NSEvent (LEGesture)
- (CGFloat)magnification;
@end
@interface LEDictationToken : NSObject {
  @public
    LETab *tab;
    LEDocument *doc;
    NSRange initialRange;
    NSString *originalReplaced;
    NSString *appliedText;
    NSUInteger expectedRevision;
    BOOL touched;
    BOOL finalized;
}
@end
@implementation LEDictationToken
- (void)dealloc {
    [tab release];
    [doc release];
    [originalReplaced release];
    [appliedText release];
    [super dealloc];
}
@end
@interface NSTextView (LumenNetwork)
- (NSTextContainer *)buildUpTextNetwork:(NSSize)size;
@end
@implementation LEText
- (int)lumenTextInputHints {
    // Plain Text can be a source file of an unrecognized language.
    NSString *path = owner && owner->tab ? owner->tab->doc->path : nil;
    BOOL prose = owner && ([owner->mode isEqual:@"Markdown"] ||
        ([owner->mode isEqual:@"Plain Text"] && (!path ||
            [List(@"txt", @"text") containsObject:[[path pathExtension] lowercaseString]])));
    return LMInputMultiline | (prose ? LMInputAutoCapitalization : LMInputNoHints);
}
- (NSTextContainer *)buildUpTextNetwork:(NSSize)size {
    NSTextContainer *container = [super buildUpTextNetwork:size];
    [container replaceLayoutManager:[[LETableLayout new] autorelease]];
    return container;
}
- (NSString *)accessibilityLabel {
    return owner && owner->tab ? [owner titleForTab:owner->tab] : @"Document";
}
- (NSString *)accessibilityHelp {
    if (!owner || !owner->tab) return nil;
    return owner->root->recoveryError ?: owner->historyError ?: owner->tab->doc->saveError ?: owner->notice;
}
- (BOOL)shouldDrawInsertionPoint {
    return (!owner || !owner->detached) && [super shouldDrawInsertionPoint];
}
// Layout is indexed by glyph. Ligatures such as "fi" make later glyph indexes
// smaller than character indexes, so always convert.
// GNUstep does not declare glyphIndexForCharacterAtIndex:.
- (NSRect)fragmentAt:(NSUInteger)character {
    NSLayoutManager *lm = [self layoutManager];
    NSRange glyphs = [lm glyphRangeForCharacterRange:NSMakeRange(character, 1) actualCharacterRange:NULL];
    return [lm lineFragmentRectForGlyphAtIndex:glyphs.location effectiveRange:NULL];
}
- (NSRect)lineRectAt:(NSUInteger)character {
    NSString *s = [self string];
    NSUInteger len = [s length];
    NSLayoutManager *lm = [self layoutManager];
    CGFloat top = [self textContainerOrigin].y;
    NSRect r = NSZeroRect;
    if (character >= len && (!len || [s characterAtIndex:len - 1] == '\n')) {
        // The empty line after a final newline owns no glyph.
        if (len) r = [self fragmentAt:len - 1];
        NSRect extra = [lm extraLineFragmentRect];
        if (extra.size.height > 0 && NSMinY(extra) >= NSMaxY(r) - 1)
            r = extra;
        else
            r = NSMakeRect(0, NSMaxY(r), 0, r.size.height ?: [[self font] pointSize] * 1.25);
    } else
        r = [self fragmentAt:MIN(character, len - 1)];
    r.origin.y += top;
    return r;
}
- (BOOL)selectionIsMatch {
    if (!owner || !owner->tab || !owner->matches || owner->detached) return NO;
    const NSRange *r = [owner->matches bytes];
    NSUInteger n = [owner->matches length] / sizeof *r;
    for (NSUInteger i = 0; i < n && r[i].location <= owner->tab->selection.location; i++)
        if (NSEqualRanges(r[i], owner->tab->selection)) return YES;
    return NO;
}
- (unsigned)matchFill:(NSRange)range {
    if (!owner->detached && NSEqualRanges(range, owner->tab->selection))
        return owner->palette.dark ? 0xffc338 : 0xffa600;
    return owner->palette.dark ? 0x4d4023 : 0xffebb0;
}
// AppKit paints the selection over the view background. Tint it when it is the
// current match. Nothing here touches the text storage, undo or dirty state.
- (NSDictionary *)selectedTextAttributes {
    NSDictionary *attributes = [super selectedTextAttributes];
    if (![self selectionIsMatch]) return attributes;
    NSMutableDictionary *current = [[attributes mutableCopy] autorelease];
    [current setObject:LMRawColor([self matchFill:owner->tab->selection])
                forKey:NSBackgroundColorAttributeName];
    [current setObject:LMRawColor(0x241600) forKey:NSForegroundColorAttributeName];
    return current;
}
- (void)drawMatchesInRect:(NSRect)rect {
    if (!owner || !owner->tab || !owner->matches) return;
    LETab *t = owner->tab;
    NSLayoutManager *lm = [self layoutManager];
    NSPoint o = [self textContainerOrigin];
    NSRange shown = [lm glyphRangeForBoundingRect:NSOffsetRect(rect, -o.x, -o.y)
                                  inTextContainer:[self textContainer]];
    shown = [lm characterRangeForGlyphRange:shown actualGlyphRange:NULL];
    shown = NSIntersectionRange(shown, NSMakeRange(0, [[self string] length]));
    shown = [owner documentRange:shown];
    const NSRange *r = [owner->matches bytes];
    NSUInteger n = [owner->matches length] / sizeof *r;
    for (NSUInteger i = 0; i < n && r[i].location < NSMaxRange(shown); i++) {
        NSRange hit = NSIntersectionRange(r[i], shown);
        if (!hit.length) continue;
        hit.location -= t->base;
        if (owner->markdown) hit = [owner->markdown displayRange:hit];
        if (!hit.length) continue;
        NSUInteger count = 0;
        NSRectArray rects = [lm rectArrayForCharacterRange:hit
                              withinSelectedCharacterRange:NSMakeRange(NSNotFound, 0)
                                           inTextContainer:[self textContainer]
                                                 rectCount:&count];
        for (NSUInteger j = 0; j < count; j++)
            Fill(NSOffsetRect(rects[j], o.x, o.y), [self matchFill:r[i]], 2);
    }
}
- (void)drawCurrentLineInRect:(NSRect)rect {
    if (!owner || !owner->tab || owner->detached || owner->markdown || [self selectedRange].length ||
        [Preferences boolForKey:@"NoLineHighlight"])
        return;
    NSRect fragment = [self lineRectAt:[self selectedRange].location];
    fragment.origin.x = 0;
    fragment.size.width = NSWidth([self bounds]);
    LMPalette p = owner->palette;
    Fill(NSIntersectionRect(rect, fragment), LMMixHex(p.controlBg, p.accentFill, p.dark ? .12 : .045), 0);
}
- (void)drawViewBackgroundInRect:(NSRect)rect {
    [super drawViewBackgroundInRect:rect];
    NSPoint o = [self textContainerOrigin];
    [(LETableLayout *)[self layoutManager] drawBlocksInRect:NSOffsetRect(NSIntersectionRect(rect, [self visibleRect]), -o.x, -o.y)
                                                  container:[self textContainer] atPoint:o];
    [self drawCurrentLineInRect:rect];
    [self drawMatchesInRect:rect];
}
// AppKit owns a bounded slice. A selection may extend beyond that slice.
- (BOOL)extendedSelection {
    LETab *t = owner->tab;
    return t && t->selection.length > [self selectedRange].length &&
           NSMaxRange(t->selection) > t->base + owner->pageLength;
}
- (void)selectAll:(id)sender {
    owner->tab->selection = NSMakeRange(0, [owner->tab->doc->buffer length]);
    [owner showSelection];
}
// GNUstep reserves copySelection for PRIMARY when the range changes.
- (BOOL)publishEditorSelection {
    if (owner->detached) [owner showSelection];
    NSString *value = [self extendedSelection]
        ? [owner->tab->doc->buffer substringWithRange:owner->tab->selection]
        : [[self string] substringWithRange:[self selectedRange]];
    return LMCopyPlainText(value,self,NSZeroRect);
}
- (void)copy:(id)sender { [self publishEditorSelection]; }
- (NSDictionary *)lumenConsoleSelection {
    if (!owner || owner->quitting || !owner->tab || owner->detached || owner->loading || [self hasMarkedText]) return nil;
    NSRange range = [self selectedRange];
    if (!range.length || range.length > 12000 || NSMaxRange(range) > [[self string] length]) return nil;
    return [NSDictionary dictionaryWithObjectsAndKeys:[[self string] substringWithRange:range], @"text",
        owner->tab->doc->identity ?: @"", @"document", owner->tab->doc->path ?: @"", @"path",
        NSStringFromRange(range), @"range",
        [NSNumber numberWithUnsignedInteger:owner->tab->doc->editRevision], @"edit", nil];
}
// A tab change can reuse the very same NSTextView and page-relative range.
- (id)lumenInsertionIdentity {
    LETab *tab = owner->tab;
    if (!tab || owner->detached || owner->loading) return nil;
    return List(tab, tab->doc, [NSNumber numberWithUnsignedInteger:tab->doc->editRevision],
                [NSValue valueWithRange:tab->selection], [NSNumber numberWithUnsignedInteger:tab->base]);
}
- (id)lumenBeginDictationSession {
    if (!owner || !owner->tab || owner->loading || owner->quitting || LMWindowHasActiveSheet(owner->window))
        return nil;
    if (owner->detached) [owner showSelection];
    LETab *t = owner->tab;
    NSUInteger bufLen = [t->doc->buffer length];
    if (NSMaxRange(t->selection) > bufLen) return nil;
    LEDictationToken *tok = [[LEDictationToken new] autorelease];
    tok->tab = [t retain];
    tok->doc = [t->doc retain];
    tok->initialRange = t->selection;
    tok->originalReplaced = [[t->doc->buffer substringWithRange:t->selection] copy];
    tok->appliedText = [@"" copy];
    tok->expectedRevision = t->doc->editRevision;
    return tok;
}
- (void)lumenFinalizeDictationSession:(id)tokenObj {
    if (![tokenObj isKindOfClass:[LEDictationToken class]]) return;
    LEDictationToken *tok = (LEDictationToken *)tokenObj;
    if (tok->finalized) return;
    tok->finalized = YES;
    if (!tok->touched || !tok->doc) return;
    if (![tok->appliedText isEqualToString:tok->originalReplaced] &&
        tok->doc->editRevision == tok->expectedRevision) {
        [[tok->doc->history prepareWithInvocationTarget:tok->doc]
            edit:NSMakeRange(tok->initialRange.location, [tok->appliedText length])
            with:tok->originalReplaced];
    }
}
- (BOOL)lumenUpdateDictationSession:(id)tokenObj
                               text:(NSString *)rawText
                                 op:(NSString *)op
                           finalize:(BOOL)done {
    if (![tokenObj isKindOfClass:[LEDictationToken class]]) return NO;
    LEDictationToken *tok = (LEDictationToken *)tokenObj;
    if (tok->finalized || !owner || owner->quitting || owner->loading ||
        owner->tab != tok->tab || tok->tab->doc != tok->doc ||
        tok->doc->editRevision != tok->expectedRevision ||
        LMWindowHasActiveSheet(owner->window)) {
        [self lumenFinalizeDictationSession:tok];
        return NO;
    }
    NSString *nextText = [[[rawText ?: @"" stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"]
        stringByReplacingOccurrencesOfString:@"\r" withString:@"\n"] retain];
    BOOL isCancel = [op isEqualToString:@"cancel"];
    if (isCancel && ![nextText length]) {
        [nextText release];
        nextText = [tok->originalReplaced retain];
    }
    LEBuffer *buf = tok->doc->buffer;
    BOOL changed = NO;
    if (!tok->touched) {
        if ([nextText length] > 0 && !(isCancel && [nextText isEqualToString:tok->originalReplaced])) {
            if (NSMaxRange(tok->initialRange) > [buf length] ||
                ![[buf substringWithRange:tok->initialRange] isEqualToString:tok->originalReplaced]) {
                [nextText release];
                return NO;
            }
            [tok->doc->history disableUndoRegistration];
            @try { [tok->tab edit:tok->initialRange with:nextText]; }
            @finally { [tok->doc->history enableUndoRegistration]; }
            tok->touched = YES;
            [tok->appliedText release];
            tok->appliedText = [nextText copy];
            tok->expectedRevision = tok->doc->editRevision;
            changed = YES;
        }
    } else if (![nextText isEqualToString:tok->appliedText]) {
        NSUInteger prevLen = [tok->appliedText length], nextLen = [nextText length];
        if (tok->initialRange.location + prevLen > [buf length] ||
            ![[buf substringWithRange:NSMakeRange(tok->initialRange.location, prevLen)] isEqualToString:tok->appliedText]) {
            [nextText release];
            [self lumenFinalizeDictationSession:tok];
            return NO;
        }
        NSUInteger common = 0, lim = MIN(prevLen, nextLen);
        while (common < lim && [tok->appliedText characterAtIndex:common] == [nextText characterAtIndex:common])
            common++;
        if (common > 0 && common < prevLen && ([tok->appliedText characterAtIndex:common] & 0xfc00) == 0xdc00)
            common--;
        NSRange editRange = NSMakeRange(tok->initialRange.location + common, prevLen - common);
        NSString *repl = [nextText substringFromIndex:common];
        [tok->doc->history disableUndoRegistration];
        @try { [tok->tab edit:editRange with:repl]; }
        @finally { [tok->doc->history enableUndoRegistration]; }
        [tok->appliedText release];
        tok->appliedText = [nextText copy];
        tok->expectedRevision = tok->doc->editRevision;
        changed = YES;
    }
    [nextText release];
    if (changed) {
        if (!tok->doc->path && !tok->tab->language && [owner offersFormatting]) {
            NSString *head = [buf substringWithRange:NSMakeRange(0, MIN((NSUInteger)512, [buf length]))];
            if ([head length] && LELooksLikeMarkdown(head))
                tok->tab->language = [@"Markdown" copy];
        }
        if (isCancel && [tok->appliedText isEqualToString:tok->originalReplaced]) {
            tok->tab->selection = tok->initialRange;
        }
        [owner modified];
        if (owner->detached || tok->tab->selection.location >= tok->tab->base + owner->pageLength)
            [owner showSelection];
        else {
            [owner refresh];
            [self scrollRangeToVisible:[self selectedRange]];
        }
    }
    if (done) [self lumenFinalizeDictationSession:tok];
    return YES;
}
- (void)paste:(id)sender {
    if (owner->detached) [owner showSelection];
    LETab *t = owner->tab;
    if (!t->doc->path && !t->language && ![t->doc->buffer length] && [owner offersFormatting]) {
        NSString *s = [[NSPasteboard generalPasteboard] stringForType:NSStringPboardType];
        if ([s length] && LELooksLikeMarkdown(s)) {
            t->language = [@"Markdown" copy];
            [self insertText:s];
            [owner showSelection];
            return;
        }
    }
    [super paste:sender];
}
- (void)cut:(id)sender {
    if ([self isEditable] && [self publishEditorSelection]) [self insertText:@""];
}
- (BOOL)shouldChangeTextInRange:(NSRange)range replacementString:(NSString *)value {
    if (!owner || owner->loading || !value)
        return [super shouldChangeTextInRange:range replacementString:value];
    BOOL extended = [self extendedSelection] && NSEqualRanges(range, [self selectedRange]);
    if (extended || owner->markdown) {
        value = [[value stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"]
            stringByReplacingOccurrencesOfString:@"\r"
                                      withString:@"\n"];
        LETab *t = owner->tab;
        NSRange edit = t->selection;
        if (!extended && !NSEqualRanges(edit, NSMakeRange(0, [t->doc->buffer length]))) {
            edit = [owner->markdown editRange:range replacement:&value];
            if (edit.location == NSNotFound) return NO;
            edit.location += t->base;
            // Preserve the side of a hidden closing delimiter while typing
            // over a styled selection, until a space or a new line ends it.
            if (!range.length && range.location && !t->selection.length &&
                t->selection.location < edit.location && [value length] &&
                ![[NSCharacterSet whitespaceAndNewlineCharacterSet] characterIsMember:[value characterAtIndex:0]]) {
                NSRange previous = [owner documentRange:NSMakeRange(range.location-1, 1)];
                if (NSMaxRange(previous) == t->selection.location &&
                    [t->doc->buffer characterAtIndex:previous.location] != '\n')
                    edit = t->selection;
            }
        }
        [t edit:edit with:value];
        if (!extended) [owner autocorrectBefore:range.location inserted:value];
        [owner modified];
        if (extended || t->selection.location >= t->base + owner->pageLength)
            [owner showSelection];
        else {
            [owner refresh];
            [self scrollRangeToVisible:[self selectedRange]];
        }
        return NO;
    }
    return [super shouldChangeTextInRange:range replacementString:value];
}
// Opt in to the theme's in-window menu on Wayland. Keep the same AppKit
// command tree for systems that present the menu in a separate window.
- (NSMenu *)lumenTextMenuForEvent:(NSEvent *)event {
    if ([event type] == NSKeyDown) return [owner context];
    return [self menuForEvent:event];
}
- (NSMenu *)menuForEvent:(NSEvent *)event {
    if (owner->detached) {
        owner->detached = NO;
        owner->tab->selection = NSMakeRange(owner->tab->base, 0);
    }
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil], o = [self textContainerOrigin];
    NSUInteger i = [[self layoutManager] glyphIndexForPoint:NSMakePoint(p.x - o.x, p.y - o.y)
                                            inTextContainer:[self textContainer]];
    if (i < [[self layoutManager] numberOfGlyphs]) i = [[self layoutManager] characterIndexForGlyphAtIndex:i];
    if (!NSLocationInRange(i, [self selectedRange]))
        [self setSelectedRange:NSMakeRange(MIN(i, [[self string] length]), 0)];
    return [owner context];
}
- (BOOL)resignFirstResponder {
    BOOL ok = [super resignFirstResponder];
    if (ok) [owner focusLost];
    return ok;
}
- (CGFloat)lumenZoomScale { return owner && owner->tab ? owner->tab->zoom/100 : 0; }
- (void)lumenSetZoom:(CGFloat)scale at:(NSPoint)point phase:(NSInteger)phase {
    if (phase == LMZoomBegin) {
        pinching = YES;
        pinchZoom = owner->tab->zoom;
        pinchScroll = [self visibleRect].origin;
        pinchAnchor = [owner zoomAnchorAt:point];
    } else if (phase == LMZoomStep) {
        [owner zoom:LMZoomTextScale(scale)*100 at:point];
    } else if (pinching) {
        if (phase == LMZoomChange) [owner zoom:LMZoomTextScale(scale)*100 keeping:pinchAnchor];
        else if (phase == LMZoomCancel) {
            [owner zoom:pinchZoom keeping:pinchAnchor];
            [self scrollPoint:pinchScroll];
        }
        if (phase == LMZoomCancel || phase == LMZoomEnd) pinching = NO;
    }
}
// The character of the checkbox under the pointer, with some room around it.
- (NSUInteger)checkboxAtPoint:(NSPoint)p {
    if (!owner || !owner->markdown || ![self isEditable]) return NSNotFound;
    LETableLayout *lm = (LETableLayout *)[self layoutManager];
    NSPoint o = [self textContainerOrigin];
    p = NSMakePoint(p.x - o.x, p.y - o.y);
    NSUInteger glyph = [lm glyphIndexForPoint:p inTextContainer:[self textContainer]];
    if (glyph >= [lm numberOfGlyphs]) return NSNotFound;
    NSUInteger near = [lm characterIndexForGlyphAtIndex:glyph];
    for (NSUInteger i = near ? near - 1 : 0; i <= near + 1; i++) {
        NSRect box = [lm checkboxRectAt:i];
        if (NSPointInRect(p, NSInsetRect(box, -LMSpace1, -LMSpace1)) && !NSIsEmptyRect(box)) return i;
    }
    return NSNotFound;
}
- (BOOL)lumenTouchTextAt:(NSPoint)point { return [self checkboxAtPoint:point] == NSNotFound; }
- (void)mouseDown:(NSEvent *)event {
    NSUInteger box = [event modifierFlags] & (NSShiftKeyMask | NSControlKeyMask | NSCommandKeyMask | NSAlternateKeyMask)
        ? NSNotFound : [self checkboxAtPoint:[self convertPoint:[event locationInWindow] fromView:nil]];
    if (box != NSNotFound) {
        // Like any checkbox, it changes on release. The caret stays where it is.
        LETableLayout *lm = (LETableLayout *)[self layoutManager];
        BOOL inside = YES;
        do {
            lm->pressed = inside ? box : NSNotFound;
            [self setNeedsDisplay:YES];
            event = [[self window] nextEventMatchingMask:NSLeftMouseUpMask | NSLeftMouseDraggedMask];
            inside = [self checkboxAtPoint:[self convertPoint:[event locationInWindow] fromView:nil]] == box;
        } while ([event type] != NSLeftMouseUp);
        lm->pressed = NSNotFound;
        [self setNeedsDisplay:YES];
        NSUInteger start = [owner->markdown sourceRange:NSMakeRange(box, 1)].location;
        if (inside) [owner toggleCheckboxes:[NSArray arrayWithObject:[NSValue valueWithRange:NSMakeRange(start, 3)]]];
        return;
    }
    if (owner->detached) {
        owner->detached = NO;
        owner->tab->selection = NSMakeRange(owner->tab->base, 0);
    }
    [super mouseDown:event];
}
- (void)scrollWheel:(NSEvent *)event {
    if ([event deltaY] < 0 && NSMaxY([self visibleRect]) >= NSHeight([self bounds]) - 1 &&
            owner->tab->base + owner->pageLength < [owner->tab->doc->buffer length]) {
        [owner browse:owner->tab->base + owner->pageLength];
        return;
    }
    if ([event deltaY] > 0 && NSMinY([self visibleRect]) <= 0 && owner->tab->base) {
        [owner browse:owner->tab->base - 1];
        return;
    }
    if ([event respondsToSelector:@selector(lumenScrollSource)]) [owner->scroll scrollWheel:event];
    else if (![owner->overview isHidden]) {
        NSPoint p = [self visibleRect].origin;
        [self scrollPoint:NSMakePoint(MAX(0, p.x - [event deltaX] * 12),
                                      MAX(0, p.y - [event deltaY] * MAX(12, [[self font] pointSize])))];
    } else
        [super scrollWheel:event];
}
- (void)keyDown:(NSEvent *)event {
    if (owner->detached) [owner showSelection];
    NSString *key = [event charactersIgnoringModifiers];
    if ([key length]) {
        unichar ch = [key characterAtIndex:0];
        NSRange r = [self selectedRange];
        if (ch == 27 && owner->showFind) {
            [owner command:@"Hide Find"];
            return;
        }
        if (owner->markdown && !r.length && (ch == 127 || ch == 8) &&
            !([event modifierFlags] & (NSCommandKeyMask | NSControlKeyMask | NSAlternateKeyMask)) &&
            (r.location == 0 || [[self string] characterAtIndex:r.location - 1] == '\n')) {
            NSUInteger srcPos = [owner->markdown sourceRange:r].location;
            if (srcPos != NSNotFound && srcPos <= [owner->pageText length]) {
                NSUInteger lineStart = srcPos;
                while (lineStart > 0 && [owner->pageText characterAtIndex:lineStart - 1] != '\n')
                    lineStart--;
                if (srcPos > lineStart) {
                    BOOL headingPrefix = NO, onlyHeadingChars = YES;
                    for (NSUInteger i = lineStart; i < srcPos; i++) {
                        unichar c = [owner->pageText characterAtIndex:i];
                        if (c == '#') headingPrefix = YES;
                        else if (c != ' ' && c != '\t') { onlyHeadingChars = NO; break; }
                    }
                    if (headingPrefix && onlyHeadingChars) {
                        [owner->tab edit:NSMakeRange(owner->tab->base + lineStart, srcPos - lineStart) with:@""];
                        [owner modified];
                        [owner refresh];
                        [self scrollRangeToVisible:[self selectedRange]];
                        return;
                    }
                }
            }
        }
        if (!r.length && r.location == 0 && owner->tab->base &&
            (ch == NSUpArrowFunctionKey || ch == NSLeftArrowFunctionKey || ch == NSPageUpFunctionKey ||
             ch == 127 || ch == 8)) {
            [owner page:-1];
            if (ch == 127 || ch == 8) [super keyDown:event];
            return;
        }
        if (!r.length && NSMaxRange(r) == [[self string] length] &&
            owner->pageLength + owner->tab->base < [owner->tab->doc->buffer length] &&
            (ch == NSDownArrowFunctionKey || ch == NSRightArrowFunctionKey || ch == NSPageDownFunctionKey ||
             ch == NSDeleteFunctionKey)) {
            [owner page:1];
            if (ch == NSDeleteFunctionKey) [super keyDown:event];
            return;
        }
    }
    [super keyDown:event];
}
@end
