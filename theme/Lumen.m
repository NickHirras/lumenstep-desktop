// SPDX-License-Identifier: LGPL-2.1-or-later
#import <AppKit/AppKit.h>
#import <GNUstepGUI/GSTheme.h>

#define R NSMakeRect
static NSColor *rgb(unsigned n) {
    return [NSColor colorWithCalibratedRed:(n>>16)/255. green:((n>>8)&255)/255. blue:(n&255)/255. alpha:1];
}
enum { blue=0x4263eb, line=0xcbd2e0, track=0xe5eaf3, white=0xffffff };
static void pill(NSRect r, CGFloat radius, unsigned fill, unsigned edge) {
    if (NSIsEmptyRect(r)) return;
    radius=MIN(radius,MIN(NSWidth(r),NSHeight(r))/2);
    if (edge) {
        [rgb(edge) set];
        [[NSBezierPath bezierPathWithRoundedRect:r xRadius:radius yRadius:radius] fill];
        r=NSInsetRect(r,1,1);
        radius=MAX(0,radius-1);
    }
    [rgb(fill) set];
    [[NSBezierPath bezierPathWithRoundedRect:r xRadius:radius yRadius:radius] fill];
}
static NSImage *branchGlyph(BOOL selected) {
    NSImage *image = [[[NSImage alloc] initWithSize:NSMakeSize(10, 12)] autorelease];
    [image lockFocus];
    [rgb(selected ? white : 0x52627e) set];
    NSBezierPath *chevron = [NSBezierPath bezierPath];
    [chevron setLineWidth:1.6];
    [chevron moveToPoint:NSMakePoint(3, 9)];
    [chevron lineToPoint:NSMakePoint(7, 6)];
    [chevron lineToPoint:NSMakePoint(3, 3)];
    [chevron stroke];
    [image unlockFocus];
    return image;
}
@interface LumenTheme : GSTheme {
    NSColorList *palette;
}
@end

@implementation LumenTheme
- (void)activate {
    [super activate];
    if (getenv("LUMEN_DESKTOP")) {
        Class menus=[[NSBundle bundleWithPath:@"/opt/LumenMenus.bundle"] principalClass];
        [menus performSelector:@selector(start)];
    }
}
- (void)dealloc { [palette release]; [super dealloc]; }
- (NSColorList *)colors {
    if (!palette) {
        palette=[[NSColorList alloc] initWithName:@"System"];
        [palette setColor:rgb(0xf6f8fc) forKey:@"windowBackgroundColor"];
        [palette setColor:rgb(0xf6f8fc) forKey:@"controlColor"];
        [palette setColor:rgb(white) forKey:@"controlBackgroundColor"];
        [palette setColor:rgb(0x202b43) forKey:@"controlTextColor"];
        [palette setColor:rgb(0x202b43) forKey:@"textColor"];
        [palette setColor:rgb(0x919bad) forKey:@"disabledControlTextColor"];
        [palette setColor:rgb(0xd5e2ff) forKey:@"selectedTextBackgroundColor"];
        [palette setColor:rgb(blue) forKey:@"selectedControlColor"];
        [palette setColor:rgb(white) forKey:@"selectedControlTextColor"];
    }
    return palette;
}
- (void)drawButton:(NSRect)r in:(NSCell *)cell view:(NSView *)view style:(int)style state:(GSThemeControlState)s {
    BOOL down=s==GSThemeHighlightedState || s==GSThemeHighlightedFirstResponderState;
    BOOL primary=([cell isKindOfClass:[NSButtonCell class]] &&
         [[(NSButtonCell *)cell keyEquivalent] isEqual:@"\r"]);
    if (![cell isEnabled]) pill(r,8,0xf1f3f7,0xe7eaf1);
    else if (primary) pill(r,8,down?0x304cc6:blue,0);
    else if (down || s>=GSThemeSelectedFirstResponderState) pill(r,8,0xdfe7ff,0x98aff9);
    else pill(r,8,white,line);
}
- (void)drawFocusFrame:(NSRect)r view:(NSView *)view {
    [rgb(0x95adff) set];
    [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r,.5,.5) xRadius:6 yRadius:6] stroke];
}
- (NSRect)_overrideNSTextFieldCellMethod_titleRectForBounds:(NSRect)r {
    NSTextFieldCell *cell=(NSTextFieldCell *)self;
    typedef NSRect (*RectMethod)(id,SEL,NSRect);
    RectMethod base=(RectMethod)[NSCell instanceMethodForSelector:@selector(titleRectForBounds:)];
    NSRect text=base(cell,@selector(titleRectForBounds:),r);
    if ([cell isBezeled] && NSHeight(r)>=30 && NSHeight(r)<=40 && NSWidth(r)>72) {
        CGFloat inset=MAX(0,floor((NSHeight(text)-[[cell font] defaultLineHeightForFont]-2)/2));
        text=NSInsetRect(text,5,inset);
    }
    return text;
}
- (void)drawBorderType:(NSBorderType)t frame:(NSRect)r view:(NSView *)v {
    if (t==NSNoBorder) return;
    if ([v isKindOfClass:[NSTextField class]] || [v isKindOfClass:[NSDatePicker class]] || [v isKindOfClass:[NSScrollView class]]) {
        BOOL focus=[v isKindOfClass:[NSTextField class]] && [(NSTextField *)v currentEditor];
        pill(r,7,white,focus?blue:line);
    } else [super drawBorderType:t frame:r view:v];
}
- (void)drawSwitchInRect:(NSRect)r forState:(NSControlStateValue)s enabled:(BOOL)e {
    CGFloat h=MIN(24,MIN(NSHeight(r),NSWidth(r)*.6)), w=h*1.75;
    NSRect b=R(NSMidX(r)-w/2,NSMidY(r)-h/2,w,h);
    pill(b,h/2,e?(s?blue:0xbcc5d5):track,0);
    pill(R(NSMinX(b)+3+(s?w-h:0),NSMinY(b)+3,h-6,h-6),h,white,0);
}
- (void)drawSegmentedControlSegment:(NSCell *)cell withFrame:(NSRect)r inView:(NSView *)v
     style:(NSSegmentStyle)style state:(GSThemeControlState)s roundedLeft:(BOOL)l roundedRight:(BOOL)right {
    [NSGraphicsContext saveGraphicsState];
    NSRectClip(r);
    pill(R(NSMinX(r)-(l?0:9),NSMinY(r),NSWidth(r)+(l?0:9)+(right?0:9),NSHeight(r)),8,0xeef1f7,0);
    if (s==GSThemeSelectedState) pill(NSInsetRect(r,2,2),6,white,0xd7deea);
    [NSGraphicsContext restoreGraphicsState];
}
- (void)drawSliderBorderAndBackground:(NSBorderType)t frame:(NSRect)r inCell:(NSCell *)c isHorizontal:(BOOL)h {
    if ([(NSSliderCell *)c sliderType]!=NSLinearSlider)
        [super drawSliderBorderAndBackground:t frame:r inCell:c isHorizontal:h];
}
- (void)drawBarInside:(NSRect)r inCell:(NSCell *)c flipped:(BOOL)f {
    NSRect k=[(NSSliderCell *)c knobRectFlipped:f];
    BOOL vert=NSHeight(r)>NSWidth(r);
    NSRect b=vert?R(NSMidX(r)-3,NSMinY(r),6,NSHeight(r)):R(NSMinX(r),NSMidY(r)-3,NSWidth(r),6);
    pill(b,3,track,0);
    if (!vert) b.size.width=NSMidX(k)-NSMinX(r);
    else if (f) { b.size.height=NSMaxY(r)-NSMidY(k); b.origin.y=NSMidY(k); }
    else b.size.height=NSMidY(k)-NSMinY(r);
    pill(b,3,[c isEnabled]?blue:line,0);
}
- (void)drawKnobInCell:(NSCell *)c {
    NSRect k=[(NSSliderCell *)c knobRectFlipped:[[c controlView] isFlipped]];
    NSRect b=R(NSMidX(k)-9,NSMidY(k)-9,18,18);
    pill(b,9,[c isEnabled]?blue:line,0);
    pill(NSInsetRect(b,3,3),6,white,0);
}
- (void)drawProgressIndicator:(NSProgressIndicator *)p withBounds:(NSRect)b withClip:(NSRect)clip
                      atCount:(int)count forValue:(double)value {
    if ([p style]==NSProgressIndicatorSpinningStyle) {
        CGFloat unit=MIN(NSWidth(b),NSHeight(b))/8;
        for (int i=0;i<12;i++) {
            double rad=(i+count)*M_PI/6;
            CGFloat x=NSMidX(b)+3*unit*cos(rad),y=NSMidY(b)+3*unit*sin(rad);
            [[rgb(blue) colorWithAlphaComponent:(i+1)/12.] set];
            [[NSBezierPath bezierPathWithOvalInRect:R(x-unit*.57,y-unit*.57,unit*1.14,unit*1.14)] fill];
        }
        return;
    }
    pill(b,8,track,0);
    if ([p isIndeterminate]) {
        b.origin.x+=NSWidth(b)*.33*(1-cos(count*M_PI/12));
        b.size.width*=.34;
    } else b.size.width*=value;
    pill(b,8,blue,0);
}
- (void)drawStepperCell:(NSCell *)c withFrame:(NSRect)r inView:(NSView *)v highlightUp:(BOOL)up highlightDown:(BOOL)down {
    pill(r,6,white,line);
    CGFloat x=NSMidX(r);
    for (int i=-1;i<=1;i+=2) {
        CGFloat y=NSMidY(r)+i*NSHeight(r)/4;
        [rgb((i<0?up:down)?blue:0x45526a) set];
        NSBezierPath *p=[NSBezierPath bezierPath];
        [p setLineWidth:1.7];
        [p moveToPoint:NSMakePoint(x-3,y-i)];
        [p lineToPoint:NSMakePoint(x,y+2*i)];
        [p lineToPoint:NSMakePoint(x+3,y-i)];
        [p stroke];
    }
}
- (NSColor *)colorNamed:(NSString *)name state:(GSThemeControlState)state {
    if ([name isEqual:@"highlightedTableRowBackgroundColor"]) return rgb(0xdce7ff);
    return [super colorNamed:name state:state];
}
- (NSColor *)tableHeaderTextColorForState:(GSThemeControlState)state { return rgb(0x3e4d68); }
- (NSColor *)browserHeaderTextColor { return rgb(0x3e4d68); }
- (NSRect)browserHeaderDrawingRectForCell:(NSTableHeaderCell *)cell withFrame:(NSRect)frame {
    return NSInsetRect(frame, 6, 0);
}
- (void)drawBrowserHeaderCell:(NSTableHeaderCell *)cell withFrame:(NSRect)frame inView:(NSView *)view {
    pill(frame, 5, 0xeef2fa, 0);
}
- (BOOL)browserUseBezels { return NO; }
- (NSImage *)branchImage { return branchGlyph(NO); }
- (NSImage *)highlightedBranchImage { return branchGlyph(YES); }
- (NSRect)drawColorWellBorder:(NSColorWell *)w withBounds:(NSRect)b withClip:(NSRect)c {
    if (![w isBordered]) return b;
    pill(b,8,white,[w isActive]?blue:line);
    return NSInsetRect(b,5,5);
}
- (void)drawScrollViewRect:(NSRect)clip inView:(NSView *)view {
    NSScrollView *sc=(NSScrollView *)view;
    if ([sc borderType]!=NSNoBorder) pill([sc bounds],5,white,line);
    else if ([sc drawsBackground]) { [[sc backgroundColor] set]; NSRectFill(clip); }
}
- (float)defaultScrollerWidth { return 14; }
- (void)drawScrollerRect:(NSRect)r inView:(NSView *)v hitPart:(NSScrollerPart)part isHorizontal:(BOOL)h {
    NSScroller *s=(NSScroller *)v;
    pill([s bounds],0,0xf4f6fa,0);
    if (![s isEnabled]) return;
    NSRect k=[s rectForPart:NSScrollerKnob];
    pill(NSInsetRect(k,h?1:3,h?3:1),5,part==NSScrollerKnob?0x8294b6:0xb7c1d3,0);
    for (int i=0;i<2;i++) {
        NSRect a=[s rectForPart:i?NSScrollerIncrementLine:NSScrollerDecrementLine];
        if (NSIsEmptyRect(a)) continue;
        CGFloat x=NSMidX(a),y=NSMidY(a),d=i?1:-1;
        [rgb(0x8290a9) set];
        NSBezierPath *p=[NSBezierPath bezierPath];
        [p setLineWidth:1.5];
        [p moveToPoint:NSMakePoint(x-(h?d:3),y-(h?3:d))];
        [p lineToPoint:NSMakePoint(x+(h?2*d:0),y+(h?0:2*d))];
        [p lineToPoint:NSMakePoint(x+(h?-d:3),y+(h?3:-d))];
        [p stroke];
    }
}
- (CGFloat)tabHeightForType:(NSTabViewType)t {
    return t==NSTopTabsBezelBorder?32:[super tabHeightForType:t];
}
- (void)drawTabViewRect:(NSRect)r inView:(NSView *)v withItems:(NSArray *)items selectedItem:(NSTabViewItem *)selected {
    CGFloat needed=0;
    for (NSTabViewItem *item in items) needed+=[item sizeOfLabel:NO].width+24;
    if ([(NSTabView *)v tabViewType]!=NSTopTabsBezelBorder || needed>NSWidth([v bounds])) {
        [super drawTabViewRect:r inView:v withItems:items selectedItem:selected]; return;
    }
    pill([v bounds],8,white,line);
    CGFloat x=0;
    for (NSTabViewItem *item in items) {
        CGFloat width=[item sizeOfLabel:NO].width+24;
        if (item==selected) pill(R(x+2,2,width-4,28),6,0xe3ebff,0);
        [item drawLabel:NO inRect:R(x+12,0,width-12,32)];
        x+=width;
    }
}
// GSTheme 0.32 has no level-indicator drawing hook. Its documented
// method override mechanism restores the stock renderer on deactivation.
- (void)_overrideNSLevelIndicatorCellMethod_drawInteriorWithFrame:(NSRect)r inView:(NSView *)v {
    NSLevelIndicatorCell *c=(NSLevelIndicatorCell *)self;
    double span=[c maxValue]-[c minValue];
    NSLevelIndicatorStyle style=[c style];
    if (span<=0 || span>100 || NSHeight(r)>NSWidth(r) || [c numberOfTickMarks] ||
        style==NSRelevancyLevelIndicatorStyle || [c image]) {
        SEL sel=@selector(drawInteriorWithFrame:inView:);
        IMP original=[[GSTheme theme] overriddenMethod:sel for:c];
        if (original) ((void(*)(id,SEL,NSRect,id))original)(c,sel,r,v);
        return;
    }
    double val=[c doubleValue], ratio=MAX(0,MIN(1,(val-[c minValue])/span));
    unsigned tint=blue;
    if ([c warningValue]>[c minValue] && val>=[c warningValue]) tint=0xe29429;
    if ([c criticalValue]>[c minValue] && val>=[c criticalValue]) tint=0xe35062;
    if (style==NSContinuousCapacityLevelIndicatorStyle) {
        r=NSInsetRect(r,0,MAX(0,(NSHeight(r)-10)/2));
        pill(r,5,track,0); r.size.width*=ratio; pill(r,5,tint,0); return;
    }
    NSInteger count=MAX(1,round(span));
    CGFloat width=NSWidth(r)/count;
    for (int i=0;i<count;i++) {
        BOOL on=i<round(ratio*count);
        if (style==NSRatingLevelIndicatorStyle) {
            double radius=MIN(NSHeight(r)/2,width*.45);
            NSBezierPath *star=[NSBezierPath bezierPath];
            for(int j=0;j<10;j++) {
                double a=j*M_PI/5, d=j%2?radius*.48:radius;
                NSPoint point=NSMakePoint(NSMinX(r)+MIN(width,30)*(i+.5)+d*sin(a),NSMidY(r)+([v isFlipped]?-1:1)*d*cos(a));
                if(j) [star lineToPoint:point]; else [star moveToPoint:point];
            }
            [rgb(on?0xf0a42c:track) set]; [star fill];
        } else pill(R(NSMinX(r)+i*width,NSMinY(r),width-MIN(4,width*.15),NSHeight(r)),4,on?tint:track,0);
    }
}
- (void)_overrideNSScrollerMethod_drawKnobSlotInRect:(NSRect)rect highlight:(BOOL)flag {
    pill(rect,0,flag?track:0xf4f6fa,0);
}
// GNUstep normally reinstalls a menu row whenever the active app changes.
// A unified header lets the user toggle that row explicitly with setMenu:.
- (void)updateMenu:(NSMenu *)menu forWindow:(NSWindow *)window {
    if (menu && NSClassFromString(@"LumenMenus")) return;
    [super updateMenu:menu forWindow:window];
}

- (NSColor *)menuBackgroundColor { return rgb(white); }
- (NSColor *)menuItemBackgroundColor { return rgb(white); }
- (NSColor *)menuBorderColor { return rgb(line); }
- (NSColor *)menuSeparatorColor { return rgb(track); }
- (NSColor *)toolbarBackgroundColor { return rgb(0xf6f8fc); }
- (NSColor *)toolbarBorderColor { return rgb(track); }
- (void)drawTableHeaderCell:(NSTableHeaderCell *)c withFrame:(NSRect)r inView:(NSView *)v state:(GSThemeControlState)s {
    pill(r,0,0xeef2fa,0);
    // NSTableHeaderCell draws its own label after this background hook.
}
@end
