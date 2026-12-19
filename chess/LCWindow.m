// SPDX-License-Identifier: GPL-2.0-or-later
#import "LCWindow.h"
#import "LCPieceArt.h"
#import "../kit/LumenBar.inc"
#import "../kit/LumenIcons.h"
#import "../kit/LumenLayout.h"
#import "../kit/LumenSelection.inc"
#import "../kit/LumenScroll.inc"
#import "../kit/LumenUtility.inc"
#import "../kit/LumenCheckpoint.inc"

@interface LCWindowController (InternalUI)
- (NSInteger)activeHighlightPly;
- (BOOL)isViewingHistory;
- (BOOL)isEngineThinking;
- (NSString *)transientBannerText;
- (LCPosition)displayedPosition;
- (void)showBanner:(NSString *)msg;
- (void)syncPlayerNames;
- (void)focusPane:(id)sender;
- (void)maybeTriggerComputerMove;
- (BOOL)restoreState:(NSDictionary *)state;
- (BOOL)importText:(NSString *)text error:(NSString **)outError;
- (void)cancelPendingEngine;
@end

static void label(NSString *s, NSRect r, CGFloat size, BOOL bold, unsigned ink) {
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:LMFont(size,bold),NSFontAttributeName,
        LMRawColor(ink),NSForegroundColorAttributeName,nil];
    NSString *line = LMFit(s,NSWidth(r),attrs);
    [line drawAtPoint:NSMakePoint(NSMinX(r),round(NSMidY(r)-[line sizeWithAttributes:attrs].height/2))
        withAttributes:attrs];
}

static NSString *moveDescription(LCMoveRecord *record) {
    LCMove m = [record move];
    NSMutableString *s = [NSMutableString stringWithFormat:@"%d. %@ from %@ to %@",
        [record positionBefore].fullmoveNumber, LCPieceName([record movedPiece]),
        [LCChessGame squareName:m.from], [LCChessGame squareName:m.to]];
    if ([record capturedPiece]) [s appendFormat:@", captures %@", LCPieceName([record capturedPiece])];
    if (m.flags & LCMoveFlagEnPassant) [s appendString:@" en passant"];
    if (m.flags & LCMoveFlagCastleK) [s appendString:@", castles kingside"];
    if (m.flags & LCMoveFlagCastleQ) [s appendString:@", castles queenside"];
    if (m.promotion) [s appendFormat:@", promotes to %@",LCPieceName([record positionAfter].board[m.to])];
    if ([[record san] hasSuffix:@"+"]) [s appendString:@", check"];
    if ([[record san] hasSuffix:@"#"]) [s appendString:@", checkmate"];
    return s;
}

@interface LCMoveListView : NSView <LMAccessibleCollection> {
    LCWindowController *controller;
    LMSelection *selection;
    NSArray *records;
    NSUInteger offset;
    NSInteger highlighted;
}
- (id)initWithFrame:(NSRect)frame controller:(LCWindowController *)ctrl;
- (void)sync;
@end

@implementation LCMoveListView
- (id)initWithFrame:(NSRect)frame controller:(LCWindowController *)ctrl {
    if ((self = [super initWithFrame:frame])) {
        controller = ctrl;
        selection = [LMSelection new];
    }
    return self;
}
- (void)dealloc { [selection release]; [records release]; [super dealloc]; }
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)becomeFirstResponder { [self setNeedsDisplay:YES]; return YES; }
- (BOOL)resignFirstResponder { [self setNeedsDisplay:YES]; return YES; }
- (LMCollectionLayout)layout {
    CGFloat w = floor((NSWidth([self bounds])-LMSpace9)/2);
    return (LMCollectionLayout){{LMSpace9,0},{w,LMSizeRow},{w,LMSizeRow},2,[records count]+offset};
}
- (void)sync {
    LCChessGame *game = [controller game];
    NSInteger ply = [controller activeHighlightPly];
    BOOL changed = ![records isEqual:[game moveHistory]];
    if (changed) {
        [records release];
        records = [[game moveHistory] copy];
        NSMutableArray *ids = [NSMutableArray array];
        for (LCMoveRecord *r in records) [ids addObject:[r identity]];
        [selection publish:ids];
        offset = [game positionAtPly:0].sideToMove == LCColorBlack;
    }
    NSSize viewport = [[self superview] bounds].size;
    CGFloat height = (([records count]+offset+1)/2)*LMSizeRow;
    [self setFrameSize:NSMakeSize(viewport.width,MAX(height,viewport.height))];
    if (changed || ply != highlighted) {
        highlighted = ply;
        [selection setIndexes:ply ? [NSIndexSet indexSetWithIndex:ply-1] : [NSIndexSet indexSet]];
        if (!ply && [records count]) [selection focusIndex:0];
        if (ply) [self scrollRectToVisible:LMCollectionRect([self layout],ply-1+offset)];
        else [self scrollPoint:NSZeroPoint];
    }
    [self setNeedsDisplay:YES];
    LMAccessibilityCollectionDidChange(self);
}
- (NSString *)accessibilityLabel { return @"Move history. Escape returns to live play."; }
- (BOOL)lumenAccessibilityAllowsMultipleSelection { return NO; }
- (BOOL)lumenAccessibilityIsGrid { return YES; }
- (NSArray *)lumenAccessibilityItemIDs { return [selection keys]; }
- (NSUInteger)lumenAccessibilityFocusIndex { return [selection focusIndex]; }
- (NSIndexSet *)lumenAccessibilitySelection { return [selection indexes]; }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    return i < [records count] ? moveDescription([records objectAtIndex:i]) : nil;
}
- (NSRect)lumenAccessibilityFrameAtIndex:(NSUInteger)i {
    if (i >= [records count]) return NSZeroRect;
    return NSIntersectionRect([self visibleRect],LMCollectionRect([self layout],i+offset));
}
- (BOOL)lumenAccessibilityFocusAtIndex:(NSUInteger)i {
    if ([self isHiddenOrHasHiddenAncestor] || ![selection focusIndex:i]) return NO;
    [[self window] makeFirstResponder:self];
    [self scrollRectToVisible:LMCollectionRect([self layout],i+offset)];
    [self setNeedsDisplay:YES];
    LMAccessibilityCollectionDidChange(self);
    return YES;
}
- (BOOL)lumenAccessibilitySetSelection:(NSIndexSet *)indexes {
    if ([indexes count] > 1 || ![selection replaceSelection:indexes]) return NO;
    NSUInteger focus = [selection focusIndex];
    [controller inspectPly:[indexes count] ? [indexes firstIndex]+1 : 0];
    if ([selection focusIndex:focus]) {
        [self scrollRectToVisible:LMCollectionRect([self layout],focus+offset)];
        LMAccessibilityCollectionDidChange(self);
    }
    return YES;
}
- (BOOL)lumenAccessibilityActivateAtIndex:(NSUInteger)i {
    if (![self lumenAccessibilityFocusAtIndex:i]) return NO;
    [controller inspectPly:i+1];
    return YES;
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSUInteger i = LMCollectionIndexAtPoint([self layout],p);
    if (i != NSNotFound && i >= offset) [self lumenAccessibilityActivateAtIndex:i-offset];
}
- (void)keyDown:(NSEvent *)event {
    NSString *chars = [event charactersIgnoringModifiers];
    unichar key = [chars length] ? [chars characterAtIndex:0] : 0;
    NSUInteger i = [selection focusIndex], next;
    if (key == 27) [controller returnToLive:self];
    else if (key == ' ' || key == '\r') [self lumenAccessibilityActivateAtIndex:i];
    else if ([records count] && LMCollectionNavigate([self layout],i == NSNotFound ? i : i+offset,key,&next)) {
        next = MAX(next,offset)-offset;
        if ([event modifierFlags] & (NSControlKeyMask|NSCommandKeyMask)) [self lumenAccessibilityFocusAtIndex:next];
        else [self lumenAccessibilityActivateAtIndex:next];
    } else [super keyDown:event];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    [LMRawColor(p.canvas) setFill]; NSRectFill(dirty);
    BOOL focused = [[self window] isKeyWindow] && [[self window] firstResponder] == self;
    if (![records count]) {
        label(@"Moves will appear here",NSInsetRect(NSMakeRect(0,8,NSWidth([self bounds]),LMSizeRow),12,0),
              LMTypeLabelSize,NO,p.mutedStrong);
        if (focused) LMCollectionDrawSelection([self visibleRect],NO,YES,p);
    }
    LMCollectionLayout grid = [self layout];
    for (NSUInteger i = 0; i < [records count]; i++) {
        NSRect cell = LMCollectionRect(grid,i+offset);
        if (!NSIntersectsRect(cell,dirty)) continue;
        LCMoveRecord *rec = [records objectAtIndex:i];
        if (!i || (i+offset)%2 == 0) {
            NSRect number = NSMakeRect(LMSpace2,NSMinY(cell),LMSpace8,LMSizeRow);
            label([NSString stringWithFormat:@"%d.",[rec positionBefore].fullmoveNumber],number,
                  LMTypeCaptionSize,NO,p.mutedStrong);
        }
        BOOL active = [[selection indexes] containsIndex:i];
        LMCollectionDrawSelection(NSInsetRect(cell,1,1),active,focused && [selection focusIndex]==i,p);
        label([rec san],NSInsetRect(cell,LMSpace3,0),LMTypeLabelSize,active,active ? p.accentText : p.ink);
    }
}
@end

@interface LCStatusField : NSTextField
@end
@implementation LCStatusField
- (BOOL)lumenAccessibilityStatus { return YES; }
- (void)drawRect:(NSRect)dirty {
    label([self stringValue],[self bounds],LMTypeLabelSize,YES,LMPaletteCurrent().ink);
}
- (NSString *)accessibilityLabel { return [self toolTip]; }
@end

typedef enum {
    New, Undo, Redo, Hint, Flip, SwitchPane, Computer, Local, White, Black, Easier, Harder,
    Slate, Walnut, Sage, First, Previous, Next, Live, Save, Open, Copy, Resign, ButtonCount
} LCButton;

// Keep AppKit activation, accessible names and motion on the bar control.
@interface LCChoiceButton : LMBarButton
@end
@implementation LCChoiceButton
- (void)drawRect:(NSRect)damage {
    [super drawRect:damage];
    NSInteger i = [self tag];
    NSRect r = [self bounds];
    if (i>=First && i<=Next) {
        NSRect box = NSMakeRect(NSMidX(r)-LMSizeIcon/2,NSMidY(r)-LMSizeIcon/2,LMSizeIcon,LMSizeIcon);
        NSColor *ink = LMRawColor([self isEnabled] ? palette.ink : palette.disabledText);
        LMDrawIcon(i==Next ? LMIconForward : LMIconBack,box,ink,NO);
        if (i==First) {
            [ink set];
            NSRectFill(NSMakeRect(NSMinX(box)+3,NSMinY(box)+4,LMStrokeFocus,12));
        }
    } else if (i>=Slate && i<=Sage) {
        [LCBoardView drawSwatch:i-Slate inRect:NSMakeRect(LMSpace2,NSMidY(r)-8,16,16)];
        label([[NSArray arrayWithObjects:@"Slate",@"Walnut",@"Sage",nil] objectAtIndex:i-Slate],
              NSMakeRect(28,0,NSWidth(r)-30,NSHeight(r)),LMTypeCaptionSize,marked,marked ? palette.accentText : palette.ink);
    }
}
- (void)keyDown:(NSEvent *)event {
    NSInteger i = [self tag];
    NSString *s = [event charactersIgnoringModifiers];
    unichar key = [s length] ? [s characterAtIndex:0] : 0;
    NSInteger lo = i<=Local ? Computer : i<=Black ? White : Slate;
    NSInteger hi = i<=Local ? Local : i<=Black ? Black : Sage;
    if (i>=lo && i<=hi && (key==NSLeftArrowFunctionKey || key==NSRightArrowFunctionKey)) {
        NSInteger next = key==NSLeftArrowFunctionKey ? MAX(lo,i-1) : MIN(hi,i+1);
        if (i!=next) {
            LMBarButton *b = (id)[[self superview] viewWithTag:next];
            [[self window] makeFirstResponder:b];
            [b accessibilityPerformPress];
        }
    } else [super keyDown:event];
}
@end

@interface LCContentView : NSView {
    LCWindowController *controller;
    LCBoardView *boardView;
    NSScrollView *historyScroll;
    LCMoveListView *historyList;
    LMBarButton *buttons[ButtonCount];
    LMBarMark *modeMark;
    LCStatusField *status;
    BOOL compact, showingMoves;
    NSRect pane, work, setup, nav;
}
- (void)layoutSubviews;
- (void)focusPane:(id)sender;
- (void)focusBoard;
@end

@interface LCWindow : LMUtilityWindow
@end
@implementation LCWindow
// On native Wayland AppKit may match a lowercase z before checking Shift.
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    NSUInteger flags = [event modifierFlags];
    if ((flags & (NSCommandKeyMask|NSControlKeyMask)) && !(flags & NSAlternateKeyMask) &&
        [[[event charactersIgnoringModifiers] lowercaseString] isEqual:@"z"] &&
        ![[self firstResponder] isKindOfClass:[NSText class]] && ![NSApp modalWindow] && ![self attachedSheet]) {
        LCWindowController *ctrl = (id)[self delegate];
        if (flags & NSShiftKeyMask) [ctrl redoMove:self];
        else [ctrl undoMove:self];
        return YES;
    }
    return [super performKeyEquivalent:event];
}
- (void)sendEvent:(NSEvent *)event {
    if ([event type]==NSKeyDown && ![self attachedSheet] && ![NSApp modalWindow]) {
        NSString *chars = [event charactersIgnoringModifiers];
        unichar key = [chars length] ? [chars characterAtIndex:0] : 0;
        if (key == NSF6FunctionKey) { [(LCWindowController *)[self delegate] focusPane:self]; return; }
        if (key == '\t' || key == NSBackTabCharacter) {
            if (key == NSBackTabCharacter || ([event modifierFlags]&NSShiftKeyMask)) [self selectPreviousKeyView:nil];
            else [self selectNextKeyView:nil];
            return;
        }
    }
    [[LMLifetime shared] beginCommand];
    @try { [super sendEvent:event]; }
    @finally { [[LMLifetime shared] endCommand]; }
}
@end

@implementation LCContentView
- (BOOL)isFlipped { return YES; }
- (id)initWithFrame:(NSRect)frame controller:(LCWindowController *)ctrl boardView:(LCBoardView *)bv
      historyScroll:(NSScrollView *)hs historyList:(LCMoveListView *)hl {
    if (!(self = [super initWithFrame:frame])) return nil;
    controller = ctrl;
    boardView = bv;
    historyScroll = hs;
    historyList = hl;
    [self addSubview:bv];
    [self addSubview:hs];
    status = [[[LCStatusField alloc] initWithFrame:NSZeroRect] autorelease];
    [status setBordered:NO]; [status setEditable:NO]; [status setSelectable:NO]; [status setDrawsBackground:NO];
    [status setFont:LMFont(LMTypeLabelSize,YES)];
    [[status cell] setLineBreakMode:NSLineBreakByTruncatingTail];
    [self addSubview:status];
    for (int i=0; i<ButtonCount; i++) {
        Class type = (i>=Computer && i<=Next) ? [LCChoiceButton class] : [LMBarButton class];
        LMBarButton *b = [[[type alloc] initWithFrame:NSZeroRect] autorelease];
        buttons[i] = b;
        [b setTag:i]; [b setTarget:self]; [b setAction:@selector(perform:)];
        [self addSubview:b];
    }
    modeMark = [[[LMBarMark alloc] initWithFrame:NSZeroRect] autorelease];
    [self addSubview:modeMark];
    return self;
}
- (void)focusBoard {
    showingMoves = NO;
    [self layoutSubviews];
    [[self window] makeFirstResponder:boardView];
}
- (void)focusPane:(id)sender {
    if (compact ? showingMoves : [[self window] firstResponder] == historyList) [self focusBoard];
    else {
        showingMoves = YES;
        [self layoutSubviews];
        [[self window] makeFirstResponder:historyList];
    }
}
- (void)perform:(id)sender {
    LCButton action = [sender tag];
    switch (action) {
        case New: [controller newGame:sender]; break;
        case Undo: [controller undoMove:sender]; break;
        case Redo: [controller redoMove:sender]; break;
        case Hint: [controller requestHint:sender]; break;
        case Flip: [controller flipBoard:sender]; break;
        case SwitchPane: [self focusPane:sender]; break;
        case Computer: case Local:
            [controller setGameMode:action == Computer ? LCGameModeComputer : LCGameModeTwoPlayer]; break;
        case White: case Black: [controller setHumanColor:action == White ? LCColorWhite : LCColorBlack]; break;
        case Easier: case Harder: [controller setDifficulty:[controller difficulty]+(action == Easier ? -1 : 1)]; break;
        case Slate: case Walnut: case Sage: [controller setBoardTheme:action-Slate]; break;
        case First: [controller stepHistoryFirst:self]; break;
        case Previous: [controller stepHistoryPrev:self]; break;
        case Next: [controller stepHistoryNext:self]; break;
        case Live: [controller returnToLive:self]; break;
        case Save: [controller saveGamePanel:self]; break;
        case Open: [controller openGamePanel:self]; break;
        case Copy: [controller copyFEN:self]; break;
        case Resign: [controller resignGame:self]; break;
        default: break;
    }
}
- (void)layoutSubviews {
    NSRect b = [self bounds];
    CGFloat w = NSWidth(b), h = NSHeight(b);
    LMPalette p = LMPaletteCurrent();
    BOOL computer = [controller gameMode] == LCGameModeComputer;
    BOOL narrow = w < LMLayoutCompactMin + LMLayoutListMin + (LMHeaderClass() ? LMSpace10 : 0);
    CGFloat top = LMSizeHeader + (narrow ? LMSpace8 : 0);
    NSRect body = NSMakeRect(0,top,w,h-top);
    LMUtilityLayout split = LMUtilitySplit(body,LMLayoutCompactMin,YES,1);
    NSResponder *focus = [[self window] firstResponder];
    if (narrow && !compact) {
        showingMoves = focus == historyList;
        for (int i=Computer; i<ButtonCount; i++) if (focus==buttons[i]) showingMoves = YES;
    }
    compact = narrow;
    work = compact ? body : split.work;
    pane = compact ? body : split.pane;
    BOOL moves = !compact || showingMoves;
    [historyScroll setHidden:!moves];
    [boardView setHidden:compact && showingMoves];
    CGFloat statusHeight = compact ? LMSizeRow : 0;
    CGFloat side = MIN(NSWidth(work)-LMSpace6,NSHeight(work)-2*LMSizeRow-statusHeight-LMSpace4);
    NSRect board = NSMakeRect(floor((NSWidth(work)-side)/2),floor(NSMidY(work)+statusHeight/2-side/2),side,side);
    [boardView setFrame:board];
    CGFloat x = NSMinX(pane)+LMSpace3, width = NSWidth(pane)-2*LMSpace3;
    CGFloat y = top + LMSpace2;
    [status setFrame:NSMakeRect(moves ? x : LMSpace3,y,moves ? width : w-2*LMSpace3,LMTypeBodyHeight)];
    [status setTextColor:LMRawColor(p.ink)];
    NSString *message = [controller transientBannerText] ?: [controller boardStatus];
    if (![[status stringValue] isEqual:message]) { [status setStringValue:message]; [status setToolTip:message]; }
    NSRect rects[ButtonCount] = {0};
    CGFloat toolW = compact ? MIN(w-2*LMSpace1,420) : 360;
    NSRect tools = NSMakeRect(compact ? floor((w-toolW)/2) : w-(LMHeaderClass() ? LMHeaderControlsInset()+LMSpace2 : LMSpace2)-toolW,
                              compact ? LMSizeHeader+LMSpace1 : LMSizeHeaderInset,toolW,LMSizeControl);
    for (int i=New; i<=(compact ? SwitchPane : Flip); i++)
        rects[i] = LMGridCell(tools,compact ? 6 : 5,1,i,LMSpace1);
    setup = NSMakeRect(x,y+LMSizeRow,width,LMSizeControl);
    rects[Computer] = LMGridCell(setup,2,1,0,0);
    rects[Local] = LMGridCell(setup,2,1,1,0);
    NSRect colors = NSMakeRect(x+72,NSMinY(setup)+LMSpace8,width-72,LMSizeControl);
    if (computer) {
        rects[White] = LMGridCell(colors,2,1,0,0);
        rects[Black] = LMGridCell(colors,2,1,1,0);
        rects[Easier] = NSMakeRect(NSMinX(colors),NSMinY(colors)+LMSpace8,LMSizeTarget,LMSizeTarget);
        rects[Harder] = NSMakeRect(NSMaxX(colors)-LMSizeTarget,NSMinY(rects[Easier]),LMSizeTarget,LMSizeTarget);
    }
    NSRect themes = NSOffsetRect(setup,0,(computer ? 3 : 1)*LMSpace8);
    for (int i=Slate; i<=Sage; i++) rects[i] = LMGridCell(themes,3,1,i-Slate,0);
    nav = NSOffsetRect(themes,0,LMSizeHeader);
    for (int i=First; i<=Next; i++)
        rects[i] = NSMakeRect(NSMaxX(nav)-68-(Next-i+1)*LMSizeTarget,NSMinY(nav),LMSizeTarget,LMSizeTarget);
    rects[Live] = NSMakeRect(NSMaxX(nav)-68,NSMinY(nav),68,LMSizeTarget);
    NSRect footer = NSMakeRect(x,h-LMSpace8,width,LMSizeControl);
    for (int i=Save; i<=Resign; i++) rects[i] = LMGridCell(footer,4,1,i-Save,0);
    [historyScroll setFrame:NSMakeRect(x,NSMaxY(nav)+LMSpace2,width,MAX(LMSizeRow,NSMinY(footer)-NSMaxY(nav)-LMSpace4))];
    [historyList sync];

    NSString *labels[] = {@"New", @"Undo", @"Redo", @"Hint", @"Flip", showingMoves ? @"Board" : @"Moves",
        @"Computer", @"2 Players", @"White", @"Black", @"−", @"+", @"", @"", @"",
        @"", @"", @"", @"Live", @"Save", @"Open", @"FEN", @"Resign"};
    NSString *strength = [LCUCIEngine displayNameForDifficulty:[controller difficulty]];
    NSString *names[] = {@"New game (Ctrl+N)", @"Undo (Ctrl+Z)", @"Redo (Ctrl+Shift+Z)", @"Hint (Ctrl+H)",
        @"Flip board (Ctrl+F)", showingMoves ? @"Show board (F6)" : @"Show moves (F6)",
        @"Play against computer", @"Local two players", @"Play as White", @"Play as Black",
        [NSString stringWithFormat:@"Decrease strength, currently %@",strength],
        [NSString stringWithFormat:@"Increase strength, currently %@",strength], @"Lumen Slate", @"Warm Walnut", @"Tournament Sage", @"Starting position",
        @"Previous move (Page Up)", @"Next move (Page Down)", @"Return to live position (Escape)",
        @"Save game…", @"Open game…", @"Copy FEN", @"Resign"};
    NSView *last = boardView;
    for (int i=0; i<ButtonCount; i++) {
        LMBarButton *button = buttons[i];
        BOOL hidden = NSIsEmptyRect(rects[i]) || (!moves && i>=Computer);
        [button setHidden:hidden];
        if (hidden) continue;
        [button setFrame:rects[i]];
        BOOL selected = i==Computer ? computer : i==Local ? !computer :
            i==White ? [controller humanColor]==LCColorWhite : i==Black ? [controller humanColor]==LCColorBlack :
            i>=Slate && i<=Sage && i-Slate==(int)[controller boardTheme];
        BOOL enabled = YES;
        switch (i) {
            case Hint: enabled = [controller canRequestHint]; break;
            case Undo: enabled = [controller canUndo]; break;
            case Redo: enabled = [controller canRedo]; break;
            case First: case Previous: enabled = [controller activeHighlightPly]>0; break;
            case Live: case Next: enabled = [controller isViewingHistory]; break;
            case Easier: enabled = [controller difficulty]>0; break;
            case Harder: enabled = [controller difficulty]<LCDifficultyMaster; break;
            case Resign: enabled = [controller canEndGame]; break;
        }
        [button setEnabled:enabled];
        [button configure:names[i] label:labels[i] selected:selected palette:p];
        [button setPrimary:i==Live && enabled];
        // One Tab stop per group. Arrows move between its choices.
        if (((i>=Computer && i<=Black) || (i>=Slate && i<=Sage)) && !selected) continue;
        [last setNextKeyView:button];
        last = button;
        if (i==Live) { [last setNextKeyView:historyList]; last=historyList; }
    }
    [last setNextKeyView:boardView];
    for (int i=0; i<ButtonCount; i++)
        if (focus==buttons[i] && ([buttons[i] isHidden] || ![buttons[i] isEnabled]))
            [[self window] makeFirstResponder:[boardView isHidden] ? (NSView *)historyList : boardView];
    [modeMark setHidden:!moves];
    BOOL resized = !NSEqualRects([modeMark frame],setup);
    [modeMark setFrame:setup];
    [modeMark selectRect:LMGridCell([modeMark bounds],2,1,computer ? 0 : 1,0) color:p.accentText animated:!resized];
    [self setNeedsDisplay:YES];
}
- (void)resizeSubviewsWithOldSize:(NSSize)oldSize {
    [super resizeSubviewsWithOldSize:oldSize];
    [self layoutSubviews];
}
- (void)drawPlayer:(LCColor)color in:(NSRect)r {
    LMPalette p = LMPaletteCurrent();
    LCPosition pos = [controller displayedPosition];
    BOOL computer = [controller gameMode]==LCGameModeComputer;
    BOOL opponent = computer && [controller humanColor]!=color;
    NSString *name = opponent ? [controller engineDisplayName] : color==LCColorWhite ? @"White" : @"Black";
    if (computer && !opponent) name = [name stringByAppendingString:@" · You"];
    BOOL turn = pos.sideToMove==color && ([controller isViewingHistory] || ![[controller game] isGameOver]);
    LCDrawChessPiece(LCPieceKing,color,NSMakeRect(NSMinX(r),NSMinY(r)+4,28,28),NO,1);
    CGFloat titleW = MIN(172,NSWidth(r)-132);
    label(name,NSMakeRect(NSMinX(r)+32,NSMinY(r),titleW,LMSizeRow),LMTypeLabelSize,YES,p.ink);
    CGFloat x = NSMinX(r)+32+titleW;
    NSArray *records = [[controller game] moveHistory];
    int material[] = {0,1,3,3,5,9,0}, advantage = 0;
    for (int i=0; i<64; i++) {
        int8_t piece = pos.board[i];
        advantage += material[LCPieceTypeOf(piece)] * (LCPieceColorOf(piece)==color ? 1 : -1);
    }
    for (NSInteger i=0; i<[controller activeHighlightPly] && x<NSMaxX(r)-118; i++) {
        int8_t piece = [[records objectAtIndex:i] capturedPiece];
        if (piece && LCPieceColorOf(piece)!=color) {
            LCDrawChessPiece(LCPieceTypeOf(piece),LCPieceColorOf(piece),NSMakeRect(x,NSMinY(r)+8,20,20),NO,1);
            x += 14;
        }
    }
    if (advantage>0) label([NSString stringWithFormat:@"+%d",advantage],NSMakeRect(x+4,NSMinY(r),40,LMSizeRow),
                          LMTypeCaptionSize,YES,p.mutedStrong);
    if (turn) label(opponent && [controller isEngineThinking] ? @"Thinking…" : @"To move",
        NSMakeRect(NSMaxX(r)-78,NSMinY(r),78,LMSizeRow),LMTypeLabelSize,YES,p.accentText);
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    [LMRawColor(p.windowBg) set]; NSRectFill(dirty);
    if (![boardView isHidden]) {
        NSRect r = [boardView frame];
        LCColor near = [controller isBoardFlipped] ? LCColorBlack : LCColorWhite;
        [self drawPlayer:LCOppositeColor(near) in:NSMakeRect(NSMinX(r),NSMinY(r)-LMSizeRow,NSWidth(r),LMSizeRow)];
        [self drawPlayer:near in:NSMakeRect(NSMinX(r),NSMaxY(r),NSWidth(r),LMSizeRow)];
    }
    if ([historyScroll isHidden]) return;
    [LMRawColor(p.sidebarBg) set]; NSRectFill(pane);
    [LMRawColor(p.border) set]; NSRectFill(NSMakeRect(NSMinX(pane),NSMinY(pane),1,NSHeight(pane)));
    for (int i=Computer; i<=Sage; i++) {
        if ([buttons[i] isHidden]) continue;
        [LMRawColor(p.controlBg) set];
        [[NSBezierPath bezierPathWithRoundedRect:[buttons[i] frame] xRadius:LMRadiusControl yRadius:LMRadiusControl] fill];
    }
    if ([controller gameMode]==LCGameModeComputer) {
        NSRect r = [buttons[White] frame];
        label(@"Play as",NSMakeRect(NSMinX(setup),NSMinY(r),72,LMSizeRow),LMTypeLabelSize,NO,p.mutedStrong);
        r = [buttons[Easier] frame];
        label(@"Strength",NSMakeRect(NSMinX(setup),NSMinY(r),72,LMSizeRow),LMTypeLabelSize,NO,p.mutedStrong);
        NSString *level = [LCUCIEngine displayNameForDifficulty:[controller difficulty]];
        CGFloat space = NSWidth(setup)-72-2*LMSizeTarget;
        CGFloat size = [level sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(LMTypeCaptionSize,YES)
            forKey:NSFontAttributeName]].width;
        label(level,NSMakeRect(NSMaxX(r)+MAX(0,floor((space-size)/2)),NSMinY(r),space,LMSizeControl),
            LMTypeCaptionSize,YES,p.ink);
    }
    label(@"Moves",nav,LMTypeHeadingSize,YES,p.ink);
}
@end

@implementation LCWindowController

- (id)initWithDelegate:(id<LCWindowControllerDelegate>)aDelegate {
    self = [super init];
    if (!self) return nil;
    delegate = aDelegate;
    game = [[LCChessGame alloc] init];
    gameMode = LCGameModeComputer;
    humanColor = LCColorWhite;
    viewingPly = -1;

    uciEngine = [[LCUCIEngine alloc] initWithDelegate:self];
    [uciEngine setDifficulty:LCDifficultyClub];
    [uciEngine start];
    [self syncPlayerNames];

    NSUInteger style = NSTitledWindowMask | NSClosableWindowMask |
                       NSMiniaturizableWindowMask | NSResizableWindowMask;
    NSRect frame = NSMakeRect(140, 80, 1040, 720);
    window = [[LCWindow alloc] initWithContentRect:frame
                                         styleMask:style
                                           backing:NSBackingStoreBuffered
                                             defer:NO];
    [window setTitle:@"Chess"];
    [window setContentMinSize:NSMakeSize(LMLayoutCompactMin, 480)];
    [window setDelegate:self];
    [window setReleasedWhenClosed:NO];

    boardView = [[LCBoardView alloc] initWithFrame:NSMakeRect(0, 0, 500, 500) delegate:self];

    historyListView = [[LCMoveListView alloc] initWithFrame:NSMakeRect(0, 0, 240, 180) controller:self];
    historyScroll = [[LMScrollView alloc] initWithFrame:NSMakeRect(0, 0, 260, 200)];
    [historyScroll setBorderType:NSNoBorder];
    [historyScroll setHasVerticalScroller:YES];
    [historyScroll setHasHorizontalScroller:NO];
    [historyScroll setAutohidesScrollers:YES];
    [historyScroll setDrawsBackground:YES];
    [historyScroll setBackgroundColor:LMColorSurfaceBg()];
    [[historyScroll contentView] setDrawsBackground:YES];
    [[historyScroll contentView] setBackgroundColor:LMColorSurfaceBg()];
    [historyScroll setDocumentView:historyListView];

    LCContentView *root = [[LCContentView alloc] initWithFrame:NSMakeRect(0, 0, 1040, 720)
                                                    controller:self
                                                     boardView:boardView
                                                 historyScroll:historyScroll
                                                   historyList:(LCMoveListView *)historyListView];
    [root setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    surfaceView = root;
    [window setContentView:surfaceView];
    if (LMHeaderClass()) [LMHeaderClass() attachTo:surfaceView title:@"Chess" menuX:0];
    [window setInitialFirstResponder:boardView];
    NSString *path = [NSHomeDirectory() stringByAppendingPathComponent:@".local/state/lumenstep/chess/session.plist"];
    NSData *data = [NSData dataWithContentsOfFile:path];
    NSDictionary *state = data ? [NSPropertyListSerialization propertyListWithData:data
        options:0 format:NULL error:NULL] : nil;
    if ([state isKindOfClass:[NSDictionary class]] && [self restoreState:state]) {
        id older = [state objectForKey:@"previous"];
        if ([older isKindOfClass:[NSDictionary class]]) previous = [older copy];
        [(LCWindow *)window restoreUtilityGeometry:[state objectForKey:@"geometry"]];
    } else if ([[NSFileManager defaultManager] fileExistsAtPath:path]) {
        // Keep an unreadable checkpoint intact for manual recovery.
        NSString *backup = [path stringByAppendingFormat:@".%@",[[NSUUID UUID] UUIDString]];
        if (![[NSFileManager defaultManager] moveItemAtPath:path toPath:backup error:NULL])
            path = [path stringByAppendingString:@".recovered"];
        [self showError:@"Could not reopen the saved game. Original kept."];
    }
    checkpoint = [[LMCheckpoint alloc] initWithPath:path byteLimit:4*1024*1024];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(checkpointFinished:)
        name:LMCheckpointDidFinish object:checkpoint];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(appearanceChanged:)
                                                 name:LMAppearanceDidChangeNotification
                                               object:nil];

    [(LCContentView *)surfaceView layoutSubviews];
    [self refreshUI];
    return self;
}

- (void)appearanceChanged:(NSNotification *)note {
    NSColor *bg = LMColorSurfaceBg();
    [historyScroll setBackgroundColor:bg];
    [[historyScroll contentView] setBackgroundColor:bg];
    [historyScroll setNeedsDisplay:YES];
    [historyListView setNeedsDisplay:YES];
    [boardView setNeedsDisplay:YES];
    [surfaceView setNeedsDisplay:YES];
    [(LCContentView *)surfaceView layoutSubviews];
    [window setViewsNeedDisplay:YES];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [self shutdown];
    [bannerTimer invalidate];
    [checkpoint release]; [previous release]; [failure release]; [savedPGN release];
    [transientBanner release];
    [boardView release];
    [historyListView release];
    [historyScroll release];
    [surfaceView release];
    [window release];
    [uciEngine release];
    [game release];
    [super dealloc];
}

- (NSWindow *)window { return window; }

- (void)focusPane:(id)sender { [(LCContentView *)surfaceView focusPane:sender]; }

- (void)showWindow {
    started = YES;
    [[LMLifetime shared] handleTerminationOnMainThread];
    [window makeKeyAndOrderFront:nil];
    [window makeFirstResponder:boardView];
    [self maybeTriggerComputerMove];
    [self refreshUI];
    fprintf(stderr, "LumenChess ready (%s, engine=%s)\n",
            gameMode == LCGameModeComputer ? "computer" : "2p",
            [[self engineDisplayName] UTF8String]);
    fflush(stderr);
}

- (NSDictionary *)snapshot {
    return [NSDictionary dictionaryWithObjectsAndKeys:[game exportPGN],@"game",
        [NSNumber numberWithInt:gameMode],@"mode", [NSNumber numberWithInt:humanColor],@"side",
        [NSNumber numberWithBool:imported],@"imported", [NSNumber numberWithBool:[boardView isFlippedBoard]],@"flipped",
        [NSNumber numberWithInt:[boardView boardTheme]],@"theme", [NSNumber numberWithInt:[uciEngine difficulty]],@"level",
        [NSNumber numberWithBool:[boardView showLegalMoves]],@"legal", [NSNumber numberWithBool:[boardView showCoordinates]],@"coordinates",nil];
}
- (NSDictionary *)session {
    NSMutableDictionary *state = [NSMutableDictionary dictionaryWithDictionary:[self snapshot]];
    if (previous) [state setObject:previous forKey:@"previous"];
    [state setObject:[(LCWindow *)window utilityGeometry] forKey:@"geometry"];
    return state;
}
- (BOOL)restoreState:(NSDictionary *)state {
    NSString *pgn = [state objectForKey:@"game"];
    if (![pgn isKindOfClass:[NSString class]]) return NO;
    for (NSString *key in [@"mode side imported flipped theme level legal coordinates" componentsSeparatedByString:@" "])
        if (![[state objectForKey:key] isKindOfClass:[NSNumber class]]) return NO;
    if (![game loadPGNOrFEN:pgn error:NULL]) return NO;
    gameMode = [[state objectForKey:@"mode"] boolValue] ? LCGameModeTwoPlayer : LCGameModeComputer;
    humanColor = [[state objectForKey:@"side"] boolValue] ? LCColorBlack : LCColorWhite;
    imported = [[state objectForKey:@"imported"] boolValue];
    [boardView setFlippedBoard:[[state objectForKey:@"flipped"] boolValue]];
    [boardView setBoardTheme:MIN(2,[[state objectForKey:@"theme"] unsignedIntegerValue])];
    [uciEngine setDifficulty:MIN(4,[[state objectForKey:@"level"] unsignedIntegerValue])];
    [boardView setShowLegalMoves:[[state objectForKey:@"legal"] boolValue]];
    [boardView setShowCoordinates:[[state objectForKey:@"coordinates"] boolValue]];
    return YES;
}
- (void)checkpointFinished:(NSNotification *)note {
    [(LCContentView *)surfaceView layoutSubviews];
}
- (BOOL)canRestore { return previous != nil; }
- (void)restorePrevious:(id)sender {
    NSDictionary *current = [self snapshot];
    if (![self restoreState:previous]) { [self showError:@"Could not recover the previous game"]; return; }
    [self cancelPendingEngine];
    [previous release]; previous = [current copy];
    [failure release]; failure = nil;
    [boardView clearHint]; [boardView clearSelection]; [boardView cancelPromotion];
    [self showBanner:nil];
    viewingPly = -1;
    [self refreshUI];
    [self maybeTriggerComputerMove];
}
- (BOOL)prepareClose {
    if (closing || [checkpoint flush:[self session]]) return YES;
    if ([savedPGN isEqual:[game exportPGN]] || (![game plyCount] && !imported && ![game isGameOver])) return YES;
    [self showError:@"Recovery failed. Save a PGN copy before closing."];
    return NO;
}
- (BOOL)windowShouldClose:(id)sender { return [self prepareClose]; }
- (void)shutdown {
    if (closing) return;
    closing = YES;
    [self cancelPendingEngine];
    [uciEngine stopEngine];
    [bannerTimer invalidate]; bannerTimer = nil;
}

- (void)syncPlayerNames {
    if (imported) return;
    if (gameMode == LCGameModeComputer) {
        NSString *eng = [self engineDisplayName];
        if (humanColor == LCColorWhite) {
            [game setWhitePlayerName:@"White"];
            [game setBlackPlayerName:eng];
        } else {
            [game setWhitePlayerName:eng];
            [game setBlackPlayerName:@"Black"];
        }
    } else {
        [game setWhitePlayerName:@"White"];
        [game setBlackPlayerName:@"Black"];
    }
}

// ---- Accessors ----

- (LCChessGame *)game { return game; }
- (LCGameMode)gameMode { return gameMode; }
- (LCColor)humanColor { return humanColor; }
- (LCDifficulty)difficulty { return [uciEngine difficulty]; }
- (LCBoardTheme)boardTheme { return [boardView boardTheme]; }
- (BOOL)isBoardFlipped { return [boardView isFlippedBoard]; }
- (BOOL)showLegalMoves { return [boardView showLegalMoves]; }
- (BOOL)showCoordinates { return [boardView showCoordinates]; }
- (BOOL)canUndo {
    if ([self isViewingHistory]) return NO;
    if (gameMode == LCGameModeComputer && ![game hasDeclaredResult] && [game plyCount]==1 &&
        [game sideToMove]==humanColor) return NO;
    return [game canUndo];
}
- (BOOL)canEndGame { return ![self isViewingHistory] && ![game isGameOver]; }
- (BOOL)canRedo { return ![self isViewingHistory] && [game canRedo]; }
- (BOOL)canRequestHint { return [self canEndGame] && !engineThinking && ![boardView isPromotionPending]; }
- (NSString *)engineDisplayName {
    return [uciEngine isAvailable] ? [uciEngine engineName] : @"Built-in AI";
}

- (NSInteger)activeHighlightPly {
    if (viewingPly >= 0) return viewingPly;
    return (NSInteger)[game plyCount];
}

- (BOOL)isViewingHistory {
    return viewingPly >= 0 && viewingPly < (NSInteger)[game plyCount];
}

- (BOOL)isEngineThinking { return engineThinking; }
- (NSString *)transientBannerText {
    if ([checkpoint failed]) return [savedPGN isEqual:[game exportPGN]] ?
        @"PGN saved. Recovery unavailable." : @"Recovery failed. Save a PGN copy.";
    return failure ?: transientBanner;
}
- (NSString *)boardStatus {
    if ([self isViewingHistory]) return [NSString stringWithFormat:@"Review · %ld of %lu",
        (long)viewingPly,(unsigned long)[game plyCount]];
    if ([boardView isPromotionPending]) return @"Promote · Q, R, B or N";
    if (requestingHint) return @"Finding a hint…";
    return [game statusText];
}
- (void)showError:(NSString *)reason {
    [failure release]; failure = [reason copy];
    [(LCContentView *)surfaceView layoutSubviews];
}

- (LCPosition)displayedPosition {
    if ([self isViewingHistory]) {
        return [game positionAtPly:(NSUInteger)viewingPly];
    }
    return [game position];
}

- (void)showBanner:(NSString *)msg {
    [bannerTimer invalidate];
    bannerTimer = nil;
    [transientBanner autorelease];
    transientBanner = [msg copy];
    if (msg) {
        bannerTimer = [NSTimer scheduledTimerWithTimeInterval:4
                                                       target:self
                                                     selector:@selector(clearBanner:)
                                                     userInfo:nil
                                                      repeats:NO];
    }
    [(LCContentView *)surfaceView layoutSubviews];
}

- (void)clearBanner:(NSTimer *)timer {
    bannerTimer = nil;
    [transientBanner release];
    transientBanner = nil;
    [(LCContentView *)surfaceView layoutSubviews];
}

- (void)refreshUI {
    if (started && !closing && ![self isViewingHistory]) [checkpoint enqueue:[self session]];
    LCPosition pos = [self displayedPosition];
    NSInteger dispPly = [self activeHighlightPly];

    int lmFrom = -1, lmTo = -1;
    if (dispPly > 0 && (NSUInteger)dispPly <= [game plyCount]) {
        LCMoveRecord *rec = [[game moveHistory] objectAtIndex:(NSUInteger)(dispPly - 1)];
        lmFrom = [rec move].from;
        lmTo = [rec move].to;
    }

    int chkSq = -1;
    if ([LCChessGame isKingInCheck:pos.sideToMove inPosition:&pos]) {
        int8_t kingP = LCPieceMake(LCPieceKing, pos.sideToMove);
        for (int i = 0; i < 64; i++) {
            if (pos.board[i] == kingP) { chkSq = i; break; }
        }
    }

    BOOL canMoveNow = ![game isGameOver] && ![self isViewingHistory] && !engineThinking;
    if (canMoveNow && gameMode == LCGameModeComputer && [game sideToMove] != humanColor) {
        canMoveNow = NO;
    }

    [boardView setPosition:pos lastMoveFrom:lmFrom lastMoveTo:lmTo checkSquare:chkSq];
    [boardView setInteractionEnabled:canMoveNow];

    [(LCContentView *)surfaceView layoutSubviews];
    [historyListView setNeedsDisplay:YES];
    [surfaceView setNeedsDisplay:YES];

    if ([delegate respondsToSelector:@selector(chessWindowDidUpdateState:)]) {
        [delegate chessWindowDidUpdateState:self];
    }
}

// ---- Computer Engine Scheduling ----

- (void)cancelPendingEngine {
    [uciEngine cancelSearch];
    [worker cancel];
    [worker release]; worker = nil;
    engineThinking = requestingHint = NO;
    pendingEngineTag = 0;
}

- (void)runFallback:(NSDictionary *)request {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    LCChessGame *copy = [LCChessGame new];
    LCMove best;
    if ([copy loadFEN:[request objectForKey:@"fen"] error:NULL] &&
        [copy computeFallbackBestMove:&best depth:[[request objectForKey:@"depth"] intValue]] &&
        ![[NSThread currentThread] isCancelled]) {
        NSArray *reply = [NSArray arrayWithObjects:[NSThread currentThread],[LCChessGame uciForMove:best],nil];
        [self performSelectorOnMainThread:@selector(fallbackFinished:) withObject:reply waitUntilDone:NO];
    }
    [copy release];
    [pool drain];
}

- (void)startFallback {
    int depth = requestingHint ? 3 : [LCUCIEngine fallbackDepthForDifficulty:[uciEngine difficulty]];
    NSDictionary *request = [NSDictionary dictionaryWithObjectsAndKeys:[game currentFEN],@"fen",
        [NSNumber numberWithInt:depth],@"depth",nil];
    worker = [[NSThread alloc] initWithTarget:self selector:@selector(runFallback:) object:request];
    [worker start];
}

- (void)beginSearch:(BOOL)hint {
    [self cancelPendingEngine];
    engineThinking = YES;
    requestingHint = hint;
    [self showBanner:nil];
    [self refreshUI];
    if ([uciEngine isAvailable]) pendingEngineTag = [uciEngine requestMoveForInitialFEN:[game initialFEN]
        uciMoves:[game uciMovesListString] isHint:hint];
    if (!pendingEngineTag) [self startFallback];
}

- (void)maybeTriggerComputerMove {
    if (started && !closing && !engineThinking && gameMode == LCGameModeComputer &&
        ![game isGameOver] && ![self isViewingHistory] && [game sideToMove]!=humanColor)
        [self beginSearch:NO];
}

- (void)acceptReply:(NSString *)move builtin:(BOOL)builtin {
    BOOL legal = NO;
    LCPosition pos = [game position];
    LCMove candidates[256];
    int n = [LCChessGame generateLegalMovesForPosition:&pos outMoves:candidates maxMoves:256];
    LCMove best = {0};
    for (int i=0; i<n; i++) if ([[LCChessGame uciForMove:candidates[i]] isEqual:move]) {
        best = candidates[i]; legal = YES; break;
    }
    if (!legal && !builtin) { [self startFallback]; return; }
    BOOL hint = requestingHint;
    engineThinking = requestingHint = NO;
    if (!legal) { [self refreshUI]; [self showError:@"Could not find a move"]; return; }
    if (hint) {
        [self refreshUI];
        [boardView setHintFrom:best.from to:best.to];
        [self showBanner:[NSString stringWithFormat:@"Hint · %@ → %@",[LCChessGame squareName:best.from],
            [LCChessGame squareName:best.to]]];
        fprintf(stderr,"Hint suggested: %s\n",[move UTF8String]);
    } else if ([game makeUCIMove:move]) {
        fprintf(stderr,"%s played: %s\n",builtin ? "Fallback AI" : "Engine",[move UTF8String]);
        [self refreshUI];
        [boardView animateMove];
    }
}

- (void)fallbackFinished:(NSArray *)reply {
    if (!worker || worker != [reply firstObject]) return;
    [worker release]; worker = nil;
    [self acceptReply:[reply lastObject] builtin:YES];
}

- (void)uciEngine:(LCUCIEngine *)engine didBecomeReadyWithName:(NSString *)name {
    fprintf(stderr,"UCI engine ready: %s\n",[name UTF8String]);
    [self syncPlayerNames];
    [surfaceView setNeedsDisplay:YES];
}
- (void)uciEngine:(LCUCIEngine *)engine didReceiveBestMove:(NSString *)move forTag:(NSInteger)tag isHint:(BOOL)hint {
    if (!tag || tag!=pendingEngineTag || hint!=requestingHint || closing) return;
    pendingEngineTag = 0;
    [self acceptReply:move builtin:NO];
}
- (void)uciEngineDidFail:(LCUCIEngine *)engine reason:(NSString *)reason {
    [self syncPlayerNames];
    [self showBanner:@"Using built-in computer"];
    if (pendingEngineTag) { pendingEngineTag = 0; [self startFallback]; }
}

// ---- Board input ----
// ---- LCBoardViewDelegate ----

- (BOOL)boardView:(LCBoardView *)view canSelectSquare:(int)sq {
    if ([game isGameOver] || [self isViewingHistory] || engineThinking) return NO;
    if (gameMode == LCGameModeComputer && [game sideToMove] != humanColor) return NO;
    int8_t p = [game pieceAtSquare:sq];
    if (p == 0) return NO;
    return LCPieceColorOf(p) == [game sideToMove];
}

- (NSArray *)boardView:(LCBoardView *)view legalTargetsFromSquare:(int)sq {
    NSArray *moves = [game legalMovesFromSquare:sq];
    NSMutableArray *targets = [NSMutableArray array];
    for (NSValue *val in moves) {
        LCMove m;
        [val getValue:&m];
        NSNumber *num = [NSNumber numberWithInt:m.to];
        if (![targets containsObject:num]) [targets addObject:num];
    }
    return targets;
}

- (BOOL)boardView:(LCBoardView *)view isPromotionFrom:(int)fromSq to:(int)toSq {
    return [game isPromotionMoveFrom:fromSq to:toSq];
}

- (void)promotionChanged {
    [(LCContentView *)surfaceView layoutSubviews];
}

- (void)boardView:(LCBoardView *)view didCommitMoveFrom:(int)fromSq to:(int)toSq promotion:(LCPieceType)promo {
    if ([self boardView:view canSelectSquare:fromSq] && [game makeMoveFrom:fromSq to:toSq promotion:promo]) {
        viewingPly = -1;
        LCMoveRecord *rec = [[game moveHistory] lastObject];
        fprintf(stderr, "Move committed: %s (%s)\n", [[rec san] UTF8String], [[rec uci] UTF8String]);
        fflush(stderr);
        [self showBanner:nil];
        [self refreshUI];
        [boardView animateMove];
        [self maybeTriggerComputerMove];
    }
}

// ---- Game & View Actions ----

- (void)newMode:(LCGameMode)mode {
    [self cancelPendingEngine];
    if ([game plyCount] || [game isGameOver] || imported || !previous) {
        [previous release]; previous = [[self snapshot] copy];
    }
    [failure release]; failure = nil;
    imported = NO;
    gameMode = mode;
    [game resetToStart];
    [self syncPlayerNames];
    viewingPly = -1;
    [boardView clearSelection]; [boardView cancelPromotion]; [boardView clearHint];
    if (mode == LCGameModeComputer) [boardView setFlippedBoard:humanColor==LCColorBlack];
    [self showBanner:nil];
    [self refreshUI];
    [(LCContentView *)surfaceView focusBoard];
    [boardView resetFocus];
    [self maybeTriggerComputerMove];
}
- (void)newGame:(id)sender { [self newMode:gameMode]; }
- (void)newComputerGame:(id)sender { [self newMode:LCGameModeComputer]; }
- (void)newTwoPlayerGame:(id)sender { [self newMode:LCGameModeTwoPlayer]; }

- (void)setGameMode:(LCGameMode)mode {
    if (gameMode == mode) return;
    [self cancelPendingEngine];
    gameMode = mode;
    [self syncPlayerNames];
    [self showBanner:nil];
    [self refreshUI];
    if (mode == LCGameModeComputer) {
        [self maybeTriggerComputerMove];
    }
}

- (void)setHumanColor:(LCColor)color {
    if (humanColor == color) return;
    [self cancelPendingEngine];
    humanColor = color;
    [boardView setFlippedBoard:(color == LCColorBlack)];
    [self syncPlayerNames];
    [self showBanner:nil];
    [self refreshUI];
    [self maybeTriggerComputerMove];
}

- (void)setDifficulty:(LCDifficulty)diff {
    [uciEngine setDifficulty:diff];
    [self refreshUI];
}

- (void)setBoardTheme:(LCBoardTheme)theme {
    [boardView setBoardTheme:theme];
    [self refreshUI];
}

- (void)undoMove:(id)sender {
    if (![self canUndo]) return;
    [self cancelPendingEngine];
    BOOL pair = gameMode==LCGameModeComputer && ![game hasDeclaredResult] && [game sideToMove]==humanColor;
    [game undoMove];
    if (pair) [game undoMove];
    fprintf(stderr,"Undo performed (plies=%lu)\n",(unsigned long)[game plyCount]);
    [self showBanner:nil];
    [self refreshUI];
    [self maybeTriggerComputerMove];
}
- (void)redoMove:(id)sender {
    if (![self canRedo]) return;
    [self cancelPendingEngine];
    [game redoMove];
    if (gameMode==LCGameModeComputer && [game canRedo] && [game sideToMove]!=humanColor) [game redoMove];
    [self showBanner:nil];
    [self refreshUI];
    [self maybeTriggerComputerMove];
}
- (void)requestHint:(id)sender {
    if ([self canRequestHint]) [self beginSearch:YES];
}

- (void)flipBoard:(id)sender {
    [boardView setFlippedBoard:![boardView isFlippedBoard]];
    [self refreshUI];
}

- (void)toggleLegalMoves:(id)sender {
    [boardView setShowLegalMoves:![boardView showLegalMoves]];
    if ([delegate respondsToSelector:@selector(chessWindowDidUpdateState:)]) {
        [delegate chessWindowDidUpdateState:self];
    }
}

- (void)toggleCoordinates:(id)sender {
    [boardView setShowCoordinates:![boardView showCoordinates]];
    if ([delegate respondsToSelector:@selector(chessWindowDidUpdateState:)]) {
        [delegate chessWindowDidUpdateState:self];
    }
}

- (void)resignGame:(id)sender {
    if (![self canEndGame]) return;
    [self showBanner:nil];
    [self cancelPendingEngine];
    LCColor loser = (gameMode == LCGameModeComputer) ? humanColor : [game sideToMove];
    [game resignSide:loser];
    [self refreshUI];
}

- (void)offerDraw:(id)sender {
    if (![self canEndGame]) return;
    [self showBanner:nil];
    [self cancelPendingEngine];
    [game agreeDraw];
    [self refreshUI];
}

// ---- History Inspection ----

- (void)inspectPly:(NSInteger)ply {
    [self cancelPendingEngine];
    [self showBanner:nil];
    NSInteger maxP = (NSInteger)[game plyCount];
    if (ply < 0) ply = 0;
    if (ply >= maxP) {
        viewingPly = -1;
    } else {
        viewingPly = ply;
    }
    [self refreshUI];
    [self maybeTriggerComputerMove];
}

- (void)returnToLive:(id)sender {
    if (requestingHint) [self cancelPendingEngine];
    [failure release]; failure = nil;
    viewingPly = -1;
    [self showBanner:nil];
    [self refreshUI];
    [(LCContentView *)surfaceView focusBoard];
    [self maybeTriggerComputerMove];
}

- (void)stepHistoryFirst:(id)sender { [self inspectPly:0]; }
- (void)stepHistoryPrev:(id)sender  { [self inspectPly:[self activeHighlightPly] - 1]; }
- (void)stepHistoryNext:(id)sender  { [self inspectPly:[self activeHighlightPly] + 1]; }
- (void)stepHistoryLast:(id)sender  { [self returnToLive:sender]; }

// ---- Save / Load / FEN Clipboard ----

- (NSString *)defaultGamesDirectory {
    NSString *docs = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents"];
    BOOL isDir = NO;
    if ([[NSFileManager defaultManager] fileExistsAtPath:docs isDirectory:&isDir] && isDir) {
        return docs;
    }
    return NSHomeDirectory();
}

- (BOOL)saveGameToFile:(NSString *)path error:(NSString **)outError {
    if (!path || [path length] == 0) return NO;
    BOOL isFEN = [[[path pathExtension] lowercaseString] isEqualToString:@"fen"];
    NSString *content = isFEN ? [[LCChessGame fenForPosition:[self displayedPosition]] stringByAppendingString:@"\n"] : [game exportPGN];
    NSError *err = nil;
    BOOL ok = [content writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:&err];
    if (!ok) {
        if (outError) *outError = [err localizedDescription] ?: @"Could not write file.";
        return NO;
    }
    if (!isFEN) { [savedPGN release]; savedPGN = [content copy]; }
    fprintf(stderr, "Saved game to %s\n", [path UTF8String]);
    fflush(stderr);
    [failure release]; failure = nil;
    [self showBanner:[NSString stringWithFormat:@"Saved %@", [path lastPathComponent]]];
    return YES;
}

- (BOOL)loadGameFromFile:(NSString *)path error:(NSString **)outError {
    if (!path || [path length] == 0) return NO;
    NSError *err = nil;
    NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:&err];
    if (!text) {
        if (outError) *outError = [err localizedDescription] ?: @"Could not read file.";
        return NO;
    }
    if (![self importText:text error:outError]) return NO;
    fprintf(stderr,"Loaded game from %s (plies=%lu)\n",[path UTF8String],(unsigned long)[game plyCount]);
    return YES;
}

- (BOOL)importText:(NSString *)text error:(NSString **)outError {
    BOOL preserve = [game plyCount] || [game isGameOver] || imported || !previous;
    NSDictionary *current = [self snapshot];
    if (![game loadPGNOrFEN:text error:outError]) return NO;
    if (preserve) {
        [previous release]; previous = [current copy];
    }
    [self cancelPendingEngine];
    imported = YES;
    viewingPly = -1;
    [boardView clearHint]; [boardView clearSelection]; [boardView cancelPromotion];
    [failure release]; failure = nil;
    [self showBanner:nil];
    [self refreshUI];
    [(LCContentView *)surfaceView focusBoard];
    [self maybeTriggerComputerMove];
    return YES;
}

- (void)saveGamePanel:(id)sender {
    NSSavePanel *panel = [NSSavePanel savePanel];
    [panel setTitle:@"Save Chess Game"];
    [panel setAllowedFileTypes:[NSArray arrayWithObjects:@"pgn", @"fen", nil]];
    [panel setDirectory:[self defaultGamesDirectory]];
    if ([panel runModalForDirectory:[self defaultGamesDirectory] file:@"LumenChess.pgn"] == NSOKButton) {
        NSString *path = [panel filename];
        NSString *err = nil;
        if (![self saveGameToFile:path error:&err]) {
            [self showError:err ?: @"Save failed"];
        }
    }
}

- (void)openGamePanel:(id)sender {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setTitle:@"Open Chess Game (PGN or FEN)"];
    [panel setCanChooseFiles:YES];
    [panel setCanChooseDirectories:NO];
    [panel setAllowsMultipleSelection:NO];
    NSArray *types = [NSArray arrayWithObjects:@"pgn", @"fen", @"txt", nil];
    if ([panel runModalForDirectory:[self defaultGamesDirectory] file:nil types:types] == NSOKButton) {
        NSArray *files = [panel filenames];
        if ([files count] > 0) {
            NSString *err = nil;
            if (![self loadGameFromFile:[files objectAtIndex:0] error:&err]) {
                [self showError:err ?: @"Load failed"];
            }
        }
    }
}

- (void)copyFEN:(id)sender {
    NSString *fen = [LCChessGame fenForPosition:[self displayedPosition]];
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    [pb declareTypes:[NSArray arrayWithObject:NSStringPboardType] owner:nil];
    [pb setString:fen forType:NSStringPboardType];
    fprintf(stderr, "Copied FEN: %s\n", [fen UTF8String]);
    fflush(stderr);
    [self showBanner:@"FEN copied to clipboard"];
}

- (void)pasteFEN:(id)sender {
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    NSString *text = [pb stringForType:NSStringPboardType];
    if (!text || [text length] == 0) {
        [self showError:@"Clipboard has no FEN or PGN text"];
        return;
    }
    NSString *err = nil;
    if (![self importText:text error:&err]) [self showError:err ?: @"Invalid FEN or PGN"];
}

// ---- NSWindowDelegate ----

- (void)windowWillClose:(NSNotification *)note {
    [self shutdown];
}

@end
