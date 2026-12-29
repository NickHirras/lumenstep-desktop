// SPDX-License-Identifier: GPL-2.0-or-later
#import "LNCollections.h"
#include <assert.h>

static NSDictionary *note(NSString *identifier, NSArray *paths, BOOL done) {
    NSArray *objects = [NSArray arrayWithObjects:
        [NSDictionary dictionaryWithObjectsAndKeys:@"check",@"type",@"Find #Blüe-heron in #marsh. C#code",@"text",
            [NSNumber numberWithBool:done],@"checked",nil],
        [NSDictionary dictionaryWithObjectsAndKeys:@"image",@"type",@"Photo #field_trip #Marsh",@"caption",nil],
        [NSDictionary dictionaryWithObject:@"ink" forKey:@"type"],nil];
    return [NSDictionary dictionaryWithObjectsAndKeys:identifier,@"id",paths,@"collections",objects,@"objects",
        @"Sketch #Marsh",@"title",[NSArray arrayWithObjects:@"marsh",@"#Birds",[NSNull null],nil],@"tags",
        [NSArray arrayWithObject:[NSDictionary dictionaryWithObject:@"West bank" forKey:@"text"]],@"handwriting",nil];
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSUserDefaults *prefs = [NSUserDefaults standardUserDefaults];
    LNCollections *library = [[LNCollections alloc] initWithDefaults:prefs];
    NSString *parent = LNFolderKey(@"Field notes");
    NSDictionary *ridge = note(@"a",[NSArray arrayWithObjects:@"Field notes/West",@"Field notes/East/Pier",@"Inbox",nil],NO);
    NSDictionary *dock = note(@"b",[NSArray arrayWithObject:@"Field notes 2"],YES);
    NSDictionary *plan = note(@"c",[NSArray array],NO);
    NSArray *notes = [NSArray arrayWithObjects:ridge,dock,plan,nil];
    [library update:notes];
    assert([[LNNoteTags(ridge) componentsJoinedByString:@","] isEqual:@"birds,blüe-heron,field_trip,marsh"]);
    assert([[library keys] indexOfObject:LNFolderKey(@"Inbox")]==3);
    assert([[library keys] indexOfObject:LNFolderKey(@"Field notes/East/Pier")]==6);
    assert([library count:parent]==1 && [library count:@"tag/marsh"]==3 && [library count:@"open"]==2);
    assert([library count:@"unfiled"]==1 && [library count:@"all"]==3);
    assert([library preview:ridge scope:parent query:@"#MARSH in:\"Field notes/East\" has:image has:ink is:open"]);
    assert(![library preview:dock scope:parent query:@"#marsh"]);
    assert(![library preview:ridge scope:@"all" query:@"#field"]);
    assert([library preview:dock scope:@"tag/birds" query:@"is:done"]);
    assert(![library preview:dock scope:@"tag/birds" query:@"is:open"]);
    assert([[library preview:ridge scope:@"all" query:@"photo"] hasPrefix:@"Photo"]);
    assert([[library preview:ridge scope:@"open" query:@"\"West bank\" #birds"] isEqual:@"West bank"]);
    assert(![library preview:ridge scope:@"all" query:@"\"bank west\""]);
    assert(![library save:@"" scope:@"all"]);
    NSString *identifier = [library save:@"#marsh is:open" scope:parent];
    assert(identifier && ![library save:@"#marsh is:open" scope:parent]);
    [library release];
    library = [[LNCollections alloc] initWithDefaults:prefs];
    [library update:notes];
    assert([library count:identifier]==1 && [library preview:ridge scope:identifier query:@"#birds"]);
    assert(![library preview:plan scope:identifier query:@""]);
    [library update:[NSArray arrayWithObjects:dock,plan,nil]];
    assert([library count:identifier]==0 && [library title:identifier]);
    [library update:[NSArray arrayWithObject:note(@"a",[ridge objectForKey:@"collections"],YES)]];
    assert([library count:identifier]==0 && ![library count:@"open"]);
    [library update:notes];
    assert([library count:identifier]==1);
    NSMutableDictionary *drawn = [NSMutableDictionary dictionaryWithDictionary:ridge];
    NSDictionary *stroke = [NSDictionary dictionaryWithObject:@"ink" forKey:@"type"];
    [drawn setObject:[[ridge objectForKey:@"objects"] arrayByAddingObject:stroke] forKey:@"objects"];
    [library update:[NSArray arrayWithObject:drawn]];
    assert([library count:identifier]==1 && [library preview:drawn scope:identifier query:@"has:ink"]);
    [library remove:identifier];
    [library update:notes];
    assert(![library title:identifier] && [library canSave:@"#marsh is:open" scope:parent]);
    [library release];
    [pool drain];
    puts("Notes nested collections, tags, scoped saved searches and task changes passed.");
    return 0;
}
