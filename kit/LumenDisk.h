// SPDX-License-Identifier: LGPL-2.1-or-later
// Ask the disk from the main thread without waiting for it.
//
// Any folder a person can reach may answer late: a disk that was asleep, a
// stick that is failing, a disc that has to spin up, a share, a phone, a
// cloud drive. One call can take seconds, or never return, and nothing about
// a path says which. An app that makes such a call on its main thread stops
// drawing and stops answering the shell, which then offers to force it to
// quit. So for every place a person chose, ask here. See the HIG, "Never
// wait for a disk" in docs/hig/workflows.md.
//
//     static id listFolder(NSString *path, id context, LMDiskAsk *ask) { ... }   // on a reader thread
//
//     LMDiskAsk *ask = [[LMDisk shared] ask:@"list" path:folder context:nil work:listFolder];
//     if ([ask isFinished]) show([ask answer]);        // most folders: answered at once
//     else show([ask answer] ?: nothing), say it is loading, and return.
//
//     - (void)diskAnswered:(NSNotification *)note      // LMDiskDidAnswerNotification, main thread
//     {
//         if (still showing [[note object] path]) ask again: the answer is there now.
//     }
//
// The work runs on a reader thread. The caller waits for it for at most
// LMDiskGrace, and only while that place has been answering promptly, so an
// ordinary folder is read exactly as before and nothing flickers. When the
// answer is late the caller gets what is known so far and goes on. The
// place is then treated as slow: nobody waits for it again until it has been
// prompt for a while, and what it last said is reused for LMDiskReuse
// seconds while a fresh answer is fetched behind it.
//
// Ask again whenever the notification arrives, rather than keeping the reply
// for later. The view asks about what it shows now, so an answer for a folder
// the person has left is simply never asked for. Never keep a person waiting
// behind a sheet or a modal loop for an answer.
//
// Import LumenDisk.inc once per executable. The theme is loaded into every
// app and keeps a copy under its own names for the Open and Save panel, so an
// app's copy and the theme's never meet.
#import <Foundation/Foundation.h>

@class LMDiskAsk;

// Runs on a reader thread with its own autorelease pool. Return the answer,
// or nil after -[LMDiskAsk fail:]. Call -publish: to hand over a part of a
// long answer early, and stop when -isCancelled.
typedef id (*LMDiskWork)(NSString *path, id context, LMDiskAsk *ask);

// Posted on the main thread when a late answer, or a newer part of one,
// arrives. The object is the LMDiskAsk. Never posted for an answer the
// caller already got from -ask:.
extern NSString *const LMDiskDidAnswerNotification;

// How a place has been answering.
typedef enum {
    LMPlacePrompt,   // Answers within the grace. Callers wait for it.
    LMPlaceSlow,     // Answered late not long ago. Callers go on without it.
    LMPlaceSilent,   // Has kept a caller waiting for LMDiskSilence or longer.
} LMPlaceState;

extern const NSTimeInterval LMDiskGrace;     // 0.06 s: the longest the main thread waits for one answer
extern const NSTimeInterval LMDiskReuse;     // 5 s: how long a slow place's last answer stands in
extern const NSTimeInterval LMDiskSilence;   // 10 s without an answer: say the place is not answering

@interface LMDiskAsk : NSObject {
@public
    NSString *kind, *path, *key, *place;
    id context, answer;
    LMDiskWork work;
    NSString *failure;
    int failureCode;
    BOOL running, finished, cancelled, late, refreshing, loud, outdated;
    double asked, started, ended;
    id target;
    SEL then;
}
- (NSString *)kind;
- (NSString *)path;
// The answer, the latest part published so far, or what this place said the
// last time while a fresh answer is on its way. nil when nothing is known.
- (id)answer;
- (BOOL)isFinished;      // The answer is complete and current.
- (BOOL)isRefreshing;    // -answer is the last one. A newer one is being fetched.
- (BOOL)isOutdated;      // Something changed there since. Good to show meanwhile, not to decide by.
- (NSTimeInterval)waited; // Seconds since it was asked, while unanswered.
// Set by the work when the place refused: an errno and words for a log.
- (void)fail:(int)code reason:(NSString *)reason;
- (int)failureCode;
- (NSString *)failure;
// The caller no longer wants it. A read under way cannot be interrupted, but
// its answer is dropped and work that checks -isCancelled stops early.
- (void)cancel;
- (BOOL)isCancelled;
// From the work: a part of the answer so far. Replaces the earlier part.
- (void)publish:(id)partial;
@end

@interface LMDisk : NSObject {
    NSMutableDictionary *asks;     // key to the latest ask: under way, or remembered
    NSMutableArray *waiting;       // asks no reader has taken yet, newest last
    NSMutableDictionary *places;   // mount point to what is known of that place
    NSArray *mounts;               // the same places, longest mount point first
    double mountsRead;
    NSUInteger readers, idle, unanswered, forgetAt;
    double allowance;              // what is left of -waitAtMost:, while rationed
    NSTimeInterval remembers;      // how old an answer of a prompt place may be
    BOOL rationed;
}
+ (LMDisk *)shared;
// Ask about a path. `kind` names the question, so the same question about
// the same path shares one read and one remembered answer. Off the main
// thread the work simply runs and the ask comes back finished.
- (LMDiskAsk *)ask:(NSString *)kind path:(NSString *)path context:(id)context work:(LMDiskWork)work;
// The same, but never satisfied by a remembered answer: for Refresh, and
// after the app itself changed something there.
- (LMDiskAsk *)askAgain:(NSString *)kind path:(NSString *)path context:(id)context work:(LMDiskWork)work;
// Until this is 0 again, a prompt place's answer stands in for this long too.
// For one pass that asks the same for each of many things, such as a menu that
// checks its items. Never for a change to the disk.
- (void)rememberFor:(NSTimeInterval)seconds;
// Change something on the disk, or ask what must be known before going on:
// make a folder, rename, look for a free name. The work runs once and is
// never shared, remembered or dropped. `then` is sent to `target` on the main
// thread with the LMDiskAsk: before this returns when the place is prompt,
// later when it is not. Say what is under way meanwhile, and let the person
// carry on. A change already handed to the disk cannot be taken back.
- (LMDiskAsk *)carryOut:(LMDiskWork)work path:(NSString *)path context:(id)context target:(id)target then:(SEL)then;
// What is remembered about this question, or nil. Never starts a read.
- (LMDiskAsk *)known:(NSString *)kind path:(NSString *)path;
// Let go of one question: its answer is large and the caller has taken what
// it needs, or nobody is waiting for it any more. Nothing is remembered.
- (void)letGo:(LMDiskAsk *)ask;
// Forget what was said about a path and everything under it.
- (void)forget:(NSString *)path;
// The same after a change in a folder that is on screen: what is under it is
// forgotten, and what was said about the folder itself is outdated. It is
// never taken for an answer again, but stands in until the fresh one comes,
// so a folder being read again does not go blank.
- (void)outdate:(NSString *)path;
// Give up every question about a path and everything under it, before a
// drive is ejected: a read still out there keeps it in use. Questions not
// yet started are dropped. -readingAt: says how many reads the place of a
// path still holds, which a read under way leaves only when it returns.
- (void)cancelUnder:(NSString *)path;
- (NSUInteger)readingAt:(NSString *)path;
// While an app starts. Until its first window is on screen the main thread
// waits no longer than `seconds` in all, over every place together, so the
// window never comes late because the folders it opens on do. What was not
// waited for arrives as any late answer does. Call -waitAsUsual once the
// window has been shown: from then on each place has its own grace again.
- (void)waitAtMost:(NSTimeInterval)seconds;
- (void)waitAsUsual;
// The mount a path is on, from the kernel's table. Never touches the place.
- (NSString *)placeOfPath:(NSString *)path;
- (LMPlaceState)stateOfPath:(NSString *)path;
// The kind of filesystem there ("ext4", "fuse.rclone", "iso9660"), or nil.
- (NSString *)typeOfPath:(NSString *)path;
// A place other than the computer's own disk: a drive that was plugged in, a
// disc, a share, an online account. From the kernel's table, so asking never
// touches the place. For what an app opens by itself, such as the documents
// of last time: those on such a place are read once the window is up, with
// LMLoad. What a person opens goes through -ask: or LMLoad wherever it is.
- (BOOL)mayAnswerLate:(NSString *)path;
// Reads still under way, for a test or a quit that wants to know.
- (NSUInteger)pending;
@end
