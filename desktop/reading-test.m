// SPDX-License-Identifier: GPL-2.0-or-later
// What Assistant's reader of links and pictures does with time: windows that close while it works, files that change
// under it, answers that come late, long conversations. Run by desktop/reading-test, which says what each part is.
#include <sys/stat.h>
static int growingStat(int fd, struct stat *info);
#define fstat growingStat
#define main assistantMain
#import "LumenAssistant.m"
#undef main
#undef fstat
#include <objc/runtime.h>
#include <sys/resource.h>

static int failures;
static const char *part;
#define CHECK(condition) do { if (!(condition)) { \
    failures++; fprintf(stderr, "%s: line %d: %s\n", part, __LINE__, #condition); } } while (0)

// A file that grows right after it was asked for its size.
static NSString *grows;
static int growingStat(int fd, struct stat *info) {
    int result = fstat(fd, info);
    char itself[32], where[PATH_MAX];
    snprintf(itself, sizeof itself, "/proc/self/fd/%d", fd);
    ssize_t n = readlink(itself, where, sizeof where - 1);
    if (n < 0) n = 0;
    where[n] = 0;
    if (grows && !result && !strcmp(where, [grows fileSystemRepresentation]) && info->st_size < 1 << 28) {
        if (truncate(where, 1 << 28)) perror(where);
    }
    return result;
}

// --- A stand-in for the broker ---

static NSMutableArray *sent;
static BOOL silent;                    // It is asked and does not answer.
static NSMutableDictionary *pretend;   // path to a fact
@implementation AssistantBrokerClient (Test)
- (void)sendOp:(NSDictionary *)payload { [sent addObject:payload]; }
@end

static NSDictionary *factOf(NSString *path) {
    if ([pretend objectForKey:path]) return [pretend objectForKey:path];
    struct stat info;
    char real[PATH_MAX];
    if (!realpath([path fileSystemRepresentation], real) || stat(real, &info))
        return [NSDictionary dictionaryWithObject:@"missing" forKey:@"kind"];
    NSString *end = [[path pathExtension] lowercaseString];
    BOOL picture = [[NSArray arrayWithObjects:@"png", @"webp", nil] containsObject:end];
    long long changed = (long long)info.st_mtim.tv_sec * 1000000000LL + info.st_mtim.tv_nsec;
    NSString *mark = [NSString stringWithFormat:@"%llu-%llu-%lld-%lld-%lld", (unsigned long long)info.st_dev, (unsigned long long)info.st_ino,
        changed, (long long)info.st_ctim.tv_sec * 1000000000LL + info.st_ctim.tv_nsec, (long long)info.st_size];
#ifdef BEFORE
    mark = [NSString stringWithFormat:@"%lld-%lld", changed, (long long)info.st_size];
#endif
    return [NSDictionary dictionaryWithObjectsAndKeys:S_ISDIR(info.st_mode) ? @"folder" : picture ? @"picture" : @"file", @"kind",
        [NSString stringWithUTF8String:real], @"path", mark, @"mark", [NSNumber numberWithDouble:info.st_mtim.tv_sec], @"changed", nil];
}
static NSUInteger largestQuestion;
static void answer(AssistantWindowController *ctrl) {
    NSArray *questions = [[sent copy] autorelease];
    for (NSDictionary *question in questions) {
        if (![dictStr(question, @"op") isEqual:@"look_at_links"]) continue;
        [sent removeObject:question];
        NSArray *paths = [question objectForKey:@"paths"];
        largestQuestion = MAX(largestQuestion, [paths count]);
        NSMutableDictionary *found = [NSMutableDictionary dictionary];
        for (NSUInteger i = 0; i < MIN(200, [paths count]); i++)    // MAX_LOOKS in assistant_links.py
            [found setObject:factOf([paths objectAtIndex:i]) forKey:[paths objectAtIndex:i]];
        NSMutableDictionary *reply = [NSMutableDictionary dictionaryWithObjectsAndKeys:@"look_at_links", @"op",
            [question objectForKey:@"thread_id"], @"thread_id", [NSNumber numberWithBool:YES], @"ok", found, @"found", nil];
        if ([question objectForKey:@"request"]) [reply setObject:[question objectForKey:@"request"] forKey:@"request"];
        [ctrl->feedDoc->reading reply:reply];
    }
}
static void turn(double seconds) {
    [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:seconds]];
}
static void settle(AssistantWindowController *ctrl, double seconds) {
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while ([end timeIntervalSinceNow] > 0) {
        NSAutoreleasePool *pool = [NSAutoreleasePool new];
        if (!silent) answer(ctrl);
        turn(0.01);
        [pool drain];
    }
}

// --- A conversation ---

static NSString *home;
static NSDictionary *state(NSString *thread, NSString *text) {
    NSDictionary *question = [NSDictionary dictionaryWithObjectsAndKeys:@"user", @"role", @"m-1", @"id", @"What did you do?", @"text", nil];
    NSDictionary *reply = [NSDictionary dictionaryWithObjectsAndKeys:@"assistant", @"role", @"m-2", @"id", text, @"text", @"claude", @"provider", nil];
    NSDictionary *t = [NSDictionary dictionaryWithObjectsAndKeys:thread, @"id", @"Report", @"title", @"claude", @"provider",
        [NSArray arrayWithObject:home], @"attached_folders", [NSArray arrayWithObjects:question, reply, nil], @"messages", nil];
    return [NSDictionary dictionaryWithObjectsAndKeys:thread, @"active_thread_id", [NSArray arrayWithObject:t], @"threads", nil];
}
static void show(AssistantWindowController *ctrl, NSString *thread, NSString *text) {
    AssistantBrokerClient *client = [AssistantBrokerClient shared];
    [client->state release];
    client->state = [state(thread, text) retain];
    [ctrl->selectedThreadID release]; ctrl->selectedThreadID = [thread copy];
    [ctrl rebuildFeedFromThread:[ctrl currentThread]];
}
static AssistantWindowController *opened(NSString *text) {
    AssistantBrokerClient *client = [AssistantBrokerClient shared];
    [client->state release];
    client->state = [state(@"t-1", text) retain];
    AssistantWindowController *ctrl = [[AssistantWindowController alloc] initWithThreadID:@"t-1"];
    [ctrl->window orderFront:nil];
    [ctrl rebuildFeedFromThread:[ctrl currentThread]];
    return ctrl;
}
static AssistantLinkView *linkNamed(AssistantWindowController *ctrl, NSString *words) {
    for (AssistantLinkView *view in ctrl->feedDoc->reading->order)
        if ([markdownWithoutBreaks(view->spot->link->text ?: @"") isEqual:words]) return view;
    return nil;
}
static LumenMarkdownPictureCell *pictureNamed(AssistantWindowController *ctrl, NSString *words) {
    AssistantLinkView *view = linkNamed(ctrl, words);
    return view ? view->spot->picture : nil;
}
static NSString *noteSaid(AssistantWindowController *ctrl) {
    for (NSView *view in [ctrl->feedDoc subviews])
        if ([view isKindOfClass:[AssistantLinkNote class]]) return markdownWithoutBreaks([((AssistantLinkNote *)view)->flow->storage string]);
    return nil;
}
static NSString *at(NSString *name) { return [home stringByAppendingPathComponent:name]; }
static NSString *draw(NSString *name, long wide, long high, unsigned char red, unsigned char green) {
    NSString *path = at(name);
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSBitmapImageRep *rep = [[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:wide pixelsHigh:high
        bitsPerSample:8 samplesPerPixel:3 hasAlpha:NO isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace
        bytesPerRow:0 bitsPerPixel:0] autorelease];
    unsigned char *p = [rep bitmapData];
    for (long i = 0; i < wide * high; i++, p += 3) { p[0] = red; p[1] = green; p[2] = (unsigned char)(i / wide); }
    NSData *data = [rep representationUsingType:NSPNGFileType properties:nil];
    [[NSFileManager defaultManager] createDirectoryAtPath:[path stringByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:nil error:NULL];
    [data writeToFile:path atomically:NO];
    [pool drain];
    return path;
}
static void put(NSString *name, NSString *text) {
    [[NSFileManager defaultManager] createDirectoryAtPath:[at(name) stringByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:nil error:NULL];
    [text writeToFile:at(name) atomically:NO encoding:NSUTF8StringEncoding error:NULL];
}
static int redOf(LumenMarkdownPictureCell *cell) {
    NSBitmapImageRep *rep = cell && cell->image ? [[cell->image representations] objectAtIndex:0] : nil;
    return rep ? [rep bitmapData][0] : -1;
}
static double memory(void) {
    FILE *f = fopen("/proc/self/smaps_rollup", "r");
    char line[256];
    double mib = 0;
    while (f && fgets(line, sizeof line, f)) if (sscanf(line, "Pss: %lf", &mib) == 1) break;
    if (f) fclose(f);
    return mib / 1024;
}
static NSUInteger imageBytes(AssistantWindowController *ctrl) {
    NSUInteger total = 0;
    NSMutableSet *seen = [NSMutableSet set];
    for (AssistantLinkView *view in ctrl->feedDoc->reading->order) {
        NSImage *image = view->spot->picture ? view->spot->picture->image : nil;
        if (!image || [seen containsObject:[NSValue valueWithPointer:image]]) continue;
        [seen addObject:[NSValue valueWithPointer:image]];
        NSBitmapImageRep *rep = [[image representations] objectAtIndex:0];
        total += (NSUInteger)([rep bytesPerRow] * [rep pixelsHigh]);
    }
    return total;
}

// --- The parts ---

// A window that closes while a thread reads a picture, a note is about to show and an app is opening.
static NSUInteger feedsGone;
static void (*feedDealloc)(id, SEL);
static void countedDealloc(id self, SEL _cmd) { feedsGone++; feedDealloc(self, _cmd); }
static void testClosing(void) {
    Method method = class_getInstanceMethod([AssistantFeedView class], @selector(dealloc));
    feedDealloc = (void (*)(id, SEL))method_setImplementation(method, (IMP)countedDealloc);
    NSMutableString *text = [NSMutableString string];
    for (int i = 0; i < 4; i++) {
        draw([NSString stringWithFormat:@"close-%d.png", i], 1600, 1000, (unsigned char)(i * 40), 0);
        [text appendFormat:@"![Shot %d](close-%d.png)\n\n", i, i];
    }
    put(@"notes.md", @"Notes");
    [text appendString:@"See [the notes](notes.md) and [the guide](https://example.org/guide).\n"];
    const NSUInteger rounds = 60;
    for (NSUInteger i = 0; i < rounds; i++) {
        NSAutoreleasePool *pool = [NSAutoreleasePool new];
        AssistantWindowController *ctrl = opened(text);
        answer(ctrl);
        // From before the first byte is read to after the last picture is made.
        for (NSUInteger n = 0; n < i % 12; n++) { answer(ctrl); turn(0.004); }
        AssistantReading *reading = ctrl->feedDoc->reading;
        AssistantLinkView *notes = linkNamed(ctrl, @"the notes"), *guide = linkNamed(ctrl, @"the guide");
        CHECK(notes && guide);
        reading->hovered = guide;
        [reading performSelector:@selector(showHovered) withObject:nil afterDelay:0.02];
        [reading follow:notes];
        if (i % 3 == 0) [reading askAboutPlaces];
        if (i % 4 == 0) { [reading layOutAgain]; turn(0.001); }
        [[ctrl retain] autorelease];
        [ctrl->window close];
        [ctrl release];
        [pool drain];
        pool = [NSAutoreleasePool new];
        // What lets go of the window at last does so in the next turns, and the memory is used again.
        turn(0.001);
        NSMutableArray *others = [NSMutableArray array];
        for (int n = 0; n < 200; n++) [others addObject:[NSMutableData dataWithLength:class_getInstanceSize([AssistantFeedView class])]];
        turn(i % 5 ? 0.002 : 0.05);
        [pool drain];
    }
    settle(nil, 1.2);
    CHECK(feedsGone >= rounds - 1);
    if (feedsGone < rounds) fprintf(stderr, "%s: %lu of %lu conversations were let go\n", part, (unsigned long)feedsGone, (unsigned long)rounds);
}

// A file that grows after its size was read is not read to its new end.
static long long bytesRead(void) {
    long long read = 0;
    char line[128];
    FILE *f = fopen("/proc/self/io", "r");
    if (f && fgets(line, sizeof line, f)) sscanf(line, "rchar: %lld", &read);
    if (f) fclose(f);
    return read;
}
static void testGrows(void) {
    grows = [draw(@"grows.png", 40, 40, 200, 0) retain];
    AssistantWindowController *ctrl = opened(@"![Grows](grows.png)\n");
    long long before = bytesRead();
    settle(ctrl, 3);
    double read = (bytesRead() - before) / 1048576.0;
    fprintf(stderr, "%s: %.1f MiB read\n", part, read);
    CHECK(read < 16);
    LumenMarkdownPictureCell *cell = pictureNamed(ctrl, @"Grows");
    CHECK(cell && cell->state == LumenPictureProblem && [cell->problem hasPrefix:@"grows.png is too large to show here."]);
    [ctrl->window close];
}

// Files that cannot be read take no reader away from the next one.
static void testBroken(void) {
    draw(@"plain.png", 60, 40, 90, 0);
    NSString *itself = [NSString stringWithFormat:@"/proc/%d/mem", getpid()];
    pretend = [[NSMutableDictionary alloc] init];
    struct stat info;
    stat([itself fileSystemRepresentation], &info);
    NSString *mark = [NSString stringWithFormat:@"%llu-%llu-%lld-%lld-%lld", (unsigned long long)info.st_dev, (unsigned long long)info.st_ino,
        (long long)info.st_mtim.tv_sec * 1000000000LL + info.st_mtim.tv_nsec, (long long)info.st_ctim.tv_sec * 1000000000LL + info.st_ctim.tv_nsec, (long long)info.st_size];
    NSMutableString *text = [NSMutableString string];
    for (int i = 0; i < 3; i++) {
        NSString *path = [NSString stringWithFormat:@"%@/broken-%d.png", home, i];
        [pretend setObject:[NSDictionary dictionaryWithObjectsAndKeys:@"picture", @"kind", itself, @"path", mark, @"mark",
            [NSNumber numberWithInt:0], @"changed", nil] forKey:path];
        [text appendFormat:@"![Broken %d](broken-%d.png)\n\n", i, i];
    }
    [text appendString:@"![Plain](plain.png)\n"];
    AssistantWindowController *ctrl = opened(text);
    settle(ctrl, 1);
    CHECK(redOf(pictureNamed(ctrl, @"Plain")) == 90);
    for (int i = 0; i < 3; i++) {
        LumenMarkdownPictureCell *cell = pictureNamed(ctrl, [NSString stringWithFormat:@"Broken %d", i]);
        CHECK(cell && cell->state == LumenPictureProblem && [cell->problem hasSuffix:@".png could not be read."]);
    }
    [ctrl->window close];
}

// A name that leads to another file shows that file, also when its size and its time are the same, and a thread that
// was still at the old one does not bring it back.
static void testSwap(void) {
    NSString *a = draw(@"a.png", 80, 40, 200, 0), *b = draw(@"b.png", 80, 40, 100, 0), *latest = at(@"latest.png");
    NSDictionary *when = [NSDictionary dictionaryWithObject:[NSDate dateWithTimeIntervalSince1970:1700000000] forKey:NSFileModificationDate];
    struct stat one, two;
    // PNGs of two plain colors can differ by a byte or so. What follows the end is not read.
    stat([a fileSystemRepresentation], &one); stat([b fileSystemRepresentation], &two);
    if (truncate([a fileSystemRepresentation], MAX(one.st_size, two.st_size)) || truncate([b fileSystemRepresentation], MAX(one.st_size, two.st_size))) perror("truncate");
    for (NSString *path in [NSArray arrayWithObjects:a, b, nil]) [[NSFileManager defaultManager] setAttributes:when ofItemAtPath:path error:NULL];
    [[NSFileManager defaultManager] createSymbolicLinkAtPath:latest withDestinationPath:a error:NULL];
    AssistantWindowController *ctrl = opened(@"![Latest](latest.png)\n");
    settle(ctrl, 1);
    CHECK(redOf(pictureNamed(ctrl, @"Latest")) == 200);
    [[NSFileManager defaultManager] removeItemAtPath:latest error:NULL];
    [[NSFileManager defaultManager] createSymbolicLinkAtPath:latest withDestinationPath:b error:NULL];
    settle(ctrl, 1.6);
    [ctrl rebuildFeedFromThread:[ctrl currentThread]];
    settle(ctrl, 1);
    CHECK(redOf(pictureNamed(ctrl, @"Latest")) == 100);
    [ctrl->window close];
}

// More paths than the broker takes in one question, and a conversation that is left while it is asked.
static void testMany(void) {
    NSMutableString *text = [NSMutableString string];
    for (int i = 0; i < 450; i++) {
        put([NSString stringWithFormat:@"many/f%d.py", i], @"x");
        [text appendFormat:@"`many/f%d.py` ", i];
        if (i % 10 == 9) [text appendString:@"\n\n"];
    }
    draw(@"last.png", 60, 40, 77, 0);
    [text appendString:@"\n\n![Last](last.png)\n"];
    AssistantWindowController *ctrl = opened(text);
    settle(ctrl, 2);
    fprintf(stderr, "%s: %lu links, at most %lu paths in a question\n", part, (unsigned long)[ctrl->feedDoc->reading->order count], (unsigned long)largestQuestion);
    CHECK([ctrl->feedDoc->reading->order count] == 451);
    CHECK(largestQuestion <= 200);
    CHECK(redOf(pictureNamed(ctrl, @"Last")) == 77);
    // Left for another conversation before the answer, and come back to.
    put(@"left.py", @"x");
    silent = YES;
    show(ctrl, @"t-1", @"`left.py`");
    [sent removeAllObjects];
    show(ctrl, @"t-2", @"Nothing");
    silent = NO;
    show(ctrl, @"t-1", @"`left.py`");
    settle(ctrl, 0.5);
    CHECK(linkNamed(ctrl, @"left.py") != nil);
    [ctrl->window close];
}

// What was looked for is what opens.
static void testPlaces(void) {
    put(@"src/a%20b.txt", @"x");
    put(@"www.example.org/report.txt", @"x");
    AssistantWindowController *ctrl = opened(@"`src/a%20b.txt` and `www.example.org/report.txt` and `src/a%20b.txt:12`");
    settle(ctrl, 0.5);
    NSArray *names = [NSArray arrayWithObjects:@"src/a%20b.txt", @"www.example.org/report.txt", @"src/a%20b.txt:12", nil];
    for (NSString *name in names) {
        AssistantLinkView *view = linkNamed(ctrl, name);
        CHECK(view != nil);
        if (!view) continue;
        [sent removeAllObjects];
        [ctrl->feedDoc->reading follow:view];
        NSDictionary *open = nil;
        for (NSDictionary *op in sent) if ([dictStr(op, @"op") isEqual:@"open_link"]) open = op;
        CHECK([dictStr(open, @"path") isEqual:at([name isEqual:@"src/a%20b.txt:12"] ? @"src/a%20b.txt" : name)]);
        CHECK(dictInt(open, @"line") == ([name hasSuffix:@":12"] ? 12 : 0));
    }
    [ctrl->window close];
}

// An answer that comes late is said beside the link it is for, or not at all.
static void late(AssistantWindowController *ctrl, NSDictionary *open, NSString *error) {
    [ctrl->feedDoc->reading reply:[NSDictionary dictionaryWithObjectsAndKeys:@"open_link", @"op", @"t-1", @"thread_id",
        [open objectForKey:@"request"], @"request", [NSNumber numberWithBool:NO], @"ok", error, @"error", nil]];
}
static void testLate(void) {
    put(@"one.py", @"x"); put(@"two.py", @"x");
    NSString *text = @"[One](one.py)\n\n[Two](two.py)\n";
    AssistantWindowController *ctrl = opened(text);
    settle(ctrl, 0.3);
    AssistantReading *reading = ctrl->feedDoc->reading;
    [sent removeAllObjects];
    [reading follow:linkNamed(ctrl, @"One")];
    NSDictionary *open = [[[sent lastObject] retain] autorelease];
    [ctrl->window makeFirstResponder:linkNamed(ctrl, @"Two")];
    settle(ctrl, 1.2);
    CHECK(![noteSaid(ctrl) hasPrefix:@"Opening"]);         // Two leads elsewhere, and says so.
    late(ctrl, open, @"The drive did not answer.");
    CHECK(reading->noted == linkNamed(ctrl, @"One"));
    CHECK([noteSaid(ctrl) isEqual:@"The drive did not answer."]);
    // Gone by the time of the answer.
    [reading hideNote];
    [sent removeAllObjects];
    [reading follow:linkNamed(ctrl, @"One")];
    open = nil;
    for (NSDictionary *op in sent) if ([dictStr(op, @"op") isEqual:@"open_link"]) open = [[op retain] autorelease];
    show(ctrl, @"t-1", @"[Two](two.py)\n");
    [ctrl->window makeFirstResponder:linkNamed(ctrl, @"Two")];
    late(ctrl, open, @"The drive did not answer.");
    CHECK(![noteSaid(ctrl) isEqual:@"The drive did not answer."]);
    [ctrl->window close];
}

// A link that goes while the person is asked about it opens nothing and says nothing.
static NSMutableArray *gone;   // addresses that would have been handed to the browser and the mail app
static BOOL takesAddress(id self, SEL _cmd) { (void)_cmd; [gone addObject:[self address]]; return YES; }
static void confirm(AssistantWindowController *ctrl) {
    LMReview *sheet = [LMReview activeIn:ctrl->window];
    CHECK(sheet != nil);
    [[sheet valueForKey:@"confirmButton"] performClick:nil];
    settle(ctrl, 0.8);
    CHECK(![LMReview activeIn:ctrl->window]);
}
static void testReviewed(void) {
    gone = [NSMutableArray new];
    method_setImplementation(class_getInstanceMethod([LMLink class], @selector(openAddress)), (IMP)takesAddress);
    put(@"other.py", @"x");
    static const char *const links[][2] = { { "example.org/account", "https://evil.example/" }, { "Write", "mailto:jo@example.org?bcc=eve@evil.example" },
        { "safe.py", "other.py" } };
    for (int i = 0; i < 3; i++) {
        NSString *words = [NSString stringWithUTF8String:links[i][0]], *to = [NSString stringWithUTF8String:links[i][1]];
        NSString *text = [NSString stringWithFormat:@"Before.\n\n[%@](%@)\n", words, to];
        AssistantWindowController *ctrl = opened(text);
        settle(ctrl, 0.3);
        [gone removeAllObjects]; [sent removeAllObjects];
        [ctrl->feedDoc->reading follow:linkNamed(ctrl, words)];
        show(ctrl, @"t-1", @"Before.\n\nIt was taken back.\n");
        confirm(ctrl);
        CHECK(![gone count] && !noteSaid(ctrl));
        for (NSDictionary *op in sent) CHECK(![dictStr(op, @"op") isEqual:@"open_link"]);
        // Another link to the same place is not the one that was asked about.
        show(ctrl, @"t-1", [NSString stringWithFormat:@"Take [%@](%@), or [the other](%@).\n", words, to, to]);
        settle(ctrl, 0.2);
        [ctrl->feedDoc->reading follow:linkNamed(ctrl, words)];
        show(ctrl, @"t-1", [NSString stringWithFormat:@"Take [the other](%@).\n", to]);
        confirm(ctrl);
        CHECK(![gone count] && !noteSaid(ctrl));
        for (NSDictionary *op in sent) CHECK(![dictStr(op, @"op") isEqual:@"open_link"]);
        // One that is still there opens, also when the reply has grown.
        show(ctrl, @"t-1", text);
        settle(ctrl, 0.2);
        [ctrl->feedDoc->reading follow:linkNamed(ctrl, words)];
        show(ctrl, @"t-1", [text stringByAppendingString:@"\nAnd more.\n"]);
        confirm(ctrl);
        BOOL asked = NO;
        for (NSDictionary *op in sent) if ([dictStr(op, @"op") isEqual:@"open_link"]) asked = YES;
        CHECK(i < 2 ? [gone count] == 1 : asked);
        [ctrl->window close];
    }
}

// Of two links to the same file, the answer for the one that has gone is not said under the other.
static NSDictionary *follow(AssistantWindowController *ctrl, NSString *words) {
    [sent removeAllObjects];
    [ctrl->feedDoc->reading follow:linkNamed(ctrl, words)];
    for (NSDictionary *op in sent) if ([dictStr(op, @"op") isEqual:@"open_link"]) return [[op retain] autorelease];
    return nil;
}
static void testTwice(void) {
    put(@"one.py", @"x");
    // In a sentence, in a table and as pictures of the same file.
    static const char *const texts[][3] = {
        { "See [First](one.py) and [Second](one.py).", "See [Second](one.py).", "See [First](one.py) and [Second](one.py). More." },
        { "|A|B|\n|-|-|\n|[First](one.py)|x|\n|[Second](one.py)|y|\n", "|A|B|\n|-|-|\n|[Second](one.py)|y|\n",
          "|A|B|\n|-|-|\n|[First](one.py)|x|\n|[Second](one.py)|y|\n|z|z|\n" },
        { "![First](one.py)\n\n![Second](one.py)\n", "![Second](one.py)\n", "![First](one.py)\n\n![Second](one.py)\n\nMore.\n" },
    };
    for (int i = 0; i < 3; i++) {
        NSString *both = [NSString stringWithUTF8String:texts[i][0]], *one = [NSString stringWithUTF8String:texts[i][1]], *more = [NSString stringWithUTF8String:texts[i][2]];
        AssistantWindowController *ctrl = opened(both);
        settle(ctrl, 0.3);
        AssistantLinkView *second = linkNamed(ctrl, @"Second");
        NSDictionary *open = follow(ctrl, @"First");
        CHECK(open && second);
        show(ctrl, @"t-1", one);
        CHECK([ctrl->feedDoc->reading->order count] == 1 && linkNamed(ctrl, @"Second") == second);
        late(ctrl, open, @"The drive did not answer.");
        CHECK(![noteSaid(ctrl) isEqual:@"The drive did not answer."]);
        // The one that stays gets its answer, and keeps the keyboard, with the other gone from above it or a reply that grew.
        show(ctrl, @"t-1", both);
        for (int grown = 0; grown < 2; grown++) {
            open = follow(ctrl, @"Second");
            show(ctrl, @"t-1", grown ? more : one);
            CHECK([ctrl->window firstResponder] == linkNamed(ctrl, @"Second"));
            late(ctrl, open, @"The drive did not answer.");
            CHECK([noteSaid(ctrl) isEqual:@"The drive did not answer."] && ctrl->feedDoc->reading->noted == linkNamed(ctrl, @"Second"));
            show(ctrl, @"t-1", both);
        }
        // Another conversation with the same words is another place.
        open = follow(ctrl, @"First");
        show(ctrl, @"t-2", both);
        CHECK(![noteSaid(ctrl) hasPrefix:@"The drive"] && linkNamed(ctrl, @"Second") != second);
        [ctrl->window close];
    }
}

// A picture that is refused, gone or no picture any more is not shown again by a layout of the same words.
static void testProblem(void) {
    static const char *const kinds[] = { "missing", "private", "own", "hidden", "closed", "file", "other" };
    NSString *path = draw(@"was.png", 80, 40, 200, 0);
    pretend = [[NSMutableDictionary alloc] init];
    AssistantWindowController *ctrl = opened(@"![Was](was.png)\n");
    for (size_t i = 0; i < sizeof kinds / sizeof *kinds; i++) {
        [pretend removeObjectForKey:path];
        settle(ctrl, 1.6);
        [ctrl rebuildFeedFromThread:[ctrl currentThread]];
        settle(ctrl, 0.6);
        CHECK(redOf(pictureNamed(ctrl, @"Was")) == 200);
        [pretend setObject:[NSDictionary dictionaryWithObject:[NSString stringWithUTF8String:kinds[i]] forKey:@"kind"] forKey:path];
        settle(ctrl, 1.6);
        [ctrl rebuildFeedFromThread:[ctrl currentThread]];
        settle(ctrl, 0.3);
        for (int n = 0; n < 3; n++) {
            LumenMarkdownPictureCell *cell = pictureNamed(ctrl, @"Was");
            BOOL shown = !cell || cell->state != LumenPictureProblem || cell->image || ![cell->problem length];
            CHECK(!shown);
            if (shown) fprintf(stderr, "%s: shown again when it is %s\n", part, kinds[i]);
            [ctrl rebuildFeedFromThread:[ctrl currentThread]];
            settle(ctrl, 0.05);
        }
    }
    [ctrl->window close];
}

// A link's commands join those of the message it is in.
static NSString *titles(NSMenu *menu) {
    NSMutableArray *all = [NSMutableArray array];
    for (NSMenuItem *item in [menu itemArray]) [all addObject:[item isSeparatorItem] ? @"-" : [item title]];
    return [all componentsJoinedByString:@", "];
}
static void testMenu(void) {
    put(@"one.py", @"x");
    AssistantWindowController *ctrl = opened(@"Run this in [One](one.py):\n\n```\nmake test\n```\n");
    settle(ctrl, 0.3);
    AssistantLinkView *view = linkNamed(ctrl, @"One");
    NSRect r = [[view->spot->rects objectAtIndex:0] rectValue];
    NSEvent *press = [NSEvent mouseEventWithType:NSRightMouseDown location:[ctrl->feedDoc convertPoint:NSMakePoint(NSMidX(r), NSMidY(r)) toView:nil]
        modifierFlags:0 timestamp:0 windowNumber:[ctrl->window windowNumber] context:nil eventNumber:0 clickCount:1 pressure:1];
    NSString *want = @"Open Link, Copy Link, -, Copy, Copy Code Block, Copy Message, -, Select All";
    NSString *pointer = titles([ctrl->feedDoc lumenContextMenuForEvent:press]), *keys = titles([ctrl->feedDoc menuForLink:view]);
    CHECK([pointer isEqual:want]);
    CHECK([keys isEqual:want]);
    if (![pointer isEqual:want]) fprintf(stderr, "%s: %s\n", part, [pointer UTF8String]);
    CHECK([ctrl->feedDoc->contextMessageText length] && [ctrl->feedDoc->contextCodeText isEqual:@"make test"]);
    [ctrl->window close];
}

// The link with the keyboard stays on screen while the reply grows below it, and when a picture above it takes its place.
static void testFocus(void) {
    put(@"one.py", @"x");
    draw(@"tall.png", 700, 400, 10, 0);
    NSMutableString *text = [NSMutableString string];
    for (int i = 0; i < 30; i++) [text appendFormat:@"Paragraph %d.\n\n", i];
    [text appendString:@"![Tall](tall.png)\n\n[One](one.py)\n"];
    silent = YES;
    AssistantWindowController *ctrl = opened(text);
    settle(ctrl, 0.1);
    AssistantLinkView *view = linkNamed(ctrl, @"One");
    [ctrl->window makeFirstResponder:view];
    CHECK(NSContainsRect([ctrl->feedDoc visibleRect], [view firstRect]));
    silent = NO;
    settle(ctrl, 1);
    view = linkNamed(ctrl, @"One");
    CHECK([ctrl->window firstResponder] == view && NSContainsRect([ctrl->feedDoc visibleRect], [view firstRect]));
    for (int i = 0; i < 40; i++) {
        [text appendFormat:@"\nMore words, number %d.\n", i];
        show(ctrl, @"t-1", text);
        settle(ctrl, 0.01);
    }
    view = linkNamed(ctrl, @"One");
    CHECK([ctrl->window firstResponder] == view);
    CHECK(NSContainsRect([ctrl->feedDoc visibleRect], [view firstRect]));
    [ctrl->window close];
}

// A small picture of many frames is not decoded, and is not called damaged.
static NSData *movingWebP(int frames) {
    static const unsigned char still[] = { 'V', 'P', '8', 'L', 15, 0, 0, 0, 0x2f, 0x02, 0x40, 0x00, 0x00, 0x07, 0x10, 0xfd, 0x8f, 0xfe, 0x07, 0x22, 0xa2, 0xff, 0x01, 0 };
    NSMutableData *body = [NSMutableData dataWithBytes:"WEBPVP8X\x0a\0\0\0\x02\0\0\0\x02\0\0\x01\0\0" "ANIM\x06\0\0\0\0\0\0\0\0\0" length:36];
    for (int i = 0; i < frames; i++) {
        unsigned size = 16 + sizeof still;
        unsigned char head[24] = { 'A', 'N', 'M', 'F', (unsigned char)size, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 0, 0, 1, 0, 0, 40, 0, 0, 0 };
        [body appendBytes:head length:24];
        [body appendBytes:still length:sizeof still];
    }
    unsigned length = (unsigned)[body length];
    unsigned char riff[8] = { 'R', 'I', 'F', 'F', (unsigned char)length, (unsigned char)(length >> 8), (unsigned char)(length >> 16), (unsigned char)(length >> 24) };
    NSMutableData *file = [NSMutableData dataWithBytes:riff length:8];
    [file appendData:body];
    return file;
}
static void testMoving(void) {
    [movingWebP(20000) writeToFile:at(@"moving.webp") atomically:NO];
    AssistantWindowController *ctrl = opened(@"![Moving](moving.webp)\n");
    settle(ctrl, 0.6);
    LumenMarkdownPictureCell *cell = pictureNamed(ctrl, @"Moving");
    CHECK(cell && cell->state == LumenPictureProblem);
    CHECK([cell->problem isEqual:@"moving.webp moves. Moving WebP pictures are not shown here."]);
    [ctrl->window close];
}

// Two hundred pictures: those that are near are there, and the others give their memory back.
static NSString *manyPictures(void) {
    NSMutableString *text = [NSMutableString string];
    for (int i = 0; i < 200; i++) {
        NSString *name = [NSString stringWithFormat:@"shots/s%d.png", i];
        if (![[NSFileManager defaultManager] fileExistsAtPath:at(name)]) draw(name, 2400, 1129, (unsigned char)i, 30);
        [text appendFormat:@"![Shot %d](%@)\n\n", i, name];
    }
    return text;
}
static NSUInteger blankInSight(AssistantWindowController *ctrl) {
    NSUInteger blank = 0;
    for (AssistantLinkView *view in ctrl->feedDoc->reading->order)
        if (view->spot->picture && !view->spot->picture->image && NSIntersectsRect([view firstRect], [ctrl->feedDoc visibleRect])) blank++;
    return blank;
}
static void testMemory(void) {
    AssistantWindowController *ctrl = opened(manyPictures());
    settle(ctrl, 4);
    NSClipView *clip = [ctrl->feedScroll contentView];
    CGFloat end = NSHeight([ctrl->feedDoc frame]);
    NSUInteger most = 0;
    for (CGFloat y = 0; y < end; y += 900) {
        [clip scrollToPoint:NSMakePoint(0, y)];
        [ctrl->feedScroll reflectScrolledClipView:clip];
        settle(ctrl, 0.12);
        most = MAX(most, imageBytes(ctrl));
    }
    [clip scrollToPoint:NSMakePoint(0, 0)];
    [ctrl->feedScroll reflectScrolledClipView:clip];
    settle(ctrl, 1.5);
    most = MAX(most, imageBytes(ctrl));
    fprintf(stderr, "%s: at most %.0f MiB of pictures\n", part, most / 1048576.0);
    CHECK(most < 100 << 20);
    CHECK(!blankInSight(ctrl));
    CHECK(redOf(pictureNamed(ctrl, @"Shot 0")) == 0);
    [ctrl->window close];
}

// Not a test: the numbers under Assistant in docs/app-performance.md.
static double milliseconds(void) { return [NSDate timeIntervalSinceReferenceDate] * 1000; }
static void measure(void) {
    NSMutableString *table = [NSMutableString stringWithString:@"|Case|File|Before|After|\n|-|-|-:|-:|\n"];
    for (int i = 0; i < 5000; i++)
        [table appendFormat:i % 100 ? @"|Opening a long document, number %d|plain words|%d ms|%d ms|\n" : @"|Opening number %d|[f](src/f%d.py)|%d ms|12 ms|\n", i, i * 7 % 911, i * 3 % 97];
    NSString *texts[2] = { manyPictures(), table };
    const char *names[2] = { "200 pictures", "5,000 rows" };
    for (int i = 0; i < 2; i++) {
        if (getenv("READING_ONLY") && atoi(getenv("READING_ONLY")) != i) continue;
        NSAutoreleasePool *pool = [NSAutoreleasePool new];
        AssistantWindowController *ctrl = opened(@"Nothing yet.");
        settle(ctrl, 0.5);
        double empty = memory(), start = milliseconds();
        show(ctrl, @"t-1", texts[i]);
        double first = milliseconds() - start;
        settle(ctrl, i ? 1 : 15);
        double full = memory(), again = 0, most = 0, drawing = 0;
        for (int n = 0; n < 5; n++) {
            start = milliseconds();
            [ctrl rebuildFeedFromThread:[ctrl currentThread]];
            again += (milliseconds() - start) / 5;
            most = MAX(most, milliseconds() - start);
            start = milliseconds();
            [ctrl->window display];
            drawing += (milliseconds() - start) / 5;
        }
        // As while a reply is written: the text is another one each time.
        start = milliseconds();
        show(ctrl, @"t-1", [texts[i] stringByAppendingString:i ? @"|One more|x|1 ms|2 ms|\n" : @"And so on.\n"]);
        double grown = milliseconds() - start;
        printf("%-13s first %6.0f ms, again %6.0f ms, one more line %6.0f ms, drawing %6.0f ms, memory %4.0f MiB more\n",
               names[i], first, again, grown, drawing, full - empty);
        fflush(stdout);
        [ctrl->window close];
        [pool drain];
    }
}

static int check(const char *only) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [AssistantApplication sharedApplication];
    [NSApp setDelegate:[AssistantAppDelegate new]];
    sent = [NSMutableArray new];
    home = [[[NSString stringWithUTF8String:getenv("HOME")] stringByAppendingPathComponent:@"Fieldnotes"] retain];
    [[NSFileManager defaultManager] createDirectoryAtPath:home withIntermediateDirectories:YES attributes:nil error:NULL];
    static const struct { const char *name; void (*run)(void); } parts[] = {
        { "closing", testClosing }, { "grows", testGrows }, { "broken", testBroken }, { "swap", testSwap }, { "many", testMany }, { "places", testPlaces },
        { "late", testLate }, { "reviewed", testReviewed },
        { "twice", testTwice }, { "problem", testProblem }, { "menu", testMenu }, { "focus", testFocus }, { "moving", testMoving }, { "memory", testMemory }, { "measure", measure },
    };
    for (size_t i = 0; i < sizeof parts / sizeof *parts; i++)
        if (!strcmp(only, parts[i].name)) { part = parts[i].name; parts[i].run(); }
    [pool drain];
    if (part && !failures) printf("Assistant reader, %s: passed\n", part);
    return !part || failures;
}

int main(int argc, char **argv) {
    // An assertion ends the test. GNUstep would show it in an alert and wait.
    @try { return check(argc > 1 ? argv[1] : ""); }
    @catch (NSException *problem) { fprintf(stderr, "%s\n", [[problem description] UTF8String]); }
    return 1;
}
