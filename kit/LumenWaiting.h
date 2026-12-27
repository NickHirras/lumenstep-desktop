// SPDX-License-Identifier: LGPL-2.1-or-later
// What to say while a place has not answered. One set of words and one
// timing for Files, the Open and Save panel and every app that opens a
// document, so a person meets a slow drive the same way everywhere. See the
// HIG, "Never wait for a disk" in docs/hig/workflows.md, and LumenDisk.h for
// how to ask without waiting.
//
//     LMWaitPhase phase = failed ? LMWaitFailed : LMWaitPhaseAfter([ask waited]);
//     LMWaitReach reach;
//     NSString *place = LMWaitPlaceName(path, &reach);
//     heading = LMWaitHeading(phase, code, [path lastPathComponent], place, NO);
//     hint = LMWaitHint(phase, code, place, reach, @"Editor", NO, @"cancel");
//
// Nothing is said for the first LMTimeActivityDelay milliseconds: most places
// answer sooner, and words that flash are worse than none. Ask again for the
// phase at LMWaitNextChange() seconds.
#pragma once
#import <Foundation/Foundation.h>
#include <errno.h>
#import "LumenTokens.h"
#import "LumenDisk.h"

typedef enum {
    LMWaitReady,     // Everything is shown.
    LMWaitArriving,  // Some of it is shown, or what was there before, and more is coming.
    LMWaitQuiet,     // Asked a moment ago. Nothing is said yet, as most places answer now.
    LMWaitOpening,   // Late: say that it is being opened.
    LMWaitSilent,    // No answer for LMDiskSilence: say that the place is not answering.
    LMWaitFailed,    // The disk refused, or the thing is gone.
} LMWaitPhase;

// The phase of something that has shown nothing after `waited` seconds.
static inline LMWaitPhase LMWaitPhaseAfter(NSTimeInterval waited)
{
    if (waited >= LMDiskSilence) return LMWaitSilent;
    return waited * 1000.0 >= LMTimeActivityDelay ? LMWaitOpening : LMWaitQuiet;
}

// Seconds until the phase of a wait changes by itself, or 0 when it will not.
static inline NSTimeInterval LMWaitNextChange(NSTimeInterval waited)
{
    if (waited * 1000.0 < LMTimeActivityDelay) return LMTimeActivityDelay / 1000.0 - waited + 0.01;
    return waited < LMDiskSilence ? LMDiskSilence - waited + 0.01 : 0;
}

// How a place is reached, which decides what a person is told to check.
typedef enum {
    LMWaitAttached,  // The computer's own disk, or a drive or disc attached to it.
    LMWaitAccount,   // An online account, over the internet.
    LMWaitServer,    // A server or shared folder, over the network.
} LMWaitReach;

// A drive that was unplugged or a mount that went away, as opposed to one
// folder or file that cannot be read.
static inline BOOL LMWaitPlaceIsGone(int failure)
{
    // ECONNABORTED is what a call already under way gets when the program behind a mount dies.
    return failure == ENOTCONN || failure == ECONNABORTED || failure == ENODEV || failure == ENXIO ||
        failure == ENOMEDIUM || failure == ESTALE;
}

static inline BOOL LMWaitPlaceIsUnreachable(int failure)
{
    return failure == ETIMEDOUT || failure == ENETUNREACH || failure == EHOSTUNREACH || failure == ENETDOWN ||
        failure == ECONNREFUSED || failure == ECONNRESET || failure == EHOSTDOWN;
}

// The drive, server or account a path is on, as the sidebar of Files names it,
// or nil for the computer's own disk. The shell writes both lists to its runtime
// folder, which is in memory, so reading them never waits for a disk.
static inline NSString *LMWaitPlace(NSString *path, LMWaitReach *reach, NSString **itsFolder)
{
    static NSMutableDictionary *tables;
    static double read;
    if (reach) *reach = LMWaitAttached;
    if (itsFolder) *itsFolder = nil;
    const char *run = getenv("LUMEN_RUN");
    if (!run || ![path isAbsolutePath]) return nil;
    double now = [NSDate timeIntervalSinceReferenceDate];
    if (!tables || now - read > 1.0) {
        read = now;
        if (!tables) tables = [[NSMutableDictionary alloc] init];
        for (NSString *list in [NSArray arrayWithObjects:@"drives", @"volumes", nil]) {
            NSData *data = [NSData dataWithContentsOfFile:[NSString stringWithFormat:@"%s/%@.json", run, list]];
            id entries = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
            if ([entries isKindOfClass:[NSDictionary class]]) [tables setObject:entries forKey:list];
            else [tables removeObjectForKey:list];
        }
    }
    NSString *best = nil;
    NSUInteger depth = 0;
    for (NSString *list in tables) {
        NSDictionary *entries = [tables objectForKey:list];
        for (NSString *label in entries) {
            NSDictionary *mount = [entries objectForKey:label];
            NSString *root = [mount isKindOfClass:[NSDictionary class]] ? [mount objectForKey:@"path"] : nil;
            if (![root isKindOfClass:[NSString class]] || [root length] < 2 || [root length] <= depth) continue;
            if (![path isEqual:root] && ![path hasPrefix:[root stringByAppendingString:@"/"]]) continue;
            depth = [root length];
            BOOL account = [list isEqual:@"drives"];
            NSRange owner = [label rangeOfString:@" · "];
            best = account && owner.location != NSNotFound ? [label substringToIndex:owner.location] : label;
            if (reach)
                *reach = account ? LMWaitAccount
                    : [[mount objectForKey:@"network"] isKindOfClass:[NSString class]] ? LMWaitServer : LMWaitAttached;
            if (itsFolder) *itsFolder = root;
        }
    }
    return best;
}

static inline NSString *LMWaitPlaceName(NSString *path, LMWaitReach *reach)
{
    return LMWaitPlace(path, reach, NULL);
}

// What to call a folder or file in a sentence: its own name, or the name of
// the drive or account when the path is where that begins.
static inline NSString *LMWaitNameOf(NSString *path)
{
    NSString *folder = nil, *place = LMWaitPlace(path, NULL, &folder);
    if (place && [folder isEqual:path]) return place;
    return [path isEqual:@"/"] ? @"File System" : [path lastPathComponent];
}

// The app as its menu names it, for "Editor is still trying".
static inline NSString *LMWaitAppName(void)
{
    NSString *name = [[[NSBundle mainBundle] infoDictionary] objectForKey:@"ApplicationName"];
    if (![name isKindOfClass:[NSString class]] || ![name length]) name = [[NSProcessInfo processInfo] processName];
    if ([name hasPrefix:@"Lumen "] && [name length] > 6) name = [name substringFromIndex:6];
    else if ([name hasPrefix:@"Lumen"] && [name length] > 5) name = [name substringFromIndex:5];
    return name;
}

// The line that says what is happening, or nil when nothing needs saying.
// `name` is the folder or file as the person sees it, `place` the drive or
// account it is on if it has a name of its own.
static inline NSString *LMWaitHeading(LMWaitPhase phase, int failure, NSString *name, NSString *place, BOOL folder)
{
    NSString *thing = folder ? @"folder" : @"file";
    switch (phase) {
    case LMWaitOpening:
        return [NSString stringWithFormat:@"Opening “%@”…", name];
    case LMWaitSilent:
        return place ? [NSString stringWithFormat:@"%@ is not answering", place]
                     : [NSString stringWithFormat:@"This %@ is not answering", thing];
    case LMWaitFailed:
        if (LMWaitPlaceIsGone(failure))
            return place ? [NSString stringWithFormat:@"%@ was disconnected", place] : @"The drive was disconnected";
        if (LMWaitPlaceIsUnreachable(failure))
            return place ? [NSString stringWithFormat:@"%@ could not be reached", place]
                         : [NSString stringWithFormat:@"This %@ could not be reached", thing];
        if (failure == ENOENT || failure == ENOTDIR)
            return [NSString stringWithFormat:@"“%@” is no longer here", name];
        if (failure == EACCES || failure == EPERM)
            return [NSString stringWithFormat:@"You don’t have permission to open “%@”", name];
        return [NSString stringWithFormat:@"“%@” could not be read", name];
    default:
        return nil;
    }
}

// The line under it: what the app is doing about it and what the person can
// do. `app` is the app's name and `leave` the way on that the window offers
// beside the words, as a verb: "go back", "cancel", "stop".
static inline NSString *LMWaitHint(LMWaitPhase phase, int failure, NSString *place, LMWaitReach reach, NSString *app,
                                   BOOL folder, NSString *leave)
{
    NSString *thing = folder ? @"folder" : @"file";
    switch (phase) {
    case LMWaitSilent: {
        NSString *trying = [NSString stringWithFormat:@"%@ is still trying, and will show this %@ as soon as it can.", app, thing];
        if (reach == LMWaitAccount) return [NSString stringWithFormat:@"%@\nCheck the internet connection, or %@.", trying, leave];
        if (reach == LMWaitServer) return [NSString stringWithFormat:@"%@\nCheck your network connection, or %@.", trying, leave];
        if (place) return [NSString stringWithFormat:@"%@\nThe drive may be busy or failing. You can %@.", trying, leave];
        return [NSString stringWithFormat:@"%@\nYou can %@ and carry on.", trying, leave];
    }
    case LMWaitFailed:
        // Not "turn it on again": a Drive that stopped is tried again by itself, and one that was turned off
        // can only be turned on where Online Accounts still offers Drive. The page says which.
        if (LMWaitPlaceIsGone(failure))
            return reach == LMWaitAccount ? @"Check Drive in System Settings → Online Accounts." : @"Connect it again to see its files.";
        if (LMWaitPlaceIsUnreachable(failure))
            return reach == LMWaitServer ? @"Check your network connection, then try again." : @"Check the internet connection, then try again.";
        if (failure == ENOENT || failure == ENOTDIR) return @"It may have been moved, renamed or deleted.";
        if (failure == EACCES || failure == EPERM) return @"";
        if (reach == LMWaitAccount) return [NSString stringWithFormat:@"%@ reported a problem. Try again in a moment.", place ?: @"The account"];
        if (reach == LMWaitServer) return @"Check your network connection, then try again.";
        if (place) return [NSString stringWithFormat:@"%@ reported a problem reading it. Try again, or check the drive for damage.", place];
        return @"The disk reported a problem reading it. Try again.";
    default:
        return nil;
    }
}
