#import <AppKit/AppKit.h>
#import "AppController.h"

int main(int argc, const char **argv)
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSApplication *app = [NSApplication sharedApplication];
    [app setDelegate:[[AppController alloc] init]];

    [app run];
    [pool release];
    return 0;
}
