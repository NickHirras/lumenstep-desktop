// SPDX-License-Identifier: GPL-2.0-or-later
#import "LNRecognition.h"
#import "LNLibrary.h"
#import "../kit/LumenLifetime.inc"
#include <fcntl.h>

#define CHECK(...) do { if (!(__VA_ARGS__)) { \
    fprintf(stderr, "FAIL line %d: %s\n", __LINE__, #__VA_ARGS__); exit(1); } } while (0)

@interface Review : NSObject {
@public
    NSDictionary *result;
    NSArray *results;
}
@end
@implementation Review
- (void)recognitionFinished:(NSDictionary *)value {
    CHECK([NSThread isMainThread] && !result);
    result = [value retain];
}
- (void)libraryInkFinished:(NSArray *)values {
    CHECK([NSThread isMainThread] && !results && ![[[LMLifetime shared] activities] count]);
    results = [values retain];
}
- (void)dealloc {
    [result release];
    [results release];
    [super dealloc];
}
@end

static NSDictionary *recognize(NSDictionary *note, NSArray *ids, BOOL cancel) {
    Review *sink = [[[Review alloc] init] autorelease];
    CHECK(LNRecognizeInk(note,ids,nil,sink,NO));
    CHECK(!sink->result && [[[LMLifetime shared] activities] count]==1);
    if (cancel) [[[[LMLifetime shared] activities] lastObject] stop:nil];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:16];
    while (!sink->result && [deadline timeIntervalSinceNow]>0)
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.02]];
    CHECK(sink->result && ![[[LMLifetime shared] activities] count]);
    CHECK([[sink->result objectForKey:@"cancelled"] boolValue]==cancel);
    return sink->result;
}

static Review *beginScan(NSArray *library) {
    Review *sink = [[[Review alloc] init] autorelease];
    CHECK(LNReadLibraryInk(library,nil,sink));
    CHECK(!sink->results && !LNReadLibraryInk(library,nil,sink));
    NSArray *activities = [[LMLifetime shared] activities];
    CHECK([activities count]==1 && [[activities lastObject] canStop]);
    CHECK([[activities lastObject] totalUnits]==[library count]);
    return sink;
}

static NSArray *finishScan(Review *sink) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:30];
    while (!sink->results && [deadline timeIntervalSinceNow]>0)
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.02]];
    CHECK(sink->results && !sink->result);
    return sink->results;
}

// GNUstep may keep terminated tasks alive. They must not pin three file
// descriptors (and two anonymous files) for each note in the library.
static NSUInteger recognitionHandles(void) {
    NSFileManager *files = [NSFileManager defaultManager];
    NSString *dir = @"/proc/self/fd";
    NSUInteger count = 0;
    for (NSString *name in [files contentsOfDirectoryAtPath:dir error:NULL]) {
        NSString *path = [files pathContentOfSymbolicLinkAtPath:[dir stringByAppendingPathComponent:name]];
        if ([path isEqual:@"/dev/null"] || [path hasPrefix:@"/memfd:notes-ink"]) count++;
    }
    return count;
}

static id decoded(NSString *json) {
    return [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL];
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,400,300)
        styleMask:NSTitledWindowMask backing:NSBackingStoreBuffered defer:YES];
    [[LMLifetime shared] openWindow:window];
    // A hand-printed NOTE, in white. A selected highlight, a shape and an
    // unselected stroke span far beyond the word and must not reach OCR.
    NSArray *ink = decoded(@"["
        "{\"type\":\"ink\",\"id\":\"n\",\"color\":\"#ffffff\",\"points\":[[0,46,0.5],[0,0],[30,46],[30,0]]},"
        "{\"type\":\"ink\",\"id\":\"o\",\"points\":[[58,0],[50,2],[44,9],[42,22],[44,36],[50,44],[58,46],[66,44],[72,36],[74,22],[72,9],[66,2],[58,0]]},"
        "{\"type\":\"ink\",\"id\":\"t\",\"points\":[[83,0],[117,0]]},"
        "{\"type\":\"ink\",\"id\":\"stem\",\"points\":[[100,0],[100,46]]},"
        "{\"type\":\"ink\",\"id\":\"e\",\"points\":[[155,0],[126,0],[126,46],[155,46]]},"
        "{\"type\":\"ink\",\"id\":\"bar\",\"points\":[[126,22],[151,22]]},"
        "{\"type\":\"ink\",\"id\":\"highlight\",\"marker\":true,\"points\":[[0,0],[99999,1]]},"
        "{\"type\":\"rect\",\"id\":\"shape\"},"
        "{\"type\":\"ink\",\"id\":\"other\",\"points\":[[0,0],[0,99999]]}]");
    NSDictionary *blank = LNBlank(@"Paper",[NSArray array]);
    NSString *key = [blank objectForKey:@"id"];
    NSArray *library = LNEdit([NSArray arrayWithObject:blank],key,ink);
    library = LNChange(library,key,@"shared",[NSNumber numberWithBool:YES]);
    NSDictionary *note = LNFind(library,key);
    NSArray *selection = decoded(@"[\"bar\",\"shape\",\"n\",\"highlight\",\"o\",\"t\",\"stem\",\"e\"]");
    NSArray *ids = LNInkIDs(note,selection);
    Review *sink = [[[Review alloc] init] autorelease];
    CHECK([ids count]==6 && !LNRecognizeInk(note,decoded(@"[\"shape\",\"highlight\"]"),nil,sink,NO));

    NSDictionary *review = recognize(note,selection,NO);
    CHECK([[[review objectForKey:@"text"] uppercaseString] isEqual:@"NOTE"]);
    CHECK(!LNHandwriting(note));
    NSArray *saved = LNIndexInk(library,review,@"  Private phrase  ");
    CHECK(saved && !LNIndexInk(saved,review,@"stale"));
    CHECK(!LNIndexInk(LNChange(library,key,@"trash",@"yes"),review,@"deleted"));
    NSMutableDictionary *invalid = [NSMutableDictionary dictionaryWithDictionary:review];
    [invalid setObject:decoded(@"[\"n\",\"shape\"]") forKey:@"ids"];
    CHECK(!LNIndexInk(library,invalid,@"forged"));
    CHECK(!LNIndexInk(library,review,[@"a" stringByPaddingToLength:LNInkTextLimit+1 withString:@"a" startingAtIndex:0]));
    NSData *json = [NSJSONSerialization dataWithJSONObject:saved options:0 error:NULL];
    saved = [NSJSONSerialization JSONObjectWithData:json options:0 error:NULL];
    NSDictionary *updated = LNFind(saved,key);
    CHECK([[updated objectForKey:@"objects"] isEqual:ink]);
    CHECK([LNInkText(updated,[[ids reverseObjectEnumerator] allObjects]) isEqual:@"Private phrase"]);
    NSDictionary *local = decoded(@"{\"action\":\"search\",\"query\":\"PRIVATE\"}");
    NSDictionary *agent = decoded(@"{\"action\":\"search\",\"query\":\"PRIVATE\",\"agent\":true}");
    CHECK([[LNRead(saved,local) objectForKey:@"notes"] count]==1);
    CHECK(![[LNRead(saved,agent) objectForKey:@"notes"] count]);
    NSDictionary *read = LNRead(saved,[NSDictionary dictionaryWithObjectsAndKeys:@"read",@"action",
        [NSNumber numberWithBool:YES],@"agent",key,@"id",nil]);
    CHECK([read objectForKey:@"note"] && [[read description] rangeOfString:@"Private phrase"].location==NSNotFound);
    NSDictionary *again = recognize(updated,ids,NO);
    CHECK([[again objectForKey:@"text"] isEqual:@"Private phrase"]);
    CHECK(LNIndexInk(saved,again,@"Private phrase")==saved);
    CHECK(!LNInkText(LNFind(LNIndexInk(saved,again,@""),key),ids));
    NSArray *edited = LNIndexInk(saved,again,@"Corrected");
    CHECK([LNInkText(LNFind(edited,key),ids) isEqual:@"Corrected"]);
    CHECK(!LNHandwritingMatch(LNFind(edited,key),@"Private"));

    NSMutableArray *changed = [NSMutableArray arrayWithArray:ink];
    NSMutableDictionary *letter = [NSMutableDictionary dictionaryWithDictionary:[ink firstObject]];
    [letter setObject:decoded(@"[[10,46,0.5],[10,0],[40,46],[40,0]]") forKey:@"points"];
    [changed replaceObjectAtIndex:0 withObject:letter];
    CHECK(LNInkText(LNFind(LNEdit(saved,key,changed),key),ids));
    [changed replaceObjectAtIndex:0 withObject:decoded(@"{\"type\":\"rect\",\"id\":\"n\"}")];
    CHECK(!LNInkText(LNFind(LNEdit(saved,key,changed),key),ids));
    [changed replaceObjectAtIndex:0 withObject:decoded(@"{\"type\":\"ink\",\"id\":\"n\",\"points\":[[1,2]]}")];
    CHECK(!LNInkText(LNFind(LNEdit(saved,key,changed),key),ids));

    NSArray *linked = LNKeep(saved,key,ids);
    CHECK(!LNHandwriting([linked firstObject]));
    NSArray *rest = [ink subarrayWithRange:NSMakeRange(1,5)];
    NSArray *removed = LNEdit(linked,[[linked firstObject] objectForKey:@"id"],rest);
    CHECK(![LNHandwriting(LNFind(removed,key)) count]);
    NSDictionary *manual = recognize(note,[NSArray arrayWithObject:@"stem"],NO);
    CHECK([manual objectForKey:@"error"] && ![[manual objectForKey:@"text"] length]);
    CHECK(LNIndexInk(library,manual,@"One"));
    NSDictionary *cancelled = recognize(note,ids,YES);
    CHECK(![[cancelled objectForKey:@"text"] length] && !LNIndexInk(library,cancelled,@"Never"));

    // An indexed stroke far outside NOTE must stay out of its raster. The
    // same six strokes in a linked note have a separate, private reading.
    CHECK(!LNReadLibraryInk([NSArray array],nil,sink) && !LNReadLibraryInk(library,nil,nil));
    NSArray *other = [NSArray arrayWithObject:@"other"];
    NSArray *partial = LNIndexInk(library,recognize(note,other,NO),@"Margin correction");
    NSArray *both = LNKeep(partial,key,ids);
    NSString *linkKey = [[both firstObject] objectForKey:@"id"];
    NSMutableDictionary *trashed = [NSMutableDictionary dictionaryWithDictionary:[both firstObject]];
    [trashed setObject:LNID() forKey:@"id"];
    [trashed setObject:@"yes" forKey:@"trash"];
    NSMutableDictionary *unreadable = [NSMutableDictionary dictionaryWithDictionary:blank];
    [unreadable setObject:LNID() forKey:@"id"];
    [unreadable setObject:decoded(@"[{\"type\":\"ink\",\"id\":\"bad\",\"points\":[[1,2]]}]") forKey:@"objects"];
    NSMutableArray *snapshot = [NSMutableArray arrayWithObjects:trashed,unreadable,nil];
    [snapshot addObjectsFromArray:both];
    NSUInteger handles = recognitionHandles();
    Review *batch = beginScan(snapshot);
    [snapshot removeAllObjects];
    NSArray *readings = finishScan(batch);
    CHECK([readings count]==2 && !LNInkText(LNFind(both,key),ids));
    NSArray *indexed = both;
    for (NSDictionary *candidate in readings) {
        CHECK([[candidate objectForKey:@"ids"] isEqual:ids]);
        CHECK([[[candidate objectForKey:@"text"] uppercaseString] isEqual:@"NOTE"]);
        indexed = LNIndexInk(indexed,candidate,[candidate objectForKey:@"text"]);
        CHECK(indexed && !LNIndexInk(indexed,candidate,@"stale"));
    }
    CHECK([LNInkText(LNFind(indexed,key),other) isEqual:@"Margin correction"]);
    CHECK(LNInkText(LNFind(indexed,linkKey),ids) && LNInkText(LNFind(indexed,key),ids));
    CHECK(![finishScan(beginScan(indexed)) count]);
    CHECK(![[LNRead(indexed,decoded(@"{\"action\":\"search\",\"agent\":true,\"query\":\"NOTE\"}")) objectForKey:@"notes"] count]);
    NSDictionary *correction = recognize(LNFind(indexed,key),ids,NO);
    NSArray *corrected = LNIndexInk(indexed,correction,@"Personal spelling");
    CHECK([LNInkText(LNFind(corrected,key),ids) isEqual:@"Personal spelling"]);
    CHECK(![finishScan(beginScan(corrected)) count]);
    NSArray *cleared = LNIndexInk(corrected,recognize(LNFind(corrected,key),ids,NO),@"");
    NSArray *retry = finishScan(beginScan(cleared));
    CHECK([retry count]==1 && [[[retry firstObject] objectForKey:@"id"] isEqual:key]);
    CHECK(!LNIndexInk(LNChange(cleared,key,@"title",@"Changed"),[retry firstObject],@"stale"));

    // Stop after the first candidate. No partial index should escape.
    batch = beginScan(both);
    LMActivity *activity = [[[LMLifetime shared] activities] lastObject];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:16];
    while (![activity completedUnits] && [deadline timeIntervalSinceNow]>0)
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:deadline];
    CHECK([activity completedUnits]==1 && !batch->results);
    [activity stop:nil];
    CHECK([activity isStopping] && ![finishScan(batch) count]);
    // Only in the private disposable runtime created by notes/test.
    CHECK(getenv("XDG_RUNTIME_DIR") && !strcmp(getenv("XDG_RUNTIME_DIR"),"/tmp/session"));
    batch = beginScan(both);
    int marker = open("/tmp/session/locked",O_WRONLY|O_EXCL|O_CREAT,0600);
    CHECK(marker>=0);
    close(marker);
    CHECK(!LNRecognizeInk(note,ids,window,sink,NO) && !LNIndexInk(library,review,@"Never"));
    CHECK(!unlink("/tmp/session/locked"));
    CHECK(![finishScan(batch) count]);
    marker = open("/tmp/session/locked",O_WRONLY|O_EXCL|O_CREAT,0600);
    CHECK(marker>=0);
    close(marker);
    CHECK(!LNReadLibraryInk(both,nil,sink));
    CHECK(!unlink("/tmp/session/locked"));
    CHECK([finishScan(beginScan(both)) count]==2);
    CHECK(recognitionHandles()<=handles);
    [[LMLifetime shared] retireWindow:window];
    [window release];
    puts("Local ink recognition, library indexing, review, search, privacy and cancellation passed");
    [pool drain];
    return 0;
}
