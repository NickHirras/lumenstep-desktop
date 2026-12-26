// SPDX-License-Identifier: LGPL-2.1-or-later
// LMDisk with work that is late on purpose. No slow disk is needed: the
// work sleeps. files/slow-test drives the same code against a real slow
// folder.
#import <LumenStep/LumenDisk.h>
#import <LumenStep/LumenDisk.inc>
#include <unistd.h>

static void Require(BOOL condition, const char *message)
{
    if (condition) return;
    fprintf(stderr, "Disk: %s\n", message);
    exit(1);
}

static double Now(void)
{
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec + t.tv_nsec / 1e9;
}

static void Turn(double seconds)
{
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]];
}

// context: milliseconds to take. The answer names the path.
static id Answer(NSString *path, id context, LMDiskAsk *ask)
{
    (void)ask;
    usleep((useconds_t)[context intValue] * 1000);
    return [@"said " stringByAppendingString:path];
}

static id InParts(NSString *path, id context, LMDiskAsk *ask)
{
    (void)path; (void)context;
    usleep(150000);
    [ask publish:@"part"];
    usleep(150000);
    return @"whole";
}

static id Refuse(NSString *path, id context, LMDiskAsk *ask)
{
    (void)path;
    usleep((useconds_t)[context intValue] * 1000);
    [ask fail:5 reason:@"the drive said no"];
    return nil;
}

static id OffMain(NSString *path, id context, LMDiskAsk *ask)
{
    (void)context; (void)ask;
    return [NSNumber numberWithBool:![NSThread isMainThread] && [path length]];
}

@interface Listener : NSObject {
@public
    NSMutableArray *heard, *carried;
}
@end
@implementation Listener
- (id)init
{
    if ((self = [super init])) { heard = [NSMutableArray new]; carried = [NSMutableArray new]; }
    return self;
}
- (void)answered:(NSNotification *)note
{
    LMDiskAsk *ask = [note object];
    [heard addObject:[NSString stringWithFormat:@"%@ %@", [ask path], [ask answer]]];
}
- (void)done:(LMDiskAsk *)ask { [carried addObject:[ask answer] ?: @"failed"]; }
@end

int main(void)
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    LMDisk *disk = [LMDisk shared];
    Listener *listener = [[Listener new] autorelease];
    [[NSNotificationCenter defaultCenter] addObserver:listener selector:@selector(answered:)
        name:LMDiskDidAnswerNotification object:nil];
    NSNumber *quick = [NSNumber numberWithInt:0], *slow = [NSNumber numberWithInt:400];

    // A place that answers at once is read as a direct call would read it.
    double began = Now();
    LMDiskAsk *ask = [disk ask:@"test" path:@"/tmp/a" context:quick work:Answer];
    Require([ask isFinished] && [[ask answer] isEqual:@"said /tmp/a"], "a prompt answer comes back from the call");
    Require([disk stateOfPath:@"/tmp/a"] == LMPlacePrompt, "a prompt place stays prompt");
    Turn(0.05);
    Require(![listener->heard count], "no notification for an answer the caller already has");
    ask = [disk ask:@"test" path:@"/tmp/off" context:nil work:OffMain];
    Require([[ask answer] boolValue], "the work runs off the main thread");

    // A late answer: the caller goes on within the grace and hears later.
    began = Now();
    ask = [disk ask:@"test" path:@"/tmp/b" context:slow work:Answer];
    double waited = Now() - began;
    Require(![ask isFinished] && ![ask answer], "a late answer is not waited for");
    Require(waited < 0.2, "the caller waits no longer than the grace");
    Require([disk stateOfPath:@"/tmp/b"] == LMPlaceSlow, "a late answer marks its place slow");
    Require([disk pending] == 1, "one read is out");

    // Nobody waits for a slow place again, and the same question shares one read.
    began = Now();
    LMDiskAsk *same = [disk ask:@"test" path:@"/tmp/b" context:slow work:Answer];
    LMDiskAsk *other = [disk ask:@"test" path:@"/tmp/c" context:slow work:Answer];
    Require(same == ask, "the same question joins the read under way");
    Require(Now() - began < 0.03 && ![other isFinished], "a slow place is not waited for at all");
    Turn(0.7);
    Require([listener->heard containsObject:@"/tmp/b said /tmp/b"] && [listener->heard containsObject:@"/tmp/c said /tmp/c"],
            "late answers are announced on the main thread");
    Require([listener->heard count] == 2, "each late answer is announced once");

    // Asking again gets the answer that came, at once, while the place is slow.
    began = Now();
    ask = [disk ask:@"test" path:@"/tmp/b" context:slow work:Answer];
    Require([ask isFinished] && [[ask answer] isEqual:@"said /tmp/b"] && Now() - began < 0.03,
            "what a slow place said is there when asked again");
    // Refresh never takes a remembered answer, and shows the last one meanwhile.
    ask = [disk askAgain:@"test" path:@"/tmp/b" context:slow work:Answer];
    Require(![ask isFinished] && [ask isRefreshing] && [[ask answer] isEqual:@"said /tmp/b"],
            "asking again reads again and the last answer stands in");
    Turn(0.6);
    [listener->heard removeAllObjects];

    // A long answer arrives in parts.
    ask = [disk askAgain:@"parts" path:@"/tmp/d" context:nil work:InParts];
    Turn(0.25);
    Require([[ask answer] isEqual:@"part"] && ![ask isFinished], "a part of the answer is handed over early");
    Turn(0.3);
    Require([[ask answer] isEqual:@"whole"] && [ask isFinished], "the whole answer replaces the part");
    Require([listener->heard containsObject:@"/tmp/d part"] && [listener->heard containsObject:@"/tmp/d whole"],
            "each part is announced");

    // A refusal is an answer too, and is not asked for over and over.
    ask = [disk ask:@"refuse" path:@"/tmp/e" context:slow work:Refuse];
    Turn(0.6);
    ask = [disk ask:@"refuse" path:@"/tmp/e" context:slow work:Refuse];
    Require([ask isFinished] && [ask failureCode] == 5 && [[ask failure] isEqual:@"the drive said no"],
            "a refusal is remembered with its reason");

    // After a change in a folder on screen its last answer only stands in.
    [disk outdate:@"/tmp/b"];
    ask = [disk ask:@"test" path:@"/tmp/b" context:slow work:Answer];
    Require(![ask isFinished] && [ask isRefreshing] && [[ask answer] isEqual:@"said /tmp/b"],
            "an outdated answer stands in and is read again");
    Turn(0.6);
    Require([ask isFinished] && ![ask isOutdated], "the fresh answer is not outdated");

    // What was said is forgotten on request.
    [disk forget:@"/tmp"];
    Require(![disk known:@"test" path:@"/tmp/b"], "forgetting a folder forgets what is under it");

    // A change is carried out once and its owner always hears.
    [disk carryOut:Answer path:@"/tmp/f" context:slow target:listener then:@selector(done:)];
    Require(![listener->carried count], "a change on a slow place returns before it is made");
    [disk carryOut:Answer path:@"/tmp/f" context:slow target:listener then:@selector(done:)];
    Turn(0.7);
    Require([listener->carried count] == 2, "two changes to one path are both carried out");

    // Questions given up before a drive is ejected are never announced.
    [listener->heard removeAllObjects];
    for (int i = 0; i < 12; i++)
        [disk askAgain:@"test" path:[NSString stringWithFormat:@"/tmp/eject/%d", i] context:slow work:Answer];
    [disk cancelUnder:@"/tmp/eject"];
    Require([disk readingAt:@"/tmp/eject"] <= 6, "one place holds no more than its share of readers");
    Turn(0.7);
    Require(![listener->heard count] && ![disk readingAt:@"/tmp/eject"] && ![disk pending],
            "given-up questions end quietly and leave the place");

    // Once prompt again, many answers that each come just in time must not
    // add up: the place is treated as slow before the window stops moving.
    sleep(11);
    Require([disk stateOfPath:@"/tmp/a"] == LMPlacePrompt, "a place that stays quiet is prompt again");
    began = Now();
    NSNumber *almost = [NSNumber numberWithInt:40];
    for (int i = 0; i < 20; i++)
        [disk ask:@"test" path:[NSString stringWithFormat:@"/tmp/many/%d", i] context:almost work:Answer];
    Require(Now() - began < 0.25, "twenty answers of 40 ms each do not hold the caller for 800 ms");
    Turn(0.5);

    [[NSNotificationCenter defaultCenter] removeObserver:listener];
    puts("LumenKit disk: prompt, late, shared, partial, refused, outdated, forgotten, carried out, given up and budget passed");
    [pool drain];
    return 0;
}
