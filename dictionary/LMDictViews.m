// SPDX-License-Identifier: GPL-2.0-or-later
#import "LMDictViews.h"
#import "../kit/LumenUtility.inc"
#import "../kit/LumenForm.inc"
#import "../kit/LumenBar.inc"
#import "../kit/LumenSelection.inc"
#import "../kit/LumenRowList.inc"
#import "../kit/LumenProgress.inc"
#import "../kit/LumenChoice.h"
#import "../kit/LumenClipboard.h"

static NSString *const titles[] = {@"Search", @"History", @"Favorites", @"Links"};

static void place(NSView *view, NSRect frame) {
    [view setHidden:NSIsEmptyRect(frame)];
    if (!NSIsEmptyRect(frame)) [view setFrame:frame];
}

static NSString *headword(id item) {
    return [item isKindOfClass:[LMDictSearchHit class]] ? [item headword] : item;
}

@interface LMDictController (Internal)
- (void)layout;
- (void)remember;
- (void)appearance:(id)note;
- (void)open:(NSString *)target;
- (void)search;
- (void)selectTab:(LMDictTab)index;
- (void)zoomTo:(CGFloat)value at:(NSPoint)point;
- (BOOL)handleKey:(NSEvent *)event;
- (void)update;
@end

@interface LMDictWindow : LMUtilityWindow
@end
@implementation LMDictWindow
// Preserve shifted shortcuts before GNUstep matches a lowercase menu key.
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    if ([event modifierFlags] & (NSCommandKeyMask|NSControlKeyMask)) {
        if ([LMReview activeIn:self]) {
            if ([[[event charactersIgnoringModifiers] lowercaseString] isEqual:@"w"]) [self performClose:nil];
            return YES;
        }
        if ([[self delegate] handleKey:event]) return YES;
    }
    return [super performKeyEquivalent:event];
}
- (void)sendEvent:(NSEvent *)event {
    if ([event type] == NSKeyDown && [[self delegate] handleKey:event]) return;
    [super sendEvent:event];
}
@end

@interface LMDictSurface : NSView
@end
@implementation LMDictSurface
- (BOOL)isFlipped { return YES; }
- (void)resizeSubviewsWithOldSize:(NSSize)size {
    [super resizeSubviewsWithOldSize:size];
    [[[self window] delegate] layout];
}
- (void)drawRect:(NSRect)dirty {
    [LMColorSurfaceBg() setFill];
    NSRectFill(dirty);
    [LMColorBorder() setFill];
    NSRectFill(NSMakeRect(0,NSHeight([self bounds])-LMSizeControl,NSWidth([self bounds]),LMStrokeRule));
}
@end

@interface LMDictText : NSTextView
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
    return menu;
}
- (NSString *)accessibilityHelp { return @"Ctrl+4 lists cross-references. Press Return on a word to open it."; }
- (void)scrollWheel:(NSEvent *)event {
    if ([event modifierFlags] & (NSControlKeyMask|NSCommandKeyMask)) {
        CGFloat steps = LMZoomSteps(event);
        if (steps) [[[self window] delegate] zoomTo:steps at:[self convertPoint:[event locationInWindow] fromView:nil]];
    } else [[self enclosingScrollView] scrollWheel:event];
}
@end

@interface LMDictList : LMRowList {
    NSArray *items;
    CGFloat rowHeight, scale;
}
- (void)show:(NSArray *)rows name:(NSString *)name selected:(NSString *)selected;
- (void)fit:(CGFloat)factor;
@end

@implementation LMDictList
- (void)dealloc { [items release]; [super dealloc]; }
- (void)fit:(CGFloat)factor {
    scale = factor;
    rowHeight = ceil(LMSizeRow*scale);
    NSSize size = [[self enclosingScrollView] contentSize];
    [self setFrameSize:NSMakeSize(size.width,MAX(size.height,rowHeight*[items count]))];
}
- (void)show:(NSArray *)rows name:(NSString *)name selected:(NSString *)selected {
    [items release]; items = [rows copy];
    [self setToolTip:name];
    NSMutableArray *keys = [NSMutableArray array];
    NSString *key = nil;
    for (id item in items) {
        NSString *label = headword(item);
        NSString *identifier = [NSString stringWithFormat:@"%@/%@",name,label];
        [keys addObject:identifier];
        if (selected && [label caseInsensitiveCompare:selected] == NSOrderedSame) key = identifier;
    }
    [self fit:scale];
    [self publishRows:keys selected:key];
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
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSUInteger i = floor(p.y/rowHeight);
    if (i < [items count]) [self lumenAccessibilityActivateAtIndex:i];
}
- (void)drawRect:(NSRect)dirty {
    [LMColorSidebarBg() setFill]; NSRectFill(dirty);
    if (!rowHeight) return;
    LMPalette p = LMPaletteCurrent();
    for (NSUInteger i = floor(MAX(0,NSMinY(dirty))/rowHeight); i < [items count] && i*rowHeight < NSMaxY(dirty); i++) {
        NSRect r = [self rectForRow:i];
        [self drawSelectionForRow:i inRect:NSInsetRect(r,LMSpace2,LMStrokeRule)];
        id item = [items objectAtIndex:i];
        BOOL selected = [[rowSelection indexes] containsIndex:i];
        CGFloat end = NSMaxX(r)-LMSpace4;
        if ([item isKindOfClass:[LMDictSearchHit class]]) {
            NSString *badge = [[item badges] componentsJoinedByString:@" · "];
            NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:LMFont(LMTypeCaptionSize*scale,YES),
                NSFontAttributeName, LMRawColor(p.mutedStrong),NSForegroundColorAttributeName,nil];
            badge = LMFit(badge,NSWidth(r)/2-LMSpace4,attrs);
            NSSize sz = [badge sizeWithAttributes:attrs];
            end -= sz.width;
            [badge drawAtPoint:NSMakePoint(end,round(NSMidY(r)-sz.height/2)) withAttributes:attrs];
            end -= LMSpace2;
        }
        NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:LMFont(LMTypeLabelSize*scale,selected),
            NSFontAttributeName,selected ? LMColorAccentText() : LMColorInk(),NSForegroundColorAttributeName,nil];
        NSString *label = LMFit(headword(item),end-LMSpace4,attrs);
        [label drawAtPoint:NSMakePoint(LMSpace4,round(NSMidY(r)-[label sizeWithAttributes:attrs].height/2)) withAttributes:attrs];
    }
}
@end

@implementation LMDictController
- (LMDictStore *)store { return store; }
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [window release]; [worker release]; [request release]; [store release]; [history release];
    [word release]; [query release]; [source release]; [hits release]; [links release];
    [definitions release]; [message release];
    [super dealloc];
}

- (LMBarButton *)button:(NSString *)name action:(SEL)action {
    LMBarButton *button = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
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
    if (LMHeaderClass()) [LMHeaderClass() attachTo:surface title:@"Dictionary" menuX:0];

    back = [self button:@"Back" action:@selector(goBack:)];
    forward = [self button:@"Forward" action:@selector(goForward:)];
    browse = [self button:@"Browse" action:@selector(changePane:)];
    random = [self button:@"Random" action:@selector(openRandomWord:)];
    star = [self button:@"Favorite" action:@selector(toggleFavoriteCurrent:)];
    copyButton = [self button:@"Copy Definition" action:@selector(copyDefinition:)];
    smaller = [self button:@"Smaller Text" action:@selector(zoomOut:)];
    actual = [self button:@"Actual Size" action:@selector(zoomReset:)];
    larger = [self button:@"Larger Text" action:@selector(zoomIn:)];
    field = [[[LMBarField alloc] initWithFrame:NSMakeRect(0,0,LMLayoutListMin,LMSizeControl)] autorelease];
    [[field cell] setPlaceholderString:@"Look up a word"];
    [[field cell] setScrollable:YES];
    [field setToolTip:@"Look up a word"];
    [field setDelegate:(id)self];
    [field setTarget:self]; [field setAction:@selector(submit:)];
    [surface addSubview:field];
    clear = [self button:@"Clear Search" action:@selector(clear:)];
    scope = [self choice:@"Dictionary source" action:@selector(filter:)];
    [scope addItemWithTitle:@"All Dictionaries"];
    sections = [self choice:@"Browse words" action:@selector(section:)];
    for (int i=0;i<4;i++) {
        [sections addItemWithTitle:titles[i]];
        tabs[i] = [self button:titles[i] action:@selector(section:)];
        [tabs[i] setTag:i];
    }
    mark = [[[LMBarMark alloc] initWithFrame:NSZeroRect] autorelease];
    [surface addSubview:mark];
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
    status = [[[LMTransferStatus alloc] initWithFrame:NSZeroRect] autorelease];
    [surface addSubview:status];
    [window setDelegate:(id)self];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(appearance:)
        name:LMAppearanceDidChangeNotification object:nil];
    [self appearance:nil];
    [[LMLifetime shared] handleTerminationOnMainThread];
    [window makeKeyAndOrderFront:nil];
    [window makeFirstResponder:field];
    worker = [NSOperationQueue new];
    [worker setMaxConcurrentOperationCount:1];
    [worker addOperation:[[[NSInvocationOperation alloc] initWithTarget:self selector:@selector(load:) object:nil] autorelease]];
}

- (void)layout {
    if (!text) return;
    LMTextCapture(text,&anchor);
    NSRect bounds = [surface bounds];
    CGFloat w = NSWidth(bounds), h = NSHeight(bounds);
    CGFloat target = MAX(LMSizeControl,ceil(LMTypeActionHeight*scale)+LMSpace3);
    CGFloat gap = LMSpace2;
    BOOL strip = w < 800*scale;
    CGFloat top = LMHeaderClass() ? LMSizeHeader : 0;
    CGFloat y = strip ? top+gap : gap;
    if (strip || !top) top = y+target+gap;
    NSRect work = NSMakeRect(0,top,w,h-top-LMSizeControl);
    LMColumnOptions options = {.hasList=YES,.page=page,.listWidth=LMLayoutListInitial*scale,
        .listMin=LMLayoutListMin*scale,.detailMin=LMLayoutDetailMin*scale};
    LMLayout layout = LMColumns(work,options);
    NSRect left = layout.list, right = layout.detail;
    compact = NSIsEmptyRect(left) || NSIsEmptyRect(right);
    CGFloat x = strip ? gap : LMLayoutNavigationInitial;
    CGFloat end = w-(strip || !top ? gap : LMHeaderControlsInset()+gap);
    place(browse,compact ? NSMakeRect(x,y,MIN(104*scale,w/3),target) : NSZeroRect);
    if (compact) x = NSMaxX([browse frame])+gap;
    place(back,NSMakeRect(x,y,target,target)); x += target+gap;
    place(forward,NSMakeRect(x,y,target,target)); x += target+gap;
    CGFloat action = ceil(80*scale);
    BOOL shortLabels = end-x < 2*action+gap;
    CGFloat saveWidth = shortLabels ? target : action;
    end -= saveWidth;
    place(star,NSMakeRect(end,y,saveWidth,target));
    end -= gap;
    place(copyButton,end-x >= action ? NSMakeRect(end-action,y,action,target) : NSZeroRect);
    if (![copyButton isHidden]) end -= action+gap;
    place(random,end-x >= action ? NSMakeRect(end-action,y,action,target) : NSZeroRect);
    if (![random isHidden]) end -= action+gap;
    CGFloat group = 2*target+ceil(60*scale);
    BOOL showZoom = end-x >= group+2*gap;
    x += gap;
    place(smaller,showZoom ? NSMakeRect(x,y,target,target) : NSZeroRect);
    place(actual,showZoom ? NSMakeRect(x+target,y,group-2*target,target) : NSZeroRect);
    place(larger,showZoom ? NSMakeRect(x+group-target,y,target,target) : NSZeroRect);

    BOOL hidden = NSIsEmptyRect(left);
    x = NSMinX(left)+LMSpace3;
    y = top+LMSpace3;
    CGFloat width = NSWidth(left)-2*LMSpace3;
    place(field,hidden ? NSZeroRect : NSMakeRect(x,y,width-target-gap,target));
    place(clear,hidden ? NSZeroRect : NSMakeRect(x+width-target,y,target,target));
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
    for (int i=0;i<4;i++) {
        CGFloat length = widths[i]+floor((width-total)/4);
        place(tabs[i],hidden || collapse ? NSZeroRect : NSMakeRect(x,y,length,target));
        x += length;
    }
    place(mark,hidden || collapse ? NSZeroRect : bounds);
    [mark selectRect:[tabs[tab] frame] color:LMPaletteCurrent().accentText animated:NO];
    y += target+gap;
    place(sidebar,hidden ? NSZeroRect : NSMakeRect(NSMinX(left),y,NSWidth(left)-LMStrokeRule,MAX(1,NSMaxY(work)-y)));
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
    [status setFrame:NSMakeRect(LMSpace4,h-LMSizeControl+LMSpace2,w-2*LMSpace4,LMTypeLabelHeight)];
    [surface setNeedsDisplay:YES];
    [self update];
}
- (void)update {
    LMPalette p = LMPaletteCurrent();
    BOOL favorite = [history isFavorite:word];
    [back setEnabled:[history canGoBack]]; [forward setEnabled:[history canGoForward]];
    [clear setEnabled:[query length]>0]; [scope setEnabled:[[store databases] count]>0];
    [star setEnabled:[definitions count]>0]; [copyButton setEnabled:[definitions count]>0];
    [random setEnabled:[store totalEntryCount]>0];
    [smaller setEnabled:zoom>.5]; [larger setEnabled:zoom<4];
    [back configure:@"Back" label:@"←" selected:NO palette:p];
    [forward configure:@"Forward" label:@"→" selected:NO palette:p];
    NSString *destination = [sidebar isHidden] ? @"Browse" : @"Read";
    [browse configure:destination label:destination selected:NO palette:p];
    [random configure:@"Random Word" label:@"Random" selected:NO palette:p];
    [copyButton configure:@"Copy Definition" label:@"Copy" selected:NO palette:p];
    NSString *save = favorite ? @"★ Saved" : @"☆ Save";
    if (NSWidth([star frame]) < 70*scale) save = favorite ? @"★" : @"☆";
    [star configure:favorite ? @"Remove from Favorites" : @"Save to Favorites" label:save selected:favorite palette:p];
    [clear configure:@"Clear Search" label:@"×" selected:NO palette:p];
    [smaller configure:@"Smaller Text" label:@"−" selected:NO palette:p];
    [larger configure:@"Larger Text" label:@"+" selected:NO palette:p];
    [actual configure:@"Actual Size" label:[NSString stringWithFormat:@"%.0f%%",zoom*100] selected:NO palette:p];
    [sections selectItemAtIndex:tab];
    for (int i=0;i<4;i++) [tabs[i] configure:titles[i] label:titles[i] selected:i==tab palette:p];
    NSString *line = message;
    BOOL error = line != nil;
    if ([history saveFailed]) { line = @"Couldn’t save history and favorites. Retry with Ctrl+S."; error = YES; }
    if (!line && !store) line = @"Opening offline dictionaries…";
    if (!line && tab == Search && request) line = @"Searching…";
    if (!line && tab == Search && ![hits count]) line = @"No matches. Try another spelling or dictionary.";
    if (!line && tab == History && ![[history recentWords] count]) line = @"No recent lookups";
    if (!line && tab == Favorites && ![[history favorites] count]) line = @"Use Save to add a favorite.";
    if (!line && tab == Links && ![links count]) line = @"No cross-references in this entry";
    if (!line && [store usingFallbackOnly]) line = [NSString stringWithFormat:@"Sample glossary · %lu offline entries",
        (unsigned long)[store totalEntryCount]];
    if (!line && [[store unavailable] count]) line = [NSString stringWithFormat:@"Unavailable dictionaries · %@",
        [[store unavailable] componentsJoinedByString:@", "]];
    if (!line) {
        NSString *count = [NSNumberFormatter localizedStringFromNumber:[NSNumber numberWithUnsignedInteger:[store totalEntryCount]]
            numberStyle:NSNumberFormatterDecimalStyle];
        line = [NSString stringWithFormat:@"Offline · %@ entries",count];
    }
    if (![line isEqual:[status stringValue]]) [status setMessage:line error:error];
}
- (void)render {
    if (!word) return;
    NSRange selected = [text selectedRange];
    NSAttributedString *body = [LMDictFormatter formatDefinitions:definitions forWord:word
        baseFontSize:LMTypeBodySize*scale*zoom usingFallbackOnly:[store usingFallbackOnly]];
    [[text textStorage] setAttributedString:body];
    [text setToolTip:word];
    if (NSMaxRange(selected) <= [body length]) [text setSelectedRange:selected];
    NSMutableOrderedSet *targets = [NSMutableOrderedSet orderedSet];
    for (NSUInteger i=0; i<[body length];) {
        NSRange range;
        NSString *link = [body attribute:NSLinkAttributeName atIndex:i effectiveRange:&range];
        if ([link hasPrefix:@"lumen-dict://"]) [targets addObject:[link substringFromIndex:[@"lumen-dict://" length]]];
        i = NSMaxRange(range);
    }
    [links release]; links = [[targets array] copy];
    [text sizeToFit];
    LMTextRestore(text,&anchor);
}
- (void)appearance:(id)note {
    LMTextCapture(text,&anchor);
    scale = MIN(2,MAX(1,[[NSUserDefaults standardUserDefaults] doubleForKey:@"LumenTextScale"]));
    [sidebar setScrollTextScale:scale]; [reader setScrollTextScale:scale];
    [sidebar setBackgroundColor:LMColorSidebarBg()];
    [reader setBackgroundColor:LMColorSurfaceBg()];
    [text setBackgroundColor:LMColorSurfaceBg()];
    [text setLinkTextAttributes:[NSDictionary dictionaryWithObjectsAndKeys:
        LMColorAccentText(),NSForegroundColorAttributeName,
        [NSNumber numberWithInt:NSUnderlineStyleSingle],NSUnderlineStyleAttributeName,
        [NSCursor pointingHandCursor],NSCursorAttributeName,nil]];
    [text setSelectedTextAttributes:[NSDictionary dictionaryWithObjectsAndKeys:
        LMColorAccentSoft(),NSBackgroundColorAttributeName,LMColorInk(),NSForegroundColorAttributeName,nil]];
    [field setTextColor:LMColorInk()]; [field setBackgroundColor:LMColorSurfaceBg()];
    [[field currentEditor] setTextColor:LMColorInk()];
    for (id v in [surface subviews]) if ([v isKindOfClass:[NSControl class]])
        [v setFont:LMFont(LMTypeLabelSize*scale,NO)];
    [list setNeedsDisplay:YES]; [status setNeedsDisplay:YES];
    [self render];
    [self layout];
}
- (void)publish {
    NSArray *rows = tab == Search ? hits : tab == History ? [history recentWords] : tab == Favorites ? [history favorites] : links;
    [list show:rows ?: [NSArray array] name:titles[tab] selected:word];
    [list scrollPoint:NSMakePoint(0,scroll[tab])];
    [self update];
}
- (void)selectTab:(LMDictTab)index {
    if (index != tab) {
        [message release]; message = nil;
        submitted = NO;
        scroll[tab] = NSMinY([list visibleRect]);
        tab = index;
        [sidebar resetScroll];
    }
    page = LMList;
    if ([sidebar isHidden]) [self layout];
    [mark selectRect:[tabs[tab] frame] color:LMPaletteCurrent().accentText animated:YES];
    [self publish];
}
- (void)section:(id)sender {
    [self selectTab:sender == sections ? [sections indexOfSelectedItem] : [sender tag]];
}
- (void)changePane:(id)sender {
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
    if ([key length]) results = [store searchQuery:key filterDictId:filter limit:80];
    else {
        NSMutableArray *featured = [NSMutableArray array];
        for (NSString *name in [store featuredWords]) {
            NSMutableArray *badges = [NSMutableArray array];
            for (LMDictDefinition *d in [store lookupWord:name filterDictId:filter])
                if (![badges containsObject:[d shortBadge]]) [badges addObject:[d shortBadge]];
            if ([badges count]) [featured addObject:[LMDictSearchHit hitWithHeadword:name badges:badges]];
        }
        results = featured;
    }
    [self performSelectorOnMainThread:@selector(found:) withObject:[NSArray arrayWithObjects:job,results,nil] waitUntilDone:NO];
    [pool drain];
}
- (void)search {
    if (!store) return;
    [worker cancelAllOperations];
    [request release];
    request = [[NSDictionary alloc] initWithObjectsAndKeys:query,@"query",source,@"source",nil];
    [hits release]; hits = nil;
    [worker addOperation:[[[NSInvocationOperation alloc] initWithTarget:self selector:@selector(find:) object:request] autorelease]];
    if (tab == Search) [self publish];
}
- (void)found:(NSArray *)reply {
    if (closing || request != [reply firstObject]) return;
    [request release]; request = nil;
    hits = [[reply lastObject] retain];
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
    LMReview *review = [LMReview activeIn:window];
    if (review) { [review cancel:self]; return NO; }
    if (word) [self retrySave:self];
    if (![history saveFailed]) return YES;
    review = [LMReview presentIn:window header:LMSizeHeader title:@"Close without saving?"
        explanation:@"Dictionary couldn’t save history and favorites. Cancel to keep your changes and retry with Ctrl+S."
        confirm:@"Close Without Saving" target:self action:@selector(closeDecision:)];
    [review setTextScale:scale touch:NO rightToLeft:NO];
    return NO;
}
- (BOOL)windowShouldClose:(id)sender { return [self prepareToQuit]; }
- (void)finish {
    if (closing) return;
    closing = YES;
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
    [[scope itemAtIndex:0] setRepresentedObject:@"all"];
    for (LMDictDatabase *db in [store databases]) {
        NSString *name = [db displayName];
        if ([scope itemWithTitle:name]) name = [NSString stringWithFormat:@"%@ · %@",name,[db dictId]];
        [scope addItemWithTitle:name];
        [[scope lastItem] setRepresentedObject:[db dictId]];
    }
    [[NSApp delegate] performSelector:@selector(installMainMenu)];
    NSDictionary *saved = [history resume];
    if (![query length] && [saved isKindOfClass:[NSDictionary class]] &&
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
        else { message = [@"No dictionaries available. Install dict-wn or dict-gcide." copy]; [self update]; }
    }
    NSLog(@"LumenDictionary ready (%lu dicts, %lu entries)",(unsigned long)[[store databases] count],
          (unsigned long)[store totalEntryCount]);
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

- (void)goBack:(id)sender {
    submitted = NO;
    [self remember];
    if ([history goBack]) [self restore:[history visit]];
}
- (void)goForward:(id)sender {
    submitted = NO;
    [self remember];
    if ([history goForward]) [self restore:[history visit]];
}
- (void)openRandomWord:(id)sender {
    if (![store totalEntryCount]) return;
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
    if (![sidebar isHidden]) scroll[tab] = NSMinY([list visibleRect]);
    [history toggleFavorite:word];
    [self publish];
}
- (void)clearHistory:(id)sender {
    if (![[history recentWords] count]) return;
    LMReview *review = [LMReview presentIn:window header:LMSizeHeader title:@"Clear Dictionary history?"
        explanation:@"This permanently removes recent lookups, Back and Forward history and the saved reading position. Favorites stay saved."
        confirm:@"Clear History" target:self action:@selector(clearDecision:)];
    [review setTextScale:scale touch:NO rightToLeft:NO];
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
    if ([definitions count]) LMCopyPlainText([LMDictFormatter plainTextForDefinitions:definitions word:word],
        copyButton,[copyButton bounds]);
}
- (void)copyHeadword:(id)sender {
    if ([definitions count]) LMCopyPlainText(word,copyButton,[copyButton bounds]);
}
- (void)zoomTo:(CGFloat)steps at:(NSPoint)point {
    CGFloat next = MIN(4,MAX(.5,steps ? LMZoomBySteps(zoom,steps) : 1));
    if (zoom == next || !word) return;
    if ([reader isHidden]) [self changePane:self];
    anchor = LMTextAnchorAtPoint(text,point);
    zoom = next;
    [self render];
    [self layout];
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
- (void)zoomIn:(id)sender { [self zoomTo:1 at:[self zoomPoint]]; }
- (void)zoomOut:(id)sender { [self zoomTo:-1 at:[self zoomPoint]]; }
- (void)zoomReset:(id)sender { [self zoomTo:0 at:[self zoomPoint]]; }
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
    LMReview *review = [LMReview activeIn:window];
    if (review) return [review performKeyEquivalent:event];
    if ([event modifierFlags] & NSAlternateKeyMask) return NO;
    NSString *s = [event charactersIgnoringModifiers];
    if (![s length] || ![window firstResponder] || [[window firstResponder] isKindOfClass:[LMChoiceMenu class]]) return NO;
    unichar c = [s characterAtIndex:0];
    if ([event modifierFlags] & (NSCommandKeyMask|NSControlKeyMask)) {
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
        else [window makeFirstResponder:[window firstResponder] == text ? (NSView *)list : text];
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
    for (int i=0;i<4;i++) if ([window firstResponder] == tabs[i] &&
        (c == NSLeftArrowFunctionKey || c == NSRightArrowFunctionKey)) {
        [self selectTab:(i+(c == NSRightArrowFunctionKey ? 1 : 3))%4];
        [window makeFirstResponder:tabs[tab]];
        return YES;
    }
    return NO;
}
- (void)showAbout:(id)sender {
    NSRunInformationalAlertPanel(
        @"Lumen Dictionary",
        @"Offline dictionary for LumenStep, modernizing GNUstep Étoilé DictionaryReader.\n\n"
        @"Reads local Debian RFC 2229 DICT databases (WordNet 3.0, GCIDE) directly "
        @"with dictzip random access, live search, clickable cross-references, "
        @"history navigation, and persistent favorites.\n\n"
        @"Combined work licensed under GPL-2.0-only.",
        @"OK", nil, nil);
}

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    SEL act = [item action];
    if ([LMReview activeIn:window]) return NO;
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
