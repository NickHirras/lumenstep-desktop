// SPDX-License-Identifier: GPL-2.0-or-later
// The panel reserves its 36 points on each output. Menus use one temporary
// transparent input layer so an outside click dismisses the entire cascade.
@class PanelView;
@interface NativePanel : NSObject {
    NSMutableDictionary *bars;
    LayerWindow *popup;
    NSDictionary *model;
@public
    BOOL systemOpen;
}
- (void)open:(NSDictionary *)item on:(NSString *)name;
- (PanelView *)menuView;
- (void)close;
- (void)syncOutputs:(NSDictionary *)walls;
- (void)receive:(NSDictionary *)message;
@end

static void panelAction(NSDictionary *item, NSString *event) {
    if (![item objectForKey:@"id"] || number(item, @"disabled")) return;
    sendEvent([NSDictionary dictionaryWithObjectsAndKeys:@"panelAction", @"kind", event, @"event",
               [item objectForKey:@"id"], @"id", nil]);
}

// Draw the four-point logo even on fonts without dingbats, rotating 90 deg
// clockwise when the system menu opens and counterclockwise as it closes.
static void panelStar(CGFloat x, NSColor *ink, double progress) {
    NSBezierPath *star = [NSBezierPath bezierPath];
    [star moveToPoint:NSMakePoint(0, -8)];
    [star curveToPoint:NSMakePoint(8, 0) controlPoint1:NSMakePoint(1, -2)
         controlPoint2:NSMakePoint(2, -1)];
    [star curveToPoint:NSMakePoint(0, 8) controlPoint1:NSMakePoint(2, 1)
         controlPoint2:NSMakePoint(1, 2)];
    [star curveToPoint:NSMakePoint(-8, 0) controlPoint1:NSMakePoint(-1, 2)
         controlPoint2:NSMakePoint(-2, 1)];
    [star curveToPoint:NSMakePoint(0, -8) controlPoint1:NSMakePoint(-2, -1)
         controlPoint2:NSMakePoint(-1, -2)];
    [star closePath];
    NSAffineTransform *xf = [NSAffineTransform transform];
    [xf translateXBy:x yBy:18.0];
    if (fabs(progress) > 1e-4) {
        double bloom = 1.0 + 0.14 * sin(lmClamp01(progress) * M_PI);
        [xf rotateByRadians:progress * (M_PI * 0.5)];
        [xf scaleBy:(CGFloat)bloom];
    }
    [star transformUsingAffineTransform:xf];
    [ink setFill];
    [star fill];
}

static NSDictionary *panelOverflow(NSArray *items, int index) {
    if (index >= [items count]) return nil;
    NSMutableArray *rows = [NSMutableArray array];
    for (; index<[items count]; ++index) {
        NSDictionary *item = [items objectAtIndex:index];
        if ([item objectForKey:@"id"]) [rows addObject:item];
    }
    if (![rows count]) return nil;
    return [NSDictionary dictionaryWithObjectsAndKeys:@"overflow",@"id", @"…",@"title",
            rows,@"children", [[rows objectAtIndex:0] objectForKey:@"id"],@"first", nil];
}

@interface PanelHint : NSView {
    NSString *title;
}
@end
@implementation PanelHint
- (id)initWithText:(NSString *)text maxWidth:(CGFloat)width {
    CGFloat w = ceil([text sizeWithAttributes:shellFont(13,NO,[NSColor whiteColor])].width)+22;
    self = [super initWithFrame:NSMakeRect(0,0,MIN(w,MIN(width,450)),30)];
    title = [text copy];
    return self;
}
- (void)drawRect:(NSRect)dirty {
    NSRect box = NSInsetRect([self bounds], 0.5, 0.5);
    NSBezierPath *pill = [NSBezierPath bezierPathWithRoundedRect:box xRadius:8 yRadius:8];
    [[LMRawColor(0x132043) colorWithAlphaComponent:.97] setFill];
    [pill fill];
    [[[NSColor whiteColor] colorWithAlphaComponent:.20] setStroke];
    [pill setLineWidth:1.0];
    [pill stroke];
    shellText(title, NSInsetRect([self bounds],10,0), shellFont(13,NO,[NSColor whiteColor]));
}
- (void)dealloc { [title release]; [super dealloc]; }
@end

// The layer handles pointer dispatch itself. Expose the same targets and
// current frames to the AppKit accessibility bridge.
@interface PanelButton : NSView {
    NSString *label;
}
- (void)setLabel:(NSString *)value;
@end
@implementation PanelButton
- (void)setLabel:(NSString *)value {
    if ([label isEqual:value] || (!label && !value)) return;
    [label release];
    label = [value copy];
    [[NSNotificationCenter defaultCenter]
        postNotificationName:LMAccessibilityCollectionChangedNotification object:self];
}
- (NSString *)accessibilityLabel { return label; }
- (BOOL)accessibilityPerformPress {
    [[self superview] performSelector:@selector(activateButton:) withObject:self];
    return YES;
}
- (void)dealloc { [label release]; [super dealloc]; }
@end

@interface PanelStatus : NSView {
    NSString *text;
}
- (void)setText:(NSString *)value;
@end
@implementation PanelStatus
- (void)lumenAccessibilityStatus {}
- (void)setText:(NSString *)value {
    if ([text isEqual:value] || (!text && !value)) return;
    [text release];
    text = [value copy];
}
- (NSString *)accessibilityLabel { return text; }
- (void)dealloc { [text release]; [super dealloc]; }
@end

@interface PanelView : NSView {
    PanelStatus *status;
    PanelButton *bell, *star, *camera, *captureMic, *captureCam, *clipboardButton, *network, *battery, *clockButton, *workspaceButton;
    int lastGap;
    NativePanel *owner;
    NSDictionary *state;
    NSMutableArray *hits, *path, *offsets;
    NSString *selection, *pulsedKey, *lastCueText;
    NSMutableDictionary *icons;
    LayerWindow *tip;
    LMSpring starSpring, bellSwing, indicatorPulse, wsSlide;
    NSTimeInterval animRequested;
    BOOL popup, keyboardSelection, starReady, wsSlideReady;
}
- (id)initFor:(NativePanel *)panel menu:(NSDictionary *)item;
- (void)update:(NSDictionary *)model;
- (void)syncPopupState;
- (void)ringBell;
- (void)pulseIndicator:(NSString *)key;
- (void)dismiss;
@end

@implementation PanelView
- (id)initFor:(NativePanel *)panel menu:(NSDictionary *)item {
    self = [super initWithFrame:NSMakeRect(0, 0, 2, 36)];
    owner = panel;
    hits = [NSMutableArray new];
    path = [NSMutableArray new];
    offsets = [NSMutableArray new];
    icons = [NSMutableDictionary new];
    if (item) {
        popup = YES;
        [path addObject:item];
        [offsets addObject:[NSNumber numberWithInt:0]];
        panelAction(item, @"opened");
    }
    if (!popup) {
        star = [[[PanelButton alloc] initWithFrame:NSZeroRect] autorelease];
        [star setLabel:@"LumenStep system menu"];
        bell = [[[PanelButton alloc] initWithFrame:NSZeroRect] autorelease];
        [self addSubview:star];
        [self addSubview:bell];
        camera = [[[PanelButton alloc] initWithFrame:NSZeroRect] autorelease];
        captureMic = [[[PanelButton alloc] initWithFrame:NSZeroRect] autorelease];
        captureCam = [[[PanelButton alloc] initWithFrame:NSZeroRect] autorelease];
        clipboardButton = [[[PanelButton alloc] initWithFrame:NSZeroRect] autorelease];
        [self addSubview:camera];
        [self addSubview:captureMic];
        [self addSubview:captureCam];
        [self addSubview:clipboardButton];
        network = [[[PanelButton alloc] initWithFrame:NSZeroRect] autorelease];
        battery = [[[PanelButton alloc] initWithFrame:NSZeroRect] autorelease];
        clockButton = [[[PanelButton alloc] initWithFrame:NSZeroRect] autorelease];
        [clockButton setLabel:@"Date and time, open calendar"];
        workspaceButton = [[[PanelButton alloc] initWithFrame:NSZeroRect] autorelease];
        [workspaceButton setHidden:YES];
        [self addSubview:network];
        [self addSubview:battery];
        [self addSubview:clockButton];
        [self addSubview:workspaceButton];
        status = [[[PanelStatus alloc] initWithFrame:NSZeroRect] autorelease];
        [self addSubview:status];
    }
    return self;
}
- (BOOL)isFlipped { return YES; }
- (void)lumenAccessibilityPanel {}
- (void)trim:(int)depth {
    while ([path count] > depth) {
        panelAction([path lastObject], @"closed");
        [path removeLastObject];
        [offsets removeLastObject];
    }
}
- (void)dismiss { [self trim:0]; }
- (void)hideHint {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(showHint) object:nil];
    [tip close];
    [tip release];
    tip = nil;
}
- (void)showHint {
    if (![[self window] isVisible]) return;
    for (NSDictionary *hit in hits) {
        NSDictionary *item = [hit objectForKey:@"item"];
        if (![[item objectForKey:@"key"] isEqual:selection]) continue;
        NSString *text = [item objectForKey:@"hint"] ?: [item objectForKey:@"title"];
        if (![text isKindOfClass:[NSString class]] || ![text length]) return;
        CGFloat width = [self bounds].size.width;
        PanelHint *hint = [[PanelHint alloc] initWithText:text maxWidth:width-8];
        CGFloat left = NSMidX([[hit objectForKey:@"rect"] rectValue])-[hint bounds].size.width/2;
        tip = [[LayerWindow alloc] initOn:[(LayerWindow *)[self window] output] view:hint
            role:@"lumenstep-tooltip" layer:Overlay anchors:5 zone:-1 bottom:0];
        [tip setTop:42 left:MAX(4,MIN(width-[hint bounds].size.width-4,left)) keyboardOnDemand:NO];
        [hint release];
        break;
    }
}
- (void)syncPopupState {
    [self setNeedsDisplay:YES];
}
- (void)ringBell {
    if (popup || LMReducedMotion()) return;
    NSTimeInterval now = LMMotionNow();
    bellSwing.destination = 0.0;
    bellSwing.velocity = 11.0;
    bellSwing.spec = (LMSpringSpec){34.0, 0.42};
    bellSwing.quantum = 0.006;
    bellSwing.updated = now;
    bellSwing.end = now + 1.5;
    [self setNeedsDisplay:YES];
}
- (void)pulseIndicator:(NSString *)key {
    if (popup || ![key length] || LMReducedMotion()) return;
    [pulsedKey release];
    pulsedKey = [key copy];
    indicatorPulse.value = 1.0;
    indicatorPulse.velocity = 0.0;
    LMSpringTargetSpec(&indicatorPulse, 0.0, LMMotionNow(), LMSpringSpatialFast, NO);
    [self setNeedsDisplay:YES];
}
- (void)update:(NSDictionary *)model {
    NSString *incomingCue = [model objectForKey:@"cueText"];
    if (!popup && [incomingCue isKindOfClass:[NSString class]] && [incomingCue length] &&
        ![incomingCue isEqual:lastCueText]) {
        [self ringBell];
    }
    [lastCueText release];
    lastCueText = [incomingCue isKindOfClass:[NSString class]] ? [incomingCue copy] : nil;
    [state release];
    state = [model retain];
    [icons removeAllObjects];
    // Rebind open submenus by ID on asynchronous layout/property updates.
    NSArray *rows = [state objectForKey:@"items"];
    for (int i=0; i<[path count]; ++i) {
        NSDictionary *old = [path objectAtIndex:i], *next = nil;
        if ([old objectForKey:@"tray"]) {
            next = [NSDictionary dictionaryWithObjectsAndKeys:[state objectForKey:@"trayKey"], @"tray",
                    [state objectForKey:@"tray"], @"children", nil];
        } else if ([old objectForKey:@"first"]) {
            for (int index=0; index<[rows count]; ++index) {
                if ([[[rows objectAtIndex:index] objectForKey:@"id"] isEqual:[old objectForKey:@"first"]]) {
                    next = panelOverflow(rows,index);
                    break;
                }
            }
        } else {
            for (NSDictionary *row in rows) {
                if ([[row objectForKey:@"id"] isEqual:[old objectForKey:@"id"]]) { next = row; break; }
            }
        }
        if (!next) { [self trim:i]; break; }
        [path replaceObjectAtIndex:i withObject:next];
        rows = [next objectForKey:@"children"];
    }
    [self setNeedsDisplay:YES];
}
- (NSColor *)color:(NSString *)name { return rgba([[state objectForKey:@"colors"] objectForKey:name]); }
- (void)addHit:(NSDictionary *)item rect:(NSRect)r depth:(int)d {
    [hits addObject:[NSDictionary dictionaryWithObjectsAndKeys:item, @"item",
        [NSValue valueWithRect:r], @"rect", [NSNumber numberWithInt:d], @"depth", nil]];
}
- (NSDictionary *)hitAt:(NSPoint)point {
    for (NSDictionary *hit in [hits reverseObjectEnumerator])
        if (NSPointInRect(point, [[hit objectForKey:@"rect"] rectValue])) return hit;
    return nil;
}
- (NSDictionary *)hit:(NSEvent *)event {
    return [self hitAt:[self convertPoint:[event locationInWindow] fromView:nil]];
}
- (BOOL)highlight:(NSDictionary *)item depth:(int)d {
    NSString *key = [item objectForKey:@"id"] ?: [item objectForKey:@"key"];
    return [key isEqual:selection] || (d < [path count] && [[path objectAtIndex:d] isEqual:item]);
}
- (CGFloat)drawBar {
    CGFloat width = [self bounds].size.width, start = 0;
    BOOL compact = width <= 1152;
    if (!popup) {
        NSTimeInterval now = LMMotionNow();
        double starDest = (owner && owner->systemOpen) ? 1.0 : 0.0;
        if (!starReady || starSpring.destination != starDest) {
            LMSpringTargetSpatial(&starSpring, starDest, now, LMSpringSpatialSlow, 0.003,
                !starReady || LMReducedMotion());
            starReady = YES;
        }
        // Allocating the full-screen menu overlay on HiDPI outputs can span a
        // couple of frames; cap the step so the clockwise opening turn is
        // never skipped straight to its 90-deg resting symmetry.
        if (starSpring.end && now - starSpring.updated > 1.0 / 30.0)
            starSpring.updated = now - 1.0 / 60.0;
        BOOL moving = LMSpringAdvance(&starSpring, now);
        moving |= LMSpringAdvance(&bellSwing, now);
        moving |= LMSpringAdvance(&indicatorPulse, now);
        if (moving) LMRequestFrame(self, &animRequested);
        [[self color:@"panel"] setFill];
        NSRectFillUsingOperation(NSMakeRect(0,0,width,36), NSCompositeCopy);
    }
    NSColor *ink = [self color:@"panel_fg"];
    NSColor *hover = [NSColor colorWithCalibratedWhite:1 alpha:.19];
    NSDictionary *normal = shellFont(13, NO, ink);
    NSString *clock = [state objectForKey:compact ? @"shortClock" : @"clock"];
    CGFloat clockW = ceil([clock sizeWithAttributes:normal].width);
    CGFloat textX = width - (compact ? 11 : 21) - clockW;
    CGFloat end = textX - 7;
    if (!popup) {
        NSRect clockRect = NSMakeRect(textX - 5, 0, clockW + 10, 36);
        NSDictionary *clockItem = [NSDictionary dictionaryWithObjectsAndKeys:
            @"clock", @"key", nil];
        [self addHit:clockItem rect:clockRect depth:0];
        [clockButton setFrame:clockRect];
        [clockButton setLabel:@"Date and time, open calendar"];
        if ([self highlight:clockItem depth:0] || number(state, @"calendarOpen"))
            shellRound(NSInsetRect(clockRect, 0, 2), hover);
        shellText(clock, NSMakeRect(textX, 0, width - textX, 36), normal);
    }
    BOOL hasCamera = NO, hasCaptureMic = NO, hasCaptureCam = NO, hasClipboard = NO;
    BOOL hasNetwork = NO, hasBattery = NO;
    for (NSDictionary *item in [[state objectForKey:@"indicators"] reverseObjectEnumerator]) {
        int size = number(item, @"size") ?: 18;
        NSString *title = [item objectForKey:@"text"];
        CGFloat total = size+(compact ? 10 : 20)+([title length] ? [title sizeWithAttributes:normal].width+5 : 0);
        if (number(item,@"width")) total = number(item,@"width");
        if (end-total < 32) break;
        end -= total;
        NSRect rect = NSMakeRect(end,0,total,36);
        [self addHit:item rect:rect depth:0];
        if ([path count] && [[[path objectAtIndex:0] objectForKey:@"tray"] isEqual:[item objectForKey:@"key"]])
            start = end;
        if (popup) continue;
        if ([self highlight:item depth:0]) shellRound(NSInsetRect(rect,0,2),hover);
        NSString *data = [item objectForKey:@"image"];
        if (!data) continue;
        NSImage *icon = [icons objectForKey:data];
        if (!icon) {
            NSData *png = [[NSData alloc] initWithBase64EncodedString:data options:0];
            icon = [[[NSImage alloc] initWithData:png] autorelease];
            [png release];
            if (icon) [icons setObject:icon forKey:data];
        }
        NSString *key = [item objectForKey:@"key"];
        PanelButton *button = [key isEqual:@"notifications"] ? bell :
            [key isEqual:@"network"] ? network : [key isEqual:@"battery"] ? battery :
            [key isEqual:@"capture"] ? camera :
            [key isEqual:@"captureMic"] ? captureMic :
            [key isEqual:@"captureCam"] ? captureCam :
            [key isEqual:@"clipboard"] ? clipboardButton : nil;
        if (button) {
            hasCamera |= button == camera;
            hasCaptureMic |= button == captureMic;
            hasCaptureCam |= button == captureCam;
            hasClipboard |= button == clipboardButton;
            hasNetwork |= button == network;
            hasBattery |= button == battery;
            [button setFrame:rect];
            [button setLabel:[item objectForKey:@"title"]];
        }
        NSRect image = NSMakeRect(end+(number(item,@"width") ? (total-size)/2 : (compact ? 5 : 10)), (36-size)/2, size, size);
        BOOL swingBell = [key isEqual:@"notifications"] && fabs(bellSwing.value) > 1e-4 && !LMReducedMotion();
        BOOL pulseInd = pulsedKey && [key isEqual:pulsedKey] && fabs(indicatorPulse.value) > 1e-4 && !LMReducedMotion();
        if (swingBell || pulseInd) {
            [NSGraphicsContext saveGraphicsState];
            NSAffineTransform *xf = [NSAffineTransform transform];
            if (swingBell) {
                CGFloat px = NSMidX(image), py = NSMinY(image) + 2.0;
                [xf translateXBy:px yBy:py];
                [xf rotateByRadians:bellSwing.value * 0.24];
                [xf translateXBy:-px yBy:-py];
            } else {
                CGFloat px = NSMidX(image), py = NSMidY(image);
                CGFloat sc = 1.0 - 0.11 * indicatorPulse.value;
                [xf translateXBy:px yBy:py];
                [xf scaleBy:sc];
                [xf translateXBy:-px yBy:-py];
            }
            [xf concat];
            [icon drawInRect:image fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1
                respectFlipped:YES hints:nil];
            [NSGraphicsContext restoreGraphicsState];
        } else {
            [icon drawInRect:image fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1
                respectFlipped:YES hints:nil];
        }
        shellText(title,NSMakeRect(NSMaxX(image)+5,0,total-size,36),normal);
    }
    BOOL hasWorkspaces = NO;
    NSDictionary *ws = [state objectForKey:@"workspaces"];
    if (!popup && ws && number(ws, @"visible") && number(ws, @"count") > 1) {
        int wsCount = number(ws, @"count");
        int wsActive = MAX(0, MIN(wsCount - 1, number(ws, @"active")));
        NSString *wsText = compact
            ? [NSString stringWithFormat:@"%d/%d", wsActive + 1, wsCount]
            : ([ws objectForKey:@"name"] ?: [NSString stringWithFormat:@"Desk %d", wsActive + 1]);
        NSDictionary *wsFont = shellFont(12, YES, ink);
        CGFloat textAvail = MIN(96.0, ceil([wsText sizeWithAttributes:wsFont].width));
        CGFloat dotsW = wsCount * 9.0 + 5.0;
        CGFloat pillW = MAX(60.0, MIN(192.0, 9.0 + dotsW + 8.0 + textAvail + 10.0));
        if (end - pillW - 6.0 >= 60.0) {
            hasWorkspaces = YES;
            end -= pillW + 4.0;
            NSRect hitRect = NSMakeRect(end, 0, pillW, 36);
            NSRect pillRect = NSMakeRect(end + 0.5, 5.5, pillW - 1.0, 25.0);
            NSDictionary *wsItem = [NSDictionary dictionaryWithObjectsAndKeys:
                @"workspaces", @"key",
                @"Workspaces (Ctrl+Super+W)", @"hint", nil];
            [self addHit:wsItem rect:hitRect depth:0];
            [workspaceButton setFrame:hitRect];
            [workspaceButton setLabel:[ws objectForKey:@"accessibleLabel"] ?: @"Workspaces"];

            NSTimeInterval now = LMMotionNow();
            BOOL instant = !wsSlideReady || LMReducedMotion() || number(ws, @"reducedMotion");
            if (!wsSlideReady || wsSlide.destination != (double)wsActive || instant) {
                LMSpringTargetSpatial(&wsSlide, (double)wsActive, now,
                    LMSpringSpatialDefault, 0.005, instant);
                wsSlideReady = YES;
            }
            if (LMSpringAdvance(&wsSlide, now)) LMRequestFrame(self, &animRequested);

            BOOL wsOpen = number(state, @"workspacesOpen");
            BOOL wsHover = [self highlight:wsItem depth:0];
            NSBezierPath *pillPath = [NSBezierPath bezierPathWithRoundedRect:pillRect
                                                                     xRadius:LMRadiusControl
                                                                     yRadius:LMRadiusControl];
            [[ink colorWithAlphaComponent:wsOpen ? 0.24 : (wsHover ? 0.19 : 0.11)] setFill];
            [pillPath fill];
            [[ink colorWithAlphaComponent:wsOpen ? 0.30 : 0.18] setStroke];
            [pillPath setLineWidth:1.0];
            [pillPath stroke];

            double pos = (LMReducedMotion() || number(ws, @"reducedMotion"))
                ? (double)wsActive : MAX(0.0, MIN((double)(wsCount - 1), wsSlide.value));
            CGFloat dotX = end + 9.0;
            CGFloat dotY = 15.5;
            for (int wi = 0; wi < wsCount; ++wi) {
                double proximity = MAX(0.0, 1.0 - fabs(pos - (double)wi));
                CGFloat dw = (CGFloat)(5.0 + 9.0 * proximity);
                [[ink colorWithAlphaComponent:0.42 + 0.58 * proximity] setFill];
                [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(dotX, dotY, dw, 5.0)
                                                 xRadius:2.5 yRadius:2.5] fill];
                dotX += dw + 4.0;
            }
            CGFloat labelX = dotX + 4.0;
            shellText(wsText, NSMakeRect(labelX, 0, MAX(12.0, end + pillW - labelX - 8.0), 36), wsFont);
            end -= 4.0;
        }
    }
    BOOL visibilityChanged = ([camera isHidden] == hasCamera) ||
        ([captureMic isHidden] == hasCaptureMic) ||
        ([captureCam isHidden] == hasCaptureCam) ||
        ([clipboardButton isHidden] == hasClipboard) ||
        ([network isHidden] == hasNetwork) || ([battery isHidden] == hasBattery) ||
        ([workspaceButton isHidden] == hasWorkspaces);
    [camera setHidden:!hasCamera];
    [captureMic setHidden:!hasCaptureMic];
    [captureCam setHidden:!hasCaptureCam];
    [clipboardButton setHidden:!hasClipboard];
    [network setHidden:!hasNetwork]; [battery setHidden:!hasBattery];
    [workspaceButton setHidden:!hasWorkspaces];
    if (!hasWorkspaces) [workspaceButton setFrame:NSZeroRect];
    if (visibilityChanged)
        [[NSNotificationCenter defaultCenter]
            postNotificationName:LMAccessibilityCollectionChangedNotification object:self];
    CGFloat x = compact ? 5 : 14;
    NSArray *items = [state objectForKey:@"items"];
    for (int i=0; i<[items count]; ++i) {
        NSDictionary *item = [items objectAtIndex:i];
        BOOL logo = [[item objectForKey:@"id"] isEqual:@"system"];
        NSString *title = [item objectForKey:@"title"];
        NSDictionary *font = shellFont(logo ? 15 : 13, number(item,@"bold"), ink);
        CGFloat pad = compact ? 5 : 10;
        if (logo && end < 400) title = @"";
        CGFloat inset = logo ? ([title length] ? 18 : 16) : 0;
        CGFloat w = MIN(185, ceil([title sizeWithAttributes:font].width))+2*pad+inset;
        BOOL overflow = !logo && x+w+(i+1<[items count] ? 30 : 0)>end;
        if (overflow) {
            item = panelOverflow(items,i);
            if (!item) break;
            title = [item objectForKey:@"title"];
            w = 30;
            pad = 8;
        }
        NSRect rect = NSMakeRect(x,0,w,36);
        [self addHit:item rect:rect depth:0];
        // Disabled and action-only titles must never move another menu.
        BOOL open = [path count] && [[path objectAtIndex:0] isEqual:item];
        if (open) start = x;
        if (open || (!popup && [self highlight:item depth:0]))
            shellRound(NSInsetRect(rect,0,2),hover);
        if (!popup) {
            if (logo) [star setFrame:rect];
            if (logo) panelStar(x+pad+8, ink, LMReducedMotion() ? (owner && owner->systemOpen ? 1.0 : 0.0) : starSpring.value);
            shellText(title, NSMakeRect(x+pad+inset,0,w-2*pad-inset,36),font);
        }
        if (overflow) break;
        x += w + (logo ? 4 : 0);
    }
    if (!popup) {
        NSString *output = [(LayerWindow *)[self window] output];
        int gap = MAX(0, floor(end-x));
        if (gap != lastGap && output) {
            lastGap = gap;
            sendEvent([NSDictionary dictionaryWithObjectsAndKeys:@"panelGap", @"kind",
                output, @"output", [NSNumber numberWithInt:gap], @"width", nil]);
        }
        int cue = number(state, @"cueWidth");
        if (cue && gap >= cue+2*LMSizeHeaderInset && [output isEqual:[state objectForKey:@"cueOutput"]]) {
            [status setFrame:NSMakeRect(end-cue-LMSizeHeaderInset, 0, cue, LMSizePanel)];
            [status setText:[state objectForKey:@"cueText"]];
            NSData *png = [[NSData alloc] initWithBase64EncodedString:[state objectForKey:@"cue"] options:0];
            NSImage *image = [[NSImage alloc] initWithData:png];
            [png release];
            [image drawInRect:NSMakeRect(end-cue-LMSizeHeaderInset, (36-LMSizeControl)/2, cue, LMSizeControl)
                fromRect:NSZeroRect operation:NSCompositeSourceOver
                fraction:[[state objectForKey:@"cueAlpha"] doubleValue] respectFlipped:YES hints:nil];
            [image release];
        } else {
            [status setText:nil];
        }
    }
    return start;
}
- (void)drawRect:(NSRect)rect {
    NSRectFillUsingOperation(rect, NSCompositeClear);
    [hits removeAllObjects];
    if (!state) return;
    CGFloat x = [self drawBar], y = 36;
    NSSize size = [self bounds].size;
    if (!popup || size.height < 80) return;
    NSDictionary *font = shellFont(14, NO, [self color:@"menu_fg"]);
    NSDictionary *small = shellFont(12, NO, [self color:@"menu_accel"]);
    CGFloat previousX = 0;
    for (int d=1; d<=[path count]; ++d) {
        NSArray *rows = [[path objectAtIndex:d-1] objectForKey:@"children"];
        CGFloat w = 196, h = 12;
        for (NSDictionary *row in rows) {
            h += number(row,@"separator") ? 11 : 30;
            NSString *title = [row objectForKey:@"title"] ?: @"";
            NSString *shortcut = [row objectForKey:@"shortcut"] ?: @"";
            CGFloat width = [title sizeWithAttributes:font].width
                + [shortcut sizeWithAttributes:small].width + 74;
            w = MAX(w,ceil(width));
        }
        w = MIN(MIN(480,size.width-4), w);
        if (d > 1 && x+w > size.width && previousX > size.width-x) x = previousX-w;
        x = MAX(2,MIN(x,size.width-w-2));
        previousX = x;
        y = MAX(36,MIN(y,size.height-h-3));
        CGFloat height = MIN(h,size.height-y-3);
        NSRect box = NSMakeRect(x,y,w,height);
        NSBezierPath *menuPlate = [NSBezierPath bezierPathWithRoundedRect:box xRadius:9 yRadius:9];
        [NSGraphicsContext saveGraphicsState];
        NSShadow *shadow = [[[NSShadow alloc] init] autorelease];
        [shadow setShadowColor:[NSColor colorWithCalibratedWhite:0 alpha:0.20]];
        [shadow setShadowOffset:NSMakeSize(0, -3)];
        [shadow setShadowBlurRadius:10];
        [shadow set];
        [[self color:@"menu_bg"] setFill];
        [menuPlate fill];
        [NSGraphicsContext restoreGraphicsState];
        [[self color:@"menu_border"] setStroke];
        [menuPlate setLineWidth:1.0];
        [menuPlate stroke];
        [NSGraphicsContext saveGraphicsState];
        NSRectClip(NSInsetRect(box,4,4));
        int offset = [[offsets objectAtIndex:d-1] intValue];
        if (keyboardSelection && d==[path count]) {
            CGFloat top = 6;
            for (NSDictionary *row in rows) {
                if ([[row objectForKey:@"id"] isEqual:selection]) {
                    if (top < offset + 6) offset = top - 6;
                    if (top + 36 > offset + height) offset = top + 36 - height;
                    break;
                }
                top += number(row,@"separator") ? 11 : 30;
            }
        }
        offset = MAX(0,MIN(offset, h-height));
        [offsets replaceObjectAtIndex:d-1 withObject:[NSNumber numberWithInt:offset]];
        CGFloat top = y+6-offset, nextY = y;
        for (NSDictionary *row in rows) {
            if (number(row,@"separator")) {
                [[self color:@"menu_border"] setFill];
                NSRectFill(NSMakeRect(x+10,top+5,w-20,1));
                top += 11;
                continue;
            }
            NSRect r = NSMakeRect(x+5,top,w-10,30);
            top += 30;
            [self addHit:row rect:NSIntersectionRect(r,box) depth:d];
            if (!NSIntersectsRect(r,box)) continue;
            BOOL active = [self highlight:row depth:d] && !number(row,@"disabled");
            if (active) {
                shellRound(r,[self color:@"accent"]);
                nextY = NSMinY(r)-6;
            }
            NSColor *ink = [self color:active ? @"accent_fg" :
                (number(row,@"disabled") && !number(row,@"status") ? @"fg_disabled" : @"menu_fg")];
            NSString *accel = [row objectForKey:@"shortcut"];
            CGFloat aw = [accel length] ? MIN(w*.45,ceil([accel sizeWithAttributes:small].width)+2) : 0;
            shellText([row objectForKey:@"title"],NSMakeRect(x+29,r.origin.y,w-58-aw,30),shellFont(14,NO,ink));
            shellText(accel,NSMakeRect(x+w-aw-16,r.origin.y,aw,30),active ? shellFont(12,NO,ink) : small);
            if ([row objectForKey:@"children"])
                shellText(@"›", NSMakeRect(x+w-23,r.origin.y-1,16,30),shellFont(19, YES, ink));
            int checked = number(row,@"checked");
            if (checked) {
                NSString *mark = checked < 0 ? @"−" : ([[row objectForKey:@"toggle"] isEqual:@"radio"] ? @"●" : @"✓");
                shellText(mark,NSMakeRect(x+10,r.origin.y,18,30),shellFont(14,YES,ink));
            }
        }
        [NSGraphicsContext restoreGraphicsState];
        x += w-1;
        y = nextY;
    }
}
- (void)select:(NSString *)key {
    if ([key isEqual:selection] || (!key && !selection)) return;
    [self hideHint];
    [selection release];
    selection = [key copy];
    [self setNeedsDisplay:YES];
}
- (void)expand:(NSDictionary *)hit {
    int depth = number(hit,@"depth");
    NSDictionary *item = [hit objectForKey:@"item"];
    if (depth > [path count] || number(item,@"disabled")) return;
    if (depth < [path count] && [[path objectAtIndex:depth] isEqual:item]) return;
    [self trim:depth];
    if ([item objectForKey:@"children"]) {
        [path addObject:item];
        [offsets addObject:[NSNumber numberWithInt:0]];
        panelAction(item,@"opened");
    }
    [self setNeedsDisplay:YES];
}
- (void)hover:(NSDictionary *)hit {
    keyboardSelection = NO;
    NSDictionary *item = [hit objectForKey:@"item"];
    if (!popup && [item objectForKey:@"key"] && ![[item objectForKey:@"key"] isEqual:selection]) {
        [self select:[item objectForKey:@"key"]];
        [self performSelector:@selector(showHint) withObject:nil afterDelay:.45];
        return;
    }
    [self select:[item objectForKey:@"id"] ?: [item objectForKey:@"key"]];
    if (popup && (number(hit,@"depth") || [item objectForKey:@"children"])) [self expand:hit];
}
- (void)mouseMoved:(NSEvent *)event { [self hover:[self hit:event]]; }
- (void)mouseExited:(NSEvent *)event { [self select:nil]; }
- (void)pressHit:(NSDictionary *)hit button:(int)button {
    [self hideHint];
    NSDictionary *item = [hit objectForKey:@"item"];
    NSString *output = [(LayerWindow *)[self window] output];
    if ([item objectForKey:@"key"]) {
        NSString *indKey = [item objectForKey:@"key"];
        if (!popup) {
            if ([indKey isEqual:@"notifications"] && button == 1) [self ringBell];
            else [self pulseIndicator:indKey];
        }
        NSRect r = [[hit objectForKey:@"rect"] rectValue];
        if (popup) [owner close];
        sendEvent([NSDictionary dictionaryWithObjectsAndKeys:@"panelIndicator", @"kind", output, @"output",
            [item objectForKey:@"key"], @"key", [NSNumber numberWithInt:button], @"button",
            [NSNumber numberWithInt:NSMidX(r)], @"x", [NSNumber numberWithInt:36], @"y", nil]);
    } else if (number(item,@"disabled")) {
        return;
    } else if ([item objectForKey:@"children"]) {
        if (!popup) [owner open:item on:output];
        else if (number(hit,@"depth")) [self expand:hit];
        else [owner close];
    } else {
        panelAction(item,@"clicked");
        if (popup) [owner close];
    }
}
- (void)activateButton:(PanelButton *)button {
    NSRect frame = [button frame];
    [self pressHit:[self hitAt:NSMakePoint(NSMidX(frame), NSMidY(frame))] button:1];
}
- (void)mouseDown:(NSEvent *)event { [self pressHit:[self hit:event] button:1]; }
- (void)rightMouseDown:(NSEvent *)event { [self pressHit:[self hit:event] button:3]; }
- (void)otherMouseDown:(NSEvent *)event { [self pressHit:[self hit:event] button:2]; }
// During a held click Wayland keeps sending events to the original bar,
// even outside its bounds. Both views share the same top-left origin.
- (void)mouseDragged:(NSEvent *)event {
    PanelView *menu = [owner menuView];
    [menu hover:[menu hitAt:[self convertPoint:[event locationInWindow] fromView:nil]]];
}
- (void)mouseUp:(NSEvent *)event {
    PanelView *menu = [owner menuView];
    NSPoint point = [self convertPoint:[event locationInWindow] fromView:nil];
    if (!popup && point.y > 36) [menu pressHit:[menu hitAt:point] button:1];
}
- (void)scrollWheel:(NSEvent *)event {
    keyboardSelection = NO;
    if (!popup) {
        if ([[[self hit:event] objectForKey:@"item"] objectForKey:@"key"])
            [self pressHit:[self hit:event] button:[event deltaY]>0 ? 4 : 5];
        return;
    }
    int d = number([self hit:event],@"depth");
    if (!d || d>[offsets count]) return;
    [self trim:d];
    int value = [[offsets objectAtIndex:d-1] intValue]+([event deltaY]>0 ? -60 : 60);
    [offsets replaceObjectAtIndex:d-1 withObject:[NSNumber numberWithInt:value]];
    [self setNeedsDisplay:YES];
}
- (void)moveBar:(int)step {
    if (![path count] || [[path objectAtIndex:0] objectForKey:@"tray"]) return;
    NSMutableArray *choices = [NSMutableArray array];
    int index = -1;
    for (NSDictionary *hit in hits) {
        NSDictionary *item = [hit objectForKey:@"item"];
        if (number(hit,@"depth") || ![item objectForKey:@"children"] || number(item,@"disabled")) continue;
        if ([[path objectAtIndex:0] isEqual:item]) index = [choices count];
        [choices addObject:hit];
    }
    int count = [choices count];
    if (index < 0) return;
    [self expand:[choices objectAtIndex:(index+count+step)%count]];
    [self select:nil];
}
- (void)keyDown:(NSEvent *)event {
    NSString *text = [event charactersIgnoringModifiers];
    if (![text length]) return;
    unichar key = [text characterAtIndex:0];
    if (key==27) { [owner close]; return; }
    keyboardSelection = YES;
    if (key==NSLeftArrowFunctionKey && [path count]>1) {
        [self select:[[path lastObject] objectForKey:@"id"]];
        [self trim:[path count]-1];
        [self setNeedsDisplay:YES];
        return;
    }
    NSMutableArray *choices = [NSMutableArray array];
    int index = -1;
    for (NSDictionary *hit in hits) {
        NSDictionary *item = [hit objectForKey:@"item"];
        if (number(hit,@"depth") != [path count] || number(item,@"disabled")) continue;
        if ([[item objectForKey:@"id"] isEqual:selection]) index = [choices count];
        [choices addObject:hit];
    }
    int count = [choices count];
    if (key==NSLeftArrowFunctionKey) { [self moveBar:-1]; return; }
    if (key==NSRightArrowFunctionKey && (index<0 ||
            ![[[choices objectAtIndex:index] objectForKey:@"item"] objectForKey:@"children"])) {
        [self moveBar:1];
        return;
    }
    if (!count) return;
    if ((key == 'l' || key == 'L') && [path count] == 1 &&
        [[[[path objectAtIndex:0] objectForKey:@"id"] lowercaseString] isEqual:@"system"]) {
        for (NSDictionary *hit in choices) {
            NSDictionary *item = [hit objectForKey:@"item"];
            NSString *title = [[item objectForKey:@"title"] lowercaseString];
            if ([title hasPrefix:@"log out"] || [title hasPrefix:@"end nested session"]) {
                [self select:[item objectForKey:@"id"]];
                return;
            }
        }
    }
    if (key == NSHomeFunctionKey || key == NSEndFunctionKey) {
        index = key == NSHomeFunctionKey ? 0 : count-1;
        [self select:[[[choices objectAtIndex:index] objectForKey:@"item"] objectForKey:@"id"]];
    } else if (key == NSDownArrowFunctionKey || key == NSUpArrowFunctionKey) {
        index = (key == NSDownArrowFunctionKey ? index+1 : (index<0 ? count-1 : index+count-1))%count;
        [self select:[[[choices objectAtIndex:index] objectForKey:@"item"] objectForKey:@"id"]];
    } else if (index>=0 && (key==13 || key==10 || key==NSRightArrowFunctionKey || key==' ')) {
        NSDictionary *hit = [choices objectAtIndex:index], *item = [hit objectForKey:@"item"];
        if ([item objectForKey:@"children"]) [self expand:hit];
        else if (key != NSRightArrowFunctionKey) {
            panelAction(item,@"clicked");
            [owner close];
        }
    }
}
- (void)dealloc {
    [self hideHint];
    [selection release];
    [pulsedKey release];
    [lastCueText release];
    [state release];
    [path release];
    [hits release];
    [icons release];
    [offsets release];
    [super dealloc];
}
@end

@implementation NativePanel
- (PanelView *)menuView { return (PanelView *)[popup contentView]; }
- (id)init {
    self = [super init];
    bars = [NSMutableDictionary new];
    return self;
}
- (void)hideHints {
    for (LayerWindow *bar in [bars allValues]) [(PanelView *)[bar contentView] hideHint];
}
- (void)close {
    [self hideHints];
    if (!popup) return;
    systemOpen = NO;
    [(PanelView *)[popup contentView] dismiss];
    [popup setKeyboardActive:NO];
    [popup close];
    [popup autorelease];
    popup = nil;
    for (LayerWindow *b in [bars allValues]) [(PanelView *)[b contentView] syncPopupState];
    sendEvent([NSDictionary dictionaryWithObjectsAndKeys:@"panelPopup",@"kind",
        [NSNumber numberWithBool:NO], @"active", nil]);
}
- (void)open:(NSDictionary *)item on:(NSString *)name {
    [self close];
    LayerWindow *bar = [bars objectForKey:name];
    if (!bar || ![[GSCurrentServer() desktopOutputs] containsObject:name]) return;
    systemOpen = [[item objectForKey:@"id"] isEqual:@"system"];
    [(PanelView *)[bar contentView] select:nil];
    for (LayerWindow *b in [bars allValues]) [(PanelView *)[b contentView] syncPopupState];
    PanelView *view = [[PanelView alloc] initFor:self menu:item];
    [view update:model];
    popup = [[LayerWindow alloc] initOn:name view:view role:@"lumenstep-menu"
        layer:Overlay anchors:AllEdges zone:-1 bottom:0];
    [view release];
    if (!popup) return;
    sendEvent([NSDictionary dictionaryWithObjectsAndKeys:@"panelPopup",@"kind",
        [NSNumber numberWithBool:YES], @"active", nil]);
    [popup setAcceptsMouseMovedEvents:YES];
    [popup setKeyboardActive:YES];
}
- (void)syncOutputs:(NSDictionary *)walls {
    for (NSString *name in [bars allKeys]) {
        if ([walls objectForKey:name]) continue;
        if ([[popup output] isEqual:name]) [self close];
        [[bars objectForKey:name] close];
        [bars removeObjectForKey:name];
    }
    for (NSString *name in walls) {
        if ([bars objectForKey:name]) continue;
        PanelView *view = [[PanelView alloc] initFor:self menu:nil];
        [view update:model];
        LayerWindow *window = [[LayerWindow alloc] initOn:name view:view role:@"lumenstep-panel"
            layer:Top anchors:13 zone:36 bottom:0];
        if (window) {
            [window setAcceptsMouseMovedEvents:YES];
            [bars setObject:window forKey:name];
            [window release];
        }
        [view release];
    }
}
- (void)receive:(NSDictionary *)message {
    if ([[message objectForKey:@"kind"] isEqual:@"panelFocus"]) {
        NSArray *items = [model objectForKey:@"items"];
        if ([items count]) [self open:[items objectAtIndex:0] on:[message objectForKey:@"output"]];
        return;
    }
    if ([[message objectForKey:@"kind"] isEqual:@"panelTray"]) {
        [self open:[NSDictionary dictionaryWithObject:[message objectForKey:@"key"] forKey:@"tray"]
                on:[message objectForKey:@"output"]];
        return;
    }
    if (number(message,@"epoch") != number(model,@"epoch")) [self close];
    [model release];
    model = [message retain];
    for (LayerWindow *bar in [bars allValues]) [(PanelView *)[bar contentView] update:model];
    [(PanelView *)[popup contentView] update:model];
}
- (void)dealloc {
    [bars release];
    [model release];
    [super dealloc];
}
@end

// Dynamic Virtual Desktops (Workspaces) Temporary-plane popover for the AppKit shell.
@interface WorkspaceControls : NSObject {
    LayerWindow *window;
    int serial;
}
- (void)receive:(NSDictionary *)message;
- (void)close:(NSString *)action;
- (void)syncOutputs:(NSDictionary *)walls;
@end

@interface WorkspaceCard : NSView {
    WorkspaceControls *owner;
    NSDictionary *state;
    NSRect card, addRect;
    NSRect rowRects[8], editRects[8], removeRects[8];
    int focusedRow, hoveredRow, renamingIndex;
    NSMutableString *draftName;
    LMSpring revealSpring;
    NSTimeInterval animRequested;
    BOOL revealReady;
}
- (id)initWithWorkspaceOwner:(WorkspaceControls *)controls;
- (void)update:(NSDictionary *)message;
@end

@implementation WorkspaceControls
- (void)close:(NSString *)action {
    if (!window) return;
    sendEvent([NSDictionary dictionaryWithObjectsAndKeys:
        @"workspaceControls", @"kind",
        action, @"action",
        [NSNumber numberWithInt:serial], @"serial", nil]);
    [window setKeyboardActive:NO];
    [window close];
    [window autorelease];
    window = nil;
}
- (void)syncOutputs:(NSDictionary *)walls {
    if (window && ![walls objectForKey:[window output]]) [self close:@"dismiss"];
}
- (void)receive:(NSDictionary *)message {
    int next = number(message, @"serial");
    if (!number(message, @"present")) { [self close:@"dismiss"]; return; }
    if (window && serial == next) {
        [(WorkspaceCard *)[window contentView] update:message];
        return;
    }
    [self close:@"dismiss"];
    serial = next;
    NSString *output = [message objectForKey:@"output"];
    if (![[GSCurrentServer() desktopOutputs] containsObject:output]) return;
    WorkspaceCard *view = [[WorkspaceCard alloc] initWithWorkspaceOwner:self];
    [view update:message];
    window = [[LayerWindow alloc] initOn:output view:view role:@"lumenstep-menu"
        layer:Overlay anchors:AllEdges zone:-1 bottom:0];
    [window setKeyboardActive:YES];
    [window makeKeyWindow];
    [window setAcceptsMouseMovedEvents:YES];
    [window makeFirstResponder:view];
    [view release];
}
@end

@implementation WorkspaceCard
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (NSString *)accessibilityLabel { return @"Workspaces"; }

- (id)initWithWorkspaceOwner:(WorkspaceControls *)controls {
    self = [super initWithFrame:NSMakeRect(0, 0, 2, 2)];
    owner = controls;
    focusedRow = 0;
    hoveredRow = -1;
    renamingIndex = -1;
    draftName = [NSMutableString new];
    return self;
}

- (void)sendAction:(NSString *)action index:(int)idx name:(NSString *)name {
    NSMutableDictionary *msg = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        @"workspaceControls", @"kind",
        action, @"action",
        [NSNumber numberWithInt:number(state, @"serial")], @"serial",
        [NSNumber numberWithInt:idx], @"index", nil];
    if (name) [msg setObject:name forKey:@"name"];
    sendEvent(msg);
}

- (void)place {
    NSArray *items = [state objectForKey:@"workspaces"];
    int count = (int)MIN(8, [items count]);
    CGFloat w = MIN(300, MAX(240, NSWidth([self bounds]) - 24));
    CGFloat anchor = [state objectForKey:@"x"] ? number(state, @"x") : (NSWidth([self bounds]) - w / 2 - 12);
    CGFloat x = MAX(12, MIN(NSWidth([self bounds]) - w - 12, round(anchor - w / 2)));
    BOOL reduced = LMReducedMotion() || number(state, @"reducedMotion");
    CGFloat slide = reduced ? 0.0 : (CGFloat)((1.0 - revealSpring.value) * -8.0);
    CGFloat y = LMSizePanel + 6 + slide;
    CGFloat inner = w - 24;
    CGFloat top = y + 12 + 24;
    BOOL canRemove = count > 1;
    for (int i = 0; i < count; ++i) {
        rowRects[i] = NSMakeRect(x + 12, top, inner, 34);
        CGFloat right = NSMaxX(rowRects[i]) - 4;
        if (canRemove) {
            removeRects[i] = NSMakeRect(right - 26, top + 4, 26, 26);
            right -= 28;
        } else {
            removeRects[i] = NSZeroRect;
        }
        editRects[i] = NSMakeRect(right - 26, top + 4, 26, 26);
        top += 38;
    }
    top += 9;
    addRect = NSMakeRect(x + 12, top, inner, 32);
    top += 44;
    card = NSMakeRect(x, y, w, top - y);
}

- (void)resizeSubviewsWithOldSize:(NSSize)size { [self place]; }

- (void)update:(NSDictionary *)message {
    int prevRename = renamingIndex;
    [state release];
    state = [message retain];
    NSArray *items = [state objectForKey:@"workspaces"];
    int count = (int)MIN(8, [items count]);
    if (prevRename >= count) renamingIndex = -1;
    int reqFocus = number(state, @"focusedRow");
    if (!revealReady) {
        focusedRow = MAX(0, MIN(count, reqFocus));
        BOOL reduced = LMReducedMotion() || number(state, @"reducedMotion");
        LMSpringTargetSpatial(&revealSpring, 1.0, LMMotionNow(),
            LMSpringSpatialDefault, 0.004, reduced);
        if (!reduced) {
            revealSpring.value = 0.0;
            revealSpring.velocity = 0.0;
        }
        revealReady = YES;
    } else {
        focusedRow = MAX(0, MIN(count, focusedRow));
    }
    [self place];
    [self setNeedsDisplay:YES];
}

- (BOOL)consumeLayerEvent:(NSEvent *)event {
    NSEventType type = [event type];
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    NSArray *items = [state objectForKey:@"workspaces"];
    int count = (int)MIN(8, [items count]);
    BOOL canCreate = number(state, @"canCreate");
    BOOL canRemove = count > 1;

    if (type == NSLeftMouseDown || type == NSRightMouseDown) {
        if (!NSPointInRect(pt, card)) {
            [owner close:@"dismiss"];
            return YES;
        }
        if (type == NSRightMouseDown) return YES;
        for (int i = 0; i < count; ++i) {
            if (canRemove && NSPointInRect(pt, removeRects[i])) {
                renamingIndex = -1;
                [self sendAction:@"remove" index:i name:nil];
                return YES;
            }
            if (NSPointInRect(pt, editRects[i])) {
                renamingIndex = i;
                focusedRow = i;
                [draftName setString:[[items objectAtIndex:i] objectForKey:@"name"] ?: @""];
                [self setNeedsDisplay:YES];
                return YES;
            }
            if (NSPointInRect(pt, rowRects[i])) {
                if (renamingIndex != i) {
                    renamingIndex = -1;
                    [self sendAction:@"switch" index:i name:nil];
                    [owner close:@"dismiss"];
                }
                return YES;
            }
        }
        if (canCreate && NSPointInRect(pt, addRect)) {
            renamingIndex = -1;
            [self sendAction:@"create" index:count name:nil];
            return YES;
        }
        return YES;
    }
    if (type == NSMouseMoved) {
        int nextHover = -1;
        for (int i = 0; i < count; ++i) {
            if (NSPointInRect(pt, rowRects[i])) { nextHover = i; break; }
        }
        if (nextHover == -1 && canCreate && NSPointInRect(pt, addRect)) nextHover = count;
        if (nextHover != hoveredRow) {
            hoveredRow = nextHover;
            [self setNeedsDisplay:YES];
        }
        return YES;
    }
    if (type == NSKeyDown) {
        NSString *chars = [event characters];
        NSString *raw = [event charactersIgnoringModifiers];
        if (![raw length]) return NO;
        unichar key = [raw characterAtIndex:0];
        if (renamingIndex >= 0) {
            if (key == 27) {
                renamingIndex = -1;
                [self setNeedsDisplay:YES];
                return YES;
            }
            if (key == 13 || key == 10 || key == NSEnterCharacter) {
                NSString *clean = [draftName stringByTrimmingCharactersInSet:
                    [NSCharacterSet whitespaceAndNewlineCharacterSet]];
                int target = renamingIndex;
                renamingIndex = -1;
                if ([clean length]) [self sendAction:@"rename" index:target name:clean];
                [self setNeedsDisplay:YES];
                return YES;
            }
            if (key == 0x7f || key == NSBackspaceCharacter || key == NSDeleteCharacter) {
                if ([draftName length] > 0)
                    [draftName deleteCharactersInRange:NSMakeRange([draftName length] - 1, 1)];
                [self setNeedsDisplay:YES];
                return YES;
            }
            if ([chars length] > 0 && [draftName length] < 32) {
                unichar ch = [chars characterAtIndex:0];
                if (ch >= 0x20 && ch != 0x7f) {
                    [draftName appendString:chars];
                    [self setNeedsDisplay:YES];
                }
            }
            return YES;
        }
        if (key == 27) {
            [owner close:@"dismiss"];
            return YES;
        }
        int maxRow = canCreate ? count : count - 1;
        if (key == NSDownArrowFunctionKey) {
            focusedRow = (focusedRow + 1) % (maxRow + 1);
            [self setNeedsDisplay:YES];
            return YES;
        }
        if (key == NSUpArrowFunctionKey) {
            focusedRow = (focusedRow + maxRow) % (maxRow + 1);
            [self setNeedsDisplay:YES];
            return YES;
        }
        if (key == 13 || key == 10 || key == NSEnterCharacter) {
            if (focusedRow == count && canCreate) {
                [self sendAction:@"create" index:count name:nil];
            } else if (focusedRow < count) {
                [self sendAction:@"switch" index:focusedRow name:nil];
                [owner close:@"dismiss"];
            }
            return YES;
        }
        if ((key == NSF2FunctionKey || key == 'r' || key == 'R') && focusedRow < count) {
            renamingIndex = focusedRow;
            [draftName setString:[[items objectAtIndex:focusedRow] objectForKey:@"name"] ?: @""];
            [self setNeedsDisplay:YES];
            return YES;
        }
        if ((key == NSDeleteFunctionKey || key == 0x7f) && canRemove && focusedRow < count) {
            [self sendAction:@"remove" index:focusedRow name:nil];
            return YES;
        }
        if (key >= '1' && key <= '8') {
            int target = key - '1';
            if (target < count) {
                [self sendAction:@"switch" index:target name:nil];
                [owner close:@"dismiss"];
                return YES;
            }
        }
    }
    return NO;
}

- (void)drawRect:(NSRect)dirty {
    NSRectFillUsingOperation(dirty, NSCompositeClear);
    if (!state) return;
    NSTimeInterval now = LMMotionNow();
    BOOL reduced = LMReducedMotion() || number(state, @"reducedMotion");
    if (reduced) {
        revealSpring.value = 1.0;
        revealSpring.end = 0.0;
    } else if (LMSpringAdvance(&revealSpring, now)) {
        LMRequestFrame(self, &animRequested);
    }
    [self place];
    double alpha = reduced ? 1.0 : lmClamp01(revealSpring.value);
    LMPalette pal = LMPaletteCurrent();

    [NSGraphicsContext saveGraphicsState];
    NSBezierPath *body = [NSBezierPath bezierPathWithRoundedRect:card
                                                         xRadius:LMRadiusOverlay
                                                         yRadius:LMRadiusOverlay];
    [NSGraphicsContext saveGraphicsState];
    NSShadow *shadow = [[[NSShadow alloc] init] autorelease];
    [shadow setShadowColor:[NSColor colorWithCalibratedWhite:0 alpha:(pal.dark ? 0.42 : 0.18) * alpha]];
    [shadow setShadowOffset:NSMakeSize(0, -12)];
    [shadow setShadowBlurRadius:32];
    [shadow set];
    [[LMColorSurfaceBg() colorWithAlphaComponent:alpha] setFill];
    [body fill];
    [NSGraphicsContext restoreGraphicsState];
    [[LMRawColor(pal.border) colorWithAlphaComponent:alpha] setStroke];
    [body setLineWidth:LMStrokeRule];
    [body stroke];

    NSColor *ink = [LMRawColor(pal.ink) colorWithAlphaComponent:alpha];
    NSColor *muted = [LMRawColor(pal.muted) colorWithAlphaComponent:alpha];
    NSColor *accentSoft = [LMRawColor(pal.accentSoft) colorWithAlphaComponent:alpha];
    NSColor *accentBorder = [LMRawColor(pal.accentBorder) colorWithAlphaComponent:alpha];
    NSColor *accentFill = [LMRawColor(pal.accentFill) colorWithAlphaComponent:alpha];
    NSColor *accentText = [LMRawColor(pal.accentText) colorWithAlphaComponent:alpha];
    NSColor *hoverFill = [ink colorWithAlphaComponent:(pal.dark ? 0.09 : 0.06) * alpha];

    // Header
    CGFloat left = NSMinX(card) + 12;
    CGFloat inner = NSWidth(card) - 24;
    CGFloat hy = NSMinY(card) + 10;
    shellText(@"Workspaces", NSMakeRect(left, hy, inner - 60, 22), shellFont(13, YES, ink));
    NSString *meta = [NSString stringWithFormat:@"%d of %d",
        number(state, @"count"), number(state, @"max") ?: 8];
    CGFloat mw = ceil([meta sizeWithAttributes:shellFont(12, NO, muted)].width);
    shellText(meta, NSMakeRect(left + inner - mw, hy, mw + 2, 22), shellFont(12, NO, muted));

    // Rows
    NSArray *items = [state objectForKey:@"workspaces"];
    int count = (int)MIN(8, [items count]);
    BOOL canRemove = count > 1;
    for (int i = 0; i < count; ++i) {
        NSDictionary *ws = [items objectAtIndex:i];
        NSRect r = rowRects[i];
        BOOL active = number(ws, @"active");
        BOOL focused = (i == focusedRow);
        BOOL hovered = (i == hoveredRow);
        NSBezierPath *rp = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r, 0.5, 0.5)
                                                           xRadius:LMRadiusControl yRadius:LMRadiusControl];
        if (active) {
            [accentSoft setFill];
            [rp fill];
            [accentBorder setStroke];
            [rp setLineWidth:1.0];
            [rp stroke];
        } else if (hovered) {
            [hoverFill setFill];
            [rp fill];
        }
        if (focused && !active) {
            [accentBorder setStroke];
            [rp setLineWidth:2.0];
            [rp stroke];
        }

        // Ordinal chip
        NSRect ord = NSMakeRect(NSMinX(r) + 6, NSMinY(r) + 6, 22, 22);
        NSBezierPath *op = [NSBezierPath bezierPathWithRoundedRect:ord xRadius:6 yRadius:6];
        [(active ? accentFill : hoverFill) setFill];
        [op fill];
        NSString *ordText = [NSString stringWithFormat:@"%d", i + 1];
        NSDictionary *ordFont = shellFont(11, YES, active ? [NSColor whiteColor] : muted);
        NSSize os = [ordText sizeWithAttributes:ordFont];
        [ordText drawAtPoint:NSMakePoint(round(NSMidX(ord) - os.width / 2),
                                         round(NSMidY(ord) - os.height / 2))
              withAttributes:ordFont];

        CGFloat nameX = NSMaxX(ord) + 8;
        CGFloat nameRight = NSMinX(editRects[i]) - 4;
        if (renamingIndex == i) {
            NSRect field = NSMakeRect(nameX, NSMinY(r) + 4, MAX(40, nameRight - nameX), 26);
            NSBezierPath *fp = [NSBezierPath bezierPathWithRoundedRect:field xRadius:6 yRadius:6];
            [LMColorSurfaceBg() setFill];
            [fp fill];
            [accentBorder setStroke];
            [fp setLineWidth:1.5];
            [fp stroke];
            NSString *shown = [draftName stringByAppendingString:@"|"];
            shellText(shown, NSInsetRect(field, 6, 0), shellFont(13, NO, ink));
        } else {
            int wc = number(ws, @"windows");
            NSString *badge = wc == 0 ? @"Empty" : [NSString stringWithFormat:@"%d", wc];
            NSDictionary *bf = shellFont(11, NO, muted);
            CGFloat bw = ceil([badge sizeWithAttributes:bf].width) + 12;
            NSRect br = NSMakeRect(nameRight - bw, NSMinY(r) + 8, bw, 18);
            [[ink colorWithAlphaComponent:(pal.dark ? 0.14 : 0.08) * alpha] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:br xRadius:6 yRadius:6] fill];
            NSSize bs = [badge sizeWithAttributes:bf];
            [badge drawAtPoint:NSMakePoint(round(NSMidX(br) - bs.width / 2),
                                           round(NSMidY(br) - bs.height / 2))
                withAttributes:bf];
            shellText([ws objectForKey:@"name"] ?: @"",
                NSMakeRect(nameX, NSMinY(r), MAX(20, NSMinX(br) - nameX - 6), 34),
                shellFont(13, YES, active ? accentText : ink));
        }

        // Rename button glyph
        NSRect er = editRects[i];
        NSDictionary *ef = shellFont(12, NO, muted);
        NSSize es = [@"✎" sizeWithAttributes:ef];
        [@"✎" drawAtPoint:NSMakePoint(round(NSMidX(er) - es.width / 2),
                                      round(NSMidY(er) - es.height / 2))
           withAttributes:ef];

        // Remove button glyph
        if (canRemove) {
            NSRect rr = removeRects[i];
            NSDictionary *rf = shellFont(14, NO, muted);
            NSSize rs = [@"×" sizeWithAttributes:rf];
            [@"×" drawAtPoint:NSMakePoint(round(NSMidX(rr) - rs.width / 2),
                                          round(NSMidY(rr) - rs.height / 2))
               withAttributes:rf];
        }
    }

    // Divider
    [[LMRawColor(pal.border) colorWithAlphaComponent:alpha] setFill];
    NSRectFill(NSMakeRect(left, NSMinY(addRect) - 6, inner, 1));

    // + New Workspace button
    BOOL canCreate = number(state, @"canCreate");
    NSBezierPath *ap = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(addRect, 0.5, 0.5)
                                                       xRadius:LMRadiusControl yRadius:LMRadiusControl];
    if (hoveredRow == count && canCreate) {
        [hoverFill setFill];
        [ap fill];
    }
    [(focusedRow == count ? accentBorder : [LMRawColor(pal.border) colorWithAlphaComponent:alpha]) setStroke];
    [ap setLineWidth:(focusedRow == count ? 2.0 : 1.0)];
    [ap stroke];
    NSColor *addInk = [ink colorWithAlphaComponent:canCreate ? alpha : alpha * 0.46];
    NSString *addHint = @"Ctrl+Super+N";
    NSDictionary *hintFont = shellFont(11, NO, muted);
    CGFloat hintW = ceil([addHint sizeWithAttributes:hintFont].width) + 2;
    shellText(@"+ New Workspace", NSMakeRect(NSMinX(addRect) + 10, NSMinY(addRect), 160, 32),
              shellFont(13, YES, addInk));
    shellText(addHint, NSMakeRect(NSMaxX(addRect) - hintW - 10, NSMinY(addRect), hintW, 32),
              hintFont);

    [NSGraphicsContext restoreGraphicsState];
}

- (void)dealloc {
    [draftName release];
    [state release];
    [super dealloc];
}
@end
