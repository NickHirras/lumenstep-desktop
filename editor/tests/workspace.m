// SPDX-License-Identifier: GPL-2.0-or-later
#import "LEEditor.h"
#include <assert.h>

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
int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
    LEEditor *app = [LEEditor new];
    app->session = [[LESession alloc] initAt:dir];
    app->versions = [[LMVersions alloc] initAt:[dir stringByAppendingPathComponent:@"Versions"]];
    [app build];
    NSString *path = [dir stringByAppendingPathComponent:@"Lakes.txt"];
    NSString *original = @"Lake Erie\nLake Superior\n";
    assert([original writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    [app open:path];
    LETab *first = app->tab;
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
    assert([[LEBuffer openPath:path error:NULL] isEqual:original]);
    [app->versions release];
    app->versions = working;
    assert([app save:first as:NO]);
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
