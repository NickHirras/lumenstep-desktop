// SPDX-License-Identifier: GPL-2.0-or-later
#import "LESession.h"
#include <assert.h>
#include <sys/stat.h>
#include <unistd.h>

static LETab *Tab(NSString *text, NSString *path)
{
    LEBuffer *b = [[[LEBuffer alloc] initWithString:text] autorelease];
    if (path) assert([b savePath:path error:NULL]);
    return [[[LETab alloc] initWithBuffer:b path:path] autorelease];
}

@interface FailingBuffer : LEBuffer
@end
@implementation FailingBuffer
- (BOOL)writeDraft:(NSString *)path error:(NSString **)error { return NO; }
@end

int main(void)
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
    NSString *path = [dir stringByAppendingPathComponent:@"文書.txt"];
    NSString *missing = [dir stringByAppendingPathComponent:@"missing.txt"];
    NSFileManager *fm = [NSFileManager defaultManager];
    LESession *s = [[LESession alloc] initAt:dir];
    assert(s && ![s forward:[NSArray array] recordRecent:YES line:0 guarded:NO]);
    struct stat st;
    assert(!stat([dir fileSystemRepresentation], &st) && (st.st_mode & 0777) == 0700);
    LESession *second = [[LESession alloc] initAt:dir];
    NSArray *request = [NSArray arrayWithObject:path];
    assert([second forward:request recordRecent:YES line:0 guarded:NO]);
    NSDictionary *forwarded = [[s requests] firstObject];
    assert([[forwarded objectForKey:@"paths"] isEqual:request] && [[forwarded objectForKey:@"recent"] boolValue]);
    assert([second forward:request recordRecent:NO line:0 guarded:NO]);
    forwarded = [[s requests] firstObject];
    assert([[forwarded objectForKey:@"paths"] isEqual:request] && ![[forwarded objectForKey:@"recent"] boolValue]);
    assert(![[s requests] count]);
    [second release];

    LETab *clean = Tab(@"disk", missing);
    LETab *file = Tab(@"original", path);
    LETab *scratch = Tab(@"", nil);
    [scratch->doc->history beginUndoGrouping];
    [scratch edit:NSMakeRange(0, 0) with:@"\uFEFFhello\n🙂"];
    [scratch->doc->history endUndoGrouping];
    [scratch->doc->history undo];
    assert(![scratch->doc->buffer length]);
    [scratch->doc->history redo];
    assert([scratch->doc->buffer isEqual:@"\uFEFFhello\n🙂"]);
    scratch->selection = NSMakeRange(3, 2);
    scratch->base = 2;
    scratch->scroll = NSMakePoint(1, 300);
    scratch->zoom = 175;
    scratch->wrap = NO;
    scratch->numbers = YES;
    scratch->sourceView = YES;
    scratch->language = [@"Markdown" copy];
    assert([[scratch title] isEqual:@"hello"] && [[file title] isEqual:@"文書.txt"]);
    file->doc->buffer.eol = @"CRLF";
    file->doc->buffer.encoding = @"UTF-16 LE";
    [file edit:NSMakeRange(0, 8) with:@"edited\n"];
    NSArray *tabs = [NSArray arrayWithObjects:clean, file, scratch, nil];
    assert([s checkpoint:tabs active:scratch error:NULL]);
    assert(!file->doc->changed && !scratch->doc->changed);
    assert(!stat([[dir stringByAppendingPathComponent:@"Session.plist"] fileSystemRepresentation],&st)
           && (st.st_mode & 0777) == 0600);
    LETab *snapshot = [file recoverySnapshot];
    assert(snapshot->doc->history == nil && snapshot->doc->timer == nil);
    assert(!stat([[dir stringByAppendingPathComponent:snapshot->doc->draft] fileSystemRepresentation],&st)
           && (st.st_mode & 0777) == 0600);
    NSString *old = [dir stringByAppendingPathComponent:file->doc->draft];
    assert([s checkpoint:tabs active:scratch error:NULL]);
    assert([fm fileExistsAtPath:old]);

    // A failed checkpoint must leave the old manifest and drafts usable.
    [file edit:NSMakeRange(0, 0) with:@"pending"];
    [file adoptCheckpoint:snapshot];
    assert(file->doc->changed && [snapshot->doc->buffer isEqual:@"edited\n"]);
    LETab *bad = [[[LETab alloc] initWithBuffer:[[[FailingBuffer alloc] init] autorelease] path:nil] autorelease];
    bad->doc->dirty = YES;
    NSUInteger count = [[fm contentsOfDirectoryAtPath:dir error:NULL] count];
    assert(![s checkpoint:[tabs arrayByAddingObject:bad] active:scratch error:NULL]);
    assert(file->doc->changed && [fm fileExistsAtPath:old]);
    assert([[fm contentsOfDirectoryAtPath:dir error:NULL] count] == count);
    [s release];

    assert(!unlink([missing fileSystemRepresentation]));
    assert([@"external" writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    s = [[LESession alloc] initAt:dir];
    assert(![s forward:[NSArray array] recordRecent:YES line:0 guarded:NO]);
    NSUInteger index = 0;
    NSMutableArray *errors = [NSMutableArray array];
    NSArray *restored = [s restore:&index errors:errors];
    assert([errors count] == 1 && [restored count] == 2 && index == 1);
    LETab *a = [restored firstObject], *b = [restored lastObject];
    assert([a->doc->identity isEqual:file->doc->identity] && [b->doc->identity isEqual:scratch->doc->identity]);
    assert(a->doc->editRevision == snapshot->doc->editRevision);
    assert(a->doc->dirty && [a->doc->path isEqual:path] && [a->doc->buffer isEqual:@"edited\n"]);
    assert([a->doc->buffer.eol isEqual:@"CRLF"] && [a->doc->buffer.encoding isEqual:@"UTF-16 LE"]);
    assert(![a->doc->buffer savePath:path error:NULL]);
    assert([[LEBuffer openPath:path error:NULL] isEqual:@"external"]);
    assert(b->doc->dirty && !b->doc->path && [b->doc->buffer isEqual:scratch->doc->buffer]);
    assert(NSEqualRanges(b->selection, scratch->selection) && b->base == 2);
    assert(NSEqualPoints(b->scroll, scratch->scroll));
    assert(b->sourceView && [b->language isEqual:@"Markdown"] && b->zoom == 175 && !b->wrap && b->numbers);

    // Discard one draft. A temporarily unavailable file remains in the session.
    assert([s checkpoint:[NSArray arrayWithObject:b] active:b error:NULL]);
    assert(![fm fileExistsAtPath:old]);
    assert([@"restored" writeToFile:missing atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    [errors removeAllObjects];
    restored = [s restore:&index errors:errors];
    assert(![errors count] && [restored count] == 2);
    LETab *back = [restored lastObject];
    assert([back->doc->buffer isEqual:@"restored"] && !back->doc->dirty);
    assert([s checkpoint:restored active:back error:NULL]);
    // A file that is gone is mentioned once, and still comes back when it is there again.
    assert(!unlink([missing fileSystemRepresentation]));
    [errors removeAllObjects];
    restored = [s restore:&index errors:errors];
    assert([errors count] == 1);
    assert([s checkpoint:restored active:[restored firstObject] error:NULL]);
    [errors removeAllObjects];
    restored = [s restore:&index errors:errors];
    assert(![errors count] && [restored count] == 1);
    assert([@"restored" writeToFile:missing atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    assert([[s restore:&index errors:errors] count] == 2);

    // A list of documents that a failing disk has damaged must not keep Editor
    // from starting, or anybody from their unsaved text.
    NSString *manifest = [dir stringByAppendingPathComponent:@"Session.plist"];
    for (NSData *damage in [NSArray arrayWithObjects:[NSData data], [@"( { path = " dataUsingEncoding:NSUTF8StringEncoding],
                            [@"{ a = b; }" dataUsingEncoding:NSUTF8StringEncoding], nil]) {
        assert([damage writeToFile:manifest atomically:YES]);
        [errors removeAllObjects];
        restored = [s restore:&index errors:errors];
        LETab *rescued = [restored firstObject];
        assert([errors count] == 1 && [restored count] == 1);
        assert(rescued->doc->dirty && !rescued->doc->path && [rescued->doc->buffer isEqual:scratch->doc->buffer]);
        assert(![fm fileExistsAtPath:manifest]);
        assert([s checkpoint:restored active:rescued error:NULL]);
    }
    [s release];
    assert([fm removeItemAtPath:dir error:NULL]);
    [pool drain];
    return 0;
}
