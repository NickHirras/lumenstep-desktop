// SPDX-License-Identifier: GPL-2.0-or-later
// Transient shell views. labwc owns Alt+Tab and window identity. Only
// selection indices and presentation serials travel back to the service.
static NSImage *dialogImage(NSDictionary *item) {
    NSData *bytes = [[NSData alloc] initWithBase64EncodedString:[item objectForKey:@"image"] options:0];
    NSImage *image = [[NSImage alloc] initWithData:bytes];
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
    NSFont *font = [NSFont fontWithName:[state objectForKey:@"font"] size:size] ?: LMFont(size,NO);
    if (bold) font = [[NSFontManager sharedFontManager] convertFont:font toHaveTrait:NSBoldFontMask];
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

enum { DialogCancel, DialogAccept };

@interface PromptView : ShellDialog {
    NSRect card, buttons[2];
    LMControlMotion buttonMotion[2];
    NSString *title, *body, *secondary, *primary;
    NSImage *icon;
    NSArray *items;
    NSMutableArray *itemIcons;
    int moreCount;
    BOOL logout, restore;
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
    [itemIcons release];
    itemIcons = nil;
    moreCount = 0;
    logout = [[state objectForKey:@"name"] isEqual:@"logout"];
    restore = [[state objectForKey:@"name"] isEqual:@"restore"];
    focus = restore ? DialogAccept : DialogCancel;
    if (restore) {
        title = [state objectForKey:@"title"];
        body = [state objectForKey:@"body"];
        secondary = [state objectForKey:@"secondary"] ?: @"Start Fresh";
        primary = [state objectForKey:@"primary"] ?: @"Restore";
        items = [[state objectForKey:@"items"] retain];
        moreCount = number(state, @"more");
        itemIcons = [NSMutableArray new];
        for (NSDictionary *item in items) {
            NSImage *img = dialogImage(item);
            [itemIcons addObject:img ?: (id)[NSNull null]];
        }
        card = NSMakeRect(20,24,420,234);
        buttons[DialogCancel] = NSMakeRect(150,44,116,36);
        buttons[DialogAccept] = NSMakeRect(278,44,138,36);
    } else if (logout) {
        title = [state objectForKey:@"title"];
        body = [state objectForKey:@"body"];
        card = NSMakeRect(20,24,420,174);
        buttons[DialogCancel] = NSMakeRect(154,44,104,36);
        buttons[DialogAccept] = NSMakeRect(270,44,146,36);
        secondary = @"Cancel";
        primary = [state objectForKey:@"primary"];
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
    for (int i=0; i<2; i++) if (NSPointInRect(p,buttons[i])) return i;
    return NSPointInRect(p,card) ? -1 : -2;
}
- (void)activate:(int)button {
    [self respond:button == DialogAccept ? @"primary" : @"cancel" index:button];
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
    BOOL modalCard = logout || restore;
    if (key == 27) [self activate:DialogCancel];
    else if (modalCard && (key == NSTabCharacter || key == NSBackTabCharacter ||
                           key == NSLeftArrowFunctionKey || key == NSRightArrowFunctionKey)) {
        focus = focus == DialogCancel ? DialogAccept : DialogCancel;
        [self setNeedsDisplay:YES];
    } else if (key == NSCarriageReturnCharacter || key == NSEnterCharacter || key == ' ') {
        if (modalCard) [self activate:focus];
        else if (key != ' ' && number(state,@"confirm") &&
                 ([event modifierFlags] & (NSCommandKeyMask | NSControlKeyMask)))
            [self activate:DialogAccept];
    }
}
- (void)button:(int)i title:(NSString *)text {
    NSRect box = buttons[i];
    BOOL isHover = (hover == i);
    BOOL isPressed = (pressed == i);
    BOOL modalCard = logout || restore;
    LMControlUpdate(&buttonMotion[i], self, YES, isHover, isPressed, NO);
    CGFloat press = (isPressed && LMReducedMotion())
        ? 1.0 : MIN(1.25, MAX(0.0, buttonMotion[i].press.value));
    CGFloat radius = LMInterpolateRadius(10.0, 7.0, press);
    BOOL active = i == DialogAccept;
    NSColor *color = !active ? [ink colorWithAlphaComponent:.09] :
        (modalCard ? accent : LMRawColor(0xc82f42));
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
    [self button:DialogCancel title:secondary];
    [self button:DialogAccept title:primary];
    if (!logout && !restore) {
        [icon drawInRect:NSMakeRect(NSMinX(card)+22,NSMaxY(card)-64,44,44)
            fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1];
    }
    CGFloat x = NSMinX(card) + ((logout || restore) ? 24 : 82), y = NSMaxY(card)-20;
    CGFloat width = NSMaxX(card)-x-22;
    NSDictionary *heading = [self attributes:ink size:15 bold:YES];
    [LMFit(title,width,heading) drawAtPoint:NSMakePoint(x,y-18) withAttributes:heading];
    if (restore) {
        [body drawInRect:NSMakeRect(x, 160, width, 54)
            withAttributes:[self attributes:muted size:12.5 bold:NO]];
        BOOL dark = number(state, @"dark");
        NSColor *badgeHalo = [(dark ? LMRawColor(0x0f1726) : [NSColor whiteColor]) colorWithAlphaComponent:.88];
        NSColor *badgeFg = dark ? LMRawColor(0x0f1726) : [NSColor whiteColor];
        NSUInteger count = [items count];
        for (NSUInteger i = 0; i < count; i++) {
            NSRect well = NSMakeRect(x + i * 58, 98, 48, 48);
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
            NSRect well = NSMakeRect(x + count * 58, 98, 48, 48);
            NSBezierPath *wellPath = dialogBox(well, 12, [ink colorWithAlphaComponent:.06]);
            [[ink colorWithAlphaComponent:.12] setStroke];
            [wellPath setLineWidth:1.0];
            [wellPath stroke];
            [self label:[NSString stringWithFormat:@"+%d", moreCount] box:well color:muted size:13 bold:YES];
        }
    } else {
        CGFloat bottom = NSMaxY(buttons[DialogAccept])+6;
        [body drawInRect:NSMakeRect(x,bottom,width,y-24-bottom)
            withAttributes:[self attributes:muted size:12.5 bold:NO]];
    }
}
- (void)dealloc {
    [items release];
    [itemIcons release];
    [icon release];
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
            if ([key isEqual:@"restore"] && [outputs count]) {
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
    BOOL switcher = [name isEqual:@"switcher"];
    BOOL force = [name isEqual:@"force"];
    BOOL restore = [name isEqual:@"restore"];
    NSSize size = NSMakeSize(number(message,@"width"),number(message,@"height"));
    LayerWindow *window = [windows objectForKey:name];
    if (window && (![output isEqual:[window output]] || !NSEqualSizes([window frame].size,size))) {
        [[windows objectForKey:name] close];
        [windows removeObjectForKey:name];
        window = nil;
    }
    if (window) {
        [(ShellDialog *)[window contentView] update:message];
    } else {
        Class cls = switcher ? [SwitcherView class] : [PromptView class];
        ShellDialog *view = [[cls alloc] initWithFrame:NSMakeRect(0,0,size.width,size.height)];
        [view update:message];
        window = [[LayerWindow alloc] initOn:output view:view
            role:switcher ? @"lumenstep-switcher" : (restore ? @"lumenstep-session-restore" : @"lumenstep-dialog")
            layer:restore ? Top : Overlay anchors:force ? 5 : 0 zone:-1 bottom:0];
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
    else if (!switcher) {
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
