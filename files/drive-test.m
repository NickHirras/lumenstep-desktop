// SPDX-License-Identifier: GPL-2.0-or-later
#import "../kit/LumenKit.h"
#import "LMFSNode.h"
#import "LMFSNode.inc"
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
    NSString *other=[dir stringByAppendingString:@"-work"];
    NSDictionary *work=[NSDictionary dictionaryWithObjectsAndKeys:other,@"path",@"rclone",@"provider",nil];
    NSDictionary *both=[NSDictionary dictionaryWithObjectsAndKeys:mount,label,work,@"Google Drive · Work",nil];
    assert([[NSJSONSerialization dataWithJSONObject:both options:0 error:NULL] writeToFile:manifest atomically:YES]);
    assert(updateDriveRoots() && [driveRoot(other) isEqual:other] && [driveRoot(manifest) isEqual:dir]);
    assert([displayPathName(other) isEqual:@"Google Drive · Work"]);
    NSString *doc=[dir stringByAppendingPathComponent:@"Plan.url"];
    assert([@"[InternetShortcut]\r\nURL=https://docs.google.com/document/d/123\r\n"
        writeToFile:doc atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    assert([[[driveDocumentURL(doc) host] lowercaseString] isEqual:@"docs.google.com"]);
    assert([@"URL=https://drive.google.com.evil.invalid/" writeToFile:doc atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    assert(!driveDocumentURL(doc));
    assert([[NSFileManager defaultManager] removeItemAtPath:doc error:NULL]);
    // Attached volumes are local: listed and released, never treated as a cloud drive.
    NSString *volumes=[dir stringByAppendingPathComponent:@"volumes.json"];
    NSString *base=[dir stringByAppendingString:@"-volumes"];
    NSString *json=[NSString stringWithFormat:@"{\"Stick\":{\"path\":\"%@/stick\",\"action\":\"stop\",\"device\":\"/dev/sdz\"},"
        "\"Disc\":{\"path\":\"%@/disc\",\"action\":\"eject\"},\"Share\":{\"path\":\"%@/share\",\"action\":\"unmount\"},"
        "\"Odd\":{\"path\":\"%@/odd\",\"action\":\"format\"},\"Bare\":{\"path\":\"%@/bare\",\"action\":\"stop\",\"device\":\"sdz\"},"
        "\"Root\":{\"path\":\"/\",\"action\":\"unmount\"},\"Relative\":{\"path\":\"media\"},\"%@\":{\"path\":\"/x\"},\"Junk\":7}",
        base,base,base,base,base,label];
    assert([json writeToFile:volumes atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    assert(updateVolumeRoots() && !updateVolumeRoots() && [volumeRoots count]==5);
    NSString *stick=[base stringByAppendingPathComponent:@"stick"];
    assert([favorites() containsObject:@"Stick"] && [favoritePath(@"Stick") isEqual:stick]);
    assert([favoritePath(label) isEqual:dir] && !driveRoot(stick));
    assert([volumeName(stick) isEqual:@"Stick"] && [volumeName([stick stringByAppendingString:@"/a/b"]) isEqual:@"Stick"]);
    assert(!volumeName([stick stringByAppendingString:@"2"]));
    NSArray *stop=[NSArray arrayWithObjects:@"mount",@"--stop",@"/dev/sdz",nil];
    assert([volumeReleaseArguments(@"Stick") isEqual:stop]);
    assert([[volumeReleaseArguments(@"Disc") objectAtIndex:1] isEqual:@"--eject"]);
    assert([[volumeReleaseArguments(@"Disc") lastObject] hasPrefix:@"file:///"]);
    assert([[volumeReleaseArguments(@"Share") objectAtIndex:1] isEqual:@"--unmount"]);
    assert(!volumeReleaseArguments(@"Odd") && !volumeReleaseArguments(@"Bare") && !volumeReleaseArguments(@"Missing"));
    assert([[NSFileManager defaultManager] removeItemAtPath:volumes error:NULL]);
    assert(updateVolumeRoots() && ![favorites() containsObject:@"Stick"]);
    assert([[NSFileManager defaultManager] removeItemAtPath:manifest error:NULL]);
    assert(updateDriveRoots() && ![favorites() containsObject:label]);
    [pool drain];
    return 0;
}
