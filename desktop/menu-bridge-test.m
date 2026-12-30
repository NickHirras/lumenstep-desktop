// SPDX-License-Identifier: GPL-2.0-or-later
// A window with a large menu whose commands follow files in /tmp/bridge, so they change with no event.
// It counts the validations of its items and the refills of one menu into /tmp/bridge/counts.
#import <AppKit/AppKit.h>
#include <fcntl.h>
#include <stdint.h>
#include <sys/mman.h>
#include <unistd.h>

static uint64_t *counts;
static BOOL marked(const char *name) {
    return access([[NSString stringWithFormat:@"/tmp/bridge/%s",name] fileSystemRepresentation],F_OK) == 0;
}

static void record(const char *name) {
    int fd=open([[NSString stringWithFormat:@"/tmp/bridge/%s",name] fileSystemRepresentation],O_CREAT|O_APPEND|O_WRONLY,0600);
    if (fd<0 || write(fd,"x",1)!=1) abort();
    close(fd);
}

// Like media players with shortcuts handled before AppKit checks the menu.
@interface BridgeApplication : NSApplication
@end
@implementation BridgeApplication
- (void)sendEvent:(NSEvent *)event {
    if ([event type]==NSKeyDown && marked("intercept") && ([event modifierFlags] & (NSCommandKeyMask|NSAlternateKeyMask))) {
        record("fallback");
        return;
    }
    [super sendEvent:event];
}
@end

@interface TestSheet : NSView
@end
@implementation TestSheet
- (NSString *)accessibilityRole { return NSAccessibilitySheetRole; }
@end

@interface SharedTarget : NSObject
@end
@implementation SharedTarget
- (NSString *)lumenShortcutIdentifierForMenuItem:(NSMenuItem *)item {
    if ([[item title] isEqual:@"Stable"]) return @"jobs.start";
    if ([[item title] isEqual:@"Invalid"]) return @"name from a document";
    if ([[item title] hasPrefix:@"Duplicate"]) return @"jobs.duplicate";
    return nil;
}
- (void)shared:(id)sender { record("shared"); }
@end

@interface BridgeTest : NSObject {
    TestSheet *sheet;
    SharedTarget *shared;
    NSMenuItem *top;
}
@end
@implementation BridgeTest
- (NSMenu *)menu:(NSString *)title in:(NSMenu *)parent {
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:title] autorelease];
    [parent setSubmenu:menu forItem:[parent addItemWithTitle:title action:NULL keyEquivalent:@""]];
    return menu;
}
- (NSMenuItem *)add:(NSString *)title to:(NSMenu *)menu action:(SEL)action key:(NSString *)key {
    NSMenuItem *item = [menu addItemWithTitle:title action:action keyEquivalent:key];
    [item setTarget:self];
    return item;
}
- (void)other:(id)sender {}
- (void)pause:(id)sender { record("toggled"); }
- (void)tagged:(id)sender { record("tagged"); }
- (void)represented:(id)sender { record("represented"); }
- (void)collect:(id)sender {
    record("collected");
}
- (BOOL)validateMenuItem:(NSMenuItem *)item {
    counts[0]++;
    if (sel_isEqual([item action],@selector(pause:))) {
        [item setTitle:marked("paused") ? @"Resume" : @"Pause"];
        [item setState:marked("paused")];
    }
    return !sel_isEqual([item action],@selector(collect:)) || marked("ended");
}
// A menu that is filled again with each look, as a careless app does it.
- (void)menuNeedsUpdate:(NSMenu *)menu {
    static BOOL filling;      // AppKit asks again for each change
    if (filling) return;
    filling = YES;
    counts[1]++;
    while ([menu numberOfItems]) [menu removeItemAtIndex:0];
    [self add:@"Device" to:menu action:@selector(other:) key:@""];
    filling = NO;
}
- (void)retitle:(NSTimer *)timer {
    [sheet setHidden:!marked("sheet")];
    if (marked("renamed")) [top setTitle:@"Work"];
}
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    NSMenu *main = [[[NSMenu alloc] initWithTitle:@"Bridge"] autorelease];
    [self add:@"About" to:[self menu:@"Bridge" in:main] action:@selector(other:) key:@""];
    NSMenu *job = [self menu:@"Job" in:main];
    top = [[main itemArray] lastObject];
    [self add:@"Collect" to:job action:@selector(collect:) key:@"j"];
    [self add:@"Pause" to:job action:@selector(pause:) key:@""];
    [[self add:@"Tagged" to:job action:@selector(tagged:) key:@""] setTag:7];
    [[self add:@"Represented" to:job action:@selector(represented:) key:@""] setRepresentedObject:@"device"];
    shared=[SharedTarget new];
    for (NSString *name in [NSArray arrayWithObjects:@"Stable",@"Unavailable",@"Invalid",@"Duplicate A",@"Duplicate B",nil])
        [[self add:name to:job action:@selector(shared:) key:@""] setTarget:shared];
    for (int m=0;m<4;m++) {
        NSMenu *menu = [self menu:[NSString stringWithFormat:@"Menu %d",m] in:main];
        for (int i=0;i<20;i++)
            [self add:[NSString stringWithFormat:@"Command %d",i] to:menu action:@selector(other:) key:@""];
    }
    NSMenu *devices = [self menu:@"Devices" in:main];
    [devices setDelegate:(id)self];
    [NSApp setMainMenu:main];
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,500,300)
        styleMask:NSTitledWindowMask|NSClosableWindowMask|NSMiniaturizableWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    [window setTitle:@"Bridge"];
    sheet=[[TestSheet alloc] initWithFrame:NSMakeRect(0,0,100,100)];
    [sheet setHidden:YES];
    [[window contentView] addSubview:sheet];
    [window makeKeyAndOrderFront:nil];
    [NSTimer scheduledTimerWithTimeInterval:.3 target:self selector:@selector(retitle:) userInfo:nil repeats:YES];
}
@end

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    int file = open("/tmp/bridge/counts",O_CREAT|O_RDWR,0600);
    if (file < 0 || ftruncate(file,16)) return 1;
    counts = mmap(NULL,16,PROT_READ|PROT_WRITE,MAP_SHARED,file,0);
    if (counts == MAP_FAILED) return 1;
    [BridgeApplication sharedApplication];
    [NSApp setDelegate:(id)[BridgeTest new]];
    [NSApp run];
    [pool drain];
    return 0;
}
