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
    assert([[NSFileManager defaultManager] removeItemAtPath:manifest error:NULL]);
    assert(updateDriveRoots() && ![favorites() containsObject:label]);
    [pool drain];
    return 0;
}
