// SPDX-License-Identifier: GPL-2.0-or-later

- (BOOL)lumenTouchTextEnabled {
    return [[controller document] kind] == LPDocumentKindPDF && [[controller document] pageCount] &&
        [controller activeTool] == LPToolSelect && !penNear && ![self navigationInteractionActive];
}

- (NSAffineTransform *)textTransformForPage:(NSUInteger)page map:(LPPageText *)map {
    LPDocument *doc = [controller document];
    NSSize src = map->sourceSize;
    LPPageState *state = [doc stateForPage:page];
    NSSize crop = state->hasCrop ? state->cropRect.size : src;
    NSPoint p = [doc displayPointFromSourcePoint:NSZeroPoint onPage:page sourceSize:src];
    NSPoint x = [doc displayPointFromSourcePoint:NSMakePoint(1, 0) onPage:page sourceSize:src];
    NSPoint y = [doc displayPointFromSourcePoint:NSMakePoint(0, 1) onPage:page sourceSize:src];
    NSRect paper = [self rectForPage:page];
    BOOL sideways = state->rotationDegrees % 180 != 0;
    CGFloat sx = NSWidth(paper) / MAX(1, sideways ? crop.height : crop.width);
    CGFloat sy = NSHeight(paper) / MAX(1, sideways ? crop.width : crop.height);
    NSAffineTransformStruct matrix = {(x.x-p.x)*sx, (x.y-p.y)*sy, (y.x-p.x)*sx, (y.y-p.y)*sy,
        NSMinX(paper)+p.x*sx, NSMinY(paper)+p.y*sy};
    NSAffineTransform *transform = [NSAffineTransform transform];
    [transform setTransformStruct:matrix];
    return transform;
}

static NSRect LPTransformTextRect(NSAffineTransform *transform, NSRect rect) {
    NSPoint a = [transform transformPoint:rect.origin];
    NSPoint b = [transform transformPoint:NSMakePoint(NSMaxX(rect), NSMaxY(rect))];
    return NSMakeRect(MIN(a.x,b.x), MIN(a.y,b.y), fabs(a.x-b.x), fabs(a.y-b.y));
}

- (NSRange)lumenTouchTextRange {
    if (!selectedPageText || ![self lumenTouchTextEnabled] || NSIsEmptyRect([self rectForPage:textPage]) ||
        [[controller document] pageTextForPage:textPage request:NO] != selectedPageText)
        return NSMakeRange(NSNotFound, 0);
    return textRange;
}

static BOOL LPTextWhitespace(NSString *text, NSUInteger i) {
    return [[NSCharacterSet whitespaceAndNewlineCharacterSet] characterIsMember:[text characterAtIndex:i]];
}

static NSUInteger LPTextHit(LPPageText *map, NSPoint point, NSRect page, BOOL exact) {
    const NSRect *rects = [map->bounds bytes];
    CGFloat best = INFINITY;
    NSUInteger hit = NSNotFound;
    for (NSUInteger i = 0; i < [map->text length]; i++) {
        NSRect r = NSIntersectionRect(rects[i], page);
        if (NSIsEmptyRect(r) || LPTextWhitespace(map->text, i)) continue;
        if (NSPointInRect(point, r)) return i;
        if (exact) continue;
        CGFloat dx = MAX(0, MAX(NSMinX(r)-point.x, point.x-NSMaxX(r)));
        CGFloat dy = MAX(0, MAX(NSMinY(r)-point.y, point.y-NSMaxY(r)));
        CGFloat distance = dx*dx + 4*dy*dy;
        if (distance < best) { hit = i; best = distance; }
    }
    return hit;
}

- (NSUInteger)textHitAt:(NSPoint)local map:(LPPageText *)map page:(NSUInteger)page
                   exact:(BOOL)exact trailing:(BOOL *)trailing {
    if (!map || NSIsEmptyRect([self rectForPage:page])) return NSNotFound;
    NSAffineTransform *inverse = [self textTransformForPage:page map:map];
    [inverse invert];
    NSPoint point = [inverse transformPoint:local];
    NSRect visible = LPTransformTextRect(inverse, [self rectForPage:page]);
    NSUInteger hit = LPTextHit(map, point, visible, exact);
    if (trailing && hit != NSNotFound) {
        const NSRect *rects = [map->bounds bytes];
        *trailing = point.x >= NSMidX(rects[hit]);
    }
    return hit;
}

- (BOOL)lumenTouchTextAt:(NSPoint)local {
    if (![self lumenTouchTextEnabled]) return NO;
    NSInteger page = [self pageIndexContainingCanvasPoint:local];
    if (page < 0) return NO;
    LPPageText *map = [[controller document] pageTextForPage:page request:YES];
    return [self textHitAt:local map:map page:page exact:YES trailing:NULL] != NSNotFound;
}

- (NSUInteger)lumenTouchTextIndex:(NSPoint)local {
    if (![self lumenTouchTextEnabled]) return NSNotFound;
    BOOL adjusting = [self lumenTouchTextRange].location != NSNotFound;
    NSInteger page = adjusting ? (NSInteger)textPage : [self pageIndexContainingCanvasPoint:local];
    if (page < 0) return NSNotFound;
    LPPageText *map = [[controller document] pageTextForPage:page request:NO];
    BOOL trailing = NO;
    NSUInteger hit = [self textHitAt:local map:map page:page exact:!adjusting trailing:&trailing];
    if (hit == NSNotFound) return hit;
    NSRange cluster = [map->text rangeOfComposedCharacterSequenceAtIndex:hit];
    return trailing ? NSMaxRange(cluster) : cluster.location;
}

- (void)lumenTouchTextSelect:(NSRange)range {
    NSUInteger oldPage = textPage;
    if (!selectedPageText || range.location == NSNotFound || !range.length ||
        range.location >= [selectedPageText->text length]) {
        [selectedPageText release];
        selectedPageText = nil;
        textRange = NSMakeRange(NSNotFound, 0);
    } else {
        NSString *text = selectedPageText->text;
        range.length = MIN(range.length, [text length] - range.location);
        textRange = [text rangeOfComposedCharacterSequencesForRange:range];
        selectedAnnotUID = 0;
    }
    [self setNeedsDisplayForPage:oldPage];
}

- (void)selectText:(NSRange)range map:(LPPageText *)map page:(NSUInteger)page {
    if (textPage != page) [self setNeedsDisplayForPage:textPage];
    [map retain];
    [selectedPageText release];
    selectedPageText = map;
    textPage = page;
    [[self window] makeFirstResponder:self];
    [self lumenTouchTextSelect:range];
}

static BOOL LPTextWordCharacter(NSString *text, NSRange range) {
    unichar c = [text characterAtIndex:range.location];
    return [[NSCharacterSet alphanumericCharacterSet] characterIsMember:c] || c == '_' ||
        (c >= 0xd800 && c <= 0xdbff);
}

static NSRange LPTextWordRange(NSString *text, NSUInteger index) {
    NSRange range = [text rangeOfComposedCharacterSequenceAtIndex:index];
    if (!LPTextWordCharacter(text, range)) return range;
    NSUInteger start = range.location, end = NSMaxRange(range);
    while (start > 0) {
        NSRange previous = [text rangeOfComposedCharacterSequenceAtIndex:start-1];
        if (!LPTextWordCharacter(text, previous)) break;
        start = previous.location;
    }
    while (end < [text length]) {
        NSRange next = [text rangeOfComposedCharacterSequenceAtIndex:end];
        if (!LPTextWordCharacter(text, next)) break;
        end = NSMaxRange(next);
    }
    return NSMakeRange(start, end-start);
}

static NSRange LPTextLine(NSString *text, NSUInteger index) {
    NSUInteger start, end;
    [text getLineStart:&start end:NULL contentsEnd:&end
               forRange:NSMakeRange(MIN(index, [text length]-1), 0)];
    return NSMakeRange(start, end-start);
}

- (void)selectAnnotationAt:(NSPoint)display onPage:(NSUInteger)page {
    LPDocument *doc = [controller document];
    NSPoint source = [doc sourcePointFromDisplayPoint:display onPage:page];
    selectedAnnotUID = 0;
    for (LPAnnotation *a in [[doc annotationsForPage:page] reverseObjectEnumerator]) {
        if (!a->fromSourcePDF && NSPointInRect(source, NSInsetRect([a boundingRect], -6, -6))) {
            selectedAnnotUID = a->uid;
            selectedAnnotPage = page;
            break;
        }
    }
    [self setNeedsDisplay:YES];
}

- (NSPoint)displayPointAtCanvasPoint:(NSPoint)local onPage:(NSUInteger)page {
    NSRect rect = [self rectForPage:page];
    CGFloat scale = [controller zoomScale];
    return NSMakePoint((local.x-rect.origin.x)/scale, (local.y-rect.origin.y)/scale);
}

- (void)activateLinkAtCanvasPoint:(NSPoint)local {
    NSInteger page = [self pageIndexContainingCanvasPoint:local];
    if (page < 0) return;
    NSPoint point = [self displayPointAtCanvasPoint:local onPage:page];
    NSUInteger target = [[controller document] internalLinkPageAtDisplayPoint:point onPage:page];
    if (target != NSNotFound) [controller jumpToPage:target];
}

- (void)lumenTouchTextTap:(NSPoint)local count:(NSInteger)count {
    if (![self lumenTouchTextEnabled]) return;
    NSInteger page = [self pageIndexContainingCanvasPoint:local];
    LPPageText *map = page < 0 ? nil : [[controller document] pageTextForPage:page request:NO];
    if (count == 1) {
        [self lumenTouchTextSelect:NSMakeRange(NSNotFound, 0)];
        [[self window] makeFirstResponder:self];
        if (page >= 0) {
            [self selectAnnotationAt:[self displayPointAtCanvasPoint:local onPage:page] onPage:page];
            if (!selectedAnnotUID) [self activateLinkAtCanvasPoint:local];
        } else [self clearSelectedAnnotation];
        return;
    }
    NSUInteger index = [self textHitAt:local map:map page:page exact:YES trailing:NULL];
    if (index == NSNotFound) return;
    NSRange range = count == 2 ? LPTextWordRange(map->text, index) : LPTextLine(map->text, index);
    [self selectText:range map:map page:page];
}

- (NSRect)lumenTouchTextCaret:(NSUInteger)index {
    NSRange range = [self lumenTouchTextRange];
    if (range.location == NSNotFound || index > [selectedPageText->text length]) return NSZeroRect;
    NSString *text = selectedPageText->text;
    const NSRect *rects = [selectedPageText->bounds bytes];
    BOOL trailing = index > range.location;
    NSUInteger glyph = MIN(trailing ? index-1 : index, [text length]-1);
    NSRange line = LPTextLine(text, glyph);
    // A trailing newline belongs to the end of the preceding drawn line.
    while (glyph > 0 && !line.length) line = LPTextLine(text, --glyph);
    if (!line.length) return NSZeroRect;
    glyph = MIN(glyph, NSMaxRange(line)-1);
    NSRect ink = NSZeroRect;
    for (NSUInteger i = line.location; i < NSMaxRange(line); i++) ink = NSUnionRect(ink, rects[i]);
    NSRect edge = NSIsEmptyRect(rects[glyph]) ? ink : rects[glyph];
    CGFloat x = trailing ? NSMaxX(edge) : NSMinX(edge);
    NSRect caret = LPTransformTextRect([self textTransformForPage:textPage map:selectedPageText], NSMakeRect(x, NSMinY(ink), 0, NSHeight(ink)));
    if (!caret.size.width) { caret.origin.x -= 0.5; caret.size.width = 1; }
    if (!caret.size.height) { caret.origin.y -= 0.5; caret.size.height = 1; }
    return NSIntersectionRect(caret, [self rectForPage:textPage]);
}

- (NSString *)lumenTouchTextSample:(NSUInteger)index caret:(NSUInteger *)offset {
    if ([self lumenTouchTextRange].location == NSNotFound) return nil;
    NSString *text = selectedPageText->text;
    if (index > [text length]) return nil;
    NSUInteger glyph = index > textRange.location ? index-1 : index;
    NSRange line = LPTextLine(text, glyph);
    index = MIN(index, NSMaxRange(line));
    NSUInteger start = MAX(line.location, index > 8 ? index-8 : 0);
    NSUInteger end = MIN(NSMaxRange(line), index+8);
    NSRange sample = [text rangeOfComposedCharacterSequencesForRange:NSMakeRange(start, end-start)];
    if (offset) *offset = index-sample.location;
    return [text substringWithRange:sample];
}

- (void)lumenTouchTextScroll:(NSInteger)direction {
    NSPoint origin = [self visibleRect].origin;
    [self scrollPoint:NSMakePoint(origin.x, origin.y + direction * [[self enclosingScrollView] verticalLineScroll])];
}

- (void)drawTextSelectionIn:(NSRect)dirty {
    NSAffineTransform *transform = [self textTransformForPage:textPage map:selectedPageText];
    NSRect clip = NSIntersectionRect(dirty, [self rectForPage:textPage]);
    const NSRect *rects = [selectedPageText->bounds bytes];
    // AppKit's flat rectangle fill can replace the existing pixels on the
    // Cairo backend. Composite a tint image over them so the glyphs stay legible.
    NSBitmapImageRep *pixel = [[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
        pixelsWide:1 pixelsHigh:1 bitsPerSample:8 samplesPerPixel:3 hasAlpha:NO isPlanar:NO
        colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0] autorelease];
    [pixel setColor:[[NSColor selectedTextBackgroundColor] colorWithAlphaComponent:1] atX:0 y:0];
    NSImage *tint = [[[NSImage alloc] initWithSize:NSMakeSize(1, 1)] autorelease];
    [tint addRepresentation:pixel];
    NSRect run = NSZeroRect;
    for (NSUInteger i = textRange.location; i < NSMaxRange(textRange); i++) {
        NSRect glyph = rects[i];
        if (NSIsEmptyRect(glyph)) continue;
        if (!NSIsEmptyRect(run) && NSMinY(run) == NSMinY(glyph) && NSHeight(run) == NSHeight(glyph) &&
            NSMinX(glyph) <= NSMaxX(run)+0.25 && NSMaxX(glyph)+0.25 >= NSMinX(run)) {
            run = NSUnionRect(run, glyph);
        } else {
            NSRect rect = NSIntersectionRect(clip, LPTransformTextRect(transform, run));
            if (!NSIsEmptyRect(rect))
                [tint drawInRect:rect fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:0.42];
            run = glyph;
        }
    }
    NSRect rect = NSIntersectionRect(clip, LPTransformTextRect(transform, run));
    if (!NSIsEmptyRect(rect))
        [tint drawInRect:rect fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:0.42];
}

- (BOOL)canHighlightSelectedText {
    return [self lumenTouchTextRange].length && ![controller isBusyForTabs] &&
        [[controller document] allowsPDFAnnotations];
}

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    if (sel_isEqual([item action], @selector(lumenTouchHighlight:)))
        return [self canHighlightSelectedText];
    return YES;
}

- (void)lumenTouchHighlight:(id)sender {
    if (![self canHighlightSelectedText]) return;
    NSRange range = textRange;
    LPDocument *doc = [controller document];

    LPPageState *state = [doc stateForPage:textPage];
    NSSize size = selectedPageText->sourceSize;
    NSRect visible = state->hasCrop ? state->cropRect : NSMakeRect(0, 0, size.width, size.height);
    NSString *text = selectedPageText->text;
    const NSRect *rects = [selectedPageText->bounds bytes];
    NSMutableArray *highlights = [NSMutableArray array];
    for (NSUInteger index = range.location; index < NSMaxRange(range);) {
        NSUInteger nextLine, contentsEnd;
        [text getLineStart:NULL end:&nextLine contentsEnd:&contentsEnd forRange:NSMakeRange(index, 0)];
        NSRect line = NSZeroRect;
        for (NSUInteger i = index; i < MIN(contentsEnd, NSMaxRange(range)); i++) {
            if (!LPTextWhitespace(text, i))
                line = NSUnionRect(line, NSIntersectionRect(visible, rects[i]));
        }
        index = nextLine;
        if (NSIsEmptyRect(line)) continue;
        LPAnnotation *highlight = [LPAnnotation annotationWithTool:LPToolHighlight page:textPage];
        highlight->rect = line;
        [highlights addObject:highlight];
    }
    if (![[doc addAnnotations:highlights onPage:textPage] count]) return;
    [self lumenTouchTextSelect:NSMakeRange(NSNotFound, 0)];
    [controller refreshDocumentViews];
}

- (void)copy:(id)sender {
    NSRange range = [self lumenTouchTextRange];
    if (!range.length) return;
    NSString *text = [selectedPageText->text substringWithRange:range];
    NSPasteboard *board = [NSPasteboard generalPasteboard];
    [board declareTypes:[NSArray arrayWithObject:NSStringPboardType] owner:nil];
    [board setString:text forType:NSStringPboardType];
}

- (void)selectAll:(id)sender {
    if (![self lumenTouchTextEnabled]) return;
    NSUInteger page = [self lumenTouchTextRange].length ? textPage : [controller currentPage];
    LPPageText *map = [[controller document] pageTextForPage:page request:YES];
    if (map) [self selectText:NSMakeRange(0, [map->text length]) map:map page:page];
}
