// SPDX-License-Identifier: GPL-2.0-or-later
// Drive the real Files view through the theme's window navigation router.
#define main filesMain
#import "FilesDemo.m"
#undef main
#import <GNUstepGUI/GSTheme.h>
#include <assert.h>

@interface FilesDemo (NavigationTest)
- (void)checkNavigation;
@end

@implementation FilesDemo (NavigationTest)
- (void)checkNavigation {
    NSWindow *window = [self window];
    NSPoint body = [self convertPoint:NSMakePoint(350, 360) toView:nil];
    [self navigate:documentsRoot() record:YES];
    [self navigate:[documentsRoot() stringByAppendingPathComponent:@"Projects"] record:YES];
    assert([window lumenBeginNavigation:LMNavigateBack at:body]);
    [window lumenUpdateNavigation:1];
    [window lumenEndNavigation:NO];
    assert([[self currentPath] hasSuffix:@"/Projects"]);

    // Put the same milestone strip the History bar uses under the pointer.
    FilesHistoryPillsClipView *strip = [[[FilesHistoryPillsClipView alloc]
        initWithFrame:NSMakeRect(300, 120, 200, 28)] autorelease];
    [self addSubview:strip];
    strip->contentWidth = 400;
    [strip->track setFrameSize:NSMakeSize(strip->contentWidth, 28)];
    NSPoint pills = [strip convertPoint:NSMakePoint(50, 14) toView:nil];
    assert(![window lumenBeginNavigation:LMNavigateBack at:pills]);
    [strip removeFromSuperview];

    // Open the same comparison surface that a completed history read creates.
    NSDictionary *version = [NSDictionary dictionaryWithObjectsAndKeys:@"previous",@"id",@"Earlier",@"reason",
        [NSDate dateWithTimeIntervalSince1970:1798520000],@"date",nil];
    NSArray *versions = [NSArray arrayWithObject:version];
    LMDiskAsk *read = [[[LMDiskAsk alloc] init] autorelease];
    read->path = [[[self currentPath] stringByAppendingPathComponent:@"Notes.txt"] copy];
    read->answer = [[NSDictionary alloc] initWithObjectsAndKeys:versions,@"entries",@"New text",@"current",
        [NSDictionary dictionaryWithObject:@"Earlier text" forKey:@"previous"],@"texts",nil];
    [self historyCompareLoaded:read];
    assert(historyComparison);
    assert(![window lumenBeginNavigation:LMNavigateBack at:body]);
    assert(![window lumenNavigationButton:LMNavigateBack at:body]);
    [self goBack:self];
    assert([[self currentPath] hasSuffix:@"/Projects"]);
    const char *picture = getenv("FILES_NAV_SCREENSHOT");
    if (picture) {
        [window display];
        NSTask *shot = [NSTask launchedTaskWithLaunchPath:@"/usr/bin/import"
            arguments:[NSArray arrayWithObjects:@"-window",@"root",[NSString stringWithUTF8String:picture],nil]];
        [shot waitUntilExit];
        assert([shot terminationStatus]==0);
    }
    [self dismissHistoryComparison];

    assert([window lumenBeginNavigation:LMNavigateBack at:body]);
    [window lumenUpdateNavigation:1];
    [window lumenEndNavigation:YES];
    assert([[self currentPath] isEqual:documentsRoot()]);
    assert([window lumenNavigationButton:LMNavigateForward at:body]);
    assert([[self currentPath] hasSuffix:@"/Projects"]);
}
@end

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    GSTheme *theme = [GSTheme loadThemeNamed:@"/work/build/Lumen.theme"];
    assert([NSStringFromClass([theme class]) isEqual:@"LumenTheme"]);
    [GSTheme setTheme:theme];
    NSString *projects = [documentsRoot() stringByAppendingPathComponent:@"Projects"];
    assert([[NSFileManager defaultManager] createDirectoryAtPath:projects withIntermediateDirectories:YES attributes:nil error:NULL]);
    NSRect rect = NSMakeRect(0, 0, 1080, 640);
    NSWindow *window = [[[NSWindow alloc] initWithContentRect:rect styleMask:NSTitledWindowMask
                                                    backing:NSBackingStoreBuffered defer:NO] autorelease];
    FilesDemo *view = [[[FilesDemo alloc] initWithFrame:rect secondary:NO] autorelease];
    [window setContentView:view];
    [window makeKeyAndOrderFront:nil];
    [view checkNavigation];
    puts("Files: navigation respects the history strip and open comparison");
    [window orderOut:nil];
    [pool drain];
    return 0;
}
