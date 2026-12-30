// SPDX-License-Identifier: GPL-2.0-or-later
// What is selected when the library changes by itself, and what the sheet for a new machine says of processors. No machine
// is made or started. "bash virtual-machines/test selection" runs this alone, from the sources.
#define main VMMain
#import "main.m"
#undef main

static NSDictionary *machine(NSString *identifier, NSString *name) {
    NSDictionary *first = [NSDictionary dictionaryWithObjectsAndKeys:@"first",@"id",@"Before update",@"name",
        [NSNumber numberWithLong:1798540000],@"created",nil];
    NSDictionary *second = [NSDictionary dictionaryWithObjectsAndKeys:@"second",@"id",@"Clean install",@"name",
        [NSNumber numberWithLong:1798520000],@"created",nil];
    return [NSDictionary dictionaryWithObjectsAndKeys:identifier,@"id",name,@"name",@"stopped",@"state",@"1",@"revision",
        [NSArray arrayWithObjects:first,second,nil],@"points",nil];
}
static NSDictionary *library(NSArray *machines) {
    NSDictionary *trial = [NSDictionary dictionaryWithObjectsAndKeys:@"trial",@"id",@"Trial",@"name",@"amd64",@"arch",
        @"https://example.invalid/trial.iso",@"url",@"Sample installer",@"description",
        @"trial",@"os",[NSNumber numberWithInt:1024],@"size",nil];
    return [NSDictionary dictionaryWithObjectsAndKeys:machines,@"machines",[NSArray array],@"trash",
        [NSArray arrayWithObject:trial],@"catalog",nil];
}

static void swipe(NSWindow *window, NSInteger direction, NSPoint point) {
    NSCAssert([window lumenBeginNavigation:direction at:point],@"window claims the navigation gesture");
    [window lumenUpdateNavigation:1];
    [window lumenEndNavigation:YES];
}

static void capture(NSWindow *window, NSString *name) {
    const char *directory = getenv("VM_TEST_SCREENSHOTS");
    if (!directory) return;
    [window display];
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
    NSString *path = [[NSString stringWithUTF8String:directory] stringByAppendingPathComponent:name];
    NSTask *shot = [NSTask launchedTaskWithLaunchPath:@"/usr/bin/import"
        arguments:[NSArray arrayWithObjects:@"-window",@"root",path,nil]];
    [shot waitUntilExit];
    NSCAssert([shot terminationStatus]==0,@"capture %@",name);
}

@interface VMController (Checks)
- (NSString *)chosen;
- (NSString *)heading;
- (BOOL)offersAct;
@end
@implementation VMController (Checks)
- (NSString *)chosen { return [selected objectForKey:@"id"]; }
- (NSString *)heading { return [title stringValue]; }
- (BOOL)offersAct { return ![primary isHidden]; }
- (id)listView { return list; }
- (NSWindow *)theWindow { return window; }
- (id)act { return primary; }
- (void)checkSidebar {
    NSSize size = [surface bounds].size;
    [window setContentSize:NSMakeSize(900,1440)];
    [self layout];
    [self showLibrary:nil];
    NSCAssert([detailsScroll isHidden] && ![sidebar isHidden],@"portrait library");
    [self selectMachine:selected open:YES];
    NSCAssert([sidebar isHidden] && ![detailsScroll isHidden] && !job && !viewing,
              @"opening a portrait row shows its details without starting a guest");
    NSPoint navigationPoint = [surface convertPoint:NSMakePoint(350,[self inset]+25) toView:nil];
    swipe(window,LMNavigateBack,navigationPoint);
    NSCAssert([detailsScroll isHidden] && ![sidebar isHidden],@"Back shows the library");
    NSCAssert(![window lumenBeginNavigation:LMNavigateBack at:navigationPoint],@"the library is the root");
    swipe(window,LMNavigateForward,navigationPoint);
    NSCAssert([sidebar isHidden] && ![detailsScroll isHidden] && !job && !viewing,
              @"Forward shows details without starting a guest");
    [self showRestorePoints:nil];
    [self selectPoint:@"second" open:NO];
    capture(window,@"restore-points.png");
    swipe(window,LMNavigateBack,navigationPoint);
    NSCAssert(!showingPoints && ![detailsScroll isHidden],@"Back returns from Restore Points to the machine");
    capture(window,@"machine-details.png");
    swipe(window,LMNavigateForward,navigationPoint);
    NSCAssert(showingPoints && [pointID isEqual:@"second"] && !job,@"Forward returns to the same point without starting work");
    [self openCatalog:nil];
    swipe(window,LMNavigateBack,navigationPoint);
    NSCAssert(!catalogFlow && showingPoints,@"Back from the chooser returns to its origin");
    swipe(window,LMNavigateForward,navigationPoint);
    NSCAssert(catalogFlow && [[[catalogChoices picker] selectedKey] isEqual:@"trial"] && !job,
              @"Forward restores the chooser selection without starting a download");
    [self closeCatalog];
    [self closePoints:nil];
    viewing = YES;
    NSCAssert(![window lumenBeginNavigation:LMNavigateBack at:navigationPoint],@"guest windows cannot navigate the library");
    viewing = NO;
    [window setContentSize:size];
    [self layout];
    NSCAssert(![sidebar isHidden] && ![detailsScroll isHidden],@"landscape library");
}
@end

@interface VMController (NewMachine)
- (void)checkArchitectures;
@end

@implementation VMController (NewMachine)
- (void)checkArchitectures {
    Replace(&source,@"/tmp/Trial.qcow2");
    Replace(&profile,[NSDictionary dictionaryWithObjectsAndKeys:@"Trial",@"name",[NSNumber numberWithInt:4096],@"memory",
        [NSNumber numberWithInt:2],@"cpus",[self hostArch],@"arch",nil]);
    [self edit:nil];
    LMChoice *made = (LMChoice *)[(LMFormSheet *)[LMReview activeIn:window] controlForKey:@"arch"];
    NSCAssert(made && [made numberOfItems]==2,@"a new machine asks which kind of computer it is made for");
    NSCAssert([[made noteAtIndex:0] isEqual:VMArchLabel([self hostArch])],@"“This computer’s kind” says which that is, not %@",[made noteAtIndex:0]);
    NSCAssert(![made noteAtIndex:1],@"the other kind has it in its name");
    [LMReview cancelActiveIn:window];
    Replace(&source,nil); Replace(&profile,nil);
}
@end

static int check(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [VMApplication sharedApplication];
    NSString *themePath = @"/work/build/Lumen.theme";
    if (![[NSFileManager defaultManager] fileExistsAtPath:themePath])
        themePath = @"/usr/lib/lumenstep/work/build/Lumen.theme";
    GSTheme *theme = [GSTheme loadThemeNamed:themePath];
    NSCAssert(theme && [NSStringFromClass([theme class]) isEqual:@"LumenTheme"],@"load the navigation theme");
    [GSTheme setTheme:theme];
    [[NSUserDefaults standardUserDefaults] setObject:@"b" forKey:@"Selected"];
    VMController *owner = [VMController new];
    [owner makeWindow];
    NSDictionary *a = machine(@"a",@"Alpha"), *b = machine(@"b",@"Beta"), *c = machine(@"c",@"Gamma");
    [owner receivedLibrary:library([NSArray arrayWithObjects:a,b,c,nil])];
    NSCAssert([[owner chosen] isEqual:@"b"] && [owner offersAct],@"opens at the machine of last time");
    [[owner theWindow] makeFirstResponder:[owner act]];
    [owner receivedLibrary:library([NSArray arrayWithObjects:a,c,nil])];
    NSCAssert(![owner chosen],@"nothing is selected when it goes away, not %@",[owner chosen]);
    NSCAssert(![owner offersAct] && [[owner heading] isEqual:@"No machine selected"],@"and nothing can be started by mistake");
    NSCAssert([[owner theWindow] firstResponder] == [owner listView],@"the list has the keyboard");
    [owner receivedLibrary:library([NSArray arrayWithObject:c])];
    NSCAssert(![owner chosen],@"another change chooses nothing either");
    [owner selectMachine:c open:NO];
    NSCAssert([[owner chosen] isEqual:@"c"] && [owner offersAct],@"a choice shows the machine");
    [owner receivedLibrary:library([NSArray array])];
    NSCAssert(![owner chosen] && [[owner heading] isEqual:@"Create a virtual machine"],@"an empty library says how to begin");
    [owner receivedLibrary:library([NSArray arrayWithObject:a])];
    NSCAssert([[owner chosen] isEqual:@"a"],@"the first machine of an empty library is shown");
    [[owner theWindow] makeKeyAndOrderFront:nil];
    [owner checkSidebar];
    [owner checkArchitectures];
    [pool drain];
    puts("Virtual Machines: selection, window navigation, guest input boundary and processor options passed");
    return 0;
}

int main(void) {
    // An assertion ends the test. GNUstep would show it in an alert and wait.
    @try { return check(); }
    @catch (NSException *problem) { fprintf(stderr, "%s\n", [[problem description] UTF8String]); }
    return 1;
}
