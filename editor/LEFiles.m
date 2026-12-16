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
- (BOOL)checkpoint {
    NSString *error = nil;
    if (![session checkpoint:tabs active:tab error:&error]) {
        [self message:error];
        return NO;
    }
    pending = NO;
    return YES;
}
- (void)tick:(NSTimer *)sender {
    if (saving || quitting || [NSApp modalWindow]) return;
    if (pending) [self checkpoint];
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
    [self build];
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
    [NSTimer scheduledTimerWithTimeInterval:.75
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
    [tabs addObject:t];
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
            NSString *name = file                                     ? [file lastPathComponent]
                             : [target->language isEqual:@"Markdown"] ? @"Untitled.md"
                                                                      : @"Untitled.txt";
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
            NSRunAlertPanel(@"Changes were not saved", @"%@\n%@\nUse Save As to keep a separate copy.", @"OK",
                            nil, nil, file, error);
            return NO;
        }
        file = [file copy];
        [target->path release];
        target->path = file;
        target->dirty = NO;
        [target->timer invalidate];
        target->timer = nil;
        [self recents:file];
        [strip setNeedsDisplay:YES];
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
- (BOOL)confirm:(LETab *)t closingTab:(BOOL)closingTab {
    if (!t->dirty) return YES;
    NSString *policy = [Preferences stringForKey:@"Auto Save"];
    if (t->path && [policy length] && ![policy isEqual:@"Off"]) {
        if ([self save:t as:NO]) return YES;
        NSInteger choice = NSRunAlertPanel(@"Keep unsaved changes?", @"%@", @"Save As…", @"Cancel",
                                           closingTab ? @"Discard" : @"Keep Draft", [t title]);
        return choice == NSAlertDefaultReturn ? [self save:t as:YES] : choice == NSAlertOtherReturn;
    }
    if (!closingTab && !t->path) return YES;
    NSInteger answer = NSRunAlertPanel(@"Save changes?", @"%@", @"Save", @"Cancel",
                                       closingTab ? @"Discard" : @"Keep Draft", [t title]);
    if (answer == NSAlertDefaultReturn) return [self save:t as:NO];
    return answer == NSAlertOtherReturn;
}
- (void)closeTab {
    if (![self confirm:tab closingTab:YES]) return;
    NSUInteger i = [tabs indexOfObject:tab];
    LETab *old = [[tab retain] autorelease];
    [old->timer invalidate];
    old->timer = nil;
    [tabs removeObjectAtIndex:i];
    tab = nil;
    BOOL last = ![tabs count];
    if (!last)
        [self activate:[tabs objectAtIndex:MIN(i, [tabs count] - 1)]];
    else
        [self command:@"New Tab"];
    if (![self checkpoint]) {
        if (last) {
            tab = nil;
            [tabs removeAllObjects];
            i = 0;
        }
        [tabs insertObject:old atIndex:i];
        [self activate:old];
        NSRunAlertPanel(@"Could not close tab", @"Recovery storage is unavailable.", @"OK", nil, nil);
    }
}
- (void)windowDidResignKey:(NSNotification *)note {
    if (!tab || saving || quitting) return;
    [self focusLost];
    if ([[Preferences stringForKey:@"Auto Save"] isEqual:@"On Window Blur / Close"])
        for (LETab *t in tabs)
            if (t->path && t->dirty) [self save:t as:NO];
    [self checkpoint];
}
- (BOOL)windowShouldClose:(id)sender {
    [NSApp terminate:nil];
    return NO;
}
- (NSApplicationTerminateReply)applicationShouldTerminate:(id)sender {
    if (!tabs) return NSTerminateNow;
    if (saving || quitting) return NSTerminateCancel;
    quitting = YES;
    for (LETab *t in tabs)
        if (![self confirm:t closingTab:NO]) {
            quitting = NO;
            return NSTerminateCancel;
        }
    if (![self checkpoint]) {
        NSRunAlertPanel(@"Cannot preserve drafts", @"Save your documents or free space before quitting.",
                        @"OK", nil, nil);
        quitting = NO;
        return NSTerminateCancel;
    }
    return NSTerminateNow;
}
@end
