// SPDX-License-Identifier: GPL-3.0-or-later
// Exercise the running gpbs service through a second native process.
#import <AppKit/NSPasteboard.h>
#import <Foundation/Foundation.h>

int main(int argc, char **argv)
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSPasteboard *board = [NSPasteboard generalPasteboard];
    BOOL ok = NO;
    if (argc == 2 && !strcmp(argv[1], "private")) {
        [board declareTypes:[NSArray arrayWithObjects:NSStringPboardType,
            @"org.nspasteboard.ConcealedType", nil] owner:nil];
        ok = [board setString:@"fixture" forType:NSStringPboardType];
    } else if (argc == 2 && !strcmp(argv[1], "text")) {
        ok = ![[board types] containsObject:NSFilenamesPboardType] &&
            [[board stringForType:NSStringPboardType] isEqual:@"ordinary"];
    } else if (argc == 2) {
        NSArray *paths = [board propertyListForType:NSFilenamesPboardType];
        ok = [paths isEqual:[NSArray arrayWithObject:[NSString stringWithUTF8String:argv[1]]]];
    }
    [pool drain];
    return ok ? 0 : 1;
}
