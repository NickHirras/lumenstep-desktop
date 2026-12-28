// SPDX-License-Identifier: GPL-2.0-or-later
// What is selected when the library changes by itself. No machine is made or started.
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
    [window setContentSize:size];
    [self layout];
    NSCAssert(![sidebar isHidden] && ![detailsScroll isHidden],@"landscape library");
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
    [pool drain];
    puts("Virtual Machines: selection when the library changes passed");
    return 0;
}

int main(void) {
    // An assertion ends the test. GNUstep would show it in an alert and wait.
    @try { return check(); }
    @catch (NSException *problem) { fprintf(stderr, "%s\n", [[problem description] UTF8String]); }
    return 1;
}
