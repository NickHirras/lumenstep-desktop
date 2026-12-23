// SPDX-License-Identifier: GPL-2.0-or-later
// Previews the widget that the last build checked and exported.
#import "AppController.h"
#import <LumenStep/LumenKit.h>
#import <LumenStep/LumenUtility.inc>
#import <LumenStep/LumenMenu.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

// The contact sheet, scaled down to the window's width.
@interface SheetView : NSImageView
@end
@implementation SheetView
- (void)resizeWithOldSuperviewSize:(NSSize)old
{
    NSSize image = [[self image] size];
    CGFloat width = MIN(NSWidth([[self superview] bounds]), image.width);
    if (image.width > 0)
        [self setFrameSize:NSMakeSize(width, width * image.height / image.width)];
}
@end

// Ask Desktop Widgets to open the export in Create My Widget.
// Returns nil on success and a message otherwise.
static NSString *sendToWidgets(NSString *path)
{
    const char *folders[] = {getenv("LUMEN_RUN"), getenv("XDG_RUNTIME_DIR")};
    int fd = -1;
    for (int i = 0; i < 2 && fd < 0; i++) {
        struct sockaddr_un address = {.sun_family = AF_UNIX};
        if (!folders[i] || snprintf(address.sun_path, sizeof(address.sun_path),
                "%s/lumen-widgets.sock", folders[i]) >= (int)sizeof(address.sun_path))
            continue;
        fd = socket(AF_UNIX, SOCK_STREAM, 0);
        if (fd >= 0 && connect(fd, (struct sockaddr *)&address, sizeof(address))) {
            close(fd);
            fd = -1;
        }
    }
    if (fd < 0) return @"Desktop Widgets is not running in this session.";
    struct timeval limit = {.tv_sec = 5};
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, sizeof(limit));
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &limit, sizeof(limit));
    NSDictionary *request = [NSDictionary dictionaryWithObjectsAndKeys:
        @"widget_import_preview", @"op", path, @"path",
        [NSNumber numberWithBool:YES], @"raise_studio", nil];
    NSMutableData *message = [NSMutableData dataWithData:
        [NSJSONSerialization dataWithJSONObject:request options:0 error:NULL]];
    [message appendBytes:"\n" length:1];
    NSString *problem = @"Desktop Widgets did not answer.";
    if (send(fd, [message bytes], [message length], MSG_NOSIGNAL) == (ssize_t)[message length]) {
        // The broker sends its state first, one JSON object to a line.
        NSMutableData *reply = [NSMutableData data];
        char bytes[4096];
        ssize_t count;
        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:8];
        BOOL answered = NO;
        while (!answered && [deadline timeIntervalSinceNow] > 0 && [reply length] < (1 << 22) &&
               (count = recv(fd, bytes, sizeof(bytes), 0)) > 0) {
            [reply appendBytes:bytes length:count];
            const char *end;
            while (!answered && (end = memchr([reply bytes], '\n', [reply length]))) {
                NSUInteger length = end - (const char *)[reply bytes];
                id line = [NSJSONSerialization JSONObjectWithData:
                    [reply subdataWithRange:NSMakeRange(0, length)] options:0 error:NULL];
                [reply replaceBytesInRange:NSMakeRange(0, length + 1) withBytes:NULL length:0];
                if (![line isKindOfClass:[NSDictionary class]] ||
                    ![[line objectForKey:@"op"] isEqual:@"result"] ||
                    ![[line objectForKey:@"request_op"] isEqual:@"widget_import_preview"])
                    continue;
                answered = YES;
                problem = [[line objectForKey:@"ok"] boolValue] ? nil :
                    ([line objectForKey:@"error"] ?: @"Desktop Widgets rejected the widget.");
            }
        }
    }
    close(fd);
    return problem;
}

@implementation AppController

- (NSString *)exportPath
{
    return [project stringByAppendingPathComponent:@"build/PROJECTNAME.lumenwidget"];
}

- (NSTextField *)label:(NSRect)frame size:(CGFloat)size bold:(BOOL)bold in:(NSView *)view
{
    NSTextField *label = [[[NSTextField alloc] initWithFrame:frame] autorelease];
    [label setEditable:NO];
    [label setSelectable:YES];
    [label setBezeled:NO];
    [label setDrawsBackground:NO];
    [label setFont:LMFont(size, bold)];
    [label setAutoresizingMask:NSViewWidthSizable | NSViewMinYMargin];
    [view addSubview:label];
    return label;
}

- (NSButton *)button:(NSString *)title frame:(NSRect)frame action:(SEL)action in:(NSView *)view
{
    NSButton *button = [[[NSButton alloc] initWithFrame:frame] autorelease];
    [button setTitle:title];
    [button setBezelStyle:NSRoundedBezelStyle];
    [button setTarget:self];
    [button setAction:action];
    [view addSubview:button];
    return button;
}

- (void)applicationDidFinishLaunching:(NSNotification *)note
{
    // The application is built inside the project folder.
    project = [[[[NSBundle mainBundle] bundlePath] stringByDeletingLastPathComponent] copy];
    NSMenu *menu = LMUtilityMenu(@"PROJECTNAME", @"Widget", NO);
    [[menu addItemWithTitle:@"Send to Desktop Widgets" action:@selector(send:) keyEquivalent:@"\r"]
        setTarget:self];
    [[menu addItemWithTitle:@"Export .lumenwidget…" action:@selector(exportWidget:) keyEquivalent:@"e"]
        setTarget:self];

    NSRect frame = NSMakeRect(0, 0, 720, 600);
    window = [[LMUtilityWindow alloc] initWithContentRect:frame
        styleMask:NSTitledWindowMask | NSClosableWindowMask |
            NSMiniaturizableWindowMask | NSResizableWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    [window setTitle:@"PROJECTNAME — Widget Preview"];
    [window setContentMinSize:NSMakeSize(480, 360)];
    NSView *content = [window contentView];
    status = [self label:NSMakeRect(20, 564, 680, 22) size:14 bold:YES in:content];
    detail = [self label:NSMakeRect(20, 540, 680, 20) size:12 bold:NO in:content];

    NSData *data = [NSData dataWithContentsOfFile:
        [project stringByAppendingPathComponent:@"build/widget-report.json"]];
    NSDictionary *report = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
    BOOL ready = report && [[NSFileManager defaultManager] fileExistsAtPath:[self exportPath]];
    [status setStringValue:ready ?
        [NSString stringWithFormat:@"%@ · build/PROJECTNAME.lumenwidget", [report objectForKey:@"status"]] :
        @"No checked widget. Fix the build issues, then run again."];

    NSScrollView *scroll = [[[NSScrollView alloc] initWithFrame:NSMakeRect(20, 72, 680, 456)] autorelease];
    [scroll setHasVerticalScroller:YES];
    [scroll setBorderType:NSNoBorder];
    [scroll setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [content addSubview:scroll];
    NSImage *image = [[[NSImage alloc] initWithContentsOfFile:
        [project stringByAppendingPathComponent:@"build/contact-sheet.png"]] autorelease];
    if (image) {
        NSSize size = [scroll contentSize];
        CGFloat width = MIN(size.width, [image size].width);
        SheetView *sheet = [[[SheetView alloc] initWithFrame:
            NSMakeRect(0, 0, width, width * [image size].height / [image size].width)] autorelease];
        [sheet setImage:image];
        [sheet setImageScaling:NSScaleProportionally];
        [sheet setToolTip:@"Each widget size in light, dark, long text and empty states"];
        [scroll setDocumentView:sheet];
        [sheet scrollPoint:NSMakePoint(0, NSHeight([sheet frame]))];
    }

    NSButton *send = [self button:@"Send to Desktop Widgets" frame:NSMakeRect(20, 20, 220, 32)
        action:@selector(send:) in:content];
    NSButton *export = [self button:@"Export .lumenwidget…" frame:NSMakeRect(252, 20, 200, 32)
        action:@selector(exportWidget:) in:content];
    [send setEnabled:ready];
    [export setEnabled:ready];
    [send setNextKeyView:export];
    [export setNextKeyView:send];
    [window setInitialFirstResponder:send];
    [window center];
    [window makeKeyAndOrderFront:nil];
    // Run previews the widget right away when Desktop Widgets is available.
    if (ready) [self send:nil];
}

- (BOOL)validateMenuItem:(NSMenuItem *)item
{
    return [[NSFileManager defaultManager] fileExistsAtPath:[self exportPath]];
}

- (void)send:(id)sender
{
    [detail setStringValue:@"Sending to Desktop Widgets…"];
    [NSThread detachNewThreadSelector:@selector(sendInBackground:) toTarget:self withObject:[self exportPath]];
}

- (void)sendInBackground:(NSString *)path
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [self performSelectorOnMainThread:@selector(sent:) withObject:sendToWidgets(path) waitUntilDone:NO];
    [pool release];
}

- (void)sent:(NSString *)problem
{
    [detail setStringValue:problem ?: @"Previewing in Create My Widget."];
}

- (void)exportWidget:(id)sender
{
    NSSavePanel *panel = [NSSavePanel savePanel];
    [panel setRequiredFileType:@"lumenwidget"];
    if ([panel runModalForDirectory:NSHomeDirectory() file:@"PROJECTNAME.lumenwidget"] != NSOKButton) return;
    NSData *data = [NSData dataWithContentsOfFile:[self exportPath]];
    BOOL saved = data && [data writeToFile:[panel filename] atomically:YES];
    [detail setStringValue:saved ? [@"Exported to " stringByAppendingString:[panel filename]] :
        @"The widget could not be exported. Choose another folder."];
}

@end
