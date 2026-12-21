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
    NSInteger next = ([self tag] + delta + count) % count;
    [(LMSegmentButton *)[group buttonAtIndex:next] accessibilityPerformPress];
}
- (void)drawRect:(NSRect)dirtyRect {
    BOOL enabled = [self isEnabled];
    LMControlUpdate(&motion,self,enabled,hover,held || [[self cell] isHighlighted],marked);
    NSRect face = NSInsetRect([self bounds],LMStrokeFocus,LMStrokeFocus);
    CGFloat radius = LMInterpolateRadius(LMRadiusControl, LMRadiusControlPressed, MAX(0, motion.press.value));
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:face xRadius:radius yRadius:radius];
    LMPalette p = LMPaletteCurrent();
    if (motion.wash.value > 0.0) {
        [[LMRawColor(p.ink) colorWithAlphaComponent:motion.wash.value] set]; [path fill];
    }
    if ([[self window] isKeyWindow] && [[self window] firstResponder] == self) {
        [LMRawColor(p.ink) set]; [path setLineWidth:LMStrokeFocus]; [path stroke];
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
- (void)setEnabled:(BOOL)flag {
    for (NSButton *button in [self subviews]) [button setEnabled:flag];
    [self setNeedsDisplay:YES];
}
- (BOOL)isEnabled {
    return [[self subviews] count] > 0 && [[self buttonAtIndex:0] isEnabled];
}
- (void)setSegmentFont:(NSFont *)font {
    if (!font) return;
    for (NSButton *button in [self subviews]) [button setFont:font];
    [self setNeedsDisplay:YES];
}
- (void)resizeSubviewsWithOldSize:(NSSize)old {
    NSUInteger count = [[self subviews] count];
    if (!count) return;
    CGFloat totalW = NSWidth([self bounds]);
    CGFloat width = totalW / count;
    BOOL rtl = LMViewIsRTL(self);
    for (NSUInteger i = 0; i < count; i++) {
        CGFloat x0 = round(width * i);
        CGFloat w = round(width * (i + 1)) - x0;
        NSRect frame = NSMakeRect(rtl ? totalW - (x0 + w) : x0, 0, w, NSHeight([self bounds]));
        [[self buttonAtIndex:i] setFrame:frame];
    }
    [self setNeedsDisplay:YES];
}
- (void)setSelectedIndex:(NSInteger)index {
    if (index < 0 || index >= (NSInteger)[[self subviews] count]) return;
    BOOL focused = [[self window] firstResponder] == [self selectedButton];
    selected = index;
    for (LMSegmentButton *button in [self subviews])
        [button configure:[button title] label:[button title] selected:[button tag]==index palette:LMPaletteCurrent()];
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
    [self setNeedsDisplay:YES];
}
- (NSSize)fittingSize {
    NSUInteger count = [[self subviews] count];
    if (!count) return NSMakeSize(0, LMSizeTarget);
    CGFloat maxSegW = LMSizeTarget;
    CGFloat maxH = LMSizeTarget;
    CGFloat lead = symbol && !stacked ? symbol + LMSpace2 : 0;
    CGFloat top = symbol && stacked ? symbol + LMSpace1 : 0;
    for (NSButton *btn in [self subviews]) {
        NSString *title = [btn title] ?: @"";
        CGFloat pt = [[btn font] pointSize] > 0 ? [[btn font] pointSize] : (CGFloat)LMTypeActionSize;
        CGFloat textW = [title length] ? LMStableTextWidth(title, pt, LMTypeSemiBoldWeight) : 0;
        CGFloat segW = MAX(lead + textW, stacked ? symbol : 0) + 2.0 * LMSpace3;
        if (segW > maxSegW) maxSegW = segW;
        CGFloat lineH = ceil([LMFontWeight(pt, LMTypeSemiBoldWeight) defaultLineHeightForFont]);
        CGFloat segH = top + lineH + LMSpace2;
        if (segH > maxH) maxH = segH;
    }
    return NSMakeSize(maxSegW * (CGFloat)count, maxH);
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
    CGFloat lead = symbol && !stacked ? symbol+LMSpace2 : 0;
    CGFloat top = symbol && stacked ? symbol+LMSpace1 : 0;
    CGFloat availW = MAX(0, NSWidth(box) - lead - LMSpace3);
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
    [LMRawColor(p.segmentedBg) set];
    [[NSBezierPath bezierPathWithRoundedRect:[self bounds] xRadius:LMRadiusControl yRadius:LMRadiusControl] fill];
    NSRect target = NSInsetRect([[self selectedButton] frame],LMStrokeFocus,LMStrokeFocus);
    NSRect r = LMSegmentMarkRect(&mark,self,[self bounds],target);
    CGFloat stretch = NSWidth(target) > 0 ? MAX(0, (NSWidth(r) - NSWidth(target)) / NSWidth(target)) : 0;
    CGFloat radius = LMInterpolateRadius(LMRadiusSelection, LMRadiusControlSelected, MIN(1.0, stretch * 2.5));
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:r xRadius:radius yRadius:radius];
    [LMRawColor(p.controlBg) set]; [path fill];
    [LMRawColor(p.accentBorder) set]; [path setLineWidth:LMStrokeRule]; [path stroke];
}
@end
