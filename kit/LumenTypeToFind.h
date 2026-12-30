// SPDX-License-Identifier: LGPL-2.1-or-later
// Finding an item by typing its name, for every menu and list. See "Type to find" in docs/hig/controls.md.
// Functions only: the theme and an app in one process can both import this.
#pragma once
#import <AppKit/AppKit.h>
#import "LumenTokens.h"

// Text without case or accents, so "zurich" finds "Zürich" and "oslo" finds "Øslo".
static inline NSString *LMFindFold(NSString *text) {
    static const struct { unichar letter; const char *plain; } others[] = {
        {0x00df,"ss"}, {0x00e6,"ae"}, {0x00f0,"d"}, {0x00f8,"o"}, {0x00fe,"th"},
        {0x0111,"d"}, {0x0131,"i"}, {0x0142,"l"}, {0x0153,"oe"}
    };
    // Lower case first: a capital İ gives an i and a mark.
    NSMutableString *folded = [[[[text ?: @"" lowercaseString] decomposedStringWithCanonicalMapping] mutableCopy] autorelease];
    NSCharacterSet *marks = [NSCharacterSet nonBaseCharacterSet];
    for (NSUInteger i = [folded length]; i-- > 0;) {
        unichar c = [folded characterAtIndex:i];
        if (c < 0x80) continue;
        if ([marks characterIsMember:c]) { [folded deleteCharactersInRange:NSMakeRange(i, 1)]; continue; }
        for (size_t k = 0; k < sizeof(others) / sizeof(others[0]); k++) if (others[k].letter == c) {
            [folded replaceCharactersInRange:NSMakeRange(i, 1) withString:[NSString stringWithUTF8String:others[k].plain]];
            break;
        }
    }
    return folded;
}

// How well a title answers what was typed. Give both folded.
typedef enum { LMFindNone, LMFindInside, LMFindWord, LMFindStart } LMFindRank;
static inline LMFindRank LMFindRankOf(NSString *title, NSString *typed) {
    NSUInteger length = [title length];
    if (![typed length] || [typed length] > length) return LMFindNone;
    if ([title hasPrefix:typed]) return LMFindStart;
    NSCharacterSet *letters = [NSCharacterSet alphanumericCharacterSet];
    LMFindRank best = LMFindNone;
    NSRange left = NSMakeRange(0, length), hit;
    while ((hit = [title rangeOfString:typed options:NSLiteralSearch range:left]).location != NSNotFound) {
        if (!hit.location || ![letters characterIsMember:[title characterAtIndex:hit.location - 1]]) return LMFindWord;
        best = LMFindInside;
        left = NSMakeRange(hit.location + 1, length - hit.location - 1);
    }
    return best;
}

// The text a key types, or nil for a command, an arrow, Tab, Return, Escape and Backspace.
static inline NSString *LMFindText(NSEvent *event) {
    if ([event modifierFlags] & (NSCommandKeyMask | NSControlKeyMask | NSAlternateKeyMask)) return nil;
    NSString *text = [event characters];
    unichar c = [text length] ? [text characterAtIndex:0] : 0;
    return c < ' ' || (c >= 0x7f && c < 0xa0) || (c >= 0xf700 && c <= 0xf8ff) ? nil : text;
}
static inline BOOL LMFindIsBackspace(NSEvent *event) {
    NSString *key = [event charactersIgnoringModifiers];
    unichar c = [key length] ? [key characterAtIndex:0] : 0;
    return c == NSDeleteCharacter || c == NSBackspaceCharacter;
}
static inline NSString *LMFindWithoutLast(NSString *typed) {
    NSUInteger length = [typed length];
    return length ? [typed substringToIndex:[typed rangeOfComposedCharacterSequenceAtIndex:length - 1].location] : @"";
}

// What was typed lately in a menu or list. Zero it, and call LMTypeToFindReset at any other key and in dealloc.
typedef struct { NSString *typed; NSTimeInterval at; } LMTypeToFind;
static inline void LMTypeToFindReset(LMTypeToFind *find) {
    [find->typed release];
    find->typed = nil;
}
// The title of an item, or nil for one that cannot be chosen.
typedef NSString *(*LMFindTitle)(id owner, NSInteger index);

static inline NSInteger lmFindFrom(NSString *typed, NSInteger start, NSInteger count, LMFindTitle title, id owner) {
    NSInteger word = NSNotFound;
    for (NSInteger i = 0; i < count; i++) {
        NSInteger at = (start + i) % count;
        NSString *name = title(owner, at);
        LMFindRank rank = name ? LMFindRankOf(LMFindFold(name), typed) : LMFindNone;
        if (rank == LMFindStart) return at;
        if (rank == LMFindWord && word == NSNotFound) word = at;
    }
    return word;
}
// The item a key leads to from the one that is highlighted (-1 for none), or `from` when it leads nowhere.
// *used says whether the key was typing. Space and Backspace are only while a name is being typed, and a
// name begins with a letter or a digit, so that a list can keep keys such as "/" as commands.
static inline NSInteger LMTypeToFindKey(LMTypeToFind *find, NSEvent *event, NSInteger from, NSInteger count,
                                        LMFindTitle title, id owner, BOOL *used) {
    NSTimeInterval since = [event timestamp] - find->at;
    BOOL going = [find->typed length] && since >= 0 && since < LMTimeMenuPrefix / 1000.0;
    NSString *text = LMFindText(event), *typed;
    *used = NO;
    if (count < 1) return from;
    if (LMFindIsBackspace(event)) {
        if (!going) return from;
        typed = LMFindWithoutLast(find->typed);
    } else {
        if (!text || (!going && ![[NSCharacterSet alphanumericCharacterSet] characterIsMember:[text characterAtIndex:0]]
                      && !([text characterAtIndex:0] >= 0xd800 && [text characterAtIndex:0] < 0xdc00))) return from;
        typed = going ? [find->typed stringByAppendingString:text] : text;
    }
    NSString *folded = LMFindFold(typed);
    NSInteger start = MAX(0, from);
    // One letter goes on to the next item, and the same letter again to the one after it.
    NSString *one = [folded length] ? [folded substringToIndex:1] : @"";
    BOOL steps = text && ![[folded stringByReplacingOccurrencesOfString:one withString:@""] length];
    if (steps) { folded = one; start = from + 1; }
    NSInteger found = NSNotFound; // an anonymous enum, which -Wextra does not take in a ?: with a signed number
    if ([folded length]) found = lmFindFrom(folded, start, count, title, owner);
    // A space that no name goes on with is a command.
    if ([text isEqual:@" "] && found == NSNotFound) return from;
    NSString *kept = [typed copy];
    [find->typed release];
    find->typed = kept;
    find->at = [event timestamp];
    *used = YES;
    return found == NSNotFound ? from : found;
}
