// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenReader.h"
#import "LumenBar.inc"
#import "LumenSidebar.inc"
#import "LumenSelection.h"
#import "LumenScroll.inc"

@implementation LMArticle
+ (instancetype)articleWithKey:(NSString *)identifier title:(NSString *)heading body:(NSString *)text {
    NSParameterAssert([identifier length] && [heading length] && text);
    LMArticle *article = [[[self alloc] init] autorelease];
    article->key = [identifier copy];
    article->title = [heading copy];
    article->body = [text copy];
    return article;
}
- (NSString *)key { return key; }
- (NSString *)title { return title; }
- (NSString *)body { return body; }
- (void)dealloc {
    [key release]; [title release]; [body release];
    [super dealloc];
}
@end

// Keep system selection, keyboard tracking and accessibility on the table.
@interface LMReaderCell : NSTextFieldCell
@end
@implementation LMReaderCell
- (void)drawWithFrame:(NSRect)frame inView:(NSView *)owner {
    CGFloat line = ceil([[self font] defaultLineHeightForFont]);
    CGFloat padding = MAX(0, floor((NSHeight(frame) - line) / 2));
    [super drawWithFrame:NSInsetRect(frame, LMLayoutCompactInset, padding) inView:owner];
}
@end

@interface LMReaderList : NSTableView
@end
@implementation LMReaderList
- (NSString *)accessibilityLabel { return [[[self tableColumns] firstObject] identifier]; }
- (void)keyDown:(NSEvent *)event {
    NSString *s = [event charactersIgnoringModifiers];
    if ([s isEqual:@"\r"] || [s isEqual:@"\n"]) {
        [[self target] showReader:self];
        return;
    }
    [super keyDown:event];
}
@end

@interface LMReaderText : NSTextView {
@public
    NSTextField *heading;
}
@end
@implementation LMReaderText
- (NSString *)accessibilityLabel { return [heading stringValue]; }
- (void)keyDown:(NSEvent *)event {
    if ([[event charactersIgnoringModifiers] isEqual:@"\033"]) {
        [NSApp sendAction:@selector(showList:) to:nil from:self];
        return;
    }
    [super keyDown:event];
}
@end

static NSTextField *LMReaderHeading(NSView *owner, NSString *name) {
    NSTextField *label = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
    [label setBordered:NO];
    [label setBezeled:NO];
    [[label cell] setWraps:YES];
    [label setEditable:NO];
    [label setSelectable:NO];
    [label setDrawsBackground:NO];
    [label setStringValue:name];
    [owner addSubview:label];
    return label;
}

static LMScrollView *LMReaderScroll(NSView *owner, NSView *document) {
    LMScrollView *scroll = [[[LMScrollView alloc] initWithFrame:[owner bounds]] autorelease];
    [scroll setBorderType:NSNoBorder];
    [scroll setHasVerticalScroller:YES];
    [scroll setDocumentView:document];
    [owner addSubview:scroll];
    return scroll;
}

@implementation LMReader
- (NSUserInterfaceLayoutDirection)userInterfaceLayoutDirection {
    return rtl ? NSUserInterfaceLayoutDirectionRightToLeft : [super userInterfaceLayoutDirection];
}
- (BOOL)isFlipped { return YES; }
- (NSTableView *)listView { return list; }
- (NSTextView *)textView { return text; }
- (NSString *)selectedKey { return selectedKey; }

- (void)refreshColors:(NSNotification *)note {
    LMPalette p = LMPaletteCurrent();
    NSColor *ink = LMRawColor(p.ink);
    NSColor *paper = LMRawColor(p.dark ? LMPaletteDarkCanvas : LMPaletteLightCanvas);
    [heading setTextColor:ink];
    [title setTextColor:ink];
    [text setBackgroundColor:paper];
    [reader setBackgroundColor:paper];
    [text setTextColor:ink];
    [list setBackgroundColor:LMRawColor(p.sidebarBg)];
    [collection setBackgroundColor:[list backgroundColor]];
    [(NSTextFieldCell *)[[[list tableColumns] firstObject] dataCell] setTextColor:ink];
    [list setNeedsDisplay:YES];
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    [LMRawColor(p.dark ? LMPaletteDarkCanvas : LMPaletteLightCanvas) set];
    NSRectFill([self bounds]);
    if (![collection isHidden]) {
        NSRect pane = [collection frame];
        pane.origin.y = 0;
        pane.size.height = NSHeight([self bounds]);
        [LMRawColor(p.sidebarBg) set];
        NSRectFill(pane);
        CGFloat x = rtl ? NSMinX(pane) - LMStrokeRule : NSMaxX(pane);
        [LMRawColor(p.border) set];
        NSRectFill(NSMakeRect(x, 0, LMStrokeRule, NSHeight(pane)));
    }
}
- (instancetype)initWithFrame:(NSRect)frame title:(NSString *)name readingSample:(NSString *)measure {
    if (!(self = [super initWithFrame:frame])) return nil;
    page = LMList;
    sample = [measure copy];
    heading = LMReaderHeading(self, name);
    title = LMReaderHeading(self, @"");
    back = [[[NSButton alloc] initWithFrame:NSZeroRect] autorelease];
    [back setTitle:[NSString stringWithFormat:NSLocalizedString(@"Back to %@", nil), name]];
    [back setTarget:self];
    [back setAction:@selector(showList:)];
    [self addSubview:back];

    list = [[[LMReaderList alloc] initWithFrame:frame] autorelease];
    NSTableColumn *column = [[[NSTableColumn alloc] initWithIdentifier:name] autorelease];
    LMReaderCell *cell = [[[LMReaderCell alloc] initTextCell:@""] autorelease];
    [cell setLineBreakMode:NSLineBreakByTruncatingTail];
    [column setDataCell:cell];
    [column setEditable:NO];
    [list addTableColumn:column];
    [list setHeaderView:nil];
    [list setDrawsGrid:NO];
    [list setCornerView:nil];
    [list setIntercellSpacing:NSZeroSize];
    [list setAllowsMultipleSelection:NO];
    [list setDataSource:self];
    [list setDelegate:self];
    [list setTarget:self];
    [list setAction:@selector(preview:)];
    [list setDoubleAction:@selector(showReader:)];
    collection = LMReaderScroll(self, list);
    [collection setAutohidesScrollers:YES];

    text = [[[LMReaderText alloc] initWithFrame:frame] autorelease];
    ((LMReaderText *)text)->heading = title;
    [text setEditable:NO];
    [text setSelectable:YES];
    [text setRichText:NO];
    [text setHorizontallyResizable:NO];
    [text setVerticallyResizable:YES];
    [text setAutoresizingMask:NSViewWidthSizable];
    [[text textContainer] setWidthTracksTextView:YES];
    reader = LMReaderScroll(self, text);
    [list setNextKeyView:text];
    [text setNextKeyView:back];
    [back setNextKeyView:list];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(refreshColors:)
        name:LMAppearanceDidChangeNotification object:nil];
    [self setTextScale:1 rightToLeft:[self userInterfaceLayoutDirection] == NSUserInterfaceLayoutDirectionRightToLeft];
    [self setArticles:[NSArray array]];
    [self refreshColors:nil];
    return self;
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [list setDelegate:nil]; [list setDataSource:nil];
    [articles release]; [selectedKey release]; [sample release];
    [super dealloc];
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)table { return [articles count]; }
- (id)tableView:(NSTableView *)table objectValueForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    return [[articles objectAtIndex:row] title];
}

// Only replace the text when the selected content changed. A menu update,
// appearance change or list reorder must leave the live selection alone.
- (void)displaySelection {
    NSInteger row = [list selectedRow];
    LMArticle *item = row < 0 ? nil : [articles objectAtIndex:row];
    BOOL changed = selectedKey != [item key] && ![selectedKey isEqual:[item key]];
    if (changed) {
        canReturnToDetail = NO;
        [selectedKey release];
        selectedKey = [[item key] copy];
    }
    NSString *label = item ? [item title] : NSLocalizedString(@"No articles", nil);
    NSString *body = item ? [item body] : NSLocalizedString(@"Add an article to start reading.", nil);
    BOOL retitle = ![[title stringValue] isEqual:label];
    if (retitle) [title setStringValue:label];
    if (changed || ![[text string] isEqual:body]) {
        [reader resetScroll];
        [text setString:body];
        anchor = (LMTextAnchor){0};
        [text setSelectedRange:NSMakeRange(0, 0)];
        [text scrollPoint:NSZeroPoint];
    }
    if (retitle || changed) [self resizeSubviewsWithOldSize:[self bounds].size];
    [heading setStringValue:[articles count] ? [[[list tableColumns] firstObject] identifier] : label];
}
- (void)tableViewSelectionDidChange:(NSNotification *)note {
    if (!updating) [self displaySelection];
}
- (NSInteger)indexOfKey:(NSString *)key {
    NSInteger row = 0;
    for (LMArticle *article in articles) {
        if ([[article key] isEqual:key]) return row;
        row++;
    }
    return NSNotFound;
}
- (BOOL)selectKey:(NSString *)key {
    NSInteger row = [self indexOfKey:key];
    if (row == NSNotFound) return NO;
    [list selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
    [list scrollRowToVisible:row];
    return YES;
}
- (void)setArticles:(NSArray *)items {
    NSMutableSet *keys = [NSMutableSet set];
    for (LMArticle *item in items) {
        NSParameterAssert(![keys containsObject:[item key]]);
        [keys addObject:[item key]];
    }
    NSInteger previous = MAX(0, [list selectedRow]);
    NSString *replacement = selectedKey;
    if (selectedKey && ![keys containsObject:selectedKey]) {
        replacement = LMCollectionNeighborKey([articles valueForKey:@"key"], previous, keys);
    }
    NSArray *old = articles;
    articles = [items copy];
    updating = YES;
    [list reloadData];
    if (![articles count]) {
        [list deselectAll:nil];
    } else if (![self selectKey:replacement]) {
        NSInteger row = MIN(previous, (NSInteger)[articles count] - 1);
        [self selectKey:[[articles objectAtIndex:row] key]];
    }
    [old release];
    updating = NO;
    [self displaySelection];
    if (!selectedKey && page == LMDetail) [self showList:nil];
}
- (void)preview:(id)sender {
    if ([reader isHidden] && [list clickedRow] >= 0) [self showReader:sender];
}
- (NSString *)backTitle { return [back title]; }
- (id)lumenNavigationIdentity { return selectedKey; }
- (NSString *)lumenNavigationTitle:(NSInteger)direction at:(NSPoint)point {
    if (direction < 0 && [collection isHidden]) return [back title];
    if (direction > 0 && canReturnToDetail && selectedKey && [reader isHidden]) return [title stringValue];
    return nil;
}
- (void)lumenNavigate:(NSInteger)direction at:(NSPoint)point {
    if (![self lumenNavigationTitle:direction at:point]) return;
    if (direction < 0) [self showList:self]; else [self showReader:self];
}
- (void)showReader:(id)sender {
    if (!selectedKey) return;
    canReturnToDetail = NO;
    page = LMDetail;
    [self resizeSubviewsWithOldSize:[self bounds].size];
    [[self window] makeFirstResponder:text];
}
- (void)showList:(id)sender {
    if ([collection isHidden] && selectedKey) canReturnToDetail = YES;
    page = LMList;
    [self resizeSubviewsWithOldSize:[self bounds].size];
    [[self window] makeFirstResponder:list];
    if ([list selectedRow] >= 0) [list scrollRowToVisible:[list selectedRow]];
}
- (BOOL)validateMenuItem:(id<NSMenuItem>)item {
    if (sel_isEqual([item action], @selector(showReader:))) return selectedKey != nil;
    return sel_isEqual([item action], @selector(showList:)) &&
        ([collection isHidden] || [[self window] firstResponder] == text);
}

- (void)sidebarShowPage:(LMPane)destination { page = selectedKey ? destination : LMList; }
- (void)layoutSidebar { [self resizeSubviewsWithOldSize:[self bounds].size]; }
- (void)resizeSubviewsWithOldSize:(NSSize)old {
    if (!reader) return;
    LMTextCapture(text, &anchor);
    // The focused region determines compact depth even after a Tab or click.
    NSResponder *focus = [[self window] firstResponder];
    if (![collection isHidden] && ![reader isHidden] && !NSEqualSizes(old, [self bounds].size)) {
        if (focus == text && selectedKey) page = LMDetail;
        else if (focus == list) page = LMList;
    }
    LMColumnOptions options = {.hasList=YES, .rtl=rtl, .page=page};
    LMLayout layout = LMSidebarColumns(self,self,@selector(layoutSidebar),[self bounds],options);
    NSRect left = layout.list, right = layout.detail;
    BOOL compact = NSIsEmptyRect(left), hideReader = NSIsEmptyRect(right);
    CGFloat pad = LMPageInset(NSWidth([self bounds]));
    CGFloat line = ceil(LMTypeHeadingHeight * scale);
    CGFloat paneY = pad + floor((line-LMSizeTouchTarget)/2);
    CGFloat pane = LMSidebarButtons(self,pad,paneY,LMSizeTouchTarget,nil,@"List");
    CGFloat top = pad + line + LMSpace3;
    CGFloat lead = pane ? pane+LMSpace2 : 0;
    if (!compact) {
        left.size.width -= LMStrokeRule;
        if (rtl) left.origin.x += LMStrokeRule;
        [heading setFrame:LMLogicalRect(left,NSMakeRect(NSMinX(left)+pad+lead,pad,
                                                      MAX(1,NSWidth(left)-2*pad-lead), line),rtl)];
        [collection setFrame:NSMakeRect(NSMinX(left), top, NSWidth(left), MAX(1,NSHeight(left)-top))];
        CGFloat width = [collection contentSize].width;
        [[[list tableColumns] firstObject] setWidth:width];
        [list setFrameSize:NSMakeSize(width, MAX([collection contentSize].height, [articles count]*[list rowHeight]))];
    }
    if (!hideReader) {
        CGFloat available = MAX(1, NSWidth(right)-2*pad);
        CGFloat width = LMReadingWidth(available, [text font], sample);
        CGFloat x = floor(NSMidX(right)-width/2), y = pad;
        if (compact) {
            CGFloat h = MAX(LMSizeControl, ceil(LMTypeActionHeight * scale)+LMSpace3);
            CGFloat w = MIN(width, ceil([[back cell] cellSize].width) + 2*LMSpace3);
            [back setFrame:NSMakeRect(rtl ? x+width-w-lead : x+lead, y, MIN(w,width-lead), h)];
            y += h + LMSpace3;
        }
        CGFloat needed = ceil([[title cell] cellSizeForBounds:NSMakeRect(0,0,width,CGFLOAT_MAX)].height);
        CGFloat height = MIN(MAX(line, needed), MAX(line, NSHeight(right) - y - LMSizeRow - LMSpace3));
        [title setFrame:NSMakeRect(x, y, width, height)];
        y += height + LMSpace3;
        [reader setFrame:NSMakeRect(x, y, width, MAX(1,NSHeight(right)-y))];
        NSSize size = [reader contentSize];
        [text setMinSize:NSMakeSize(0, size.height)];
        [text setFrameSize:NSMakeSize(size.width, MAX(size.height, NSHeight([text frame])))];
        [text sizeToFit];
    }
    [collection setHidden:compact]; [heading setHidden:compact];
    [reader setHidden:hideReader]; [title setHidden:hideReader];
    [back setHidden:!compact];
    if (!hideReader) LMTextRestore(text, &anchor);
    if ((focus == back && !compact) || (focus == list && compact) || (focus == text && hideReader)) [[self window] makeFirstResponder:hideReader ? (NSView *)list : text];
    [self setNeedsDisplay:YES];
}
- (void)setTextScale:(CGFloat)value rightToLeft:(BOOL)mirror {
    LMTextCapture(text, &anchor);
    scale = value > 0 ? value : 1;
    rtl = mirror;
    [collection setScrollTextScale:scale];
    [reader setScrollTextScale:scale];
    [heading setFont:LMFont(LMTypeHeadingSize * scale, YES)];
    [title setFont:[heading font]];
    [text setFont:LMFont(LMTypeBodySize * scale, NO)];
    [back setFont:LMFont(LMTypeActionSize * scale, YES)];
    [[[[list tableColumns] firstObject] dataCell] setFont:LMFont(LMTypeLabelSize * scale, NO)];
    [list setRowHeight:MAX(LMSizeRow, ceil(LMTypeLabelHeight * scale) + LMSpace4)];
    NSTextAlignment alignment = rtl ? NSRightTextAlignment : NSLeftTextAlignment;
    [heading setAlignment:alignment];
    [title setAlignment:alignment];
    [[[[list tableColumns] firstObject] dataCell] setAlignment:alignment];
    [text setAlignment:alignment];
    [self resizeSubviewsWithOldSize:[self bounds].size];
}
@end
