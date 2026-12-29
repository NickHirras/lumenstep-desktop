// SPDX-License-Identifier: GPL-2.0-or-later
#define _GNU_SOURCE
#import "LNJobs.h"
#import "LNBundle.h"
#import "LNDiagram.h"
#import "LNExport.h"
#import "LNGeometry.h"
#import "../kit/LumenLifetime.h"
#import "../kit/LumenTask.h"
#include <fcntl.h>
#include <stdio.h>
#include <unistd.h>

@interface NSObject (LNJobOwner)
- (void)jobMessage:(NSString *)message;
@end

// The activity owns the job until the worker reports back. Closing the window
// or switching notes cannot change which revision or selection is used.
@interface LNJob : NSObject {
    NSDictionary *note;
    NSString *format, *path, *action, *question;
    NSData *sharedTarget;
    NSWindow *window;
    id owner;
    LMActivity *activity;
    BOOL canceled, committing;
}
- (id)initWithNote:(NSDictionary *)revision window:(NSWindow *)source owner:(id)target;
- (void)share:(NSString *)command source:(NSDictionary *)source question:(NSString *)reviewed;
- (void)save:(NSString *)type;
@end

@implementation LNJob
- (id)initWithNote:(NSDictionary *)revision window:(NSWindow *)source owner:(id)target {
    if ((self = [super init])) {
        note = [revision copy];
        window = [source retain];
        owner = [target retain];
    }
    return self;
}
- (void)dealloc {
    [note release];
    [window release];
    [owner release];
    [format release];
    [path release];
    [action release];
    [question release];
    [sharedTarget release];
    [super dealloc];
}

- (void)show:(id)sender {
    [NSApp activateIgnoringOtherApps:YES];
    if ([window isMiniaturized]) [window deminiaturize:self];
    [window makeKeyAndOrderFront:self];
}

// Once publication or the handoff starts, only its result can say what
// happened. Never hold this lock across a disk operation or a helper call.
- (void)stop:(LMActivity *)sender {
    @synchronized (self) {
        if (!committing) { canceled = YES; return; }
    }
    [sender stopFailed];
}
- (BOOL)beginCommit {
    @synchronized (self) {
        if (canceled) return NO;
        committing = YES;
        return YES;
    }
}
- (BOOL)isCanceled {
    @synchronized (self) { return canceled; }
}
- (void)finish:(NSString *)message {
    @try {
        [owner jobMessage:message];
    } @finally {
        [activity finish];
    }
}

- (BOOL)containsReferences {
    for (NSDictionary *item in [note objectForKey:@"objects"])
        if ([[item objectForKey:@"type"] isEqual:@"reference"]) return YES;
    return NO;
}
// Pin the destination directory and publish a complete, private file in a
// single step. Even a symlink created after the panel closes wins the name.
- (NSString *)publish:(NSData *)bytes {
    NSString *failure = @"Couldn’t export the note. Check the free space or choose another folder.";
    NSString *name = [path lastPathComponent];
    NSString *stage = [@".notes-" stringByAppendingString:[[NSUUID UUID] UUIDString]];
    const char *temp = [stage fileSystemRepresentation], *dest = [name fileSystemRepresentation];
    int dir = open([[path stringByDeletingLastPathComponent] fileSystemRepresentation],
                   O_DIRECTORY | O_PATH | O_CLOEXEC);
    if (dir < 0) return failure;
    int fd = openat(dir, temp, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
    if (fd < 0) { close(dir); return failure; }

    const unsigned char *p = [bytes bytes];
    NSUInteger left = [bytes length];
    while (left && ![self isCanceled]) {
        ssize_t count = write(fd, p, MIN(left, 1024 * 1024));
        if (count < 0 && errno == EINTR) continue;
        if (count <= 0) break;
        p += count;
        left -= count;
    }
    BOOL ready = !left && ![self isCanceled] && fsync(fd) == 0;
    if (close(fd)) ready = NO;
    if (ready && [self beginCommit]) {
        if (renameat2(dir, temp, dir, dest, RENAME_NOREPLACE) == 0) {
            close(dir);
            if ([self containsReferences])
                return [NSString stringWithFormat:@"Exported “%@”. Linked notes and excerpts appear as placeholders.", name];
            return [NSString stringWithFormat:@"Exported “%@”.", name];
        }
        if (errno == EEXIST)
            failure = @"That name is already in use. Export again with a different name.";
    }
    unlinkat(dir, temp, 0);
    close(dir);
    return failure;
}

// Plain text stays literal, including Markdown punctuation. Never include the
// note title, collection names or other metadata in an Assistant attachment.
- (NSData *)selectionText {
    NSMutableArray *lines = [NSMutableArray array];
    for (NSDictionary *item in [note objectForKey:@"objects"]) {
        NSString *kind = [item objectForKey:@"type"], *line = [item objectForKey:@"text"] ?: @"";
        if ([kind isEqual:@"check"])
            line = [NSString stringWithFormat:@"- [%@] %@", [[item objectForKey:@"checked"] boolValue] ? @"x" : @" ", line];
        else if (![kind isEqual:@"text"]) return nil;
        [lines addObject:line];
    }
    return [[lines componentsJoinedByString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding];
}

// The selection can contain links, source paths and private readings. Derive
// the optional object index from selected shapes and connectors alone. In
// particular, a connector's endpoints may be outside the selection.
- (NSData *)inkHeader {
    NSMutableDictionary *header = [NSMutableDictionary dictionaryWithObject:question forKey:@"question"];
    if (sharedTarget) {
        NSMutableDictionary *graph = [NSMutableDictionary dictionary];
        for (NSDictionary *item in [note objectForKey:@"objects"]) {
            if ((!LNShape(item) && !LNConnector(item)) || !LNDiagramKey(LNKey(item))) continue;
            NSString *label = [item objectForKey:@"text"];
            if (!LNDiagramLabel(label, LNShape(item) ? 80 : 32)) label = @"";
            [graph setObject:label forKey:LNKey(item)];
            if ([graph count] == 64) break;
        }
        [header setObject:graph forKey:@"graph"];
    }
    return [NSJSONSerialization dataWithJSONObject:header options:0 error:NULL];
}

- (NSString *)stage:(NSData *)bytes text:(BOOL)text {
    if ([bytes length] > (text ? 128 * 1024 : 16 * 1024 * 1024))
        return @"The selection is too large for Assistant. Select a smaller part.";
    NSString *helper = @"/usr/lib/lumenstep/work/notes/ask-assistant";
    if (![[NSFileManager defaultManager] isExecutableFileAtPath:helper])
        helper = @"/work/notes/ask-assistant";
    if (![[NSFileManager defaultManager] isExecutableFileAtPath:helper])
        return @"Assistant is unavailable. Check the LumenStep installation.";

    NSData *ink = question ? [self inkHeader] : nil;
    if (question && !ink) return @"Couldn’t prepare the question. Check the text and try again.";
    NSTask *task = [[[NSTask alloc] init] autorelease];
    [task setLaunchPath:helper];
    NSMutableArray *arguments = [NSMutableArray arrayWithObjects:@"--action", action, nil];
    if (text) [arguments addObject:@"--text"];
    if (sharedTarget) [arguments addObject:@"--shared"];
    [task setArguments:arguments];
    NSPipe *input = [NSPipe pipe], *output = [NSPipe pipe];
    [task setStandardInput:input];
    [task setStandardOutput:output];
    if (![self beginCommit]) return nil;
    [task launch];
    BOOL sent = YES;
    @try {
        NSFileHandle *pipe = [input fileHandleForWriting];
        if (sharedTarget) {
            [pipe writeData:sharedTarget];
            [pipe writeData:[NSData dataWithBytes:"\n" length:1]];
        }
        if (ink) {
            [pipe writeData:ink];
            [pipe writeData:[NSData dataWithBytes:"\n" length:1]];
        }
        if (bytes) [pipe writeData:bytes];
    } @catch (NSException *exception) {
        sent = NO; // The helper can close early and still explain why.
    } @finally {
        [[input fileHandleForWriting] closeFile];
    }
    NSData *reply = [[output fileHandleForReading] readDataToEndOfFile];
    BOOL ended = LMTaskEnded(task);
    id result = [reply length] ? [NSJSONSerialization JSONObjectWithData:reply options:0 error:NULL] : nil;
    if ([result isKindOfClass:[NSDictionary class]]) {
        if (sent && ended && ![task terminationStatus] && [[result objectForKey:@"ok"] boolValue] &&
            [[result objectForKey:@"staged"] boolValue]) {
            if ([action isEqual:@"create"])
                return @"Describe what to create in Assistant. Use File → Attach Folder… to include a project.";
            if ([self containsReferences])
                return @"Linked notes and excerpts appear as placeholders. Review the draft in Assistant.";
            return @"Review the draft in Assistant before sending.";
        }
        NSString *error = [result objectForKey:@"error"];
        if ([error isKindOfClass:[NSString class]] && [error length]) return error;
    }
    return @"Couldn’t confirm the draft. Check Assistant before trying again.";
}

- (NSString *)performJob {
    NSError *error = nil;
    if ([action isEqual:@"create"]) return [self stage:nil text:NO];
    NSData *bytes = !path && !question && ![action isEqual:@"wireframe"] ? [self selectionText] : nil;
    BOOL text = bytes != nil;
    if ([format isEqual:LNBundleExtension]) bytes = LNBundleExport(note, &error);
    else if (!bytes) bytes = LNExport(note, format ?: @"png", &error);
    if (!bytes) return [error localizedDescription] ?: @"Couldn’t prepare the note. Try a smaller selection.";
    if ([self isCanceled]) return nil;
    return path ? [self publish:bytes] : [self stage:bytes text:text];
}

- (void)work:(id)unused {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSString *message = nil;
    @try {
        if (![self isCanceled]) message = [self performJob];
    } @catch (NSException *exception) {
        message = path ? @"Couldn’t export the note. Try another format."
                       : @"Couldn’t prepare the draft. Check Assistant and try again.";
    }
    @synchronized (self) {
        if (canceled) message = path ? @"Export canceled." : @"Sharing canceled.";
        committing = YES;
    }
    [self performSelectorOnMainThread:@selector(finish:) withObject:message waitUntilDone:NO];
    [pool drain];
}

- (void)start:(NSString *)label {
    activity = [LMActivity begin:label owner:self show:@selector(show:) stop:@selector(stop:)];
    [activity setAppIdentifier:@"org.lumenstep.notes"];
    @try {
        [NSThread detachNewThreadSelector:@selector(work:) toTarget:self withObject:nil];
    } @catch (NSException *exception) {
        [self finish:@"Couldn’t start this task. Try again."];
    }
}
- (void)share:(NSString *)command source:(NSDictionary *)source question:(NSString *)reviewed {
    if (![command isEqual:@"create"] && ![[note objectForKey:@"objects"] count]) {
        [owner jobMessage:@"Select something to share with Assistant."];
        return;
    }
    action = [command copy];
    if ([action isEqual:@"ink"]) {
        if (![reviewed isKindOfClass:[NSString class]] || [reviewed length] > 8192 ||
            ![[reviewed stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] length]) {
            [owner jobMessage:@"Enter a question of up to 8,192 characters."];
            return;
        }
        question = [reviewed copy];
    }
    // LNKeep gives the selection its own identity. Use only the current
    // view's grant, never a linked original's. Keep IDs off the command line.
    if ([[source objectForKey:@"shared"] boolValue] && ![source objectForKey:@"trash"] &&
        [[NSArray arrayWithObjects:@"diagram", @"checklist", @"summarize", @"transcribe", @"ink", nil] containsObject:action]) {
        NSArray *target = [NSArray arrayWithObjects:[source objectForKey:@"id"], [source objectForKey:@"revision"], nil];
        sharedTarget = [[NSJSONSerialization dataWithJSONObject:target options:0 error:NULL] retain];
        if (!sharedTarget) {
            [owner jobMessage:@"Couldn’t identify the shared note. Reopen it and try again."];
            return;
        }
    }
    [self start:@"Preparing a draft for Assistant"];
}

- (void)save:(NSString *)type {
    if (![[NSArray arrayWithObjects:@"png", @"svg", @"pdf", @"md", @"json", LNBundleExtension, nil] containsObject:type]) {
        [owner jobMessage:@"Choose PNG, SVG, PDF, Markdown or JSON."];
        return;
    }
    format = [type copy];
    NSString *stem = [[note objectForKey:@"title"] stringByReplacingOccurrencesOfString:@"/" withString:@"-"];
    stem = [[stem componentsSeparatedByCharactersInSet:[NSCharacterSet controlCharacterSet]] componentsJoinedByString:@" "];
    stem = [stem stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    // Leave room for the extension even if the title uses multibyte characters.
    if ([stem length] > 60) stem = [stem substringToIndex:[stem rangeOfComposedCharacterSequenceAtIndex:60].location];
    if (![stem length] || [stem hasPrefix:@"."] || [stem hasPrefix:@"~"]) stem = @"Note";
    NSString *name = [stem stringByAppendingPathExtension:format];
    NSSavePanel *panel = [NSSavePanel savePanel];
    NSString *label = [format isEqual:@"md"] ? @"Markdown" : [format uppercaseString];
    [panel setTitle:[format isEqual:LNBundleExtension] ? @"Export Editable Notebook" :
        [NSString stringWithFormat:@"Export Note as %@", label]];
    [panel setPrompt:@"Export"];
    [panel setAllowedFileTypes:[NSArray arrayWithObject:format]];
    [panel setAllowsOtherFileTypes:NO];
    [panel setExtensionHidden:NO];
    if ([panel runModalForDirectory:nil file:name relativeToWindow:window] != NSOKButton) return;
    path = [[panel filename] copy];
    if (![path isAbsolutePath] || ![[[path pathExtension] lowercaseString] isEqual:format]) {
        [owner jobMessage:[NSString stringWithFormat:@"Choose a filename ending in .%@.", format]];
        return;
    }
    [self start:@"Exporting note"];
}
@end

void LNShareSelection(NSDictionary *selection, NSDictionary *source, NSString *action, id owner) {
    LNJob *job = [[LNJob alloc] initWithNote:selection window:[NSApp mainWindow] owner:owner];
    [job share:action source:source question:nil];
    [job release];
}

void LNAskInk(NSDictionary *selection, NSDictionary *source, NSString *question, id owner) {
    LNJob *job = [[LNJob alloc] initWithNote:selection window:[NSApp mainWindow] owner:owner];
    [job share:@"ink" source:source question:question];
    [job release];
}

void LNCreateWithAssistant(id owner) {
    LNShareSelection(nil, nil, @"create", owner);
}

void LNExportNote(NSDictionary *note, NSString *format, NSWindow *window, id owner) {
    LNJob *job = [[LNJob alloc] initWithNote:note window:window owner:owner];
    [[LMLifetime shared] beginCommand];
    @try {
        [job save:format];
    } @finally {
        [[LMLifetime shared] endCommand];
        [job release];
    }
}
