// SPDX-License-Identifier: GPL-2.0-or-later
// Keep each cover and its menu separate keyboard and accessibility targets.
@interface FolioActions : LMChoice
@end
@implementation FolioActions
- (NSString *)accessibilityLabel { return [self toolTip]; }
- (void)drawRect:(NSRect)rect {
    NSRect b=[self bounds];
    BOOL focus=[[self window] firstResponder]==self || [self accessibilityExpanded];
    if (focus) folioPlate(NSInsetRect(b,1,1),LMColorAccentSoft(),LMRadiusControl);
    [(focus ? LMColorAccentText() : LMColorInk()) setFill];
    for (int i=-1;i<=1;i++)
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(NSMidX(b)+i*6-1.5,NSMidY(b)-1.5,3,3)] fill];
}
@end

@interface FolioTile : SettingsOption {
@public
    FolioCover *cover;
    FolioActions *more;
    BOOL mirror, active;
    CGFloat caption;
}
@end
@implementation FolioTile
- (id)initWithFrame:(NSRect)frame {
    if ((self=[super initWithFrame:frame])) {
        cover=[[[FolioCover alloc] initWithFrame:NSZeroRect] autorelease];
        [self addSubview:cover];
    }
    return self;
}
- (void)mouseEntered:(NSEvent *)e { [super mouseEntered:e]; [cover setHovered:hovered]; }
- (void)mouseExited:(NSEvent *)e { [super mouseExited:e]; [cover setHovered:NO]; }
- (void)rightMouseDown:(NSEvent *)e { [more mouseDown:e]; }
- (NSString *)accessibilityLabel {
    return active ? [[self title] stringByAppendingString:@", in use"] : [self title];
}
- (void)drawRect:(NSRect)dirty {
    NSRect b=[self bounds], art=[cover frame];
    BOOL focus=[[self window] firstResponder]==self;
    if (focus || active || hovered) {
        NSBezierPath *ring=[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(art,-2,-2)
            xRadius:LMRadiusPlate+2 yRadius:LMRadiusPlate+2];
        [ring setLineWidth:focus || active ? LMStrokeFocus : 1];
        [(focus || active ? LMColorAccent() : LMColorInk()) setStroke]; [ring stroke];
    }
    CGFloat y=NSHeight(b)-caption/2;
    CGFloat start=LMSpace1;
    if (active) {
        NSRect badge=LMLogicalRect(b,NSMakeRect(start,y-LMSpace2,LMSpace4,LMSpace4),mirror);
        [LMColorAccent() setFill]; [[NSBezierPath bezierPathWithOvalInRect:badge] fill];
        NSBezierPath *tick=[NSBezierPath bezierPath];
        [tick moveToPoint:NSMakePoint(NSMidX(badge)-4,y)];
        [tick relativeLineToPoint:NSMakePoint(3,3)]; [tick relativeLineToPoint:NSMakePoint(5,-6)];
        [tick setLineWidth:LMStrokeFocus]; [[NSColor whiteColor] setStroke]; [tick stroke];
        start+=LMSpace4+LMSpace1;
    }
    NSFont *font=[self font];
    NSDictionary *attrs=[NSDictionary dictionaryWithObjectsAndKeys:font,NSFontAttributeName,
        active ? LMColorAccentText() : LMColorInk(),NSForegroundColorAttributeName,nil];
    NSString *name=LMFit([self title],MAX(1,NSWidth(b)-start-LMSizeControl-LMSpace1),attrs);
    NSRect label=LMLogicalRect(b,NSMakeRect(start,y-ceil([font defaultLineHeightForFont])/2,[font widthOfString:name],caption),mirror);
    [name drawAtPoint:label.origin withAttributes:attrs];
    if (focus) {
        [LMColorAccentText() setFill];
        NSRectFill(NSMakeRect(NSMinX(label),y+ceil([font defaultLineHeightForFont])/2,NSWidth(label),1));
    }
}
@end

@interface FolioGrid : NSView {
@public
    NSArray *tiles;
    int columns;
}
- (CGFloat)preferredHeightForWidth:(CGFloat)width scale:(CGFloat)s;
- (BOOL)move:(FolioTile *)tile key:(unichar)key;
@end
@implementation FolioGrid
- (BOOL)isFlipped { return YES; }
- (void)dealloc { [tiles release]; [super dealloc]; }
- (CGFloat)preferredHeightForWidth:(CGFloat)width scale:(CGFloat)s {
    CGFloat gap=LMSpace3;
    columns=MAX(1,MIN(3,floor((width+gap)/((LMLayoutNavigationMin-LMSpace6)*MAX(1,s)+gap))));
    CGFloat w=floor((width+gap)/columns)-gap;
    CGFloat art=MIN(LMSizeMessageRow*2,round(w*.61));
    NSFont *font=LMFont(LMTypeLabelSize*s,YES);
    CGFloat caption=MAX(LMSizeControl,ceil([font defaultLineHeightForFont])+LMSpace2);
    CGFloat h=art+caption+LMSpace2;
    int i=0;
    for (FolioTile *tile in tiles) {
        int col=i%columns;
        CGFloat x=(tile->mirror ? columns-1-col : col)*(w+gap), y=(i/columns)*(h+gap);
        tile->caption=caption;
        [tile setFont:font];
        [tile setFrame:NSMakeRect(x,y,w,h)];
        [tile->cover setFrame:NSMakeRect(LMSpace1,LMSpace1,w-LMSpace2,art)];
        [tile->more setFrame:NSMakeRect(x+(tile->mirror ? 0 : w-LMSizeControl),y+h-caption,LMSizeControl,caption)];
        i++;
    }
    return ceil(i/(double)columns)*(h+gap)-gap;
}
- (BOOL)move:(FolioTile *)tile key:(unichar)key {
    NSInteger n=[tiles count], i=[tiles indexOfObject:tile];
    if (i==NSNotFound) return NO;
    switch (key) {
        case NSRightArrowFunctionKey: i+=tile->mirror ? -1 : 1; break;
        case NSLeftArrowFunctionKey: i+=tile->mirror ? 1 : -1; break;
        case NSDownArrowFunctionKey: i+=columns; break;
        case NSUpArrowFunctionKey: i-=columns; break;
        case NSHomeFunctionKey: i=0; break;
        case NSEndFunctionKey: i=n-1; break;
        default: return NO;
    }
    if (i>=0 && i<n) {
        FolioTile *next=[tiles objectAtIndex:i];
        [[self window] makeFirstResponder:next];
        [next scrollRectToVisible:[next bounds]];
    }
    return YES;
}
@end
