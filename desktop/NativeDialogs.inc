// SPDX-License-Identifier: GPL-2.0-or-later
// Transient shell views. labwc owns Alt+Tab and window identity. Only
// selection indices and presentation serials travel back to the service.
static NSImage *dialogImage(NSDictionary *item) {
    NSData *bytes = [[NSData alloc] initWithBase64EncodedString:[item objectForKey:@"image"] ?: @"" options:0];
    NSImage *image = [LMPhotoMake(bytes, 1024, NULL) retain] ?: [[NSImage alloc] initWithSize:NSMakeSize(1, 1)];
    [bytes release];
    return [image autorelease];
}

static NSBezierPath *dialogBox(NSRect box, CGFloat radius, NSColor *fill) {
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:box xRadius:radius yRadius:radius];
    [fill setFill];
    [path fill];
    return path;
}

@interface ShellDialog : NSView {
    NSDictionary *state;
    NSColor *ink, *muted, *accent;
    int hover, pressed;
}
- (void)update:(NSDictionary *)message;
- (void)respond:(NSString *)action index:(int)index;
@end

@implementation ShellDialog
- (id)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    hover = pressed = -1;
    return self;
}
- (void)update:(NSDictionary *)message {
    [state release];
    state = [message retain];
    [ink release];
    [muted release];
    [accent release];
    ink = [rgba([state objectForKey:@"ink"]) retain];
    muted = [rgba([state objectForKey:@"muted"]) retain];
    accent = [rgba([state objectForKey:@"accent"]) retain];
    [self setNeedsDisplay:YES];
}
- (void)respond:(NSString *)action index:(int)index {
    sendEvent([NSDictionary dictionaryWithObjectsAndKeys:@"dialog", @"kind",
        [state objectForKey:@"name"], @"name", [state objectForKey:@"serial"], @"serial",
        action, @"action", [NSNumber numberWithInt:index],
        @"index", nil]);
}
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (int)hit:(NSEvent *)event { return -1; }
- (void)mouseMoved:(NSEvent *)event {
    int next = [self hit:event];
    if (hover != next) {
        hover = next;
        [self setNeedsDisplay:YES];
    }
}
- (void)mouseExited:(NSEvent *)event {
    hover = -1;
    [self setNeedsDisplay:YES];
}
- (NSDictionary *)attributes:(NSColor *)color size:(CGFloat)size bold:(BOOL)bold {
    NSFont *font = overlayFont(state, size, bold);
    return [NSDictionary dictionaryWithObjectsAndKeys:font, NSFontAttributeName,
        color, NSForegroundColorAttributeName, nil];
}
- (void)label:(NSString *)text box:(NSRect)box color:(NSColor *)color size:(CGFloat)size bold:(BOOL)bold {
    NSDictionary *attrs = [self attributes:color size:size bold:bold];
    NSString *line = LMFit(text, box.size.width, attrs);
    NSSize measure = [line sizeWithAttributes:attrs];
    [line drawAtPoint:NSMakePoint(round(NSMidX(box)-measure.width/2),round(NSMidY(box)-measure.height/2))
        withAttributes:attrs];
}
- (void)plate:(NSRect)box radius:(CGFloat)radius {
    for (int i=10; i>0; i--) {
        NSRect shadow = NSInsetRect(NSOffsetRect(box,0,-i),-i,-i);
        dialogBox(shadow, radius+i, [LMRawColor(0x08142a) colorWithAlphaComponent:.045-.004*i]);
    }
    NSBezierPath *plate = dialogBox(box,radius,rgba([state objectForKey:@"surface"]));
    [rgba([state objectForKey:@"border"]) setStroke];
    [plate stroke];
}
- (void)dealloc {
    [ink release];
    [muted release];
    [accent release];
    [state release];
    [super dealloc];
}
@end

@interface SwitcherView : ShellDialog {
    NSArray *tiles;
    NSMutableArray *icons;
    NSRect plate, strip;
    int tileWidth, tileHeight, step, selected, iconSize;
    CGFloat scroll, goal, position;
    LMSpring ringSpring, scrollSpring;
    NSTimer *timer;
}
@end

@implementation SwitcherView
- (void)stopAnimation {
    [timer invalidate];
    timer = nil;
}
- (void)viewWillMoveToWindow:(NSWindow *)window {
    if (!window) [self stopAnimation];
    [super viewWillMoveToWindow:window];
}
- (void)animate:(NSTimer *)source {
    // Drive selection ring and strip scroll with analytical spatialFast spring,
    // preserving instantaneous position and velocity across rapid Tab reversals.
    NSTimeInterval now = LMMotionNow();
    BOOL moving = LMSpringAdvance(&ringSpring, now);
    moving |= LMSpringAdvance(&scrollSpring, now);
    position = ringSpring.value;
    CGFloat maxScroll = MAX(0.0, (CGFloat)[tiles count] * step - (step - tileWidth) - NSWidth(strip));
    scroll = MIN(maxScroll, MAX(0.0, scrollSpring.value));
    if (!moving) {
        position = selected;
        scroll = goal;
        [self stopAnimation];
    }
    [self setNeedsDisplay:YES];
}
- (void)update:(NSDictionary *)message {
    [super update:message];
    BOOL initial = tiles == nil;
    if ([state objectForKey:@"tiles"]) {
        [tiles release];
        tiles = [[state objectForKey:@"tiles"] retain];
        [icons release];
        icons = [NSMutableArray new];
        for (NSDictionary *tile in tiles) [icons addObject:dialogImage(tile)];
        hover = -1;
    }
    if (!tiles) { [self respond:@"cancel" index:0]; return; }
    NSDictionary *layout = [state objectForKey:@"layout"];
    CGFloat h = [self bounds].size.height;
    tileWidth = number(layout,@"tile_w");
    tileHeight = number(layout,@"tile_h");
    iconSize = number(layout,@"icon_size");
    step = tileWidth + number(layout,@"tile_gap");
    plate = NSMakeRect(number(layout,@"platter_x"),h-number(layout,@"platter_y")-number(layout,@"platter_h"),
        number(layout,@"platter_w"),number(layout,@"platter_h"));
    int stripHeight = tileHeight + number(layout,@"label_h");
    strip = NSMakeRect(number(layout,@"strip_x"),h-number(layout,@"strip_y")-stripHeight,
        number(layout,@"strip_view_w"),stripHeight);
    int previous = selected;
    CGFloat previousGoal = goal;
    selected = number(state,@"selected");
    goal = number(state,@"scroll");
    NSTimeInterval now = LMMotionNow();
    BOOL canAnimate = number(state,@"animate") && !LMReducedMotion();
    // Wrap directly from end to end instead of sweeping through unrelated apps.
    if (initial || !canAnimate || abs(selected - previous) > 1) {
        [self stopAnimation];
        LMSpringTargetSpatial(&ringSpring, selected, now, LMSpringSpatialFast, 0.003, YES);
        LMSpringTargetSpatial(&scrollSpring, goal, now, LMSpringSpatialFast, 0.2, YES);
        position = selected;
        scroll = goal;
    } else if (selected != previous || goal != previousGoal) {
        LMSpringTargetSpatial(&ringSpring, selected, now, LMSpringSpatialFast, 0.003, NO);
        LMSpringTargetSpatial(&scrollSpring, goal, now, LMSpringSpatialFast, 0.2, NO);
        if (!timer && (ringSpring.end || scrollSpring.end))
            timer = [NSTimer scheduledTimerWithTimeInterval:1.0/60 target:self
                selector:@selector(animate:) userInfo:nil repeats:YES];
        [self animate:timer];
    }
}
- (NSRect)tile:(CGFloat)index {
    return NSMakeRect(NSMinX(strip)+index*step-scroll, NSMaxY(strip)-tileHeight, tileWidth, tileHeight);
}
- (int)hit:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    if (!NSPointInRect(p,strip)) return NSPointInRect(p,plate) ? -1 : -2;
    int i = (p.x-NSMinX(strip)+scroll)/step;
    return i < [tiles count] && p.x <= NSMaxX([self tile:i]) ? i : -1;
}
- (void)mouseDown:(NSEvent *)event {
    int i = [self hit:event];
    if (i >= 0) [self respond:@"commit" index:i];
    else if (i == -2) [self respond:@"cancel" index:0];
}
- (void)otherMouseDown:(NSEvent *)event {
    int i = [self hit:event];
    if (i >= 0 && [event buttonNumber] == 2) [self respond:@"close" index:i];
}
- (void)scrollWheel:(NSEvent *)event {
    CGFloat d = fabs([event deltaX]) > fabs([event deltaY]) ? [event deltaX] : [event deltaY];
    if (fabs(d) > .15) [self respond:@"step" index:d > 0 ? -1 : 1];
}
- (void)drawRect:(NSRect)rect {
    NSRectFillUsingOperation(rect, NSCompositeClear);
    if (!tiles) return;
    [self plate:plate radius:24];
    [NSGraphicsContext saveGraphicsState];
    NSRectClip(strip);
    NSBezierPath *ring = dialogBox(NSInsetRect([self tile:position],1,1),21,
        [accent colorWithAlphaComponent:.14]);
    [accent setStroke];
    [ring setLineWidth:1.6];
    [ring stroke];
    if (hover >= 0 && hover != selected)
        dialogBox([self tile:hover],21,[ink colorWithAlphaComponent:.07]);
    for (int i=0; i<[tiles count]; i++) {
        NSRect box = [self tile:i];
        if (!NSIntersectsRect(box,strip)) continue;
        NSDictionary *tile = [tiles objectAtIndex:i];
        BOOL hung = number(tile,@"hung"), minimized = number(tile,@"minimized");
        CGFloat sz = round(iconSize * (1+.055*MAX(0,1-fabs(position-i))));
        NSRect icon = NSMakeRect(round(NSMidX(box)-sz/2),round(NSMidY(box)-sz/2),sz,sz);
        [[icons objectAtIndex:i] drawInRect:icon fromRect:NSZeroRect
            operation:NSCompositeSourceOver fraction:hung || minimized ? .55 : 1];
        if (hung || minimized) {
            NSRect badge = NSMakeRect(NSMaxX(icon)-16,NSMinY(icon)-2,18,18);
            dialogBox(badge,9,LMRawColor(hung ? 0xd92e45 : 0xffb836));
            [self label:hung ? @"!" : @"−" box:badge color:hung ? [NSColor whiteColor] : LMRawColor(0x5c3500)
               size:13 bold:YES];
        }
        if ([[tile objectForKey:@"tag"] length]) {
            [self label:[tile objectForKey:@"tag"] box:NSMakeRect(NSMinX(box)+4,NSMinY(strip),tileWidth-8,20)
                color:i == selected ? ink : muted size:11 bold:NO];
        } else if (number(tile,@"focused")) {
            dialogBox(NSMakeRect(NSMidX(box)-2.5,NSMinY(box)-10,5,5),2.5,i == selected ? accent : muted);
        }
    }
    [NSGraphicsContext restoreGraphicsState];
    CGFloat cy = NSMidY([self tile:0])-12;
    if (scroll > 2) [self label:@"‹" box:NSMakeRect(NSMinX(plate),cy,22,24) color:muted size:20 bold:YES];
    if (NSMaxX([self tile:[tiles count]-1]) > NSMaxX(strip)+2)
        [self label:@"›" box:NSMakeRect(NSMaxX(plate)-22,cy,22,24) color:muted size:20 bold:YES];

    [[ink colorWithAlphaComponent:.10] setFill];
    NSRectFill(NSMakeRect(NSMinX(plate)+22,NSMinY(strip)-6,plate.size.width-44,1));
    NSDictionary *tile = [tiles objectAtIndex:selected];
    NSString *sub = [tile objectForKey:@"subtitle"];
    BOOL hung = number(tile,@"hung"), minimized = number(tile,@"minimized");
    if (hung || minimized) sub = [NSString stringWithFormat:@"%@%@%@", hung ? @"Not Responding" : @"Minimized",
        [sub length] ? @"  ·  " : @"", sub];
    NSRect text = NSMakeRect(NSMinX(plate)+22,NSMinY(plate)+16,plate.size.width-44,22);
    [self label:[tile objectForKey:@"title"] box:NSOffsetRect(text,0,[sub length] ? 22 : 11)
        color:ink size:15 bold:YES];
    [self label:sub box:text color:hung ? LMRawColor(0xe34555) : muted size:12 bold:NO];
}
- (void)dealloc {
    [self stopAnimation];
    [tiles release];
    [icons release];
    [super dealloc];
}
@end

enum { DialogCancel, DialogAccept, DialogBrief, DialogTermBase = 10 };

@interface PromptView : ShellDialog {
    NSRect card, buttons[3], termBox, termRows[3];
    LMControlMotion buttonMotion[3];
    NSString *title, *body, *secondary, *primary, *briefLabel;
    NSImage *icon;
    NSArray *items, *recapRows, *terminalJobs;
    NSMutableArray *itemIcons;
    int moreCount, terminalJobsMore;
    BOOL logout, restore, captureResume, canBrief, danger;
    int focus;
}
@end

@implementation PromptView
- (NSRect)box:(NSString *)key {
    NSDictionary *box = [[state objectForKey:@"layout"] objectForKey:key];
    return NSMakeRect(number(box,@"x"),[self bounds].size.height-number(box,@"y")-number(box,@"h"),
                      number(box,@"w"),number(box,@"h"));
}
- (void)update:(NSDictionary *)message {
    [super update:message];
    hover = pressed = -1;
    [items release];
    items = nil;
    [recapRows release];
    recapRows = nil;
    [terminalJobs release];
    terminalJobs = nil;
    [itemIcons release];
    itemIcons = nil;
    moreCount = 0;
    terminalJobsMore = 0;
    termBox = NSZeroRect;
    for (int i = 0; i < 3; i++) termRows[i] = NSZeroRect;
    canBrief = NO;
    briefLabel = nil;
    buttons[DialogBrief] = NSZeroRect;
    logout = [[state objectForKey:@"name"] isEqual:@"logout"] || [[state objectForKey:@"name"] isEqual:@"confirm"];
    danger = number(state, @"danger") != 0;
    restore = [[state objectForKey:@"name"] isEqual:@"restore"];
    captureResume = [[state objectForKey:@"name"] isEqual:@"captureResume"];
    focus = restore ? DialogAccept : DialogCancel;
    if (restore) {
        title = [state objectForKey:@"title"];
        body = [state objectForKey:@"body"];
        secondary = [state objectForKey:@"secondary"] ?: @"Start Fresh";
        primary = [state objectForKey:@"primary"] ?: @"Restore";
        canBrief = number(state, @"canBrief") != 0;
        briefLabel = [state objectForKey:@"briefLabel"] ?: @"Brief Me…";
        items = [[state objectForKey:@"items"] retain];
        recapRows = [[state objectForKey:@"recapRows"] retain];
        moreCount = number(state, @"more");
        itemIcons = [NSMutableArray new];
        for (NSDictionary *item in items) {
            NSImage *img = dialogImage(item);
            [itemIcons addObject:img ?: (id)[NSNull null]];
        }
        CGFloat winH = MAX(278, number(state, @"height") ?: 278);
        card = NSMakeRect(20, 24, 420, winH - 44);
        if (canBrief) {
            buttons[DialogBrief] = NSMakeRect(44, 44, 104, 36);
            buttons[DialogCancel] = NSMakeRect(164, 44, 116, 36);
            buttons[DialogAccept] = NSMakeRect(290, 44, 126, 36);
        } else {
            buttons[DialogCancel] = NSMakeRect(150, 44, 116, 36);
            buttons[DialogAccept] = NSMakeRect(278, 44, 138, 36);
        }
    } else if (captureResume) {
        title = [state objectForKey:@"title"];
        body = [state objectForKey:@"body"];
        secondary = [state objectForKey:@"secondary"] ?: @"Keep Paused";
        primary = [state objectForKey:@"primary"] ?: @"Stop & Save";
        briefLabel = [state objectForKey:@"tertiary"];
        canBrief = [briefLabel length] > 0;
        CGFloat winW = MAX(460, number(state, @"width") ?: 460);
        CGFloat winH = MAX(236, number(state, @"height") ?: 236);
        card = NSMakeRect(20, 24, winW - 40, winH - 44);
        if (canBrief) {
            buttons[DialogBrief] = NSMakeRect(44, 44, 112, 36);
            buttons[DialogCancel] = NSMakeRect(164, 44, 116, 36);
            buttons[DialogAccept] = NSMakeRect(288, 44, 168, 36);
        } else {
            buttons[DialogCancel] = NSMakeRect(winW - 300, 44, 124, 36);
            buttons[DialogAccept] = NSMakeRect(winW - 168, 44, 124, 36);
        }
    } else if (logout) {
        title = [state objectForKey:@"title"];
        body = [state objectForKey:@"body"];
        terminalJobs = [[state objectForKey:@"terminalJobs"] retain];
        terminalJobsMore = number(state, @"terminalJobsMore");
        CGFloat winH = MAX(218, number(state, @"height") ?: 218);
        card = NSMakeRect(20, 24, 420, winH - 44);
        buttons[DialogCancel] = NSMakeRect(154, 44, 104, 36);
        buttons[DialogAccept] = NSMakeRect(270, 44, 146, 36);
        secondary = @"Cancel";
        primary = [state objectForKey:@"primary"];
        NSUInteger tjCount = MIN((NSUInteger)3, [terminalJobs count]);
        if (tjCount > 0) {
            CGFloat tx = NSMinX(card) + 24, tw = NSWidth(card) - 46;
            BOOL single = (tjCount == 1 && terminalJobsMore == 0);
            CGFloat boxH = single ? 42.0 : (26.0 + 36.0 * tjCount + (terminalJobsMore > 0 ? 24.0 : 0.0));
            termBox = NSMakeRect(tx, 96.0, tw, boxH);
            if (single) {
                termRows[0] = termBox;
            } else {
                CGFloat rowTop = NSMaxY(termBox) - 26.0;
                for (NSUInteger i = 0; i < tjCount; i++) {
                    termRows[i] = NSMakeRect(tx, rowTop - 36.0 * (i + 1), tw, 36.0);
                }
            }
        }
    } else {
        card = [self box:@"card"];
        buttons[DialogCancel] = [self box:@"secondary_btn"];
        buttons[DialogAccept] = [self box:@"primary_btn"];
        NSDictionary *layout = [state objectForKey:@"layout"];
        title = [layout objectForKey:@"heading_text"];
        body = [layout objectForKey:@"body_text"];
        secondary = [layout objectForKey:@"secondary_label"];
        primary = [layout objectForKey:@"primary_label"];
        [icon release];
        icon = [dialogImage(state) retain];
    }
}
- (int)hit:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    int count = ((restore || captureResume) && canBrief) ? 3 : 2;
    for (int i=0; i<count; i++) if (NSPointInRect(p,buttons[i])) return i;
    if (logout) {
        int tjCount = (int)MIN((NSUInteger)3, [terminalJobs count]);
        for (int i=0; i<tjCount; i++) if (NSPointInRect(p, termRows[i])) return DialogTermBase + i;
    }
    return NSPointInRect(p,card) ? -1 : -2;
}
- (void)activate:(int)button {
    if (button >= DialogTermBase) {
        [self respond:@"terminal_show" index:button - DialogTermBase];
        return;
    }
    NSString *act = (button == DialogBrief) ? @"brief" : (button == DialogAccept ? @"primary" : @"cancel");
    [self respond:act index:button];
}
- (void)mouseDown:(NSEvent *)event {
    pressed = [self hit:event];
    if (pressed == -2 && !restore) [self activate:DialogCancel];
    [self setNeedsDisplay:YES];
}
- (void)mouseDragged:(NSEvent *)event { [self mouseMoved:event]; }
- (void)mouseUp:(NSEvent *)event {
    if (pressed >= 0 && pressed == [self hit:event]) [self activate:pressed];
    pressed = -1;
    [self setNeedsDisplay:YES];
}
- (void)keyDown:(NSEvent *)event {
    NSString *chars = [event charactersIgnoringModifiers];
    if (![chars length]) return;
    unichar key = [chars characterAtIndex:0];
    BOOL modalCard = logout || restore || captureResume;
    if (key == 27) [self activate:DialogCancel];
    else if (modalCard && (key == NSTabCharacter || key == NSBackTabCharacter ||
                           key == NSLeftArrowFunctionKey || key == NSRightArrowFunctionKey ||
                           key == NSUpArrowFunctionKey || key == NSDownArrowFunctionKey)) {
        BOOL backward = (key == NSBackTabCharacter || key == NSLeftArrowFunctionKey || key == NSUpArrowFunctionKey) ||
                        (key == NSTabCharacter && ([event modifierFlags] & NSShiftKeyMask));
        if ((restore || captureResume) && canBrief) {
            int order[3] = { DialogBrief, DialogCancel, DialogAccept };
            int idx = (focus == DialogBrief) ? 0 : ((focus == DialogCancel) ? 1 : 2);
            focus = order[(idx + (backward ? 2 : 1)) % 3];
        } else if (logout && [terminalJobs count] > 0) {
            int tjCount = (int)MIN((NSUInteger)3, [terminalJobs count]);
            int total = 2 + tjCount;
            int order[5] = { DialogCancel, DialogAccept, DialogTermBase, DialogTermBase + 1, DialogTermBase + 2 };
            int idx = 0;
            for (int i = 0; i < total; i++) if (order[i] == focus) { idx = i; break; }
            focus = order[(idx + (backward ? total - 1 : 1)) % total];
        } else {
            focus = focus == DialogCancel ? DialogAccept : DialogCancel;
        }
        [self setNeedsDisplay:YES];
    } else if (key == NSCarriageReturnCharacter || key == NSEnterCharacter || key == ' ') {
        // Return never confirms a permanent loss. Space does, once Tab has reached the button.
        if (modalCard) [self activate:danger && key != ' ' ? DialogCancel : focus];
        else if (key != ' ' && number(state,@"confirm") &&
                 ([event modifierFlags] & (NSCommandKeyMask | NSControlKeyMask)))
            [self activate:DialogAccept];
    }
}
- (void)button:(int)i title:(NSString *)text {
    NSRect box = buttons[i];
    BOOL isHover = (hover == i);
    BOOL isPressed = (pressed == i);
    BOOL modalCard = logout || restore || captureResume;
    LMControlUpdate(&buttonMotion[i], self, YES, isHover, isPressed, NO);
    CGFloat press = (isPressed && LMReducedMotion())
        ? 1.0 : MIN(1.25, MAX(0.0, buttonMotion[i].press.value));
    CGFloat radius = LMInterpolateRadius(10.0, 7.0, press);
    BOOL active = i == DialogAccept;
    NSColor *color = !active ? [ink colorWithAlphaComponent:.09] :
        (modalCard && !danger ? accent : LMRawColor(LMPaletteCurrent().criticalFill));
    NSBezierPath *face = dialogBox(box, radius, color);
    if (!active) {
        [[ink colorWithAlphaComponent:.16] setStroke];
        [face setLineWidth:1.0];
        [face stroke];
    }
    CGFloat wash = buttonMotion[i].wash.value;
    if (isPressed && LMReducedMotion()) wash = LMOpacityPressed;
    else if (isHover && LMReducedMotion()) wash = LMOpacityHover;
    if (wash > 0.002)
        dialogBox(box, radius, [(active ? [NSColor blackColor] : ink) colorWithAlphaComponent:wash]);
    if (modalCard && focus == i) {
        [accent setStroke];
        CGFloat ringR = LMInterpolateRadius(12.0, 9.0, press);
        NSBezierPath *ring = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(box,-3,-3)
                                                             xRadius:ringR yRadius:ringR];
        [ring setLineWidth:LMStrokeFocus];
        [ring stroke];
    }
    [self label:text box:box color:active ? [NSColor whiteColor] : ink size:13 bold:YES];
}
- (void)drawRect:(NSRect)rect {
    NSRectFillUsingOperation(rect, NSCompositeClear);
    [self plate:card radius:18];
    if ((restore || captureResume) && canBrief) [self button:DialogBrief title:briefLabel];
    [self button:DialogCancel title:secondary];
    [self button:DialogAccept title:primary];
    if (!logout && !restore && !captureResume) {
        [icon drawInRect:NSMakeRect(NSMinX(card)+22,NSMaxY(card)-64,44,44)
            fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1];
    }
    CGFloat x = NSMinX(card) + ((logout || restore || captureResume) ? 24 : 82), y = NSMaxY(card)-20;
    CGFloat width = NSMaxX(card)-x-22;
    NSDictionary *heading = [self attributes:ink size:15 bold:YES];
    [LMFit(title,width,heading) drawAtPoint:NSMakePoint(x,y-18) withAttributes:heading];
    if (restore) {
        CGFloat bodyY = NSMaxY(card) - 98;
        CGFloat wellY = NSMaxY(card) - 160;
        [body drawInRect:NSMakeRect(x, bodyY, width, 54)
            withAttributes:[self attributes:muted size:12.5 bold:NO]];
        BOOL dark = number(state, @"dark");
        NSColor *badgeHalo = [(dark ? LMRawColor(0x0f1726) : [NSColor whiteColor]) colorWithAlphaComponent:.88];
        NSColor *badgeFg = dark ? LMRawColor(0x0f1726) : [NSColor whiteColor];
        NSUInteger count = [items count];
        for (NSUInteger i = 0; i < count; i++) {
            NSRect well = NSMakeRect(x + i * 58, wellY, 48, 48);
            NSBezierPath *wellPath = dialogBox(well, 12, [ink colorWithAlphaComponent:.06]);
            [[ink colorWithAlphaComponent:.12] setStroke];
            [wellPath setLineWidth:1.0];
            [wellPath stroke];
            id img = [itemIcons objectAtIndex:i];
            if (img != [NSNull null]) {
                [(NSImage *)img drawInRect:NSMakeRect(NSMinX(well)+8, NSMinY(well)+8, 32, 32)
                    fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1];
            }
            int winCount = number([items objectAtIndex:i], @"count");
            if (winCount > 1) {
                NSString *badgeText = winCount > 99 ? @"99+" : [NSString stringWithFormat:@"%d", winCount];
                NSDictionary *bAttrs = [self attributes:badgeFg size:10.5 bold:YES];
                NSSize bMeasure = [badgeText sizeWithAttributes:bAttrs];
                CGFloat bw = MAX(17.0, ceil(bMeasure.width) + 9.0);
                NSRect badge = NSMakeRect(NSMaxX(well) - bw + 3, NSMaxY(well) - 14, bw, 17);
                dialogBox(NSInsetRect(badge, -1.2, -1.2), 9.7, badgeHalo);
                dialogBox(badge, 8.5, ink);
                [self label:badgeText box:badge color:badgeFg size:10.5 bold:YES];
            }
        }
        if (moreCount > 0) {
            NSRect well = NSMakeRect(x + count * 58, wellY, 48, 48);
            NSBezierPath *wellPath = dialogBox(well, 12, [ink colorWithAlphaComponent:.06]);
            [[ink colorWithAlphaComponent:.12] setStroke];
            [wellPath setLineWidth:1.0];
            [wellPath stroke];
            [self label:[NSString stringWithFormat:@"+%d", moreCount] box:well color:muted size:13 bold:YES];
        }
        if ([recapRows count] > 0) {
            CGFloat divY = wellY - 12;
            [[ink colorWithAlphaComponent:.10] setFill];
            NSRectFill(NSMakeRect(x, divY, width, 1));
            NSDictionary *secHeadAttrs = [self attributes:ink size:11.5 bold:YES];
            NSDictionary *secLineAttrs = [self attributes:muted size:12.0 bold:NO];
            CGFloat cursorY = divY - 20;
            for (NSDictionary *sec in recapRows) {
                NSString *secHeading = [sec objectForKey:@"heading"] ?: @"";
                [LMFit(secHeading, width, secHeadAttrs) drawAtPoint:NSMakePoint(x, cursorY) withAttributes:secHeadAttrs];
                cursorY -= 18;
                for (NSString *line in [sec objectForKey:@"lines"]) {
                    [LMFit(line, width, secLineAttrs) drawAtPoint:NSMakePoint(x, cursorY) withAttributes:secLineAttrs];
                    cursorY -= 18;
                }
                cursorY -= 6;
            }
        }
    } else if (logout && [terminalJobs count] > 0) {
        CGFloat bodyBottom = NSMaxY(termBox) + 14.0;
        [body drawInRect:NSMakeRect(x, bodyBottom, width, y - 24.0 - bodyBottom)
            withAttributes:[self attributes:muted size:12.5 bold:NO]];
        BOOL dark = number(state, @"dark") != 0;
        NSUInteger tjCount = MIN((NSUInteger)3, [terminalJobs count]);
        BOOL single = (tjCount == 1 && terminalJobsMore == 0);
        NSBezierPath *boxPath = dialogBox(termBox, 11.0, [ink colorWithAlphaComponent:dark ? 0.055 : 0.045]);
        [[ink colorWithAlphaComponent:0.10] setStroke];
        [boxPath setLineWidth:1.0];
        [boxPath stroke];
        NSColor *showInk = dark ? LMRawColor(0x5ea0ff) : accent;
        NSDictionary *badgeAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            [NSFont userFixedPitchFontOfSize:10.5] ?: overlayFont(state, 10.5, YES), NSFontAttributeName,
            [ink colorWithAlphaComponent:0.85], NSForegroundColorAttributeName, nil];
        NSDictionary *cmdAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            [NSFont userFixedPitchFontOfSize:11.5] ?: overlayFont(state, 11.5, YES), NSFontAttributeName,
            ink, NSForegroundColorAttributeName, nil];
        NSDictionary *metaAttrs = [self attributes:muted size:11.5 bold:NO];
        NSDictionary *showAttrs = [self attributes:showInk size:12.0 bold:YES];
        NSSize showSize = [@"Show" sizeWithAttributes:showAttrs];

        if (single) {
            NSDictionary *job = [terminalJobs objectAtIndex:0];
            NSString *cmd = [job objectForKey:@"command"] ?: @"";
            int tabNum = number(job, @"tab");
            NSString *suffix = tabNum > 0 ? [NSString stringWithFormat:@" · Tab %d", tabNum] : @"";
            if (hover == DialogTermBase || pressed == DialogTermBase) {
                dialogBox(termBox, 11.0, [ink colorWithAlphaComponent:pressed == DialogTermBase ? 0.10 : 0.05]);
            }
            if (focus == DialogTermBase) {
                [accent setStroke];
                NSBezierPath *ring = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(termBox, -3, -3)
                                                                     xRadius:13.0 yRadius:13.0];
                [ring setLineWidth:LMStrokeFocus];
                [ring stroke];
            }
            NSRect badge = NSMakeRect(NSMinX(termBox) + 10.0, round(NSMidY(termBox) - 12.0), 24.0, 24.0);
            dialogBox(badge, 6.0, [ink colorWithAlphaComponent:0.08]);
            NSSize gtSz = [@">_" sizeWithAttributes:badgeAttrs];
            [@">_" drawAtPoint:NSMakePoint(round(NSMidX(badge) - gtSz.width / 2.0),
                                           round(NSMidY(badge) - gtSz.height / 2.0))
                withAttributes:badgeAttrs];
            CGFloat showX = NSMaxX(termBox) - 12.0 - showSize.width;
            [@"Show" drawAtPoint:NSMakePoint(round(showX), round(NSMidY(termBox) - showSize.height / 2.0))
                  withAttributes:showAttrs];
            CGFloat tx = NSMaxX(badge) + 9.0;
            CGFloat avail = MAX(20.0, showX - 10.0 - tx);
            NSString *prefix = @"Running in Terminal: ";
            NSDictionary *prefixAttrs = [self attributes:[ink colorWithAlphaComponent:0.80] size:12.0 bold:NO];
            NSSize pSz = [prefix sizeWithAttributes:prefixAttrs];
            CGFloat textY = round(NSMidY(termBox) - pSz.height / 2.0);
            [prefix drawAtPoint:NSMakePoint(tx, textY) withAttributes:prefixAttrs];
            CGFloat cx = tx + pSz.width;
            CGFloat rem = MAX(0.0, tx + avail - cx);
            NSString *fitCmd = LMFit(cmd, rem, cmdAttrs);
            NSSize cSz = [fitCmd sizeWithAttributes:cmdAttrs];
            [fitCmd drawAtPoint:NSMakePoint(cx, round(NSMidY(termBox) - cSz.height / 2.0)) withAttributes:cmdAttrs];
            CGFloat sx = cx + cSz.width;
            if ([suffix length] && sx + 12.0 < tx + avail) {
                NSString *fitSuf = LMFit(suffix, tx + avail - sx, metaAttrs);
                NSSize sSz = [fitSuf sizeWithAttributes:metaAttrs];
                [fitSuf drawAtPoint:NSMakePoint(sx, round(NSMidY(termBox) - sSz.height / 2.0)) withAttributes:metaAttrs];
            }
        } else {
            CGFloat headY = NSMaxY(termBox) - 26.0;
            NSDictionary *headAttrs = [self attributes:muted size:11.0 bold:YES];
            NSSize hSz = [@"Running in Terminal" sizeWithAttributes:headAttrs];
            [@"Running in Terminal" drawAtPoint:NSMakePoint(NSMinX(termBox) + 11.0,
                                                            round(headY + (26.0 - hSz.height) / 2.0))
                                 withAttributes:headAttrs];
            [[ink colorWithAlphaComponent:0.08] setFill];
            NSRectFill(NSMakeRect(NSMinX(termBox) + 1.0, headY, NSWidth(termBox) - 2.0, 1.0));
            for (NSUInteger i = 0; i < tjCount; i++) {
                NSRect row = termRows[i];
                int hitId = DialogTermBase + (int)i;
                if (i > 0) {
                    [[ink colorWithAlphaComponent:0.07] setFill];
                    NSRectFill(NSMakeRect(NSMinX(row) + 1.0, NSMaxY(row), NSWidth(row) - 2.0, 1.0));
                }
                if (hover == hitId || pressed == hitId) {
                    NSRect wash = NSInsetRect(row, 1.0, 0.5);
                    [[ink colorWithAlphaComponent:pressed == hitId ? 0.10 : 0.055] setFill];
                    NSRectFill(wash);
                }
                if (focus == hitId) {
                    [accent setStroke];
                    NSBezierPath *ring = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(row, 2.0, 2.0)
                                                                         xRadius:7.0 yRadius:7.0];
                    [ring setLineWidth:LMStrokeFocus];
                    [ring stroke];
                }
                NSDictionary *job = [terminalJobs objectAtIndex:i];
                NSString *cmd = [job objectForKey:@"command"] ?: @"";
                NSString *meta = [job objectForKey:@"meta"] ?: @"";
                NSRect badge = NSMakeRect(NSMinX(row) + 10.0, round(NSMidY(row) - 11.0), 22.0, 22.0);
                dialogBox(badge, 6.0, [ink colorWithAlphaComponent:0.08]);
                NSSize gtSz = [@">_" sizeWithAttributes:badgeAttrs];
                [@">_" drawAtPoint:NSMakePoint(round(NSMidX(badge) - gtSz.width / 2.0),
                                               round(NSMidY(badge) - gtSz.height / 2.0))
                    withAttributes:badgeAttrs];
                CGFloat showX = NSMaxX(row) - 12.0 - showSize.width;
                [@"Show" drawAtPoint:NSMakePoint(round(showX), round(NSMidY(row) - showSize.height / 2.0))
                      withAttributes:showAttrs];
                CGFloat cx = NSMaxX(badge) + 9.0;
                CGFloat avail = MAX(20.0, showX - 10.0 - cx);
                NSString *fitCmd = LMFit(cmd, avail, cmdAttrs);
                NSSize cSz = [fitCmd sizeWithAttributes:cmdAttrs];
                [fitCmd drawAtPoint:NSMakePoint(cx, round(NSMidY(row) - cSz.height / 2.0)) withAttributes:cmdAttrs];
                CGFloat mx = cx + cSz.width + 8.0;
                if ([meta length] && mx + 12.0 < cx + avail) {
                    NSString *fitMeta = LMFit(meta, cx + avail - mx, metaAttrs);
                    NSSize mSz = [fitMeta sizeWithAttributes:metaAttrs];
                    [fitMeta drawAtPoint:NSMakePoint(mx, round(NSMidY(row) - mSz.height / 2.0)) withAttributes:metaAttrs];
                }
            }
            if (terminalJobsMore > 0) {
                CGFloat footTop = NSMinY(termBox) + 24.0;
                [[ink colorWithAlphaComponent:0.07] setFill];
                NSRectFill(NSMakeRect(NSMinX(termBox) + 1.0, footTop, NSWidth(termBox) - 2.0, 1.0));
                NSString *moreText = [NSString stringWithFormat:@"and %d more in Terminal", terminalJobsMore];
                NSDictionary *footAttrs = [self attributes:muted size:11.0 bold:NO];
                NSSize fSz = [moreText sizeWithAttributes:footAttrs];
                [moreText drawAtPoint:NSMakePoint(NSMinX(termBox) + 11.0,
                                                  round(NSMinY(termBox) + (24.0 - fSz.height) / 2.0))
                       withAttributes:footAttrs];
            }
        }
    } else {
        CGFloat bottom = NSMaxY(buttons[DialogAccept])+6;
        [body drawInRect:NSMakeRect(x,bottom,width,y-24-bottom)
            withAttributes:[self attributes:muted size:12.5 bold:NO]];
    }
}
- (void)dealloc {
    [terminalJobs release];
    [recapRows release];
    [items release];
    [itemIcons release];
    [icon release];
    [super dealloc];
}
@end

@interface OverviewView : ShellDialog <LMAccessibleCollection> {
    NSDictionary *layout;
    NSArray *workspaces, *cards;
    NSMutableArray *icons;
    NSMutableString *query;
    NSString *preedit;
    int activeWorkspace, selected;
    int hoverCard, hoverClose, hoverPill, hoverPinGroup, dropPill;
    BOOL initialized, dark, newPillEnabled, dragging, dragActive;
    int dragIndex;
    unsigned long long dragViewId;
    NSPoint dragStart, dragCurrent;
    LMSpring reveal;
    NSTimeInterval frameRequest;
}
@end

static NSRect ovRect(NSArray *arr) {
    if (!arr || [arr count] < 4) return NSZeroRect;
    return NSMakeRect([[arr objectAtIndex:0] doubleValue], [[arr objectAtIndex:1] doubleValue],
                      [[arr objectAtIndex:2] doubleValue], [[arr objectAtIndex:3] doubleValue]);
}

static void ovFillStrokeRounded(NSRect box, CGFloat r, NSColor *fill, NSColor *stroke, CGFloat lw) {
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:box xRadius:r yRadius:r];
    if (fill) { [fill setFill]; [path fill]; }
    if (stroke && lw > 0.0) { [stroke setStroke]; [path setLineWidth:lw]; [path stroke]; }
}

@implementation OverviewView
- (BOOL)acceptsFirstResponder { return YES; }
- (id)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    query = [NSMutableString new];
    icons = [NSMutableArray new];
    hoverCard = hoverClose = hoverPill = hoverPinGroup = dropPill = -1;
    dragIndex = -1;
    reveal.spec = LMSpringSpatialSlow;
    reveal.quantum = 0.004;
    return self;
}
- (BOOL)isFlipped { return YES; }
- (void)sendOverview:(NSString *)action index:(int)index viewId:(unsigned long long)viewId
              create:(BOOL)create extraQuery:(NSString *)extraQuery {
    NSMutableDictionary *ev = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        @"dialog", @"kind",
        [state objectForKey:@"name"] ?: @"overview", @"name",
        [state objectForKey:@"serial"] ?: [NSNumber numberWithInt:0], @"serial",
        action, @"action",
        [NSNumber numberWithInt:index], @"index",
        nil];
    if (viewId) [ev setObject:[NSNumber numberWithUnsignedLongLong:viewId] forKey:@"view_id"];
    if (create) [ev setObject:[NSNumber numberWithBool:YES] forKey:@"create"];
    if (extraQuery) [ev setObject:extraQuery forKey:@"query"];
    sendEvent(ev);
}
- (void)update:(NSDictionary *)message {
    [super update:message];
    [layout release];
    layout = [[message objectForKey:@"layout"] retain];
    [workspaces release];
    workspaces = [[message objectForKey:@"workspaces"] retain];
    [cards release];
    cards = [[message objectForKey:@"cards"] retain];
    [icons release];
    icons = [NSMutableArray new];
    for (NSDictionary *card in cards) {
        NSImage *img = dialogImage(card);
        [icons addObject:img ?: (id)[NSNull null]];
    }
    activeWorkspace = number(message, @"active_workspace");
    selected = number(message, @"selected");
    dark = number(message, @"dark") != 0;
    newPillEnabled = number(layout, @"new_pill_enabled") != 0;
    NSString *incomingQ = [message objectForKey:@"query"] ?: @"";
    if (![query isEqualToString:incomingQ]) [query setString:incomingQ];
    int nCards = (int)[cards count];
    if (hoverCard >= nCards) hoverCard = -1;
    if (hoverClose >= nCards) hoverClose = -1;
    if (selected >= nCards) selected = MAX(0, nCards - 1);

    BOOL reduced = LMReducedMotion() || number(message, @"reducedMotion") != 0;
    if (!initialized) {
        initialized = YES;
        NSTimeInterval now = LMMotionNow();
        if (number(message, @"animate") && !reduced) {
            reveal.value = 0.0;
            reveal.velocity = 0.0;
            LMSpringTargetSpatial(&reveal, 1.0, now, LMSpringSpatialSlow, 0.004, NO);
            LMRequestFrame(self, &frameRequest);
        } else {
            LMSpringTargetSpatial(&reveal, 1.0, now, LMSpringSpatialSlow, 0.004, YES);
        }
    } else if (reduced) {
        LMSpringTargetSpatial(&reveal, 1.0, LMMotionNow(), LMSpringSpatialSlow, 0.004, YES);
    }
    LMAccessibilityCollectionDidChange(self);
    [self setNeedsDisplay:YES];
}
- (int)hitPillPoint:(NSPoint)p {
    NSArray *rects = [layout objectForKey:@"pill_rects"];
    for (int i = 0; i < (int)[rects count]; i++) {
        if (NSPointInRect(p, ovRect([rects objectAtIndex:i]))) return i;
    }
    if (newPillEnabled && NSPointInRect(p, ovRect([layout objectForKey:@"new_pill_rect"]))) return -2;
    return -1;
}
- (int)hitPinGroupPoint:(NSPoint)p {
    NSArray *boxes = [layout objectForKey:@"group_boxes"];
    for (int i = 0; i < (int)[boxes count]; i++) {
        NSDictionary *gb = [boxes objectAtIndex:i];
        if (NSPointInRect(p, ovRect([gb objectForKey:@"pin_rect"]))) return number(gb, @"group_id");
    }
    return -1;
}
- (int)hitClosePoint:(NSPoint)p {
    NSArray *rects = [layout objectForKey:@"close_rects"];
    for (int i = 0; i < (int)[rects count]; i++) {
        if (NSPointInRect(p, ovRect([rects objectAtIndex:i]))) return i;
    }
    return -1;
}
- (int)hitCardPoint:(NSPoint)p {
    NSArray *rects = [layout objectForKey:@"card_rects"];
    for (int i = 0; i < (int)[rects count]; i++) {
        if (NSPointInRect(p, ovRect([rects objectAtIndex:i]))) return i;
    }
    return -1;
}
- (void)sendQuery {
    [self sendOverview:@"query" index:0 viewId:0 create:NO extraQuery:[[query copy] autorelease]];
    [self setNeedsDisplay:YES];
}
- (NSRect)lumenSearchRect { return ovRect([layout objectForKey:@"search_rect"]); }
- (void)lumenCommit:(NSString *)text preedit:(NSString *)marked {
    [preedit release];
    preedit = [marked copy];
    if (appendSearchText(query, text, 64)) {
        selected = 0;
        [self sendQuery];
    }
    [self setNeedsDisplay:YES];
}
- (void)selectIndex:(int)idx {
    int n = (int)[cards count];
    if (n <= 0) return;
    selected = ((idx % n) + n) % n;
    [self sendOverview:@"select" index:selected viewId:0 create:NO extraQuery:nil];
    LMAccessibilityCollectionDidChange(self);
    [self setNeedsDisplay:YES];
}
- (void)keyDown:(NSEvent *)event {
    NSString *raw = [event charactersIgnoringModifiers];
    if (![raw length]) return;
    unichar key = [raw characterAtIndex:0];
    NSUInteger mods = [event modifierFlags];
    BOOL ctrl = (mods & (NSControlKeyMask | NSCommandKeyMask)) ? YES : NO;
    BOOL alt = (mods & NSAlternateKeyMask) ? YES : NO;
    BOOL shift = (mods & NSShiftKeyMask) ? YES : NO;
    int n = (int)[cards count];
    int cols = MAX(1, number(layout, @"cols"));

    if (key == 27) {
        if (dragging) {
            dragging = dragActive = NO;
            dropPill = -1;
            [self setNeedsDisplay:YES];
            return;
        }
        if ([query length]) {
            [query setString:@""];
            selected = 0;
            [self sendQuery];
            return;
        }
        [self sendOverview:@"cancel" index:0 viewId:0 create:NO extraQuery:nil];
        return;
    }
    if (key == NSCarriageReturnCharacter || key == NSEnterCharacter) {
        if (selected >= 0 && selected < n) {
            unsigned long long vid = [[[cards objectAtIndex:selected] objectForKey:@"id"] unsignedLongLongValue];
            [self sendOverview:@"activate" index:selected viewId:vid create:NO extraQuery:nil];
        }
        return;
    }
    if (key == NSDeleteFunctionKey || (ctrl && [[raw lowercaseString] isEqual:@"w"])) {
        if (![query length] && selected >= 0 && selected < n) {
            unsigned long long vid = [[[cards objectAtIndex:selected] objectForKey:@"id"] unsignedLongLongValue];
            [self sendOverview:@"close_view" index:selected viewId:vid create:NO extraQuery:nil];
        }
        return;
    }
    if (ctrl && [[raw lowercaseString] isEqual:@"p"]) {
        if (selected >= 0 && selected < n) {
            NSDictionary *cur = [cards objectAtIndex:selected];
            int gid = number(cur, @"group_id");
            if (gid > 0 && number(cur, @"group_size") >= 2) {
                [self sendOverview:@"pin_pair" index:gid viewId:0 create:NO extraQuery:nil];
                return;
            }
        }
        return;
    }
    if (ctrl && [[raw lowercaseString] isEqual:@"u"]) {
        if ([query length]) {
            [query setString:@""];
            selected = 0;
            [self sendQuery];
        }
        return;
    }
    if (key == NSDeleteCharacter || key == NSBackspaceCharacter) {
        if ([query length]) {
            [query deleteCharactersInRange:[query rangeOfComposedCharacterSequenceAtIndex:[query length] - 1]];
            selected = 0;
            [self sendQuery];
        }
        return;
    }
    if (key == NSRightArrowFunctionKey || (key == NSTabCharacter && !shift)) {
        [self selectIndex:selected + 1];
        return;
    }
    if (key == NSLeftArrowFunctionKey || key == NSBackTabCharacter || (key == NSTabCharacter && shift)) {
        [self selectIndex:selected - 1];
        return;
    }
    if (key == NSDownArrowFunctionKey) {
        if (selected + cols < n) [self selectIndex:selected + cols];
        return;
    }
    if (key == NSUpArrowFunctionKey) {
        if (selected - cols >= 0) [self selectIndex:selected - cols];
        return;
    }
    if (!ctrl && !alt && key >= 32 && key < 0xf700 && key != 0x7f && [query length] < 64) {
        NSString *ch = [event characters];
        if (appendSearchText(query, ch, 64)) {
            selected = 0;
            [self sendQuery];
        }
    }
}
- (void)mouseMoved:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    int nextPill = [self hitPillPoint:p];
    int nextPin = [self hitPinGroupPoint:p];
    int nextClose = [self hitClosePoint:p];
    int nextCard = nextClose >= 0 ? nextClose : [self hitCardPoint:p];
    if (nextPill != hoverPill || nextPin != hoverPinGroup || nextClose != hoverClose || nextCard != hoverCard) {
        hoverPill = nextPill;
        hoverPinGroup = nextPin;
        hoverClose = nextClose;
        hoverCard = nextCard;
        [self setNeedsDisplay:YES];
    }
}
- (void)mouseExited:(NSEvent *)event {
    if (!dragging && (hoverPill != -1 || hoverPinGroup != -1 || hoverClose != -1 || hoverCard != -1)) {
        hoverPill = hoverPinGroup = hoverClose = hoverCard = -1;
        [self setNeedsDisplay:YES];
    }
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    int pill = [self hitPillPoint:p];
    if (pill == -2) {
        [self sendOverview:@"create_workspace" index:0 viewId:0 create:YES extraQuery:nil];
        return;
    }
    if (pill >= 0) {
        [self sendOverview:@"switch_workspace" index:pill viewId:0 create:NO extraQuery:nil];
        return;
    }
    int pinGid = [self hitPinGroupPoint:p];
    if (pinGid > 0) {
        [self sendOverview:@"pin_pair" index:pinGid viewId:0 create:NO extraQuery:nil];
        return;
    }
    if (NSPointInRect(p, ovRect([layout objectForKey:@"search_rect"]))) return;
    int closeIdx = [self hitClosePoint:p];
    if (closeIdx >= 0 && closeIdx < (int)[cards count]) {
        unsigned long long vid = [[[cards objectAtIndex:closeIdx] objectForKey:@"id"] unsignedLongLongValue];
        [self sendOverview:@"close_view" index:closeIdx viewId:vid create:NO extraQuery:nil];
        return;
    }
    int cardIdx = [self hitCardPoint:p];
    if (cardIdx >= 0 && cardIdx < (int)[cards count]) {
        selected = cardIdx;
        dragging = YES;
        dragActive = NO;
        dragIndex = cardIdx;
        dragViewId = [[[cards objectAtIndex:cardIdx] objectForKey:@"id"] unsignedLongLongValue];
        dragStart = dragCurrent = p;
        dropPill = -1;
        [self setNeedsDisplay:YES];
        return;
    }
    [self sendOverview:@"cancel" index:0 viewId:0 create:NO extraQuery:nil];
}
- (void)mouseDragged:(NSEvent *)event {
    if (!dragging) { [self mouseMoved:event]; return; }
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    dragCurrent = p;
    CGFloat dx = p.x - dragStart.x, dy = p.y - dragStart.y;
    if (!dragActive && hypot(dx, dy) >= 6.0) dragActive = YES;
    if (dragActive) dropPill = [self hitPillPoint:p];
    [self setNeedsDisplay:YES];
}
- (void)mouseUp:(NSEvent *)event {
    if (!dragging) return;
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    BOOL wasActive = dragActive;
    int srcIdx = dragIndex;
    unsigned long long vid = dragViewId;
    dragging = dragActive = NO;
    dropPill = -1;
    if (wasActive) {
        int target = [self hitPillPoint:p];
        if (target == -2 && newPillEnabled) {
            [self sendOverview:@"move_view" index:0 viewId:vid create:YES extraQuery:nil];
        } else if (target >= 0) {
            [self sendOverview:@"move_view" index:target viewId:vid create:NO extraQuery:nil];
        }
        [self setNeedsDisplay:YES];
        return;
    }
    int cardIdx = [self hitCardPoint:p];
    if (cardIdx == srcIdx && cardIdx >= 0 && cardIdx < (int)[cards count]) {
        [self sendOverview:@"activate" index:cardIdx viewId:vid create:NO extraQuery:nil];
    } else {
        [self setNeedsDisplay:YES];
    }
}
- (void)drawBadge:(NSString *)text x:(CGFloat)x y:(CGFloat)y bg:(NSColor *)bg fg:(NSColor *)fg widthOut:(CGFloat *)wOut {
    NSDictionary *attrs = [self attributes:fg size:10.5 bold:YES];
    NSSize sz = [text sizeWithAttributes:attrs];
    CGFloat bw = ceil(sz.width) + 12.0;
    CGFloat bh = 18.0;
    NSRect r = NSMakeRect(x, y, bw, bh);
    ovFillStrokeRounded(r, 9.0, bg, nil, 0.0);
    [text drawAtPoint:NSMakePoint(round(x + (bw - sz.width) * 0.5), round(y + (bh - sz.height) * 0.5))
       withAttributes:attrs];
    if (wOut) *wOut = bw;
}
- (void)drawCardAt:(NSRect)box closeRect:(NSRect)closeRect index:(int)i
              item:(NSDictionary *)item selected:(BOOL)isSel hovered:(BOOL)isHov
       closeHover:(BOOL)isCloseHov showClose:(BOOL)showClose alpha:(CGFloat)alpha {
    NSColor *cardBg = [rgba([state objectForKey:@"surface"]) colorWithAlphaComponent:(dark ? 0.96 : 0.98) * alpha];
    NSColor *border = [rgba([state objectForKey:@"border"]) colorWithAlphaComponent:0.90 * alpha];
    NSColor *winBg = [(dark ? LMRawColor(0x171a21) : LMRawColor(0xf6f8fc)) colorWithAlphaComponent:(dark ? 0.88 : 0.96) * alpha];
    NSColor *inkCol = [ink colorWithAlphaComponent:alpha];
    NSColor *mutedCol = [muted colorWithAlphaComponent:alpha];
    NSColor *accentCol = [accent colorWithAlphaComponent:alpha];

    // Contact shadow
    ovFillStrokeRounded(NSMakeRect(NSMinX(box) - 2, NSMinY(box) + 5, NSWidth(box) + 4, NSHeight(box) + 4),
                        16.0, [LMRawColor(0x050a18) colorWithAlphaComponent:(dark ? 0.24 : 0.09) * alpha], nil, 0.0);
    ovFillStrokeRounded(box, 14.0, cardBg,
                        isSel ? accentCol : (isHov ? [accent colorWithAlphaComponent:0.55 * alpha] : border),
                        isSel ? 2.4 : (isHov ? 1.5 : 1.0));

    CGFloat headerH = 34.0;
    CGFloat wellTop = NSMinY(box) + headerH + 6.0;
    CGFloat wellH = MAX(48.0, NSHeight(box) - headerH - 52.0);
    NSRect well = NSMakeRect(NSMinX(box) + 10.0, wellTop, NSWidth(box) - 20.0, wellH);
    ovFillStrokeRounded(NSMakeRect(NSMinX(box) + 1, NSMinY(box) + 1, NSWidth(box) - 2, headerH),
                        12.0, [ink colorWithAlphaComponent:(dark ? 0.045 : 0.03) * alpha], nil, 0.0);
    ovFillStrokeRounded(well, 9.0, winBg, [border colorWithAlphaComponent:0.45 * alpha], 1.0);

    // Subtle tonal window content lines
    CGFloat ly = wellTop + 12.0;
    NSColor *lineCol = [muted colorWithAlphaComponent:(dark ? 0.09 : 0.07) * alpha];
    CGFloat fracs[3] = {0.42, 0.68, 0.54};
    for (int k = 0; k < 3; k++) {
        if (ly + 6.0 > wellTop + wellH - 8.0) break;
        ovFillStrokeRounded(NSMakeRect(NSMinX(well) + 12.0, ly, (NSWidth(well) - 24.0) * fracs[k], 5.0),
                            2.5, lineCol, nil, 0.0);
        ly += 12.0;
    }

    // Centered app icon (respectFlipped:YES because OverviewView is flipped)
    id img = (i >= 0 && i < (int)[icons count]) ? [icons objectAtIndex:i] : [NSNull null];
    BOOL minimized = number(item, @"minimized") != 0;
    CGFloat iconSz = MAX(36.0, MIN(58.0, round(MIN(NSWidth(box), wellH) * 0.52)));
    if (img != [NSNull null]) {
        NSRect ir = NSMakeRect(round(NSMidX(box) - iconSz * 0.5),
                               round(wellTop + (wellH - iconSz) * 0.5), iconSz, iconSz);
        [(NSImage *)img drawInRect:ir fromRect:NSZeroRect
                         operation:NSCompositeSourceOver
                          fraction:(minimized ? 0.56 : 1.0) * alpha
                    respectFlipped:YES hints:nil];
    }

    // Badges
    CGFloat bx = NSMinX(box) + 10.0, by = NSMinY(box) + 8.0, bw = 0.0;
    if (number(item, @"fullscreen")) {
        [self drawBadge:@"Full Screen" x:bx y:by
                     bg:[accent colorWithAlphaComponent:(dark ? 0.30 : 0.16) * alpha]
                     fg:accentCol widthOut:&bw];
        bx += bw + 6.0;
    } else if (minimized) {
        [self drawBadge:@"Minimized" x:bx y:by
                     bg:[LMRawColor(0xf2ad29) colorWithAlphaComponent:(dark ? 0.26 : 0.18) * alpha]
                     fg:[LMRawColor(dark ? 0xfad16b : 0x945700) colorWithAlphaComponent:alpha] widthOut:&bw];
        bx += bw + 6.0;
    } else if (number(item, @"group_id") > 0) {
        [self drawBadge:@"Tiled" x:bx y:by
                     bg:[accent colorWithAlphaComponent:(dark ? 0.22 : 0.12) * alpha]
                     fg:accentCol widthOut:&bw];
        bx += bw + 6.0;
    }
    if (number(item, @"cross_workspace") && bx + 48.0 < NSMaxX(box) - 36.0) {
        [self drawBadge:[item objectForKey:@"workspace_name"] ?: @"" x:bx y:by
                     bg:[ink colorWithAlphaComponent:(dark ? 0.18 : 0.10) * alpha]
                     fg:inkCol widthOut:&bw];
    }

    // Individual close button (hover/focus only)
    if (showClose && !NSIsEmptyRect(closeRect)) {
        ovFillStrokeRounded(closeRect, NSHeight(closeRect) * 0.5,
                            isCloseHov ? [LMRawColor(0xd62e40) colorWithAlphaComponent:0.95 * alpha]
                                       : [ink colorWithAlphaComponent:(dark ? 0.16 : 0.09) * alpha],
                            nil, 0.0);
        NSColor *xCol = isCloseHov ? [[NSColor whiteColor] colorWithAlphaComponent:alpha] : inkCol;
        [xCol setStroke];
        NSBezierPath *xp = [NSBezierPath bezierPath];
        [xp setLineWidth:1.6];
        [xp setLineCapStyle:NSRoundLineCapStyle];
        CGFloat m = 7.5;
        [xp moveToPoint:NSMakePoint(NSMinX(closeRect) + m, NSMinY(closeRect) + m)];
        [xp lineToPoint:NSMakePoint(NSMaxX(closeRect) - m, NSMaxY(closeRect) - m)];
        [xp moveToPoint:NSMakePoint(NSMaxX(closeRect) - m, NSMinY(closeRect) + m)];
        [xp lineToPoint:NSMakePoint(NSMinX(closeRect) + m, NSMaxY(closeRect) - m)];
        [xp stroke];
    }

    // Footer icon + title + subtitle
    CGFloat footY = NSMaxY(box) - 41.0;
    if (img != [NSNull null]) {
        [(NSImage *)img drawInRect:NSMakeRect(NSMinX(box) + 12.0, footY + 6.0, 20.0, 20.0)
                          fromRect:NSZeroRect operation:NSCompositeSourceOver
                          fraction:alpha respectFlipped:YES hints:nil];
    }
    CGFloat tx = NSMinX(box) + 39.0, tw = MAX(40.0, NSWidth(box) - 50.0);
    NSDictionary *tAttrs = [self attributes:inkCol size:12.5 bold:YES];
    // What is in the window, then the app, each said once.
    NSString *app = [item objectForKey:@"app_name"] ?: @"", *inside = [item objectForKey:@"subtitle"] ?: @"";
    NSMutableArray *under = [NSMutableArray array];
    if ([inside length]) [under addObject:app];
    if (number(item, @"cross_workspace")) [under addObject:[item objectForKey:@"workspace_name"] ?: @""];
    NSString *subText = [under componentsJoinedByString:@" · "];
    [LMFit([inside length] ? inside : app, tw, tAttrs)
        drawAtPoint:NSMakePoint(tx, footY + ([subText length] ? 2.0 : 8.0)) withAttributes:tAttrs];
    NSDictionary *sAttrs = [self attributes:mutedCol size:11.0 bold:NO];
    [LMFit(subText, tw, sAttrs) drawAtPoint:NSMakePoint(tx, footY + 19.0) withAttributes:sAttrs];
}
- (void)drawRect:(NSRect)dirty {
    NSRectFillUsingOperation(dirty, NSCompositeClear);
    if (!layout) return;
    if (LMSpringAdvance(&reveal, LMMotionNow())) LMRequestFrame(self, &frameRequest);
    CGFloat alpha = LMReducedMotion() ? 1.0 : MAX(0.01, MIN(1.0, reveal.value));
    NSRect bounds = [self bounds];

    NSColor *scrim = [(dark ? LMRawColor(0x0b0f18) : LMRawColor(0xe2e8f4))
                      colorWithAlphaComponent:(dark ? 0.85 : 0.88) * alpha];
    [scrim setFill];
    NSRectFillUsingOperation(bounds, NSCompositeSourceOver);

    // 1. Workspace Strip
    NSRect strip = ovRect([layout objectForKey:@"strip_rect"]);
    NSColor *surface = [rgba([state objectForKey:@"surface"]) colorWithAlphaComponent:(dark ? 0.90 : 0.92) * alpha];
    NSColor *border = [rgba([state objectForKey:@"border"]) colorWithAlphaComponent:0.85 * alpha];
    ovFillStrokeRounded(NSOffsetRect(strip, 0, 5), 16.0,
                        [LMRawColor(0x050a18) colorWithAlphaComponent:(dark ? 0.34 : 0.11) * alpha], nil, 0.0);
    ovFillStrokeRounded(strip, 16.0, surface, border, 1.0);

    NSArray *pillRects = [layout objectForKey:@"pill_rects"];
    for (int i = 0; i < (int)[pillRects count]; i++) {
        NSRect pr = ovRect([pillRects objectAtIndex:i]);
        NSDictionary *ws = (i < (int)[workspaces count]) ? [workspaces objectAtIndex:i] : nil;
        BOOL isActive = (i == activeWorkspace);
        BOOL isHover = (hoverPill == i);
        BOOL isDrop = (dropPill == i);
        NSColor *pFill = isDrop ? [accent colorWithAlphaComponent:(dark ? 0.34 : 0.22) * alpha]
                       : isActive ? [accent colorWithAlphaComponent:(dark ? 0.24 : 0.15) * alpha]
                       : isHover ? [ink colorWithAlphaComponent:(dark ? 0.11 : 0.06) * alpha]
                       : [ink colorWithAlphaComponent:(dark ? 0.04 : 0.025) * alpha];
        NSColor *pStroke = (isDrop || isActive) ? [accent colorWithAlphaComponent:(isDrop ? 0.98 : 0.88) * alpha]
                                                : [border colorWithAlphaComponent:0.55 * alpha];
        ovFillStrokeRounded(pr, 11.0, pFill, pStroke, isDrop ? 2.2 : (isActive ? 1.4 : 1.0));

        NSRect chip = NSMakeRect(NSMinX(pr) + 8.0, NSMinY(pr) + (NSHeight(pr) - 20.0) * 0.5, 20.0, 20.0);
        ovFillStrokeRounded(chip, 6.0,
                            (isActive || isDrop) ? [accent colorWithAlphaComponent:0.96 * alpha]
                                                 : [ink colorWithAlphaComponent:(dark ? 0.12 : 0.08) * alpha],
                            nil, 0.0);
        NSString *ord = [NSString stringWithFormat:@"%d", i + 1];
        [self label:ord box:chip color:(isActive || isDrop) ? [[NSColor whiteColor] colorWithAlphaComponent:alpha]
                                                            : [muted colorWithAlphaComponent:alpha] size:10.5 bold:YES];

        NSString *wname = [ws objectForKey:@"name"] ?: [NSString stringWithFormat:@"Workspace %d", i + 1];
        CGFloat countSpace = NSWidth(pr) >= 88.0 ? 28.0 : 0.0;
        NSDictionary *nAttrs = [self attributes:[(isActive || isDrop) ? ink : muted colorWithAlphaComponent:alpha] size:12.5 bold:YES];
        NSString *fitName = LMFit(wname, MAX(20.0, NSWidth(pr) - 36.0 - countSpace), nAttrs);
        NSSize nSz = [fitName sizeWithAttributes:nAttrs];
        // With many workspaces the number alone says as much as a cut-off “Workspace 3”.
        if ([fitName isEqualToString:wname]
            || ![wname isEqualToString:[NSString stringWithFormat:@"Workspace %d", i + 1]])
            [fitName drawAtPoint:NSMakePoint(NSMinX(pr) + 33.0, round(NSMidY(pr) - nSz.height * 0.5))
                  withAttributes:nAttrs];

        if (countSpace > 0.0) {
            NSString *ct = [NSString stringWithFormat:@"%d", number(ws, @"windows")];
            NSRect cb = NSMakeRect(NSMaxX(pr) - 25.0, NSMidY(pr) - 9.0, 18.0, 18.0);
            ovFillStrokeRounded(cb, 9.0, [ink colorWithAlphaComponent:(dark ? 0.12 : 0.07) * alpha], nil, 0.0);
            [self label:ct box:cb color:[muted colorWithAlphaComponent:alpha] size:10.5 bold:YES];
        }
    }

    NSRect newRect = ovRect([layout objectForKey:@"new_pill_rect"]);
    BOOL isNewDrop = (dropPill == -2) && newPillEnabled;
    BOOL isNewHover = (hoverPill == -2) && newPillEnabled;
    ovFillStrokeRounded(newRect, 11.0,
                        isNewDrop ? [accent colorWithAlphaComponent:(dark ? 0.34 : 0.22) * alpha]
                                  : [ink colorWithAlphaComponent:(isNewHover ? (dark ? 0.10 : 0.06) : 0.03) * alpha],
                        isNewDrop ? [accent colorWithAlphaComponent:0.98 * alpha]
                                  : [border colorWithAlphaComponent:(newPillEnabled ? 0.85 : 0.40) * alpha],
                        isNewDrop ? 2.2 : 1.0);
    [self label:NSWidth(newRect) >= 122.0 ? @"+ New Workspace" : @"+ New"
            box:newRect
          color:[(isNewDrop ? ink : muted) colorWithAlphaComponent:(newPillEnabled ? 0.95 : 0.45) * alpha]
           size:12.0 bold:YES];

    // 2. Search pill
    NSRect search = [self lumenSearchRect];
    BOOL hasQ = [query length] || [preedit length];
    ovFillStrokeRounded(search, 12.0,
                        [rgba([state objectForKey:@"surface"]) colorWithAlphaComponent:(dark ? 0.92 : 0.96) * alpha],
                        hasQ ? [accent colorWithAlphaComponent:0.92 * alpha] : border,
                        hasQ ? 1.5 : 1.0);
    NSRect sIcon = NSMakeRect(NSMinX(search) + 12.0, round(NSMidY(search) - 8.5), 17.0, 17.0);
    LMDrawIcon(LMIconSearch, sIcon, (hasQ ? accent : muted), NO);
    NSDictionary *qAttrs = [self attributes:[(hasQ ? ink : muted) colorWithAlphaComponent:(hasQ ? 0.98 : 0.78) * alpha] size:13.0 bold:NO];
    NSRect textBox = NSMakeRect(NSMinX(search)+36, NSMinY(search),
                                NSWidth(search)-(hasQ ? 120 : 50), NSHeight(search));
    if (hasQ) drawSearchText(query, preedit, textBox, qAttrs);
    else shellText(@"Search open windows", textBox, qAttrs);
    if (hasQ) {
        NSString *cnt = [NSString stringWithFormat:@"%d %@", (int)[cards count],
                         [cards count] == 1 ? @"match" : @"matches"];
        NSDictionary *cAttrs = [self attributes:[accent colorWithAlphaComponent:0.94 * alpha] size:11.0 bold:YES];
        NSSize cSz = [cnt sizeWithAttributes:cAttrs];
        [cnt drawAtPoint:NSMakePoint(NSMaxX(search) - cSz.width - 14.0, round(NSMidY(search) - cSz.height * 0.5))
          withAttributes:cAttrs];
    }

    // 3. Tile-pair group boxes
    for (NSDictionary *gb in [layout objectForKey:@"group_boxes"]) {
        NSRect gr = NSMakeRect([[gb objectForKey:@"x"] doubleValue], [[gb objectForKey:@"y"] doubleValue],
                               [[gb objectForKey:@"w"] doubleValue], [[gb objectForKey:@"h"] doubleValue]);
        ovFillStrokeRounded(gr, 18.0,
                            [accent colorWithAlphaComponent:(dark ? 0.09 : 0.06) * alpha],
                            [accent colorWithAlphaComponent:(dark ? 0.48 : 0.36) * alpha], 1.2);
        NSString *glabel = [gb objectForKey:@"label"] ?: @"Paired";
        NSDictionary *gAttrs = [self attributes:[accent colorWithAlphaComponent:0.94 * alpha] size:11.0 bold:YES];
        NSSize gSz = [glabel sizeWithAttributes:gAttrs];
        [glabel drawAtPoint:NSMakePoint(NSMinX(gr) + 14.0, round(NSMinY(gr) + (30.0 - gSz.height) * 0.5))
             withAttributes:gAttrs];
        NSRect pinR = ovRect([gb objectForKey:@"pin_rect"]);
        if (!NSIsEmptyRect(pinR)) {
            int gid = number(gb, @"group_id");
            BOOL isPinned = number(gb, @"pinned") != 0;
            BOOL isPinHov = (hoverPinGroup == gid);
            NSColor *pBg = isPinned ? [accent colorWithAlphaComponent:(dark ? 0.28 : 0.16) * alpha]
                         : isPinHov ? [accent colorWithAlphaComponent:0.96 * alpha]
                         : [rgba([state objectForKey:@"surface"]) colorWithAlphaComponent:(dark ? 0.86 : 0.92) * alpha];
            NSColor *pFg = (isPinHov && !isPinned) ? [[NSColor whiteColor] colorWithAlphaComponent:alpha]
                                                   : [accent colorWithAlphaComponent:0.96 * alpha];
            NSColor *pBorder = isPinned ? [accent colorWithAlphaComponent:0.65 * alpha]
                             : isPinHov ? [accent colorWithAlphaComponent:0.98 * alpha]
                             : [accent colorWithAlphaComponent:(dark ? 0.62 : 0.48) * alpha];
            ovFillStrokeRounded(pinR, NSHeight(pinR) * 0.5, pBg, pBorder, 1.0);
            [self label:[gb objectForKey:@"pin_label"] ?: @"Pin Pair"
                    box:pinR color:pFg size:10.5 bold:YES];
        }
    }

    // 4. Cards (NO Close All button anywhere)
    NSArray *cardRects = [layout objectForKey:@"card_rects"];
    NSArray *closeRects = [layout objectForKey:@"close_rects"];
    if (![cards count]) {
        NSRect grid = ovRect([layout objectForKey:@"grid_rect"]);
        [self label:hasQ ? @"No matching windows" : @"No windows on this workspace"
                box:grid color:[muted colorWithAlphaComponent:0.85 * alpha] size:16.0 bold:YES];
    }
    for (int i = 0; i < (int)[cards count]; i++) {
        NSRect cr = ovRect([cardRects objectAtIndex:i]);
        NSRect xr = ovRect([closeRects objectAtIndex:i]);
        CGFloat cardAlpha = alpha * ((dragActive && dragIndex == i) ? 0.36 : 1.0);
        BOOL showClose = (i == selected || i == hoverCard || i == hoverClose);
        [self drawCardAt:cr closeRect:xr index:i item:[cards objectAtIndex:i]
                selected:(i == selected) hovered:(i == hoverCard) closeHover:(i == hoverClose)
               showClose:showClose alpha:cardAlpha];
    }

    // 5. Calm keyboard hint pill positioned cleanly above the dock
    NSString *hint = @"Enter  Open    Delete  Close window    Drag  Move to a workspace    Esc  Back";
    NSDictionary *hAttrs = [self attributes:[muted colorWithAlphaComponent:0.94 * alpha] size:11.5 bold:NO];
    NSSize hSz = [hint sizeWithAttributes:hAttrs];
    CGFloat hpW = ceil(hSz.width) + 28.0, hpH = 28.0;
    NSRect hpRect = NSMakeRect(round((NSWidth(bounds) - hpW) * 0.5), NSHeight(bounds) - 114.0, hpW, hpH);
    ovFillStrokeRounded(hpRect, 14.0,
                        [rgba([state objectForKey:@"surface"]) colorWithAlphaComponent:(dark ? 0.88 : 0.90) * alpha],
                        [border colorWithAlphaComponent:0.72 * alpha], 1.0);
    [self label:hint box:hpRect color:[muted colorWithAlphaComponent:0.94 * alpha] size:11.5 bold:NO];

    // 6. Compact floating drag ghost positioned below pointer so drop pills stay visible
    if (dragActive && dragIndex >= 0 && dragIndex < (int)[cards count]) {
        NSRect src = ovRect([cardRects objectAtIndex:dragIndex]);
        CGFloat gw = MAX(148.0, MIN(184.0, NSWidth(src) * 0.50));
        CGFloat gh = MAX(98.0, MIN(124.0, NSHeight(src) * 0.50));
        CGFloat gx = MAX(8.0, MIN(NSWidth(bounds) - gw - 8.0, dragCurrent.x - gw * 0.5));
        CGFloat gy = MAX(8.0, MIN(NSHeight(bounds) - gh - 28.0, dragCurrent.y + 20.0));
        NSRect ghost = NSMakeRect(gx, gy, gw, gh);
        [self drawCardAt:ghost closeRect:NSZeroRect index:dragIndex item:[cards objectAtIndex:dragIndex]
                selected:YES hovered:NO closeHover:NO showClose:NO alpha:0.95];
        if (dropPill == -2 || dropPill >= 0) {
            NSString *dest = dropPill == -2 ? @"Move to New Workspace"
                : [NSString stringWithFormat:@"Move to %@",
                    (dropPill < (int)[workspaces count]) ? ([[workspaces objectAtIndex:dropPill] objectForKey:@"name"] ?: @"Workspace") : @"Workspace"];
            [self drawBadge:dest x:NSMinX(ghost) + 10.0 y:NSMinY(ghost) - 24.0
                         bg:[accent colorWithAlphaComponent:0.97] fg:[NSColor whiteColor] widthOut:NULL];
        }
    }
}
- (NSString *)accessibilityLabel { return @"Spatial Overview"; }
- (BOOL)lumenAccessibilityIsGrid { return YES; }
- (BOOL)lumenAccessibilityAllowsMultipleSelection { return NO; }
- (NSArray *)lumenAccessibilityItemIDs {
    NSMutableArray *ids = [NSMutableArray array];
    for (int i = 0; i < (int)[cards count]; i++) {
        [ids addObject:[NSString stringWithFormat:@"overview-%llu",
            [[[cards objectAtIndex:i] objectForKey:@"id"] unsignedLongLongValue]]];
    }
    return ids;
}
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)index {
    if (index >= [cards count]) return @"";
    NSDictionary *item = [cards objectAtIndex:index];
    NSMutableString *label = [NSMutableString stringWithFormat:@"%@, %@, %@",
        [item objectForKey:@"title"] ?: @"",
        [item objectForKey:@"app_name"] ?: @"",
        [item objectForKey:@"workspace_name"] ?: @""];
    if (number(item, @"fullscreen")) [label appendString:@", Full Screen"];
    else if (number(item, @"minimized")) [label appendString:@", Minimized"];
    else if (number(item, @"group_id") > 0) [label appendString:@", Tiled"];
    return label;
}
- (NSRect)lumenAccessibilityFrameAtIndex:(NSUInteger)index {
    NSArray *rects = [layout objectForKey:@"card_rects"];
    return index < [rects count] ? ovRect([rects objectAtIndex:index]) : NSZeroRect;
}
- (NSIndexSet *)lumenAccessibilitySelection {
    return [cards count] ? [NSIndexSet indexSetWithIndex:selected] : [NSIndexSet indexSet];
}
- (NSUInteger)lumenAccessibilityFocusIndex { return [cards count] ? selected : NSNotFound; }
- (BOOL)lumenAccessibilitySetSelection:(NSIndexSet *)indexes {
    return [indexes count] == 1 && [self lumenAccessibilityFocusAtIndex:[indexes firstIndex]];
}
- (BOOL)lumenAccessibilityFocusAtIndex:(NSUInteger)index {
    if (index >= [cards count]) return NO;
    [self selectIndex:(int)index];
    return YES;
}
- (BOOL)lumenAccessibilityActivateAtIndex:(NSUInteger)index {
    if (index >= [cards count]) return NO;
    unsigned long long vid = [[[cards objectAtIndex:index] objectForKey:@"id"] unsignedLongLongValue];
    [self sendOverview:@"activate" index:(int)index viewId:vid create:NO extraQuery:nil];
    return YES;
}
- (void)dealloc {
    [layout release];
    [workspaces release];
    [cards release];
    [icons release];
    [query release];
    [preedit release];
    [super dealloc];
}
@end

enum { FQBtnActivity = 0, FQBtnClose = 1, FQBtnKill = 2 };
enum { FQFocusList = -1, FQFocusActivity = 0, FQFocusClose = 1, FQFocusKill = 2 };

@interface ForceQuitView : ShellDialog <LMAccessibleCollection> {
    NSArray *rows;
    NSMutableArray *rowIcons;
    NSDictionary *confirmInfo;
    NSImage *confirmIcon;
    NSRect card, listRect, buttons[3];
    LMControlMotion buttonMotion[3];
    int selected, hoverRow, focusTarget;
    CGFloat scrollY;
    BOOL lowMemory, hasActivity, confirming, dark;
    NSString *title, *subtitle, *memorySummary, *statusText;
}
@end

@implementation ForceQuitView
- (BOOL)acceptsFirstResponder { return YES; }
- (id)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    selected = 0;
    hoverRow = -1;
    focusTarget = FQFocusClose;
    return self;
}
- (void)layoutParts {
    CGFloat w = NSWidth([self bounds]);
    CGFloat h = NSHeight([self bounds]);
    card = NSMakeRect(20.0, 24.0, MAX(280.0, w - 40.0), MAX(172.0, h - 44.0));
    CGFloat padX = 22.0;
    CGFloat btnH = 36.0;
    CGFloat btnY = NSMinY(card) + 18.0;
    BOOL showAct = !confirming && hasActivity && NSWidth(card) >= 390.0;
    CGFloat killW = confirming ? 116.0 : 120.0;
    CGFloat closeW = 92.0;
    CGFloat killX = NSMaxX(card) - padX - killW;
    CGFloat closeX = killX - 10.0 - closeW;
    buttons[FQBtnKill] = NSMakeRect(killX, btnY, killW, btnH);
    buttons[FQBtnClose] = NSMakeRect(closeX, btnY, closeW, btnH);
    buttons[FQBtnActivity] = showAct
        ? NSMakeRect(NSMinX(card) + padX, btnY, 134.0, btnH)
        : NSZeroRect;

    CGFloat headerH = ([memorySummary length] && NSWidth(card) < 380.0) ? 96.0 : 76.0;
    CGFloat listTop = NSMaxY(card) - headerH;
    CGFloat listBottom = NSMaxY(buttons[FQBtnClose]) + 28.0;
    listRect = NSMakeRect(NSMinX(card) + padX, listBottom, NSWidth(card) - 2.0 * padX,
                          MAX(80.0, listTop - listBottom));
}
- (void)clampScroll {
    CGFloat rowH = 46.0;
    CGFloat contentH = (CGFloat)[rows count] * rowH;
    CGFloat maxScroll = MAX(0.0, contentH - NSHeight(listRect));
    if (scrollY < 0.0) scrollY = 0.0;
    if (scrollY > maxScroll) scrollY = maxScroll;
}
- (void)ensureSelectedVisible {
    CGFloat rowH = 46.0;
    CGFloat top = (CGFloat)selected * rowH;
    CGFloat bottom = top + rowH;
    if (top < scrollY) scrollY = top;
    else if (bottom > scrollY + NSHeight(listRect)) scrollY = bottom - NSHeight(listRect);
    [self clampScroll];
}
- (void)update:(NSDictionary *)message {
    BOOL wasConfirming = confirming;
    BOOL wasEmpty = (rows == nil);
    [super update:message];
    hover = pressed = -1;
    hoverRow = -1;
    title = [state objectForKey:@"title"] ?: @"Force Quit Applications";
    subtitle = [state objectForKey:@"subtitle"] ?: @"";
    memorySummary = [state objectForKey:@"memorySummary"] ?: @"";
    statusText = [state objectForKey:@"status"] ?: @"";
    lowMemory = number(state, @"lowMemory") != 0;
    hasActivity = number(state, @"hasActivity") != 0;
    dark = number(state, @"dark") != 0;

    [rows release];
    rows = [[state objectForKey:@"rows"] retain];
    [rowIcons release];
    rowIcons = [NSMutableArray new];
    for (NSDictionary *item in rows) {
        NSString *enc = [item objectForKey:@"image"];
        if ([enc isKindOfClass:[NSString class]] && [enc length] > 0)
            [rowIcons addObject:shellImage(enc)];
        else
            [rowIcons addObject:[NSNull null]];
    }

    NSDictionary *nextConfirm = [state objectForKey:@"confirm"];
    confirming = [nextConfirm isKindOfClass:[NSDictionary class]];
    [confirmInfo release];
    confirmInfo = confirming ? [nextConfirm retain] : nil;
    [confirmIcon release];
    confirmIcon = nil;
    if (confirming) {
        NSString *cenc = [confirmInfo objectForKey:@"image"];
        if ([cenc isKindOfClass:[NSString class]] && [cenc length] > 0)
            confirmIcon = [shellImage(cenc) retain];
    }

    int count = (int)[rows count];
    int incomingSel = number(state, @"selected");
    selected = count > 0 ? MAX(0, MIN(count - 1, incomingSel)) : 0;

    [self layoutParts];
    [self clampScroll];
    if (confirming && !wasConfirming) {
        focusTarget = FQFocusClose; // Cancel always holds initial focus on destructive confirm.
    } else if (!confirming && (wasConfirming || wasEmpty)) {
        focusTarget = FQFocusClose;
    } else if (!confirming && count == 0 && focusTarget == FQFocusKill) {
        focusTarget = FQFocusClose;
    }
}
- (NSRect)rowRectAtIndex:(int)index {
    CGFloat rowH = 46.0;
    CGFloat topY = NSMaxY(listRect) - (CGFloat)(index + 1) * rowH + scrollY;
    return NSMakeRect(NSMinX(listRect), topY, NSWidth(listRect), rowH);
}
- (int)hitRowAtPoint:(NSPoint)p {
    if (confirming || !NSPointInRect(p, listRect)) return -1;
    CGFloat offsetFromTop = NSMaxY(listRect) - p.y + scrollY;
    int idx = (int)floor(offsetFromTop / 46.0);
    return (idx >= 0 && idx < (int)[rows count]) ? idx : -1;
}
- (int)hit:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    if (!NSIsEmptyRect(buttons[FQBtnActivity]) && NSPointInRect(p, buttons[FQBtnActivity])) return FQBtnActivity;
    if (NSPointInRect(p, buttons[FQBtnClose])) return FQBtnClose;
    if (NSPointInRect(p, buttons[FQBtnKill])) {
        if (confirming || [rows count] > 0) return FQBtnKill;
        return -1;
    }
    return NSPointInRect(p, card) ? -1 : -2;
}
- (void)mouseMoved:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    int nextBtn = [self hit:event];
    int nextRow = [self hitRowAtPoint:p];
    if (hover != nextBtn || hoverRow != nextRow) {
        hover = nextBtn;
        hoverRow = nextRow;
        [self setNeedsDisplay:YES];
    }
}
- (void)mouseExited:(NSEvent *)event {
    if (hover != -1 || hoverRow != -1) {
        hover = -1;
        hoverRow = -1;
        [self setNeedsDisplay:YES];
    }
}
- (void)scrollWheel:(NSEvent *)event {
    if (confirming) return;
    CGFloat dy = [event deltaY];
    if (fabs(dy) < 0.01) return;
    scrollY -= dy * 28.0;
    [self clampScroll];
    [self setNeedsDisplay:YES];
}
- (void)activateButton:(int)btn {
    if (confirming) {
        if (btn == FQBtnKill) [self respond:@"confirm_kill" index:selected];
        else if (btn == FQBtnClose) [self respond:@"cancel" index:0];
        return;
    }
    if (btn == FQBtnClose) [self respond:@"cancel" index:0];
    else if (btn == FQBtnActivity) [self respond:@"activity" index:0];
    else if (btn == FQBtnKill && [rows count] > 0) [self respond:@"request_kill" index:selected];
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    int btn = [self hit:event];
    if (btn >= 0) {
        pressed = btn;
        focusTarget = btn;
        [self setNeedsDisplay:YES];
        return;
    }
    if (btn == -2) {
        if (!confirming) [self respond:@"cancel" index:0];
        return;
    }
    int row = [self hitRowAtPoint:p];
    if (row >= 0) {
        selected = row;
        focusTarget = FQFocusList;
        [self respond:@"select" index:selected];
        if ([event clickCount] >= 2) {
            [self respond:@"request_kill" index:selected];
        }
        [self setNeedsDisplay:YES];
    }
}
- (void)mouseDragged:(NSEvent *)event { [self mouseMoved:event]; }
- (void)mouseUp:(NSEvent *)event {
    if (pressed >= 0 && pressed == [self hit:event]) [self activateButton:pressed];
    pressed = -1;
    [self setNeedsDisplay:YES];
}
- (void)cycleFocusBackward:(BOOL)backward {
    if (confirming) {
        focusTarget = (focusTarget == FQFocusClose) ? FQFocusKill : FQFocusClose;
        return;
    }
    int order[4];
    int n = 0;
    if ([rows count] > 0) order[n++] = FQFocusList;
    if (!NSIsEmptyRect(buttons[FQBtnActivity])) order[n++] = FQFocusActivity;
    order[n++] = FQFocusClose;
    if ([rows count] > 0) order[n++] = FQFocusKill;
    int pos = 0;
    for (int i = 0; i < n; i++) {
        if (order[i] == focusTarget) { pos = i; break; }
    }
    focusTarget = order[(pos + (backward ? n - 1 : 1)) % n];
}
- (void)keyDown:(NSEvent *)event {
    NSString *chars = [event charactersIgnoringModifiers];
    if (![chars length]) return;
    unichar key = [chars characterAtIndex:0];
    BOOL shift = ([event modifierFlags] & NSShiftKeyMask) != 0;

    if (key == 27) {
        [self respond:@"cancel" index:0];
        return;
    }
    if (confirming) {
        if (key == NSTabCharacter || key == NSBackTabCharacter ||
            key == NSLeftArrowFunctionKey || key == NSRightArrowFunctionKey) {
            [self cycleFocusBackward:(key == NSBackTabCharacter || key == NSLeftArrowFunctionKey ||
                                      (key == NSTabCharacter && shift))];
            [self setNeedsDisplay:YES];
        } else if (key == NSCarriageReturnCharacter || key == NSEnterCharacter) {
            // HIG: Return never confirms a permanent loss.
            [self activateButton:FQFocusClose];
        } else if (key == ' ') {
            if (![event isARepeat]) [self activateButton:focusTarget];
        }
        return;
    }

    int count = (int)[rows count];
    if (key == NSUpArrowFunctionKey && count > 0) {
        selected = MAX(0, selected - 1);
        focusTarget = FQFocusList;
        [self ensureSelectedVisible];
        [self respond:@"select" index:selected];
        [self setNeedsDisplay:YES];
    } else if (key == NSDownArrowFunctionKey && count > 0) {
        selected = MIN(count - 1, selected + 1);
        focusTarget = FQFocusList;
        [self ensureSelectedVisible];
        [self respond:@"select" index:selected];
        [self setNeedsDisplay:YES];
    } else if (key == NSHomeFunctionKey && count > 0) {
        selected = 0;
        focusTarget = FQFocusList;
        [self ensureSelectedVisible];
        [self respond:@"select" index:selected];
        [self setNeedsDisplay:YES];
    } else if (key == NSEndFunctionKey && count > 0) {
        selected = count - 1;
        focusTarget = FQFocusList;
        [self ensureSelectedVisible];
        [self respond:@"select" index:selected];
        [self setNeedsDisplay:YES];
    } else if (key == NSTabCharacter || key == NSBackTabCharacter) {
        [self cycleFocusBackward:(key == NSBackTabCharacter || shift)];
        [self setNeedsDisplay:YES];
    } else if (key == NSLeftArrowFunctionKey || key == NSRightArrowFunctionKey) {
        if (focusTarget != FQFocusList) {
            [self cycleFocusBackward:(key == NSLeftArrowFunctionKey)];
            [self setNeedsDisplay:YES];
        }
    } else if (key == NSCarriageReturnCharacter || key == NSEnterCharacter || key == ' ') {
        if ([event isARepeat]) return;
        if (focusTarget == FQFocusList) {
            if (count > 0) [self respond:@"request_kill" index:selected];
        } else {
            [self activateButton:focusTarget];
        }
    } else if (count > 0 && key >= 33 && key < 127) {
        // Prefix jump in list mode.
        NSString *prefix = [[chars substringToIndex:1] lowercaseString];
        for (int step = 1; step <= count; step++) {
            int idx = (selected + step) % count;
            NSString *nm = [[[rows objectAtIndex:idx] objectForKey:@"name"] lowercaseString];
            if ([nm hasPrefix:prefix]) {
                selected = idx;
                focusTarget = FQFocusList;
                [self ensureSelectedVisible];
                [self respond:@"select" index:selected];
                [self setNeedsDisplay:YES];
                break;
            }
        }
    }
}
- (void)drawActionButton:(int)idx title:(NSString *)label destructive:(BOOL)destructive enabled:(BOOL)enabled {
    NSRect box = buttons[idx];
    if (NSIsEmptyRect(box)) return;
    BOOL isHover = enabled && (hover == idx);
    BOOL isPressed = enabled && (pressed == idx);
    LMControlUpdate(&buttonMotion[idx], self, enabled, isHover, isPressed, NO);
    CGFloat press = (isPressed && LMReducedMotion())
        ? 1.0 : MIN(1.25, MAX(0.0, buttonMotion[idx].press.value));
    CGFloat pillR = MIN(18.0, NSHeight(box) * 0.5);
    CGFloat radius = LMInterpolateRadius(pillR, 8.0, press);

    NSColor *fill = destructive
        ? LMRawColor(LMPaletteCurrent().criticalFill)
        : [ink colorWithAlphaComponent:enabled ? 0.09 : 0.04];
    NSBezierPath *face = dialogBox(box, radius, fill);
    if (!destructive) {
        [[ink colorWithAlphaComponent:enabled ? 0.16 : 0.09] setStroke];
        [face setLineWidth:1.0];
        [face stroke];
    }
    CGFloat wash = buttonMotion[idx].wash.value;
    if (isPressed && LMReducedMotion()) wash = LMOpacityPressed;
    else if (isHover && LMReducedMotion()) wash = LMOpacityHover;
    if (enabled && wash > 0.002) {
        dialogBox(box, radius, [(destructive ? [NSColor blackColor] : ink) colorWithAlphaComponent:wash]);
    }
    if (focusTarget == idx && enabled) {
        [accent setStroke];
        CGFloat ringR = LMInterpolateRadius(pillR + 2.0, 10.0, press);
        NSBezierPath *ring = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(box, -3.0, -3.0)
                                                             xRadius:ringR yRadius:ringR];
        [ring setLineWidth:LMStrokeFocus];
        [ring stroke];
    }
    NSColor *fg = destructive ? [NSColor whiteColor] : (enabled ? ink : [muted colorWithAlphaComponent:0.55]);
    [self label:label box:box color:fg size:13.0 bold:YES];
}
- (void)drawRect:(NSRect)rect {
    NSRectFillUsingOperation(rect, NSCompositeClear);
    [self layoutParts];
    [self plate:card radius:18.0];

    CGFloat padX = 22.0;
    CGFloat leftX = NSMinX(card) + padX;
    CGFloat innerW = NSWidth(card) - 2.0 * padX;

    if (confirming) {
        CGFloat topY = NSMaxY(card) - 26.0;
        CGFloat textX = leftX;
        if (confirmIcon) {
            NSRect iconBox = NSMakeRect(leftX, topY - 44.0, 44.0, 44.0);
            [confirmIcon drawInRect:iconBox fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1.0];
            textX = NSMaxX(iconBox) + 16.0;
        }
        CGFloat textW = NSMaxX(card) - padX - textX;
        NSString *heading = [confirmInfo objectForKey:@"heading"] ?: @"Force quit application?";
        NSString *body = [confirmInfo objectForKey:@"body"] ?: @"Unsaved changes will be lost.";
        NSString *detail = [confirmInfo objectForKey:@"detail"] ?: @"";

        NSDictionary *hAttrs = [self attributes:ink size:16.0 bold:YES];
        [LMFit(heading, textW, hAttrs) drawAtPoint:NSMakePoint(textX, topY - 22.0) withAttributes:hAttrs];
        NSDictionary *bAttrs = [self attributes:muted size:13.0 bold:NO];
        [body drawInRect:NSMakeRect(textX, topY - 62.0, textW, 34.0) withAttributes:bAttrs];

        if ([detail length] > 0) {
            NSDictionary *dAttrs = [self attributes:muted size:12.0 bold:NO];
            NSSize ds = LMMeasureTabularString(detail, dAttrs);
            CGFloat pillW = MIN(textW, ceil(ds.width) + 20.0);
            NSRect pill = NSMakeRect(textX, topY - 90.0, pillW, 24.0);
            NSBezierPath *p = dialogBox(pill, 8.0, [ink colorWithAlphaComponent:0.06]);
            [[ink colorWithAlphaComponent:0.11] setStroke];
            [p setLineWidth:1.0];
            [p stroke];
            LMDrawTabularString(LMFitTabular(detail, pillW - 16.0, dAttrs),
                                NSMakePoint(NSMinX(pill) + 10.0, round(NSMidY(pill) - ds.height * 0.5)),
                                dAttrs);
        }

        [self drawActionButton:FQBtnClose title:@"Cancel" destructive:NO enabled:YES];
        [self drawActionButton:FQBtnKill title:@"Force Quit" destructive:YES enabled:YES];
        return;
    }

    // Header: title, tabular memory badge, and subtitle.
    CGFloat topY = NSMaxY(card) - 20.0;
    CGFloat titleW = innerW;
    BOOL compactHeader = NSWidth(card) < 380.0;
    if ([memorySummary length] > 0) {
        NSDictionary *mAttrs = [self attributes:lowMemory ? LMRawColor(dark ? 0xff7b87 : 0xb3261e) : muted
                                           size:11.5 bold:lowMemory];
        NSSize ms = LMMeasureTabularString(memorySummary, mAttrs);
        CGFloat pillW = MIN(innerW, ceil(ms.width) + 18.0);
        NSRect mPill = compactHeader
            ? NSMakeRect(leftX, topY - 46.0, pillW, 22.0)
            : NSMakeRect(NSMaxX(card) - padX - pillW, topY - 22.0, pillW, 22.0);
        NSColor *mFill = lowMemory
            ? [LMRawColor(LMPaletteCurrent().criticalFill) colorWithAlphaComponent:dark ? 0.24 : 0.12]
            : [ink colorWithAlphaComponent:0.07];
        dialogBox(mPill, 11.0, mFill);
        LMDrawTabularString(LMFitTabular(memorySummary, pillW - 14.0, mAttrs),
                            NSMakePoint(NSMinX(mPill) + 9.0, round(NSMidY(mPill) - ms.height * 0.5)),
                            mAttrs);
        if (!compactHeader) titleW = MAX(100.0, NSMinX(mPill) - leftX - 10.0);
    }

    NSDictionary *tAttrs = [self attributes:ink size:15.5 bold:YES];
    [LMFit(title, titleW, tAttrs) drawAtPoint:NSMakePoint(leftX, topY - 20.0) withAttributes:tAttrs];

    NSDictionary *sAttrs = [self attributes:muted size:12.0 bold:NO];
    CGFloat subY = compactHeader ? (topY - 82.0) : (topY - 58.0);
    [subtitle drawInRect:NSMakeRect(leftX, subY, innerW, 28.0) withAttributes:sAttrs];

    // Recessed application list plate.
    NSBezierPath *well = dialogBox(listRect, 12.0, [ink colorWithAlphaComponent:dark ? 0.06 : 0.035]);
    [[ink colorWithAlphaComponent:0.12] setStroke];
    [well setLineWidth:1.0];
    [well stroke];

    if (focusTarget == FQFocusList && [rows count] > 0) {
        [accent setStroke];
        NSBezierPath *ring = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(listRect, -2.0, -2.0)
                                                             xRadius:14.0 yRadius:14.0];
        [ring setLineWidth:LMStrokeFocus];
        [ring stroke];
    }

    int count = (int)[rows count];
    if (count == 0) {
        [self label:@"No applications are running" box:listRect color:muted size:13.0 bold:NO];
    } else {
        [NSGraphicsContext saveGraphicsState];
        [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(listRect, 1.0, 1.0) xRadius:11.0 yRadius:11.0] addClip];

        CGFloat rowH = 46.0;
        NSColor *dangerInk = LMRawColor(dark ? 0xff7b87 : 0xc62828);
        NSColor *amberInk = LMRawColor(dark ? 0xffc46b : 0x9a5b00);

        for (int i = 0; i < count; i++) {
            NSRect r = [self rowRectAtIndex:i];
            if (!NSIntersectsRect(r, listRect)) continue;
            NSDictionary *item = [rows objectAtIndex:i];
            BOOL isSel = (i == selected);
            BOOL isHov = (i == hoverRow);

            NSRect hi = NSInsetRect(r, 4.0, 2.0);
            if (isSel) {
                NSBezierPath *selBox = dialogBox(hi, 9.0, [accent colorWithAlphaComponent:dark ? 0.24 : 0.14]);
                [[accent colorWithAlphaComponent:0.45] setStroke];
                [selBox setLineWidth:1.0];
                [selBox stroke];
            } else if (isHov) {
                dialogBox(hi, 9.0, [ink colorWithAlphaComponent:0.06]);
            }

            if (i < count - 1 && !isSel && i + 1 != selected) {
                [[ink colorWithAlphaComponent:0.07] setFill];
                NSRectFill(NSMakeRect(NSMinX(r) + 48.0, NSMinY(r), NSWidth(r) - 60.0, 1.0));
            }

            NSRect iconBox = NSMakeRect(NSMinX(r) + 12.0, round(NSMidY(r) - 14.0), 28.0, 28.0);
            id imgObj = (i < (int)[rowIcons count]) ? [rowIcons objectAtIndex:i] : [NSNull null];
            if (imgObj != [NSNull null]) {
                [(NSImage *)imgObj drawInRect:iconBox fromRect:NSZeroRect
                                    operation:NSCompositeSourceOver fraction:1.0];
            } else {
                dialogBox(iconBox, 7.0, [ink colorWithAlphaComponent:0.10]);
                [self label:@"#" box:iconBox color:muted size:13.0 bold:YES];
            }

            NSString *mem = [item objectForKey:@"memory"] ?: @"";
            NSDictionary *memAttrs = [self attributes:isSel ? ink : muted size:12.5 bold:isSel];
            NSSize memSize = LMMeasureTabularString(mem, memAttrs);
            CGFloat memX = NSMaxX(r) - 14.0 - ceil(memSize.width);
            LMDrawTabularString(mem, NSMakePoint(memX, round(NSMidY(r) - memSize.height * 0.5)), memAttrs);

            CGFloat nameX = NSMaxX(iconBox) + 10.0;
            CGFloat nameW = MAX(60.0, memX - nameX - 10.0);
            NSString *nm = [item objectForKey:@"name"] ?: @"Application";
            NSString *det = [item objectForKey:@"detail"] ?: @"";
            BOOL hung = number(item, @"unresponsive") != 0;
            BOOL paused = number(item, @"paused") != 0;

            NSDictionary *nAttrs = [self attributes:ink size:13.0 bold:isSel];
            if ([det length] > 0) {
                [LMFit(nm, nameW, nAttrs) drawAtPoint:NSMakePoint(nameX, NSMidY(r) + 1.0) withAttributes:nAttrs];
                NSColor *dColor = hung ? dangerInk : (paused ? amberInk : muted);
                NSDictionary *dAttrs = [self attributes:dColor size:11.0 bold:hung || paused];
                [LMFit(det, nameW, dAttrs) drawAtPoint:NSMakePoint(nameX, NSMidY(r) - 15.0) withAttributes:dAttrs];
            } else {
                NSSize ns = [nm sizeWithAttributes:nAttrs];
                [LMFit(nm, nameW, nAttrs) drawAtPoint:NSMakePoint(nameX, round(NSMidY(r) - ns.height * 0.5))
                                       withAttributes:nAttrs];
            }
        }

        // Scroll thumb when the list overflows.
        CGFloat contentH = (CGFloat)count * rowH;
        if (contentH > NSHeight(listRect) + 1.0) {
            CGFloat trackH = NSHeight(listRect) - 12.0;
            CGFloat thumbH = MAX(24.0, trackH * (NSHeight(listRect) / contentH));
            CGFloat frac = scrollY / MAX(1.0, contentH - NSHeight(listRect));
            CGFloat thumbY = NSMaxY(listRect) - 6.0 - thumbH - frac * (trackH - thumbH);
            dialogBox(NSMakeRect(NSMaxX(listRect) - 7.0, thumbY, 3.5, thumbH),
                      1.75, [ink colorWithAlphaComponent:0.28]);
        }
        [NSGraphicsContext restoreGraphicsState];
    }

    // Reserved status row (zero layout shift).
    if ([statusText length] > 0) {
        NSDictionary *stAttrs = [self attributes:muted size:11.5 bold:NO];
        [LMFit(statusText, innerW, stAttrs)
            drawAtPoint:NSMakePoint(leftX, NSMaxY(buttons[FQBtnClose]) + 7.0)
         withAttributes:stAttrs];
    }

    [self drawActionButton:FQBtnActivity title:@"Activity Monitor" destructive:NO enabled:YES];
    [self drawActionButton:FQBtnClose title:@"Close" destructive:NO enabled:YES];
    [self drawActionButton:FQBtnKill title:@"Force Quit…" destructive:NO enabled:count > 0];
}
- (NSString *)accessibilityLabel {
    return confirming ? ([confirmInfo objectForKey:@"heading"] ?: @"Force Quit Confirmation")
                      : (title ?: @"Force Quit Applications");
}
- (BOOL)lumenAccessibilityIsGrid { return NO; }
- (BOOL)lumenAccessibilityAllowsMultipleSelection { return NO; }
- (NSArray *)lumenAccessibilityItemIDs {
    NSMutableArray *ids = [NSMutableArray array];
    for (int i = 0; i < (int)[rows count]; i++) {
        NSString *k = [[rows objectAtIndex:i] objectForKey:@"key"];
        [ids addObject:k ?: [NSString stringWithFormat:@"fq-%d", i]];
    }
    return ids;
}
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)index {
    if (index >= [rows count]) return @"";
    NSDictionary *item = [rows objectAtIndex:index];
    NSString *nm = [item objectForKey:@"name"] ?: @"";
    NSString *det = [item objectForKey:@"detail"] ?: @"";
    NSString *mem = [item objectForKey:@"memory"] ?: @"";
    if ([det length] > 0) return [NSString stringWithFormat:@"%@, %@, %@", nm, det, mem];
    return [NSString stringWithFormat:@"%@, %@", nm, mem];
}
- (NSRect)lumenAccessibilityFrameAtIndex:(NSUInteger)index {
    return index < [rows count] ? [self rowRectAtIndex:(int)index] : NSZeroRect;
}
- (NSIndexSet *)lumenAccessibilitySelection {
    return [rows count] ? [NSIndexSet indexSetWithIndex:selected] : [NSIndexSet indexSet];
}
- (NSUInteger)lumenAccessibilityFocusIndex {
    return [rows count] ? (NSUInteger)selected : NSNotFound;
}
- (BOOL)lumenAccessibilitySetSelection:(NSIndexSet *)indexes {
    return [indexes count] == 1 && [self lumenAccessibilityFocusAtIndex:[indexes firstIndex]];
}
- (BOOL)lumenAccessibilityFocusAtIndex:(NSUInteger)index {
    if (index >= [rows count]) return NO;
    selected = (int)index;
    focusTarget = FQFocusList;
    [self ensureSelectedVisible];
    [self respond:@"select" index:selected];
    [self setNeedsDisplay:YES];
    return YES;
}
- (BOOL)lumenAccessibilityActivateAtIndex:(NSUInteger)index {
    if (index >= [rows count]) return NO;
    selected = (int)index;
    [self respond:@"request_kill" index:selected];
    return YES;
}
- (void)dealloc {
    [rows release];
    [rowIcons release];
    [confirmInfo release];
    [confirmIcon release];
    [super dealloc];
}
@end

@interface NativeDialogs : NSObject {
    NSMutableDictionary *windows;
    NSMutableDictionary *messages;
    NSArray *outputs;
}
- (void)receive:(NSDictionary *)message;
@end

@implementation NativeDialogs
- (id)init {
    self = [super init];
    windows = [NSMutableDictionary new];
    messages = [NSMutableDictionary new];
    return self;
}
- (void)hide:(NSString *)name {
    [[windows objectForKey:name] close];
    [windows removeObjectForKey:name];
    [messages removeObjectForKey:name];
}
- (void)syncOutputs:(NSDictionary *)walls {
    [outputs release];
    outputs = [[[walls allKeys] sortedArrayUsingSelector:@selector(compare:)] retain];
    for (NSString *key in [windows allKeys]) {
        LayerWindow *window = [windows objectForKey:key];
        if (![outputs containsObject:[window output]]) {
            if (([key isEqual:@"restore"] || [key isEqual:@"captureResume"]) && [outputs count]) {
                NSDictionary *saved = [[messages objectForKey:key] retain];
                [self hide:key];
                if (saved) {
                    [self receive:saved];
                    [saved release];
                }
                continue;
            }
            [(ShellDialog *)[window contentView] respond:@"cancel" index:0];
            [self hide:key];
        }
    }
}
- (void)receive:(NSDictionary *)message {
    NSString *name = [message objectForKey:@"name"];
    if (number(message,@"hide")) {
        [self hide:name];
        return;
    }
    [messages setObject:message forKey:name];
    NSString *output = [message objectForKey:@"output"];
    if (![outputs containsObject:output]) output = [outputs firstObject];
    BOOL overview = [name isEqual:@"overview"];
    BOOL switcher = [name isEqual:@"switcher"];
    BOOL force = [name isEqual:@"force"];
    BOOL forceQuit = [name isEqual:@"forceQuit"];
    BOOL restore = [name isEqual:@"restore"];
    NSSize size = NSMakeSize(number(message,@"width"),number(message,@"height"));
    LayerWindow *window = [windows objectForKey:name];
    if (window && (![output isEqual:[window output]] || (!overview && !NSEqualSizes([window frame].size,size)))) {
        [[windows objectForKey:name] close];
        [windows removeObjectForKey:name];
        window = nil;
    }
    BOOL created = NO;
    if (window) {
        [(ShellDialog *)[window contentView] update:message];
    } else {
        created = YES;
        Class cls = overview ? [OverviewView class]
            : (switcher ? [SwitcherView class]
            : (forceQuit ? [ForceQuitView class] : [PromptView class]));
        ShellDialog *view = [[cls alloc] initWithFrame:NSMakeRect(0,0,size.width,size.height)];
        [view update:message];
        window = [[LayerWindow alloc] initOn:output view:view
            role:overview ? @"lumenstep-overview"
                : (switcher ? @"lumenstep-switcher"
                : (forceQuit ? @"lumenstep-force-quit"
                : (restore ? @"lumenstep-session-restore" : @"lumenstep-dialog")))
            layer:restore ? Top : Overlay anchors:overview ? AllEdges : (force ? 5 : 0) zone:-1 bottom:0];
        [view release];
        if (!window) {
            if (!force && !restore)
                sendEvent([NSDictionary dictionaryWithObjectsAndKeys:@"dialog", @"kind",
                    name, @"name", [message objectForKey:@"serial"], @"serial",
                    @"cancel", @"action", [NSNumber numberWithInt:0], @"index", nil]);
            return;
        }
        [windows setObject:window forKey:name];
        [window setAcceptsMouseMovedEvents:YES];
        [window release];
    }
    if (force) [window setTop:number(message,@"top") left:number(message,@"left") keyboardOnDemand:YES];
    else if (overview) {
        if (created) [window setKeyboardActive:YES];
    } else if (!switcher) {
        [window setKeyboardActive:YES];
    }
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [outputs release];
    [messages release];
    [windows release];
    [super dealloc];
}
@end

// Floating On-Device Voice Dictation waveform pill (AppKit shell).
@interface DictationPillView : NSView {
    NSDictionary *state;
    int serial;
    int hoverBtn;   // -1 none, 0 cancel, 1 done
    int pressedBtn;
}
- (void)update:(NSDictionary *)message;
@end

@implementation DictationPillView
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (id)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    hoverBtn = pressedBtn = -1;
    return self;
}
- (void)update:(NSDictionary *)message {
    [state release];
    state = [message retain];
    serial = number(message, @"serial");
    [self setNeedsDisplay:YES];
}
- (NSRect)pillFrame {
    CGFloat bw = 440.0, bh = 84.0;
    return NSMakeRect(round((NSWidth([self bounds]) - bw) * 0.5), 6.0, bw, bh);
}
- (NSRect)cancelRect {
    NSRect pf = [self pillFrame];
    CGFloat doneW = 64.0, cancelW = 68.0, btnH = 28.0;
    return NSMakeRect(NSMaxX(pf) - 14.0 - doneW - 8.0 - cancelW, NSMinY(pf) + 11.0, cancelW, btnH);
}
- (NSRect)doneRect {
    NSRect pf = [self pillFrame];
    CGFloat doneW = 64.0, btnH = 28.0;
    return NSMakeRect(NSMaxX(pf) - 14.0 - doneW, NSMinY(pf) + 11.0, doneW, btnH);
}
- (int)hitButton:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    if (NSPointInRect(p, [self cancelRect])) return 0;
    if (number(state, @"canDone") && NSPointInRect(p, [self doneRect])) return 1;
    return -1;
}
- (void)respond:(NSString *)action {
    sendEvent([NSDictionary dictionaryWithObjectsAndKeys:
        @"dictationPill", @"kind",
        [NSNumber numberWithInt:serial], @"serial",
        action, @"action", nil]);
}
- (void)mouseMoved:(NSEvent *)event {
    int nxt = [self hitButton:event];
    if (nxt != hoverBtn) { hoverBtn = nxt; [self setNeedsDisplay:YES]; }
}
- (void)mouseExited:(NSEvent *)event {
    if (hoverBtn != -1) { hoverBtn = -1; [self setNeedsDisplay:YES]; }
}
- (void)mouseDown:(NSEvent *)event {
    pressedBtn = [self hitButton:event];
    [self setNeedsDisplay:YES];
}
- (void)mouseUp:(NSEvent *)event {
    int target = [self hitButton:event];
    int was = pressedBtn;
    pressedBtn = -1;
    [self setNeedsDisplay:YES];
    if (target == 0 && was == 0) [self respond:@"cancel"];
    else if (target == 1 && was == 1) [self respond:@"commit"];
}
- (void)keyDown:(NSEvent *)event {
    NSString *chars = [event charactersIgnoringModifiers];
    if (![chars length]) return;
    unichar key = [chars characterAtIndex:0];
    if (key == 27) [self respond:@"cancel"];
    else if (key == NSCarriageReturnCharacter || key == NSEnterCharacter) [self respond:@"commit"];
}
- (NSString *)accessibilityLabel {
    return [state objectForKey:@"accessibleLabel"] ?: @"Voice Dictation";
}
- (void)drawRect:(NSRect)dirty {
    NSRectFillUsingOperation(dirty, NSCompositeClear);
    if (!state) return;
    NSRect pf = [self pillFrame];
    CGFloat radius = 18.0;
    BOOL dark = number(state, @"dark") != 0;
    NSString *mode = [state objectForKey:@"state"] ?: @"listening";
    BOOL isMuted = [mode isEqual:@"muted"];
    BOOL isRefining = [mode isEqual:@"refining"];

    for (int i = 6; i > 0; i--) {
        NSRect sh = NSMakeRect(NSMinX(pf) - i * 0.9, NSMinY(pf) + i * 1.15, NSWidth(pf) + i * 1.8, NSHeight(pf) + i * 0.9);
        dialogBox(sh, radius + i * 0.7, [LMRawColor(0x08142a) colorWithAlphaComponent:(dark ? 0.045 : 0.025) * (7 - i) / 6.0]);
    }

    NSColor *surface = rgba([state objectForKey:@"surface"]);
    NSColor *border = rgba([state objectForKey:@"border"]);
    NSColor *ink = rgba([state objectForKey:@"ink"]);
    NSColor *muted = rgba([state objectForKey:@"muted"]);
    NSColor *accent = rgba([state objectForKey:@"accent"]);
    NSColor *success = [state objectForKey:@"success"] ? rgba([state objectForKey:@"success"]) : LMRawColor(dark ? 0x73dead : 0x126944);
    NSColor *warning = [state objectForKey:@"warning"] ? rgba([state objectForKey:@"warning"]) : LMRawColor(dark ? 0xffcb80 : 0x854600);
    NSColor *stateCol = isMuted ? warning : (isRefining ? accent : success);

    NSBezierPath *body = dialogBox(NSInsetRect(pf, 0.5, 0.5), radius, surface);
    [border setStroke];
    [body setLineWidth:1.0];
    [body stroke];

    // 7-bar live waveform well
    NSRect well = NSMakeRect(NSMinX(pf) + 14.0, NSMinY(pf) + 11.0, 52.0, 28.0);
    dialogBox(well, 9.0, [stateCol colorWithAlphaComponent:dark ? 0.16 : 0.12]);
    NSArray *levels = [state objectForKey:@"levels"];
    CGFloat barW = 3.2, barGap = 3.3;
    int barCount = 7;
    CGFloat bx0 = NSMinX(well) + (NSWidth(well) - (barCount * barW + (barCount - 1) * barGap)) * 0.5;
    for (int i = 0; i < barCount; i++) {
        double amp = (levels && i < (int)[levels count]) ? [[levels objectAtIndex:i] doubleValue] : 0.12;
        amp = MAX(0.12, MIN(1.0, amp));
        CGFloat bh = MAX(4.0, amp * 19.0);
        CGFloat by = NSMinY(well) + (NSHeight(well) - bh) * 0.5;
        dialogBox(NSMakeRect(bx0 + i * (barW + barGap), by, barW, bh), barW * 0.5,
                  [stateCol colorWithAlphaComponent:[mode isEqual:@"listening"] ? 0.96 : 0.60]);
    }

    // Status dot & label
    CGFloat dotX = NSMaxX(well) + 13.0;
    CGFloat midY = NSMinY(pf) + 25.0;
    [stateCol setFill];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(dotX - 3.6, midY - 3.6, 7.2, 7.2)] fill];

    NSFont *boldFont = overlayFont(state, 13.0, YES);
    NSFont *regFont = overlayFont(state, 12.5, NO);
    NSFont *btnFont = overlayFont(state, 12.0, YES);

    NSString *statusLabel = [state objectForKey:@"statusLabel"] ?: @"Listening…";
    NSDictionary *sAttrs = [NSDictionary dictionaryWithObjectsAndKeys:boldFont, NSFontAttributeName, ink, NSForegroundColorAttributeName, nil];
    NSString *fitStatus = LMFit(statusLabel, 134.0, sAttrs);
    NSSize sSz = [fitStatus sizeWithAttributes:sAttrs];
    [fitStatus drawAtPoint:NSMakePoint(dotX + 9.0, round(midY - sSz.height * 0.5)) withAttributes:sAttrs];

    // Tabular elapsed seconds
    NSRect cancelR = [self cancelRect];
    NSRect doneR = [self doneRect];
    NSString *elapsedText = [state objectForKey:@"elapsedText"] ?: @"0:00";
    NSDictionary *tAttrs = [NSDictionary dictionaryWithObjectsAndKeys:regFont, NSFontAttributeName, muted, NSForegroundColorAttributeName, nil];
    NSSize tSz = LMMeasureTabularString(elapsedText, tAttrs);
    LMDrawTabularString(elapsedText, NSMakePoint(round(NSMinX(cancelR) - 10.0 - tSz.width), round(midY - tSz.height * 0.5)), tAttrs);

    // Cancel button
    CGFloat cAlpha = (pressedBtn == 0) ? 0.16 : ((hoverBtn == 0) ? 0.11 : (dark ? 0.10 : 0.06));
    NSBezierPath *cPath = dialogBox(cancelR, 8.0, [ink colorWithAlphaComponent:cAlpha]);
    [[border colorWithAlphaComponent:0.72] setStroke];
    [cPath setLineWidth:1.0];
    [cPath stroke];
    NSDictionary *cAttrs = [NSDictionary dictionaryWithObjectsAndKeys:btnFont, NSFontAttributeName, ink, NSForegroundColorAttributeName, nil];
    NSSize cSz = [@"Cancel" sizeWithAttributes:cAttrs];
    [@"Cancel" drawAtPoint:NSMakePoint(round(NSMidX(cancelR) - cSz.width * 0.5), round(NSMidY(cancelR) - cSz.height * 0.5)) withAttributes:cAttrs];

    // Done button
    BOOL canDone = number(state, @"canDone") != 0;
    NSColor *dFill = canDone
        ? (pressedBtn == 1 ? [accent blendedColorWithFraction:0.14 ofColor:[NSColor blackColor]]
           : (hoverBtn == 1 ? [accent blendedColorWithFraction:0.07 ofColor:[NSColor blackColor]] : accent))
        : [ink colorWithAlphaComponent:0.08];
    dialogBox(doneR, 8.0, dFill ?: accent);
    NSColor *dInk = canDone ? [NSColor whiteColor] : [muted colorWithAlphaComponent:0.52];
    NSDictionary *dAttrs = [NSDictionary dictionaryWithObjectsAndKeys:btnFont, NSFontAttributeName, dInk, NSForegroundColorAttributeName, nil];
    NSSize dSz = [@"Done" sizeWithAttributes:dAttrs];
    [@"Done" drawAtPoint:NSMakePoint(round(NSMidX(doneR) - dSz.width * 0.5), round(NSMidY(doneR) - dSz.height * 0.5)) withAttributes:dAttrs];

    // Hairline divider + preview text
    [[ink colorWithAlphaComponent:0.10] setFill];
    NSRectFill(NSMakeRect(NSMinX(pf) + 14.0, NSMinY(pf) + 48.5, NSWidth(pf) - 28.0, 1.0));
    NSString *preview = [[state objectForKey:@"preview"] ?: @"" stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    if ([preview length]) {
        NSDictionary *pAttrs = [NSDictionary dictionaryWithObjectsAndKeys:regFont, NSFontAttributeName, isMuted ? warning : muted, NSForegroundColorAttributeName, nil];
        NSString *fitPreview = LMFit(preview, NSWidth(pf) - 32.0, pAttrs);
        NSSize pSz = [fitPreview sizeWithAttributes:pAttrs];
        [fitPreview drawAtPoint:NSMakePoint(NSMinX(pf) + 16.0, round(NSMinY(pf) + 66.0 - pSz.height * 0.5)) withAttributes:pAttrs];
    }
}
- (void)dealloc {
    [state release];
    [super dealloc];
}
@end

@interface DictationPillController : NSObject {
    LayerWindow *window;
    int serial;
}
- (void)receive:(NSDictionary *)message;
- (void)hide;
- (void)syncOutputs:(NSDictionary *)walls;
@end

@implementation DictationPillController
- (void)hide {
    if (!window) return;
    [window setKeyboardActive:NO];
    [window close];
    [window autorelease];
    window = nil;
}
- (void)syncOutputs:(NSDictionary *)walls {
    if (window && ![walls objectForKey:[window output]]) [self hide];
}
- (void)receive:(NSDictionary *)message {
    if (!number(message, @"present")) {
        [self hide];
        return;
    }
    int nextSerial = number(message, @"serial");
    NSString *output = [message objectForKey:@"output"];
    NSArray *live = [GSCurrentServer() desktopOutputs];
    if (![live count]) return;
    if (!output || ![live containsObject:output]) output = [live firstObject];
    if (window && serial == nextSerial && [output isEqual:[window output]]) {
        [(DictationPillView *)[window contentView] update:message];
        return;
    }
    [self hide];
    serial = nextSerial;
    NSSize size = NSMakeSize(MAX(200, number(message, @"width") ?: 464), MAX(72, number(message, @"height") ?: 108));
    DictationPillView *view = [[DictationPillView alloc] initWithFrame:NSMakeRect(0, 0, size.width, size.height)];
    [view update:message];
    window = [[LayerWindow alloc] initOn:output view:view role:@"lumenstep-dictation"
        layer:Overlay anchors:BottomEdge zone:-1 bottom:92];
    if (window) {
        [window setAcceptsMouseMovedEvents:YES];
        [window setTop:-1 left:0 keyboardOnDemand:NO];
    }
    [view release];
}
- (void)dealloc {
    [self hide];
    [super dealloc];
}
@end
