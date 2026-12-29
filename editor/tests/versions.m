// SPDX-License-Identifier: GPL-2.0-or-later
#import "LEEditor.h"
#include <assert.h>
#include <sys/stat.h>
#include "open.h"

@interface LEEditor (VersionTestPrivate)
- (NSString *)comparisonText:(NSString *)identifier;
@end

static void makeSnapshot(NSString *histDir, NSString *snapID, NSTimeInterval epoch,
                         NSString *kind, NSString *label, NSString *relPath, NSString *body) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSDictionary *priv = [NSDictionary dictionaryWithObject:[NSNumber numberWithInt:0700]
                                                   forKey:NSFilePosixPermissions];
    NSString *snapRoot = [histDir stringByAppendingPathComponent:snapID];
    NSString *dest = [[snapRoot stringByAppendingPathComponent:@"files"] stringByAppendingPathComponent:relPath];
    assert([fm createDirectoryAtPath:[dest stringByDeletingLastPathComponent]
         withIntermediateDirectories:YES attributes:priv error:NULL]);
    assert([body writeToFile:dest atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    NSMutableDictionary *meta = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        snapID, @"id",
        [NSNumber numberWithDouble:epoch], @"timestamp",
        kind, @"kind",
        @"local", @"source",
        nil];
    if (label) [meta setObject:label forKey:@"label"];
    NSData *json = [NSJSONSerialization dataWithJSONObject:meta options:0 error:NULL];
    assert(json);
    NSString *metaPath = [snapRoot stringByAppendingPathComponent:@"meta.json"];
    assert([json writeToFile:metaPath atomically:YES]);
    assert(!chmod([metaPath fileSystemRepresentation], 0600));
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSDictionary *priv = [NSDictionary dictionaryWithObject:[NSNumber numberWithInt:0700]
                                                   forKey:NSFilePosixPermissions];
    NSString *home = [[[NSProcessInfo processInfo] environment] objectForKey:@"HOME"];
    NSString *dir = [home stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
    NSString *srcHome = [dir stringByAppendingPathComponent:@"home"];
    NSString *histDir = [srcHome stringByAppendingPathComponent:@".history"];
    NSString *docsDir = [srcHome stringByAppendingPathComponent:@"Documents"];
    NSString *revealLog = [dir stringByAppendingPathComponent:@"revealed.txt"];
    assert([fm createDirectoryAtPath:docsDir withIntermediateDirectories:YES attributes:priv error:NULL]);
    assert([fm createDirectoryAtPath:histDir withIntermediateDirectories:YES attributes:priv error:NULL]);

    setenv("LUMEN_HISTORY_SOURCE", [srcHome fileSystemRepresentation], 1);
    setenv("LUMEN_HISTORY_DIR", [histDir fileSystemRepresentation], 1);
    setenv("LUMEN_TEST_REVEAL_FILE", [revealLog fileSystemRepresentation], 1);

    LEEditor *app = [LEEditor new];
    app->session = [[LESession alloc] initAt:[dir stringByAppendingPathComponent:@"Session"]];
    app->writer = [NSOperationQueue new];
    [app->writer setMaxConcurrentOperationCount:1];
    app->versions = [[LMVersions alloc] initAt:[dir stringByAppendingPathComponent:@"Versions"]];
    [app build];

    // Header document menu on an untitled tab disables Reveal in Files.
    [app command:@"New Tab"];
    NSMenu *untitledMenu = [app->window lumenDocumentMenu];
    assert([untitledMenu itemWithTitle:@"Version History…"]);
    assert([untitledMenu itemWithTitle:@"Save a Copy…"]);
    NSMenuItem *untitledReveal = [untitledMenu itemWithTitle:@"Reveal in Files"];
    assert(untitledReveal && ![untitledReveal isEnabled]);

    // Open a file inside Home, edit once and save to record an app milestone.
    NSString *docPath = [docsDir stringByAppendingPathComponent:@"Notes.md"];
    assert([@"V1 from Editor\n" writeToFile:docPath atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    openFile(app, docPath);
    LEDocument *doc = app->tab->doc;
    [doc->history setGroupsByEvent:NO];
    [doc->history beginUndoGrouping];
    [app->tab edit:NSMakeRange(0, [doc->buffer length]) with:@"V2 saved in Editor\n"];
    [doc->history endUndoGrouping];
    [app modified];
    [app showSelection];
    assert([app save:app->tab as:NO]);
    assert([[LEBuffer openPath:docPath error:NULL] isEqual:@"V2 saved in Editor\n"]);

    // Verify header document menu on a saved file enables all three required actions
    // and Reveal in Files never corrupts Auto Save preferences.
    [Preferences removeObjectForKey:@"Auto Save"];
    NSMenu *docMenu = [app->window lumenDocumentMenu];
    NSMenuItem *vhItem = [docMenu itemWithTitle:@"Version History…"];
    NSMenuItem *copyItem = [docMenu itemWithTitle:@"Save a Copy…"];
    NSMenuItem *revealItem = [docMenu itemWithTitle:@"Reveal in Files"];
    assert(vhItem && [vhItem isEnabled]);
    assert(copyItem && [copyItem isEnabled]);
    assert(revealItem && [revealItem isEnabled]);
    [[revealItem target] performSelector:[revealItem action] withObject:revealItem];
    assert([[NSString stringWithContentsOfFile:revealLog encoding:NSUTF8StringEncoding error:NULL]
            isEqual:[docPath stringByResolvingSymlinksInPath]]);
    assert(![Preferences objectForKey:@"Auto Save"]);

    // Multi-tab header button context menu includes the same actions.
    assert([app->strip->tabButtons count] >= 2);
    NSView *tabBtn = [app->strip->tabButtons lastObject];
    NSMenu *tabMenu = [tabBtn menuForEvent:nil];
    assert([tabMenu itemWithTitle:@"Version History…"]);
    assert([tabMenu itemWithTitle:@"Save a Copy…"]);
    assert([[tabMenu itemWithTitle:@"Reveal in Files"] isEnabled]);

    // Simulate an external Assistant edit in File History + a later unchanged hourly snapshot,
    // plus an external change on disk followed by checkDisk reload.
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    makeSnapshot(histDir, @"20261229-120000-assistant", now + 10, @"assistant",
                 nil, @"Documents/Notes.md", @"V3 edited by Assistant\n");
    makeSnapshot(histDir, @"20261229-130000-hourly", now + 3610, @"hourly",
                 @"Saved automatically", @"Documents/Notes.md", @"V3 edited by Assistant\n");
    makeSnapshot(histDir, @"20261229-140000-hourly", now + 7210, @"hourly",
                 @"Saved automatically", @"Documents/Notes.md", @"V2 saved in Editor\n");

    assert([@"V4 external disk edit\n" writeToFile:docPath atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    [doc->history beginUndoGrouping];
    [app checkDisk];
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:5];
    while (![doc->buffer isEqual:@"V4 external disk edit\n"] && [limit timeIntervalSinceNow] > 0)
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    [doc->history endUndoGrouping];
    assert([doc->buffer isEqual:@"V4 external disk edit\n"]);

    // Open Version History via header document menu action.
    [[vhItem target] performSelector:[vhItem action] withObject:vhItem];
    assert(app->comparison != nil);
    assert(![Preferences objectForKey:@"Auto Save"]);

    // Newest-first:
    // 0: hourly V2 (t+7210, distinct from V3 so kept)
    // 1: assistant V3 (t+10, duplicate hourly V3 at t+3610 removed!)
    // 2: Before Save V1 (now, bound app key survives external reload!)
    assert([app->reviewed count] == 3);
    assert([[[app->reviewed objectAtIndex:0] objectForKey:@"reason"] isEqual:@"File History · Saved automatically"]);
    assert([[[app->reviewed objectAtIndex:1] objectForKey:@"id"] isEqual:@"history:20261229-120000-assistant"]);
    assert([[[app->reviewed objectAtIndex:1] objectForKey:@"reason"] isEqual:@"File History · Before Assistant edit"]);
    assert([[[app->reviewed objectAtIndex:2] objectForKey:@"reason"] isEqual:@"Before Save"]);

    NSString *assistantID = [[app->reviewed objectAtIndex:1] objectForKey:@"id"];
    assert([[app comparisonText:assistantID] isEqual:@"V3 edited by Assistant\n"]);
    // Previewing leaves disk untouched.
    assert([[LEBuffer openPath:docPath error:NULL] isEqual:@"V4 external disk edit\n"]);

    // Restore the external Assistant snapshot -> preserves V4, marks dirty, disk untouched, Ctrl+Z undoes.
    [app comparisonCommand:@"Restore This Version" version:assistantID];
    assert(!app->comparison);
    assert([doc->buffer isEqual:@"V3 edited by Assistant\n"]);
    assert(doc->dirty && doc->requiresSave);
    assert([[LEBuffer openPath:docPath error:NULL] isEqual:@"V4 external disk edit\n"]);

    [app command:@"Undo"];
    assert([doc->buffer isEqual:@"V4 external disk edit\n"]);

    unsetenv("LUMEN_TEST_REVEAL_FILE");
    unsetenv("LUMEN_HISTORY_DIR");
    unsetenv("LUMEN_HISTORY_SOURCE");
    assert([fm removeItemAtPath:dir error:NULL]);
    puts("Editor unified version history, deduplication, header menu, Reveal in Files and undoable restore passed");
    [pool drain];
    return 0;
}
