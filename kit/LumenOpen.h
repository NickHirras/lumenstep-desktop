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
}
// The owner needs a content view an LMReview can cover. Pass the height of
// its header as for any sheet. The sheet, when there is one, comes back
// through review so the caller can give it a text scale.
+ (LMOpenResult)openPath:(NSString *)path owner:(NSWindow *)owner header:(CGFloat)inset
    review:(LMReview **)review;
@end
