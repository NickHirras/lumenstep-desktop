// SPDX-License-Identifier: GPL-2.0-or-later
// Text is found and read away from the main thread, like pages are drawn: a
// damaged PDF can keep that busy for good. Each reading has a thread and a PDF
// of its own. The main thread takes what has been read so far when it likes.

@interface LPReading ()
- (id)initWithCopy:(LPDocument *)document pages:(NSRange)pages query:(NSString *)text;
- (LPDocument *)copyLeft;
@end

// So many may be stuck in pages that never end. More would only heat the computer.
enum { LPReadersMost = 4 };
static int LPReadersBusy;

@implementation LPReading
- (id)initWithCopy:(LPDocument *)document pages:(NSRange)pages query:(NSString *)text {
    if ((self = [super init])) {
        lock = [NSCondition new];
        copy = [document retain];
        query = [text copy];
        at = taken = pages.location;
        end = NSMaxRange(pages);
        read = [NSMutableArray new];
        since = LMMotionNow();
    }
    return self;
}
- (void)dealloc {
    [lock release];
    [copy release];
    [query release];
    [read release];
    [super dealloc];
}

- (void)work:(id)unused {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [copy ensurePopplerLoaded];
    for (;;) {
        NSAutoreleasePool *each = [NSAutoreleasePool new];
        [lock lock];
        BOOL more = !stopped && at < end;
        since = LMMotionNow();
        [lock unlock];
        id found = nil;
        if (more) {
            @try { found = query ? (id)[copy searchText:query onPage:at] : (id)[copy readableTextForPage:at]; }
            @catch (NSException *exception) { }
        }
        [lock lock];
        if (more) {
            [read addObject:found ?: (query ? (id)[NSArray array] : (id)@"")];
            at++;
        }
        done = !more || at >= end;
        if (done) [lock broadcast];
        more = !done;
        [lock unlock];
        [each drain];
        if (!more) break;
    }
    __atomic_sub_fetch(&LPReadersBusy, 1, __ATOMIC_SEQ_CST);
    [pool drain];
    __atomic_sub_fetch(&LPDrawersBusy, 1, __ATOMIC_SEQ_CST);
}
- (void)start {
    __atomic_add_fetch(&LPDrawersBusy, 1, __ATOMIC_SEQ_CST);
    __atomic_add_fetch(&LPReadersBusy, 1, __ATOMIC_SEQ_CST);
    [NSThread detachNewThreadSelector:@selector(work:) toTarget:self withObject:nil];
}

- (BOOL)waitFor:(NSTimeInterval)time {
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:time];
    [lock lock];
    while (!done && [lock waitUntilDate:until]) { }
    BOOL ended = done;
    [lock unlock];
    return ended;
}
- (NSArray *)take:(NSUInteger)most {
    [lock lock];
    NSRange some = NSMakeRange(0, most ? MIN(most, [read count]) : [read count]);
    NSArray *pages = [read subarrayWithRange:some];
    [read removeObjectsInRange:some];
    taken += some.length;
    [lock unlock];
    return pages;
}
- (NSUInteger)pagesTaken { return taken; }
- (BOOL)isDone {
    [lock lock];
    BOOL ended = done && ![read count];
    [lock unlock];
    return ended;
}
- (NSTimeInterval)timeOnPage {
    [lock lock];
    NSTimeInterval time = done ? 0 : LMMotionNow() - since;
    [lock unlock];
    return time;
}
- (void)stop {
    [lock lock];
    stopped = YES;
    [lock unlock];
}
- (LPDocument *)copyLeft {
    [lock lock];
    LPDocument *left = done ? copy : nil;
    [lock unlock];
    return left;
}
@end

@implementation LPDocument (Reading)

- (LPReading *)readPages:(NSRange)pages find:(NSString *)query {
    if (kind != LPDocumentKindPDF || isLocked || NSMaxRange(pages) > pageCount || !pages.length) return nil;
    if (__atomic_load_n(&LPReadersBusy, __ATOMIC_SEQ_CST) >= LPReadersMost) return nil;
    LPWatchLeaving();
    // The PDF that the last reading was through with opens faster than another one.
    LPDocument *copy = [[[lastReading copyLeft] retain] autorelease] ?: [self drawingCopy];
    [copy->recognizedText release];
    copy->recognizedText = [recognizedText mutableCopy];
    LPReading *reading = [[[LPReading alloc] initWithCopy:copy pages:pages query:query] autorelease];
    [lastReading release];
    lastReading = [reading retain];
    [reading start];
    return reading;
}

// A page's text for something that cannot wait. Empty when it takes too long,
// and there the next time it is asked for.
- (NSString *)promptTextForPage:(NSUInteger)page {
    if (!promptText || promptPage != page) {
        BOOL asked = promptReading && promptPage == page;
        if (!asked) {
            [promptReading stop];
            [promptReading release];
            [promptText release];
            promptText = nil;
            promptPage = page;
            promptReading = [[self readPages:NSMakeRange(page, 1) find:nil] retain];
        }
        if (![promptReading waitFor:asked ? 0 : .2]) return @"";
        promptText = [[[promptReading take:0] lastObject] copy];
        [promptReading release];
        promptReading = nil;
    }
    return promptText ?: @"";
}

- (void)stopReading {
    [promptReading stop];
    [promptReading release];
    [promptText release];
    [lastReading release];
    promptReading = lastReading = nil;
    promptText = nil;
}

@end
