// SPDX-License-Identifier: GPL-2.0-or-later
#import "../kit/LumenBar.h"
#import "../kit/LumenIcons.h"
#import "../kit/LumenLayout.h"

static CGFloat ltScale(void) {
    return MAX(1, MIN(2, [[NSUserDefaults standardUserDefaults] doubleForKey:@"LumenTextScale"]));
}
static CGFloat ltControl(void) {
    return MAX(LMSizeTarget, ceil(LMTypeActionHeight * ltScale()) + LMSpace2);
}
static CGFloat ltBarHeight(void) { return ltControl() + 2*LMSpace2; }

@interface LMBarButton (LTAccessiblePress)
- (BOOL)accessibilityPerformPress;
@end
@interface LTTool : LMBarButton {
@public
    NSInteger icon;
}
@end
@implementation LTTool
- (void)drawRect:(NSRect)region {
    [super drawRect:region];
    if (icon < 0) return;
    NSRect b = [self bounds];
    LMDrawIcon(icon, NSMakeRect(round(NSMidX(b)-LMSizeIcon/2), round(NSMidY(b)-LMSizeIcon/2),
        LMSizeIcon, LMSizeIcon), LMColorInk(), NO);
}
@end

static LTTool *ltTool(NSView *host, id owner, SEL action, NSString *name, NSString *text, NSInteger icon) {
    LTTool *button = [[[LTTool alloc] initWithFrame:NSZeroRect] autorelease];
    button->icon = icon;
    [button setTarget:owner];
    [button setAction:action];
    [button configure:name label:text selected:NO palette:LMPaletteCurrent()];
    [host addSubview:button];
    return button;
}

@interface LTTabStripView : NSView {
    LTWindowController *controller;
    NSMutableDictionary *buttons;
    LMBarMark *mark;
    LTTool *add, *search, *list, *split, *smaller, *zoom, *larger;
    NSInteger first, drop;
    CGFloat stride;
    BOOL rtl;
    CGFloat previousWidth;
    NSString *filter;
}
- (id)initWithFrame:(NSRect)frame controller:(LTWindowController *)ctrl;
- (void)refresh;
- (void)dragTab:(LTTerminalTab *)item event:(NSEvent *)event;
- (void)setFilter:(NSString *)query;
- (BOOL)matchesFilter:(NSString *)query;
- (NSArray *)visibleTabs;
@end

@interface LTTabButton : LMBarButton {
@public
    LTTerminalTab *item;
    LTTool *close;
}
@end
@implementation LTTabButton
- (void)dealloc { [item release]; [super dealloc]; }
- (void)mouseDown:(NSEvent *)event {
    [(LTTabStripView *)[self superview] dragTab:item event:event];
}
- (void)otherMouseDown:(NSEvent *)event {
    if ([event buttonNumber] == 2) [close accessibilityPerformPress];
}
- (void)drawRect:(NSRect)region {
    [super drawRect:region];
    LMPalette p = LMPaletteCurrent();
    CGFloat d = LMSpace2;
    NSRect dot = NSMakeRect(LMSpace2, round(NSMidY([self bounds])-d/2), d, d);
    [LMRawColor([item hasExited] ? p.outline : [item isElevated] ? p.critical : p.success) set];
    NSBezierPath *path = [NSBezierPath bezierPathWithOvalInRect:dot];
    if ([item hasExited]) [path stroke];
    else if ([item isElevated]) NSRectFill(dot);
    else [path fill];
}
@end

@implementation LTTabStripView
- (NSView *)hitTest:(NSPoint)point {
    return LMHeaderStripHit(self,[super hitTest:point]);
}
- (id)initWithFrame:(NSRect)frame controller:(LTWindowController *)ctrl {
    if (!(self = [super initWithFrame:frame])) return nil;
    controller = ctrl;
    drop = -1;
    buttons = [NSMutableDictionary new];
    add = ltTool(self, ctrl, @selector(newTab:), @"New Tab", @"", LMIconPlus);
    list = ltTool(self, ctrl, @selector(searchTabs:), @"Search Tabs", @"", LMIconList);
    search = ltTool(self, ctrl, @selector(toggleFindBar:), @"Find in Pane", @"", LMIconSearch);
    split = ltTool(self, ctrl, @selector(splitRight:), @"Split Right", @"", LMIconColumns);
    smaller = ltTool(self, ctrl, @selector(zoomOut:), @"Zoom Out", @"−", -1);
    zoom = ltTool(self, ctrl, @selector(zoomReset:), @"Reset Zoom", @"", -1);
    larger = ltTool(self, ctrl, @selector(zoomIn:), @"Zoom In", @"+", -1);
    mark = [[[LMBarMark alloc] initWithFrame:[self bounds]] autorelease];
    [self addSubview:mark];
    return self;
}
- (void)dealloc { [buttons release]; [filter release]; [super dealloc]; }
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NSMinY([self frame]) >= LMSizeHeader; }
- (void)drawRect:(NSRect)region {
    if (![self isOpaque]) return;
    [LMRawColor(LMPaletteCurrent().sidebarBg) set];
    NSRectFill(region);
}
- (void)open:(LTTabButton *)sender {
    NSUInteger index = [[controller tabs] indexOfObjectIdenticalTo:sender->item];
    if (index == NSNotFound) return;
    [controller selectTabAtIndex:index];
}
- (void)closeTab:(id)sender {
    for (LTTabButton *button in [buttons allValues])
        if (button->close == sender) {
            [controller requestCloseTabAtIndex:[[controller tabs] indexOfObjectIdenticalTo:button->item]];
            return;
        }
}
- (void)setFilter:(NSString *)query {
    [filter release];
    filter = [query copy];
    [self refresh];
}
- (BOOL)matchesFilter:(NSString *)query { return [filter isEqual:query]; }
- (NSArray *)visibleTabs {
    if (![filter length]) return [controller tabs];
    NSMutableArray *matches = [NSMutableArray array];
    for (LTTerminalTab *item in [controller tabs])
        if ([[item displayTitle] rangeOfString:filter options:NSCaseInsensitiveSearch].location != NSNotFound)
            [matches addObject:item];
    return matches;
}
- (void)refresh {
    NSRect b = [self bounds];
    rtl = [self userInterfaceLayoutDirection] == NSUserInterfaceLayoutDirectionRightToLeft;
    CGFloat side = ltControl(), gap = LMSpace2, slot = side + gap;
    CGFloat end = NSWidth(b)-gap;
    CGFloat minimum = MIN(LMLayoutNavigationMin * ltScale(), MAX(2*side, end - 3*slot-gap));
    LMPalette colors = LMPaletteCurrent();
    NSArray *tools = [NSArray arrayWithObjects:search, list, add, split, larger, zoom, smaller, nil];
    BOOL showZoom = end >= minimum + 8*slot + gap;
    for (LTTool *button in tools) {
        BOOL hide = button == split ? end < minimum + slot + gap :
            (button == larger || button == smaller || button == zoom) && !showZoom;
        [button setHidden:hide];
        if (hide) continue;
        CGFloat width = button == zoom ? 2*side : side;
        end -= width;
        [button setFrame:LMLogicalRect(b,NSMakeRect(end,gap,width,side),rtl)];
        [button setFont:LMFont(LMTypeLabelSize * ltScale(),NO)];
        NSString *title = button == zoom ? [NSString stringWithFormat:@"%.0f%%",100*[controller fontSize]/LTBaseSize()] : [button title];
        [button configure:[button command] label:title selected:(button == search && [controller isFindVisible] && !filter)
            || (button == list && filter) palette:colors];
        end -= gap;
    }
    NSArray *tabs = [self visibleTabs];
    NSInteger count = [tabs count], active = [tabs indexOfObjectIdenticalTo:[controller activeTab]];
    NSInteger capacity = MAX(1, floor((end-gap)/minimum));
    stride = MIN(LMLayoutListMin, floor((end-gap)/MAX(1,MIN(count,capacity))));
    if (active == NSNotFound) first = 0;
    else first = MAX(0,MIN(MIN(first,active),count-capacity));
    if (active != NSNotFound && active >= first+capacity) first = active-capacity+1;
    for (NSNumber *key in [buttons allKeys]) {
        LTTabButton *button = [buttons objectForKey:key];
        if (![[controller tabs] containsObject:button->item]) {
            [button->close removeFromSuperview];
            [button removeFromSuperview];
            [buttons removeObjectForKey:key];
        } else if (![tabs containsObject:button->item] ||
                   (NSInteger)[tabs indexOfObject:button->item] < first ||
                   (NSInteger)[tabs indexOfObject:button->item] >= first+capacity) {
            [button setHidden:YES];
            [button->close setHidden:YES];
        }
    }
    [mark setFrame:b];
    [mark setHidden:active == NSNotFound && drop < 0];
    for (NSInteger i = first; i < MIN(count,first+capacity); i++) {
        LTTerminalTab *item = [tabs objectAtIndex:i];
        NSNumber *key = [NSNumber numberWithUnsignedInteger:[item tabNumber]];
        LTTabButton *button = [buttons objectForKey:key];
        if (!button) {
            button = [[[LTTabButton alloc] initWithFrame:NSZeroRect] autorelease];
            button->item = [item retain];
            [button setTarget:self];
            [button setAction:@selector(open:)];
            [button setTabDirty:NO];
            [self addSubview:button];
            button->close = ltTool(self,self,@selector(closeTab:),@"Close Tab",@"",LMIconClose);
            [buttons setObject:button forKey:key];
        }
        [button setHidden:NO];
        [button->close setHidden:NO];
        CGFloat x = gap + (i-first)*stride;
        NSRect rect = LMLogicalRect(b,NSMakeRect(x,gap,stride-gap,side),rtl);
        [button setFrame:LMLogicalRect(b,NSMakeRect(x,gap,stride-gap-side,side),rtl)];
        [button->close setFrame:LMLogicalRect(b,NSMakeRect(x+stride-gap-side,gap,side,side),rtl)];
        [button setFont:LMFont(LMTypeLabelSize*ltScale(),NO)];
        NSString *name = [NSString stringWithFormat:@"%@, %@, tab %ld of %ld", [item displayTitle],
            [item hasExited] ? @"exited" : [item isElevated] ? @"elevated" : @"running", (long)i+1,(long)count];
        [button configure:name label:[item displayTitle] selected:i == active palette:colors];
        [button->close configure:[@"Close " stringByAppendingString:[item displayTitle]] label:@"" selected:NO palette:colors];
        if (i == (drop >= 0 ? drop : active)) {
            rect.origin.y += gap;
            [mark selectRect:rect color:colors.accentText animated:previousWidth == NSWidth(b) && drop < 0];
            previousWidth = NSWidth(b);
        }
    }
    [self setNeedsDisplay:YES];
}
- (void)dragTab:(LTTerminalTab *)item event:(NSEvent *)event {
    NSPoint start = [event locationInWindow];
    while (YES) {
        NSEvent *next = [[self window] nextEventMatchingMask:NSLeftMouseDraggedMask|NSLeftMouseUpMask|NSKeyDownMask];
        if (!next) break;
        if ([next type] == NSKeyDown) {
            if ([[next charactersIgnoringModifiers] isEqual:@"\033"]) break;
            continue;
        }
        NSPoint point = [self convertPoint:[next locationInWindow] fromView:nil];
        if (!filter && (drop >= 0 || fabs([next locationInWindow].x-start.x) >= LMDragThreshold)) {
            CGFloat x = rtl ? NSWidth([self bounds])-point.x : point.x;
            drop = first + floor((x-LMSpace2)/stride);
            if (drop < 0 || drop >= (NSInteger)[[controller tabs] count] || !NSPointInRect(point,[self bounds])) drop = -1;
            [self refresh];
        }
        if ([next type] == NSLeftMouseUp) {
            if (drop >= 0) [controller moveTab:item toIndex:drop];
            else if (NSPointInRect(point,[self bounds]) && fabs([next locationInWindow].x-start.x) < LMDragThreshold)
                [[buttons objectForKey:[NSNumber numberWithUnsignedInteger:[item tabNumber]]] accessibilityPerformPress];
            break;
        }
    }
    drop = -1;
    [self refresh];
}
@end

@interface LTFindBarView : NSView {
    LTWindowController *controller;
    LMBarField *queryField;
    NSTextField *status;
    LTTool *prev, *next, *close;
    BOOL searchingTabs;
}
- (id)initWithFrame:(NSRect)frame controller:(LTWindowController *)ctrl;
- (NSTextField *)queryField;
- (NSString *)queryText;
- (void)focusQueryField;
- (void)layoutControls;
- (void)setTabSearch:(BOOL)flag;
- (BOOL)searchingTabs;
- (void)updateStatus:(NSString *)message;
@end

@implementation LTFindBarView
- (id)initWithFrame:(NSRect)frame controller:(LTWindowController *)ctrl {
    if (!(self = [super initWithFrame:frame])) return nil;
    controller = ctrl;
    queryField = [[[LMBarField alloc] initWithFrame:NSZeroRect] autorelease];
    [queryField setDelegate:(id)self];
    [queryField setTarget:self];
    [queryField setAction:@selector(submit:)];
    [self addSubview:queryField];
    status = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
    [status setBezeled:NO];
    [status setEditable:NO];
    [status setSelectable:NO];
    [status setDrawsBackground:NO];
    [self addSubview:status];
    prev = ltTool(self,ctrl,@selector(findPrevious:),@"Previous Match",@"↑",-1);
    next = ltTool(self,ctrl,@selector(findNext:),@"Next Match",@"↓",-1);
    close = ltTool(self,ctrl,@selector(hideFindBar:),@"Close Find",@"",LMIconClose);
    [self setTabSearch:NO];
    return self;
}
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)region { [LMColorHeaderBg() set]; NSRectFill(region); }
- (NSTextField *)queryField { return queryField; }
- (NSString *)queryText { return [queryField stringValue] ?: @""; }
- (BOOL)searchingTabs { return searchingTabs; }
- (void)setTabSearch:(BOOL)flag {
    if (flag != searchingTabs) [queryField setStringValue:@""];
    searchingTabs = flag;
    NSString *name = flag ? @"Search Tabs" : @"Find in Pane";
    [queryField setToolTip:name];
    [[queryField cell] setPlaceholderString:name];
}
- (void)focusQueryField { [queryField selectText:self]; }
- (void)layoutControls {
    NSRect b = [self bounds];
    CGFloat side = ltControl(), gap = LMSpace2, end = NSWidth(b)-gap;
    BOOL rtl = [self userInterfaceLayoutDirection] == NSUserInterfaceLayoutDirectionRightToLeft;
    LMPalette p = LMPaletteCurrent();
    for (LTTool *button in [NSArray arrayWithObjects:close,next,prev,nil]) {
        end -= side;
        [button setFrame:LMLogicalRect(b,NSMakeRect(end,gap,side,side),rtl)];
        [button configure:[button command] label:[button title] selected:NO palette:p];
        end -= gap;
    }
    CGFloat size = ltScale()*LMTypeLabelSize;
    CGFloat label = ceil(size*7.5);
    BOOL wrap = NSHeight(b) > ltBarHeight();
    [status setFont:LMFont(size,NO)];
    [status setTextColor:LMRawColor(p.mutedStrong)];
    [status setFrame:LMLogicalRect(b,NSMakeRect(wrap ? gap : end-label, wrap ? ltBarHeight() : gap+(side-size*1.5)/2,
        wrap ? NSWidth(b)-2*gap : label, ceil(size*1.5)),rtl)];
    [queryField setFont:LMFont(size,NO)];
    [queryField setTextColor:LMRawColor(p.ink)];
    [queryField setBackgroundColor:LMRawColor(p.canvas)];
    [queryField setFrame:LMLogicalRect(b,NSMakeRect(gap,gap,end-gap-(wrap ? 0 : label+gap),side),rtl)];
    [self setNeedsDisplay:YES];
}
- (void)updateStatus:(NSString *)message {
    if (![[status stringValue] isEqual:message]) {
        [status setStringValue:message];
        NSAccessibilityPostNotificationWithUserInfo(status,NSAccessibilityAnnouncementRequestedNotification,
            [NSDictionary dictionaryWithObject:message forKey:NSAccessibilityAnnouncementKey]);
    }
}
- (void)controlTextDidChange:(NSNotification *)note {
    [controller performFindWithText:[self queryText] backwards:NO];
}
- (void)submit:(id)sender {
    if (searchingTabs) [controller acceptTabResult];
    else [controller performFindWithText:[self queryText] backwards:([[NSApp currentEvent] modifierFlags] & NSShiftKeyMask) != 0];
}
- (BOOL)control:(NSControl *)control textView:(NSTextView *)textView doCommandBySelector:(SEL)cmd {
    if (sel_isEqual(cmd,@selector(cancelOperation:))) [controller hideFindBar:self];
    else if (sel_isEqual(cmd,@selector(insertNewline:))) [self submit:control];
    else if (sel_isEqual(cmd,@selector(moveUp:))) [controller findPrevious:self];
    else if (sel_isEqual(cmd,@selector(moveDown:))) [controller findNext:self];
    else return NO;
    return YES;
}
@end
