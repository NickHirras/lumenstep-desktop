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

    // A menu that checks each of its items asks a prompt place once. After that every question is a new one.
    LMDiskAsk *item = [disk ask:@"test" path:@"/tmp/menu" context:nil work:Answer];
    Require([item isFinished] && [disk ask:@"test" path:@"/tmp/menu" context:nil work:Answer] != item,
            "a prompt place is asked anew");
    [disk rememberFor:0.25];
    item = [disk ask:@"test" path:@"/tmp/menu" context:nil work:Answer];
    Require([disk ask:@"test" path:@"/tmp/menu" context:nil work:Answer] == item, "one pass asks it once");
    Require([disk askAgain:@"test" path:@"/tmp/menu" context:nil work:Answer] != item, "unless it must know");
    item = [disk ask:@"test" path:@"/tmp/menu" context:nil work:Answer];
    [disk forget:@"/tmp/menu"];
    Require([disk ask:@"test" path:@"/tmp/menu" context:nil work:Answer] != item, "or something changed there");
    item = [disk ask:@"test" path:@"/tmp/menu" context:nil work:Answer];
    Turn(0.3);
    Require([disk ask:@"test" path:@"/tmp/menu" context:nil work:Answer] != item, "or time has passed");
    item = [disk ask:@"test" path:@"/tmp/menu" context:nil work:Answer];
    [disk rememberFor:0];
    Require([disk ask:@"test" path:@"/tmp/menu" context:nil work:Answer] != item, "and only during the pass");

    // While an app starts, all its questions together wait no longer than
    // one would, and an answer that was not waited for does not make its
    // place a slow one.
    NSNumber *brief = [NSNumber numberWithInt:35];
    [disk waitAtMost:0.05];
    double began = Now();
    LMDiskAsk *first = [disk ask:@"test" path:@"/tmp/start/1" context:brief work:Answer];
    LMDiskAsk *second = [disk ask:@"test" path:@"/tmp/start/2" context:brief work:Answer];
    LMDiskAsk *third = [disk ask:@"test" path:@"/tmp/start/3" context:brief work:Answer];
    double starting = Now() - began;
    Require([first isFinished] && ![second isFinished] && ![third isFinished], "a starting app waits for what fits its allowance");
    Require(starting < 0.075, "a starting app waits no longer than its allowance in all");
    Require([disk stateOfPath:@"/tmp/start/2"] == LMPlacePrompt, "an answer not waited for leaves its place prompt");
    Turn(0.1);
    Require([second isFinished] && [third isFinished] && [listener->heard count] == 2, "what was not waited for arrives late");
    [listener->heard removeAllObjects];
    [disk waitAsUsual];
    LMDiskAsk *usual = [disk ask:@"test" path:@"/tmp/start/4" context:brief work:Answer];
    Require([usual isFinished], "after the start each answer has its own grace again");
    [disk forget:@"/tmp/start"];

    // A place that answers at once is read as a direct call would read it.
    began = Now();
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

    // Questions asked in one breath are read side by side, a reader each,
    // even while the readers that are idle have not woken to take the first.
    Turn(0.3);
    [listener->carried removeAllObjects];
    double together = Now();
    for (NSString *path in [NSArray arrayWithObjects:@"/tmp/g", @"/tmp/h", @"/tmp/i", @"/tmp/j", nil])
        [disk carryOut:Answer path:path context:slow target:listener then:@selector(done:)];
    while ([listener->carried count] < 4 && Now() - together < 3) Turn(0.02);
    Require([listener->carried count] == 4 && Now() - together < 0.7, "questions asked together are read side by side");

    // Questions given up before a drive is ejected are never announced.
    [listener->heard removeAllObjects];
    for (int i = 0; i < 12; i++)
        [disk askAgain:@"test" path:[NSString stringWithFormat:@"/tmp/eject/%d", i] context:slow work:Answer];
    [disk cancelUnder:@"/tmp/eject"];
    Require([disk readingAt:@"/tmp/eject"] <= 6, "one place holds no more than its share of readers");
    Turn(0.7);
    Require(![listener->heard count] && ![disk readingAt:@"/tmp/eject"] && ![disk pending],
            "given-up questions end quietly and leave the place");

    // An answer too large to keep is let go of, before it comes or after.
    LMDiskAsk *large = [disk askAgain:@"test" path:@"/tmp/large" context:slow work:Answer];
    [disk letGo:large];
    Require(![disk known:@"test" path:@"/tmp/large"], "a question let go of is not remembered");
    Turn(0.7);
    Require(![listener->heard count] && ![large answer] && ![disk pending], "and its answer is dropped when it comes");
    large = [disk askAgain:@"test" path:@"/tmp/large" context:slow work:Answer];
    Turn(0.7);
    [listener->heard removeAllObjects];
    Require([[disk known:@"test" path:@"/tmp/large"] answer] != nil, "an answer is remembered");
    [disk letGo:large];
    Require(![disk known:@"test" path:@"/tmp/large"], "until it is let go of");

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

    // Which places an app leaves until its window is up, from the kernel's table alone.
    Require(![disk mayAnswerLate:@"/"] && ![disk mayAnswerLate:NSTemporaryDirectory()],
            "the computer's own disk is not a place that may answer late");
    Require([disk mayAnswerLate:@"/proc/self/status"], "a place that is not formatted as a disk of the computer may answer late");

    [[NSNotificationCenter defaultCenter] removeObserver:listener];
    puts("LumenKit disk: prompt, late, shared, partial, refused, outdated, forgotten, carried out, side by side, given up, let go of, budget, a rationed start and the computer's own disk passed");
    [pool drain];
    return 0;
}
