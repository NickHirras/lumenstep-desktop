// SPDX-License-Identifier: GPL-2.0-or-later
// Run under Xvfb with a private pasteboard in the Files test container.
#import "../notes/LNDrop.h"

static BOOL locked;
BOOL LNLocked(void) { return locked; }

#define CHECK(...) NSCAssert((__VA_ARGS__), @"Failed: %s", #__VA_ARGS__)
int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    NSPasteboard *drag = [NSPasteboard pasteboardWithUniqueName];
    NSPasteboard *clipboard = [NSPasteboard generalPasteboard];
    [clipboard declareTypes:[NSArray arrayWithObject:NSStringPboardType] owner:nil];
    [clipboard setString:@"Keep this" forType:NSStringPboardType];
    [drag declareTypes:LNDropTypes() owner:nil];
    [drag setString:@"Do not use this fallback" forType:NSStringPboardType];
    NSArray *paths = [NSArray arrayWithObjects:@"/tmp/one #1?%.txt", @"/tmp/日本語", nil];
    [drag setPropertyList:paths forType:NSFilenamesPboardType];
    NSArray *items = LNDropRequests(drag);
    CHECK([items count] == 2 && [[items firstObject] isEqual:LMNotesFileReference([paths firstObject])]);
    CHECK([[[items firstObject] objectForKey:@"uri"] isEqual:@"file:///tmp/one%20%231%3F%25.txt"]);
    CHECK([[[[items lastObject] objectForKey:@"uri"] stringByRemovingPercentEncoding] isEqual:@"file:///tmp/日本語"]);
    CHECK([[[items lastObject] objectForKey:@"title"] isEqual:@"日本語"]);
    CHECK(!LMNotesFileReference(@"//remote/path") && !LMNotesFileReference(@"file:///bad"));
    [drag setPropertyList:[paths arrayByAddingObject:@"relative"] forType:NSFilenamesPboardType];
    CHECK(!LNDropRequests(drag));
    NSMutableArray *many = [NSMutableArray array];
    for (int i = 0; i < 16; i++) [many addObject:[NSString stringWithFormat:@"/tmp/sample-%d", i]];
    [drag setPropertyList:many forType:NSFilenamesPboardType];
    CHECK([LNDropRequests(drag) count] == 16);
    [drag setPropertyList:[many arrayByAddingObject:@"/tmp/one-more"] forType:NSFilenamesPboardType];
    CHECK(!LNDropRequests(drag));
    [drag declareTypes:[NSArray arrayWithObject:NSStringPboardType] owner:nil];
    NSString *text = @"  Exact selection\nwith spacing.  ";
    [drag setString:text forType:NSStringPboardType];
    CHECK([[[LNDropRequests(drag) firstObject] objectForKey:@"text"] isEqual:text]);
    locked = YES;
    CHECK(!LNDropRequests(drag));
    locked = NO;
    [drag setString:@"  \n" forType:NSStringPboardType];
    CHECK(!LNDropRequests(drag));
    NSString *limit = [@"" stringByPaddingToLength:65536 withString:@"a" startingAtIndex:0];
    [drag setString:limit forType:NSStringPboardType];
    CHECK([LNDropRequests(drag) count] == 1);
    [drag setString:[limit stringByAppendingString:@"x"] forType:NSStringPboardType];
    CHECK(!LNDropRequests(drag));
    CHECK([[clipboard stringForType:NSStringPboardType] isEqual:@"Keep this"]);
    [drag releaseGlobally];
    [pool drain];
    puts("Notes file references, batch rejection, text drops, lock and clipboard passed.");
    return 0;
}
