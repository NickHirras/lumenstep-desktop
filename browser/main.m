// SPDX-License-Identifier: GPL-2.0-or-later
#import "LumenUtility.inc"
#import "LumenBar.inc"
#import "LumenMenu.h"
#import "Engine.h"

static LMUtilityWindow *window;
static LMBarField *location;
static LMBarButton *back, *forward, *refresh, *tab, *closeTab;
static LMBarMark *mark;
static NSTextField *status;
static NSString *committed, *failure;
static BOOL busy;
static void restoreAddress(void);

static int modifiers(NSEvent *event) {
    NSUInteger flags = [event modifierFlags];
    return ((flags & NSShiftKeyMask) ? Shift : 0) |
        ((flags & (NSControlKeyMask|NSCommandKeyMask)) ? Control : 0) |
        ((flags & NSAlternateKeyMask) ? Alt : 0);
}

@interface LMWebView : NSView {
@public
    NSBitmapImageRep *image, *overlay;
    NSRect popup;
    NSTrackingRectTag tracking;
}
@end
static LMWebView *web;

@implementation LMWebView
- (BOOL)isFlipped { return NO; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)becomeFirstResponder { engineFocus(true); return YES; }
- (void)setFrame:(NSRect)frame {
    if (tracking) [self removeTrackingRect:tracking];
    [super setFrame:frame];
    tracking = [self addTrackingRect:[self bounds] owner:self userData:NULL assumeInside:NO];
}
- (void)mouseExited:(NSEvent *)e {
    enginePointer(Leave,0,0,0,0,0,0);
    [[NSCursor arrowCursor] set];
}
- (BOOL)resignFirstResponder { engineFocus(false); return YES; }
- (NSString *)accessibilityLabel { return @"Web page"; }
- (void)drawRect:(NSRect)dirty {
    [LMColorSurfaceBg() set]; NSRectFill(dirty);
    [image drawInRect:[self bounds]];
    [overlay drawInRect:popup];
    if (image && getenv("BROWSER_TEST")) fprintf(stderr,"Draw %.6f\n",LMMotionNow());
}
- (void)pointer:(NSEvent *)event type:(enum Pointer)type clicks:(int)clicks {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    enginePointer(type,p.x,NSHeight([self bounds])-p.y,modifiers(event),clicks,
        type == Wheel ? round([event deltaX]*40) : 0,
        type == Wheel ? round([event deltaY]*40) : 0);
}
- (void)mouseDown:(NSEvent *)e {
    [window makeFirstResponder:self];
    restoreAddress();
    [self pointer:e type:Down clicks:[e clickCount]];
}
- (void)mouseUp:(NSEvent *)e { [self pointer:e type:Up clicks:[e clickCount]]; }
- (void)mouseMoved:(NSEvent *)e { [self pointer:e type:Move clicks:0]; }
- (void)mouseDragged:(NSEvent *)e { [self pointer:e type:Move clicks:1]; }
- (void)scrollWheel:(NSEvent *)e { [self pointer:e type:Wheel clicks:0]; }
- (void)key:(NSEvent *)e down:(BOOL)down {
    NSString *text = [e characters];
    if (![text length]) return;
    int c = [text characterAtIndex:0], key = toupper(c < 128 ? c : 0);
    // Chromium expects Windows virtual key codes even on Linux.
    switch (c) {
        case NSDeleteCharacter: case NSBackspaceCharacter: key = 8; c = 0; break;
        case NSDeleteFunctionKey: key = 46; c = 0; break;
        case NSUpArrowFunctionKey: key = 38; c = 0; break;
        case NSDownArrowFunctionKey: key = 40; c = 0; break;
        case NSLeftArrowFunctionKey: key = 37; c = 0; break;
        case NSRightArrowFunctionKey: key = 39; c = 0; break;
        case NSPageUpFunctionKey: key = 33; c = 0; break;
        case NSPageDownFunctionKey: key = 34; c = 0; break;
        case NSHomeFunctionKey: key = 36; c = 0; break;
        case NSEndFunctionKey: key = 35; c = 0; break;
        case NSBackTabCharacter: case NSTabCharacter: key = 9; c = 0; break;
        case NSNewlineCharacter: case NSCarriageReturnCharacter: key = c = 13; break;
        default: if (c >= 0xf700 && c <= 0xf8ff) return;
    }
    engineKey(down,modifiers(e),key,c);
}
- (void)keyDown:(NSEvent *)e { [self key:e down:YES]; }
- (void)keyUp:(NSEvent *)e { [self key:e down:NO]; }
- (void)copy:(id)sender { engineAction(Copy); }
- (void)paste:(id)sender { engineAction(Paste); }
- (void)cut:(id)sender { engineAction(Cut); }
- (void)selectAll:(id)sender { engineAction(SelectAll); }
- (void)undo:(id)sender { engineAction(Undo); }
- (void)redo:(id)sender { engineAction(Redo); }
@end

// CEF owns the source only during OnPaint. Reuse the destination between frames.
void pagePaint(const void *pixels, int w, int h, bool popup, int x, int y) {
    NSBitmapImageRep **rep = popup ? &web->overlay : &web->image;
    if (!pixels || [*rep pixelsWide] != w || [*rep pixelsHigh] != h) {
        [*rep release];
        *rep = pixels ? [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
            pixelsWide:w pixelsHigh:h bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES
            isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:w*4 bitsPerPixel:32] : nil;
    }
    if (popup) web->popup = NSMakeRect(x,NSHeight([web bounds])-y-h,w,h);
    const uint32_t *src = pixels;
    uint32_t *dst = (uint32_t *)[*rep bitmapData];
    if (dst) for (size_t i = 0; i < (size_t)w*h; i++) {
        uint32_t b = src[i];
        dst[i] = (b & 0xff00ff00) | ((b & 255)<<16) | ((b>>16)&255);
    }
    [web setNeedsDisplay:YES];
}

static void restoreAddress(void) {
    [location setStringValue:committed ?: @""];
    [status setStringValue:failure ?: @""];
}
void pageCursor(bool text, bool link) {
    NSCursor *cursor = text ? [NSCursor IBeamCursor] : link ? [NSCursor pointingHandCursor] : [NSCursor arrowCursor];
    [cursor set];
}
void pageTitle(const char *title) {
    [tab configure:@"Current tab" label:[NSString stringWithUTF8String:title]
          selected:YES palette:LMPaletteCurrent()];
    if (getenv("BROWSER_TEST")) fprintf(stderr,"Title %s\n",title);
}
void pageAddress(const char *url, bool isCommitted) {
    NSString *address = [NSString stringWithUTF8String:url];
    if (!isCommitted) {
        [failure release]; failure = nil;
        [status setStringValue:[@"Loading  " stringByAppendingString:address]];
    } else {
        [committed release]; committed = [address copy];
        if ([location currentEditor]) [status setStringValue:committed];
        else restoreAddress();
    }
}
void pageError(const char *message, const char *url) {
    [failure release];
    failure = [[NSString alloc] initWithFormat:@"%s  %s",message,url];
    [status setStringValue:failure];
    if (getenv("BROWSER_TEST")) fprintf(stderr,"Error %s\n",message);
}
void pageState(bool loading, bool canBack, bool canForward) {
    busy = loading;
    [back setEnabled:canBack]; [forward setEnabled:canForward];
    [refresh configure:busy ? @"Stop" : @"Reload" label:busy ? @"×" : @"↻"
             selected:NO palette:LMPaletteCurrent()];
    if (!busy && ![location currentEditor]) restoreAddress();
}

@interface Surface : NSView
@end
@implementation Surface
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    [LMColorHeaderBg() set]; NSRectFill(dirty);
}
@end

@interface Browser : NSObject <NSTextFieldDelegate>
@end
@implementation Browser
- (void)controlTextDidBeginEditing:(NSNotification *)note {
    [status setStringValue:committed ?: @""];
}
- (void)focus:(id)sender {
    [window makeFirstResponder:location]; [location selectText:self];
    [status setStringValue:committed ?: @""];
}
- (void)showPage:(id)sender { [window makeFirstResponder:web]; restoreAddress(); }
- (void)go:(id)sender {
    NSString *url = [[location stringValue] stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![url length]) return;
    if ([url rangeOfString:@":"].location == NSNotFound) url = [@"https://" stringByAppendingString:url];
    [self showPage:nil];
    engineLoad([url UTF8String]);
}
- (void)previous:(id)sender { engineAction(Back); }
- (void)next:(id)sender { engineAction(Forward); }
- (void)reload:(id)sender { engineAction(busy ? Stop : Reload); }
- (void)pump:(NSTimer *)timer { enginePump(); }
- (void)windowDidResize:(NSNotification *)note {
    NSRect r = [[window contentView] bounds];
    CGFloat w = NSWidth(r), h = NSHeight(r);
    CGFloat gap = LMSpace2, size = LMSizeTarget;
    CGFloat top = LMHeaderClass() ? LMSizeHeader : 0;
    BOOL compact = w < LMLayoutNavigationInitial + LMLayoutDetailMin + LMSizeHeader;
    CGFloat y = compact ? top + gap : gap;
    CGFloat x = compact || !top ? gap : LMLayoutNavigationInitial;
    [back setFrame:NSMakeRect(x,y,size,size)]; x += size + LMSpace1;
    [forward setFrame:NSMakeRect(x,y,size,size)]; x += size + LMSpace1;
    [refresh setFrame:NSMakeRect(x,y,size,size)]; x += size + gap;
    [location setFrame:NSMakeRect(x,y,w-x-(compact ? gap : LMSpace10),size)];
    y += size + gap;
    [tab setFrame:NSMakeRect(gap,y,w-2*gap-size,size)];
    [closeTab setFrame:NSMakeRect(w-gap-size,y,size,size)];
    [mark setFrame:[tab frame]];
    [mark selectRect:[mark bounds] color:LMPaletteCurrent().accentText animated:NO];
    y += size;
    [status setFrame:NSMakeRect(gap,h-LMSpace6,w-2*gap,LMSpace5)];
    [web setFrame:NSMakeRect(0,y,w,h-y-LMSpace6)];
    if (getenv("BROWSER_TEST")) fprintf(stderr,"Viewport %.0fx%.0f\n",NSWidth([web bounds]),NSHeight([web bounds]));
    engineResize(NSWidth([web bounds]),NSHeight([web bounds]));
}
- (LMBarButton *)button:(NSString *)name text:(NSString *)text action:(SEL)action {
    LMBarButton *b = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [b configure:name label:text selected:NO palette:LMPaletteCurrent()];
    [b setTarget:self]; [b setAction:action];
    [[window contentView] addSubview:b];
    return b;
}
- (void)appearance:(NSNotification *)note {
    LMPalette p = LMPaletteCurrent();
    for (id control in [[window contentView] subviews]) {
        if ([control isKindOfClass:[LMBarButton class]])
            [control configure:[control command] label:[control title] selected:control == tab palette:p];
    }
    [location setBackgroundColor:LMColorSurfaceBg()];
    [location setTextColor:LMColorInk()];
    [status setTextColor:LMColorMuted()];
    [mark selectRect:[mark bounds] color:p.accentText animated:NO];
    [[window contentView] setNeedsDisplay:YES];
    engineAppearance(p.dark);
}
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    NSMenu *menu = LMUtilityMenu(@"Browser",@"Navigate",YES);
    [[menu addItemWithTitle:@"Open Location…" action:@selector(focus:) keyEquivalent:@"l"] setTarget:self];
    [[menu addItemWithTitle:@"Back" action:@selector(previous:) keyEquivalent:@""] setTarget:self];
    [[menu addItemWithTitle:@"Forward" action:@selector(next:) keyEquivalent:@""] setTarget:self];
    [[menu addItemWithTitle:@"Reload" action:@selector(reload:) keyEquivalent:@"r"] setTarget:self];
    window = [[LMUtilityWindow alloc] initWithContentRect:NSMakeRect(0,0,1040,720)
        styleMask:NSTitledWindowMask|NSClosableWindowMask|NSMiniaturizableWindowMask|NSResizableWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    [window setTitle:@"Browser"]; [window setReleasedWhenClosed:NO];
    [window setContentMinSize:NSMakeSize(LMLayoutCompactMin,LMLayoutDetailMin)];
    [window setAcceptsMouseMovedEvents:YES];
    Surface *surface = [[[Surface alloc] initWithFrame:[[window contentView] bounds]] autorelease];
    [window setContentView:surface];
    if (LMHeaderClass()) [LMHeaderClass() attachTo:surface title:@"Browser" menuX:0];
    back = [self button:@"Back" text:@"←" action:@selector(previous:)];
    forward = [self button:@"Forward" text:@"→" action:@selector(next:)];
    refresh = [self button:@"Reload" text:@"↻" action:@selector(reload:)];
    location = [[[LMBarField alloc] initWithFrame:NSZeroRect] autorelease];
    [location setToolTip:@"Address"]; [[location cell] setScrollable:YES];
    [location setDelegate:self];
    [location setTarget:self]; [location setAction:@selector(go:)];
    [surface addSubview:location];
    tab = [self button:@"Current tab" text:@"New Page" action:@selector(showPage:)];
    [tab setTabDirty:NO];
    closeTab = [self button:@"Close tab" text:@"×" action:@selector(performClose:)];
    [closeTab setTarget:window];
    mark = [[[LMBarMark alloc] initWithFrame:NSZeroRect] autorelease];
    [surface addSubview:mark];
    status = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
    [status setBezeled:NO]; [status setEditable:NO]; [status setBordered:NO]; [status setDrawsBackground:NO];
    [status setFont:LMFont(LMTypeLabelSize,NO)];
    [surface addSubview:status];
    web = [[LMWebView alloc] initWithFrame:NSZeroRect];
    [surface addSubview:web];
    [window setDelegate:self]; [self windowDidResize:nil];
    [window center]; [window makeKeyAndOrderFront:self];
    if (!engineOpen(getenv("BROWSER_TEST") ? "http://127.0.0.1:8765/" : "https://lumenstep.org/apps/")) {
        fprintf(stderr,"Could not create browser\n"); [NSApp terminate:nil]; return;
    }
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(appearance:)
        name:LMAppearanceDidChangeNotification object:nil];
    [self appearance:nil];
    [self showPage:nil];
    [NSTimer scheduledTimerWithTimeInterval:0.01 target:self selector:@selector(pump:)
        userInfo:nil repeats:YES];
}
- (void)applicationWillTerminate:(NSNotification *)note {
    engineShutdown();
    fprintf(stderr,"CEF shutdown complete\n");
}
@end

@interface BrowserApplication : NSApplication
@end
@implementation BrowserApplication
- (void)sendEvent:(NSEvent *)event {
    if ([event type] == NSKeyDown && window) {
        NSString *key = [[event charactersIgnoringModifiers] lowercaseString];
        int mods = modifiers(event);
        unichar c = [key length] ? [key characterAtIndex:0] : 0;
        Browser *owner = [self delegate];
        if (c == NSF6FunctionKey) {
            if ([location currentEditor]) [owner showPage:self]; else [owner focus:self];
            return;
        }
        if (mods == Control && c == 'l') { [owner focus:self]; return; }
        if (mods == Control && c == 'r') { [owner reload:self]; return; }
        if (mods == Control && c == 'w') { [window performClose:self]; return; }
        if (mods == Control && c == 'q') { [self terminate:self]; return; }
        if (c == 27 && (busy || [location currentEditor])) {
            if (busy) engineAction(Stop);
            [owner showPage:self]; return;
        }
        if (mods == Alt && ![location currentEditor]) {
            if (c == NSLeftArrowFunctionKey) { engineAction(Back); return; }
            if (c == NSRightArrowFunctionKey) { engineAction(Forward); return; }
        }
    }
    [super sendEvent:event];
}
@end

int main(int argc, char **argv) {
    int result = engineStart(argc,argv);
    if (result >= 0) return result;
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [BrowserApplication sharedApplication];
    Browser *delegate = [Browser new];
    [NSApp setDelegate:delegate];
    [NSApp run];
    [pool drain];
    return 0;
}
