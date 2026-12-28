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
    if ([op isEqual:@"heavy"] || [op isEqual:@"damaged"]) {
        // A photo that no Trash can hold, for the first contact in the list. Or a GIF with no
        // colors and a TIFF for more than 4 GB, either of which crashes GNUstep.
        path = [home stringByAppendingPathComponent:@"GNUstep/Library/LumenContacts/AddressBook.plist"];
        state = [NSPropertyListSerialization propertyListWithData:[NSData dataWithContentsOfFile:path]
            options:NSPropertyListMutableContainers format:NULL error:NULL];
        NSUInteger i;
        for (i=0;i<[[state objectForKey:@"people"] count];i++) {
            NSMutableDictionary *person = [[state objectForKey:@"people"] objectAtIndex:i];
            NSString *first = [person objectForKey:@"FirstName"];
            NSData *photo = nil;
            if ([op isEqual:@"heavy"]) {
                if ([first isEqual:@"Daniel"]) photo = [NSMutableData dataWithLength:33<<20];
            } else if ([first isEqual:@"Elena"])
                photo = [NSData dataWithBytes:"GIF89a\2\0\2\0\0\0\0,\0\0\0\0\2\0\2\0\0\2\2\204Q\0;" length:29];
            else if ([first isEqual:@"Isabel"])
                photo = [NSData dataWithBytes:"II+\0\10\0\0\0\377\377\377\377\377\377\377\377\377\377\377\377\377\377\377\377\377" length:29];
            if (photo) [person setObject:photo forKey:@"Image"];
        }
    }
    if ([op isEqual:@"age"]) {
        if ([trash count]!=1) return 2;
        NSMutableDictionary *entry = [trash lastObject];
        [entry setObject:[NSDate dateWithTimeIntervalSinceNow:-29*86400] forKey:@"date"];
        NSMutableDictionary *expired = [[entry mutableCopy] autorelease];
        [expired setObject:@"Expired fixture" forKey:@"name"];
        [expired setObject:[NSDate dateWithTimeIntervalSinceNow:-31*86400] forKey:@"date"];
        [trash addObject:expired];
    } else if ([op isEqual:@"full"]) {
        // Two old photos, with less room left than one more contact takes.
        NSDictionary *entry = [trash lastObject];
        NSUInteger room = (32<<20) - 200;
        int i;
        for (i=0;i<2;i++) {
            NSMutableDictionary *old = [NSPropertyListSerialization propertyListWithData:
                [NSPropertyListSerialization dataWithPropertyList:entry format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL]
                options:NSPropertyListMutableContainers format:NULL error:NULL];
            [old setObject:i ? @"Newer photo" : @"Oldest photo" forKey:@"name"];
            [old setObject:[NSDate dateWithTimeIntervalSinceNow:(i-10)*86400] forKey:@"date"];
            [trash insertObject:old atIndex:i];
            NSMutableData *photo = [NSMutableData dataWithLength:i ? 0 : 16<<20];
            [[[old objectForKey:@"snapshot"] objectForKey:@"record"] setObject:photo forKey:@"Image"];
            if (!i) continue;
            [photo setLength:room - [[NSPropertyListSerialization dataWithPropertyList:state
                format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL] length]];
        }
    } else if ([op isEqual:@"madeRoom"]) {
        if ([trash count]!=3) return 7;
        return ![[[trash objectAtIndex:0] objectForKey:@"name"] isEqual:@"Newer photo"];
    } else if ([op isEqual:@"untouched"]) {
        return [trash count]!=3 || [state objectForKey:@"local"] ? 8 : 0;
    } else if ([op isEqual:@"draftKept"]) {
        if ([trash count]!=2 || ![[[trash objectAtIndex:0] objectForKey:@"name"] isEqual:@"Newer photo"]) return 9;
        return ![[[[state objectForKey:@"local"] objectForKey:@"values"] objectAtIndex:0] isEqual:@"Rosalind"];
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
    } else if (![op isEqual:@"broken"] && ![op isEqual:@"heavy"] && ![op isEqual:@"damaged"]) return 3;
    NSData *output = [op isEqual:@"broken"] ? [@"{ truncated =" dataUsingEncoding:NSUTF8StringEncoding] :
        [NSPropertyListSerialization dataWithPropertyList:state format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL];
    if (![output writeToFile:path atomically:YES]) return 4;
    puts([path fileSystemRepresentation]);
    [pool drain];
    return 0;
}
