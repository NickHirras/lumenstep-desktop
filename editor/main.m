// SPDX-License-Identifier: GPL-2.0-or-later
#import "LEEditor.h"
int main(int argc, char **argv) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    LEEditor *app = [LEEditor new];
    [NSApp setDelegate:app];
    [NSApp run];
    [app release];
    [pool drain];
    return 0;
}
