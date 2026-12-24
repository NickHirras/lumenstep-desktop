// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenForm.h"
#import "LumenSetup.h"

// One choice from a set too large for a menu, asked in a sheet: a search field
// over an option list, with a line under it that says what the choice means.
// See "Owner-bound choice sheets" in docs/hig/controls.md. Import
// LumenOptionSheet.inc once per app.
//
// Focus starts in the search field. Typing filters, the arrows move the
// highlight and Return chooses the highlighted match before it can confirm.
// The verb answers only while the choice differs from the one the sheet opened
// with, so Return never confirms what nobody chose. Escape clears a search
// first, then cancels. Give the sheet the window's key-down events first, as
// for any LMReview.

// How many compact rows the list shows when the window has the room, and the
// fewest it keeps in a short one.
enum { LMOptionSheetRows = 6, LMOptionSheetRowsMin = 3 };

@interface LMOptionSheet : LMReview {
    LMOptionPicker *picker;
    NSTextField *caption;
    NSString *current;
    SEL choiceAction;
    CGFloat listHeight;
    BOOL changesNothing;
}
// Fill the list through -picker (setSource:options:hint: or setOptions:selected:)
// and then call setCurrent:. The target receives the action once, with
// -confirmed and -selectedKey telling the answer.
+ (instancetype)presentOptionsIn:(NSWindow *)owner header:(CGFloat)inset title:(NSString *)title
    explanation:(NSString *)message name:(NSString *)listName confirm:(NSString *)verb
    target:(id)receiver action:(SEL)selector;
- (LMOptionPicker *)picker;
// The choice in effect now, shown chosen. nil when there is none.
- (void)setCurrent:(LMOption *)option;
// Sent to the target after every change of choice, to refresh the caption.
- (void)setChoiceAction:(SEL)selector;
// For the choice action to say that this choice is the current one under
// another name, such as a town in the time zone already in use. The verb
// stays off and the caption says why. Forgotten at the next change of choice.
- (void)setChangesNothing:(BOOL)flag;
// The line under the list. Its room is always kept, so it never moves the actions.
- (void)setCaption:(NSString *)text;
- (NSString *)caption;
- (NSString *)selectedKey;
- (LMOption *)selectedOption;
// NO while the choice is the one the sheet opened with, changes nothing, or is none.
- (BOOL)canConfirm;
@end
