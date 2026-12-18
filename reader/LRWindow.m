// SPDX-License-Identifier: GPL-3.0-or-later
#import "LRWindow.h"
#import "LRHTMLRenderer.h"
#import "LROPMLCodec.h"
#import "../kit/LumenUtility.inc"
#import "../kit/LumenBar.inc"
#import "../kit/LumenForm.inc"
#import "../kit/LumenProgress.inc"
#import "../kit/LumenSelection.inc"
#import "../kit/LumenRowList.inc"
#import "../kit/LumenIcons.h"

@interface LRReaderController (Private)
- (void)layoutAll;
- (void)appearanceChanged:(NSNotification *)note;
- (BOOL)textView:(NSTextView *)text clickedOnLink:(id)link atIndex:(NSUInteger)index;
- (BOOL)saveLibrary;
- (BOOL)available:(SEL)action;
- (void)reload;
- (void)updateStatus;
- (void)drawSurface;
- (void)restyleReader;
- (BOOL)handleKey:(NSEvent *)event;
- (void)choose:(id)scope;
- (void)startFetchForFeed:(LRFeed *)feed;
- (void)cancelForm:(id)sender;
- (void)setBanner:(NSString *)text isError:(BOOL)error;
@end

@interface LRReaderWindow : LMUtilityWindow
@end
@implementation LRReaderWindow
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    if (([event modifierFlags] & (NSControlKeyMask|NSCommandKeyMask)) &&
        [(LRReaderController *)[self delegate] handleKey:event]) return YES;
    return [super performKeyEquivalent:event];
}
- (void)sendEvent:(NSEvent *)event {
    if ([event type] == NSKeyDown && [(LRReaderController *)[self delegate] handleKey:event]) return;
    [super sendEvent:event];
}
@end

@interface LRSurface : NSView
@end
@implementation LRSurface
- (NSUserInterfaceLayoutDirection)userInterfaceLayoutDirection {
    return [[NSUserDefaults standardUserDefaults] boolForKey:@"LumenRightToLeft"] ?
        NSUserInterfaceLayoutDirectionRightToLeft : [super userInterfaceLayoutDirection];
}
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty { [(LRReaderController *)[[self window] delegate] drawSurface]; }
@end

static void label(NSString *s, NSRect box, CGFloat size, BOOL bold, unsigned color, BOOL rtl) {
    if (NSIsEmptyRect(box)) return;
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:LMFont(size,bold), NSFontAttributeName,
        LMRawColor(color), NSForegroundColorAttributeName,nil];
    NSString *fit = LMFit(s, NSWidth(box), attrs);
    NSSize extent = [fit sizeWithAttributes:attrs];
    [fit drawAtPoint:NSMakePoint(rtl ? NSMaxX(box)-extent.width : NSMinX(box),
        round(NSMidY(box)-extent.height/2)) withAttributes:attrs];
}

static NSString *lrRelativeTimeString(NSDate *date) {
    if (!date) return @"";
    NSTimeInterval diff = [[NSDate date] timeIntervalSinceDate:date];
    if (diff < 0) diff = 0;
    if (diff < 60) return @"Just now";
    if (diff < 3600) return [NSString stringWithFormat:@"%dm ago", (int)(diff / 60)];
    if (diff < 86400) return [NSString stringWithFormat:@"%dh ago", (int)(diff / 3600)];
    if (diff < 172800) return @"Yesterday";
    NSDateFormatter *df = [[[NSDateFormatter alloc] init] autorelease];
    [df setDateFormat:@"MMM d"];
    return [df stringFromDate:date] ?: @"";
}

static NSString *lrFullDateString(NSDate *date) {
    if (!date) return @"";
    NSDateFormatter *df = [[[NSDateFormatter alloc] init] autorelease];
    [df setDateFormat:@"MMM d, yyyy · HH:mm"];
    return [df stringFromDate:date] ?: @"";
}

// ============================================================================
// Navigation contains smart collections, folders and subscriptions. The article
// list uses the same focus/selection contract, including offscreen AT-SPI rows.
@interface LRRows : LMRowList {
    LRReaderController *owner;
    NSArray *items;
    BOOL navigation, rtl;
    CGFloat scale, step, target;
    NSString *pressedStar;
}
- (id)initWithOwner:(LRReaderController *)controller navigation:(BOOL)nav;
- (void)publish:(NSArray *)values selected:(NSString *)key;
- (void)resize:(CGFloat)factor rtl:(BOOL)mirror target:(CGFloat)minimum;
- (void)revealSelection;
@end

@implementation LRRows
- (id)initWithOwner:(LRReaderController *)controller navigation:(BOOL)nav {
    if ((self = [super initWithFrame:NSMakeRect(0,0,100,100)])) {
        owner = controller;
        navigation = nav;
        step = LMSizeRow;
    }
    return self;
}
- (void)dealloc { [items release]; [pressedStar release]; [super dealloc]; }
- (NSString *)accessibilityLabel { return navigation ? @"Subscriptions" : @"Articles"; }
- (NSRect)rectForRow:(NSUInteger)i {
    return NSMakeRect(LMSpace2,LMSpace2+i*step,NSWidth([self bounds])-2*LMSpace2,step);
}
- (void)resize:(CGFloat)factor rtl:(BOOL)mirror target:(CGFloat)minimum {
    scale = factor; rtl = mirror; target = minimum;
    step = navigation ? MAX(target,ceil(LMTypeLabelHeight*scale)+LMSpace4) :
        MAX(LMSizeMessageRow,ceil((2*LMTypeCaptionHeight+LMTypeLabelHeight)*scale)+LMSpace5);
    NSSize size = [[self enclosingScrollView] contentSize];
    [self setFrameSize:NSMakeSize(size.width, MAX(size.height,[items count]*step+2*LMSpace2))];
}
- (void)publish:(NSArray *)values selected:(NSString *)key {
    CGFloat y = NSMinY([self visibleRect]);
    NSUInteger top = floor(MAX(0,y-LMSpace2)/step);
    NSArray *old = [rowSelection keys];
    NSString *first = top < [old count] ? [[[old objectAtIndex:top] retain] autorelease] : nil;
    NSMutableArray *keys = [NSMutableArray array];
    for (id item in values) {
        if ([item isKindOfClass:[LRFeed class]]) [keys addObject:[@"feed:" stringByAppendingString:[item feedId]]];
        else if ([item isKindOfClass:[NSString class]]) [keys addObject:[@"folder:" stringByAppendingString:item]];
        else if (navigation) [keys addObject:[item stringValue]];
        else [keys addObject:[item rowKey]];
    }
    [items release]; items = [values copy];
    [self publishRows:keys selected:key];
    [self resize:scale ?: 1 rtl:rtl target:target ?: LMSizeTarget];
    NSUInteger moved = first ? [keys indexOfObject:first] : NSNotFound;
    if (moved != NSNotFound && moved != top)
        [self scrollPoint:NSMakePoint(0,y+((NSInteger)moved-(NSInteger)top)*step)];
}
- (void)revealSelection {
    NSUInteger i = [[rowSelection indexes] firstIndex];
    if (i != NSNotFound) [self scrollRectToVisible:[self rectForRow:i]];
}
- (NSString *)nameFor:(id)item count:(NSUInteger *)count {
    LRStore *store = [owner store];
    if ([item isKindOfClass:[LRFeed class]]) {
        *count = [item unreadCount];
        return [item title];
    }
    if ([item isKindOfClass:[NSString class]]) {
        *count = 0;
        for (LRFeed *feed in [store feedsInFolder:item]) *count += [feed unreadCount];
        return item;
    }
    switch ([item intValue]) {
        case LRFilterUnread: *count = [store totalUnreadCount]; return @"Unread";
        case LRFilterFavorites: *count = [store totalFavoriteCount]; return @"Favorites";
        default: *count = [store totalArticleCount]; return @"All Articles";
    }
}
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    if (i >= [items count]) return nil;
    id item = [items objectAtIndex:i];
    if (navigation) {
        NSUInteger n;
        NSString *title = [self nameFor:item count:&n];
        if ([item isKindOfClass:[LRFeed class]])
            return [NSString stringWithFormat:@"%@, %@, %lu unread, %@",title,[item folderName],
                (unsigned long)n,[item lastError] ?: ([item isFetching] ? @"Refreshing" : @"")];
        return [NSString stringWithFormat:@"%@, %lu%@",title,(unsigned long)n,
            [item isKindOfClass:[NSString class]] ? @" unread in folder" : @""];
    }
    return [NSString stringWithFormat:@"%@, %@, %@%@, %@",[item title],
        [[[owner store] feedWithId:[item feedId]] title], [item isRead] ? @"Read" : @"Unread",
        [item isFavorite] ? @", Favorite" : @"", lrFullDateString([item publishedAt])];
}
- (BOOL)selectRow:(NSUInteger)i {
    if (i >= [items count]) return NO;
    if (navigation) [owner choose:[items objectAtIndex:i]];
    else [owner selectArticleAtIndex:i];
    return YES;
}
- (BOOL)activateRow:(NSUInteger)i {
    if (![self selectRow:i]) return NO;
    if (navigation) [owner showList:self]; else [owner showDetail:self];
    return YES;
}
- (NSRect)star:(NSRect)row {
    return LMLogicalRect(row, NSMakeRect(NSMaxX(row)-target,NSMinY(row),target,target),rtl);
}
- (NSUInteger)indexAt:(NSPoint)point {
    if (point.y < LMSpace2) return NSNotFound;
    NSUInteger i = floor((point.y-LMSpace2)/step);
    return i < [items count] && NSPointInRect(point,[self rectForRow:i]) ? i : NSNotFound;
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSUInteger i = [self indexAt:p];
    [pressedStar release]; pressedStar = nil;
    if (i == NSNotFound) return;
    [[self window] makeFirstResponder:self];
    if (!navigation && NSPointInRect(p,[self star:[self rectForRow:i]])) {
        pressedStar = [[[items objectAtIndex:i] rowKey] copy];
        return;
    }
    [rowSelection focusIndex:i];
    if (navigation || [event clickCount] == 2 || NSWidth([[[self window] contentView] bounds]) <= NSWidth([[self enclosingScrollView] frame])+LMStrokeRule)
        [self activateRow:i];
    else [self selectRow:i];
}
- (void)mouseUp:(NSEvent *)event {
    if (!pressedStar) return;
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSUInteger i = [self indexAt:p];
    if (i != NSNotFound && NSPointInRect(p,[self star:[self rectForRow:i]]) &&
        [pressedStar isEqual:[[items objectAtIndex:i] rowKey]])
        [owner toggleFavoriteForArticle:[items objectAtIndex:i]];
    [pressedStar release]; pressedStar = nil;
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    CGFloat caption = LMTypeCaptionSize*scale, body = LMTypeLabelSize*scale;
    if (![items count] && !navigation) {
        label([[owner searchQuery] length] ? @"No matching articles" : @"No articles here",
            NSInsetRect([self rectForRow:0],LMSpace2,0),body,YES,p.mutedStrong,rtl);
    }
    for (NSUInteger i = floor(MAX(0,NSMinY(dirty)-LMSpace2)/step); i < [items count]; i++) {
        NSRect row = [self rectForRow:i];
        if (NSMinY(row) > NSMaxY(dirty)) break;
        [self drawSelectionForRow:i inRect:row];
        id item = [items objectAtIndex:i];
        CGFloat x = NSMinX(row)+LMSpace2, y = NSMinY(row), w = NSWidth(row)-LMSpace4;
        if (navigation) {
            BOOL feed = [item isKindOfClass:[LRFeed class]];
            BOOL group = [item isKindOfClass:[NSString class]];
            NSUInteger n;
            NSString *title = [self nameFor:item count:&n];
            CGFloat icon = LMSizeIcon, gap = icon+LMSpace2, countWidth = (n>99 ? LMSpace7 : LMSpace5)*scale;
            if (feed) { x += LMSpace3; w -= LMSpace3; }
            NSRect symbol = LMLogicalRect(row,NSMakeRect(x,NSMidY(row)-icon/2,icon,icon),rtl);
            if (feed) {
                [LMRawColor(LMAccentForWhiteText([item accentHex])) set];
                [[NSBezierPath bezierPathWithRoundedRect:symbol xRadius:LMRadiusSelection yRadius:LMRadiusSelection] fill];
                label([item monogram],NSInsetRect(symbol,1,0),10,YES,LMPaletteLightCanvas,NO);
            } else if (!group && [item intValue] == LRFilterFavorites)
                label(@"★",symbol,LMTypeHeadingSize,YES,p.warning,NO);
            else LMDrawIcon(group ? LMIconFolder : [item intValue] ? LMIconDocument : LMIconList,
                            symbol,LMRawColor(group ? p.mutedStrong : p.accentText),rtl);
            label(title,LMLogicalRect(row,NSMakeRect(x+gap,y,w-gap-countWidth,step),rtl),
                  group ? caption : body,group,group ? p.mutedStrong : p.ink,rtl);
            BOOL failed = feed && [[item lastError] length];
            NSString *amount = failed ? @"!" : feed && [item isFetching] ? @"…" : n > 99 ? @"99+" :
                n ? [NSString stringWithFormat:@"%lu",(unsigned long)n] : @"";
            label(amount,LMLogicalRect(row,NSMakeRect(x+w-countWidth,y,countWidth,step),rtl),
                  caption,YES,failed ? p.critical : p.accentText,!rtl);
        } else {
            LRArticle *a = item;
            CGFloat line = ceil(LMTypeCaptionHeight*scale);
            y += LMSpace2;
            if (![a isRead]) {
                [LMRawColor(p.accentFill) set];
                [[NSBezierPath bezierPathWithOvalInRect:LMLogicalRect(row,NSMakeRect(x,y+line/2-4,8,8),rtl)] fill];
            }
            NSString *meta = [NSString stringWithFormat:@"%@  ·  %@",[[[owner store] feedWithId:[a feedId]] title],
                              lrRelativeTimeString([a publishedAt])];
            label(meta,LMLogicalRect(row,NSMakeRect(x+LMSpace3,y,w-target-LMSpace2,line),rtl),
                  caption,![a isRead],p.accentText,rtl);
            label([a isFavorite] ? @"★" : @"☆",NSInsetRect([self star:row],(target-LMSizeIcon)/2,0),
                  LMTypeHeadingSize,NO,[a isFavorite] ? p.warning : p.mutedStrong,rtl);
            y += line;
            label([a title],LMLogicalRect(row,NSMakeRect(x,y,w-target+LMSpace2,step-2*line-LMSpace4),rtl),
                  body,![a isRead],p.ink,rtl);
            // Bound text measurement while scrolling past full-length articles.
            NSString *excerpt = [a plainText];
            if ([excerpt length] > 512)
                excerpt = [excerpt substringToIndex:NSMaxRange([excerpt rangeOfComposedCharacterSequenceAtIndex:511])];
            label(excerpt,
                  NSMakeRect(x,NSMaxY(row)-line-LMSpace2,w,line),caption,NO,p.mutedStrong,rtl);
        }
    }
}
@end

@implementation LRReaderController
- (LRStore *)store { return store; }
- (NSWindow *)window { return window; }
- (NSArray *)visibleArticles { return visibleArticles; }
- (NSString *)searchQuery { return searchQuery; }
- (NSUInteger)index {
    return selectedArticleId ? [[list lumenAccessibilityItemIDs] indexOfObject:selectedArticleId] : NSNotFound;
}
- (LRArticle *)selectedArticle {
    NSUInteger i = [self index];
    return i < [visibleArticles count] ? [visibleArticles objectAtIndex:i] : nil;
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [articleTextView setDelegate:nil];
    [window setDelegate:nil];
    [window release]; [store release]; [fetcher release]; [history release];
    [selectedFeedId release]; [folder release]; [selectedArticleId release]; [searchQuery release];
    [visibleArticles release]; [renderedKey release]; [renderedSource release];
    [positions release]; [visits release]; [bannerText release]; [pendingLink release];
    [super dealloc];
}
- (LMBarButton *)button:(NSString *)title action:(SEL)action {
    LMBarButton *b = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [b configure:title label:title selected:NO palette:LMPaletteCurrent()];
    [b setTarget:self]; [b setAction:action];
    [surface addSubview:b];
    return b;
}
- (LMScrollView *)scroll:(NSView *)document {
    LMScrollView *scroll = [[[LMScrollView alloc] initWithFrame:NSMakeRect(0,0,300,400)] autorelease];
    [scroll setBorderType:NSNoBorder];
    [scroll setHasVerticalScroller:YES];
    [scroll setDocumentView:document];
    [surface addSubview:scroll];
    return scroll;
}
- (void)startApplication {
    store = [[LRStore alloc] initWithStoragePath:[LRStore defaultStoragePath]];
    if (![store claimLibrary]) {
        NSRunAlertPanel(@"Cannot open Reader", @"Close other copies of Reader and check library folder permissions.", @"Close",nil,nil);
        [NSApp terminate:nil];
        return;
    }
    [store loadOrSeedDemo];
    fetcher = [[LRFeedFetcher alloc] initWithDelegate:self];
    visits = [NSMutableDictionary new]; positions = [NSMutableDictionary new];
    history = [NSUndoManager new];
    [history setLevelsOfUndo:50];
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    readerFontSize = [ud floatForKey:@"ReaderSize"] ?: LMTypeBodySize;
    readerTheme = [ud integerForKey:@"ReaderPalette"] % 4;
    NSString *theme = [[ud stringForKey:@"Theme"] lowercaseString];
    if ([theme isEqual:@"auto"]) readerTheme = LRThemeAuto;
    if ([theme isEqual:@"sepia"]) readerTheme = LRThemeSepia;
    if ([theme isEqual:@"dark"]) readerTheme = LRThemeDark;
    if ([theme isEqual:@"light"]) readerTheme = LRThemeLight;
    readerUseSerif = [ud boolForKey:@"Serif"];
    readingMode = [ud boolForKey:@"ReadingMode"];
    page = readingMode ? LMDetail : LMList;
    window = [[LRReaderWindow alloc] initWithContentRect:NSMakeRect(0,0,1280,820)
        styleMask:NSTitledWindowMask|NSClosableWindowMask|NSMiniaturizableWindowMask|NSResizableWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    [window setTitle:@"Lumen Reader"];
    [window setReleasedWhenClosed:NO];
    [window setContentMinSize:NSMakeSize(LMLayoutCompactMin,360)];
    [window restoreUtilityGeometry:[ud dictionaryForKey:@"ReaderWindow"]];
    [window setDelegate:(id)self];
    surface = [[[LRSurface alloc] initWithFrame:[[window contentView] bounds]] autorelease];
    [surface setAutoresizingMask:NSViewWidthSizable|NSViewHeightSizable];
    [window setContentView:surface];
    if (LMHeaderClass()) [LMHeaderClass() attachTo:surface title:@"Reader"];
    sidebar = [[[LRRows alloc] initWithOwner:self navigation:YES] autorelease];
    list = [[[LRRows alloc] initWithOwner:self navigation:NO] autorelease];
    sidebarScroll = [self scroll:sidebar]; listScroll = [self scroll:list];
    articleTextView = [[[NSTextView alloc] initWithFrame:NSMakeRect(0,0,400,400)] autorelease];
    [articleTextView setEditable:NO]; [articleTextView setSelectable:YES];
    [articleTextView setDelegate:(id)self];
    [articleTextView setHorizontallyResizable:NO]; [articleTextView setVerticallyResizable:YES];
    [[articleTextView textContainer] setWidthTracksTextView:YES];
    articleScroll = [self scroll:articleTextView];

    subscribe = [self button:@"Subscribe…" action:@selector(showSubscribePanel:)];
    refresh = [self button:@"Refresh" action:@selector(refreshAllFeeds:)];
    mark = [self button:@"Mark Visible Read" action:@selector(markAllReadAction:)];
    focus = [self button:@"Focus" action:@selector(toggleReadingMode:)];
    more = [self button:@"More" action:@selector(showMore:)];
    folders = [self button:@"Folders" action:@selector(showFolders:)];
    back = [self button:@"Articles" action:@selector(showList:)];
    importButton = [self button:@"Import…" action:@selector(importOPMLAction:)];
    exportButton = [self button:@"Export…" action:@selector(exportOPMLAction:)];
    filters[0] = [self button:@"All" action:@selector(filterAllAction:)];
    filters[1] = [self button:@"Unread" action:@selector(filterUnreadAction:)];
    filters[2] = [self button:@"Favorites" action:@selector(filterFavoritesAction:)];
    filterMark = [[[LMBarMark alloc] initWithFrame:NSZeroRect] autorelease];
    [surface addSubview:filterMark];
    searchField = [[[LMBarField alloc] initWithFrame:NSMakeRect(0,0,200,32)] autorelease];
    [searchField setTarget:self]; [searchField setAction:@selector(searchSubmitted:)];
    [surface addSubview:searchField];
    prev = [self button:@"Previous Article" action:@selector(selectPreviousArticle:)];
    next = [self button:@"Next Article" action:@selector(selectNextArticle:)];
    read = [self button:@"Mark Read" action:@selector(toggleSelectedRead:)];
    favorite = [self button:@"Favorite" action:@selector(toggleSelectedFavorite:)];
    type = [self button:@"Text" action:@selector(showType:)];
    copyLink = [self button:@"Copy Link" action:@selector(copySelectedLink:)];
    open = [self button:@"Open" action:@selector(openSelectedLink:)];
    status = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
    [status setEditable:NO]; [status setSelectable:NO]; [status setDrawsBackground:NO];
    [status setBordered:NO]; [status setBezeled:NO]; [surface addSubview:status];
    [[status cell] setWraps:NO];
    [[status cell] setLineBreakMode:NSLineBreakByTruncatingTail];
    statusAction = [self button:@"Retry" action:@selector(retry:)];
    progress = [[[LMProgress alloc] initWithFrame:NSZeroRect] autorelease];
    [surface addSubview:progress];
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:self selector:@selector(searchChanged:) name:NSControlTextDidChangeNotification object:searchField];
    [center addObserver:self selector:@selector(appearanceChanged:) name:LMAppearanceDidChangeNotification object:nil];
    [center addObserver:self selector:@selector(appearanceChanged:) name:NSSystemColorsDidChangeNotification object:nil];
    [self appearanceChanged:nil];
    [self reload];
    [window center]; [self reopen:nil];
    [[LMLifetime shared] handleTerminationOnMainThread];
    // Let AppKit finish mapping the window before a fast local feed can
    // publish its result or start an accessibility notification.
    [self performSelector:@selector(openStartupItems) withObject:nil afterDelay:0];
}
- (void)openStartupItems {
    if (![window isVisible]) return;
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    NSString *path = [ud stringForKey:@"ImportOPML"], *url = [ud stringForKey:@"SubscribeURL"];
    if ([store libraryUnreadable]) return;
    if ([path length]) [self importOPMLFromPath:path];
    if ([url length]) [self subscribeToURL:url title:nil folder:@"Subscriptions"];
}
- (void)reopen:(id)sender {
    [window makeKeyAndOrderFront:nil];
    if (page == LMNavigation) [self showFolders:nil];
    else if (page == LMDetail && [self selectedArticle]) [self showDetail:nil];
    else [self showList:nil];
    [NSApp activateIgnoringOtherApps:YES];
}
- (void)appearanceChanged:(NSNotification *)note {
    if (!list) return;
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    scale = MAX(1,MIN(2,[ud doubleForKey:@"LumenTextScale"]));
    rtl = [surface userInterfaceLayoutDirection] == NSUserInterfaceLayoutDirectionRightToLeft;
    touch = [ud boolForKey:@"LumenTouch"];
    target = MAX(touch ? LMSizeTouchTarget : LMSizeTarget,ceil(LMTypeActionHeight*scale)+LMSpace3);
    barHeight = target + 2*LMSpace2;
    [form setTextScale:scale touch:touch];
    [searchField setFont:LMFont(LMTypeLabelSize*scale,NO)];
    [searchField setTextColor:LMColorInk()];
    [status setAlignment:rtl ? NSRightTextAlignment : NSLeftTextAlignment];
    [status setFont:LMFont(LMTypeCaptionSize*scale,NO)];
    [sidebarScroll setBackgroundColor:LMColorSidebarBg()];
    [listScroll setBackgroundColor:LMColorWindowBg()];
    for (LMScrollView *v in [NSArray arrayWithObjects:sidebarScroll,listScroll,articleScroll,nil]) {
        [v setScrollTextScale:scale]; [[v documentView] setNeedsDisplay:YES];
    }
    [self restyleReader];
}
- (void)windowDidResize:(NSNotification *)note {
    if (!list) return;
    if ([window firstResponder] == articleTextView) page = LMDetail;
    if ([window firstResponder] == list || [searchField currentEditor]) page = LMList;
    if ([window firstResponder] == sidebar) page = LMNavigation;
    [self layoutAll];
}

#import "LRLayout.inc"
#import "LRReading.inc"
#import "LRUpdates.inc"
- (BOOL)importOPMLFromPath:(NSString *)path {
    if ([store libraryUnreadable]) return NO;
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (![data length]) {
        [self setBanner:[NSString stringWithFormat:@"Could not read OPML file: %@", [path lastPathComponent]] isError:YES];
        return NO;
    }
    NSString *err = nil;
    NSArray *subs = [LROPMLCodec parseOPMLData:data error:&err];
    if (!subs) {
        [self setBanner:[NSString stringWithFormat:@"OPML import blocked: %@", err ?: @"Invalid OPML"] isError:YES];
        return NO;
    }
    NSUInteger count = 0;
    for (LROPMLSubscription *s in subs) {
        if ([store feedWithURL:[s feedURL]]) continue;
        LRFeed *f = [store addFeedWithURL:[s feedURL] title:[s title] folder:[s folderName]];
        if (f) {
            if ([[s siteURL] length]) [f setSiteURL:[s siteURL]];
            count++;
        }
    }
    BOOL saved = [self saveLibrary];
    [self reload];
    if (!saved) return NO;
    [self setBanner:[NSString stringWithFormat:@"Imported %lu subscription%@ from %@",
        (unsigned long)count, count == 1 ? @"" : @"s", [path lastPathComponent]] isError:NO];
    return YES;
}

- (BOOL)exportOPMLToPath:(NSString *)path {
    NSData *data = [LROPMLCodec exportOPMLDataForStore:store title:@"Lumen Reader Subscriptions"];
    struct stat info;
    BOOL exists = lstat([path fileSystemRepresentation],&info) == 0;
    if (![[[path pathExtension] lowercaseString] isEqual:@"opml"] ||
        (exists && (!S_ISREG(info.st_mode) || info.st_nlink != 1))) {
        [self setBanner:@"Choose a regular file with the .opml extension" isError:YES];
        return NO;
    }
    NSArray *verified = [LROPMLCodec parseOPMLData:data error:NULL];
    if (!verified || [verified count] != [[store feeds] count] || ![data writeToFile:path atomically:YES]) {
        [self setBanner:@"Failed to write OPML export file" isError:YES];
        return NO;
    }
    [self setBanner:[NSString stringWithFormat:@"Exported %lu subscriptions to %@",
        (unsigned long)[[store feeds] count], [path lastPathComponent]] isError:NO];
    return YES;
}

- (void)importOPMLAction:(id)sender {
    (void)sender;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setTitle:@"Import OPML Subscriptions"];
    [panel setCanChooseFiles:YES];
    [panel setCanChooseDirectories:NO];
    [panel setAllowsMultipleSelection:NO];
    [panel setAllowedFileTypes:[NSArray arrayWithObjects:@"opml", @"xml", nil]];
    if ([panel runModal] == NSOKButton) {
        NSString *p = [[panel URL] path];
        if ([p length]) [self importOPMLFromPath:p];
    }
}

- (void)exportOPMLAction:(id)sender {
    (void)sender;
    NSSavePanel *panel = [NSSavePanel savePanel];
    [panel setTitle:@"Export OPML Subscriptions"];
    [panel setAllowedFileTypes:[NSArray arrayWithObject:@"opml"]];
    [panel setNameFieldStringValue:@"LumenReader-Subscriptions.opml"];
    if ([panel runModal] == NSOKButton) {
        NSString *p = [[panel URL] path];
        if ([p length]) [self exportOPMLToPath:p];
    }
}

- (void)importLegacyGrrAction:(id)sender {
    (void)sender;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setTitle:@"Import Classic GNUstep Grr Library (.plist)"];
    [panel setCanChooseFiles:YES];
    [panel setCanChooseDirectories:NO];
    [panel setAllowsMultipleSelection:NO];
    if ([panel runModal] == NSOKButton) {
        NSString *p = [[panel URL] path];
        if ([p length]) {
            NSString *err = nil;
            NSUInteger count = [store importLegacyGrrPlistAtPath:p error:&err];
            if (count > 0) {
                [self saveLibrary];
                [self reload];
                [self setBanner:[NSString stringWithFormat:@"Migrated %lu feed%@ from legacy Grr library",
                    (unsigned long)count, count == 1 ? @"" : @"s"] isError:NO];
            } else {
                [self setBanner:(err ?: @"No feeds imported from Grr plist") isError:YES];
            }
        }
    }
}

- (void)showAboutPanel:(id)sender {
    (void)sender;
    NSRunInformationalAlertPanel(@"Lumen Reader",
        @"Modernized GNUstep Grr RSS & Atom Reader for LumenStep.\n\n"
        @"• Native AppKit + LumenKit on Wayland\n"
        @"• Non-executing HTML typography (reuses Grr HTML-Entities.plist)\n"
        @"• XXE-hardened RSS 2.0, RSS 1.0/RDF, Atom 1.0 & OPML 2.0\n"
        @"• Licensed under GPL-3.0-or-later",
        @"OK", nil, nil);
}

@end
