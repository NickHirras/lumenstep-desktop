// SPDX-License-Identifier: GPL-2.0-or-later
#import "LESession.h"
#import "LETools.h"
#import "../kit/LumenDisk.h"
#import "../kit/LumenScroll.h"
#include <errno.h>
#include <fcntl.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>

#import "../kit/LumenDocument.inc"

@implementation LEDocument
- (void)edit:(NSRange)range with:(NSString *)value {
    NSRange inserted = NSMakeRange(range.location,[value length]);
    [[history prepareWithInvocationTarget:self] edit:inserted with:[buffer substringWithRange:range]];
    [buffer replaceCharactersInRange:range withString:value];
    for (NSValue *ref in views)
        [[ref nonretainedObjectValue] applyEdit:range replacementLength:inserted.length];
    editEnd = NSMaxRange(inserted);
    editRevision++;
    dirty = changed = YES;
}
// A restore is a single inverse, including encoding and line endings.
- (void)replaceText:(NSString *)text encoding:(NSString *)encoding eol:(NSString *)eol {
    NSRange all = NSMakeRange(0,[buffer length]);
    [[history prepareWithInvocationTarget:self] replaceText:[buffer substringWithRange:all]
        encoding:buffer.encoding eol:buffer.eol];
    [history disableUndoRegistration];
    @try { [self edit:all with:text]; }
    @finally { [history enableUndoRegistration]; }
    buffer.encoding = encoding;
    buffer.eol = eol;
    requiresSave = YES;
}
- (void)dealloc {
    [timer invalidate];
    [history release];
    [buffer release];
    [path release];
    [draft release];
    [identity release];
    [versionKey release];
    [diskEncoding release];
    [views release];
    [saveError release];
    [super dealloc];
}
@end

@implementation LETab
- (id)initWithDocument:(LEDocument *)document {
    if ((self = [super init])) {
        doc = [document retain];
        [doc->views addObject:[NSValue valueWithNonretainedObject:self]];
        zoom = LMZoomTextScale(([Preferences integerForKey:@"Zoom"] ?: 100)/100.)*100;
        wrap = ![Preferences boolForKey:@"NoWrap"];
        numbers = ![Preferences boolForKey:@"HideNumbers"];
    }
    return self;
}
- (id)initWithBuffer:(LEBuffer *)text path:(NSString *)file {
    LEDocument *document = [[LEDocument new] autorelease];
    document->buffer = [text retain];
    document->diskEncoding = [text.encoding copy];
    document->identity = [[[NSUUID UUID] UUIDString] copy];
    document->path = [file copy];
    document->history = [NSUndoManager new];
    document->views = [NSMutableArray new];
    [document->history setLevelsOfUndo:500];
    return [self initWithDocument:document];
}
- (NSString *)title { return [doc->path lastPathComponent] ?: LEScratchTitle(doc->buffer); }
- (LETab *)viewWithDocument:(LEDocument *)document {
    LETab *copy = [[[LETab alloc] initWithDocument:document] autorelease];
    copy->language = [language copy];
    copy->zoom = zoom;
    copy->wrap = wrap;
    copy->numbers = numbers;
    copy->sourceView = sourceView;
    copy->selection = selection;
    copy->scroll = scroll;
    copy->base = base;
    copy->anchored = anchored;
    copy->viewportAnchor = viewportAnchor;
    copy->viewportInset = viewportInset;
    return copy;
}
- (LETab *)linkedView { return [self viewWithDocument:doc]; }
- (LETab *)recoverySnapshot { return [self recoverySnapshotSharing:nil]; }
// Share only immutable pieces with the writer. No AppKit objects, timers or undo targets.
- (LETab *)recoverySnapshotSharing:(LEDocument *)snapshot {
    if (!snapshot) {
        snapshot = [[LEDocument new] autorelease];
        snapshot->identity = [doc->identity copy];
        snapshot->versionKey = [doc->versionKey copy];
        snapshot->diskEncoding = [doc->diskEncoding copy];
        snapshot->path = [doc->path copy];
        snapshot->draft = [doc->draft copy];
        snapshot->buffer = [doc->buffer mutableCopy];
        snapshot->editRevision = doc->editRevision;
        snapshot->dirty = doc->dirty;
        snapshot->changed = doc->changed;
        snapshot->requiresSave = doc->requiresSave;
        snapshot->pendingBinding = doc->pendingBinding;
    }
    LETab *copy = [self viewWithDocument:snapshot];
    [copy restoreViewState:[self viewState] length:[doc->buffer length]];
    return copy;
}
- (void)adoptCheckpoint:(LETab *)snapshot {
    if (![doc->identity isEqual:snapshot->doc->identity] || doc->editRevision != snapshot->doc->editRevision) return;
    [doc->draft release];
    doc->draft = [snapshot->doc->draft copy];
    doc->changed = NO;
}
- (void)edit:(NSRange)range with:(NSString *)value {
    NSUInteger original = base;
    [doc edit:range with:value];
    base = original;
    selection = NSMakeRange(doc->editEnd,0);
}
- (void)dealloc {
    [doc->views removeObject:[NSValue valueWithNonretainedObject:self]];
    if (![doc->views count]) [doc->history removeAllActions];
    [doc release];
    [language release];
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
        late = [NSMutableArray new];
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
    [late release];
    [super dealloc];
}

// One writer per user. Other invocations leave atomic open requests.
- (BOOL)forward:(NSArray *)paths recordRecent:(BOOL)recordRecent line:(NSInteger)line guarded:(BOOL)guarded
{
    if (!flock(lockFD, LOCK_EX | LOCK_NB)) return NO;
    if (errno != EWOULDBLOCK) [NSException raise:@"Editor" format:@"Another part of Editor is still starting. Try again in a moment."];
    NSString *prefix = recordRecent ? @"open-" : @"open-quiet-";
    NSString *name = [prefix stringByAppendingString:[[NSUUID UUID] UUIDString]];
    NSDictionary *request = [NSDictionary dictionaryWithObjectsAndKeys:paths, @"paths", [NSNumber numberWithInteger:line], @"line",
        [NSNumber numberWithBool:guarded], @"guarded", nil];
    if (![request writeToFile:[self file:name] atomically:YES])
        [NSException raise:@"Editor" format:@"The document could not be handed to the Editor window that is open. Check that there is space left, then try again."];
    return YES;
}

- (NSArray *)requests
{
    NSMutableArray *result = [NSMutableArray array];
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *name in [fm contentsOfDirectoryAtPath:directory error:NULL]) {
        BOOL recordRecent = [name hasPrefix:@"open-"] && [name length] == 41;
        if (!recordRecent && !([name hasPrefix:@"open-quiet-"] && [name length] == 47)) continue;
        NSMutableDictionary *request = [NSMutableDictionary dictionaryWithContentsOfFile:[self file:name]];
        if (!request || ![fm removeItemAtPath:[self file:name] error:NULL]) continue;
        [request setObject:[NSNumber numberWithBool:recordRecent] forKey:@"recent"];
        [result addObject:request];
    }
    return result;
}

// The list of open documents cannot be read, after a failing disk for one. Set
// it aside and bring back every draft as an untitled document: the text is
// what matters, and Editor must start.
- (NSArray *)recordsWithoutManifest:(NSString *)manifest errors:(NSMutableArray *)errors
{
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *aside = [self file:[@"damaged-" stringByAppendingString:[[NSUUID UUID] UUIDString]]];
    if (![fm moveItemAtPath:manifest toPath:aside error:NULL])
        [NSException raise:@"Recovery" format:@"The list of your open documents could not be read. Your drafts are safe in “%@”.", directory];
    NSMutableArray *records = [NSMutableArray array];
    NSNumber *yes = [NSNumber numberWithBool:YES];
    for (NSString *name in [[fm contentsOfDirectoryAtPath:directory error:NULL] sortedArrayUsingSelector:@selector(compare:)])
        if (IsDraft(name))
            [records addObject:[NSDictionary dictionaryWithObjectsAndKeys:name, @"draft", yes, @"wrap", yes, @"numbers", nil]];
    [errors addObject:[records count]
        ? @"The list of your open documents was damaged. Your unsaved text is back in untitled tabs. Save what you want to keep."
        : @"The list of your open documents was damaged. Open them again from Files."];
    return records;
}

- (NSArray *)restore:(NSUInteger *)index errors:(NSMutableArray *)errors
{
    NSMutableArray *tabs = [NSMutableArray array];
    NSString *manifest = [self file:@"Session.plist"];
    NSArray *records = [NSArray arrayWithContentsOfFile:manifest];
    if (![records isKindOfClass:[NSArray class]] && [[NSFileManager defaultManager] fileExistsAtPath:manifest])
        records = [self recordsWithoutManifest:manifest errors:errors];
    [unavailable removeAllObjects];
    [late removeAllObjects];
    NSMutableSet *identities = [NSMutableSet set];
    for (NSDictionary *record in records) {
        if (![record isKindOfClass:[NSDictionary class]]) continue;
        NSString *path = [record objectForKey:@"path"], *draft = [record objectForKey:@"draft"];
        NSString *encoding = [record objectForKey:@"encoding"], *error = nil;
        LEBuffer *b = nil;
        if (draft) {
            if (IsDraft(draft)) b = [LEBuffer openPath:[self file:draft] encoding:@"UTF-8" error:&error];
        } else if (path && [[LMDisk shared] mayAnswerLate:path]) {
            // Not from here: this runs before the window is up, and that place may
            // take seconds or never answer. See -late.
            [late addObject:record];
            [unavailable addObject:record];
            continue;
        } else if (path) {
            b = [LEBuffer openPath:path encoding:[record objectForKey:@"diskEncoding"] ?: encoding error:&error];
        } else {
            b = [[[LEBuffer alloc] initWithString:@""] autorelease];
        }
        if (!b) {
            // It stays in the session and opens again when it is back. Say so
            // once, and not at every start from then on.
            if (![[record objectForKey:@"missed"] boolValue])
                [errors addObject:[NSString stringWithFormat:@"%@ — %@", [path lastPathComponent] ?: @"Untitled",
                                   error ?: @"The draft could not be read."]];
            NSMutableDictionary *kept = [NSMutableDictionary dictionaryWithDictionary:record];
            [kept setObject:[NSNumber numberWithBool:YES] forKey:@"missed"];
            [unavailable addObject:kept];
            continue;
        }
        LETab *t = [[[LETab alloc] initWithBuffer:b path:path] autorelease];
        if (draft) {
            t->doc->dirty = YES;
            [t->doc->diskEncoding release];
            t->doc->diskEncoding = [[record objectForKey:@"diskEncoding"] copy];
            t->doc->draft = [draft copy];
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
            [t->doc->identity release];
            t->doc->identity = [identifier copy];
        }
        [identities addObject:t->doc->identity];
        t->doc->editRevision = [[record objectForKey:@"revision"] unsignedIntegerValue];
        t->doc->pendingBinding = [[record objectForKey:@"pendingBinding"] boolValue] &&
            [b.fingerprint isEqual:[record objectForKey:@"fingerprint"]];
        if (draft || !path || t->doc->pendingBinding)
            t->doc->versionKey = [[record objectForKey:@"versionKey"] copy];
        if (t->doc->pendingBinding) t->doc->saveError = [@"Saved, but earlier versions could not be kept." copy];
        t->doc->requiresSave = draft && [[record objectForKey:@"requiresSave"] boolValue];
        NSArray *states = [record objectForKey:@"views"];
        if (![states isKindOfClass:[NSArray class]] || ![states count]) states = [NSArray arrayWithObject:record];
        LEDocument *document = t->doc;
        for (NSDictionary *state in states) {
            if (!t) t = [[[LETab alloc] initWithDocument:document] autorelease];
            [t restoreViewState:state length:[b length]];
            t->sourceView = [[state objectForKey:@"sourceView"] boolValue];
            t->language = [[state objectForKey:@"language"] copy];
            t->zoom = [state objectForKey:@"zoom"] ? [[state objectForKey:@"zoom"] doubleValue] : 100;
            t->zoom = LMZoomTextScale(t->zoom/100)*100;
            t->wrap = [[state objectForKey:@"wrap"] boolValue];
            t->numbers = [[state objectForKey:@"numbers"] boolValue];
            if (index && [[state objectForKey:@"active"] boolValue]) *index = [tabs count];
            [tabs addObject:t];
            t = nil;
        }
    }
    return tabs;
}

- (NSArray *)late { return [[late copy] autorelease]; }

- (void)arrived:(NSString *)path
{
    for (NSDictionary *record in [[late copy] autorelease]) {
        if (![[record objectForKey:@"path"] isEqual:path]) continue;
        [unavailable removeObjectIdenticalTo:record];
        [late removeObjectIdenticalTo:record];
    }
}

- (NSDictionary *)viewRecord:(LETab *)t active:(BOOL)active {
    NSMutableDictionary *r = [NSMutableDictionary dictionaryWithDictionary:[t viewState]];
    [r setValue:[NSNumber numberWithBool:t->sourceView] forKey:@"sourceView"];
    [r setValue:t->language forKey:@"language"];
    [r setValue:[NSNumber numberWithDouble:t->zoom] forKey:@"zoom"];
    [r setValue:[NSNumber numberWithBool:t->wrap] forKey:@"wrap"];
    [r setValue:[NSNumber numberWithBool:t->numbers] forKey:@"numbers"];
    [r setValue:[NSNumber numberWithBool:active] forKey:@"active"];
    return r;
}
- (NSDictionary *)record:(LETab *)t draft:(NSString *)draft {
    NSMutableDictionary *r = [NSMutableDictionary dictionary];
    [r setValue:[NSNumber numberWithInt:2] forKey:@"version"];
    [r setValue:t->doc->identity forKey:@"id"];
    [r setValue:t->doc->versionKey forKey:@"versionKey"];
    [r setValue:t->doc->diskEncoding forKey:@"diskEncoding"];
    [r setValue:[NSNumber numberWithBool:t->doc->pendingBinding] forKey:@"pendingBinding"];
    [r setValue:[NSNumber numberWithBool:t->doc->requiresSave] forKey:@"requiresSave"];
    [r setValue:[NSNumber numberWithUnsignedInteger:t->doc->editRevision] forKey:@"revision"];
    [r setValue:t->doc->path forKey:@"path"];
    [r setValue:draft forKey:@"draft"];
    [r setValue:t->doc->buffer.encoding forKey:@"encoding"];
    [r setValue:t->doc->buffer.eol forKey:@"eol"];
    [r setValue:t->doc->buffer.fingerprint forKey:@"fingerprint"];
    [r setValue:[NSMutableArray array] forKey:@"views"];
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
        if (error) *error = @"Editor can’t keep drafts right now. Save your work yourself.";
        return NO;
    }
    NSMutableDictionary *documents = [NSMutableDictionary dictionary];
    for (LETab *t in tabs) {
        NSDictionary *record = [documents objectForKey:t->doc->identity];
        if (record) {
            [[record objectForKey:@"views"] addObject:[self viewRecord:t active:t == active]];
            continue;
        }
        NSString *draft = t->doc->dirty ? t->doc->draft : nil;
        if (t->doc->dirty && (!draft || t->doc->changed || ![[NSFileManager defaultManager] fileExistsAtPath:[self file:draft]])) {
            draft = [@"draft-" stringByAppendingString:[[NSUUID UUID] UUIDString]];
            if (![t->doc->buffer writeDraft:[self file:draft] error:error]) goto failed;
            [created addObject:draft];
        }
        record = [self record:t draft:draft];
        [[record objectForKey:@"views"] addObject:[self viewRecord:t active:t == active]];
        [documents setObject:record forKey:t->doc->identity];
        [records addObject:record];
    }
    [records addObjectsFromArray:unavailable];
    if (!Sync(directory) || ![records writeToFile:stage atomically:NO] ||
        chmod([stage fileSystemRepresentation],0600) || !Sync(stage) ||
        rename([stage fileSystemRepresentation], [manifest fileSystemRepresentation])) {
        if (error) *error = @"Editor can’t keep drafts right now. Save your work yourself.";
        unlink([stage fileSystemRepresentation]);
        goto failed;
    }
    if (!Sync(directory)) {
        if (error) *error = @"Editor can’t keep drafts right now. Save your work yourself.";
        return NO; // Either generation may be needed after a power loss.
    }
    for (LETab *t in tabs) {
        [t->doc->draft release];
        t->doc->draft = [[[documents objectForKey:t->doc->identity] objectForKey:@"draft"] copy];
        t->doc->changed = NO;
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
