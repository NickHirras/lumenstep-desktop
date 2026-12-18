// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenExpression.h"

// Prefer a closing parenthesis just typed, otherwise look ahead at the caret.
static NSRange LMExpressionPair(NSString *text, NSUInteger caret) {
    NSUInteger length = [text length];
    NSInteger start = caret;
    if (caret && [text characterAtIndex:caret-1] == ')') start--;
    else if (caret >= length || [text characterAtIndex:caret] != '(') {
        if (caret && [text characterAtIndex:caret-1] == '(') start--;
        else if (caret >= length || [text characterAtIndex:caret] != ')') return NSMakeRange(0,0);
    }
    NSInteger step = [text characterAtIndex:start] == '(' ? 1 : -1, depth = 0;
    for (NSInteger i = start; i >= 0 && i < (NSInteger)length; i += step) {
        unichar c = [text characterAtIndex:i];
        if (c == '(') depth++;
        if (c == ')') depth--;
        if (!depth) return NSMakeRange(MIN(i,start), MAX(i,start)-MIN(i,start)+1);
    }
    return NSMakeRange(0,0);
}

@implementation LMExpressionView
- (id)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    errorRange = NSMakeRange(NSNotFound,0);
    [self setRichText:NO];
    [self setImportsGraphics:NO];
    [self setAllowsUndo:NO];
    [self setDrawsBackground:NO];
    [self setVerticallyResizable:NO];
    [self setHorizontallyResizable:NO];
    [self setMinSize:NSZeroSize];
    [self setMaxSize:NSMakeSize(CGFLOAT_MAX, CGFLOAT_MAX)];
    [self setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    return self;
}
- (void)setCommandTarget:(id)target { commandTarget = target; }
- (NSString *)accessibilityLabel { return NSLocalizedString(@"Expression", nil); }

// The same affinity used by the theme represents the moving edge after a drag.
- (NSUInteger)movingEnd {
    NSRange r = [self selectedRange];
    return [self selectionAffinity] == NSSelectionAffinityUpstream ? r.location : NSMaxRange(r);
}
- (void)fitExpression {
    NSSize size = [self superview] ? [[self superview] bounds].size : [self frame].size;
    CGFloat padding = [[self textContainer] lineFragmentPadding];
    size.width = MAX(size.width, ceil([[self textStorage] size].width + 2*padding) + LMStrokeRule);
    [self setFrameSize:size];
    CGFloat gap = floor((size.height - [[self font] defaultLineHeightForFont])/2);
    [self setTextContainerInset:NSMakeSize(0, MAX(0,gap))];
    // GNUstep places the extra line fragment of an empty editor at the left.
    if (![[self string] length] && [self alignment] == NSRightTextAlignment) {
        NSLayoutManager *layout = [self layoutManager];
        [layout ensureLayoutForTextContainer:[self textContainer]];
        NSRect line = [layout extraLineFragmentRect], used = [layout extraLineFragmentUsedRect];
        line.size.width = used.size.width;
        used.origin.x = line.origin.x = MAX(0,size.width-padding);
        [layout setExtraLineFragmentRect:line usedRect:used textContainer:[self textContainer]];
        [self updateInsertionPointStateAndRestartTimer:YES];
    }
    [self scrollRangeToVisible:NSMakeRange([self movingEnd],0)];
}
- (void)resizeWithOldSuperviewSize:(NSSize)oldSize { [self fitExpression]; }
- (void)setExpressionFont:(NSFont *)font color:(NSColor *)ink {
    LMPalette p = LMPaletteCurrent();
    [self setFont:font];
    [self setTextColor:ink];
    [self setInsertionPointColor:LMRawColor(p.accentText)];
    [self setSelectedTextAttributes:[NSDictionary dictionaryWithObjectsAndKeys:
        LMRawColor(p.accentSoft), NSBackgroundColorAttributeName, ink, NSForegroundColorAttributeName, nil]];
    [self fitExpression];
}
- (void)setExpression:(NSString *)text selection:(NSRange)range {
    if (!text || [text rangeOfCharacterFromSet:[NSCharacterSet newlineCharacterSet]].location != NSNotFound) return;
    BOOL changed = ![[self string] isEqual:text];
    if (changed) {
        [self setString:text];
        errorRange = NSMakeRange(NSNotFound,0);
    }
    range.location = MIN(range.location, [text length]);
    range.length = MIN(range.length, [text length] - range.location);
    if (changed || !NSEqualRanges(range, [self selectedRange]))
        [self setSelectedRange:range affinity:NSSelectionAffinityDownstream stillSelecting:NO];
    [self fitExpression];
}
- (void)setErrorRange:(NSRange)error {
    errorRange = error;
    [self setNeedsDisplay:YES];
}
- (void)setSelectedRange:(NSRange)range affinity:(NSSelectionAffinity)affinity stillSelecting:(BOOL)tracking {
    [super setSelectedRange:range affinity:affinity stillSelecting:tracking];
    [self setNeedsDisplay:YES];
}
- (NSRect)expressionRect:(NSRange)range {
    NSLayoutManager *layout = [self layoutManager];
    NSTextContainer *container = [self textContainer];
    NSRect start = [layout insertionPointRectForCharacterIndex:range.location inTextContainer:container];
    NSRect end = [layout insertionPointRectForCharacterIndex:NSMaxRange(range) inTextContainer:container];
    start.size.width = MAX(LMStrokeFocus, NSMinX(end)-NSMinX(start));
    NSPoint o = [self textContainerOrigin];
    return NSOffsetRect(start, o.x, o.y);
}
- (void)drawViewBackgroundInRect:(NSRect)dirty {
    [super drawViewBackgroundInRect:dirty];
    NSRange r = [self selectedRange];
    if (r.length) return;
    NSRange pair = LMExpressionPair([self string], r.location);
    if (!pair.length) return;
    [LMRawColor(LMPaletteCurrent().accentSoft) set];
    NSRectFill([self expressionRect:NSMakeRange(pair.location,1)]);
    NSRectFill([self expressionRect:NSMakeRange(NSMaxRange(pair)-1,1)]);
}
- (void)drawRect:(NSRect)dirty {
    [super drawRect:dirty];
    NSUInteger length = [[self string] length];
    if (errorRange.location > length) return;
    NSRange r = NSMakeRange(errorRange.location, MIN(errorRange.length, length-errorRange.location));
    NSRect rect = [self expressionRect:r];
    [LMRawColor(LMPaletteCurrent().critical) set];
    NSRectFill(NSMakeRect(NSMinX(rect), NSMaxY(rect)-LMStrokeFocus, NSWidth(rect), LMStrokeFocus));
}

// Never let AppKit apply a second edit after the model publishes its snapshot.
- (BOOL)shouldChangeTextInRange:(NSRange)range replacementString:(NSString *)text {
    if (text && [text rangeOfCharacterFromSet:[NSCharacterSet newlineCharacterSet]].location == NSNotFound)
        [commandTarget expressionView:self replaceRange:range withString:text];
    return NO;
}
- (void)keyDown:(NSEvent *)event {
    NSString *s = [event characters];
    unichar key = [s length] ? [s characterAtIndex:0] : 0;
    switch (key) {
        case NSCarriageReturnCharacter: case NSNewlineCharacter: case NSEnterCharacter:
        case 27: case NSTabCharacter: case NSBackTabCharacter: case NSF6FunctionKey:
        case NSUpArrowFunctionKey: case NSDownArrowFunctionKey: case '=':
            [commandTarget keyDown:event];
            return;
        case NSLeftArrowFunctionKey: case NSRightArrowFunctionKey:
        case NSHomeFunctionKey: case NSEndFunctionKey:
            break;
        default: [super keyDown:event]; return;
    }
    NSRange r = [self selectedRange];
    NSUInteger end = [self movingEnd], anchor = end == r.location ? NSMaxRange(r) : r.location;
    BOOL shift = ([event modifierFlags] & NSShiftKeyMask) != 0;
    BOOL right = key == NSRightArrowFunctionKey;
    if (key == NSHomeFunctionKey) end = 0;
    else if (key == NSEndFunctionKey) end = [[self string] length];
    else if (!shift && r.length) end = right ? NSMaxRange(r) : r.location;
    else if ([event modifierFlags] & (NSControlKeyMask | NSCommandKeyMask))
        end = [[self textStorage] nextWordFromIndex:end forward:right];
    else if (right && end < [[self string] length])
        end = NSMaxRange([[self string] rangeOfComposedCharacterSequenceAtIndex:end]);
    else if (!right && end) end = [[self string] rangeOfComposedCharacterSequenceAtIndex:end-1].location;
    if (!shift) anchor = end;
    [self setSelectedRange:NSMakeRange(MIN(anchor,end), MAX(anchor,end)-MIN(anchor,end))
                  affinity:end < anchor ? NSSelectionAffinityUpstream : NSSelectionAffinityDownstream
            stillSelecting:NO];
    [self scrollRangeToVisible:NSMakeRange(end,0)];
}
// The theme leaves tracking to editors with their own command menu. GNUstep
// tracks a drag natively but can retain the previous drag's affinity.
- (NSUInteger)hitForEvent:(NSEvent *)event preserving:(NSRange)selection {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil], o = [self textContainerOrigin];
    NSLayoutManager *layout = [self layoutManager];
    CGFloat fraction = 0;
    NSUInteger glyph = [layout glyphIndexForPoint:NSMakePoint(p.x-o.x,p.y-o.y)
                                inTextContainer:[self textContainer] fractionOfDistanceThroughGlyph:&fraction];
    if (glyph >= [layout numberOfGlyphs]) return [[self string] length];
    NSUInteger i = [layout characterIndexForGlyphAtIndex:glyph];
    if (i >= [[self string] length]) return [[self string] length];
    if (NSLocationInRange(i, selection) && fraction < 1) return NSNotFound;
    NSRange cluster = [[self string] rangeOfComposedCharacterSequenceAtIndex:i];
    return fraction > .5 ? NSMaxRange(cluster) : cluster.location;
}
- (void)mouseDown:(NSEvent *)event {
    NSUInteger anchor;
    if ([event modifierFlags] & NSShiftKeyMask) {
        NSRange r = [self selectedRange];
        anchor = [self movingEnd] == r.location ? NSMaxRange(r) : r.location;
        [self setSelectedRange:NSMakeRange(anchor,0) affinity:[self selectionAffinity] stillSelecting:YES];
    } else anchor = [self hitForEvent:event preserving:NSMakeRange(0,0)];
    [super mouseDown:event];
    NSRange r = [self selectedRange];
    if (!r.length) return;
    NSSelectionAffinity affinity = anchor > r.location+r.length/2 ?
        NSSelectionAffinityUpstream : NSSelectionAffinityDownstream;
    if (affinity != [self selectionAffinity]) {
        NSSelectionGranularity unit = [self selectionGranularity];
        [self setSelectedRange:r affinity:affinity stillSelecting:NO];
        [self setSelectionGranularity:unit];
    }
}

- (void)undo:(id)sender { [commandTarget undo:sender]; }
- (void)redo:(id)sender { [commandTarget redo:sender]; }
- (void)cut:(id)sender { [commandTarget cut:sender]; }
- (void)copy:(id)sender { [commandTarget copy:sender]; }
- (void)paste:(id)sender { [commandTarget paste:sender]; }
- (void)pasteAsPlainText:(id)sender { [commandTarget paste:sender]; }
- (BOOL)validateMenuItem:(id<NSMenuItem>)item {
    SEL action = [item action];
    if (sel_isEqual(action, @selector(undo:))) return [commandTarget canUndo];
    if (sel_isEqual(action, @selector(redo:))) return [commandTarget canRedo];
    if (sel_isEqual(action, @selector(cut:)) || sel_isEqual(action, @selector(copy:)))
        return [self selectedRange].length > 0;
    if (sel_isEqual(action, @selector(paste:)))
        return [[NSPasteboard generalPasteboard] availableTypeFromArray:
            [NSArray arrayWithObject:NSStringPboardType]] != nil;
    if (sel_isEqual(action, @selector(selectAll:))) return [[self string] length] > 0;
    return [super validateMenuItem:item];
}
- (NSMenu *)lumenTextMenuForEvent:(NSEvent *)event {
    if ([event type] == NSRightMouseDown) {
        NSUInteger hit = [self hitForEvent:event preserving:[self selectedRange]];
        if (hit != NSNotFound) [self setSelectedRange:NSMakeRange(hit,0)];
    }
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:NSLocalizedString(@"Edit", nil)] autorelease];
    [menu addItemWithTitle:NSLocalizedString(@"Undo", nil) action:@selector(undo:) keyEquivalent:@"z"];
    [menu addItemWithTitle:NSLocalizedString(@"Redo", nil) action:@selector(redo:) keyEquivalent:@"Z"];
    [menu addItem:[NSMenuItem separatorItem]];
    [menu addItemWithTitle:NSLocalizedString(@"Cut", nil) action:@selector(cut:) keyEquivalent:@"x"];
    [menu addItemWithTitle:NSLocalizedString(@"Copy", nil) action:@selector(copy:) keyEquivalent:@"c"];
    [menu addItemWithTitle:NSLocalizedString(@"Paste", nil) action:@selector(paste:) keyEquivalent:@"v"];
    [menu addItem:[NSMenuItem separatorItem]];
    [menu addItemWithTitle:NSLocalizedString(@"Select All", nil) action:@selector(selectAll:) keyEquivalent:@"a"];
    for (NSMenuItem *item in [menu itemArray]) if (![item isSeparatorItem]) [item setTarget:self];
    return menu;
}
- (NSMenu *)menuForEvent:(NSEvent *)event { return [self lumenTextMenuForEvent:event]; }
@end
