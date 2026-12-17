// SPDX-License-Identifier: GPL-2.0-or-later
#import "LEEditor.h"
NSArray *LEZooms(void) {
    return [@"25 33 50 67 75 80 90 100 110 125 150 175 200 250 300 400 500" componentsSeparatedByString:@" "];
}
NSInteger LEStep(NSInteger zoom, NSInteger direction) {
    NSInteger i = [LEZooms() indexOfObject:F(@"%ld", (long)zoom)];
    return [[LEZooms() objectAtIndex:MAX(0, MIN(16, i + direction))] integerValue];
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
@implementation LEPanel
- (BOOL)isFlipped {
    return YES;
}
- (void)dealloc {
    [hits release];
    [super dealloc];
}
- (void)resizeSubviewsWithOldSize:(NSSize)size {
    [super resizeSubviewsWithOldSize:size];
    if (owner && self == owner->surface) [owner layout];
}
- (void)hit:(id)value rect:(NSRect)r {
    [hits addObject:List([NSValue valueWithRect:r], value)];
}
- (void)button:(NSString *)label action:(NSString *)name x:(CGFloat)x y:(CGFloat)y w:(CGFloat)w on:(BOOL)on {
    LMPalette p = owner->palette;
    NSRect r = NSMakeRect(x, y, w, 26);
    if (on) Fill(r, p.accentSoft, 7);
    Label(label, r, 13, on, on ? p.accentText : p.ink, 1);
    [self hit:name rect:r];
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
    NSUInteger line = [t->buffer lineAt:t->base + MIN(first, len)],
               current = [t->buffer lineAt:t->selection.location];
    for (; line < [t->buffer lineCount]; line++) {
        NSUInteger start = [t->buffer startOfLine:line];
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
    if (!hits) hits = [NSMutableArray new];
    [hits removeAllObjects];
    LEEditor *c = owner;
    LETab *t = c->tab;
    LMPalette p = c->palette;
    CGFloat w = NSWidth([self bounds]), h = NSHeight([self bounds]);
    Fill([self bounds], p.headerBg, 0);
    if (self == c->surface) return;
    if (self == c->gutter) {
        Fill([self bounds], p.controlBg, 0);
        [self numbers];
        return;
    }
    if (self == c->toolbar) {
        CGFloat x = 14;
        for (NSString *cmd in LEMarkdownCommands()) {
            if ([cmd isEqual:@"Nested List"]) continue;
            if ([cmd isEqual:@"Bulleted List"] || [cmd isEqual:@"Link"]) {
                Fill(NSMakeRect(x+4, 10, 1, 18), p.border, 0);
                x += 13;
            }
            NSString *label = [cmd isEqual:@"Bulleted List"] ? @"•  Bullets" :
                              [cmd isEqual:@"Numbered List"] ? @"1.  Numbers" : cmd;
            CGFloat width = [label sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(13, YES)
                                                forKey:NSFontAttributeName]].width + 24;
            NSRect rect = NSMakeRect(x, 6, width, 26);
            NSFont *font = LMFont(13, [cmd isEqual:@"Bold"] || [cmd isEqual:@"Heading"]);
            if ([cmd isEqual:@"Italic"]) font = [NSFont fontWithName:@"Inter-Italic" size:13] ?: font;
            FontLabel(label, rect, font, p.ink, 1);
            [self hit:cmd rect:rect];
            x += width + 2;
        }
        Fill(NSMakeRect(0, h-1, w, 1), p.border, 0);
        return;
    }
    if (self == c->strip) {
        CGFloat x = 12;
        NSUInteger n = [c->tabs count], index = [c->tabs indexOfObject:t];
        NSInteger capacity = MAX(1, (NSInteger)((w - x - 145) / 119));
        CGFloat width = MIN(210, floor((w - x - 145) / MIN(n, capacity)));
        if (index < c->firstTab) c->firstTab = index;
        if (index >= c->firstTab + capacity) c->firstTab = index - capacity + 1;
        c->firstTab = MIN(c->firstTab, (NSUInteger)MAX(0, (NSInteger)n - capacity));
        for (NSUInteger i = c->firstTab; i < MIN(n, c->firstTab + capacity); i++, x += width) {
            LETab *item = [c->tabs objectAtIndex:i];
            NSRect r = NSMakeRect(x, 12, width - 5, 35);
            if (item == t) {
                Fill(r, p.border, 10);
                Fill(NSInsetRect(r, 1, 1), p.controlBg, 9);
            }
            if (item->dirty) Fill(NSMakeRect(x + 11, 26, 7, 7), p.accentFill, 3.5);
            Label([item title], NSMakeRect(x + 24, 12, width - 58, 35), 13, item == t,
                  item == t ? p.ink : p.mutedStrong, 0);
            Label(@"×", NSMakeRect(x + width - 32, 12, 22, 35), 16, NO, p.muted, 1);
            [self hit:item rect:r];
        }
        [self button:@"+" action:@"New Tab" x:x y:16 w:30 on:NO];
        if (n > capacity) {
            [self button:@"‹" action:@"Previous Tab" x:w - 112 y:16 w:24 on:NO];
            [self button:@"›" action:@"Next Tab" x:w - 88 y:16 w:24 on:NO];
        }
        [self button:@"Find" action:@"Find…" x:w - 63 y:16 w:50 on:c->showFind];
        Fill(NSMakeRect(0, h - 1, w, 1), p.border, 0);
    } else if (self == c->find) {
        if (c->jumping) {
            Label(@"Go to line", NSMakeRect(18, 5, 90, 26), 13, YES, p.ink, 0);
            [self button:@"Go" action:@"Go" x:250 y:5 w:55 on:YES];
            Label(F(@"1 – %lu", (unsigned long)[t->buffer lineCount]), NSMakeRect(320, 5, 200, 26), 12, NO,
                  p.mutedStrong, 0);
            [self button:@"×" action:@"Hide Find" x:w - 36 y:5 w:27 on:NO];
            return;
        }
        [self button:@"Previous" action:@"Previous" x:w - 348 y:5 w:73 on:NO];
        [self button:@"Next" action:@"Next" x:w - 271 y:5 w:53 on:YES];
        [self button:@"Replace" action:@"Replace" x:w - 210 y:5 w:70 on:NO];
        [self button:@"Replace All" action:@"Replace All" x:w - 133 y:5 w:92 on:NO];
        [self button:@"×" action:@"Hide Find" x:w - 36 y:5 w:27 on:NO];
        CGFloat x = 12;
        NSUInteger bit = 1;
        for (NSString *name in List(@"Match Case", @"Whole Word", @"Regex", @"Wrap Around")) {
            [self button:name action:name x:x y:38 w:110 on:(c->flags & bit) != 0];
            bit *= 2;
            x += 114;
        }
        Label(c->busy ? @"Searching…" : c->notice, NSMakeRect(x, 38, w - x - 12, 26), 12, NO, p.mutedStrong,
              2);
        Fill(NSMakeRect(0, h - 1, w, 1), p.border, 0);
    } else {
        Fill(NSMakeRect(0, 0, w, 1), p.border, 0);
        NSUInteger line = [t->buffer lineAt:t->selection.location];
        NSString *metric = F(@"Ln %lu, Col %lu", (unsigned long)line + 1,
                             (unsigned long)(t->selection.location - [t->buffer startOfLine:line] + 1));
        Label(metric, NSMakeRect(14, 0, 150, h), 12, YES, p.ink, 0);
        [self hit:@"Go to Line…" rect:NSMakeRect(0, 0, 164, h)];
        NSString *count = t->selection.length ? F(@"%lu selected", (unsigned long)t->selection.length)
                                              : F(@"%lu characters", (unsigned long)[t->buffer length]);
        CGFloat edge = w - (t->zoom != 100 ? 445 : 393);
        if ([c showsMarkdownControls]) {
            edge -= 162;
            [self button:@"Formatted" action:@"Formatted" x:edge y:4 w:91 on:c->markdown != nil];
            [self button:@"Source" action:@"Source" x:edge+92 y:4 w:65 on:c->markdown == nil];
        }
        if (edge > 214)
            Label(!c->showFind && [c->notice length] ? c->notice : count,
                  NSMakeRect(166, 0, edge - 170, h), 12, NO, p.mutedStrong, 0);
        if (t->zoom != 100) [self button:@"Reset" action:@"Reset Zoom" x:w - 445 y:4 w:50 on:NO];
        [self button:@"−" action:@"Zoom Out" x:w - 393 y:4 w:26 on:NO];
        [self button:F(@"%ld%%", (long)t->zoom) action:@"Zoom" x:w - 366 y:4 w:54 on:t->zoom != 100];
        [self button:@"+" action:@"Zoom In" x:w - 311 y:4 w:26 on:NO];
        [self button:t->buffer.encoding action:@"Encoding" x:w - 282 y:4 w:108 on:NO];
        [self button:t->buffer.eol action:@"Line Endings" x:w - 174 y:4 w:54 on:NO];
        [self button:c->mode action:@"Language" x:w - 118 y:4 w:110 on:NO];
    }
}
- (NSView *)hitTest:(NSPoint)point {
    if (owner && self == owner->strip && LMHeaderClass()) {
        NSPoint local = [self convertPoint:point fromView:[self superview]];
        for (NSArray *pair in hits)
            if (NSPointInRect(local, [[pair objectAtIndex:0] rectValue])) return self;
        return nil;
    }
    return [super hitTest:point];
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    for (NSArray *pair in [[hits copy] autorelease]) {
        NSRect r = [[pair objectAtIndex:0] rectValue];
        if (!NSPointInRect(pt, r)) continue;
        id value = [pair objectAtIndex:1];
        if ([value isKindOfClass:[LETab class]]) {
            [owner activate:value];
            if (pt.x > NSMaxX(r) - 28) [owner command:@"Close Tab"];
        } else if ([List(@"Encoding", @"Line Endings", @"Language", @"Zoom") containsObject:value]) {
            [NSMenu popUpContextMenu:[owner options:value] withEvent:event forView:self];
        } else
            [owner command:value];
        return;
    }
}
- (void)mouseDragged:(NSEvent *)event {
    if (self != owner->strip) return;
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    for (NSArray *pair in hits) {
        id target = [pair objectAtIndex:1];
        if ([target isKindOfClass:[LETab class]] && target != owner->tab &&
            NSPointInRect(pt, [[pair objectAtIndex:0] rectValue])) {
            NSUInteger index = [owner->tabs indexOfObject:target];
            LETab *t = [[owner->tab retain] autorelease];
            [owner->tabs removeObject:t];
            [owner->tabs insertObject:t atIndex:index];
            owner->pending = YES;
            [self setNeedsDisplay:YES];
            break;
        }
    }
}
@end
@interface NSEvent (LEGesture)
- (CGFloat)magnification;
@end
@implementation LEText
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
    owner->tab->selection = NSMakeRange(0, [owner->tab->buffer length]);
    [owner showSelection];
}
- (void)copy:(id)sender {
    if (owner->detached) [owner showSelection];
    if (![self extendedSelection]) {
        [super copy:sender];
        return;
    }
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    [pb declareTypes:List(NSStringPboardType) owner:nil];
    [pb setString:[owner->tab->buffer substringWithRange:owner->tab->selection] forType:NSStringPboardType];
}
- (void)paste:(id)sender {
    if (owner->detached) [owner showSelection];
    LETab *t = owner->tab;
    if (!t->path && !t->language && ![t->buffer length] && [owner offersFormatting]) {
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
    if (owner->detached) [owner showSelection];
    if (![self extendedSelection]) {
        [super cut:sender];
        return;
    }
    [self copy:sender];
    [owner->tab edit:owner->tab->selection with:@""];
    [owner modified];
    [owner showSelection];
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
        if (!extended && !NSEqualRanges(edit, NSMakeRange(0, [t->buffer length]))) {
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
                    [t->buffer characterAtIndex:previous.location] != '\n')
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
        [owner zoom:LEStep(owner->tab->zoom, [event deltaY] > 0 ? 1 : -1)
                 at:[self convertPoint:[event locationInWindow] fromView:nil]];
        return;
    }
    if ([event deltaY] < 0 && NSMaxY([self visibleRect]) >= NSHeight([self bounds]) - 1 &&
            owner->tab->base + owner->pageLength < [owner->tab->buffer length]) {
        [owner browse:owner->tab->base + owner->pageLength];
        return;
    }
    if ([event deltaY] > 0 && NSMinY([self visibleRect]) <= 0 && owner->tab->base) {
        [owner browse:owner->tab->base - 1];
        return;
    }
    if (![owner->overview isHidden]) {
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
            owner->pageLength + owner->tab->base < [owner->tab->buffer length] &&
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
