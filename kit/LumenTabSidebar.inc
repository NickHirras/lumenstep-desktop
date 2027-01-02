// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenTabSidebar.h"
#import "LumenAccessibleCollection.h"
#import "LumenBar.inc"
#import "LumenIcons.h"
#import "LumenTransition.inc"
#import "LumenPaneDivider.inc"
#import "LumenRowStatus.inc"

@interface LMTabList : NSView @end
@implementation LMTabList
- (BOOL)isFlipped { return YES; }
@end

@interface LMTabSidebar (Internal)
- (void)arrange;
- (void)step:(NSInteger)delta;
- (void)cancelDelay;
- (void)choose:(id)sender;
- (void)focusChanged:(BOOL)flag;
- (BOOL)allowsGrouping;
- (void)trackTabPress:(NSEvent *)event button:(LMBarButton *)button;
- (void)toggleGroup:(id)sender;
- (NSMenuItem *)renameItemForButton:(LMBarButton *)item;
- (BOOL)reports;
- (CGFloat)textScale;
- (LMRowStatus *)status:(NSNumber *)key;
- (CGFloat)plainRow;
- (CGFloat)stackedRow;
- (CGFloat)railRow;
- (void)scheduleAges;
@end

@interface LMTabItem : LMBarButton {
    NSString *resultTitle, *resultDetail;
    BOOL dropTarget, leading, secondary;
    NSInteger symbol, disclosure;
    NSString *badge;
    // A row that reports: its mark, and for two lines the words and time under the title.
    LMStatusMark *report;
    NSString *words, *when;
    CGFloat scale;
    BOOL stacked, railed;
    // A name that says a time is put together when it is asked for, so it is never stale.
    LMRowStatus *told;
    NSString *before, *after;
    NSRect tipped;
    // The status whose time is on the row, and that time as drawn.
    LMRowStatus *timed;
    NSString *drawn;
}
- (void)tell:(LMRowStatus *)status before:(NSString *)lead after:(NSString *)tail;
- (void)showTime:(LMRowStatus *)status text:(NSString *)text;
- (LMRowStatus *)timed;
- (BOOL)timeIsStaleAt:(NSTimeInterval)now;
- (void)setScale:(CGFloat)value;
- (void)setState:(LMRowState)value;
- (void)showStacked:(NSString *)title status:(LMRowStatus *)status time:(NSString *)time;
- (void)showRailed:(NSString *)number state:(LMRowState)value;
- (void)placeMark;
- (void)setBadge:(NSString *)text;
- (void)setResultTitle:(NSString *)title detail:(NSString *)detail;
- (void)setDropTarget:(BOOL)flag;
- (void)showTitle:(NSString *)title icon:(NSInteger)icon detail:(BOOL)detail count:(NSUInteger)count arrow:(NSInteger)arrow;
@end
@implementation LMTabItem
- (void)dealloc {
    [resultTitle release]; [resultDetail release];
    [badge release]; [words release]; [when release];
    [told release]; [before release]; [after release];
    [timed release]; [drawn release];
    [super dealloc];
}
- (NSString *)spokenName {
    return [NSString stringWithFormat:@"%@, %@%@", before,
        [told spokenAt:[[NSDate date] timeIntervalSince1970]], after];
}
- (NSString *)accessibilityLabel { return told ? [self spokenName] : [super accessibilityLabel]; }
// The class owns the tooltip rects: GNUstep retains an owner, and a row that owned its own
// would be released again while it is being deallocated.
+ (NSString *)view:(NSView *)view stringForToolTip:(NSToolTipTag)tag point:(NSPoint)point userData:(void *)data {
    return [(LMTabItem *)view accessibilityLabel];
}
// Call after configure:, which gives a plain tooltip to every name.
- (void)tell:(LMRowStatus *)status before:(NSString *)lead after:(NSString *)tail {
    if (!status && !told) return;
    BOOL was = told != nil;
    [told autorelease]; told = [status retain];
    [before release]; before = [lead copy];
    [after release]; after = [tail copy];
    if (!told) {
        [self removeAllToolTips];
        [self setToolTip:[super accessibilityLabel]];
        tipped = NSZeroRect;
        return;
    }
    if (was && [self toolTip] == nil && NSEqualRects(tipped,[self bounds])) return;
    [self removeAllToolTips];
    tipped = [self bounds];
    [self addToolTipRect:tipped owner:[self class] userData:NULL];
}
- (void)showTime:(LMRowStatus *)status text:(NSString *)text {
    [timed autorelease]; timed = [status retain];
    [drawn release]; drawn = [text copy];
}
- (LMRowStatus *)timed { return timed; }
- (BOOL)timeIsStaleAt:(NSTimeInterval)now { return ![[timed timeAt:now] isEqual:drawn]; }
- (CGFloat)scale { return scale > 1 ? scale : 1; }
- (void)setScale:(CGFloat)value {
    if (scale != value) { scale = value; [self setNeedsDisplay:YES]; }
}
- (void)setState:(LMRowState)value {
    if (!report && value != LMRowQuiet) {
        report = [[[LMStatusMark alloc] initWithFrame:NSZeroRect] autorelease];
        [self addSubview:report];
    }
    [report setState:value];
}
- (void)showStacked:(NSString *)title status:(LMRowStatus *)status time:(NSString *)time {
    [self setResultTitle:title detail:nil];
    [self setIcon:-1];
    stacked = YES;
    [words release]; words = [[status words] copy];
    [when release]; when = [time copy];
    [self setState:[status state]];
    [self setNeedsDisplay:YES];
}
// A collapsed row that reports: the number, or the icon, with the mark under it.
- (void)showRailed:(NSString *)number state:(LMRowState)value {
    [self setResultTitle:number detail:nil];
    [self setIcon:-1];
    railed = YES;
    [self setState:value];
    [self setNeedsDisplay:YES];
}
- (NSFont *)titleFont {
    return LMFontWeight(LMTypeLabelSize*[self scale],[self effectiveFontWeight]);
}
// Large text gives a title a second line, broken at the last space that fits.
- (NSString *)titleBefore:(NSString **)rest width:(CGFloat)width {
    *rest = nil;
    NSDictionary *attrs = [NSDictionary dictionaryWithObject:[self titleFont] forKey:NSFontAttributeName];
    if ([self scale] < 1.5 || [resultTitle sizeWithAttributes:attrs].width <= width) return resultTitle;
    for (NSUInteger end = [resultTitle length]; end; ) {
        NSRange space = [resultTitle rangeOfString:@" " options:NSBackwardsSearch range:NSMakeRange(0,end)];
        if (space.location == NSNotFound) break;
        end = space.location;
        NSString *first = [resultTitle substringToIndex:end];
        if ([first sizeWithAttributes:attrs].width <= width) {
            *rest = [resultTitle substringFromIndex:end+1];
            return first;
        }
    }
    return resultTitle;
}
// Where the title and its state line go: from the mark's column to the far edge.
- (CGFloat)stackedStart { return LMSpace2+ceil(LMTypeCaptionHeight*[self scale])+LMSpace2; }
- (CGFloat)stackedTop:(NSUInteger)lines {
    return floor((NSHeight([self bounds])-lines*ceil(LMTypeLabelHeight*[self scale])
        -ceil(LMTypeCaptionHeight*[self scale]))/2);
}
// The marks keep one column, leading every row that has a title; in a rail they sit under the number.
- (NSRect)markBox {
    BOOL right = LMViewIsRTL(self);
    CGFloat width = NSWidth([self bounds]), height = NSHeight([self bounds]);
    CGFloat side = ceil(LMTypeCaptionHeight*[self scale]), x = LMSpace2, y = (height-side)/2;
    if (stacked) {
        NSString *rest = nil;
        [self titleBefore:&rest width:MAX(0,width-[self stackedStart]-LMSpace2)];
        y = [self stackedTop:rest ? 2 : 1] + (ceil(LMTypeLabelHeight*[self scale])-side)/2;
    } else if (railed) {
        x = (width-side)/2; y = height-side-LMSpace1;
    } else if (!leading) {
        side = LMSpace3; x = width-side-LMSpace1; y = LMSpace1;
    }
    return NSMakeRect(floor(right ? width-x-side : x),floor(y),side,side);
}
- (void)placeMark {
    if (report && !NSEqualRects([report frame],[self markBox])) [report setFrame:[self markBox]];
}
- (void)setResultTitle:(NSString *)title detail:(NSString *)detail {
    leading = NO; stacked = NO; railed = NO;
    [resultTitle release]; resultTitle = [title copy];
    [resultDetail release]; resultDetail = [detail copy];
}
- (void)setBadge:(NSString *)text {
    [badge release]; badge = [text length] ? [text copy] : nil;
    [self setNeedsDisplay:YES];
}
- (void)showTitle:(NSString *)title icon:(NSInteger)icon detail:(BOOL)detail count:(NSUInteger)count arrow:(NSInteger)arrow {
    [self setResultTitle:title detail:nil];
    [self setIcon:-1];
    leading = YES; secondary = detail; symbol = icon; disclosure = arrow;
    [badge release]; badge = count ? [[NSString alloc] initWithFormat:@"%lu",(unsigned long)count] : nil;
}
- (void)drawLeadingTitle:(NSRect)box {
    BOOL right = LMViewIsRTL(self);
    CGFloat mid = NSMidY(box), side = ceil(LMTypeCaptionHeight*[self scale]);
    CGFloat start = LMSpace2, end = NSWidth(box)-LMSpace2;
    unsigned ink = marked ? palette.accentText : secondary ? palette.mutedStrong : palette.ink;
    // What a folder holds takes its icon's place, so the name keeps all its room.
    if (symbol >= 0 && !(report && ![report isHidden] && !secondary)) {
        unsigned tint = symbol == LMIconWarning ? palette.warning : symbol == LMIconClock ? palette.accentText :
            symbol == LMIconFolder ? palette.success : marked ? ink : palette.mutedStrong;
        LMDrawIcon((LMIcon)symbol, NSMakeRect(right ? end-side : start,mid-side/2,side,side),LMRawColor(tint),right);
    }
    if (symbol >= 0 || secondary) start += side + LMSpace2;
    if (disclosure >= 0) {
        end -= side;
        LMDrawIcon((LMIcon)disclosure,NSMakeRect(right ? NSWidth(box)-end-side : end,mid-side/2,side,side),
                   LMRawColor(palette.mutedStrong),right);
    }
    if (badge) {
        NSFont *font = LMFont(LMTypeCaptionSize*[self scale],NO);
        CGFloat width = ceil([font widthOfString:badge])+LMSpace2;
        end -= width;
        LMDrawLabel(badge,NSMakeRect((right ? NSWidth(box)-end-width : end)+LMSpace1,mid-side/2,width,side),
                    font,LMRawColor(palette.mutedStrong));
        end -= LMSpace1;
    }
    CGFloat height = ceil((secondary ? LMTypeCaptionHeight : LMTypeLabelHeight)*[self scale]);
    LMDrawLabel(resultTitle, NSMakeRect(right ? NSWidth(box)-end : start, mid-height/2, end-start, height),
        LMFont((secondary ? LMTypeCaptionSize : LMTypeLabelSize)*[self scale], !secondary && (symbol == LMIconFolder || disclosure == LMIconEdit || marked)),LMRawColor(ink));
}
// Title on its own line, so neither the state nor the time takes letters from it.
- (void)drawStacked:(NSRect)box {
    BOOL right = LMViewIsRTL(self);
    CGFloat line = ceil(LMTypeLabelHeight*[self scale]), small = ceil(LMTypeCaptionHeight*[self scale]);
    CGFloat start = [self stackedStart], end = NSWidth(box)-LMSpace2;
    NSString *rest = nil;
    NSString *first = [self titleBefore:&rest width:MAX(0,end-start)];
    CGFloat y = [self stackedTop:rest ? 2 : 1];
    NSFont *title = [self titleFont];
    NSFont *caption = LMFont(LMTypeCaptionSize*[self scale],NO);
    for (NSString *text in [NSArray arrayWithObjects:first,rest,nil]) {
        LMDrawLabel(text,NSMakeRect(right ? NSWidth(box)-end : start,y,end-start,line),
            title,LMRawColor(marked ? palette.accentText : palette.ink));
        y += line;
    }
    CGFloat time = [when length] ? ceil([caption widthOfString:when])+LMSpace1 : 0;
    // Large text can leave the words and the time too little room beside the mark's column.
    if (ceil([caption widthOfString:words ?: @""])+(time ? time+LMSpace2 : 0) > end-start) start = LMSpace2;
    CGFloat space = MAX(0,end-start-(time ? time+LMSpace1 : 0));
    unsigned tint = [report state] == LMRowNeedsYou ? palette.warning :
        [report state] == LMRowFailed ? palette.critical : palette.mutedStrong;
    NSMutableParagraphStyle *side = [[[NSMutableParagraphStyle alloc] init] autorelease];
    [side setAlignment:right ? NSRightTextAlignment : NSLeftTextAlignment];
    if ([words length]) {
        NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:caption,NSFontAttributeName,
            LMRawColor(tint),NSForegroundColorAttributeName,side,NSParagraphStyleAttributeName,nil];
        [LMFit(words,space,attrs) drawInRect:NSMakeRect(right ? NSWidth(box)-start-space : start,y,space,small)
              withAttributes:attrs];
    }
    if (time) LMDrawLabel(when,NSMakeRect(right ? NSWidth(box)-end : end-time,y,time,small),
        caption,LMRawColor(palette.mutedStrong));
}
- (void)drawRailed:(NSRect)box {
    CGFloat line = ceil(LMTypeLabelHeight*[self scale]);
    CGFloat room = NSHeight(box)-ceil(LMTypeCaptionHeight*[self scale])-LMSpace1;
    CGFloat y = floor((room-line)/2);
    if ([self image]) {
        CGFloat side = MIN(LMSizeIcon,room);
        [[self image] drawInRect:NSMakeRect(floor(NSMidX(box)-side/2),floor((room-side)/2),side,side)
            fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1 respectFlipped:YES hints:nil];
        return;
    }
    NSFont *font = [self titleFont];
    CGFloat width = ceil([font widthOfString:resultTitle]);
    LMDrawLabel(resultTitle,NSMakeRect(floor(NSMidX(box)-width/2),y,width+1,line),font,
        LMRawColor(marked ? palette.accentText : palette.ink));
}
- (void)setDropTarget:(BOOL)flag { if (dropTarget != flag) { dropTarget = flag; [self setNeedsDisplay:YES]; } }
- (NSMenu *)lumenContextMenuForEvent:(NSEvent *)event {
    NSMenuItem *item = [(LMTabSidebar *)[self target] renameItemForButton:self];
    if (!item) return [super lumenContextMenuForEvent:event];
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@""] autorelease];
    [menu addItem:item];
    return menu;
}
- (void)mouseDown:(NSEvent *)event {
    if (sel_isEqual([self action], @selector(choose:)) && [(LMTabSidebar *)[self target] allowsGrouping]) {
        [(LMTabSidebar *)[self target] trackTabPress:event button:self];
        return;
    }
    [super mouseDown:event];
}
- (void)drawRect:(NSRect)rect {
    [super drawRect:rect];
    if (dropTarget) {
        [LMColorAccent() set];
        NSFrameRectWithWidth(NSInsetRect([self bounds], 1, 1), 2);
    }
    if ([[self title] length] || barIcon >= 0) return;
    NSRect box = [self bounds];
    if (stacked) { [self drawStacked:box]; return; }
    if (railed) { [self drawRailed:box]; return; }
    if (leading) { [self drawLeadingTitle:box]; return; }
    if (resultTitle) {
        CGFloat width = NSWidth(box)-2*LMSpace2;
        CGFloat line = ceil(LMTypeLabelHeight*[self scale]), small = ceil(LMTypeCaptionHeight*[self scale]);
        CGFloat y = (NSHeight(box)-line-small)/2;
        LMDrawLabel(resultTitle, NSMakeRect(LMSpace2, y, width, line),
                    LMFontWeight(LMTypeLabelSize*[self scale], [self effectiveFontWeight]),
                    LMRawColor(marked ? palette.accentText : palette.ink));
        LMLabel(resultDetail,LMSpace2,y+line,width,LMTypeCaptionSize*[self scale],NO,palette.mutedStrong);
        return;
    }
    CGFloat side = MIN(LMSizeIcon,MIN(NSWidth(box),NSHeight(box)));
    NSRect dest = NSMakeRect(round(NSMidX(box)-side/2),round(NSMidY(box)-side/2),side,side);
    if ([self image]) {
        [[self image] drawInRect:dest fromRect:NSZeroRect operation:NSCompositeSourceOver
            fraction:1 respectFlipped:YES hints:nil];
    } else if (sel_isEqual([self action],@selector(searchTabs:)))
        LMDrawIcon(LMIconSearch,dest,LMColorInk(),NO);
    else LMDrawIcon(LMIconDocument,dest,LMColorMuted(),NO);
}
- (BOOL)becomeFirstResponder {
    [(LMTabSidebar *)[self target] focusChanged:YES];
    return [super becomeFirstResponder];
}
- (BOOL)resignFirstResponder {
    [(LMTabSidebar *)[self target] focusChanged:NO];
    return [super resignFirstResponder];
}
- (void)keyDown:(NSEvent *)event {
    NSString *s = [event charactersIgnoringModifiers];
    unichar c = [s length] ? [s characterAtIndex:0] : 0;
    if (c == NSUpArrowFunctionKey || c == NSDownArrowFunctionKey)
        [(LMTabSidebar *)[self target] step:c == NSUpArrowFunctionKey ? -1 : 1];
    else [super keyDown:event];
}
@end

@implementation LMTabSidebar
- (BOOL)isFlipped { return YES; }
- (BOOL)isPinned { return pinned; }
- (BOOL)isExpanded { return expanded; }
- (void)drawRect:(NSRect)dirty {
    [LMColorSidebarBg() set]; NSRectFill(dirty);
    [LMColorBorder() set];
    NSRectFill(NSMakeRect(rtl ? 0 : NSWidth([self bounds])-LMStrokeRule,0,LMStrokeRule,NSHeight([self bounds])));
}
- (LMBarButton *)buttonIn:(NSView *)parent action:(SEL)selector {
    LMBarButton *b = [[[LMTabItem alloc] initWithFrame:NSZeroRect] autorelease];
    [b setTarget:self]; [b setAction:selector];
    if (sel_isEqual(selector, @selector(choose:))) [b setDrawsSelectedBackground:NO];
    if (sel_isEqual(selector, @selector(close:))) [b setIcon:LMIconClose];
    [parent addSubview:b];
    return b;
}
- (NSTextField *)sectionIn:(NSView *)parent {
    NSTextField *label = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
    [label setEditable:NO]; [label setBezeled:NO]; [label setDrawsBackground:NO];
    [[label cell] setWraps:NO];
    [[label cell] setLineBreakMode:NSLineBreakByTruncatingTail];
    [label setFont:LMFont(parent == self ? LMTypeLabelSize : LMTypeCaptionSize,YES)];
    [parent addSubview:label];
    return label;
}
- (id)initWithOwner:(id<LMTabSidebarDelegate>)delegate {
    if ((self = [super initWithFrame:NSZeroRect])) {
        owner = delegate;
        preferredWidth = LMLayoutNavigationInitial;
        lmTabLastKey = NSNotFound;
        lmTabLastY = -1.0;
        motion = [[LMTransition alloc] initWithSpring:LMSpringSpatialDefault];
        [motion setLayoutDelegate:self];
        buttons = [NSMutableDictionary new]; closers = [NSMutableDictionary new];
        groupHeadings = [NSMutableDictionary new]; collapsedGroups = [NSMutableDictionary new];
        create = [self buttonIn:self action:@selector(create:)];
        [create setIcon:LMIconPlus];
        [create setOutlined:YES];
        pin = [self buttonIn:self action:@selector(togglePin:)];
        [pin setIcon:LMIconPin];
        [pin setOutlined:YES];
        find = [self buttonIn:self action:@selector(searchTabs:)];
        [find setIcon:LMIconSearch];
        [find setOutlined:YES];
        query = [[[LMBarField alloc] initWithFrame:NSZeroRect] autorelease];
        [query setToolTip:@"Search Tabs"]; [[query cell] setPlaceholderString:@"Search Tabs"];
        [[query cell] setScrollable:YES]; [query setDelegate:self];
        [self addSubview:query];
        summary = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
        [summary setEditable:NO]; [summary setBezeled:NO]; [summary setDrawsBackground:NO];
        [summary setFont:LMFont(LMTypeCaptionSize,NO)];
        [self addSubview:summary];
        pane = [[[NSScrollView alloc] initWithFrame:NSZeroRect] autorelease];
        [pane setBorderType:NSNoBorder]; [pane setDrawsBackground:NO];
        [pane setHasVerticalScroller:YES]; [pane setAutohidesScrollers:YES];
        list = [[[LMTabList alloc] initWithFrame:NSZeroRect] autorelease];
        if ([owner respondsToSelector:@selector(isArchivedTabID:)] && [owner respondsToSelector:@selector(canArchiveTabID:)])
            archiveHeading = [self buttonIn:list action:@selector(toggleArchive:)];
        if ([owner respondsToSelector:@selector(tabActivityForID:)]) {
            shortcuts = [NSMutableDictionary new];
            back = [self buttonIn:self action:@selector(allTabs:)];
            folderTitle = [self buttonIn:list action:@selector(renameItem:)];
            [folderTitle setHidden:YES];
            collectionTitle = [self sectionIn:self];
            needsTitle = [self sectionIn:list];
            groupsTitle = [self sectionIn:list];
            othersTitle = [self sectionIn:list];
        }
        [pane setDocumentView:list]; [self addSubview:pane];
        mark = [[[LMVerticalPillMark alloc] initWithFrame:NSZeroRect] autorelease];
        if (shortcuts) [(LMVerticalPillMark *)mark setLeadingCue:YES];
        [list addSubview:mark positioned:NSWindowBelow relativeTo:nil];
        divider = [[[LMPaneDivider alloc] initWithOwner:self pane:LMNavigation] autorelease];
        if ([self reports]) {
            NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
            [LMStatusMark class];  // so that it follows windows from the start
            timedRows = [NSMutableArray new];
            for (NSString *name in [NSArray arrayWithObjects:LMStatusFocusMoved,
                    NSWindowDidBecomeKeyNotification, NSWindowDidDeminiaturizeNotification, nil])
                [center addObserver:self selector:@selector(wakeAges:) name:name object:nil];
            [center addObserver:self selector:@selector(screensChanged:) name:LMStatusLeftScreens object:nil];
            [center addObserver:self selector:@selector(screensChanged:) name:LMStatusEnteredScreens object:nil];
            [[pane contentView] setPostsBoundsChangedNotifications:YES];
            [center addObserver:self selector:@selector(rowsScrolled:)
                           name:NSViewBoundsDidChangeNotification object:[pane contentView]];
        }
    }
    return self;
}
- (BOOL)reports { return [owner respondsToSelector:@selector(tabStatusForID:)]; }
// A list that reports on work follows the large text setting, up to twice the size.
- (CGFloat)textScale {
    return [self reports] ? MAX(1.0, MIN(2.0, [[NSUserDefaults standardUserDefaults] doubleForKey:@"LumenTextScale"])) : 1;
}
- (LMRowStatus *)status:(NSNumber *)key {
    if (![self reports] || (archiveHeading && [owner isArchivedTabID:[key integerValue]])) return nil;
    return [owner tabStatusForID:[key integerValue]];
}
- (CGFloat)plainRow { return MAX(LMSizeRow, ceil(LMTypeLabelHeight*[self textScale])+LMSpace4); }
- (CGFloat)stackedRow {
    CGFloat s = [self textScale];
    return MAX(LMSizeHeader, (s < 1.5 ? 1 : 2)*ceil(LMTypeLabelHeight*s)+ceil(LMTypeCaptionHeight*s)+LMSpace3);
}
- (CGFloat)railRow {
    CGFloat s = [self textScale];
    return MAX(LMSizeHeader, ceil(LMTypeLabelHeight*s)+ceil(LMTypeCaptionHeight*s)+LMSpace2);
}
// Times show minutes, so they wake the app at most once a minute, only for a time that is on
// screen and would read differently: not for a row scrolled out of view, a hidden list or a
// window that is minimized, covered or otherwise off every screen.
- (void)cancelAges {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(ageTick) object:nil];
    agesDue = 0;
}
// The rows that show a time, of those the person can see.
- (NSArray *)timesInView {
    NSWindow *window = [self window];
    if (![window isVisible] || [window isMiniaturized] || lmOffScreens(window) || [self isHiddenOrHasHiddenAncestor])
        return nil;
    NSMutableArray *rows = [NSMutableArray array];
    NSRect view = [pane documentVisibleRect];
    for (LMTabItem *item in timedRows) if (NSIntersectsRect([item frame], view)) [rows addObject:item];
    return rows;
}
- (void)scheduleAges {
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970], next = 0;
    for (LMTabItem *item in [self timesInView]) {
        NSTimeInterval one = LMRowNextChange([[item timed] state], [[item timed] since], now);
        if (one && (!next || one < next)) next = one;
    }
    if (!next) { [self cancelAges]; return; }
    NSTimeInterval due = MAX(next, agesAt+60);
    if (agesDue && fabs(agesDue-due) < 0.5) return;
    [self cancelAges];
    agesDue = due;
    [self performSelector:@selector(ageTick) withObject:nil afterDelay:MAX(1.0, due-now+0.05)];
}
// Bring the times up to date and say that the spoken names changed: no other event does.
- (void)refreshAges {
    if (![self timesInView]) return;  // hidden or gone from the screens since this was asked for
    [self arrange];
    [[NSNotificationCenter defaultCenter] postNotificationName:LMAccessibilityCollectionChangedNotification object:self];
}
- (void)ageTick {
    agesDue = 0;
    agesAt = [[NSDate date] timeIntervalSince1970];
    [self refreshAges];
}
// A row that comes into view may show a time from before it left.
- (void)rowsScrolled:(NSNotification *)note {
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    for (LMTabItem *item in [self timesInView]) if ([item timeIsStaleAt:now]) {
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(refreshAges) object:nil];
        [self performSelector:@selector(refreshAges) withObject:nil afterDelay:0 inModes:
            [NSArray arrayWithObjects:NSDefaultRunLoopMode, NSEventTrackingRunLoopMode, NSModalPanelRunLoopMode, nil]];
        return;
    }
    [self scheduleAges];
}
- (void)screensChanged:(NSNotification *)note {
    lmNoteScreens(note);
    if ([note object] != [self window] || ![self window]) return;
    if (lmOffScreens([self window])) [self cancelAges];
    else [self refreshAges];
}
- (void)wakeAges:(NSNotification *)note {
    if ([[note name] isEqual:LMStatusFocusMoved]) lmStatusAway = ![[note object] integerValue];
    if ([[note object] isKindOfClass:[NSWindow class]] && [note object] != [self window]) return;
    if ([self window]) [self arrange];
}
- (void)setHidden:(BOOL)flag {
    BOOL changed = flag != [self isHidden];
    [super setHidden:flag];
    if (!changed || ![self reports]) return;
    if (flag) [self cancelAges];
    else [self arrange];
}
- (void)viewWillMoveToWindow:(NSWindow *)newWindow {
    if (!newWindow) {
        [self cancelAges];
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(reconcile) object:nil];
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(refreshAges) object:nil];
        if (tracking) { [self removeTrackingRect:tracking]; tracking = 0; }
        inside = NO;
    }
    [super viewWillMoveToWindow:newWindow];
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [self cancelAges];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(refreshAges) object:nil];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(reconcile) object:nil];
    if (tracking) { [self removeTrackingRect:tracking]; tracking = 0; }
    [timedRows release];
    [motion stop]; [motion setLayoutDelegate:nil]; [motion release];
    [matches release];
    [openGroup release]; [forwardGroup release]; [shortcuts release]; [hoverKey release]; [folderNavigation release];
    [keys release]; [titles release]; [buttons release]; [closers release];
    [groupHeadings release]; [collapsedGroups release]; [dropTarget release];
    [super dealloc];
}
- (BOOL)isSearching { return searching; }
- (NSString *)detail:(NSNumber *)key {
    return [owner respondsToSelector:@selector(tabDetailForID:)] ? [owner tabDetailForID:[key integerValue]] : nil;
}
- (NSString *)groupID:(NSNumber *)key {
    return [owner respondsToSelector:@selector(tabGroupIDForID:)] ? [owner tabGroupIDForID:[key integerValue]] : nil;
}
- (NSString *)groupTitle:(NSString *)group fallback:(NSNumber *)key {
    NSString *title = [owner respondsToSelector:@selector(tabGroupTitleForID:)] ?
        [owner tabGroupTitleForID:[key integerValue]] : nil;
    return [title length] ? title : ([group length] ? @"Group" : @"");
}
- (void)filterTabs {
    NSString *term = [[query stringValue] stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSMutableArray *results = [NSMutableArray array];
    for (NSUInteger i=0; i<[keys count]; ++i) {
        NSNumber *key = [keys objectAtIndex:i];
        NSString *extra = [owner respondsToSelector:@selector(tabSearchTextForID:)] ?
            [owner tabSearchTextForID:[key integerValue]] : nil;
        if (![term length] || [[titles objectAtIndex:i] rangeOfString:term options:NSCaseInsensitiveSearch].length ||
            [(extra ?: @"") rangeOfString:term options:NSCaseInsensitiveSearch].length ||
            [([self detail:key] ?: @"") rangeOfString:term options:NSCaseInsensitiveSearch].length ||
            // A row is also found by what it says about its work.
            [([[self status:key] words] ?: @"") rangeOfString:term options:NSCaseInsensitiveSearch].length ||
            [([[self status:key] detail] ?: @"") rangeOfString:term options:NSCaseInsensitiveSearch].length)
            [results addObject:key];
    }
    NSNumber *prior = [term length] ? candidate : [NSNumber numberWithInteger:selected];
    NSUInteger pos = prior ? [results indexOfObject:prior] : NSNotFound;
    candidate = pos == NSNotFound ? [results firstObject] : [results objectAtIndex:pos];
    [matches release]; matches = [results copy];
    [summary setStringValue:[matches count] ? [NSString stringWithFormat:@"%lu of %lu tabs",
        (unsigned long)[matches count],(unsigned long)[keys count]] : @"No matching tabs"];
}
- (LMBarButton *)selectionButton:(NSNumber *)key {
    LMBarButton *item = [buttons objectForKey:key];
    if (!folderNavigation || ![item isHidden]) return item;
    NSString *group = [self groupID:key];
    LMBarButton *heading = group ? [groupHeadings objectForKey:group] : nil;
    return heading && ![heading isHidden] ? heading : [folderNavigation firstObject];
}
- (void)revealSelection {
    NSNumber *key = searching ? candidate : [NSNumber numberWithInteger:selected];
    if (key) [list scrollRectToVisible:[[self selectionButton:key] frame]];
}
- (void)showMark:(NSRect)activeMain key:(NSInteger)activeKey changed:(BOOL)modeChanged palette:(LMPalette)p {
    LMVerticalPillMark *pillMark = (LMVerticalPillMark *)mark;
    if (NSIsEmptyRect(activeMain)) {
        [mark setHidden:YES];
        lmTabLastKey = NSNotFound;
        lmTabLastY = -1.0;
    } else {
        [mark setHidden:NO];
        BOOL keyChanged = (lmTabLastKey != NSNotFound && activeKey != lmTabLastKey);
        BOOL slotMoved = (!lmTabInTransition && !modeChanged && lmTabLastY >= 0 &&
                          fabs(NSMinY(activeMain) - lmTabLastY) > 0.5);
        if (lmTabInTransition && !keyChanged && !modeChanged) {
            [pillMark syncHorizontalSpan:activeMain palette:p];
        } else {
            BOOL shouldAnimate = !modeChanged && (keyChanged || slotMoved) && !LMReducedMotion();
            [pillMark selectVerticalRect:activeMain palette:p animated:shouldAnimate];
        }
        lmTabLastKey = activeKey;
        lmTabLastY = NSMinY(activeMain);
    }
    [self setNeedsDisplay:YES];
}
#include "LumenTabFolders.inc"
- (void)arrange {
    CGFloat w = NSWidth([self bounds]), h = NSHeight([self bounds]);
    if (!w || !h) return;
    CGFloat inset = LMSpace2, size = LMSizeTarget;
    BOOL wide = w >= LMLayoutNavigationMin;
    BOOL folders = shortcuts && wide && !searching;
    BOOL labels = wide && !folders;
    [collectionTitle setHidden:!folders || openGroup != nil]; [back setHidden:!folders || !openGroup];
    if (!folders && folderNavigation) {
        [folderNavigation release]; folderNavigation = nil;
        for (LMBarButton *item in [shortcuts allValues]) [item setHidden:YES];
        [groupsTitle setHidden:YES]; [needsTitle setHidden:YES]; [othersTitle setHidden:YES]; [folderTitle setHidden:YES];
    }
    LMPalette p = LMPaletteCurrent();
    [query setHidden:!searching]; [summary setHidden:!searching]; [create setHidden:searching];
    [query setTextColor:LMColorInk()]; [query setBackgroundColor:LMColorSurfaceBg()];
    LMSyncTextFieldEditor(query);
    if (searching) {
        [query setFrame:NSMakeRect(inset,inset,w-2*inset,size)];
        [summary setFrame:NSMakeRect(inset,LMSizeHeader,w-2*inset,LMTypeLabelHeight)];
        [summary setTextColor:LMColorMuted()];
    }
    [find setFrame:NSMakeRect(inset,h-LMSizeHeader-inset-size,w-2*inset,size)];
    NSString *searchAction = searching ? @"End Search" : @"Search Tabs";
    [find setIcon:searching ? LMIconClose : LMIconSearch];
    [find setOutlined:labels];
    [find configure:searchAction label:labels ? searchAction : @"" selected:searching palette:p];
    [create setFrame:NSMakeRect(inset,inset,w-2*inset,size)];
    [create setIcon:LMIconPlus];
    [create setOutlined:labels];
    [create setTonal:folders];
    [create configure:@"New Tab" label:labels ? @"New Tab" : @"" selected:NO palette:p];
    [pin setFrame:NSMakeRect(inset,h-inset-size,w-2*inset,size)];
    BOOL open = compact ? overlayOpen : pinned;
    NSString *action = open ? @"Collapse Tabs" : compact ? @"Show Tabs" : @"Pin Tabs Open";
    [pin setOutlined:labels];
    [pin setIcon:compact ? LMIconList : LMIconPin];
    [pin configure:action label:labels ? action : @"" selected:open && !folders palette:p];
    CGFloat top = LMSizeHeader + (searching ? LMTypeLabelHeight : 0);
    NSRect strip = NSMakeRect(0,top,w,MAX(0,h-top-(folders ? 0 : 2*LMSizeHeader)));
    [pane setFrame:strip];
    // The grip sits inside this view so it follows the overlay and never
    // intercepts page events. Leave the tab actions and scrollbar reachable.
    CGFloat edge = rtl ? LMSizeDividerHit/2 : w-LMSizeDividerHit/2;
    NSRect grip = strip;
    grip.size.height = MIN(NSHeight(strip),2*LMSizeTarget);
    // Keep the resize target stationary when the header actions move into one row.
    grip.origin.y = floor(NSMidY(strip)-NSHeight(grip)/2-(folders ? LMSizeHeader : 0));
    [divider placeAt:edge inBounds:grip rtl:rtl visible:!searching];
    [timedRows removeAllObjects];
    if (folders) { [self arrangeFolders:w palette:p]; [self scheduleAges]; return; }
    BOOL details = searching && [owner respondsToSelector:@selector(tabDetailForID:)];
    CGFloat scale = [self textScale];
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    CGFloat rowHeight = [self reports] ? (wide ? [self stackedRow] : [self railRow]) :
        details ? LMSizeHeader : LMSizeRow;
    NSUInteger archived = [keys count] - openCount;
    BOOL group = archived && !searching;
    [archiveHeading setHidden:!group];
    CGFloat openHeight = 0;
    NSMutableSet *laidGroups = [NSMutableSet set];
    for (NSUInteger i=0; i<openCount; ++i) {
        NSNumber *key = [keys objectAtIndex:i];
        if (searching && ![matches containsObject:key]) continue;
        NSString *gid = shortcuts ? nil : [self groupID:key];
        if (gid && !searching && ![laidGroups containsObject:gid]) {
            [laidGroups addObject:gid]; openHeight += rowHeight;
        }
        if (!gid || searching || ![[collapsedGroups objectForKey:gid] boolValue]) openHeight += rowHeight;
    }
    CGFloat height = searching ? [matches count]*rowHeight : openHeight + (showingArchive ? archived : 0)*rowHeight + (group ? rowHeight : 0);
    [list setFrameSize:NSMakeSize(w,height)];
    CGFloat width = [pane contentSize].width;
    [list setFrameSize:NSMakeSize(width,height)];
    [mark setFrame:[list bounds]];
    if (group) {
        NSString *label = [NSString stringWithFormat:@"Archived (%lu)", (unsigned long)archived];
        [archiveHeading setFrame:NSMakeRect(inset,openHeight,rowHeight > 0 ? width-2*inset : 0,rowHeight)];
        [archiveHeading setIcon:wide ? (showingArchive ? LMIconChevronDown : LMIconChevron) : LMIconArchive];
        [archiveHeading configure:[(showingArchive ? @"Hide " : @"Show ") stringByAppendingString:label]
                             label:wide ? label : @"" selected:showingArchive palette:p];
    }
    BOOL modeChanged = (searching != lmTabLastSearch);
    lmTabLastSearch = searching;
    NSInteger activeKey = NSNotFound;
    NSRect activeMain = NSZeroRect;
    NSUInteger visible = 0;
    NSUInteger archivedVisible = 0;
    [laidGroups removeAllObjects];
    for (LMBarButton *heading in [groupHeadings allValues]) [heading setHidden:YES];
    for (NSUInteger i=0; i<[keys count]; ++i) {
        NSNumber *key = [keys objectAtIndex:i];
        NSString *title = [titles objectAtIndex:i];
        LMTabItem *b = [buttons objectForKey:key];
        LMBarButton *x = [closers objectForKey:key];
        BOOL saved = i >= openCount;
        NSString *gid = saved || shortcuts ? nil : [self groupID:key];
        BOOL collapsed = gid && [[collapsedGroups objectForKey:gid] boolValue];
        BOOL hidden = searching ? ![matches containsObject:key] : (saved && !showingArchive);
        [b setHidden:hidden];
        [(LMTabItem *)b setDropTarget:!hidden && dropTarget && [dropTarget isEqual:key]];
        [x setHidden:!wide || searching || saved];
        if (hidden) continue;
        CGFloat y;
        if (saved && !searching) y = openHeight + (group ? rowHeight : 0) + archivedVisible++*rowHeight;
        else {
            if (gid && !searching && ![laidGroups containsObject:gid]) {
                [laidGroups addObject:gid];
                LMBarButton *heading = [groupHeadings objectForKey:gid];
                if (!heading) {
                    heading = [self buttonIn:list action:@selector(toggleGroup:)];
                    [groupHeadings setObject:heading forKey:gid];
                }
                CGFloat hy = visible++*rowHeight;
                [heading setHidden:NO];
                [heading setFrame:NSMakeRect(inset,hy,width-2*inset,rowHeight)];
                BOOL closed = [[collapsedGroups objectForKey:gid] boolValue];
                NSString *label = [self groupTitle:gid fallback:key];
                BOOL isDropGroup = dropTarget && [[self groupID:dropTarget] isEqual:gid];
                [(LMTabItem *)heading setDropTarget:isDropGroup];
                NSUInteger memberCount = 0;
                for (NSUInteger j=0; j<openCount; ++j)
                    if ([[self groupID:[keys objectAtIndex:j]] isEqual:gid]) ++memberCount;
                // The folder overview draws this button itself; here it is a plain one again.
                [(LMTabItem *)heading setResultTitle:nil detail:nil];
                [(LMTabItem *)heading setScale:scale];
                [heading setIcon:wide ? (closed ? LMIconChevron : LMIconChevronDown) : LMIconFolder];
                NSString *counted = [NSString stringWithFormat:@"%@ (%lu)", label, (unsigned long)memberCount];
                [heading configure:[NSString stringWithFormat:@"%@ %@, %lu %@", closed ? @"Expand" : @"Collapse",label,
                    (unsigned long)memberCount, memberCount == 1 ? @"tab" : @"tabs"]
                    label:wide ? counted : @"" selected:closed palette:p];
                LMRowState urgent = LMRowQuiet;
                for (NSUInteger j=0; j<openCount; ++j) if ([[self groupID:[keys objectAtIndex:j]] isEqual:gid]) {
                    LMRowState one = [[self status:[keys objectAtIndex:j]] state];
                    if (LMRowUrgency(one) > LMRowUrgency(urgent)) urgent = one;
                }
                [(LMTabItem *)heading setState:urgent];
                [(LMTabItem *)heading placeMark];
            }
            if (collapsed && !searching) { [b setHidden:YES]; [x setHidden:YES]; continue; }
            y = visible++*rowHeight;
        }
        CGFloat gap = MIN(inset,MAX(0,(width-size)/2));
        NSRect row = NSMakeRect(gap,y,width-2*gap,rowHeight);
        if (gid && !searching) {
            CGFloat indent = wide ? LMSizeIcon : LMSizeTarget/2;
            row.origin.x += rtl ? 0 : indent;
            row.size.width = MAX(0,row.size.width-indent);
        }
        NSRect main = row;
        if (wide && !searching && !saved) {
            main.size.width -= size;
            if (rtl) main.origin.x += size;
        }
        [b setFrame:main];
        NSString *number = [NSString stringWithFormat:@"%lu",(unsigned long)i+1];
        NSString *name = [NSString stringWithFormat:@"%@, %@ of %lu",title,number,(unsigned long)[keys count]];
        if (saved) name = [@"Restore " stringByAppendingString:name];
        BOOL active = searching ? [candidate isEqual:key] : selected == [key integerValue];
        LMRowStatus *status = saved ? nil : [self status:key];
        BOOL stack = status && wide;
        NSString *detail = details && !status ? [self detail:key] : nil;
        if (status) name = [NSString stringWithFormat:@"%@, %@, %@ of %lu",title,[status spokenAt:now],number,
            (unsigned long)[keys count]];
        else if ([detail length]) name = [NSString stringWithFormat:@"%@, %@",name,detail];
        [b setResultTitle:[detail length] ? title : nil detail:detail];
        BOOL icon = !wide && [owner respondsToSelector:@selector(tabIconForID:)];
        [b setImage:icon ? [owner tabIconForID:[key integerValue]] : nil];
        BOOL rail = !wide && [self reports];
        NSString *label = icon || [detail length] || stack || rail ? @"" : (wide ? title : number);
        [b setScale:scale];
        if (stack) {
            [b showStacked:title status:status time:[status timeAt:now]];
            [b showTime:status text:[status timeAt:now]];
            [timedRows addObject:b];
        } else if (rail) [b showRailed:number state:[status state]];
        else [b setState:[status state]];
        [b placeMark];
        [b configure:name label:label selected:active palette:p];
        [b tell:status before:saved ? [@"Restore " stringByAppendingString:title] : title
            after:[NSString stringWithFormat:@", %@ of %lu",number,(unsigned long)[keys count]]];
        if (wide && !searching && !saved) {
            [x setFrame:NSMakeRect(rtl ? gap : NSMaxX(row)-size,y,size,LMSizeRow)];
            [x setIcon:archiveHeading ? LMIconArchive : LMIconClose];
            // What the chat is doing stays with its row: a second copy would go stale here.
            [x configure:status ? [NSString stringWithFormat:@"%@%@, %@ of %lu",archiveHeading ? @"Archive " : @"Close ",
                title,number,(unsigned long)[keys count]] : [(archiveHeading ? @"Archive " : @"Close ") stringByAppendingString:name]
                   label:@"" selected:NO palette:p];
            if (archiveHeading) [x setEnabled:[owner canArchiveTabID:[key integerValue]]];
        }
        if (active) {
            activeKey = [key integerValue];
            activeMain = main;
        }
    }
    [self showMark:activeMain key:activeKey changed:modeChanged palette:p];
    [self scheduleAges];
}
- (void)setIDs:(NSArray *)ids titles:(NSArray *)names selected:(NSInteger)key {
    NSParameterAssert([ids count] == [names count]);
    BOOL changed = selected != key || ![keys isEqual:ids];
    for (NSNumber *old in keys) if (![ids containsObject:old]) {
        for (NSMutableDictionary *items in [NSArray arrayWithObjects:buttons,closers,nil]) {
            [[items objectForKey:old] removeFromSuperview];
            [items removeObjectForKey:old];
        }
    }
    for (NSNumber *item in ids) if (![buttons objectForKey:item]) {
        LMBarButton *b = [self buttonIn:list action:@selector(choose:)];
        LMBarButton *x = [self buttonIn:list action:@selector(close:)];
        [b setTag:[item integerValue]]; [x setTag:[item integerValue]];
        [buttons setObject:b forKey:item]; [closers setObject:x forKey:item];
    }
    [keys release]; keys = [ids copy]; [titles release]; titles = [names copy];
    openCount = [keys count];
    while (archiveHeading && openCount && [owner isArchivedTabID:[[keys objectAtIndex:openCount-1] integerValue]])
        --openCount;
    if (openCount == [keys count]) showingArchive = NO;
    if (forwardGroup && ![self forwardGroupMember]) { [forwardGroup release]; forwardGroup = nil; }
    if ([groupHeadings count]) {
        NSMutableSet *live = [NSMutableSet set];
        for (NSNumber *item in keys) {
            NSString *group = [self groupID:item];
            if (group) [live addObject:group];
        }
        for (NSString *old in [groupHeadings allKeys]) if (![live containsObject:old]) {
            [[groupHeadings objectForKey:old] removeFromSuperview];
            [groupHeadings removeObjectForKey:old];
            [[shortcuts objectForKey:old] removeFromSuperview];
            [shortcuts removeObjectForKey:old];
            [collapsedGroups removeObjectForKey:old];
        }
    }
    if (openGroup && (key != selected || ![groupHeadings objectForKey:openGroup]))
        [self enterGroup:key != selected ? [self groupID:[NSNumber numberWithInteger:key]] : nil];
    if (key != selected) {
        NSString *group = [self groupID:[NSNumber numberWithInteger:key]];
        if (group) [collapsedGroups removeObjectForKey:group];
    }
    selected = key;
    if (searching) {
        NSArray *previous = [matches retain];
        [self filterTabs];
        changed = changed || ![matches isEqual:previous];
        [previous release];
    }
    [self arrange];
    if (changed) [self revealSelection];
}
- (NSMenuItem *)renameItemForButton:(LMBarButton *)item {
    if (sel_isEqual([item action], @selector(choose:)) && [owner respondsToSelector:@selector(tabRenameItemForID:)])
        return [owner tabRenameItemForID:[item tag]];
    if (![owner respondsToSelector:@selector(tabRenameItemForGroup:)]) return nil;
    NSString *gid = item == folderTitle ? openGroup : [[groupHeadings allKeysForObject:item] firstObject];
    return gid ? [owner tabRenameItemForGroup:gid] : nil;
}
- (BOOL)renameItem:(LMBarButton *)sender {
    NSMenuItem *command = [self renameItemForButton:sender];
    return command && [NSApp sendAction:[command action] to:[command target] from:command];
}
- (void)toggleGroup:(id)sender {
    NSString *gid = [[groupHeadings allKeysForObject:sender] firstObject];
    if (!gid) return;
    if (folderNavigation) {
        [self enterGroup:gid]; [self arrange];
        [list scrollPoint:NSZeroPoint];
        if ([[self window] firstResponder] == sender) [[self window] makeFirstResponder:back];
        return;
    }
    if ([[collapsedGroups objectForKey:gid] boolValue]) [collapsedGroups removeObjectForKey:gid];
    else [collapsedGroups setObject:[NSNumber numberWithBool:YES] forKey:gid];
    [self arrange];
}
- (BOOL)allowsGrouping { return !searching && [owner respondsToSelector:@selector(tabSidebar:moveID:ontoID:)]; }
- (void)trackTabPress:(NSEvent *)event button:(LMBarButton *)button {
    if (![button isEnabled] || ![self window]) return;
    NSInteger source = [button tag];
    BOOL canMove = [owner respondsToSelector:@selector(tabSidebar:moveID:ontoID:)];
    BOOL canUngroup = [owner respondsToSelector:@selector(tabSidebar:ungroupID:)];
    NSPoint start = [event locationInWindow];
    BOOL dragging = NO;
    while (YES) {
        NSEvent *next = [[self window] nextEventMatchingMask:(NSLeftMouseDraggedMask|NSLeftMouseUpMask|NSKeyDownMask)
            untilDate:[NSDate distantFuture] inMode:NSEventTrackingRunLoopMode dequeue:YES];
        if (!next) continue;
        if ([next type] == NSKeyDown && [[[next charactersIgnoringModifiers] description] isEqual:@"\033"]) {
            break;
        }
        NSPoint point = [next locationInWindow];
        if ([next type] == NSLeftMouseDragged) {
            if (!dragging && hypot(point.x-start.x,point.y-start.y) >= LMDragThreshold && (canMove || canUngroup)) {
                dragging = YES;
            }
            if (dragging) {
                [list autoscroll:next];
                NSPoint local = [list convertPoint:point fromView:nil];
                NSNumber *nextTarget = nil;
                for (NSNumber *key in keys) {
                    LMBarButton *candidateButton = [buttons objectForKey:key];
                    if (![candidateButton isHidden] && NSPointInRect(local,[candidateButton frame])) { nextTarget = key; break; }
                }
                if (!nextTarget) for (NSString *gid in groupHeadings) {
                    LMBarButton *heading = [groupHeadings objectForKey:gid];
                    if (![heading isHidden] && (NSPointInRect(local,[heading frame]) ||
                        (shortcuts && NSPointInRect(local,[[shortcuts objectForKey:gid] frame])))) {
                        for (NSNumber *key in keys) if ([[self groupID:key] isEqual:gid]) { nextTarget = key; break; }
                        break;
                    }
                }
                [dropTarget release]; dropTarget = [nextTarget retain];
                [self arrange]; [[self window] displayIfNeeded];
            }
        } else if ([next type] == NSLeftMouseUp) {
            if (dragging) {
                NSPoint local = [list convertPoint:point fromView:nil];
                if (!NSPointInRect([self convertPoint:point fromView:nil], [pane frame])) break;
                if (dropTarget && [dropTarget integerValue] != source && canMove)
                    [owner tabSidebar:self moveID:source ontoID:[dropTarget integerValue]];
                else if (!dropTarget && canUngroup && local.y >= NSMaxY([list bounds])
                         && [self groupID:[NSNumber numberWithInteger:source]])
                    [owner tabSidebar:self ungroupID:source];
            } else {
                NSPoint local = [button convertPoint:point fromView:nil];
                if (NSPointInRect(local,[button bounds])) {
                    [button sendAction:[button action] to:[button target]];
                }
            }
            break;
        }
    }
    [dropTarget release]; dropTarget = nil;
    [self arrange];
}
- (void)transition:(LMTransition *)sender layoutAtProgress:(CGFloat)progress {
    NSRect frame = area;
    CGFloat width = compact && overlayWidth ? overlayWidth : preferredWidth;
    CGFloat limit = compact || !pinned ? NSWidth(area)-LMSizeHeader : NSWidth(area)-pageMinimum;
    CGFloat rawW = round(LMSizeHeader + (MIN(limit,width)-LMSizeHeader)*progress);
    CGFloat span = MAX(0,MIN(limit,width)-LMSizeHeader);
    rawW = LMSizeHeader + LMDraggedExtent(self, area, span, rawW-LMSizeHeader, !interrupted);
    frame.size.width = MIN(NSWidth(area),MAX(LMSizeHeader,rawW));
    if (rtl) frame.origin.x = NSMaxX(area)-NSWidth(frame);
    if (!NSEqualRects(frame,[self frame])) {
        if (tracking) [self removeTrackingRect:tracking];
        // Redraw exposed siblings as the overlay retreats, even for a static page.
        [[self superview] setNeedsDisplayInRect:[self frame]];
        [self setFrame:frame];
        tracking = [self addTrackingRect:[self bounds] owner:self userData:NULL assumeInside:inside];
    }
    lmTabInTransition = YES;
    [self arrange];
    lmTabInTransition = NO;
}
- (NSRect)layoutIn:(NSRect)bounds minimumPage:(CGFloat)minimum {
    BOOL resized = !NSEqualSizes(area.size,bounds.size);
    area = bounds;
    rtl = [self userInterfaceLayoutDirection] == NSUserInterfaceLayoutDirectionRightToLeft;
    pageMinimum = minimum;
    BOOL fold = NSWidth(area)<minimum+LMLayoutNavigationMin || NSHeight(area)>NSWidth(area);
    if (compact != fold) {
        [self cancelDelay];
        // A rotation can interrupt a drag before the pointer or finger lifts.
        if (resizing && !interrupted) {
            if (!compact) {
                preferredWidth = dragStart.navigationWidth;
                pinned = !dragStart.navigationHidden;
            }
            interrupted = YES;
        }
        compact = fold;
        inside = overlayOpen = NO;
        overlayWidth = 0;
        expanded = searching || focused || (!compact && pinned);
    }
    CGFloat reserved = !compact && pinned ? MIN(preferredWidth,NSWidth(area)-minimum) :
        MIN(LMSizeHeader,NSWidth(area));
    [motion setExpanded:expanded animated:NO];
    if (!compact && (pinned || LMSlideFor(self)->extent.end)) reserved = NSWidth([self frame]);
    if (resized) [self revealSelection];
    if (!rtl) bounds.origin.x += reserved;
    bounds.size.width -= reserved;
    return bounds;
}
- (void)cancelDelay {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(reconcile) object:nil];
}
- (void)reconcile {
    [self cancelDelay];
    if (resizing) return;
    expanded = searching || (compact ? overlayOpen : pinned) || focused || inside;
    [motion setExpanded:expanded animated:YES];
}
- (void)trackPointer:(NSEvent *)event {
    if ([event window] != [self window]) return;
    if (LMWindowHasActiveSheet([self window]) ||
        !LMViewAcceptsPointerAtWindowPoint(self, [event locationInWindow])) {
        [self mouseExited:event];
        return;
    }
    NSPoint point = [self convertPoint:[event locationInWindow] fromView:nil];
    if (folderNavigation) {
        NSNumber *over = nil;
        NSPoint local = [list convertPoint:[event locationInWindow] fromView:nil];
        if (NSPointInRect(point,[pane frame])) for (LMBarButton *item in folderNavigation) {
            if (sel_isEqual([item action],@selector(choose:)) && local.y >= NSMinY([item frame]) && local.y < NSMaxY([item frame])) {
                over = [NSNumber numberWithInteger:[item tag]]; break;
            }
        }
        [self hoverTab:over];
    }
    if (NSPointInRect(point,[self bounds])) [self mouseEntered:event];
    else [self mouseExited:event];
}
- (void)mouseDown:(NSEvent *)event { (void)event; }
- (void)rightMouseDown:(NSEvent *)event { (void)event; }
- (void)otherMouseDown:(NSEvent *)event { (void)event; }
- (void)scrollWheel:(NSEvent *)event { (void)event; }
- (void)mouseMoved:(NSEvent *)event { (void)event; }
- (void)mouseEntered:(NSEvent *)event {
    if (resizing) return;
    // Leave the trailing gutter still so a pointer can aim at the grip.
    CGFloat x = [self convertPoint:[event locationInWindow] fromView:nil].x;
    if (event && !expanded && (rtl ? x < LMSizeDividerHit : x >= NSWidth([self bounds])-LMSizeDividerHit)) {
        [self mouseExited:event];
        return;
    }
    if (inside) return;
    inside = YES; [self cancelDelay];
    if (!expanded) [self performSelector:@selector(reconcile) withObject:nil afterDelay:LMTimeSidebarReveal/1000.];
}
- (void)mouseExited:(NSEvent *)event {
    [self hoverTab:nil];
    if (!inside) return;
    inside = NO; [self cancelDelay];
    if (expanded && !(compact ? overlayOpen : pinned) && !focused)
        [self performSelector:@selector(reconcile) withObject:nil afterDelay:LMTimeSidebarDismiss/1000.];
}
- (void)focusChanged:(BOOL)flag { focused = flag; [self reconcile]; }
- (void)searchTabs:(id)sender {
    if (searching && sender == find) { [self endSearch]; [self focusSelection]; return; }
    if (!searching) {
        savedScroll = [pane documentVisibleRect].origin;
        searching = YES;
        [self cancelDelay]; expanded = YES;
        [self filterTabs];
        [motion setExpanded:YES animated:NO];
        [self revealSelection];
    }
    [[self window] makeFirstResponder:query]; [query selectText:self];
}
- (void)controlTextDidChange:(NSNotification *)note {
    candidate = nil;
    if ([owner respondsToSelector:@selector(tabSidebar:searchChanged:)])
        [owner tabSidebar:self searchChanged:[query stringValue]];
    [self filterTabs]; [self arrange];
    if ([[query stringValue] length]) [self revealSelection];
    else [list scrollPoint:savedScroll];
}
- (void)endSearch {
    if (!searching) return;
    searching = NO;
    if ([query currentEditor]) [[self window] makeFirstResponder:nil];
    [query setStringValue:@""];
    if ([owner respondsToSelector:@selector(tabSidebar:searchChanged:)])
        [owner tabSidebar:self searchChanged:@""];
    [matches release]; matches = nil; candidate = nil;
    [self arrange]; [list scrollPoint:savedScroll];
    [self reconcile];
}
- (BOOL)handleSearchKey:(NSEvent *)event {
    id focusedItem = [[self window] firstResponder];
    if ([[event charactersIgnoringModifiers] length] == 1 && [[event charactersIgnoringModifiers] characterAtIndex:0] == NSF2FunctionKey &&
        !([event modifierFlags] & (NSControlKeyMask|NSAlternateKeyMask|NSCommandKeyMask|NSShiftKeyMask)) &&
        [focusedItem isKindOfClass:[LMTabItem class]] && [focusedItem target] == self)
        return [self renameItem:focusedItem];
    if (folderNavigation && [[event charactersIgnoringModifiers] isEqual:@"\177"]) {
        LMBarButton *item = (LMBarButton *)[[self window] firstResponder];
        if ([folderNavigation containsObject:item] && [buttons objectForKey:[NSNumber numberWithInteger:[item tag]]] == item
                && archiveHeading && [owner canArchiveTabID:[item tag]]) {
            [owner closeTabID:[item tag]]; return YES;
        }
    }
    if (openGroup && folderNavigation && [[event charactersIgnoringModifiers] isEqual:@"\033"]
        && [[[self window] firstResponder] isKindOfClass:[LMTabItem class]]) {
        [self allTabs:self]; return YES;
    }
    if (!searching || ![query currentEditor]) return NO;
    NSString *text = [event charactersIgnoringModifiers];
    unichar c = [text length] ? [text characterAtIndex:0] : 0;
    if (c == NSCarriageReturnCharacter || c == NSEnterCharacter) {
        if (candidate) [self choose:[buttons objectForKey:candidate]];
    } else if (c == NSDownArrowFunctionKey || c == NSUpArrowFunctionKey) {
        NSInteger count = [matches count];
        if (count) {
            NSInteger pos = [matches indexOfObject:candidate];
            candidate = [matches objectAtIndex:(pos+count+(c == NSDownArrowFunctionKey ? 1 : -1))%count];
            [self arrange]; [self revealSelection];
        }
    } else return NO;
    return YES;
}
- (void)focusSelection {
    [self endSearch]; [self revealSelection];
    [[self window] makeFirstResponder:[self selectionButton:[NSNumber numberWithInteger:selected]]];
}
- (void)dismiss {
    [self endSearch];
    [self cancelDelay];
    overlayOpen = NO;
    expanded = !compact && pinned;
    [motion setExpanded:expanded animated:YES];
}
- (BOOL)dismissOverlay {
    if (!compact || !expanded || searching) return NO;
    [self dismiss];
    return YES;
}
- (CGFloat)preferredWidth { return preferredWidth; }
- (void)restoreWidth:(CGFloat)width pinned:(BOOL)flag {
    [self cancelResize];
    [self cancelDelay];
    preferredWidth = LMPreferredWidth(width,LMLayoutNavigationInitial,LMLayoutNavigationMin,LMLayoutNavigationMax);
    pinned = flag;
    overlayOpen = NO;
    overlayWidth = 0;
    expanded = searching || (pinned && !compact);
}
- (void)savePreferences {
    if ([owner respondsToSelector:@selector(tabSidebarPreferencesChanged:)])
        [owner tabSidebarPreferencesChanged:self];
}
- (BOOL)cancelResize {
    if (!resizing) return NO;
    [divider cancelOperation:nil];
    return YES;
}
- (void)presentTabs {
    [owner tabSidebarLayoutChanged:self];
}
- (void)resizePane:(LMPane)which by:(CGFloat)delta finished:(BOOL)finished {
    if (!resizing) {
        if (finished || delta) return;
        [self cancelDelay];
        interrupted = NO;
        startWidth = expanded ? NSWidth([self frame]) : 0;
        wasExpanded = expanded;
        dragStart = (LMPanePreferences){.navigationWidth = compact && overlayWidth ? overlayWidth : preferredWidth,
                                      .navigationHidden = !(compact ? overlayOpen : pinned)};
        resizing = YES;
        return;
    }
    if (interrupted) { if (finished) resizing = NO; return; }
    CGFloat limit = NSWidth(area) - (compact ? LMSizeHeader : pageMinimum);
    LMPanePreferences next = LMTrackPane(self, self, @selector(presentTabs), dragStart, LMNavigation,
        startWidth, delta, LMLayoutNavigationMin, MIN(limit,LMLayoutNavigationMax), finished);
    if (compact) {
        overlayWidth = next.navigationWidth;
        overlayOpen = !next.navigationHidden;
    } else {
        preferredWidth = next.navigationWidth;
        pinned = !next.navigationHidden;
    }
    expanded = delta ? !next.navigationHidden : wasExpanded;
    resizing = !finished;
    if (finished && delta && !compact) [self savePreferences];
    [owner tabSidebarLayoutChanged:self];
}
- (void)togglePin:(id)sender {
    if (resizing) return;
    [self cancelDelay];
    if (compact) overlayOpen = !overlayOpen;
    else { pinned = !pinned; [self savePreferences]; }
    expanded = (compact ? overlayOpen : pinned) || searching;
    [owner tabSidebarLayoutChanged:self];
}
- (void)create:(id)sender { [self dismissOverlay]; [owner newTab:self]; }
- (void)choose:(id)sender {
    NSInteger key = [sender tag];
    NSString *group = [self groupID:[NSNumber numberWithInteger:key]];
    if (group) [collapsedGroups removeObjectForKey:group];
    [self endSearch];
    if (shortcuts) {
        BOOL keyboard = [[self window] firstResponder] == sender;
        [self enterGroup:group]; [self hoverTab:nil]; [self arrange];
        if (keyboard) [[self window] makeFirstResponder:[buttons objectForKey:[NSNumber numberWithInteger:key]]];
    }
    [self dismissOverlay];
    [owner selectTabID:key];
    [self revealSelection];
}
- (void)toggleArchive:(id)sender {
    showingArchive = !showingArchive;
    [self arrange];
    NSRect reveal = [archiveHeading frame];
    if (showingArchive) reveal.size.height += LMSizeRow;
    [list scrollRectToVisible:reveal];
}
- (void)close:(id)sender { [owner closeTabID:[sender tag]]; }
- (void)step:(NSInteger)delta {
    if ([folderNavigation count]) {
        NSInteger pos = [folderNavigation indexOfObject:[[self window] firstResponder]];
        NSInteger n = [folderNavigation count];
        if (pos == NSNotFound) pos = delta > 0 ? -1 : 0;
        LMBarButton *next = [folderNavigation objectAtIndex:(pos+n+delta)%n];
        [[self window] makeFirstResponder:next]; [list scrollRectToVisible:[next frame]];
        return;
    }
    NSMutableArray *navigable = [NSMutableArray array];
    for (NSUInteger i=0; i<openCount; ++i) {
        NSNumber *key = [keys objectAtIndex:i];
        NSString *gid = [self groupID:key];
        if (!gid || ![[collapsedGroups objectForKey:gid] boolValue]) [navigable addObject:key];
    }
    NSInteger count = [navigable count];
    if (!count) return;
    NSInteger pos = [navigable indexOfObject:[NSNumber numberWithInteger:selected]];
    if (pos == NSNotFound) pos = delta < 0 ? 0 : -1;
    NSInteger next = (pos + delta + count) % count;
    [owner selectTabID:[[navigable objectAtIndex:next] integerValue]];
    [self focusSelection];
}
@end
