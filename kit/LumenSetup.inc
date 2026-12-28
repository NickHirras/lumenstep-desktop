// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenSetup.h"
#import "LumenLayout.h"
#import "LumenBar.inc"
#import "LumenProgress.inc"
#import "LumenSelection.inc"
#import "LumenRowList.inc"
#import "LumenScroll.inc"

static NSTextField *LMSetupLabel(NSString *text, NSFont *font) {
    NSTextField *field = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
    [field setEditable:NO];
    [field setSelectable:NO];
    [field setBordered:NO];
    [field setBezeled:NO];
    [field setDrawsBackground:NO];
    [[field cell] setWraps:YES];
    [field setFont:font];
    [field setStringValue:text ?: @""];
    return field;
}

// Pages whose act cannot be taken back once it starts: the safe action
// keeps the keyboard and the act waits to be armed.
static BOOL LMSetupGuards(LMSetupTone tone) {
    return tone == LMSetupToneConsequence || tone == LMSetupToneCommit;
}

static CGFloat LMSetupTextHeight(NSString *text, NSFont *font, CGFloat width) {
    if (![text length]) return 0;
    NSDictionary *attributes = [NSDictionary dictionaryWithObject:font forKey:NSFontAttributeName];
    NSRect rect = [text boundingRectWithSize:NSMakeSize(MAX(1, width), CGFLOAT_MAX)
                                     options:NSStringDrawingUsesLineFragmentOrigin attributes:attributes];
    return ceil(NSHeight(rect));
}

// The largest font, up to the text size chosen, in which no word is wider than
// the line. Large text in a small window would otherwise break words in two.
static NSFont *LMSetupFittingFont(NSString *text, CGFloat size, BOOL bold, CGFloat width) {
    CGFloat scale = LMSetupTextScale(), widest = 0;
    NSFont *font = LMFont(size * scale, bold);
    if (scale <= 1) return font;
    for (NSString *word in [text componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]])
        widest = MAX(widest, ceil([font widthOfString:word]));
    return widest <= width ? font : LMFont(MAX(size, floor(size * scale * width / widest)), bold);
}

// A title that wraps keeps its last two words together wherever both fit,
// so the last line never holds one stray word.
static NSString *LMSetupTitle(NSString *title, NSFont *font, CGFloat width) {
    NSRange last = [title rangeOfString:@" " options:NSBackwardsSearch];
    if (last.location == NSNotFound) return title;
    NSRange before = [title rangeOfString:@" " options:NSBackwardsSearch range:NSMakeRange(0, last.location)];
    if (before.location == NSNotFound) return title;
    NSDictionary *attributes = [NSDictionary dictionaryWithObject:font forKey:NSFontAttributeName];
    if ([[title substringFromIndex:before.location + 1] sizeWithAttributes:attributes].width > width) return title;
    return [title stringByReplacingCharactersInRange:last withString:[NSString stringWithFormat:@"%C", (unichar)0x00a0]];
}

// Compare without case or accents, so "zurich" finds "Zürich".
static NSString *LMSetupFold(NSString *text) {
    NSMutableString *folded = [[[text ?: @"" decomposedStringWithCanonicalMapping] mutableCopy] autorelease];
    NSCharacterSet *marks = [NSCharacterSet nonBaseCharacterSet];
    for (NSUInteger i = [folded length]; i-- > 0;) {
        if ([marks characterIsMember:[folded characterAtIndex:i]])
            [folded deleteCharactersInRange:NSMakeRange(i, 1)];
    }
    return [folded lowercaseString];
}

static void LMSetupAnnounce(NSView *view, NSString *text) {
    if ([text length]) NSAccessibilityPostNotificationWithUserInfo(view,
        NSAccessibilityAnnouncementRequestedNotification,
        [NSDictionary dictionaryWithObject:text forKey:NSAccessibilityAnnouncementKey]);
}

// The key view before a list that scrolls is its clip view, which takes focus
// only to hand it back to the list. Shift+Tab has to step over it to leave.
static NSView *LMSetupKeyViewBefore(NSView *list, NSView *found) {
    for (int steps = 0; found && found != list && [list isDescendantOf:found] && steps < 8; steps++)
        found = [found previousValidKeyView];
    return found;
}

@implementation LMOption
+ (instancetype)optionWithKey:(NSString *)key title:(NSString *)title detail:(NSString *)detail {
    LMOption *option = [[self new] autorelease];
    option->key = [key copy];
    option->title = [title copy];
    option->detail = [detail copy];
    option->icon = -1;
    return option;
}
- (void)dealloc {
    [key release]; [title release]; [detail release]; [note release]; [terms release]; [image release];
    [super dealloc];
}
@end

@implementation LMOptionList
- (NSView *)previousValidKeyView { return LMSetupKeyViewBefore(self, [super previousValidKeyView]); }
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        rowRects = [NSMutableArray new];
        candidate = NSNotFound;
        [self setTracksHoveredRow:YES];
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(lmRepaint:)
            name:LMAppearanceDidChangeNotification object:nil];
    }
    return self;
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [options release]; [rowRects release]; [listName release];
    [super dealloc];
}
- (void)lmRepaint:(NSNotification *)note { [self setNeedsDisplay:YES]; }
- (void)setName:(NSString *)name { [listName autorelease]; listName = [name copy]; }
- (void)setCompact:(BOOL)flag { compact = flag; [self fitWidth:measuredWidth]; }
- (NSArray *)options { return options; }
- (void)setTarget:(id)receiver changed:(SEL)change activated:(SEL)activation {
    target = receiver; changed = change; activated = activation;
}
- (NSUInteger)lmSelectedRow { return [[rowSelection indexes] firstIndex]; }
- (LMOption *)selectedOption {
    NSUInteger i = [self lmSelectedRow];
    return i < [options count] ? [options objectAtIndex:i] : nil;
}
- (NSString *)selectedKey {
    LMOption *option = [self selectedOption];
    return option ? option->key : nil;
}
- (void)setOptions:(NSArray *)list selected:(NSString *)key {
    [options autorelease];
    options = [list copy];
    NSMutableArray *keys = [NSMutableArray array];
    for (LMOption *option in options) [keys addObject:option->key];
    candidate = NSNotFound;
    [self publishRows:keys selected:key];
    if (key && [self lmSelectedRow] != NSNotFound) [rowSelection focusIndex:[self lmSelectedRow]];
    bloom = (LMSpring){.value = 1, .destination = 1};
    [self fitWidth:measuredWidth];
}
// A narrow list gives the tiles' room to the words.
- (BOOL)lmShowsIconsAt:(CGFloat)width { return !compact && width >= LMLayoutDetailMin; }
- (BOOL)showsIcons { return [self lmShowsIconsAt:measuredWidth]; }
- (CGFloat)lmTextStart:(LMOption *)option width:(CGFloat)width {
    return LMSpace4 + ((option->image || option->icon >= 0) && [self lmShowsIconsAt:width] ? LMSpace8 + LMSpace3 : 0);
}
- (CGFloat)lmTextRoom:(LMOption *)option width:(CGFloat)width {
    return width - [self lmTextStart:option width:width] - LMSpace4 - LMSizeChoiceMark - LMSpace3;
}
// A long title wraps, so the words that tell two options apart are never cut.
- (CGFloat)lmTitleHeight:(LMOption *)option room:(CGFloat)room {
    return MAX(LMSetupLine(LMTypeBodyHeight), LMSetupTextHeight(option->title, LMSetupFont(LMTypeBodySize, YES), room));
}
// A compact row holds its title and note side by side. Where both do not fit,
// the note goes under the title, so neither is cut.
- (BOOL)lmStacks:(LMOption *)option width:(CGFloat)width {
    if (!compact || ![option->note length]) return NO;
    return ceil([LMSetupFont(LMTypeBodySize, NO) widthOfString:option->title ?: @""]) + LMSpace3
        + ceil([LMSetupFont(LMTypeLabelSize, NO) widthOfString:option->note]) + LMSpace1
        > [self lmTextRoom:option width:width];
}
// A compact title with the row to itself wraps, like any other.
- (CGFloat)lmCompactTitleHeight:(LMOption *)option width:(CGFloat)width {
    if ([option->note length] && ![self lmStacks:option width:width]) return LMSetupLine(LMTypeBodyHeight);
    return MAX(LMSetupLine(LMTypeBodyHeight), LMSetupTextHeight(option->title, LMSetupFont(LMTypeBodySize, NO),
        [self lmTextRoom:option width:width]));
}
- (CGFloat)lmRowHeight:(LMOption *)option width:(CGFloat)width {
    if (compact) {
        CGFloat title = LMSpace2 + [self lmCompactTitleHeight:option width:width] + LMSpace2;
        return [self lmStacks:option width:width] ? title + LMSetupLine(LMTypeLabelHeight) : MAX(LMSizeOptionRowCompact, title);
    }
    CGFloat room = [self lmTextRoom:option width:width];
    CGFloat text = [self lmTitleHeight:option room:room];
    if ([option->detail length]) text += LMSetupTextHeight(option->detail, LMSetupFont(LMTypeLabelSize, NO), room);
    return MAX(LMSizeOptionRow, LMSpace3 + text + LMSpace3);
}
- (CGFloat)heightForWidth:(CGFloat)width {
    CGFloat y = 0, gap = compact ? 0 : LMSpace2;
    for (LMOption *option in options) y += [self lmRowHeight:option width:width] + gap;
    return y > 0 ? y - gap : 0;
}
// Measures three rows, never a list of every time zone.
- (CGFloat)lmLeastHeightForWidth:(CGFloat)width {
    CGFloat y = 0, gap = compact ? 0 : LMSpace2;
    for (NSUInteger i = 0; i < MIN(3, [options count]); i++) {
        CGFloat h = [self lmRowHeight:[options objectAtIndex:i] width:width];
        y += (i ? gap : 0) + (i == 2 && [options count] > 3 ? ceil(h / 2) : h);
    }
    return MAX(y, LMSizeOptionRow);
}
// The same for the other kind of row, for a body that takes compact rows only when it is short of room.
- (CGFloat)lmHeightForWidth:(CGFloat)width compact:(BOOL)rows {
    BOOL now = compact;
    compact = rows;
    CGFloat height = [self heightForWidth:width];
    compact = now;
    return height;
}
- (CGFloat)fitWidth:(CGFloat)width {
    measuredWidth = width;
    [rowRects removeAllObjects];
    CGFloat y = 0, gap = compact ? 0 : LMSpace2;
    for (LMOption *option in options) {
        CGFloat h = [self lmRowHeight:option width:width];
        [rowRects addObject:[NSValue valueWithRect:NSMakeRect(0, y, width, h)]];
        y += h + gap;
    }
    if (y > 0) y -= gap;
    [self setFrameSize:NSMakeSize(width, MAX(1, y))];
    [self setNeedsDisplay:YES];
    return y;
}
- (NSRect)rectForRow:(NSUInteger)i {
    return i < [rowRects count] ? [[rowRects objectAtIndex:i] rectValue] : NSZeroRect;
}
- (NSRect)rectForKey:(NSString *)key {
    for (NSUInteger i = 0; i < [options count]; i++) {
        if ([((LMOption *)[options objectAtIndex:i])->key isEqual:key]) return [self rectForRow:i];
    }
    return NSZeroRect;
}
- (void)setCandidate:(NSUInteger)row {
    candidate = row < [options count] ? row : NSNotFound;
    if (candidate != NSNotFound) [self scrollRectToVisible:[self rectForRow:candidate]];
    [self setNeedsDisplay:YES];
}
- (NSUInteger)candidate { return candidate; }
- (BOOL)holdsFocusWithoutRow {
    return [[self window] firstResponder] == self && [options count]
        && [rowSelection focusIndex] == NSNotFound && candidate == NSNotFound;
}
- (BOOL)selectRow:(NSUInteger)i {
    if (i >= [options count]) return NO;
    LMOption *option = [options objectAtIndex:i];
    if (option->disabled) return NO;
    BOOL change = i != [self lmSelectedRow];
    candidate = NSNotFound;
    [self publishRows:[rowSelection keys] selected:option->key];
    [rowSelection focusIndex:i];
    if (change) {
        // The chosen row opens from the control radius to the selected radius.
        bloom = (LMSpring){0};
        LMSpringTargetSpec(&bloom, 1, LMMotionNow(), LMSpringSpatialFast, LMReducedMotion());
    }
    [self scrollRectToVisible:[self rectForRow:i]];
    [self setNeedsDisplay:YES];
    if (change && changed) [target performSelector:changed withObject:self];
    return YES;
}
- (BOOL)activateRow:(NSUInteger)i {
    if (![self selectRow:i]) return NO;
    if (activated) [target performSelector:activated withObject:self];
    return YES;
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    [[self window] makeFirstResponder:self];
    for (NSUInteger i = 0; i < [rowRects count]; i++) {
        if (!NSPointInRect(p, [self rectForRow:i])) continue;
        if ([event clickCount] == 2) [self activateRow:i];
        else [self selectRow:i];
        return;
    }
}
- (NSString *)accessibilityLabel { return listName; }
- (NSString *)accessibilityRole { return NSAccessibilityRadioGroupRole; }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    if (i >= [options count]) return nil;
    LMOption *option = [options objectAtIndex:i];
    NSMutableArray *parts = [NSMutableArray arrayWithObject:option->title ?: @""];
    if ([option->note length]) [parts addObject:option->note];
    if ([option->detail length]) [parts addObject:option->detail];
    if (option->disabled) [parts addObject:NSLocalizedString(@"Unavailable", nil)];
    return [parts componentsJoinedByString:@", "];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    BOOL rtl = LMViewIsRTL(self);
    BOOL keyWindow = [[self window] isKeyWindow];
    BOOL focused = keyWindow && [[self window] firstResponder] == self;
    NSUInteger chosen = [self lmSelectedRow], focusRow = [rowSelection focusIndex];
    NSTimeInterval now = LMMotionNow();
    if (LMSpringAdvance(&bloom, now)) LMRequestFrame(self, &bloomRequested);
    if (lmTracksHover && LMSpringAdvance(&lmHoverWash, now)) LMRequestFrame(self, &lmHoverRequested);
    NSDictionary *detailText = [NSDictionary dictionaryWithObjectsAndKeys:
        LMSetupFont(LMTypeLabelSize, NO), NSFontAttributeName,
        LMRawColor(p.muted), NSForegroundColorAttributeName, nil];
    for (NSUInteger i = 0; i < [options count]; i++) {
        NSRect row = [self rectForRow:i];
        if (!NSIntersectsRect(row, dirty)) continue;
        LMOption *option = [options objectAtIndex:i];
        BOOL selected = i == chosen;
        CGFloat radius = selected && !compact
            ? LMRadiusControl + (LMRadiusControlSelected - LMRadiusControl) * bloom.value : LMRadiusControl;
        NSRect face = NSInsetRect(row, LMStrokeRule, compact ? LMStrokeRule : LMStrokeRule / 2.0 + 0.5);
        NSBezierPath *shape = [NSBezierPath bezierPathWithRoundedRect:face xRadius:radius yRadius:radius];
        if (selected) {
            [LMRawColor(p.accentSoft) setFill]; [shape fill];
            if (!compact) {
                [LMRawColor(p.accentBorder) setStroke]; [shape setLineWidth:1.5]; [shape stroke];
            }
        } else if (!compact) {
            [LMRawColor(p.controlBg) setFill]; [shape fill];
            [LMRawColor(p.border) setStroke]; [shape setLineWidth:LMStrokeRule]; [shape stroke];
        }
        if (!selected && !option->disabled && i == lmHoverRow && keyWindow && lmHoverWash.value > 0.001) {
            [[LMRawColor(p.ink) colorWithAlphaComponent:lmHoverWash.value] setFill]; [shape fill];
        }
        if ((focused && i == focusRow) || i == candidate) {
            NSBezierPath *ring = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(row, LMStrokeFocus / 2.0, LMStrokeFocus / 2.0)
                xRadius:radius yRadius:radius];
            [LMRawColor(p.accentFocus) setStroke]; [ring setLineWidth:LMStrokeFocus]; [ring stroke];
        }
        unsigned ink = option->disabled ? p.disabledText : p.ink;
        CGFloat start = [self lmTextStart:option width:NSWidth(row)];
        CGFloat trail = LMSpace4 + LMSizeChoiceMark;
        NSRect mark = LMLogicalRect(row, NSMakeRect(NSMaxX(row) - trail, round(NSMidY(row) - LMSizeChoiceMark / 2.0),
            LMSizeChoiceMark, LMSizeChoiceMark), rtl);
        if (compact) {
            if (selected) LMDrawIcon(LMIconCheck, mark, LMRawColor(p.accentText), rtl);
            CGFloat room = NSWidth(row) - start - trail - LMSpace3;
            NSFont *noteFont = LMSetupFont(LMTypeLabelSize, NO);
            BOOL stacks = [self lmStacks:option width:NSWidth(row)];
            CGFloat titleHeight = [self lmCompactTitleHeight:option width:NSWidth(row)];
            if (stacks || titleHeight > LMSetupLine(LMTypeBodyHeight)) {
                CGFloat top = stacks ? NSMinY(row) + LMSpace2 : round(NSMidY(row) - titleHeight / 2.0);
                [option->title drawInRect:LMLogicalRect(row, NSMakeRect(start, top, room, titleHeight), rtl)
                    withAttributes:[NSDictionary dictionaryWithObjectsAndKeys:LMSetupFont(LMTypeBodySize, NO),
                        NSFontAttributeName, LMRawColor(ink), NSForegroundColorAttributeName, nil]];
                if (stacks) LMDrawLabel(option->note, LMLogicalRect(row, NSMakeRect(start, top + titleHeight,
                    room, LMSetupLine(LMTypeLabelHeight)), rtl), noteFont, LMRawColor(p.muted));
                continue;
            }
            CGFloat noteWidth = 0;
            if ([option->note length]) {
                noteWidth = ceil([noteFont widthOfString:option->note]) + LMSpace1;
                NSRect noteRect = LMLogicalRect(row, NSMakeRect(NSMaxX(row) - trail - LMSpace3 - noteWidth,
                    NSMidY(row) - LMSetupLine(LMTypeLabelHeight) / 2.0, noteWidth, LMSetupLine(LMTypeLabelHeight)), rtl);
                LMDrawLabel(option->note, noteRect, noteFont, LMRawColor(p.muted));
                noteWidth += LMSpace3;
            }
            NSRect titleRect = LMLogicalRect(row, NSMakeRect(start, NSMidY(row) - LMSetupLine(LMTypeBodyHeight) / 2.0,
                room - noteWidth, LMSetupLine(LMTypeBodyHeight)), rtl);
            LMDrawLabel(option->title, titleRect, LMSetupFont(LMTypeBodySize, NO), LMRawColor(ink));
            continue;
        }
        if ((option->image || option->icon >= 0) && [self lmShowsIconsAt:NSWidth(row)]) {
            NSRect tile = LMLogicalRect(row, NSMakeRect(LMSpace4, NSMinY(row) + LMSpace3, LMSpace8, LMSpace8), rtl);
            if (option->image) {
                NSSize size = [option->image size];
                CGFloat scale = LMSpace8 / MAX(1, MAX(size.width, size.height));
                NSRect fit = NSInsetRect(tile,(LMSpace8 - size.width*scale)/2,(LMSpace8 - size.height*scale)/2);
                [option->image drawInRect:fit fromRect:NSZeroRect operation:NSCompositeSourceOver
                    fraction:option->disabled ? LMOpacityDisabledInk : 1.0 respectFlipped:YES hints:nil];
            } else {
                unsigned plate = selected ? LMMixHex(p.accentSoft, p.accentFill, 0.14) : p.surfaceAltBg;
                [LMRawColor(plate) setFill];
                [[NSBezierPath bezierPathWithRoundedRect:tile xRadius:LMRadiusControlSelected yRadius:LMRadiusControlSelected] fill];
                LMDrawIcon(option->icon, NSInsetRect(tile, LMSpace8 / 2.0 - LMSizeIcon / 2.0, LMSpace8 / 2.0 - LMSizeIcon / 2.0),
                    LMRawColor(option->disabled ? p.disabledText : selected ? p.accentText : p.mutedStrong), rtl);
            }
        }
        if (!option->disabled) {
            // Checked and unchecked differ in shape, not only in color.
            NSBezierPath *circle = [NSBezierPath bezierPathWithOvalInRect:NSInsetRect(mark, 1, 1)];
            if (selected) {
                [LMRawColor(p.accentFill) setFill]; [circle fill];
                CGFloat dot = 3.5 + 0.5 * MIN(1.2, bloom.value);
                [LMRawColor(p.onAccent) setFill];
                [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(NSMidX(mark) - dot, NSMidY(mark) - dot,
                    2 * dot, 2 * dot)] fill];
            } else {
                [LMRawColor(p.outline) setStroke]; [circle setLineWidth:1.5]; [circle stroke];
            }
        }
        CGFloat room = [self lmTextRoom:option width:NSWidth(row)];
        CGFloat titleHeight = [self lmTitleHeight:option room:room];
        BOOL single = ![option->detail length];
        NSRect titleRect = LMLogicalRect(row, NSMakeRect(start,
            single ? round(NSMidY(row) - titleHeight / 2.0) : NSMinY(row) + LMSpace3, room, titleHeight), rtl);
        [option->title drawInRect:titleRect withAttributes:[NSDictionary dictionaryWithObjectsAndKeys:
            LMSetupFont(LMTypeBodySize, YES), NSFontAttributeName, LMRawColor(ink), NSForegroundColorAttributeName, nil]];
        if (!single) {
            NSRect detailRect = LMLogicalRect(row, NSMakeRect(start, NSMinY(row) + LMSpace3 + titleHeight,
                room, NSHeight(row) - 2 * LMSpace3 - titleHeight), rtl);
            [option->detail drawInRect:detailRect withAttributes:detailText];
        }
    }
    // The keyboard is here and in no row yet. Say so without picking one.
    if (keyWindow && [self holdsFocusWithoutRow]) {
        NSBezierPath *ring = [NSBezierPath bezierPathWithRoundedRect:
            NSInsetRect([self bounds], LMStrokeFocus / 2.0, LMStrokeFocus / 2.0)
            xRadius:LMRadiusControl yRadius:LMRadiusControl];
        [LMRawColor(p.accentFocus) setStroke]; [ring setLineWidth:LMStrokeFocus]; [ring stroke];
    }
}
@end

@implementation LMOptionGrid
static const CGFloat LMOptionGridGap = LMSpace3;
// The room around a picture for the ring that marks it chosen or focused.
static const CGFloat LMOptionGridRing = LMStrokeFocus + LMStrokeFocusGap;

// As many full-size tiles as fit. A narrow page keeps five across by letting them shrink.
static void LMOptionGridMeasure(CGFloat width, NSUInteger *across, CGFloat *side) {
    CGFloat gap = LMOptionGridGap;
    NSInteger count = floor((width + gap) / (LMSizeOptionTile + gap));
    if (count < 5) count = MIN(5, (NSInteger)floor((width + gap) / (LMSizeOptionTileMin + gap)));
    count = MAX(1, count);
    *across = count;
    *side = MAX(1, floor(MIN(LMSizeOptionTile, (width - (count - 1) * gap) / count)));
}
- (NSView *)previousValidKeyView { return LMSetupKeyViewBefore(self, [super previousValidKeyView]); }
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        thumbnails = [NSMutableDictionary new];
        columns = 1;
        tile = LMSizeOptionTile;
        [self setTracksHoveredRow:YES];
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(lmRepaint:)
            name:LMAppearanceDidChangeNotification object:nil];
    }
    return self;
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [options release]; [thumbnails release]; [gridName release];
    [super dealloc];
}
- (void)lmRepaint:(NSNotification *)note { [self setNeedsDisplay:YES]; }
- (void)setName:(NSString *)name { [gridName autorelease]; gridName = [name copy]; }
- (NSArray *)options { return options; }
- (NSUInteger)columns { return columns; }
- (void)setTarget:(id)receiver changed:(SEL)change activated:(SEL)activation {
    target = receiver; changed = change; activated = activation;
}
- (NSUInteger)lmSelectedTile { return [[rowSelection indexes] firstIndex]; }
- (LMOption *)selectedOption {
    NSUInteger i = [self lmSelectedTile];
    return i < [options count] ? [options objectAtIndex:i] : nil;
}
- (NSString *)selectedKey {
    LMOption *option = [self selectedOption];
    return option ? option->key : nil;
}
- (void)setOptions:(NSArray *)list selected:(NSString *)key {
    [options autorelease];
    options = [list copy];
    [thumbnails removeAllObjects];
    NSMutableArray *keys = [NSMutableArray array];
    for (LMOption *option in options) [keys addObject:option->key];
    [self publishRows:keys selected:key];
    if (key && [self lmSelectedTile] != NSNotFound) [rowSelection focusIndex:[self lmSelectedTile]];
    bloom = (LMSpring){.value = 1, .destination = 1};
    [self fitWidth:measuredWidth];
}
- (CGFloat)heightForWidth:(CGFloat)width {
    NSUInteger across, count = [options count];
    CGFloat side;
    LMOptionGridMeasure(width, &across, &side);
    NSUInteger rows = (count + across - 1) / across;
    return rows ? rows * side + (rows - 1) * LMOptionGridGap : 0;
}
- (CGFloat)fitWidth:(CGFloat)width {
    CGFloat before = tile;
    measuredWidth = width;
    LMOptionGridMeasure(width, &columns, &tile);
    if (before != tile) [thumbnails removeAllObjects];
    CGFloat height = [self heightForWidth:width];
    [self setFrameSize:NSMakeSize(width, MAX(1, height))];
    [self setNeedsDisplay:YES];
    return height;
}
- (NSRect)rectForRow:(NSUInteger)i {
    if (i >= [options count]) return NSZeroRect;
    CGFloat stride = tile + LMOptionGridGap;
    NSRect cell = NSMakeRect((i % columns) * stride, (i / columns) * stride, tile, tile);
    return LMLogicalRect([self bounds], cell, LMViewIsRTL(self));
}
- (BOOL)selectRow:(NSUInteger)i {
    if (i >= [options count]) return NO;
    LMOption *option = [options objectAtIndex:i];
    if (option->disabled) return NO;
    BOOL change = i != [self lmSelectedTile];
    [self publishRows:[rowSelection keys] selected:option->key];
    [rowSelection focusIndex:i];
    if (change) {
        // The check mark grows into place on the newly chosen tile.
        bloom = (LMSpring){0};
        LMSpringTargetSpec(&bloom, 1, LMMotionNow(), LMSpringSpatialFast, LMReducedMotion());
    }
    [self scrollRectToVisible:[self rectForRow:i]];
    [self setNeedsDisplay:YES];
    if (change && changed) [target performSelector:changed withObject:self];
    return YES;
}
- (BOOL)activateRow:(NSUInteger)i {
    if (![self selectRow:i]) return NO;
    if (activated) [target performSelector:activated withObject:self];
    return YES;
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    [[self window] makeFirstResponder:self];
    for (NSUInteger i = 0; i < [options count]; i++) {
        if (!NSPointInRect(p, [self rectForRow:i])) continue;
        if ([event clickCount] == 2) [self activateRow:i];
        else [self selectRow:i];
        return;
    }
}
// Arrows move across as well as down. The choice follows the focus, as in any radio group.
- (void)keyDown:(NSEvent *)event {
    NSString *chars = [event charactersIgnoringModifiers];
    unichar c = [chars length] == 1 ? [chars characterAtIndex:0] : 0;
    if (!([event modifierFlags] & (NSCommandKeyMask | NSAlternateKeyMask))) {
        unichar move = c;
        if (LMViewIsRTL(self)) {
            if (c == NSLeftArrowFunctionKey) move = NSRightArrowFunctionKey;
            else if (c == NSRightArrowFunctionKey) move = NSLeftArrowFunctionKey;
        }
        LMCollectionLayout layout = { .columns = columns, .count = [options count] };
        NSUInteger next;
        if (LMCollectionNavigate(layout, [rowSelection focusIndex], move, &next)) {
            if ([self lumenAccessibilityFocusAtIndex:next] && !([event modifierFlags] & NSControlKeyMask))
                [self selectRow:next];
            return;
        }
    }
    [super keyDown:event];
}
- (NSString *)accessibilityLabel { return gridName; }
- (NSString *)accessibilityRole { return NSAccessibilityRadioGroupRole; }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    if (i >= [options count]) return nil;
    LMOption *option = [options objectAtIndex:i];
    NSMutableArray *parts = [NSMutableArray arrayWithObject:option->title ?: @""];
    if ([option->detail length]) [parts addObject:option->detail];
    if (option->disabled) [parts addObject:NSLocalizedString(@"Unavailable", nil)];
    return [parts componentsJoinedByString:@", "];
}
// The picture at twice the tile's size, cropped to a square, so a redraw
// only composites it. Twice keeps it sharp on a display scaled to 200%.
- (NSImage *)lmThumbnail:(LMOption *)option {
    NSImage *ready = [thumbnails objectForKey:option->key];
    if (ready) return ready;
    NSSize size = [option->image size];
    CGFloat least = MIN(size.width, size.height), side = MAX(2, 2 * (tile - 2 * LMOptionGridRing));
    if (least <= 0) return nil;
    NSRect crop = NSMakeRect((size.width - least) / 2.0, (size.height - least) / 2.0, least, least);
    ready = [[[NSImage alloc] initWithSize:NSMakeSize(side, side)] autorelease];
    [ready lockFocus];
    [[NSGraphicsContext currentContext] setImageInterpolation:NSImageInterpolationHigh];
    [option->image drawInRect:NSMakeRect(0, 0, side, side) fromRect:crop operation:NSCompositeCopy fraction:1.0];
    [ready unlockFocus];
    [thumbnails setObject:ready forKey:option->key];
    return ready;
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    BOOL rtl = LMViewIsRTL(self);
    BOOL keyWindow = [[self window] isKeyWindow];
    BOOL focused = keyWindow && [[self window] firstResponder] == self;
    NSUInteger chosen = [self lmSelectedTile], focusTile = [rowSelection focusIndex];
    NSTimeInterval now = LMMotionNow();
    if (LMSpringAdvance(&bloom, now)) LMRequestFrame(self, &bloomRequested);
    if (lmTracksHover && LMSpringAdvance(&lmHoverWash, now)) LMRequestFrame(self, &lmHoverRequested);
    for (NSUInteger i = 0; i < [options count]; i++) {
        NSRect cell = [self rectForRow:i];
        if (!NSIntersectsRect(cell, dirty)) continue;
        LMOption *option = [options objectAtIndex:i];
        BOOL selected = i == chosen;
        NSRect face = NSInsetRect(cell, LMOptionGridRing, LMOptionGridRing);
        // The corner follows the size, like the picture beside a name at sign-in.
        CGFloat radius = round(NSWidth(face) * 0.3);
        NSBezierPath *shape = [NSBezierPath bezierPathWithRoundedRect:face xRadius:radius yRadius:radius];
        [NSGraphicsContext saveGraphicsState];
        [shape addClip];
        NSImage *picture = option->image ? [self lmThumbnail:option] : nil;
        if (picture) {
            [picture drawInRect:face fromRect:NSZeroRect operation:NSCompositeSourceOver
                       fraction:option->disabled ? LMOpacityDisabledInk : 1.0 respectFlipped:YES hints:nil];
        } else {
            [LMRawColor(p.accentSoft) setFill];
            NSRectFill(face);
            NSString *mark = option->note ?: @"";
            NSFont *font = LMFont(round(NSWidth(face) * 0.42), YES);
            NSDictionary *attributes = [NSDictionary dictionaryWithObjectsAndKeys:font, NSFontAttributeName,
                LMRawColor(option->disabled ? p.disabledText : p.accentText), NSForegroundColorAttributeName, nil];
            NSSize size = [mark sizeWithAttributes:attributes];
            [mark drawAtPoint:NSMakePoint(round(NSMidX(face) - size.width / 2.0), round(NSMidY(face) - size.height / 2.0))
               withAttributes:attributes];
        }
        if (!selected && !option->disabled && i == lmHoverRow && keyWindow && lmHoverWash.value > 0.001) {
            [[LMRawColor(p.ink) colorWithAlphaComponent:lmHoverWash.value] setFill];
            NSRectFillUsingOperation(face, NSCompositeSourceOver);
        }
        [NSGraphicsContext restoreGraphicsState];
        // A hairline keeps a picture the color of the page from losing its edge.
        NSBezierPath *edge = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(face, LMStrokeRule / 2.0, LMStrokeRule / 2.0)
            xRadius:radius yRadius:radius];
        [[LMRawColor(p.ink) colorWithAlphaComponent:0.12] setStroke];
        [edge setLineWidth:LMStrokeRule];
        [edge stroke];
        BOOL ringed = focused && i == focusTile;
        if (selected || ringed) {
            NSBezierPath *ring = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(cell, LMStrokeFocus / 2.0, LMStrokeFocus / 2.0)
                xRadius:radius + LMOptionGridRing yRadius:radius + LMOptionGridRing];
            [LMRawColor(ringed ? p.accentFocus : p.accentFill) setStroke];
            [ring setLineWidth:LMStrokeFocus];
            [ring stroke];
        }
        if (selected) {
            // Chosen and not chosen differ by a mark, not only by a color.
            CGFloat side = LMSizeChoiceMark * (0.6 + 0.4 * MIN(1.15, bloom.value));
            NSRect badge = LMLogicalRect(cell, NSMakeRect(NSMaxX(cell) - LMSizeChoiceMark - LMSpace1,
                NSMaxY(cell) - LMSizeChoiceMark - LMSpace1, LMSizeChoiceMark, LMSizeChoiceMark), rtl);
            badge = NSMakeRect(NSMidX(badge) - side / 2.0, NSMidY(badge) - side / 2.0, side, side);
            [LMRawColor(p.canvas) setFill];
            [[NSBezierPath bezierPathWithOvalInRect:NSInsetRect(badge, -LMStrokeFocus, -LMStrokeFocus)] fill];
            [LMRawColor(p.accentFill) setFill];
            [[NSBezierPath bezierPathWithOvalInRect:badge] fill];
            LMDrawIcon(LMIconCheck, NSInsetRect(badge, side * 0.2, side * 0.2), LMRawColor(p.onAccent), rtl);
        }
    }
}
@end

// Words drawn over a field without taking its clicks.
@interface LMSetupPrompt : NSTextField
@end
@implementation LMSetupPrompt
- (NSView *)hitTest:(NSPoint)point { return nil; }
@end

@interface LMOptionPicker () <NSTextFieldDelegate>
- (void)lmRecolor:(NSNotification *)note;
- (void)lmArrange;
- (void)lmFilter;
- (void)lmReveal:(NSRect)row;
@end

@implementation LMOptionPicker
- (id)initWithFrame:(NSRect)frame name:(NSString *)name searchable:(BOOL)flag compact:(BOOL)compact {
    if (!(self = [super initWithFrame:frame])) return nil;
    searchable = flag;
    if (searchable) {
        search = [[[LMBarField alloc] initWithFrame:NSZeroRect] autorelease];
        [search setFont:LMSetupFont(LMTypeBodySize, NO)];
        [search setDelegate:self];
        [self addSubview:search];
        // AppKit hides a placeholder while its field has focus, which is when
        // this one arrives. The prompt stays until something is typed.
        prompt = [[[LMSetupPrompt alloc] initWithFrame:NSZeroRect] autorelease];
        [prompt setEditable:NO];
        [prompt setSelectable:NO];
        [prompt setBordered:NO];
        [prompt setBezeled:NO];
        [prompt setDrawsBackground:NO];
        [prompt setFont:LMSetupFont(LMTypeBodySize, NO)];
        [self addSubview:prompt];
    }
    scroll = [[[LMScrollView alloc] initWithFrame:NSZeroRect] autorelease];
    [scroll setBorderType:NSNoBorder];
    [scroll setDrawsBackground:NO];
    list = [[[LMOptionList alloc] initWithFrame:NSZeroRect] autorelease];
    [list setName:name];
    [list setCompact:compact];
    [list setTarget:self changed:@selector(lmChose:) activated:NULL];
    [scroll setVerticalLineScroll:compact ? LMSizeOptionRowCompact : LMSizeOptionRow];
    [scroll setDocumentView:list];
    [self addSubview:scroll];
    empty = LMSetupLabel(@"", LMSetupFont(LMTypeBodySize, NO));
    [empty setHidden:YES];
    [self addSubview:empty];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(lmRecolor:)
        name:LMAppearanceDidChangeNotification object:nil];
    [self lmRecolor:nil];
    return self;
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [all release]; [chosen release]; [picked release]; [hint release]; [missing release];
    [super dealloc];
}
- (BOOL)isFlipped { return YES; }
- (LMOptionList *)list { return list; }
- (NSTextField *)searchField { return search; }
- (NSString *)selectedKey { return chosen; }
- (LMOption *)selectedOption {
    for (LMOption *option in all) if ([option->key isEqual:chosen]) return option;
    // A source lists what was asked for last, which may not hold the choice.
    return chosen && [picked->key isEqual:chosen] ? picked : nil;
}
- (CGFloat)restingHeightForWidth:(CGFloat)width {
    return searchable ? CGFLOAT_MAX : [list heightForWidth:width];
}
- (CGFloat)leastHeightForWidth:(CGFloat)width {
    // Two rows and part of the next, which shows that there are more.
    return (searchable ? LMSetupControl() + LMSpace3 : 0) + [list lmLeastHeightForWidth:width];
}
- (void)setTarget:(id)receiver changed:(SEL)change { target = receiver; changed = change; }
- (void)lmRecolor:(NSNotification *)note {
    LMPalette p = LMPaletteCurrent();
    [empty setTextColor:LMRawColor(p.muted)];
    [prompt setTextColor:LMRawColor(p.muted)];
    [search setTextColor:LMRawColor(p.ink)];
    [search setBackgroundColor:LMRawColor(p.controlBg)];
    [self setNeedsDisplay:YES];
}
- (void)setPlaceholder:(NSString *)text empty:(NSString *)none {
    [prompt setStringValue:text ?: @""];
    [search setToolTip:text];
    [missing autorelease]; missing = [none copy];
    [empty setStringValue:none ?: @""];
}
// Bring a row into view with rows around it, not at the edge.
- (void)lmReveal:(NSRect)row {
    if (NSIsEmptyRect(row)) return;
    CGFloat margin = MAX(0, floor((NSHeight([scroll documentVisibleRect]) - NSHeight(row)) / 2.0));
    [list scrollRectToVisible:NSIntersectionRect(NSInsetRect(row, 0, -margin), [list bounds])];
}
- (void)lmArrange {
    NSRect b = [self bounds];
    CGFloat y = 0;
    if (search) {
        CGFloat field = LMSetupControl();
        [search setFrame:NSMakeRect(0, 0, NSWidth(b), field)];
        [prompt setFrame:LMLogicalRect(b, NSMakeRect(LMSpace3, round((field - LMSetupLine(LMTypeBodyHeight)) / 2.0),
            MAX(1, NSWidth(b) - 2 * LMSpace3), LMSetupLine(LMTypeBodyHeight)), LMViewIsRTL(self))];
        y = field + LMSpace3;
    }
    NSRect area = NSMakeRect(0, y, NSWidth(b), MAX(0, NSHeight(b) - y));
    [scroll setFrame:area];
    // The scroller is decided here, from the full width. One that hid itself
    // would stay after a narrow moment: its rows wrap and no longer fit.
    BOOL fits = [list heightForWidth:NSWidth(area)] <= NSHeight(area);
    if ([scroll hasVerticalScroller] == fits) [scroll setHasVerticalScroller:!fits];
    [list fitWidth:[scroll contentSize].width];
    [empty setFrame:NSMakeRect(LMSpace4, y + LMSpace4, MAX(1, NSWidth(b) - 2 * LMSpace4), LMSetupLine(LMTypeBodyHeight) * 3)];
}
- (void)resizeSubviewsWithOldSize:(NSSize)old {
    [super resizeSubviewsWithOldSize:old];
    [self lmArrange];
    [self lmReveal:[list rectForKey:chosen]];
}
- (void)lmFilter {
    NSString *typed = [[search stringValue] stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *query = LMSetupFold(typed);
    NSArray *words = [query length] ? [query componentsSeparatedByString:@" "] : nil;
    NSMutableArray *found = [NSMutableArray array];
    if (source) {
        [found addObjectsFromArray:[source performSelector:asked withObject:typed] ?: [NSArray array]];
        [all autorelease]; all = [found copy];
    }
    for (LMOption *option in source ? nil : all) {
        BOOL match = YES;
        if (words) {
            NSString *hay = LMSetupFold([NSString stringWithFormat:@"%@ %@ %@ %@", option->title ?: @"",
                option->detail ?: @"", option->note ?: @"", option->terms ?: @""]);
            for (NSString *word in words) {
                if ([word length] && [hay rangeOfString:word].location == NSNotFound) { match = NO; break; }
            }
        }
        if (match) [found addObject:option];
    }
    [list setOptions:found selected:chosen];
    [self lmArrange];
    [prompt setHidden:[[search stringValue] length] > 0];
    // With nothing typed there is nothing to have missed, only a way to begin.
    NSString *none = words || !source ? missing : hint;
    [empty setStringValue:none ?: @""];
    [empty setHidden:[found count] > 0 || ![none length]];
    NSRect row = [list rectForKey:chosen];
    if (words && [found count]) {
        // Offer the best match without choosing it. Return accepts.
        if (NSIsEmptyRect(row)) [list setCandidate:0];
    } else if (!NSIsEmptyRect(row)) {
        [self lmReveal:row];
    } else if ([found count]) {
        [list scrollRectToVisible:[list rectForRow:0]];
    }
    if (words && ![found count]) LMSetupAnnounce(empty, [empty stringValue]);
}
- (void)setOptions:(NSArray *)options selected:(NSString *)key {
    [all autorelease]; all = [options copy];
    [chosen autorelease]; chosen = [key copy];
    [self lmFilter];
}
- (void)setSource:(id)provider options:(SEL)optionsForSearch hint:(NSString *)text {
    source = provider;
    asked = optionsForSearch;
    [hint autorelease]; hint = [text copy];
    [self lmFilter];
}
- (void)reload { [self lmFilter]; }
- (void)choose:(LMOption *)option {
    [picked autorelease]; picked = [option retain];
    [chosen autorelease]; chosen = [option->key copy];
    [self lmFilter];
}
- (void)lmChose:(LMOptionList *)sender {
    [chosen autorelease];
    chosen = [[sender selectedKey] copy];
    [picked autorelease];
    picked = [[sender selectedOption] retain];
    if (changed) [target performSelector:changed withObject:self];
}
- (void)controlTextDidChange:(NSNotification *)note { [self lmFilter]; }
- (BOOL)moveCandidateDown:(BOOL)down {
    NSUInteger count = [[list options] count];
    if (!count) return NO;
    NSUInteger at = [list candidate];
    if (at == NSNotFound) at = [[list lumenAccessibilitySelection] firstIndex];
    if (at == NSNotFound) at = down ? 0 : count - 1;
    else if (down) at = MIN(count - 1, at + 1);
    else at = at ? at - 1 : 0;
    [list setCandidate:at];
    [self lmReveal:[list rectForRow:at]];
    NSString *label = [list lumenAccessibilityLabelAtIndex:at];
    LMSetupAnnounce(list, label);
    return YES;
}
- (BOOL)control:(NSControl *)control textView:(NSTextView *)view doCommandBySelector:(SEL)command {
    if (sel_isEqual(command, @selector(moveDown:)) || sel_isEqual(command, @selector(moveUp:)))
        return [self moveCandidateDown:sel_isEqual(command, @selector(moveDown:))];
    return NO;
}
// The flow sees a key before the search field does. From that field, Up and
// Down belong to the list.
- (BOOL)lumenSetupMoveCandidateDown:(BOOL)down {
    return searchable && [search currentEditor] && [[self window] firstResponder] == [search currentEditor]
        && [self moveCandidateDown:down];
}
- (BOOL)lumenSetupConsumeReturn {
    NSUInteger at = [list candidate];
    if (at == NSNotFound) return NO;
    [list selectRow:at];
    return YES;
}
@end

@implementation LMSetupEmblem
- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)point { return nil; }
- (void)lmColorsFor:(LMSetupTone)value fill:(unsigned *)fill ink:(unsigned *)ink {
    LMPalette p = LMPaletteCurrent();
    unsigned base = p.canvas, mark = p.dark ? p.accentText : p.accentFill;
    unsigned plate = p.dark ? LMMixHex(p.controlBg, p.accentFill, 0.26) : p.accentSoft;
    if (value == LMSetupToneConsequence) { plate = LMMixHex(base, p.critical, p.dark ? 0.26 : 0.14); mark = p.critical; }
    if (value == LMSetupToneDone) { plate = LMMixHex(base, p.success, p.dark ? 0.26 : 0.16); mark = p.success; }
    if (value == LMSetupToneStopped) { plate = LMMixHex(base, p.warning, p.dark ? 0.24 : 0.22); mark = p.ink; }
    *fill = plate;
    *ink = LMEnsureContrast(mark, plate, p.dark, 3.0);
}
- (void)lmRecolor:(NSNotification *)note {
    [self lmColorsFor:tone fill:&toFill ink:&toInk];
    fromFill = toFill; fromInk = toInk;
    [self setNeedsDisplay:YES];
}
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        toShape = fromShape = 5;
        toIcon = fromIcon = -1;
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(lmRecolor:)
            name:LMAppearanceDidChangeNotification object:nil];
    }
    return self;
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [super dealloc];
}
- (void)setShape:(NSInteger)shape icon:(NSInteger)icon tone:(LMSetupTone)value animated:(BOOL)animated {
    BOOL move = animated && ready && !LMReducedMotion();
    NSTimeInterval now = LMMotionNow();
    fromShape = toShape; fromIcon = toIcon; fromFill = toFill; fromInk = toInk; fromAngle = toAngle;
    toShape = ((shape % 7) + 7) % 7; toIcon = icon; tone = value;
    [self lmColorsFor:tone fill:&toFill ink:&toInk];
    // Each page turns the shape a little further, like a dial.
    toAngle = fromAngle + M_PI / 5.0;
    if (!ready) { fromFill = toFill; fromInk = toInk; }
    ready = YES;
    morph = (LMSpring){0};
    fade = (LMSpring){0};
    LMSpringTargetSpec(&morph, 1, now, LMSpringSpatialDefault, !move);
    LMSpringTargetSpec(&fade, 1, now, LMSpringEffectsDefault, !move);
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    NSRect bounds = [self bounds];
    CGFloat side = MIN(NSWidth(bounds), NSHeight(bounds));
    if (side < 8 || !ready) return;
    NSTimeInterval now = LMMotionNow();
    BOOL moving = LMSpringAdvance(&morph, now);
    moving |= LMSpringAdvance(&fade, now);
    double blend = morph.value, alpha = MIN(1, MAX(0, fade.value));
    CGFloat radius = side / 2.0 - 1, cx = NSMidX(bounds), cy = NSMidY(bounds);
    double angle = fromAngle + (toAngle - fromAngle) * blend;
    const NSInteger samples = 120;
    NSBezierPath *path = [NSBezierPath bezierPath];
    for (NSInteger i = 0; i < samples; i++) {
        double theta = 2.0 * M_PI * i / samples, phi = theta - angle;
        double r = (1.0 - blend) * lmLoadingProfile(fromShape, phi, radius)
                 + blend * lmLoadingProfile(toShape, phi, radius);
        NSPoint point = NSMakePoint(cx + radius * r * cos(theta), cy + radius * r * sin(theta));
        if (i) [path lineToPoint:point]; else [path moveToPoint:point];
    }
    [path closePath];
    [LMRawColor(LMMixHex(fromFill, toFill, alpha)) setFill];
    [path fill];
    CGFloat glyph = round(side * 0.44);
    if (fromIcon >= 0 && alpha < 0.999) {
        NSRect box = NSMakeRect(cx - glyph / 2.0, cy - glyph / 2.0, glyph, glyph);
        LMDrawIcon(fromIcon, box, [LMRawColor(fromInk) colorWithAlphaComponent:1.0 - alpha], LMViewIsRTL(self));
    }
    if (toIcon >= 0) {
        // The arriving symbol grows into place on the same spring as the shape.
        CGFloat size = glyph * (0.7 + 0.3 * blend);
        NSRect box = NSMakeRect(cx - size / 2.0, cy - size / 2.0, size, size);
        LMDrawIcon(toIcon, box, [LMRawColor(toInk) colorWithAlphaComponent:alpha], LMViewIsRTL(self));
    }
    if (moving) LMRequestFrame(self, &requested);
}
@end

@implementation LMSetupPage
+ (instancetype)pageWithIdentifier:(NSString *)identifier title:(NSString *)title
                           message:(NSString *)message {
    LMSetupPage *result = [[self new] autorelease];
    result->identifier = [identifier copy];
    result->title = [title copy];
    result->message = [message copy];
    result->shape = 5;
    result->icon = -1;
    return result;
}
- (void)dealloc {
    [identifier release]; [title release]; [message release];
    [body release]; [focus release];
    [primary release]; [leading release]; [secondary release];
    [super dealloc];
}
@end

// Covers the stage in the canvas color while one page hands over to the next.
@interface LMSetupVeil : NSView {
@public
    CGFloat opacity;
}
@end
@implementation LMSetupVeil
- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)point { return nil; }
- (void)drawRect:(NSRect)dirty {
    if (opacity <= 0.001) return;
    [[LMRawColor(LMPaletteCurrent().canvas) colorWithAlphaComponent:MIN(1, opacity)] setFill];
    NSRectFillUsingOperation(dirty, NSCompositeSourceOver);
}
@end

@interface NSView (LMSetupFormBody)   // LMForm, which a flow does not have to import.
- (CGFloat)contentHeightForWidth:(CGFloat)width;
@end

@interface LMSetupStage : NSView
@end
@implementation LMSetupStage
- (BOOL)isFlipped { return YES; }
@end

// The moving part of one page: its words and its body.
@interface LMSetupSheet : NSView {
@public
    LMSetupPage *page;
    LMScrollView *scroll;
    NSView *content;   // Holds the words and the body, and is taller than the page when they do not fit.
    NSTextField *heading, *explanation;
}
- (id)initWithPage:(LMSetupPage *)source;
- (CGFloat)leadHeightForWidth:(CGFloat)width;
- (CGFloat)leastBodyHeightForWidth:(CGFloat)width;
- (void)placeLead:(NSRect)lead body:(NSRect)area height:(CGFloat)height;
- (BOOL)scrolls;
@end
@implementation LMSetupSheet
- (BOOL)isFlipped { return YES; }
- (void)lmRecolor:(NSNotification *)note {
    LMPalette p = LMPaletteCurrent();
    [heading setTextColor:LMRawColor(p.ink)];
    [explanation setTextColor:LMRawColor(p.muted)];
}
- (id)initWithPage:(LMSetupPage *)source {
    if (!(self = [super initWithFrame:NSZeroRect])) return nil;
    [self setAutoresizesSubviews:NO];
    page = [source retain];
    heading = LMSetupLabel(page->title, LMSetupFont(LMTypeTitleSize, YES));
    explanation = LMSetupLabel(page->message, LMSetupFont(LMTypeBodySize, NO));
    scroll = [[[LMScrollView alloc] initWithFrame:NSZeroRect] autorelease];
    [scroll setBorderType:NSNoBorder];
    [scroll setDrawsBackground:NO];
    [scroll setScrollTextScale:LMSetupTextScale()];
    [scroll setVerticalLineScroll:LMSetupLine(LMTypeBodyHeight)];
    content = [[[LMSetupStage alloc] initWithFrame:NSZeroRect] autorelease];
    [content setAutoresizesSubviews:NO];
    [scroll setDocumentView:content];
    [self addSubview:scroll];
    [content addSubview:heading];
    [content addSubview:explanation];
    if (page->body) [content addSubview:page->body];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(lmRecolor:)
        name:LMAppearanceDidChangeNotification object:nil];
    [self lmRecolor:nil];
    return self;
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    if ([page->body superview] == content) [page->body removeFromSuperview];
    [page release];
    [super dealloc];
}
- (BOOL)scrolls { return NSHeight([content frame]) > NSHeight([scroll bounds]); }
- (CGFloat)leastBodyHeightForWidth:(CGFloat)width {
    if (!page->body) return 0;
    CGFloat least = [page->body respondsToSelector:@selector(lumenSetupLeastHeightForWidth:)]
        ? [(id)page->body lumenSetupLeastHeightForWidth:width]
        // A form as the whole body.
        : [page->body respondsToSelector:@selector(contentHeightForWidth:)] ? [(id)page->body contentHeightForWidth:width] : 0;
    return least > 0 ? ceil(least) : 3 * LMSizeOptionRow;
}
- (CGFloat)leadHeightForWidth:(CGFloat)width {
    [heading setFont:LMSetupFittingFont(page->title, LMTypeTitleSize, YES, width)];
    [explanation setFont:LMSetupFittingFont(page->message, LMTypeBodySize, NO, width)];
    CGFloat h = MAX(LMSetupLine(LMTypeTitleHeight),
        LMSetupTextHeight(LMSetupTitle(page->title, [heading font], width), [heading font], width));
    if ([page->message length])
        h += LMSpace2 + MAX(LMSetupLine(LMTypeBodyHeight), LMSetupTextHeight(page->message, [explanation font], width));
    return h;
}
- (void)placeLead:(NSRect)lead body:(NSRect)area height:(CGFloat)height {
    [scroll setFrame:[self bounds]];
    BOOL tall = height > NSHeight([self bounds]);
    if ([scroll hasVerticalScroller] != tall) [scroll setHasVerticalScroller:tall];
    NSRect whole = NSMakeRect(0, 0, [scroll contentSize].width, MAX(height, NSHeight([self bounds])));
    if (!NSEqualRects([content frame], whole)) [content setFrame:whole];
    if (!tall) [[scroll contentView] scrollToPoint:NSZeroPoint];
    NSString *title = LMSetupTitle(page->title, [heading font], NSWidth(lead));
    if (![[heading stringValue] isEqualToString:title]) [heading setStringValue:title];
    CGFloat titleHeight = MAX(LMSetupLine(LMTypeTitleHeight), LMSetupTextHeight(title, [heading font], NSWidth(lead)));
    [heading setFrame:NSMakeRect(NSMinX(lead), NSMinY(lead), NSWidth(lead), titleHeight)];
    CGFloat y = NSMinY(lead) + titleHeight + LMSpace2;
    [explanation setFrame:NSMakeRect(NSMinX(lead), y, NSWidth(lead),
        MAX(LMSetupLine(LMTypeBodyHeight), LMSetupTextHeight(page->message, [explanation font], NSWidth(lead))))];
    [explanation setHidden:![page->message length]];
    if (page->body && !NSEqualRects([page->body frame], area)) [page->body setFrame:area];
}
@end

typedef struct {
    NSRect stage, emblem, lead, body, actions;
    CGFloat height;   // Of the page's words and body. More than the stage's when they scroll.
    BOOL twoPane;
} LMSetupGeometry;

@interface LMSetupFlow ()
- (void)lmArrange;
- (void)lmFocus;
- (void)lmFollowFocus:(NSNotification *)note;
@end

@implementation LMSetupFlow
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (LMBarButton *)lmButton:(SEL)action {
    LMBarButton *button = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [button setFont:LMSetupFont(LMTypeActionSize, YES)];
    [button setTarget:self];
    [button setAction:action];
    [button setHidden:YES];
    [self addSubview:button];
    return button;
}
- (id)initWithFrame:(NSRect)frame delegate:(id<LMSetupFlowDelegate>)owner {
    if (!(self = [super initWithFrame:frame])) return nil;
    delegate = owner;
    [self setAutoresizesSubviews:NO];
    stage = [[[LMSetupStage alloc] initWithFrame:NSZeroRect] autorelease];
    [stage setAutoresizesSubviews:NO];
    [self addSubview:stage];
    veil = [[[LMSetupVeil alloc] initWithFrame:NSZeroRect] autorelease];
    [veil setHidden:YES];
    [stage addSubview:veil];
    emblem = [[[LMSetupEmblem alloc] initWithFrame:NSZeroRect] autorelease];
    [self addSubview:emblem];
    leadingButton = [self lmButton:@selector(lmLeading:)];
    secondaryButton = [self lmButton:@selector(lmSecondary:)];
    primaryButton = [self lmButton:@selector(lmPrimary:)];
    armed = YES;
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:self selector:@selector(lmRecolor:) name:LMAppearanceDidChangeNotification object:nil];
    [center addObserver:self selector:@selector(lmRecolor:) name:GSThemeDidActivateNotification object:nil];
    [center addObserver:self selector:@selector(lmFollowFocus:) name:NSWindowDidUpdateNotification object:nil];
    return self;
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [clock invalidate];
    [armTimer invalidate];
    [carried removeFromSuperview];
    [carried release];
    [current release]; [outgoing release]; [page release];
    [super dealloc];
}
- (LMSetupPage *)page { return page; }
- (BOOL)isBusy { return busy; }
- (BOOL)isMoving { return clock != nil; }
- (LMBarButton *)buttonFor:(LMSetupAction)action {
    return action == LMSetupActionPrimary ? primaryButton
        : action == LMSetupActionLeading ? leadingButton : secondaryButton;
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    [LMRawColor(p.canvas) setFill];
    NSRectFill(dirty);
    if (![current scrolls]) return;
    // A page that goes on below is divided from the actions, which do not move.
    [LMRawColor(p.border) setFill];
    NSRectFill(NSMakeRect(0, NSMaxY([stage frame]), NSWidth([self bounds]), LMStrokeRule));
}

- (void)lmStyle:(LMBarButton *)button title:(NSString *)title {
    [button setHidden:![title length]];
    if (![title length]) return;
    [button setEnabled:!busy && (armed || button != primaryButton)];
    [button configure:title label:title selected:NO palette:LMPaletteCurrent()];
}
// The button Return presses when no other button has focus: the way forward,
// except on a guarded page, where it is the way back.
- (LMBarButton *)lmDefaultButton {
    return page && LMSetupGuards(page->tone) ? leadingButton : primaryButton;
}
- (void)refreshActions {
    BOOL guarded = LMSetupGuards(page->tone);
    // One coloured button per page: the accent, or red where the page confirms a permanent loss.
    [primaryButton setPrimary:YES];
    [primaryButton setDestructive:page->tone == LMSetupToneConsequence];
    [leadingButton setOutlined:YES];
    [leadingButton setIcon:[page->leading length] ? LMIconBack : -1];
    [secondaryButton setOutlined:YES];
    [primaryButton setKeyEquivalent:guarded ? @"" : @"\r"];
    [leadingButton setKeyEquivalent:guarded ? @"\r" : @""];
    [self lmStyle:primaryButton title:page->primary];
    [self lmStyle:leadingButton title:page->leading];
    [self lmStyle:secondaryButton title:page->secondary];
    [self lmArrange];
}
- (void)lmRecolor:(NSNotification *)note {
    if (page) [self refreshActions];
    [self setNeedsDisplay:YES];
}
- (void)setBusy:(BOOL)flag {
    busy = flag;
    for (LMBarButton *button in [NSArray arrayWithObjects:primaryButton, leadingButton, secondaryButton, nil])
        [button setEnabled:!busy && (armed || button != primaryButton)];
}
// The confirming button sits where Continue sat on the page before. It answers
// only once the page has been in view long enough to have been seen.
- (void)lmArm:(NSTimer *)timer {
    armTimer = nil;
    armed = YES;
    [primaryButton setEnabled:!busy];
}
- (void)lmDisarm {
    [armTimer invalidate];
    armTimer = nil;
    armed = !LMSetupGuards(page->tone);
    if (armed) return;
    armTimer = [NSTimer scheduledTimerWithTimeInterval:LMTimeConfirmArm / 1000.0 target:self
        selector:@selector(lmArm:) userInfo:nil repeats:NO];
    [[NSRunLoop currentRunLoop] addTimer:armTimer forMode:NSEventTrackingRunLoopMode];
    [[NSRunLoop currentRunLoop] addTimer:armTimer forMode:NSModalPanelRunLoopMode];
}

- (CGFloat)lmButtonWidth:(LMBarButton *)button {
    return [button isHidden] ? 0 : MAX(LMSpace10 + LMSpace8, ceil([button fittingSize].width) + 2 * LMSpace2);
}
- (LMSetupGeometry)lmGeometryFor:(LMSetupSheet *)sheet placeButtons:(BOOL)place {
    LMSetupGeometry g;
    NSRect b = [self bounds];
    BOOL rtl = LMViewIsRTL(self);
    CGFloat inset = LMPageInset(NSWidth(b));
    // Larger words need wider columns to keep as many of them on a line.
    CGFloat text = LMSetupTextScale(), leadWidth = ceil(LMLayoutSetupLead * text), bodyMost = ceil(LMLayoutSetupBodyMax * text);
    CGFloat content = MAX(1, MIN(NSWidth(b) - 2 * inset, ceil(LMLayoutSetupMax * text)));
    g.twoPane = content >= LMLayoutSetupTwoPaneMin * text;
    CGFloat gap = LMSpace9, bodyWidth, groupWidth;
    if (g.twoPane) {
        bodyWidth = MIN(content - leadWidth - gap, bodyMost);
        groupWidth = leadWidth + gap + bodyWidth;
    } else {
        bodyWidth = groupWidth = MIN(content, bodyMost);
    }
    CGFloat x = floor((NSWidth(b) - groupWidth) / 2.0);
    // Actions keep their places from page to page. Stack them when they cannot share a row.
    CGFloat control = LMSetupControl(), widths[3], total = 0, widest = 0;
    LMBarButton *buttons[3] = { leadingButton, secondaryButton, primaryButton };
    int shown = 0;
    // An action shows its whole label. The size gives way only where one is wider than the page.
    for (int i = 0; i < 3; i++) {
        [buttons[i] setFont:LMSetupFont(LMTypeActionSize, YES)];
        widest = MAX(widest, [self lmButtonWidth:buttons[i]]);
    }
    if (widest > groupWidth) for (int i = 0; i < 3; i++)
        [buttons[i] setFont:LMFont(MAX(LMTypeActionSize, floor(LMTypeActionSize * text * groupWidth / widest)), YES)];
    for (int i = 0; i < 3; i++) {
        widths[i] = [self lmButtonWidth:buttons[i]];
        if (widths[i] > 0) { total += widths[i] + (shown ? LMSpace2 : 0); shown++; }
    }
    BOOL stacked = total > groupWidth;
    CGFloat actionsHeight = !shown ? 0 : stacked ? shown * control + (shown - 1) * LMSpace2 : control;
    CGFloat bottom = NSHeight(b) - (g.twoPane ? LMSpace6 : inset);
    g.actions = NSMakeRect(x, bottom - actionsHeight, groupWidth, actionsHeight);
    if (place) {
        CGFloat y = NSMinY(g.actions), right = NSMaxX(g.actions);
        for (int i = 0; i < 3; i++) {
            if (widths[i] <= 0) continue;
            NSRect frame;
            if (stacked) { frame = NSMakeRect(x, y, groupWidth, control); y += control + LMSpace2; }
            else if (i == 0) frame = NSMakeRect(x, y, widths[i], control);
            else frame = NSZeroRect;
            if (!NSIsEmptyRect(frame)) [buttons[i] setFrame:LMLogicalRect(b, frame, rtl)];
        }
        if (!stacked) {
            for (int i = 2; i >= 1; i--) {
                if (widths[i] <= 0) continue;
                right -= widths[i];
                [buttons[i] setFrame:LMLogicalRect(b, NSMakeRect(right, y, widths[i], control), rtl)];
                right -= LMSpace2;
            }
        }
    }
    CGFloat top = g.twoPane ? LMSpace8 : inset;
    CGFloat stageBottom = NSMinY(g.actions) - (shown ? LMSpace6 : 0);
    g.stage = NSMakeRect(0, 0, NSWidth(b), MAX(1, stageBottom));
    CGFloat available = stageBottom - top;
    CGFloat least = [sheet leastBodyHeightForWidth:bodyWidth];
    if (g.twoPane) {
        CGFloat leadHeight = [sheet leadHeightForWidth:leadWidth], emblemHeight = LMSizeSetupEmblem + LMSpace6;
        // The symbol stays put, so a page that scrolls goes without it.
        BOOL showEmblem = MAX(emblemHeight + leadHeight, least) <= available;
        if (!showEmblem) emblemHeight = 0;
        g.emblem = showEmblem ? NSMakeRect(x, top, LMSizeSetupEmblem, LMSizeSetupEmblem) : NSZeroRect;
        g.lead = NSMakeRect(x, top + emblemHeight, leadWidth, MAX(1, available - emblemHeight));
        g.body = NSMakeRect(x + leadWidth + gap, top, bodyWidth, MAX(1, MAX(available, least)));
        g.height = MAX(top + leadHeight, NSMaxY(g.body));
    } else {
        // A page that scrolls leaves the scroller a place of its own beside the column.
        CGFloat left = x, column = groupWidth;
        CGFloat room = [NSScroller scrollerWidth] + LMSpace1 - (NSWidth(b) - x - groupWidth);
        for (int pass = 0; pass < 2; pass++) {
            CGFloat leadHeight = [sheet leadHeightForWidth:column];
            // A short window gives its height to the decision before the ornament:
            // three rows of a list, or more where the body says what it needs.
            CGFloat needed = MAX(3 * LMSizeOptionRow, least);
            NSView *body = sheet->page->body;
            if ([body respondsToSelector:@selector(lumenSetupNeededHeightForWidth:)])
                needed = MAX(needed, [(id)body lumenSetupNeededHeightForWidth:column]);
            BOOL showEmblem = available - leadHeight - LMSizeSetupEmblemCompact - LMSpace4 - LMSpace6 >= needed;
            g.emblem = showEmblem ? NSMakeRect(x, top, LMSizeSetupEmblemCompact, LMSizeSetupEmblemCompact) : NSZeroRect;
            CGFloat y = showEmblem ? NSMaxY(g.emblem) + LMSpace4 : top;
            g.lead = NSMakeRect(left, y, column, leadHeight);
            // When space is tight, give the document the extra half-gap too.
            y += leadHeight + (showEmblem ? LMSpace6 : LMSpace3);
            g.body = NSMakeRect(left, y, column, MAX(1, MAX(stageBottom - y, least)));
            g.height = NSMaxY(g.body);
            if (pass || room <= 0 || g.height <= NSHeight(g.stage)) break;
            column -= room;
            if (rtl) left += room;
            least = [sheet leastBodyHeightForWidth:column];
        }
    }
    // What scrolls ends with some air, so its end looks like one.
    if (g.height > NSHeight(g.stage)) g.height += LMSpace4;
    g.emblem = LMLogicalRect(b, g.emblem, rtl);
    g.lead = LMLogicalRect(b, g.lead, rtl);
    g.body = LMLogicalRect(b, g.body, rtl);
    return g;
}
- (void)lmPlace:(LMSetupSheet *)sheet geometry:(LMSetupGeometry)g offset:(CGFloat)offset {
    if (!sheet) return;
    NSRect frame = NSMakeRect(round(offset), 0, NSWidth(g.stage), NSHeight(g.stage));
    if (!NSEqualRects([sheet frame], frame)) [sheet setFrame:frame];
    [sheet placeLead:g.lead body:g.body height:g.height];
}
// The keyboard never works out of sight: when it moves within a page that
// scrolls, the page follows. The start of a page is shown first.
- (void)lmFollowFocus:(NSNotification *)note {
    if (![self window] || [note object] != [self window] || clock || !current) return;
    id focus = [[self window] firstResponder];
    if ([focus isKindOfClass:[NSTextView class]] && [focus isFieldEditor]) focus = [focus delegate];
    NSView *content = current->content;
    if (![current scrolls] || ![focus isKindOfClass:[NSView class]] || ![focus isDescendantOf:content]) {
        followed = NSZeroRect;
        arriving = NO;
        return;
    }
    NSRect part = [focus bounds];
    LMRowList *rows = [focus isKindOfClass:[LMRowList class]] ? focus : nil;
    if (rows && [rows focusedRow] != NSNotFound) part = [rows rectForRow:[rows focusedRow]];
    part = [content convertRect:part fromView:focus];
    // A list that scrolls in the page shows its row itself. The page shows the list.
    NSScrollView *inner = [focus enclosingScrollView];
    if (inner && inner != current->scroll) part = NSIntersectionRect(part, [content convertRect:[inner bounds] fromView:inner]);
    if (NSIsEmptyRect(part) || NSEqualRects(part, followed)) return;
    followed = part;
    if (arriving) { arriving = NO; return; }
    // With the label above a field and the line below it.
    CGFloat around = LMSetupLine(LMTypeLabelHeight) + LMSpace3;
    [content scrollRectToVisible:NSIntersectionRect(NSInsetRect(part, 0, -around), [content bounds])];
}
// Text with nothing to choose in it is read with the same keys as any page.
- (void)keyDown:(NSEvent *)event {
    NSString *keys = [event charactersIgnoringModifiers];
    unichar c = [keys length] == 1 ? [keys characterAtIndex:0] : 0;
    NSRect seen = [current->scroll documentVisibleRect];
    CGFloat line = 2 * LMSetupLine(LMTypeBodyHeight), page_ = MAX(line, NSHeight(seen) - line), by = 0;
    if (c == NSDownArrowFunctionKey) by = line;
    else if (c == NSUpArrowFunctionKey) by = -line;
    else if (c == NSPageDownFunctionKey) by = page_;
    else if (c == NSPageUpFunctionKey) by = -page_;
    else if (c == NSHomeFunctionKey) by = -NSMinY(seen);
    else if (c == NSEndFunctionKey) by = NSHeight([current->content frame]);
    if (!by || ![current scrolls]) { [super keyDown:event]; return; }
    CGFloat y = MIN(NSHeight([current->content frame]) - NSHeight(seen), MAX(0, NSMinY(seen) + by));
    [current->content scrollPoint:NSMakePoint(NSMinX(seen), y)];
}
- (void)lmArrange {
    if (layingOut || !current) return;
    layingOut = YES;
    LMSetupGeometry g = [self lmGeometryFor:current placeButtons:YES];
    [stage setFrame:g.stage];
    [veil setFrame:[stage bounds]];
    [emblem setHidden:NSIsEmptyRect(g.emblem)];
    if (!NSIsEmptyRect(g.emblem)) [emblem setFrame:g.emblem];
    CGFloat shift = LMSizeSetupTravel * direction;
    [self lmPlace:current geometry:g offset:phase == 2 ? shift * travel.value : 0];
    if (outgoing) {
        LMSetupGeometry old = [self lmGeometryFor:outgoing placeButtons:NO];
        [self lmPlace:outgoing geometry:old offset:-shift * MIN(1, MAX(0, fade.value))];
    }
    layingOut = NO;
}
- (void)resizeSubviewsWithOldSize:(NSSize)old {
    [super resizeSubviewsWithOldSize:old];
    if (clock) [self settle];
    [self lmArrange];
}
- (NSRect)bodyFrameForPage:(LMSetupPage *)target {
    LMSetupSheet *probe = [[[LMSetupSheet alloc] initWithPage:target] autorelease];
    // A probe must not take the body away from the sheet that shows it.
    NSView *keeper = [target->body superview] == probe->content ? nil : [target->body superview];
    LMBarButton *buttons[3] = { leadingButton, secondaryButton, primaryButton };
    NSString *titles[3] = { target->leading, target->secondary, target->primary };
    BOOL hidden[3];
    for (int i = 0; i < 3; i++) { hidden[i] = [buttons[i] isHidden]; [buttons[i] setHidden:![titles[i] length]]; }
    LMSetupGeometry g = [self lmGeometryFor:probe placeButtons:NO];
    for (int i = 0; i < 3; i++) [buttons[i] setHidden:hidden[i]];
    if (target->body && [target->body superview] == probe->content) {
        [target->body removeFromSuperview];
        if (keeper) [keeper addSubview:target->body];
    }
    return g.body;
}

- (void)lmFocus {
    NSWindow *window = [self window];
    if (!window) return;
    followed = NSZeroRect;
    arriving = YES;
    NSView *first = page->focus;
    if (!first && !LMSetupGuards(page->tone) && [page->body acceptsFirstResponder]) first = page->body;
    if (!first || [first isHiddenOrHasHiddenAncestor]) {
        LMBarButton *safe = [self lmDefaultButton];
        first = [safe isHidden] ? nil : safe;
    }
    [window makeFirstResponder:first];
    [window recalculateKeyViewLoop];
    NSString *spoken = [page->message length]
        ? [NSString stringWithFormat:@"%@. %@", page->title, page->message] : page->title;
    LMSetupAnnounce(self, spoken);
}
- (void)lmApplyMotion {
    veil->opacity = phase ? MIN(1, MAX(0, fade.value)) : 0;
    [veil setHidden:veil->opacity <= 0.001];
    [self lmArrange];
    if (carried) {
        CGFloat t = carry.value;
        NSRect a = carryFrom, b = carryTo;
        [carried setFrame:NSMakeRect(round(NSMinX(a) + (NSMinX(b) - NSMinX(a)) * t),
            round(NSMinY(a) + (NSMinY(b) - NSMinY(a)) * t),
            round(NSWidth(a) + (NSWidth(b) - NSWidth(a)) * t),
            round(NSHeight(a) + (NSHeight(b) - NSHeight(a)) * t))];
        if ([carried respondsToSelector:@selector(setCarryProgress:)])
            [(id<LMSetupCarried>)carried setCarryProgress:t];
        [carried setNeedsDisplay:YES];
    }
    [stage setNeedsDisplay:YES];
}
- (void)settle {
    BOOL moved = clock != nil || outgoing != nil || carried != nil;
    [clock invalidate];
    clock = nil;
    BOOL wasLeaving = phase == 1;
    phase = 0;
    fade = travel = carry = (LMSpring){0};
    if (outgoing) {
        [outgoing removeFromSuperview];
        [outgoing release];
        outgoing = nil;
    }
    [current setHidden:NO];
    if (carried) {
        [carried removeFromSuperview];
        [carried release];
        carried = nil;
    }
    veil->opacity = 0;
    [veil setHidden:YES];
    [self lmArrange];
    [self setNeedsDisplay:YES];
    if (wasLeaving) [self lmFocus];
    if (moved && [delegate respondsToSelector:@selector(setupFlowDidSettle:)]) [delegate setupFlowDidSettle:self];
}
- (void)lmTick:(NSTimer *)timer {
    NSTimeInterval now = LMMotionNow();
    if (LMReducedMotion()) { [self settle]; return; }
    BOOL fading = LMSpringAdvance(&fade, now);
    BOOL flying = carried && LMSpringAdvance(&carry, now);
    if (phase == 1 && (!fading || fade.value > 0.97)) {
        // The old page has gone. Bring the new one in from the far side.
        [outgoing removeFromSuperview];
        [outgoing release];
        outgoing = nil;
        [current setHidden:NO];
        phase = 2;
        fade = (LMSpring){.value = 1, .destination = 1};
        LMSpringTargetSpec(&fade, 0, now, LMSpringEffectsDefault, NO);
        travel = (LMSpring){.value = 1, .destination = 1};
        LMSpringTargetSpatial(&travel, 0, now, LMSpringSpatialDefault, 0.25 / LMSizeSetupTravel, NO);
        [self lmFocus];
        fading = YES;
    }
    BOOL moving = phase == 2 && LMSpringAdvance(&travel, now);
    if (phase == 2 && !fading && !moving && !flying) { [self settle]; return; }
    [self lmApplyMotion];
}
- (void)carry:(NSView *)view from:(NSRect)start to:(NSRect)end {
    if (carried) { [carried removeFromSuperview]; [carried release]; }
    carried = [view retain];
    carryFrom = start;
    carryTo = end;
}
- (void)present:(LMSetupPage *)next forward:(BOOL)forward animated:(BOOL)animated {
    NSView *pending = [carried retain];
    NSRect from = carryFrom, to = carryTo;
    [carried release]; carried = nil;
    [self settle];
    carried = pending; carryFrom = from; carryTo = to;
    BOOL move = animated && current && [self window] && !LMReducedMotion();
    [[self window] makeFirstResponder:nil];
    [page autorelease];
    page = [next retain];
    [self lmDisarm];
    LMSetupSheet *incoming = [[LMSetupSheet alloc] initWithPage:page];
    [emblem setShape:page->shape icon:page->icon tone:page->tone animated:move];
    if (!move) {
        [current removeFromSuperview];
        [current release];
        current = incoming;
        [stage addSubview:current positioned:NSWindowBelow relativeTo:veil];
        [self refreshActions];
        if (carried) { [carried removeFromSuperview]; [carried release]; carried = nil; }
        [self lmFocus];
        [self setNeedsDisplay:YES];
        if ([delegate respondsToSelector:@selector(setupFlowDidSettle:)]) [delegate setupFlowDidSettle:self];
        return;
    }
    outgoing = current;
    current = incoming;
    [current setHidden:YES];
    [stage addSubview:current positioned:NSWindowBelow relativeTo:veil];
    direction = (forward ? 1 : -1) * (LMViewIsRTL(self) ? -1 : 1);
    phase = 1;
    NSTimeInterval now = LMMotionNow();
    fade = (LMSpring){0};
    LMSpringTargetSpec(&fade, 1, now, LMSpringEffectsFast, NO);
    if (carried) {
        [self addSubview:carried];
        [carried setFrame:carryFrom];
        carry = (LMSpring){0};
        LMSpringTargetSpatial(&carry, 1, now, LMSpringSpatialSlow, 0.002, NO);
    }
    // Labels, enabled state and key equivalents change at once. Only pixels follow.
    [self refreshActions];
    [self lmApplyMotion];
    clock = [NSTimer scheduledTimerWithTimeInterval:1.0 / 60 target:self
        selector:@selector(lmTick:) userInfo:nil repeats:YES];
    [[NSRunLoop currentRunLoop] addTimer:clock forMode:NSEventTrackingRunLoopMode];
    [[NSRunLoop currentRunLoop] addTimer:clock forMode:NSModalPanelRunLoopMode];
}

- (void)lmSend:(LMSetupAction)action from:(id)sender {
    if (busy || !page || (action == LMSetupActionPrimary && !armed)) return;
    NSEvent *event = [NSApp currentEvent];
    if ([event type] == NSKeyDown && [event isARepeat]) return;
    LMBarButton *button = [self buttonFor:action];
    if ([button isHidden] || ![button isEnabled]) return;
    if (sender != button) [button acknowledgePress];
    [delegate setupFlow:self perform:action];
}
- (void)lmPrimary:(id)sender { [self lmSend:LMSetupActionPrimary from:sender]; }
- (void)lmLeading:(id)sender { [self lmSend:LMSetupActionLeading from:sender]; }
- (void)lmSecondary:(id)sender { [self lmSend:LMSetupActionSecondary from:sender]; }
// Escape goes back. A stopped page goes back only when it offers a way back.
- (void)cancelOperation:(id)sender {
    if (page->tone != LMSetupToneStopped || [page->leading length]) [self lmSend:LMSetupActionLeading from:nil];
}
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    NSString *keys = [event charactersIgnoringModifiers];
    unichar c = [keys length] == 1 ? [keys characterAtIndex:0] : 0;
    NSUInteger flags = [event modifierFlags] & (NSControlKeyMask | NSAlternateKeyMask | NSCommandKeyMask);
    if (!flags && page && [self window]) {
        NSResponder *focus = [[self window] firstResponder];
        if ([focus isKindOfClass:[NSTextView class]] && [(NSTextView *)focus hasMarkedText]) return NO;
        if (c == '\r' || c == 3) {
            // A focused button answers for itself, and a list's highlighted match comes first.
            if ([focus isKindOfClass:[NSButton class]] && focus != [self lmDefaultButton]) return NO;
            if ([page->body respondsToSelector:@selector(lumenSetupConsumeReturn)]
                && [(id)page->body lumenSetupConsumeReturn]) return YES;
        }
        if (c == 27) { [self cancelOperation:nil]; return YES; }
        // A field's editor keeps the arrows to itself. A searchable list wants them.
        if ((c == NSUpArrowFunctionKey || c == NSDownArrowFunctionKey)
            && [page->body respondsToSelector:@selector(lumenSetupMoveCandidateDown:)]
            && [(id)page->body lumenSetupMoveCandidateDown:c == NSDownArrowFunctionKey]) return YES;
    }
    return [super performKeyEquivalent:event];
}
- (NSString *)accessibilityLabel { return page->title; }
@end

@implementation LMSetupPane
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        labels = [NSMutableArray new];
        roles = [NSMutableArray new];
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(recolor:)
            name:LMAppearanceDidChangeNotification object:nil];
    }
    return self;
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [labels release]; [roles release];
    [super dealloc];
}
- (BOOL)isFlipped { return YES; }
- (void)recolor:(NSNotification *)note {
    LMPalette p = LMPaletteCurrent();
    for (NSUInteger i = 0; i < [labels count]; i++) {
        LMSetupRole role = [[roles objectAtIndex:i] intValue];
        unsigned color = role == LMSetupRoleInk ? p.ink : role == LMSetupRoleMuted ? p.muted
            : (p.dark ? LMPaletteDarkDanger : LMPaletteLightDanger);
        [[labels objectAtIndex:i] setTextColor:LMRawColor(color)];
    }
    [self setNeedsDisplay:YES];
}
- (NSTextField *)label:(NSString *)text font:(NSFont *)font role:(LMSetupRole)role {
    NSTextField *field = LMSetupLabel(text, font);
    [labels addObject:field];
    [roles addObject:[NSNumber numberWithInt:role]];
    [self addSubview:field];
    [self recolor:nil];
    return field;
}
- (void)setRole:(LMSetupRole)role forLabel:(NSTextField *)label {
    NSUInteger i = [labels indexOfObjectIdenticalTo:label];
    if (i == NSNotFound) return;
    [roles replaceObjectAtIndex:i withObject:[NSNumber numberWithInt:role]];
    [self recolor:nil];
}
- (CGFloat)place:(NSTextField *)label x:(CGFloat)x y:(CGFloat)y width:(CGFloat)width minimum:(CGFloat)line {
    CGFloat h = MAX(line, LMSetupTextHeight([label stringValue], [label font], width));
    [label setFrame:NSMakeRect(x, y, width, h)];
    return y + h;
}
- (CGFloat)heightForWidth:(CGFloat)width { return 0; }
- (CGFloat)lumenSetupLeastHeightForWidth:(CGFloat)width { return [self heightForWidth:width]; }
- (void)arrange {}
- (void)fitPage {
    NSView *view = [self superview];
    while (view && ![view isKindOfClass:[LMSetupFlow class]]) view = [view superview];
    [(LMSetupFlow *)view lmArrange];
}
- (void)resizeSubviewsWithOldSize:(NSSize)old {
    [super resizeSubviewsWithOldSize:old];
    [self arrange];
}
@end

@implementation LMSetupWaiting
- (id)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    indicator = [[[LMLoadingIndicator alloc] initWithFrame:NSZeroRect] autorelease];
    [indicator setContained:YES];
    [self addSubview:indicator];
    reason = [self label:@"" font:LMSetupFont(LMTypeBodySize, NO) role:LMSetupRoleInk];
    return self;
}
- (void)setReason:(NSString *)text working:(BOOL)working {
    [reason setStringValue:text ?: @""];
    [indicator setLabel:text];
    [indicator setActive:working];
    [indicator setWorkingDelayed:working];
    [indicator setHidden:!working];
    [self arrange];
}
- (CGFloat)heightForWidth:(CGFloat)width {
    CGFloat x = [indicator isHidden] ? 0 : LMSizeLoadingContainer + LMSpace3;
    return MAX(LMSizeLoadingContainer, LMSetupTextHeight([reason stringValue], [reason font], width - x));
}
- (void)arrange {
    CGFloat width = NSWidth([self bounds]);
    BOOL shown = ![indicator isHidden];
    [indicator setFrame:NSMakeRect(0, 0, LMSizeLoadingContainer, LMSizeLoadingContainer)];
    CGFloat x = shown ? LMSizeLoadingContainer + LMSpace3 : 0;
    CGFloat h = LMSetupTextHeight([reason stringValue], [reason font], width - x);
    [reason setFrame:NSMakeRect(x, shown ? MAX(0, round((LMSizeLoadingContainer - h) / 2.0)) : 0,
        MAX(1, width - x), MAX(LMSetupLine(LMTypeBodyHeight), h))];
}
@end

@implementation LMSetupChooser
- (id)initWithName:(NSString *)name searchable:(BOOL)searchable compact:(BOOL)compact {
    if (!(self = [super initWithFrame:NSZeroRect])) return nil;
    picker = [[[LMOptionPicker alloc] initWithFrame:NSZeroRect name:name searchable:searchable compact:compact] autorelease];
    [self addSubview:picker];
    waiting = [[[LMSetupWaiting alloc] initWithFrame:NSZeroRect] autorelease];
    [waiting setHidden:YES];
    [self addSubview:waiting];
    caption = [self label:@"" font:LMSetupFont(LMTypeLabelSize, NO) role:LMSetupRoleMuted];
    return self;
}
- (LMOptionPicker *)picker { return picker; }
- (BOOL)acceptsFirstResponder { return NO; }
- (BOOL)lumenSetupConsumeReturn { return ![picker isHidden] && [picker lumenSetupConsumeReturn]; }
- (BOOL)lumenSetupMoveCandidateDown:(BOOL)down { return ![picker isHidden] && [picker lumenSetupMoveCandidateDown:down]; }
- (void)setCaption:(NSString *)text attention:(BOOL)attention {
    BOOL changed = ![[caption stringValue] isEqual:text ?: @""];
    [caption setStringValue:text ?: @""];
    [self setRole:attention ? LMSetupRoleAttention : LMSetupRoleMuted forLabel:caption];
    // A longer line than the room kept for it takes that from the list.
    if (changed) { [self arrange]; [self fitPage]; }
    if (changed && attention) {
        [caption scrollRectToVisible:[caption bounds]];
        LMSetupAnnounce(caption, text);
    }
}
- (void)setOptions:(NSArray *)options selected:(NSString *)key {
    [picker setOptions:options selected:key];
    [self arrange];
    [self fitPage];
}
- (void)setExtra:(LMSetupPane *)view {
    extra = view;
    [self addSubview:view];
    [self arrange];
}
- (void)setWaiting:(NSString *)reason {
    [waiting setReason:reason working:reason != nil];
    [waiting setHidden:reason == nil];
    [picker setHidden:reason != nil];
    [self arrange];
    [self fitPage];
}
// Room for two lines is always kept, so a line that comes and goes moves nothing.
// A sentence that needs more in a narrow window is shown whole.
- (CGFloat)lmCaptionHeightForWidth:(CGFloat)width {
    return MAX(2 * LMSetupLine(LMTypeLabelHeight),
        LMSpace1 + LMSetupTextHeight([caption stringValue], [caption font], MAX(1, width)));
}
- (CGFloat)lumenSetupLeastHeightForWidth:(CGFloat)width {
    return ([waiting isHidden] ? [picker leastHeightForWidth:width] : [waiting heightForWidth:width]) + LMSpace2
        + (extra ? [extra heightForWidth:width] + LMSpace3 : 0) + [self lmCaptionHeightForWidth:width];
}
- (void)arrange {
    NSRect b = [self bounds];
    CGFloat width = NSWidth(b), captionHeight = [self lmCaptionHeightForWidth:width];
    CGFloat extraHeight = extra ? [extra heightForWidth:width] + LMSpace3 : 0;
    // The list takes what the lines under it leave. A short list keeps them close.
    CGFloat room = MAX(1, NSHeight(b) - captionHeight - extraHeight - LMSpace2);
    CGFloat height = MIN(room, [picker restingHeightForWidth:width]);
    if (![waiting isHidden]) height = MIN(room, [waiting heightForWidth:width]);
    [picker setFrame:NSMakeRect(0, 0, width, MAX(1, height))];
    [waiting setFrame:NSMakeRect(0, 0, width, [waiting heightForWidth:width])];
    CGFloat y = height + LMSpace2;
    if (extra) [extra setFrame:NSMakeRect(0, y + LMSpace3, width, extraHeight - LMSpace3)];
    [caption setFrame:NSMakeRect(0, y + extraHeight + LMSpace1, width, captionHeight - LMSpace1)];
}
@end

@implementation LMSetupGallery
- (id)initWithName:(NSString *)name {
    if (!(self = [super initWithFrame:NSZeroRect])) return nil;
    scroll = [[[LMScrollView alloc] initWithFrame:NSZeroRect] autorelease];
    [scroll setBorderType:NSNoBorder];
    [scroll setDrawsBackground:NO];
    [scroll setVerticalLineScroll:LMSizeOptionTileMin];
    grid = [[[LMOptionGrid alloc] initWithFrame:NSZeroRect] autorelease];
    [grid setName:name];
    [scroll setDocumentView:grid];
    [self addSubview:scroll];
    caption = [self label:@"" font:LMSetupFont(LMTypeLabelSize, NO) role:LMSetupRoleMuted];
    return self;
}
- (LMOptionGrid *)grid { return grid; }
- (BOOL)acceptsFirstResponder { return NO; }
- (void)setOptions:(NSArray *)options selected:(NSString *)key {
    [grid setOptions:options selected:key];
    [self arrange];
    [self fitPage];
}
- (LMBarButton *)lmAction:(LMBarButton *)button title:(NSString *)title target:(id)target selector:(SEL)selector {
    if (!button) {
        button = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [button setFont:LMSetupFont(LMTypeActionSize, YES)];
        [button setOutlined:YES];
        // Tab reaches the actions in the order they read, after the pictures.
        [self addSubview:button];
    }
    [button setTarget:target];
    [button setAction:selector];
    [button configure:title label:title selected:NO palette:LMPaletteCurrent()];
    return button;
}
- (LMBarButton *)setAction:(NSString *)title target:(id)target selector:(SEL)selector {
    BOOL fresh = !action;
    action = [self lmAction:action title:title target:target selector:selector];
    if (fresh && second) {
        // The second stays after the first, whichever was set first.
        [[second retain] autorelease];
        [second removeFromSuperview];
        [self addSubview:second];
    }
    [self arrange];
    return action;
}
- (LMBarButton *)setSecondAction:(NSString *)title target:(id)target selector:(SEL)selector {
    if ([title length]) second = [self lmAction:second title:title target:target selector:selector];
    else {
        [second removeFromSuperview];
        second = nil;
    }
    [self arrange];
    return second;
}
- (void)recolor:(NSNotification *)note {
    [super recolor:note];
    if (action) [action configure:[action title] label:[action title] selected:NO palette:LMPaletteCurrent()];
    if (second) [second configure:[second title] label:[second title] selected:NO palette:LMPaletteCurrent()];
}
- (void)setCaption:(NSString *)text attention:(BOOL)attention {
    BOOL changed = ![[caption stringValue] isEqual:text ?: @""];
    [caption setStringValue:text ?: @""];
    [self setRole:attention ? LMSetupRoleAttention : LMSetupRoleMuted forLabel:caption];
    if (!changed) return;
    // A longer line takes the room it needs.
    [self arrange];
    [self fitPage];
    if (attention) [caption scrollRectToVisible:[caption bounds]];
    LMSetupAnnounce(caption, text);
}
- (CGFloat)lmActionWidth:(LMBarButton *)button within:(CGFloat)width {
    return button ? MIN(width, MAX(LMSpace10 + LMSpace8, ceil([button fittingSize].width) + 2 * LMSpace2)) : 0;
}
// Two actions share a row while both fit. Otherwise each takes the full width, one under the other.
- (BOOL)lmStacksAt:(CGFloat)width {
    return action && second && [self lmActionWidth:action within:width] + LMSpace2 + [self lmActionWidth:second within:width] > width;
}
- (CGFloat)lmActionsHeightAt:(CGFloat)width {
    return !(action || second) ? 0 : LMSpace4 + LMSetupControl() + ([self lmStacksAt:width] ? LMSpace2 + LMSetupControl() : 0);
}
- (CGFloat)lmCaptionHeightAt:(CGFloat)width {
    return MAX(2 * LMSetupLine(LMTypeLabelHeight), LMSetupTextHeight([caption stringValue], [caption font], width));
}
// The actions, the line, and a row and a half of pictures, which shows that there are more.
- (CGFloat)lumenSetupLeastHeightForWidth:(CGFloat)width {
    return MIN([grid heightForWidth:width], ceil(1.5 * LMSizeOptionTile)) + [self lmActionsHeightAt:width] + LMSpace2
        + [self lmCaptionHeightAt:width];
}
- (void)arrange {
    NSRect b = [self bounds];
    CGFloat width = NSWidth(b), captionHeight = [self lmCaptionHeightAt:width], control = LMSetupControl();
    CGFloat first = [self lmActionWidth:action within:width], other = [self lmActionWidth:second within:width];
    BOOL stacked = [self lmStacksAt:width];
    CGFloat actionHeight = [self lmActionsHeightAt:width];
    // The pictures take what the lines under them leave, and scroll only when they must.
    CGFloat room = MAX(1, NSHeight(b) - actionHeight - LMSpace2 - captionHeight);
    BOOL fits = [grid heightForWidth:width] <= room;
    if ([scroll hasVerticalScroller] == fits) [scroll setHasVerticalScroller:!fits];
    CGFloat height = fits ? [grid heightForWidth:width] : room;
    [scroll setFrame:NSMakeRect(0, 0, width, MAX(1, height))];
    [grid fitWidth:[scroll contentSize].width];
    CGFloat y = height;
    BOOL rtl = LMViewIsRTL(self);
    if (stacked) {
        [action setFrame:NSMakeRect(0, y + LMSpace4, width, control)];
        [second setFrame:NSMakeRect(0, y + LMSpace4 + control + LMSpace2, width, control)];
    } else {
        if (action) [action setFrame:LMLogicalRect(b, NSMakeRect(0, y + LMSpace4, first, control), rtl)];
        if (second) [second setFrame:LMLogicalRect(b, NSMakeRect(action ? first + LMSpace2 : 0, y + LMSpace4, other, control), rtl)];
    }
    y += actionHeight;
    [caption setFrame:NSMakeRect(0, y + LMSpace2, width, captionHeight)];
}
@end

@implementation LMSetupDocument
- (id)initWithName:(NSString *)name text:(NSString *)body {
    if (!(self = [super initWithFrame:NSZeroRect])) return nil;
    scroll = [[[LMScrollView alloc] initWithFrame:NSZeroRect] autorelease];
    [scroll setBorderType:NSNoBorder];
    [scroll setDrawsBackground:NO];
    [scroll setHasVerticalScroller:YES];
    reader = [[[NSTextView alloc] initWithFrame:NSZeroRect] autorelease];
    [reader setRichText:NO];
    [reader setEditable:NO];
    [reader setSelectable:YES];
    [reader setDrawsBackground:NO];
    [reader setFont:LMSetupFont(LMTypeLabelSize, NO)];
    [reader setTextContainerInset:NSMakeSize(LMSpace3, LMSpace3)];
    [reader setVerticallyResizable:YES];
    [reader setHorizontallyResizable:NO];
    [reader setAutoresizingMask:NSViewWidthSizable];
    [[reader textContainer] setWidthTracksTextView:YES];
    [scroll setDocumentView:reader];
    [self addSubview:scroll];
    list = [[[LMOptionList alloc] initWithFrame:NSZeroRect] autorelease];
    [list setName:name];
    [self addSubview:list];
    caption = [self label:@"" font:LMSetupFont(LMTypeLabelSize, NO) role:LMSetupRoleMuted];
    [self setText:body];
    return self;
}
- (LMOptionList *)list { return list; }
- (BOOL)acceptsFirstResponder { return NO; }
- (NSString *)text { return [[[reader string] copy] autorelease]; }
- (void)setText:(NSString *)body {
    [reader setString:body ?: @""];
    [reader setTextColor:LMRawColor(LMPaletteCurrent().ink)];
    [reader scrollRangeToVisible:NSMakeRange(0, 0)];
}
- (void)setOptions:(NSArray *)options selected:(NSString *)key {
    [list setOptions:options selected:key];
    [self arrange];
    [self fitPage];
}
- (void)setCaption:(NSString *)text attention:(BOOL)attention {
    BOOL changed = ![[caption stringValue] isEqual:text ?: @""];
    [caption setStringValue:text ?: @""];
    [self setRole:attention ? LMSetupRoleAttention : LMSetupRoleMuted forLabel:caption];
    if (!changed) return;
    // A longer line takes the room it needs.
    [self arrange];
    [self fitPage];
    if (attention) [caption scrollRectToVisible:[caption bounds]];
    LMSetupAnnounce(caption, text);
}
- (void)recolor:(NSNotification *)note {
    [super recolor:note];
    [reader setTextColor:LMRawColor(LMPaletteCurrent().ink)];
}
// The text sits on a plate of its own, so it reads as a document and not as the page.
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    NSRect plate = NSInsetRect([scroll frame], LMStrokeRule / 2.0, LMStrokeRule / 2.0);
    NSBezierPath *shape = [NSBezierPath bezierPathWithRoundedRect:plate xRadius:LMRadiusControl yRadius:LMRadiusControl];
    [LMRawColor(p.controlBg) setFill]; [shape fill];
    [LMRawColor(p.border) setStroke]; [shape setLineWidth:LMStrokeRule]; [shape stroke];
}
// The plate's height for a number of the text's lines.
static CGFloat LMSetupDocumentRoom(int lines) { return 2 * LMSpace3 + lines * LMSetupLine(LMTypeLabelHeight); }
// What sits under the text besides the choice: the gaps and the caption.
- (CGFloat)lmCaptionHeightForWidth:(CGFloat)width {
    return MAX(LMSetupLine(LMTypeLabelHeight), LMSetupTextHeight([caption stringValue], [caption font], width));
}
- (CGFloat)lmRestForWidth:(CGFloat)width { return LMSpace4 + LMSpace2 + [self lmCaptionHeightForWidth:width]; }
// Eight lines of the text above the whole choice. Asked of the page, so the
// symbol gives way in one column before the text is left with a line or two.
- (CGFloat)lumenSetupNeededHeightForWidth:(CGFloat)width {
    return LMSetupDocumentRoom(8) + [list lmHeightForWidth:width compact:NO] + [self lmRestForWidth:width];
}
- (CGFloat)lumenSetupLeastHeightForWidth:(CGFloat)width {
    return LMSetupDocumentRoom(2) + [list lmHeightForWidth:width compact:YES] + [self lmRestForWidth:width];
}
- (void)arrange {
    NSRect b = [self bounds];
    CGFloat width = NSWidth(b);
    // The choice keeps its full height while the text has four lines. On a
    // page too short for both, the choice takes compact rows. The text never
    // has fewer than two lines, and scrolls in what it is given.
    CGFloat choice = [list lmHeightForWidth:width compact:NO];
    BOOL compact = NSHeight(b) - choice - [self lmRestForWidth:width] < LMSetupDocumentRoom(4);
    if (compact) choice = [list lmHeightForWidth:width compact:YES];
    [list setCompact:compact];
    CGFloat room = MAX(LMSetupDocumentRoom(2), NSHeight(b) - choice - [self lmRestForWidth:width]);
    [scroll setFrame:NSMakeRect(0, 0, width, room)];
    NSSize content = [scroll contentSize];
    [reader setMinSize:NSMakeSize(content.width, content.height)];
    [reader setMaxSize:NSMakeSize(content.width, CGFLOAT_MAX)];
    [reader setFrameSize:NSMakeSize(content.width, MAX(content.height, NSHeight([reader frame])))];
    [reader sizeToFit];
    [list setFrameOrigin:NSMakePoint(0, room + LMSpace4)];
    [list fitWidth:width];
    [caption setFrame:NSMakeRect(0, room + LMSpace4 + choice + LMSpace2, width, [self lmCaptionHeightForWidth:width])];
    [self setNeedsDisplay:YES];
}
@end

@implementation LMSetupNote
- (id)initWithHeading:(NSString *)title text:(NSString *)body {
    if (!(self = [super initWithFrame:NSZeroRect])) return nil;
    heading = [self label:title font:LMSetupFont(LMTypeLabelSize, YES) role:LMSetupRoleMuted];
    text = [self label:body font:LMSetupFont(LMTypeBodySize, NO) role:LMSetupRoleInk];
    status = [self label:@"" font:LMSetupFont(LMTypeLabelSize, NO) role:LMSetupRoleMuted];
    waiting = [[[LMSetupWaiting alloc] initWithFrame:NSZeroRect] autorelease];
    [waiting setHidden:YES];
    [self addSubview:waiting];
    return self;
}
- (void)setHeading:(NSString *)title text:(NSString *)body {
    [heading setStringValue:title ?: @""];
    [text setStringValue:body ?: @""];
    [self arrange];
    [self fitPage];
}
- (LMBarButton *)setAction:(NSString *)title target:(id)target selector:(SEL)selector {
    if (!action) {
        action = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [action setFont:LMSetupFont(LMTypeActionSize, YES)];
        [action setOutlined:YES];
        [self addSubview:action];
    }
    [action setTarget:target];
    [action setAction:selector];
    [action configure:title label:title selected:NO palette:LMPaletteCurrent()];
    [self arrange];
    [self fitPage];
    return action;
}
- (void)recolor:(NSNotification *)note {
    [super recolor:note];
    if (action) [action configure:[action title] label:[action title] selected:NO palette:LMPaletteCurrent()];
}
- (void)setStatus:(NSString *)message attention:(BOOL)attention {
    [self setWaiting:nil];
    [status setStringValue:message ?: @""];
    [self setRole:attention ? LMSetupRoleAttention : LMSetupRoleMuted forLabel:status];
    [self arrange];
    [self fitPage];
    if ([message length]) [status scrollRectToVisible:[status bounds]];
    LMSetupAnnounce(status, message);
}
- (void)setWaiting:(NSString *)reason {
    if (reason) [status setStringValue:@""];
    [waiting setReason:reason working:reason != nil];
    [waiting setHidden:reason == nil];
}
// Room for the status is kept, so showing it moves nothing.
- (CGFloat)lmStatusHeightForWidth:(CGFloat)width {
    return MAX(3 * LMSetupLine(LMTypeLabelHeight), LMSetupTextHeight([status stringValue], [status font], width));
}
- (void)arrange {
    CGFloat width = NSWidth([self bounds]), y = 0;
    [heading setHidden:![[heading stringValue] length]];
    [text setHidden:![[text stringValue] length]];
    if (![heading isHidden]) y = [self place:heading x:0 y:y width:width minimum:LMSetupLine(LMTypeLabelHeight)] + LMSpace2;
    if (![text isHidden]) y = [self place:text x:0 y:y width:width minimum:LMSetupLine(LMTypeBodyHeight)] + LMSpace5;
    if (action) {
        CGFloat extent = MIN(width, MAX(LMSpace10 + LMSpace8, ceil([action fittingSize].width) + 2 * LMSpace2));
        [action setFrame:LMLogicalRect([self bounds], NSMakeRect(0, y, extent, LMSetupControl()), LMViewIsRTL(self))];
        y += LMSetupControl() + LMSpace4;
    }
    [status setFrame:NSMakeRect(0, y, width, [self lmStatusHeightForWidth:width])];
    [waiting setFrame:NSMakeRect(0, y, width, [waiting heightForWidth:width])];
}
- (CGFloat)heightForWidth:(CGFloat)width {
    CGFloat y = 0;
    if ([[heading stringValue] length])
        y += MAX(LMSetupLine(LMTypeLabelHeight), LMSetupTextHeight([heading stringValue], [heading font], width)) + LMSpace2;
    if ([[text stringValue] length])
        y += MAX(LMSetupLine(LMTypeBodyHeight), LMSetupTextHeight([text stringValue], [text font], width)) + LMSpace5;
    if (action) y += LMSetupControl() + LMSpace4;
    return y + MAX([self lmStatusHeightForWidth:width], [waiting isHidden] ? 0 : [waiting heightForWidth:width]);
}
@end
