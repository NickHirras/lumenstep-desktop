// SPDX-License-Identifier: GPL-2.0-or-later
#define _GNU_SOURCE
#import "LNRecognition.h"
#import "LNLibrary.h"
#import "../kit/LumenLifetime.h"
#import "../kit/LumenTask.h"
#include <cairo.h>
#include <math.h>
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

static BOOL renderInk(NSArray *strokes, NSFileHandle *output) {
    CGFloat left = INFINITY, right = -INFINITY, top = INFINITY, bottom = -INFINITY;
    NSUInteger remaining = 200000;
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
@end

@interface LNRecognition : NSObject {
    NSWindow *window;
    id owner;
    LMActivity *activity;
    NSArray *ink;
    NSMutableDictionary *result;
    NSTask *running;
    BOOL stopped;
}
- (void)start:(NSDictionary *)note ink:(NSArray *)strokes window:(NSWindow *)source owner:(id)controller;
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
- (NSString *)readInk {
    @synchronized (self) { if (stopped) return nil; }
    NSFileHandle *input = scratch(), *output = scratch();
    if (!input || !output || !renderInk(ink,input)) return nil;
    [input seekToFileOffset:0];
    NSTask *task = [[[NSTask alloc] init] autorelease];
    [task setLaunchPath:@"/usr/bin/timeout"];
    [task setArguments:[NSArray arrayWithObjects:@"-k",@"1",@"12",@"/usr/bin/tesseract",@"stdin",@"stdout",
        @"-l",@"eng",@"--dpi",@"300",@"--psm",@"6",nil]];
    [task setEnvironment:[NSDictionary dictionaryWithObjectsAndKeys:@"C.UTF-8",@"LANG",@"1",@"OMP_THREAD_LIMIT",nil]];
    [task setStandardInput:input];
    [task setStandardOutput:output];
    [task setStandardError:[NSFileHandle fileHandleWithNullDevice]];
    if (LNLocked()) return nil;
    @synchronized (self) { if (stopped) return nil; }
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
    return [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}
- (void)work:(id)unused {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSString *text = nil;
    @try {
        if (![[result objectForKey:@"text"] length]) text = [self readInk];
    } @catch (NSException *e) {
        // A missing recognizer must not prevent entering search words.
    }
    if ([text length] && [text length]<=LNInkTextLimit) [result setObject:text forKey:@"text"];
    if (![[result objectForKey:@"text"] length])
        [result setObject:@"Couldn’t read this handwriting. Type the words to search for." forKey:@"error"];
    [self performSelectorOnMainThread:@selector(finish:) withObject:nil waitUntilDone:NO];
    [pool drain];
}
- (void)start:(NSDictionary *)note ink:(NSArray *)strokes window:(NSWindow *)source owner:(id)controller {
    window = [source retain]; owner = [controller retain]; ink = [strokes copy];
    NSArray *ids = [ink valueForKey:@"id"];
    result = [[NSMutableDictionary alloc] initWithObjectsAndKeys:
        [note objectForKey:@"id"],@"id",[note objectForKey:@"revision"],@"revision",ids,@"ids",
        LNInkText(note,ids) ?: @"",@"text",nil];
    activity = [LMActivity begin:@"Reading handwriting on this device" owner:self show:@selector(show:) stop:@selector(stop:)];
    [activity setAppIdentifier:@"org.lumenstep.notes"];
    @try {
        [NSThread detachNewThreadSelector:@selector(work:) toTarget:self withObject:nil];
    } @catch (NSException *exception) {
        [result setObject:@"Couldn’t start recognition. Type the words to search for." forKey:@"error"];
        [self performSelector:@selector(finish:) withObject:nil afterDelay:0];
    }
}
@end

BOOL LNRecognizeInk(NSDictionary *note, NSArray *selectedIDs, NSWindow *window, id owner) {
    if (![owner respondsToSelector:@selector(recognitionFinished:)] || LNLocked() ||
        ![note objectForKey:@"id"] || ![note objectForKey:@"revision"] || [note objectForKey:@"trash"]) return NO;
    NSArray *ink = selectedInk(note,selectedIDs);
    if (![ink count]) return NO;
    LNRecognition *job = [[[LNRecognition alloc] init] autorelease];
    [job start:note ink:ink window:window owner:owner];
    return YES;
}
