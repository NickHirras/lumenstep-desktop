// SPDX-License-Identifier: GPL-2.0-or-later
// Both desktops use the wallpaper row's asynchronous reader. Artwork, ink and
// material here belong to the draft, independent of the running desktop.
static unsigned folioRGB(NSDictionary *style, NSString *key, unsigned fallback) {
    NSString *hex=LMHexFromColor(LMColorFromHex(text(style,key)));
    return hex ? strtoul([[hex substringFromIndex:1] UTF8String],NULL,16) : fallback;
}
static NSString *folioContrast(NSDictionary *style, BOOL dark) {
    for (NSString *key in words(@"accent|surface|ink")) {
        NSString *hex=text(style,key);
        if ([hex length]!=7 || ![hex hasPrefix:@"#"] || !LMColorFromHex(hex)) return @"Use # and six hex digits.";
    }
    unsigned ink=folioRGB(style,@"ink",0), paper=folioRGB(style,@"surface",0);
    double ratio=LMContrastRatio(ink,paper);
    BOOL inverse=dark != (LMLuminance(ink)>LMLuminance(paper));
    NSString *hint=inverse ? (dark ? @"Use lighter text" : @"Use darker text") :
        ratio<4.5 ? @"Below 4.5:1" : @"Meets 4.5:1";
    return [NSString stringWithFormat:@"%@:1  ·  %@",LMFormatNumber(floor(ratio*100)/100,2),hint];
}
static void folioPlate(NSRect rect, NSColor *color, CGFloat radius) {
    [color setFill];
    [[NSBezierPath bezierPathWithRoundedRect:rect xRadius:radius yRadius:radius] fill];
}
static NSFont *folioFont(NSDictionary *style, NSString *key, CGFloat size, BOOL bold) {
    return [[NSFontManager sharedFontManager] fontWithFamily:text(style,key) traits:0
        weight:bold ? 6 : 5 size:size] ?: LMFont(size,bold);
}
@interface FolioSample : WallpaperHeroRow {
    NSDictionary *style;
    NSString *label;
    SettingsView *owner;
    BOOL selected, cropping, cover, developing;
    LMSpring split;
    NSTimeInterval nextFrame, developingSince;
}
- (void)show:(NSDictionary *)variant label:(NSString *)title scale:(CGFloat)s rtl:(BOOL)mirror;
- (void)editor:(SettingsView *)view selected:(BOOL)active crop:(BOOL)crop;
- (void)setDeveloping:(BOOL)flag;
- (void)makeCover;
- (void)setHovered:(BOOL)flag;
@end
@implementation FolioSample
- (void)dealloc { [style release]; [label release]; [super dealloc]; }
- (void)editor:(SettingsView *)view selected:(BOOL)active crop:(BOOL)crop {
    owner=view; selected=active; cropping=crop;
}
- (void)show:(NSDictionary *)variant label:(NSString *)title scale:(CGFloat)s rtl:(BOOL)mirror {
    [style autorelease]; style=[variant copy];
    [label autorelease]; label=[title copy];
    [self configure:field(style,@"preview") ?: text(style,@"wallpaper") button:nil scale:s rtl:mirror];
    if (cover) return;
    [self setToolTip:[NSString stringWithFormat:@"%@, %@, %@, %@%@",title,
        wallpaperDisplayTitle(text(style,@"wallpaper")),text(style,@"font"),text(style,@"accent"),
        cropping ? @". Click to set the focal point." : owner ? @". Click to edit." : @""]];
}
- (NSString *)accessibilityLabel { return [self toolTip]; }
- (NSString *)accessibilityRole { return NSAccessibilityImageRole; }
- (NSRect)imageRect {
    NSRect b=[self bounds];
    NSSize sz=[previewImage size];
    if (sz.width<=0 || sz.height<=0) return b;
    if (cropping) {
        CGFloat fit=MIN(NSWidth(b)/sz.width,NSHeight(b)/sz.height);
        return NSMakeRect((NSWidth(b)-sz.width*fit)/2,(NSHeight(b)-sz.height*fit)/2,sz.width*fit,sz.height*fit);
    }
    CGFloat k=MAX(NSWidth(b)/sz.width,NSHeight(b)/sz.height)*MAX(1,[field(style,@"zoom") doubleValue]);
    CGFloat w=sz.width*k, h=sz.height*k;
    return NSMakeRect(MAX(NSWidth(b)-w,MIN(0,NSMidX(b)-w*[field(style,@"x") doubleValue])),
        MAX(NSHeight(b)-h,MIN(0,NSMidY(b)-h*[field(style,@"y") doubleValue])),w,h);
}
- (void)mouseDown:(NSEvent *)event {
    if (!owner) return;
    NSPoint p=[self convertPoint:[event locationInWindow] fromView:nil];
    NSRect art=[self imageRect];
    if (cropping && !NSPointInRect(p,art)) return;
    [owner editFolioDark:[label isEqual:@"Dark"] focus:cropping ?
        NSMakePoint((p.x-NSMinX(art))/NSWidth(art),(p.y-NSMinY(art))/NSHeight(art)) : NSMakePoint(-1,-1)];
}
- (void)setDeveloping:(BOOL)flag {
    if (developing==flag) return;
    developing=flag;
    developingSince=flag ? LMMotionNow() : 0;
    [self setNeedsDisplay:YES];
}
- (void)makeCover { cover=YES; }
- (void)setHovered:(BOOL)flag {
    LMSpringTargetSpatial(&split,flag ? 1 : 0,LMMotionNow(),LMSpringSpatialDefault,.005,LMReducedMotion());
    [self setNeedsDisplay:YES];
}
// Both halves share a single window, menu bar and Dock. Keep their geometry
// fixed as the seam moves, even when the two sides use different fonts.
- (void)drawCover:(NSRect)b paper:(NSColor *)paper ink:(NSColor *)ink
           accent:(NSColor *)accent glass:(NSColor *)glass {
    CGFloat w=NSWidth(b), h=NSHeight(b), unit=MIN(h,w*.62);
    if (unit<=0) return;
    CGFloat bar=round(unit*.085);
    folioPlate(NSMakeRect(0,0,w,bar),glass,0);
    NSColor *mark=[ink colorWithAlphaComponent:.62];
    for (int i=0;i<3;i++)
        folioPlate(NSMakeRect(w*(.06+i*.085),bar*.36,w*.055,bar*.28),mark,bar*.14);
    for (int i=0;i<3;i++)
        folioPlate(NSMakeRect(w*(.84+i*.04),bar*.31,bar*.38,bar*.38),mark,bar*.19);

    CGFloat width=MIN(w*.64,unit*1.1), height=unit*.39;
    NSRect card=NSMakeRect(round((w-width)/2),round(h*.46-height/2),width,height);
    // NSShadow composites its bounding box outside diagonal clips on GNUstep.
    // Keep the little window's depth inside the same mask as its wallpaper.
    folioPlate(NSOffsetRect(card,0,unit*.025),[[NSColor blackColor] colorWithAlphaComponent:LMOpacityPressed],height*.14);
    folioPlate(card,paper,height*.14);
    NSFont *font=folioFont(style,@"heading",height*.5,YES);
    NSDictionary *attrs=[NSDictionary dictionaryWithObjectsAndKeys:font,NSFontAttributeName,ink,NSForegroundColorAttributeName,nil];
    NSSize type=[@"Aa" sizeWithAttributes:attrs];
    [@"Aa" drawAtPoint:NSMakePoint(round(NSMinX(card)+width*.25-type.width/2),round(NSMidY(card)-type.height/2)) withAttributes:attrs];
    CGFloat x=NSMidX(card)+width*.08, y=NSMinY(card);
    folioPlate(NSMakeRect(x,y+height*.25,width*.34,height*.075),mark,height*.035);
    folioPlate(NSMakeRect(x,y+height*.41,width*.24,height*.075),mark,height*.035);
    folioPlate(NSMakeRect(x,y+height*.6,width*.29,height*.16),accent,height*.08);

    CGFloat step=unit*.13, edge=step*.65;
    NSRect dock=NSMakeRect((w-step*6)/2,h-step*1.44,step*6,step);
    folioPlate(dock,glass,step*.32);
    for (int i=0;i<6;i++) {
        NSColor *tile=(i==1 || i==4) ? accent : [ink colorWithAlphaComponent:i%2 ? .38 : .62];
        folioPlate(NSMakeRect(NSMinX(dock)+(i+.5)*step-edge/2,NSMidY(dock)-edge/2,edge,edge),tile,edge*.25);
    }
}
- (void)drawDevelopingSwatches:(NSRect)b phase:(CGFloat)phase
                        paper:(NSColor *)paper ink:(NSColor *)ink accent:(NSColor *)accent {
    CGFloat swatch=MIN(LMSpace4,NSWidth(b)/10);
    CGFloat gap=LMSpace1;
    NSRect tray=LMLogicalRect(b,NSMakeRect(NSWidth(b)-3*swatch-5*gap,
        NSHeight(b)*.73,3*swatch+4*gap,swatch+2*gap),rtl);
    folioPlate(tray,paper,NSHeight(tray)/2);
    NSArray *colors=[NSArray arrayWithObjects:accent,paper,ink,nil];
    for (NSUInteger i=0;i<[colors count];i++) {
        NSColor *color=[colors objectAtIndex:i];
        CGFloat x=NSMinX(tray)+gap+(swatch+gap)*(rtl ? 2-i : i);
        CGFloat y=NSMinY(tray)+gap;
        folioPlate(NSMakeRect(x,y,swatch,swatch),[ink colorWithAlphaComponent:LMOpacityPressed],swatch/2);
        folioPlate(NSInsetRect(NSMakeRect(x,y,swatch,swatch),1,1),color,swatch/2-1);
        if (phase<0) continue;
        // Three staggered trails converge without moving the swatches.
        for (NSUInteger j=0;j<3;j++) {
            CGFloat t=fmod(phase+i*.12+j*.075,1);
            CGFloat fade=sin(M_PI*t);
            CGFloat drift=(1-t)*(2-t);
            CGFloat px=x+swatch/2+(rtl ? 1 : -1)*NSWidth(b)*.20*drift;
            CGFloat py=y+swatch/2+NSHeight(b)*.08*fade+(j-1.0)*swatch*drift;
            CGFloat radius=MAX(1,swatch*.18*fade);
            folioPlate(NSMakeRect(px-radius,py-radius,2*radius,2*radius),
                [color colorWithAlphaComponent:.85*fade],radius);
        }
    }
}
- (void)drawRect:(NSRect)dirty {
    NSRect b=[self bounds];
    LMAppearance mode=LMAppearanceDefault();
    mode.dark=[label isEqual:@"Dark"]; mode.tinted=number(style,@"tinted");
    mode.accent=folioRGB(style,@"accent",mode.accent);
    NSMutableDictionary *roles=[[style mutableCopy] autorelease];
    [roles setObject:[NSNumber numberWithUnsignedInt:folioRGB(style,@"surface",LMPaletteCurrent().controlBg)] forKey:@"paperRGB"];
    [roles setObject:[NSNumber numberWithUnsignedInt:folioRGB(style,@"ink",LMPaletteCurrent().ink)] forKey:@"inkRGB"];
    LMPalette palette=LMResolvePalette(mode,roles);
    NSColor *paper=LMRawColor(palette.windowBg);
    NSColor *ink=LMRawColor(palette.ink);
    NSColor *accent=LMColorFromHex(text(style,@"accent")) ?: LMColorAccent();
    NSString *treatment=text(style,@"treatment");
    CGFloat strength=field(style,@"translucency") ? [field(style,@"translucency") doubleValue] : .5;
    NSColor *glass=[paper colorWithAlphaComponent:[treatment isEqual:@"plain"] ? 1 : 1-.32*strength];
    [NSGraphicsContext saveGraphicsState];
    [[NSBezierPath bezierPathWithRoundedRect:b xRadius:LMRadiusPlate yRadius:LMRadiusPlate] addClip];
    NSPoint top=NSZeroPoint, bottom=NSZeroPoint;
    if (cover && mode.dark) {
        if (split.end && LMReducedMotion()) LMSpringTarget(&split,split.destination,LMMotionNow(),YES);
        if (LMSpringAdvance(&split,LMMotionNow())) LMRequestFrame(self,&nextFrame);
        CGFloat direction=rtl ? -1 : 1;
        CGFloat middle=NSMidX(b)+direction*split.value*.08*NSWidth(b);
        top=NSMakePoint(middle+direction*.125*NSHeight(b),0);
        bottom=NSMakePoint(middle-direction*.125*NSHeight(b),NSHeight(b));
        CGFloat edge=rtl ? NSMinX(b) : NSMaxX(b);
        NSBezierPath *half=[NSBezierPath bezierPath];
        [half moveToPoint:top]; [half lineToPoint:bottom];
        [half lineToPoint:NSMakePoint(edge,NSMaxY(b))];
        [half lineToPoint:NSMakePoint(edge,0)]; [half closePath];
        [half addClip];
    }
    [(cropping ? LMRawColor(palette.windowBg) : accent) setFill]; NSRectFill(b);
    NSRect dest=[self imageRect];
    [previewImage drawInRect:dest fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1 respectFlipped:YES hints:nil];

    if (cover) {
        [self drawCover:b paper:paper ink:ink accent:accent glass:glass];
        if (mode.dark) {
            [[[NSColor whiteColor] colorWithAlphaComponent:.65] setStroke];
            [NSBezierPath strokeLineFromPoint:top toPoint:bottom];
        }
        [NSGraphicsContext restoreGraphicsState];
        return;
    }

    CGFloat phase=-1;
    if (developing && !LMReducedMotion() && [self window] && ![self isHiddenOrHasHiddenAncestor]) {
        NSTimeInterval period=4*LMMotionWallpaperReveal.milliseconds/1000.0;
        phase=fmod((LMMotionNow()-developingSince)/period,1);
        CGFloat width=NSWidth(b);
        CGFloat direction=rtl ? -1 : 1;
        CGFloat center=NSMidX(b)+direction*(phase-.5)*width*1.7;
        NSColor *clear=[[NSColor whiteColor] colorWithAlphaComponent:0];
        NSColor *light=[[NSColor whiteColor] colorWithAlphaComponent:.24];
        NSGradient *sweep=[[[NSGradient alloc] initWithColors:
            [NSArray arrayWithObjects:clear,light,clear,nil]] autorelease];
        [sweep drawFromPoint:NSMakePoint(center-width*.16,NSMidY(b)-NSHeight(b)*.05)
                     toPoint:NSMakePoint(center+width*.16,NSMidY(b)+NSHeight(b)*.05) options:0];
        LMRequestFrame(self,&nextFrame);
    }
    // A miniature menu bar, document window and Dock. Keep the background
    // unobstructed while placing the picture's focal point.
    NSFont *font=folioFont(style,@"heading",LMTypeHeadingSize*textScale,YES);
    NSFont *body=folioFont(style,@"font",LMTypeCaptionSize*textScale,NO);
    CGFloat h=ceil([font defaultLineHeightForFont]), line=ceil([body defaultLineHeightForFont]);
    if (cropping) {
        CGFloat x=NSMinX(dest)+NSWidth(dest)*[field(style,@"x") doubleValue];
        CGFloat y=NSMinY(dest)+NSHeight(dest)*[field(style,@"y") doubleValue];
        // Keep the full image available for the next click, even at 300%.
        CGFloat zoom=MAX(1,[field(style,@"zoom") doubleValue]);
        CGFloat k=MIN(NSWidth(dest)/NSWidth(b),NSHeight(dest)/NSHeight(b))/zoom;
        CGFloat w=NSWidth(b)*k, h=NSHeight(b)*k;
        NSRect crop=NSMakeRect(MIN(NSMaxX(dest)-w,MAX(NSMinX(dest),x-w/2)),
            MIN(NSMaxY(dest)-h,MAX(NSMinY(dest),y-h/2)),w,h);
        NSBezierPath *mask=[NSBezierPath bezierPathWithRect:b];
        [mask appendBezierPathWithRect:crop]; [mask setWindingRule:NSEvenOddWindingRule];
        [[NSColor colorWithCalibratedWhite:0 alpha:LMOpacityScrimDark] setFill]; [mask fill];
        [[NSColor whiteColor] setStroke]; [NSBezierPath strokeRect:crop];
        CGFloat radius=LMSpace3;
        NSBezierPath *reticle=[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(x-radius,y-radius,2*radius,2*radius)];
        [[NSColor blackColor] setStroke]; [reticle setLineWidth:2*LMStrokeFocus]; [reticle stroke];
        [[NSColor whiteColor] setStroke]; [reticle setLineWidth:LMStrokeFocus]; [reticle stroke];
        folioPlate(NSMakeRect(x-LMSpace1,y-LMSpace1,2*LMSpace1,2*LMSpace1),[NSColor whiteColor],LMSpace1);
    } else {
        folioPlate(NSMakeRect(0,0,NSWidth(b),LMSpace4),glass,0);
        for (int i=0;i<3;i++) folioPlate(LMLogicalRect(b,NSMakeRect(LMSpace3+i*LMSpace6,LMSpace2-LMSpace1/2,
            LMSpace4,LMSpace1),rtl),[ink colorWithAlphaComponent:.6],LMSpace1/2);
        CGFloat dw=MIN(NSWidth(b)-2*LMSpace3,LMSpace6*5);
        NSRect dock=NSMakeRect(NSMidX(b)-dw/2,NSHeight(b)-LMSpace8,dw,LMSpace6);
        folioPlate(dock,glass,LMRadiusControl);
        for (int i=0; i<5; i++) {
            CGFloat a=MIN(LMSpace4,dw/5-LMSpace1);
            NSRect icon=NSMakeRect(NSMinX(dock)+(i+.5)*dw/5-a/2,NSMidY(dock)-a/2,a,a);
            folioPlate(icon,i==2 ? accent : [ink colorWithAlphaComponent:i%2 ? .35 : .65],LMSpace1);
        }
    }
    CGFloat width=MIN(NSWidth(b)-2*LMSpace3,MAX(NSWidth(b)*.64,ceil([font widthOfString:label])+2*LMSpace3));
    BOOL showBody=!cropping && width>LMSpace6*5;
    CGFloat height=h+LMSpace4+(showBody ? line+LMSpace2 : 0);
    // Leave the sunset or other point of interest visible beside the window.
    CGFloat focus=[field(style,@"x") doubleValue];
    CGFloat offset=focus>.65 ? .22 : focus<.35 ? .78 : .5;
    NSRect card=NSMakeRect(cropping ? LMSpace2 : (NSWidth(b)-width)*offset,
        cropping ? ([field(style,@"y") doubleValue]>.5 ? LMSpace2 : NSHeight(b)-height-LMSpace2) :
            NSMidY(b)-height/2-LMSpace2,
        cropping ? MIN(width,ceil([font widthOfString:label])+2*LMSpace3) : width,height);
    if (cropping) card=LMLogicalRect(b,card,rtl);
    if (developing && !cropping && NSWidth(b)>=3*LMSpace4+5*LMSpace1)
        [self drawDevelopingSwatches:b phase:phase paper:paper ink:ink accent:accent];
    [NSGraphicsContext saveGraphicsState];
    NSShadow *shadow=[[[NSShadow alloc] init] autorelease];
    [shadow setShadowOffset:NSMakeSize(0,-LMSpace1)]; [shadow setShadowBlurRadius:LMSpace3]; [shadow set];
    folioPlate(card,paper,LMRadiusControl);
    [NSGraphicsContext restoreGraphicsState];
    NSDictionary *a=[NSDictionary dictionaryWithObjectsAndKeys:font,NSFontAttributeName,ink,NSForegroundColorAttributeName,nil];
    [LMFit(label,NSWidth(card)-2*LMSpace2,a) drawAtPoint:NSMakePoint(NSMinX(card)+LMSpace2,NSMinY(card)+LMSpace2) withAttributes:a];
    if (showBody) {
        NSDictionary *attrs=[NSDictionary dictionaryWithObjectsAndKeys:body,NSFontAttributeName,ink,NSForegroundColorAttributeName,nil];
        [LMFit(text(style,@"font"),width-LMSpace6-2*LMSpace2,attrs)
            drawAtPoint:NSMakePoint(NSMinX(card)+LMSpace2,NSMaxY(card)-line-LMSpace2) withAttributes:attrs];
        folioPlate(NSMakeRect(NSMaxX(card)-LMSpace8,NSMaxY(card)-LMSpace2-line/2-LMSpace1,LMSpace6,LMSpace2),accent,LMSpace1);
    }
    [NSGraphicsContext restoreGraphicsState];
    if (selected) {
        NSBezierPath *ring=[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b,LMStrokeFocus,LMStrokeFocus)
            xRadius:LMRadiusPlate yRadius:LMRadiusPlate];
        [LMColorSurfaceBg() setStroke]; [ring setLineWidth:2*LMStrokeFocus]; [ring stroke];
        [LMColorAccent() setStroke]; [ring setLineWidth:LMStrokeFocus]; [ring stroke];
    }
}
@end

// Decorative subviews only. The parent button owns activation and speech.
@interface FolioCover : NSView {
    FolioSample *day, *night;
}
- (void)show:(NSDictionary *)pack scale:(CGFloat)s rtl:(BOOL)mirror;
- (void)setHovered:(BOOL)flag;
@end
@implementation FolioCover
- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)point { return nil; }
- (BOOL)isAccessibilityElement { return NO; }
- (id)initWithFrame:(NSRect)frame {
    if ((self=[super initWithFrame:frame])) {
        day=[[[FolioSample alloc] initWithFrame:[self bounds]] autorelease];
        night=[[[FolioSample alloc] initWithFrame:[self bounds]] autorelease];
        for (FolioSample *sample in [NSArray arrayWithObjects:day,night,nil]) {
            [sample makeCover];
            [sample setAutoresizingMask:NSViewWidthSizable|NSViewHeightSizable];
            [self addSubview:sample];
        }
    }
    return self;
}
- (void)show:(NSDictionary *)pack scale:(CGFloat)s rtl:(BOOL)mirror {
    [day show:field(pack,@"light") label:@"Light" scale:s rtl:mirror];
    [night show:field(pack,@"dark") label:@"Dark" scale:s rtl:mirror];
}
- (void)setHovered:(BOOL)flag { [night setHovered:flag]; }
@end

// Version tiles reuse the same artwork, hit target and focus behavior as
// Settings options. The check is the selection mark, independent of focus.
@interface FolioVersion : SettingsOption {
    FolioCover *miniature;
    BOOL versionSelected, mirrored;
}
- (void)show:(NSDictionary *)pack label:(NSString *)label selected:(BOOL)selected
       scale:(CGFloat)scale rtl:(BOOL)rtl;
@end

@implementation FolioVersion
- (id)initWithFrame:(NSRect)frame {
    if ((self=[super initWithFrame:frame])) {
        [self setFocusRingType:NSFocusRingTypeNone];
        miniature=[[[FolioCover alloc] initWithFrame:NSZeroRect] autorelease];
        [self addSubview:miniature];
    }
    return self;
}
- (void)layoutMiniature {
    NSRect b=NSInsetRect([self bounds],LMSpace2,LMSpace2);
    b.size.width=MAX(0,NSWidth(b));
    b.size.height=MAX(0,NSHeight(b)-ceil([[self font] defaultLineHeightForFont])-LMSpace2);
    [miniature setFrame:b];
}
- (void)resizeSubviewsWithOldSize:(NSSize)oldSize {
    [super resizeSubviewsWithOldSize:oldSize];
    [self layoutMiniature];
}
- (void)show:(NSDictionary *)pack label:(NSString *)title selected:(BOOL)selected
       scale:(CGFloat)scale rtl:(BOOL)mirror {
    versionSelected=selected;
    mirrored=mirror;
    [self setFont:LMFont(LMTypeCaptionSize*MAX(1,scale),YES)];
    [self setTitle:title ?: @""];
    [self setToolTip:title];
    [miniature show:pack scale:scale rtl:mirror];
    [self layoutMiniature];
    [self setNeedsDisplay:YES];
}
- (NSString *)accessibilityLabel {
    return versionSelected ? [[self title] stringByAppendingString:@", selected"] : [self title];
}
- (BOOL)becomeFirstResponder {
    BOOL accepted=[super becomeFirstResponder];
    [self setNeedsDisplay:YES];
    return accepted;
}
- (BOOL)resignFirstResponder {
    BOOL accepted=[super resignFirstResponder];
    [self setNeedsDisplay:YES];
    return accepted;
}
- (void)keyDown:(NSEvent *)event {
    NSString *keys=[event charactersIgnoringModifiers];
    unichar key=[keys length] ? [keys characterAtIndex:0] : 0;
    if ([self isEnabled] && (key==' ' || key==NSCarriageReturnCharacter || key==NSEnterCharacter)) {
        if (![event isARepeat]) [self performClick:self];
        return;
    }
    [super keyDown:event];
}
- (void)drawRect:(NSRect)dirty {
    NSRect b=[self bounds];
    NSRect art=[miniature frame];
    LMPalette palette=LMPaletteCurrent();
    unsigned base=versionSelected ? palette.accentSoft : palette.controlBg;
    CGFloat wash=pressed ? LMOpacityPressed : hovered ? LMOpacityHover : 0;
    folioPlate(NSInsetRect(b,1,1),LMRawColor(LMMixHex(base,palette.ink,wash)),LMRadiusPlate);
    if ([[self window] firstResponder]==self) {
        NSRect outline=NSInsetRect(b,LMStrokeFocus,LMStrokeFocus);
        NSBezierPath *ring=[NSBezierPath bezierPathWithRoundedRect:outline
            xRadius:LMRadiusPlate yRadius:LMRadiusPlate];
        [LMColorAccent() setStroke];
        [ring setLineWidth:LMStrokeFocus];
        [ring stroke];
    }

    NSFont *font=[self font];
    CGFloat line=ceil([font defaultLineHeightForFont]);
    CGFloat y=NSMaxY(art)+LMSpace2;
    CGFloat start=LMSpace2;
    NSColor *ink=versionSelected ? LMColorAccentText() : LMColorInk();
    if (versionSelected) {
        CGFloat side=MIN(line,[font pointSize]);
        NSRect mark=NSMakeRect(start,y+(line-side)/2,side,side);
        LMDrawIcon(LMIconCheck,LMLogicalRect(b,mark,mirrored),ink,NO);
        start+=side+LMSpace1;
    }
    NSDictionary *attrs=[NSDictionary dictionaryWithObjectsAndKeys:
        font,NSFontAttributeName,ink,NSForegroundColorAttributeName,nil];
    NSString *name=LMFit([self title],MAX(0,NSWidth(b)-start-LMSpace2),attrs);
    NSRect labelRect=NSMakeRect(start,y,ceil([name sizeWithAttributes:attrs].width),line);
    [name drawAtPoint:LMLogicalRect(b,labelRect,mirrored).origin withAttributes:attrs];
}
@end
