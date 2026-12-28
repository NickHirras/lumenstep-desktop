// SPDX-License-Identifier: GPL-2.0-or-later
// Shared by the installed AppKit clients. External I/O runs on a bounded queue.
#import <AppKit/AppKit.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

@protocol LMAccountObserver
// A reply is always a dictionary. A write that failed has an `error` and, where the client itself
// has to say so, `uncertain` when it may have been made, or `unsent` when it cannot have been.
- (void)accountReply:(NSDictionary *)reply tag:(NSString *)tag;
- (void)accountsChanged;
@end

@interface LMAccountClient : NSObject {
    id observer;
    NSString *serviceName, *directory;
    NSOperationQueue *operations;
    NSMutableDictionary *current, *pending;
    NSTimer *monitor;
    NSString *revision;
}
+ (BOOL)available;
+ (void)openSettings;
- (id)initWithService:(NSString *)service target:(id)target;
- (void)request:(NSDictionary *)request tag:(NSString *)tag;
- (void)invalidate;
@end

@implementation LMAccountClient
+ (BOOL)available {
    return getenv("LUMEN_INSTALLED") && getenv("LUMEN_PERSONAL") && getenv("LUMEN_RUN");
}
+ (void)openSettings {
    if (![self available]) return;
    NSString *run=[NSString stringWithUTF8String:getenv("LUMEN_RUN")];
    [@"accounts" writeToFile:[run stringByAppendingPathComponent:@"out/show-settings"]
          atomically:YES encoding:NSUTF8StringEncoding error:NULL];
}
- (NSString *)revision {
    NSString *global=[NSString stringWithContentsOfFile:[directory stringByAppendingPathComponent:@"library.changed"]
                                              encoding:NSUTF8StringEncoding error:NULL] ?: @"";
    // A source revision wakes only clients using that service.
    if (![serviceName isEqual:@"contacts"] && ![serviceName isEqual:@"calendar"]) return global;
    NSString *marker=[NSString stringWithFormat:@"library.%@.changed",serviceName];
    NSString *local=[NSString stringWithContentsOfFile:[directory stringByAppendingPathComponent:marker]
                                             encoding:NSUTF8StringEncoding error:NULL] ?: @"";
    return [NSString stringWithFormat:@"%@/%@",global,local];
}
- (void)check:(NSTimer *)timer {
    NSString *fresh=[self revision];
    if (![fresh isEqual:revision]) {
        [revision release]; revision=[fresh copy];
        if ([observer respondsToSelector:@selector(accountsChanged)]) [observer accountsChanged];
    }
}
- (id)initWithService:(NSString *)service target:(id)target {
    if ((self=[super init])) {
        observer=target;
        serviceName=[service copy];
        current=[[NSMutableDictionary alloc] init];
        pending=[[NSMutableDictionary alloc] init];
        operations=[[NSOperationQueue alloc] init];
        [operations setMaxConcurrentOperationCount:4];
        if ([[self class] available]) {
            directory=[[NSString stringWithUTF8String:getenv("LUMEN_RUN")] copy];
            revision=[[self revision] copy];
            monitor=[[NSTimer scheduledTimerWithTimeInterval:1 target:self selector:@selector(check:)
                                                    userInfo:nil repeats:YES] retain];
        }
    }
    return self;
}
- (void)invalidate {
    observer=nil;
    [monitor invalidate]; [monitor release]; monitor=nil;
    [current removeAllObjects];
    for (NSOperation *job in [pending allValues]) [job cancel];
    [pending removeAllObjects];
    // Writes already submitted must finish even if the window is closed.
}
- (void)dealloc {
    [self invalidate];
    [revision release]; [directory release]; [serviceName release];
    [operations release]; [current release]; [pending release]; [super dealloc];
}
// `reached` says whether any of the request left this computer's app. Until then nothing
// can have come of it.
- (NSDictionary *)exchange:(NSDictionary *)request reached:(BOOL *)reached {
    *reached=NO;
    NSMutableData *outgoing=[NSMutableData dataWithData:[NSJSONSerialization dataWithJSONObject:request options:0 error:NULL]];
    if (!directory || ![outgoing length]) return nil;
    [outgoing appendBytes:"\n" length:1];
    struct sockaddr_un addr={.sun_family=AF_UNIX};
    const char *path=[[directory stringByAppendingPathComponent:@"library.sock"] fileSystemRepresentation];
    if (strlen(path)>=sizeof(addr.sun_path)) return nil;
    strcpy(addr.sun_path,path);
    int fd=socket(AF_UNIX,SOCK_STREAM|SOCK_CLOEXEC,0);
    if (fd<0) return nil;
    struct timeval timeout={[[request objectForKey:@"op"] isEqual:@"write"] ? 240 : 65,0};
    setsockopt(fd,SOL_SOCKET,SO_SNDTIMEO,&timeout,sizeof(timeout));
    setsockopt(fd,SOL_SOCKET,SO_RCVTIMEO,&timeout,sizeof(timeout));
    NSMutableData *data=[NSMutableData data];
    BOOL ok=connect(fd,(struct sockaddr *)&addr,sizeof(addr))==0;
    NSUInteger sent=0;
    while (ok && sent<[outgoing length]) {
        ssize_t n=send(fd,(const char *)[outgoing bytes]+sent,[outgoing length]-sent,MSG_NOSIGNAL);
        if (n<=0) ok=NO;
        else { sent+=n; *reached=YES; }
    }
    while (ok) {
        char buf[32768];
        ssize_t n=recv(fd,buf,sizeof(buf),0);
        if (n<=0 || [data length]+n>48*1024*1024) { ok=NO; break; }
        [data appendBytes:buf length:n];
        if (buf[n-1]=='\n') break;
    }
    close(fd);
    id result=ok ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
    return [result isKindOfClass:[NSDictionary class]] ? result : nil;
}
- (void)deliver:(NSArray *)job {
    NSString *tag=[job objectAtIndex:0];
    if ([job objectAtIndex:1]!=[NSNull null]) {
        if ([current objectForKey:tag]!=[job objectAtIndex:1]) return;
        [current removeObjectForKey:tag];
        [pending removeObjectForKey:tag];
    }
    [observer accountReply:[job objectAtIndex:2] tag:tag];
}
- (void)performRequest:(NSArray *)job {
    NSAutoreleasePool *pool=[[NSAutoreleasePool alloc] init];
    id key=[job objectAtIndex:1];
    BOOL reached;
    NSDictionary *reply=[self exchange:[job objectAtIndex:2] reached:&reached];
    if (!reply && key!=[NSNull null])
        reply=[NSDictionary dictionaryWithObject:@"Online Accounts is unavailable. Check System Settings." forKey:@"error"];
    else if (!reply && reached)
        reply=[NSDictionary dictionaryWithObjectsAndKeys:@"Could not confirm the change. Check the account before trying again.",
            @"error",[NSNumber numberWithBool:YES],@"uncertain",nil];
    else if (!reply)
        reply=[NSDictionary dictionaryWithObjectsAndKeys:
            @"Couldn’t reach Online Accounts, so nothing was changed. Try again in a moment.",@"error",
            [NSNumber numberWithBool:YES],@"unsent",nil];
    [self performSelectorOnMainThread:@selector(deliver:) withObject:
        [NSArray arrayWithObjects:[job objectAtIndex:0],key,reply,nil] waitUntilDone:NO];
    [pool drain];
}
- (void)request:(NSDictionary *)request tag:(NSString *)tag {
    NSMutableDictionary *command=[NSMutableDictionary dictionaryWithDictionary:request];
    [command setObject:serviceName forKey:@"service"];
    BOOL write=[[command objectForKey:@"op"] isEqual:@"write"];
    id key=write ? (id)[NSNull null] : (id)[[[NSObject alloc] init] autorelease];
    if (!write) [current setObject:key forKey:tag];
    NSArray *job=[NSArray arrayWithObjects:tag,key,command,nil];
    NSInvocationOperation *op=[[[NSInvocationOperation alloc] initWithTarget:self
                                  selector:@selector(performRequest:) object:job] autorelease];
    // Rapid typing and calendar navigation can outpace a slow account.
    // Drop superseded queued reads before they use a worker or a connection.
    if (!write) {
        [[pending objectForKey:tag] cancel];
        [pending setObject:op forKey:tag];
    }
    [operations addOperation:op];
}
@end
