// SPDX-License-Identifier: GPL-2.0-or-later
// A new pipe per request keeps stale preview results out of the current view.
@class ClipRequest;
@protocol ClipReceiver
- (void)request:(ClipRequest *)request event:(NSDictionary *)event;
- (void)finished:(ClipRequest *)request;
@end

@interface ClipRequest : NSObject {
    NSTask *task;
    NSFileHandle *reader;
    NSMutableData *buffer;
    id<ClipReceiver> receiver;
}
- (id)initWithArguments:(NSArray *)args input:(id)input receiver:(id<ClipReceiver>)target;
- (void)cancel;
@end

@implementation ClipRequest
// Input travels as JSON in an unlinked private file, never in the arguments.
- (id)initWithArguments:(NSArray *)args input:(id)input receiver:(id<ClipReceiver>)target {
    if (!(self = [super init])) return nil;
    receiver = target;
    buffer = [[NSMutableData alloc] init];
    task = [[NSTask alloc] init];
    NSString *script = [[NSBundle mainBundle] pathForResource:@"clip" ofType:@"py"];
    [task setLaunchPath:@"/usr/bin/python3"];
    [task setArguments:[[NSArray arrayWithObjects:@"-I",script,nil] arrayByAddingObjectsFromArray:args]];
    NSPipe *pipe = [NSPipe pipe];
    [task setStandardOutput:pipe];
    reader = [[pipe fileHandleForReading] retain];
    FILE *file = input ? tmpfile() : NULL;
    if (input) {
        NSData *data = [NSJSONSerialization dataWithJSONObject:input options:0 error:NULL];
        if (!file || !data || fwrite([data bytes],1,[data length],file)!=[data length] || fflush(file)) {
            if (file) fclose(file);
            [self release];
            return nil;
        }
        rewind(file);
        [task setStandardInput:[[[NSFileHandle alloc] initWithFileDescriptor:fileno(file)] autorelease]];
    }
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(read:)
        name:NSFileHandleReadCompletionNotification object:reader];
    @try {
        [task launch];
        [reader readInBackgroundAndNotify];
    } @catch (NSException *exception) {
        [self release];
        self = nil;
    }
    if (file) fclose(file);
    return self;
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [task release]; [buffer release]; [reader release];
    [super dealloc];
}
- (void)cancel { if ([task isRunning]) [task terminate]; }
- (void)read:(NSNotification *)notification {
    [[self retain] autorelease];
    NSData *chunk = [[notification userInfo] objectForKey:NSFileHandleNotificationDataItem];
    if (![chunk length]) {
        [receiver finished:self];
        return;
    }
    NSUInteger offset = [buffer length];
    [buffer appendData:chunk];
    const unsigned char *bytes = [buffer bytes];
    NSUInteger start = 0;
    for (NSUInteger i=offset; i<[buffer length]; i++) {
        if (bytes[i]!='\n') continue;
        NSData *line = [buffer subdataWithRange:NSMakeRange(start,i-start)];
        id event = [NSJSONSerialization JSONObjectWithData:line options:0 error:NULL];
        if ([event isKindOfClass:[NSDictionary class]]) [receiver request:self event:event];
        start = i+1;
    }
    if (start) [buffer replaceBytesInRange:NSMakeRange(0,start) withBytes:NULL length:0];
    [reader readInBackgroundAndNotify];
}
@end
