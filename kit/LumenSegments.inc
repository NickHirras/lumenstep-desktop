// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenSegments.h"
#import "LumenBar.inc"

@interface LMSegmentButton : LMBarButton
@end

@interface LMSegments (Drawing)
- (void)drawLabel:(NSButton *)item ink:(NSColor *)ink press:(CGFloat)press;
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
- (void)drawSymbolAtIndex:(NSInteger)index inRect:(NSRect)rect color:(NSColor *)color {}
- (void)drawLabel:(NSButton *)item ink:(NSColor *)ink press:(CGFloat)press {
    NSRect box = [item bounds];
    BOOL chosen = [item tag] == selected;
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont([[item font] pointSize],chosen),NSFontAttributeName,ink,NSForegroundColorAttributeName,nil];
    CGFloat lead = symbol && !stacked ? symbol+LMSpace2 : 0;
    CGFloat top = symbol && stacked ? symbol+LMSpace1 : 0;
    NSString *title = LMFit([item title],MAX(0,NSWidth(box)-lead-LMSpace3),attrs);
    NSSize size = [title sizeWithAttributes:attrs];
    CGFloat x = round(NSMidX(box)-(size.width+lead)/2);
    CGFloat y = round(NSMidY(box)-(size.height+top)/2);
    if (symbol) {
        NSRect r = NSMakeRect(stacked ? (NSWidth(box)-symbol)/2 : x,
                              stacked ? y : (NSHeight(box)-symbol)/2,symbol,symbol);
        CGFloat inset = symbol * LMSpringCompression * press / 2;
        [self drawSymbolAtIndex:[item tag] inRect:NSInsetRect(r,inset,inset) color:ink];
    }
    [title drawAtPoint:NSMakePoint(x+lead,y+top) withAttributes:attrs];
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
