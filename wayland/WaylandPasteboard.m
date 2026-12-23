// SPDX-License-Identifier: GPL-3.0-or-later
// GNUstep gpbs owner for the session's selected Wayland seat.
// Import text, images and local file lists on the general pasteboard. Request payloads lazily.
#import <Foundation/Foundation.h>
#import <AppKit/NSPasteboard.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <unistd.h>
#include "control-client.h"
#include "WaylandRead.h"
#include "WaylandSeat.h"
#include "WaylandFileList.h"
#include "control-code.c"

#define UTF8 "text/plain;charset=utf-8"
#define UTF8_X11 "UTF8_STRING"
#define PLAIN "text/plain"
#define TEXT_X11 "TEXT"
#define STRING_X11 "STRING"
#define FILES "text/uri-list"
#define PNG "image/png"
#define SENSITIVE "application/x-lumen-sensitive"
#define LOCAL "application/x-lumen-gnustep-owner"

@interface WaylandPbOwner : NSObject
@end

static WaylandPbOwner *owner;
static NSPasteboard *board;
static struct wl_display *display;
static struct wl_seat *seat;
static struct zwlr_data_control_manager_v1 *manager;
static struct zwlr_data_control_device_v1 *device;
static struct zwlr_data_control_offer_v1 *selection;
static struct zwlr_data_control_source_v1 *current;
static char *incoming, *mime, *incomingImage, *imageMime;
static int incomingRank;
static BOOL importing, incomingFiles, hasFiles;

static BOOL sensitiveTypes(NSArray *types)
{
    // Files and images can also advertise fallback text. That fallback
    // must never turn a non-text copy into a clipboard-history entry.
    if ([types containsObject:NSFilenamesPboardType] || [types containsObject:NSTIFFPboardType]) return YES;
    for (NSString *type in types) {
        NSString *lower = [type lowercaseString];
        for (NSString *marker in [NSArray arrayWithObjects:@"sensitive", @"concealed", @"password", @"private",
                                  @"transient", @"exclude", @"secret", @"no-history", @"nohistory", @"no-store",
                                  @"ignore", @"file-list", @"copied-files", @"text/uri-list", nil])
            if ([lower rangeOfString:marker].location != NSNotFound) return YES;
    }
    return NO;
}

static int rankMime(const char *type)
{
    if (!type) return 0;
    if (!strcmp(type, LOCAL)) return 100;
    if (!strcmp(type, UTF8)) return 50;
    if (!strcasecmp(type, UTF8)) return 40;
    if (!strcmp(type, UTF8_X11)) return 30;
    if (!strcmp(type, PLAIN)) return 20;
    if (!strcmp(type, TEXT_X11) || !strcmp(type, STRING_X11)) return 10;
    return 0;
}

static void global(void *ctx, struct wl_registry *registry, uint32_t name,
                   const char *interface, uint32_t version)
{
    uint32_t wanted = *(uint32_t *)ctx;
    if (!seat && (!wanted || wanted == name) && !strcmp(interface, "wl_seat"))
        seat = wl_registry_bind(registry, name, &wl_seat_interface, 1);
    if (!manager && !strcmp(interface, zwlr_data_control_manager_v1_interface.name))
        manager = wl_registry_bind(registry, name, &zwlr_data_control_manager_v1_interface, 1);
}

static void removed(void *ctx, struct wl_registry *registry, uint32_t name) {}
static const struct wl_registry_listener registryEvents = {global, removed};

static void offered(void *ctx, struct zwlr_data_control_offer_v1 *offer, const char *type)
{
    if (type && !strcmp(type, FILES)) incomingFiles = YES;
    // Prefer PNG, otherwise keep the source's first image format.
    if (type && !strncmp(type, "image/", 6) && (!incomingImage || !strcmp(type, PNG))) {
        free(incomingImage);
        incomingImage = strdup(type);
    }
    int rank = rankMime(type);
    if (rank > incomingRank) {
        free(incoming);
        incoming = strdup(type);
        if (incoming) incomingRank = rank;
    }
}

static const struct zwlr_data_control_offer_v1_listener offerEvents = {offered};

static void offerCreated(void *ctx, struct zwlr_data_control_device_v1 *dev,
                         struct zwlr_data_control_offer_v1 *offer)
{
    free(incoming);
    incoming = NULL;
    free(incomingImage);
    incomingImage = NULL;
    incomingRank = 0;
    incomingFiles = NO;
    zwlr_data_control_offer_v1_add_listener(offer, &offerEvents, NULL);
}

static void selected(void *ctx, struct zwlr_data_control_device_v1 *dev,
                     struct zwlr_data_control_offer_v1 *offer)
{
    if (selection) zwlr_data_control_offer_v1_destroy(selection);
    selection = offer;
    free(mime);
    free(imageMime);
    hasFiles = offer && incomingFiles;
    mime = offer ? incoming : NULL;
    imageMime = offer ? incomingImage : NULL;
    incoming = incomingImage = NULL;
    incomingRank = 0;
    if (mime && !strcmp(mime, LOCAL)) {
        free(mime);
        mime = NULL;
        return;
    }
    NSMutableArray *types = [NSMutableArray array];
    if (hasFiles) [types addObject:NSFilenamesPboardType];
    if (mime) [types addObject:NSStringPboardType];
    // Images keep their MIME name, so the bytes are never relabelled as TIFF.
    if (imageMime) [types addObject:[NSString stringWithUTF8String:imageMime]];
    importing = YES;
    [board declareTypes:types owner:owner];
    importing = NO;
}

static void finished(void *ctx, struct zwlr_data_control_device_v1 *dev)
{
    zwlr_data_control_device_v1_destroy(dev);
    device = NULL;
}

static const struct zwlr_data_control_device_v1_listener deviceEvents = {
    .data_offer = offerCreated, .selection = selected, .finished = finished
};

// Keep slow readers off the pasteboard server's run loop.
static void sendText(void *ctx, struct zwlr_data_control_source_v1 *source,
                     const char *type, int32_t fd)
{
    if (source != current || (strcmp(type, UTF8) && strcmp(type, PLAIN))) {
        close(fd);
        return;
    }
    NSData *bytes = [[board stringForType:NSStringPboardType] dataUsingEncoding:NSUTF8StringEncoding];
    if (!bytes) { close(fd); return; }
    [NSThread detachNewThreadSelector:@selector(writeText:) toTarget:owner
        withObject:[NSArray arrayWithObjects:bytes, [NSNumber numberWithInt:fd], nil]];
}

static void cancelled(void *ctx, struct zwlr_data_control_source_v1 *source)
{
    if (source == current) current = NULL;
    zwlr_data_control_source_v1_destroy(source);
}

static const struct zwlr_data_control_source_v1_listener sourceEvents = {sendText, cancelled};

@implementation WaylandPbOwner
+ (BOOL)initializePasteboard
{
    display = wl_display_connect(NULL);
    if (!display) return NO;
    // The seat probe dispatches roundtrips. Finish it before requesting
    // globals so the pasteboard listener receives every announcement.
    uint32_t wanted = preferredSeat(display);
    struct wl_registry *registry = wl_display_get_registry(display);
    wl_registry_add_listener(registry, &registryEvents, &wanted);
    wl_display_roundtrip(display);
    wl_registry_destroy(registry);
    if (!seat || !manager) { wl_display_disconnect(display); return NO; }
    owner = [self new];
    board = [[NSPasteboard generalPasteboard] retain];
    device = zwlr_data_control_manager_v1_get_data_device(manager, seat);
    zwlr_data_control_device_v1_add_listener(device, &deviceEvents, NULL);
    wl_display_flush(display);
    [[NSRunLoop currentRunLoop] addEvent:(void *)(intptr_t)wl_display_get_fd(display)
        type:ET_RDESC watcher:(id<RunLoopEvents>)owner forMode:NSDefaultRunLoopMode];
    return YES;
}

+ (id)ownerByOsPb:(NSString *)name
{
    return [name isEqual:NSGeneralPboard] ? owner : nil;
}

- (void)receivedEvent:(void *)data type:(RunLoopEventType)type extra:(void *)extra forMode:(NSString *)mode
{
    if (dispatchReady(display) < 0) {
        [[NSRunLoop currentRunLoop] removeEvent:data type:type forMode:mode all:YES];
        device = NULL;
        _exit(0);
    } else wl_display_flush(display);
}

- (void)pasteboardChangedOwner:(NSPasteboard *)sender
{
    if (importing || !device || ![[board types] containsObject:NSStringPboardType]) return;
    current = zwlr_data_control_manager_v1_create_data_source(manager);
    zwlr_data_control_source_v1_add_listener(current, &sourceEvents, NULL);
    zwlr_data_control_source_v1_offer(current, UTF8);
    zwlr_data_control_source_v1_offer(current, PLAIN);
    // Preserve exclusion hints across the GNUstep → Wayland boundary.
    // Offer only a marker, never the private type names or their contents.
    if (sensitiveTypes([board types])) zwlr_data_control_source_v1_offer(current, SENSITIVE);
    zwlr_data_control_source_v1_offer(current, LOCAL);
    zwlr_data_control_device_v1_set_selection(device, current);
    wl_display_flush(display);
}

- (void)writeText:(NSArray *)args
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSData *bytes = [args objectAtIndex:0];
    struct pollfd out = {[[args objectAtIndex:1] intValue], POLLOUT, 0};
    fcntl(out.fd, F_SETFL, O_NONBLOCK);
    NSUInteger sent = 0;
    while (sent < [bytes length] && poll(&out, 1, 1500) > 0) {
        ssize_t n = write(out.fd, (const char *)[bytes bytes] + sent, [bytes length] - sent);
        if (n <= 0) break;
        sent += n;
    }
    close(out.fd);
    [pool drain];
}

- (void)pasteboard:(NSPasteboard *)pb provideDataForType:(NSString *)type
{
    BOOL files = [type isEqual:NSFilenamesPboardType];
    if (!device || !selection) return;
    BOOL image = imageMime && [type isEqual:[NSString stringWithUTF8String:imageMime]];
    if (!image && (files ? !hasFiles : (!mime || ![type isEqual:NSStringPboardType]))) return;
    int fds[2];
    if (pipe(fds)) return;
    zwlr_data_control_offer_v1_receive(selection, image ? imageMime : files ? FILES : mime, fds[1]);
    close(fds[1]);
    wl_display_flush(display);
    struct pollfd input = {fds[0], POLLIN, 0};
    NSMutableData *payload = [NSMutableData data];
    // A stalled provider must not hang every GNUstep application.
    NSTimeInterval limit = [NSDate timeIntervalSinceReferenceDate] + 1.5;
    NSUInteger most = (image ? 64 : 8) * 1024 * 1024;
    while ([payload length] <= most) {
        int ms = (limit - [NSDate timeIntervalSinceReferenceDate]) * 1000;
        if (ms <= 0) break;
        int ready = poll(&input, 1, ms);
        if (ready < 0) {
            if (errno == EINTR) continue;
            break;
        }
        if (ready == 0) break;
        char buf[8192];
        ssize_t n = read(input.fd, buf, sizeof(buf));
        if (n < 0) {
            if (errno == EINTR) continue;
            break;
        }
        if (!n) {
            if (image) {
                if ([payload length]) [pb setData:payload forType:type];
                break;
            }
            NSString *text = [[[NSString alloc] initWithData:payload encoding:NSUTF8StringEncoding] autorelease];
            if (files) {
                NSArray *paths = text ? pathsFromList(text) : nil;
                if (paths) [pb setPropertyList:paths forType:type];
                break;
            }
            if (!text) text = [[[NSString alloc] initWithData:payload encoding:NSISOLatin1StringEncoding] autorelease];
            if (text) [pb setString:text forType:type];
            break;
        }
        [payload appendBytes:buf length:n];
    }
    close(input.fd);
}
@end
