// SPDX-License-Identifier: GPL-2.0-or-later
// Exercise real window registration during the worker's cache refresh.
#import "FontViews.h"
#import <GNUstepGUI/GSTheme.h>
#include <assert.h>

@interface ReopenProbe : LFFontsController
- (void)checkCompletion;
- (void)checkSpecimenZoom;
@end
@interface LFFontsController (Preview)
- (NSString *)showFamily:(NSString *)name;
- (BOOL)handleKey:(NSEvent *)event;
- (void)switchToMode:(LFPreviewMode)mode animated:(BOOL)animated focusSegments:(BOOL)focus;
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
    NSFont *shown = [specimen font];
    assert([shown pointSize]==[slider intValue] && [shown pointSize]>=20);
    assert([[shown fontName] isEqual:[[face appKitFontOfSize:[slider intValue]] fontName]]);
    [self checkSpecimenZoom];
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
- (void)checkSpecimenZoom {
    int initial=[slider intValue];
    CGFloat start=[specimen lumenZoomScale];
    NSString *text=[[specimen string] copy];
    NSPoint point=NSMakePoint(45,10);
    NSView *root=[window contentView];
    NSPoint hit=[specimen convertPoint:point toView:[root superview]];
    assert([root hitTest:hit]==specimen);
    hit=[slider convertPoint:NSMakePoint(10,10) toView:[root superview]];
    assert([root hitTest:hit]!=specimen);
    [specimen lumenSetZoom:start at:point phase:LMZoomBegin];
    [specimen lumenSetZoom:100 at:point phase:LMZoomChange];
    assert([slider intValue]==68 && [size intValue]==68 && [[specimen font] pointSize]==68);
    [specimen lumenSetZoom:.01 at:point phase:LMZoomChange];
    assert([slider intValue]==12 && [size intValue]==12 && [[specimen font] pointSize]==12);
    [specimen lumenSetZoom:start at:point phase:LMZoomCancel];
    assert([slider intValue]==initial && [size intValue]==initial);
    assert([[specimen string] isEqual:text]);
    [text release];

    NSEvent *reset=[NSEvent keyEventWithType:NSKeyDown location:NSZeroPoint modifierFlags:NSControlKeyMask
        timestamp:0 windowNumber:[window windowNumber] context:nil characters:@"0"
        charactersIgnoringModifiers:@"0" isARepeat:NO keyCode:0];
    assert([self handleKey:reset] && [size intValue]==32);
    for (int i=0;i<10;i++)
        [specimen lumenSetZoom:LMZoomBySteps([specimen lumenZoomScale],.1) at:point phase:LMZoomStep];
    assert([size intValue]==35 && [[specimen font] pointSize]==35);
    [self switchToMode:LFViewWaterfall animated:NO focusSegments:NO];
    assert([specimen lumenZoomScale]==0 && ![self handleKey:reset]);
    [self switchToMode:LFViewSpecimen animated:NO focusSegments:NO];
    assert([size intValue]==35);
    assert([self handleKey:reset] && [size intValue]==32);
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
