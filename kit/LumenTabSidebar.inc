// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenTabSidebar.h"
#import "LumenBar.inc"
#import "LumenTransition.inc"

@interface LMTabList : NSView @end
@implementation LMTabList
- (BOOL)isFlipped { return YES; }
@end

@interface LMTabSidebar (Internal)
- (void)step:(NSInteger)delta;
- (void)focusChanged:(BOOL)flag;
@end

@interface LMTabItem : LMBarButton @end
@implementation LMTabItem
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
- (BOOL)isOpaque { return YES; }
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
    [parent addSubview:b];
    return b;
}
- (id)initWithOwner:(id<LMTabSidebarDelegate>)delegate {
    if ((self = [super initWithFrame:NSZeroRect])) {
        owner = delegate;
        motion = [[LMTransition alloc] initWithMotion:LMMotionPopover];
        [motion setLayoutDelegate:self];
        buttons = [NSMutableDictionary new]; closers = [NSMutableDictionary new];
        create = [self buttonIn:self action:@selector(create:)];
        pin = [self buttonIn:self action:@selector(togglePin:)];
        pane = [[[NSScrollView alloc] initWithFrame:NSZeroRect] autorelease];
        [pane setBorderType:NSNoBorder]; [pane setDrawsBackground:NO];
        [pane setHasVerticalScroller:YES]; [pane setAutohidesScrollers:YES];
        list = [[[LMTabList alloc] initWithFrame:NSZeroRect] autorelease];
        [pane setDocumentView:list]; [self addSubview:pane];
        mark = [[[LMBarMark alloc] initWithFrame:NSZeroRect] autorelease];
        [list addSubview:mark];
    }
    return self;
}
- (void)dealloc {
    [motion stop]; [motion setLayoutDelegate:nil]; [motion release];
    [keys release]; [titles release]; [buttons release]; [closers release];
    [super dealloc];
}
- (void)arrange {
    CGFloat w = NSWidth([self bounds]), h = NSHeight([self bounds]);
    if (!w || !h) return;
    CGFloat inset = LMSpace2, size = LMSizeTarget;
    BOOL wide = w >= LMLayoutNavigationMin;
    LMPalette p = LMPaletteCurrent();
    [create setFrame:NSMakeRect(inset,inset,w-2*inset,size)];
    [create configure:@"New Tab" label:wide ? @"+   New Tab" : @"+" selected:NO palette:p];
    [pin setFrame:NSMakeRect(inset,h-inset-size,w-2*inset,size)];
    NSString *action = pinned ? @"Collapse Tabs" : @"Pin Tabs Open";
    [pin configure:action label:wide ? action : (pinned != rtl ? @"«" : @"»") selected:pinned palette:p];
    [pane setFrame:NSMakeRect(0,LMSizeHeader,w,h-2*LMSizeHeader)];
    CGFloat height = [keys count]*LMSizeRow;
    [list setFrameSize:NSMakeSize(w,height)];
    CGFloat width = [pane contentSize].width;
    [list setFrameSize:NSMakeSize(width,height)];
    [mark setFrame:[list bounds]];
    for (NSUInteger i=0; i<[keys count]; ++i) {
        NSNumber *key = [keys objectAtIndex:i];
        NSString *title = [titles objectAtIndex:i];
        LMBarButton *b = [buttons objectForKey:key], *x = [closers objectForKey:key];
        CGFloat y = i*LMSizeRow, gap = MIN(inset,MAX(0,(width-size)/2));
        NSRect row = NSMakeRect(gap,y,width-2*gap,LMSizeRow);
        NSRect main = row;
        if (wide) {
            main.size.width -= size;
            if (rtl) main.origin.x += size;
        }
        [b setFrame:main];
        NSString *number = [NSString stringWithFormat:@"%lu",(unsigned long)i+1];
        NSString *name = [NSString stringWithFormat:@"%@, %@ of %lu",title,number,(unsigned long)[keys count]];
        BOOL active = selected == [key integerValue];
        [b configure:name label:wide ? title : number selected:active palette:p];
        [x setHidden:!wide];
        if (wide) {
            [x setFrame:NSMakeRect(rtl ? gap : NSMaxX(row)-size,y,size,LMSizeRow)];
            [x configure:[@"Close " stringByAppendingString:name] label:@"×" selected:NO palette:p];
        }
        if (active) [mark selectRect:main color:p.accentText animated:NO];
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
    selected = key;
    [self arrange];
    if (changed) [list scrollRectToVisible:[[buttons objectForKey:[NSNumber numberWithInteger:key]] frame]];
}
- (void)transition:(LMTransition *)sender layoutAtProgress:(CGFloat)progress {
    NSRect frame = area;
    frame.size.width = round(LMSizeHeader + (LMLayoutNavigationInitial-LMSizeHeader)*progress);
    if (rtl) frame.origin.x = NSMaxX(area)-NSWidth(frame);
    if (!NSEqualRects(frame,[self frame])) {
        if (tracking) [self removeTrackingRect:tracking];
        // Redraw exposed siblings as the overlay retreats, even for a static page.
        [[self superview] setNeedsDisplayInRect:[self frame]];
        [self setFrame:frame];
        tracking = [self addTrackingRect:[self bounds] owner:self userData:NULL assumeInside:inside];
    }
    [self arrange];
}
- (NSRect)layoutIn:(NSRect)bounds minimumPage:(CGFloat)minimum {
    area = bounds;
    rtl = [self userInterfaceLayoutDirection] == NSUserInterfaceLayoutDirectionRightToLeft;
    CGFloat reserved = pinned && NSWidth(area) >= minimum+LMLayoutNavigationInitial ?
        LMLayoutNavigationInitial : LMSizeHeader;
    [motion setExpanded:expanded animated:NO];
    if (!rtl) bounds.origin.x += reserved;
    bounds.size.width -= reserved;
    return bounds;
}
- (void)cancelDelay {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(reconcile) object:nil];
}
- (void)reconcile {
    [self cancelDelay];
    expanded = pinned || focused || inside;
    [motion setExpanded:expanded animated:YES];
}
- (void)trackPointer:(NSEvent *)event {
    if ([event window] != [self window]) return;
    NSPoint point = [self convertPoint:[event locationInWindow] fromView:nil];
    if (NSPointInRect(point,[self bounds])) [self mouseEntered:event];
    else [self mouseExited:event];
}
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
- (void)focusSelection {
    [[self window] makeFirstResponder:[buttons objectForKey:[NSNumber numberWithInteger:selected]]];
}
- (void)dismiss {
    [self cancelDelay];
    expanded = pinned;
    [motion setExpanded:expanded animated:YES];
}
- (void)togglePin:(id)sender {
    [self cancelDelay];
    pinned = !pinned; expanded = pinned;
    [owner tabSidebarLayoutChanged:self];
}
- (void)create:(id)sender { [owner newTab:self]; }
- (void)choose:(id)sender { [owner selectTabID:[sender tag]]; }
- (void)close:(id)sender { [owner closeTabID:[sender tag]]; }
- (void)step:(NSInteger)delta {
    NSInteger count = [keys count];
    if (!count) return;
    NSInteger pos = [keys indexOfObject:[NSNumber numberWithInteger:selected]];
    [owner selectTabID:[[keys objectAtIndex:(pos+delta+count)%count] integerValue]];
    [self focusSelection];
}
@end
