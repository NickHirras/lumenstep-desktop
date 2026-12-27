// SPDX-License-Identifier: LGPL-2.1-or-later
// Open a document a person chose without waiting for its disk. The file may
// be on a drive that is asleep, failing or online (see LumenDisk.h), so it is
// read on a reader thread and the window carries on meanwhile. After the
// activity delay a notice at the foot of the window says **Opening “Plan.md”…**
// with **Stop**. After LMDiskSilence it names the place that is not answering.
// Escape stops too, when nothing in the window wants the key. Follow
// docs/hig/workflows.md, "Never wait for a disk".
//
//     static id readNotes(NSString *path, id context, LMDiskAsk *ask) {
//         ...                                  // On a reader thread: everything that touches the file.
//         if (failed) { [ask fail:errno reason:@"Not a notes file."]; return nil; }
//         return notes;                        // What the window shows, ready to be shown.
//     }
//
//     [LMLoad open:path work:readNotes context:nil in:[self window] target:self action:@selector(loaded:)];
//
//     - (void)loaded:(LMLoad *)load {
//         if ([load isStopped]) return;        // The person gave up. Leave everything as it was.
//         if (![load result]) { [self say:[load failureMessage]]; return; }
//         [self show:[load result] from:[load path]];
//     }
//
// The action is sent on the main thread: before +open: returns when the place
// answers at once, later when it does not. Parse whatever the app shows from
// the bytes it was given, never from the path again, or the first page that
// needs the file waits for the disk after all.
//
// Import LumenLoad.inc in exactly one implementation file per executable,
// and LumenDisk.inc before it there if the app has it elsewhere.
#import <AppKit/AppKit.h>
#import "LumenDisk.h"

@interface LMLoad : NSObject {
    NSString *path, *reason;
    id context, result, target;
    SEL action;
    NSWindow *window;
    LMDiskAsk *ask;
    double began;
    int failure;
    BOOL finished, stopped;
}
// `window` is where the notice goes, and may be nil for no notice. Closing
// it stops the load.
+ (LMLoad *)open:(NSString *)path work:(LMDiskWork)work context:(id)context in:(NSWindow *)window
          target:(id)target action:(SEL)action;
// What is still being read for a window, oldest first.
+ (NSArray *)loadsIn:(NSWindow *)window;
// Stop them all, as **Stop** does. YES when there were any. The theme asks
// here when Escape is pressed in the window, before the view that holds the
// keys sees it, so Escape stops a load in every app.
+ (BOOL)stopIn:(NSWindow *)window;
- (NSString *)path;
- (id)context;
- (id)result;                 // What the work returned. nil when it failed or was stopped.
- (BOOL)isFinished;
- (BOOL)isStopped;
- (int)failureCode;           // The errno the work gave, or 0.
- (NSString *)failureReason;  // The words the work gave with it, for what only the app can say.
// One or two sentences for a person: what went wrong with this file and what
// to do, in the words Files uses for a folder. Uses -failureReason when the
// work gave one.
- (NSString *)failureMessage;
- (void)stop;
@end

// Work for a document that is shown from its bytes: the whole file as NSData.
// context: nil, or an NSNumber with the most bytes to accept (EFBIG beyond).
id LMLoadBytes(NSString *path, id context, LMDiskAsk *ask);
