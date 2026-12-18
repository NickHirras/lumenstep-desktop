// SPDX-License-Identifier: GPL-2.0-or-later
#import "LESession.h"
#import "LETools.h"
#include <errno.h>
#include <fcntl.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>

@implementation LETab
- (id)initWithBuffer:(LEBuffer *)text path:(NSString *)file
{
    if ((self = [super init])) {
        buffer = [text retain];
        identity = [[[NSUUID UUID] UUIDString] copy];
        path = [file copy];
        history = [NSUndoManager new];
        [history setLevelsOfUndo:500];
        zoom = MAX(50, MIN(400, ([Preferences integerForKey:@"Zoom"] ?: 100)));
        wrap = ![Preferences boolForKey:@"NoWrap"];
        numbers = ![Preferences boolForKey:@"HideNumbers"];
    }
    return self;
}

- (NSString *)title { return [path lastPathComponent] ?: LEScratchTitle(buffer); }

// Snapshot only value state. LEBuffer shares its immutable pieces. Never
// carry a timer, undo target, or an AppKit object across the writer boundary.
- (LETab *)recoverySnapshot
{
    LETab *copy = [[[LETab alloc] init] autorelease];
    copy->identity = [identity copy];
    copy->path = [path copy];
    copy->language = [language copy];
    copy->draft = [draft copy];
    copy->buffer = [buffer mutableCopy];
    copy->editRevision = editRevision;
    copy->selection = selection;
    copy->scroll = scroll;
    copy->base = base;
    copy->zoom = zoom;
    copy->wrap = wrap;
    copy->numbers = numbers;
    copy->dirty = dirty;
    copy->changed = changed;
    copy->sourceView = sourceView;
    return copy;
}
- (void)adoptCheckpoint:(LETab *)snapshot
{
    if (![identity isEqual:snapshot->identity] || editRevision != snapshot->editRevision) return;
    [draft release];
    draft = [snapshot->draft copy];
    changed = NO;
}
- (void)edit:(NSRange)range with:(NSString *)value
{
    NSRange inserted = NSMakeRange(range.location, [value length]);
    [[history prepareWithInvocationTarget:self] edit:inserted with:[buffer substringWithRange:range]];
    [buffer replaceCharactersInRange:range withString:value];
    selection = NSMakeRange(NSMaxRange(inserted), 0);
    editRevision++;
    dirty = changed = YES;
}

- (void)dealloc
{
    [timer invalidate];
    [history release];
    [buffer release];
    [path release];
    [language release];
    [draft release];
    [identity release];
    [saveError release];
    [super dealloc];
}
@end

static BOOL IsDraft(NSString *name)
{
    return [name isKindOfClass:[NSString class]] && [name hasPrefix:@"draft-"] &&
           [name length] == 42 && [name isEqual:[name lastPathComponent]];
}

static BOOL Sync(NSString *path)
{
    int fd = open([path fileSystemRepresentation], O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
    if (fd < 0) return NO;
    BOOL ok = !fsync(fd);
    close(fd);
    return ok;
}

@implementation LESession
- (NSString *)file:(NSString *)name { return [directory stringByAppendingPathComponent:name]; }

- (id)initAt:(NSString *)folder
{
    if ((self = [super init])) {
        directory = [folder copy];
        unavailable = [NSMutableArray new];
        lockFD = -1;
        NSFileManager *fm = [NSFileManager defaultManager];
        const char *dir = [folder fileSystemRepresentation];
        struct stat st;
        NSDictionary *attrs = [NSDictionary dictionaryWithObject:[NSNumber numberWithInt:0700]
                                                           forKey:NSFilePosixPermissions];
        if (![fm createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:attrs error:NULL] ||
            lstat(dir, &st) || !S_ISDIR(st.st_mode) || st.st_uid != geteuid() || chmod(dir, 0700) ||
            (lockFD = open([[self file:@"lock"] fileSystemRepresentation],
                           O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0600)) < 0 ||
            fstat(lockFD, &st) || !S_ISREG(st.st_mode)) {
            [self release];
            return nil;
        }
    }
    return self;
}

- (void)dealloc
{
    if (lockFD >= 0) close(lockFD);
    [directory release];
    [unavailable release];
    [super dealloc];
}

// One writer per user. Other invocations leave atomic open requests.
- (BOOL)forward:(NSArray *)paths
{
    if (!flock(lockFD, LOCK_EX | LOCK_NB)) return NO;
    if (errno != EWOULDBLOCK) [NSException raise:@"Editor" format:@"Cannot lock the session."];
    NSString *name = [@"open-" stringByAppendingString:[[NSUUID UUID] UUIDString]];
    if (![paths writeToFile:[self file:name] atomically:YES])
        [NSException raise:@"Editor" format:@"Could not forward open request"];
    return YES;
}

- (NSArray *)requests
{
    NSMutableArray *result = [NSMutableArray array];
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *name in [fm contentsOfDirectoryAtPath:directory error:NULL]) {
        if (![name hasPrefix:@"open-"] || [name length] != 41) continue;
        NSArray *paths = [NSArray arrayWithContentsOfFile:[self file:name]];
        if (paths && [fm removeItemAtPath:[self file:name] error:NULL]) [result addObject:paths];
    }
    return result;
}

- (NSArray *)restore:(NSUInteger *)index errors:(NSMutableArray *)errors
{
    NSMutableArray *tabs = [NSMutableArray array];
    NSString *manifest = [self file:@"Session.plist"];
    NSArray *records = [NSArray arrayWithContentsOfFile:manifest];
    if (!records && [[NSFileManager defaultManager] fileExistsAtPath:manifest])
        [NSException raise:@"Recovery" format:@"Cannot read %@. Preserving session.", manifest];
    [unavailable removeAllObjects];
    NSMutableSet *identities = [NSMutableSet set];
    for (NSDictionary *record in records) {
        NSString *path = [record objectForKey:@"path"], *draft = [record objectForKey:@"draft"];
        NSString *encoding = [record objectForKey:@"encoding"], *error = nil;
        LEBuffer *b = nil;
        if (draft) {
            if (IsDraft(draft)) b = [LEBuffer openPath:[self file:draft] encoding:@"UTF-8" error:&error];
        } else if (path) {
            b = [LEBuffer openPath:path encoding:encoding error:&error];
        } else {
            b = [[[LEBuffer alloc] initWithString:@""] autorelease];
        }
        if (!b) {
            [errors addObject:[NSString stringWithFormat:@"%@ — %@", path ?: @"Untitled",
                               error ?: @"Unreadable draft"]];
            [unavailable addObject:record];
            continue;
        }
        LETab *t = [[[LETab alloc] initWithBuffer:b path:path] autorelease];
        if (draft) {
            t->dirty = YES;
            t->draft = [draft copy];
            // Missing metadata must never turn a recovered file into an
            // unconditional overwrite. A conflicted draft can use Save As.
            b.fingerprint = path ? ([record objectForKey:@"fingerprint"] ?: @"unknown") : nil;
        }
        if (draft || !path) {
            b.encoding = encoding ?: @"UTF-8";
            b.eol = [record objectForKey:@"eol"] ?: @"LF";
        }
        NSString *identifier = [record objectForKey:@"id"];
        if ([identifier isKindOfClass:[NSString class]] && [identifier length] == 36 &&
            ![identities containsObject:identifier]) {
            [t->identity release];
            t->identity = [identifier copy];
        }
        [identities addObject:t->identity];
        t->editRevision = [[record objectForKey:@"revision"] unsignedIntegerValue];
        t->sourceView = [[record objectForKey:@"sourceView"] boolValue];
        t->language = [[record objectForKey:@"language"] copy];
        t->zoom = [record objectForKey:@"zoom"] ? [[record objectForKey:@"zoom"] integerValue] : 100;
        t->zoom = MAX(50, MIN(400,t->zoom));
        t->wrap = [[record objectForKey:@"wrap"] boolValue];
        t->numbers = [[record objectForKey:@"numbers"] boolValue];
        t->selection = NSRangeFromString([record objectForKey:@"selection"]);
        t->selection.location = MIN(t->selection.location, [b length]);
        t->selection.length = MIN(t->selection.length, [b length] - t->selection.location);
        t->scroll = NSPointFromString([record objectForKey:@"scroll"]);
        t->base = MIN([[record objectForKey:@"base"] unsignedIntegerValue], [b length]);
        if (index && [[record objectForKey:@"active"] boolValue]) *index = [tabs count];
        [tabs addObject:t];
    }
    return tabs;
}

- (NSDictionary *)record:(LETab *)t draft:(NSString *)draft active:(BOOL)active
{
    NSMutableDictionary *r = [NSMutableDictionary dictionary];
    [r setValue:[NSNumber numberWithInt:1] forKey:@"version"];
    [r setValue:t->identity forKey:@"id"];
    [r setValue:[NSNumber numberWithUnsignedInteger:t->editRevision] forKey:@"revision"];
    [r setValue:t->path forKey:@"path"];
    [r setValue:draft forKey:@"draft"];
    [r setValue:[NSNumber numberWithBool:t->sourceView] forKey:@"sourceView"];
    [r setValue:t->language forKey:@"language"];
    [r setValue:t->buffer.encoding forKey:@"encoding"];
    [r setValue:t->buffer.eol forKey:@"eol"];
    [r setValue:t->buffer.fingerprint forKey:@"fingerprint"];
    [r setValue:[NSNumber numberWithInteger:t->zoom] forKey:@"zoom"];
    [r setValue:[NSNumber numberWithBool:t->wrap] forKey:@"wrap"];
    [r setValue:[NSNumber numberWithBool:t->numbers] forKey:@"numbers"];
    [r setValue:[NSNumber numberWithBool:active] forKey:@"active"];
    [r setValue:NSStringFromRange(t->selection) forKey:@"selection"];
    [r setValue:NSStringFromPoint(t->scroll) forKey:@"scroll"];
    [r setValue:[NSNumber numberWithUnsignedInteger:t->base] forKey:@"base"];
    return r;
}

// Publish the manifest only after every new draft exists. Never delete a
// previous generation until the new manifest has replaced it durably.
- (BOOL)checkpoint:(NSArray *)tabs active:(LETab *)active error:(NSString **)error
{
    NSMutableArray *records = [NSMutableArray array], *created = [NSMutableArray array];
    NSString *manifest = [self file:@"Session.plist"];
    NSString *stage = [self file:[@"session-" stringByAppendingString:[[NSUUID UUID] UUIDString]]];
    NSArray *old = [NSArray arrayWithContentsOfFile:manifest];
    if (!old && [[NSFileManager defaultManager] fileExistsAtPath:manifest]) {
        if (error) *error = @"Cannot read previous session. Recovery data was left intact.";
        return NO;
    }
    for (LETab *t in tabs) {
        NSString *draft = t->dirty ? t->draft : nil;
        if (t->dirty && (!draft || t->changed || ![[NSFileManager defaultManager] fileExistsAtPath:[self file:draft]])) {
            draft = [@"draft-" stringByAppendingString:[[NSUUID UUID] UUIDString]];
            if (![t->buffer writeDraft:[self file:draft] error:error]) goto failed;
            [created addObject:draft];
        }
        [records addObject:[self record:t draft:draft active:t == active]];
    }
    [records addObjectsFromArray:unavailable];
    if (!Sync(directory) || ![records writeToFile:stage atomically:NO] ||
        chmod([stage fileSystemRepresentation],0600) || !Sync(stage) ||
        rename([stage fileSystemRepresentation], [manifest fileSystemRepresentation])) {
        if (error) *error = @"Unable to update the recovery session.";
        unlink([stage fileSystemRepresentation]);
        goto failed;
    }
    if (!Sync(directory)) {
        if (error) *error = @"Unable to sync the recovery session.";
        return NO; // Either generation may be needed after a power loss.
    }
    NSUInteger i = 0;
    for (LETab *t in tabs) {
        [t->draft release];
        t->draft = [[[records objectAtIndex:i++] objectForKey:@"draft"] copy];
        t->changed = NO;
    }
    NSMutableSet *keep = [NSMutableSet set];
    for (NSDictionary *record in records) {
        NSString *name = [record objectForKey:@"draft"];
        if (name) [keep addObject:name];
    }
    for (NSDictionary *record in old) {
        NSString *name = [record objectForKey:@"draft"];
        if (IsDraft(name) && ![keep containsObject:name]) unlink([[self file:name] fileSystemRepresentation]);
    }
    return YES;
failed:
    for (NSString *name in created) unlink([[self file:name] fileSystemRepresentation]);
    return NO;
}
@end
