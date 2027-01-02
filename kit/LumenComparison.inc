// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenComparison.h"
#import "LumenClipboard.h"
#import "LumenFormats.h"
#import "LumenSidebar.inc"

// Keep line endings in the comparison. In particular, a final newline is
// a change. Track ranges in the source text so Copy never includes markup.
static NSArray *LMRevisionLines(NSString *text) {
    NSMutableArray *lines = [NSMutableArray array];
    for (NSUInteger pos = 0, end; pos < [text length]; pos = end) {
        [text getLineStart:NULL end:&end contentsEnd:NULL forRange:NSMakeRange(pos, 0)];
        [lines addObject:[text substringWithRange:NSMakeRange(pos, end-pos)]];
    }
    return lines;
}

static BOOL LMSameLine(NSString *a, NSString *b) {
    return [a length] == [b length] && [a hash] == [b hash] &&
           [a compare:b options:NSLiteralSearch] == NSOrderedSame;
}

static void LMRevisionRange(NSMutableArray *changes, NSUInteger start, NSUInteger end) {
    if (end > start) [changes addObject:[NSValue valueWithRange:NSMakeRange(start,end-start)]];
}

// Longest common subsequence on the changed middle only. Bound both work
// and storage. Large rewrites still show the exact texts and changed span.
static BOOL LMRevisionDiff(NSString *before, NSString *after, NSMutableArray *removed,
                           NSMutableArray *added) {
    NSArray *a = LMRevisionLines(before), *b = LMRevisionLines(after);
    NSUInteger start = 0, m = [a count], n = [b count];
    while (start < m && start < n && LMSameLine([a objectAtIndex:start], [b objectAtIndex:start])) start++;
    while (start < m && start < n && LMSameLine([a objectAtIndex:m-1], [b objectAtIndex:n-1])) { m--; n--; }
    m -= start;
    n -= start;
    NSUInteger offset = 0;
    for (NSUInteger i = 0; i < start; i++) offset += [[a objectAtIndex:i] length];
    NSUInteger stride = n+1;
    // A subsequence within this budget contains at most 1023 lines.
    uint16_t *lengths = m && n && m+1 <= (1024*1024)/stride ? calloc((m+1)*stride, sizeof(uint16_t)) : NULL;
    if (lengths) {
        for (NSUInteger i = m; i--;) {
            for (NSUInteger j = n; j--;) {
                uint16_t *cell = lengths + i*stride+j;
                *cell = LMSameLine([a objectAtIndex:start+i], [b objectAtIndex:start+j]) ?
                    cell[stride+1]+1 : MAX(cell[stride], cell[1]);
            }
        }
    }
    NSUInteger old = offset, now = offset, leftStart = offset, rightStart = offset;
    for (NSUInteger i = 0, j = 0; i < m && j < n && lengths;) {
        NSString *left = [a objectAtIndex:start+i], *right = [b objectAtIndex:start+j];
        if (LMSameLine(left, right)) {
            LMRevisionRange(removed,leftStart,old);
            LMRevisionRange(added,rightStart,now);
            old += [left length]; now += [right length];
            leftStart = old; rightStart = now;
            i++; j++;
        } else if (lengths[(i+1)*stride+j] >= lengths[i*stride+j+1]) {
            old += [left length]; i++;
        } else {
            now += [right length]; j++;
        }
    }
    NSUInteger suffix = 0;
    for (NSUInteger i = start+m; i < [a count]; i++) suffix += [[a objectAtIndex:i] length];
    LMRevisionRange(removed,leftStart,[before length]-suffix);
    LMRevisionRange(added,rightStart,[after length]-suffix);
    BOOL exact = !m || !n || lengths != NULL;
    free(lengths);
    return exact;
}

@interface LMRevisionText : NSTextView {
@public
    NSMutableArray *changes;
    BOOL addition, noVersions;
    NSString *changeSummary;
}
@end

@implementation LMRevisionText
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        changes = [NSMutableArray new];
        [self setEditable:NO];
        [self setSelectable:YES];
        [self setRichText:NO];
        [self setHorizontallyResizable:NO];
        [self setVerticallyResizable:YES];
        [self setAutoresizingMask:NSViewWidthSizable];
        [[self textContainer] setWidthTracksTextView:YES];
    }
    return self;
}
- (void)dealloc { [changeSummary release]; [changes release]; [super dealloc]; }
- (NSString *)accessibilityHelp { return changeSummary; }
// Give nonvisual readers the same change locations, without modifying the
// text or reading the entire document when the selected version changes.
- (void)summarizeChanges:(BOOL)exact {
    [changeSummary release];
    changeSummary = nil;
    if (![changes count]) return;
    NSMutableArray *lines = [NSMutableArray array];
    NSString *text = [self string];
    NSUInteger pos = 0, line = 1;
    for (NSValue *change in changes) {
        NSRange range = [change rangeValue];
        while (pos < range.location) {
            [text getLineStart:NULL end:&pos contentsEnd:NULL forRange:NSMakeRange(pos,0)];
            line++;
        }
        NSUInteger start = line;
        while (pos < NSMaxRange(range)) {
            [text getLineStart:NULL end:&pos contentsEnd:NULL forRange:NSMakeRange(pos,0)];
            line++;
        }
        [lines addObject:line == start+1 ? [NSString stringWithFormat:@"%lu",(unsigned long)start] :
            [NSString stringWithFormat:@"%lu–%lu",(unsigned long)start,(unsigned long)line-1]];
    }
    NSString *label = !exact ? @"Changed span" : addition ? @"Lines added" : @"Lines removed";
    changeSummary = [[NSString alloc] initWithFormat:@"%@ %@",label,[lines componentsJoinedByString:@", "]];
}
- (NSString *)accessibilityLabel { return [self toolTip]; }
- (void)copy:(id)sender {
    NSRange range = [self selectedRange];
    if (range.length) LMCopyPlainText([[self string] substringWithRange:range], self, NSZeroRect);
}
- (void)style {
    LMPalette p = LMPaletteCurrent();
    [self setBackgroundColor:LMRawColor(p.canvas)];
    [self setSelectedTextAttributes:[NSDictionary dictionaryWithObjectsAndKeys:LMRawColor(p.accentSoft),
        NSBackgroundColorAttributeName,LMRawColor(p.ink),NSForegroundColorAttributeName,nil]];
    [[self enclosingScrollView] setBackgroundColor:LMRawColor(p.canvas)];
    NSTextStorage *storage = [self textStorage];
    if (![storage length]) { [self setNeedsDisplay:YES]; return; }
    [storage beginEditing];
    NSMutableParagraphStyle *paragraph = [[[NSMutableParagraphStyle alloc] init] autorelease];
    [paragraph setMinimumLineHeight:LMTypeBodyHeight];
    [storage setAttributes:[NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(LMTypeBodySize, NO), NSFontAttributeName, LMRawColor(p.ink), NSForegroundColorAttributeName,
        paragraph, NSParagraphStyleAttributeName, nil] range:NSMakeRange(0, [storage length])];
    unsigned color = addition ? p.success : p.warning;
    unsigned tint = LMMixHex(p.canvas, color, p.dark ? LMAccentSelectionDark : LMAccentSelectionLight);
    for (NSValue *change in changes)
        [storage addAttribute:NSBackgroundColorAttributeName value:LMRawColor(tint) range:[change rangeValue]];
    [storage endEditing];
    [self setNeedsDisplay:YES];
}
// Mark every changed visual line, including blank lines, without modifying
// the selectable string. Use the layout manager's wrapping and line metrics.
- (void)drawRect:(NSRect)dirty {
    [super drawRect:dirty];
    if (![[self string] length]) {
        NSString *hint = [self isSelectable] ? @"Empty document" :
            noVersions ? @"No earlier versions." : @"Choose another version.";
        LMLabel(hint,
            [self textContainerInset].width+LMSpace1,LMSpace4,NSWidth([self bounds])-2*LMSpace6,
            LMTypeLabelSize,NO,LMPaletteCurrent().mutedStrong);
        return;
    }
    if (![changes count]) return;
    NSLayoutManager *layout = [self layoutManager];
    NSPoint origin = [self textContainerOrigin];
    NSRange visible = [layout glyphRangeForBoundingRect:NSOffsetRect(dirty,-origin.x,-origin.y)
                                       inTextContainer:[self textContainer]];
    LMPalette p = LMPaletteCurrent();
    [LMRawColor(addition ? p.success : p.warning) set];
    for (NSUInteger i = visible.location; i < NSMaxRange(visible);) {
        NSRange line;
        NSRect rect = [layout lineFragmentRectForGlyphAtIndex:i effectiveRange:&line];
        if (NSMaxRange(line) <= i) break;
        NSUInteger character = [layout characterIndexForGlyphAtIndex:i];
        if (character < [[self string] length] &&
            [[self textStorage] attribute:NSBackgroundColorAttributeName atIndex:character effectiveRange:NULL]) {
            CGFloat x = origin.x-LMSpace2, y = round(origin.y+NSMidY(rect));
            NSRectFill(NSMakeRect(x-LMSpace1,y-LMStrokeRule,LMSpace2,LMStrokeFocus));
            if (addition) NSRectFill(NSMakeRect(x-LMStrokeRule,y-LMSpace1,LMStrokeFocus,LMSpace2));
        }
        i = NSMaxRange(line);
    }
}
@end

// Real targets for each retained version, with one keyboard stop per list.
@interface LMVersionRow : LMBarButton {
@public
    NSString *date, *reason;
}
@end
@implementation LMVersionRow
- (void)dealloc { [date release]; [reason release]; [super dealloc]; }
- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    CGFloat x = LMSpace4, w = NSWidth([self bounds])-2*x;
    CGFloat y = floor((NSHeight([self bounds])-LMTypeLabelHeight-LMTypeCaptionHeight)/2);
    LMLabel(date, x, y, w, LMTypeLabelSize, marked, palette.ink);
    LMLabel(reason, x, y+LMTypeLabelHeight, w, LMTypeCaptionSize, NO, palette.mutedStrong);
}
@end

@interface LMVersionList : NSView {
    LMSpring marker;
    NSTimeInterval requested;
}
@end
@implementation LMVersionList
- (BOOL)isFlipped { return YES; }
- (void)select:(LMVersionRow *)row animated:(BOOL)animated {
    LMPalette p = LMPaletteCurrent();
    for (LMVersionRow *item in [self subviews]) {
        [item configure:[item command] label:@"" selected:item == row palette:p];
        if (item != row) [item setToolTip:[item command]];
    }
    LMSpringTargetSpatial(&marker, NSMinY([row frame]), LMMotionNow(), LMSpringSpatialDefault, 0.25, !animated || LMReducedMotion());
    [row scrollRectToVisible:[row bounds]];
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    if (![[self subviews] count] || ![[self window] isKeyWindow]) return;
    if (LMSpringAdvance(&marker, LMMotionNow())) LMRequestFrame(self, &requested);
    CGFloat h = NSHeight([[[self subviews] firstObject] frame]);
    [LMColorAccentText() set];
    NSRectFill(NSMakeRect(0,round(marker.value)+LMSpace2,LMStrokeFocus,h-2*LMSpace2));
}
@end

@implementation LMComparison
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (NSString *)accessibilityLabel {
    return [NSString stringWithFormat:@"Version History, %@, %@", documentTitle, scope];
}
- (LMBarButton *)button:(NSString *)name {
    LMBarButton *button = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [button configure:name label:name selected:NO palette:LMPaletteCurrent()];
    [button setTarget:self];
    [button setAction:@selector(activate:)];
    [self addSubview:button];
    return button;
}
- (LMScrollView *)scroll:(NSView *)view {
    LMScrollView *pane = [[[LMScrollView alloc] initWithFrame:[self bounds]] autorelease];
    [pane setBorderType:NSNoBorder];
    [pane setHasVerticalScroller:YES];
    [pane setDocumentView:view];
    [self addSubview:pane];
    return pane;
}
- (id)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    rtl = [self userInterfaceLayoutDirection] == NSUserInterfaceLayoutDirectionRightToLeft;
    done = [self button:@"Done"];
    clear = [self button:@"Clear History…"];
    list = [[[LMVersionList alloc] initWithFrame:[self bounds]] autorelease];
    history = [self scroll:list];
    for (int i = 0; i < 2; i++) {
        modes[i] = [self button:i ? @"Current" : @"Earlier"];
        texts[i] = [[[LMRevisionText alloc] initWithFrame:[self bounds]] autorelease];
        texts[i]->addition = i;
        panes[i] = [self scroll:texts[i]];
    }
    mark = [[[LMBarMark alloc] initWithFrame:NSZeroRect] autorelease];
    [self addSubview:mark];
    copyButton = [self button:@"Copy"];
    save = [self button:@"Save a Copy…"];
    restore = [self button:@"Restore This Version"];
    return self;
}
- (void)dealloc {
    [versions release]; [identifier release]; [documentTitle release]; [scope release];
    [super dealloc];
}
- (LMVersionRow *)selection {
    return identifier ? [[list subviews] objectAtIndex:index] : nil;
}
- (void)focusSelection {
    LMBarButton *row = [history isHidden] ? nil : [self selection];
    [[self window] makeFirstResponder:row ?: done];
    [row scrollRectToVisible:[row bounds]];
}

- (NSString *)heading:(int)i {
    NSString *name = [modes[i] command];
    if (!available) return i ? name : identifier ? @"Unavailable" : @"No versions";
    if (identical) return [name stringByAppendingString:@" · Same text"];
    if (![[texts[i] string] length]) return [name stringByAppendingString:@" · Empty"];
    if (!exact) return [name stringByAppendingString:@" · Changed"];
    if (![texts[i]->changes count]) return name;
    return [name stringByAppendingString:i ? @"  + Added" : @"  − Removed"];
}
- (void)showCurrent:(BOOL)show animated:(BOOL)animated {
    current = show;
    for (int i = 0; i < 2; i++) {
        [panes[i] setHidden:compact && current != i];
        [modes[i] setHidden:!compact];
        [modes[i] configure:[modes[i] command] label:[self heading:i] selected:i == current palette:LMPaletteCurrent()];
        [modes[i] setToolTip:[texts[i] toolTip]];
    }
    [mark setHidden:!compact];
    if (compact) {
        NSRect box = [modes[current] frame];
        [mark selectRect:NSOffsetRect(box,-NSMinX([mark frame]),-NSMinY([mark frame]))
                   color:LMPaletteCurrent().accentText animated:animated];
    }
    BOOL earlier = available && ![panes[0] isHidden];
    [save setEnabled:earlier];
    [restore setEnabled:earlier && !identical];
    [clear setEnabled:identifier != nil];
    [copyButton setEnabled:(earlier && [[texts[0] string] length]) ||
        (![panes[1] isHidden] && [[texts[1] string] length])];
    [self setNeedsDisplay:YES];
}
// The first edit follows a shared prefix even for a pure insertion.
// Show the corresponding context in both panes without selecting text.
- (void)revealChange {
    NSUInteger start = NSNotFound;
    for (int i = 0; i < 2; i++) {
        NSValue *first = [texts[i]->changes firstObject];
        if (first) start = MIN(start,[first rangeValue].location);
    }
    if (!start || start == NSNotFound) return;
    for (int i = 0; i < 2; i++) {
        LMRevisionText *view = texts[i];
        if (![[view string] length]) continue;
        NSRange range = NSMakeRange(MIN(start,[[view string] length]-1),1);
        NSLayoutManager *layout = [view layoutManager];
        NSRange glyphs = [layout glyphRangeForCharacterRange:range actualCharacterRange:NULL];
        CGFloat y = NSMinY([layout lineFragmentRectForGlyphAtIndex:glyphs.location effectiveRange:NULL]);
        if (y+LMTypeBodyHeight+2*LMSpace3 > [panes[i] contentSize].height)
            [view scrollPoint:NSMakePoint(0,MAX(0,y-floor([panes[i] contentSize].height/3)))];
    }
}
- (void)selectVersion:(NSInteger)row animated:(BOOL)animated {
    index = row;
    [identifier release];
    identifier = [versions count] ? [[[versions objectAtIndex:index] objectForKey:@"id"] copy] : nil;
    NSString *text = identifier ? [target comparisonText:identifier] : nil;
    available = text != nil;
    for (int i = 0; i < 2; i++) [texts[i]->changes removeAllObjects];
    texts[0]->noVersions = !identifier;
    [texts[0] setSelectable:available];
    [texts[0] setString:text ?: @""];
    NSString *now = [texts[1] string];
    identical = available && [text compare:now options:NSLiteralSearch] == NSOrderedSame;
    exact = !available || identical || LMRevisionDiff(text, now, texts[0]->changes, texts[1]->changes);
    for (int i = 0; i < 2; i++) {
        [texts[i] summarizeChanges:exact];
        [texts[i] setToolTip:i ? [self heading:i] :
            [NSString stringWithFormat:@"%@, %@",[self heading:i],[[self selection] command] ?: documentTitle]];
        [panes[i] resetScroll];
        [texts[i] setSelectedRange:NSMakeRange(0,0)];
        [texts[i] scrollPoint:NSZeroPoint];
        [texts[i] style];
    }
    [self showCurrent:!identifier animated:animated];
    if (identifier) [list select:[self selection] animated:animated];
    if (animated) [self revealChange];
    if (identifier) {
        NSString *name = [[self selection] command];
        [[self selection] setToolTip:available ? name : [name stringByAppendingString:@", unavailable"]];
    }
}

- (void)configureTitle:(NSString *)title current:(NSString *)text versions:(NSArray *)entries target:(id)controller {
    BOOL refocus = [[self window] firstResponder] == [self selection] && [self selection];
    target = controller;
    [documentTitle release]; documentTitle = [title copy];
    [versions release]; versions = [entries copy];
    [texts[1] setString:text];
    [history resetScroll];
    [history setBackgroundColor:LMColorSidebarBg()];
    while ([[list subviews] count]) [[[list subviews] lastObject] removeFromSuperview];
    NSInteger selected = 0;
    for (NSDictionary *entry in versions) {
        NSInteger number = [[list subviews] count];
        if ([identifier isEqual:[entry objectForKey:@"id"]]) selected = number;
        LMVersionRow *row = [[[LMVersionRow alloc] initWithFrame:NSZeroRect] autorelease];
        row->date = [LMFormatDateTime([entry objectForKey:@"date"], nil, LMDateFigures | LMDateSeconds) copy];
        NSString *author = [entry objectForKey:@"author"];
        NSString *reason = [entry objectForKey:@"reason"];
        row->reason = [([author length] ? [NSString stringWithFormat:@"%@ · %@",reason,author] : reason) copy];
        NSString *label = [NSString stringWithFormat:@"%@, %@, %ld of %lu", row->date, row->reason,
            (long)number+1, (unsigned long)[versions count]];
        [row configure:label label:@"" selected:NO palette:LMPaletteCurrent()];
        [row setTag:number];
        [row setTarget:self];
        [row setAction:@selector(activate:)];
        [list addSubview:row];
    }
    NSString *oldest = [versions count] ? LMFormatDateFigures([[versions lastObject] objectForKey:@"date"], nil) : nil;
    NSString *latest = [versions count] ? LMFormatDateFigures([[versions firstObject] objectForKey:@"date"], nil) : nil;
    [scope release];
    scope = [[versions count] ? [NSString stringWithFormat:@"Local %@%@",oldest,
        [latest isEqual:oldest] ? @"" : [@"–" stringByAppendingString:latest]] : @"No local versions" copy];
    [self selectVersion:selected animated:NO];
    [self resizeSubviewsWithOldSize:[self bounds].size];
    [self revealChange];
    if (refocus) [self focusSelection];
}

- (void)setStatus:(NSString *)message {
    [scope release];
    scope = [message copy];
    [self setNeedsDisplay:YES];
    NSAccessibilityPostNotificationWithUserInfo(self,NSAccessibilityAnnouncementRequestedNotification,
        [NSDictionary dictionaryWithObject:message forKey:NSAccessibilityAnnouncementKey]);
}
- (void)refreshAppearance {
    [history setBackgroundColor:LMColorSidebarBg()];
    for (int i = 0; i < 2; i++) [texts[i] style];
    [self resizeSubviewsWithOldSize:[self bounds].size];
}

- (void)copy:(id)sender {
    id focus = [[self window] firstResponder];
    int i = focus == texts[1] || [panes[0] isHidden] || !available ? 1 : 0;
    if (![panes[1-i] isHidden] && [texts[1-i] selectedRange].length &&
        (focus != texts[i] && ![texts[i] selectedRange].length)) i = 1-i;
    if ([panes[i] isHidden]) return;
    if (![[texts[i] string] length] && ![panes[1-i] isHidden]) i = 1-i;
    if ([texts[i] selectedRange].length) [texts[i] copy:self];
    else LMCopyPlainText([texts[i] string],copyButton,[copyButton bounds]);
}
- (void)activate:(LMBarButton *)sender {
    if (![sender isEnabled] || [sender isHiddenOrHasHiddenAncestor]) return;
    if ([sender isKindOfClass:[LMVersionRow class]]) {
        [self selectVersion:[sender tag] animated:YES];
        [self focusSelection];
    } else if (sender == modes[0] || sender == modes[1]) {
        [self showCurrent:sender == modes[1] animated:YES];
        [[self window] makeFirstResponder:sender];
    } else if (sender == copyButton) [self copy:sender];
    else [target comparisonCommand:[sender command] version:identifier];
}

- (BOOL)handleKey:(NSEvent *)event {
    NSString *key = [event charactersIgnoringModifiers];
    if (![key length]) return NO;
    unichar ch = [key characterAtIndex:0];
    id focus = [[self window] firstResponder];
    BOOL reading = focus == texts[0] || focus == texts[1];
    NSUInteger flags = [event modifierFlags];
    if (ch == 27) {
        if (![event isARepeat]) [self activate:done];
        return YES;
    }
    if (flags & (NSControlKeyMask|NSCommandKeyMask)) {
        if ([[key lowercaseString] isEqual:@"c"]) { [self copy:self]; return YES; }
        if ([[key lowercaseString] isEqual:@"a"]) {
            NSTextView *view = reading ? focus : texts[current];
            [[self window] makeFirstResponder:view];
            [view selectAll:self];
            return YES;
        }
        return NO;
    }
    if (ch == 9 || ch == 25 || ch == NSF6FunctionKey) {
        NSMutableArray *items = [NSMutableArray array];
        if (identifier && ![history isHidden]) [items addObject:[self selection]];
        for (NSView *view in [NSArray arrayWithObjects:modes[0],modes[1],texts[0],texts[1],
                                                       copyButton,save,restore,clear,done,nil]) {
            if ([view isHiddenOrHasHiddenAncestor] || ![view acceptsFirstResponder]) continue;
            if (ch == NSF6FunctionKey && (view == save || view == restore || view == clear) && view != focus) continue;
            [items addObject:view];
        }
        NSUInteger pos = [items indexOfObject:focus], count = [items count];
        BOOL back = ch == 25 || (flags & NSShiftKeyMask);
        NSUInteger next = pos == NSNotFound ? 0 : (pos + count + (back ? -1 : 1)) % count;
        NSView *view = [items objectAtIndex:next];
        [[self window] makeFirstResponder:view];
        if (view == [self selection]) [view scrollRectToVisible:[view bounds]];
        return YES;
    }
    if (reading || (flags & (NSShiftKeyMask|NSAlternateKeyMask))) return NO;
    if (compact && (ch == NSLeftArrowFunctionKey || ch == NSRightArrowFunctionKey)) {
        [self activate:modes[(ch == NSRightArrowFunctionKey) != rtl]];
        return YES;
    }
    if (!identifier) return NO;
    NSInteger next = index;
    if (ch == NSUpArrowFunctionKey) next--;
    else if (ch == NSDownArrowFunctionKey) next++;
    else if (ch == NSHomeFunctionKey) next = 0;
    else if (ch == NSEndFunctionKey) next = [versions count]-1;
    else if (focus == [self selection] && (ch == '\r' || ch == '\003')) {
        if (current || available) [[self window] makeFirstResponder:texts[current]];
        return YES;
    } else return NO;
    if (next >= 0 && next < (NSInteger)[versions count] && next != index)
        [self activate:[[list subviews] objectAtIndex:next]];
    return YES;
}

- (CGFloat)place:(LMBarButton *)button ending:(CGFloat)x y:(CGFloat)y shortLabel:(NSString *)shortLabel {
    NSString *label = shortLabel ?: [button command];
    [button configure:[button command] label:label selected:NO palette:LMPaletteCurrent()];
    CGFloat width = ceil([[button font] widthOfString:label])+2*LMSpace3;
    [button setFrame:NSMakeRect(rtl ? NSWidth([self bounds])-x : x-width,y,width,LMSizeControl)];
    return x-width-LMSpace2;
}
// Versions stay above the comparison in the compact layout.
- (void)sidebarShowPage:(LMPane)destination { rowsHidden = destination == LMDetail; }
- (void)layoutSidebar { [self resizeSubviewsWithOldSize:[self bounds].size]; }
- (void)resizeSubviewsWithOldSize:(NSSize)oldSize {
    if (!restore || !versions) return;
    CGFloat w = NSWidth([self bounds]), h = NSHeight([self bounds]);
    CGFloat top = LMSizeHeader, bottom = h-LMSizeTouchTarget;
    CGFloat x = [self place:done ending:w-LMSpace2 y:LMSpace2 shortLabel:nil];
    [self place:clear ending:x y:LMSpace2 shortLabel:w < LMSizeSheet ? @"Clear…" : nil];
    CGFloat y = bottom + (LMSizeTouchTarget-LMSizeControl)/2;
    x = [self place:restore ending:w-LMSpace2 y:y shortLabel:w < LMSizeSheet ? @"Restore" : nil];
    x = [self place:save ending:x y:y shortLabel:nil];
    [self place:copyButton ending:x y:y shortLabel:nil];

    LMColumnOptions opts = {.hasNavigation=[versions count]>0, .page=LMDetail, .rtl=rtl};
    NSRect area = NSMakeRect(0,top,w,bottom-top);
    BOOL stacked = LMSinglePage(area,opts,NO) || h>w;
    if (stacked && !rowsHidden) opts.page=LMNavigation;
    LMLayout layout = LMSidebarColumns(self,self,@selector(layoutSidebar),area,opts);
    LMSidebarButtons(self,LMSpace2,(LMSizeHeader-LMSizeTouchTarget)/2,LMSizeTouchTarget,@"Versions",nil);
    NSRect nav = layout.navigation, work = layout.detail;
    CGFloat rowHeight = LMTypeLabelHeight+LMTypeCaptionHeight+2*LMSpace2;
    if (stacked || NSIsEmptyRect(nav) || ![versions count]) {
        work = NSMakeRect(0,top,w,bottom-top);
        CGFloat rows = MIN([versions count],MAX(1,MIN(3,floor(NSHeight(work)/rowHeight/3))));
        NSDivideRect(work,&nav,&work,rows*rowHeight,NSMinYEdge);
    } else {
        nav.size.width -= LMStrokeRule;
        if (rtl) nav.origin.x += LMStrokeRule;
        nav.origin.y += LMSizeTouchTarget;
        nav.size.height -= LMSizeTouchTarget;
    }
    if (!stacked) rowsHidden = NO;
    BOOL hide = ![versions count] || (stacked ? rowsHidden : NSIsEmptyRect(layout.navigation));
    if (hide) {
        work = NSMakeRect(0,top,w,bottom-top);
        if ([[self window] firstResponder] == [self selection]) [[self window] makeFirstResponder:done];
    }
    [history setHidden:hide];
    if (!hide) {
        [history setHasVerticalScroller:rowHeight*[versions count] > NSHeight(nav)];
        [history setFrame:nav];
        CGFloat extent = MAX(NSHeight(nav),rowHeight*[versions count]);
        CGFloat width = [history contentSize].width;
        [list setFrameSize:NSMakeSize(width,extent)];
        for (LMVersionRow *row in [list subviews])
            [row setFrame:NSMakeRect(LMSpace2,[row tag]*rowHeight,width-2*LMSpace2,rowHeight)];
        [list select:[self selection] animated:NO];
    }
    id focus = [[self window] firstResponder];
    if (!compact && (focus == texts[0] || focus == texts[1])) current = focus == texts[1];
    compact = NSWidth(work) < 2*LMLayoutCompactMin;
    NSRect header;
    NSDivideRect(work,&header,&work,LMSizeTouchTarget,NSMinYEdge);
    [mark setFrame:header];
    for (int i = 0; i < 2; i++) {
        NSRect segment = LMGridCell(header,2,1,i != rtl,LMSpace2);
        [modes[i] setFrame:NSInsetRect(segment,LMSpace1,LMSpace1)];
        NSRect rect = compact ? work : LMGridCell(work,2,1,i != rtl,LMStrokeRule);
        [panes[i] setFrame:rect];
        NSSize size = [panes[i] contentSize];
        CGFloat measure = LMReadingWidth(size.width,LMFont(LMTypeBodySize,NO),@"The morning light along the river");
        [texts[i] setTextContainerInset:NSMakeSize(MAX(LMPageInset(size.width),floor((size.width-measure)/2)),LMSpace3)];
        [texts[i] setMinSize:NSMakeSize(0,size.height)];
        [texts[i] setFrameSize:NSMakeSize(size.width,MAX(size.height,NSHeight([texts[i] frame])))];
        [texts[i] sizeToFit];
    }
    [self showCurrent:current animated:NO];
    if (!compact && (focus == modes[0] || focus == modes[1])) [[self window] makeFirstResponder:texts[current]];
    if ((focus == restore && ![restore isEnabled]) || (focus == save && ![save isEnabled])) [self focusSelection];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    NSRect box = [self bounds];
    CGFloat w = NSWidth(box), h = NSHeight(box);
    [LMRawColor(p.windowBg) set]; NSRectFill(box);
    LMButtonGroup *buttons = LMSidebarButtonGroup(self);
    CGFloat leading = LMSpace4 + (buttons && ![buttons isHidden] ? NSWidth([buttons frame]) : 0);
    CGFloat x = rtl ? NSMaxX([clear frame])+LMSpace2 : leading;
    CGFloat width = w-x-(rtl ? leading : w-NSMinX([clear frame])+LMSpace1);
    NSString *title = w < LMSizeSheet ? @"Version History" :
        [NSString stringWithFormat:@"Version History · %@",documentTitle];
    LMLabel(title,x,LMSpace1,width,LMTypeHeadingSize,YES,p.ink);
    LMLabel(scope,x,LMSpace1+LMTypeHeadingHeight,width,LMTypeCaptionSize,NO,p.mutedStrong);
    NSRect nav = [history frame], work = [mark frame];
    if (NSWidth(work) < w) {
        nav.origin.y = LMSizeHeader;
        nav.size.height = h-LMSizeHeader-LMSizeTouchTarget;
        [LMRawColor(p.sidebarBg) set]; NSRectFill(nav);
        NSString *count = [versions count] == 1 ? @"1 version" :
            [NSString stringWithFormat:@"%lu versions",(unsigned long)[versions count]];
        LMLabel(count,NSMinX(nav)+LMSpace6,NSMinY(nav)+LMSpace3,NSWidth(nav)-2*LMSpace6,LMTypeLabelSize,YES,p.mutedStrong);
        [LMRawColor(p.border) set];
        NSRectFill(NSMakeRect(rtl ? NSMaxX(work) : NSMaxX(nav),NSMinY(nav),LMStrokeRule,NSHeight(nav)));
    }
    if (!compact) {
        for (int i = 0; i < 2; i++) {
            NSRect pane = [panes[i] frame];
            LMLabel([self heading:i],NSMinX(pane)+LMSpace5,NSMinY(work)+LMSpace3,NSWidth(pane)-2*LMSpace5,
                LMTypeActionSize,YES,[texts[i]->changes count] ? (i ? p.success : p.warning) : p.ink);
        }
        [LMRawColor(p.border) set];
        NSRectFill(NSMakeRect(NSMaxX([panes[rtl] frame]),NSMinY(work),LMStrokeRule,h-NSMinY(work)-LMSizeTouchTarget));
    }
    [LMRawColor(p.border) set];
    NSRectFill(NSMakeRect(0,LMSizeHeader-LMStrokeRule,w,LMStrokeRule));
    NSRectFill(NSMakeRect(0,h-LMSizeTouchTarget,w,LMStrokeRule));
    NSRectFill(NSMakeRect(NSMinX(work),NSMaxY(work)-LMStrokeRule,NSWidth(work),LMStrokeRule));
}
@end
