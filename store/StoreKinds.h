// SPDX-License-Identifier: GPL-2.0-or-later
// The apps that open one kind of file, for the page the shared opener leads to
// when nothing on this computer opens a file. store/app_kinds.py does the
// lookup; this runs it off the main thread and keeps the answer. See "A file
// with no app" in docs/hig/workflows.md.
#pragma once
#import <AppKit/AppKit.h>

// Words a person reads, from Localizable.strings.
NSString *StoreText(NSString *key);

@interface StoreKindApp : NSObject {
@public
    NSString *package, *name, *summary, *desktop;
    NSImage *icon;
}
@end

@class StoreKinds;
@protocol StoreKindsDelegate
- (void)kindsDidLoad:(StoreKinds *)kinds;
@end

@interface StoreKinds : NSObject {
    NSString *type, *name, *file, *installing;
    NSArray *apps;
    NSTask *task;
    NSFileHandle *reader;
    id delegate;
    BOOL loading, complete;
}
// The kind is a type such as application/msword, the name its everyday plural
// such as "Word documents", and the file the one the person wanted to open.
// Returns nil when the kind is not a type; a missing file leaves only the list.
- (id)initWithType:(NSString *)kind name:(NSString *)words file:(NSString *)path delegate:(id)owner;
- (NSString *)type;
- (NSString *)name;
- (NSString *)file;
- (NSString *)fileName;
- (NSArray *)apps;
- (BOOL)isLoading;
// NO when only the built-in table answered, because the Store has not
// received its list of apps yet.
- (BOOL)isComplete;
- (StoreKindApp *)appForPackage:(NSString *)package;
- (void)load;
- (void)cancel;
// The app whose install was started from this list, until the file has been
// opened in it or the person turned elsewhere.
- (NSString *)installing;
- (void)setInstalling:(NSString *)package;
// Opens the file in the app through the shared opener, which also remembers
// the app for this kind when no other app opens it.
- (BOOL)openWith:(StoreKindApp *)app;
@end
