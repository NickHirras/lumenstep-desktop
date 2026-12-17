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
        [[state objectForKey:@"name"] isEqual:@"logout"] ? @"remember" : @"index", nil]);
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
    CGFloat scroll, goal, position, startScroll, startPosition;
    NSTimer *timer;
    double started;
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
    // Ease the ring and the strip together over 100 ms. Retarget from the
    // last drawn position when Tab repeats or the direction changes.
    double elapsed = animationTime() - started;
    double left = MAX(0, 1 - elapsed / .100);
    double weight = left * left * left;
    position = selected + (startPosition - selected) * weight;
    scroll = goal + (startScroll - goal) * weight;
    if (left == 0) [self stopAnimation];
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
    // Wrap directly from end to end instead of sweeping through unrelated apps.
    if (initial || !number(state,@"animate") || abs(selected - previous) > 1) {
        [self stopAnimation];
        position = selected;
        scroll = goal;
    } else if (selected != previous || goal != previousGoal) {
        startPosition = position;
        startScroll = scroll;
        // Paint the first step with the new title, before the first timer tick.
        started = animationTime() - 1.0/60;
        if (!timer) timer = [NSTimer scheduledTimerWithTimeInterval:1.0/60 target:self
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
    [tiles release];
    [icons release];
    [super dealloc];
}
@end

enum { DialogCancel, DialogAccept, DialogRemember };

@interface PromptView : ShellDialog {
    NSRect card, buttons[3];
    NSString *title, *body, *secondary, *primary;
    NSImage *icon;
    BOOL restore, logout, remember;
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
    focus = DialogCancel;
    restore = [[state objectForKey:@"name"] isEqual:@"restore"];
    logout = [[state objectForKey:@"name"] isEqual:@"logout"];
    if (restore) {
        card = NSMakeRect(14,18,492,58);
        buttons[DialogCancel] = NSMakeRect(385,30,106,34);
        secondary = @"Start fresh";
        title = number(state,@"checkpoint") ? @"Recovering apps after an interrupted session…" : @"Reopening your apps…";
    } else if (logout) {
        remember = number(state,@"remember");
        title = @"End this session?";
        body = @"Open apps will close. Save your changes before logging out.";
        card = NSMakeRect(20,28,430,194);
        buttons[DialogCancel] = NSMakeRect(208,48,96,34);
        buttons[DialogAccept] = NSMakeRect(314,48,112,34);
        buttons[DialogRemember] = NSMakeRect(44,98,380,26);
        secondary = @"Cancel";
        primary = @"Log out";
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
    for (int i=0; i<3; i++) if (NSPointInRect(p,buttons[i])) return i;
    return NSPointInRect(p,card) ? -1 : -2;
}
- (void)activate:(int)button {
    if (button == DialogRemember) {
        remember = !remember;
        [self setNeedsDisplay:YES];
    } else {
        [self respond:button == DialogAccept ? @"primary" : @"cancel" index:remember];
    }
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
    if (key == 27) [self activate:DialogCancel];
    else if (logout && (key == NSTabCharacter || key == NSBackTabCharacter ||
                        key == NSLeftArrowFunctionKey || key == NSRightArrowFunctionKey)) {
        BOOL back = key == NSLeftArrowFunctionKey || key == NSBackTabCharacter ||
                    ([event modifierFlags] & NSShiftKeyMask);
        focus = (focus + (back ? 2 : 1)) % 3;
        [self setNeedsDisplay:YES];
    } else if (key == NSCarriageReturnCharacter || key == NSEnterCharacter || key == ' ') {
        if (logout || restore) [self activate:focus];
        else if (key != ' ' && number(state,@"confirm") &&
                 ([event modifierFlags] & (NSCommandKeyMask | NSControlKeyMask)))
            [self activate:DialogAccept];
    }
}
- (void)button:(int)i title:(NSString *)text {
    NSRect box = buttons[i];
    BOOL active = i == DialogAccept || restore;
    NSColor *color = !active ? [ink colorWithAlphaComponent:.09] :
        (logout || restore ? accent : LMRawColor(0xc82f42));
    dialogBox(box,10,color);
    if (hover == i || pressed == i)
        dialogBox(box,10,[ink colorWithAlphaComponent:pressed == i ? .18 : .08]);
    if (logout && focus == i) {
        [accent setStroke];
        [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(box,-3,-3) xRadius:12 yRadius:12] stroke];
    }
    [self label:text box:box color:active ? [NSColor whiteColor] : ink size:13 bold:YES];
}
- (void)drawRect:(NSRect)rect {
    NSRectFillUsingOperation(rect, NSCompositeClear);
    [self plate:card radius:18];
    [self button:DialogCancel title:secondary];
    if (restore) {
        [self label:title box:NSMakeRect(25,30,350,34) color:ink size:14 bold:NO];
        return;
    }
    [self button:DialogAccept title:primary];
    if (logout) {
        NSRect check = NSMakeRect(44,102,18,18);
        NSBezierPath *border = dialogBox(check,5,remember ? accent : [ink colorWithAlphaComponent:.05]);
        [muted setStroke];
        [border stroke];
        if (remember) [self label:@"✓" box:check color:[NSColor whiteColor] size:14 bold:YES];
        [@"Reopen apps when I log back in" drawAtPoint:NSMakePoint(70,103)
            withAttributes:[self attributes:ink size:13 bold:NO]];
        if (focus == DialogRemember) {
            [accent setStroke];
            [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(check,-3,-3) xRadius:7 yRadius:7] stroke];
        }
    } else {
        [icon drawInRect:NSMakeRect(NSMinX(card)+22,NSMaxY(card)-64,44,44)
            fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1];
    }
    CGFloat x = NSMinX(card) + (logout ? 24 : 82), y = NSMaxY(card)-20;
    CGFloat width = NSMaxX(card)-x-22;
    NSDictionary *heading = [self attributes:ink size:15 bold:YES];
    [LMFit(title,width,heading) drawAtPoint:NSMakePoint(x,y-18) withAttributes:heading];
    CGFloat bottom = NSMaxY(buttons[logout ? DialogRemember : DialogAccept])+6;
    [body drawInRect:NSMakeRect(x,bottom,width,y-24-bottom)
        withAttributes:[self attributes:muted size:12.5 bold:NO]];
}
- (void)dealloc {
    [icon release];
    [super dealloc];
}
@end

@interface NativeDialogs : NSObject {
    NSMutableDictionary *windows;
    NSArray *outputs;
}
@end

@implementation NativeDialogs
- (id)init {
    self = [super init];
    windows = [NSMutableDictionary new];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(configured:)
        name:@"LayerConfigured" object:nil];
    return self;
}
- (void)configured:(NSNotification *)note {
    LayerWindow *window = [note object];
    if (window == [windows objectForKey:@"restore"])
        [(ShellDialog *)[window contentView] respond:@"shown" index:0];
}
- (void)hide:(NSString *)name {
    [[windows objectForKey:name] close];
    [windows removeObjectForKey:name];
}
- (void)syncOutputs:(NSDictionary *)walls {
    [outputs release];
    outputs = [[[walls allKeys] sortedArrayUsingSelector:@selector(compare:)] retain];
    for (NSString *key in [windows allKeys]) {
        LayerWindow *window = [windows objectForKey:key];
        if (![outputs containsObject:[window output]]) {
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
    NSString *output = [message objectForKey:@"output"];
    if (![outputs containsObject:output]) output = [outputs firstObject];
    BOOL switcher = [name isEqual:@"switcher"];
    BOOL force = [name isEqual:@"force"];
    BOOL restore = [name isEqual:@"restore"];
    NSSize size = NSMakeSize(number(message,@"width"),number(message,@"height"));
    LayerWindow *window = [windows objectForKey:name];
    if (window && (![output isEqual:[window output]] || !NSEqualSizes([window frame].size,size))) {
        [self hide:name];
        window = nil;
    }
    if (window) {
        [(ShellDialog *)[window contentView] update:message];
    } else {
        Class cls = switcher ? [SwitcherView class] : [PromptView class];
        ShellDialog *view = [[cls alloc] initWithFrame:NSMakeRect(0,0,size.width,size.height)];
        [view update:message];
        window = [[LayerWindow alloc] initOn:output view:view
            role:switcher ? @"lumenstep-switcher" : @"lumenstep-dialog"
            layer:Overlay anchors:force ? 5 : (restore ? 1 : 0) zone:-1 bottom:0];
        [windows setObject:window forKey:name];
        [window setAcceptsMouseMovedEvents:YES];
        [view release];
        [window release];
    }
    if (force) [window setTop:number(message,@"top") left:number(message,@"left") keyboardOnDemand:YES];
    else if (!switcher) {
        if (restore) [window setTop:50 left:0 keyboardOnDemand:NO];
        [window setKeyboardActive:YES];
    }
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [outputs release];
    [windows release];
    [super dealloc];
}
@end
