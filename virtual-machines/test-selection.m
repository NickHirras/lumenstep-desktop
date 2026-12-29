// SPDX-License-Identifier: GPL-2.0-or-later
// What is selected when the library changes by itself, and what the sheet for a new machine says of processors. No machine
// is made or started. "bash virtual-machines/test selection" runs this alone, from the sources.
#define main VMMain
#import "main.m"
#undef main

static NSDictionary *machine(NSString *identifier, NSString *name) {
    return [NSDictionary dictionaryWithObjectsAndKeys:identifier,@"id",name,@"name",@"stopped",@"state",@"1",@"revision",nil];
}
static NSDictionary *library(NSArray *machines) {
    return [NSDictionary dictionaryWithObjectsAndKeys:machines,@"machines",[NSArray array],@"trash",nil];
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
    NSPoint navigationPoint = NSMakePoint(-1,-1);
    VMWindow *host = (VMWindow *)window;
    NSCAssert([[host lumenNavigationTitle:-1 at:navigationPoint] isEqual:@"Machines"],@"details can go back to the library");
    [host lumenNavigate:-1 at:navigationPoint];
    NSCAssert([detailsScroll isHidden] && ![sidebar isHidden],@"Back shows the library");
    NSCAssert(![host lumenNavigationTitle:-1 at:navigationPoint],@"the library is the root");
    NSCAssert([[host lumenNavigationTitle:1 at:navigationPoint] isEqual:@"Machine Details"],@"Forward can return to the same machine");
    [host lumenNavigate:1 at:navigationPoint];
    NSCAssert([sidebar isHidden] && ![detailsScroll isHidden] && !job && !viewing,
              @"Forward shows details without starting a guest");
    [window setContentSize:size];
    [self layout];
    NSCAssert(![sidebar isHidden] && ![detailsScroll isHidden],@"landscape library");
}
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
    [owner checkSidebar];
    [owner checkArchitectures];
    [pool drain];
    puts("Virtual Machines: selection when the library changes and the kinds of processor passed");
    return 0;
}

int main(void) {
    // An assertion ends the test. GNUstep would show it in an alert and wait.
    @try { return check(); }
    @catch (NSException *problem) { fprintf(stderr, "%s\n", [[problem description] UTF8String]); }
    return 1;
}
