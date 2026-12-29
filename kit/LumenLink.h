// SPDX-License-Identifier: LGPL-2.1-or-later
// What a link in someone else's text leads to: a web page, a message to write
// or a place on this computer. The text may come from a model, a message or a
// page, so nothing here believes it. Only http, https and mailto addresses and
// files are ever followed, and a link that shows one address and leads to
// another says so.
//
//     LMLink *link = [LMLink linkTo:@"src/sidebar.py:42" from:folder];
//     show([link destination]);                      // before it is followed
//     NSString *warning = [link warningForText:text]; // not nil: ask first, and show [link address] whole
//     if ([link kind] == LMLinkWeb) [link openAddress];
//
// Reading a link never touches the disk. Whether a file is there is the
// caller's to ask, off the main thread.
//
// Import LumenLink.inc once per executable.
#pragma once
#import <Foundation/Foundation.h>

typedef enum {
    LMLinkRefused,   // Never followed. -reason says why.
    LMLinkWeb,       // http or https
    LMLinkMail,      // mailto
    LMLinkFile,      // -path, and -line when it names one
} LMLinkKind;

@interface LMLink : NSObject {
    LMLinkKind kind;
    NSString *address, *path, *host, *user, *folder, *reason;
    NSInteger line;
}
// `written` as the text has it. A relative path starts at `folder`, which may be nil.
+ (LMLink *)linkTo:(NSString *)written from:(NSString *)folder;
// A path in running text or in code, such as src/sidebar.py:42. nil when it
// does not have the look of one. Ask whether it is there before calling it a
// link: `origin/main` looks the same.
+ (LMLink *)placeNamed:(NSString *)text from:(NSString *)folder;
- (LMLinkKind)kind;
- (NSString *)address;      // What Copy Link copies: the whole address, or the path with its line.
- (NSString *)path;         // Absolute, with no . or .. left in it. nil unless it is a file.
- (NSInteger)line;          // 0 when it names none.
- (NSString *)host;         // Lowercase. nil unless it is a web page.
- (NSString *)reason;       // Why it is refused, as a sentence.
// Where it leads, for a person: the address, "New message to a@b.example", or
// the path from the folder, with ", line 42".
- (NSString *)destination;
// A sentence when the link's own text would mislead about where it leads, else nil.
- (NSString *)warningForText:(NSString *)text;
// Hand a web or mail address to the browser or mail app the person chose. NO
// when nothing took it.
- (BOOL)openAddress;
@end
