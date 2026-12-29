// SPDX-License-Identifier: GPL-2.0-or-later
#define _GNU_SOURCE
#import "LNRecognition.h"
#import "LNLibrary.h"
#import "../kit/LumenLifetime.h"
#import "../kit/LumenTask.h"
#include <cairo.h>
#include <math.h>
#include <sys/inotify.h>
#include <sys/mman.h>

static NSArray *selectedInk(NSDictionary *note, NSArray *selection) {
    if (![selection count]) return [NSArray array];
    NSSet *wanted = [NSSet setWithArray:selection];
    NSMutableArray *strokes = [NSMutableArray array];
    for (NSDictionary *o in [note objectForKey:@"objects"])
        if (LNIsHandwritingStroke(o) && [wanted containsObject:[o objectForKey:@"id"]]) [strokes addObject:o];
    return strokes;
}
NSArray *LNInkIDs(NSDictionary *note, NSArray *selection) {
    return [selectedInk(note,selection) valueForKey:@"id"];
}

static BOOL sameGroup(id entry, NSSet *ids) {
    if (![entry isKindOfClass:[NSDictionary class]]) return NO;
    id group = [entry objectForKey:@"ids"];
    return [group isKindOfClass:[NSArray class]] && [group count]==[ids count] &&
           [ids isEqualToSet:[NSSet setWithArray:group]];
}
NSString *LNInkText(NSDictionary *note, NSArray *ids) {
    if (![ids count]) return nil;
    NSSet *wanted = [NSSet setWithArray:ids];
    for (id entry in LNHandwriting(note)) if (sameGroup(entry,wanted)) {
        id text = [entry objectForKey:@"text"];
        if ([text isKindOfClass:[NSString class]]) return text;
    }
    return nil;
}

NSArray *LNIndexInk(NSArray *library, NSDictionary *result, NSString *confirmed) {
    NSDictionary *note = LNFind(library,[result objectForKey:@"id"]);
    NSArray *keys = [result objectForKey:@"ids"];
    if (LNLocked() || [[result objectForKey:@"cancelled"] boolValue] ||
        [note objectForKey:@"trash"] || ![[note objectForKey:@"revision"] isEqual:[result objectForKey:@"revision"]] ||
        ![keys isKindOfClass:[NSArray class]] || ![keys count] || [LNInkIDs(note,keys) count]!=[keys count] ||
        ![confirmed isKindOfClass:[NSString class]] || [confirmed length]>LNInkTextLimit ||
        [confirmed rangeOfString:[NSString stringWithFormat:@"%C",(unichar)0]].location!=NSNotFound) return nil;
    NSString *text = [confirmed stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([(LNInkText(note,keys) ?: @"") isEqual:text]) return library;
    NSSet *wanted = [NSSet setWithArray:keys];
    NSMutableArray *entries = [NSMutableArray array];
    for (id entry in LNHandwriting(note)) if (!sameGroup(entry,wanted)) [entries addObject:entry];
    if ([text length]) [entries addObject:[NSDictionary dictionaryWithObjectsAndKeys:
        [NSArray arrayWithArray:keys],@"ids",[NSString stringWithString:text],@"text",nil]];
    return LNChange(library,[note objectForKey:@"id"],@"handwriting",[NSArray arrayWithArray:entries]);
}

// Recognition uses high-contrast centerlines on a fresh white surface.
// There is no paper, background image, unselected stroke, nib grain or text.
// Neither the current zoom nor a white or translucent pigment alters the input.
static cairo_status_t writePNG(void *handle, const unsigned char *bytes, unsigned length) {
    @try {
        [(NSFileHandle *)handle writeData:[NSData dataWithBytesNoCopy:(void *)bytes length:length freeWhenDone:NO]];
    } @catch (NSException *error) {
        return CAIRO_STATUS_WRITE_ERROR;
    }
    return CAIRO_STATUS_SUCCESS;
}

enum { LNInkPointLimit = 200000 };

static BOOL renderInk(NSArray *strokes, NSFileHandle *output) {
    CGFloat left = INFINITY, right = -INFINITY, top = INFINITY, bottom = -INFINITY;
    NSUInteger remaining = LNInkPointLimit;
    for (NSDictionary *stroke in strokes) {
        NSArray *points = [stroke objectForKey:@"points"];
        if (![points isKindOfClass:[NSArray class]] || ![points count] || [points count]>remaining) return NO;
        remaining -= [points count];
        for (NSArray *p in points) {
            if (![p isKindOfClass:[NSArray class]] || [p count]<2 ||
                ![[p objectAtIndex:0] isKindOfClass:[NSNumber class]] ||
                ![[p objectAtIndex:1] isKindOfClass:[NSNumber class]]) return NO;
            CGFloat x = [[p objectAtIndex:0] doubleValue], y = [[p objectAtIndex:1] doubleValue];
            if (!isfinite(x) || !isfinite(y)) return NO;
            left = MIN(left,x); right = MAX(right,x);
            top = MIN(top,y); bottom = MAX(bottom,y);
        }
    }
    CGFloat w = right-left, h = bottom-top;
    if (!(w>0 && h>0 && isfinite(w) && isfinite(h))) return NO;
    // Bound the scratch raster to 4 megapixels. Leave a clear border even
    // when the writing touches the edge of the selection.
    CGFloat scale = MIN(12,MAX(2,100/h));
    scale = MIN(scale,MIN(3000/w,2000/h));
    if (w*scale*h*scale>3600000) scale = sqrt(3600000/w/h);
    if (!(scale>0) || w*scale<8 || h*scale<8) return NO;
    int pad = 24;
    cairo_surface_t *surface = cairo_image_surface_create(CAIRO_FORMAT_RGB24,ceil(w*scale)+2*pad,ceil(h*scale)+2*pad);
    cairo_t *cr = cairo_create(surface);
    cairo_set_source_rgb(cr,1,1,1); cairo_paint(cr);
    cairo_set_source_rgb(cr,0,0,0);
    cairo_set_line_width(cr,MAX(2,MIN(8,scale*2)));
    cairo_set_line_cap(cr,CAIRO_LINE_CAP_ROUND);
    cairo_set_line_join(cr,CAIRO_LINE_JOIN_ROUND);
    for (NSDictionary *stroke in strokes) {
        NSArray *points = [stroke objectForKey:@"points"];
        NSArray *first = [points firstObject];
        cairo_move_to(cr,pad+([[first objectAtIndex:0] doubleValue]-left)*scale,
                         pad+([[first objectAtIndex:1] doubleValue]-top)*scale);
        for (NSArray *p in points)
            cairo_line_to(cr,pad+([[p objectAtIndex:0] doubleValue]-left)*scale,
                             pad+([[p objectAtIndex:1] doubleValue]-top)*scale);
        cairo_stroke(cr);
    }
    BOOL ok = cairo_status(cr)==CAIRO_STATUS_SUCCESS &&
        cairo_surface_write_to_png_stream(surface,writePNG,output)==CAIRO_STATUS_SUCCESS;
    cairo_destroy(cr);
    cairo_surface_destroy(surface);
    return ok;
}

// Keep both streams in anonymous memory. A canceled or failed process
// cannot leave a searchable copy of the selection in a temporary folder.
static NSFileHandle *scratch(void) {
    int fd = memfd_create("notes-ink",MFD_CLOEXEC);
    return fd<0 ? nil : [[[NSFileHandle alloc] initWithFileDescriptor:fd closeOnDealloc:YES] autorelease];
}

@interface NSObject (LNRecognitionOwner)
- (void)recognitionFinished:(NSDictionary *)result;
- (void)libraryInkFinished:(NSArray *)results;
@end

@interface LNRecognition : NSObject {
    NSWindow *window;
    id owner;
    LMActivity *activity;
    NSArray *ink;
    NSMutableDictionary *result;
    NSTask *running;
    BOOL stopped, keepGaps;
}
- (void)beginIn:(NSWindow *)source owner:(id)controller label:(NSString *)label;
- (void)start:(NSDictionary *)note ink:(NSArray *)strokes window:(NSWindow *)source owner:(id)controller table:(BOOL)table;
@end

@implementation LNRecognition
- (void)dealloc {
    [window release]; [owner release]; [ink release]; [result release];
    [super dealloc];
}
- (void)show:(id)sender {
    [NSApp activateIgnoringOtherApps:YES];
    if ([window isMiniaturized]) [window deminiaturize:self];
    [window makeKeyAndOrderFront:self];
}
- (void)stop:(LMActivity *)sender {
    @synchronized (self) {
        stopped = YES;
        if ([running isRunning]) [running terminate];
    }
}
- (void)finish:(id)unused {
    BOOL cancelled = stopped || LNLocked();
    [result setObject:[NSNumber numberWithBool:cancelled] forKey:@"cancelled"];
    if (cancelled) {
        [result setObject:@"" forKey:@"text"];
        [result removeObjectForKey:@"error"];
    }
    NSDictionary *reply = [NSDictionary dictionaryWithDictionary:result];
    id target = [[owner retain] autorelease];
    [activity finish];
    [target recognitionFinished:reply];
}
- (BOOL)cancelled {
    BOOL locked = LNLocked();
    @synchronized (self) {
        if (locked) stopped = YES;
        return stopped;
    }
}
- (NSString *)recognize:(NSFileHandle *)input output:(NSFileHandle *)output errors:(NSFileHandle *)errors {
    [input seekToFileOffset:0];
    NSTask *task = [[[NSTask alloc] init] autorelease];
    [task setLaunchPath:@"/usr/bin/timeout"];
    [task setArguments:[NSArray arrayWithObjects:@"-k",@"1",@"12",@"/usr/bin/tesseract",@"stdin",@"stdout",
        @"-l",@"eng",@"--dpi",@"300",@"--psm",@"6",@"-c",keepGaps ? @"preserve_interword_spaces=1" : @"preserve_interword_spaces=0",nil]];
    [task setEnvironment:[NSDictionary dictionaryWithObjectsAndKeys:@"C.UTF-8",@"LANG",@"1",@"OMP_THREAD_LIMIT",nil]];
    [task setStandardInput:input];
    [task setStandardOutput:output];
    [task setStandardError:errors];
    if ([self cancelled]) return nil;
    [task launch];
    BOOL ended = NO;
    @try {
        @synchronized (self) {
            running = task;
            if (stopped && [task isRunning]) [task terminate];
        }
        ended = LMTaskEnded(task);
    }
    @finally { @synchronized (self) { running = nil; } }
    if (!ended || [task terminationStatus] || [output seekToEndOfFile]>4*LNInkTextLimit) return nil;
    [output seekToFileOffset:0];
    NSString *raw = [[[NSString alloc] initWithData:[output readDataToEndOfFile] encoding:NSUTF8StringEncoding] autorelease];
    NSString *text = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return [text length] && [text length]<=LNInkTextLimit &&
        [text rangeOfString:[NSString stringWithFormat:@"%C",(unichar)0]].location==NSNotFound ? text : nil;
}
- (NSString *)readInk:(NSArray *)strokes {
    // A selection may be requested during a scan. Only workers take this
    // lock, one raster and one recognizer at a time, never the Stop action.
    @synchronized ([LNRecognition class]) {
        if ([self cancelled]) return nil;
        NSFileHandle *input = scratch(), *output = scratch();
        NSFileHandle *errors = [NSFileHandle fileHandleForWritingAtPath:@"/dev/null"];
        @try {
            if (!input || !output || !errors || !renderInk(strokes,input)) return nil;
            return [self recognize:input output:output errors:errors];
        } @finally {
            // GNUstep can retain a finished task until the worker exits.
            [input closeFile];
            [output closeFile];
            [errors closeFile];
        }
    }
}
- (void)work:(id)unused {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSString *text = nil;
    @try {
        if (![[result objectForKey:@"text"] length]) text = [self readInk:ink];
    } @catch (NSException *e) {
        // A missing recognizer must not prevent entering search words.
    }
    if (text) [result setObject:text forKey:@"text"];
    if (![[result objectForKey:@"text"] length])
        [result setObject:@"Couldn’t read this handwriting. Type the words to search for." forKey:@"error"];
    [self performSelectorOnMainThread:@selector(finish:) withObject:nil waitUntilDone:NO];
    [pool drain];
}
- (void)beginIn:(NSWindow *)source owner:(id)controller label:(NSString *)label {
    window = [source retain]; owner = [controller retain];
    activity = [LMActivity begin:label owner:self show:@selector(show:) stop:@selector(stop:)];
    [activity setAppIdentifier:@"org.lumenstep.notes"];
}
- (void)start:(NSDictionary *)note ink:(NSArray *)strokes window:(NSWindow *)source owner:(id)controller table:(BOOL)table {
    keepGaps = table;
    ink = [strokes copy];
    NSArray *ids = [ink valueForKey:@"id"];
    result = [[NSMutableDictionary alloc] initWithObjectsAndKeys:
        [note objectForKey:@"id"],@"id",[note objectForKey:@"revision"],@"revision",ids,@"ids",
        LNInkText(note,ids) ?: @"",@"text",nil];
    [self beginIn:source owner:controller label:@"Reading handwriting on this device"];
    @try {
        [NSThread detachNewThreadSelector:@selector(work:) toTarget:self withObject:nil];
    } @catch (NSException *exception) {
        [result setObject:@"Couldn’t start recognition. Type the words to search for." forKey:@"error"];
        [self performSelector:@selector(finish:) withObject:nil afterDelay:0];
    }
}
@end

BOOL LNRecognizeInk(NSDictionary *note, NSArray *selectedIDs, NSWindow *window, id owner, BOOL table) {
    if (![owner respondsToSelector:@selector(recognitionFinished:)] || LNLocked() ||
        ![note objectForKey:@"id"] || ![note objectForKey:@"revision"] || [note objectForKey:@"trash"]) return NO;
    NSArray *ink = selectedInk(note,selectedIDs);
    if (![ink count]) return NO;
    LNRecognition *job = [[[LNRecognition alloc] init] autorelease];
    [job start:note ink:ink window:window owner:owner table:table];
    return YES;
}

// One group per note: LNIndexInk advances that note's revision. A prior
// reading of *any* subset reserves its strokes, even on a shared note.
static NSArray *unindexedInk(NSDictionary *note) {
    if ([note objectForKey:@"trash"]) return nil;
    for (NSString *field in [NSArray arrayWithObjects:@"id",@"revision",nil]) {
        id value = [note objectForKey:field];
        if (![value isKindOfClass:[NSString class]] || ![value length]) return nil;
    }
    NSMutableSet *indexed = [NSMutableSet set];
    for (id entry in LNHandwriting(note)) {
        if (![entry isKindOfClass:[NSDictionary class]]) continue;
        id ids = [entry objectForKey:@"ids"];
        if ([ids isKindOfClass:[NSArray class]]) [indexed addObjectsFromArray:ids];
    }
    NSMutableArray *strokes = [NSMutableArray array];
    for (NSDictionary *item in [note objectForKey:@"objects"]) {
        if (!LNIsHandwritingStroke(item)) continue;
        id key = [item objectForKey:@"id"];
        if (![key isKindOfClass:[NSString class]] || ![key length]) return nil;
        if ([indexed containsObject:key]) continue;
        if ([strokes count]>=LNInkPointLimit) return nil;
        [strokes addObject:item];
    }
    return strokes;
}

// Main thread only. Keep a second invocation from starting another worker.
static BOOL readingLibrary;

@interface LNLibraryRecognition : LNRecognition <RunLoopEvents> {
    int watch;
}
- (BOOL)startLibrary:(NSArray *)library window:(NSWindow *)source owner:(id)controller;
@end

@implementation LNLibraryRecognition
// Catch even a brief lock while Tesseract is running. LNLocked also checks
// the marker at start, between notes, before launch and before delivery.
- (void)checkLock {
    char bytes[4096] __attribute__((aligned(__alignof__(struct inotify_event))));
    ssize_t count;
    while (watch>=0 && (count=read(watch,bytes,sizeof bytes))>0) {
        for (char *p=bytes; p<bytes+count;) {
            struct inotify_event *event = (struct inotify_event *)p;
            if ((event->mask & IN_Q_OVERFLOW) || (event->len && !strcmp(event->name,"locked"))) {
                [activity stop:nil];
                return;
            }
            p += sizeof *event + event->len;
        }
    }
}
- (void)receivedEvent:(void *)data type:(RunLoopEventType)type extra:(void *)extra forMode:(NSString *)mode {
    [self checkLock];
}
- (void)watchLock:(BOOL)enable {
    if (enable) {
        watch = inotify_init1(IN_NONBLOCK|IN_CLOEXEC);
        if (watch<0) return;
        NSDictionary *env = [[NSProcessInfo processInfo] environment];
        for (NSString *name in [NSArray arrayWithObjects:@"LUMEN_RUN",@"XDG_RUNTIME_DIR",nil]) {
            NSString *dir = [env objectForKey:name];
            if ([dir isAbsolutePath]) inotify_add_watch(watch,[dir fileSystemRepresentation],IN_CREATE|IN_MOVED_TO);
        }
    }
    if (watch<0) return;
    NSRunLoop *loop = [NSRunLoop mainRunLoop];
    for (NSString *mode in [NSArray arrayWithObjects:NSDefaultRunLoopMode,NSModalPanelRunLoopMode,NSEventTrackingRunLoopMode,nil]) {
        if (enable) [loop addEvent:(void *)(intptr_t)watch type:ET_RDESC watcher:self forMode:mode];
        else [loop removeEvent:(void *)(intptr_t)watch type:ET_RDESC forMode:mode all:NO];
    }
    if (!enable) { close(watch); watch = -1; }
}
- (void)completeLibrary:(NSArray *)results {
    [self checkLock];
    [self watchLock:NO];
    id target = [[owner retain] autorelease];
    NSArray *reply = [self cancelled] ? [NSArray array] : [NSArray arrayWithArray:results];
    readingLibrary = NO;
    [activity finish];
    [target libraryInkFinished:reply];
}
- (void)checked:(NSNumber *)count {
    [activity setProgressCompleted:[count integerValue] total:[activity totalUnits]];
}
- (void)scan:(NSArray *)library {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSMutableArray *results = [NSMutableArray array];
    NSUInteger checked = 0, interval = 1+([library count]-1)/100;
    for (NSDictionary *note in library) {
        NSAutoreleasePool *item = [NSAutoreleasePool new];
        if ([self cancelled]) { [item drain]; break; }
        @try {
            NSArray *strokes = unindexedInk(note);
            NSString *text = [strokes count] ? [self readInk:strokes] : nil;
            if (text) [results addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                [note objectForKey:@"id"],@"id",[note objectForKey:@"revision"],@"revision",
                [strokes valueForKey:@"id"],@"ids",text,@"text",nil]];
        } @catch (NSException *exception) {
            // Leave an unreadable note available for a later manual reading.
        }
        // Measure notes checked, never announce titles or recognized words.
        checked++;
        if (checked % interval==0 && checked<[library count])
            [self performSelectorOnMainThread:@selector(checked:) withObject:[NSNumber numberWithUnsignedInteger:checked]
                waitUntilDone:YES];
        [item drain];
    }
    [self performSelectorOnMainThread:@selector(completeLibrary:) withObject:results waitUntilDone:NO];
    [pool drain];
}
- (BOOL)startLibrary:(NSArray *)library window:(NSWindow *)source owner:(id)controller {
    readingLibrary = YES;
    [self beginIn:source owner:controller label:@"Checking notes for handwriting on this device"];
    [activity setProgressCompleted:0 total:[library count]];
    [self watchLock:YES];
    @try {
        [NSThread detachNewThreadSelector:@selector(scan:) toTarget:self withObject:[[library copy] autorelease]];
    } @catch (NSException *exception) {
        [self watchLock:NO];
        readingLibrary = NO;
        [activity finish];
        return NO;
    }
    return YES;
}
@end

BOOL LNReadLibraryInk(NSArray *library, NSWindow *window, id owner) {
    if (![NSThread isMainThread] || readingLibrary || ![owner respondsToSelector:@selector(libraryInkFinished:)] ||
        ![library count] || LNLocked()) return NO;
    LNLibraryRecognition *job = [[[LNLibraryRecognition alloc] init] autorelease];
    return [job startLibrary:library window:window owner:owner];
}
