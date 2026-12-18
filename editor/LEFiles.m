// SPDX-License-Identifier: GPL-2.0-or-later
#import "LEEditor.h"

static NSArray *arguments(void) {
    NSMutableArray *paths = [NSMutableArray array];
    NSArray *args = [[NSProcessInfo processInfo] arguments];
    BOOL literal = NO;
    for (NSUInteger i = 1; i < [args count]; i++) {
        NSString *arg = [args objectAtIndex:i];
        if (!literal && [arg isEqual:@"--"]) {
            literal = YES;
            continue;
        }
        if (!literal && [arg hasPrefix:@"-"]) {
            i++;
            continue;
        }
        if (![arg isAbsolutePath])
            arg = [[[NSFileManager defaultManager] currentDirectoryPath] stringByAppendingPathComponent:arg];
        [paths addObject:arg];
    }
    return paths;
}
@implementation LEEditor (Files)
// One in-flight snapshot at most. Edits during a write leave pending set.
// Save, Close and Quit drain that writer before committing the latest state.
- (void)finishWrite:(NSArray *)result {
    if ([[result firstObject] unsignedIntegerValue] != writeGeneration) return;
    writing = NO;
    if ([result count] == 3) {
        [recoveryError release];
        recoveryError = [[result lastObject] copy];
        pending = YES;
        [status arrange];
        NSAccessibilityPostNotificationWithUserInfo(text,NSAccessibilityAnnouncementRequestedNotification,
            [NSDictionary dictionaryWithObject:recoveryError forKey:NSAccessibilityAnnouncementKey]);
        return;
    }
    NSDictionary *snapshots = [result lastObject];
    for (LETab *item in tabs) {
        LETab *snapshot = [snapshots objectForKey:item->identity];
        if (snapshot) [item adoptCheckpoint:snapshot];
    }
}
- (void)writeSnapshot:(NSArray *)request {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSString *error = nil;
    NSArray *copies = [request objectAtIndex:1];
    BOOL ok = [session checkpoint:copies active:[copies objectAtIndex:[[request lastObject] unsignedIntegerValue]]
        error:&error];
    NSMutableDictionary *snapshots = [NSMutableDictionary dictionary];
    for (LETab *copy in copies) [snapshots setObject:copy forKey:copy->identity];
    NSArray *result = [NSArray arrayWithObjects:[request firstObject],snapshots,
        ok ? nil : (error ?: @"Draft storage unavailable"),nil];
    [self performSelectorOnMainThread:@selector(finishWrite:) withObject:result waitUntilDone:NO];
    [pool drain];
}
- (void)enqueueCheckpoint {
    if (writing || !tab) return;
    NSMutableArray *copies = [NSMutableArray array];
    for (LETab *item in tabs) [copies addObject:[item recoverySnapshot]];
    NSArray *request = List([NSNumber numberWithUnsignedInteger:++writeGeneration],copies,
        [NSNumber numberWithUnsignedInteger:[tabs indexOfObject:tab]]);
    NSInvocationOperation *work = [[NSInvocationOperation alloc] initWithTarget:self
        selector:@selector(writeSnapshot:) object:request];
    writing = YES;
    pending = NO;
    [writer addOperation:work];
    [work release];
}
- (void)drainWriter {
    ++writeGeneration;
    [writer waitUntilAllOperationsAreFinished];
    writing = NO;
}
- (BOOL)checkpoint {
    [self drainWriter];
    NSString *error = nil;
    [recoveryError release];
    recoveryError = nil;
    if (session && ![session checkpoint:tabs active:tab error:&error]) {
        recoveryError = [error ?: @"Draft storage unavailable" copy];
        [self message:error];
        return NO;
    }
    [status arrange];
    pending = NO;
    return YES;
}
- (void)tick:(NSTimer *)sender {
    if (saving || quitting) return;
    if (pending && !recoveryError) [self enqueueCheckpoint];
    if (closingTabs || [NSApp modalWindow]) return;
    for (NSArray *paths in [session requests]) {
        for (NSString *path in paths)
            [self open:path];
        [NSApp activateIgnoringOtherApps:YES];
        [window makeKeyAndOrderFront:nil];
    }
}
- (void)start {
    NSString *root = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask,
                                                          YES) firstObject];
    session = [[LESession alloc] initAt:[root stringByAppendingPathComponent:@"LumenEditor"]];
    if (!session)
        [NSException raise:@"Editor" format:@"Cannot create private recovery folder under %@", root];
    if ([session forward:arguments()]) {
        [NSApp terminate:nil];
        return;
    }
    writer = [NSOperationQueue new];
    [writer setMaxConcurrentOperationCount:1];
    [self build];
    [(LEWindow *)window restoreUtilityGeometry:[Preferences dictionaryForKey:@"EditorWindow"]];
    NSMutableArray *errors = [NSMutableArray array];
    NSUInteger index = 0;
    [tabs addObjectsFromArray:[session restore:&index errors:errors]];
    if ([tabs count]) [self activate:[tabs objectAtIndex:index]];
    for (NSString *file in arguments())
        [self open:file];
    NSString *welcome = [[NSUserDefaults standardUserDefaults] stringForKey:@"LumenWelcome"];
    if (!tab && [welcome isAbsolutePath]) [self open:welcome];
    if (!tab) [self command:@"New Tab"];
    [window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    if ([errors count])
        NSRunAlertPanel(@"Some tabs could not reopen", @"%@", @"OK", nil, nil,
                        [errors componentsJoinedByString:@"\n"]);
    [NSTimer scheduledTimerWithTimeInterval:LMTimeCheckpoint/1000.
                                     target:self
                                   selector:@selector(tick:)
                                   userInfo:nil
                                    repeats:YES];
}
- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    @try {
        [self start];
    } @catch (NSException *ex) {
        NSRunAlertPanel(@"Cannot start Editor", @"%@", @"Close", nil, nil, [ex reason]);
        exit(1);
    }
}
- (void)open:(NSString *)path {
    [self open:path encoding:nil];
}
- (void)open:(NSString *)path encoding:(NSString *)name {
    path = [path stringByResolvingSymlinksInPath];
    if ([[[path pathExtension] lowercaseString] isEqual:@"rtf"]) {
        NSRunAlertPanel(@"Rich text document", @"Preview this file in Files or use a rich-text editor.", @"OK", nil, nil);
        return;
    }
    for (LETab *t in tabs)
        if ([t->path isEqual:path]) {
            [self activate:t];
            return;
        }
    NSString *error = nil;
    LEBuffer *b = [LEBuffer openPath:path encoding:name error:&error];
    if (!b) {
        NSRunAlertPanel(@"Cannot open file", @"%@\n%@", @"OK", nil, nil, path, error);
        return;
    }
    LETab *t = [[[LETab alloc] initWithBuffer:b path:path] autorelease];
    [tabs insertObject:t atIndex:tab ? [tabs indexOfObject:tab]+1 : [tabs count]];
    [self activate:t];
    [self recents:path];
}
- (BOOL)save:(LETab *)target as:(BOOL)saveAs {
    if (saving) return NO;
    saving = YES;
    @try {
        NSString *file = target->path, *error = nil;
        if (saveAs || !file || [[[file pathExtension] lowercaseString] isEqual:@"rtf"]) {
            NSSavePanel *panel = [NSSavePanel savePanel];
            NSString *name = file ? [file lastPathComponent]
                                  : LEScratchFilename(target->buffer, target->language);
            if ([panel runModalForDirectory:[file stringByDeletingLastPathComponent] file:name] != NSOKButton)
                return NO;
            file = [[panel filename] stringByStandardizingPath];
            if ([[[file pathExtension] lowercaseString] isEqual:@"rtf"]) {
                NSRunAlertPanel(@"Cannot save rich text", @"Choose a plain text or Markdown filename.", @"OK", nil, nil);
                return NO;
            }
            file = [[[file stringByDeletingLastPathComponent] stringByResolvingSymlinksInPath]
                stringByAppendingPathComponent:[file lastPathComponent]];
            for (LETab *other in tabs)
                if (other != target && [other->path isEqual:file]) {
                    NSRunAlertPanel(@"File already open", @"Choose another name to protect the other tab.",
                                    @"OK", nil, nil);
                    return NO;
                }
        }
        LEBuffer *b = target->buffer;
        NSString *stamp = [[b.fingerprint retain] autorelease];
        if (![file isEqual:target->path]) b.fingerprint = nil;
        if (![b savePath:file error:&error]) {
            b.fingerprint = stamp;
            [target->saveError release];
            target->saveError = [(error ?: @"Could not save file") copy];
            if (![tabs containsObject:target]) [self message:F(@"Copy failed. %@",target->saveError)];
            else [self updateChrome];
            NSAccessibilityPostNotificationWithUserInfo(text,NSAccessibilityAnnouncementRequestedNotification,
                [NSDictionary dictionaryWithObject:F(@"Could not save %@. %@",[target title],target->saveError)
                                            forKey:NSAccessibilityAnnouncementKey]);
            return NO;
        }
        file = [file copy];
        [target->path release];
        target->path = file;
        [target->saveError release];
        target->saveError = nil;
        target->dirty = NO;
        [target->timer invalidate];
        target->timer = nil;
        [self recents:file];
        [strip arrange];
        if (target == tab) {
            [self refresh];
            [self message:@"Saved"];
        }
        pending = YES;
        [self checkpoint];
        return YES;
    } @finally {
        saving = NO;
    }
}
// Close commits the surviving set first. A failed checkpoint leaves the window intact.
- (void)removeTabs:(NSArray *)targets {
    NSMutableArray *keep = [NSMutableArray arrayWithArray:tabs];
    [keep removeObjectsInArray:targets];
    NSUInteger index = [tabs indexOfObject:tab];
    LETab *next = [keep containsObject:tab] ? tab :
        ([keep count] ? [keep objectAtIndex:MIN(index,[keep count]-1)] : nil);
    NSString *error = nil;
    [self drainWriter];
    if (session && ![session checkpoint:keep active:next error:&error]) {
        [recoveryError release];
        recoveryError = [error ?: @"Could not update recovery storage" copy];
        [status arrange];
        return;
    }
    for (LETab *item in targets) {
        [item->timer invalidate];
        item->timer = nil;
    }
    tab = nil;
    [tabs setArray:keep];
    [recoveryError release];
    recoveryError = nil;
    if (next) [self activate:next];
    else {
        closing = YES;
        [NSApp terminate:self];
    }
}
- (void)closeDecision:(LMReview *)sheet {
    NSArray *targets = [closingTabs autorelease];
    closingTabs = nil;
    if (![sheet choseSave] && ![sheet confirmed]) {
        for (LETab *item in targets) [self scheduleSave:item];
        return;
    }
    for (LETab *item in targets) {
        if (![tabs containsObject:item]) return;
        if ([sheet choseSave] && item->dirty && ![self save:item as:item->saveError != nil]) {
            [self activate:item];
            return;
        }
    }
    [self removeTabs:targets];
}
- (void)requestClose:(NSArray *)targets {
    if (saving || quitting || ![targets count]) return;
    LMReview *active = [LMReview activeIn:window];
    if (active) { [active cancel:nil]; return; }
    if (busy) { [self message:@"Finish the current search before closing"]; return; }
    NSMutableArray *dirty = [NSMutableArray array];
    NSString *policy = [Preferences stringForKey:@"Auto Save"];
    for (LETab *item in targets) {
        if (!item->dirty) continue;
        if (item->path && !item->saveError && [policy length] && ![policy isEqual:@"Off"]
            && [self save:item as:NO]) continue;
        [dirty addObject:[self titleForTab:item]];
    }
    if (![dirty count]) { [self removeTabs:targets]; return; }
    BOOL many = [dirty count] > 1;
    closingTabs = [targets copy];
    LMReview *sheet = [LMReview presentIn:window header:LMHeaderClass() ? LMSizeHeader : 0
        title:many ? F(@"Save changes to %lu documents?",(unsigned long)[dirty count]) :
            F(@"Save changes to “%@”?",[dirty firstObject])
        explanation:many ? F(@"Discarding removes the unsaved changes in %@.",[dirty componentsJoinedByString:@", "]) :
            @"Discarding removes your unsaved changes and the recovery draft."
        confirm:@"Discard Changes" target:self action:@selector(closeDecision:)];
    if (sheet) [sheet offerSave:many ? @"Save All" : @"Save"];
    else { [closingTabs release]; closingTabs = nil; }
}
- (void)closeTab { if (tab) [self requestClose:List(tab)]; }
- (void)closeWindow { [self requestClose:tabs]; }
- (void)saveOnBlur {
    if ([[Preferences stringForKey:@"Auto Save"] isEqual:@"On Window Blur / Close"])
        for (LETab *t in tabs)
            if (t->path && t->dirty && !t->saveError) [self save:t as:NO];
}
- (void)windowDidResignKey:(NSNotification *)note {
    if (!tab || saving || quitting || closingTabs) return;
    [self focusLost];
    [self saveOnBlur];
    [self checkpoint];
}
- (BOOL)windowShouldClose:(id)sender {
    [self closeWindow];
    return NO;
}
- (NSApplicationTerminateReply)applicationShouldTerminate:(id)sender {
    if (!tabs) return NSTerminateNow;
    if (saving || quitting || closingTabs || busy) return NSTerminateCancel;
    [Preferences setObject:[(LEWindow *)window utilityGeometry] forKey:@"EditorWindow"];
    if (closing) return NSTerminateNow;
    quitting = YES;
    [self saveOnBlur];
    if (![self checkpoint]) {
        quitting = NO;
        return NSTerminateCancel;
    }
    return NSTerminateNow;
}
@end
