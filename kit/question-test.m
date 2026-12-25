// SPDX-License-Identifier: LGPL-2.1-or-later
// A question in a window of its own: the window is the question, exactly as
// large, with nothing of it showing around the answers.
#import <AppKit/AppKit.h>
#import <LumenStep/LumenUtility.inc>
#import <LumenStep/LumenForm.inc>
#import <LumenStep/LumenQuestion.inc>
#include <assert.h>

@interface QuestionHarness : NSObject {
@public
    LMQuestionWindow *window;
    NSInteger answers, closes;
    BOOL confirmed, alternative, askAgain;
}
@end
@implementation QuestionHarness
- (void)answered:(LMReview *)review {
    answers++;
    confirmed = [review confirmed];
    alternative = [review choseAlternative];
    if (!askAgain) return;
    askAgain = NO;
    [window ask:@"The Store couldn’t be opened" explanation:@"Try again from the dock." confirm:nil
        target:self action:@selector(answered:)];
}
- (void)closed:(NSNotification *)note { closes++; }
@end

static NSEvent *press(NSWindow *window, NSString *key, NSUInteger flags) {
    return [NSEvent keyEventWithType:NSKeyDown location:NSZeroPoint modifierFlags:flags timestamp:0
        windowNumber:[window windowNumber] context:nil characters:key charactersIgnoringModifiers:key
        isARepeat:NO keyCode:0];
}

static NSButton *button(NSView *view, NSString *title) {
    if ([view isKindOfClass:[NSButton class]] && [[(NSButton *)view title] isEqual:title]) return (NSButton *)view;
    for (NSView *child in [view subviews]) {
        NSButton *found = button(child, title);
        if (found) return found;
    }
    return nil;
}

// The lowest edge any answer reaches, in the window's content, from its top.
static CGFloat lowestAnswer(NSWindow *window) {
    CGFloat lowest = 0;
    NSView *root = [window contentView];
    for (NSString *title in [NSArray arrayWithObjects:@"Cancel", @"Done", @"Find an App", @"Open in Editor", nil]) {
        NSButton *found = button(root, title);
        if (found) lowest = MAX(lowest, NSMaxY([root convertRect:[found bounds] fromView:found]));
    }
    return lowest;
}

static LMQuestionWindow *ask(QuestionHarness *harness, NSString *explanation, BOOL third) {
    LMQuestionWindow *window = [LMQuestionWindow windowWithTitle:@"Open"];
    harness->window = window;
    [[NSNotificationCenter defaultCenter] addObserver:harness selector:@selector(closed:)
        name:NSWindowWillCloseNotification object:window];
    LMReview *question = [window ask:@"No app opens “Budget.docx” yet" explanation:explanation
        confirm:@"Find an App" target:harness action:@selector(answered:)];
    assert(question && [LMReview activeIn:window] == question);
    [question setConstructive:YES];
    if (third) [question offerAlternative:@"Open in Editor"];
    [window present];
    return window;
}

// Nothing of the window shows around the question, and nothing is left under the answers.
static void checkFits(LMQuestionWindow *window) {
    NSView *root = [window contentView];
    LMReview *question = [LMReview activeIn:window];
    assert(question && NSEqualRects([question frame], [root bounds]));
    NSView *card = [[question subviews] objectAtIndex:0];
    assert(NSEqualRects([card frame], [question bounds]));
    assert(NSWidth([root bounds]) == LMSizeSheet);
    CGFloat under = NSHeight([root bounds]) - lowestAnswer(window);
    assert(under == LMPageInset(LMSizeSheet));
}

int main(int argc, const char **argv) {
    (void)argc; (void)argv;
    setenv("LUMEN_REDUCED_MOTION", "YES", 1);
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    QuestionHarness *harness = [[[QuestionHarness alloc] init] autorelease];
    NSString *why = @"It is a Word document, and no app on this computer opens Word documents yet. "
        @"The Store can show apps that do.";

    // 1. The window cannot be resized, minimized or maximized, and is as tall as the question.
    LMQuestionWindow *window = ask(harness, why, NO);
    assert([window isVisible]);
    assert(!([window styleMask] & (NSResizableWindowMask | NSMiniaturizableWindowMask)));
    assert([window styleMask] & NSClosableWindowMask);
    checkFits(window);
    CGFloat plain = NSHeight([[window contentView] bounds]);
    // The keyboard starts on the safe answer, and the filled button is the verb.
    assert([window firstResponder] == button([window contentView], @"Cancel"));
    assert([(LMReviewButton *)button([window contentView], @"Find an App") lmButtonRole] == LMButtonRolePrimary);

    // 2. Return, sent to the window as the first key, is the safe answer, and the window leaves with it.
    [window sendEvent:press(window, @"\r", 0)];
    assert(harness->answers == 1 && !harness->confirmed && !harness->alternative);
    assert(![window isVisible] && harness->closes == 1);

    // 3. A longer explanation and a third answer make a taller window, never a scroller or a band.
    window = ask(harness, [why stringByAppendingString:[@" " stringByAppendingString:why]], YES);
    checkFits(window);
    assert(NSHeight([[window contentView] bounds]) > plain);
    // Tab reaches the verb. Space presses it on release.
    [window sendEvent:press(window, @"\t", 0)];
    NSButton *find = button([window contentView], @"Find an App");
    assert([window firstResponder] == find);
    [find performClick:nil];
    assert(harness->answers == 2 && harness->confirmed && ![window isVisible] && harness->closes == 2);

    // 4. Escape cancels. So does Close, once.
    window = ask(harness, why, NO);
    [window sendEvent:press(window, @"\033", 0)];
    assert(harness->answers == 3 && !harness->confirmed && ![window isVisible] && harness->closes == 3);
    window = ask(harness, why, YES);
    [window performClose:nil];
    assert(harness->answers == 4 && !harness->confirmed && ![window isVisible] && harness->closes == 4);

    // 5. A question asked from the answer takes the first one's place in the same window,
    // which changes to its height and leaves with Done.
    window = ask(harness, why, YES);
    CGFloat three = NSHeight([[window contentView] bounds]), top = NSMaxY([window frame]);
    harness->askAgain = YES;
    [button([window contentView], @"Open in Editor") performClick:nil];
    assert(harness->answers == 5 && harness->alternative && [window isVisible] && harness->closes == 4);
    assert(button([window contentView], @"Done") && !button([window contentView], @"Find an App"));
    checkFits(window);
    assert(NSHeight([[window contentView] bounds]) < three && NSMaxY([window frame]) == top);
    [window sendEvent:press(window, @"\r", 0)];
    assert(harness->answers == 6 && ![window isVisible] && harness->closes == 5);

    // 6. Larger text grows the window with it.
    window = ask(harness, why, NO);
    [[LMReview activeIn:window] setTextScale:2 touch:NO rightToLeft:NO];
    checkFits(window);
    assert(NSHeight([[window contentView] bounds]) > plain);
    [window close];

    [[NSNotificationCenter defaultCenter] removeObserver:harness];
    printf("LumenKit question window size, answers, keys, follow-up and text scale passed\n");
    [pool release];
    return 0;
}
