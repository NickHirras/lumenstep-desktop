// SPDX-License-Identifier: GPL-2.0-or-later
// Imported by LMCalcViews.m. The surface owns the immutable row snapshot and
// routes every mutation through the calculator's undoable commands.

static NSString *historyUnit(LMCalcHistoryItem *item) {
    switch ([item angleType]) {
        case RADIAN: return @"RAD";
        case GRADIENT: return @"GRAD";
        default: return @"DEG";
    }
}

@interface LMCalcHistory : NSTableView {
    LMValueMotion insertion;
    CGFloat textScale;
    BOOL rightToLeft;
    NSPoint pressPoint;
    NSInteger pressRow;
    LMCalcHistoryItem *pressedItem;
    SEL pressAction;
}
- (void)animateInsertion;
- (void)setTextScale:(CGFloat)scale rightToLeft:(BOOL)rtl;
- (void)drawCalculationInRect:(NSRect)frame;
@end

@implementation LMCalcHistory
- (void)dealloc {
    [pressedItem release];
    [super dealloc];
}
- (LMCalcHistoryItem *)itemAtRow:(NSInteger)row {
    if (row < 0 || row >= [self numberOfRows]) return nil;
    return [(LMCalcSurfaceView *)[self target] historyItemAtIndex:row];
}
- (NSString *)accessibilityLabel { return @"Calculation history"; }
- (NSString *)accessibilityValue {
    NSInteger row = [self selectedRow];
    LMCalcHistoryItem *item = [self itemAtRow:row];
    if (!item) return @"";
    return [NSString stringWithFormat:@"%ld of %ld, %@, %@ = %@", (long)row + 1,
        (long)[self numberOfRows], historyUnit(item), [item expression], [item formattedResult]];
}
- (void)setTextScale:(CGFloat)scale rightToLeft:(BOOL)rtl {
    if (scale <= 0) scale = 1;
    if (textScale == scale && rightToLeft == rtl) return;
    textScale = scale;
    rightToLeft = rtl;
    [self setRowHeight:2 * LMSpace2 + LMSpace1 + ceil(LMTypeLabelHeight * scale)
        + ceil(LMTypeHeadingHeight * scale)];
    [self setNeedsDisplay:YES];
}
- (void)cancelPress {
    [pressedItem release];
    pressedItem = nil;
}
- (void)reloadData {
    [self cancelPress];
    insertion = (LMValueMotion){0};
    [super reloadData];
}
- (void)animateInsertion { LMValueChanged(&insertion, self); }
- (void)highlightSelectionInClipRect:(NSRect)rect {
    if ([self selectedRow] < 0) return;
    NSRect row = NSInsetRect([self rectOfRow:[self selectedRow]], LMSpace1, LMSpace1);
    LMPalette p = LMPaletteCurrent();
    paint(row, LMRadiusSelection, p.accentSoft, p.accentText,
          [[self window] firstResponder] == self ? LMStrokeFocus : 0);
}
- (void)drawCalculationInRect:(NSRect)frame {
    NSInteger row = [self rowAtPoint:NSMakePoint(NSMidX(frame), NSMidY(frame))];
    LMCalcHistoryItem *item = [self itemAtRow:row];
    if (!item) return;
    LMPalette p = LMPaletteCurrent();
    CGFloat scale = textScale ?: 1;
    NSRect line = NSInsetRect(frame, LMSpace4, 0);
    line.origin.y += LMSpace2 - (row == 0 ? LMValueOffset(&insertion, self) : 0);
    line.size.height = ceil(LMTypeLabelHeight * scale);

    // Reserve the saved unit before truncating an expression. Keep numbers
    // right-aligned in both directions and give the result the full width.
    NSString *unit = historyUnit(item);
    CGFloat size = LMTypeCaptionSize * scale;
    CGFloat width = ceil([LMFont(size, YES) widthOfString:unit]) + LMSpace1;
    NSRect badge, expression;
    NSDivideRect(line, &badge, &expression, width + LMSpace2, rightToLeft ? NSMaxXEdge : NSMinXEdge);
    label(unit, badge, size, YES, p.mutedStrong, rightToLeft ? NSRightTextAlignment : NSLeftTextAlignment);
    label(displayMath([item expression]), expression, LMTypeLabelSize * scale, NO, p.mutedStrong, NSRightTextAlignment);
    line.origin.y = NSMaxY(line) + LMSpace1;
    line.size.height = ceil(LMTypeHeadingHeight * scale);
    label([item formattedResult], line, LMTypeHeadingSize * scale, YES, p.ink, NSRightTextAlignment);
}

// A drag must never also recall a result. Defer the click until release and
// bind both gestures to the exact entry under the original press.
- (void)mouseDown:(NSEvent *)event {
    [self cancelPress];
    [[self window] makeFirstResponder:self];
    pressPoint = [event locationInWindow];
    pressRow = [self rowAtPoint:[self convertPoint:pressPoint fromView:nil]];
    pressedItem = [[self itemAtRow:pressRow] retain];
    pressAction = [event clickCount] == 2 ? [self doubleAction] : [self action];
}
- (void)mouseUp:(NSEvent *)event {
    NSPoint point = [self convertPoint:[event locationInWindow] fromView:nil];
    BOOL activate = pressedItem && [self rowAtPoint:point] == pressRow &&
        NSPointInRect(point, [self visibleRect]) && [self itemAtRow:pressRow] == pressedItem;
    [self cancelPress];
    if (!activate) return;
    [self selectRowIndexes:[NSIndexSet indexSetWithIndex:pressRow] byExtendingSelection:NO];
    [self sendAction:pressAction to:[self target]];
}
- (NSDragOperation)draggingSourceOperationMaskForLocal:(BOOL)local { return NSDragOperationCopy; }
- (void)mouseDragged:(NSEvent *)event {
    NSPoint point = [event locationInWindow];
    if (!pressedItem || hypot(point.x - pressPoint.x, point.y - pressPoint.y) < LMDragThreshold) return;
    LMCalcHistoryItem *item = [self itemAtRow:pressRow];
    BOOL valid = item == pressedItem;
    [self cancelPress];
    if (!valid) return;
    NSPasteboard *board = [NSPasteboard pasteboardWithName:NSDragPboard];
    [board declareTypes:[NSArray arrayWithObject:NSStringPboardType] owner:nil];
    if (![board setString:[item formattedResult] forType:NSStringPboardType]) return;
    [self dragImage:[NSImage imageNamed:NSImageNameMultipleDocuments] at:[self convertPoint:point fromView:nil]
        offset:NSZeroSize event:event pasteboard:board source:self slideBack:YES];
}

enum { CopyHistoryResult, CopyHistoryExpression, CopyHistoryBoth, UseHistory, EditHistory, DeleteHistory };
- (void)performHistoryAction:(id)sender {
    NSInteger row = [self selectedRow];
    LMCalcHistoryItem *item = [self itemAtRow:row];
    if (!item || [sender representedObject] != item || [self isHiddenOrHasHiddenAncestor]) return;
    LMCalcSurfaceView *surface = [self target];
    switch ([sender tag]) {
        case UseHistory: [surface loadRow:NO]; break;
        case EditHistory: [surface loadRow:YES]; break;
        case DeleteHistory: [surface deleteHistoryAtIndex:row]; break;
        default: [surface copyHistoryAtIndex:row part:[sender tag]]; break;
    }
}
- (NSRect)lumenContextMenuAnchor {
    if ([self selectedRow] < 0) return NSZeroRect;
    return NSIntersectionRect([self rectOfRow:[self selectedRow]], [self visibleRect]);
}
- (NSMenu *)lumenContextMenuForEvent:(NSEvent *)event {
    [self cancelPress];
    NSInteger row = [event type] == NSKeyDown ? [self selectedRow] :
        [self rowAtPoint:[self convertPoint:[event locationInWindow] fromView:nil]];
    LMCalcHistoryItem *item = [self itemAtRow:row];
    if (!item) return nil;
    [[self window] makeFirstResponder:self];
    [self selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
    if ([event type] == NSKeyDown) [self scrollRowToVisible:row];

    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Calculation"] autorelease];
    NSString *titles[] = { @"Copy Result", @"Copy Expression", @"Copy Both", @"Use Result",
                           @"Edit Expression", @"Delete Calculation" };
    for (NSInteger i = CopyHistoryResult; i <= DeleteHistory; i++) {
        if (i == UseHistory || i == DeleteHistory) [menu addItem:[NSMenuItem separatorItem]];
        id entry = [menu addItemWithTitle:titles[i] action:@selector(performHistoryAction:) keyEquivalent:@""];
        [entry setTarget:self];
        [entry setTag:i];
        [entry setRepresentedObject:item];
    }
    return menu;
}
// Ordinary AppKit fallback when the Lumen theme isn't loaded.
- (NSMenu *)menuForEvent:(NSEvent *)event { return [self lumenContextMenuForEvent:event]; }
- (void)keyDown:(NSEvent *)event {
    [self cancelPress];
    NSString *key = [event charactersIgnoringModifiers];
    unichar ch = [key length] ? [key characterAtIndex:0] : 0;
    if (ch == NSMenuFunctionKey || (ch == NSF10FunctionKey && ([event modifierFlags] & NSShiftKeyMask))) {
        NSMenu *menu = [self lumenContextMenuForEvent:event];
        if (menu) [NSMenu popUpContextMenu:menu withEvent:event forView:self];
        return;
    }
    if ((ch == NSDeleteFunctionKey || ch == NSDeleteCharacter) &&
        !([event modifierFlags] & (NSControlKeyMask | NSCommandKeyMask | NSAlternateKeyMask | NSShiftKeyMask))) {
        NSInteger row = [self selectedRow];
        if (![event isARepeat] && [self itemAtRow:row])
            [(LMCalcSurfaceView *)[self target] deleteHistoryAtIndex:row];
        return;
    }
    if (![(LMCalcSurfaceView *)[self target] navigate:event]) [super keyDown:event];
}
@end

@interface LMCalcRow : NSTextFieldCell
@end
@implementation LMCalcRow
- (void)drawWithFrame:(NSRect)frame inView:(NSView *)owner {
    [(LMCalcHistory *)owner drawCalculationInRect:frame];
}
@end
