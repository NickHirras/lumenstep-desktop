// SPDX-License-Identifier: GPL-2.0-or-later
// Included inside LNCanvas. The ruler constrains only fresh ink. The writing
// window maps contact to the same document points as the ordinary canvas.
- (CGFloat)nibAngle { return nibAngle; }
- (void)setNibAngle:(CGFloat)degrees {
    nibAngle = degrees>=0 && degrees<180 ? degrees : -1;
}
- (CGFloat)rulerAngle { return rulerAngle; }
- (void)setRulerAngle:(CGFloat)degrees {
    [self cancelGesture];
    rulerAngle = degrees>=0 && degrees<180 ? degrees : -1;
    if (writingZoom && rulerAngle>=0) [self toggleWritingZoom:nil];
}
- (BOOL)isWritingZoom { return writingZoom; }
- (NSRect)writingStrip {
    NSRect r = NSInsetRect([self bounds],LMSpace3,LMSpace2);
    NSView *host = [self superview];
    CGFloat inset = [host respondsToSelector:@selector(canvasBottomInset)] ? [host canvasBottomInset] : 0;
    CGFloat h = MIN(4*LMSizeTouchTarget,MAX(2*LMSizeTouchTarget,floor((NSHeight(r)-inset)/3)));
    return NSMakeRect(NSMinX(r),MAX(NSMinY(r),NSMaxY(r)-inset-h),NSWidth(r),h);
}
- (NSRect)writingArea {
    NSRect r = [self writingStrip];
    r.origin.y += LMSizeTouchTarget;
    r.size.height -= LMSizeTouchTarget;
    return NSInsetRect(r,LMSpace2,LMSpace1);
}
- (CGFloat)writingScale {
    CGFloat scale = MAX(3,3*zoom);
    if (LNNotebook(paper)) scale = MAX(scale,NSWidth([self writingArea])/NSWidth(LNPageContentRect(1)));
    return scale;
}
- (NSRect)writingSource {
    NSRect area = [self writingArea];
    CGFloat scale = [self writingScale];
    return NSMakeRect(writingAnchor.x,writingAnchor.y-NSHeight(area)/scale/2,
                      NSWidth(area)/scale,NSHeight(area)/scale);
}
- (void)arrangePenGuides {
    if (!writingZoom) return;
    NSRect strip = [self writingStrip];
    BOOL rtl = LMViewIsRTL(self);
    CGFloat h = LMSizeTouchTarget;
    NSRect rect = NSMakeRect(NSMaxX(strip)-h-LMSpace1,NSMinY(strip),h,h);
    [finishWritingButton setFrame:LMLogicalRect(strip,rect,rtl)];
    [nextLineButton setFrame:LMLogicalRect(strip,NSOffsetRect(rect,-h-LMSpace1,0),rtl)];
}
- (LMBarButton *)writingButton:(NSString *)name icon:(NSInteger)icon action:(SEL)action {
    LMBarButton *button = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [button configure:name label:@"" selected:NO palette:LMPaletteCurrent()];
    [button setIcon:icon]; [button setToolTip:name];
    [button setTarget:self]; [button setAction:action];
    [self addSubview:button];
    return button;
}
- (void)endWritingZoom {
    writingZoom = inStrip = NO;
    [nextLineButton removeFromSuperview]; nextLineButton = nil;
    [finishWritingButton removeFromSuperview]; finishWritingButton = nil;
    [self setNeedsDisplay:YES];
}
- (void)positionWritingAt:(NSPoint)point {
    writingAnchor = [self paperPoint:point];
    if (LNNotebook(paper)) {
        NSUInteger page = MIN([self pageCount],LNPageAtY(writingAnchor.y));
        NSRect sheet = LNPageContentRect(page), source = [self writingSource];
        CGFloat half = NSHeight(source)/2;
        writingAnchor.x = MAX(NSMinX(sheet),MIN(NSMaxX(sheet)-NSWidth(source),writingAnchor.x));
        writingAnchor.y = MAX(NSMinY(sheet)+half,MIN(NSMaxY(sheet)-half,writingAnchor.y));
    }
    writingMargin = writingAnchor.x;
}
- (void)toggleWritingZoom:(id)sender {
    [self finishEditing];
    [self cancelGesture];
    [[self window] makeFirstResponder:self];
    if (writingZoom) { [self endWritingZoom]; return; }
    if (readOnly || annotationsHidden || newDraft || [proposals count]) return;
    rulerAngle = -1;
    writingZoom = YES;
    [self positionWritingAt:NSMakePoint(NSWidth([self bounds])/6,NSMinY([self writingStrip])/2)];
    nextLineButton = [self writingButton:@"Next writing line" icon:LMIconDown action:@selector(advanceWritingLine:)];
    finishWritingButton = [self writingButton:@"Close writing zoom" icon:LMIconClose action:@selector(toggleWritingZoom:)];
    [self arrangePenGuides];
}
- (void)revealWritingSource {
    NSRect rect = [self viewRect:[self writingSource]];
    NSRect room = NSInsetRect([self bounds],LMSpace4,LMSpace4);
    room.size.height = MAX(0,NSMinY([self writingStrip])-2*LMSpace4);
    CGFloat dx = MIN(0,NSMinX(rect)-NSMinX(room))+MAX(0,NSMaxX(rect)-NSMaxX(room));
    CGFloat dy = MIN(0,NSMinY(rect)-NSMinY(room))+MAX(0,NSMaxY(rect)-NSMaxY(room));
    if (dx || dy) {
        origin = LNOffset(origin,dx,dy); fitting = NO;
        [self viewportChanged];
    } else [self setNeedsDisplay:YES];
}
- (void)advanceWritingLine:(id)sender {
    if (!writingZoom || gesture) return;
    writingAnchor.x = writingMargin;
    NSUInteger page = LNPageAtY(writingAnchor.y);
    writingAnchor.y += LMSpace6;
    if (LNNotebook(paper) && NSMaxY([self writingSource])>NSMaxY(LNPageContentRect(page)))
        writingAnchor.y = NSMinY(LNPageContentRect(page+1))+NSHeight([self writingSource])/2;
    [self revealWritingSource];
    [[self window] makeFirstResponder:self];
}
- (void)advanceWritingStrip {
    NSRect source = [self writingSource];
    CGFloat next = NSMinX(source)+NSWidth(source)*.6;
    if (LNNotebook(paper)) {
        CGFloat right = NSMaxX(LNPageContentRect(LNPageAtY(writingAnchor.y)));
        if (NSMaxX(source)>=right-.01) { [self advanceWritingLine:nil]; return; }
        next = MIN(next,right-NSWidth(source));
    }
    writingAnchor.x = next;
    [self revealWritingSource];
}
- (void)drawWritingZoom {
    NSRect strip = [self writingStrip], area = [self writingArea], source = [self writingSource];
    NSRect focus = [self viewRect:source];
    [LMColorAccentText() setStroke];
    [NSBezierPath strokeRect:focus];
    NSBezierPath *plate = [NSBezierPath bezierPathWithRoundedRect:strip xRadius:LMRadiusPlate yRadius:LMRadiusPlate];
    [LMColorWindowBg() setFill]; [plate fill];
    [LMColorBorder() setStroke]; [plate stroke];
    NSRect label = NSMakeRect(NSMinX(strip)+LMSpace3,NSMinY(strip)+(LMSizeTouchTarget-LMTypeLabelHeight)/2,
        NSWidth(strip)-2*LMSizeTouchTarget-2*LMSpace3,LMTypeLabelHeight);
    NSString *hint = NSWidth(label)>LMSizeWidgetMedium ? @"Writing zoom · Tap the page to move" : @"Writing zoom";
    LMDrawLabel(hint,LMLogicalRect(strip,label,LMViewIsRTL(self)),LMFont(LMTypeLabelSize,YES),LMColorInk());
    [NSGraphicsContext saveGraphicsState];
    NSRectClip(area);
    [LMRawColor(LMPaletteCurrent().canvas) setFill]; NSRectFill(area);
    [[LMColorAccent() colorWithAlphaComponent:.35] setStroke];
    CGFloat line = NSMidY(area)+LMTypeBodySize*[self writingScale]/3;
    [NSBezierPath strokeLineFromPoint:NSMakePoint(NSMinX(area),line) toPoint:NSMakePoint(NSMaxX(area),line)];
    NSAffineTransform *fit = [NSAffineTransform transform];
    [fit translateXBy:NSMinX(area) yBy:NSMinY(area)];
    [fit scaleBy:[self writingScale]];
    [fit translateXBy:-NSMinX(source) yBy:-NSMinY(source)];
    [fit concat];
    const NSRect *rects = [frames bytes];
    for (NSUInteger i=0; i<[objects count]; i++) {
        if (!NSIntersectsRect(rects[i],source)) continue;
        NSDictionary *item = [objects objectAtIndex:i];
        if (![erased containsObject:LNKey(item)]) [self drawObject:item proposed:NO];
    }
    if (draft) [self drawObject:draft proposed:NO];
    [NSGraphicsContext restoreGraphicsState];
}
- (void)drawPenGuides {
    if (readOnly || annotationsHidden || newDraft || [proposals count]) return;
    if (writingZoom) { [self drawWritingZoom]; return; }
    if (rulerAngle<0) return;
    NSPoint anchor = linedStroke ? [self viewRect:LNBox(start,start)].origin : LNCenter([self bounds]);
    [NSGraphicsContext saveGraphicsState];
    NSAffineTransform *turn = [NSAffineTransform transform];
    [turn translateXBy:anchor.x yBy:anchor.y]; [turn rotateByDegrees:rulerAngle]; [turn concat];
    CGFloat length = hypot(NSWidth([self bounds]),NSHeight([self bounds]));
    CGFloat edge = LMSpace1 + (linedStroke ? LNMaxWidth(draft)*zoom/2 : 0);
    NSRect band = NSMakeRect(-length,edge,2*length,LMSpace5);
    [[LMColorAccent() colorWithAlphaComponent:.12] setFill]; NSRectFill(band);
    NSBezierPath *ticks = [NSBezierPath bezierPath];
    [ticks moveToPoint:band.origin]; [ticks lineToPoint:NSMakePoint(length,edge)];
    CGFloat step = LMSpace2*zoom;
    while (step < LMSpace1) step*=2;
    NSInteger count = ceil(length/step);
    for (NSInteger i=-count;i<=count;i++) {
        [ticks moveToPoint:NSMakePoint(i*step,edge)];
        [ticks lineToPoint:NSMakePoint(i*step,edge+(i%5 ? LMSpace1 : LMSpace3))];
    }
    [LMColorAccentText() setStroke]; [ticks setLineWidth:LMStrokeRule]; [ticks stroke];
    [NSGraphicsContext restoreGraphicsState];
}
- (NSPoint)writingPoint:(NSPoint)p {
    if (inStrip) {
        NSRect area = [self writingArea];
        CGFloat scale = [self writingScale];
        return LNOffset(writingAnchor,(p.x-NSMinX(area))/scale,(p.y-NSMidY(area))/scale);
    }
    p = [self paperPoint:p];
    if (!linedStroke) return p;
    CGFloat theta = rulerAngle*M_PI/180., x = cos(theta), y = sin(theta);
    CGFloat distance = (p.x-start.x)*x + (p.y-start.y)*y;
    return LNOffset(start,x*distance,y*distance);
}
