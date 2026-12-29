// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <Foundation/Foundation.h>

@class NSWindow;

enum { LNInkTextLimit = 4096 };

static inline BOOL LNIsHandwritingStroke(NSDictionary *item) {
    return [[item objectForKey:@"type"] isEqual:@"ink"] && ![[item objectForKey:@"marker"] boolValue];
}

// The pen appends immutable objects. Skip rebuilding the stroke lookup on
// every pen lift as long as the old objects are still there, in order.
static inline BOOL LNPreservesInk(NSArray *before, NSArray *after) {
    if ([before count]>[after count]) return NO;
    NSUInteger i = 0;
    for (id item in before) if (item!=[after objectAtIndex:i++]) return NO;
    return YES;
}

// Handwriting words belong only to the current note. They never enter an
// object that might also be present in a linked note, paste or agent read.
static inline NSArray *LNHandwriting(NSDictionary *note) {
    id entries = [note objectForKey:@"handwriting"];
    return [entries isKindOfClass:[NSArray class]] ? entries : nil;
}
static inline NSString *LNHandwritingMatch(NSDictionary *note, NSString *query) {
    if (![query length]) return nil;
    for (id entry in LNHandwriting(note)) {
        if (![entry isKindOfClass:[NSDictionary class]]) continue;
        id words = [entry objectForKey:@"text"];
        if ([words isKindOfClass:[NSString class]] && [words rangeOfString:query options:NSCaseInsensitiveSearch].length)
            return words;
    }
    return nil;
}

// Eligible stroke IDs and previously confirmed text for this exact selection.
NSArray *LNInkIDs(NSDictionary *note, NSArray *selectedIDs);
NSString *LNInkText(NSDictionary *note, NSArray *ids);

// Run on the main thread, passing a frozen note. Returns NO if there is
// no handwriting or Notes is locked. Otherwise the owner receives exactly
// one -recognitionFinished: on the main thread with id, revision, ids,
// text, cancelled and optional error. Even an empty candidate can be edited.
// Table mode preserves wide spaces between columns.
// Recheck the visible note, selection and revision before presenting review.
BOOL LNRecognizeInk(NSDictionary *note, NSArray *selectedIDs, NSWindow *window, id owner, BOOL table);

// After explicit consent, pass a frozen library on the main thread. YES
// promises one -libraryInkFinished: on that thread. Each candidate has id,
// revision, ids and text for one note's previously unindexed pen strokes.
// Stop or lock discards all candidates. An empty array can also mean that
// nothing new was readable. Apply with LNIndexInk in one undoable edit.
BOOL LNReadLibraryInk(NSArray *library, NSWindow *window, id owner);

// Return nil on stale or invalid review. Empty text removes the entry.
// Install the result as one ordinary undoable library edit.
NSArray *LNIndexInk(NSArray *library, NSDictionary *result, NSString *confirmed);
