// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenKit.h"
#import "LumenLayout.h"
#import "LumenMotion.h"
#import "LumenScroll.h"

// Import LumenForm.inc in exactly one implementation file per executable.
@class LMForm;
@protocol LMFormDelegate <NSObject>
- (void)submitForm:(LMForm *)form;
@optional
- (BOOL)form:(LMForm *)form acceptsValue:(NSString *)value forKey:(NSString *)key;
// What to say about a value that was not accepted, where that depends on the
// value. Nil or no answer shows the field's own remedy.
- (NSString *)form:(LMForm *)form remedyForKey:(NSString *)key value:(NSString *)value;
// Follows each edit, for help that depends on the value. Never validate here.
- (void)form:(LMForm *)form didChangeValueForKey:(NSString *)key;
@end

// A single-column form. Validation is synchronous and must be side-effect free.
// The delegate owns the form. Give each field a unique, stable key.
@interface LMForm : LMScrollView <NSTextFieldDelegate> {
    id<LMFormDelegate> formDelegate;
    NSMutableArray *inputs;
    NSTextField *heading, *result;
    NSButton *submitButton;
    NSMutableArray *buttons;
    NSControl *accessory;
    NSTextField *accessoryHelp;
    NSString *resultExample;
    CGFloat textScale;
    BOOL touch, layingOut, submitting, hosted;
}
- (id)initWithFrame:(NSRect)frame title:(NSString *)title action:(NSString *)verb
      resultExample:(NSString *)example delegate:(id<LMFormDelegate>)delegate;
- (NSTextField *)addField:(NSString *)key label:(NSString *)label required:(BOOL)required
                    value:(NSString *)value help:(NSString *)help remedy:(NSString *)remedy;
- (NSTextField *)addField:(NSString *)key label:(NSString *)label icon:(NSInteger)symbol required:(BOOL)required
                    value:(NSString *)value help:(NSString *)help remedy:(NSString *)remedy;
- (NSTextField *)addSecureField:(NSString *)key label:(NSString *)label
                          help:(NSString *)help remedy:(NSString *)remedy;
- (void)addControl:(NSString *)key label:(NSString *)label control:(NSControl *)control help:(NSString *)help;
// Place two coupled short fields side-by-side (collapsing cleanly below 420 units).
- (void)pairField:(NSString *)firstKey withField:(NSString *)secondKey;
// Join consecutive fields into a connected vertical stack (12 outer, 4 inner corners).
- (void)setConnectedFields:(NSArray *)keys;
- (NSTextField *)fieldForKey:(NSString *)key;
- (NSControl *)controlForKey:(NSString *)key;
- (NSString *)stringForKey:(NSString *)key;
- (void)setTextScale:(CGFloat)scale touch:(BOOL)coarse;
- (void)setLeadingControl:(NSControl *)control help:(NSString *)help;
- (NSButton *)addAction:(NSString *)title target:(id)target selector:(SEL)action;
- (NSButton *)primaryButton;
- (void)submit:(id)sender;
- (void)showResult:(NSString *)message;
// A host such as LMSetupFlow supplies the title, the margins and the action
// that calls submit:. Actions added with addAction: stay under the fields.
- (void)setHosted:(BOOL)flag;
- (void)setHelp:(NSString *)help forKey:(NSString *)key;
// The height the fields and actions take at the form's present width.
- (CGFloat)contentHeight;
// The same at another width, for a host that decides how much room to give.
- (CGFloat)contentHeightForWidth:(CGFloat)width;
@end

// One decision per owner. Return cancels unless a safe default is explicitly offered. The target receives one
// synchronous reply after focus restoration, even if the owner closes.
// The verb confirms a permanent loss: red fill at the trailing edge, with Cancel
// beside it holding focus, Return and Escape. Call setConstructive: when
// nothing is lost.
// In windowShouldClose: cancel an active review and return NO. Use activeIn:
// to disable conflicting app commands. Revalidate the target on confirmation.
@interface LMReview : NSView {
    NSView *panel, *previous, *highlightView;
    LMScrollView *body;
    NSTextField *heading, *explanation;
    NSButton *cancelButton, *confirmButton, *saveButton, *alternativeButton, *optionButton;
    NSView *plate, *codeView;
    NSTextView *reader;
    NSString *optionalDetails;
    NSButtonCell *previousDefault;
    NSString *previousKey;
    NSRange selection;
    id target;
    SEL action;
    CGFloat textScale;
    BOOL touch, rtl, confirmed, dismissed, choseSave, choseAlternative, safeDefault, constructive, ownerWent;
    NSImage *departure;
    LMSpring travel, scrim;
    CGFloat departFrom;
    NSTimer *timer;
    CGFloat headerInset;
    BOOL detached, fitting, forwardDefault, withdrawn;
}
// Pass nil for the confirmation verb to show a read-only preview. Done,
// Return and Escape dismiss it with confirmed and choseSave both false.
+ (instancetype)presentIn:(NSWindow *)owner header:(CGFloat)inset title:(NSString *)title
    explanation:(NSString *)message confirm:(NSString *)verb target:(id)receiver action:(SEL)selector;
// The same question as all of a window's content under its header, with no
// card and no scrim. It keeps a window that cannot be resized exactly as tall
// as it needs, up to the height of the screen, and closes it with an answer
// that asks nothing more. Use LMQuestionWindow, which owns such a window.
+ (instancetype)presentAsContentOf:(NSWindow *)owner header:(CGFloat)inset title:(NSString *)title
    explanation:(NSString *)message confirm:(NSString *)verb target:(id)receiver action:(SEL)selector;
// Close gate when flushing a local recovery checkpoint fails. Never present a
// close prompt when workspace or draft state persisted durably.
+ (instancetype)presentCheckpointFailureIn:(NSWindow *)owner header:(CGFloat)inset
    explanation:(NSString *)message target:(id)receiver action:(SEL)selector;
+ (instancetype)activeIn:(NSWindow *)owner;
+ (BOOL)cancelActiveIn:(NSWindow *)owner;
- (void)setTextScale:(CGFloat)scale touch:(BOOL)coarse rightToLeft:(BOOL)rightToLeft;
// Optional safe alternative for a destructive decision, such as Save. It takes
// the accent fill at the trailing edge and the verb becomes red ink at the
// leading edge. Return still cancels.
- (void)offerSave:(NSString *)title;
// The same, where the alternative such as Keep Both is also what Return
// chooses. Escape still cancels.
- (void)offerSafeDefault:(NSString *)title;
// The verb loses nothing, such as Open or Skip. Paint it as the accent primary,
// or in ink beside a safe alternative. Cancel stays the default.
- (void)setConstructive:(BOOL)flag;
// The verb is also where the keyboard starts and what Return chooses. Only for
// a constructive verb that moves the person forward and changes nothing, on
// the computer or off it, such as Find an App, which shows a page. Escape and
// Close still cancel. Ignored for any other verb and beside a safe alternative.
- (void)setConfirmsOnReturn:(BOOL)flag;
// One more way to answer that loses nothing, such as Review Each or Back. A
// plain button at the leading edge. Check choseAlternative first.
- (void)offerAlternative:(NSString *)title;
// Optional supporting text, also available in read-only previews. Uses
// the alternative button slot. Keep every consequence in the explanation.
// Show Details and Hide Details never answer or dismiss the question.
- (void)offerDetails:(NSString *)text;
- (BOOL)choseAlternative;
// An unchecked checkbox under the explanation that widens the answer, such as
// applying it to the later items of a batch. Read it from the action.
- (void)offerOption:(NSString *)title;
- (BOOL)optionChecked;
// Something to read in full before answering, such as exactly what would be
// sent: plain text on a plate of its own under the explanation. It is shown
// whole, scrolls with the rest of the sheet, and can be selected and copied,
// never edited. Tab reaches it, and Select All and Copy work there. Act on
// document in the action, so what is done is what was shown.
- (void)setDocument:(NSString *)text;
- (NSString *)document;
// A code to compare with, or type on, another device: large, on a plate under
// the explanation, always read from left to right, and part of what a screen
// reader hears first. nil takes it away.
- (void)setCode:(NSString *)code;
- (NSString *)code;
// The safe answer in the decision's own words, such as Don't Send, where
// Cancel would not say what it does. It keeps focus, Return and Escape.
- (void)setDismissTitle:(NSString *)title;
// Spotlight a target subview (such as one split pane) while dimming siblings.
- (void)setHighlightView:(NSView *)view;
- (NSView *)highlightView;
- (NSString *)accessibilityLabel;
- (NSString *)accessibilityHelp;
- (BOOL)choseSave;
- (BOOL)confirmed;
- (BOOL)closedWithWindow; // its owner closed under it, so there is nowhere to come back to
- (void)cancel:(id)sender;
// What the question was about is over, such as a device that stopped waiting.
// The sheet goes without an answer: its action is not sent.
- (void)withdraw;
@end

@class LMFormSheet;
@protocol LMFormSheetValidator <NSObject>
@optional
- (BOOL)formSheet:(LMFormSheet *)sheet acceptsValue:(NSString *)value forKey:(NSString *)key;
- (NSString *)formSheet:(LMFormSheet *)sheet remedyForKey:(NSString *)key value:(NSString *)value;
// Asked once every answer is valid. Return NO to do the work with the sheet
// still open: call setWorking: and, when it is over, answerProblem:forKey: or
// finishWork. The sheet's action is sent only then.
- (BOOL)formSheetMayClose:(LMFormSheet *)sheet;
// Cancel, Escape or the owner's Close while the sheet works. Stop the work and
// call setWorking:nil and cancel: once it has stopped.
- (void)formSheetStopWork:(LMFormSheet *)sheet;
@end

// Owner-bound form sheet flush with the window header, sharing LMReview's scrim,
// spring motion, activeIn:/cancelActiveIn: lifecycle and focus restoration.
@interface LMFormSheet : LMReview <NSTextFieldDelegate> {
    id<LMFormSheetValidator> validator;
    NSMutableArray *entries;
    BOOL submittingSheet, explicitConfirmation, working;
    NSButton *disclosure, *revealButton;
    NSTextField *outcome;
    NSView *activity;
}
+ (instancetype)presentFormIn:(NSWindow *)owner header:(CGFloat)inset title:(NSString *)title
    explanation:(NSString *)message confirm:(NSString *)verb target:(id)receiver action:(SEL)selector;
- (void)setValidator:(id<LMFormSheetValidator>)delegate;
- (id<LMFormSheetValidator>)validator;
- (NSTextField *)addField:(NSString *)key label:(NSString *)label required:(BOOL)required
                    value:(NSString *)value help:(NSString *)help remedy:(NSString *)remedy;
- (NSTextField *)addSecureField:(NSString *)key label:(NSString *)label
                          help:(NSString *)help remedy:(NSString *)remedy;
// A short code that another device shows, to type here. It stays visible, the
// On-Screen Keyboard starts on its digits, and nothing suggests, learns or
// takes it down by voice. With a number of digits the field takes only digits,
// from any keyboard, and no more than those. With 0 it takes letters too.
- (NSTextField *)addCodeField:(NSString *)key label:(NSString *)label digits:(NSUInteger)most
                         help:(NSString *)help remedy:(NSString *)remedy;
// One checkbox under the secure fields that shows what was typed in all of
// them. It starts off, and nothing shown can be copied, undone or read out.
- (NSButton *)offerReveal:(NSString *)title;
// Empties the secure and code fields, or one of them, and writes over what they held.
// The sheet does it itself when it goes, after its action.
- (void)clearSecret:(NSString *)key;
- (void)clearSecrets;
- (void)addControl:(NSString *)key label:(NSString *)label control:(NSControl *)control help:(NSString *)help;
// What a control's help says once its value changed, such as what a chosen
// kind is good for. The sheet grows or shrinks to fit, and the change is spoken.
- (void)setHelp:(NSString *)help forKey:(NSString *)key;
// A single optional group at the end of this sheet. Add its fields as usual.
// Collapsing preserves answers. Invalid answers reopen the group on submit.
- (NSButton *)addDetailsDisclosure:(NSString *)title;
- (NSTextField *)fieldForKey:(NSString *)key;
- (NSControl *)controlForKey:(NSString *)key;
- (NSString *)stringForKey:(NSString *)key;
- (void)setString:(NSString *)value forKey:(NSString *)key;
- (void)focusFieldForKey:(NSString *)key selectingRange:(NSRange)range;
- (BOOL)revalidateKey:(NSString *)key;
// Reversible consent. Cancel owns initial focus and Return until Tab reaches the verb.
- (void)requireExplicitConfirmation;
- (void)submitSheet:(id)sender;
// Work that decides whether the sheet may close. While it runs the answers are
// hidden and still, the words say what is going on, and Cancel stops it. nil
// gives the sheet back.
- (void)setWorking:(NSString *)words;
- (BOOL)isWorking;
// Work past the point where it can be stopped: Cancel no longer answers.
- (void)setCancelable:(BOOL)flag;
// Why the work did not succeed, and what to do: under the field with this key,
// which takes the keyboard, or for a nil key under all of them.
- (void)answerProblem:(NSString *)words forKey:(NSString *)key;
// The work succeeded: the sheet goes, confirmed, and its action is sent.
- (void)finishWork;
@end
