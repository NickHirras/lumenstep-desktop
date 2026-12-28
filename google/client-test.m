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

// Keeps the last answer to a write.
@interface Writer : NSObject <LMAccountObserver> { @public NSDictionary *reply; }
@end
@implementation Writer
- (void)accountReply:(NSDictionary *)answer tag:(NSString *)tag { [reply release]; reply=[answer retain]; }
- (void)accountsChanged {}
- (NSDictionary *)write {
    LMAccountClient *client=[[[LMAccountClient alloc] initWithService:@"mail" target:self] autorelease];
    [reply release]; reply=nil;
    [client request:[NSDictionary dictionaryWithObjectsAndKeys:@"write",@"op",@"send",@"action",nil] tag:@"w"];
    NSDate *until=[NSDate dateWithTimeIntervalSinceNow:10];
    while (!reply && [until timeIntervalSinceNow]>0)
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.05]];
    assert([[reply objectForKey:@"error"] length]);
    return reply;
}
// Reads the request, then goes away without a word.
- (void)hangUp:(NSNumber *)listener {
    NSAutoreleasePool *pool=[NSAutoreleasePool new];
    char buf[512];
    int fd=accept([listener intValue],NULL,NULL);
    assert(recv(fd,buf,sizeof(buf),0)>0);
    close(fd);
    [pool drain];
}
@end

// Only a write that no service has seen may be called unsent.
static void testLostWrites(void) {
    NSString *saved=[NSString stringWithUTF8String:getenv("LUMEN_RUN")];
    char folder[]="/tmp/client-test-XXXXXX";
    assert(mkdtemp(folder));
    setenv("LUMEN_RUN",folder,1);
    Writer *writer=[[Writer new] autorelease];
    NSDictionary *reply=[writer write];
    assert([[reply objectForKey:@"unsent"] boolValue] && ![reply objectForKey:@"uncertain"]);
    struct sockaddr_un addr={.sun_family=AF_UNIX};
    snprintf(addr.sun_path,sizeof(addr.sun_path),"%s/library.sock",folder);
    int fd=socket(AF_UNIX,SOCK_STREAM,0);
    assert(!bind(fd,(struct sockaddr *)&addr,sizeof(addr)) && !listen(fd,1));
    [NSThread detachNewThreadSelector:@selector(hangUp:) toTarget:writer withObject:[NSNumber numberWithInt:fd]];
    reply=[writer write];
    assert([[reply objectForKey:@"uncertain"] boolValue] && ![reply objectForKey:@"unsent"]);
    // A socket left behind by a service that ended.
    close(fd);
    assert([[[writer write] objectForKey:@"unsent"] boolValue]);
    unlink(addr.sun_path); rmdir(folder);
    setenv("LUMEN_RUN",[saved UTF8String],1);
}

int main(int argc, char **argv) {
    NSAutoreleasePool *pool=[NSAutoreleasePool new];
    testLostWrites();
    if (argc>1 && !strcmp(argv[1],"--no-hub")) { [pool drain]; return 0; }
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
