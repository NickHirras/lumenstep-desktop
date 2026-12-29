// SPDX-License-Identifier: GPL-2.0-or-later
#import "LNCapture.h"
#import "LNLibrary.h"
#import "../kit/LumenNotesReference.h"
#include <assert.h>

int main(void) {
    NSAutoreleasePool *pool=[NSAutoreleasePool new];
    NSDictionary *file=LMNotesFileReference(@"/tmp/Plan 1 #2.pdf");
    assert(LNValidCapture(file));
    assert([LNCaptureDestination([file objectForKey:@"uri"]) isEqual:@"/tmp/Plan 1 #2.pdf"]);
    assert([LNCaptureDestination(@"lumen-mail://message/box%3A%3Ca%40b%3E") isEqual:@"box:<a@b>"]);
    assert(LNCaptureDestination(@"lumen-recording:track-1"));
    for (NSString *bad in [NSArray arrayWithObjects:@"file://remote/a",@"file:////remote",
        @"lumen-recording:../abc",@"lumen-mail://message/%2Dflag",@"lumen-mail://message/a%0Ab",
        @"lumen-mail://message/a/b",@"lumen-mail://message/",@"file:///tmp/%00name",@"other:one",nil])
        if (LNCaptureDestination(bad)) { NSLog(@"Unexpected destination for %@",bad); return 1; }
    NSDictionary *note=LNInboxCapture(file);
    assert(![[note objectForKey:@"shared"] boolValue] && [[note objectForKey:@"collections"] containsObject:@"Inbox"]);
    NSArray *library=[NSArray arrayWithObject:note];
    NSDictionary *read=LNRead(library,[NSDictionary dictionaryWithObjectsAndKeys:@"read",@"action",[note objectForKey:@"id"],@"id",nil]);
    assert(![[read objectForKey:@"note"] objectForKey:@"capture"]);
    NSMutableDictionary *req=[NSMutableDictionary dictionaryWithDictionary:file];
    [req setObject:[NSNumber numberWithBool:YES] forKey:@"agent"];
    assert(!LNValidCapture(req));
    [req removeObjectForKey:@"agent"];
    [req setObject:@"extra" forKey:@"objects"];
    assert(!LNValidCapture(req));
    [req removeAllObjects];
    [req setObject:@"capture" forKey:@"action"];
    [req setObject:@"text" forKey:@"kind"];
    [req setObject:@"   " forKey:@"text"];
    assert(!LNValidCapture(req));
    [req setObject:@"Plan A\nNext steps" forKey:@"text"];
    assert(LNValidCapture(req) && [[LNInboxCapture(req) objectForKey:@"title"] isEqual:@"Plan A"]);
    [req setObject:[NSNull null] forKey:@"source"];
    assert(!LNValidCapture(req));
    [pool drain];
    puts("Notes private Inbox and source validation passed");
    return 0;
}
