// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenLoad.h"
#import "LumenKit.h"
#import "LumenMotion.h"
#import "LumenDisk.inc"
#import "LumenWaiting.h"
#include <errno.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

id LMLoadBytes(NSString *path, id context, LMDiskAsk *ask)
{
    int fd = open([path fileSystemRepresentation], O_RDONLY | O_CLOEXEC);
    struct stat st;
    if (fd < 0 || fstat(fd, &st)) {
        int problem = errno;
        if (fd >= 0) close(fd);
        [ask fail:problem reason:nil];
        return nil;
    }
    unsigned long long most = context ? [context unsignedLongLongValue] : 0;
    if (!S_ISREG(st.st_mode) || (most && (unsigned long long)st.st_size > most)) {
        close(fd);
        [ask fail:S_ISDIR(st.st_mode) ? EISDIR : S_ISREG(st.st_mode) ? EFBIG : EINVAL reason:nil];
        return nil;
    }
    NSMutableData *data = [NSMutableData dataWithCapacity:(NSUInteger)st.st_size];
    char *piece = malloc(1 << 18);
    int problem = piece ? 0 : ENOMEM;
    // In pieces, so that Stop is heard between two of them.
    while (!problem && ![ask isCancelled]) {
        ssize_t n = read(fd, piece, 1 << 18);
        if (n < 0 && errno == EINTR) continue;
        if (n < 0) problem = errno;
        else if (n == 0) break;
        else if (most && [data length] + (NSUInteger)n > most) problem = EFBIG;
        else [data appendBytes:piece length:(NSUInteger)n];
    }
    free(piece);
    close(fd);
    if (problem) { [ask fail:problem reason:nil]; return nil; }
    return [ask isCancelled] ? nil : data;
}

// ---- The notice at the foot of a window --------------------------------------
// Drawn as the HIG's toast is, and it stays for as long as the file is read.

@interface LMLoadNotice : NSView {
@public
    NSString *message;
    NSButton *stop;
}
- (void)say:(NSString *)text;
- (void)place;
@end

@implementation LMLoadNotice
- (id)initWithFrame:(NSRect)frame
{
    if ((self = [super initWithFrame:frame])) {
        stop = [[NSButton alloc] initWithFrame:NSZeroRect];
        [stop setButtonType:NSMomentaryPushInButton];
        [stop setBezelStyle:NSRoundedBezelStyle];
        [stop setTitle:@"Stop"];
        [self addSubview:stop];
    }
    return self;
}
- (void)dealloc
{
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [message release];
    [stop release];
    [super dealloc];
}
- (BOOL)isFlipped { return YES; }
- (NSString *)accessibilityRole { return NSAccessibilityGroupRole; }
- (NSString *)accessibilityLabel
{
    return [message stringByReplacingOccurrencesOfString:@"\n" withString:@" "] ?: @"";
}
// A press on the notice is not one on what it covers.
- (void)mouseDown:(NSEvent *)event { (void)event; }
- (void)rightMouseDown:(NSEvent *)event { (void)event; }
- (void)otherMouseDown:(NSEvent *)event { (void)event; }
- (void)scrollWheel:(NSEvent *)event { (void)event; }

- (NSDictionary *)attributes
{
    NSMutableParagraphStyle *wrap = [[[NSMutableParagraphStyle alloc] init] autorelease];
    [wrap setLineBreakMode:NSLineBreakByWordWrapping];
    return [NSDictionary dictionaryWithObjectsAndKeys:LMFontWeight(LMTypeLabelSize, LMTypeMediumWeight), NSFontAttributeName,
        LMRawColor(LMPaletteCurrent().ink), NSForegroundColorAttributeName, wrap, NSParagraphStyleAttributeName, nil];
}

- (CGFloat)textHeight:(CGFloat)width
{
    NSRect box = [message boundingRectWithSize:NSMakeSize(width, 10000) options:NSStringDrawingUsesLineFragmentOrigin
                                    attributes:[self attributes]];
    return ceil(NSHeight(box)) + 2;
}

- (void)place
{
    NSView *root = [self superview];
    if (!root) return;
    NSRect rb = [root bounds];
    CGFloat button = 76, width = MIN((CGFloat)LMSizeToast, MAX(180.0, NSWidth(rb) - 2.0 * LMSpace4));
    CGFloat text = width - 2.0 * LMSpace4 - button - LMSpace3;
    CGFloat height = MAX(44.0, [self textHeight:text] + 2.0 * LMSpace3);
    CGFloat x = floor((NSWidth(rb) - width) * 0.5);
    CGFloat y = [root isFlipped] ? NSHeight(rb) - LMSpace8 - height : LMSpace8;
    [self setFrame:NSMakeRect(x, y, width, height)];
    [stop setFrame:NSMakeRect(width - LMSpace3 - button, floor((height - 29) * 0.5), button, 29)];
    [self setNeedsDisplay:YES];
}

- (void)rootResized:(NSNotification *)note
{
    (void)note;
    [self place];
}

- (void)say:(NSString *)text
{
    if ([text isEqual:message]) return;
    [message autorelease];
    message = [text copy];
    [self place];
    NSAccessibilityPostNotificationWithUserInfo(self, NSAccessibilityAnnouncementRequestedNotification,
        [NSDictionary dictionaryWithObject:[self accessibilityLabel] forKey:NSAccessibilityAnnouncementKey]);
    if (getenv("LUMEN_LOAD_TEST")) {
        // Where Stop is, from the top left of the window, for a test's pointer.
        NSRect in = [stop convertRect:[stop bounds] toView:nil];
        NSLog(@"LMLoad: %@ [Stop %d %d]", [self accessibilityLabel], (int)NSMidX(in),
              (int)(NSHeight([[self window] frame]) - NSMidY(in)));
    }
}

- (void)drawRect:(NSRect)dirty
{
    (void)dirty;
    LMPalette p = LMPaletteCurrent();
    NSBezierPath *card = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect([self bounds], 0.5, 0.5)
                                                         xRadius:LMRadiusOverlay yRadius:LMRadiusOverlay];
    [LMRawColor(p.dark ? LMPaletteDarkRaised : LMPaletteLightRaised) setFill];
    [card fill];
    [LMRawColor(p.borderStrong) setStroke];
    [card setLineWidth:LMStrokeRule];
    [card stroke];
    CGFloat width = NSMinX([stop frame]) - LMSpace3 - LMSpace4, height = [self textHeight:width];
    [message drawInRect:NSMakeRect(LMSpace4, floor((NSHeight([self bounds]) - height) * 0.5), width, height)
         withAttributes:[self attributes]];
}
@end

// Escape, when nothing in the window wanted it. Sits after the content view
// in the responder chain while something is being read.
@interface LMLoadKeys : NSResponder {
@public
    NSWindow *window;
}
@end

@implementation LMLoadKeys
- (void)keyDown:(NSEvent *)event
{
    NSString *typed = [event characters];
    if ([typed length] && [typed characterAtIndex:0] == 0x1b && [LMLoad stopIn:window]) return;
    [super keyDown:event];
}
- (void)cancelOperation:(id)sender
{
    if (![LMLoad stopIn:window]) [[self nextResponder] tryToPerform:_cmd with:sender];
}
@end

// What one window is reading.
@interface LMLoadWindow : NSObject {
@public
    NSWindow *window;       // Not retained. Forgotten when it closes.
    NSMutableArray *loads;
    LMLoadNotice *notice;
    LMLoadKeys *keys;
    NSView *spliced;        // The view whose next responder was taken, to give it back.
    NSTimer *timer;
}
+ (LMLoadWindow *)of:(NSWindow *)window make:(BOOL)make;
- (void)add:(LMLoad *)load;
- (void)remove:(LMLoad *)load;
- (void)look;
@end

@interface LMLoad (LMPrivate)
- (void)read:(LMDiskAsk *)answer;
- (double)waited;
@end

static NSMutableArray *lmLoadWindows;

@implementation LMLoadWindow
+ (LMLoadWindow *)of:(NSWindow *)window make:(BOOL)make
{
    for (LMLoadWindow *one in lmLoadWindows) if (one->window == window) return one;
    if (!make || !window) return nil;
    LMLoadWindow *one = [[self new] autorelease];
    one->window = window;
    one->loads = [NSMutableArray new];
    [[NSNotificationCenter defaultCenter] addObserver:one selector:@selector(closing:)
                                                 name:NSWindowWillCloseNotification object:window];
    if (!lmLoadWindows) lmLoadWindows = [NSMutableArray new];
    [lmLoadWindows addObject:one];
    return one;
}

- (void)dealloc
{
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [timer invalidate];
    [timer release];
    [notice removeFromSuperview];
    [notice release];
    [keys release];
    [loads release];
    [super dealloc];
}

- (void)closing:(NSNotification *)note
{
    (void)note;
    [LMLoad stopIn:window];
}

- (void)tick:(NSTimer *)sender
{
    (void)sender;
    [self look];
    // GNUstep paints siblings in the order they were added, so a view under
    // the notice that paints itself again paints over it. Painted with every
    // tick, the notice is never gone for longer than that.
    [notice setNeedsDisplay:YES];
}

- (void)stopPressed:(id)sender
{
    (void)sender;
    [LMLoad stopIn:window];
}

- (void)add:(LMLoad *)load
{
    [loads addObject:load];
    if (!timer) {
        timer = [[NSTimer timerWithTimeInterval:0.1 target:self selector:@selector(tick:) userInfo:nil repeats:YES] retain];
        for (NSString *mode in [NSArray arrayWithObjects:NSDefaultRunLoopMode, NSModalPanelRunLoopMode,
                                                         NSEventTrackingRunLoopMode, nil])
            [[NSRunLoop currentRunLoop] addTimer:timer forMode:mode];
    }
    NSView *content = [window contentView];
    if (!keys && content) {
        keys = [LMLoadKeys new];
        keys->window = window;
        [keys setNextResponder:[content nextResponder]];
        [content setNextResponder:keys];
        spliced = content;
    }
}

- (void)remove:(LMLoad *)load
{
    [[self retain] autorelease];
    [loads removeObject:load];
    if ([loads count]) { [self look]; return; }
    [timer invalidate];
    [timer release]; timer = nil;
    if (keys) {
        // Only where it was put: the window may have a new content view by now.
        if (spliced == [window contentView] && [spliced nextResponder] == keys) [spliced setNextResponder:[keys nextResponder]];
        [keys release]; keys = nil;
        spliced = nil;
    }
    if (notice) {
        if ([window firstResponder] == notice->stop) [window makeFirstResponder:nil];
        [notice removeFromSuperview];
        [notice release]; notice = nil;
        // Now, not with the next turn of the loop: what the app does with the
        // answer may be an alert, and the notice would stay on screen under it.
        [window displayIfNeeded];
        if (getenv("LUMEN_LOAD_TEST")) NSLog(@"LMLoad: notice gone");
    }
    [lmLoadWindows removeObject:self];
}

// Say what is being read, once it has taken long enough to be worth saying.
- (void)look
{
    LMLoad *oldest = [loads count] ? [loads objectAtIndex:0] : nil;
    if (!oldest) return;
    LMWaitPhase phase = LMWaitPhaseAfter([oldest waited]);
    if (phase != LMWaitOpening && phase != LMWaitSilent) return;
    NSString *path = [oldest path], *name = [path lastPathComponent], *text;
    LMWaitReach reach = LMWaitAttached;
    NSString *place = LMWaitPlaceName(path, &reach);
    if (phase == LMWaitSilent)
        text = [NSString stringWithFormat:@"%@.\n%@", LMWaitHeading(phase, 0, name, place, NO),
            LMWaitHint(phase, 0, place, reach, LMWaitAppName(), NO, @"stop")];
    else if ([loads count] > 1)
        text = [NSString stringWithFormat:@"Opening %lu files…", (unsigned long)[loads count]];
    else
        text = LMWaitHeading(phase, 0, name, place, NO);
    NSView *root = [window contentView];
    if (!notice && root) {
        notice = [[LMLoadNotice alloc] initWithFrame:NSZeroRect];
        [notice->stop setTarget:self];
        [notice->stop setAction:@selector(stopPressed:)];
        [root addSubview:notice];
        [root setPostsFrameChangedNotifications:YES];
        [[NSNotificationCenter defaultCenter] addObserver:notice selector:@selector(rootResized:)
                                                     name:NSViewFrameDidChangeNotification object:root];
    }
    [notice say:text];
}
@end

@implementation LMLoad
+ (LMLoad *)open:(NSString *)file work:(LMDiskWork)work context:(id)given in:(NSWindow *)owner
          target:(id)receiver action:(SEL)selector
{
    LMLoad *load = [[self new] autorelease];
    load->path = [file copy];
    load->context = [given retain];
    load->window = owner;
    load->target = [receiver retain];
    load->action = selector;
    load->began = LMMotionNow();
    // Held until it has been read or stopped, whoever else lets go of it.
    [load retain];
    [[LMLoadWindow of:owner make:YES] add:load];
    LMDiskAsk *asked = [[LMDisk shared] carryOut:work path:file context:given target:load then:@selector(read:)];
    // A place that answers at once has been through -read: by now.
    if (!load->finished) load->ask = [asked retain];
    return load;
}

+ (NSArray *)loadsIn:(NSWindow *)owner
{
    LMLoadWindow *one = [LMLoadWindow of:owner make:NO];
    return one ? [NSArray arrayWithArray:one->loads] : [NSArray array];
}

+ (BOOL)stopIn:(NSWindow *)owner
{
    NSArray *loads = [self loadsIn:owner];
    for (LMLoad *load in loads) [load stop];
    return [loads count] > 0;
}

- (void)dealloc
{
    [path release]; [reason release]; [context release]; [result release]; [target release]; [ask release];
    [super dealloc];
}

- (NSString *)path { return path; }
- (id)context { return context; }
- (id)result { return result; }
- (BOOL)isFinished { return finished; }
- (BOOL)isStopped { return stopped; }
- (int)failureCode { return failure; }
- (NSString *)failureReason { return reason; }
- (double)waited { return LMMotionNow() - began; }

- (NSString *)failureMessage
{
    if (!finished || stopped || result) return nil;
    if ([reason length]) return reason;
    LMWaitReach reach = LMWaitAttached;
    NSString *place = LMWaitPlaceName(path, &reach);
    int code = failure ?: EIO;
    if (code == EISDIR) return [NSString stringWithFormat:@"“%@” is a folder.", [path lastPathComponent]];
    if (code == EFBIG) return [NSString stringWithFormat:@"“%@” is too large to open here.", [path lastPathComponent]];
    NSString *heading = LMWaitHeading(LMWaitFailed, code, [path lastPathComponent], place, NO);
    NSString *hint = LMWaitHint(LMWaitFailed, code, place, reach, LMWaitAppName(), NO, @"stop");
    return [hint length] ? [NSString stringWithFormat:@"%@. %@", heading, hint] : [heading stringByAppendingString:@"."];
}

// Finished one way or another: tell the owner once and let go.
- (void)done
{
    if (finished) return;
    finished = YES;
    [[LMLoadWindow of:window make:NO] remove:self];
    window = nil;
    id receiver = [target autorelease];
    target = nil;
    [receiver performSelector:action withObject:self];
    [self autorelease];
}

- (void)read:(LMDiskAsk *)answer
{
    // Stopped before it came: the owner has heard, and what was read is dropped.
    if (finished) return;
    result = [[answer answer] retain];
    failure = [answer failureCode];
    reason = [[answer failure] copy];
    if (!result && !failure) failure = EIO;
    [self done];
}

- (void)stop
{
    if (finished) return;
    stopped = YES;
    [ask cancel];
    if (getenv("LUMEN_LOAD_TEST")) NSLog(@"LMLoad: stopped %@", [path lastPathComponent]);
    [self done];
}
@end
