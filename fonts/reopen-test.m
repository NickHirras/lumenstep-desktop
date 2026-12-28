// SPDX-License-Identifier: GPL-2.0-or-later
// Exercise real window registration during the worker's cache refresh.
#import "FontViews.h"
#import <GNUstepGUI/GSTheme.h>
#include <assert.h>

@interface ReopenProbe : LFFontsController
- (void)checkCompletion;
@end
@interface LFFontsController (Preview)
- (NSString *)showFamily:(NSString *)name;
@end
@implementation ReopenProbe
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    [super applicationDidFinishLaunching:note];
    assert(modeSegments && [modeSegments selectedIndex] == LFViewSpecimen);
    assert([collection isOutlined] && [style isOutlined] && [refresh isOutlined]);
    // Move to Trash can be undone, so it is an ordinary button.
    assert([remove isOutlined] && ![remove isDestructive]);
    assert([install icon] == 13 || [install icon] == -1);
    assert(progress && progressVisible && ![progress isHidden]);
    [self performSelector:@selector(closeDuringRefresh) withObject:nil afterDelay:.2];
}
- (void)closeDuringRefresh {
    assert(window && [[window title] isEqual:@"Fonts"]);
    [window performClose:self];
    assert(![window isVisible]);
    [self performSelector:@selector(reopen) withObject:nil afterDelay:.15];
}
- (void)reopen {
    NSArray *jobs = [[LMLifetime shared] activities];
    assert([jobs count]==1);
    [[jobs firstObject] showActivity:self];
    assert([window isVisible]);
    [self checkCompletion];
}
- (void)checkCompletion {
    if ([[[LMLifetime shared] activities] count]) {
        [self performSelector:@selector(checkCompletion) withObject:nil afterDelay:.1];
        return;
    }
    assert([window isVisible] && [[LMLifetime shared] hasWorkOrWindows]);
    assert([progress isHidden] && !progressVisible);
    // The family of the interface is previewed like any other: in the font itself,
    // not in the display cut that the theme gives to large labels.
    assert([self showFamily:[[NSFont systemFontOfSize:0] familyName]]);
    NSFont *shown = [(NSTextField *)[lines firstObject] font];
    assert([shown pointSize]==[slider intValue] && [shown pointSize]>=20);
    assert([[shown fontName] isEqual:[[face appKitFontOfSize:[slider intValue]] fontName]]);
    const char *rt = getenv("XDG_RUNTIME_DIR");
    if (rt && rt[0] == '/') {
        NSString *appFile = [[NSString stringWithUTF8String:rt] stringByAppendingPathComponent:@"lumen-appearance"];
        [@"dark 4263eb 0\n" writeToFile:appFile atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        [[NSNotificationCenter defaultCenter] postNotificationName:GSThemeDidActivateNotification object:nil];
        assert(LMPaletteCurrent().dark);
        [@"light 4263eb 0\n" writeToFile:appFile atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        [[NSNotificationCenter defaultCenter] postNotificationName:GSThemeDidActivateNotification object:nil];
        assert(!LMPaletteCurrent().dark);
    }
    puts("Reopened during cache refresh");
    fflush(stdout);
    [window performClose:self];
}
@end

int main(int argc, const char *argv[]) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    assert(getenv("LUMEN_DISPOSABLE_TEST") && [NSHomeDirectory() isEqual:@"/home/lumen"]);
    [NSApplication sharedApplication];
    ReopenProbe *probe = [ReopenProbe new];
    [NSApp setDelegate:probe];
    [NSApp run];
    [probe release]; [pool drain];
    return 0;
}
