// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenDate.h"

@implementation LMDatePicker
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)lumenBlocksScrollMomentum { return YES; }
- (NSCalendarDate *)civilDay { return cursor; }
- (void)dealloc { [cursor release]; [first release]; [super dealloc]; }
- (void)moveTo:(NSCalendarDate *)day {
    if (!day || [day yearOfCommonEra]<1 || [day yearOfCommonEra]>9999) return;
    [day retain]; [cursor release]; cursor=day;
    NSCalendarDate *start=LMCivilDay([day yearOfCommonEra],[day monthOfYear],1);
    NSInteger skip=LMWeekColumn([start dayOfWeek]);
    [first release]; first=[[start addTimeInterval:-86400*skip] retain];
    [self setNeedsDisplay:YES];
    LMAccessibilityCollectionDidChange(self);
}
- (NSString *)accessibilityRole { return NSAccessibilitySheetRole; }
- (void)resizeSubviewsWithOldSize:(NSSize)old {
    slot=MAX(1,MIN(LMSizeRow,floor(MIN((NSWidth([self bounds])-2*LMSpace2)/7,(NSHeight([self bounds])-2*LMSpace2)/8))));
    CGFloat w=7*slot+2*LMSpace2, h=8*slot+2*LMSpace2;
    panel=NSMakeRect(floor((NSWidth([self bounds])-w)/2),floor((NSHeight([self bounds])-h)/2),w,h);
    [self setNeedsDisplay:YES];
}
- (void)openFrom:(NSView *)view day:(NSCalendarDate *)day target:(id)owner action:(SEL)selector {
    invoker=view; target=owner; action=selector;
    NSView *root=[[view window] contentView];
    [self setFrame:[root bounds]];
    [root addSubview:self];
    LMWindowRefreshOccludedTracking([view window]);
    [self setAutoresizingMask:NSViewWidthSizable|NSViewHeightSizable];
    [self resizeSubviewsWithOldSize:NSZeroSize];
    [[view window] makeFirstResponder:self];
    if (!day) day=[NSCalendarDate calendarDate];
    [self moveTo:LMCivilDay([day yearOfCommonEra],[day monthOfYear],[day dayOfMonth])];
}
- (void)finish:(BOOL)apply {
    [[self retain] autorelease];
    [[self window] makeFirstResponder:invoker];
    [self removeFromSuperview];
    if (apply) [NSApp sendAction:action to:target from:self];
}
- (NSRect)cell:(NSInteger)i {
    return NSMakeRect(NSMinX(panel)+LMSpace2+(i%7)*slot,
        NSMinY(panel)+LMSpace2+(i/7)*slot,slot,slot);
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p=LMPaletteCurrent();
    [[LMColorInk() colorWithAlphaComponent:p.dark?LMOpacityScrimDark:LMOpacityScrimLight] setFill];
    NSRectFillUsingOperation([self bounds], NSCompositeSourceOver);
    [LMColorSurfaceBg() setFill];
    [[NSBezierPath bezierPathWithRoundedRect:panel xRadius:LMRadiusOverlay yRadius:LMRadiusOverlay] fill];
    for (int i=0;i<56;i++) {
        NSRect r=[self cell:i];
        NSString *text=nil;
        BOOL chosen=NO, outside=NO;
        if (i==0) text=@"‹";
        else if (i==1) {
            r.size.width*=5;
            text=[cursor descriptionWithCalendarFormat:@"%B %Y"];
        } else if (i==6) text=@"›";
        else if (i>=7) {
            NSCalendarDate *day=[first addTimeInterval:86400*(i-(i<14?7:14))];
            outside=i>=14 && [cursor monthOfYear]!=[day monthOfYear];
            chosen=i>=14 && [cursor isEqual:day];
            text=i<14?[day descriptionWithCalendarFormat:@"%a"]:[NSString stringWithFormat:@"%ld",(long)[day dayOfMonth]];
        }
        if (!text) continue;
        if (chosen) {
            [LMRawColor(p.accentFill) setFill];
            [[NSBezierPath bezierPathWithOvalInRect:NSInsetRect(r,2,2)] fill];
        }
        NSDictionary *attrs=[NSDictionary dictionaryWithObjectsAndKeys:LMFont(i<7?LMTypeHeadingSize:LMTypeCaptionSize,i<7||chosen),
            NSFontAttributeName,chosen?LMColorOnAccent():outside?LMColorMuted():LMColorInk(),NSForegroundColorAttributeName,nil];
        NSSize size=[text sizeWithAttributes:attrs];
        [text drawAtPoint:NSMakePoint(floor(NSMidX(r)-size.width/2),floor(NSMidY(r)-size.height/2)) withAttributes:attrs];
    }
}
- (void)page:(int)delta {
    NSCalendarDate *start=[LMCivilDay([cursor yearOfCommonEra],[cursor monthOfYear],1)
        dateByAddingYears:0 months:delta days:0 hours:0 minutes:0 seconds:0];
    NSInteger d=[cursor dayOfMonth];
    while (d>28 && !LMCivilDay([start yearOfCommonEra],[start monthOfYear],d)) d--;
    [self moveTo:LMCivilDay([start yearOfCommonEra],[start monthOfYear],d)];
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint point=[self convertPoint:[event locationInWindow] fromView:nil];
    if (!NSPointInRect(point,panel)) { [self finish:NO]; return; }
    if (NSPointInRect(point,[self cell:0])) [self page:-1];
    else if (NSPointInRect(point,[self cell:6])) [self page:1];
    else for (int i=0;i<42;i++) if (NSPointInRect(point,[self cell:i+14])) {
        [self lumenAccessibilityActivateAtIndex:i]; return;
    }
}
- (void)rightMouseDown:(NSEvent *)event {
    NSPoint point=[self convertPoint:[event locationInWindow] fromView:nil];
    if (!NSPointInRect(point,panel)) [self finish:NO];
}
- (void)otherMouseDown:(NSEvent *)event {
    NSPoint point=[self convertPoint:[event locationInWindow] fromView:nil];
    if (!NSPointInRect(point,panel)) [self finish:NO];
}
- (void)scrollWheel:(NSEvent *)event { (void)event; }
- (void)mouseMoved:(NSEvent *)event { (void)event; }
- (void)keyDown:(NSEvent *)event {
    if (![[event charactersIgnoringModifiers] length]) return;
    int delta;
    switch ([[event charactersIgnoringModifiers] characterAtIndex:0]) {
        case 27: [self finish:NO]; return;
        case '\r': case ' ': [self finish:YES]; return;
        case NSPageUpFunctionKey: [self page:-1]; return;
        case NSPageDownFunctionKey: [self page:1]; return;
        case NSLeftArrowFunctionKey: delta=-1; break;
        case NSRightArrowFunctionKey: delta=1; break;
        case NSUpArrowFunctionKey: delta=-7; break;
        case NSDownArrowFunctionKey: delta=7; break;
        default: return;
    }
    [self moveTo:[cursor addTimeInterval:delta*86400]];
}
- (NSString *)accessibilityLabel { return @"Choose date"; }
- (BOOL)lumenAccessibilityIsGrid { return YES; }
- (BOOL)lumenAccessibilityAllowsMultipleSelection { return NO; }
- (NSArray *)lumenAccessibilityItemIDs {
    NSMutableArray *days=[NSMutableArray array];
    for (int i=0;i<42;i++) [days addObject:[[first addTimeInterval:i*86400] descriptionWithCalendarFormat:@"%Y-%m-%d"]];
    [days addObject:@"previous"]; [days addObject:@"next"];
    return days;
}
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    if (i==42 || i==43) return i==42?@"Previous month":@"Next month";
    return i<42?LMFormatDate([first addTimeInterval:i*86400],nil,LMDateWeekday|LMDateLong|LMDateYear):nil;
}
- (NSRect)lumenAccessibilityFrameAtIndex:(NSUInteger)i { return i<42?[self cell:i+14]:i==42?[self cell:0]:i==43?[self cell:6]:NSZeroRect; }
- (NSUInteger)lumenAccessibilityFocusIndex { return [cursor dayOfCommonEra]-[first dayOfCommonEra]; }
- (NSIndexSet *)lumenAccessibilitySelection { return [NSIndexSet indexSetWithIndex:[self lumenAccessibilityFocusIndex]]; }
- (BOOL)lumenAccessibilityFocusAtIndex:(NSUInteger)i {
    if (i>=42) return NO;
    NSCalendarDate *day=[first addTimeInterval:i*86400];
    if ([day yearOfCommonEra]<1 || [day yearOfCommonEra]>9999) return NO;
    [self moveTo:day];
    return YES;
}
- (BOOL)lumenAccessibilitySetSelection:(NSIndexSet *)indexes {
    return [indexes count]==1 && [self lumenAccessibilityFocusAtIndex:[indexes firstIndex]];
}
- (BOOL)lumenAccessibilityActivateAtIndex:(NSUInteger)i {
    if (i==42 || i==43) { [self page:i==42?-1:1]; return YES; }
    if (![self lumenAccessibilityFocusAtIndex:i]) return NO;
    [self finish:YES]; return YES;
}
@end
