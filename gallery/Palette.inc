// SPDX-License-Identifier: GPL-2.0-or-later
// Draw the resolved palette, including contrast adjustments for a custom
// accent. The comparison changes no system settings or application defaults.
@interface ColorSample : NSButton {
    unsigned value, background;
    BOOL foreground;
}
- (void)displayColor:(unsigned)hex on:(unsigned)base foreground:(BOOL)isText;
- (NSString *)hex;
@end
@implementation ColorSample
- (NSString *)hex { return [NSString stringWithFormat:@"#%06X",value]; }
- (void)displayColor:(unsigned)hex on:(unsigned)base foreground:(BOOL)isText {
    value=hex; background=base; foreground=isText;
    NSString *name=[NSString stringWithFormat:@"Copy %@ %@",[self title],[self hex]];
    [self setToolTip:name];
    [self setNeedsDisplay:YES];
}
- (NSString *)accessibilityLabel { return [self toolTip]; }
- (void)drawRect:(NSRect)dirty {
    NSRect bounds=[self bounds];
    if ([[self cell] isHighlighted]) fill(bounds,LMRadiusSelection,selected);
    NSRect chip=R(8,6,28,28);
    NSBezierPath *path=[NSBezierPath bezierPathWithRoundedRect:chip xRadius:LMRadiusControl yRadius:LMRadiusControl];
    [LMRawColor(value) setFill]; [path fill];
    [color(line) setStroke]; [path stroke];
    [[self title] drawAtPoint:P(48,11) withAttributes:attrs(LMTypeActionSize,YES,ink)];
    CGFloat end=NSWidth(bounds)-8;
    if (foreground && end>288) {
        NSString *ratio=[NSString stringWithFormat:@"%.2f:1",LMContrastRatio(value,background)];
        [ratio drawAtPoint:P(end-134,12) withAttributes:attrs(LMTypeCaptionSize,NO,muted)];
    }
    [[self hex] drawAtPoint:P(end-70,11) withAttributes:attrs(LMTypeLabelSize,NO,muted)];
    if ([[self window] firstResponder]==self) {
        [color(accent) setStroke];
        NSBezierPath *ring=[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(bounds,1,1)
            xRadius:LMRadiusSelection yRadius:LMRadiusSelection];
        [ring setLineWidth:LMStrokeFocus]; [ring stroke];
    }
}
@end

@interface PaletteGroup : Card {
    BOOL dark;
}
- (void)build:(BOOL)night owner:(id)owner;
- (void)refresh;
@end
@implementation PaletteGroup
- (void)build:(BOOL)night owner:(id)owner {
    dark=night;
    NSArray *roles=items(@"Window|Sidebar|Header|Canvas|Raised|Ink|Secondary|Accent text|Danger|Success|Warning|Accent fill");
    label(self,night?@"Dark":@"Light",19,16,320,LMTypeHeadingSize,YES,ink);
    for (NSUInteger i=0;i<[roles count];i++) {
        ColorSample *b=add(self,[ColorSample class],R(12,52+i*40,356,40));
        [b setTitle:[roles objectAtIndex:i]]; [b setBordered:NO];
        [b setTag:i]; [b setTarget:owner]; [b setAction:@selector(copyColor:)];
    }
    [self refresh];
}
- (void)refresh {
    LMAppearance appearance=LMAppearanceCurrent();
    appearance.dark=dark;
    LMPalette p=LMPaletteForAppearance(appearance);
    unsigned values[]={p.windowBg,p.sidebarBg,p.headerBg,p.canvas,p.controlBg,
        p.ink,p.muted,p.accentText,p.critical,p.success,p.warning,p.accentFill};
    for (NSView *v in [self subviews]) if ([v isKindOfClass:[ColorSample class]]) {
        NSInteger idx=[v tag];
        [(ColorSample *)v displayColor:values[idx] on:idx==11?p.onAccent:p.canvas foreground:idx>=5];
    }
}
@end
