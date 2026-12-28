// SPDX-License-Identifier: GPL-2.0-or-later
#import "LEEditor.h"
#import "../../kit/LumenRecents.h"
#include <assert.h>
#include "open.h"

@interface FailingStore : LMVersions
@end
@implementation FailingStore
- (BOOL)bindKey:(NSString *)key toPath:(NSString *)path fingerprint:(NSString *)stamp error:(NSString **)error {
    if (error) *error = @"Private storage full";
    return NO;
}
@end

static void replace(LEEditor *editor, NSRange range, NSString *value) {
    LETab *view = editor->tab;
    [view->doc->history beginUndoGrouping];
    [view edit:range with:value];
    [view->doc->history endUndoGrouping];
    [editor modified];
    [editor showSelection];
}

static NSDictionary *recentApps(NSString *path) {
    for (NSDictionary *item in LMRecentItems())
        if ([[item objectForKey:@"path"] isEqual:path]) return [item objectForKey:@"apps"];
    return nil;
}

static BOOL until(BOOL (*done)(LEEditor *), LEEditor *app) {
    for (int i = 0; i < 200 && !done(app); i++)
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.02]];
    return done(app);
}
static BOOL followed(LEEditor *app) { return [app->tab->doc->buffer isEqual:@"From elsewhere\n"]; }
static BOOL noticed(LEEditor *app) { return app->tab->doc->saveError != nil; }
static BOOL recovered(LEEditor *app) { return !app->root->recoveryError && !app->tab->doc->changed; }

@interface LEEditor (Comparison)
- (NSString *)comparisonText:(NSString *)identifier;
@end
static NSButton *buttonIn(NSView *view, NSString *title) {
    if ([view isKindOfClass:[NSButton class]] && [[(NSButton *)view title] isEqual:title] && ![view isHidden]) return (NSButton *)view;
    for (NSView *child in [view subviews]) {
        NSButton *found = buttonIn(child, title);
        if (found) return found;
    }
    return nil;
}
static void answer(LEEditor *app, NSString *title) {
    LMReview *sheet = [LMReview activeIn:app->window];
    assert(sheet);
    if (!title) [sheet cancel:nil];
    else { NSButton *button = buttonIn(sheet, title); assert(button); [button performClick:nil]; }
    assert(![LMReview activeIn:app->window]);
}
static BOOL reads(NSString *path, NSString *value) { return [[LEBuffer openPath:path error:NULL] isEqual:value]; }

// Another app changed the file while there was unsaved text here. Both are kept until the person chooses.
static void checkBothChanged(LEEditor *app, NSString *dir) {
    NSString *path = [dir stringByAppendingPathComponent:@"Trip.txt"], *beside = [dir stringByAppendingPathComponent:@"Trip (2).txt"];
    NSString *third = [dir stringByAppendingPathComponent:@"Trip (3).txt"];
    assert([@"Start\n" writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    openFile(app, path);
    LEDocument *doc = app->tab->doc;
    [doc->history setGroupsByEvent:NO];
    replace(app, NSMakeRange(0,0), @"Mine ");
    assert([@"Theirs\n" writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    // Said as soon as the window is used again, and never saved by itself.
    [app checkDisk];
    assert(until(noticed, app) && [doc->saveError isEqual:LEChangedOnDisk]);
    assert(![app autoSave:app->tab] && reads(path, @"Theirs\n") && ![LMReview activeIn:app->window]);
    // Cancel leaves everything as it was.
    [app command:@"Save"];
    answer(app, nil);
    assert(doc->dirty && reads(path, @"Theirs\n") && [doc->buffer isEqual:@"Mine Start\n"]);
    // Review Changes shows the other text beside this one.
    [app command:@"Save"];
    answer(app, @"Review Changes");
    assert(app->comparison && [[[app->reviewed firstObject] objectForKey:@"reason"] isEqual:@"From another app"]);
    assert([[app comparisonText:[[app->reviewed firstObject] objectForKey:@"id"]] isEqual:@"Theirs\n"]);
    [app endHistory];
    // Keep Both never takes a name that is in use, even one taken while the question was open.
    [app command:@"Save"];
    assert([@"Someone else" writeToFile:beside atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    answer(app, @"Keep Both");
    assert(!doc->dirty && !doc->saveError && [doc->path isEqual:third]);
    assert(reads(path, @"Theirs\n") && reads(third, @"Mine Start\n") && reads(beside, @"Someone else"));
    // Replace puts this text in the file, and the other one stays in the history.
    replace(app, NSMakeRange(0,0), @"Still ");
    assert([@"Theirs again\n" writeToFile:third atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    [app command:@"Save"];
    answer(app, @"Replace");
    assert(!doc->dirty && reads(third, @"Still Mine Start\n"));
    NSString *newest = [[[app->root->versions versionsFor:doc->versionKey error:NULL] firstObject] objectForKey:@"id"];
    assert([[app comparisonText:newest] isEqual:@"Theirs again\n"]);
    [app closeTab];
}

// The file changes, goes away or cannot be recorded while the person is elsewhere.
static void checkOthers(LEEditor *app, NSString *dir) {
    NSString *path = [dir stringByAppendingPathComponent:@"Shared.txt"];
    assert([@"Mine\n" writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    openFile(app, path);
    LEDocument *doc = app->tab->doc;
    assert([doc->path isEqual:path]);
    [doc->history setGroupsByEvent:NO];
    [doc->history beginUndoGrouping];
    assert([@"From elsewhere\n" writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    [app checkDisk];
    assert(until(followed, app) && !doc->dirty && [[app->text string] isEqual:@"From elsewhere\n"]);
    [doc->history endUndoGrouping];
    replace(app, NSMakeRange(0,0), @"Now ");
    assert([app save:app->tab as:NO]);

    // What this window changed is never replaced by what is on the disk.
    replace(app, NSMakeRange(0,0), @"And ");
    assert([@"Again\n" writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    [app checkDisk];
    assert(until(noticed, app) && [doc->saveError isEqual:LEChangedOnDisk]);
    assert([doc->buffer isEqual:@"And Now From elsewhere\n"]);
    NSString *error = nil;
    assert(![app prepareSave:app->tab file:path chosen:NO automatic:NO error:&error] && [error isEqual:LEChangedOnDisk]);
    // Choosing the same file in the panel, and Replace there, does replace it. The other text is kept as a version.
    NSString *key = [app prepareSave:app->tab file:path chosen:YES automatic:NO error:&error];
    assert(key && [doc->buffer savePath:path error:&error]);
    assert([[LEBuffer openPath:path error:NULL] isEqual:doc->buffer]);
    assert([[[[app->root->versions versionsFor:key error:NULL] firstObject] objectForKey:@"reason"] isEqual:@"Before Save"]);
    doc->dirty = doc->changed = NO;
    [doc->saveError release];
    doc->saveError = nil;

    // Removed: this window has the only copy left, so closing it asks.
    assert(!unlink([path fileSystemRepresentation]));
    [app checkDisk];
    assert(until(noticed, app) && doc->dirty && [doc->saveError isEqual:LEMissingOnDisk]);

    // Drafts could not be kept for a while. They are again without being asked.
    app->root->recoveryError = [@"full" copy];
    doc->changed = YES;
    app->pending = YES;
    app->root->recoveryTried = [NSDate timeIntervalSinceReferenceDate] - 60;
    [app->root performSelector:@selector(tick:) withObject:nil];
    assert(until(recovered, app));
    doc->dirty = NO;
    [app closeTab];
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    NSString *home = [[[NSProcessInfo processInfo] environment] objectForKey:@"HOME"];
    NSString *dir = [home stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
    LEEditor *app = [LEEditor new];
    app->session = [[LESession alloc] initAt:dir];
    app->writer = [NSOperationQueue new];
    [app->writer setMaxConcurrentOperationCount:1];
    app->versions = [[LMVersions alloc] initAt:[dir stringByAppendingPathComponent:@"Versions"]];
    NSString *path = [dir stringByAppendingPathComponent:@"Lakes.txt"];
    NSString *original = @"Lake Erie\nLake Superior\n";
    assert([original writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    [Preferences setObject:List(path) forKey:@"Recent"];
    [app build];
    assert(![Preferences objectForKey:@"Recent"] && !recentApps(path));
    openFile(app, path);
    LETab *first = app->tab;
    [app->recent update];
    assert([app->recent itemWithTitle:path] && [recentApps(path) objectForKey:@"Editor"]);
    LMRecentRecord(path, @"Preview");
    [app command:@"Clear Recent"];
    assert(![app->recent itemWithTitle:path] && app->tab == first);
    assert(![recentApps(path) objectForKey:@"Editor"] && [recentApps(path) objectForKey:@"Preview"]);
    // Mixed app entries (nil apps.Editor alongside NSNumber timestamps) must never raise during sort or key dispatch.
    NSString *otherPath = [dir stringByAppendingPathComponent:@"Other.txt"];
    NSString *olderPath = [dir stringByAppendingPathComponent:@"Older.txt"];
    assert([@"other" writeToFile:otherPath atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    assert([@"older" writeToFile:olderPath atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    assert(LMRecentRecord(olderPath, @"Editor"));
    usleep(20000);
    assert(LMRecentRecord(path, @"Editor"));
    assert(LMRecentRecord(otherPath, @"Files"));
    app->recentReloadTime = 0;
    [app->recent update];
    NSEvent *probeKey = [NSEvent keyEventWithType:NSKeyDown location:NSZeroPoint modifierFlags:0
        timestamp:0 windowNumber:[app->window windowNumber] context:nil
        characters:@"d" charactersIgnoringModifiers:@"d" isARepeat:NO keyCode:0];
    assert(![[NSApp mainMenu] performKeyEquivalent:probeKey]);
    assert([[app->recent itemArray] count] == 4); // path, olderPath, separator, Clear Recent
    assert([[[app->recent itemAtIndex:0] title] isEqual:path]);
    assert([[[app->recent itemAtIndex:1] title] isEqual:olderPath]);
    assert(![app->recent itemWithTitle:otherPath]);
    [app command:@"Clear Recent"];
    assert(![recentApps(path) objectForKey:@"Editor"] && ![recentApps(olderPath) objectForKey:@"Editor"]);
    assert([recentApps(otherPath) objectForKey:@"Files"]);
    LEDocument *doc = first->doc;
    [doc->history setGroupsByEvent:NO];
    first->selection = [original rangeOfString:@"Superior"];
    [app refresh];
    // This X11 fixture has no compositor extension.
    [app command:@"Open Beside"];
    LETab *second = app->tab;
    assert([app->tabs count] == 2 && first != second && first->doc == second->doc);
    assert(![first->viewID isEqual:second->viewID]);
    second->zoom = 150;
    [app command:@"Move Tab to New Window"];
    LEEditor *peer = [app->windows lastObject];
    assert(peer != app && peer->tab == second && app->tab == first);
    replace(peer,NSMakeRange(0,0),@"🌊 ");
    assert([[doc->buffer substringWithRange:first->selection] isEqual:@"Superior"]);
    assert([[app->text string] isEqual:doc->buffer] && first->zoom != second->zoom);
    [app command:@"Undo"];
    assert([[peer->text string] isEqual:original]);
    [peer command:@"Redo"];
    assert([doc->buffer hasPrefix:@"🌊 "]);
    assert([peer checkpoint]);
    NSArray *records = [NSArray arrayWithContentsOfFile:[dir stringByAppendingPathComponent:@"Session.plist"]];
    assert([records count] == 1 && [[[records firstObject] objectForKey:@"views"] count] == 2);
    NSUInteger active = 0;
    NSArray *views = [app->session restore:&active errors:[NSMutableArray array]];
    LETab *a = [views firstObject], *b = [views lastObject];
    assert(a->doc == b->doc && [a->doc->buffer isEqual:doc->buffer]);
    assert([a->viewID isEqual:first->viewID] && [b->viewID isEqual:second->viewID]);
    assert(![a->windowID isEqual:b->windowID] && b->zoom == 150);
    // A storage failure before publication keeps both copies.
    LMVersions *working = app->versions;
    app->versions = [[LMVersions alloc] initAt:path]; // a file cannot contain a private history
    assert(![app save:first as:NO] && doc->dirty && doc->saveError);
    assert(![recentApps(path) objectForKey:@"Editor"]);
    assert([[LEBuffer openPath:path error:NULL] isEqual:original]);
    [app->versions release];
    app->versions = working;
    assert([app save:first as:NO]);
    assert([recentApps(path) objectForKey:@"Editor"]);
    assert(!doc->dirty);
    NSString *saved = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
    NSString *key = [app->versions keyForPath:path fingerprint:doc->buffer.fingerprint error:NULL];
    assert([key isEqual:doc->versionKey]);
    [app showHistory];
    assert(app->comparison && [app->reviewed count] == 1);
    NSString *identifier = [[[app->reviewed firstObject] objectForKey:@"id"] copy];
    replace(peer,NSMakeRange(0,0),@"Draft ");
    [app comparisonCommand:@"Restore This Version" version:identifier];
    assert(app->comparison && [doc->buffer hasPrefix:@"Draft "]);
    [app comparisonCommand:@"Restore This Version" version:identifier];
    assert(!app->comparison && [doc->buffer isEqual:original] && doc->requiresSave && doc->dirty);
    assert([[peer->text string] isEqual:original] && ![peer autoSave:second]);
    assert([saved isEqual:[NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL]]);
    assert([[app->versions versionsFor:key error:NULL] count] == 2);
    [peer command:@"Undo"];
    assert([doc->buffer hasPrefix:@"Draft "]);
    [identifier release];
    [peer showHistory];
    [peer comparisonCommand:@"Clear History…" version:nil];
    LMReview *sheet = [LMReview activeIn:peer->window];
    assert(sheet);
    [sheet cancel:nil];
    [peer endHistory];
    assert([[app->versions versionsFor:key error:NULL] count] == 2);
    [app closeWindow];
    assert(![LMReview activeIn:app->window] && [app->windows count] == 1 && app->front == peer);
    [peer closeTab];
    assert([LMReview activeIn:peer->window]);
    [[LMReview activeIn:peer->window] cancel:nil];
    // Failed binding follows publication. Retry must never rewrite the file.
    app->versions = [[FailingStore alloc] initAt:[dir stringByAppendingPathComponent:@"Versions"]];
    assert(![peer save:second as:NO] && !doc->dirty && doc->pendingBinding && doc->saveError);
    NSString *stamp = [[doc->buffer.fingerprint copy] autorelease];
    NSArray *reopened = [app->session restore:&active errors:[NSMutableArray array]];
    LETab *unbound = [reopened firstObject];
    assert(unbound->doc->pendingBinding && [unbound->doc->versionKey isEqual:key]);
    [app->versions release];
    app->versions = working;
    assert([peer save:second as:NO]);
    assert(!doc->pendingBinding && !doc->saveError && [stamp isEqual:[[LEBuffer openPath:path error:NULL] fingerprint]]);
    NSString *autoPath = [dir stringByAppendingPathComponent:@"Auto.txt"];
    assert([original writeToFile:autoPath atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    openFile(peer, autoPath);
    assert([recentApps(autoPath) objectForKey:@"Editor"] && LMRecentForget(List(autoPath)));
    replace(peer, NSMakeRange(0,0), @"Automatically saved. ");
    assert([peer autoSave:peer->tab] && !recentApps(autoPath));
    // Another app gets the keyboard. In a LumenStep session only the theme says so.
    [Preferences setObject:@"On Window Blur / Close" forKey:@"Auto Save"];
    replace(peer, NSMakeRange(0,0), @"Kept on leaving. ");
    [peer->window makeKeyAndOrderFront:nil];
    [app keyboardMoved:[NSNotification notificationWithName:@"LumenKeyboardFocus"
        object:[NSNumber numberWithInteger:[peer->window windowNumber]]]];
    assert(peer->tab->doc->dirty);
    [app keyboardMoved:[NSNotification notificationWithName:@"LumenKeyboardFocus" object:[NSNumber numberWithInteger:0]]];
    assert(!peer->tab->doc->dirty);
    [Preferences removeObjectForKey:@"Auto Save"];
    [peer closeTab];
    assert(peer->tab == second);
    app->front = peer;
    checkOthers(peer, dir);
    checkBothChanged(peer, dir);
    assert(peer->tab == second);
    // A changed file must never get a previous object's history or its draft.
    assert([@"other" writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    replace(peer,NSMakeRange(0,0),@"New ");
    assert(![peer save:second as:NO] && doc->dirty && doc->saveError);
    assert([[LEBuffer openPath:path error:NULL] isEqual:@"other"]);
    // Closing the last window parks unsaved conflicted and scratch drafts without a modal.
    [peer command:@"New Tab"];
    replace(peer,NSMakeRange(0,0),@"Scratch note");
    [peer closeWindow];
    assert(!peer->window && ![app->windows count]);
    NSArray *parked = [app->session restore:&active errors:[NSMutableArray array]];
    assert([parked count] == 2 && active == 1);
    assert([((LETab *)[parked firstObject])->doc->buffer hasPrefix:@"New "]);
    assert([((LETab *)[parked lastObject])->doc->buffer isEqual:@"Scratch note"]);
    assert([[NSFileManager defaultManager] removeItemAtPath:dir error:NULL]);
    puts("Linked edits, undo, sessions, history, stale restore, final-view close and conflicts passed");
    [pool drain];
    return 0;
}
