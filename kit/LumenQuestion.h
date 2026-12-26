// SPDX-License-Identifier: LGPL-2.1-or-later
// A question that belongs to no window, such as a file opened from the dock
// or by another program: the HIG's detached modal. The question is the whole
// window. It is exactly as large as the question, cannot be resized, minimized
// or maximized, and leaves with the answer.
//
//     LMQuestionWindow *window = [[LMQuestionWindow windowWithTitle:@"Open"] retain];
//     LMReview *question = [window ask:@"No app opens “Budget.docx” yet" explanation:why
//         confirm:@"Find an App" target:self action:@selector(answered:)];
//     [question setConstructive:YES];
//     [window present];
//
// Shape the answers as for any LMReview before presenting. To follow with
// another question, ask again from the action and it takes the place of the
// first. Otherwise the window closes: observe NSWindowWillCloseNotification.
// In a LumenStep session give the program a border-only rule in
// desktop/config/rc.xml, as for any window that draws its own header.
//
// Import LumenQuestion.inc once per executable, after LumenForm.inc and
// LumenUtility.inc.
#pragma once
#import "LumenUtility.h"
#import "LumenForm.h"

@interface LMQuestionWindow : LMUtilityWindow {
    BOOL presented;
}
+ (instancetype)windowWithTitle:(NSString *)name;
// Pass nil for the verb to say something with Done alone.
- (LMReview *)ask:(NSString *)title explanation:(NSString *)message confirm:(NSString *)verb
    target:(id)receiver action:(SEL)selector;
// Center once and come forward, with the keyboard on the default answer.
- (void)present;
@end
