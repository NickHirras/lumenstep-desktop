// SPDX-License-Identifier: GPL-2.0-or-later
#import "LEEditor.h"
#import "LESpeller.h"
#import "../kit/LumenLayout.h"
#import "../kit/LumenTransition.inc"
#import "../kit/LumenUtility.inc"
#import "../kit/LumenForm.inc"
#import "../kit/LumenTabStrip.inc"
#define LUMEN_PRINT_EXTERNAL_PROGRESS 1
#import "../kit/LumenPrint.inc"
#import "../kit/LumenLoad.inc"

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

@interface LELineNumberField : LMBarField
@end

@implementation LELineNumberField
- (int)lumenTextInputPurpose { return LMInputDigits; }
@end

@interface LEEditor (Matches)
- (void)checkMatchPage;
@end
@implementation LEEditor
- (BOOL)offersFormatting {
    return tab && ![Preferences boolForKey:@"NoFormatting"] &&
        ([mode isEqual:@"Markdown"] || (!tab->doc->path && !tab->language && [mode isEqual:@"Plain Text"]));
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
- (NSArray *)selectedCheckboxes {
    NSRange s = tab->selection;
    if (!markdown || s.location < tab->base || NSMaxRange(s) > tab->base + pageLength) return nil;
    s.location -= tab->base;
    NSRange lines = [pageText lineRangeForRange:NSMakeRange(s.location, s.length ? s.length - 1 : 0)];
    NSMutableArray *found = [NSMutableArray array];
    for (NSValue *value in [markdown checkboxes])
        if (NSLocationInRange([value rangeValue].location, lines)) [found addObject:value];
    while (!s.length && [found count] > 1) // The cell the caret is in, or the first after it.
        if ([[found objectAtIndex:1] rangeValue].location <= s.location) [found removeObjectAtIndex:0];
        else [found removeLastObject];
    return found;
}
// One edit, so one Undo. A mixed group is checked first.
- (void)toggleCheckboxes:(NSArray *)boxes {
    if (![boxes count] || loading) return;
    BOOL check = NO;
    for (NSValue *value in boxes)
        check |= [pageText characterAtIndex:[value rangeValue].location + 1] == ' ';
    // Keep to the capital X of a document that uses it.
    BOOL capital = [pageText rangeOfString:@"[X]"].length && ![pageText rangeOfString:@"[x]"].length;
    NSUInteger from = [[boxes objectAtIndex:0] rangeValue].location + 1;
    NSRange edit = NSMakeRange(from, [[boxes lastObject] rangeValue].location + 2 - from);
    NSMutableString *value = [NSMutableString stringWithString:[pageText substringWithRange:edit]];
    for (NSValue *box in boxes) {
        NSUInteger mark = [box rangeValue].location + 1;
        if (!check || [pageText characterAtIndex:mark] == ' ')
            [value replaceCharactersInRange:NSMakeRange(mark - from, 1)
                                 withString:!check ? @" " : capital ? @"X" : @"x"];
    }
    NSRange selection = tab->selection;
    edit.location += tab->base;
    [tab edit:edit with:value];
    tab->selection = selection;
    [self modified];
    [self refresh];
    NSAccessibilityPostNotificationWithUserInfo(text, NSAccessibilityAnnouncementRequestedNotification,
        [NSDictionary dictionaryWithObject:check ? @"Checked" : @"Not checked" forKey:NSAccessibilityAnnouncementKey]);
}
static NSString *lePathSuffix(NSString *dir, NSUInteger depth) {
    NSArray *parts = [[dir stringByAbbreviatingWithTildeInPath] pathComponents];
    NSMutableArray *clean = [NSMutableArray array];
    for (NSString *p in parts) {
        if ([p length] && ![p isEqual:@"/"]) [clean addObject:p];
    }
    if (![clean count]) return [dir length] ? dir : @"/";
    NSUInteger count = MIN(depth, [clean count]);
    NSRange slice = NSMakeRange([clean count] - count, count);
    return [[clean subarrayWithRange:slice] componentsJoinedByString:@"/"];
}

- (NSString *)titleForTab:(LETab *)item {
    NSString *title = [item title];
    NSUInteger ordinal = 1;
    BOOL duplicate = NO;
    BOOL sameNamedPath = NO;
    for (LETab *other in tabs) {
        if (other == item || ![[other title] isEqual:title]) continue;
        if (other->doc == item->doc) return F(@"%@ · View %lu",title,(unsigned long)[tabs indexOfObject:item]+1);
        if (item->doc->path) {
            sameNamedPath = YES;
            continue;
        }
        duplicate = YES;
        if ([other->doc->identity compare:item->doc->identity] == NSOrderedAscending) ordinal++;
    }
    if (sameNamedPath && item->doc->path) {
        NSString *dir = [item->doc->path stringByDeletingLastPathComponent];
        for (NSUInteger depth = 1; depth <= 8; depth++) {
            NSString *candidate = lePathSuffix(dir, depth);
            BOOL collides = NO;
            for (LETab *other in tabs) {
                if (other == item || other->doc == item->doc || !other->doc->path ||
                    ![[other title] isEqual:title]) continue;
                NSString *otherDir = [other->doc->path stringByDeletingLastPathComponent];
                if (![otherDir isEqual:dir] && [lePathSuffix(otherDir, depth) isEqual:candidate]) {
                    collides = YES;
                    break;
                }
            }
            if (!collides) return F(@"%@ · %@", title, candidate);
        }
        return F(@"%@ · %@", title, [dir stringByAbbreviatingWithTildeInPath]);
    }
    return duplicate ? F(@"%@ · %lu",title,(unsigned long)ordinal) : title;
}
- (void)moveTab:(LETab *)item to:(NSUInteger)index {
    if (![tabs containsObject:item] || index >= [tabs count] || [LMReview activeIn:window] || [LMPrintSheet activeIn:window]) return;
    [item retain];
    [tabs removeObjectIdenticalTo:item];
    [tabs insertObject:item atIndex:index];
    [item release];
    pending = YES;
    [strip arrange];
}
- (void)printDocument {
    if (!tab || comparison || [LMReview activeIn:window] || [LMPrintSheet activeIn:window]) return;
    NSString *raw = [NSString stringWithString:(NSString *)tab->doc->buffer ?: @""];
    NSString *docTitle = [self titleForTab:tab];
    LMTextPrintSource *src = nil;
    NSFont *monoFont = LMCodeFont(10.5, NO);
    if ([self showsMarkdownControls]) {
        LMPalette paperPal = LMPaletteForAppearance(LMAppearanceDefault());
        LEMarkdown *md = [[[LEMarkdown alloc] initWithPage:raw zoom:100 palette:paperPal] autorelease];
        NSAttributedString *formatted = [md display];
        NSMutableParagraphStyle *ps = [[[NSMutableParagraphStyle alloc] init] autorelease];
        [ps setLineSpacing:2.0];
        NSDictionary *monoAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            monoFont, NSFontAttributeName,
            LMRawColor(paperPal.ink), NSForegroundColorAttributeName,
            ps, NSParagraphStyleAttributeName, nil];
        NSAttributedString *mono = [[[NSAttributedString alloc] initWithString:raw attributes:monoAttrs] autorelease];
        src = [LMTextPrintSource sourceWithTitle:docTitle attributedText:formatted subtitle:@"Markdown"];
        [src setLayoutManagerClass:[LETableLayout class]];
        [src setAlternateAttributedText:mono
                            optionLabel:@"Format"
                           primaryTitle:@"Formatted Markdown"
                         alternateTitle:@"Markdown Source"
                           defaultIndex:(tab->sourceView ? 1 : 0)];
    } else {
        src = [LMTextPrintSource sourceWithTitle:docTitle
                                       plainText:raw
                                            font:monoFont
                               lineNumbersOption:YES
                              defaultLineNumbers:tab->numbers];
    }
    CGFloat hdr = LMHeaderClass() ? (LMSizeHeader + ([tabs count] > 1 && ![strip isHidden] && NSMinY([strip frame]) >= LMSizeHeader ? LMSizeHeader : 0)) : 0;
    LMPrintSheet *sheet = [LMPrintSheet presentIn:window header:hdr source:src delegate:self];
    if (sheet) {
        CGFloat scale = MAX(1.0, MIN(2.0, [[NSUserDefaults standardUserDefaults] doubleForKey:@"LumenTextScale"]));
        [sheet setTextScale:scale touch:NO rightToLeft:[strip isRTL]];
    }
}

- (void)printSheetDidFinish:(LMPrintSheet *)sheet outcome:(LMPrintOutcome)outcome jobID:(NSInteger)jobID
                destination:(NSString *)destination pdfPath:(NSString *)savedPath {
    if (outcome == LMPrintOutcomeSavedPDF) [self recordFileActivity:savedPath];
}

- (void)updateChrome {
    if (!tab) return;
    if (LMHeaderClass()) {
        [window setDocumentEdited:tab->doc->dirty];
        [window setRepresentedFilename:tab->doc->path ?: @""];
        // Never publish the contents of a scratch document to window-list clients.
        NSString *title = F(@"Editor — %@",[tab->doc->path lastPathComponent] ?: @"Untitled");
        if (![title isEqual:[window title]]) [window setTitle:title];
    }
    [strip arrange];
    [status arrange];
}
- (CGFloat)barStartY {
    CGFloat top = LMHeaderClass() ? LMSizeHeader : 0;
    BOOL multiple = [tabs count] > 1;
    BOOL separate = multiple && LMHeaderClass() && ![strip isHidden] && NSMinY([strip frame]) >= LMSizeHeader;
    CGFloat minHeader = LMTabStripHeaderMinimum([tabs count],
        [strip pinnedStripTrailingWidthForCount:[tabs count]], 1.0, separate);
    CGFloat extra = LMLayoutHeaderStrip(surface,strip,multiple,top,LMSpace8,minHeader);
    if (multiple && extra == 0 && LMHeaderClass() && ![strip isHidden]) {
        NSRect f = [strip frame];
        [strip setFrame:NSMakeRect(NSMinX(f), 0, NSWidth(f), LMSizeHeader)];
    }
    [strip syncTabFadeSurface];
    return top + extra;
}
- (void)applyDisclosuresFromTop:(CGFloat)top width:(CGFloat)w height:(CGFloat)h
                           left:(CGFloat)left rtl:(BOOL)rtl {
    BOOL shows = [self showsMarkdownControls];
    CGFloat mdEdge = [toolbarReveal height];
    [toolbarClip setHidden:!shows && mdEdge == 0];
    [toolbar setHidden:[toolbarClip isHidden]];
    [toolbarClip setFrame:NSMakeRect(0, top, w, mdEdge)];
    [toolbar setFrame:NSMakeRect(0, 0, w, MAX(LMSizeTouchTarget, mdEdge))];
    [toolbarClip setBoundsOrigin:NSMakePoint(0, mdEdge < LMSizeTouchTarget ? (LMSizeTouchTarget - mdEdge) : 0)];
    top += mdEdge;

    CGFloat findRows = (showFind ? (replacing && !jumping) : (lastReplacing && !lastJumping)) ? 2 : 1;
    CGFloat naturalFind = LMSizeTouchTarget * findRows;
    CGFloat findEdge = [reveal height];
    [findClip setHidden:!showFind && findEdge == 0];
    [find setHidden:[findClip isHidden]];
    [findClip setFrame:NSMakeRect(0, top, w, findEdge)];
    [find setFrame:NSMakeRect(0, 0, w, MAX(naturalFind, findEdge))];
    [findClip setBoundsOrigin:NSMakePoint(0, findEdge < LMSizeTouchTarget ? (LMSizeTouchTarget - findEdge) : 0)];
    top += findEdge;

    [status setFrame:NSMakeRect(0, h - LMSizeRow, w, LMSizeRow)];
    BOOL large = tab && [tab->doc->buffer length] > PageSize;
    CGFloat right = large ? [NSScroller scrollerWidth] : 0;
    [overview setHidden:!large];
    [scroll setHasVerticalScroller:!large];
    CGFloat workHeight = MAX(1, h - top - LMSizeRow);
    NSRect fullBounds = [surface bounds];
    [overview setFrame:LMLogicalRect(fullBounds, NSMakeRect(w - right, top, [NSScroller scrollerWidth], workHeight), rtl)];
    [gutter setHidden:left <= 0];
    [gutter setFrame:LMLogicalRect(fullBounds, NSMakeRect(0, top, left, workHeight), rtl)];
    [scroll setFrame:LMLogicalRect(fullBounds, NSMakeRect(left, top, MAX(1, w - left - right), workHeight), rtl)];
    [toolbar setNeedsDisplay:YES];
    [find setNeedsDisplay:YES];
    [gutter setNeedsDisplay:YES];
}
- (void)transition:(LMTransition *)change layoutAtProgress:(CGFloat)progress {
    if (!scroll || !tab || comparison) return;
    CGFloat w = NSWidth([surface bounds]), h = NSHeight([surface bounds]);
    CGFloat left = tab && tab->numbers && !markdown
        ? MAX(LMSpace9, LMSpace5 + 10 * [F(@"%lu", (unsigned long)[tab->doc->buffer lineCount]) length]) : 0;
    [self applyDisclosuresFromTop:[self barStartY] width:w height:h left:left rtl:[surface isRTL]];
}
- (void)retireCollapsingFocus:(BOOL)shows {
    NSResponder *focus = [window firstResponder];
    if (![focus isKindOfClass:[NSView class]]) return;
    NSView *focusedView = (NSView *)focus;
    if (!shows && toolbar && [focusedView isDescendantOf:toolbar]) {
        [window makeFirstResponder:showFind ? (NSResponder *)(jumping ? jump : query) : (NSResponder *)text];
        return;
    }
    BOOL inFind = (find && [focusedView isDescendantOf:find]) ||
        [query currentEditor] == focus || [replacement currentEditor] == focus || [jump currentEditor] == focus;
    if (!showFind && inFind) {
        [window makeFirstResponder:text];
        return;
    }
    if (showFind && (!replacing || jumping)) {
        BOOL onRow2 = (focus == replacement || [replacement currentEditor] == focus);
        if (!onRow2 && [focus isKindOfClass:[LMBarButton class]]) {
            NSString *cmd = [(LMBarButton *)focus command];
            onRow2 = [cmd isEqual:@"Replace"] || [cmd isEqual:@"Replace All"];
        }
        if (onRow2) [window makeFirstResponder:jumping ? jump : query];
    }
}
- (void)layout {
    if (!scroll || comparison) return;
    CGFloat w = NSWidth([surface bounds]), h = NSHeight([surface bounds]);
    BOOL rtl = [surface isRTL];
    CGFloat left = tab && tab->numbers && !markdown
        ? MAX(LMSpace9, LMSpace5 + 10 * [F(@"%lu", (unsigned long)[tab->doc->buffer lineCount]) length]) : 0;
    CGFloat top = [self barStartY];
    BOOL shows = [self showsMarkdownControls];
    if (showFind) {
        lastReplacing = replacing;
        lastJumping = jumping;
    }
    [self retireCollapsingFocus:shows];
    BOOL canAnimate = [window isVisible] && !inResize && !suppressMotion && !LMReducedMotion();
    [toolbarClip setAcceptingInput:shows];
    [toolbarReveal setHeight:shows ? LMSizeTouchTarget : 0 animated:canAnimate];
    CGFloat findHeight = !showFind ? 0 : LMSizeTouchTarget * (replacing && !jumping ? 2 : 1);
    [findClip setAcceptingInput:showFind];
    [reveal setHeight:findHeight animated:canAnimate];
    [self applyDisclosuresFromTop:top width:w height:h left:left rtl:rtl];
    if (tab) {
        NSSize size = [scroll contentSize];
        CGFloat inset = LMSpace3;
        if (markdown && tab->wrap) {
            NSString *sample = NSLocalizedString(@"The wind was light and the lake was calm by morning.",nil);
            CGFloat measure = LMReadingWidth(size.width,LMFont(16.*tab->zoom/100.,NO),sample);
            inset = MAX(w < LMLayoutDetailMin ? LMLayoutCompactInset : LMLayoutPageInset,
                        floor((size.width-measure)/2));
        }
        [text setMinSize:size];
        [text setTextContainerInset:NSMakeSize(inset,markdown ? LMSpace6 : LMSpace4)];
        if (tab->wrap) [[text textContainer] setContainerSize:NSMakeSize(MAX(1,size.width-2*inset),10000000)];
    }
    [find arrange];
    [toolbar arrange];
    [self updateChrome];
}
- (void)build {
    if (!root) {
        root = front = self;
        windows = [NSMutableArray new];
    }
    [root->windows addObject:self];
    windowID = [[[NSUUID UUID] UUIDString] copy];
    tabs = [NSMutableArray new];
    flags = LEWrap;
    queue = [NSOperationQueue new];
    [queue setMaxConcurrentOperationCount:1];
    window = [[LEWindow alloc] initWithContentRect:NSMakeRect(0, 0, 960, 670)
                                         styleMask:NSTitledWindowMask | NSClosableWindowMask |
                                                   NSMiniaturizableWindowMask | NSResizableWindowMask
                                           backing:NSBackingStoreBuffered
                                             defer:NO];
    [window setTitle:@"Editor"];
    [window setReleasedWhenClosed:NO];
    [window setAcceptsMouseMovedEvents:YES];
    surface = panel(self, nil);
    [window setContentView:surface];
    [surface setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    strip = panel(self, surface);
    status = panel(self, surface);
    gutter = panel(self, surface);
    toolbarReveal = [[LMDisclosure alloc] initWithLayoutDelegate:self];
    toolbarClip = [[[LMRevealView alloc] initWithFrame:NSZeroRect] autorelease];
    [surface addSubview:toolbarClip];
    toolbar = panel(self, toolbarClip);
    reveal = [[LMDisclosure alloc] initWithLayoutDelegate:self];
    findClip = [[[LMRevealView alloc] initWithFrame:NSZeroRect] autorelease];
    [surface addSubview:findClip];
    find = panel(self, findClip);
    searchProgress = [[[LMLoadingIndicator alloc] initWithFrame:NSMakeRect(0, 0, LMSizeLoading, LMSizeLoading)] autorelease];
    [searchProgress setLabel:@"Searching"];
    [searchProgress setActive:NO];
    [find addSubview:searchProgress];
    query = [[[LMBarField alloc] initWithFrame:NSZeroRect] autorelease];
    replacement = [[[LMBarField alloc] initWithFrame:NSZeroRect] autorelease];
    jump = [[[LELineNumberField alloc] initWithFrame:NSZeroRect] autorelease];
    [jump setToolTip:@"Go to line"];
    [query setToolTip:@"Find in document"];
    [replacement setToolTip:@"Replace with"];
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
    scroll = [[[LMScrollView alloc] initWithFrame:NSMakeRect(0, 0, 700, 500)] autorelease];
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
    if (root == self) [self menus];
    [LMHeaderClass() attachTo:surface title:@"Editor"];
    [window setContentMinSize:NSMakeSize(LMLayoutCompactMin,LMLayoutCompactMin)];
    [window center];
    [[scroll contentView] setPostsBoundsChangedNotifications:YES];
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self selector:@selector(scrolled:)
               name:NSViewBoundsDidChangeNotification object:[scroll contentView]];
    [nc addObserver:self selector:@selector(theme:)
               name:LMAppearanceDidChangeNotification object:nil];
    [nc addObserver:self selector:@selector(theme:)
               name:@"GSThemeDidActivateNotification" object:nil];
    [nc addObserver:self selector:@selector(theme:)
               name:NSSystemColorsDidChangeNotification object:nil];
}
- (void)go:(id)sender {
    [find acknowledge:@"Go"];
    [self command:@"Go"];
}
- (void)next:(id)sender {
    BOOL backwards = ([[NSApp currentEvent] modifierFlags] & NSShiftKeyMask) != 0;
    [find acknowledge:backwards ? @"Previous" : @"Next"];
    [self search:backwards ? @"Previous" : @"Next"];
}
- (void)replace:(id)sender {
    [find acknowledge:@"Replace"];
    [self search:@"Replace"];
}
- (void)refreshPalette {
    LMAppearance a = LMAppearanceRefresh();
    NSString *theme = [Preferences stringForKey:@"LumenApplicationAppearance"];
    if ([theme isEqual:@"Dark"] || [theme isEqual:@"Light"]) a.dark = [theme isEqual:@"Dark"];
    palette = LMPaletteForAppearance(a);
}
- (void)theme:(id)sender {
    [self refreshPalette];
    if (comparison) {
        [comparison refreshAppearance];
        [surface setNeedsDisplay:YES];
    } else if (tab && !loading) {
        [self refresh];
    }
}
- (void)clearSearchActivity {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(revealSearchProgress) object:nil];
    searchPending = NO;
    if (showSearchProgress || (searchProgress && ![searchProgress isHidden])) {
        showSearchProgress = NO;
        [searchProgress setActive:NO];
        [find arrange];
        [status arrange];
    }
}
- (void)revealSearchProgress {
    if (!showFind || jumping || (!searchPending && !busy)) return;
    showSearchProgress = YES;
    [find arrange];
    [status arrange];
}
- (void)message:(NSString *)value {
    [notice release];
    notice = [value copy];
    [status arrange];
    [find arrange];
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
    NSUInteger line = [tab->doc->buffer lineAt:tab->base + visible.location];
    [store beginEditing];
    while (line < [tab->doc->buffer lineCount]) {
        NSUInteger start = [tab->doc->buffer startOfLine:line++];
        if (start < tab->base) continue;
        NSUInteger i = start - tab->base;
        if (i >= NSMaxRange(visible)) break;
        NSUInteger end = MIN([s length], [tab->doc->buffer startOfLine:line] - tab->base);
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
        [self browse:(NSUInteger)([sender doubleValue] * [tab->doc->buffer length])];
    } else {
        CGFloat step = (part == NSScrollerIncrementLine || part == NSScrollerDecrementLine)
                           ? [[text font] pointSize] * 1.25
                           : NSHeight([text visibleRect]) * .9;
        if (part == NSScrollerDecrementPage || part == NSScrollerDecrementLine) step = -step;
        NSPoint pt = [text visibleRect].origin;
        if (step < 0 && pt.y <= 0 && tab->base)
            [self browse:tab->base - 1];
        else if (step > 0 && NSMaxY([text visibleRect]) >= NSHeight([text bounds]) - 1 &&
                 tab->base + pageLength < [tab->doc->buffer length])
            [self browse:tab->base + pageLength];
        else
            [text scrollPoint:NSMakePoint(pt.x, MAX(0, pt.y + step))];
    }
}
- (void)scrolled:(NSNotification *)note {
    if (loading || !tab) return;
    tab->scroll = [text visibleRect].origin;
    // Track the character under the leading edge, including partially visible lines.
    tab->anchored = NO;
    if (tab->scroll.y > 0 && [[text string] length]) {
        NSPoint point = [text textContainerOrigin];
        NSLayoutManager *manager = [text layoutManager];
        NSUInteger glyph = [manager glyphIndexForPoint:NSMakePoint(0,MAX(0,tab->scroll.y-point.y))
            inTextContainer:[text textContainer]];
        if (glyph < [manager numberOfGlyphs]) {
            NSUInteger offset = [manager characterIndexForGlyphAtIndex:glyph];
            tab->viewportAnchor = [self documentRange:NSMakeRange(offset,0)].location;
            tab->viewportInset = tab->scroll.y-NSMinY([text lineRectAt:offset]);
            tab->anchored = YES;
        }
    }
    pending = YES;
    if (![overview isHidden]) {
        CGFloat height = MAX(1, NSHeight([text bounds])), n = MAX(1, [tab->doc->buffer length]);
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
    if (NSMaxRange(s) > [tab->doc->buffer length]) return;
    if (tab->selection.length > pageLength && tab->selection.location == s.location &&
        NSMaxRange(s) == tab->base + pageLength)
        return;
    detached = NO;
    tab->selection = s;
    pending = YES;
    [text setNeedsDisplay:YES];
    [gutter setNeedsDisplay:YES];
    [status arrange];
}
- (void)style {
    [self refreshPalette];
    [mode release];
    mode = [(tab->language ?: LEDetect(tab->doc->path, tab->doc->buffer)) copy];
    [markdown release];
    markdown = nil;
    if (!tab->sourceView && [self showsMarkdownControls])
        markdown = [[LEMarkdown alloc] initWithPage:pageText zoom:tab->zoom palette:palette];
    [scroll setHasHorizontalScroller:!tab->wrap];
    [self layout];
    NSSize size = [scroll contentSize];
    [text setHorizontallyResizable:!tab->wrap];
    [text setAutoresizingMask:tab->wrap ? NSViewWidthSizable : NSViewNotSizable];
    [text setMinSize:size];
    NSRect currentFrame = [text frame];
    if (!tab->wrap || fabs(NSWidth(currentFrame) - size.width) > 0.5 || NSHeight(currentFrame) < size.height)
        [text setFrameSize:NSMakeSize(size.width, tab->wrap ? MAX(size.height, NSHeight(currentFrame)) : size.height)];
    [[text textContainer] setContainerSize:NSMakeSize(tab->wrap ? size.width - 2*[text textContainerInset].width : 10000000, 10000000)];
    [[text textContainer] setWidthTracksTextView:tab->wrap];
    NSFont *font = LMCodeFont(LMTypeCodeSize * tab->zoom / 100., NO);
    [text setFont:font];
    [text setBackgroundColor:LMRawColor(palette.controlBg)];
    [scroll setBackgroundColor:LMRawColor(palette.controlBg)];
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
    LEBuffer *b = tab->doc->buffer;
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
    if (restore) {
        NSPoint origin = tab->scroll;
        if (tab->anchored && tab->viewportAnchor >= base && tab->viewportAnchor < end) {
            NSRange anchor = NSMakeRange(tab->viewportAnchor-base,0);
            if (markdown) anchor = [markdown displayRange:anchor];
            if (anchor.location < [[text string] length])
                origin.y = MAX(0,NSMinY([text lineRectAt:anchor.location])+tab->viewportInset);
        }
        [text scrollPoint:origin];
    }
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
- (LEZoomAnchor)zoomAnchorAt:(NSPoint)point {
    NSLayoutManager *lm = [text layoutManager];
    NSPoint o = [text textContainerOrigin];
    NSUInteger glyph = [lm glyphIndexForPoint:NSMakePoint(point.x - o.x, point.y - o.y)
                              inTextContainer:[text textContainer]];
    if (glyph >= [lm numberOfGlyphs]) return (LEZoomAnchor){NSNotFound, NSZeroPoint};
    NSPoint origin = [text visibleRect].origin;
    NSRect before = [lm boundingRectForGlyphRange:NSMakeRange(glyph,1) inTextContainer:[text textContainer]];
    return (LEZoomAnchor){[lm characterIndexForGlyphAtIndex:glyph],
                          NSMakePoint(NSMinX(before)+o.x-origin.x,NSMinY(before)+o.y-origin.y)};
}
- (void)zoom:(CGFloat)percent at:(NSPoint)point {
    [self zoom:percent keeping:[self zoomAnchorAt:point]];
}
- (void)zoom:(CGFloat)percent keeping:(LEZoomAnchor)anchor {
    if (fabs(percent - tab->zoom) < 1e-8) return;
    tab->zoom = percent;
    [self refresh];
    if (anchor.character < [[text string] length]) {
        NSLayoutManager *lm = [text layoutManager];
        NSRange range = [lm glyphRangeForCharacterRange:NSMakeRange(anchor.character,1) actualCharacterRange:NULL];
        NSRect after = [lm boundingRectForGlyphRange:range inTextContainer:[text textContainer]];
        NSPoint o = [text textContainerOrigin];
        [text scrollPoint:NSMakePoint(MAX(0,NSMinX(after)+o.x-anchor.displacement.x),
                                      MAX(0,NSMinY(after)+o.y-anchor.displacement.y))];
    }
    pending = YES;
}
- (void)delayed:(NSTimer *)sender {
    LETab *t = [sender userInfo];
    t->doc->timer = nil;
    if (!closingTabs && [tabs containsObject:t] && t->doc->dirty && !t->doc->saveError &&
        [[Preferences stringForKey:@"Auto Save"] isEqual:@"After Delay"])
        [self autoSave:t];
}
- (void)modified {
    tab->doc->dirty = YES;
    pending = YES;
    revision++;
    [self message:nil];
    [self updateMatchCount:text];
    [self updateChrome];
    [gutter setNeedsDisplay:YES];
    [self refreshPeers:tab->doc];
    [self scheduleSave:tab];
}
- (void)scheduleSave:(LETab *)target {
    [target->doc->timer invalidate];
    target->doc->timer = nil;
    if (!target->doc->requiresSave && target->doc->dirty && !target->doc->saveError && target->doc->path && [[Preferences stringForKey:@"Auto Save"] isEqual:@"After Delay"])
        target->doc->timer = [NSTimer scheduledTimerWithTimeInterval:[Preferences integerForKey:@"Delay"] ?: 2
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
    LEBuffer *b = tab->doc->buffer;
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
    [self textViewDidChangeSelection:nil];
    if ([self autocorrectBefore:a inserted:insert]) {
        [self modified];
        [self showSelection];
        return;
    }
    [self modified];
    if (new > PageSize * 2 || !new || ([b length] > PageSize) == [ overview isHidden ])
        [self showSelection];
    else if (tab->selection.location < 128 && !tab->language) {
        NSString *detected = LEDetect(tab->doc->path, b);
        if (![detected isEqual:mode]) {
            [self refresh];
            return;
        }
        [self scrolled:nil];
    } else
        [self scrolled:nil];
}
- (void)focusLost {
    if (pending && tab && session && !closingTabs && !saving && !loading && !quitting) [root enqueueCheckpoint];
    if (!closingTabs && tab && tab->doc->dirty && !tab->doc->saveError && tab->doc->path &&
        [[Preferences stringForKey:@"Auto Save"] isEqual:@"On Focus Change"] && !saving)
        [self autoSave:tab];
}
- (void)activate:(LETab *)next {
    if (tab != next) {
        [historyError release];
        historyError = nil;
        [self focusLost];
        [(LMScrollView *)scroll resetScroll];
        text->pinching = NO;
    }
    NSResponder *focused = [window firstResponder];
    if ([query currentEditor] == focused) focused = query;
    else if ([replacement currentEditor] == focused) focused = replacement;
    else if ([jump currentEditor] == focused) focused = jump;
    BOOL inTabs = [strip->order containsObject:focused];
    tab = next;
    revision++;
    [self message:nil];
    [self updateMatchCount:text];
    [self refresh];
    if (inTabs && ![strip isHidden]) {
        NSUInteger idx = [tabs indexOfObjectIdenticalTo:tab];
        if (idx != NSNotFound && idx < [strip->tabButtons count])
            focused = [strip->tabButtons objectAtIndex:idx];
    }
    BOOL bar = ([focused isKindOfClass:[LMBarField class]] || [focused isKindOfClass:[LMBarButton class]]) &&
        ![(NSView *)focused isHiddenOrHasHiddenAncestor];
    [window makeFirstResponder:bar ? focused : (NSResponder *)text];
    pending = YES;
    NSAccessibilityPostNotificationWithUserInfo(text,NSAccessibilityAnnouncementRequestedNotification,
        [NSDictionary dictionaryWithObject:F(@"%@, %lu of %lu",[self titleForTab:tab],
        (unsigned long)[tabs indexOfObject:tab]+1,(unsigned long)[tabs count]) forKey:NSAccessibilityAnnouncementKey]);
}
@end
