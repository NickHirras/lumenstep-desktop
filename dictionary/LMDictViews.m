// SPDX-License-Identifier: GPL-2.0-or-later
#import "LMDictViews.h"
#import "../kit/LumenUtility.inc"
#import "../kit/LumenForm.inc"
#import "../kit/LumenBar.inc"
#import "../kit/LumenSidebar.inc"
#import "../kit/LumenIcons.h"
#import "../kit/LumenSelection.inc"
#import "../kit/LumenRowList.inc"
#import "../kit/LumenProgress.inc"
#define LUMEN_PRINT_EXTERNAL_PROGRESS 1
#import "../kit/LumenPrint.inc"
#import "../kit/LumenChoice.h"
#import "../kit/LumenClipboard.h"
#import <GNUstepGUI/GSTheme.h>
#include <unistd.h>

static NSString *const titles[] = {@"Search", @"History", @"Favorites", @"Links"};

static void place(NSView *view, NSRect frame) {
    [view setHidden:NSIsEmptyRect(frame)];
    if (!NSIsEmptyRect(frame)) [view setFrame:frame];
}

static BOOL sessionLocked(void) {
    const char *runtime = getenv("LUMEN_RUN") ?: getenv("XDG_RUNTIME_DIR");
    if (!runtime || !*runtime) return NO;
    return !access([[[NSString stringWithUTF8String:runtime] stringByAppendingPathComponent:@"locked"]
        fileSystemRepresentation],F_OK);
}

static NSDictionary *refusal(NSString *reason) {
    return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:NO],@"ok",reason,@"error",nil];
}

// Read the launch flag itself. User defaults parse values and may hold a saved one.
static NSString *launchArgument(NSString *flag) {
    NSArray *arguments = [[NSProcessInfo processInfo] arguments];
    NSUInteger i = [arguments indexOfObject:flag];
    return i != NSNotFound && i+1 < [arguments count] ? [arguments objectAtIndex:i+1] : nil;
}

// One line of at most 100 characters without control characters, or nil.
static NSString *cleanWord(id value) {
    if (![value isKindOfClass:[NSString class]]) return nil;
    NSMutableArray *parts = [NSMutableArray array];
    for (NSString *part in [value componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]) {
        part = [[part componentsSeparatedByCharactersInSet:[NSCharacterSet controlCharacterSet]] componentsJoinedByString:@""];
        if ([part length]) [parts addObject:part];
    }
    NSString *line = [parts componentsJoinedByString:@" "];
    return [line length] && [line length] <= 100 ? line : nil;
}

static NSString *excerpt(NSString *value, NSUInteger bytes) {
    NSData *data = [value dataUsingEncoding:NSUTF8StringEncoding];
    if ([data length] <= bytes) return value;
    const unsigned char *raw = [data bytes];
    while (bytes && (raw[bytes] & 0xc0) == 0x80) bytes--;
    return [[[NSString alloc] initWithBytes:raw length:bytes encoding:NSUTF8StringEncoding] autorelease];
}

static NSArray *crossReferences(NSAttributedString *body) {
    NSString *prefix = @"lumen-dict://";
    NSMutableOrderedSet *targets = [NSMutableOrderedSet orderedSet];
    for (NSUInteger i=0; i<[body length];) {
        NSRange range;
        NSString *link = [body attribute:NSLinkAttributeName atIndex:i effectiveRange:&range];
        if ([link hasPrefix:prefix]) [targets addObject:[link substringFromIndex:[prefix length]]];
        i = NSMaxRange(range);
    }
    return [targets array];
}

static NSString *headword(id item) {
    return [item isKindOfClass:[LMDictSearchHit class]] ? [item headword] : item;
}

@interface LMDictBarButton : LMBarButton
@end
@implementation LMDictBarButton
@end

@interface LMDictController (Internal)
- (void)layout;
- (void)goBack:(id)sender;
- (void)goForward:(id)sender;
- (void)layoutFooter;
- (void)remember;
- (void)appearance:(id)note;
- (void)open:(NSString *)target;
- (void)search;
- (void)selectTab:(LMDictTab)index;
- (void)zoomTo:(CGFloat)value at:(NSPoint)point;
- (CGFloat)zoomScale;
- (void)setZoomScale:(CGFloat)value at:(NSPoint)point;
- (BOOL)handleKey:(NSEvent *)event;
- (void)update;
- (NSString *)showRequestedWord:(NSString *)target;
- (void)syncLoadingProgress:(BOOL)immediate;
- (void)revealProgress;
@end

@interface LMDictWindow : LMUtilityWindow
@end
@implementation LMDictWindow
// Preserve shifted shortcuts before GNUstep matches a lowercase menu key.
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    if ([event modifierFlags] & (NSCommandKeyMask|NSControlKeyMask)) {
        if ([LMPrintSheet activeIn:self]) {
            if ([[[event charactersIgnoringModifiers] lowercaseString] isEqual:@"w"]) {
                [LMPrintSheet cancelActiveIn:self];
                return YES;
            }
            return [[LMPrintSheet activeIn:self] performKeyEquivalent:event];
        }
        if ([LMReview activeIn:self]) {
            if ([[[event charactersIgnoringModifiers] lowercaseString] isEqual:@"w"]) [self performClose:nil];
            return YES;
        }
        if ([(LMDictController *)[self delegate] handleKey:event]) return YES;
    }
    return [super performKeyEquivalent:event];
}
- (void)sendEvent:(NSEvent *)event {
    if ([event type] == NSKeyDown && [(LMDictController *)[self delegate] handleKey:event]) return;
    [super sendEvent:event];
}
@end

@interface LMDictSurface : NSView {
@public
    NSRect sidebarBox, tabTrack;
    CGFloat stripRuleY;
    BOOL splitVisible;
}
@end
@implementation LMDictSurface
- (BOOL)isFlipped { return YES; }
- (NSUserInterfaceLayoutDirection)userInterfaceLayoutDirection {
    return [[NSUserDefaults standardUserDefaults] boolForKey:@"LumenRightToLeft"] ?
        NSUserInterfaceLayoutDirectionRightToLeft : [super userInterfaceLayoutDirection];
}
- (void)resizeSubviewsWithOldSize:(NSSize)size {
    [super resizeSubviewsWithOldSize:size];
    LMDictController *ctrl = (LMDictController *)[[self window] delegate];
    if (ctrl) [ctrl performSelector:@selector(surfaceDidResize)];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    NSRect b = [self bounds];
    [LMRawColor(p.controlBg) setFill];
    NSRectFill(dirty);
    if (!NSIsEmptyRect(sidebarBox)) {
        [LMRawColor(p.sidebarBg) setFill];
        NSRectFill(sidebarBox);
    }
    if (!NSIsEmptyRect(tabTrack)) {
        [LMRawColor(p.segmentedBg) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:tabTrack xRadius:LMRadiusControl yRadius:LMRadiusControl] fill];
    }
    NSRect footer = NSMakeRect(0, NSHeight(b) - LMSizeControl, NSWidth(b), LMSizeControl);
    [LMRawColor(p.windowBg) setFill];
    NSRectFill(footer);
    [LMRawColor(p.border) setFill];
    if (stripRuleY > 0)
        NSRectFill(NSMakeRect(0, stripRuleY - LMStrokeRule, NSWidth(b), LMStrokeRule));
    if (splitVisible && !NSIsEmptyRect(sidebarBox)) {
        BOOL rtl = LMViewIsRTL(self);
        CGFloat seamX = rtl ? NSMinX(sidebarBox) : NSMaxX(sidebarBox) - LMStrokeRule;
        NSRectFill(NSMakeRect(seamX, NSMinY(sidebarBox), LMStrokeRule, NSHeight(sidebarBox)));
    }
    NSRectFill(NSMakeRect(0, NSHeight(b) - LMSizeControl, NSWidth(b), LMStrokeRule));
}
@end

@interface LMDictText : NSTextView { CGFloat zoomStart; NSPoint zoomOrigin; }
@end
@implementation LMDictText
- (NSString *)accessibilityLabel { return [self toolTip] ?: @"Definition"; }
// Let the theme present the reader’s commands in the owning surface.
// The stock editor consumes Ctrl+C even when no text is selected.
- (NSMenu *)lumenTextMenuForEvent:(NSEvent *)event {
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Definition"] autorelease];
    id owner = [[self window] delegate];
    [[menu addItemWithTitle:[self selectedRange].length ? @"Copy Selection" : @"Copy Definition"
        action:@selector(copyDefinition:) keyEquivalent:@"c"] setTarget:owner];
    [[menu addItemWithTitle:@"Copy Headword" action:@selector(copyHeadword:) keyEquivalent:@"C"] setTarget:owner];
    [[menu addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"] setTarget:self];
    [[menu addItemWithTitle:@"Cross-references" action:@selector(selectLinksTab:) keyEquivalent:@"4"] setTarget:owner];
    [menu addItem:[NSMenuItem separatorItem]];
    [[menu addItemWithTitle:@"Print Definition…" action:@selector(printDefinition:) keyEquivalent:@"p"] setTarget:owner];
    return menu;
}
- (NSString *)accessibilityHelp { return @"Ctrl+4 lists cross-references. Press Return on a word to open it."; }
- (CGFloat)lumenZoomScale { return [(LMDictController *)[[self window] delegate] zoomScale]; }
- (void)lumenSetZoom:(CGFloat)value at:(NSPoint)point phase:(NSInteger)phase {
    if (phase == LMZoomBegin) { zoomStart = [self lumenZoomScale]; zoomOrigin = [self visibleRect].origin; return; }
    if (phase == LMZoomEnd) return;
    if (phase == LMZoomCancel) value = zoomStart;
    [(LMDictController *)[[self window] delegate] setZoomScale:value at:point];
    if (phase == LMZoomCancel) [self scrollPoint:zoomOrigin];
}
- (void)scrollWheel:(NSEvent *)event {
    if (!LMRouteZoomWheel([self window], event)) [[self enclosingScrollView] scrollWheel:event];
}
@end

@interface LMDictList : LMRowList {
    NSArray *items;
    NSString *emptyHint;
    CGFloat rowHeight, scale;
    NSUInteger hoveredRow, activeRow;
    LMControlMotion rowMotion;
    NSTrackingRectTag hoverTracking;
}
- (void)show:(NSArray *)rows name:(NSString *)name selected:(NSString *)selected emptyHint:(NSString *)hint;
- (void)setEmptyHint:(NSString *)hint;
- (void)fit:(CGFloat)factor;
@end

@implementation LMDictList
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        hoveredRow = activeRow = NSNotFound;
    }
    return self;
}
- (void)dealloc {
    if (hoverTracking) { [self removeTrackingRect:hoverTracking]; hoverTracking = 0; }
    [items release]; [emptyHint release]; [super dealloc];
}
- (void)viewWillMoveToWindow:(NSWindow *)newWindow {
    if (!newWindow && hoverTracking) {
        [self removeTrackingRect:hoverTracking];
        hoverTracking = 0;
        hoveredRow = NSNotFound;
    }
    [super viewWillMoveToWindow:newWindow];
}
- (void)setEmptyHint:(NSString *)hint {
    if (emptyHint == hint || [emptyHint isEqual:hint]) return;
    [emptyHint release];
    emptyHint = [hint copy];
    if (![items count]) [self setNeedsDisplay:YES];
}
- (void)fit:(CGFloat)factor {
    scale = factor;
    rowHeight = ceil(LMSizeRow*scale);
    NSSize size = [[self enclosingScrollView] contentSize];
    [self setFrameSize:NSMakeSize(size.width,MAX(size.height,rowHeight*[items count]))];
}
- (void)show:(NSArray *)rows name:(NSString *)name selected:(NSString *)selected emptyHint:(NSString *)hint {
    [items release]; items = [rows copy];
    [emptyHint release]; emptyHint = [hint copy];
    [self setToolTip:name];
    NSMutableArray *keys = [NSMutableArray array];
    NSString *key = nil;
    for (id item in items) {
        NSString *label = headword(item);
        NSString *identifier = [NSString stringWithFormat:@"%@/%@",name,label];
        [keys addObject:identifier];
        if (selected && [label caseInsensitiveCompare:selected] == NSOrderedSame) key = identifier;
    }
    if (hoveredRow >= [items count]) hoveredRow = NSNotFound;
    [self fit:scale];
    [self publishRows:keys selected:key];
}
- (void)resetCursorRects {
    [super resetCursorRects];
    if (hoverTracking) [self removeTrackingRect:hoverTracking];
    hoverTracking = [self addTrackingRect:[self visibleRect] owner:self userData:NULL assumeInside:NO];
}
- (void)updateHoveredRow:(NSEvent *)event {
    if (!rowHeight) return;
    if (LMWindowHasActiveSheet([self window]) ||
        !LMViewAcceptsPointerAtWindowPoint(self, [event locationInWindow])) {
        if (hoveredRow != NSNotFound) { hoveredRow = NSNotFound; [self setNeedsDisplay:YES]; }
        return;
    }
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSInteger idx = floor(p.y / rowHeight);
    NSUInteger next = (idx >= 0 && (NSUInteger)idx < [items count] &&
        NSPointInRect(p, [self rectForRow:(NSUInteger)idx])) ? (NSUInteger)idx : NSNotFound;
    if (next == hoveredRow) return;
    hoveredRow = next;
    if (hoveredRow != NSNotFound && hoveredRow != activeRow) {
        activeRow = hoveredRow;
        rowMotion = (LMControlMotion){0};
    }
    [self setNeedsDisplay:YES];
}
- (void)mouseEntered:(NSEvent *)event {
    [[self window] setAcceptsMouseMovedEvents:YES];
    [self updateHoveredRow:event];
}
- (void)mouseMoved:(NSEvent *)event { [self updateHoveredRow:event]; }
- (void)mouseExited:(NSEvent *)event {
    if (hoveredRow != NSNotFound) {
        hoveredRow = NSNotFound;
        [self setNeedsDisplay:YES];
    }
}
- (NSString *)findTitleForRow:(NSUInteger)i {
    id item = i < [items count] ? [items objectAtIndex:i] : nil;
    return !item || [item isKindOfClass:[NSString class]] ? item : headword(item);
}
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    id item = [items objectAtIndex:i];
    if ([item isKindOfClass:[NSString class]]) return item;
    return [NSString stringWithFormat:@"%@, %@",headword(item),[[item badges] componentsJoinedByString:@", "]];
}
- (NSRect)rectForRow:(NSUInteger)i { return NSMakeRect(0,rowHeight*i,NSWidth([self bounds]),rowHeight); }
- (BOOL)selectRow:(NSUInteger)i {
    if (i != NSNotFound && i >= [items count]) return NO;
    [self publishRows:[rowSelection keys] selected:i == NSNotFound ? nil : [[rowSelection keys] objectAtIndex:i]];
    return YES;
}
- (BOOL)activateRow:(NSUInteger)i {
    if (i >= [items count]) return NO;
    [[[self window] delegate] open:headword([items objectAtIndex:i])];
    return YES;
}
- (void)mouseDown:(NSEvent *)event {
    if (!rowHeight) return;
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSInteger idx = floor(p.y / rowHeight);
    if (idx >= 0 && (NSUInteger)idx < [items count]) {
        NSUInteger i = (NSUInteger)idx;
        activeRow = i;
        LMControlActivate(&rowMotion, self);
        [self lumenAccessibilityActivateAtIndex:i];
    }
}
- (void)drawRect:(NSRect)dirty {
    [LMColorSidebarBg() setFill]; NSRectFill(dirty);
    if (!rowHeight) return;
    LMPalette p = LMPaletteCurrent();
    LMControlUpdate(&rowMotion, self, YES, hoveredRow != NSNotFound && hoveredRow == activeRow, NO, NO);
    if (![items count] && [emptyHint length]) {
        NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(LMTypeLabelSize*scale, NO), NSFontAttributeName,
            LMRawColor(p.mutedStrong), NSForegroundColorAttributeName, nil];
        NSString *fit = LMFit(emptyHint, MAX(0, NSWidth([self bounds]) - 2*LMSpace4), attrs);
        [fit drawAtPoint:NSMakePoint(LMSpace4, LMSpace4) withAttributes:attrs];
        return;
    }
    BOOL rtl = LMViewIsRTL(self);
    for (NSUInteger i = floor(MAX(0,NSMinY(dirty))/rowHeight); i < [items count] && i*rowHeight < NSMaxY(dirty); i++) {
        NSRect r = [self rectForRow:i];
        NSRect selBox = NSInsetRect(r, LMSpace2, LMStrokeRule);
        BOOL selected = [[rowSelection indexes] containsIndex:i];
        if (!selected && i == activeRow && rowMotion.wash.value > 0.001) {
            CGFloat rad = LMInterpolateRadius(LMRadiusSelection, LMRadiusControlPressed, MAX(0, rowMotion.press.value));
            [[LMRawColor(p.ink) colorWithAlphaComponent:rowMotion.wash.value] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:selBox xRadius:rad yRadius:rad] fill];
        }
        [self drawSelectionForRow:i inRect:selBox];
        id item = [items objectAtIndex:i];
        CGFloat availEnd = NSMaxX(r) - LMSpace4;
        if ([item isKindOfClass:[LMDictSearchHit class]]) {
            NSString *badge = [[item badges] componentsJoinedByString:@" · "];
            NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:LMFont(LMTypeCaptionSize*scale,YES),
                NSFontAttributeName, LMRawColor(p.mutedStrong),NSForegroundColorAttributeName,nil];
            badge = LMFit(badge,NSWidth(r)/2-LMSpace4,attrs);
            NSSize sz = [badge sizeWithAttributes:attrs];
            availEnd -= sz.width;
            NSRect badgeRect = LMLogicalRect(r, NSMakeRect(availEnd, round(NSMidY(r)-sz.height/2), sz.width, sz.height), rtl);
            [badge drawAtPoint:badgeRect.origin withAttributes:attrs];
            availEnd -= LMSpace2;
        }
        NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:LMFont(LMTypeLabelSize*scale,selected),
            NSFontAttributeName,selected ? LMColorAccentText() : LMColorInk(),NSForegroundColorAttributeName,nil];
        NSString *label = LMFit(headword(item), MAX(0, availEnd-LMSpace4), attrs);
        NSSize lsz = [label sizeWithAttributes:attrs];
        NSRect labelRect = LMLogicalRect(r, NSMakeRect(LMSpace4, round(NSMidY(r)-lsz.height/2), lsz.width, lsz.height), rtl);
        [label drawAtPoint:labelRect.origin withAttributes:attrs];
    }
}
@end

@implementation LMDictController
- (LMDictStore *)store { return store; }
- (void)dealloc {
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [window release]; [worker release]; [request release]; [store release]; [history release];
    [word release]; [query release]; [source release]; [hits release]; [links release];
    [definitions release]; [message release]; [pendingWord release];
    [super dealloc];
}

- (LMDictBarButton *)button:(NSString *)name action:(SEL)action {
    LMDictBarButton *button = [[[LMDictBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [button configure:name label:name selected:NO palette:LMPaletteCurrent()];
    [button setTarget:self]; [button setAction:action];
    [surface addSubview:button];
    return button;
}
- (LMChoice *)choice:(NSString *)name action:(SEL)action {
    LMChoice *button = [[[LMChoice alloc] initWithFrame:NSMakeRect(0,0,LMLayoutListMin,LMSizeControl) pullsDown:NO] autorelease];
    [button setToolTip:name]; [button setTarget:self]; [button setAction:action];
    [surface addSubview:button];
    return button;
}
- (LMScrollView *)pane:(NSView *)view {
    LMScrollView *pane = [[[LMScrollView alloc] initWithFrame:NSMakeRect(0,0,LMLayoutListMin,LMLayoutListMin)] autorelease];
    [pane setHasVerticalScroller:YES];
    [pane setBorderType:NSNoBorder];
    [pane setDocumentView:view];
    [surface addSubview:pane];
    return pane;
}
- (void)showWindow {
    history = [LMDictHistory new];
    source = @"all"; query = @"";
    zoom = 1;
    page = LMList;
    window = [[LMDictWindow alloc] initWithContentRect:NSMakeRect(100,90,1000,680)
        styleMask:NSTitledWindowMask|NSClosableWindowMask|NSMiniaturizableWindowMask|NSResizableWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    [window setTitle:@"Dictionary"];
    [window setReleasedWhenClosed:NO];
    [window setContentMinSize:NSMakeSize(LMLayoutCompactMin,LMLayoutDetailMin)];
    [window setAcceptsMouseMovedEvents:YES];
    surface = [[[LMDictSurface alloc] initWithFrame:[[window contentView] bounds]] autorelease];
    [window setContentView:surface];
    if (LMHeaderClass()) [LMHeaderClass() attachTo:surface title:@"Dictionary"];

    back = [self button:@"Back" action:@selector(goBack:)];
    [back setOutlined:YES];
    [back setIcon:LMIconBack];
    forward = [self button:@"Forward" action:@selector(goForward:)];
    [forward setOutlined:YES];
    [forward setIcon:LMIconForward];
    browse = [self button:@"Browse" action:@selector(changePane:)];
    [browse setOutlined:YES];
    random = [self button:@"Random" action:@selector(openRandomWord:)];
    [random setOutlined:YES];
    star = [self button:@"Favorite" action:@selector(toggleFavoriteCurrent:)];
    [star setOutlined:YES];
    copyButton = [self button:@"Copy Definition" action:@selector(copyDefinition:)];
    [copyButton setOutlined:YES];
    smaller = [self button:@"Smaller Text" action:@selector(zoomOut:)];
    [smaller setOutlined:YES];
    actual = [self button:@"Actual Size" action:@selector(zoomReset:)];
    [actual setOutlined:YES];
    larger = [self button:@"Larger Text" action:@selector(zoomIn:)];
    [larger setOutlined:YES];
    [larger setIcon:LMIconPlus];
    field = [[[LMBarField alloc] initWithFrame:NSMakeRect(0,0,LMLayoutListMin,LMSizeControl)] autorelease];
    [[field cell] setPlaceholderString:@"Look up a word"];
    [[field cell] setScrollable:YES];
    [field setToolTip:@"Look up a word"];
    [field setDelegate:(id)self];
    [field setTarget:self]; [field setAction:@selector(submit:)];
    [surface addSubview:field];
    clear = [self button:@"Clear Search" action:@selector(clear:)];
    [clear setOutlined:YES];
    [clear setIcon:LMIconClose];
    scope = [self choice:@"Dictionary source" action:@selector(filter:)];
    [scope addItemWithTitle:@"All Dictionaries"];
    sections = [self choice:@"Browse words" action:@selector(section:)];
    mark = [[[LMPillMark alloc] initWithFrame:NSZeroRect] autorelease];
    [surface addSubview:mark];
    for (int i=0;i<4;i++) {
        [sections addItemWithTitle:titles[i]];
        tabs[i] = [self button:titles[i] action:@selector(section:)];
        [tabs[i] setTag:i];
        [tabs[i] setDrawsSelectedBackground:NO];
    }
    list = [[[LMDictList alloc] initWithFrame:NSMakeRect(0,0,LMLayoutListMin,LMSizeRow)] autorelease];
    sidebar = [self pane:list];
    text = [[[LMDictText alloc] initWithFrame:NSMakeRect(0,0,LMLayoutDetailMin,LMLayoutListMin)] autorelease];
    [text setMaxSize:NSMakeSize(1e7,1e7)];
    [text setVerticallyResizable:YES]; [text setHorizontallyResizable:NO];
    [text setAutoresizingMask:NSViewWidthSizable];
    [[text textContainer] setContainerSize:NSMakeSize(LMLayoutDetailMin,1e7)];
    [[text textContainer] setWidthTracksTextView:YES];
    [text setEditable:NO]; [text setSelectable:YES]; [text setRichText:YES];
    [text setDelegate:(id)self];
    reader = [self pane:text];
    progress = [[[LMLoadingIndicator alloc] initWithFrame:NSMakeRect(0, 0, LMSizeLoading, LMSizeLoading)] autorelease];
    [progress setActive:NO];
    [surface addSubview:progress];
    status = [[[LMTransferStatus alloc] initWithFrame:NSZeroRect] autorelease];
    [surface addSubview:status];
    [window setDelegate:(id)self];
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self selector:@selector(appearance:) name:LMAppearanceDidChangeNotification object:nil];
    [nc addObserver:self selector:@selector(appearance:) name:GSThemeDidActivateNotification object:nil];
    [self appearance:nil];
    [[LMLifetime shared] handleTerminationOnMainThread];
    [window makeKeyAndOrderFront:nil];
    [window makeFirstResponder:[field isHidden] ? (NSView *)text : field];
    [self syncLoadingProgress:NO];
    pendingWord = [cleanWord(launchArgument(@"-Define")) copy];
    worker = [NSOperationQueue new];
    [worker setMaxConcurrentOperationCount:1];
    [worker addOperation:[[[NSInvocationOperation alloc] initWithTarget:self selector:@selector(load:) object:nil] autorelease]];
}

- (void)surfaceDidResize {
    resizingSurface = YES;
    [self layout];
    resizingSurface = NO;
}

- (void)layoutFooter {
    if (!surface || !status) return;
    NSRect bounds = [surface bounds];
    CGFloat w = NSWidth(bounds), h = NSHeight(bounds);
    BOOL rtl = LMViewIsRTL(surface);
    BOOL busy = (!store || request != nil) && !closing;
    BOOL showProg = progressVisible && busy && w >= 280*scale;
    CGFloat side = showProg ? round(LMSizeLoading * scale) : 0;
    place(progress, showProg ? LMLogicalRect(bounds, NSMakeRect(w - LMSpace4 - side,
        h - LMSizeControl + floor((LMSizeControl - side)/2.0),
        side, side), rtl) : NSZeroRect);
    CGFloat statusW = showProg ? MAX(1, w - 2*LMSpace4 - side - LMSpace3) : MAX(1, w - 2*LMSpace4);
    [status setFrame:LMLogicalRect(bounds, NSMakeRect(LMSpace4, h - LMSizeControl + LMSpace2,
        statusW, LMTypeLabelHeight), rtl)];
}

- (void)revealProgress {
    progressScheduled = NO;
    BOOL busy = (!store || request != nil) && !closing;
    if (!busy) return;
    progressVisible = YES;
    [progress setLabel:!store ? @"Opening offline dictionaries" : @"Looking up definitions"];
    [progress setActive:YES];
    [progress setWorking:YES];
    if (!store && !word && ![[text string] length]) {
        LMPalette p = LMPaletteCurrent();
        NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(LMTypeBodySize*scale*zoom, NO), NSFontAttributeName,
            LMRawColor(p.mutedStrong), NSForegroundColorAttributeName, nil];
        NSAttributedString *calm = [[[NSAttributedString alloc] initWithString:@"Opening offline dictionaries…\n"
            attributes:attrs] autorelease];
        [[text textStorage] setAttributedString:calm];
    }
    [self layoutFooter];
}

- (void)syncLoadingProgress:(BOOL)immediate {
    BOOL busy = (!store || request != nil) && !closing;
    if (!busy) {
        if (progressScheduled) {
            [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(revealProgress) object:nil];
            progressScheduled = NO;
        }
        if (progressVisible) {
            progressVisible = NO;
            [progress setWorking:NO];
            [progress setActive:NO];
            [self layoutFooter];
        }
        return;
    }
    if (progressVisible) {
        [progress setLabel:!store ? @"Opening offline dictionaries" : @"Looking up definitions"];
        [progress setWorking:YES];
        [self layoutFooter];
        return;
    }
    if (immediate) {
        if (progressScheduled) {
            [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(revealProgress) object:nil];
            progressScheduled = NO;
        }
        [self revealProgress];
    } else if (!progressScheduled) {
        progressScheduled = YES;
        [self performSelector:@selector(revealProgress) withObject:nil
            afterDelay:LMTimeActivityDelay / 1000.0
            inModes:[NSArray arrayWithObject:NSRunLoopCommonModes]];
    }
}

- (void)sidebarShowPage:(LMPane)pane { page = pane; }

- (void)layout {
    if (!text) return;
    // AppKit may advance focus to the window menu as soon as we hide the
    // search field. Remember the control that owns its shared field editor.
    NSResponder *focus = [field currentEditor] ? (NSResponder *)field : [window firstResponder];
    LMTextCapture(text,&anchor);
    LMPalette p = LMPaletteCurrent();
    NSRect bounds = [surface bounds];
    BOOL rtl = LMViewIsRTL(surface);
    CGFloat w = NSWidth(bounds), h = NSHeight(bounds);
    CGFloat target = MAX(LMSizeControl,ceil(LMTypeActionHeight*scale)+LMSpace3);
    CGFloat gap = LMSpace2;
    BOOL strip = w < 800*scale;
    CGFloat top = LMHeaderClass() ? LMSizeHeader : 0;
    CGFloat y = strip ? top+gap : floor((LMSizeHeader-target)/2.0);
    if (!top) y = gap;
    if (strip || !top) top = y+target+gap;
    NSRect work = NSMakeRect(0,top,w,h-top-LMSizeControl);
    LMColumnOptions options = {.hasList=YES,.page=page,.listWidth=LMLayoutListInitial*scale,
        .listMin=LMLayoutListMin*scale,.detailMin=LMLayoutDetailMin*scale,.rtl=rtl};
    LMLayout layout = LMSidebarColumns(surface,self,@selector(layout),work,options);
    if (top) LMSidebarHeaderButtons(surface,@"Dictionary",nil,@"Word List");
    NSRect left = layout.list, right = layout.detail;
    compact = NSIsEmptyRect(left) || NSIsEmptyRect(right);
    LMDictSurface *root = (LMDictSurface *)surface;
    root->sidebarBox = left;
    root->stripRuleY = strip ? top : 0;
    root->splitVisible = !compact;

    // Honor 48-unit LumenHeader reservations: LMHeaderLeadingInset() (48) on
    // the leading edge and LMHeaderControlsInset() + LMSizeDragMin (164) on
    // the trailing edge when controls share the unified header row.
    CGFloat x = strip || !top ? gap : MAX(LMHeaderLeadingInset(), LMLayoutNavigationInitial);
    CGFloat end = w - (strip || !top ? gap : LMHeaderControlsInset() + LMSizeDragMin);
    place(browse,compact ? LMLogicalRect(bounds,NSMakeRect(x,y,MIN(104*scale,w/3),target),rtl) : NSZeroRect);
    if (compact) x += MIN(104*scale,w/3)+gap;
    place(back,LMLogicalRect(bounds,NSMakeRect(x,y,target,target),rtl)); x += target+gap;
    place(forward,LMLogicalRect(bounds,NSMakeRect(x,y,target,target),rtl)); x += target+gap;
    CGFloat action = ceil(84*scale);
    BOOL shortLabels = end-x < 2*action+gap;
    CGFloat saveWidth = shortLabels ? ceil(60*scale) : action;
    end -= saveWidth;
    place(star,LMLogicalRect(bounds,NSMakeRect(end,y,saveWidth,target),rtl));
    end -= gap;
    place(copyButton,end-x >= action ? LMLogicalRect(bounds,NSMakeRect(end-action,y,action,target),rtl) : NSZeroRect);
    if (![copyButton isHidden]) end -= action+gap;
    place(random,end-x >= action ? LMLogicalRect(bounds,NSMakeRect(end-action,y,action,target),rtl) : NSZeroRect);
    if (![random isHidden]) end -= action+gap;
    CGFloat group = 2*target+ceil(60*scale);
    BOOL showZoom = end-x >= group+2*gap;
    x += gap;
    place(smaller,showZoom ? LMLogicalRect(bounds,NSMakeRect(x,y,target,target),rtl) : NSZeroRect);
    place(actual,showZoom ? LMLogicalRect(bounds,NSMakeRect(x+target,y,group-2*target,target),rtl) : NSZeroRect);
    place(larger,showZoom ? LMLogicalRect(bounds,NSMakeRect(x+group-target,y,target,target),rtl) : NSZeroRect);

    BOOL hidden = NSIsEmptyRect(left);
    x = NSMinX(left)+LMSpace3;
    y = top+LMSpace3;
    CGFloat width = NSWidth(left)-2*LMSpace3;
    place(field,hidden ? NSZeroRect : LMLogicalRect(left,NSMakeRect(x,y,width-target-gap,target),rtl));
    place(clear,hidden ? NSZeroRect : LMLogicalRect(left,NSMakeRect(x+width-target,y,target,target),rtl));
    y += target+gap;
    place(scope,hidden ? NSZeroRect : NSMakeRect(x,y,width,target));
    y += target+gap;
    CGFloat total = 0, widths[4];
    for (int i=0;i<4;i++) {
        widths[i] = ceil([titles[i] sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(LMTypeLabelSize*scale,YES)
            forKey:NSFontAttributeName]].width)+2*LMSpace2;
        total += widths[i];
    }
    BOOL collapse = width < total;
    place(sections,!hidden && collapse ? NSMakeRect(x,y,width,target) : NSZeroRect);
    CGFloat tx = x;
    for (int i=0;i<4;i++) {
        int slotIdx = rtl ? 3-i : i;
        CGFloat length = widths[slotIdx]+floor((width-total)/4);
        if (i == 3) length = MAX(0, (x + width) - tx);
        place(tabs[slotIdx],hidden || collapse ? NSZeroRect : NSMakeRect(tx,y,length,target));
        tx += length;
    }
    root->tabTrack = (hidden || collapse) ? NSZeroRect : NSMakeRect(x, y, width, target);
    place(mark,hidden || collapse ? NSZeroRect : bounds);
    if (!hidden && !collapse) {
        BOOL animatePill = (animatingTab || [mark isAnimating]) && !resizingSurface;
        [mark selectRect:[tabs[tab] frame] palette:p animated:animatePill];
    }
    animatingTab = NO;
    y += target+gap;
    CGFloat sideW = NSWidth(left) - (!compact ? LMStrokeRule : 0);
    CGFloat sideX = NSMinX(left) + (!compact && rtl ? LMStrokeRule : 0);
    place(sidebar,hidden ? NSZeroRect : NSMakeRect(sideX,y,MAX(1,sideW),MAX(1,NSMaxY(work)-y)));
    if (!hidden) [list fit:scale];
    place(reader,right);
    if (!NSIsEmptyRect(right)) {
        NSSize size = [reader contentSize];
        CGFloat available = MAX(1,size.width-2*LMPageInset(NSWidth(right)));
        CGFloat measure = LMReadingWidth(available,LMFont(LMTypeBodySize*scale*zoom,NO),
            @"The first light of morning spread across the valley and the hills beyond.");
        [text setTextContainerInset:NSMakeSize(floor((size.width-measure)/2),LMSpace5)];
        [text setMinSize:NSMakeSize(0,size.height)];
        [text setFrameSize:NSMakeSize(size.width,MAX(size.height,NSHeight([text frame])))];
        [text sizeToFit];
        LMTextRestore(text,&anchor);
    }
    [self layoutFooter];
    [surface setNeedsDisplay:YES];
    [self update];
    if ([focus isKindOfClass:[NSView class]] && [(NSView *)focus isHiddenOrHasHiddenAncestor])
        [window makeFirstResponder:page==LMDetail ? (NSView *)text : list];
}
- (NSString *)currentEmptyHint {
    if (!store) return @"Opening offline dictionaries…";
    if (tab == Search && request) return @"Searching…";
    if (tab == Search) return @"No definitions found";
    if (tab == History) return @"No recent lookups";
    if (tab == Favorites) return @"No saved favorites";
    return @"No cross-references";
}
- (void)update {
    LMPalette p = LMPaletteCurrent();
    BOOL favorite = [history isFavorite:word];
    [back setEnabled:[history canGoBack]]; [forward setEnabled:[history canGoForward]];
    [clear setEnabled:[query length]>0]; [scope setEnabled:[[store databases] count]>0];
    [star setEnabled:[definitions count]>0]; [copyButton setEnabled:[definitions count]>0];
    [random setEnabled:[store totalEntryCount]>0];
    [smaller setEnabled:zoom>.5]; [larger setEnabled:zoom<4];
    [back configure:@"Back" label:@"" selected:NO palette:p];
    [forward configure:@"Forward" label:@"" selected:NO palette:p];
    NSString *destination = [sidebar isHidden] ? @"Browse" : @"Read";
    [browse setIcon:[sidebar isHidden] && NSWidth([browse frame]) >= 88*scale ? LMIconBack : -1];
    [browse configure:destination label:destination selected:NO palette:p];
    [random configure:@"Random Word" label:@"Random" selected:NO palette:p];
    [copyButton setIcon:NSWidth([copyButton frame]) >= 84*scale ? LMIconCopy : -1];
    [copyButton configure:@"Copy Definition" label:@"Copy" selected:NO palette:p];
    [star configure:favorite ? @"Remove from Favorites" : @"Save to Favorites" label:favorite ? @"Saved" : @"Save" selected:favorite palette:p];
    [clear configure:@"Clear Search" label:@"" selected:NO palette:p];
    [smaller configure:@"Smaller Text" label:@"−" selected:NO palette:p];
    [larger configure:@"Larger Text" label:@"" selected:NO palette:p];
    [actual configure:@"Actual Size" label:[NSString stringWithFormat:@"%.0f%%",zoom*100] selected:NO palette:p];
    [sections selectItemAtIndex:tab];
    for (int i=0;i<4;i++) [tabs[i] configure:titles[i] label:titles[i] selected:i==tab palette:p];
    [list setEmptyHint:[self currentEmptyHint]];
    NSString *line = message;
    BOOL error = line != nil;
    if ([history saveFailed]) { line = @"Couldn’t save history and favorites. Retry with Ctrl+S."; error = YES; }
    if (!line && !store) line = @"Opening offline dictionaries…";
    if (!line && tab == Search && request) line = @"Searching…";
    if (!line && tab == Search && ![hits count]) line = @"No matches. Try another spelling or dictionary.";
    if (!line && tab == Search && suggesting) line = @"No matches. Did you mean one of these?";
    if (!line && tab == History && ![[history recentWords] count]) line = @"No recent lookups";
    if (!line && tab == Favorites && ![[history favorites] count]) line = @"Use Save to add a favorite.";
    if (!line && tab == Links && ![links count]) line = @"This entry links to no other word.";
    if (!line && [store usingFallbackOnly]) line = [NSString stringWithFormat:@"Sample glossary · %lu offline entries",
        (unsigned long)[store totalEntryCount]];
    if (!line && [[store unavailable] count]) line = [NSString stringWithFormat:@"Unavailable dictionaries · %@",
        [[store unavailable] componentsJoinedByString:@", "]];
    if (!line) {
        line = [NSString stringWithFormat:@"%@ entries, all on this computer",LMFormatInteger([store totalEntryCount])];
    }
    if (![line isEqual:[status stringValue]]) [status setMessage:line error:error];
}
- (void)render {
    if (!word) return;
    LMPalette p = LMPaletteCurrent();
    LMConfigureTextViewLinks(text, p);
    NSRange selected = [text selectedRange];
    NSAttributedString *body = [LMDictFormatter formatDefinitions:definitions forWord:word
        baseFontSize:LMTypeBodySize*scale*zoom usingFallbackOnly:[store usingFallbackOnly]];
    [[text textStorage] setAttributedString:body];
    [text setToolTip:word];
    if (NSMaxRange(selected) <= [body length]) [text setSelectedRange:selected];
    [links release]; links = [crossReferences(body) copy];
    [text sizeToFit];
    LMTextRestore(text,&anchor);
}
- (void)appearance:(id)note {
    LMAppearanceRefresh();
    LMPalette p = LMPaletteCurrent();
    LMTextCapture(text,&anchor);
    scale = MIN(2,MAX(1,[[NSUserDefaults standardUserDefaults] doubleForKey:@"LumenTextScale"]));
    [sidebar setScrollTextScale:scale]; [reader setScrollTextScale:scale];
    [sidebar setBackgroundColor:LMColorSidebarBg()];
    [reader setBackgroundColor:LMColorSurfaceBg()];
    [text setBackgroundColor:LMColorSurfaceBg()];
    LMConfigureTextViewLinks(text, p);
    [text setSelectedTextAttributes:[NSDictionary dictionaryWithObjectsAndKeys:
        LMColorAccentSoft(),NSBackgroundColorAttributeName,LMColorInk(),NSForegroundColorAttributeName,nil]];
    [field setTextColor:LMColorInk()];
    [field setBackgroundColor:LMColorSurfaceBg()];
    LMSyncTextFieldEditor(field);
    for (id v in [surface subviews]) if ([v isKindOfClass:[NSControl class]])
        [v setFont:LMFont(LMTypeLabelSize*scale,NO)];
    [list setNeedsDisplay:YES];
    [progress setNeedsDisplay:YES];
    [status setNeedsDisplay:YES];
    [mark setNeedsDisplay:YES];
    [surface setNeedsDisplay:YES];
    [self render];
    [self layout];
}
- (void)publish {
    NSArray *rows = tab == Search ? hits : tab == History ? [history recentWords] : tab == Favorites ? [history favorites] : links;
    [list show:rows ?: [NSArray array] name:titles[tab] selected:word emptyHint:[self currentEmptyHint]];
    [list scrollPoint:NSMakePoint(0,scroll[tab])];
    [self update];
}
- (void)selectTab:(LMDictTab)index {
    BOOL changed = index != tab;
    if (changed) {
        [message release]; message = nil;
        submitted = NO;
        scroll[tab] = NSMinY([list visibleRect]);
        tab = index;
        [sidebar resetScroll];
    }
    page = LMList;
    animatingTab = changed;
    if ([sidebar isHidden]) [self layout];
    else if (![mark isHidden]) [mark selectRect:[tabs[tab] frame] palette:LMPaletteCurrent() animated:changed || [mark isAnimating]];
    animatingTab = NO;
    [self publish];
}
- (void)section:(id)sender {
    [self selectTab:sender == sections ? [sections indexOfSelectedItem] : [sender tag]];
}
- (void)changePane:(id)sender {
    [browse acknowledgePress];
    page = [sidebar isHidden] ? LMList : LMDetail;
    [self layout];
    [window makeFirstResponder:page == LMList ? (NSView *)list : text];
}

// The worker publishes a fully built, immutable index. Only the newest
// request may update the list or consume a pending Return.
- (void)load:(id)unused {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    LMDictStore *loaded = [[[LMDictStore alloc] init] autorelease];
    [loaded loadDefaultDictionaries];
    [self performSelectorOnMainThread:@selector(loaded:) withObject:loaded waitUntilDone:NO];
    [pool drain];
}
- (void)find:(NSDictionary *)job {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSString *key = [job objectForKey:@"query"], *filter = [job objectForKey:@"source"];
    NSArray *results;
    BOOL near = NO;
    if ([key length]) {
        results = [store searchQuery:key filterDictId:filter limit:80];
        near = ![results count];
        if (near) results = [store wordsCloseTo:key filterDictId:filter limit:8];
    } else {
        NSMutableArray *featured = [NSMutableArray array];
        for (NSString *name in [store featuredWords]) {
            NSMutableArray *badges = [NSMutableArray array];
            for (LMDictDefinition *d in [store lookupWord:name filterDictId:filter])
                if (![badges containsObject:[d shortBadge]]) [badges addObject:[d shortBadge]];
            if ([badges count]) [featured addObject:[LMDictSearchHit hitWithHeadword:name badges:badges]];
        }
        results = featured;
    }
    [self performSelectorOnMainThread:@selector(found:) withObject:[NSArray arrayWithObjects:job,results,[NSNumber numberWithBool:near],nil] waitUntilDone:NO];
    [pool drain];
}
- (void)search {
    if (!store) return;
    [worker cancelAllOperations];
    [request release];
    request = [[NSDictionary alloc] initWithObjectsAndKeys:query,@"query",source,@"source",nil];
    [hits release]; hits = nil; suggesting = NO;
    [self syncLoadingProgress:submitted];
    [worker addOperation:[[[NSInvocationOperation alloc] initWithTarget:self selector:@selector(find:) object:request] autorelease]];
    if (tab == Search) [self publish];
}
- (void)found:(NSArray *)reply {
    if (closing || request != [reply firstObject]) return;
    [request release]; request = nil;
    [self syncLoadingProgress:NO];
    hits = [[reply objectAtIndex:1] retain];
    suggesting = [[reply lastObject] boolValue] && [hits count];
    if (tab == Search) [self publish];
    if (submitted && tab == Search && [hits count]) [self open:headword([hits firstObject])];
    submitted = NO;
}
- (void)setQuery:(NSString *)value {
    editingQuery = NO;
    [query release]; query = [value copy];
    [field setStringValue:value];
    [[field currentEditor] setString:value];
    scroll[Search] = 0;
    [self search];
}
- (void)controlTextDidChange:(NSNotification *)note {
    if ([note object] != field) return;
    NSString *value = [[[field currentEditor] string] stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!value || [query isEqual:value]) return;
    // Retain the previous result page until a new word is actually opened.
    if (!editingQuery) [self remember];
    editingQuery = YES;
    if (![query length] && tab != Search) previousTab = tab;
    submitted = NO;
    [message release]; message = nil;
    [query release]; query = [value copy];
    scroll[Search] = 0;
    if (![query length]) editingQuery = NO;
    [self search];
    [self selectTab:[query length] ? Search : previousTab];
}
- (void)clear:(id)sender {
    [clear acknowledgePress];
    submitted = NO;
    [message release]; message = nil;
    [self setQuery:@""];
    [self selectTab:previousTab];
    [window makeFirstResponder:field];
}
- (void)submit:(id)sender {
    if (![query length]) return;
    previousTab = Search;
    [self selectTab:Search];
    submitted = request || !store;
    if (submitted) {
        [self syncLoadingProgress:YES];
        // Left alone, the field takes the keyboard back a moment after Return,
        // by then from the definition the search has opened.
        [field selectText:self];
    }
    if (!submitted && [hits count]) [self open:headword([hits firstObject])];
}
- (void)remember {
    if (![definitions count] || ![history visit]) return;
    LMTextCapture(text,&anchor);
    if (![sidebar isHidden]) scroll[tab] = NSMinY([list visibleRect]);
    [history remember:[NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithUnsignedInteger:anchor.character],@"character",
        [NSNumber numberWithDouble:anchor.offset],@"offset",
        [NSNumber numberWithDouble:zoom],@"zoom",nil]];
    if (!editingQuery) [history remember:[NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithDouble:scroll[tab]],@"scroll",
        [NSNumber numberWithInteger:tab],@"tab",query,@"query",nil]];
}
- (void)retrySave:(id)sender {
    [self remember];
    [history saveState];
    [self update];
}
- (void)closeDecision:(LMReview *)review {
    if (![review confirmed]) return;
    discard = YES;
    [window close];
}
- (BOOL)prepareToQuit {
    if (closing || discard) return YES;
    if ([LMPrintSheet cancelActiveIn:window]) return NO;
    if ([LMReview cancelActiveIn:window]) return NO;
    if (word) [self retrySave:self];
    if (![history saveFailed]) return YES;
    LMReview *review = [LMReview presentCheckpointFailureIn:window header:LMSizeHeader
        explanation:@"Dictionary couldn’t save history and favorites. Cancel to keep your changes and retry with Ctrl+S."
        target:self action:@selector(closeDecision:)];
    [review setTextScale:scale touch:NO rightToLeft:LMViewIsRTL(surface)];
    return NO;
}
- (BOOL)windowShouldClose:(id)sender { return [self prepareToQuit]; }
- (void)finish {
    if (closing) return;
    closing = YES;
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    progressScheduled = progressVisible = NO;
    [worker cancelAllOperations];
}
- (void)windowWillClose:(id)note { [self finish]; }

- (void)setSource:(NSString *)identifier {
    [source release]; source = [identifier copy];
    NSInteger i = [[scope menu] indexOfItemWithRepresentedObject:identifier];
    [scope selectItemAtIndex:MAX(0,i)];
}
- (void)showWord:(NSString *)target visit:(NSDictionary *)visit {
    NSArray *entries = [store lookupWord:target filterDictId:source];
    [message release]; message = nil;
    if (![entries count] && !visit && ![target isEqual:word]) {
        message = [[NSString alloc] initWithFormat:@"“%@” unavailable in %@. Try another dictionary.",target,[scope title]];
        [self update];
        return;
    }
    NSString *resolved = [[entries firstObject] headword] ?: target;
    if (!visit && [entries count]) [history recordVisit:resolved source:source];
    [text setSelectedRange:NSMakeRange(0,0)];
    [word release]; word = [resolved copy];
    [definitions release]; definitions = [entries copy];
    anchor = (LMTextAnchor){.character=[[visit objectForKey:@"character"] unsignedIntegerValue],
        .offset=[[visit objectForKey:@"offset"] doubleValue]};
    [reader resetScroll];
    [self render];
    [self publish];
}
- (void)open:(NSString *)target {
    if (!store || ![target length]) return;
    target = [[target copy] autorelease];
    submitted = NO;
    [self remember];
    [self showWord:target visit:nil];
    if (message) return;
    editingQuery = NO;
    page = LMDetail;
    if ([reader isHidden]) [self layout];
    [window makeFirstResponder:text];
}
- (void)restore:(NSDictionary *)visit {
    [self setSource:[visit objectForKey:@"source"]];
    zoom = MIN(4,MAX(.5,[[visit objectForKey:@"zoom"] doubleValue] ?: 1));
    tab = [[visit objectForKey:@"tab"] integerValue];
    if (tab > Links) tab = Search;
    [self setQuery:[visit objectForKey:@"query"] ?: @""];
    scroll[tab] = [[visit objectForKey:@"scroll"] doubleValue];
    page = LMDetail;
    [self showWord:[visit objectForKey:@"word"] visit:visit];
    [self layout];
    if (compact || [field currentEditor]) [window makeFirstResponder:text];
}
- (void)loaded:(LMDictStore *)loaded {
    if (closing) return;
    store = [loaded retain];
    [self syncLoadingProgress:NO];
    [[scope itemAtIndex:0] setRepresentedObject:@"all"];
    for (LMDictDatabase *db in [store databases]) {
        NSString *name = [db displayName];
        if ([scope itemWithTitle:name]) name = [NSString stringWithFormat:@"%@ · %@",name,[db dictId]];
        [scope addItemWithTitle:name];
        [[scope lastItem] setRepresentedObject:[db dictId]];
    }
    [[NSApp delegate] performSelector:@selector(installMainMenu)];
    [LMSidebarFor(surface,NO) installMenu:nil];
    NSDictionary *saved = [history resume];
    if (pendingWord) {
        NSString *target = [pendingWord autorelease];
        pendingWord = nil;
        [self showRequestedWord:target];
    } else if (![query length] && [saved isKindOfClass:[NSDictionary class]] &&
        [[saved objectForKey:@"word"] isKindOfClass:[NSString class]] &&
        [[saved objectForKey:@"source"] isKindOfClass:[NSString class]] &&
        [[scope menu] indexOfItemWithRepresentedObject:[saved objectForKey:@"source"]] >= 0 &&
        [[store lookupWord:[saved objectForKey:@"word"] filterDictId:[saved objectForKey:@"source"]] count]) {
        [history recordVisit:[saved objectForKey:@"word"] source:[saved objectForKey:@"source"]];
        [self restore:saved];
    } else {
        [self search];
        NSString *initial = [[store lookupWord:@"luminous" filterDictId:source] count] ? @"luminous" :
            [store randomWordFromDictId:source];
        if ([store totalEntryCount]) [self showWord:initial visit:nil];
        else { message = [@"No dictionary could be opened. Install Dictionary again in Store." copy]; [self update]; }
    }
    NSLog(@"LumenDictionary ready (%lu dicts, %lu entries)",(unsigned long)[[store databases] count],
          (unsigned long)[store totalEntryCount]);
}
// Words named by a launch flag, a search row or Assistant. Returns the headword shown, or nil.
- (NSString *)showRequestedWord:(NSString *)target {
    NSString *best = [store bestHeadwordFor:target filterDictId:source];
    if (!best && ![source isEqual:@"all"] && (best = [store bestHeadwordFor:target filterDictId:@"all"])) {
        [self remember];
        [self setSource:@"all"];
    }
    if (best) {
        [self open:best];
        [self setQuery:best];
        previousTab = Search;
        [self selectTab:Search];
        page = LMDetail;
        if (compact) [self layout];
        [window makeFirstResponder:text];
        return best;
    }
    // Keep the current page and list the closest spellings beside it.
    [self remember];
    submitted = NO;
    [self setQuery:target];
    editingQuery = YES;
    [self selectTab:Search];
    [message release];
    message = [[NSString alloc] initWithFormat:@"“%@” isn’t in the offline dictionaries.",target];
    [self update];
    return nil;
}

// org.lumenstep.MCP. LumenMenus exports these on the session bus.
- (NSDictionary *)lumenMCPContext {
    if (sessionLocked()) return refusal(@"Session is locked.");
    NSString *plain = [definitions count] ? [LMDictFormatter plainTextForDefinitions:definitions word:nil] : @"";
    NSString *shown = excerpt(plain,4096);
    return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:YES],@"running",
        [NSNumber numberWithBool:store == nil],@"loading",
        [titles[tab] lowercaseString],@"tab",source,@"dictionary",[scope title] ?: @"",@"dictionary_name",
        query,@"query",[NSNumber numberWithUnsignedInteger:suggesting ? 0 : [hits count]],@"match_count",
        word ?: @"",@"headword",shown,@"definition",
        [NSNumber numberWithBool:[shown length] < [plain length]],@"truncated",nil];
}
- (NSDictionary *)lumenMCPPerform:(NSString *)operation arguments:(NSDictionary *)args {
    if (sessionLocked()) return refusal(@"Session is locked.");
    BOOL show = [operation isEqual:@"open_word"];
    if (!show && ![operation isEqual:@"lookup"]) return refusal(@"Unknown Dictionary operation.");
    NSString *target = cleanWord([args objectForKey:@"word"]);
    if (!target) return refusal(@"Give a word to look up.");
    if (show) {
        if ([LMReview activeIn:window] || [LMPrintSheet activeIn:window] || [NSApp modalWindow])
            return refusal(@"Finish the open dialog in Dictionary first.");
        if ([window isMiniaturized]) [window deminiaturize:nil];
        [window makeKeyAndOrderFront:nil];
        [NSApp activateIgnoringOtherApps:YES];
        if (!store) {
            [pendingWord release]; pendingWord = [target copy];
            return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:YES],@"ok",target,@"word",
                [NSNumber numberWithBool:YES],@"opening",nil];
        }
        NSString *best = [self showRequestedWord:target];
        return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:YES],@"ok",best ?: target,@"word",
            [NSNumber numberWithBool:best != nil],@"found",nil];
    }
    if (!store) return refusal(@"Dictionary is still opening. Try again.");
    NSString *best = [store bestHeadwordFor:target filterDictId:@"all"];
    NSArray *entries = best ? [store lookupWord:best filterDictId:@"all"] : [NSArray array];
    if ([entries count] > 5) entries = [entries subarrayWithRange:NSMakeRange(0,5)];
    NSMutableArray *found = [NSMutableArray array];
    for (LMDictDefinition *entry in entries)
        [found addObject:[NSDictionary dictionaryWithObjectsAndKeys:[entry dictName],@"dictionary",[entry headword],@"headword",
            excerpt([LMDictFormatter plainTextForDefinitions:[NSArray arrayWithObject:entry] word:nil],4096),@"definition",nil]];
    NSArray *related = crossReferences([LMDictFormatter formatDefinitions:entries forWord:best
        baseFontSize:LMTypeBodySize usingFallbackOnly:NO]);
    if ([related count] > 50) related = [related subarrayWithRange:NSMakeRange(0,50)];
    return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:YES],@"ok",best ?: target,@"word",
        [NSNumber numberWithBool:best != nil],@"found",found,@"definitions",related,@"cross_references",nil];
}

- (void)setFilter:(NSString *)identifier {
    if (!store || [source isEqual:identifier]) return;
    submitted = NO;
    [self remember];
    [self setSource:identifier];
    [message release]; message = nil;
    scroll[Search] = 0;
    [self search];
    if (word) [self showWord:[[word copy] autorelease] visit:nil];
}
- (void)filter:(id)sender { [self setFilter:[[scope selectedItem] representedObject]]; }
- (void)selectFilterAll:(id)sender { [self setFilter:@"all"]; }
- (void)selectFilterMenuItem:(id)sender { [self setFilter:[sender representedObject]]; }

- (id)lumenNavigationIdentity {
    return [NSArray arrayWithObjects:[NSNumber numberWithInteger:page], [NSNumber numberWithInteger:tab],
        source ?: @"", word ?: @"", nil];
}

- (NSString *)lumenNavigationTitle:(NSInteger)direction at:(NSPoint)point {
    (void)point;
    if ([LMReview activeIn:window] || [LMPrintSheet activeIn:window]) return nil;
    if ([[window firstResponder] isKindOfClass:[LMChoiceMenu class]]) return nil;
    return [history wordInDirection:direction];
}
- (void)lumenNavigate:(NSInteger)direction at:(NSPoint)point {
    if (![self lumenNavigationTitle:direction at:point]) return;
    if (direction < 0) [self goBack:self]; else [self goForward:self];
}
- (void)goBack:(id)sender {
    if ([history canGoBack] && sender != back) [back acknowledgePress];
    submitted = NO;
    [self remember];
    if ([history goBack]) [self restore:[history visit]];
}
- (void)goForward:(id)sender {
    if ([history canGoForward] && sender != forward) [forward acknowledgePress];
    submitted = NO;
    [self remember];
    if ([history goForward]) [self restore:[history visit]];
}
- (void)openRandomWord:(id)sender {
    if (![store totalEntryCount]) return;
    if (sender != random) [random acknowledgePress];
    NSString *target = [store randomWordFromDictId:source];
    [self open:target];
    [self setQuery:target]; [self selectTab:Search];
    if (compact) { page = LMDetail; [self layout]; }
}
- (BOOL)textView:(NSTextView *)view clickedOnLink:(id)link atIndex:(NSUInteger)index {
    NSString *value = [link description], *prefix = @"lumen-dict://";
    if ([value hasPrefix:prefix]) [self open:[value substringFromIndex:[prefix length]]];
    return YES;
}
- (void)toggleFavoriteCurrent:(id)sender {
    if (![definitions count]) return;
    if (sender != star) [star acknowledgePress];
    if (![sidebar isHidden]) scroll[tab] = NSMinY([list visibleRect]);
    [history toggleFavorite:word];
    [self publish];
}
- (void)clearHistory:(id)sender {
    if (![[history recentWords] count]) return;
    LMReview *review = [LMReview presentIn:window header:LMSizeHeader title:@"Clear Dictionary history?"
        explanation:@"This permanently removes recent lookups, Back and Forward history and the saved reading position. Favorites stay saved."
        confirm:@"Clear History" target:self action:@selector(clearDecision:)];
    [review setTextScale:scale touch:NO rightToLeft:LMViewIsRTL(surface)];
}
- (void)clearDecision:(LMReview *)review {
    if (![review confirmed]) return;
    [history clearHistory];
    [self publish];
}
- (void)copyDefinition:(id)sender {
    NSText *editor = [field currentEditor];
    if (sender != copyButton && editor && [editor selectedRange].length) { [editor copy:self]; return; }
    if (sender != copyButton && [window firstResponder] == text && [text selectedRange].length) {
        LMCopyPlainText([[text string] substringWithRange:[text selectedRange]],text,NSZeroRect);
        return;
    }
    if ([definitions count]) {
        if (sender != copyButton) [copyButton acknowledgePress];
        LMCopyPlainText([LMDictFormatter plainTextForDefinitions:definitions word:word],
            copyButton,[copyButton bounds]);
    }
}
- (void)copyHeadword:(id)sender {
    if ([definitions count]) {
        [copyButton acknowledgePress];
        LMCopyPlainText(word,copyButton,[copyButton bounds]);
    }
}
- (void)printDefinition:(id)sender {
    (void)sender;
    if (![definitions count] || ![word length] || [LMReview activeIn:window] || [LMPrintSheet activeIn:window]) return;
    NSAttributedString *formatted = [LMDictFormatter formatDefinitions:definitions
                                                               forWord:word
                                                          baseFontSize:11.5
                                                     usingFallbackOnly:[store usingFallbackOnly]];
    NSMutableAttributedString *paperDoc = [[formatted mutableCopy] autorelease];
    NSColor *paperInk = [NSColor colorWithCalibratedRed:0.10 green:0.13 blue:0.19 alpha:1.0];
    NSColor *paperLink = [NSColor colorWithCalibratedRed:0.14 green:0.36 blue:0.78 alpha:1.0];
    NSUInteger len = [paperDoc length];
    NSRange run;
    for (NSUInteger i = 0; i < len; i = NSMaxRange(run)) {
        [paperDoc removeAttribute:NSBackgroundColorAttributeName range:NSMakeRange(i, 1)];
        id link = [paperDoc attribute:NSLinkAttributeName atIndex:i effectiveRange:&run];
        if (link) {
            [paperDoc removeAttribute:NSLinkAttributeName range:run];
            [paperDoc addAttribute:NSForegroundColorAttributeName value:paperLink range:run];
        } else {
            NSColor *fg = [paperDoc attribute:NSForegroundColorAttributeName atIndex:i effectiveRange:&run];
            NSColor *rgb = [fg colorUsingColorSpaceName:NSCalibratedRGBColorSpace];
            if (!rgb || ([rgb redComponent] * 0.2126 + [rgb greenComponent] * 0.7152 + [rgb blueComponent] * 0.0722) > 0.62) {
                [paperDoc addAttribute:NSForegroundColorAttributeName value:paperInk range:run];
            }
        }
    }
    NSString *plain = [LMDictFormatter plainTextForDefinitions:definitions word:word] ?: @"";
    NSAttributedString *plainDoc = [[[NSAttributedString alloc] initWithString:plain
        attributes:[NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(11.0, NO), NSFontAttributeName, paperInk, NSForegroundColorAttributeName, nil]] autorelease];

    LMTextPrintSource *src = [LMTextPrintSource sourceWithTitle:word
                                                 attributedText:paperDoc
                                                       subtitle:@"Dictionary"];
    [src setAlternateAttributedText:plainDoc
                        optionLabel:@"Format"
                       primaryTitle:@"Formatted Entry"
                     alternateTitle:@"Plain Text"
                       defaultIndex:0];
    LMPrintSheet *ps = [LMPrintSheet presentIn:window
                                        header:(LMHeaderClass() ? LMSizeHeader : 0)
                                        source:src
                                      delegate:nil];
    if (ps) [ps setTextScale:scale touch:NO rightToLeft:LMViewIsRTL(surface)];
}
- (void)zoomTo:(CGFloat)steps at:(NSPoint)point {
    [self setZoomScale:steps ? LMZoomBySteps(zoom,steps) : 1 at:point];
}
- (CGFloat)zoomScale { return word ? zoom : 0; }
- (void)setZoomScale:(CGFloat)value at:(NSPoint)point {
    CGFloat next = LMZoomTextScale(value);
    if (zoom == next || !word) return;
    if ([reader isHidden]) [self changePane:self];
    LMTextAnchor zoomAnchor = LMTextAnchorAtPoint(text,point);
    anchor = zoomAnchor;
    zoom = next;
    [self render];
    [self layout];
    anchor = zoomAnchor;
    LMTextRestore(text, &anchor);
}
- (NSPoint)zoomPoint {
    NSRect r = [text visibleRect];
    NSUInteger caret = [text selectedRange].location;
    if (caret && caret < [[text string] length]) {
        NSLayoutManager *manager = [text layoutManager];
        NSRange glyphs = [manager glyphRangeForCharacterRange:NSMakeRange(caret,1) actualCharacterRange:NULL];
        if (glyphs.length) {
            NSRect rect = [manager boundingRectForGlyphRange:glyphs inTextContainer:[text textContainer]];
            NSPoint origin = [text textContainerOrigin];
            NSPoint point = NSMakePoint(origin.x+NSMidX(rect),origin.y+NSMidY(rect));
            if (NSPointInRect(point,r)) return point;
        }
    }
    return NSMakePoint(NSMidX(r),NSMidY(r));
}
- (void)zoomIn:(id)sender {
    if (sender != larger) [larger acknowledgePress];
    [self zoomTo:1 at:[self zoomPoint]];
}
- (void)zoomOut:(id)sender {
    if (sender != smaller) [smaller acknowledgePress];
    [self zoomTo:-1 at:[self zoomPoint]];
}
- (void)zoomReset:(id)sender {
    if (sender != actual) [actual acknowledgePress];
    [self zoomTo:0 at:[self zoomPoint]];
}
- (void)focusSearch:(id)sender {
    if (!editingQuery) [self remember];
    editingQuery = YES;
    if (tab != Search) previousTab = tab;
    [self selectTab:Search]; [window makeFirstResponder:field]; [field selectText:self];
}
- (void)selectSearchTab:(id)sender { [self selectTab:Search]; [window makeFirstResponder:field]; }
- (void)selectHistoryTab:(id)sender { [self selectTab:History]; [window makeFirstResponder:list]; }
- (void)selectFavoritesTab:(id)sender { [self selectTab:Favorites]; [window makeFirstResponder:list]; }
- (void)selectLinksTab:(id)sender { [self selectTab:Links]; [window makeFirstResponder:list]; }
- (BOOL)handleKey:(NSEvent *)event {
    LMPrintSheet *printSheet = [LMPrintSheet activeIn:window];
    if (printSheet) return [printSheet performKeyEquivalent:event];
    LMReview *review = [LMReview activeIn:window];
    if (review) return [review performKeyEquivalent:event];
    NSString *s = [event charactersIgnoringModifiers];
    if (![s length] || ![window firstResponder] || [[window firstResponder] isKindOfClass:[LMChoiceMenu class]]) return NO;
    unichar c = [s characterAtIndex:0];
    if ([event modifierFlags] & NSAlternateKeyMask) return NO;
    if ([event modifierFlags] & (NSCommandKeyMask|NSControlKeyMask)) {
        if ([[s lowercaseString] isEqual:@"p"] && !([event modifierFlags] & NSShiftKeyMask)) {
            [self printDefinition:self];
            return YES;
        }
        if ([[s lowercaseString] isEqual:@"c"]) {
            if ([event modifierFlags] & NSShiftKeyMask) [self copyHeadword:self];
            else [self copyDefinition:self];
            return YES;
        }
        if (c == '=' || c == '+') { [self zoomIn:self]; return YES; }
        return NO;
    }
    if ([window firstResponder] == text) {
        NSRange selected = [text selectedRange];
        NSTextStorage *storage = [text textStorage];
        if (c == '\t' || c == NSBackTabCharacter) {
            BOOL reverse = c == NSBackTabCharacter || ([event modifierFlags] & NSShiftKeyMask);
            NSUInteger pos = reverse ? selected.location : NSMaxRange(selected);
            while (reverse ? pos > 0 : pos < [storage length]) {
                NSRange span;
                id link = [storage attribute:NSLinkAttributeName atIndex:reverse ? pos-1 : pos effectiveRange:&span];
                if (link) {
                    [text setSelectedRange:span]; [text scrollRangeToVisible:span];
                    NSAccessibilityPostNotificationWithUserInfo(text,NSAccessibilityAnnouncementRequestedNotification,
                        [NSDictionary dictionaryWithObject:[[text string] substringWithRange:span]
                            forKey:NSAccessibilityAnnouncementKey]);
                    return YES;
                }
                pos = reverse ? span.location : NSMaxRange(span);
            }
        }
        if (c == '\r' && selected.location < [storage length]) {
            id link = [storage attribute:NSLinkAttributeName atIndex:selected.location effectiveRange:NULL];
            if (link) return [self textView:text clickedOnLink:link atIndex:selected.location];
        }
    }
    if ([window firstResponder] == text && (c == NSPageDownFunctionKey || c == NSPageUpFunctionKey)) {
        if (c == NSPageDownFunctionKey) [text scrollPageDown:self];
        else [text scrollPageUp:self];
        return YES;
    }
    if (c == NSF6FunctionKey) {
        if (compact) [self changePane:self];
        else {
            page = [window firstResponder] == text ? LMList : LMDetail;
            [window makeFirstResponder:page == LMList ? (NSView *)list : text];
        }
        return YES;
    }
    if (c == 27 && [sidebar isHidden]) { [self changePane:self]; return YES; }
    if (c == 27 && [query length]) { [self clear:self]; return YES; }
    if (c == NSDownArrowFunctionKey && [field currentEditor]) {
        if ([[list lumenAccessibilityItemIDs] count]) {
            [list lumenAccessibilityFocusAtIndex:0]; [list selectRow:0];
        }
        return YES;
    }
    BOOL rtl = LMViewIsRTL(surface);
    for (int i=0;i<4;i++) if ([window firstResponder] == tabs[i] &&
        (c == NSLeftArrowFunctionKey || c == NSRightArrowFunctionKey)) {
        int step = ((c == NSRightArrowFunctionKey) ^ rtl) ? 1 : 3;
        [self selectTab:(i + step) % 4];
        [window makeFirstResponder:tabs[tab]];
        return YES;
    }
    return NO;
}
- (void)showAbout:(id)sender {
    NSRunInformationalAlertPanel(
        @"Dictionary",
        @"Words are looked up on this computer, in WordNet 3.0 and the Collaborative "
        @"International Dictionary of English. Nothing you look up is sent anywhere.\n\n"
        @"Based on DictionaryReader from the Étoilé project. Licensed under GPL-2.0-only.",
        @"OK", nil, nil);
}

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    SEL act = [item action];
    if ([LMReview activeIn:window] || [LMPrintSheet activeIn:window]) return NO;
    if (sel_isEqual(act,@selector(printDefinition:))) return [definitions count] > 0;
    if (sel_isEqual(act,@selector(retrySave:))) return [history saveFailed];
    if (sel_isEqual(act,@selector(clearHistory:))) return [[history recentWords] count] > 0;
    if (sel_isEqual(act,@selector(copyHeadword:))) return [definitions count] > 0;
    if (sel_isEqual(act,@selector(openRandomWord:))) return [store totalEntryCount] > 0;
    if (sel_isEqual(act,@selector(selectLinksTab:))) [item setState:tab == Links];
    if (sel_isEqual(act,@selector(goBack:))) return [history canGoBack];
    if (sel_isEqual(act,@selector(goForward:))) return [history canGoForward];
    if (sel_isEqual(act,@selector(selectSearchTab:)))
        [item setState:(tab == Search) ? NSOnState : NSOffState];
    else if (sel_isEqual(act,@selector(selectHistoryTab:)))
        [item setState:(tab == History) ? NSOnState : NSOffState];
    else if (sel_isEqual(act,@selector(selectFavoritesTab:)))
        [item setState:(tab == Favorites) ? NSOnState : NSOffState];
    else if (sel_isEqual(act,@selector(selectFilterAll:)))
        [item setState:[source isEqualToString:@"all"] ? NSOnState : NSOffState];
    else if (sel_isEqual(act,@selector(selectFilterMenuItem:)))
        [item setState:[source isEqualToString:[item representedObject]] ? NSOnState : NSOffState];
    else if (sel_isEqual(act,@selector(toggleFavoriteCurrent:))) {
        [item setState:[history isFavorite:word]];
        return [definitions count] > 0;
    }
    return YES;
}

@end
