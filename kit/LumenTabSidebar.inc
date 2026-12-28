// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenTabSidebar.h"
#import "LumenBar.inc"
#import "LumenIcons.h"
#import "LumenTransition.inc"

@interface LMTabList : NSView @end
@implementation LMTabList
- (BOOL)isFlipped { return YES; }
@end

@interface LMTabSidebar (Internal)
- (void)step:(NSInteger)delta;
- (void)choose:(id)sender;
- (void)focusChanged:(BOOL)flag;
@end

@interface LMTabItem : LMBarButton {
    NSString *resultTitle, *resultDetail;
}
- (void)setResultTitle:(NSString *)title detail:(NSString *)detail;
@end
@implementation LMTabItem
- (void)dealloc {
    [resultTitle release]; [resultDetail release];
    [super dealloc];
}
- (void)setResultTitle:(NSString *)title detail:(NSString *)detail {
    [resultTitle release]; resultTitle = [title copy];
    [resultDetail release]; resultDetail = [detail copy];
}
- (void)drawRect:(NSRect)rect {
    [super drawRect:rect];
    if ([[self title] length] || barIcon >= 0) return;
    NSRect box = [self bounds];
    if (resultTitle) {
        CGFloat width = NSWidth(box)-2*LMSpace2;
        CGFloat y = (NSHeight(box)-LMTypeLabelHeight-LMTypeCaptionHeight)/2;
        LMDrawLabel(resultTitle, NSMakeRect(LMSpace2, y, width, LMTypeLabelSize + 6),
                    LMFontWeight(LMTypeLabelSize, [self effectiveFontWeight]),
                    LMRawColor(marked ? palette.accentText : palette.ink));
        LMLabel(resultDetail,LMSpace2,y+LMTypeLabelHeight,width,LMTypeCaptionSize,NO,palette.mutedStrong);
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
- (id)initWithOwner:(id<LMTabSidebarDelegate>)delegate {
    if ((self = [super initWithFrame:NSZeroRect])) {
        owner = delegate;
        lmTabLastKey = NSNotFound;
        lmTabLastY = -1.0;
        motion = [[LMTransition alloc] initWithSpring:LMSpringSpatialDefault];
        [motion setLayoutDelegate:self];
        buttons = [NSMutableDictionary new]; closers = [NSMutableDictionary new];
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
        [pane setDocumentView:list]; [self addSubview:pane];
        mark = [[[LMVerticalPillMark alloc] initWithFrame:NSZeroRect] autorelease];
        [list addSubview:mark positioned:NSWindowBelow relativeTo:nil];
    }
    return self;
}
- (void)viewWillMoveToWindow:(NSWindow *)newWindow {
    if (!newWindow) {
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(reconcile) object:nil];
        if (tracking) { [self removeTrackingRect:tracking]; tracking = 0; }
        inside = NO;
    }
    [super viewWillMoveToWindow:newWindow];
}
- (void)dealloc {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(reconcile) object:nil];
    if (tracking) { [self removeTrackingRect:tracking]; tracking = 0; }
    [motion stop]; [motion setLayoutDelegate:nil]; [motion release];
    [matches release];
    [keys release]; [titles release]; [buttons release]; [closers release];
    [super dealloc];
}
- (BOOL)isSearching { return searching; }
- (NSString *)detail:(NSNumber *)key {
    return [owner respondsToSelector:@selector(tabDetailForID:)] ? [owner tabDetailForID:[key integerValue]] : nil;
}
- (void)filterTabs {
    NSString *term = [[query stringValue] stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSMutableArray *results = [NSMutableArray array];
    for (NSUInteger i=0; i<[keys count]; ++i) {
        NSNumber *key = [keys objectAtIndex:i];
        if (![term length] || [[titles objectAtIndex:i] rangeOfString:term options:NSCaseInsensitiveSearch].length ||
            [([self detail:key] ?: @"") rangeOfString:term options:NSCaseInsensitiveSearch].length)
            [results addObject:key];
    }
    NSNumber *prior = [term length] ? candidate : [NSNumber numberWithInteger:selected];
    NSUInteger pos = prior ? [results indexOfObject:prior] : NSNotFound;
    candidate = pos == NSNotFound ? [results firstObject] : [results objectAtIndex:pos];
    [matches release]; matches = [results copy];
    [summary setStringValue:[matches count] ? [NSString stringWithFormat:@"%lu of %lu tabs",
        (unsigned long)[matches count],(unsigned long)[keys count]] : @"No matching tabs"];
}
- (void)revealSelection {
    NSNumber *key = searching ? candidate : [NSNumber numberWithInteger:selected];
    if (key) [list scrollRectToVisible:[[buttons objectForKey:key] frame]];
}
- (void)arrange {
    CGFloat w = NSWidth([self bounds]), h = NSHeight([self bounds]);
    if (!w || !h) return;
    CGFloat inset = LMSpace2, size = LMSizeTarget;
    BOOL wide = w >= LMLayoutNavigationMin;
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
    [find setOutlined:wide];
    [find configure:searchAction label:wide ? searchAction : @"" selected:searching palette:p];
    [create setFrame:NSMakeRect(inset,inset,w-2*inset,size)];
    [create setIcon:LMIconPlus];
    [create setOutlined:wide];
    [create configure:@"New Tab" label:wide ? @"New Tab" : @"" selected:NO palette:p];
    [pin setFrame:NSMakeRect(inset,h-inset-size,w-2*inset,size)];
    NSString *action = pinned ? @"Collapse Tabs" : @"Pin Tabs Open";
    [pin setIcon:LMIconPin];
    [pin setOutlined:wide];
    [pin configure:action label:wide ? action : @"" selected:pinned palette:p];
    CGFloat top = LMSizeHeader + (searching ? LMTypeLabelHeight : 0);
    [pane setFrame:NSMakeRect(0,top,w,MAX(0,h-top-2*LMSizeHeader))];
    BOOL details = searching && [owner respondsToSelector:@selector(tabDetailForID:)];
    CGFloat rowHeight = details ? LMSizeHeader : LMSizeRow;
    NSUInteger archived = [keys count] - openCount;
    BOOL group = archived && !searching;
    [archiveHeading setHidden:!group];
    CGFloat height = (searching ? [matches count] : openCount + (showingArchive ? archived : 0) + group)*rowHeight;
    [list setFrameSize:NSMakeSize(w,height)];
    CGFloat width = [pane contentSize].width;
    [list setFrameSize:NSMakeSize(width,height)];
    [mark setFrame:[list bounds]];
    if (group) {
        NSString *label = [NSString stringWithFormat:@"Archived (%lu)", (unsigned long)archived];
        [archiveHeading setFrame:NSMakeRect(inset,openCount*rowHeight,width-2*inset,rowHeight)];
        [archiveHeading setIcon:wide ? (showingArchive ? LMIconChevronDown : LMIconChevron) : LMIconArchive];
        [archiveHeading configure:[(showingArchive ? @"Hide " : @"Show ") stringByAppendingString:label]
                             label:wide ? label : @"" selected:showingArchive palette:p];
    }
    BOOL modeChanged = (searching != lmTabLastSearch);
    lmTabLastSearch = searching;
    NSInteger activeKey = NSNotFound;
    NSRect activeMain = NSZeroRect;
    NSUInteger visible = 0;
    for (NSUInteger i=0; i<[keys count]; ++i) {
        NSNumber *key = [keys objectAtIndex:i];
        NSString *title = [titles objectAtIndex:i];
        LMTabItem *b = [buttons objectForKey:key];
        LMBarButton *x = [closers objectForKey:key];
        BOOL saved = i >= openCount;
        BOOL hidden = searching ? ![matches containsObject:key] : saved && !showingArchive;
        [b setHidden:hidden];
        [x setHidden:!wide || searching || saved];
        if (hidden) continue;
        CGFloat y = (visible++ + (group && saved))*rowHeight, gap = MIN(inset,MAX(0,(width-size)/2));
        NSRect row = NSMakeRect(gap,y,width-2*gap,rowHeight);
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
        NSString *detail = details ? [self detail:key] : nil;
        if ([detail length]) name = [NSString stringWithFormat:@"%@, %@",name,detail];
        [b setResultTitle:[detail length] ? title : nil detail:detail];
        BOOL icon = !wide && [owner respondsToSelector:@selector(tabIconForID:)];
        [b setImage:icon ? [owner tabIconForID:[key integerValue]] : nil];
        NSString *label = icon || [detail length] ? @"" : (wide ? title : number);
        [b configure:name label:label selected:active palette:p];
        if (wide && !searching && !saved) {
            [x setFrame:NSMakeRect(rtl ? gap : NSMaxX(row)-size,y,size,LMSizeRow)];
            [x setIcon:archiveHeading ? LMIconArchive : LMIconClose];
            [x configure:[(archiveHeading ? @"Archive " : @"Close ") stringByAppendingString:name]
                   label:@"" selected:NO palette:p];
            if (archiveHeading) [x setEnabled:[owner canArchiveTabID:[key integerValue]]];
        }
        if (active) {
            activeKey = [key integerValue];
            activeMain = main;
        }
    }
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
- (void)transition:(LMTransition *)sender layoutAtProgress:(CGFloat)progress {
    NSRect frame = area;
    CGFloat rawW = round(LMSizeHeader + (LMLayoutNavigationInitial-LMSizeHeader)*progress);
    frame.size.width = MAX(LMSizeHeader, rawW);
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
    BOOL resized = NSHeight(area) != NSHeight(bounds);
    area = bounds;
    rtl = [self userInterfaceLayoutDirection] == NSUserInterfaceLayoutDirectionRightToLeft;
    CGFloat reserved = pinned && NSWidth(area) >= minimum+LMLayoutNavigationInitial ?
        LMLayoutNavigationInitial : LMSizeHeader;
    [motion setExpanded:expanded animated:NO];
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
    expanded = searching || pinned || focused || inside;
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
    if (NSPointInRect(point,[self bounds])) [self mouseEntered:event];
    else [self mouseExited:event];
}
- (void)mouseDown:(NSEvent *)event { (void)event; }
- (void)rightMouseDown:(NSEvent *)event { (void)event; }
- (void)otherMouseDown:(NSEvent *)event { (void)event; }
- (void)scrollWheel:(NSEvent *)event { (void)event; }
- (void)mouseMoved:(NSEvent *)event { (void)event; }
- (void)mouseEntered:(NSEvent *)event {
    if (inside) return;
    inside = YES; [self cancelDelay];
    if (!expanded) [self performSelector:@selector(reconcile) withObject:nil afterDelay:LMTimeSidebarReveal/1000.];
}
- (void)mouseExited:(NSEvent *)event {
    if (!inside) return;
    inside = NO; [self cancelDelay];
    if (expanded && !pinned && !focused)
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
    [self filterTabs]; [self arrange];
    if ([[query stringValue] length]) [self revealSelection];
    else [list scrollPoint:savedScroll];
}
- (void)endSearch {
    if (!searching) return;
    searching = NO;
    if ([query currentEditor]) [[self window] makeFirstResponder:nil];
    [query setStringValue:@""];
    [matches release]; matches = nil; candidate = nil;
    [self arrange]; [list scrollPoint:savedScroll];
    [self reconcile];
}
- (BOOL)handleSearchKey:(NSEvent *)event {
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
    [[self window] makeFirstResponder:[buttons objectForKey:[NSNumber numberWithInteger:selected]]];
}
- (void)dismiss {
    [self endSearch];
    [self cancelDelay];
    expanded = pinned;
    [motion setExpanded:expanded animated:YES];
}
- (void)togglePin:(id)sender {
    [self cancelDelay];
    pinned = !pinned; expanded = pinned || searching;
    [owner tabSidebarLayoutChanged:self];
}
- (void)create:(id)sender { [owner newTab:self]; }
- (void)choose:(id)sender {
    NSInteger key = [sender tag];
    [self endSearch];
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
    NSInteger count = openCount;
    if (!count) return;
    NSInteger pos = [keys indexOfObject:[NSNumber numberWithInteger:selected]];
    [owner selectTabID:[[keys objectAtIndex:(pos+delta+count)%count] integerValue]];
    [self focusSelection];
}
@end
