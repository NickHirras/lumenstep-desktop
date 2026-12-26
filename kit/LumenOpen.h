// SPDX-License-Identifier: LGPL-2.1-or-later
// Open a file in its app. When no app on the computer opens that kind of
// file, a sheet over the owner says so and leads to apps that do. Every app
// asks the same way, because the decision and the words come from one
// program, lumen-open. Follow docs/hig/workflows.md, "A file with no app".
//
//     LMReview *sheet = nil;
//     switch ([LMOpener openPath:path owner:[self window] header:LMSizeHeader review:&sheet]) {
//     case LMOpenOpened: LMRecentRecord(path, @"Files"); break;
//     case LMOpenAsked: break;                       // The sheet has it from here.
//     case LMOpenUnavailable: [self showStatus:@"Could not open file."];
//     }
//
// Import LumenOpen.inc once per executable, after LumenForm.inc.
#import <AppKit/AppKit.h>

@class LMReview;

// lumen-open's hidden desktop entry. It claims the kinds of file that no app
// opens, so programs which ask the system for a default app arrive at the
// same question. Leave it out of any list of apps a person chooses from.
#define LMOpenerDesktopID "org.lumenstep.open.desktop"

typedef enum {
    LMOpenOpened,       // The file's app has it.
    LMOpenAsked,        // The sheet is on screen. It finishes without the caller.
    LMOpenUnavailable,  // lumen-open is not on this computer. Open the file your own way.
} LMOpenResult;

@interface LMOpener : NSObject {
    NSString *path;
    NSTask *task;
    NSWindow *owner;
    CGFloat inset;
    id target;
    SEL action;
    LMOpenResult result;
    LMReview *review;
    int reading;
    BOOL finished, stopped;
}
// The owner needs a content view an LMReview can cover. Pass the height of
// its header as for any sheet. The sheet, when there is one, comes back
// through review so the caller can give it a text scale.
//
// This waits for the answer, which means reading the start of the file to
// tell its kind. Use it only for a file the app itself just wrote to this
// computer's own disk.
+ (LMOpenResult)openPath:(NSString *)path owner:(NSWindow *)owner header:(CGFloat)inset
    review:(LMReview **)review;

// The same for a file a person chose, which may be on a disk that answers
// late or not at all (see LumenDisk.h). It returns at once. `action` is sent
// to `target` with the opener once the file's app has it or the sheet is up:
//
//     opening = [[LMOpener openPath:path owner:[self window] header:LMSizeHeader
//                            target:self action:@selector(opened:)] retain];
//     ... say on the file that it is being opened, and offer to stop ...
//
//     - (void)opened:(LMOpener *)opener
//     {
//         if ([opener result] == LMOpenOpened) LMRecentRecord([opener path], @"Files");
//     }
//
// -stop before then gives up: the app is not started and the action is never
// sent. The opener keeps its target and owner until it has answered.
+ (LMOpener *)openPath:(NSString *)path owner:(NSWindow *)owner header:(CGFloat)inset
    target:(id)target action:(SEL)action;
- (NSString *)path;
- (BOOL)isFinished;
- (LMOpenResult)result;
- (LMReview *)review;
- (void)stop;
@end
