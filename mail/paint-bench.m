// SPDX-License-Identifier: GPL-2.0-or-later
#import "LMDocumentView.h"
#import "../kit/LumenTask.h"
#import "../kit/LumenScroll.inc"
#include <stdlib.h>
#include <sys/resource.h>
#include <time.h>
#include <objc/runtime.h>

enum { ScrollFrames = 96, PinchFrames = 24 };

static void require(BOOL condition, const char *message) {
    if (condition) return;
    fprintf(stderr, "paint-bench: %s\n", message);
    exit(EXIT_FAILURE);
}

static double now(void) {
    struct timespec reading;
    clock_gettime(CLOCK_MONOTONIC, &reading);
    return reading.tv_sec + reading.tv_nsec / 1e9;
}

static void moveTo(NSScrollView *scroll, NSPoint point) {
    NSClipView *clip = [scroll contentView];
    [clip scrollToPoint:[clip constrainScrollPoint:point]];
    [scroll reflectScrolledClipView:clip];
}

static double drawFrame(NSWindow *window, double start) {
    [window displayIfNeeded];
    [window flushWindow];
    double duration = now() - start;
    // Give timers and paint completions the time remaining in a 60 Hz frame.
    // The measurement above is the synchronous time occupied on the UI thread.
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:
        MAX(0.001, 1.0 / 60 - duration)]];
    return duration * 1000;
}

// Count time to a finished image separately from synchronous input work.
// The original synchronous reader has no pending raster.
static void settle(NSWindow *window, LMDocumentView *view, const char *label) {
    double start = now();
    Ivar pending = class_getInstanceVariable([view class], "pending");
    for (;;) {
        [window displayIfNeeded];
        [window flushWindow];
        if (!pending || !object_getIvar(view, pending)) break;
        require(now() - start < 8, "raster failed to settle");
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.005]];
    }
    if (pending) require(![[view valueForKey:@"renderFailed"] boolValue], "raster failed");
    struct rusage usage;
    getrusage(RUSAGE_SELF, &usage);
    printf("%s settle=%.2fms peak_rss=%ldKiB\n", label, (now() - start) * 1000, usage.ru_maxrss);
}

static void screenshot(NSString *name) {
    NSTask *capture = [NSTask launchedTaskWithLaunchPath:@"/usr/bin/import"
        arguments:[NSArray arrayWithObjects:@"-window", @"root", name, nil]];
    require(LMTaskEnded(capture) && [capture terminationStatus] == 0, "cannot capture Xvfb screenshot");
}

static int compare(const void *left, const void *right) {
    double a = *(const double *)left, b = *(const double *)right;
    return (a > b) - (a < b);
}

static double cpuTime(struct rusage usage) {
    return usage.ru_utime.tv_sec + usage.ru_utime.tv_usec / 1e6
        + usage.ru_stime.tv_sec + usage.ru_stime.tv_usec / 1e6;
}

static void report(const char *label, double *frames, int count, struct rusage before, double start) {
    struct rusage after;
    getrusage(RUSAGE_SELF, &after);
    qsort(frames, count, sizeof(*frames), compare);
    int slow = 0;
    for (int i = 0; i < count; i++) slow += frames[i] > 1000.0 / 60;
    double median = (frames[(count - 1) / 2] + frames[count / 2]) / 2;
    printf("%s n=%d p50=%.2fms p95=%.2fms max=%.2fms over_16.67ms=%d wall=%.2fs app_cpu=%.2fs peak_rss=%ldKiB\n",
        label, count, median, frames[(count * 95 + 99) / 100 - 1], frames[count - 1],
        slow, now() - start, cpuTime(after) - cpuTime(before), after.ru_maxrss);
}

int main(void) {
    setvbuf(stdout, NULL, _IOLBF, 0);
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    [NSApplication sharedApplication];
    NSRect frame = NSMakeRect(130, 90, 700, 580);
    NSWindow *window = [[NSWindow alloc] initWithContentRect:frame styleMask:NSTitledWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    [window setTitle:@"Mail document paint benchmark"];
    frame.origin = NSZeroPoint;
    LMScrollView *scroll = [[[LMScrollView alloc] initWithFrame:frame] autorelease];
    [scroll setBorderType:NSNoBorder];
    [scroll setHasVerticalScroller:YES];
    [[scroll contentView] setCopiesOnScroll:NO];
    [window setContentView:scroll];
    LMDocumentView *view = [[[LMDocumentView alloc] initWithFrame:frame] autorelease];
    [scroll setDocumentView:view];
    [window makeKeyAndOrderFront:nil];

    NSData *pdf = [NSData dataWithContentsOfFile:@"/tmp/letter.pdf"];
    printf("Viewport %.0fx%.0f, backing %.0fx\n",
        [scroll contentSize].width, [scroll contentSize].height, [window backingScaleFactor]);
    require([view loadPDF:pdf], "cannot load newsletter PDF");
    NSData *loaded = [view loadedPDFData];
    settle(window, view, "initial");
    require(NSHeight([view frame]) > 5000, "missing illustrations");
    screenshot(@"/out/newsletter.png");

    struct rusage usage;
    double scrollTimes[ScrollFrames], pinchTimes[PinchFrames];
    getrusage(RUSAGE_SELF, &usage);
    double start = now();
    for (int i = 0; i < ScrollFrames; i++) {
        NSAutoreleasePool *framePool = [[NSAutoreleasePool alloc] init];
        // Traverse most of the page, then revisit the same positions in reverse.
        int step = i < ScrollFrames / 2 ? i + 1 : ScrollFrames - i - 1;
        double frameStart = now();
        moveTo(scroll, NSMakePoint(0, step * 88));
        require(fabs(NSMinY([view visibleRect]) - step * 88) < 1, "scroll missed its target");
        scrollTimes[i] = drawFrame(window, frameStart);
        [framePool drain];
    }
    report("scroll", scrollTimes, ScrollFrames, usage, start);

    // Anchor on the first heading and send the same absolute scale sequence
    // as the native gesture API. Pan cumulatively while the picture grows.
    [view lumenSetZoom:.5 at:NSZeroPoint phase:LMZoomStep];
    moveTo(scroll, NSZeroPoint);
    NSPoint point = NSMakePoint(245, 12);
    settle(window, view, "50%");
    [view lumenSetZoom:.5 at:point phase:LMZoomBegin];
    getrusage(RUSAGE_SELF, &usage);
    start = now();
    for (int i = 0; i < PinchFrames; i++) {
        NSAutoreleasePool *framePool = [[NSAutoreleasePool alloc] init];
        double frameStart = now();
        double progress = (i + 1.0) / PinchFrames;
        [view lumenSetZoom:.5 + 3 * progress at:point phase:LMZoomChange];
        [view lumenPanZoomBy:NSMakePoint(40 * progress, -10 * progress)];
        pinchTimes[i] = drawFrame(window, frameStart);
        [framePool drain];
    }
    report("pinch", pinchTimes, PinchFrames, usage, start);
    screenshot(@"/out/newsletter-moving.png");
    [view lumenSetZoom:3.5 at:point phase:LMZoomEnd];
    require([view lumenZoomScale] == 3.5 && NSMinX([view visibleRect]) > 0 &&
        NSMinY([view visibleRect]) > 70 && [view loadedPDFData] == loaded,
        "pinch did not zoom and pan the same newsletter");
    settle(window, view, "pinch");
    screenshot(@"/out/newsletter-pinched.png");

    getrusage(RUSAGE_SELF, &usage);
    start = now();
    for (int i = 0; i < ScrollFrames; i++) {
        NSAutoreleasePool *framePool = [[NSAutoreleasePool alloc] init];
        double frameStart = now();
        moveTo(scroll, NSMakePoint(630, i * 88));
        require(fabs(NSMinY([view visibleRect]) - i * 88) < 1, "magnified scroll missed its target");
        scrollTimes[i] = drawFrame(window, frameStart);
        [framePool drain];
    }
    report("scroll-350%", scrollTimes, ScrollFrames, usage, start);
    settle(window, view, "scroll-350%");
    screenshot(@"/out/newsletter-scrolled.png");
    [window close];
    [pool drain];
    return EXIT_SUCCESS;
}
