// SPDX-License-Identifier: GPL-2.0-or-later
// Run only between launches of the disposable LumenContacts fixture.
#import <Foundation/Foundation.h>
#include <stdlib.h>
#include <string.h>

int main(int argc, char **argv) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    const char *envHome = getenv("HOME");
    NSString *home = (envHome && envHome[0] == '/')
        ? [[NSFileManager defaultManager] stringWithFileSystemRepresentation:envHome length:strlen(envHome)]
        : NSHomeDirectory();
    NSString *path = [home stringByAppendingPathComponent:@".local/state/lumenstep/contacts/recovery.plist"];
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (argc!=2 || ![data length]) return 1;
    NSMutableDictionary *state = [NSPropertyListSerialization propertyListWithData:data
        options:NSPropertyListMutableContainers format:NULL error:NULL];
    NSMutableArray *trash = [state objectForKey:@"trash"];
    NSString *op = [NSString stringWithUTF8String:argv[1]];
    if ([op isEqual:@"age"]) {
        if ([trash count]!=1) return 2;
        NSMutableDictionary *entry = [trash lastObject];
        [entry setObject:[NSDate dateWithTimeIntervalSinceNow:-29*86400] forKey:@"date"];
        NSMutableDictionary *expired = [[entry mutableCopy] autorelease];
        [expired setObject:@"Expired fixture" forKey:@"name"];
        [expired setObject:[NSDate dateWithTimeIntervalSinceNow:-31*86400] forKey:@"date"];
        [trash addObject:expired];
    } else if ([op isEqual:@"pruned"]) {
        return [trash count]!=1 || ![[[trash lastObject] objectForKey:@"name"] isEqual:@"Adrian Morgan"];
    } else if ([op isEqual:@"empty"]) {
        return !state || [trash count]!=0;
    } else if ([op isEqual:@"scalar"] || [op isEqual:@"multi"]) {
        NSMutableDictionary *record = [[[trash lastObject] objectForKey:@"snapshot"] objectForKey:@"record"];
        if ([op isEqual:@"scalar"]) {
            if (![[record objectForKey:@"FirstName"] isKindOfClass:[NSString class]]) return 5;
            [record setObject:[NSArray arrayWithObject:@"Wrong type"] forKey:@"FirstName"];
        } else {
            NSMutableDictionary *email = [[record objectForKey:@"Email"] lastObject];
            if (![[email objectForKey:@"Value"] isKindOfClass:[NSString class]]) return 6;
            [email setObject:[NSNumber numberWithInt:4] forKey:@"Value"];
        }
    } else if ([op isEqual:@"nested"]) {
        [state setObject:[NSNumber numberWithInt:1] forKey:@"schema"];
        NSMutableDictionary *entry = [[state objectForKey:@"trash"] lastObject];
        [[entry objectForKey:@"snapshot"] setObject:[NSArray arrayWithObject:[NSNumber numberWithInt:4]] forKey:@"lists"];
    } else if ([op isEqual:@"group"]) {
        [state setObject:[NSNumber numberWithInt:1] forKey:@"schema"];
        [state setObject:[NSNumber numberWithInt:4] forKey:@"groupDraft"];
    } else if ([op isEqual:@"future"]) {
        [state setObject:[NSNumber numberWithInt:99] forKey:@"schema"];
    } else if (![op isEqual:@"broken"]) return 3;
    NSData *output = [op isEqual:@"broken"] ? [@"{ truncated =" dataUsingEncoding:NSUTF8StringEncoding] :
        [NSPropertyListSerialization dataWithPropertyList:state format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL];
    if (![output writeToFile:path atomically:YES]) return 4;
    puts([path fileSystemRepresentation]);
    [pool drain];
    return 0;
}
