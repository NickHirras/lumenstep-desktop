// SPDX-License-Identifier: GPL-2.0-or-later
// Loads a saved interface the way an application does, without any Gorm code, and uses it.
#import "ObservationController.h"

static int failures;
static void expect(BOOL ok, NSString *what) {
    printf("%s %s\n", ok ? "ok  " : "FAIL", [what UTF8String]);
    if (!ok) failures++;
}
static NSButton *buttonNamed(NSView *view, NSString *title) {
    if ([view isKindOfClass:[NSButton class]] && [[(NSButton *)view title] isEqual:title]) return (NSButton *)view;
    for (NSView *sub in [view subviews]) {
        NSButton *found = buttonNamed(sub, title);
        if (found) return found;
    }
    return nil;
}
static NSTextField *fieldWith(NSView *view, NSString *text) {
    if ([view isKindOfClass:[NSTextField class]] && [[(NSTextField *)view stringValue] isEqual:text]) return (NSTextField *)view;
    for (NSView *sub in [view subviews]) {
        NSTextField *found = fieldWith(sub, text);
        if (found) return found;
    }
    return nil;
}

int main(int argc, const char **argv) {
    setvbuf(stdout, NULL, _IOLBF, 0);
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSString *path = [[[NSProcessInfo processInfo] arguments] objectAtIndex:1];
    [NSApplication sharedApplication];
    NSMutableArray *top = [NSMutableArray array];
    NSDictionary *names = [NSDictionary dictionaryWithObjectsAndKeys:NSApp, NSNibOwner, top, NSNibTopLevelObjects, nil];
    expect([NSBundle loadNibFile:path externalNameTable:names withZone:NULL], @"interface loads");
    NSWindow *window = nil;
    for (id object in top) if ([object isKindOfClass:[NSWindow class]]) window = object;
    expect([[window title] isEqual:@"New Observation"], @"window title");
    expect([[[NSApp mainMenu] itemArray] count] == 4, @"main menu has four items");
    NSView *content = [window contentView];
    NSUInteger added=0;
    BOOL clear=YES;
    for (NSView *view in [content subviews]) {
        if (![view isKindOfClass:[NSButton class]] || ![[(NSButton *)view title] isEqual:@"Button"]) continue;
        added++;
        NSRect frame=[view frame];
        if (!NSContainsRect([content bounds],frame) || NSHeight(frame)<32) clear=NO;
        for (NSView *other in [content subviews])
            if (view!=other && NSIntersectsRect(NSInsetRect(frame,-8,-8),[other frame])) clear=NO;
    }
    if ([[NSUserDefaults standardUserDefaults] boolForKey:@"CheckInsertion"]) {
        expect(added==2 && clear, @"double-click and keyboard insertions leave space around both buttons");
        [pool release];
        return failures ? 1 : 0;
    }
    expect(added==0, @"Escape cancels a drag without adding a button");
    NSTextField *species = fieldWith(content, @"Sandhill Crane");
    expect(species != nil, @"species text edited in Interface Builder");

    NSButton *reset = buttonNamed(content, @"Start Over");
    expect(reset != nil, @"button added from the library");
    NSRect frame=[reset frame], neighbor=[buttonNamed(content, @"Needs identification review") frame];
    printf("Button %s, review checkbox %s\n",[NSStringFromRect(frame) UTF8String],[NSStringFromRect(neighbor) UTF8String]);
    expect(NSHeight(frame)==32 && NSWidth(frame)==88, @"new button keeps preview dimensions");
    expect(NSMinX(neighbor)-NSMaxX(frame)==8 && NSMidY(frame)==NSMidY(neighbor),
        @"saved button snaps to the row with an eight-point gap");
    expect([[reset target] isKindOfClass:[ObservationController class]], @"new button targets the controller");
    expect(sel_isEqual([reset action], @selector(clearForm:)), @"new button sends clearForm:");

    NSButton *save = buttonNamed(content, @"Save Observation");
    [save performClick:nil];
    NSString *csv = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/Observations.csv"];
    NSString *text = [NSString stringWithContentsOfFile:csv encoding:NSUTF8StringEncoding error:NULL];
    expect([text rangeOfString:@"\"Sandhill Crane\",\"Cedar Ridge, north loop\",\"Maya Torres\",3,\"Grassland\",no"].length > 0,
        @"existing outlets still reach every field");
    [reset performClick:nil];
    expect([[species stringValue] isEqual:@""], @"the new connection works when clicked");
    [pool release];
    return failures ? 1 : 0;
}
