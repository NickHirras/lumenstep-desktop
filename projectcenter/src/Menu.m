// SPDX-License-Identifier: GPL-2.0-or-later
// Menus drawn inside their window. GNUstep opens a borderless window for each
// context menu and popup button, and its Wayland backend never shows them.
#import "Core.h"

static const CGFloat ItemHeight=26, RuleHeight=9, CardPad=5, CardEdge=8;

@interface LPCMenuView : NSView {
@public
    NSMenu *menu;
    NSRect card;
    NSInteger hot, current, skip;
    CGFloat offset, total;
}
- (BOOL)usable:(NSInteger)index;
@end

@implementation LPCMenuView
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }

- (NSRect)rectAt:(NSInteger)index {
    CGFloat y=NSMinY(card)+CardPad-offset;
    for (NSInteger i=skip; i<index; i++) y+=[[menu itemAtIndex:i] isSeparatorItem] ? RuleHeight : ItemHeight;
    return NSMakeRect(NSMinX(card)+CardPad,y,NSWidth(card)-2*CardPad,
        [[menu itemAtIndex:index] isSeparatorItem] ? RuleHeight : ItemHeight);
}

- (void)placeAt:(NSRect)anchor width:(CGFloat)least {
    NSRect all=NSInsetRect([self bounds],CardEdge,CardEdge);
    NSDictionary *style=[NSDictionary dictionaryWithObject:LMFont(12.5,NO) forKey:NSFontAttributeName];
    CGFloat width=least;
    total=2*CardPad;
    for (NSInteger i=skip; i<[menu numberOfItems]; i++) {
        NSMenuItem *item=(NSMenuItem *)[menu itemAtIndex:i];
        total+=[item isSeparatorItem] ? RuleHeight : ItemHeight;
        width=MAX(width,ceil([[item title] sizeWithAttributes:style].width)+2*CardPad+42);
    }
    width=MIN(width,NSWidth(all));
    CGFloat height=MIN(total,NSHeight(all)), x=NSMinX(anchor), y=NSMaxY(anchor)+3;
    if (y+height>NSMaxY(all)) y=NSMinY(anchor)-3-height>=NSMinY(all) ? NSMinY(anchor)-3-height : NSMaxY(all)-height;
    card=NSMakeRect(MAX(NSMinX(all),MIN(x,NSMaxX(all)-width)),MAX(NSMinY(all),y),width,height);
}

- (void)drawRect:(NSRect)rect {
    for (int i=6; i; i--) {
        [[NSColor colorWithCalibratedWhite:0 alpha:LMIsDark()?.05:.018] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSOffsetRect(NSInsetRect(card,-i,-i),0,2) xRadius:9+i yRadius:9+i] fill];
    }
    LMFill(NSInsetRect(card,-1,-1),0xd3dae4,10);
    LMFill(card,0xffffff,9);
    [NSGraphicsContext saveGraphicsState];
    NSRectClip(NSInsetRect(card,0,CardPad-1));
    for (NSInteger i=skip; i<[menu numberOfItems]; i++) {
        NSMenuItem *item=(NSMenuItem *)[menu itemAtIndex:i];
        NSRect r=[self rectAt:i];
        if ([item isSeparatorItem]) { LMFill(NSMakeRect(NSMinX(r)+8,NSMidY(r),NSWidth(r)-16,1),Border,0); continue; }
        if (i==hot) LMFill(r,Selected,6);
        int ink=![item isEnabled] ? Faint : i==hot ? SelectedText : Ink;
        if (i==current || [item state]==NSOnState) LPCDrawIcon(IconCheck,NSMinX(r)+7,NSMinY(r)+7,12,SelectedText);
        LMLabel([item title],NSMinX(r)+26,NSMinY(r)+4,NSWidth(r)-34,12.5,NO,ink);
    }
    [NSGraphicsContext restoreGraphicsState];
}

- (NSInteger)indexFor:(NSEvent *)event {
    NSPoint p=[self convertPoint:[event locationInWindow] fromView:nil];
    if (!NSPointInRect(p,card)) return -1;
    for (NSInteger i=skip; i<[menu numberOfItems]; i++)
        if (NSPointInRect(p,[self rectAt:i])) return [self usable:i] ? i : -1;
    return -1;
}
- (BOOL)usable:(NSInteger)index {
    NSMenuItem *item=(NSMenuItem *)[menu itemAtIndex:index];
    return ![item isSeparatorItem] && [item isEnabled] && ![item hasSubmenu];
}
- (void)scrollBy:(CGFloat)delta {
    offset=MAX(0,MIN(total-NSHeight(card),offset+delta));
    [self setNeedsDisplay:YES];
}
- (void)setHot:(NSInteger)index reveal:(BOOL)reveal {
    if (index==hot) return;
    hot=index;
    if (reveal && hot>=0) {
        NSRect r=[self rectAt:hot];
        if (NSMinY(r)<NSMinY(card)+CardPad) [self scrollBy:NSMinY(r)-NSMinY(card)-CardPad];
        if (NSMaxY(r)>NSMaxY(card)-CardPad) [self scrollBy:NSMaxY(r)-NSMaxY(card)+CardPad];
    }
    [self setNeedsDisplay:YES];
}
- (void)step:(NSInteger)way from:(NSInteger)index {
    NSInteger count=[menu numberOfItems];
    for (index+=way; index>=skip && index<count; index+=way)
        if ([self usable:index]) { [self setHot:index reveal:YES]; return; }
}
- (void)jumpTo:(NSString *)prefix {
    NSInteger count=[menu numberOfItems], start=hot<skip ? skip : hot+1;
    for (NSInteger n=0; n<count-skip; n++) {
        NSInteger i=skip+(start-skip+n)%(count-skip);
        NSString *title=[[[menu itemAtIndex:i] title] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if ([self usable:i] && [[title lowercaseString] hasPrefix:[prefix lowercaseString]]) { [self setHot:i reveal:YES]; return; }
    }
}
@end

// Shows the menu and waits. Returns the chosen index, or -1.
static NSInteger runMenu(NSMenu *menu, NSView *view, NSRect anchor, CGFloat width, NSInteger current, NSInteger skip) {
    static BOOL active;
    NSWindow *window=[view window];
    NSView *host=[window contentView];
    if (active || !host || [menu numberOfItems]<=skip) return -1;
    active=YES;
    [menu update];
    LPCMenuView *list=[[LPCMenuView alloc] initWithFrame:[host bounds]];
    list->menu=[menu retain];
    list->hot=-1;
    list->current=current;
    list->skip=skip;
    [host addSubview:list];
    [list placeAt:[list convertRect:anchor fromView:nil] width:width];
    if (current>=skip) [list setHot:current reveal:YES];
    [list setNeedsDisplay:YES];

    BOOL moved=[window acceptsMouseMovedEvents], key=[window isKeyWindow], sticky=NO, done=NO;
    NSDate *opened=[NSDate date];
    NSInteger chosen=-1;
    [window setAcceptsMouseMovedEvents:YES];
    while (!done) {
        NSAutoreleasePool *pool=[NSAutoreleasePool new];
        [window displayIfNeeded];
        [window flushWindow];
        NSEvent *event=[NSApp nextEventMatchingMask:NSAnyEventMask untilDate:[NSDate distantFuture]
            inMode:NSEventTrackingRunLoopMode dequeue:YES];
        NSInteger index;
        unichar c;
        switch ([event type]) {
            case NSMouseMoved: case NSLeftMouseDragged: case NSRightMouseDragged:
                [list setHot:[list indexFor:event] reveal:NO];
                break;
            case NSLeftMouseUp: case NSRightMouseUp:
                index=[list indexFor:event];
                // A quick first click only opens the menu. Press, drag and release also works.
                if (index>=0 && (sticky || -[opened timeIntervalSinceNow]>.25)) { chosen=index; done=YES; }
                sticky=YES;
                break;
            case NSLeftMouseDown: case NSRightMouseDown:
                if ([event window]!=window) { [NSApp postEvent:event atStart:YES]; done=YES; }
                else if (!NSPointInRect([list convertPoint:[event locationInWindow] fromView:nil],list->card)) done=YES;
                else [list setHot:[list indexFor:event] reveal:NO];
                break;
            case NSScrollWheel:
                [list scrollBy:-[event deltaY]*ItemHeight];
                break;
            case NSKeyDown:
                c=[[event characters] length] ? [[event characters] characterAtIndex:0] : 0;
                if (c==27) done=YES;
                else if (c==NSDownArrowFunctionKey) [list step:1 from:MAX(list->hot,skip-1)];
                else if (c==NSUpArrowFunctionKey) [list step:-1 from:list->hot<skip ? [menu numberOfItems] : list->hot];
                else if (c==NSHomeFunctionKey) [list step:1 from:skip-1];
                else if (c==NSEndFunctionKey) [list step:-1 from:[menu numberOfItems]];
                else if (c=='\r' || c==3 || c==' ') { chosen=list->hot; done=YES; }
                else if (c>' ' && c<0xf700) [list jumpTo:[event characters]];
                break;
            case NSOtherMouseDown:
                if (!NSPointInRect([list convertPoint:[event locationInWindow] fromView:nil], list->card)) done=YES;
                break;
            case NSOtherMouseUp: case NSOtherMouseDragged:
            case NSMouseEntered: case NSMouseExited:
            case NSKeyUp: case NSFlagsChanged: break;
            default:
                [NSApp sendEvent:event];
                if ((key && ![window isKeyWindow]) || ![window isVisible]) done=YES;
        }
        [pool release];
    }
    [window setAcceptsMouseMovedEvents:moved];
    [list removeFromSuperview];
    [host setNeedsDisplay:YES];
    [window displayIfNeeded];
    [list->menu autorelease];
    [list release];
    active=NO;
    return chosen;
}

static void contextMenu(id self, SEL cmd, NSMenu *menu, NSEvent *event, NSView *view) {
    NSPoint p=[event locationInWindow];
    NSInteger index=runMenu(menu,view,NSMakeRect(p.x,p.y,1,1),150,-1,0);
    if (index>=0) [menu performActionForItemAtIndex:index];
}

static void openPopUp(NSPopUpButtonCell *cell, NSRect frame, NSView *view) {
    if (![cell isEnabled]) return;
    BOOL pulls=[cell pullsDown];
    [[NSNotificationCenter defaultCenter] postNotificationName:NSPopUpButtonCellWillPopUpNotification object:cell];
    NSInteger index=runMenu([cell menu],view,[view convertRect:frame toView:nil],NSWidth(frame),
        pulls ? -1 : [cell indexOfSelectedItem],pulls ? 1 : 0);
    if (index<0) return;
    NSMenuItem *item=(NSMenuItem *)[[cell menu] itemAtIndex:index];
    [cell selectItem:item];
    [view setNeedsDisplay:YES];
    id control=[view isKindOfClass:[NSControl class]] ? view : nil;
    BOOL own=[item action] && [item target] && [item target]!=cell;
    if (own) [NSApp sendAction:[item action] to:[item target] from:item];
    else if ([control action]) [NSApp sendAction:[control action] to:[control target] from:control];
    // A settings popup often swaps in another page of controls.
    NSView *content=[[view window] contentView];
    LPCPolish(content);
    [content setNeedsDisplay:YES];
}
static void popUpPressed(NSPopUpButton *self, SEL cmd, NSEvent *event) {
    [[self window] makeFirstResponder:self];
    openPopUp([self cell],[self bounds],self);
}
static void popUpClicked(NSPopUpButtonCell *self, SEL cmd, NSRect frame, NSView *view) { openPopUp(self,frame,view); }

void LPCInstallMenus(void) {
    LPCHook(object_getClass([NSMenu class]),@selector(popUpContextMenu:withEvent:forView:),(IMP)contextMenu);
    LPCHook([NSPopUpButton class],@selector(mouseDown:),(IMP)popUpPressed);
    LPCHook([NSPopUpButtonCell class],@selector(performClickWithFrame:inView:),(IMP)popUpClicked);
}
