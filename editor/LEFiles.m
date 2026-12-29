// SPDX-License-Identifier: GPL-2.0-or-later
#import "LEEditor.h"
#import "../kit/LumenPrivate.h"

static NSString *const LEDraftsUnavailable = @"Editor can’t keep drafts right now. Save your work yourself.";

static NSString *const LERichText = @"This document has fonts and styles that Editor would lose. Look at it in Files, or open it in a word processor.";

@interface LEEditor (FileOpening)
- (void)open:(NSString *)path encoding:(NSString *)name recordRecent:(BOOL)recordRecent;
- (void)open:(NSString *)path encoding:(NSString *)name recordRecent:(BOOL)recordRecent line:(NSInteger)line;
- (void)open:(NSString *)path how:(NSDictionary *)how;
- (void)showLine:(NSDictionary *)how of:(LETab *)shown;
- (LETab *)tabShowing:(NSString *)path in:(LEEditor **)owner;
- (void)removeTabs:(NSArray *)targets;
- (void)checkDisk;
- (BOOL)save:(LETab *)target as:(BOOL)saveAs into:(NSString *)chosen automatic:(BOOL)automatic;
- (void)askWhatToKeep:(LETab *)target;
@end
@interface LEEditor (VersionsReview)
- (void)reviewOtherVersion;
@end

// Everything that touches the file, on a reader thread. A document may be on
// a drive that answers late or never, and the window must not wait for it.
// context: "encoding" when the person chose one, "guarded" for a file that Assistant
// hands over, which is not to come from where sign-ins and keys are kept.
static id LEReadDocument(NSString *path, id context, LMDiskAsk *ask) {
    NSString *resolved = nil, *from = nil, *error = nil;
    int held = -1;
    if ([[context objectForKey:@"guarded"] boolValue]) {
        held = LMHoldPlace(path, &resolved);
        if (held < 0) {
            [ask fail:errno reason:nil];
            return nil;
        }
        if (LMPlaceIsPrivate(path) || LMPlaceIsPrivate(resolved)) {
            close(held);
            [ask fail:EACCES reason:LMPrivateRefusal(path, resolved)];
            return nil;
        }
        from = LMHeldPath(held);
    } else from = resolved = [path stringByResolvingSymlinksInPath];
    if ([[[resolved pathExtension] lowercaseString] isEqual:@"rtf"]) {
        if (held >= 0) close(held);
        [ask fail:EINVAL reason:LERichText];
        return nil;
    }
    errno = 0;
    LEBuffer *buffer = [LEBuffer openPath:from encoding:[context objectForKey:@"encoding"] error:&error];
    int code = errno;
    if (held >= 0) close(held);
    if (!buffer) {
        // What the disk said is put in a person's words by the kit. What
        // Editor found in the file is Editor's to say.
        BOOL disk = code && [error isEqual:[NSString stringWithUTF8String:strerror(code)]];
        [ask fail:code ?: EINVAL reason:disk ? nil : error];
        return nil;
    }
    return [NSDictionary dictionaryWithObjectsAndKeys:buffer, @"buffer", resolved, @"path", nil];
}

// What is on the disk under this name now: its fingerprint, "" when it is
// gone, or nil when nobody can say.
static id LEReadStamp(NSString *path, id context, LMDiskAsk *ask) {
    NSString *stamp = [LEBuffer fingerprintOfPath:path];
    if (stamp || errno == ENOENT || errno == ENOTDIR) return stamp ?: @"";
    [ask fail:errno reason:nil];
    return nil;
}

static NSString *LEDecodeLocalPath(NSString *entry) {
    if (![entry isKindOfClass:[NSString class]] || ![entry length]) return nil;
    if ([entry rangeOfString:@"file://" options:NSCaseInsensitiveSearch | NSAnchoredSearch].location != NSNotFound) {
        NSURL *url = [NSURL URLWithString:entry];
        if ([url isFileURL]) {
            NSString *host = [url host];
            if ([host length] && [host caseInsensitiveCompare:@"localhost"] != NSOrderedSame) return nil;
            NSString *path = [url path];
            return [path isAbsolutePath] ? path : nil;
        }
        NSString *rest = [entry substringFromIndex:7];
        if ([rest rangeOfString:@"localhost/" options:NSCaseInsensitiveSearch | NSAnchoredSearch].location != NSNotFound) {
            rest = [rest substringFromIndex:9];
        } else if (![rest hasPrefix:@"/"]) {
            return nil;
        }
        NSString *decoded = [rest stringByReplacingPercentEscapesUsingEncoding:NSUTF8StringEncoding];
        return [decoded isAbsolutePath] ? decoded : nil;
    }
    if ([entry rangeOfString:@"://"].location != NSNotFound) return nil;
    if (![entry isAbsolutePath]) {
        NSString *caller = [[[NSProcessInfo processInfo] environment] objectForKey:@"LUMEN_CALLER_PWD"];
        NSString *base = [caller isAbsolutePath] ? caller : [[NSFileManager defaultManager] currentDirectoryPath];
        return [[base stringByAppendingPathComponent:entry] stringByStandardizingPath];
    }
    return entry;
}

static BOOL LEIsTwoArgFlag(NSString *arg) {
    return [arg hasPrefix:@"-GS"] || [arg hasPrefix:@"-NS"] ||
           [arg hasPrefix:@"-Lumen"] || [arg isEqual:@"-Auto Save"] ||
           [arg isEqual:@"-Delay"];
}

static NSArray *arguments(BOOL *recordRecent, BOOL *guarded) {
    NSMutableArray *paths = [NSMutableArray array];
    NSArray *args = [[NSProcessInfo processInfo] arguments];
    BOOL literal = NO;
    for (NSUInteger i = 1; i < [args count]; i++) {
        NSString *arg = [args objectAtIndex:i];
        if (!literal && [arg isEqual:@"--"]) {
            literal = YES;
            continue;
        }
        if (!literal && [arg isEqual:@"-LumenNoRecent"] && i + 1 < [args count]) {
            *recordRecent = ![[[args objectAtIndex:++i] uppercaseString] isEqual:@"YES"];
            continue;
        }
        if (!literal && [arg isEqual:@"-LumenGuarded"] && i + 1 < [args count]) {
            *guarded = [[[args objectAtIndex:++i] uppercaseString] isEqual:@"YES"];
            continue;
        }
        if (!literal && [arg hasPrefix:@"-"]) {
            if (LEIsTwoArgFlag(arg) && i + 1 < [args count]) i++;
            continue;
        }
        NSString *path = LEDecodeLocalPath(arg);
        if ([path length]) [paths addObject:path];
    }
    return paths;
}
static BOOL LEHasSessionContent(NSArray *items) {
    for (LETab *item in items)
        if (item->doc->path || item->doc->dirty || [item->doc->buffer length] || item->doc->pendingBinding)
            return YES;
    return NO;
}
@implementation LEEditor (Files)
// One in-flight snapshot at most. Edits during a write leave pending set.
// Save, Close and Quit drain that writer before committing the latest state.
- (void)finishWrite:(NSArray *)result {
    if ([[result firstObject] unsignedIntegerValue] != writeGeneration) return;
    writing = NO;
    BOOL failed = [result count] == 3;
    BOOL news = failed ? ![recoveryError isEqual:[result lastObject]] : recoveryError != nil;
    [recoveryError release];
    recoveryError = failed ? [[result lastObject] copy] : nil;
    if (news) for (LEEditor *peer in windows) [peer->status arrange];
    if (failed) {
        if (!front) return;
        front->pending = YES;
        if (news) NSAccessibilityPostNotificationWithUserInfo(front->text,NSAccessibilityAnnouncementRequestedNotification,
            [NSDictionary dictionaryWithObject:recoveryError forKey:NSAccessibilityAnnouncementKey]);
        return;
    }
    NSDictionary *snapshots = [result lastObject];
    for (LETab *item in [self allTabs]) {
        LETab *snapshot = [snapshots objectForKey:item->doc->identity];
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
    for (LETab *copy in copies) [snapshots setObject:copy forKey:copy->doc->identity];
    NSArray *result = [NSArray arrayWithObjects:[request firstObject],snapshots,
        ok ? nil : (error ?: LEDraftsUnavailable),nil];
    [self performSelectorOnMainThread:@selector(finishWrite:) withObject:result waitUntilDone:NO];
    [pool drain];
}
- (void)enqueueCheckpoint {
    if (writing || !front || !front->tab) return;
    NSArray *items = [self allTabs];
    if (!LEHasSessionContent(items)) {
        for (LEEditor *peer in windows) peer->pending = NO;
        return;
    }
    NSMutableDictionary *models = [NSMutableDictionary dictionary];
    NSMutableArray *copies = [NSMutableArray array];
    for (LETab *item in items) {
        LETab *copy = [item recoverySnapshotSharing:[models objectForKey:item->doc->identity]];
        [models setObject:copy->doc forKey:item->doc->identity];
        [copies addObject:copy];
    }
    NSArray *request = List([NSNumber numberWithUnsignedInteger:++writeGeneration],copies,
        [NSNumber numberWithUnsignedInteger:[items indexOfObject:front->tab]]);
    NSInvocationOperation *work = [[NSInvocationOperation alloc] initWithTarget:self
        selector:@selector(writeSnapshot:) object:request];
    writing = YES;
    recoveryTried = [NSDate timeIntervalSinceReferenceDate];
    for (LEEditor *peer in windows) peer->pending = NO;
    [writer addOperation:work];
    [work release];
}
- (void)drainWriter {
    ++writeGeneration;
    [writer waitUntilAllOperationsAreFinished];
    writing = NO;
}
- (BOOL)checkpoint {
    if (root != self) return [root checkpoint];
    if (!front) return YES;
    [self drainWriter];
    NSString *error = nil;
    [recoveryError release];
    recoveryError = nil;
    NSArray *items = [self allTabs];
    BOOL keep = LEHasSessionContent(items);
    if (session && ![session checkpoint:keep ? items : [NSArray array]
                                 active:keep ? front->tab : nil error:&error]) {
        recoveryError = [error ?: LEDraftsUnavailable copy];
        [front message:error];
        return NO;
    }
    for (LEEditor *peer in windows) { peer->pending = NO; [peer->status arrange]; }
    return YES;
}
- (void)tick:(NSTimer *)sender {
    if (quitting || !front || [NSApp modalWindow]) return;
    for (LEEditor *peer in windows)
        // A full disk may have room again. Until it does, ask now and then.
        if (peer->pending && (!recoveryError || [NSDate timeIntervalSinceReferenceDate] - recoveryTried > 15)) {
            [self enqueueCheckpoint];
            break;
        }
    if (front->comparison || [LMReview activeIn:front->window] || [LMPrintSheet activeIn:front->window]) return;
    for (NSDictionary *request in [session requests]) {
        for (NSString *path in [request objectForKey:@"paths"]) [front open:path how:request];
        [NSApp activateIgnoringOtherApps:YES];
        [front->window makeKeyAndOrderFront:nil];
    }
}
- (void)start {
    NSString *support = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask,
                                                          YES) firstObject];
    session = [[LESession alloc] initAt:[support stringByAppendingPathComponent:@"LumenEditor"]];
    if (!session)
        [NSException raise:@"Editor" format:@"Editor keeps your drafts in “%@”, and that folder could not be used. Check that there is space left and that it can be changed.", support];
    BOOL recordRecent = YES, guarded = NO;
    NSArray *paths = arguments(&recordRecent, &guarded);
    NSInteger startupLine = [[NSUserDefaults standardUserDefaults] integerForKey:@"LumenLine"];
    if ([session forward:paths recordRecent:recordRecent line:startupLine guarded:guarded]) {
        [NSApp terminate:nil];
        return;
    }
    versions = [[LMVersions alloc] initAt:[support stringByAppendingPathComponent:@"LumenEditor/Versions"]];
    writer = [NSOperationQueue new];
    [writer setMaxConcurrentOperationCount:1];
    [self build];
    [(LEWindow *)window restoreUtilityGeometry:[Preferences dictionaryForKey:@"EditorWindow"]];
    NSMutableArray *errors = [NSMutableArray array];
    NSUInteger index = 0;
    NSArray *restored = [session restore:&index errors:errors];
    [self restoreWindows:restored active:index];
    // Last time's documents on a drive, a disc, a share or an account are read
    // now that there is a window to say so in, and to stop them from.
    for (NSDictionary *record in [session late])
        [front open:[record objectForKey:@"path"]
           encoding:[record objectForKey:@"diskEncoding"] ?: [record objectForKey:@"encoding"] recordRecent:NO line:0];
    for (NSString *file in paths)
        [front open:file how:[NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:recordRecent], @"recent",
            [NSNumber numberWithInteger:file == [paths lastObject] ? startupLine : 0], @"line", [NSNumber numberWithBool:guarded], @"guarded", nil]];
    NSString *welcome = [[NSUserDefaults standardUserDefaults] stringForKey:@"LumenWelcome"];
    if (!tab && [welcome isAbsolutePath]) [self open:welcome encoding:nil recordRecent:NO];
    if (!tab) {
        [self command:@"New Tab"];
        // A document that is late takes this tab's place when it comes.
        if ([[LMLoad loadsIn:front->window] count] && front->tab && !front->tab->doc->path)
            front->placeholder = front->tab;
    }
    [front->window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    if ([errors count])
        NSRunAlertPanel(@"Some documents could not be opened again", @"%@", @"OK", nil, nil,
                        [errors componentsJoinedByString:@"\n"]);
    [NSTimer scheduledTimerWithTimeInterval:LMTimeCheckpoint/1000.
                                     target:self
                                   selector:@selector(tick:)
                                   userInfo:nil
                                    repeats:YES];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(keyboardMoved:)
                                                 name:@"LumenKeyboardFocus" object:nil];
    [[LMLifetime shared] handleTerminationOnMainThread];
}
// In a LumenStep session AppKit keeps the window key when a person goes to another app. The theme says so instead.
- (void)keyboardMoved:(NSNotification *)note {
    if ([[note object] integerValue]) return;
    for (LEEditor *peer in windows)
        if ([peer->window isKeyWindow]) [peer windowDidResignKey:note];
}
- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    @try {
        [self start];
    } @catch (NSException *ex) {
        NSRunAlertPanel(@"Editor could not start", @"%@", @"Close", nil, nil, [ex reason]);
        exit(1);
    }
}
- (LEEditor *)openTargetWindow {
    if (!front || quitting) return nil;
    if (!front->comparison && ![LMReview activeIn:front->window] && ![LMPrintSheet activeIn:front->window]) return front;
    for (LEEditor *peer in windows) {
        if (!peer->comparison && ![LMReview activeIn:peer->window] && ![LMPrintSheet activeIn:peer->window]) return peer;
    }
    return nil;
}
- (BOOL)lumenActivateWithOptions:(NSDictionary *)options {
    (void)options;
    LEEditor *target = front ?: [windows firstObject];
    if (!target || !target->window) return NO;
    if ([target->window isMiniaturized]) [target->window deminiaturize:nil];
    [target->window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    return YES;
}
- (NSDictionary *)lumenMCPContext {
    LEEditor *hub = root ?: self;
    LEEditor *activeWin = hub->front ?: [hub->windows firstObject];
    NSMutableArray *tabRows = [NSMutableArray array];
    for (LEEditor *peer in hub->windows) {
        for (LETab *t in peer->tabs) {
            BOOL isActive = (peer == activeWin && t == peer->tab);
            NSString *full = (NSString *)t->doc->buffer ?: @"";
            NSUInteger len = [full length];
            NSRange sel = t->selection;
            if (sel.location > len) sel = NSMakeRange(len, 0);
            else if (NSMaxRange(sel) > len) sel.length = len - sel.location;
            NSString *selText = @"";
            if (sel.length > 0) {
                NSRange boundedSel = NSMakeRange(sel.location, MIN(sel.length, (NSUInteger)4000));
                selText = [full substringWithRange:boundedSel];
            }
            NSMutableDictionary *entry = [NSMutableDictionary dictionaryWithObjectsAndKeys:
                (t->viewID ?: @""), @"tab_id",
                (peer->windowID ?: @""), @"window_id",
                ([t title] ?: @"Untitled"), @"title",
                (t->doc->path ?: @""), @"path",
                [NSNumber numberWithBool:t->doc->dirty], @"dirty",
                [NSNumber numberWithBool:isActive], @"active",
                [NSNumber numberWithUnsignedInteger:len], @"length",
                [NSNumber numberWithUnsignedInteger:sel.location], @"selection_location",
                [NSNumber numberWithUnsignedInteger:sel.length], @"selection_length",
                selText, @"selected_text",
                nil];
            if (isActive) {
                NSString *excerpt = len > 16000 ? [full substringToIndex:16000] : full;
                [entry setObject:excerpt forKey:@"content_excerpt"];
                [entry setObject:[NSNumber numberWithBool:(len > 16000)] forKey:@"truncated"];
            }
            [tabRows addObject:entry];
        }
    }
    return [NSDictionary dictionaryWithObjectsAndKeys:
        tabRows, @"tabs",
        [NSNumber numberWithUnsignedInteger:[hub->windows count]], @"window_count",
        nil];
}
- (NSDictionary *)lumenMCPPerform:(NSString *)op arguments:(NSDictionary *)args {
    LEEditor *hub = root ?: self;
    if (hub->quitting) {
        return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:NO], @"ok", @"Editor is quitting.", @"error", nil];
    }
    if ([op isEqualToString:@"read_tab"]) {
        NSString *wantId = [args objectForKey:@"tab_id"];
        NSString *wantPath = [args objectForKey:@"path"];
        LETab *found = nil;
        for (LEEditor *peer in hub->windows) {
            for (LETab *t in peer->tabs) {
                if (([wantId isKindOfClass:[NSString class]] && [wantId length] && [t->viewID isEqualToString:wantId]) ||
                    ([wantPath isKindOfClass:[NSString class]] && [wantPath length] && [t->doc->path isEqualToString:wantPath])) {
                    found = t;
                    break;
                }
            }
            if (found) break;
        }
        if (!found && hub->front) found = hub->front->tab;
        if (!found) {
            return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:NO], @"ok", @"No matching tab is open.", @"error", nil];
        }
        NSString *full = (NSString *)found->doc->buffer ?: @"";
        NSUInteger maxChars = 65536;
        NSString *body = [full length] > maxChars ? [full substringToIndex:maxChars] : full;
        return [NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:YES], @"ok",
            (found->viewID ?: @""), @"tab_id",
            ([found title] ?: @"Untitled"), @"title",
            (found->doc->path ?: @""), @"path",
            [NSNumber numberWithBool:found->doc->dirty], @"dirty",
            body, @"content",
            [NSNumber numberWithBool:([full length] > maxChars)], @"truncated",
            nil];
    }
    if ([op isEqualToString:@"new_note"]) {
        LEEditor *target = [hub openTargetWindow];
        if (!target) {
            return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:NO], @"ok", @"Finish or dismiss the active sheet in Editor first.", @"error", nil];
        }
        NSString *title = [[args objectForKey:@"title"] isKindOfClass:[NSString class]] ? [args objectForKey:@"title"] : @"";
        NSString *content = [[args objectForKey:@"content"] isKindOfClass:[NSString class]] ? [args objectForKey:@"content"] : @"";
        NSMutableString *initial = [NSMutableString string];
        if ([title length] && ![content hasPrefix:@"#"]) {
            [initial appendFormat:@"# %@\n\n", title];
        }
        if ([content length]) [initial appendString:content];
        LEBuffer *buf = [[[LEBuffer alloc] initWithString:initial] autorelease];
        LETab *t = [[[LETab alloc] initWithBuffer:buf path:nil] autorelease];
        [target->tabs insertObject:t atIndex:target->tab ? [target->tabs indexOfObject:target->tab] + 1 : [target->tabs count]];
        [target activate:t];
        if ([initial length]) {
            t->doc->dirty = t->doc->changed = YES;
            [target modified];
        }
        if ([target->window isMiniaturized]) [target->window deminiaturize:nil];
        [target->window makeKeyAndOrderFront:nil];
        [NSApp activateIgnoringOtherApps:YES];
        return [NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:YES], @"ok",
            (t->viewID ?: @""), @"tab_id",
            ([t title] ?: @"Untitled"), @"title",
            nil];
    }
    if ([op isEqualToString:@"open_file"]) {
        NSString *rawPath = [[args objectForKey:@"path"] isKindOfClass:[NSString class]] ? [args objectForKey:@"path"] : @"";
        NSString *path = LEDecodeLocalPath(rawPath);
        if (![path length]) {
            return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:NO], @"ok", @"File not found.", @"error", nil];
        }
        if ([[[path pathExtension] lowercaseString] isEqual:@"rtf"]) {
            return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:NO], @"ok", @"Rich text files are read-only in Files.", @"error", nil];
        }
        LEEditor *target = [hub openTargetWindow];
        if (!target) {
            return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:NO], @"ok", @"Finish or dismiss the active sheet in Editor first.", @"error", nil];
        }
        id lineVal = [args objectForKey:@"line"];
        NSInteger reqLine = [lineVal respondsToSelector:@selector(integerValue)] ? MAX(0, [lineVal integerValue]) : 0;
        // The file may be on a drive that answers late, and it may have become a link to a key since
        // Assistant looked. So it is read as a person's own Open reads it, and checked by the reader.
        NSMutableDictionary *answer = [NSMutableDictionary dictionaryWithObject:@"" forKey:@"asking"];
        [target open:path how:[NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:YES], @"recent",
            [NSNumber numberWithInteger:reqLine], @"line", [NSNumber numberWithBool:YES], @"guarded", answer, @"answer", nil]];
        [answer removeObjectForKey:@"asking"];
        if ([answer objectForKey:@"error"]) {
            return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:NO], @"ok", [answer objectForKey:@"error"], @"error", nil];
        }
        LEEditor *ownerWin = nil;
        LETab *found = [hub tabShowing:[answer objectForKey:@"path"] ?: path in:&ownerWin];
        if (!ownerWin) ownerWin = target;
        NSUInteger jumpedLine = found && reqLine ? [found->doc->buffer lineAt:found->selection.location] + 1 : (NSUInteger)reqLine;
        if ([ownerWin->window isMiniaturized]) [ownerWin->window deminiaturize:nil];
        [ownerWin->window makeKeyAndOrderFront:nil];
        [NSApp activateIgnoringOtherApps:YES];
        // Without a tab the file is still being read. The window says so, and offers to stop.
        return [NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:YES], @"ok",
            ((found ? found->viewID : nil) ?: @""), @"tab_id",
            (found ? found->doc->path : path), @"path",
            [NSNumber numberWithUnsignedInteger:jumpedLine], @"line",
            [NSNumber numberWithBool:!found], @"loading",
            nil];
    }
    if ([op isEqualToString:@"edit_tab"]) {
        NSString *wantId = [args objectForKey:@"tab_id"];
        NSString *wantPath = [args objectForKey:@"path"];
        NSString *newText = [[args objectForKey:@"text"] isKindOfClass:[NSString class]] ? [args objectForKey:@"text"] : nil;
        NSString *editMode = [[args objectForKey:@"mode"] isKindOfClass:[NSString class]] ? [args objectForKey:@"mode"] : @"replace_selection";
        if (!newText) {
            return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:NO], @"ok", @"Missing text parameter.", @"error", nil];
        }
        LEEditor *ownerWin = nil;
        LETab *found = nil;
        for (LEEditor *peer in hub->windows) {
            for (LETab *t in peer->tabs) {
                if (([wantId isKindOfClass:[NSString class]] && [wantId length] && [t->viewID isEqualToString:wantId]) ||
                    ([wantPath isKindOfClass:[NSString class]] && [wantPath length] && [t->doc->path isEqualToString:wantPath])) {
                    ownerWin = peer; found = t; break;
                }
            }
            if (found) break;
        }
        // A tab that was named and has gone is not replaced by whichever is in front.
        BOOL named = ([wantId isKindOfClass:[NSString class]] && [wantId length]) ||
                     ([wantPath isKindOfClass:[NSString class]] && [wantPath length]);
        if (!found && !named && hub->front) { ownerWin = hub->front; found = hub->front->tab; }
        if (!found || !ownerWin) {
            return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:NO], @"ok", @"No open tab available to edit.", @"error", nil];
        }
        if (ownerWin->comparison || LMWindowHasActiveSheet(ownerWin->window)) {
            return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:NO], @"ok", @"Finish or cancel the active review in Editor first.", @"error", nil];
        }
        NSUInteger len = [found->doc->buffer length];
        NSRange range = found->selection;
        if ([editMode isEqualToString:@"replace_buffer"]) {
            range = NSMakeRange(0, len);
        } else if ([editMode isEqualToString:@"append"]) {
            range = NSMakeRange(len, 0);
        } else {
            if (range.location > len) range = NSMakeRange(len, 0);
            else if (NSMaxRange(range) > len) range.length = len - range.location;
        }
        [found edit:range with:newText];
        // An edit that came from outside waits for the person to save or undo it. Auto Save leaves it alone.
        found->doc->requiresSave = YES;
        [ownerWin modified];
        if (ownerWin->tab == found) [ownerWin showSelection];
        return [NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:YES], @"ok",
            (found->viewID ?: @""), @"tab_id",
            ([found title] ?: @"Untitled"), @"title",
            [NSNumber numberWithUnsignedInteger:[found->doc->buffer length]], @"length",
            nil];
    }
    return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:NO], @"ok", @"Unknown Editor MCP operation.", @"error", nil];
}
- (BOOL)lumenOpenURLs:(NSArray *)urls action:(NSString *)action options:(NSDictionary *)options {
    (void)action;
    if (!front || quitting) return NO;
    if (![urls count]) return [self lumenActivateWithOptions:options];
    LEEditor *target = [self openTargetWindow];
    if (!target) return NO;
    NSDictionary *how = [NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:![[options objectForKey:@"lumen-no-recent"] isEqual:@"yes"]], @"recent",
        [NSNumber numberWithBool:[[options objectForKey:@"lumen-guarded"] isEqual:@"yes"]], @"guarded",
        [NSNumber numberWithInteger:[[options objectForKey:@"lumen-line"] integerValue]], @"line", nil];
    BOOL opened = NO;
    for (NSString *entry in urls) {
        NSString *path = LEDecodeLocalPath(entry);
        if (![path length]) continue;
        [target open:path how:how];
        opened = YES;
    }
    if (!opened) return NO;
    if ([target->window isMiniaturized]) [target->window deminiaturize:nil];
    [target->window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    return YES;
}
- (void)open:(NSString *)path {
    [self open:path encoding:nil];
}
- (void)open:(NSString *)path encoding:(NSString *)name {
    [self open:path encoding:name recordRecent:YES];
}
- (void)open:(NSString *)path encoding:(NSString *)name recordRecent:(BOOL)recordRecent {
    [self open:path encoding:name recordRecent:recordRecent line:0];
}
- (LETab *)tabShowing:(NSString *)path in:(LEEditor **)owner {
    for (LEEditor *peer in root->windows)
        for (LETab *t in peer->tabs) if ([t->doc->path isEqual:path]) {
            if (owner) *owner = peer;
            return t;
        }
    return nil;
}
// The line that was asked for last is the one that is shown, in whatever order the disk answers.
- (void)showLine:(NSDictionary *)how of:(LETab *)shown {
    NSInteger line = [[how objectForKey:@"line"] integerValue];
    NSUInteger asked = [[how objectForKey:@"asked"] unsignedIntegerValue];
    if (line < 1 || !shown || asked < shown->doc->lineAsked) return;
    shown->doc->lineAsked = asked;
    NSUInteger clamped = MIN((NSUInteger)line, MAX((NSUInteger)1, [shown->doc->buffer lineCount]));
    shown->selection = NSMakeRange([shown->doc->buffer startOfLine:clamped - 1], 0);
    if (tab == shown) [self showSelection];
}
// The tab that already shows this file, brought to the front. NO when there is none.
- (BOOL)showOpen:(NSString *)path requested:(NSString *)requestedPath recordRecent:(BOOL)recordRecent {
    LEEditor *peer = nil;
    LETab *t = [self tabShowing:path in:&peer];
    if (!t) return NO;
    if (!LMWindowHasActiveSheet(peer->window) && !peer->comparison) {
        [peer activate:t];
        if (recordRecent) [self recordFileActivity:requestedPath];
    }
    [peer->window makeKeyAndOrderFront:nil];
    return YES;
}
- (void)show:(LEBuffer *)b path:(NSString *)path requested:(NSString *)requestedPath recordRecent:(BOOL)recordRecent {
    LETab *t = [[[LETab alloc] initWithBuffer:b path:path] autorelease];
    [tabs insertObject:t atIndex:tab ? [tabs indexOfObject:tab]+1 : [tabs count]];
    [self activate:t];
    if (recordRecent) [self recordFileActivity:requestedPath];
}
- (void)open:(NSString *)path encoding:(NSString *)name recordRecent:(BOOL)recordRecent line:(NSInteger)line {
    [self open:path how:[NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:recordRecent], @"recent",
        [NSNumber numberWithInteger:line], @"line", name, @"encoding", nil]];
}
// Never waits for the disk. how: "encoding", "recent", "line" and "guarded", as LEReadDocument says.
// "answer" is a dictionary for a caller that says itself what went wrong with a file read at once: while it
// has "asking", an "error" is left there and nobody is shown an alert. "path" is where the file really is.
- (void)open:(NSString *)path how:(NSDictionary *)how {
    static NSUInteger serial;
    NSMutableDictionary *answer = [how objectForKey:@"answer"];
    // "place" has the line and the number of the request for it. Only the main thread looks at it.
    NSMutableDictionary *place = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithInteger:[[how objectForKey:@"line"] integerValue]], @"line",
        [NSNumber numberWithUnsignedInteger:++serial], @"asked", nil];
    BOOL guarded = [[how objectForKey:@"guarded"] boolValue];
    BOOL recordRecent = [[how objectForKey:@"recent"] boolValue];
    if ([[[path pathExtension] lowercaseString] isEqual:@"rtf"]) {
        if (answer) [answer setObject:LERichText forKey:@"error"];
        else NSRunAlertPanel(@"Editor can’t change this kind of document", @"%@", @"OK", nil, nil, LERichText);
        return;
    }
    // By the name it was asked for, which needs no disk. A link to an open
    // file is recognized when it has been read.
    if ([self showOpen:path requested:path recordRecent:recordRecent]) {
        LEEditor *owner = nil;
        LETab *shown = [self tabShowing:path in:&owner];
        [owner showLine:place of:shown];
        return;
    }
    for (LMLoad *load in [LMLoad loadsIn:window]) {
        NSDictionary *asked = [load context];
        NSMutableDictionary *before = [asked objectForKey:@"place"];
        // A file that Assistant handed over may be refused. The person's own way to it does not end with that.
        if (![[load path] isEqual:path] || !before || ([[asked objectForKey:@"guarded"] boolValue] && !guarded)) continue;
        if ([[place objectForKey:@"line"] integerValue] > 0) [before setDictionary:place];
        return;
    }
    NSMutableDictionary *asked = [[how mutableCopy] autorelease];
    [asked setObject:place forKey:@"place"];
    [LMLoad open:path work:LEReadDocument context:asked in:window target:self action:@selector(documentRead:)];
}
- (void)documentRead:(LMLoad *)load {
    if ([load isStopped]) return;
    // A question is being answered in this window. The document waits its turn.
    if (LMWindowHasActiveSheet(window) || comparison) {
        [self performSelector:_cmd withObject:load afterDelay:0.3];
        return;
    }
    NSDictionary *read = [load result], *asked = [load context];
    NSMutableDictionary *answer = [asked objectForKey:@"answer"];
    if (!read && [answer objectForKey:@"asking"]) {
        [answer setObject:[load failureMessage] forKey:@"error"];
        return;
    }
    if (!read) {
        NSRunAlertPanel(@"This file could not be opened", @"%@", @"OK", nil, nil, [load failureMessage]);
        return;
    }
    NSString *path = [read objectForKey:@"path"];
    BOOL recordRecent = [[asked objectForKey:@"recent"] boolValue];
    [session arrived:[load path]];
    if (![self showOpen:path requested:[load path] recordRecent:recordRecent])
        [self show:[read objectForKey:@"buffer"] path:path requested:[load path] recordRecent:recordRecent];
    [answer setObject:path forKey:@"path"];
    LEEditor *owner = nil;
    LETab *shown = [self tabShowing:path in:&owner];
    [owner showLine:[asked objectForKey:@"place"] of:shown];
    // The empty tab the window started with while its document was on the way.
    LETab *blank = placeholder;
    if ([[LMLoad loadsIn:window] count]) return;
    placeholder = nil;
    if (blank && blank != tab && [tabs containsObject:blank] && !blank->doc->path && !blank->doc->dirty &&
        ![blank->doc->buffer length])
        [self removeTabs:List(blank)];
}
// The person is back in this window. Another app may have changed or removed
// the document meanwhile. Text without changes of its own follows the file, so
// nobody goes on writing in yesterday's version. Text that has some is kept, and
// the person hears of the other version now and not only when they save.
- (void)checkDisk {
    LEDocument *doc = tab ? tab->doc : nil;
    if (!doc->path || doc->saveError || saving || quitting) return;
    [[LMDisk shared] carryOut:LEReadStamp path:doc->path context:doc->identity target:self then:@selector(diskChecked:)];
}
- (LEDocument *)documentAt:(NSString *)path identity:(NSString *)identity {
    for (LETab *item in [self allTabs])
        if ([item->doc->identity isEqual:identity] && [item->doc->path isEqual:path]) return item->doc;
    return nil;
}
- (void)diskChecked:(LMDiskAsk *)ask {
    NSString *stamp = [ask answer];
    LEDocument *doc = [self documentAt:[ask path] identity:ask->context];
    if (!stamp || !doc || saving || doc->saveError || [stamp isEqual:doc->buffer.fingerprint]) return;
    if (![stamp length] || doc->dirty) {
        // The window now holds the only copy of its text. Closing asks, and a draft is kept.
        doc->dirty = doc->changed = YES;
        doc->saveError = [([stamp length] ? LEChangedOnDisk : LEMissingOnDisk) copy];
        [doc->timer invalidate];
        doc->timer = nil;
        pending = YES;
        for (LEEditor *peer in root->windows) [peer updateChrome];
        return;
    }
    NSMutableDictionary *asked = [NSMutableDictionary dictionaryWithObject:doc->identity forKey:@"identity"];
    [asked setValue:doc->diskEncoding forKey:@"encoding"];
    [LMLoad open:doc->path work:LEReadDocument context:asked in:window target:self action:@selector(documentReread:)];
}
- (void)documentReread:(LMLoad *)load {
    LEBuffer *fresh = [[load result] objectForKey:@"buffer"];
    LEDocument *doc = [self documentAt:[load path] identity:[[load context] objectForKey:@"identity"]];
    if (!fresh || !doc || doc->dirty || [fresh.fingerprint isEqual:doc->buffer.fingerprint]) return;
    for (LEEditor *peer in root->windows)
        if (peer->tab->doc == doc && (peer->comparison || LMWindowHasActiveSheet(peer->window) || peer->busy)) return;
    BOOL same = [fresh isEqualToString:doc->buffer];
    if (!same) {
        // Undo leads back to the text as it was before the other app.
        NSString *encoding = fresh.encoding, *eol = fresh.eol;
        [doc replaceText:[fresh substringWithRange:NSMakeRange(0,[fresh length])] encoding:encoding eol:eol];
        doc->dirty = doc->requiresSave = NO;
        for (LETab *item in [self allTabs]) if (item->doc == doc) {
            NSUInteger length = [doc->buffer length];
            item->selection = NSMakeRange(MIN(item->selection.location, length), 0);
        }
    }
    doc->buffer.fingerprint = fresh.fingerprint;
    [doc->versionKey release];
    doc->versionKey = nil;
    pending = YES;
    if (same) return;
    revision++;
    if (tab->doc == doc) { [self refresh]; [self message:@"Another app changed this file. This is the new text."]; }
    [self refreshPeers:doc];
}
- (BOOL)save:(LETab *)target as:(BOOL)saveAs automatic:(BOOL)automatic {
    return [self save:target as:saveAs into:nil automatic:automatic];
}
// into: the file the person chose without a panel. It counts as chosen there.
- (BOOL)save:(LETab *)target as:(BOOL)saveAs into:(NSString *)chosen automatic:(BOOL)automatic {
    if (saving) return NO;
    if (chosen) saveAs = YES;
    LEDocument *doc = target->doc;
    if (!saveAs && doc->pendingBinding) {
        if (![root->versions bindKey:doc->versionKey toPath:doc->path fingerprint:doc->buffer.fingerprint error:NULL])
            return NO;
        doc->pendingBinding = NO;
        [doc->saveError release];
        doc->saveError = nil;
        if (!doc->dirty) {
            doc->requiresSave = NO;
            [self updateChrome];
            [self refreshPeers:doc];
            return [self checkpoint];
        }
    }
    saving = YES;
    @try {
        NSString *file = target->doc->path, *requestedPath = file, *error = nil;
        if (chosen) requestedPath = file = chosen;
        else if (saveAs || !file || [[[file pathExtension] lowercaseString] isEqual:@"rtf"]) {
            NSSavePanel *panel = [NSSavePanel savePanel];
            NSString *scratchLang = target->language;
            if (!scratchLang && ![Preferences boolForKey:@"NoFormatting"] &&
                (([target == tab ? mode : nil isEqual:@"Markdown"]) || LELooksLikeMarkdown(target->doc->buffer)))
                scratchLang = @"Markdown";
            NSString *name = file ? [file lastPathComponent]
                                  : LEScratchFilename(target->doc->buffer, scratchLang);
            if ([panel runModalForDirectory:[file stringByDeletingLastPathComponent] file:name] != NSOKButton)
                return NO;
            requestedPath = [panel filename];
            file = [requestedPath stringByStandardizingPath];
            if ([[[file pathExtension] lowercaseString] isEqual:@"rtf"]) {
                NSRunAlertPanel(@"Choose a name that ends in .txt or .md", @"Editor keeps text without fonts and styles, so it can’t make an .rtf document.", @"OK", nil, nil);
                return NO;
            }
            file = [[[file stringByDeletingLastPathComponent] stringByResolvingSymlinksInPath]
                stringByAppendingPathComponent:[file lastPathComponent]];
            for (LETab *other in [self allTabs])
                if (other->doc != target->doc && [other->doc->path isEqual:file]) {
                    NSRunAlertPanel(@"That document is open in another tab", @"Choose another name, so that neither of them is lost.",
                                    @"OK", nil, nil);
                    return NO;
                }
        }
        LEBuffer *b = target->doc->buffer;
        NSString *stamp = [[b.fingerprint retain] autorelease];
        NSString *key = [self prepareSave:target file:file chosen:saveAs automatic:automatic error:&error];
        if (!key || ![b savePath:file error:&error]) {
            b.fingerprint = stamp;
            [target->doc->saveError release];
            target->doc->saveError = [(error ?: @"The file could not be saved. Save a copy somewhere else.") copy];
            if (![tabs containsObject:target]) [self message:F(@"The copy was not saved. %@",target->doc->saveError)];
            else { [self updateChrome]; [self refreshPeers:target->doc]; }
            NSAccessibilityPostNotificationWithUserInfo(text,NSAccessibilityAnnouncementRequestedNotification,
                [NSDictionary dictionaryWithObject:F(@"Could not save %@. %@",[target title],target->doc->saveError)
                                            forKey:NSAccessibilityAnnouncementKey]);
            return NO;
        }
        if (!automatic) [self recordFileActivity:requestedPath];
        key = [key copy];
        [target->doc->versionKey release];
        target->doc->versionKey = key;
        [doc->diskEncoding release];
        doc->diskEncoding = [b.encoding copy];
        BOOL bound = !root->versions || [root->versions bindKey:key toPath:file fingerprint:b.fingerprint error:&error];
        file = [file copy];
        [target->doc->path release];
        target->doc->path = file;
        [target->doc->saveError release];
        target->doc->saveError = bound ? nil : [F(@"Saved, but earlier versions could not be kept. %@",error) copy];
        target->doc->pendingBinding = !bound;
        target->doc->requiresSave = !bound;
        target->doc->dirty = NO;
        [target->doc->timer invalidate];
        target->doc->timer = nil;
        [self refreshPeers:target->doc];
        [strip arrange];
        if (target == tab) {
            [self refresh];
            [self message:bound ? @"Saved" : target->doc->saveError];
        }
        pending = YES;
        return [self checkpoint] && bound;
    } @finally {
        saving = NO;
    }
}
- (BOOL)save:(LETab *)target as:(BOOL)saveAs {
    return [self save:target as:saveAs automatic:NO];
}
- (BOOL)savePressed:(LETab *)target {
    if ([self save:target as:NO]) return YES;
    NSString *problem = target->doc->saveError;
    if ([problem isEqual:LEMissingOnDisk]) return [self save:target as:YES];
    if ([problem isEqual:LEChangedOnDisk]) [self askWhatToKeep:target];
    return NO;
}
// The first free name beside a file: “Notes (2).txt”.
static NSString *LEBeside(NSString *path) {
    NSString *stem = [path stringByDeletingPathExtension], *extension = [path pathExtension];
    for (int i=2; i<1000; i++) {
        NSString *name = F(@"%@ (%d)",stem,i);
        if ([extension length]) name = [name stringByAppendingPathExtension:extension];
        if (![[NSFileManager defaultManager] fileExistsAtPath:name]) return name;
    }
    return nil;
}
// The person's text is in the window and the other one is in the file. Neither
// is touched until they have chosen.
- (void)askWhatToKeep:(LETab *)target {
    NSString *path = target->doc->path, *beside = LEBeside(path);
    if (!beside || busy || comparison || LMWindowHasActiveSheet(window) || ![tabs containsObject:target]) return;
    if (target != tab) [self activate:target];
    BOOL kept = root->versions != nil;
    LMReview *sheet = [LMReview presentIn:window header:LMHeaderClass() ? LMSizeHeader : 0
        title:F(@"Another app also changed “%@”",[path lastPathComponent])
        explanation:F(@"Keep Both saves your text beside it as “%@”. Replace puts your text in the file%@.",
            [beside lastPathComponent],kept ? @" and keeps the other text in Version History" : @" and the other text is lost")
        confirm:@"Replace" target:self action:@selector(whatToKeepChosen:)];
    if (!sheet) return;
    [sheet offerSafeDefault:@"Keep Both"];
    if (kept) [sheet offerAlternative:@"Review Changes"];
    [contested release];
    contested = [[NSDictionary alloc] initWithObjectsAndKeys:target->viewID,@"view",path,@"path",nil];
}
- (void)whatToKeepChosen:(LMReview *)sheet {
    NSDictionary *asked = [contested autorelease];
    contested = nil;
    NSString *path = [asked objectForKey:@"path"];
    if (!tab || ![tab->viewID isEqual:[asked objectForKey:@"view"]] || ![tab->doc->path isEqual:path]) return;
    if ([sheet choseAlternative]) [self reviewOtherVersion];
    else if ([sheet choseSave]) {
        // Another file may have taken the name while the question was open.
        NSString *beside = LEBeside(path);
        if (beside && [self save:tab as:YES into:beside automatic:NO])
            [self message:F(@"Saved as “%@”. The other text is in “%@”.",[beside lastPathComponent],[path lastPathComponent])];
    } else if ([sheet confirmed]) [self save:tab as:YES into:path automatic:NO];
}
- (BOOL)autoSave:(LETab *)item {
    if (item->doc->requiresSave || !item->doc->dirty) return NO;
    for (LEEditor *peer in root->windows)
        if (peer->comparison && peer->tab->doc == item->doc) return NO;
    return [self save:item as:NO automatic:YES];
}
- (NSArray *)lastViews:(NSArray *)targets {
    NSMutableSet *seen = [NSMutableSet set];
    NSMutableArray *last = [NSMutableArray array];
    for (LETab *item in [self allTabs])
        if (![targets containsObject:item]) [seen addObject:item->doc];
    for (LETab *item in targets) {
        if ([seen containsObject:item->doc]) continue;
        [seen addObject:item->doc];
        [last addObject:item];
    }
    return last;
}
// Commit every surviving window before dropping a view or releasing its timer.
- (void)removeTabs:(NSArray *)targets {
    NSMutableArray *keep = [NSMutableArray arrayWithArray:tabs];
    [keep removeObjectsInArray:targets];
    NSUInteger index = [tabs indexOfObject:tab];
    LETab *next = [keep containsObject:tab] ? tab :
        ([keep count] ? [keep objectAtIndex:MIN(index,[keep count]-1)] : nil);
    NSMutableArray *remaining = [NSMutableArray arrayWithArray:[self allTabs]];
    [remaining removeObjectsInArray:targets];
    if (next) next->selectedInWindow = YES;
    LETab *active = [remaining containsObject:root->front->tab] ? root->front->tab : (next ?: [remaining lastObject]);
    NSString *error = nil;
    [root drainWriter];
    if (session && ![session checkpoint:remaining active:active error:&error]) {
        [root->recoveryError release];
        root->recoveryError = [error ?: LEDraftsUnavailable copy];
        [status arrange];
        return;
    }
    for (LETab *item in [self lastViews:targets]) {
        if (!item->doc->path && item->doc->versionKey &&
            ![root->versions clear:item->doc->versionKey error:&error]) {
            // An untitled document loses its only handle to local versions.
            // Keep the draft and the view reachable until deletion succeeds.
            [self checkpoint];
            [self activate:item];
            [self message:error];
            return;
        }
    }
    for (LETab *item in targets) {
        [item->doc->timer invalidate];
        item->doc->timer = nil;
        for (LEEditor *peer in root->windows)
            for (LETab *view in peer->tabs)
                if (view->doc == item->doc && [remaining containsObject:view]) [peer scheduleSave:view];
    }
    BOOL keepActive = (next == tab && next != nil);
    if (!keepActive) tab = nil;
    [tabs setArray:keep];
    [root->recoveryError release];
    root->recoveryError = nil;
    if (keepActive) {
        [self updateChrome];
        [self layout];
        pending = YES;
    } else if (next) {
        [self activate:next];
    } else {
        [Preferences setObject:[(LEWindow *)window utilityGeometry] forKey:@"EditorWindow"];
        [self retireWindow];
    }
}
- (NSDictionary *)closeState:(NSArray *)targets {
    NSMutableDictionary *state = [NSMutableDictionary dictionary];
    for (LETab *item in [self lastViews:targets])
        if (item->doc->dirty) [state setObject:[NSNumber numberWithUnsignedInteger:item->doc->editRevision]
                                       forKey:item->doc->identity];
    return state;
}
// What could not be saved in its place goes to another one.
- (BOOL)saveClosing:(LETab *)item {
    if (!item->doc->saveError || [item->doc->saveError isEqual:LEChangedOnDisk]) return [self savePressed:item];
    return [self save:item as:YES];
}
- (void)closeDecision:(LMReview *)sheet {
    NSArray *targets = [closingTabs autorelease];
    closingTabs = nil;
    if (![sheet choseSave] && ![sheet confirmed]) {
        for (LETab *item in targets) [self scheduleSave:item];
        return;
    }
    if (![closingRevisions isEqual:[self closeState:targets]]) {
        [self requestClose:targets];
        return;
    }
    for (LETab *item in [self lastViews:targets]) {
        if (![tabs containsObject:item]) return;
        if ([sheet choseSave] && item->doc->dirty && ![self saveClosing:item]) {
            if (!LMWindowHasActiveSheet(window)) [self activate:item];
            return;
        }
    }
    [self removeTabs:targets];
}
- (void)requestClose:(NSArray *)targets {
    if (saving || quitting || ![targets count]) return;
    if ([LMPrintSheet cancelActiveIn:window]) return;
    if ([LMReview cancelActiveIn:window]) return;
    if (comparison) { [self endHistory]; return; }
    if (busy) { [self message:@"Finish the current search before closing"]; return; }
    NSMutableArray *dirty = [NSMutableArray array];
    NSString *policy = [Preferences stringForKey:@"Auto Save"];
    for (LETab *item in [self lastViews:targets]) {
        if (!item->doc->dirty && item->doc->pendingBinding && ![self save:item as:NO]) { [self activate:item]; return; }
        if (!item->doc->dirty) continue;
        if (item->doc->path && !item->doc->saveError && [policy length] && ![policy isEqual:@"Off"]
            && [self autoSave:item]) continue;
        [item->doc->timer invalidate];
        item->doc->timer = nil;
        [dirty addObject:[self titleForTab:item]];
    }
    if (![dirty count]) { [self removeTabs:targets]; return; }
    BOOL many = [dirty count] > 1;
    [closingRevisions release];
    closingRevisions = [[self closeState:targets] copy];
    closingTabs = [targets copy];
    LMReview *sheet = [LMReview presentIn:window header:LMHeaderClass() ? LMSizeHeader : 0
        title:many ? F(@"Save changes to %lu documents?",(unsigned long)[dirty count]) :
            F(@"Save changes to “%@”?",[dirty firstObject])
        explanation:many ? F(@"If you don’t save, you lose what you changed in %@.",[dirty componentsJoinedByString:@", "]) :
            @"If you don’t save, you lose what you changed since the last time you saved."
        confirm:@"Discard Changes" target:self action:@selector(closeDecision:)];
    if (sheet) [sheet offerSave:many ? @"Save All" : @"Save"];
    else { [closingTabs release]; closingTabs = nil; }
}
- (void)discardFailedCheckpoint:(LMReview *)sheet {
    BOOL shouldTerminate = discardTerminates;
    discardTerminates = NO;
    if (![sheet confirmed]) return;
    if (shouldTerminate) {
        root->discardRecovery = YES;
        [NSApp terminate:self];
        return;
    }
    [Preferences setObject:[(LEWindow *)window utilityGeometry] forKey:@"EditorWindow"];
    [self retireWindow];
}
- (BOOL)presentCheckpointFailureTerminating:(BOOL)terminate {
    discardTerminates = terminate;
    LMReview *sheet = [LMReview presentCheckpointFailureIn:window
        header:LMHeaderClass() ? LMSizeHeader : 0
        explanation:F(@"%@ Cancel to keep working and save your documents yourself. If you close now, unsaved text is lost.",
                      root->recoveryError ?: LEDraftsUnavailable)
        target:self action:@selector(discardFailedCheckpoint:)];
    if (!sheet) discardTerminates = NO;
    return sheet != nil;
}
- (void)saveOnBlur {
    if ([[Preferences stringForKey:@"Auto Save"] isEqual:@"On Window Blur / Close"])
        for (LETab *t in tabs)
            if (t->doc->path && t->doc->dirty && !t->doc->saveError) [self autoSave:t];
}
- (void)closeTab { if (tab) [self requestClose:List(tab)]; }
- (void)closeWindow {
    if (saving || quitting || ![tabs count]) return;
    if ([LMPrintSheet cancelActiveIn:window]) return;
    if ([LMReview cancelActiveIn:window]) return;
    if ([root->windows count] > 1) {
        [self requestClose:tabs];
        return;
    }
    if (busy) { [self message:@"Finish the current search before closing"]; return; }
    if (comparison) [self endHistory];
    if (tab && tab->doc->dirty && !tab->doc->saveError && tab->doc->path &&
        [[Preferences stringForKey:@"Auto Save"] isEqual:@"On Focus Change"])
        [self autoSave:tab];
    [self saveOnBlur];
    [Preferences setObject:[(LEWindow *)window utilityGeometry] forKey:@"EditorWindow"];
    if (![root checkpoint]) {
        for (LETab *item in [self allTabs])
            if (item->doc->dirty) {
                [self presentCheckpointFailureTerminating:NO];
                return;
            }
    }
    [self retireWindow];
}
- (void)windowDidResignKey:(NSNotification *)note {
    if (strip) [strip syncTabFadeSurface];
    if (!tab || saving || quitting || closingTabs) return;
    [self focusLost];
    [self saveOnBlur];
    [root enqueueCheckpoint];
}
- (BOOL)windowShouldClose:(id)sender {
    [self closeWindow];
    return NO;
}
- (BOOL)lumenPrepareSessionExit {
    if (quitting) return NO;
    for (LEEditor *peer in windows)
        if (peer->saving || peer->busy || [LMReview activeIn:peer->window] || [LMPrintSheet activeIn:peer->window]) return NO;
    return [self checkpoint];
}
- (NSApplicationTerminateReply)applicationShouldTerminate:(id)sender {
    if (!front || discardRecovery) return NSTerminateNow;
    if (quitting) return NSTerminateCancel;
    [NSObject cancelPreviousPerformRequestsWithTarget:NSApp selector:@selector(terminate:) object:nil];
    BOOL working = NO;
    for (LEEditor *peer in windows) {
        // Quitting keeps every text, so a question that is open needs no answer.
        [LMReview cancelActiveIn:peer->window];
        [LMPrintSheet cancelActiveIn:peer->window];
        working = working || peer->saving || peer->busy;
    }
    if (working) {
        [NSApp performSelector:@selector(terminate:) withObject:nil afterDelay:0.2];
        return NSTerminateCancel;
    }
    if (front->comparison) [front endHistory];
    [Preferences setObject:[(LEWindow *)front->window utilityGeometry] forKey:@"EditorWindow"];
    quitting = YES;
    for (LEEditor *peer in windows) [peer saveOnBlur];
    if (![self checkpoint]) {
        quitting = NO;
        for (LETab *item in [self allTabs])
            if (item->doc->dirty) {
                [front presentCheckpointFailureTerminating:YES];
                return NSTerminateCancel;
            }
    }
    return NSTerminateNow;
}
@end
