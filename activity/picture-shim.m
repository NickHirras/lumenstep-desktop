// SPDX-License-Identifier: GPL-2.0-or-later
// Preloaded into Activity Monitor by activity/picture-test. It takes orders from the pipe in
// LA_PICTURE_ORDERS and adds a line to LA_PICTURE_DONE after each. Nothing of it is in the program itself.
//   read    one reading, on the path the timer takes. The timer itself is switched off.
//   flood   fill the window with one color, so that every pixel has to be sent again
//   whole   forget what was drawn before, and draw everything
#import <AppKit/AppKit.h>
#include <objc/runtime.h>

@interface LAPictureOrders : NSObject @end
static BOOL reading;
static IMP publish;

static void done(void) {
    FILE *f = fopen(getenv("LA_PICTURE_DONE"), "a");
    if (f) { fputs("done\n", f); fclose(f); }
}
static void nothing(id self, SEL _cmd, ...) {}
static void published(id self, SEL _cmd, id next) {
    ((void (*)(id, SEL, id))publish)(self, _cmd, next);
    if (reading) { reading = NO; done(); }
}
static NSWindow *shown(void) {
    for (NSWindow *w in [NSApp windows])
        if ([w isVisible] && [[w contentView] isKindOfClass:NSClassFromString(@"LAMonitor")]) return w;
    return nil;
}
static id monitor(void) { return [shown() contentView]; }
static void forget(NSView *view) {
    // The texts the rows kept from the reading before.
    Ivar kept = class_getInstanceVariable([view class], "textCount");
    if (kept) *(NSUInteger *)((char *)view+ivar_getOffset(kept)) = 0;
    [view setNeedsDisplay:YES];
    for (NSView *child in [view subviews]) forget(child);
}

@implementation LAPictureOrders
+ (void)load {
    if (!getenv("LA_PICTURE_ORDERS")) return;
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(launched:)
        name:NSApplicationDidFinishLaunchingNotification object:nil];
}
+ (void)launched:(NSNotification *)note {
    Class c = NSClassFromString(@"LAMonitor");
    Method m = class_getInstanceMethod(c, @selector(publish:));
    publish = method_setImplementation(m, (IMP)published);
    method_setImplementation(class_getInstanceMethod(c, @selector(tick:)), (IMP)nothing);
    // The caret blinks by a clock of its own.
    method_setImplementation(class_getInstanceMethod([NSTextView class],
        @selector(drawInsertionPointInRect:color:turnedOn:)), (IMP)nothing);
    [NSThread detachNewThreadSelector:@selector(listen:) toTarget:self withObject:nil];
}
+ (void)listen:(id)sender {
    FILE *orders = fopen(getenv("LA_PICTURE_ORDERS"), "r");
    char line[64];
    while (orders && fgets(line, sizeof(line), orders)) {
        NSAutoreleasePool *pool = [NSAutoreleasePool new];
        [self performSelectorOnMainThread:@selector(order:) withObject:[NSString stringWithUTF8String:strtok(line, "\n")]
            waitUntilDone:YES];
        [pool drain];
    }
}
+ (void)order:(NSString *)order {
    NSWindow *window = shown();
    if ([order isEqual:@"read"]) {
        reading = YES;
        [monitor() performSelector:@selector(refresh:) withObject:nil];
        return;
    }
    NSView *frame = [[window contentView] superview];
    if ([order isEqual:@"flood"]) {
        [frame lockFocus];
        [[NSColor magentaColor] set];
        NSRectFill([frame bounds]);
        [frame unlockFocus];
        [window flushWindow];
    } else {
        forget(frame);
        [window display];
    }
    done();
}
@end
