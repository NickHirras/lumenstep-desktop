// SPDX-License-Identifier: GPL-2.0-or-later
#import "LEEditor.h"
#import "../kit/LumenScroll.h"
#import "../kit/LumenBar.inc"
#import "../kit/LumenClipboard.h"
NSArray *LEZooms(void) {
    return [@"50 67 75 80 90 100 110 125 150 175 200 250 300 400" componentsSeparatedByString:@" "];
}
NSInteger LEStep(NSInteger zoom, NSInteger direction) {
    return MIN(400,MAX(50,lround(LMZoomBySteps(zoom,direction))));
}
static void Fill(NSRect r, unsigned color, CGFloat radius) {
    [LMRawColor(color) setFill];
    if (radius)
        [[NSBezierPath bezierPathWithRoundedRect:r xRadius:radius yRadius:radius] fill];
    else
        NSRectFill(r);
}
static void FontLabel(NSString *s, NSRect r, NSFont *font, unsigned color, int align) {
    NSDictionary *attrs =
        [NSDictionary dictionaryWithObjectsAndKeys:font, NSFontAttributeName, LMRawColor(color),
                                                   NSForegroundColorAttributeName, nil];
    s = LMFit(s, r.size.width, attrs);
    NSSize z = [s sizeWithAttributes:attrs];
    [s drawAtPoint:NSMakePoint(floor(r.origin.x + align * (r.size.width - z.width) / 2),
                               floor(NSMidY(r) - z.height / 2))
        withAttributes:attrs];
}
static void Label(NSString *s, NSRect r, CGFloat size, BOOL bold, unsigned color, int align) {
    FontLabel(s, r, LMFont(size, bold), color, align);
}
@interface LETabButton : LMBarButton {
    NSPoint start;
    LETab *pressed;
    BOOL detaching;
}
@end
@implementation LETabButton
- (NSRect)lumenContextMenuAnchor { return [self bounds]; }
- (NSMenu *)lumenContextMenuForEvent:(NSEvent *)event {
    LEEditor *editor = ((LEPanel *)[self superview])->owner;
    if ([LMReview activeIn:editor->window] || editor->comparison) return nil;
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Tab"] autorelease];
    for (NSString *name in List(@"Open Beside",@"Move Tab to New Window",@"Version History",@"Close Tab")) {
        id item = [menu addItemWithTitle:name action:@selector(tabAction:) keyEquivalent:@""];
        [item setTarget:self];
        [item setRepresentedObject:[editor->tabs objectAtIndex:[self tag]]];
    }
    return menu;
}
- (void)tabAction:(id)sender {
    LEEditor *editor = ((LEPanel *)[self superview])->owner;
    LETab *item = [sender representedObject];
    if (![editor->tabs containsObject:item] || [LMReview activeIn:editor->window] || editor->comparison) return;
    if ([[sender title] isEqual:@"Close Tab"]) [editor requestClose:List(item)];
    else if ([[sender title] isEqual:@"Version History"]) { [editor activate:item]; [editor showHistory]; }
    else [editor openWindowFor:item beside:[[sender title] isEqual:@"Open Beside"]];
}
- (void)mouseDown:(NSEvent *)event {
    LEPanel *panel = (LEPanel *)[self superview];
    start = [event locationInWindow];
    [pressed release];
    pressed = [[panel->owner->tabs objectAtIndex:[self tag]] retain];
    [self highlight:YES];
}
- (void)drawRect:(NSRect)region {
    if (!detaching) { [super drawRect:region]; return; }
    LMPalette p = LMPaletteCurrent();
    Fill(NSInsetRect([self bounds],2,2),p.accentSoft,LMRadiusControl);
    Label(@"New Window",NSInsetRect([self bounds],LMSpace2,0),LMTypeActionSize,YES,p.accentText,1);
}
- (BOOL)cancelDrag {
    if (!pressed) return NO;
    [pressed release];
    pressed = nil;
    detaching = NO;
    [self highlight:NO];
    [self setNeedsDisplay:YES];
    return YES;
}
- (void)mouseDragged:(NSEvent *)event {
    if (!pressed) return;
    BOOL outside = fabs([event locationInWindow].y-start.y) > LMSizeHeader;
    if (outside == detaching) return;
    detaching = outside;
    [self setNeedsDisplay:YES];
}
- (void)mouseUp:(NSEvent *)event {
    BOOL detach = detaching;
    detaching = NO;
    [self highlight:NO];
    [self setNeedsDisplay:YES];
    LEPanel *panel = (LEPanel *)[self superview];
    NSPoint end = [event locationInWindow];
    LETab *item = [pressed autorelease];
    pressed = nil;
    if (!item || ![panel->owner->tabs containsObject:item] || [LMReview activeIn:[self window]]) return;
    NSPoint point = [panel convertPoint:end fromView:nil];
    if (!NSPointInRect(point,[panel bounds])) {
        if (detach && fabs(end.y-start.y) > LMSizeHeader && [panel->owner->tabs count] > 1)
            [panel->owner openWindowFor:item beside:NO];
        return;
    }
    if (fabs(end.x-start.x) < LMSpace2) {
        [panel->owner activate:item];
        return;
    }
    for (LMBarButton *peer in panel->order)
        if ([peer isKindOfClass:[LETabButton class]] && point.x >= NSMinX([peer frame]) &&
            point.x < NSMaxX([peer frame])+LMSizeTarget) {
            [panel->owner moveTab:item to:[peer tag]];
            return;
        }
}
- (void)dealloc { [pressed release]; [super dealloc]; }
@end

@implementation LEPanel
- (BOOL)cancelTabDrag {
    for (LETabButton *button in [buttons allValues])
        if ([button isKindOfClass:[LETabButton class]] && [button cancelDrag]) return YES;
    return NO;
}
- (NSView *)hitTest:(NSPoint)point {
    NSView *hit = [super hitTest:point];
    return owner && self == owner->strip ? LMHeaderStripHit(self,hit) : hit;
}
- (BOOL)isFlipped { return YES; }
- (void)dealloc {
    [buttons release];
    [order release];
    [info release];
    [super dealloc];
}
- (void)resizeSubviewsWithOldSize:(NSSize)size {
    [super resizeSubviewsWithOldSize:size];
    if (owner && self == owner->surface) [owner layout];
}
- (LMBarButton *)add:(NSString *)key label:(NSString *)label x:(CGFloat)x y:(CGFloat)y
               width:(CGFloat)width on:(BOOL)on {
    LMBarButton *button = [buttons objectForKey:key];
    if (!button) {
        Class type = [key hasPrefix:@"tab:"] ? [LETabButton class] : [LMBarButton class];
        button = [[[type alloc] initWithFrame:NSZeroRect] autorelease];
        [self addSubview:button];
        [buttons setObject:button forKey:key];
        [button setTarget:self];
        [button setAction:@selector(invoke:)];
    }
    [button setHidden:NO];
    [button setFrame:NSMakeRect(x,y,width,LMSizeTarget)];
    [button configure:key label:label selected:on palette:owner->palette];
    [order addObject:button];
    return button;
}
- (void)chooseTab:(id)sender {
    LETab *item = [sender representedObject];
    if (![LMReview activeIn:owner->window] && [owner->tabs containsObject:item]) [owner activate:item];
}
- (void)invoke:(LMBarButton *)button {
    if ([LMReview activeIn:owner->window]) return;
    NSString *key = [button command];
    if ([key hasPrefix:@"tab:"] || [key hasPrefix:@"close:"]) {
        [owner activate:[owner->tabs objectAtIndex:[button tag]]];
        if ([key hasPrefix:@"close:"]) [owner closeTab];
    } else if ([key isEqual:@"All Tabs"]) {
        NSMenu *menu = [owner options:key];
        for (LETab *item in owner->tabs) {
            id entry = [menu addItemWithTitle:[owner titleForTab:item] action:@selector(chooseTab:) keyEquivalent:@""];
            [entry setTarget:self];
            [entry setRepresentedObject:item];
            [entry setState:item == owner->tab ? NSOnState : NSOffState];
        }
        [button showMenu:menu];
    } else if ([List(@"Markdown",@"Find Options",@"Zoom",@"Encoding",@"Line Endings",@"Language",@"Document") containsObject:key]) {
        [button showMenu:[owner options:key]];
    } else if ([key isEqual:@"Retry"]) {
        if (owner->root->recoveryError) [owner checkpoint];
        else if (owner->historyError) [owner showHistory];
        else [owner command:@"Save"];
    }
    else [owner command:key];
}
- (void)mark:(NSRect)rect index:(NSUInteger)index {
    rect.size.height = NSHeight([self bounds]);
    rect.origin.y = 0;
    if (!mark) {
        mark = [[[LMBarMark alloc] initWithFrame:[self bounds]] autorelease];
        [self addSubview:mark];
    }
    [mark setFrame:[self bounds]];
    [mark selectRect:rect color:owner->palette.accentText animated:index != activeIndex || NSEqualRects(rect,active)];
    active = rect;
    activeIndex = index;
}
- (void)tabs:(CGFloat)w {
    LEEditor *c = owner;
    NSUInteger n = [c->tabs count], index = [c->tabs indexOfObject:c->tab];
    CGFloat tools = LETabTools;
    NSUInteger capacity = MAX(1, floor((w-tools)/LETabMinimum));
    CGFloat width = MIN(240,floor((w-tools)/MIN(n,capacity))), x = LMSpace1;
    if (index < c->firstTab) c->firstTab = index;
    if (index >= c->firstTab+capacity) c->firstTab = index-capacity+1;
    c->firstTab = MIN(c->firstTab,n-MIN(n,capacity));
    NSRect selected = NSZeroRect;
    for (NSUInteger i=c->firstTab; i<MIN(n,c->firstTab+capacity); i++, x+=width) {
        LETab *item = [c->tabs objectAtIndex:i];
        NSString *title = [c titleForTab:item];
        NSUInteger slot = i-c->firstTab;
        LMBarButton *b = [self add:F(@"tab:%lu",(unsigned long)slot) label:title x:x y:LMSpace1
            width:width-LMSizeTarget on:item==c->tab];
        [b setTabDirty:item->doc->dirty];
        [b setTag:i];
        [b setToolTip:F(@"%@, %lu of %lu%@",title,(unsigned long)i+1,(unsigned long)n,item->doc->dirty ? @", unsaved" : @"")];
        b = [self add:F(@"close:%lu",(unsigned long)slot) label:@"×" x:x+width-LMSizeTarget y:LMSpace1 width:LMSizeTarget on:NO];
        [b setTag:i];
        [b setToolTip:F(@"Close %@",title)];
        if (item == c->tab) selected = NSMakeRect(x,0,width,0);
    }
    [self add:@"New Tab" label:@"+" x:x y:LMSpace1 width:LMSizeTarget on:NO];
    if (n > capacity)
        [self add:@"All Tabs" label:@"⌄" x:x+LMSizeTarget+LMSpace1 y:LMSpace1 width:LMSizeTarget on:NO];
    [self mark:selected index:index];
}
- (void)formatting:(CGFloat)w {
    if (w < 760) [self add:@"Markdown" label:@"Format ▾" x:8 y:6 width:88 on:NO];
    else {
        CGFloat x = 8;
        for (NSString *key in LEMarkdownCommands()) {
            if ([key isEqual:@"Nested List"]) continue;
            BOOL bold = [key isEqual:@"Bold"], italic = [key isEqual:@"Italic"];
            BOOL bullet = [key isEqual:@"Bulleted List"], numbered = [key isEqual:@"Numbered List"];
            if (bullet || [key isEqual:@"Link"]) x += LMSpace3;
            NSString *label = bullet ? @"•  List" : numbered ? @"1.  List" : key;
            CGFloat width = [key isEqual:@"Heading"] ? 88 : 68;
            LMBarButton *b = [self add:key label:label x:x y:6 width:width on:NO];
            if (bold) [b setFont:LMFont(LMTypeActionSize,YES)];
            if (italic) [b setFont:[NSFont fontWithName:@"Inter-Italic" size:LMTypeActionSize] ?: [b font]];
            x += width;
        }
    }
    BOOL source = owner->tab->sourceView;
    LMBarButton *a = [self add:@"Formatted" label:@"Formatted" x:w-198 y:6 width:108 on:!source];
    LMBarButton *b = [self add:@"Source" label:@"Source" x:w-90 y:6 width:82 on:source];
    [self mark:[source ? b : a frame] index:source];
}
- (void)search:(CGFloat)w {
    LEEditor *c = owner;
    [c->query setHidden:c->jumping];
    [c->jump setHidden:!c->jumping];
    [c->replacement setHidden:!c->replacing || c->jumping];
    if (c->jumping) {
        [c->jump setFrame:NSMakeRect(104,6,MIN(144,w-220),LMSizeTarget)];
        [order addObject:c->jump];
        info = [@"Go to line" copy];
        caption = NSMakeRect(12,6,90,LMSizeTarget);
        [self add:@"Go" label:@"Go" x:NSMaxX([c->jump frame])+8 y:6 width:52 on:YES];
    } else {
        CGFloat width = MIN(420,w-184);
        CGFloat fieldEnd = width+12;
        [c->query setFrame:NSMakeRect(8,6,width,LMSizeTarget)];
        [order addObject:c->query];
        CGFloat x = width+12;
        [self add:@"Previous" label:@"↑" x:x y:6 width:32 on:NO];
        [self add:@"Next" label:@"↓" x:x+32 y:6 width:32 on:NO];
        [self add:@"Find Options" label:@"Aa" x:x+64 y:6 width:36 on:(c->flags != LEWrap)];
        BOOL wide = w >= 760;
        NSString *toggle = wide ? @"Replace" : c->replacing ? @"−" : @"+";
        [self add:@"Toggle Replace" label:toggle x:x+100 y:6 width:wide ? 84 : 32 on:c->replacing];
        if (wide) x += 52;
        if (w >= x+216) {
            info = [c->notice copy];
            caption = NSMakeRect(x+144,6,w-x-190,LMSizeTarget);
        }
        if (c->replacing) {
            CGFloat y = 6+LMSizeTouchTarget;
            [c->replacement setFrame:NSMakeRect(8,y,width,LMSizeTarget)];
            [order addObject:c->replacement];
            [self add:@"Replace" label:@"Replace" x:fieldEnd y:y width:78 on:NO];
            [self add:@"Replace All" label:@"Replace All" x:fieldEnd+78 y:y width:94 on:NO];
        }
    }
    [self add:@"Hide Find" label:@"×" x:w-40 y:6 width:32 on:NO];
}
- (void)details:(CGFloat)w {
    LEEditor *c = owner;
    LETab *t = c->tab;
    CGFloat y = (LMSizeRow-LMSizeTarget)/2;
    if (c->root->recoveryError || c->historyError || t->doc->saveError) {
        BOOL copy = !c->root->recoveryError && !t->doc->pendingBinding;
        [self add:@"Retry" label:@"Retry" x:w-72 y:y width:64 on:YES];
        if (copy) [self add:@"Save a Copy…" label:w < LMLayoutDetailMin ? @"Copy…" : @"Save a Copy…"
            x:w-72-(w < LMLayoutDetailMin ? 72 : 120) y:y width:w < LMLayoutDetailMin ? 72 : 120 on:NO];
        NSString *problem = c->root->recoveryError ?: c->historyError ?: t->doc->saveError;
        info = [problem copy];
        [self setToolTip:problem];
        caption = NSMakeRect(12,y,w-92-(copy ? (w < LMLayoutDetailMin ? 72 : 120) : 0),LMSizeTarget);
        return;
    }
    if ([self toolTip]) [self setToolTip:nil];
    NSUInteger line = [t->doc->buffer lineAt:t->selection.location];
    NSString *position = F(@"Ln %lu, Col %lu",(unsigned long)line+1,
        (unsigned long)(t->selection.location-[t->doc->buffer startOfLine:line])+1);
    BOOL compact = w < 650;
    CGFloat x = w-LMSpace2-56-68-(compact ? 36 : 92+54+108);
    if (w < LMLayoutDetailMin && c->showFind && c->notice) {
        caption = NSMakeRect(12,y,x-16,LMSizeTarget);
        info = [c->notice copy];
    } else {
        [self add:@"Go to Line…" label:position x:4 y:y width:124 on:c->jumping];
        if (x > 170) {
            caption = NSMakeRect(140,y,x-148,LMSizeTarget);
            if (!c->showFind || w < 648) info = [c->notice copy];
            if (!info && t->selection.length) info = [F(@"%lu selected",(unsigned long)t->selection.length) copy];
            if (!info) info = [F(@"%lu characters",(unsigned long)[t->doc->buffer length]) copy];
        }
    }
    [self add:@"Find…" label:@"Find" x:x y:y width:56 on:c->showFind && !c->jumping];
    x += 56;
    [self add:@"Zoom" label:F(@"%ld%%",(long)t->zoom) x:x y:y width:68 on:NO];
    x += 68;
    if (compact) [self add:@"Document" label:@"…" x:x y:y width:36 on:NO];
    else {
        [self add:@"Encoding" label:t->doc->buffer.encoding x:x y:y width:92 on:NO];
        [self add:@"Line Endings" label:t->doc->buffer.eol x:x+92 y:y width:54 on:NO];
        [self add:@"Language" label:(c->mode ?: @"Plain Text") x:x+146 y:y width:108 on:NO];
    }
}
- (void)arrange {
    if (!owner->tab || [self isHidden]) return;
    if (!buttons) { buttons = [NSMutableDictionary new]; order = [NSMutableArray new]; }
    [order removeAllObjects];
    [info release]; info = nil;
    CGFloat w = NSWidth([self bounds]);
    if (self == owner->strip) [self tabs:w];
    if (self == owner->toolbar) [self formatting:w];
    if (self == owner->find) [self search:w];
    if (self == owner->status) [self details:w];
    for (LMBarButton *button in [buttons allValues])
        if (![order containsObject:button]) [button setHidden:YES];
    [self setNeedsDisplay:YES];
}
- (void)numbers {
    LEEditor *c = owner;
    LETab *t = c->tab;
    LEText *v = c->text;
    NSPoint o = [v textContainerOrigin];
    NSRect visible = [v visibleRect];
    NSLayoutManager *lm = [v layoutManager];
    NSUInteger len = [[v string] length];
    NSUInteger first = len ? [lm glyphIndexForPoint:NSMakePoint(0, MAX(0, NSMinY(visible) - o.y))
                                    inTextContainer:[v textContainer]]
                           : 0;
    first = first < [lm numberOfGlyphs] ? [lm characterIndexForGlyphAtIndex:first] : len;
    NSUInteger line = [t->doc->buffer lineAt:t->base + MIN(first, len)],
               current = [t->doc->buffer lineAt:t->selection.location];
    for (; line < [t->doc->buffer lineCount]; line++) {
        NSUInteger start = [t->doc->buffer startOfLine:line];
        if (start < t->base) continue;
        NSUInteger i = start - t->base;
        if (i > len) break;
        NSRect r = [v lineRectAt:i];
        r.origin.y -= NSMinY(visible);
        if (r.origin.y > NSHeight([self bounds])) break;
        r.size.width = NSWidth([self bounds]) - 10;
        r.origin.x = 0;
        Label(F(@"%lu", (unsigned long)line + 1), r, MIN(16, MAX(8, [[v font] pointSize] * .82)),
              line == current, line == current ? c->palette.accentText : c->palette.muted, 2);
    }
}
- (void)drawRect:(NSRect)dirty {
    if (!owner || !owner->tab) return;
    LMPalette p = owner->palette;
    if (self == owner->gutter) {
        Fill([self bounds],p.controlBg,0);
        [self numbers];
        return;
    }
    if (self == owner->strip && NSMinY([self frame]) < LMSizeHeader && LMHeaderClass()) return;
    Fill([self bounds],p.headerBg,0);
    if (self == owner->surface) return;
    Fill(NSMakeRect(0,self == owner->status ? 0 : NSHeight([self bounds])-1,NSWidth([self bounds]),1),p.border,0);
    if (info) Label(info,caption,LMTypeActionSize,NO,p.mutedStrong,0);
}
@end
@interface NSEvent (LEGesture)
- (CGFloat)magnification;
@end
@implementation LEText
- (NSString *)accessibilityLabel {
    return owner && owner->tab ? [owner titleForTab:owner->tab] : @"Document";
}
- (NSString *)accessibilityHelp {
    if (!owner || !owner->tab) return nil;
    return owner->root->recoveryError ?: owner->historyError ?: owner->tab->doc->saveError ?: owner->notice;
}
- (BOOL)shouldDrawInsertionPoint {
    return (!owner || !owner->detached) && [super shouldDrawInsertionPoint];
}
// Layout is indexed by glyph. Ligatures such as "fi" make later glyph indexes
// smaller than character indexes, so always convert.
// GNUstep does not declare glyphIndexForCharacterAtIndex:.
- (NSRect)fragmentAt:(NSUInteger)character {
    NSLayoutManager *lm = [self layoutManager];
    NSRange glyphs = [lm glyphRangeForCharacterRange:NSMakeRange(character, 1) actualCharacterRange:NULL];
    return [lm lineFragmentRectForGlyphAtIndex:glyphs.location effectiveRange:NULL];
}
- (NSRect)lineRectAt:(NSUInteger)character {
    NSString *s = [self string];
    NSUInteger len = [s length];
    NSLayoutManager *lm = [self layoutManager];
    CGFloat top = [self textContainerOrigin].y;
    NSRect r = NSZeroRect;
    if (character >= len && (!len || [s characterAtIndex:len - 1] == '\n')) {
        // The empty line after a final newline owns no glyph.
        if (len) r = [self fragmentAt:len - 1];
        NSRect extra = [lm extraLineFragmentRect];
        if (extra.size.height > 0 && NSMinY(extra) >= NSMaxY(r) - 1)
            r = extra;
        else
            r = NSMakeRect(0, NSMaxY(r), 0, r.size.height ?: [[self font] pointSize] * 1.25);
    } else
        r = [self fragmentAt:MIN(character, len - 1)];
    r.origin.y += top;
    return r;
}
- (BOOL)selectionIsMatch {
    if (!owner || !owner->tab || !owner->matches || owner->detached) return NO;
    const NSRange *r = [owner->matches bytes];
    NSUInteger n = [owner->matches length] / sizeof *r;
    for (NSUInteger i = 0; i < n && r[i].location <= owner->tab->selection.location; i++)
        if (NSEqualRanges(r[i], owner->tab->selection)) return YES;
    return NO;
}
- (unsigned)matchFill:(NSRange)range {
    if (!owner->detached && NSEqualRanges(range, owner->tab->selection))
        return owner->palette.dark ? 0xffc338 : 0xffa600;
    return owner->palette.dark ? 0x4d4023 : 0xffebb0;
}
// AppKit paints the selection over the view background. Tint it when it is the
// current match. Nothing here touches the text storage, undo or dirty state.
- (NSDictionary *)selectedTextAttributes {
    NSDictionary *attributes = [super selectedTextAttributes];
    if (![self selectionIsMatch]) return attributes;
    NSMutableDictionary *current = [[attributes mutableCopy] autorelease];
    [current setObject:LMRawColor([self matchFill:owner->tab->selection])
                forKey:NSBackgroundColorAttributeName];
    [current setObject:LMRawColor(0x241600) forKey:NSForegroundColorAttributeName];
    return current;
}
- (void)drawMatchesInRect:(NSRect)rect {
    if (!owner || !owner->tab || !owner->matches) return;
    LETab *t = owner->tab;
    NSLayoutManager *lm = [self layoutManager];
    NSPoint o = [self textContainerOrigin];
    NSRange shown = [lm glyphRangeForBoundingRect:NSOffsetRect(rect, -o.x, -o.y)
                                  inTextContainer:[self textContainer]];
    shown = [lm characterRangeForGlyphRange:shown actualGlyphRange:NULL];
    shown = NSIntersectionRange(shown, NSMakeRange(0, [[self string] length]));
    shown = [owner documentRange:shown];
    const NSRange *r = [owner->matches bytes];
    NSUInteger n = [owner->matches length] / sizeof *r;
    for (NSUInteger i = 0; i < n && r[i].location < NSMaxRange(shown); i++) {
        NSRange hit = NSIntersectionRange(r[i], shown);
        if (!hit.length) continue;
        hit.location -= t->base;
        if (owner->markdown) hit = [owner->markdown displayRange:hit];
        if (!hit.length) continue;
        NSUInteger count = 0;
        NSRectArray rects = [lm rectArrayForCharacterRange:hit
                              withinSelectedCharacterRange:NSMakeRange(NSNotFound, 0)
                                           inTextContainer:[self textContainer]
                                                 rectCount:&count];
        for (NSUInteger j = 0; j < count; j++)
            Fill(NSOffsetRect(rects[j], o.x, o.y), [self matchFill:r[i]], 2);
    }
}
- (void)drawCurrentLineInRect:(NSRect)rect {
    if (!owner || !owner->tab || owner->detached || owner->markdown || [self selectedRange].length ||
        [Preferences boolForKey:@"NoLineHighlight"])
        return;
    NSRect fragment = [self lineRectAt:[self selectedRange].location];
    fragment.origin.x = 0;
    fragment.size.width = NSWidth([self bounds]);
    LMPalette p = owner->palette;
    Fill(NSIntersectionRect(rect, fragment), LMMixHex(p.controlBg, p.accentFill, p.dark ? .12 : .045), 0);
}
- (void)drawViewBackgroundInRect:(NSRect)rect {
    [super drawViewBackgroundInRect:rect];
    [self drawCurrentLineInRect:rect];
    [self drawMatchesInRect:rect];
}
// AppKit owns a bounded slice. A selection may extend beyond that slice.
- (BOOL)extendedSelection {
    LETab *t = owner->tab;
    return t && t->selection.length > [self selectedRange].length &&
           NSMaxRange(t->selection) > t->base + owner->pageLength;
}
- (void)selectAll:(id)sender {
    owner->tab->selection = NSMakeRange(0, [owner->tab->doc->buffer length]);
    [owner showSelection];
}
// GNUstep reserves copySelection for PRIMARY when the range changes.
- (BOOL)publishEditorSelection {
    if (owner->detached) [owner showSelection];
    NSString *value = [self extendedSelection]
        ? [owner->tab->doc->buffer substringWithRange:owner->tab->selection]
        : [[self string] substringWithRange:[self selectedRange]];
    return LMCopyPlainText(value,self,NSZeroRect);
}
- (void)copy:(id)sender { [self publishEditorSelection]; }
// A tab change can reuse the very same NSTextView and page-relative range.
- (id)lumenInsertionIdentity {
    LETab *tab = owner->tab;
    if (!tab || owner->detached || owner->loading) return nil;
    return List(tab, tab->doc, [NSNumber numberWithUnsignedInteger:tab->doc->editRevision],
                [NSValue valueWithRange:tab->selection], [NSNumber numberWithUnsignedInteger:tab->base]);
}
- (void)paste:(id)sender {
    if (owner->detached) [owner showSelection];
    LETab *t = owner->tab;
    if (!t->doc->path && !t->language && ![t->doc->buffer length] && [owner offersFormatting]) {
        NSString *s = [[NSPasteboard generalPasteboard] stringForType:NSStringPboardType];
        if ([s length] && LELooksLikeMarkdown(s)) {
            t->language = [@"Markdown" copy];
            [self insertText:s];
            [owner showSelection];
            return;
        }
    }
    [super paste:sender];
}
- (void)cut:(id)sender {
    if ([self isEditable] && [self publishEditorSelection]) [self insertText:@""];
}
- (BOOL)shouldChangeTextInRange:(NSRange)range replacementString:(NSString *)value {
    if (!owner || owner->loading || !value)
        return [super shouldChangeTextInRange:range replacementString:value];
    BOOL extended = [self extendedSelection] && NSEqualRanges(range, [self selectedRange]);
    if (extended || owner->markdown) {
        value = [[value stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"]
            stringByReplacingOccurrencesOfString:@"\r"
                                      withString:@"\n"];
        LETab *t = owner->tab;
        NSRange edit = t->selection;
        if (!extended && !NSEqualRanges(edit, NSMakeRange(0, [t->doc->buffer length]))) {
            edit = [owner->markdown editRange:range replacement:&value];
            if (edit.location == NSNotFound) return NO;
            edit.location += t->base;
            // Preserve the side of a hidden closing delimiter while typing
            // over a styled selection, until a space or a new line ends it.
            if (!range.length && range.location && !t->selection.length &&
                t->selection.location < edit.location && [value length] &&
                ![[NSCharacterSet whitespaceAndNewlineCharacterSet] characterIsMember:[value characterAtIndex:0]]) {
                NSRange previous = [owner documentRange:NSMakeRange(range.location-1, 1)];
                if (NSMaxRange(previous) == t->selection.location &&
                    [t->doc->buffer characterAtIndex:previous.location] != '\n')
                    edit = t->selection;
            }
        }
        [t edit:edit with:value];
        if (!extended) [owner autocorrectBefore:range.location inserted:value];
        [owner modified];
        if (extended || t->selection.location >= t->base + owner->pageLength)
            [owner showSelection];
        else {
            [owner refresh];
            [self scrollRangeToVisible:[self selectedRange]];
        }
        return NO;
    }
    return [super shouldChangeTextInRange:range replacementString:value];
}
// Opt in to the theme's in-window menu on Wayland. Keep the same AppKit
// command tree for systems that present the menu in a separate window.
- (NSMenu *)lumenTextMenuForEvent:(NSEvent *)event {
    if ([event type] == NSKeyDown) return [owner context];
    return [self menuForEvent:event];
}
- (NSMenu *)menuForEvent:(NSEvent *)event {
    if (owner->detached) {
        owner->detached = NO;
        owner->tab->selection = NSMakeRange(owner->tab->base, 0);
    }
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil], o = [self textContainerOrigin];
    NSUInteger i = [[self layoutManager] glyphIndexForPoint:NSMakePoint(p.x - o.x, p.y - o.y)
                                            inTextContainer:[self textContainer]];
    if (i < [[self layoutManager] numberOfGlyphs]) i = [[self layoutManager] characterIndexForGlyphAtIndex:i];
    if (!NSLocationInRange(i, [self selectedRange]))
        [self setSelectedRange:NSMakeRange(MIN(i, [[self string] length]), 0)];
    return [owner context];
}
- (BOOL)resignFirstResponder {
    BOOL ok = [super resignFirstResponder];
    if (ok) [owner focusLost];
    return ok;
}
- (void)magnifyWithEvent:(NSEvent *)event {
    if ([event respondsToSelector:@selector(magnification)] && [event magnification] != 0)
        [owner zoom:LEStep(owner->tab->zoom, [event magnification] > 0 ? 1 : -1)
                 at:[self convertPoint:[event locationInWindow] fromView:nil]];
}
- (void)mouseDown:(NSEvent *)event {
    if (owner->detached) {
        owner->detached = NO;
        owner->tab->selection = NSMakeRange(owner->tab->base, 0);
    }
    [super mouseDown:event];
}
- (void)scrollWheel:(NSEvent *)event {
    if ([event modifierFlags] & (NSControlKeyMask | NSCommandKeyMask)) {
        zoomSteps += LMZoomSteps(event);
        NSInteger steps = trunc(zoomSteps);
        zoomSteps -= steps;
        if (steps) [owner zoom:LEStep(owner->tab->zoom,steps)
                          at:[self convertPoint:[event locationInWindow] fromView:nil]];
        return;
    }
    if ([event deltaY] < 0 && NSMaxY([self visibleRect]) >= NSHeight([self bounds]) - 1 &&
            owner->tab->base + owner->pageLength < [owner->tab->doc->buffer length]) {
        [owner browse:owner->tab->base + owner->pageLength];
        return;
    }
    if ([event deltaY] > 0 && NSMinY([self visibleRect]) <= 0 && owner->tab->base) {
        [owner browse:owner->tab->base - 1];
        return;
    }
    if ([event respondsToSelector:@selector(lumenScrollSource)]) [owner->scroll scrollWheel:event];
    else if (![owner->overview isHidden]) {
        NSPoint p = [self visibleRect].origin;
        [self scrollPoint:NSMakePoint(MAX(0, p.x - [event deltaX] * 12),
                                      MAX(0, p.y - [event deltaY] * MAX(12, [[self font] pointSize])))];
    } else
        [super scrollWheel:event];
}
- (void)keyDown:(NSEvent *)event {
    if (owner->detached) [owner showSelection];
    NSString *key = [event charactersIgnoringModifiers];
    if ([key length]) {
        unichar ch = [key characterAtIndex:0];
        NSRange r = [self selectedRange];
        if (ch == 27 && owner->showFind) {
            [owner command:@"Hide Find"];
            return;
        }
        if (!r.length && r.location == 0 && owner->tab->base &&
            (ch == NSUpArrowFunctionKey || ch == NSLeftArrowFunctionKey || ch == NSPageUpFunctionKey ||
             ch == 127 || ch == 8)) {
            [owner page:-1];
            if (ch == 127 || ch == 8) [super keyDown:event];
            return;
        }
        if (!r.length && NSMaxRange(r) == [[self string] length] &&
            owner->pageLength + owner->tab->base < [owner->tab->doc->buffer length] &&
            (ch == NSDownArrowFunctionKey || ch == NSRightArrowFunctionKey || ch == NSPageDownFunctionKey ||
             ch == NSDeleteFunctionKey)) {
            [owner page:1];
            if (ch == NSDeleteFunctionKey) [super keyDown:event];
            return;
        }
    }
    [super keyDown:event];
}
@end
