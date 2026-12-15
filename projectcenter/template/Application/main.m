#import "AppController.h"

int main(int argc, const char **argv)
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSApplication *app = [NSApplication sharedApplication];
    [app setDelegate:[[AppController alloc] init]];

    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"PROJECTNAME"] autorelease];
    [menu addItemWithTitle:@"Quit" action:@selector(terminate:) keyEquivalent:@"q"];
    [app setMainMenu:menu];

    [app run];
    [pool release];
    return 0;
}
