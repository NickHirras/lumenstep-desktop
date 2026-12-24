// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenOptionSheet.h"
#import "LumenForm.inc"
#import "LumenSetup.inc"

@interface LMOptionSheet ()
- (void)lmChoiceChanged:(LMOptionPicker *)sender;
- (void)lmSyncVerb;
- (void)lmFocus:(NSView *)view;
@end

@implementation LMOptionSheet
+ (instancetype)presentOptionsIn:(NSWindow *)owner header:(CGFloat)inset title:(NSString *)title
    explanation:(NSString *)message name:(NSString *)listName confirm:(NSString *)verb
    target:(id)receiver action:(SEL)selector {
    NSParameterAssert([verb length]);
    LMOptionSheet *sheet = [super presentIn:owner header:inset title:title explanation:message ?: @""
        confirm:verb target:receiver action:selector];
    if (!sheet) return nil;
    // Choosing loses nothing: the verb is the accent primary, and Return
    // belongs to the list until something else has been chosen.
    sheet->constructive = YES;
    [sheet->cancelButton setKeyEquivalent:@""];
    [owner setDefaultButtonCell:nil];
    NSView *page = [sheet->body documentView];
    sheet->picker = [[[LMOptionPicker alloc] initWithFrame:NSZeroRect name:listName searchable:YES compact:YES] autorelease];
    [sheet->picker setTarget:sheet changed:@selector(lmChoiceChanged:)];
    [page addSubview:sheet->picker];
    sheet->caption = LMFormLabel(page, @"");
    [sheet setTextScale:sheet->textScale touch:sheet->touch rightToLeft:sheet->rtl];
    [sheet lmSyncVerb];
    [sheet lmFocus:[sheet->picker searchField]];
    return sheet;
}
- (void)dealloc {
    [picker setTarget:nil changed:NULL];
    [current release];
    [super dealloc];
}
- (LMOptionPicker *)picker { return picker; }
- (NSString *)selectedKey { return [picker selectedKey]; }
- (LMOption *)selectedOption { return [picker selectedOption]; }
- (NSString *)caption { return [caption stringValue]; }
- (void)setChoiceAction:(SEL)selector { choiceAction = selector; }
- (BOOL)canConfirm {
    NSString *key = [picker selectedKey];
    return key != nil && !changesNothing && ![key isEqual:current];
}
- (void)setChangesNothing:(BOOL)flag {
    changesNothing = flag;
    [self lmSyncVerb];
}
- (void)lmSyncVerb {
    BOOL ready = [self canConfirm];
    if ([confirmButton isEnabled] != ready) [confirmButton setEnabled:ready];
    // A verb that cannot answer is skipped by Tab as well.
    if (!ready && [[self window] firstResponder] == confirmButton) [[self window] makeFirstResponder:cancelButton];
}
- (void)setCurrent:(LMOption *)option {
    [current autorelease];
    current = option ? [option->key copy] : nil;
    if (option) [picker choose:option];
    [self lmSyncVerb];
}
- (void)setCaption:(NSString *)text {
    if ([[caption stringValue] isEqual:text ?: @""]) return;
    [caption setStringValue:text ?: @""];
    [caption setToolTip:text];
}
- (void)lmChoiceChanged:(LMOptionPicker *)sender {
    changesNothing = NO;
    if (choiceAction && target) [target performSelector:choiceAction withObject:self];
    [self lmSyncVerb];
    LMAnnounce(caption, [caption stringValue]);
}

- (void)refreshColors:(NSNotification *)note {
    [super refreshColors:note];
    [caption setTextColor:LMRawColor(LMIsDark() ? LMPaletteDarkSecondary : LMPaletteLightSecondary)];
}
- (void)setTextScale:(CGFloat)scale touch:(BOOL)coarse rightToLeft:(BOOL)rightToLeft {
    [caption setFont:LMFont(LMTypeLabelSize * (scale > 0 ? scale : 1), NO)];
    [caption setAlignment:rightToLeft ? NSRightTextAlignment : NSLeftTextAlignment];
    [super setTextScale:scale touch:coarse rightToLeft:rightToLeft];
}

// The title and explanation, the list at the height the window allows, and
// two lines kept for the caption whether or not it has anything to say.
- (CGFloat)measureBody:(CGFloat)width {
    CGFloat y = [super measureBody:width];
    if (!picker) return y;
    y += LMSpace4;
    [picker setFrame:NSMakeRect(0, y, width, listHeight)];
    y += listHeight + LMSpace2;
    CGFloat lines = 2 * ceil(LMTypeLabelHeight * textScale);
    [caption setFrame:NSMakeRect(0, y, width, lines)];
    return y + lines;
}
- (void)resizeSubviewsWithOldSize:(NSSize)old {
    if (picker && body && !dismissed) {
        NSRect bounds = [self bounds];
        CGFloat inset = LMPageInset(NSWidth(bounds));
        CGFloat inner = MAX(1, MIN(LMSizeSheet, NSWidth(bounds) - 2 * LMSpace4) - 2 * inset);
        CGFloat search = LMSpace8 + LMSpace3;
        listHeight = search;
        CGFloat rest = [self measureBody:inner] + LMSpace6 + [self arrangeActionsAt:NSZeroPoint width:inner]
            + 2 * inset + LMSpace4;
        CGFloat rows = floor((NSHeight(bounds) - rest) / LMSizeOptionRowCompact);
        listHeight = search + LMSizeOptionRowCompact * MAX(LMOptionSheetRowsMin, MIN(LMOptionSheetRows, rows));
    }
    [super resizeSubviewsWithOldSize:old];
}

- (void)lmFocus:(NSView *)view {
    [[self window] makeFirstResponder:view];
    if (view != [picker searchField]) return;
    LMSyncTextFieldEditor([picker searchField]);
    // The field's editor arrives over the picker's prompt. Draw the prompt again.
    [picker setNeedsDisplay:YES];
}
- (NSArray *)lmFocusOrder {
    return [NSArray arrayWithObjects:[picker searchField], [picker list], cancelButton,
        [confirmButton isEnabled] ? confirmButton : nil, nil];
}
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    if (dismissed || [event type] != NSKeyDown) return NO;
    if ([event modifierFlags] & (NSCommandKeyMask | NSControlKeyMask | NSAlternateKeyMask)) return NO;
    NSString *key = [event charactersIgnoringModifiers];
    NSWindow *owner = [self window];
    id focus = [owner firstResponder];
    if ([focus isKindOfClass:[NSTextView class]] && [(NSTextView *)focus hasMarkedText]) return NO;
    NSTextField *search = [picker searchField];
    NSText *editor = [search currentEditor];
    if ([focus isKindOfClass:[NSText class]] && [(NSText *)focus isFieldEditor]) focus = [(NSText *)focus delegate];
    if ([key isEqual:@"\033"]) {
        if ([event isARepeat]) return YES;
        if ([(editor ? [editor string] : [search stringValue]) length]) {
            // Back to the suggestions, with the choice kept and the keyboard
            // still in the field.
            if (editor) {
                [editor setString:@""];
                [search validateEditing];
            } else [search setStringValue:@""];
            [picker reload];
            if (!editor) [self lmFocus:search];
        } else [self cancel:self];
        return YES;
    }
    if ([key isEqual:@"\r"] || [key isEqual:@"\n"] || [key isEqual:@"\003"]) {
        if ([event isARepeat]) return YES;
        if (focus == cancelButton) [self cancel:self];
        else if (focus == search && [picker lumenSetupConsumeReturn]) [self lmSyncVerb];
        else if ([self canConfirm]) [self confirm:self];
        else LMAnnounce(caption, [caption stringValue]);
        return YES;
    }
    unichar c = [key length] ? [key characterAtIndex:0] : 0;
    if (focus == search && (c == NSUpArrowFunctionKey || c == NSDownArrowFunctionKey)) {
        // A field's editor keeps the arrows to itself. They belong to the list.
        [picker moveCandidateDown:c == NSDownArrowFunctionKey];
        return YES;
    }
    if ([key isEqual:@"\t"] || [key isEqual:@"\031"]) {
        NSArray *order = [self lmFocusOrder];
        BOOL reverse = ([event modifierFlags] & NSShiftKeyMask) || [key isEqual:@"\031"];
        NSUInteger i = [order indexOfObjectIdenticalTo:focus];
        NSView *next = [order objectAtIndex:i == NSNotFound ? 0 : (i + (reverse ? [order count] - 1 : 1)) % [order count]];
        [self lmFocus:next];
        if ([next isDescendantOf:[body documentView]])
            [[body documentView] scrollRectToVisible:[next convertRect:[next bounds] toView:[body documentView]]];
        return YES;
    }
    return NO;
}
// Arrows belong to the list, not to scrolling the sheet.
- (void)keyDown:(NSEvent *)event { [self performKeyEquivalent:event]; }
- (void)confirm:(id)sender {
    if ([self canConfirm]) [super confirm:sender];
}
- (void)finish:(BOOL)accepted closing:(BOOL)closing {
    if (!dismissed) {
        if ([[[self window] firstResponder] isKindOfClass:[NSText class]]) [[self window] makeFirstResponder:nil];
        // The source belongs to the owner, which may let it go once it has its
        // answer. The list keeps what it shows while the sheet leaves.
        [picker setSource:nil options:NULL hint:nil];
    }
    [super finish:accepted closing:closing];
}
@end
