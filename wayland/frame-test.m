// SPDX-License-Identifier: GPL-2.0-or-later
// What a window sends the compositor when it is drawn. Run the backend's
// surface against a stand-in compositor that keeps every commit: the buffer's
// pixels, the damage, the scale, the opaque region and the frame it was asked
// for. Nothing here draws through AppKit: the test paints the window's image
// with Cairo and flushes rectangles as NSWindow does. It also keeps what a
// moving picture under the window is sent, and where it is put.
#import <AppKit/AppKit.h>
#include <wayland-server.h>
#include "viewporter-client.h"
#include "viewporter-server.h"
#import "wayland/WaylandServer.h"
#import "cairo/WaylandCairoShmSurface.h"
#include <assert.h>
#include <objc/runtime.h>
#include <pthread.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <unistd.h>

@interface WaylandServer (FrameTest)
- (void)lumenAskFrame:(NSNumber *)number;
- (void)lumenPresentQueued:(NSNumber *)number;
- (BOOL)lumenRedraw:(NSView *)view atFrameOfWindow:(int)win;
- (BOOL)lumenAwaitsFrameOfWindow:(int)win;
- (void)destroySurfaceRole:(struct window *)window;
- (BOOL)lumenShowPicture:(const void *)pixels size:(NSSize)size bytesPerRow:(int)stride
                  serial:(unsigned long long)serial in:(NSRect)rect clippedTo:(NSRect)clip ofWindow:(int)win;
- (void)lumenHidePictureOfWindow:(int)win;
@end

// Count even a callback that finds the surface gone and returns immediately.
static int frameCalls;
@interface FrameServer : WaylandServer
@end
@implementation FrameServer
- (void)lumenAskFrame:(NSNumber *)number { frameCalls++; [super lumenAskFrame:number]; }
- (void)lumenPresentQueued:(NSNumber *)number { frameCalls++; [super lumenPresentQueued:number]; }
@end

// AppKit's window for a number: one that says whether it is opaque.
@interface Stand : NSObject { @public BOOL opaque; int redraws; }
@end
@implementation Stand
- (BOOL)isOpaque { return opaque; }
- (void)setNeedsDisplay:(BOOL)flag { (void)flag; redraws++; }
@end

static WaylandServer *testServer;
static Stand *appWindow;
GSDisplayServer *GSCurrentServer(void) { return testServer; }
NSWindow *GSWindowWithNumber(NSInteger num) { (void)num; return (NSWindow *)appWindow; }

// --- The compositor, on a thread of its own so that a roundtrip gets its answer ---

struct pool { void *data; size_t size; };
struct buffer { struct pool *pool; struct wl_resource *resource; int offset, width, height, stride; };
struct rect { int x, y, width, height; };
struct commit {
    BOOL attached, framed, opaque, inBufferPixels;
    int width, height, scale, damages, solids;
    struct rect damage[32], solid[8];
    uint32_t *pixels;
};

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static struct wl_display *server;
static BOOL ended, holdBuffers;
static struct commit pending, commits[1024];
static int commitCount;
static struct buffer *attached, *held;
static struct wl_resource *frames[8];
static int frameCount;
static struct rect regionRects[8];
static int regionCount;

// The surface under the window. What it is sent waits, as a synchronized
// subsurface's does, for a commit of the window.
struct picture {
    BOOL mapped, below, noInput;
    int width, height, x, y, toWidth, toHeight;
    double fromX, fromY, fromWidth, fromHeight;
    uint32_t *pixels;
    struct buffer *buffer;
};
static int pictureMark;
static struct picture picPending, picCached, picShown;
static struct buffer *picAttached, *picHeld;
static BOOL picAttach, picWaits, picNew;
static struct rect picDamage; // in its own pixels
static int picSurfaces, picUploads, picApplied;
static struct wl_resource *picFrames[32];
static int picFrameCount;

static void gone(struct wl_client *c, struct wl_resource *r) { (void)c; wl_resource_destroy(r); }

static void bufferGone(struct wl_resource *r) {
    struct buffer *buffer = wl_resource_get_user_data(r);
    if (held == buffer) held = NULL;
    if (attached == buffer) attached = NULL;
    if (picHeld == buffer) picHeld = NULL;
    if (picAttached == buffer) picAttached = NULL;
    if (picCached.buffer == buffer) picCached.buffer = NULL;
    free(buffer);
}
static const struct wl_buffer_interface bufferCalls = { .destroy = gone };
static void makeBuffer(struct wl_client *c, struct wl_resource *r, uint32_t id, int32_t offset,
                       int32_t width, int32_t height, int32_t stride, uint32_t format) {
    assert(format == WL_SHM_FORMAT_ARGB8888 || format == WL_SHM_FORMAT_XRGB8888);
    struct buffer *buffer = calloc(1, sizeof *buffer);
    buffer->pool = wl_resource_get_user_data(r);
    buffer->offset = offset; buffer->width = width; buffer->height = height; buffer->stride = stride;
    buffer->resource = wl_resource_create(c, &wl_buffer_interface, 1, id);
    wl_resource_set_implementation(buffer->resource, &bufferCalls, buffer, bufferGone);
}
// A pool outlives its resource for as long as the test runs: its buffers read from it.
static const struct wl_shm_pool_interface poolCalls = { .create_buffer = makeBuffer, .destroy = gone };
static void makePool(struct wl_client *c, struct wl_resource *r, uint32_t id, int32_t fd, int32_t size) {
    (void)r;
    struct pool *pool = calloc(1, sizeof *pool);
    pool->size = size;
    pool->data = mmap(NULL, size, PROT_READ, MAP_SHARED, fd, 0);
    assert(pool->data != MAP_FAILED);
    close(fd);
    wl_resource_set_implementation(wl_resource_create(c, &wl_shm_pool_interface, 1, id), &poolCalls, pool, NULL);
}
static const struct wl_shm_interface shmCalls = { .create_pool = makePool };

static void regionAdd(struct wl_client *c, struct wl_resource *r, int32_t x, int32_t y, int32_t w, int32_t h) {
    (void)c; (void)r;
    regionRects[regionCount++] = (struct rect){x, y, w, h};
}
static const struct wl_region_interface regionCalls = { .destroy = gone, .add = regionAdd };

static void surfaceAttach(struct wl_client *c, struct wl_resource *r, struct wl_resource *b, int32_t x, int32_t y) {
    (void)c;
    assert(x == 0 && y == 0);
    if (wl_resource_get_user_data(r)) {
        picAttached = b ? wl_resource_get_user_data(b) : NULL;
        picAttach = YES;
        return;
    }
    attached = b ? wl_resource_get_user_data(b) : NULL;
    pending.attached = YES;
}
static void addDamage(int32_t x, int32_t y, int32_t w, int32_t h, BOOL buffer) {
    pending.inBufferPixels = buffer;
    pending.damage[pending.damages++] = (struct rect){x, y, w, h};
}
static void surfaceDamage(struct wl_client *c, struct wl_resource *r, int32_t x, int32_t y, int32_t w, int32_t h) {
    (void)c;
    if (!wl_resource_get_user_data(r)) addDamage(x, y, w, h, NO);
}
static void surfaceDamageBuffer(struct wl_client *c, struct wl_resource *r, int32_t x, int32_t y, int32_t w, int32_t h) {
    (void)c;
    if (wl_resource_get_user_data(r)) picDamage = (struct rect){x, y, w, h};
    else addDamage(x, y, w, h, YES);
}
static void surfaceFrame(struct wl_client *c, struct wl_resource *r, uint32_t id) {
    struct wl_resource *frame = wl_resource_create(c, &wl_callback_interface, 1, id);
    if (wl_resource_get_user_data(r)) {
        picFrames[picFrameCount++] = frame;
        return;
    }
    frames[frameCount++] = frame;
    pending.framed = YES;
}
static void surfaceInput(struct wl_client *c, struct wl_resource *r, struct wl_resource *region) {
    (void)c;
    if (wl_resource_get_user_data(r)) picPending.noInput = region && !regionCount;
}
static void surfaceOpaque(struct wl_client *c, struct wl_resource *r, struct wl_resource *region) {
    (void)c;
    assert(!wl_resource_get_user_data(r));
    pending.opaque = region != NULL;
    pending.solids = region ? regionCount : 0;
    memcpy(pending.solid, regionRects, sizeof pending.solid);
    regionCount = 0;
}
static void surfaceScale(struct wl_client *c, struct wl_resource *r, int32_t scale) { (void)c; (void)r; pending.scale = scale; }
// The picture's own commit: kept until the window's.
static void pictureCommit(void) {
    picCached.noInput = picPending.noInput;
    picCached.fromX = picPending.fromX; picCached.fromY = picPending.fromY;
    picCached.fromWidth = picPending.fromWidth; picCached.fromHeight = picPending.fromHeight;
    picCached.toWidth = picPending.toWidth; picCached.toHeight = picPending.toHeight;
    if (picAttach) {
        picAttach = NO;
        picNew = YES;
        picCached.mapped = picAttached != NULL;
        picCached.buffer = picAttached;
        picCached.pixels = NULL;
        if (picAttached) {
            // A compositor may renew only these pixels of its copy, and one that holds a commit back
            // for the window's cannot be relied on to work them out from units of the surface.
            assert(picDamage.x == 0 && picDamage.y == 0 && picDamage.width >= picAttached->width &&
                   picDamage.height >= picAttached->height);
            picDamage = (struct rect){0, 0, 0, 0};
            picCached.width = picAttached->width;
            picCached.height = picAttached->height;
            picCached.pixels = malloc((size_t)picAttached->width * picAttached->height * 4);
            for (int row = 0; row < picAttached->height; row++)
                memcpy(picCached.pixels + (size_t)row * picAttached->width,
                       (char *)picAttached->pool->data + picAttached->offset + (size_t)row * picAttached->stride,
                       (size_t)picAttached->width * 4);
        }
    }
    picWaits = YES;
}
static void surfaceCommit(struct wl_client *c, struct wl_resource *r) {
    (void)c;
    if (wl_resource_get_user_data(r)) { pictureCommit(); return; }
    if (picWaits) {
        picWaits = NO;
        picShown = picCached;
        picApplied++;
        if (picNew) {
            // A buffer is read until the next one replaces it.
            picNew = NO;
            if (picHeld && picHeld != picCached.buffer) wl_buffer_send_release(picHeld->resource);
            picHeld = picCached.buffer;
            if (picCached.mapped) picUploads++;
        }
    }
    struct commit *made = &commits[commitCount++];
    *made = pending;
    if (pending.attached && attached) {
        made->width = attached->width;
        made->height = attached->height;
        made->pixels = malloc((size_t)attached->width * attached->height * 4);
        for (int row = 0; row < attached->height; row++)
            memcpy(made->pixels + (size_t)row * attached->width,
                   (char *)attached->pool->data + attached->offset + (size_t)row * attached->stride,
                   (size_t)attached->width * 4);
        // One that draws with the GPU gives a buffer back once it has copied
        // it. One that draws from the buffer keeps it until the next arrives.
        if (!holdBuffers) wl_buffer_send_release(attached->resource);
        else {
            if (held && held != attached) wl_buffer_send_release(held->resource);
            held = attached;
        }
    }
    // The opaque region and the scale stay until they are set again.
    BOOL opaque = pending.opaque;
    int scale = pending.scale, solids = pending.solids;
    struct rect solid[8];
    memcpy(solid, pending.solid, sizeof solid);
    memset(&pending, 0, sizeof pending);
    pending.opaque = opaque; pending.scale = scale; pending.solids = solids;
    memcpy(pending.solid, solid, sizeof solid);
}
static const struct wl_surface_interface surfaceCalls = {
    .destroy = gone, .attach = surfaceAttach, .damage = surfaceDamage, .frame = surfaceFrame,
    .set_opaque_region = surfaceOpaque, .commit = surfaceCommit, .set_buffer_scale = surfaceScale,
    .damage_buffer = surfaceDamageBuffer, .set_input_region = surfaceInput,
};
static void pictureGone(struct wl_resource *r) {
    (void)r;
    picSurfaces--;
    picAttach = picWaits = picNew = NO;
    picAttached = picHeld = NULL;
    memset(&picPending, 0, sizeof picPending);
    memset(&picCached, 0, sizeof picCached);
    memset(&picShown, 0, sizeof picShown);
}
// The first surface is the window's. Any other is a picture's.
static void makeSurface(struct wl_client *c, struct wl_resource *r, uint32_t id) {
    static BOOL haveWindow;
    struct wl_resource *made = wl_resource_create(c, &wl_surface_interface, wl_resource_get_version(r), id);
    if (!haveWindow) {
        haveWindow = YES;
        wl_resource_set_implementation(made, &surfaceCalls, NULL, NULL);
        return;
    }
    picSurfaces++;
    wl_resource_set_implementation(made, &surfaceCalls, &pictureMark, pictureGone);
}
static void subPosition(struct wl_client *c, struct wl_resource *r, int32_t x, int32_t y) {
    (void)c; (void)r; picCached.x = x; picCached.y = y; picWaits = YES;
}
static void subAbove(struct wl_client *c, struct wl_resource *r, struct wl_resource *sibling) {
    (void)c; (void)r; (void)sibling; picCached.below = NO;
}
static void subBelow(struct wl_client *c, struct wl_resource *r, struct wl_resource *sibling) {
    (void)c; (void)r;
    assert(!wl_resource_get_user_data(sibling));
    picCached.below = YES;
}
static void subSync(struct wl_client *c, struct wl_resource *r) { (void)c; (void)r; }
// The hole and the picture must move together, so it never leaves the window's commits.
static void subDesync(struct wl_client *c, struct wl_resource *r) { (void)c; (void)r; assert(!"desynchronized"); }
static const struct wl_subsurface_interface subCalls = {
    .destroy = gone, .set_position = subPosition, .place_above = subAbove, .place_below = subBelow,
    .set_sync = subSync, .set_desync = subDesync,
};
static void makeSub(struct wl_client *c, struct wl_resource *r, uint32_t id, struct wl_resource *surface,
                    struct wl_resource *parent) {
    (void)r;
    assert(wl_resource_get_user_data(surface) && !wl_resource_get_user_data(parent));
    wl_resource_set_implementation(wl_resource_create(c, &wl_subsurface_interface, 1, id), &subCalls, NULL, NULL);
}
static const struct wl_subcompositor_interface subcompositorCalls = { .destroy = gone, .get_subsurface = makeSub };
static void viewFrom(struct wl_client *c, struct wl_resource *r, wl_fixed_t x, wl_fixed_t y, wl_fixed_t w, wl_fixed_t h) {
    (void)c; (void)r;
    picPending.fromX = wl_fixed_to_double(x); picPending.fromY = wl_fixed_to_double(y);
    picPending.fromWidth = wl_fixed_to_double(w); picPending.fromHeight = wl_fixed_to_double(h);
}
static void viewTo(struct wl_client *c, struct wl_resource *r, int32_t w, int32_t h) {
    (void)c; (void)r; picPending.toWidth = w; picPending.toHeight = h;
}
static const struct wp_viewport_interface viewCalls = { .destroy = gone, .set_source = viewFrom, .set_destination = viewTo };
static void makeView(struct wl_client *c, struct wl_resource *r, uint32_t id, struct wl_resource *surface) {
    (void)r;
    assert(wl_resource_get_user_data(surface));
    wl_resource_set_implementation(wl_resource_create(c, &wp_viewport_interface, 1, id), &viewCalls, NULL, NULL);
}
static const struct wp_viewporter_interface viewporterCalls = { .destroy = gone, .get_viewport = makeView };
static void bindSubcompositor(struct wl_client *c, void *d, uint32_t v, uint32_t id) {
    (void)d;
    wl_resource_set_implementation(wl_resource_create(c, &wl_subcompositor_interface, v, id), &subcompositorCalls, NULL, NULL);
}
static void bindViewporter(struct wl_client *c, void *d, uint32_t v, uint32_t id) {
    (void)d;
    wl_resource_set_implementation(wl_resource_create(c, &wp_viewporter_interface, v, id), &viewporterCalls, NULL, NULL);
}
static void makeRegion(struct wl_client *c, struct wl_resource *r, uint32_t id) {
    (void)r;
    wl_resource_set_implementation(wl_resource_create(c, &wl_region_interface, 1, id), &regionCalls, NULL, NULL);
}
static const struct wl_compositor_interface compositorCalls = { .create_surface = makeSurface, .create_region = makeRegion };
static void bindCompositor(struct wl_client *c, void *d, uint32_t v, uint32_t id) {
    (void)d;
    wl_resource_set_implementation(wl_resource_create(c, &wl_compositor_interface, v, id), &compositorCalls, NULL, NULL);
}
static void bindShm(struct wl_client *c, void *d, uint32_t v, uint32_t id) {
    (void)d;
    wl_resource_set_implementation(wl_resource_create(c, &wl_shm_interface, v, id), &shmCalls, NULL, NULL);
}
static void *compose(void *unused) {
    (void)unused;
    while (!ended) {
        pthread_mutex_lock(&lock);
        wl_event_loop_dispatch(wl_display_get_event_loop(server), 0);
        wl_display_flush_clients(server);
        pthread_mutex_unlock(&lock);
        usleep(200);
    }
    return NULL;
}

// --- The window ---

static WaylandConfig config;
static struct window window;
static WaylandCairoShmSurface *image;

static void known(void *data, struct wl_registry *reg, uint32_t id, const char *name, uint32_t version) {
    (void)data; (void)version;
    if (!strcmp(name, "wl_compositor")) config.compositor = wl_registry_bind(reg, id, &wl_compositor_interface, 4);
    if (!strcmp(name, "wl_shm")) config.shm = wl_registry_bind(reg, id, &wl_shm_interface, 1);
    if (!strcmp(name, "wl_subcompositor")) config.subcompositor = wl_registry_bind(reg, id, &wl_subcompositor_interface, 1);
    if (!strcmp(name, "wp_viewporter")) config.viewporter = wl_registry_bind(reg, id, &wp_viewporter_interface, 1);
}
static void lost(void *data, struct wl_registry *reg, uint32_t id) { (void)data; (void)reg; (void)id; }
static const struct wl_registry_listener registry = { known, lost };

// Let the compositor read what was sent, and the window what was answered.
static void settle(void) {
    assert(wl_display_roundtrip(config.display) >= 0);
    assert(wl_display_roundtrip(config.display) >= 0);
}
static struct commit *last(void) { return &commits[commitCount - 1]; }

// The compositor has shown the frame.
static void show(void) {
    pthread_mutex_lock(&lock);
    for (int i = 0; i < frameCount; i++) {
        wl_callback_send_done(frames[i], 0);
        wl_resource_destroy(frames[i]);
    }
    frameCount = 0;
    pthread_mutex_unlock(&lock);
    settle();
}
// The compositor has shown the picture under the window.
static void showPicture(void) {
    pthread_mutex_lock(&lock);
    for (int i = 0; i < picFrameCount; i++) {
        wl_callback_send_done(picFrames[i], 0);
        wl_resource_destroy(picFrames[i]);
    }
    picFrameCount = 0;
    pthread_mutex_unlock(&lock);
    settle();
}
// Turn the run loop, where the backend keeps its timers.
static void wait(double seconds) {
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while ([until timeIntervalSinceNow] > 0)
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:until];
    settle();
}

// Paint a rectangle given as AppKit gives it, from the bottom left, and flush it.
static void paint(NSRect rect, double red, double alpha) {
    cairo_t *cr = cairo_create([image surface]);
    cairo_set_operator(cr, CAIRO_OPERATOR_SOURCE);
    cairo_set_source_rgba(cr, red * alpha, 0, 0, alpha);
    cairo_rectangle(cr, NSMinX(rect), window.height - NSMaxY(rect), NSWidth(rect), NSHeight(rect));
    cairo_fill(cr);
    cairo_destroy(cr);
    [image handleExposeRect:rect];
}
// Paint without saying so, as a view does that is drawn among others.
static void paintQuietly(NSRect rect, double red) {
    cairo_t *cr = cairo_create([image surface]);
    cairo_set_operator(cr, CAIRO_OPERATOR_SOURCE);
    cairo_set_source_rgba(cr, red, 0, 0, 1);
    cairo_rectangle(cr, NSMinX(rect), window.height - NSMaxY(rect), NSWidth(rect), NSHeight(rect));
    cairo_fill(cr);
    cairo_destroy(cr);
}
// The commit holds exactly what the window's image does.
static BOOL matches(struct commit *made) {
    cairo_surface_t *surface = [image surface];
    cairo_surface_flush(surface);
    int width = cairo_image_surface_get_width(surface), height = cairo_image_surface_get_height(surface);
    if (!made->pixels || made->width != width || made->height != height) return NO;
    for (int row = 0; row < height; row++)
        if (memcmp(made->pixels + (size_t)row * width,
                   cairo_image_surface_get_data(surface) + (size_t)row * cairo_image_surface_get_stride(surface),
                   (size_t)width * 4)) return NO;
    return YES;
}
static BOOL damaged(struct commit *made, int index, int x, int y, int width, int height) {
    struct rect *r = &made->damage[index];
    return made->inBufferPixels && r->x == x && r->y == y && r->width == width && r->height == height;
}
// Every pixel that differs between two pictures of the window is in the damage.
static BOOL covers(struct commit *made, const uint32_t *before) {
    for (int i = 0; i < made->width * made->height; i++) {
        if (made->pixels[i] == before[i]) continue;
        int x = i % made->width, y = i / made->width, k = 0;
        while (k < made->damages && !(x >= made->damage[k].x && x < made->damage[k].x + made->damage[k].width &&
            y >= made->damage[k].y && y < made->damage[k].y + made->damage[k].height)) k++;
        if (k == made->damages) return NO;
    }
    return YES;
}
static int area(struct commit *made) {
    int sum = 0;
    for (int i = 0; i < made->damages; i++) sum += made->damage[i].width * made->damage[i].height;
    return sum;
}
// Whether the window said that a point of it hides what is behind.
static BOOL hides(struct commit *made, int x, int y) {
    for (int i = 0; made->opaque && i < made->solids; i++) {
        struct rect *r = &made->solid[i];
        if (x >= r->x && x < r->x + r->width && y >= r->y && y < r->y + r->height) return YES;
    }
    return NO;
}

// A frame of a film, 64 by 36, that can be told from any other.
static uint32_t film[36][64];
static BOOL play(uint32_t tone, unsigned long long serial, NSRect rect, NSRect clip) {
    for (int y = 0; y < 36; y++) for (int x = 0; x < 64; x++) film[y][x] = tone + x + (y << 8);
    return [testServer lumenShowPicture:film size:NSMakeSize(64, 36) bytesPerRow:sizeof film[0] serial:serial
                                     in:rect clippedTo:clip ofWindow:1];
}
static BOOL shows(uint32_t tone) {
    return picShown.mapped && picShown.width == 64 && picShown.height == 36 && picShown.below && picShown.noInput
        && picShown.pixels[0] == tone && picShown.pixels[35 * 64 + 63] == tone + 63 + (35 << 8);
}
static BOOL placed(int x, int y, int width, int height, double fromX, double fromWidth) {
    return picShown.x == x && picShown.y == y && picShown.toWidth == width && picShown.toHeight == height
        && picShown.fromX == fromX && picShown.fromWidth == fromWidth && picShown.fromY == 0 && picShown.fromHeight == 36;
}

// Timers put in the mode of an open panel. One that fires in another mode
// stays there until a panel runs, so none may be made for each picture.
static IMP addTimer;
static int panelTimers;
static void countTimer(id loop, SEL call, NSTimer *timer, NSString *mode) {
    if ([mode isEqual:NSModalPanelRunLoopMode]) panelTimers++;
    ((void (*)(id, SEL, NSTimer *, NSString *))addTimer)(loop, call, timer, mode);
}

static void newImage(int scale) {
    [image release];
    window.scale = scale;
    image = [[WaylandCairoShmSurface alloc] initWithDevice:&window];
    assert(image);
}

static void partsAndFrames(BOOL hold) {
    holdBuffers = hold;
    newImage(1);
    NSRect all = NSMakeRect(0, 0, window.width, window.height);

    // The first picture is whole and is not held back.
    int before = commitCount;
    paint(all, 0.2, 1);
    settle();
    assert(commitCount == before + 1 && last()->framed && last()->damages == 1);
    assert(damaged(last(), 0, 0, 0, 200, 100) && matches(last()));

    // Until the compositor has shown it, what is drawn waits.
    paint(NSMakeRect(10, 20, 30, 10), 0.9, 1);
    paint(NSMakeRect(150, 80, 20, 15), 0.6, 1);
    settle();
    assert(commitCount == before + 1);

    // Then it goes out as one commit that names the two parts and no more.
    show();
    assert(commitCount == before + 2 && last()->framed && last()->damages == 2);
    assert(damaged(last(), 0, 150, 5, 20, 15) && damaged(last(), 1, 10, 70, 30, 10));
    assert(matches(last()));

    // A view that draws what was already there sends nothing.
    show();
    paint(NSMakeRect(10, 20, 30, 10), 0.9, 1);
    settle();
    assert(commitCount == before + 2);

    // A buffer that sat out a commit is brought up to date before it is sent.
    for (int i = 0; i < 5; i++) {
        show();
        paint(NSMakeRect(20 * i, 10 * i, 25, 12), 0.1 * i, 1);
        settle();
        assert(commitCount == before + 3 + i && last()->damages == 1 && matches(last()));
    }

    // AppKit flushes one rectangle around everything it drew. Only what
    // changed inside it is sent: here a mark near the top and one near the
    // bottom, in a flush of the whole window.
    show();
    paintQuietly(NSMakeRect(40, 90, 6, 4), 0.95);
    paintQuietly(NSMakeRect(120, 3, 8, 5), 0.95);
    [image handleExposeRect:all];
    settle();
    assert(last()->damages == 2 && damaged(last(), 0, 40, 6, 6, 4) && damaged(last(), 1, 120, 92, 8, 5));
    assert(matches(last()));

    // A rectangle that reaches past the window is cut to it.
    show();
    paint(NSMakeRect(-20, -20, 40, 40), 0.5, 1);
    settle();
    assert(damaged(last(), 0, 0, 80, 20, 20) && matches(last()));
    show();

    // Two marks in the same rows, far apart, are two rectangles.
    paint(all, 0.2, 1);
    show(); show();
    paintQuietly(NSMakeRect(10, 50, 6, 4), 0.95);
    paintQuietly(NSMakeRect(150, 50, 8, 4), 0.95);
    [image handleExposeRect:all];
    settle();
    assert(last()->damages == 2 && damaged(last(), 0, 10, 46, 6, 4) && damaged(last(), 1, 150, 46, 8, 4));
    assert(matches(last()));

    // Many marks are a few rectangles that hold them all and leave out most of
    // what is between: the two columns here, and not the window.
    show();
    uint32_t *was = malloc(window.width * window.height * 4);
    memcpy(was, last()->pixels, window.width * window.height * 4);
    for (int i = 0; i < 9; i++) {
        paintQuietly(NSMakeRect(3, 1 + 11 * i, 9, 2), 0.7);
        paintQuietly(NSMakeRect(180, 1 + 11 * i, 9, 2), 0.7);
    }
    [image handleExposeRect:all];
    settle();
    assert(last()->damages <= 16 && covers(last(), was) && matches(last()) && area(last()) < 2500);

    // Marks anywhere.
    srand(7);
    for (int round = 0; round < 200; round++) {
        show();
        memcpy(was, last()->pixels, window.width * window.height * 4);
        int before = commitCount;
        for (int i = rand() % 40; i >= 0; i--)
            paintQuietly(NSMakeRect(rand() % 200, rand() % 100, 1 + rand() % 12, 1 + rand() % 6), (rand() % 100) / 100.0);
        [image handleExposeRect:all];
        settle();
        if (commitCount == before) continue;
        assert(last()->damages <= 16 && covers(last(), was) && matches(last()));
    }
    free(was);
    show();
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    int ends[2];
    assert(!socketpair(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0, ends));
    server = wl_display_create();
    assert(wl_global_create(server, &wl_compositor_interface, 4, NULL, bindCompositor));
    assert(wl_global_create(server, &wl_shm_interface, 1, NULL, bindShm));
    assert(wl_global_create(server, &wl_subcompositor_interface, 1, NULL, bindSubcompositor));
    assert(wl_global_create(server, &wp_viewporter_interface, 1, NULL, bindViewporter));
    assert(wl_client_create(server, ends[0]));
    pthread_t thread;
    assert(!pthread_create(&thread, NULL, compose, NULL));

    config.display = wl_display_connect_to_fd(ends[1]);
    wl_list_init(&config.output_list);
    wl_list_init(&config.window_list);
    testServer = [FrameServer alloc];
    Ivar iv = class_getInstanceVariable([WaylandServer class], "wlconfig");
    *(WaylandConfig **)((char *)testServer + ivar_getOffset(iv)) = &config;
    appWindow = [Stand new];
    wl_registry_add_listener(wl_display_get_registry(config.display), &registry, &config);
    wl_display_roundtrip(config.display);
    assert(config.compositor && config.shm && config.subcompositor && config.viewporter);

    window = (struct window){ .wlconfig = &config, .instance = testServer, .window_id = 1,
                              .width = 200, .height = 100, .scale = 1, .configured = YES };
    window.surface = wl_compositor_create_surface(config.compositor);
    wl_list_insert(&config.window_list, &window.link);

    partsAndFrames(NO);
    partsAndFrames(YES);
    puts("A window sends the part that was drawn, once for each frame shown");

    // A window nobody can see gets no answer. It is sent a picture anyway, a
    // few times a second, and no more often than that.
    holdBuffers = NO;
    int before = commitCount;
    paint(NSMakeRect(0, 0, 50, 50), 0.3, 1);
    settle();
    assert(commitCount == before + 1);
    for (int i = 0; i < 6; i++) {
        paint(NSMakeRect(i, i, 20, 20), 0.7, 1);
        wait(0.02);
    }
    assert(commitCount == before + 1);
    wait(0.7);
    assert(commitCount == before + 2 && matches(last()));
    wait(0.7);
    assert(commitCount == before + 2);
    show();
    puts("A window out of sight is sent a picture a few times a second");

    // A view that moves is redrawn when the frame has been shown. Nothing was
    // drawn in between, so the backend asks for the frame by itself.
    Stand *view = [Stand new];
    before = commitCount;
    assert([testServer lumenRedraw:(NSView *)view atFrameOfWindow:1]);
    assert([testServer lumenRedraw:(NSView *)view atFrameOfWindow:1]);
    wait(0.02);
    assert(commitCount == before + 1 && last()->framed && !last()->attached && view->redraws == 0);
    show();
    assert(view->redraws == 1);
    // One that asks while it draws rides on the commit of what it drew.
    before = commitCount;
    assert([testServer lumenRedraw:(NSView *)view atFrameOfWindow:1]);
    paint(NSMakeRect(5, 5, 10, 10), 0.4, 1);
    wait(0.02);
    assert(commitCount == before + 1 && last()->attached && last()->framed && view->redraws == 1);
    show();
    assert(view->redraws == 2);
    // A view with something new to show is told whether the last frame is still to be shown.
    assert(![testServer lumenAwaitsFrameOfWindow:1]);
    paint(NSMakeRect(5, 5, 10, 10), 0.6, 1);
    settle();
    assert([testServer lumenAwaitsFrameOfWindow:1] && ![testServer lumenAwaitsFrameOfWindow:2]);
    show();
    assert(![testServer lumenAwaitsFrameOfWindow:1]);
    // Out of sight it still steps, slowly.
    assert([testServer lumenRedraw:(NSView *)view atFrameOfWindow:1]);
    wait(0.7);
    assert(view->redraws == 3);
    show();
    // A window that has shown nothing keeps its own time.
    window.presented = NO;
    assert(![testServer lumenRedraw:(NSView *)view atFrameOfWindow:1]);
    window.presented = YES;
    puts("A moving view is redrawn at each frame, and slowly out of sight");

    // Ask while tracking, then let a modal loop send the drawing that waited
    // for that frame. Each callback runs only once across all three modes.
    NSRunLoop *loop = [NSRunLoop currentRunLoop];
    int calls = frameCalls;
    assert([testServer lumenRedraw:(NSView *)view atFrameOfWindow:1]);
    [loop runMode:NSEventTrackingRunLoopMode beforeDate:[NSDate date]];
    settle();
    assert(frameCalls == calls + 1 && window.frame && !last()->attached);
    paint(NSMakeRect(5, 5, 10, 10), 0.2, 1);
    show();
    assert(window.frame_queued && !window.frame);
    [loop runMode:NSModalPanelRunLoopMode beforeDate:[NSDate date]];
    settle();
    assert(frameCalls == calls + 2 && window.frame && last()->attached && matches(last()));
    show();

    // Both callbacks are pending if the compositor answers before the next
    // turn. Losing this role must cancel both, even if the window lives on.
    assert([testServer lumenRedraw:(NSView *)view atFrameOfWindow:1]);
    paint(NSMakeRect(5, 5, 10, 10), 0.4, 1);
    paint(NSMakeRect(5, 5, 10, 10), 0.6, 1);
    settle();
    show();
    assert(window.frame_asked && window.frame_queued && !window.frame);
    [testServer destroySurfaceRole:&window];
    wait(0.02);
    assert(frameCalls == calls + 2);
    window.configured = YES;
    puts("Frame requests and queued drawing follow run loop modes and end with the surface role");

    // Two pixels to a unit: the buffer is twice the size and says so, and
    // damage is counted in its pixels.
    newImage(2);
    before = commitCount;
    paint(NSMakeRect(0, 0, 200, 100), 0.2, 1);
    settle();
    assert(commitCount == before + 1 && last()->scale == 2 && last()->width == 400 && last()->height == 200);
    assert(damaged(last(), 0, 0, 0, 400, 200) && matches(last()));
    show();
    paint(NSMakeRect(10.5, 20, 30, 10), 0.9, 1);
    settle();
    assert(damaged(last(), 0, 21, 140, 60, 20) && matches(last()));
    show();
    puts("A window at twice the scale sends twice the pixels");

    // An opaque toplevel says what it hides: all but its rounded corners.
    appWindow->opaque = YES;
    window.toplevel = (struct xdg_toplevel *)&window;
    newImage(1);
    paint(NSMakeRect(0, 0, 200, 100), 0.2, 1);
    settle();
    assert(last()->opaque && last()->solids == 3);
    assert(last()->solid[0].x == 12 && last()->solid[0].y == 0 && last()->solid[0].width == 176 && last()->solid[0].height == 12);
    assert(last()->solid[1].x == 0 && last()->solid[1].y == 12 && last()->solid[1].width == 200 && last()->solid[1].height == 76);
    show();
    // See-through corners are the compositor's to round off.
    paint(NSMakeRect(0, 0, 12, 12), 0, 0);
    settle();
    assert(last()->opaque);
    show();
    // One pixel that lets the desktop through, and the window hides nothing.
    paint(NSMakeRect(100, 50, 1, 1), 0.5, 0.5);
    settle();
    assert(!last()->opaque);
    show();
    // Painting over it is not enough to know. Drawing all of it is.
    paint(NSMakeRect(100, 50, 1, 1), 0.5, 1);
    settle();
    assert(!last()->opaque);
    show();
    paint(NSMakeRect(0, 0, 200, 100), 0.3, 1);
    settle();
    assert(last()->opaque && last()->solids == 3);
    show();
    // Maximized, the corners are square and hide what is behind them too.
    window.maximized = YES;
    paint(NSMakeRect(0, 0, 10, 10), 0.4, 1);
    settle();
    assert(last()->opaque && last()->solids == 1 && last()->solid[0].width == 200 && last()->solid[0].height == 100);
    show();
    window.maximized = NO;
    // A window AppKit calls see-through says nothing.
    appWindow->opaque = NO;
    paint(NSMakeRect(0, 0, 10, 10), 0.5, 1);
    settle();
    assert(!last()->opaque);
    show();
    // A new role starts with nothing: the whole picture and no frame owed.
    appWindow->opaque = YES;
    paint(NSMakeRect(0, 0, 200, 100), 0.3, 1);
    settle();
    assert(last()->opaque && window.frame);
    [testServer destroySurfaceRole:&window];
    assert(!window.frame && !window.presented && !window.opaque_told);
    window.configured = YES;
    before = commitCount;
    paint(NSMakeRect(1, 1, 2, 2), 0.8, 1);
    settle();
    assert(commitCount == before + 1 && damaged(last(), 0, 0, 0, 200, 100) && last()->opaque && matches(last()));
    puts("An opaque window says what it hides, and only while every pixel is solid");

    // A moving picture goes to a surface under the window, as it came: the
    // compositor scales it to its place, measured from the window's top.
    NSRect all = NSMakeRect(0, 0, 200, 100), place = NSMakeRect(20, 10, 160, 60);
    show();
    assert(play(0x100000, 1, place, all));
    wait(0.02);
    assert(shows(0x100000) && placed(20, 30, 160, 60, 0, 64));
    // The window leaves that part of itself clear, and no longer says it hides what is behind it.
    paint(place, 0, 0);
    settle();
    assert(last()->opaque && !hides(last(), 100, 60) && hides(last(), 10, 60) && hides(last(), 100, 20));
    show();

    // The next picture waits for the one before to be shown, and only the newest is sent.
    int sent = picUploads;
    assert(play(0x200000, 2, place, all) && play(0x300000, 3, place, all));
    wait(0.02);
    assert(picUploads == sent && shows(0x100000));
    showPicture();
    wait(0.02);
    assert(picUploads == sent + 1 && shows(0x300000));
    // The same picture in the same place sends nothing.
    showPicture();
    int applied = picApplied;
    before = commitCount;
    assert(play(0x300000, 3, place, all));
    wait(0.02);
    assert(picApplied == applied && commitCount == before);

    // Only what is inside the view shows, and the same part of the picture. It is not sent again.
    sent = picUploads;
    assert(play(0x300000, 3, place, NSMakeRect(60, 0, 80, 100)));
    wait(0.02);
    assert(shows(0x300000) && placed(60, 30, 80, 60, 16, 32) && picUploads == sent);

    // A hole drawn in the same turn as a picture's new place goes out with it, in one commit.
    showPicture();
    before = commitCount;
    assert(play(0x400000, 4, NSMakeRect(40, 20, 120, 60), all));
    paint(NSMakeRect(40, 20, 120, 60), 0, 0);
    wait(0.02);
    assert(commitCount == before + 1 && last()->attached && shows(0x400000) && placed(40, 20, 120, 60, 0, 64));
    show();

    // The compositor rounds the window's corners and not what is under them: a
    // picture that would reach one is the window's to draw. A maximized window has none.
    assert(!play(0x500000, 5, all, all));
    wait(0.02);
    assert(!picShown.mapped);
    window.maximized = YES;
    assert(play(0x500000, 5, all, all));
    wait(0.02);
    assert(shows(0x500000) && placed(0, 0, 200, 100, 0, 64));
    window.maximized = NO;

    // Out of sight no frame is shown. A picture still arrives a few times a second, and the newest.
    showPicture();
    assert(play(0x600000, 6, place, all));
    wait(0.02);
    sent = picUploads;
    for (int i = 0; i < 6; i++) {
        assert(play(0x700000 + (i << 16), 7 + i, place, all));
        wait(0.02);
    }
    assert(picUploads == sent && shows(0x600000));
    wait(0.7);
    assert(picUploads == sent + 1 && shows(0x750000));

    // A film leaves nothing behind in the run loop, however long it plays.
    Method add = class_getInstanceMethod([NSRunLoop class], @selector(addTimer:forMode:));
    addTimer = method_setImplementation(add, (IMP)countTimer);
    sent = picUploads;
    for (int i = 0; i < 20; i++) {
        showPicture();
        assert(play(0x900000 + (i << 16), 30 + i, place, all));
        wait(0.02);
    }
    method_setImplementation(add, addTimer);
    assert(picUploads >= sent + 20 && shows(0x900000 + (19 << 16)) && panelTimers <= 1);

    // With the picture gone the window draws there again and says so.
    [testServer lumenHidePictureOfWindow:1];
    wait(0.02);
    assert(!picShown.mapped);
    show();
    paint(all, 0.6, 1);
    settle();
    assert(hides(last(), 100, 60));
    // A window that loses its surface takes the picture's with it.
    assert(play(0x800000, 20, place, all));
    wait(0.02);
    assert(picSurfaces == 1 && window.picture);
    [testServer destroySurfaceRole:&window];
    settle();
    assert(!window.picture && picSurfaces == 0);
    puts("A moving picture is shown under the window, in its place and at the display's pace");

    assert(!wl_display_get_error(config.display));
    ended = YES;
    pthread_join(thread, NULL);
    [pool drain];
    return 0;
}
