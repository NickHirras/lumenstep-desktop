// SPDX-License-Identifier: GPL-2.0-or-later
#import "LumenUtility.inc"
#import "LumenTabSidebar.inc"
#import "LumenMenu.h"
#import "Engine.h"

@interface WebTab : NSObject {
@public
    int key;
    NSString *title, *address, *message, *pending;
    NSImage *icon;
    NSCache *historyIcons;
    BOOL loading, canBack, canForward;
}
@end
@implementation WebTab
- (void)dealloc {
    [icon release]; [historyIcons release];
    [title release]; [address release]; [message release]; [pending release];
    [super dealloc];
}
@end

static NSMutableArray *tabs;
static WebTab *active;
static LMTabSidebar *sidebar;
static LMDocumentWindow *window;
static LMBarField *location;
static LMBarButton *back, *forward, *refresh;
static NSTextField *status;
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
    [sidebar endSearch];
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

static WebTab *lookup(int key) {
    for (WebTab *item in tabs) if (item->key == key) return item;
    return nil;
}
static void publishTabs(void) {
    NSMutableArray *ids = [NSMutableArray array], *labels = [NSMutableArray array];
    for (WebTab *item in tabs) {
        [ids addObject:[NSNumber numberWithInt:item->key]];
        NSString *name = [item->title length] ? item->title : @"New Tab";
        if ([labels containsObject:name])
            name = [NSString stringWithFormat:@"%@ (%d)",name,item->key];
        [labels addObject:name];
    }
    [sidebar setIDs:ids titles:labels selected:active ? active->key : 0];
}
static void restoreAddress(void) {
    if (!active) return;
    [location setStringValue:active->address ?: @""];
    [status setStringValue:active->message ?: active->pending ?: active->title ?: @""];
}
static void navigation(void) {
    [back setEnabled:active->canBack]; [forward setEnabled:active->canForward];
    [refresh configure:active->loading ? @"Stop" : @"Reload" label:active->loading ? @"×" : @"↻"
             selected:NO palette:LMPaletteCurrent()];
    if (![location currentEditor]) restoreAddress();
}
void pageCursor(bool text, bool link) {
    NSCursor *cursor = text ? [NSCursor IBeamCursor] : link ? [NSCursor pointingHandCursor] : [NSCursor arrowCursor];
    [cursor set];
}
// A back/forward cache restore can omit the favicon notification. Only reuse
// an image for the exact address in this tab's own navigation history.
void pageIconStart(int key, const char *url, bool history) {
    WebTab *item = lookup(key);
    if (!item) return;
    NSString *address = [NSString stringWithUTF8String:url];
    NSImage *image = history ? [item->historyIcons objectForKey:address] : nil;
    if (!history) [item->historyIcons removeObjectForKey:address];
    if (image == item->icon) return;
    [item->icon release]; item->icon = [image retain];
    if (getenv("BROWSER_TEST")) fprintf(stderr,"Icon %d %s\n",key,image ? "restored" : "cleared");
    publishTabs();
}
void pageIcon(int key, const void *rgba, int w, int h) {
    WebTab *item = lookup(key);
    if (!item || (!rgba && !item->icon)) return;
    [item->icon release]; item->icon = nil;
    if (rgba) {
        NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
            pixelsWide:w pixelsHigh:h bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES
            isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:w*4 bitsPerPixel:32];
        if ([rep bitmapData]) {
            memcpy([rep bitmapData],rgba,(size_t)w*h*4);
            item->icon = [[NSImage alloc] initWithSize:NSMakeSize(w,h)];
            [item->icon addRepresentation:rep];
        }
        [rep release];
    }
    if (item->address) {
        if (item->icon) [item->historyIcons setObject:item->icon forKey:item->address];
        else [item->historyIcons removeObjectForKey:item->address];
    }
    if (getenv("BROWSER_TEST")) fprintf(stderr,"Icon %d %dx%d\n",key,w,h);
    publishTabs();
}
void pageTitle(int key, const char *title) {
    WebTab *item = lookup(key);
    if (!item) return;
    [item->title release]; item->title = [[NSString alloc] initWithUTF8String:title];
    publishTabs();
    if (item == active && ![location currentEditor]) restoreAddress();
    if (getenv("BROWSER_TEST")) fprintf(stderr,"Title %s\n",title);
}
void pageAddress(int key, const char *url, bool isCommitted) {
    WebTab *item = lookup(key);
    if (!item) return;
    [item->message release]; item->message = nil;
    [item->pending release]; item->pending = nil;
    if (isCommitted) {
        [item->address release]; item->address = [[NSString alloc] initWithUTF8String:url];
        if ([sidebar isSearching]) publishTabs();
    } else item->pending = [[NSString alloc] initWithFormat:@"Loading  %s",url];
    if (item != active) return;
    if ([location currentEditor]) [status setStringValue:item->address ?: @""];
    else restoreAddress();
}
void pageError(int key, const char *message, const char *url) {
    WebTab *item = lookup(key);
    if (!item) return;
    [item->message release];
    item->message = [[NSString alloc] initWithFormat:@"%s  %s",message,url];
    if (item == active) [status setStringValue:item->message];
    if (getenv("BROWSER_TEST")) fprintf(stderr,"Error %s\n",message);
}
void pageState(int key, bool loading, bool canBack, bool canForward) {
    WebTab *item = lookup(key);
    if (!item) return;
    item->loading = loading; item->canBack = canBack; item->canForward = canForward;
    if (!loading) { [item->pending release]; item->pending = nil; }
    if (item == active) navigation();
}

@interface Surface : NSView
@end
@implementation Surface
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    [LMColorHeaderBg() set]; NSRectFill(dirty);
}
@end

@interface Browser : NSObject <NSTextFieldDelegate, LMTabSidebarDelegate>
- (void)windowDidResize:(NSNotification *)note;
- (void)focus:(id)sender;
- (void)showPage:(id)sender;
@end
@implementation Browser
- (NSString *)tabDetailForID:(NSInteger)key {
    WebTab *item = lookup(key);
    return item ? item->address : nil;
}
- (NSImage *)tabIconForID:(NSInteger)key {
    WebTab *item = lookup(key);
    return item ? item->icon : nil;
}
- (void)tabSidebarLayoutChanged:(LMTabSidebar *)sender { [self windowDidResize:nil]; }
- (void)selectTabID:(NSInteger)key {
    WebTab *item = lookup(key);
    if (!item) return;
    [sidebar endSearch];
    if (item == active) { [self showPage:self]; return; }
    BOOL editing = [location currentEditor] != nil;
    [window makeFirstResponder:nil];
    active = item;
    // Clear both surfaces before showing the next origin in the address field.
    pagePaint(NULL,0,0,false,0,0);
    pagePaint(NULL,0,0,true,0,0);
    engineSelect(item->key);
    publishTabs(); navigation();
    if (editing) [self focus:nil]; else [self showPage:nil];
    if (getenv("BROWSER_TEST")) fprintf(stderr,"Active %ld of %lu id %d %s\n",
        (long)[tabs indexOfObject:item]+1,(unsigned long)[tabs count],item->key,
        [item->address UTF8String] ?: "");
}
- (void)openURL:(NSString *)url {
    static int serial;
    WebTab *item = [[[WebTab alloc] init] autorelease];
    item->key = ++serial;
    item->historyIcons = [NSCache new]; [item->historyIcons setCountLimit:32];
    [tabs insertObject:item atIndex:active ? [tabs indexOfObject:active]+1 : 0];
    if (!url && getenv("BROWSER_TEST"))
        url = [NSString stringWithFormat:@"http://127.0.0.1:8765/?tab=%d",item->key];
    if (!engineOpen(item->key,[(url ?: @"https://lumenstep.org/apps/") UTF8String])) {
        [tabs removeObject:item]; publishTabs();
        [status setStringValue:@"Could not create tab"];
        return;
    }
    [self selectTabID:item->key];
    if (url) [self showPage:self];
}
- (void)newTab:(id)sender {
    [self openURL:nil];
    [self focus:self];
}
- (void)relaunch:(NSString *)url {
    if (url) [self openURL:url];
    if ([window isMiniaturized]) [window deminiaturize:self];
    [window makeKeyAndOrderFront:self];
    [NSApp activateIgnoringOtherApps:YES];
}
- (void)closeTabID:(NSInteger)key {
    WebTab *item = lookup(key);
    if (!item) return;
    if ([tabs count] == 1) { [window performClose:self]; return; }
    NSInteger index = [tabs indexOfObject:item];
    if (active == item) {
        WebTab *next = [tabs objectAtIndex:index+1 < [tabs count] ? index+1 : index-1];
        [self selectTabID:next->key];
    }
    [tabs removeObject:item];
    publishTabs();
    engineClose(key);
    if (getenv("BROWSER_TEST")) fprintf(stderr,"Closed %ld active %d\n",(long)key,active->key);
}
- (void)closeCurrent:(id)sender { [self closeTabID:active->key]; }
- (void)cycle:(NSInteger)delta {
    NSInteger count = [tabs count], pos = [tabs indexOfObject:active];
    WebTab *next = [tabs objectAtIndex:(pos+delta+count)%count];
    [self selectTabID:next->key];
}
- (void)moveTab:(NSInteger)delta {
    NSInteger pos = [tabs indexOfObject:active];
    if (pos+delta < 0 || pos+delta >= [tabs count]) return;
    [tabs exchangeObjectAtIndex:pos withObjectAtIndex:pos+delta];
    if (getenv("BROWSER_TEST")) fprintf(stderr,"Moved %d to %ld\n",active->key,(long)(pos+delta+1));
    publishTabs();
}
- (void)moveUp:(id)sender { [self moveTab:-1]; }
- (void)moveDown:(id)sender { [self moveTab:1]; }
- (void)controlTextDidBeginEditing:(NSNotification *)note {
    [status setStringValue:active->address ?: @""];
}
- (void)focus:(id)sender {
    [sidebar endSearch];
    [window makeFirstResponder:location]; [location selectText:self];
    [status setStringValue:active->address ?: @""];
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
- (void)reload:(id)sender { engineAction(active->loading ? Stop : Reload); }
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
    [location setFrame:NSMakeRect(x,y,w-x-(compact || !top ? gap : LMHeaderControlsInset()+gap),size)];
    y += size + gap;
    NSRect page = [sidebar layoutIn:NSMakeRect(0,y,w,h-y) minimumPage:LMLayoutDetailMin];
    [status setFrame:NSMakeRect(NSMinX(page)+gap,h-LMSpace6,NSWidth(page)-2*gap,LMSpace5)];
    page.size.height -= LMSpace6;
    [web setFrame:page];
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
            [control configure:[control command] label:[control title] selected:NO palette:p];
    }
    [location setBackgroundColor:LMColorSurfaceBg()];
    [location setTextColor:LMColorInk()];
    [status setTextColor:LMColorMuted()];
    publishTabs();
    [[window contentView] setNeedsDisplay:YES];
    engineAppearance(p.dark);
}
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    NSMenu *menu = LMUtilityMenu(@"Browser",@"Navigate",YES);
    [[menu addItemWithTitle:@"Open Location…" action:@selector(focus:) keyEquivalent:@"l"] setTarget:self];
    [[menu addItemWithTitle:@"Back" action:@selector(previous:) keyEquivalent:@""] setTarget:self];
    [[menu addItemWithTitle:@"Forward" action:@selector(next:) keyEquivalent:@""] setTarget:self];
    [[menu addItemWithTitle:@"Reload" action:@selector(reload:) keyEquivalent:@"r"] setTarget:self];
    window = [[LMDocumentWindow alloc] initWithContentRect:NSMakeRect(0,0,1040,720)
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
    status = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
    [status setBezeled:NO]; [status setEditable:NO]; [status setBordered:NO]; [status setDrawsBackground:NO];
    [status setFont:LMFont(LMTypeLabelSize,NO)];
    [surface addSubview:status];
    web = [[LMWebView alloc] initWithFrame:NSZeroRect];
    [surface addSubview:web];
    tabs = [NSMutableArray new];
    sidebar = [[LMTabSidebar alloc] initWithOwner:self];
    [surface addSubview:sidebar];
    NSMenu *tabMenu = LMSubmenu([NSApp mainMenu],@"Tabs");
    [[tabMenu addItemWithTitle:@"New Tab" action:@selector(newTab:) keyEquivalent:@"t"] setTarget:self];
    NSMenuItem *search = [tabMenu addItemWithTitle:@"Search Tabs" action:@selector(searchTabs:) keyEquivalent:@"a"];
    [search setKeyEquivalentModifierMask:NSCommandKeyMask|NSShiftKeyMask]; [search setTarget:sidebar];
    [[tabMenu addItemWithTitle:@"Close Tab" action:@selector(closeCurrent:) keyEquivalent:@""] setTarget:self];
    [[tabMenu addItemWithTitle:@"Move Tab Up" action:@selector(moveUp:) keyEquivalent:@""] setTarget:self];
    [[tabMenu addItemWithTitle:@"Move Tab Down" action:@selector(moveDown:) keyEquivalent:@""] setTarget:self];
    [[tabMenu addItemWithTitle:@"Pin or Collapse Tabs" action:@selector(togglePin:) keyEquivalent:@"b"] setTarget:sidebar];
    [window setDelegate:self]; [self windowDidResize:nil];
    [window center]; [window makeKeyAndOrderFront:self];
    const char *start = engineInitialURL();
    [self openURL:start ? [NSString stringWithUTF8String:start] : nil];
    if (!active) { [NSApp terminate:nil]; return; }
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(appearance:)
        name:LMAppearanceDidChangeNotification object:nil];
    [self appearance:nil];
    [self showPage:nil];
    [NSTimer scheduledTimerWithTimeInterval:0.01 target:self selector:@selector(pump:)
        userInfo:nil repeats:YES];
}
- (void)applicationWillTerminate:(NSNotification *)note {
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    engineShutdown();
    fprintf(stderr,"CEF shutdown complete\n");
}
@end

// Defer creation until Chromium returns from the popup or relaunch callback.
void pageOpen(const char *url) {
    [[NSApp delegate] performSelector:@selector(relaunch:)
        withObject:url ? [NSString stringWithUTF8String:url] : nil afterDelay:0];
}

@interface BrowserApplication : NSApplication
@end
@implementation BrowserApplication
- (void)sendEvent:(NSEvent *)event {
    if ([event type] == NSLeftMouseDown && [sidebar isSearching] && [event window] == window &&
        !NSPointInRect([sidebar convertPoint:[event locationInWindow] fromView:nil],[sidebar bounds]))
        [sidebar endSearch];
    if ([event type] == NSMouseMoved) [sidebar trackPointer:event];
    if ([event type] == NSKeyDown && active) {
        NSString *key = [[event charactersIgnoringModifiers] lowercaseString];
        int mods = modifiers(event);
        unichar c = [key length] ? [key characterAtIndex:0] : 0;
        Browser *owner = [self delegate];
        if (mods == (Control|Shift) && c == 'a') { [sidebar searchTabs:self]; return; }
        if ([sidebar isSearching]) {
            if (c == 27) { [sidebar dismiss]; [owner showPage:self]; return; }
            if (mods == Control && c == 'w') { [sidebar dismiss]; [owner showPage:self]; return; }
            if (mods == (Control|Shift) && (c == NSUpArrowFunctionKey || c == NSDownArrowFunctionKey)) return;
            if (!mods && [sidebar handleSearchKey:event]) return;
        }
        if (c == NSF6FunctionKey) {
            if ([location currentEditor]) [owner showPage:self]; else [owner focus:self];
            return;
        }
        if (mods == Control && c == 'l') { [owner focus:self]; return; }
        if (mods == Control && c == 'r') { [owner reload:self]; return; }
        if (mods == Control && c == 't') { [owner newTab:self]; return; }
        if (mods == Control && c == 'w') { [owner closeCurrent:self]; return; }
        if (mods == (Control|Shift) && c == 'w') { [window performClose:self]; return; }
        if (mods == (Control|Shift) && c == 'l') { [sidebar focusSelection]; return; }
        if (mods == Control && c == 'b') { [sidebar togglePin:self]; return; }
        if ((mods & Control) && (c == NSTabCharacter || c == NSBackTabCharacter)) {
            [owner cycle:(mods & Shift) ? -1 : 1]; return;
        }
        if (mods == (Control|Shift) && (c == NSUpArrowFunctionKey || c == NSDownArrowFunctionKey)) {
            [owner moveTab:c == NSUpArrowFunctionKey ? -1 : 1]; return;
        }
        if (mods == Control && c == 'q') { [self terminate:self]; return; }
        if (c == 27 && (active->loading || [location currentEditor] || [sidebar isExpanded])) {
            if (active->loading) engineAction(Stop);
            [owner showPage:self]; [sidebar dismiss]; return;
        }
        if (mods == Alt && ![location currentEditor] && ![sidebar isSearching]) {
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
