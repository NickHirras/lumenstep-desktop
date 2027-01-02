// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenSegments.h"
#import "LumenBar.inc"

@interface LMSegmentButton : LMBarButton
@end

@interface LMSegments (Drawing)
- (void)drawLabel:(NSButton *)item ink:(NSColor *)ink press:(CGFloat)press;
@end

@interface LMSegments (LMFitting)
- (NSSize)fittingSize;
@end

@implementation LMSegmentButton
- (void)keyDown:(NSEvent *)event {
    NSString *s = [event charactersIgnoringModifiers];
    NSInteger key = [s length] ? [s characterAtIndex:0] : 0;
    LMSegments *group = (LMSegments *)[self superview];
    BOOL rtl = LMViewIsRTL(group);
    NSInteger delta = key == NSUpArrowFunctionKey ? -1 :
                      key == NSDownArrowFunctionKey ? 1 :
                      key == NSLeftArrowFunctionKey ? (rtl ? 1 : -1) :
                      key == NSRightArrowFunctionKey ? (rtl ? -1 : 1) : 0;
    if (!delta) { [super keyDown:event]; return; }
    NSInteger count = [[group subviews] count];
    NSInteger next = [self tag];
    do next = (next + delta + count) % count;
    while (next != [self tag] && [[group buttonAtIndex:next] isHidden]);
    [(LMSegmentButton *)[group buttonAtIndex:next] accessibilityPerformPress];
}
- (void)drawRect:(NSRect)dirtyRect {
    BOOL enabled = [self isEnabled];
    LMControlUpdate(&motion,self,enabled,hover,held || [[self cell] isHighlighted],marked);
    NSRect face = NSInsetRect([self bounds],LMStrokeFocus + 1.0,LMStrokeFocus + 1.0);
    CGFloat pillR = MIN((CGFloat)LMRadiusButton, NSHeight(face) * 0.5);
    CGFloat radius = LMInterpolateRadius(pillR, LMRadiusButtonPressed, MAX(0, motion.press.value));
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:face xRadius:radius yRadius:radius];
    LMPalette p = LMPaletteCurrent();
    if (motion.wash.value > 0.0) {
        [[LMRawColor(p.ink) colorWithAlphaComponent:motion.wash.value] set]; [path fill];
    }
    if ([[self window] isKeyWindow] && [[self window] firstResponder] == self) {
        [LMRawColor(p.accentFocus) set]; [path setLineWidth:LMStrokeFocus]; [path stroke];
    }
    unsigned inkHex = !enabled ? p.disabledText : (marked ? p.accentText : p.ink);
    [(LMSegments *)[self superview] drawLabel:self ink:LMRawColor(inkHex)
        press:motion.press.value];
}
@end

@implementation LMSegments
- (id)initWithFrame:(NSRect)frame labels:(NSArray *)labels target:(id)target action:(SEL)action {
    if (!(self = [super initWithFrame:frame])) return nil;
    NSParameterAssert([labels count] >= 2);
    receiver = target;
    command = action;
    for (NSString *label in labels) {
        LMSegmentButton *button = [[LMSegmentButton alloc] initWithFrame:NSZeroRect];
        [button setTag:[[self subviews] count]];
        [button setTitle:label];
        [button setTarget:self];
        [button setAction:@selector(choose:)];
        [self addSubview:button];
        [button release];
    }
    [self resizeSubviewsWithOldSize:NSZeroSize];
    [self setSelectedIndex:0];
    return self;
}
- (BOOL)isFlipped { return YES; }
- (NSButton *)buttonAtIndex:(NSInteger)i { return [[self subviews] objectAtIndex:i]; }
- (NSInteger)selectedIndex { return selected; }
- (NSButton *)selectedButton { return [self buttonAtIndex:selected]; }
- (NSArray *)visibleButtons {
    NSMutableArray *shown = [NSMutableArray array];
    for (NSButton *button in [self subviews]) if (![button isHidden]) [shown addObject:button];
    return shown;
}
- (NSInteger)visibleCount { return [[self visibleButtons] count]; }
- (void)setSegment:(NSInteger)index hidden:(BOOL)flag {
    NSButton *button = [self buttonAtIndex:index];
    if ([button isHidden] == flag) return;
    [button setHidden:flag];
    [self resizeSubviewsWithOldSize:[self bounds].size];
}
- (void)setEnabled:(BOOL)flag {
    for (NSButton *button in [self subviews]) [button setEnabled:flag];
    [self setNeedsDisplay:YES];
}
- (BOOL)isEnabled {
    return [[self subviews] count] > 0 && [[self buttonAtIndex:0] isEnabled];
}
- (CGFloat)intrinsicWidthForButton:(NSButton *)btn {
    NSString *title = [btn title] ?: @"";
    CGFloat pt = [[btn font] pointSize] > 0 ? [[btn font] pointSize] : (CGFloat)LMTypeActionSize;
    CGFloat lead = symbol && !stacked ? symbol + LMSpace2 : 0;
    CGFloat textW = [title length] ? LMStableTextWidth(title, pt, LMTypeSemiBoldWeight) : 0;
    return MAX((CGFloat)LMSizeTarget, ceil(MAX(lead + textW, stacked ? symbol : 0) + 2.0 * (padding ?: LMSpace3)));
}
- (void)setEqualWidths:(BOOL)flag {
    BOOL wantUnequal = !flag;
    if (unequalWidths == wantUnequal) return;
    unequalWidths = wantUnequal;
    [self resizeSubviewsWithOldSize:[self bounds].size];
}
- (BOOL)equalWidths { return !unequalWidths; }
- (void)setSegmentPadding:(CGFloat)pad {
    padding = MAX((CGFloat)LMSpace2, pad);
    [self resizeSubviewsWithOldSize:[self bounds].size];
}
- (CGFloat)minimumSingleLineWidth {
    NSArray *shown = [self visibleButtons];
    NSUInteger count = [shown count];
    if (!count) return 0;
    CGFloat sum = 0, maxSegW = LMSizeTarget;
    for (NSButton *btn in shown) {
        CGFloat segW = [self intrinsicWidthForButton:btn];
        sum += segW;
        if (segW > maxSegW) maxSegW = segW;
    }
    return unequalWidths ? sum : maxSegW * (CGFloat)count;
}
- (void)setSegmentFont:(NSFont *)font {
    if (!font) return;
    for (NSButton *button in [self subviews]) [button setFont:font];
    if (unequalWidths) [self resizeSubviewsWithOldSize:[self bounds].size];
    else [self setNeedsDisplay:YES];
}
- (void)resizeSubviewsWithOldSize:(NSSize)old {
    NSArray *shown = [self visibleButtons];
    NSUInteger count = [shown count];
    if (!count) return;
    CGFloat totalW = NSWidth([self bounds]);
    BOOL rtl = LMViewIsRTL(self);
    if (!unequalWidths) {
        CGFloat width = totalW / count;
        for (NSUInteger i = 0; i < count; i++) {
            CGFloat x0 = round(width * i);
            CGFloat w = round(width * (i + 1)) - x0;
            NSRect frame = NSMakeRect(rtl ? totalW - (x0 + w) : x0, 0, w, NSHeight([self bounds]));
            [[shown objectAtIndex:i] setFrame:frame];
        }
        [self setNeedsDisplay:YES];
        return;
    }
    CGFloat sumBase = 0;
    for (NSUInteger i = 0; i < count; i++)
        sumBase += [self intrinsicWidthForButton:[shown objectAtIndex:i]];
    CGFloat extra = totalW >= sumBase ? (totalW - sumBase) / (CGFloat)count : 0;
    CGFloat scale = (totalW < sumBase && sumBase > 0) ? (totalW / sumBase) : 1.0;
    CGFloat acc = 0;
    for (NSUInteger i = 0; i < count; i++) {
        CGFloat x0 = round(acc);
        CGFloat segW = [self intrinsicWidthForButton:[shown objectAtIndex:i]] * scale + extra;
        acc += segW;
        CGFloat x1 = (i + 1 == count) ? totalW : round(acc);
        CGFloat w = MAX(0, x1 - x0);
        NSRect frame = NSMakeRect(rtl ? totalW - (x0 + w) : x0, 0, w, NSHeight([self bounds]));
        [[shown objectAtIndex:i] setFrame:frame];
    }
    [self setNeedsDisplay:YES];
}
- (void)configureSegment:(LMSegmentButton *)button {
    [button configure:[button title] label:[button title] selected:[button tag]==selected palette:LMPaletteCurrent()];
}
- (void)setSelectedIndex:(NSInteger)index {
    if (index < 0 || index >= (NSInteger)[[self subviews] count]) return;
    BOOL focused = [[self window] firstResponder] == [self selectedButton];
    selected = index;
    for (LMSegmentButton *button in [self subviews]) [self configureSegment:button];
    if (focused) [[self window] makeFirstResponder:[self selectedButton]];
    [self setNeedsDisplay:YES];
}
- (void)choose:(NSButton *)sender {
    if ([sender tag] == selected) return;
    [self setSelectedIndex:[sender tag]];
    if (command) [NSApp sendAction:command to:receiver from:self];
}
- (void)setSymbolSize:(CGFloat)size aboveTitle:(BOOL)above {
    symbol = size;
    stacked = above;
    if (unequalWidths) [self resizeSubviewsWithOldSize:[self bounds].size];
    else [self setNeedsDisplay:YES];
}
- (NSSize)fittingSize {
    NSUInteger count = [[self subviews] count];
    if (!count) return NSMakeSize(0, LMSizeTarget);
    CGFloat maxH = LMSizeTarget;
    CGFloat top = symbol && stacked ? symbol + LMSpace1 : 0;
    for (NSButton *btn in [self subviews]) {
        CGFloat pt = [[btn font] pointSize] > 0 ? [[btn font] pointSize] : (CGFloat)LMTypeActionSize;
        CGFloat lineH = ceil([LMFontWeight(pt, LMTypeSemiBoldWeight) defaultLineHeightForFont]);
        CGFloat segH = top + lineH + LMSpace2;
        if (segH > maxH) maxH = segH;
    }
    return NSMakeSize([self minimumSingleLineWidth], maxH);
}
- (void)drawSymbolAtIndex:(NSInteger)index inRect:(NSRect)rect color:(NSColor *)color {}
- (void)drawLabel:(NSButton *)item ink:(NSColor *)ink press:(CGFloat)press {
    NSRect box = [item bounds];
    BOOL chosen = [item tag] == selected;
    CGFloat pt = [[item font] pointSize] > 0 ? [[item font] pointSize] : (CGFloat)LMTypeActionSize;
    int weight = [item isKindOfClass:[LMBarButton class]]
        ? [(LMBarButton *)item effectiveFontWeight]
        : (chosen ? LMTypeSemiBoldWeight : LMTypeRegularWeight);
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFontWeight(pt, weight), NSFontAttributeName, ink, NSForegroundColorAttributeName, nil];
    CGFloat lead = symbol && !stacked && [[item title] length] ? symbol+LMSpace2 : 0;
    CGFloat top = symbol && stacked && [[item title] length] ? symbol+LMSpace1 : 0;
    if (symbol && ![[item title] length]) {
        NSRect r = NSMakeRect(round((NSWidth(box) - symbol) / 2.0), round((NSHeight(box) - symbol) / 2.0), symbol, symbol);
        CGFloat inset = symbol * LMSpringCompression * press / 2.0;
        [self drawSymbolAtIndex:[item tag] inRect:NSInsetRect(r, inset, inset) color:ink];
        return;
    }
    CGFloat availW = MAX(0, NSWidth(box) - lead - (padding ?: LMSpace3));
    NSString *title = LMFit([item title] ?: @"", availW, attrs);
    NSSize size = [title sizeWithAttributes:attrs];
    CGFloat y = round(NSMidY(box)-(size.height+top)/2);
    if (symbol && !stacked) {
        CGFloat stableW = MIN(availW, LMStableTextWidth([item title] ?: @"", pt, LMTypeSemiBoldWeight));
        CGFloat slotW = MAX(size.width, stableW);
        CGFloat x = round(NSMidX(box) - (slotW + lead) / 2.0);
        NSRect r = NSMakeRect(x, (NSHeight(box) - symbol) / 2.0, symbol, symbol);
        CGFloat inset = symbol * LMSpringCompression * press / 2.0;
        [self drawSymbolAtIndex:[item tag] inRect:NSInsetRect(r, inset, inset) color:ink];
        CGFloat textOffset = round((slotW - size.width) / 2.0);
        [title drawAtPoint:NSMakePoint(x + lead + textOffset, y + top) withAttributes:attrs];
        return;
    }
    CGFloat x = round(NSMidX(box) - size.width / 2.0);
    if (symbol) {
        NSRect r = NSMakeRect((NSWidth(box) - symbol) / 2.0, y, symbol, symbol);
        CGFloat inset = symbol * LMSpringCompression * press / 2.0;
        [self drawSymbolAtIndex:[item tag] inRect:NSInsetRect(r, inset, inset) color:ink];
    }
    [title drawAtPoint:NSMakePoint(x, y + top) withAttributes:attrs];
}
- (void)drawRect:(NSRect)dirtyRect {
    LMPalette p = LMPaletteCurrent();
    NSRect b = [self bounds];
    CGFloat trackR = MIN((CGFloat)LMRadiusButton, NSHeight(b) * 0.5);
    NSBezierPath *trackPath = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b, 0.5, 0.5)
        xRadius:trackR yRadius:trackR];
    [LMRawColor(p.segmentedBg) setFill]; [trackPath fill];
    [LMRawColor(p.border) setStroke]; [trackPath setLineWidth:LMStrokeRule]; [trackPath stroke];
    NSRect target = NSInsetRect([[self selectedButton] frame], LMStrokeFocus + 1.0, LMStrokeFocus + 1.0);
    NSRect r = LMSegmentMarkRect(&mark,self,b,target);
    CGFloat pillR = MIN((CGFloat)LMRadiusButton, NSHeight(r) * 0.5);
    CGFloat stretch = NSWidth(target) > 0 ? MAX(0, (NSWidth(r) - NSWidth(target)) / NSWidth(target)) : 0;
    CGFloat radius = LMInterpolateRadius(pillR, MAX(LMRadiusControl, pillR - 3.0), MIN(1.0, stretch * 2.0));
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:r xRadius:radius yRadius:radius];
    [LMRawColor(p.segmentedSelectedBg) setFill]; [path fill];
    [LMRawColor(p.segmentedSelectedBorder) setStroke]; [path setLineWidth:LMStrokeRule]; [path stroke];
}
@end

enum { LMPageInline, LMPageStacked, LMPageIcons };

@implementation LMPageTabs
- (id)initWithTitles:(NSArray *)titles compactTitles:(NSArray *)shortTitles target:(id)target action:(SEL)action {
    NSParameterAssert(!shortTitles || [shortTitles count] == [titles count]);
    if ((self = [super initWithFrame:NSZeroRect labels:titles target:target action:action])) {
        pageTitles = [titles copy];
        compactTitles = [(shortTitles ?: titles) copy];
        [self setSegmentPadding:LMSpace2];
    }
    return self;
}
- (void)dealloc {
    [pageTitles release];
    [compactTitles release];
    [super dealloc];
}
- (BOOL)isIconOnly { return pageMode == LMPageIcons; }
- (NSString *)selectedTitle { return [pageTitles objectAtIndex:selected]; }
- (void)configureSegment:(LMSegmentButton *)button {
    if (!pageTitles) { [super configureSegment:button]; return; }
    NSInteger index = [button tag];
    NSString *name = [pageTitles objectAtIndex:index];
    NSString *label = [self isIconOnly] ? @"" : pageMode == LMPageStacked ? [compactTitles objectAtIndex:index] : name;
    [button configure:name label:label selected:index==selected palette:LMPaletteCurrent()];
}
- (CGFloat)configureForWidth:(CGFloat)width scale:(CGFloat)scale {
    // Measure both labeled presentations independently of the current one.
    // A hidden page contributes no width and retains its original index.
    scale = MAX(1.0, scale);
    CGFloat icon = round(17 * MIN(scale, 1.35));
    CGFloat inlineWidth = 0, stackedWidth = 0;
    for (NSButton *button in [self visibleButtons]) {
        NSInteger i = [button tag];
        CGFloat full = LMStableTextWidth([pageTitles objectAtIndex:i], LMTypeLabelSize * scale, LMTypeSemiBoldWeight);
        CGFloat brief = LMStableTextWidth([compactTitles objectAtIndex:i], LMTypeCaptionSize * scale, LMTypeSemiBoldWeight);
        inlineWidth += MAX(LMSizeTarget, ceil(full + icon + LMSpace2 + 2*padding));
        stackedWidth += MAX(LMSizeTarget, ceil(MAX(brief, icon) + 2*padding));
    }
    NSInteger mode = width >= inlineWidth ? LMPageInline : width >= stackedWidth ? LMPageStacked : LMPageIcons;
    if (pageMode != mode || pageScale != scale) {
        pageMode = mode;
        pageScale = scale;
        [self setEqualWidths:[self isIconOnly]];
        [self setSymbolSize:[self isIconOnly] ? round(19 * MIN(scale, 1.35)) : icon aboveTitle:mode == LMPageStacked];
        [self setSegmentFont:LMFont((mode == LMPageStacked ? LMTypeCaptionSize : LMTypeLabelSize) * scale, NO)];
        [self setSelectedIndex:selected];
        [self resizeSubviewsWithOldSize:[self bounds].size];
    }
    if ([self isIconOnly]) return LMSizeTouchTarget;
    return round((mode == LMPageStacked ? 54 : 38) * scale);
}
@end
