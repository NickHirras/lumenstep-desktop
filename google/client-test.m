// SPDX-License-Identifier: GPL-2.0-or-later
#import "../kit/AccountClient.h"
#include <assert.h>
@interface Observer : NSObject <LMAccountObserver> {
@public
    BOOL changed;
    int replies;
}
@end
@implementation Observer
- (void)accountReply:(NSDictionary *)reply tag:(NSString *)tag {
    assert([NSThread isMainThread]);
    assert([tag isEqual:@"sources"]);
    assert([[reply objectForKey:@"sources"] count]==0 && ![reply objectForKey:@"error"]);
    replies++;
}
- (void)accountsChanged { changed=YES; }
@end

int main(void) {
    NSAutoreleasePool *pool=[NSAutoreleasePool new];
    assert([LMAccountClient available]);
    Observer *observer=[Observer new];
    LMAccountClient *client=[[LMAccountClient alloc] initWithService:@"contacts" target:observer];
    for (int i=0;i<3;i++) [client request:[NSDictionary dictionaryWithObject:@"sources" forKey:@"op"] tag:@"sources"];
    NSString *run=[NSString stringWithUTF8String:getenv("LUMEN_RUN")];
    [@"new" writeToFile:[run stringByAppendingPathComponent:@"library.changed"] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    NSDate *until=[NSDate dateWithTimeIntervalSinceNow:10];
    while ((!observer->changed || !observer->replies) && [until timeIntervalSinceNow]>0)
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.1]];
    assert(observer->changed && observer->replies==1);
    [client invalidate]; [client release]; [observer release]; [pool drain];
    return 0;
}
