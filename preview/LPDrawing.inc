// SPDX-License-Identifier: GPL-2.0-or-later
// Pages are drawn away from the main thread. A map, a scan or a damaged PDF
// can take seconds for one page, or never end, and the window must go on
// answering. Each document has one worker with a PDF of its own, since two
// threads may not share one. What was asked for last is drawn first.

@interface LPDrawing : NSObject {
@public
    NSString *key;          // nil for a look at whether the page is a scan
    NSUInteger page;
    CGFloat scale;
    LPPageState *state;
    LPImageAdjustments adjustments;
    double asked;
    BOOL done;              // under the drawer's lock
    NSImage *image;
    BOOL hasText, showsInk;
}
@end
@implementation LPDrawing
- (void)dealloc { [key release]; [state release]; [image release]; [super dealloc]; }
@end

// A page that is still being drawn when Preview quits would use what the
// libraries have put away. Give it a moment, then leave without tidying up.
static int LPDrawersBusy;
static void LPLeaveWhileDrawing(int status, void *unused) {
    for (int i = 0; i < 20 && __atomic_load_n(&LPDrawersBusy, __ATOMIC_SEQ_CST); i++) usleep(10000);
    if (!__atomic_load_n(&LPDrawersBusy, __ATOMIC_SEQ_CST)) return;
    fflush(NULL);
    _exit(status);
}

// Before the first thread that may be busy when Preview quits.
static void LPWatchLeaving(void) {
    static BOOL told;
    if (!told) told = !on_exit(LPLeaveWhileDrawing, NULL);
}

@interface LPDocument ()
- (BOOL)ensurePopplerLoaded;
- (PopplerDocument *)newPopplerWithPassword:(NSString *)password error:(GError **)gerr;
- (NSImage *)drawPage:(NSUInteger)pageIndex scale:(CGFloat)scale;
- (void)keep:(NSImage *)image forKey:(NSString *)key page:(NSUInteger)pageIndex scale:(CGFloat)scale;
@end

@interface LPDocument (DrawingWork)
- (NSImage *)standInForPage:(NSUInteger)page;
- (void)forgetDrawingsForPage:(NSUInteger)page;
- (BOOL)askDrawer:(NSString *)drawingKey page:(NSUInteger)page scale:(CGFloat)scale;
- (void)stopDrawing;
- (LPDocument *)drawingCopy;
- (void)draw:(LPDrawing *)job;
- (void)drawn:(LPDrawing *)job tell:(BOOL)tell;
@end

@interface LPDrawer : NSObject {
@public
    LPDocument *document;   // not retained, and nil once it is gone. Main thread only.
    LPDocument *copy;
    NSCondition *lock;
    NSMutableArray *queue;  // the newest last
    BOOL working, behind;
}
@end

@implementation LPDrawer
- (id)initWithDocument:(LPDocument *)owner {
    LPWatchLeaving();
    if ((self = [super init])) {
        document = owner;
        copy = [[owner drawingCopy] retain];
        lock = [NSCondition new];
        queue = [NSMutableArray new];
    }
    return self;
}
- (void)dealloc {
    [copy release];
    [lock release];
    [queue release];
    [super dealloc];
}

- (void)work:(id)unused {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    __atomic_add_fetch(&LPDrawersBusy, 1, __ATOMIC_SEQ_CST);
    for (;;) {
        NSAutoreleasePool *each = [NSAutoreleasePool new];
        [lock lock];
        LPDrawing *job = [[[queue lastObject] retain] autorelease];
        if (job) [queue removeLastObject];
        else working = behind = NO;
        [lock unlock];
        if (!job) { [each drain]; break; }
        @try { [copy draw:job]; } @catch (NSException *exception) { }
        [lock lock];
        job->done = YES;
        [lock broadcast];
        [lock unlock];
        [self performSelectorOnMainThread:@selector(finished:) withObject:job waitUntilDone:NO];
        [each drain];
    }
    [pool drain];
    __atomic_sub_fetch(&LPDrawersBusy, 1, __ATOMIC_SEQ_CST);
}
- (void)finished:(LPDrawing *)job { [document drawn:job tell:YES]; }

// Most pages take a few milliseconds. Waiting that long spares them a blank
// moment. Nothing waits once a page has taken longer.
- (BOOL)add:(LPDrawing *)job {
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:.05];
    [lock lock];
    [queue addObject:job];
    if (!working) {
        working = YES;
        [NSThread detachNewThreadSelector:@selector(work:) toTarget:self withObject:nil];
    }
    while (!behind && !job->done) if (![lock waitUntilDate:until]) behind = YES;
    BOOL done = job->done;
    [lock unlock];
    return done;
}
- (void)drop:(LPDrawing *)job {
    [lock lock];
    [queue removeObjectIdenticalTo:job];
    [lock unlock];
}
@end

NSString * const LPDocumentDidDrawNotification = @"LPDocumentDidDraw";

@implementation LPDocument (DrawingWork)

- (void)stopDrawing {
    for (LPDrawing *job in [drawings allValues]) [drawer drop:job];
    drawer->document = nil;
    [drawer release];
    drawer = nil;
    [drawings release];
    drawings = nil;
}

- (LPDocument *)drawingCopy {
    LPDocument *made = [self exportSnapshot];
    // It must not keep the document alive. The pixels have an owner of their own.
    [made->imageOwner release];
    made->imageOwner = nil;
    return made;
}

// On the worker, in the copy.
- (void)draw:(LPDrawing *)job {
    [self ensurePopplerLoaded];
    if (!job->key) {
        job->hasText = [self hasEmbeddedTextOnPage:job->page];
        job->showsInk = !job->hasText && [self isScannedPage:job->page];
        return;
    }
    [pageStates replaceObjectAtIndex:job->page withObject:job->state];
    adjustments = job->adjustments;
    job->image = [[self drawPage:job->page scale:job->scale] retain];
}

- (void)tellOfPage:(NSUInteger)page looked:(BOOL)looked {
    [[NSNotificationCenter defaultCenter] postNotificationName:LPDocumentDidDrawNotification object:self
        userInfo:[NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithUnsignedInteger:page], @"page",
            [NSNumber numberWithBool:looked], @"looked", nil]];
}

- (NSString *)lookKeyForPage:(NSUInteger)page { return [NSString stringWithFormat:@"%lu?", (unsigned long)page]; }

- (void)drawn:(LPDrawing *)job tell:(BOOL)tell {
    NSString *key = job->key ?: [self lookKeyForPage:job->page];
    if ([drawings objectForKey:key] != job) {    // The page has changed since, or this is known.
        // While someone drags a slider, the step before is better than the first one.
        if (!tell || !job->image || standInPage != job->page || !standIn || ![key rangeOfString:@"@"].length) return;
        [job->image retain];
        [standIn release];
        standIn = job->image;
        [self tellOfPage:job->page looked:NO];
        return;
    }
    [[job retain] autorelease];
    [drawings removeObjectForKey:key];
    if (job->key) [self keep:job->image forKey:key page:job->page scale:job->scale];
    else {
        NSNumber *page = [NSNumber numberWithUnsignedInteger:job->page];
        if (!pagesWithText) pagesWithText = [NSMutableDictionary new];
        if (!scannedPages) scannedPages = [NSMutableDictionary new];
        [pagesWithText setObject:[NSNumber numberWithBool:job->hasText] forKey:page];
        [scannedPages setObject:[NSNumber numberWithBool:job->showsInk] forKey:page];
    }
    if (tell) [self tellOfPage:job->page looked:!job->key];
}

// Whether the answer is there now.
- (BOOL)askDrawer:(NSString *)drawingKey page:(NSUInteger)page scale:(CGFloat)scale {
    NSString *key = drawingKey ?: [self lookKeyForPage:page];
    if ([drawings objectForKey:key]) return NO;
    // Someone who scrolls past a hundred pages waits for none of them.
    if ([drawings count] >= 64) {
        LPDrawing *oldest = nil;
        for (LPDrawing *each in [drawings allValues]) if (!oldest || each->asked < oldest->asked) oldest = each;
        [drawer drop:oldest];
        [drawings removeObjectForKey:oldest->key ?: [self lookKeyForPage:oldest->page]];
    }
    LPDrawing *job = [[LPDrawing new] autorelease];
    job->key = [drawingKey copy];
    job->page = page;
    job->scale = scale;
    job->state = [[pageStates objectAtIndex:page] copy];
    job->adjustments = adjustments;
    job->asked = [NSDate timeIntervalSinceReferenceDate];
    [drawings setObject:job forKey:key];
    if (![drawer add:job]) return NO;
    [self drawn:job tell:NO];
    return YES;
}

- (void)forgetDrawingsForPage:(NSUInteger)page {
    for (NSString *key in [drawings allKeys]) {
        LPDrawing *job = [drawings objectForKey:key];
        if (!job->key || job->page != page) continue;
        [drawer drop:job];
        [drawings removeObjectForKey:key];
    }
}

// The page as it was drawn last, at another size or before the last change, to
// show meanwhile. Not when it has been turned or cropped since.
- (NSImage *)standInForPage:(NSUInteger)page {
    NSSize size = [self displaySizeForPage:page];
    NSString *prefix = [NSString stringWithFormat:@"%lu@", (unsigned long)page];
    NSImage *found = nil;
    for (NSString *key in [pageCacheOrder reverseObjectEnumerator])
        if ([key hasPrefix:prefix]) { found = [pageCache objectForKey:key]; break; }
    if (!found && standInPage == page) found = standIn;
    if (!found) found = [thumbCache objectForKey:[NSNumber numberWithUnsignedInteger:page]];
    if (![found isKindOfClass:[NSImage class]]) return nil;
    NSSize was = [found size];
    return fabs(was.width * size.height - was.height * size.width) <= .02 * was.height * size.width ? found : nil;
}

@end

@implementation LPDocument (Drawing)

- (void)setDrawsLater:(BOOL)later {
    if (later == (drawer != nil) || isLocked) return;
    if (later) {
        drawer = [[LPDrawer alloc] initWithDocument:self];
        drawings = [NSMutableDictionary new];
    } else [self stopDrawing];
}

- (NSTimeInterval)waitForPage:(NSUInteger)page {
    double first = 0;
    for (LPDrawing *job in [drawings allValues])
        if (job->key && job->page == page && [job->key rangeOfString:@"@"].length && (!first || job->asked < first)) first = job->asked;
    return first ? MAX(.001, [NSDate timeIntervalSinceReferenceDate] - first) : 0;
}

- (BOOL)pageCannotBeDrawn:(NSUInteger)page {
    NSString *prefix = [NSString stringWithFormat:@"%lu@", (unsigned long)page];
    for (NSString *key in pageCacheOrder)
        if ([key hasPrefix:prefix]) return [pageCache objectForKey:key] == (id)[NSNull null];
    return NO;
}

@end
