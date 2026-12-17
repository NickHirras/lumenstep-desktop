// SPDX-License-Identifier: GPL-2.0-or-later
#import "../kit/LumenKit.h"
#import <GNUstepGUI/GSDisplayServer.h>
#include <sys/socket.h>

// The inherited socket carries events only. App identifiers are opaque keys
// resolved by the service, never commands supplied by the view.
static void sendEvent(NSDictionary *event) {
    NSData *json = [NSJSONSerialization dataWithJSONObject:event options:0 error:NULL];
    if (!json || send(0, [json bytes], [json length], MSG_NOSIGNAL | MSG_DONTWAIT) != [json length]
        || send(0, "\n", 1, MSG_NOSIGNAL | MSG_DONTWAIT) != 1) exit(1);
}

static int number(NSDictionary *message, NSString *key) {
    return [[message objectForKey:key] intValue];
}

@interface GSDisplayServer (DesktopLayers)
- (NSArray *)desktopOutputs;
- (BOOL)setDesktopLayer:(unsigned)layer forWindow:(int)win output:(NSString *)name
              namespace:(NSString *)space anchors:(unsigned)anchors
                   size:(NSSize)size zone:(int)zone bottom:(int)margin
           clickThrough:(BOOL)pass;
@end

enum { Background = 0, Top = 2, Overlay = 3, BottomEdge = 2, AllEdges = 15 };

@interface LayerWindow : NSWindow {
    NSString *output;
    NSSize configured;
}
- (id)initOn:(NSString *)name view:(NSView *)view role:(NSString *)role
       layer:(unsigned)layer anchors:(unsigned)anchors zone:(int)zone bottom:(int)margin;
- (NSString *)output;
@end

@implementation LayerWindow
- (id)initOn:(NSString *)name view:(NSView *)view role:(NSString *)role
       layer:(unsigned)layer anchors:(unsigned)anchors zone:(int)zone bottom:(int)margin {
    self = [super initWithContentRect:[view frame] styleMask:NSBorderlessWindowMask
                             backing:NSBackingStoreBuffered defer:NO];
    if (!self) return nil;
    output = [name copy];
    [self setReleasedWhenClosed:NO];
    [self setOpaque:NO];
    [self setBackgroundColor:[NSColor clearColor]];
    [self setContentView:view];
    NSSize size = anchors == AllEdges ? NSZeroSize : [view bounds].size;
    if (![GSCurrentServer() setDesktopLayer:layer forWindow:[self windowNumber] output:name
          namespace:role anchors:anchors size:size zone:zone bottom:margin
          clickThrough:![role isEqual:@"lumenstep-dock"]]) {
        NSLog(@"Cannot assign %@ on %@", role, name);
        exit(1);
    }
    [self orderFront:nil];
    return self;
}
- (NSString *)output { return output; }
- (void)sendEvent:(NSEvent *)event {
    // These panels never become key. Route pointer tracking to their view.
    if ([self acceptsMouseMovedEvents]) {
        switch ([event type]) {
            case NSMouseEntered:
            case NSMouseMoved: [[self contentView] mouseMoved:event]; return;
            case NSMouseExited: [[self contentView] mouseExited:event]; return;
            default: break;
        }
    }
    [super sendEvent:event];
}
- (BOOL)canBecomeKeyWindow { return NO; }
- (BOOL)canBecomeMainWindow { return NO; }
- (void)layerConfigured:(NSSize)size {
    if (NSEqualSizes(configured, size)) return;
    configured = size;
    if (!NSEqualSizes([self frame].size, size)) [self setContentSize:size];
    [self display];
    [[NSNotificationCenter defaultCenter] postNotificationName:@"LayerConfigured" object:self];
}
- (void)layerClosed {
    [self performSelector:@selector(close) withObject:nil afterDelay:0];
}
- (void)dealloc {
    [output release];
    [super dealloc];
}
@end

@interface Wallpaper : NSView {
    NSImage *image;
}
- (void)setImage:(NSImage *)value;
@end
@implementation Wallpaper
- (void)setImage:(NSImage *)value {
    [image release];
    image = [value retain];
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)rect {
    [LMRawColor(0x122768) set];
    NSRectFill(rect);
    [image drawInRect:[self bounds] fromRect:NSZeroRect operation:NSCompositeCopy fraction:1];
}
- (void)dealloc {
    [image release];
    [super dealloc];
}
@end

static void centered(NSString *text, NSRect bounds, CGFloat size) {
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(size, YES), NSFontAttributeName, [NSColor whiteColor], NSForegroundColorAttributeName, nil];
    NSSize measured = [text sizeWithAttributes:attrs];
    [text drawAtPoint:NSMakePoint(round(NSMidX(bounds)-measured.width/2),
                                   round(NSMidY(bounds)-measured.height/2)) withAttributes:attrs];
}

@interface DisplayBadge : NSView {
    NSNumber *index;
}
- (id)initWithNumber:(NSNumber *)value;
@end
@implementation DisplayBadge
- (id)initWithNumber:(NSNumber *)value {
    self = [super initWithFrame:NSMakeRect(0,0,190,124)];
    index = [value retain];
    return self;
}
- (void)drawRect:(NSRect)rect {
    [[LMRawColor(0x0e1d3a) colorWithAlphaComponent:.91] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:[self bounds] xRadius:18 yRadius:18] fill];
    centered([index stringValue], NSMakeRect(0,39,190,74), 54);
    centered([(LayerWindow *)[self window] output], NSMakeRect(0,15,190,26), 15);
}
- (void)dealloc {
    [index release];
    [super dealloc];
}
@end

static NSColor *rgba(NSArray *values) {
    return [NSColor colorWithCalibratedRed:[[values objectAtIndex:0] doubleValue]/255
        green:[[values objectAtIndex:1] doubleValue]/255 blue:[[values objectAtIndex:2] doubleValue]/255
        alpha:[[values objectAtIndex:3] doubleValue]];
}

@interface MediaPill : NSView {
    NSDictionary *state;
    NSImage *icon;
}
- (id)initWithState:(NSDictionary *)message;
@end
@implementation MediaPill
- (id)initWithState:(NSDictionary *)message {
    self = [super initWithFrame:NSMakeRect(0,0,284,74)];
    state = [message retain];
    icon = [[NSImage alloc] initWithData:[message objectForKey:@"data"]];
    return self;
}
- (void)drawRect:(NSRect)rect {
    NSBezierPath *body = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect([self bounds],.5,.5)
                                                         xRadius:23 yRadius:23];
    [[rgba([state objectForKey:@"surface"]) colorWithAlphaComponent:.95] setFill];
    [body fill];
    [rgba([state objectForKey:@"border"]) setStroke];
    [body stroke];
    [icon drawInRect:NSMakeRect(18,21,32,32) fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1];
    NSColor *ink = rgba([state objectForKey:@"ink"]);
    NSColor *muted = rgba([state objectForKey:@"muted"]);
    NSString *family = [state objectForKey:@"font"];
    NSDictionary *small = [NSDictionary dictionaryWithObjectsAndKeys:
        [NSFont fontWithName:family size:12] ?: LMFont(12,NO), NSFontAttributeName,
        muted, NSForegroundColorAttributeName, nil];
    NSDictionary *bold = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(13,YES), NSFontAttributeName, ink, NSForegroundColorAttributeName, nil];
    NSString *value = [state objectForKey:@"value"];
    CGFloat w = ceil([value sizeWithAttributes:small].width);
    [value drawAtPoint:NSMakePoint(266-w,41) withAttributes:small];
    [LMFit([state objectForKey:@"title"], 194-w, bold) drawAtPoint:NSMakePoint(64,40) withAttributes:bold];
    NSNumber *level = [state objectForKey:@"level"];
    if ((id)level == [NSNull null]) {
        [LMFit([state objectForKey:@"subtitle"], 202, small) drawAtPoint:NSMakePoint(64,16) withAttributes:small];
    } else {
        NSRect track = NSMakeRect(64,19,202,7);
        [[ink colorWithAlphaComponent:.14] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:track xRadius:3.5 yRadius:3.5] fill];
        if ([level doubleValue] > 0) {
            track.size.width = MAX(7, round(202*MIN(1, [level doubleValue])));
            [rgba([state objectForKey:@"accent"]) setFill];
            [[NSBezierPath bezierPathWithRoundedRect:track xRadius:3.5 yRadius:3.5] fill];
        }
    }
}
- (void)dealloc {
    [state release];
    [icon release];
    [super dealloc];
}
@end

@interface DockTip : NSView {
    NSString *title;
    CGFloat center;
}
- (id)initWithTitle:(NSString *)text center:(CGFloat)x width:(CGFloat)width;
@end
@implementation DockTip
- (id)initWithTitle:(NSString *)text center:(CGFloat)x width:(CGFloat)width {
    self = [super initWithFrame:NSMakeRect(0,0,width,32)];
    title = [text copy];
    center = x;
    return self;
}
- (void)drawRect:(NSRect)rect {
    NSDictionary *attrs = [NSDictionary dictionaryWithObject:LMFont(13, YES) forKey:NSFontAttributeName];
    CGFloat available = self.bounds.size.width;
    NSString *label = LMFit(title, MIN(280, available-24), attrs);
    CGFloat width = ceil([label sizeWithAttributes:attrs].width)+24;
    NSRect box = NSMakeRect(MAX(0, MIN(available-width, round(center-width/2))), 0, width, 32);
    [[LMRawColor(0x101c36) colorWithAlphaComponent:.95] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:box xRadius:10 yRadius:10] fill];
    centered(label, box, 13);
}
- (void)dealloc {
    [title release];
    [super dealloc];
}
@end

@interface Dock : NSView {
    NSDictionary *state;
    NSMutableArray *images;
    int size, pinned, hover, pressed;
    BOOL separated;
    LayerWindow *tip;
}
- (id)initWithState:(NSDictionary *)message width:(CGFloat)width;
@end
@implementation Dock
- (id)initWithState:(NSDictionary *)message width:(CGFloat)width {
    NSArray *tiles = [message objectForKey:@"tiles"];
    int count = [tiles count];
    pinned = number(message, @"pinned");
    separated = count > pinned;
    int gap = separated ? 13 : 0;
    size = MIN(number(message, @"size"), MAX(16, (int)(width-40-gap)/MAX(1,count)-14));
    self = [super initWithFrame:NSMakeRect(0,0,16+count*(size+14)+gap,size+26)];
    state = [message retain];
    images = [NSMutableArray new];
    for (NSDictionary *tile in tiles) {
        NSData *data = [[NSData alloc] initWithBase64EncodedString:[tile objectForKey:@"image"] options:0];
        NSImage *icon = [[NSImage alloc] initWithData:data];
        [images addObject:icon];
        [icon release];
        [data release];
    }
    hover = pressed = -1;
    return self;
}
- (BOOL)dodge { return number(state, @"dodge") != 0; }
- (NSRect)slot:(int)i {
    return NSMakeRect(9+i*(size+14)+(i>=pinned ? 13 : 0), 5, size+12, size+16);
}
- (int)hit:(NSEvent *)event {
    NSPoint point = [self convertPoint:[event locationInWindow] fromView:nil];
    for (int i=0; i<[images count]; i++)
        if (NSPointInRect(point, [self slot:i])) return i;
    return -1;
}
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (void)hideTip {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(showTip) object:nil];
    [tip close];
    [tip release];
    tip = nil;
}
- (void)showTip {
    if (hover < 0 || ![[self window] isVisible]) return;
    NSDictionary *tile = [[state objectForKey:@"tiles"] objectAtIndex:hover];
    DockTip *view = [[DockTip alloc] initWithTitle:[tile objectForKey:@"title"]
        center:NSMidX([self slot:hover]) width:[self bounds].size.width];
    tip = [[LayerWindow alloc] initOn:[(LayerWindow *)[self window] output] view:view
        role:@"lumenstep-tooltip" layer:Overlay anchors:BottomEdge zone:-1 bottom:[self bounds].size.height+21];
    [view release];
}
- (void)viewWillMoveToWindow:(NSWindow *)window {
    [self hideTip];
    [super viewWillMoveToWindow:window];
}
- (void)mouseMoved:(NSEvent *)event {
    int next = [self hit:event];
    if (next != hover) {
        [self hideTip];
        hover = next;
        if (hover >= 0) [self performSelector:@selector(showTip) withObject:nil afterDelay:.45];
        [self setNeedsDisplay:YES];
    }
}
- (void)mouseExited:(NSEvent *)event {
    [self hideTip];
    hover = -1;
    [self setNeedsDisplay:YES];
}
- (void)mouseDown:(NSEvent *)event {
    [self hideTip];
    pressed = [self hit:event];
}
- (void)mouseUp:(NSEvent *)event {
    if (pressed >= 0 && pressed == [self hit:event]) {
        NSDictionary *tile = [[state objectForKey:@"tiles"] objectAtIndex:pressed];
        sendEvent([NSDictionary dictionaryWithObjectsAndKeys:@"activate", @"kind",
                   [tile objectForKey:@"key"], @"key", nil]);
    }
    pressed = -1;
}
- (void)drawRect:(NSRect)rect {
    NSRectFillUsingOperation(rect, NSCompositeClear);
    NSBezierPath *plate = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect([self bounds],.5,.5)
                                                          xRadius:23 yRadius:23];
    [rgba([state objectForKey:@"fill"]) setFill];
    [plate fill];
    [rgba([state objectForKey:@"border"]) setStroke];
    [plate stroke];
    if (separated) {
        CGFloat x = NSMinX([self slot:pinned])-7.5;
        [NSBezierPath strokeLineFromPoint:NSMakePoint(x,16) toPoint:NSMakePoint(x,size+10)];
    }
    for (int i=0; i<[images count]; i++) {
        NSRect slot = [self slot:i];
        if (i == hover) {
            [[NSColor colorWithCalibratedWhite:1 alpha:number(state, @"dark") ? .16 : .19] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:slot xRadius:15 yRadius:15] fill];
        }
        [[images objectAtIndex:i] drawInRect:NSInsetRect(slot,6,8) fromRect:NSZeroRect
                                   operation:NSCompositeSourceOver fraction:1];
        if (number([[state objectForKey:@"tiles"] objectAtIndex:i], @"running")) {
            NSRect dot = NSMakeRect(NSMidX(slot)-3,5,6,6);
            [[NSColor colorWithCalibratedWhite:0 alpha:.28] setFill];
            [[NSBezierPath bezierPathWithOvalInRect:dot] fill];
            [[NSColor whiteColor] setFill];
            [[NSBezierPath bezierPathWithOvalInRect:NSInsetRect(dot,.6,.6)] fill];
        }
    }
}
- (void)dealloc {
    [state release];
    [self hideTip];
    [images release];
    [super dealloc];
}
@end

@interface Shell : NSObject {
    NSMutableDictionary *walls, *docks, *badges;
    NSDictionary *dockState;
    LayerWindow *osd;
}
@end
@implementation Shell
- (void)showDock:(NSString *)name {
    if (!dockState) return;
    LayerWindow *wall = [walls objectForKey:name];
    if (!wall || [wall frame].size.width < 3) return;
    Dock *view = [[Dock alloc] initWithState:dockState width:[wall frame].size.width];
    BOOL dodge = number(dockState, @"dodge");
    // labwc adds the bottom margin to the positive exclusive zone.
    int zone = dodge ? -1 : [view frame].size.height;
    LayerWindow *current = [docks objectForKey:name];
    if (current && NSEqualSizes([current frame].size, [view frame].size) &&
        [(Dock *)[current contentView] dodge] == dodge) {
        [current setContentView:view];
        [current display];
        [view release];
        return;
    }
    [current close];
    LayerWindow *dock = [[LayerWindow alloc] initOn:name view:view role:@"lumenstep-dock"
        layer:dodge ? Overlay : Top anchors:BottomEdge zone:zone bottom:13];
    [dock setAcceptsMouseMovedEvents:YES];
    [docks setObject:dock forKey:name];
    [dock release];
    [view release];
}
- (void)configured:(NSNotification *)note {
    LayerWindow *window = [note object];
    if (![[window contentView] isKindOfClass:[Wallpaper class]]) return;
    NSSize size = [window frame].size;
    sendEvent([NSDictionary dictionaryWithObjectsAndKeys:@"size", @"kind", [window output], @"output",
        [NSNumber numberWithInt:size.width], @"width", [NSNumber numberWithInt:size.height], @"height", nil]);
    [self performSelector:@selector(showDock:) withObject:[window output] afterDelay:0];
}
- (void)syncOutputs {
    NSArray *outputs = [GSCurrentServer() desktopOutputs];
    for (NSString *name in [walls allKeys]) {
        if (![outputs containsObject:name]) {
            for (NSMutableDictionary *table in [NSArray arrayWithObjects:walls, docks, badges, nil]) {
                [[table objectForKey:name] close];
                [table removeObjectForKey:name];
            }
            sendEvent([NSDictionary dictionaryWithObjectsAndKeys:@"removed", @"kind", name, @"output", nil]);
        }
    }
    for (NSString *name in outputs) {
        if ([walls objectForKey:name]) continue;
        Wallpaper *wall = [[Wallpaper alloc] initWithFrame:NSMakeRect(0,0,2,2)];
        LayerWindow *win = [[LayerWindow alloc] initOn:name view:wall role:@"lumenstep-background"
                                                layer:Background anchors:AllEdges zone:-1 bottom:0];
        [walls setObject:win forKey:name];
        [win release];
        [wall release];
    }
}
- (void)outputsChanged:(NSNotification *)note {
    [self performSelector:@selector(syncOutputs) withObject:nil afterDelay:0];
}
- (void)hideBadges {
    for (LayerWindow *badge in [badges allValues]) [badge close];
    [badges removeAllObjects];
}
- (void)identify:(NSDictionary *)numbers {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hideBadges) object:nil];
    [self hideBadges];
    for (NSString *name in walls) {
        NSNumber *value = [numbers objectForKey:name];
        if (!value) continue;
        DisplayBadge *badge = [[DisplayBadge alloc] initWithNumber:value];
        LayerWindow *win = [[LayerWindow alloc] initOn:name view:badge role:@"lumenstep-identify"
            layer:Overlay anchors:0 zone:-1 bottom:0];
        [badges setObject:win forKey:name];
        [win release];
        [badge release];
    }
    [self performSelector:@selector(hideBadges) withObject:nil afterDelay:3];
}
- (void)hideOSD {
    [osd close];
    [osd release];
    osd = nil;
}
- (void)showOSD:(NSDictionary *)message {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hideOSD) object:nil];
    MediaPill *view = [[MediaPill alloc] initWithState:message];
    if (osd && [osd isVisible]) {
        [osd setContentView:view];
        [osd display];
    } else {
        [self hideOSD];
        osd = [[LayerWindow alloc] initOn:nil view:view role:@"lumenstep-osd"
            layer:Overlay anchors:BottomEdge zone:-1 bottom:104];
    }
    [view release];
    [self performSelector:@selector(hideOSD) withObject:nil afterDelay:number(message, @"timeout")/1000.0];
}
- (void)receive:(NSDictionary *)message {
    NSString *kind = [message objectForKey:@"kind"];
    if ([kind isEqual:@"ping"]) {
        sendEvent([NSDictionary dictionaryWithObject:@"pong" forKey:@"kind"]);
    } else if ([kind isEqual:@"wallpaper"]) {
        LayerWindow *wall = [walls objectForKey:[message objectForKey:@"output"]];
        if (!wall || !NSEqualSizes([wall frame].size,
                NSMakeSize(number(message, @"width"), number(message, @"height")))) return;
        NSImage *image = [[NSImage alloc] initWithData:[message objectForKey:@"data"]];
        if (!image) exit(1);
        [(Wallpaper *)[wall contentView] setImage:image];
        [image release];
    } else if ([kind isEqual:@"dock"]) {
        [dockState release];
        dockState = [message retain];
        for (NSString *name in walls) [self showDock:name];
    } else if ([kind isEqual:@"osd"]) {
        [self showOSD:message];
    } else if ([kind isEqual:@"identify"]) {
        [self identify:[message objectForKey:@"numbers"]];
    }
}
// JSON lines followed by exactly 'length' bytes of artwork. Keep framing
// and blocking I/O off AppKit's event thread. EOF means the owner exited.
- (void)listen {
    char *line = NULL;
    size_t capacity = 0;
    ssize_t n;
    while ((n = getline(&line, &capacity, stdin)) > 0) {
        NSAutoreleasePool *pool = [NSAutoreleasePool new];
        NSData *json = [NSData dataWithBytesNoCopy:line length:n freeWhenDone:NO];
        NSMutableDictionary *message = [NSJSONSerialization JSONObjectWithData:json
            options:NSJSONReadingMutableContainers error:NULL];
        int length = number(message, @"length");
        if (!message || length < 0 || length > 192*1024*1024) exit(1);
        if (length) {
            NSMutableData *data = [NSMutableData dataWithLength:length];
            if (fread([data mutableBytes], 1, length, stdin) != length) exit(1);
            [message setObject:data forKey:@"data"];
        }
        [self performSelectorOnMainThread:@selector(receive:) withObject:message waitUntilDone:YES];
        [pool drain];
    }
    _exit(0);
}
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    if (![GSCurrentServer() respondsToSelector:@selector(desktopOutputs)] ||
        ![[GSCurrentServer() desktopOutputs] count]) exit(1);
    walls = [NSMutableDictionary new];
    docks = [NSMutableDictionary new];
    badges = [NSMutableDictionary new];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(outputsChanged:)
        name:@"GSDesktopOutputsChanged" object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(configured:)
        name:@"LayerConfigured" object:nil];
    [self syncOutputs];
    [NSThread detachNewThreadSelector:@selector(listen) toTarget:self withObject:nil];
}
@end

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    setenv("LUMEN_LAYER_CLIENT", "1", 1);
    [NSApplication sharedApplication];
    Shell *shell = [Shell new];
    [NSApp setDelegate:shell];
    [NSApp run];
    [shell release];
    [pool drain];
    return 0;
}
