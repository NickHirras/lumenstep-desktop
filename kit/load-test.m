// SPDX-License-Identifier: LGPL-2.1-or-later
// LMLoad with work that is late on purpose: a document a person chose is read
// off the main thread, the window says so after the delay, and Stop, Escape
// and closing the window give up. No slow disk is needed: the work sleeps.
// theme/panel-slow-test drives the same code in Editor and Preview against a
// folder that really is slow.
#import <AppKit/AppKit.h>
#import <LumenStep/LumenLoad.inc>
#include <unistd.h>

static void Require(BOOL condition, const char *message)
{
    if (condition) return;
    fprintf(stderr, "Load: %s\n", message);
    exit(1);
}

static void Turn(double seconds)
{
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]];
}

// context: milliseconds to take. The answer names the file.
static id Read(NSString *path, id context, LMDiskAsk *ask)
{
    (void)ask;
    usleep((useconds_t)[context intValue] * 1000);
    return [@"read " stringByAppendingString:[path lastPathComponent]];
}

static id Refuse(NSString *path, id context, LMDiskAsk *ask)
{
    (void)path;
    [ask fail:[context intValue] reason:nil];
    return nil;
}

static id RefuseInWords(NSString *path, id context, LMDiskAsk *ask)
{
    (void)path; (void)context;
    [ask fail:EINVAL reason:@"This is not a notes file."];
    return nil;
}

@interface Owner : NSObject {
@public
    NSUInteger heard;
    LMLoad *last;
}
@end
@implementation Owner
- (void)loaded:(LMLoad *)load
{
    heard++;
    [last release];
    last = [load retain];
}
@end

static LMLoadNotice *Notice(NSWindow *window)
{
    for (NSView *view in [[window contentView] subviews])
        if ([view isKindOfClass:[LMLoadNotice class]]) return (LMLoadNotice *)view;
    return nil;
}

static NSButton *Stop(NSWindow *window)
{
    for (NSView *view in [Notice(window) subviews])
        if ([view isKindOfClass:[NSButton class]] && [[(NSButton *)view title] isEqual:@"Stop"]) return (NSButton *)view;
    return nil;
}

int main(void)
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    Owner *owner = [[Owner new] autorelease];
    char folder[] = "/tmp/load-XXXXXX";
    Require(mkdtemp(folder) != NULL, "no scratch folder");
    NSString *file = [[NSString stringWithUTF8String:folder] stringByAppendingPathComponent:@"Plan.md"];
    Require([@"0123456789" writeToFile:file atomically:NO encoding:NSUTF8StringEncoding error:NULL], "no scratch file");
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(80, 80, 560, 360)
        styleMask:NSTitledWindowMask | NSClosableWindowMask | NSResizableWindowMask backing:NSBackingStoreBuffered defer:NO];
    [window setReleasedWhenClosed:NO];
    [window makeKeyAndOrderFront:nil];
    NSResponder *after = [[window contentView] nextResponder];

    // 1. A place that answers at once: the owner has heard before the call
    //    returns, with what was read, and the window never showed a notice.
    LMLoad *load = [LMLoad open:file work:LMLoadBytes context:nil in:window target:owner action:@selector(loaded:)];
    Require(owner->heard == 1 && owner->last == load, "a prompt file was not handed over at once");
    Require([load isFinished] && ![load isStopped] && [[load result] length] == 10, "a prompt file was not read whole");
    Require(![[LMLoad loadsIn:window] count] && !Notice(window), "a prompt file left something behind");
    Require([[window contentView] nextResponder] == after, "the responder chain was not given back");

    // 2. Late: the call returns first, nothing is said for the activity
    //    delay, and then the window says what it is opening, with Stop.
    load = [LMLoad open:file work:Read context:[NSNumber numberWithInt:900] in:window target:owner action:@selector(loaded:)];
    Require(owner->heard == 1 && ![load isFinished], "a late file held the caller");
    Require([[LMLoad loadsIn:window] count] == 1, "the window does not know what it is reading");
    Turn(0.15);
    Require(!Notice(window), "a notice flickered before the activity delay");
    Turn(0.45);
    Require(Notice(window) && [[Notice(window) accessibilityLabel] isEqual:@"Opening “Plan.md”…"], "the notice does not say what is being opened");
    Require(Stop(window) && [[Stop(window) title] isEqual:@"Stop"], "the notice has no Stop");
    Require(NSMaxX([Notice(window) frame]) <= NSWidth([[window contentView] bounds]) && NSMinX([Notice(window) frame]) >= 0,
        "the notice does not fit the window");
    Turn(0.6);
    Require(owner->heard == 2 && [[owner->last result] isEqual:@"read Plan.md"], "a late file never arrived");
    Require(!Notice(window) && ![[LMLoad loadsIn:window] count], "the notice stayed after the file arrived");

    // 3. Stop: the owner hears at once that it was stopped, and never again
    //    when the read comes back.
    load = [LMLoad open:file work:Read context:[NSNumber numberWithInt:700] in:window target:owner action:@selector(loaded:)];
    Turn(0.45);
    Require(Stop(window) != nil, "no Stop to press");
    [Stop(window) performClick:nil];
    Require(owner->heard == 3 && [owner->last isStopped] && ![owner->last result], "Stop did not stop");
    Require(![owner->last failureMessage], "a stopped file has nothing to explain");
    Require(!Notice(window), "the notice stayed after Stop");
    Turn(0.6);
    Require(owner->heard == 3, "a stopped file arrived after all");

    // 4. Escape stops, when nothing in the window wanted the key.
    load = [LMLoad open:file work:Read context:[NSNumber numberWithInt:700] in:window target:owner action:@selector(loaded:)];
    NSEvent *escape = [NSEvent keyEventWithType:NSKeyDown location:NSZeroPoint modifierFlags:0 timestamp:0
        windowNumber:[window windowNumber] context:nil characters:@"\033" charactersIgnoringModifiers:@"\033"
        isARepeat:NO keyCode:0];
    [[window contentView] keyDown:escape];
    Require(owner->heard == 4 && [owner->last isStopped], "Escape did not stop");
    Require([[window contentView] nextResponder] == after, "the responder chain was not given back after Escape");
    Turn(0.8);

    // 5. Two at once are counted, and each is handed over by itself.
    [LMLoad open:file work:Read context:[NSNumber numberWithInt:600] in:window target:owner action:@selector(loaded:)];
    [LMLoad open:file work:Read context:[NSNumber numberWithInt:900] in:window target:owner action:@selector(loaded:)];
    Turn(0.45);
    Require([[Notice(window) accessibilityLabel] isEqual:@"Opening 2 files…"], "two files are not counted");
    Turn(0.3);
    Require(owner->heard == 5 && [[Notice(window) accessibilityLabel] isEqual:@"Opening “Plan.md”…"], "the second of two is not named");
    Turn(0.4);
    Require(owner->heard == 6 && !Notice(window), "the second of two never arrived");

    // 6. What went wrong, in words for a person. The scratch folder has been
    //    late on purpose, so nobody waits for it now: turn the loop for each.
    NSString *gone = [[file stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"Gone.md"];
    load = [LMLoad open:gone work:LMLoadBytes context:nil in:window target:owner action:@selector(loaded:)];
    Turn(0.3);
    Require([load isFinished] && ![load result] && [load failureCode] == ENOENT, "a missing file was not refused");
    Require([[load failureMessage] isEqual:@"“Gone.md” is no longer here. It may have been moved, renamed or deleted."],
        "a missing file is not explained");
    load = [LMLoad open:file work:Refuse context:[NSNumber numberWithInt:ENODEV] in:nil target:owner action:@selector(loaded:)];
    Turn(0.3);
    Require([[load failureMessage] hasPrefix:@"The drive was disconnected."], "a drive that left is not explained");
    load = [LMLoad open:file work:Refuse context:[NSNumber numberWithInt:EIO] in:nil target:owner action:@selector(loaded:)];
    Turn(0.3);
    Require([[load failureMessage] hasPrefix:@"“Plan.md” could not be read."], "a read error is not explained");
    Require([[load failureMessage] rangeOfString:@"rror"].location == NSNotFound, "the system's own message got through");
    load = [LMLoad open:file work:RefuseInWords context:nil in:nil target:owner action:@selector(loaded:)];
    Turn(0.3);
    Require([[load failureMessage] isEqual:@"This is not a notes file."], "the app's own reason was not used");
    load = [LMLoad open:file work:LMLoadBytes context:[NSNumber numberWithInt:4] in:nil target:owner action:@selector(loaded:)];
    Turn(0.3);
    Require([load failureCode] == EFBIG && [[load failureMessage] isEqual:@"“Plan.md” is too large to open here."],
        "a file over the limit was not refused");
    load = [LMLoad open:[file stringByDeletingLastPathComponent] work:LMLoadBytes context:nil in:nil target:owner
        action:@selector(loaded:)];
    Turn(0.3);
    Require([load failureCode] == EISDIR && [[load failureMessage] hasSuffix:@"is a folder."], "a folder was not refused");

    // 7. Closing the window gives up what it was reading.
    NSUInteger before = owner->heard;
    load = [LMLoad open:file work:Read context:[NSNumber numberWithInt:600] in:window target:owner action:@selector(loaded:)];
    Turn(0.1);
    [window close];
    Require(owner->heard == before + 1 && [owner->last isStopped], "closing the window did not stop the read");
    Turn(0.8);
    Require(owner->heard == before + 1 && ![[LMLoad loadsIn:window] count], "a read outlived its window");

    unlink([file fileSystemRepresentation]);
    rmdir(folder);
    puts("LumenKit load: prompt, late, stopped, Escape, two at once, refused in words and closed passed");
    [window release];
    [pool drain];
    return 0;
}
