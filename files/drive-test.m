// SPDX-License-Identifier: GPL-2.0-or-later
#import "../kit/LumenKit.h"
#import <FSNode.h>
#import "FilesTypes.inc"
#include <assert.h>

int main(void) {
    NSAutoreleasePool *pool=[NSAutoreleasePool new];
    NSString *dir=[NSString stringWithUTF8String:getenv("LUMEN_RUN")];
    NSString *manifest=[dir stringByAppendingPathComponent:@"drives.json"];
    NSString *label=@"Google Drive · Fixture";
    NSDictionary *mount=[NSDictionary dictionaryWithObjectsAndKeys:dir,@"path",
        [[NSURL fileURLWithPath:dir] absoluteString],@"uri",nil];
    NSData *data=[NSJSONSerialization dataWithJSONObject:
        [NSDictionary dictionaryWithObject:mount forKey:label] options:0 error:NULL];
    assert([data writeToFile:manifest atomically:YES]);
    assert(updateDriveRoots() && !updateDriveRoots());
    assert([favorites() containsObject:label] && [favoritePath(label) isEqual:dir]);
    assert([driveRoot(manifest) isEqual:dir] && !driveRoot([dir stringByAppendingString:@"2"]));
    loadDriveNames(dir);
    assert([[driveNames objectForKey:manifest] isEqual:@"drives.json"]);
    assert([[NSFileManager defaultManager] removeItemAtPath:manifest error:NULL]);
    assert(updateDriveRoots() && ![favorites() containsObject:label]);
    [pool drain];
    return 0;
}
