// SPDX-License-Identifier: GPL-2.0-or-later
#import "LEEditor.h"
#import "LESpeller.h"

// Only this slice enters AppKit's layout system. All document commands use
// absolute offsets, including undo, search, and transformations across pages.
static const NSUInteger PageSize = 32768;
static NSUInteger safeBoundary(NSString *s, NSUInteger i) {
    if (i && i < [s length] && ([s characterAtIndex:i] & 0xfc00) == 0xdc00) i--;
    return i;
}
static LEPanel *panel(LEEditor *owner, NSView *parent) {
    LEPanel *v = [[[LEPanel alloc] initWithFrame:NSZeroRect] autorelease];
    v->owner = owner;
    [parent addSubview:v];
    return v;
}
@interface LEEditor (Matches)
- (void)checkMatchPage;
@end
@implementation LEEditor
- (BOOL)offersFormatting {
    return tab && ![Preferences boolForKey:@"NoFormatting"] &&
        ([mode isEqual:@"Markdown"] || (!tab->path && !tab->language && [mode isEqual:@"Plain Text"]));
}
// A paste or shortcut can start Markdown in an untitled tab. Show the
// toolbar and view switch only once the tab is actually in Markdown mode.
- (BOOL)showsMarkdownControls {
    return [mode isEqual:@"Markdown"] && [self offersFormatting];
}
- (NSRange)documentRange:(NSRange)range {
    if (markdown) range = [markdown sourceRange:range];
    if (range.location != NSNotFound) range.location += tab->base;
    return range;
}
- (void)layout {
    if (!scroll) return;
    CGFloat w = NSWidth([surface bounds]), h = NSHeight([surface bounds]);
    CGFloat left = tab && tab->numbers && !markdown
                       ? MAX(52, 18 + 10 * [F(@"%lu", (unsigned long)[tab->buffer lineCount]) length])
                       : 0;
    CGFloat top = jumping ? 97 : showFind ? 128 : 59;
    CGFloat reserved = LMHeaderClass() ? 187 : 0;
    [strip setFrame:NSMakeRect(reserved, 0, w - reserved, 59)];
    [status setFrame:NSMakeRect(0, h - 34, w, 34)];
    [find setHidden:!showFind];
    [find setFrame:NSMakeRect(0, 59, w, top - 59)];
    [toolbar setHidden:![self showsMarkdownControls]];
    if (![toolbar isHidden]) {
        [toolbar setFrame:NSMakeRect(0, top, w, 38)];
        [toolbar setNeedsDisplay:YES];
        top += 38;
    }
    [gutter setFrame:NSMakeRect(0, top, left, h - top - 34)];
    [query setHidden:jumping];
    [replacement setHidden:jumping];
    [jump setHidden:!jumping];
    [jump setFrame:NSMakeRect(110, 6, 130, 25)];
    CGFloat field = (w - 380) / 2;
    [query setFrame:NSMakeRect(14, 6, field, 25)];
    [replacement setFrame:NSMakeRect(22 + field, 6, field, 25)];
    BOOL large = tab && [tab->buffer length] > PageSize;
    CGFloat right = large ? [NSScroller scrollerWidth] : 0;
    [overview setHidden:!large];
    [scroll setHasVerticalScroller:!large];
    [overview setFrame:NSMakeRect(w - right, top, [NSScroller scrollerWidth], h - top - 34)];
    [scroll setFrame:NSMakeRect(left, top, w - left - right, h - top - 34)];
    [strip setNeedsDisplay:YES];
    [status setNeedsDisplay:YES];
    [gutter setNeedsDisplay:YES];
}
- (void)build {
    tabs = [NSMutableArray new];
    flags = LEWrap;
    queue = [NSOperationQueue new];
    window = [[LEWindow alloc] initWithContentRect:NSMakeRect(0, 0, 960, 670)
                                         styleMask:NSTitledWindowMask | NSClosableWindowMask |
                                                   NSMiniaturizableWindowMask | NSResizableWindowMask
                                           backing:NSBackingStoreBuffered
                                             defer:NO];
    [window setTitle:@"Editor"];
    [window setReleasedWhenClosed:NO];
    [window setContentMinSize:NSMakeSize(720, 320)];
    surface = panel(self, nil);
    [window setContentView:surface];
    [surface setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    strip = panel(self, surface);
    status = panel(self, surface);
    gutter = panel(self, surface);
    find = panel(self, surface);
    toolbar = panel(self, surface);
    query = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
    replacement = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
    jump = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
    [jump setTarget:self];
    [jump setAction:@selector(go:)];
    [find addSubview:jump];
    [find addSubview:query];
    [find addSubview:replacement];
    [[query cell] setPlaceholderString:@"Find"];
    [[replacement cell] setPlaceholderString:@"Replace with"];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(updateMatchCount:)
        name:NSControlTextDidChangeNotification object:query];
    [query setTarget:self];
    [query setAction:@selector(next:)];
    [replacement setTarget:self];
    [replacement setAction:@selector(replace:)];
    scroll = [[[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, 700, 500)] autorelease];
    [surface addSubview:scroll];
    overview =
        [[[NSScroller alloc] initWithFrame:NSMakeRect(0, 0, [NSScroller scrollerWidth], 500)] autorelease];
    [overview setTarget:self];
    [overview setAction:@selector(scrub:)];
    [surface addSubview:overview];
    [scroll setHasVerticalScroller:YES];
    [scroll setBorderType:NSNoBorder];
    text = [[[LEText alloc] initWithFrame:NSMakeRect(0, 0, 680, 480)] autorelease];
    text->owner = self;
    [text setRichText:NO];
    [text setImportsGraphics:NO];
    [text setAllowsUndo:NO];
    [text setVerticallyResizable:YES];
    [text setMaxSize:NSMakeSize(10000000, 10000000)];
    [text setTextContainerInset:NSMakeSize(10, 15)];
    [scroll setDocumentView:text];
    [text setDelegate:self];
    [window setDelegate:self];
    [self layout];
    [self menus];
    [window center];
    [LMHeaderClass() attachTo:surface title:@"Editor" menuX:166];
    [[scroll contentView] setPostsBoundsChangedNotifications:YES];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(scrolled:)
                                                 name:NSViewBoundsDidChangeNotification
                                               object:[scroll contentView]];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(theme:)
                                                 name:LMAppearanceDidChangeNotification
                                               object:nil];
}
- (void)go:(id)sender {
    [self command:@"Go"];
}
- (void)next:(id)sender {
    [self search:@"Next"];
}
- (void)replace:(id)sender {
    [self search:@"Replace"];
}
- (void)theme:(id)sender {
    if (tab && !loading) [self refresh];
}
- (void)message:(NSString *)value {
    [notice release];
    notice = [value copy];
    [status setNeedsDisplay:YES];
    [find setNeedsDisplay:YES];
}
- (BOOL)spell {
    return
        [Preferences boolForKey:@"Spelling"] && ([mode isEqual:@"Plain Text"] || [mode isEqual:@"Markdown"]);
}
// Hanging indents are paragraph attributes on visible lines only. They
// never enter the document string, clipboard or undo history.
- (void)indent:(NSRange)visible {
    if (!tab->wrap || ![Preferences boolForKey:@"Indent Wrapped Lines"] || !visible.length) return;
    NSTextStorage *store = [text textStorage];
    NSString *s = [text string];
    CGFloat space = [@" " sizeWithAttributes:[NSDictionary dictionaryWithObject:[text font]
                                                                         forKey:NSFontAttributeName]]
                        .width;
    NSUInteger line = [tab->buffer lineAt:tab->base + visible.location];
    [store beginEditing];
    while (line < [tab->buffer lineCount]) {
        NSUInteger start = [tab->buffer startOfLine:line++];
        if (start < tab->base) continue;
        NSUInteger i = start - tab->base;
        if (i >= NSMaxRange(visible)) break;
        NSUInteger end = MIN([s length], [tab->buffer startOfLine:line] - tab->base);
        NSUInteger columns = 0;
        for (NSUInteger j = i; j < end && columns < 128; j++) {
            unichar ch = [s characterAtIndex:j];
            if (ch == ' ')
                columns++;
            else if (ch == '\t')
                columns += 4 - columns % 4;
            else
                break;
        }
        CGFloat width = MIN(space * columns, NSWidth([text visibleRect]) * .45);
        NSParagraphStyle *current = [store attribute:NSParagraphStyleAttributeName
                                             atIndex:i
                                      effectiveRange:NULL];
        if (fabs([current headIndent] - width) < .1) continue;
        NSMutableParagraphStyle *style = [[[NSParagraphStyle defaultParagraphStyle] mutableCopy] autorelease];
        [style setHeadIndent:width];
        [store addAttribute:NSParagraphStyleAttributeName value:style range:NSMakeRange(i, end - i)];
    }
    [store endEditing];
}
- (void)color {
    if (!tab || loading) return;
    NSRect r = [text visibleRect];
    NSPoint o = [text textContainerOrigin];
    NSLayoutManager *lm = [text layoutManager];
    NSRange visible = [lm glyphRangeForBoundingRect:NSOffsetRect(r, -o.x, -o.y)
                                    inTextContainer:[text textContainer]];
    // Ligatures make glyph and character indexes diverge.
    visible = [lm characterRangeForGlyphRange:visible actualGlyphRange:NULL];
    visible = NSIntersectionRange(visible, NSMakeRange(0, [[text string] length]));
    if (!markdown) {
        [self indent:visible];
        LEHighlight(lm, visible, [Preferences boolForKey:@"NoHighlight"] ? @"Plain Text" : mode, palette.dark);
    }
    LESpellHighlight(lm, visible, [self spell]);
}
- (void)scrub:(NSScroller *)sender {
    NSInteger part = [sender hitPart];
    if (part == NSScrollerKnob || part == NSScrollerKnobSlot) {
        [self browse:(NSUInteger)([sender doubleValue] * [tab->buffer length])];
    } else {
        CGFloat step = (part == NSScrollerIncrementLine || part == NSScrollerDecrementLine)
                           ? [[text font] pointSize] * 1.25
                           : NSHeight([text visibleRect]) * .9;
        if (part == NSScrollerDecrementPage || part == NSScrollerDecrementLine) step = -step;
        NSPoint pt = [text visibleRect].origin;
        if (step < 0 && pt.y <= 0 && tab->base)
            [self browse:tab->base - 1];
        else if (step > 0 && NSMaxY([text visibleRect]) >= NSHeight([text bounds]) - 1 &&
                 tab->base + pageLength < [tab->buffer length])
            [self browse:tab->base + pageLength];
        else
            [text scrollPoint:NSMakePoint(pt.x, MAX(0, pt.y + step))];
    }
}
- (void)scrolled:(NSNotification *)note {
    if (loading || !tab) return;
    tab->scroll = [text visibleRect].origin;
    pending = YES;
    if (![overview isHidden]) {
        CGFloat height = MAX(1, NSHeight([text bounds])), n = MAX(1, [tab->buffer length]);
        CGFloat visible = pageLength * MIN(1, NSHeight([text visibleRect]) / height);
        [overview
             setFloatValue:MIN(1, (tab->base + pageLength * tab->scroll.y / height) / MAX(1, n - visible))
            knobProportion:MAX(.015, visible / n)];
        [overview setEnabled:YES];
    }
    [gutter setNeedsDisplay:YES];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(color) object:nil];
    [self performSelector:@selector(color) withObject:nil afterDelay:.035];
}
- (void)textViewDidChangeSelection:(NSNotification *)note {
    if (loading || !tab) return;
    NSRange s = [self documentRange:[text selectedRange]];
    if (s.location == NSNotFound) return;
    if (NSMaxRange(s) > [tab->buffer length]) return;
    if (tab->selection.length > pageLength && tab->selection.location == s.location &&
        NSMaxRange(s) == tab->base + pageLength)
        return;
    detached = NO;
    tab->selection = s;
    pending = YES;
    [text setNeedsDisplay:YES];
    [gutter setNeedsDisplay:YES];
    [status setNeedsDisplay:YES];
}
- (void)style {
    LMAppearance a = LMAppearanceRefresh();
    NSString *theme = [Preferences stringForKey:@"LumenApplicationAppearance"];
    if ([theme isEqual:@"Dark"] || [theme isEqual:@"Light"]) a.dark = [theme isEqual:@"Dark"];
    palette = LMPaletteForAppearance(a);
    [mode release];
    mode = [(tab->language ?: LEDetect(tab->path, tab->buffer)) copy];
    [markdown release];
    markdown = nil;
    if (!tab->sourceView && [self showsMarkdownControls])
        markdown = [[LEMarkdown alloc] initWithPage:pageText zoom:tab->zoom palette:palette];
    [text setTextContainerInset:NSMakeSize(markdown ? 28 : 10, markdown ? 19 : 15)];
    [self layout];
    [scroll setHasHorizontalScroller:!tab->wrap];
    NSSize size = [scroll contentSize];
    [text setHorizontallyResizable:!tab->wrap];
    [text setAutoresizingMask:tab->wrap ? NSViewWidthSizable : NSViewNotSizable];
    [text setMinSize:size];
    [text setFrameSize:size];
    [[text textContainer] setContainerSize:NSMakeSize(tab->wrap ? size.width - (markdown ? 56 : 20) : 10000000, 10000000)];
    [[text textContainer] setWidthTracksTextView:tab->wrap];
    NSFont *font = [NSFont userFixedPitchFontOfSize:14. * tab->zoom / 100.];
    [text setFont:font];
    [text setBackgroundColor:LMRawColor(palette.controlBg)];
    [text setTextColor:LMRawColor(palette.ink)];
    [text setInsertionPointColor:LMRawColor(palette.accentText)];
    [text setSelectedTextAttributes:[NSDictionary dictionaryWithObjectsAndKeys:LMRawColor(palette.accentSoft),
                                                                               NSBackgroundColorAttributeName,
                                                                               LMRawColor(palette.ink),
                                                                               NSForegroundColorAttributeName,
                                                                               nil]];
    [surface setNeedsDisplay:YES];
}
- (void)loadPage:(BOOL)restore {
    loading = YES;
    LEBuffer *b = tab->buffer;
    NSUInteger n = [b length];
    NSRange s = tab->selection;
    s.location = MIN(s.location, n);
    s.length = MIN(s.length, n - s.location);
    NSUInteger right = safeBoundary(b, NSMaxRange(s));
    s.location = safeBoundary(b, s.location);
    s.length = right - s.location;
    tab->selection = s;
    NSUInteger base = restore ? tab->base : 0;
    if (!restore || base > n || n <= PageSize) {

        base = n <= PageSize ? 0 : MAX(0, (NSInteger)s.location - (NSInteger)PageSize / 2);
        NSUInteger start = [b startOfLine:[b lineAt:base]];
        if (base - start < PageSize / 4) base = start;
    }
    base = safeBoundary(b, base);
    NSUInteger end = safeBoundary(b, MIN(n, base + PageSize));
    if (end < n) {
        NSUInteger start = [b startOfLine:[b lineAt:end]];
        if (start > base + PageSize / 2 && (s.location < start || s.location >= base + PageSize)) end = start;
    }
    detached = s.location < base || s.location > end;
    if (detached) s = NSMakeRange(base, 0);
    pageLength = end - base;
    tab->base = base;
    s.location -= base;
    s.length = MIN(s.length, pageLength - s.location);
    [pageText release];
    pageText = [[b substringWithRange:NSMakeRange(base, end - base)] retain];
    [self style];
    if (markdown) {
        [[text textStorage] setAttributedString:[markdown display]];
        s = [markdown displayRange:s];
    } else {
        [[text textStorage] setAttributedString:[[[NSAttributedString alloc] initWithString:pageText
            attributes:[NSDictionary dictionaryWithObjectsAndKeys:[text font], NSFontAttributeName,
                LMRawColor(palette.ink), NSForegroundColorAttributeName, nil]] autorelease]];
    }
    [text setSelectedRange:s];
    if (restore)
        [text scrollPoint:tab->scroll];
    else
        [text scrollRangeToVisible:NSMakeRange(s.location, 0)];
    loading = NO;
    [self checkMatchPage];
    [self scrolled:nil];
    [self color];
}
- (void)refresh {
    [self loadPage:YES];
}
- (void)showSelection {
    [self loadPage:NO];
}
// Scroll independently of the insertion point. A keystroke returns to the
// selection, while a click establishes a new one on the displayed page.
- (void)browse:(NSUInteger)offset {
    NSRange saved = tab->selection;
    tab->selection = NSMakeRange(offset, 0);
    [self showSelection];
    NSPoint origin = [text visibleRect].origin;
    tab->selection = saved;
    tab->scroll = origin;
    [self refresh];
}
- (void)page:(NSInteger)direction {
    NSUInteger boundary = direction > 0 ? tab->base + pageLength : tab->base;
    tab->selection = NSMakeRange(boundary, 0);
    [self showSelection];
}
- (void)zoom:(NSInteger)percent at:(NSPoint)point {
    if (percent == tab->zoom) return;
    NSLayoutManager *lm = [text layoutManager];
    NSPoint o = [text textContainerOrigin];
    NSUInteger glyph = [lm glyphIndexForPoint:NSMakePoint(point.x - o.x, point.y - o.y)
                              inTextContainer:[text textContainer]];
    NSUInteger character = glyph < [lm numberOfGlyphs] ? [lm characterIndexForGlyphAtIndex:glyph] : NSNotFound;
    CGFloat y = point.y - NSMinY([text visibleRect]);
    tab->zoom = percent;
    [self refresh];
    if (character < [[text string] length])
        [text scrollPoint:NSMakePoint(tab->scroll.x, MAX(0, NSMidY([text lineRectAt:character]) - y))];
}
- (void)delayed:(NSTimer *)sender {
    LETab *t = [sender userInfo];
    t->timer = nil;
    if ([tabs containsObject:t] && t->dirty &&
        [[Preferences stringForKey:@"Auto Save"] isEqual:@"After Delay"])
        [self save:t as:NO];
}
- (void)modified {
    tab->dirty = YES;
    pending = YES;
    revision++;
    [self message:nil];
    [self updateMatchCount:text];
    [strip setNeedsDisplay:YES];
    [status setNeedsDisplay:YES];
    [gutter setNeedsDisplay:YES];
    [self scheduleSave:tab];
}
- (void)scheduleSave:(LETab *)target {
    [target->timer invalidate];
    target->timer = nil;
    if (target->dirty && target->path && [[Preferences stringForKey:@"Auto Save"] isEqual:@"After Delay"])
        target->timer = [NSTimer scheduledTimerWithTimeInterval:[Preferences integerForKey:@"Delay"] ?: 2
                                                        target:self
                                                      selector:@selector(delayed:)
                                                      userInfo:target
                                                       repeats:NO];
}
// Called after the source edit. In formatted mode the old display still
// supplies the word before the space, including its source mapping.
- (BOOL)autocorrectBefore:(NSUInteger)offset inserted:(NSString *)insert {
    if (!offset || [insert length] != 1 || ![self spell] || ![Preferences boolForKey:@"Autocorrect"] ||
        ![[NSCharacterSet whitespaceAndNewlineCharacterSet] characterIsMember:[insert characterAtIndex:0]])
        return NO;
    NSString *s = [text string];
    NSRange word = LEWordAt(s, offset - 1);
    if (word.location == NSNotFound || NSMaxRange(word) != offset) return NO;
    NSRange original = [self documentRange:word];
    // A word spanning hidden markup cannot be replaced as a single run.
    if (original.length != word.length || NSMaxRange(original) >= tab->selection.location) return NO;
    NSString *guess = [LESuggestions([s substringWithRange:word]) firstObject];
    if (!guess) return NO;
    NSUInteger trailing = tab->selection.location - NSMaxRange(original);
    [tab edit:original with:guess];
    tab->selection.location += trailing;
    return YES;
}
- (void)textDidChange:(NSNotification *)note {
    if (loading) return;
    // Formatted edits are applied in shouldChangeTextInRange: before AppKit
    // can change the projection. Never diff projected text against source.
    if (markdown) {
        [self showSelection];
        return;
    }
    NSString *s = [text string];
    LEBuffer *b = tab->buffer;
    // Compare against the previous page, never against the rest of the file.
    NSUInteger old = pageLength, new = [ s length ], a = 0, z = 0;
    while (a < MIN(old, new) && [s characterAtIndex:a] == [pageText characterAtIndex:a])
        a++;
    while (z < MIN(old, new) - a && [s characterAtIndex:new - z - 1] == [pageText
                                                                            characterAtIndex:old - z - 1])
        z++;
    if (a == old && old == new) return;
    a = MIN(safeBoundary(s, a), safeBoundary(b, tab->base + a) - tab->base);
    if (z && safeBoundary(s, new - z) != new - z) z--;
    NSRange range = NSMakeRange(tab->base + a, old - a - z);
    NSString *insert = [s substringWithRange:NSMakeRange(a, new - a - z)];
    BOOL normalize = [insert rangeOfString:@"\r"].location != NSNotFound;
    if (normalize)
        insert = [[insert stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"]
            stringByReplacingOccurrencesOfString:@"\r"
                                      withString:@"\n"];
    [tab edit:range with:insert];
    pageLength = new;
    [pageText release];
    pageText = [s copy];
    if (normalize) {
        [self modified];
        [self showSelection];
        return;
    }
    [self modified];
    [self textViewDidChangeSelection:nil];
    if ([self autocorrectBefore:a inserted:insert]) {
        [self showSelection];
        return;
    }
    if (new > PageSize * 2 || !new || ([b length] > PageSize) == [ overview isHidden ])
        [self showSelection];
    else if (tab->selection.location < 128 && !tab->language) {
        NSString *detected = LEDetect(tab->path, b);
        if (![detected isEqual:mode]) {
            [self refresh];
            return;
        }
        [self scrolled:nil];
    } else
        [self scrolled:nil];
}
- (void)focusLost {
    if (tab && tab->dirty && tab->path &&
        [[Preferences stringForKey:@"Auto Save"] isEqual:@"On Focus Change"] && !saving)
        [self save:tab as:NO];
}
- (void)activate:(LETab *)next {
    if (tab != next) [self focusLost];
    tab = next;
    revision++;
    [self message:nil];
    [self updateMatchCount:text];
    [self refresh];
    [window makeFirstResponder:text];
    pending = YES;
}
@end
