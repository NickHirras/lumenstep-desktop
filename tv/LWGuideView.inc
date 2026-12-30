// SPDX-License-Identifier: GPL-2.0-or-later
// Multi-Channel EPG Timeline Grid for Lumen Watch (Ctrl+2).

@interface LWWatchController (LWGuideHost)
- (NSArray *)guideVisibleChannels;
- (void)guideDidSelectChannel:(LWChannel *)channel;
- (void)guideToggleFavorite:(LWChannel *)channel;
- (void)guideRecordChannel:(LWChannel *)channel program:(LWProgram *)program;
- (NSMenu *)contextMenuForChannel:(LWChannel *)channel;
- (void)explainNoChannels:(NSString **)title hint:(NSString **)hint;
@end

static const CGFloat kLWGuideTopBarHeight = 40.0;
static const CGFloat kLWGuideRulerHeight = 32.0;
static const CGFloat kLWGuideRowHeight = 44.0;
static const CGFloat kLWGuideDetailHeight = 76.0;
static const CGFloat kLWLanguageWidth = 168.0;
static const CGFloat kLWLanguageHeight = 30.0;
static const NSTimeInterval kLWGuideWindowSpan = 3.0 * 3600.0;

@class LWGuideGridView;

@interface LWGuideRulerView : NSView {
@public
    LWGuideGridView *grid; // non-owning
}
@end

@interface LWGuideCanvasView : NSView {
@public
    LWGuideGridView *grid; // non-owning
    NSUInteger hoverRow;
    NSTrackingRectTag trackingTag;
}
@end

@interface LWGuideDetailStripView : NSView {
@public
    LWGuideGridView *grid; // non-owning
}
@end

@interface LWGuideGridView : NSView {
@public
    LWWatchController *controller; // non-owning
    NSArray *channels;
    NSTimeInterval windowStart;
    NSTimeInterval targetTimestamp;
    NSString *selectedChannelId;
    LWProgram *selectedProgram;

    NSTextField *rangeLabel;
    LMBarButton *prevHourBtn;
    LMBarButton *nowBtn;
    LMBarButton *nextHourBtn;
    LMBarButton *watchBtn;
    LMBarButton *recordBtn;

    LWGuideRulerView *rulerView;
    LMScrollView *scrollView;
    LWGuideCanvasView *canvasView;
    LWGuideDetailStripView *detailView;
    BOOL hasLanguages;
    NSRect languageRect; // room in the bar for the choice of language, which the window owns
}
- (id)initWithFrame:(NSRect)frame controller:(LWWatchController *)ctrl;
- (void)reloadData;
- (void)jumpToNow:(id)sender;
- (void)shiftEarlier:(id)sender;
- (void)shiftLater:(id)sender;
- (void)watchSelectedChannel:(id)sender;
- (void)recordSelectedChannel:(id)sender;
- (void)refreshTheme;
- (void)focusGrid;
- (void)layoutSubviews;
- (CGFloat)channelColumnWidthForWidth:(CGFloat)totalWidth;
- (LWChannel *)selectedChannel;
- (LWProgram *)selectedProgram;
@end

// "ERT News · Greek", or the name alone when nobody gives a language.
static NSString *LWChannelAndLanguage(LWChannel *ch) {
    NSString *name = [ch name] ?: @"Channel";
    return [[ch languages] count] ? [NSString stringWithFormat:@"%@ · %@", name, [ch languageLine]] : name;
}

static NSTimeInterval LWGuideDefaultNowStart(NSTimeInterval now) {
    return floor(now / 1800.0) * 1800.0 - 1800.0;
}

static NSString *LWGuideFormatHourMinute(NSTimeInterval ts) {
    return LMFormatTime([NSDate dateWithTimeIntervalSince1970:ts], nil, NO);
}

static NSString *LWGuideFormatRangeLabel(NSTimeInterval start, NSTimeInterval end) {
    NSDate *dStart = [NSDate dateWithTimeIntervalSince1970:start];
    NSCalendar *cal = [NSCalendar currentCalendar];
    NSDate *today = [NSDate date];
    NSUInteger units = NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay;
    NSDateComponents *c1 = [cal components:units fromDate:dStart];
    NSDateComponents *c2 = [cal components:units fromDate:today];
    NSString *dayStr = nil;
    if ([c1 year] == [c2 year] && [c1 month] == [c2 month] && [c1 day] == [c2 day]) {
        dayStr = @"Today";
    } else {
        dayStr = LMFormatDate(dStart, nil, LMDateWeekday);
    }
    return [NSString stringWithFormat:@"%@ · %@ – %@",
        dayStr, LWGuideFormatHourMinute(start), LWGuideFormatHourMinute(end)];
}

@implementation LWGuideRulerView
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    if (!grid) return;
    LMPalette p = LMPaletteCurrent();
    NSRect b = [self bounds];
    [LMRawColor(p.headerCellBg) setFill];
    NSRectFill(b);

    CGFloat colW = [grid channelColumnWidthForWidth:NSWidth(b)];
    CGFloat timelineW = MAX(1.0, NSWidth(b) - colW);

    // Leading column label
    LMDrawLabel(@"Channels", NSMakeRect(LMSpace3, 6.0, colW - LMSpace4, 20.0),
        LMFont(LMTypeCaptionSize, YES), LMRawColor(p.mutedStrong));

    // Vertical separator after channel column
    [LMRawColor(p.border) setFill];
    NSRectFill(NSMakeRect(colW - 1.0, 0.0, 1.0, NSHeight(b)));

    // 30-minute ticks across 3 hours
    NSTimeInterval start = grid->windowStart;
    NSTimeInterval end = start + kLWGuideWindowSpan;
    NSTimeInterval firstTick = ceil(start / 1800.0) * 1800.0;
    for (NSTimeInterval t = firstTick; t < end; t += 1800.0) {
        double frac = (t - start) / kLWGuideWindowSpan;
        CGFloat x = round(colW + frac * timelineW);
        [LMRawColor(p.border) setFill];
        NSRectFill(NSMakeRect(x, 6.0, 1.0, NSHeight(b) - 6.0));
        if (x + 48.0 <= NSWidth(b)) {
            LMDrawLabel(LWGuideFormatHourMinute(t),
                NSMakeRect(x + 6.0, 7.0, 56.0, 18.0),
                LMFont(LMTypeCaptionSize, YES), LMRawColor(p.mutedStrong));
        }
    }

    // Now line marker dot on ruler
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (now >= start && now <= end) {
        CGFloat nx = round(colW + ((now - start) / kLWGuideWindowSpan) * timelineW);
        [LMRawColor(p.accentText) setFill];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(nx - 4.0, 3.0, 8.0, 8.0)] fill];
        NSRectFill(NSMakeRect(nx - 1.0, 10.0, 2.0, NSHeight(b) - 10.0));
    }

    // Bottom border
    [LMRawColor(p.border) setFill];
    NSRectFill(NSMakeRect(0.0, NSHeight(b) - 1.0, NSWidth(b), 1.0));
}
@end

@implementation LWGuideCanvasView
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)becomeFirstResponder { [self setNeedsDisplay:YES]; return YES; }
- (BOOL)resignFirstResponder { [self setNeedsDisplay:YES]; return YES; }

- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        hoverRow = NSNotFound;
    }
    return self;
}

- (void)dealloc {
    if (trackingTag) [self removeTrackingRect:trackingTag];
    [super dealloc];
}

- (void)refreshTracking {
    if (trackingTag) { [self removeTrackingRect:trackingTag]; trackingTag = 0; }
    if ([self window] && !NSIsEmptyRect([self bounds])) {
        trackingTag = [self addTrackingRect:[self bounds] owner:self userData:NULL assumeInside:NO];
    }
}
- (void)resetCursorRects { [super resetCursorRects]; [self refreshTracking]; }
- (void)setFrame:(NSRect)frame { [super setFrame:frame]; if (trackingTag) [self refreshTracking]; }
- (void)setFrameSize:(NSSize)size { [super setFrameSize:size]; if (trackingTag) [self refreshTracking]; }

- (void)mouseMoved:(NSEvent *)event {
    if (!grid) return;
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    NSInteger idx = (NSInteger)floor(pt.y / kLWGuideRowHeight);
    NSUInteger next = (idx >= 0 && (NSUInteger)idx < [grid->channels count]) ? (NSUInteger)idx : NSNotFound;
    if (next != hoverRow) {
        NSUInteger prev = hoverRow;
        hoverRow = next;
        CGFloat w = NSWidth([self bounds]);
        if (prev != NSNotFound) {
            [self setNeedsDisplayInRect:NSMakeRect(0.0, prev * kLWGuideRowHeight, w, kLWGuideRowHeight)];
        }
        if (next != NSNotFound) {
            [self setNeedsDisplayInRect:NSMakeRect(0.0, next * kLWGuideRowHeight, w, kLWGuideRowHeight)];
        }
    }
}
- (void)mouseExited:(NSEvent *)event {
    (void)event;
    if (hoverRow != NSNotFound) {
        NSUInteger prev = hoverRow;
        hoverRow = NSNotFound;
        [self setNeedsDisplayInRect:NSMakeRect(0.0, prev * kLWGuideRowHeight, NSWidth([self bounds]), kLWGuideRowHeight)];
    }
}

- (NSString *)accessibilityRole { return NSAccessibilityTableRole; }
- (NSString *)accessibilityLabel {
    LWChannel *ch = [grid selectedChannel];
    LWProgram *prog = [grid selectedProgram];
    if (!ch) return @"Program Guide";
    if (prog) {
        return [NSString stringWithFormat:@"Program Guide, %@, %@, %@",
            LWChannelAndLanguage(ch), [prog title] ?: @"Program", [prog formattedTimeRange] ?: @""];
    }
    return [NSString stringWithFormat:@"Program Guide, %@, No program information",
        LWChannelAndLanguage(ch)];
}
- (NSString *)accessibilityValue {
    LWChannel *ch = [grid selectedChannel];
    LWProgram *prog = [grid selectedProgram];
    if (!ch) return @"No channels";
    if (prog) {
        return [NSString stringWithFormat:@"%@: %@ (%@)",
            [ch name] ?: @"", [prog title] ?: @"", [prog formattedTimeRange] ?: @""];
    }
    return [NSString stringWithFormat:@"%@: No program information", [ch name] ?: @""];
}

- (NSRect)starRectForRow:(NSUInteger)row colWidth:(CGFloat)colW {
    CGFloat y = row * kLWGuideRowHeight;
    return NSMakeRect(colW - 28.0, y + (kLWGuideRowHeight - 22.0) * 0.5, 22.0, 22.0);
}

- (NSRect)tuneRectForRow:(NSUInteger)row colWidth:(CGFloat)colW {
    CGFloat y = row * kLWGuideRowHeight;
    return NSMakeRect(colW - 54.0, y + (kLWGuideRowHeight - 22.0) * 0.5, 22.0, 22.0);
}

- (void)selectChannelAtIndex:(NSUInteger)rowIndex program:(LWProgram *)prog timestamp:(NSTimeInterval)ts {
    if (!grid || rowIndex >= [grid->channels count]) return;
    LWChannel *ch = [grid->channels objectAtIndex:rowIndex];
    [grid->selectedChannelId release];
    grid->selectedChannelId = [[ch channelId] copy];
    [grid->selectedProgram release];
    grid->selectedProgram = [prog retain];
    grid->targetTimestamp = ts;

    NSRect rowRect = NSMakeRect(0.0, rowIndex * kLWGuideRowHeight, NSWidth([self bounds]), kLWGuideRowHeight);
    [self scrollRectToVisible:rowRect];
    [self setNeedsDisplay:YES];
    [grid->detailView setNeedsDisplay:YES];
    [grid->watchBtn setEnabled:(ch != nil)];
    [grid->recordBtn setEnabled:(ch != nil)];
    [grid->controller guideDidSelectChannel:ch];
    NSAccessibilityPostNotification(self, NSAccessibilityValueChangedNotification);
}

- (LWProgram *)programForChannel:(LWChannel *)ch atTimestamp:(NSTimeInterval)ts {
    NSArray *progs = [grid->controller->library programsForChannel:ch
                                                                from:grid->windowStart
                                                                  to:grid->windowStart + kLWGuideWindowSpan];
    for (LWProgram *p in progs) {
        if ([p startTimestamp] <= ts && [p stopTimestamp] > ts) return p;
    }
    // Nearest program inside window
    LWProgram *best = nil;
    double bestDist = 1e18;
    for (LWProgram *p in progs) {
        double mid = ([p startTimestamp] + [p stopTimestamp]) * 0.5;
        double d = fabs(mid - ts);
        if (d < bestDist) { bestDist = d; best = p; }
    }
    return best;
}

- (void)mouseDown:(NSEvent *)event {
    if (!grid) return;
    [[self window] makeFirstResponder:self];
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    NSInteger idx = (NSInteger)floor(pt.y / kLWGuideRowHeight);
    if (idx < 0 || (NSUInteger)idx >= [grid->channels count]) return;

    NSUInteger row = (NSUInteger)idx;
    LWChannel *ch = [grid->channels objectAtIndex:row];
    CGFloat colW = [grid channelColumnWidthForWidth:NSWidth([self bounds])];

    if (NSPointInRect(pt, [self starRectForRow:row colWidth:colW])) {
        [grid->controller guideToggleFavorite:ch];
        [self setNeedsDisplayInRect:NSMakeRect(0.0, row * kLWGuideRowHeight, NSWidth([self bounds]), kLWGuideRowHeight)];
        return;
    }

    LWChannel *playing = [grid->controller playingChannel];
    BOOL isPlaying = playing && [[playing channelId] isEqualToString:[ch channelId]] &&
                     ([grid->controller->engine isPlaying] || [grid->controller->engine isConnecting]);
    BOOL showInlineTune = !isPlaying && ([[ch channelId] isEqualToString:grid->selectedChannelId] || row == hoverRow);

    LWProgram *hitProg = nil;
    NSTimeInterval ts = grid->targetTimestamp;
    if (pt.x >= colW) {
        CGFloat timelineW = MAX(1.0, NSWidth([self bounds]) - colW);
        double frac = MAX(0.0, MIN(1.0, (pt.x - colW) / timelineW));
        ts = grid->windowStart + frac * kLWGuideWindowSpan;
        NSArray *progs = [grid->controller->library programsForChannel:ch
                                                                    from:grid->windowStart
                                                                      to:grid->windowStart + kLWGuideWindowSpan];
        for (LWProgram *p in progs) {
            if ([p startTimestamp] <= ts && [p stopTimestamp] > ts) {
                hitProg = p;
                break;
            }
        }
    } else {
        hitProg = [self programForChannel:ch atTimestamp:grid->targetTimestamp];
    }

    if (showInlineTune && NSPointInRect(pt, [self tuneRectForRow:row colWidth:colW])) {
        [self selectChannelAtIndex:row program:hitProg timestamp:ts];
        [grid->controller playChannel:ch];
        return;
    }

    [self selectChannelAtIndex:row program:hitProg timestamp:ts];
    if ([event clickCount] == 2) {
        [grid->controller playChannel:ch];
    }
}

- (NSMenu *)contextMenuAtEvent:(NSEvent *)event {
    if (!grid || !event) return nil;
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    NSInteger idx = (NSInteger)floor(pt.y / kLWGuideRowHeight);
    if (idx < 0 || (NSUInteger)idx >= [grid->channels count]) return nil;
    LWChannel *ch = [grid->channels objectAtIndex:(NSUInteger)idx];
    LWProgram *prog = [self programForChannel:ch atTimestamp:grid->targetTimestamp];
    [self selectChannelAtIndex:(NSUInteger)idx program:prog timestamp:grid->targetTimestamp];
    return [grid->controller contextMenuForChannel:ch];
}

- (NSMenu *)menuForEvent:(NSEvent *)event {
    return [self contextMenuAtEvent:event];
}

- (NSMenu *)lumenContextMenuForEvent:(NSEvent *)event {
    return [self contextMenuAtEvent:event];
}

- (NSRect)lumenContextMenuAnchor {
    NSUInteger row = 0;
    for (NSUInteger i = 0; i < [grid->channels count]; i++) {
        if ([[[grid->channels objectAtIndex:i] channelId] isEqualToString:grid->selectedChannelId]) {
            row = i; break;
        }
    }
    return NSIntersectionRect([self visibleRect],
        NSMakeRect(0.0, row * kLWGuideRowHeight, NSWidth([self bounds]), kLWGuideRowHeight));
}

- (void)keyDown:(NSEvent *)event {
    if (!grid || ![grid->channels count]) { [super keyDown:event]; return; }
    NSString *chars = [event charactersIgnoringModifiers];
    unichar k = [chars length] ? [chars characterAtIndex:0] : 0;
    NSUInteger mods = [event modifierFlags];
    if (mods & (NSCommandKeyMask | NSAlternateKeyMask)) { [super keyDown:event]; return; }

    NSUInteger row = 0;
    BOOL found = NO;
    for (NSUInteger i = 0; i < [grid->channels count]; i++) {
        if ([[[grid->channels objectAtIndex:i] channelId] isEqualToString:grid->selectedChannelId]) {
            row = i; found = YES; break;
        }
    }
    if (!found) row = 0;
    LWChannel *ch = [grid->channels objectAtIndex:row];

    if (k == NSUpArrowFunctionKey || k == NSDownArrowFunctionKey) {
        NSUInteger nextRow = row;
        if (k == NSUpArrowFunctionKey && row > 0) nextRow = row - 1;
        else if (k == NSDownArrowFunctionKey && row + 1 < [grid->channels count]) nextRow = row + 1;
        LWChannel *nextCh = [grid->channels objectAtIndex:nextRow];
        LWProgram *prog = [self programForChannel:nextCh atTimestamp:grid->targetTimestamp];
        [self selectChannelAtIndex:nextRow program:prog timestamp:grid->targetTimestamp];
        return;
    }
    if (k == NSLeftArrowFunctionKey || k == NSRightArrowFunctionKey) {
        NSTimeInterval stepWin = 3600.0;
        NSArray *allDay = [grid->controller->library programsForChannel:ch
                                                                     from:grid->windowStart - 86400.0
                                                                       to:grid->windowStart + kLWGuideWindowSpan + 86400.0];
        LWProgram *nextProg = nil;
        if ([allDay count]) {
            if (grid->selectedProgram) {
                NSUInteger idx = [allDay indexOfObject:grid->selectedProgram];
                if (idx == NSNotFound) {
                    for (NSUInteger i = 0; i < [allDay count]; i++) {
                        LWProgram *p = [allDay objectAtIndex:i];
                        if ([p startTimestamp] == [grid->selectedProgram startTimestamp]) { idx = i; break; }
                    }
                }
                if (idx != NSNotFound) {
                    if (k == NSLeftArrowFunctionKey && idx > 0) nextProg = [allDay objectAtIndex:idx - 1];
                    else if (k == NSRightArrowFunctionKey && idx + 1 < [allDay count]) nextProg = [allDay objectAtIndex:idx + 1];
                }
            } else {
                for (LWProgram *p in allDay) {
                    if (k == NSRightArrowFunctionKey && [p startTimestamp] >= grid->targetTimestamp) {
                        nextProg = p; break;
                    }
                    if (k == NSLeftArrowFunctionKey && [p stopTimestamp] <= grid->targetTimestamp) {
                        nextProg = p;
                    }
                }
            }
        }
        if (nextProg) {
            NSTimeInterval mid = ([nextProg startTimestamp] + [nextProg stopTimestamp]) * 0.5;
            if ([nextProg stopTimestamp] <= grid->windowStart || [nextProg startTimestamp] < grid->windowStart) {
                while (grid->windowStart > [nextProg startTimestamp]) {
                    grid->windowStart -= stepWin;
                }
            } else if ([nextProg startTimestamp] >= grid->windowStart + kLWGuideWindowSpan) {
                while (grid->windowStart + kLWGuideWindowSpan <= [nextProg startTimestamp]) {
                    grid->windowStart += stepWin;
                }
            }
            [grid->rangeLabel setStringValue:LWGuideFormatRangeLabel(grid->windowStart, grid->windowStart + kLWGuideWindowSpan)];
            [grid->rulerView setNeedsDisplay:YES];
            [self selectChannelAtIndex:row program:nextProg timestamp:mid];
        } else {
            grid->windowStart += (k == NSLeftArrowFunctionKey ? -stepWin : stepWin);
            NSTimeInterval clamped = MAX(grid->windowStart, MIN(grid->windowStart + kLWGuideWindowSpan - 1.0,
                grid->targetTimestamp + (k == NSLeftArrowFunctionKey ? -stepWin : stepWin)));
            [grid->rangeLabel setStringValue:LWGuideFormatRangeLabel(grid->windowStart, grid->windowStart + kLWGuideWindowSpan)];
            [grid->rulerView setNeedsDisplay:YES];
            LWProgram *p = [self programForChannel:ch atTimestamp:clamped];
            [self selectChannelAtIndex:row program:p timestamp:clamped];
        }
        return;
    }
    if (k == NSHomeFunctionKey) {
        [grid jumpToNow:nil];
        return;
    }
    if (k == '\r' || k == '\003') {
        if (![event isARepeat]) [grid->controller playChannel:ch];
        return;
    }
    [super keyDown:event];
}

- (void)drawRect:(NSRect)dirty {
    if (!grid) return;
    LMPalette p = LMPaletteCurrent();
    NSRect b = [self bounds];
    [LMRawColor(p.canvas) setFill];
    NSRectFill(dirty);

    NSUInteger count = [grid->channels count];
    if (!count) {
        NSString *title = nil, *hint = nil;
        [grid->controller explainNoChannels:&title hint:&hint];
        NSRect r = NSInsetRect([self visibleRect], LMSpace4, LMSpace4);
        LMDrawLabel(title, NSMakeRect(NSMinX(r), NSMinY(r), NSWidth(r), 22.0),
            LMFont(LMTypeBodySize, YES), LMRawColor(p.ink));
        LMDrawLabel(hint, NSMakeRect(NSMinX(r), NSMinY(r) + 26.0, NSWidth(r), 20.0),
            LMFont(LMTypeLabelSize, NO), LMRawColor(p.mutedStrong));
        return;
    }

    CGFloat colW = [grid channelColumnWidthForWidth:NSWidth(b)];
    CGFloat timelineW = MAX(1.0, NSWidth(b) - colW);
    NSTimeInterval wStart = grid->windowStart;
    NSTimeInterval wEnd = wStart + kLWGuideWindowSpan;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    LWChannel *playing = [grid->controller playingChannel];
    BOOL focused = ([[self window] firstResponder] == self && [[self window] isKeyWindow]);

    NSInteger firstRow = MAX(0, (NSInteger)floor(NSMinY(dirty) / kLWGuideRowHeight));
    NSInteger lastRow = MIN((NSInteger)count - 1, (NSInteger)ceil(NSMaxY(dirty) / kLWGuideRowHeight));
    BOOL rtl = LMViewIsRTL(self);

    for (NSInteger rIdx = firstRow; rIdx <= lastRow; rIdx++) {
        NSUInteger i = (NSUInteger)rIdx;
        NSRect rowRect = NSMakeRect(0.0, i * kLWGuideRowHeight, NSWidth(b), kLWGuideRowHeight);
        if (!NSIntersectsRect(dirty, rowRect)) continue;

        LWChannel *ch = [grid->channels objectAtIndex:i];
        BOOL rowSelected = [[ch channelId] isEqualToString:grid->selectedChannelId];
        BOOL isPlaying = playing && [[playing channelId] isEqualToString:[ch channelId]] &&
                         ([grid->controller->engine isPlaying] || [grid->controller->engine isConnecting] || [grid->controller->engine isPaused]);
        BOOL isFav = [grid->controller->library isFavoriteChannelId:[ch channelId]];
        BOOL showTune = !isPlaying && (rowSelected || i == hoverRow);

        // Leading channel column background
        unsigned colBg = rowSelected ? p.accentSoft : ((i == hoverRow) ? LMMixHex(p.sidebarBg, p.ink, LMOpacityHover) : p.sidebarBg);
        [LMRawColor(colBg) setFill];
        NSRect colRect = NSMakeRect(0.0, NSMinY(rowRect), colW, kLWGuideRowHeight);
        NSRectFill(colRect);

        // Active playing indicator triangle or channel number
        CGFloat x = LMSpace2;
        if (isPlaying) {
            LMDrawIcon(LMIconPlay, NSMakeRect(x, NSMinY(rowRect) + 14.0, 16.0, 16.0),
                LMRawColor(p.accentText), rtl);
            x += 20.0;
        } else if ([[ch channelNumber] length]) {
            LMDrawLabel([ch channelNumber],
                NSMakeRect(x, NSMinY(rowRect) + 13.0, 26.0, 18.0),
                LMFont(LMTypeCaptionSize, YES), LMRawColor(p.mutedStrong));
            x += 28.0;
        }

        NSRect starRect = [self starRectForRow:i colWidth:colW];
        NSRect tuneRect = [self tuneRectForRow:i colWidth:colW];
        CGFloat trailingEdge = showTune ? NSMinX(tuneRect) : NSMinX(starRect);
        CGFloat nameW = MAX(10.0, trailingEdge - x - LMSpace1);
        NSString *language = [ch shortLanguage];
        LMDrawLabel([ch name] ?: @"Channel",
            NSMakeRect(x, NSMinY(rowRect) + (language ? 4.0 : 12.0), nameW, 20.0),
            LMFont(LMTypeLabelSize, rowSelected || isPlaying),
            LMRawColor(rowSelected ? p.accentText : p.ink));
        if (language) {
            LMDrawLabel(language, NSMakeRect(x, NSMinY(rowRect) + 23.0, nameW, 16.0),
                LMFont(LMTypeCaptionSize, NO), LMRawColor(p.mutedStrong));
        }

        if (showTune) {
            NSBezierPath *tp = [NSBezierPath bezierPathWithRoundedRect:tuneRect xRadius:6.0 yRadius:6.0];
            [LMRawColor(p.accentFill) setFill];
            [tp fill];
            LMDrawIcon(LMIconPlay, NSInsetRect(tuneRect, 4.0, 4.0), [NSColor whiteColor], rtl);
        }

        LMDrawStar(NSInsetRect(starRect, 2.0, 2.0), isFav, p, colBg);

        // Row bottom rule & vertical channel divider
        [LMRawColor(p.border) setFill];
        NSRectFill(NSMakeRect(colW - 1.0, NSMinY(rowRect), 1.0, kLWGuideRowHeight));
        NSRectFill(NSMakeRect(0.0, NSMaxY(rowRect) - 1.0, NSWidth(b), 1.0));

        // Timeline programs
        NSArray *progs = [grid->controller->library programsForChannel:ch from:wStart to:wEnd];
        if (![progs count]) {
            NSRect emptyCell = NSMakeRect(colW + 4.0, NSMinY(rowRect) + 3.0, MAX(1.0, timelineW - 8.0), kLWGuideRowHeight - 7.0);
            [LMRawColor(p.windowBg) setFill];
            [[NSBezierPath bezierPathWithRoundedRect:emptyCell xRadius:LMRadiusSelection yRadius:LMRadiusSelection] fill];
            LMDrawLabel(@"No program information",
                NSInsetRect(emptyCell, LMSpace2, 9.0),
                LMFont(LMTypeCaptionSize, NO), LMRawColor(p.muted));
            continue;
        }

        NSTimeInterval cursor = wStart;
        for (LWProgram *prog in progs) {
            NSTimeInterval s = MAX(wStart, [prog startTimestamp]);
            NSTimeInterval e = MIN(wEnd, [prog stopTimestamp]);
            if (e <= s) continue;

            if (s > cursor) {
                CGFloat gx0 = colW + ((cursor - wStart) / kLWGuideWindowSpan) * timelineW;
                CGFloat gx1 = colW + ((s - wStart) / kLWGuideWindowSpan) * timelineW;
                if (gx1 - gx0 > 130.0) {
                    LMDrawLabel(@"No program information",
                        NSMakeRect(gx0 + LMSpace2, NSMinY(rowRect) + 14.0, gx1 - gx0 - LMSpace4, 16.0),
                        LMFont(LMTypeCaptionSize, NO), LMRawColor(p.muted));
                }
            }
            cursor = MAX(cursor, e);

            CGFloat px0 = round(colW + ((s - wStart) / kLWGuideWindowSpan) * timelineW) + 1.0;
            CGFloat px1 = round(colW + ((e - wStart) / kLWGuideWindowSpan) * timelineW) - 1.0;
            CGFloat pw = MAX(6.0, px1 - px0);
            NSRect cellRect = NSMakeRect(px0, NSMinY(rowRect) + 2.0, pw, kLWGuideRowHeight - 5.0);

            BOOL cellSelected = rowSelected && grid->selectedProgram &&
                ([grid->selectedProgram isEqual:prog] ||
                 ([[grid->selectedProgram title] isEqualToString:[prog title]] &&
                  [grid->selectedProgram startTimestamp] == [prog startTimestamp]));
            BOOL airing = [prog isAiringAt:now];

            unsigned fillHex = cellSelected ? p.accentSoft :
                (airing ? LMMixHex(p.controlBg, p.accentFill, p.dark ? 0.16 : 0.08) : p.controlBg);
            unsigned borderHex = cellSelected ? (focused ? p.accentFocus : p.accentBorder) :
                (airing ? p.accentBorder : p.border);
            CGFloat strokeW = cellSelected ? LMStrokeFocus : LMStrokeRule;

            NSBezierPath *cellPath = [NSBezierPath bezierPathWithRoundedRect:cellRect
                                                                    xRadius:LMRadiusSelection
                                                                    yRadius:LMRadiusSelection];
            [LMRawColor(fillHex) setFill];
            [cellPath fill];
            [LMRawColor(borderHex) setStroke];
            [cellPath setLineWidth:strokeW];
            [cellPath stroke];

            if (pw >= 32.0) {
                LMDrawLabel([prog title] ?: @"Program",
                    NSMakeRect(px0 + LMSpace2, NSMinY(cellRect) + 2.0, pw - LMSpace4, 20.0),
                    LMFont(LMTypeBodySize, YES),
                    LMRawColor(cellSelected ? p.accentText : p.ink));
                if (pw >= 84.0) {
                    NSString *sub = [[prog category] length]
                        ? [NSString stringWithFormat:@"%@ · %@", [prog formattedTimeRange], [prog category]]
                        : [prog formattedTimeRange];
                    LMDrawLabel(sub ?: @"",
                        NSMakeRect(px0 + LMSpace2, NSMinY(cellRect) + 21.0, pw - LMSpace4, 16.0),
                        LMFont(LMTypeCaptionSize, NO),
                        LMRawColor(p.mutedStrong));
                }
            }
        }
    }

    // Crisp vertical accent Now line
    if (now >= wStart && now <= wEnd) {
        CGFloat nx = round(colW + ((now - wStart) / kLWGuideWindowSpan) * timelineW);
        [LMRawColor(p.accentText) setFill];
        NSRectFill(NSMakeRect(nx - 1.0, NSMinY(dirty), 2.0, NSHeight(dirty)));
    }
}
@end

@implementation LWGuideDetailStripView
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    if (!grid) return;
    LMPalette p = LMPaletteCurrent();
    NSRect b = [self bounds];
    [LMRawColor(p.windowBg) setFill];
    NSRectFill(b);
    [LMRawColor(p.border) setFill];
    NSRectFill(NSMakeRect(0.0, 0.0, NSWidth(b), 1.0));

    LWChannel *ch = [grid selectedChannel];
    LWProgram *prog = [grid selectedProgram];
    if (!ch) {
        LMDrawLabel(@"Select a channel or program to inspect details.",
            NSInsetRect(b, LMSpace4, LMSpace4),
            LMFont(LMTypeLabelSize, NO), LMRawColor(p.muted));
        return;
    }

    CGFloat x = LMSpace4;
    CGFloat w = MAX(40.0, NSWidth(b) - 2.0 * LMSpace4);
    BOOL tight = (NSHeight(b) < 62.0);
    if (!prog) {
        LMDrawLabel(LWChannelAndLanguage(ch),
            NSMakeRect(x, tight ? 6.0 : 12.0, w, 20.0),
            LMFont(LMTypeBodySize, YES), LMRawColor(p.ink));
        LMDrawLabel(@"No program information available for this time slot.",
            NSMakeRect(x, tight ? 27.0 : 38.0, w, 18.0),
            LMFont(LMTypeLabelSize, NO), LMRawColor(p.muted));
        return;
    }

    // Line 1: Title + category chip + channel name + time range
    NSString *title = [prog title] ?: @"Program";
    NSString *meta = [NSString stringWithFormat:@"%@ · %@", LWChannelAndLanguage(ch), [prog formattedTimeRange] ?: @""];
    NSString *cat = [prog category];
    CGFloat trailingReserve = 0.0;
    NSDictionary *metaAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(LMTypeCaptionSize, NO), NSFontAttributeName, nil];
    CGFloat metaW = MIN(w * 0.45, ceil([meta sizeWithAttributes:metaAttrs].width) + 4.0);
    trailingReserve += metaW;
    CGFloat chipW = 0.0;
    if ([cat length]) {
        NSDictionary *catAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(LMTypeCaptionSize, YES), NSFontAttributeName, nil];
        chipW = MIN(160.0, ceil([cat sizeWithAttributes:catAttrs].width) + 20.0);
        trailingReserve += chipW + LMSpace2;
    }

    CGFloat topY = tight ? 5.0 : 10.0;
    LMDrawLabel(title, NSMakeRect(x, topY, MAX(40.0, w - trailingReserve - LMSpace2), 20.0),
        LMFont(LMTypeBodySize, YES), LMRawColor(p.ink));

    CGFloat rx = NSWidth(b) - LMSpace4 - metaW;
    LMDrawLabel(meta, NSMakeRect(rx, topY + 2.0, metaW, 18.0),
        LMFont(LMTypeCaptionSize, NO), LMRawColor(p.mutedStrong));

    if (chipW > 0.0) {
        NSRect chipRect = NSMakeRect(rx - chipW - LMSpace2, topY, chipW, 20.0);
        [LMRawColor(p.accentSoft) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:chipRect xRadius:LMRadiusSelection yRadius:LMRadiusSelection] fill];
        LMDrawLabel(cat, NSMakeRect(NSMinX(chipRect) + 8.0, topY + 2.0, chipW - 16.0, 16.0),
            LMFont(LMTypeCaptionSize, YES), LMRawColor(p.accentText));
    }

    // Line 2-3: Synopsis (1 line when tight, up to 2 wrapped lines otherwise)
    NSString *syn = [[prog synopsis] length] ? [prog synopsis] : ([prog subtitle] ?: @"");
    CGFloat synY = tight ? 27.0 : 34.0;
    CGFloat synH = tight ? 18.0 : 34.0;
    if ([syn length]) {
        NSMutableParagraphStyle *para = [[[NSMutableParagraphStyle alloc] init] autorelease];
        [para setLineBreakMode:NSLineBreakByTruncatingTail];
        NSDictionary *synAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(LMTypeCaptionSize, NO), NSFontAttributeName,
            LMRawColor(p.mutedStrong), NSForegroundColorAttributeName,
            para, NSParagraphStyleAttributeName, nil];
        [syn drawInRect:NSMakeRect(x, synY, w, synH) withAttributes:synAttrs];
    } else {
        LMDrawLabel(@"No synopsis provided.", NSMakeRect(x, synY, w, 18.0),
            LMFont(LMTypeCaptionSize, NO), LMRawColor(p.muted));
    }
}
@end

@implementation LWGuideGridView
- (BOOL)isFlipped { return YES; }

- (id)initWithFrame:(NSRect)frame controller:(LWWatchController *)ctrl {
    if ((self = [super initWithFrame:frame])) {
        controller = ctrl;
        NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
        windowStart = LWGuideDefaultNowStart(now);
        targetTimestamp = now;

        rangeLabel = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
        [rangeLabel setEditable:NO];
        [rangeLabel setSelectable:NO];
        [rangeLabel setBezeled:NO];
        [rangeLabel setDrawsBackground:NO];
        [rangeLabel setFont:LMFont(LMTypeLabelSize, YES)];
        [self addSubview:rangeLabel];

        prevHourBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [prevHourBtn setTarget:self];
        [prevHourBtn setAction:@selector(shiftEarlier:)];
        [prevHourBtn setOutlined:YES];
        [self addSubview:prevHourBtn];

        nowBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [nowBtn setTarget:self];
        [nowBtn setAction:@selector(jumpToNow:)];
        [nowBtn setOutlined:YES];
        [self addSubview:nowBtn];

        nextHourBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [nextHourBtn setTarget:self];
        [nextHourBtn setAction:@selector(shiftLater:)];
        [nextHourBtn setOutlined:YES];
        [self addSubview:nextHourBtn];

        watchBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [watchBtn setTarget:self];
        [watchBtn setAction:@selector(watchSelectedChannel:)];
        [watchBtn setPrimary:YES];
        [self addSubview:watchBtn];

        recordBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [recordBtn setTarget:self];
        [recordBtn setAction:@selector(recordSelectedChannel:)];
        [recordBtn setOutlined:YES];
        [self addSubview:recordBtn];

        rulerView = [[[LWGuideRulerView alloc] initWithFrame:NSZeroRect] autorelease];
        rulerView->grid = self;
        [self addSubview:rulerView];

        canvasView = [[[LWGuideCanvasView alloc] initWithFrame:NSZeroRect] autorelease];
        canvasView->grid = self;

        scrollView = [[[LMScrollView alloc] initWithFrame:NSZeroRect] autorelease];
        [scrollView setBorderType:NSNoBorder];
        [scrollView setHasVerticalScroller:YES];
        [scrollView setDrawsBackground:NO];
        [scrollView setDocumentView:canvasView];
        [self addSubview:scrollView];

        detailView = [[[LWGuideDetailStripView alloc] initWithFrame:NSZeroRect] autorelease];
        detailView->grid = self;
        [self addSubview:detailView];

        [self refreshTheme];
    }
    return self;
}

- (void)dealloc {
    [channels release];
    [selectedChannelId release];
    [selectedProgram release];
    [super dealloc];
}

- (CGFloat)channelColumnWidthForWidth:(CGFloat)totalWidth {
    return totalWidth < 480.0 ? 124.0 : 176.0;
}

- (LWChannel *)selectedChannel {
    for (LWChannel *ch in channels) {
        if ([[ch channelId] isEqualToString:selectedChannelId]) return ch;
    }
    return [channels count] ? [channels objectAtIndex:0] : nil;
}

- (LWProgram *)selectedProgram {
    return selectedProgram;
}

- (void)refreshTheme {
    LMPalette p = LMPaletteCurrent();
    [rangeLabel setTextColor:LMRawColor(p.ink)];
    [rangeLabel setStringValue:LWGuideFormatRangeLabel(windowStart, windowStart + kLWGuideWindowSpan)];
    [prevHourBtn configure:@"Previous hour" label:@"Earlier" selected:NO palette:p];
    [nowBtn configure:@"Jump to current time" label:@"Now" selected:NO palette:p];
    [nextHourBtn configure:@"Next hour" label:@"Later" selected:NO palette:p];
    [watchBtn configure:@"Watch selected channel" label:@"Watch Channel" selected:NO palette:p];
    [recordBtn configure:@"Record selected channel" label:@"Record Live" selected:NO palette:p];
    [rulerView setNeedsDisplay:YES];
    [canvasView setNeedsDisplay:YES];
    [detailView setNeedsDisplay:YES];
    [self layoutSubviews];
    [self setNeedsDisplay:YES];
}

- (void)layoutSubviews {
    NSRect b = [self bounds];
    CGFloat w = NSWidth(b);
    CGFloat h = NSHeight(b);
    BOOL compact = (w < (hasLanguages ? 840.0 : 640.0));
    languageRect = NSZeroRect;
    CGFloat topBarH = compact ? 72.0 : kLWGuideTopBarHeight;

    [watchBtn setTitle:(w < 420.0) ? @"Watch" : @"Watch Channel"];
    [recordBtn setTitle:(w < 420.0) ? @"Record" : @"Record Live"];
    // Too narrow for the words, so the buttons show arrows. What they say aloud stays the same.
    BOOL arrows = (w < 480.0);
    [prevHourBtn setTitle:arrows ? @"" : @"Earlier"];
    [prevHourBtn setIcon:arrows ? LMIconBack : -1];
    [nextHourBtn setTitle:arrows ? @"" : @"Later"];
    [nextHourBtn setIcon:arrows ? LMIconForward : -1];

    if (compact) {
        CGFloat languageW = hasLanguages ? MIN(kLWLanguageWidth, floor(w * 0.42)) : 0.0;
        if (hasLanguages) languageRect = NSMakeRect(w - LMSpace2 - languageW, 2.0, languageW, kLWLanguageHeight);
        [rangeLabel setFrame:NSMakeRect(LMSpace3, 6.0, MAX(40.0, w - 2.0 * LMSpace3 - languageW), 22.0)];
        CGFloat y2 = 34.0;
        CGFloat x = LMSpace2;
        CGFloat earlierW = arrows ? 34.0 : 72.0;
        CGFloat laterW = arrows ? 34.0 : 60.0;
        [prevHourBtn setFrame:NSMakeRect(x, y2, earlierW, 30.0)]; x += earlierW + LMSpace1;
        [nowBtn setFrame:NSMakeRect(x, y2, 46.0, 30.0)]; x += 46.0 + LMSpace1;
        [nextHourBtn setFrame:NSMakeRect(x, y2, laterW, 30.0)]; x += laterW + LMSpace1;
        CGFloat recW = (w < 420.0) ? 68.0 : 96.0;
        CGFloat watchW = (w < 420.0) ? 68.0 : 122.0;
        [recordBtn setFrame:NSMakeRect(MAX(x + watchW + LMSpace1, w - LMSpace2 - recW), y2, recW, 30.0)];
        [watchBtn setFrame:NSMakeRect(NSMinX([recordBtn frame]) - LMSpace1 - watchW, y2, watchW, 30.0)];
    } else {
        CGFloat recW = 104.0;
        CGFloat watchW = 132.0;
        CGFloat rx = w - LMSpace3 - recW;
        [recordBtn setFrame:NSMakeRect(rx, 4.0, recW, 32.0)];
        rx -= (LMSpace2 + watchW);
        [watchBtn setFrame:NSMakeRect(rx, 4.0, watchW, 32.0)];
        rx -= (LMSpace3 + 64.0);
        [nextHourBtn setFrame:NSMakeRect(rx, 4.0, 64.0, 32.0)];
        rx -= (LMSpace1 + 52.0);
        [nowBtn setFrame:NSMakeRect(rx, 4.0, 52.0, 32.0)];
        rx -= (LMSpace1 + 76.0);
        [prevHourBtn setFrame:NSMakeRect(rx, 4.0, 76.0, 32.0)];
        if (hasLanguages) {
            rx -= (LMSpace3 + kLWLanguageWidth);
            languageRect = NSMakeRect(rx, 5.0, kLWLanguageWidth, kLWLanguageHeight);
        }
        [rangeLabel setFrame:NSMakeRect(LMSpace3, 9.0, MAX(40.0, rx - LMSpace3 - LMSpace2), 22.0)];
    }

    CGFloat rulerY = topBarH;
    [rulerView setFrame:NSMakeRect(0.0, rulerY, w, kLWGuideRulerHeight)];

    CGFloat detailH = (h < 320.0) ? 50.0 : kLWGuideDetailHeight;
    CGFloat detailY = MAX(rulerY + kLWGuideRulerHeight, h - detailH);
    [detailView setFrame:NSMakeRect(0.0, detailY, w, MAX(0.0, h - detailY))];

    CGFloat scrollY = rulerY + kLWGuideRulerHeight;
    CGFloat scrollH = MAX(0.0, detailY - scrollY);
    [scrollView setFrame:NSMakeRect(0.0, scrollY, w, scrollH)];

    CGFloat contentW = [scrollView contentSize].width;
    if (contentW <= 0.0) contentW = w;
    CGFloat contentH = MAX(scrollH, (CGFloat)[channels count] * kLWGuideRowHeight);
    [canvasView setFrameSize:NSMakeSize(contentW, contentH)];
}

- (void)resizeSubviewsWithOldSize:(NSSize)oldSize {
    (void)oldSize;
    [self layoutSubviews];
}

- (void)reloadData {
    NSArray *visible = [controller guideVisibleChannels] ?: [NSArray array];
    [channels release];
    channels = [visible retain];

    if (controller->selectedChannelId) {
        [selectedChannelId release];
        selectedChannelId = [controller->selectedChannelId copy];
    }
    LWChannel *ch = [self selectedChannel];
    if (ch) {
        [selectedChannelId release];
        selectedChannelId = [[ch channelId] copy];
        [selectedProgram release];
        selectedProgram = [[canvasView programForChannel:ch atTimestamp:targetTimestamp] retain];
    } else {
        [selectedChannelId release];
        selectedChannelId = nil;
        [selectedProgram release];
        selectedProgram = nil;
    }

    [watchBtn setEnabled:(ch != nil)];
    [recordBtn setEnabled:(ch != nil)];
    [rangeLabel setStringValue:LWGuideFormatRangeLabel(windowStart, windowStart + kLWGuideWindowSpan)];
    [self layoutSubviews];
    [rulerView setNeedsDisplay:YES];
    [canvasView setNeedsDisplay:YES];
    [detailView setNeedsDisplay:YES];
}

- (void)jumpToNow:(id)sender {
    (void)sender;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    windowStart = LWGuideDefaultNowStart(now);
    targetTimestamp = now;
    [self reloadData];
}

- (void)shiftEarlier:(id)sender {
    (void)sender;
    windowStart -= 3600.0;
    targetTimestamp = MAX(windowStart, MIN(windowStart + kLWGuideWindowSpan - 1.0, targetTimestamp - 3600.0));
    [self reloadData];
}

- (void)shiftLater:(id)sender {
    (void)sender;
    windowStart += 3600.0;
    targetTimestamp = MAX(windowStart, MIN(windowStart + kLWGuideWindowSpan - 1.0, targetTimestamp + 3600.0));
    [self reloadData];
}

- (void)watchSelectedChannel:(id)sender {
    (void)sender;
    LWChannel *ch = [self selectedChannel];
    if (ch) [controller playChannel:ch];
}

- (void)recordSelectedChannel:(id)sender {
    (void)sender;
    LWChannel *ch = [self selectedChannel];
    if (ch) [controller guideRecordChannel:ch program:selectedProgram];
}

- (void)focusGrid {
    [[self window] makeFirstResponder:canvasView];
}

- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    LMPalette p = LMPaletteCurrent();
    [LMRawColor(p.headerBg) setFill];
    NSRectFill(NSMakeRect(0.0, 0.0, NSWidth([self bounds]), NSMinY([rulerView frame])));
    [LMRawColor(p.border) setFill];
    NSRectFill(NSMakeRect(0.0, NSMinY([rulerView frame]) - 1.0, NSWidth([self bounds]), 1.0));
}
@end
