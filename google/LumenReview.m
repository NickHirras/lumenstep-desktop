// SPDX-License-Identifier: GPL-2.0-or-later
// The session service starts a separate confirmation window. Only a positive
// click writes the acknowledgement. Closing or killing the app never does.
#import "../kit/LumenKit.h"

@interface Review : NSView {
    NSDictionary *request;
}
- (id)initWithRequest:(NSDictionary *)info;
@end

@implementation Review
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    LMFill([self bounds], 0xf8fafd, 0);
    LMLabel([request objectForKey:@"heading"], 24, 20, 490, 19, YES, 0x20242c);
    LMLabel([request objectForKey:@"account"], 24, 50, 490, 13, YES, 0x1569df);
    LMLabel([request objectForKey:@"source"], 24, 72, 490, 12, NO, 0x676f7e);
    LMFill(NSMakeRect(22, 103, 496, 222), 0xffffff, 9);
}
- (void)decide:(NSButton *)sender {
    if ([sender tag] == 1) {
        puts("approved");
        fflush(stdout);
    }
    [NSApp terminate:nil];
}
- (id)initWithRequest:(NSDictionary *)info {
    if ((self=[super initWithFrame:NSMakeRect(0,0,540,392)])) {
        request=[info copy];
        NSScrollView *scroll=[[[NSScrollView alloc] initWithFrame:NSMakeRect(31,113,478,200)] autorelease];
        [scroll setHasVerticalScroller:YES];
        NSSize size=[scroll contentSize];
        NSTextView *body=[[[NSTextView alloc] initWithFrame:NSMakeRect(0,0,size.width,size.height)] autorelease];
        [body setEditable:NO];
        [body setRichText:NO];
        [body setVerticallyResizable:YES];
        [body setHorizontallyResizable:NO];
        [body setMaxSize:NSMakeSize(size.width,1000000)];
        [[body textContainer] setContainerSize:NSMakeSize(size.width,1000000)];
        [[body textContainer] setWidthTracksTextView:YES];
        [body setFont:LMFont(14, NO)];
        [body setBackgroundColor:LMColorSurfaceBg()];
        [body setTextColor:LMColorInk()];
        [body setString:[info objectForKey:@"detail"]];
        [scroll setDocumentView:body];
        [self addSubview:scroll];
        for (int i=0;i<2;i++) {
            NSButton *button=[[[NSButton alloc] initWithFrame:NSMakeRect(282+i*122,342,114,30)] autorelease];
            [button setTitle:i ? [info objectForKey:@"action"] : @"Cancel"];
            [button setTag:i];
            [button setTarget:self];
            [button setAction:@selector(decide:)];
            if (!i) [button setKeyEquivalent:@"\033"];
            [self addSubview:button];
        }
    }
    return self;
}
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    NSWindow *window=[[NSWindow alloc] initWithContentRect:[self bounds]
        styleMask:NSTitledWindowMask|NSClosableWindowMask backing:NSBackingStoreBuffered defer:NO];
    [window setTitle:@"Confirm Change"];
    [window setContentView:self];
    [window center];
    [window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
}
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)app { return YES; }
- (void)dealloc { [request release]; [super dealloc]; }
@end

int main(void) {
    NSAutoreleasePool *pool=[NSAutoreleasePool new];
    NSData *payload=[[NSFileHandle fileHandleWithStandardInput] readDataToEndOfFile];
    id info=[NSJSONSerialization JSONObjectWithData:payload options:0 error:NULL];
    if (![info isKindOfClass:[NSDictionary class]]) return 1;
    [NSApplication sharedApplication];
    Review *delegate=[[Review alloc] initWithRequest:info];
    [NSApp setDelegate:delegate];
    [NSApp run];
    [delegate release];
    [pool drain];
    return 0;
}
