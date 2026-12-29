// SPDX-License-Identifier: GPL-2.0-or-later
// A reading can span lines. Return starts another line, Ctrl+Return
// previews the result. A plain field editor would flatten lists and rows.
@interface LMReview (LNInkLayout)
- (CGFloat)measureBody:(CGFloat)width;
- (void)refreshColors:(NSNotification *)note;
@end

@interface LNInkEditor : NSTextView
@end
@implementation LNInkEditor
- (NSString *)accessibilityLabel { return @"Review handwriting"; }
@end

@interface LNInkReview : LMReview {
    LMScrollView *scroll;
    LNInkEditor *input;
    BOOL multiline;
}
- (void)startWithText:(NSString *)text multiline:(BOOL)multi;
- (NSString *)words;
@end

@implementation LNInkReview
- (NSString *)words { return [[[input string] copy] autorelease]; }
- (void)refreshColors:(NSNotification *)note {
    [super refreshColors:note];
    [input setBackgroundColor:LMColorFieldBg()];
    [input setTextColor:LMColorInk()];
    [input setInsertionPointColor:LMColorInk()];
}
- (CGFloat)measureBody:(CGFloat)width {
    CGFloat y=[super measureBody:width];
    if (!scroll) return y;
    CGFloat height=MAX(2*LMSizeTouchTarget,ceil(5*LMTypeBodyHeight*textScale)+2*LMSpace2);
    [scroll setFrame:NSMakeRect(0,y+LMSpace3,width,height)];
    NSSize size=[scroll contentSize];
    [input setMinSize:size]; [input setMaxSize:NSMakeSize(size.width,CGFLOAT_MAX)];
    [input setFrameSize:size];
    [input setFont:LMFont(LMTypeBodySize*textScale,NO)];
    [input sizeToFit];
    return y+LMSpace3+height;
}
- (void)textDidChange:(NSNotification *)notification {
    [confirmButton setEnabled:[[input string] length]<=LNInkTextLimit];
}
- (void)startWithText:(NSString *)text multiline:(BOOL)multi {
    multiline=multi;
    scroll=[[[LMScrollView alloc] initWithFrame:NSMakeRect(0,0,LMSizeWidgetMedium,LMSizeTouchTarget)] autorelease];
    [scroll setHasVerticalScroller:YES];
    input=[[[LNInkEditor alloc] initWithFrame:[[scroll contentView] bounds]] autorelease];
    [input setRichText:NO]; [input setImportsGraphics:NO];
    [input setTextContainerInset:NSMakeSize(LMSpace2,LMSpace2)];
    [input setVerticallyResizable:YES]; [input setHorizontallyResizable:NO];
    [[input textContainer] setWidthTracksTextView:YES];
    [input setString:text ?: @""];
    [scroll setDocumentView:input];
    [[body documentView] addSubview:scroll];
    [self setConstructive:YES];
    [[self window] setDefaultButtonCell:nil];
    [cancelButton setKeyEquivalent:@""];
    [self refreshColors:nil];
    [self resizeSubviewsWithOldSize:NSZeroSize];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(textDidChange:)
        name:NSTextDidChangeNotification object:input];
    [[self window] makeFirstResponder:input];
    [input selectAll:nil];
}
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    NSString *key=[event charactersIgnoringModifiers];
    BOOL ctrl=([event modifierFlags] & (NSControlKeyMask|NSCommandKeyMask))!=0;
    if ([key isEqual:@"\t"] || [key isEqual:@"\031"]) {
        NSArray *stops=[NSArray arrayWithObjects:input,cancelButton,confirmButton,nil];
        NSUInteger i=[stops indexOfObjectIdenticalTo:[[self window] firstResponder]];
        BOOL reverse=([event modifierFlags]&NSShiftKeyMask) || [key isEqual:@"\031"];
        [[self window] makeFirstResponder:[stops objectAtIndex:(i+(reverse?2:1))%3]];
        return YES;
    }
    BOOL editing=[[self window] firstResponder]==input;
    if ([key isEqual:@"\r"] || [key isEqual:@"\n"] || [key isEqual:@"\003"]) {
        if (editing && !ctrl && multiline) [input insertNewline:nil];
        else if (![event isARepeat]) {
            if (editing || ctrl || [[self window] firstResponder]==confirmButton) [confirmButton performClick:self];
            else [self cancel:nil];
        }
        return YES;
    }
    if (editing && ctrl) {
        if ([key isEqual:@"a"]) [input selectAll:nil];
        else if ([key isEqual:@"c"]) [input copy:nil];
        else if ([key isEqual:@"v"]) [input paste:nil];
        else if ([key isEqual:@"x"]) [input cut:nil];
        else return [super performKeyEquivalent:event];
        return YES;
    }
    return [super performKeyEquivalent:event];
}
@end
