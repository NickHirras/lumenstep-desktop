// SPDX-License-Identifier: GPL-2.0-or-later
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#import "VMDisplay.h"
#if __has_include("../kit/LumenUtility.h")
#import "../kit/LumenUtility.h"
#else
#import <LumenStep/LumenUtility.h>
#endif
#include <errno.h>
#include <linux/input-event-codes.h>
#include <poll.h>
#include <pulse/pulseaudio.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

// Only the private, same-user QEMU socket speaks here. Raw RGB, resize,
// physical keys and playback all use this connection.
enum {
    VMRaw = 0, VMDesktopSize = -223, VMRichCursor = -239, VMPhysicalKeys = -258,
    VMAudio = -259, VMExtendedDesktopSize = -308,
    VMMaxPixels = 4096 * 4096, VMQEMURawBlock = 16,
    VMResizeMaxWidth = 5120, VMResizeMaxHeight = 2160,
    VMResizeMinWidth = 320, VMResizeMinHeight = 200,
    VMAudioRate = 48000, VMAudioFrameBytes = 4,
};

static const NSTimeInterval VMResizeDelay = 0.18;
static const NSTimeInterval VMResizeTimeout = 2.0;

static uint16_t read16(const uint8_t *p) { return p[0] << 8 | p[1]; }
static uint32_t read32(const uint8_t *p) { return (uint32_t)read16(p) << 16 | read16(p + 2); }
static void write32(uint8_t *p, uint32_t n) {
    p[0] = n >> 24; p[1] = n >> 16; p[2] = n >> 8; p[3] = n;
}

static BOOL receiveBytes(int fd, void *buffer, size_t length) {
    uint8_t *p = buffer;
    while (length) {
        ssize_t n = recv(fd, p, length, 0);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return NO;
        p += n;
        length -= n;
    }
    return YES;
}

static BOOL discardBytes(int fd, uint32_t length) {
    uint8_t bytes[4096];
    if (length > 1024 * 1024) return NO;
    while (length) {
        size_t n = MIN(length, sizeof bytes);
        if (!receiveBytes(fd, bytes, n)) return NO;
        length -= n;
    }
    return YES;
}

// Short protocol requests only. Never block AppKit on a stalled guest. If
// a message could not be written in full, the stream is no longer usable.
static BOOL sendBytes(int fd, const void *bytes, size_t length) {
    ssize_t sent;
    do {
        sent = send(fd, bytes, length, MSG_NOSIGNAL | MSG_DONTWAIT);
    } while (sent < 0 && errno == EINTR);
    if (sent == (ssize_t)length) return YES;
    shutdown(fd, SHUT_RDWR);
    return NO;
}

@interface VMDisplay (Updates)
- (void)acceptUpdate:(VMGuestLink *)source;
- (void)acceptFrame:(VMGuestLink *)source;
- (void)lostConnection:(VMGuestLink *)source;
- (void)scheduleGuestResize;
- (void)requestGuestResize:(VMGuestLink *)source;
- (void)guestResizeTimedOut:(VMGuestLink *)source;
@end

typedef struct {
    pa_threaded_mainloop *loop;
    pa_context *context;
    pa_stream *stream;
} VMAudioOutput;

// Called under the PulseAudio loop lock. Disconnection drops pending samples
// immediately instead of draining sound after the user muted the guest.
static void closeAudioStream(VMAudioOutput *audio) {
    if (!audio->stream) return;
    pa_stream_disconnect(audio->stream);
    pa_stream_unref(audio->stream);
    audio->stream = NULL;
}

static void freeAudioOutput(VMAudioOutput audio) {
    if (!audio.loop) return;
    pa_threaded_mainloop_stop(audio.loop);
    closeAudioStream(&audio);
    if (audio.context) {
        pa_context_disconnect(audio.context);
        pa_context_unref(audio.context);
    }
    pa_threaded_mainloop_free(audio.loop);
}

static VMAudioOutput openAudioOutput(void) {
    VMAudioOutput audio = { .loop = pa_threaded_mainloop_new() };
    if (!audio.loop) return audio;
    audio.context = pa_context_new(pa_threaded_mainloop_get_api(audio.loop), "Virtual Machines");
    if (audio.context && pa_context_connect(audio.context, NULL, PA_CONTEXT_NOAUTOSPAWN, NULL) == 0 &&
        pa_threaded_mainloop_start(audio.loop) == 0) return audio;
    freeAudioOutput(audio);
    return (VMAudioOutput){0};
}

static BOOL writeAudio(VMAudioOutput *audio, const uint8_t *samples, size_t length) {
    pa_threaded_mainloop_lock(audio->loop);
    pa_context_state_t state = pa_context_get_state(audio->context);
    BOOL ok = PA_CONTEXT_IS_GOOD(state);
    if (!audio->stream && state == PA_CONTEXT_READY) {
        const pa_sample_spec format = { .format = PA_SAMPLE_S16LE, .rate = VMAudioRate, .channels = 2 };
        const pa_buffer_attr buffer = {
            .maxlength = VMAudioRate * VMAudioFrameBytes / 10,
            .tlength = VMAudioRate * VMAudioFrameBytes * 3 / 50,
            .prebuf = (uint32_t)-1, .minreq = (uint32_t)-1, .fragsize = (uint32_t)-1,
        };
        audio->stream = pa_stream_new(audio->context, "Guest audio", &format, NULL);
        ok = audio->stream && pa_stream_connect_playback(audio->stream, NULL, &buffer,
                PA_STREAM_ADJUST_LATENCY, NULL, NULL) == 0;
    }
    pa_stream_state_t streamState = audio->stream ? pa_stream_get_state(audio->stream) : PA_STREAM_UNCONNECTED;
    if (audio->stream && !PA_STREAM_IS_GOOD(streamState)) ok = NO;
    if (ok && streamState == PA_STREAM_READY) {
        size_t writable = pa_stream_writable_size(audio->stream);
        if (writable != (size_t)-1) {
            // There is no application-side PCM queue. Drop late samples
            // instead of blocking video or accumulating playback latency.
            size_t n = MIN(writable, length);
            n -= n % VMAudioFrameBytes;
            if (n) ok = pa_stream_write(audio->stream, samples, n, NULL, 0, PA_SEEK_RELATIVE) == 0;
        }
    }
    pa_threaded_mainloop_unlock(audio->loop);
    return ok;
}

// The reader owns a single bounded staging buffer. It waits for AppKit to
// take the changed rows before requesting another frame. No queued images,
// no cross-thread AppKit drawing, no timer when the guest screen is idle.
@interface VMGuestLink : NSObject {
@public
    VMDisplay *view; // non-owning, accessed on main thread only
    int fd;
    int width, height;
    NSRect dirty;
    uint32_t *pixels;
    BOOL extendedResize, audioSupported;
    int resizeResult;
@private
    BOOL physicalKeys, hasFrame;
    int canceled, preview;
    NSLock *audioLock;
    VMAudioOutput audio;
    unsigned audioGeneration;
    BOOL audioEnabled, audioAttempted;
}
- (void)run:(NSString *)path;
- (void)stop;
- (void)setPreviewOnly:(BOOL)enabled;
- (void)setAudioEnabled:(BOOL)enabled;
@end

@implementation VMGuestLink
- (id)init {
    if ((self = [super init])) {
        fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
        audioLock = [NSLock new];
    }
    return self;
}

- (void)dealloc {
    if (fd >= 0) close(fd);
    [audioLock release];
    free(pixels);
    [super dealloc];
}

- (void)stop {
    view = nil;
    __atomic_store_n(&canceled, 1, __ATOMIC_RELEASE);
    if (fd >= 0) shutdown(fd, SHUT_RDWR);
    [self setAudioEnabled:NO];
}

- (void)setPreviewOnly:(BOOL)enabled {
    __atomic_store_n(&preview, enabled, __ATOMIC_RELEASE);
}

- (void)stopPlaybackLocked {
    if (!audio.loop) return;
    pa_threaded_mainloop_lock(audio.loop);
    closeAudioStream(&audio);
    pa_threaded_mainloop_unlock(audio.loop);
}

- (void)setAudioEnabled:(BOOL)enabled {
    [audioLock lock];
    if (enabled != audioEnabled) {
        audioEnabled = enabled;
        audioGeneration++;
        audioAttempted = NO;
        if (!enabled) [self stopPlaybackLocked];
    }
    [audioLock unlock];
}

- (void)playAudio:(const uint8_t *)samples length:(size_t)length generation:(unsigned)generation {
    [audioLock lock];
    if (audioEnabled && audioGeneration == generation && !audio.loop && !audioAttempted) {
        audioAttempted = YES;
        [audioLock unlock];
        VMAudioOutput candidate = openAudioOutput();
        [audioLock lock];
        if (!audioEnabled || audioGeneration != generation) {
            [audioLock unlock];
            freeAudioOutput(candidate);
            return;
        }
        audio = candidate;
    }
    VMAudioOutput failed = {0};
    if (audioEnabled && audioGeneration == generation && audio.loop && !writeAudio(&audio, samples, length)) {
        // Leave video running and allow a fresh connection on the next
        // unmute if the output service or sink disappeared.
        failed = audio;
        audio = (VMAudioOutput){0};
    }
    [audioLock unlock];
    freeAudioOutput(failed);
}

- (BOOL)receiveAudio {
    [audioLock lock];
    unsigned generation = audioGeneration;
    BOOL enabled = audioEnabled;
    [audioLock unlock];
    uint8_t header[3];
    if (!receiveBytes(fd, header, sizeof header) || header[0] != 1) return NO;
    switch (read16(header + 1)) {
        case 0: // End
            [audioLock lock];
            if (audioEnabled && audioGeneration == generation) [self stopPlaybackLocked];
            [audioLock unlock];
            return YES;
        case 1: return YES; // Begin. Open the playback stream on the first samples.
        case 2: break;
        default: return NO;
    }
    uint8_t size[4], samples[8192];
    if (!receiveBytes(fd, size, sizeof size)) return NO;
    uint32_t left = read32(size);
    if (left > VMAudioRate * VMAudioFrameBytes || left % VMAudioFrameBytes) return NO;
    while (left) {
        size_t n = MIN(left, sizeof samples);
        if (!receiveBytes(fd, samples, n)) return NO;
        if (enabled) [self playAudio:samples length:n generation:generation];
        left -= n;
    }
    return YES;
}

- (BOOL)resizeWidth:(int)w height:(int)h {
    if (!w || !h || w > 8192 || h > 8192 || w * h > VMMaxPixels) return NO;
    free(pixels);
    pixels = calloc((size_t)w * h, sizeof *pixels);
    width = w;
    height = h;
    dirty = NSZeroRect;
    return pixels != NULL;
}

- (BOOL)requestFrame:(BOOL)incremental {
    uint8_t request[] = { 3, incremental, 0, 0, 0, 0, width >> 8, width, height >> 8, height };
    return sendBytes(fd, request, sizeof request);
}

- (BOOL)openSocket:(NSString *)path {
    const char *name = [path fileSystemRepresentation];
    struct sockaddr_un address = { .sun_family = AF_UNIX };
    if (fd < 0 || !name || name[0] != '/' || strlen(name) >= sizeof address.sun_path) return NO;
    strcpy(address.sun_path, name);
    struct timeval timeout = { .tv_sec = 5 };
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof timeout);
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof timeout);
    if (connect(fd, (struct sockaddr *)&address, sizeof address) ||
        __atomic_load_n(&canceled, __ATOMIC_ACQUIRE)) return NO;
    struct ucred peer;
    socklen_t size = sizeof peer;
    if (getsockopt(fd, SOL_SOCKET, SO_PEERCRED, &peer, &size) || peer.uid != geteuid()) return NO;

    uint8_t bytes[256], shared = 1;
    if (!receiveBytes(fd, bytes, 12) || memcmp(bytes, "RFB 003.008\n", 12) ||
        !sendBytes(fd, bytes, 12)) return NO;
    uint8_t count, none = 1;
    if (!receiveBytes(fd, &count, 1) || !count || !receiveBytes(fd, bytes, count) ||
        !memchr(bytes, none, count) || !sendBytes(fd, &none, 1) ||
        !receiveBytes(fd, bytes, 4) || read32(bytes) ||
        !sendBytes(fd, &shared, 1) || !receiveBytes(fd, bytes, 24) ||
        ![self resizeWidth:read16(bytes) height:read16(bytes + 2)] ||
        !discardBytes(fd, read32(bytes + 20))) return NO;

    // RGBX in memory on both supported architectures. QEMU acknowledges
    // its extended key format in a separate pseudo-rectangle.
    static const int32_t encodings[] = {
        VMRaw, VMDesktopSize, VMRichCursor, VMPhysicalKeys, VMExtendedDesktopSize, VMAudio
    };
    uint8_t setup[24 + sizeof encodings] = {
        0, 0, 0, 0, 32, 24, 0, 1, 0, 255, 0, 255, 0, 255, 0, 8, 16, 0, 0, 0,
        2, 0, 0, sizeof encodings / sizeof encodings[0]
    };
    for (unsigned i = 0; i < sizeof encodings / sizeof encodings[0]; i++)
        write32(setup + 24 + i * 4, encodings[i]);
    return sendBytes(fd, setup, sizeof setup) && [self requestFrame:NO];
}

- (void)publish { [view acceptUpdate:self]; }
- (void)finished { [view lostConnection:self]; }

- (BOOL)receiveUpdate {
    // Static guest screens can be idle indefinitely. Once a message has
    // started, keep the socket timeout for truncated messages.
    if (hasFrame) {
        struct pollfd incoming = { .fd = fd, .events = POLLIN };
        int result;
        do { result = poll(&incoming, 1, -1); } while (result < 0 && errno == EINTR);
        if (result < 1) return NO;
    }
    uint8_t bytes[12];
    if (!receiveBytes(fd, bytes, 1)) return NO;
    if (bytes[0] == 2) return YES; // Guest bell
    if (bytes[0] == 3) // Legacy clipboard text. Discard without decoding.
        return receiveBytes(fd, bytes, 7) && discardBytes(fd, read32(bytes + 3));
    if (bytes[0] == 255) return [self receiveAudio];
    if (bytes[0] || !receiveBytes(fd, bytes, 3)) return NO;
    int count = read16(bytes + 1);
    if (count > 4096) return NO;
    int remaining = VMMaxPixels;
    BOOL resized = NO, configurationChanged = NO;
    dirty = NSZeroRect;
    resizeResult = -1;
    for (int i = 0; i < count; i++) {
        if (!receiveBytes(fd, bytes, sizeof bytes)) return NO;
        int x = read16(bytes), y = read16(bytes + 2);
        int w = read16(bytes + 4), h = read16(bytes + 6);
        int32_t encoding = (int32_t)read32(bytes + 8);
        if (encoding == VMPhysicalKeys) { physicalKeys = YES; continue; }
        if (encoding == VMAudio) {
            configurationChanged |= !audioSupported;
            audioSupported = YES;
            continue;
        }
        if (encoding == VMRichCursor) {
            // Leave the host pointer visible and responsive. Never let the
            // guest replace it with a misleading or invisible cursor.
            if (w > 512 || h > 512 || w * h > remaining) return NO;
            remaining -= w * h;
            if (!discardBytes(fd, w * h * 4) || !discardBytes(fd, ((w + 7) / 8) * h)) return NO;
            continue;
        }
        if (encoding == VMExtendedDesktopSize) {
            uint8_t layout[4];
            if (!receiveBytes(fd, layout, sizeof layout) || !discardBytes(fd, layout[0] * 16)) return NO;
            if (x == 1) {
                configurationChanged = YES;
                resizeResult = y;
            }
            // QEMU reports result 4 when it forwards the hint to the guest.
            // Keep the current frame until the guest sends a new size.
            if (y) continue;
            if (layout[0] == 1 && !extendedResize) {
                extendedResize = YES;
                configurationChanged = YES;
            }
        }
        if (encoding == VMDesktopSize || encoding == VMExtendedDesktopSize) {
            if (w == width && h == height) continue;
            if (resized || ![self resizeWidth:w height:h]) return NO;
            resized = YES;
            continue;
        }
        if (encoding != VMRaw || !w || !h || x >= width || y + h > height ||
            w * h > remaining) return NO;
        int visible = MIN(w, width - x);
        if (visible != w) {
            // QEMU's Raw rightmost block can include padding to its dirty
            // bitmap alignment even when DesktopSize gave the true width.
            int paddedWidth = (width + VMQEMURawBlock - 1) & ~(VMQEMURawBlock - 1);
            if (x % VMQEMURawBlock || w % VMQEMURawBlock || x + w != paddedWidth) return NO;
        }
        remaining -= w * h;
        int rows = w == width ? h : 1;
        int stride = visible * rows;
        for (int row = y; row < y + h; row += rows) {
            uint32_t *dest = pixels + row * width + x;
            if (!receiveBytes(fd, dest, stride * sizeof *dest)) return NO;
            if (visible != w && !discardBytes(fd, (w - visible) * sizeof *dest)) return NO;
            for (int j = 0; j < stride; j++) dest[j] |= 0xff000000;
        }
        dirty = NSUnionRect(dirty, NSMakeRect(x, y, visible, h));
    }
    BOOL drewPixels = !NSIsEmptyRect(dirty);
    if (drewPixels) {
        if (!physicalKeys) return NO;
        hasFrame = YES;
    }
    if (configurationChanged || drewPixels)
        [self performSelectorOnMainThread:@selector(publish) withObject:nil waitUntilDone:YES];
    if ((resized || drewPixels) && __atomic_load_n(&preview, __ATOMIC_ACQUIRE)) {
        // A preview can skip intermediate frames. POLLRDHUP wakes the wait
        // on disconnect even while the guest is still producing updates.
        struct pollfd connection = { .fd = fd, .events = POLLRDHUP };
        int result;
        do { result = poll(&connection, 1, 500); } while (result < 0 && errno == EINTR);
        if (result != 0) return NO;
    }
    // QEMU precedes a full update with a separate size announcement even
    // if dimensions are unchanged. The outstanding pixel request suffices.
    return (!resized && !drewPixels) || [self requestFrame:!resized];
}

- (void)run:(NSString *)path {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    if ([self openSocket:path]) {
        while (!__atomic_load_n(&canceled, __ATOMIC_ACQUIRE)) {
            NSAutoreleasePool *iteration = [NSAutoreleasePool new];
            BOOL ok = [self receiveUpdate];
            [iteration drain];
            if (!ok) break;
        }
    }
    [audioLock lock];
    VMAudioOutput output = audio;
    audio = (VMAudioOutput){0};
    [audioLock unlock];
    freeAudioOutput(output);
    [self performSelectorOnMainThread:@selector(finished) withObject:nil waitUntilDone:NO];
    [pool drain];
}
@end

// Wayland sends the evdev code plus the XKB offset. QEMU's RFB extension
// takes XT scancodes with bit 7 representing the E0 prefix. Passing physical
// keys leaves the guest in control of its keyboard layout and key repeat.
static uint8_t guestKey(unsigned code) {
    if (code <= KEY_F12) return code;
    switch (code) {
        case KEY_KPENTER: return 0x9c;
        case KEY_RIGHTCTRL: return 0x9d;
        case KEY_KPSLASH: return 0xb5;
        case KEY_SYSRQ: return 0xb7;
        case KEY_RIGHTALT: return 0xb8;
        case KEY_HOME: return 0xc7;
        case KEY_UP: return 0xc8;
        case KEY_PAGEUP: return 0xc9;
        case KEY_LEFT: return 0xcb;
        case KEY_RIGHT: return 0xcd;
        case KEY_END: return 0xcf;
        case KEY_DOWN: return 0xd0;
        case KEY_PAGEDOWN: return 0xd1;
        case KEY_INSERT: return 0xd2;
        case KEY_DELETE: return 0xd3;
        case KEY_LEFTMETA: return 0xdb;
        case KEY_RIGHTMETA: return 0xdc;
        case KEY_COMPOSE: return 0xdd;
        default: return 0;
    }
}

@implementation VMDisplay
- (void)setDelegate:(id)owner { delegate = owner; }
- (BOOL)isConnected { return bitmap != nil; }

- (void)setAutomaticResize:(BOOL)enabled {
    if (automaticResize == enabled) return;
    automaticResize = enabled;
    if (enabled) {
        resizeUnavailable = NO;
        if (!resizePending) requestedSize = NSZeroSize;
    }
    [self scheduleGuestResize];
}

- (void)updateSound {
    BOOL enabled = soundEnabled && !previewOnly;
    if (!link || !soundSupported || enabled == soundActive) return;
    soundActive = enabled;
    [link setAudioEnabled:enabled];
    // QEMU audio extension. S16LE stereo at 48 kHz followed by Enable.
    static const uint8_t start[] = {
        255, 1, 0, 2, 3, 2, VMAudioRate >> 24, VMAudioRate >> 16,
        (VMAudioRate >> 8) & 255, VMAudioRate & 255,
        255, 1, 0, 0,
    };
    static const uint8_t stop[] = { 255, 1, 0, 1 };
    if (enabled) {
        if (!sendBytes(link->fd, start, sizeof start)) [link setAudioEnabled:NO];
    } else sendBytes(link->fd, stop, sizeof stop);
}

- (void)setSoundEnabled:(BOOL)enabled {
    if (soundEnabled == enabled) return;
    soundEnabled = enabled;
    [self updateSound];
}

- (void)setPreviewOnly:(BOOL)enabled {
    if (previewOnly == enabled) return;
    if (enabled) [self releaseInput];
    previewOnly = enabled;
    [link setPreviewOnly:enabled];
    [self updateSound];
    [self scheduleGuestResize];
}

- (NSBitmapImageRep *)snapshot {
    if (!bitmap) return nil;
    NSInteger w = [bitmap pixelsWide], h = [bitmap pixelsHigh];
    NSBitmapImageRep *copy = [[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
        pixelsWide:w pixelsHigh:h bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO
        colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:w * 4 bitsPerPixel:32] autorelease];
    uint8_t *pixels = [copy bitmapData];
    if (!pixels) return nil;
    memcpy(pixels, [bitmap bitmapData], (size_t)w * h * 4);
    return copy;
}

- (void)scheduleGuestResize {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(requestGuestResize:) object:link];
    if (previewOnly || !automaticResize || !resizeSupported || resizePending || resizeUnavailable ||
        !bitmap || ![self window])
        return;
    [self performSelector:@selector(requestGuestResize:) withObject:link afterDelay:VMResizeDelay];
}

- (void)requestGuestResize:(VMGuestLink *)source {
    if (source != link || previewOnly || !automaticResize || !resizeSupported || resizePending || resizeUnavailable ||
        !bitmap || ![self window]) return;
    NSSize size = [self bounds].size;
    if (!isfinite(size.width) || !isfinite(size.height) || size.width <= 0 || size.height <= 0) return;
    CGFloat scale = MAX(1, [[self window] backingScaleFactor]);
    scale = MIN(scale, MIN(VMResizeMaxWidth / size.width, VMResizeMaxHeight / size.height));
    int w = floor(size.width * scale), h = floor(size.height * scale);
    if (w < VMResizeMinWidth || h < VMResizeMinHeight) return;
    if (NSEqualSizes(requestedSize, NSMakeSize(w, h))) return;
    if (NSEqualSizes(requestedSize, NSZeroSize) && w == [bitmap pixelsWide] && h == [bitmap pixelsHigh])
        return;
    // SetDesktopSize describes one screen with ID 0 and origin (0, 0),
    // the single output QEMU advertises on this socket.
    uint8_t request[] = {
        251, 0, w >> 8, w, h >> 8, h, 1, 0,
        0, 0, 0, 0, 0, 0, 0, 0, w >> 8, w, h >> 8, h, 0, 0, 0, 0,
    };
    if (!sendBytes(source->fd, request, sizeof request)) return;
    requestedSize = NSMakeSize(w, h);
    resizePending = YES;
    [self performSelector:@selector(guestResizeTimedOut:) withObject:source afterDelay:VMResizeTimeout];
}

- (void)guestResizeTimedOut:(VMGuestLink *)source {
    if (source != link || !resizePending) return;
    resizePending = NO;
    resizeUnavailable = YES;
}

- (void)setFrame:(NSRect)frame {
    NSSize oldSize = [self frame].size;
    [super setFrame:frame];
    if (!NSEqualSizes(oldSize, [self frame].size)) [self scheduleGuestResize];
}

- (void)setFrameSize:(NSSize)size {
    NSSize oldSize = [self frame].size;
    [super setFrameSize:size];
    if (!NSEqualSizes(oldSize, [self frame].size)) [self scheduleGuestResize];
}

- (void)setInputEnabled:(BOOL)enabled {
    if (!enabled && !inputDisabled) [self releaseInput];
    inputDisabled = !enabled;
}
- (BOOL)acceptsFirstResponder { return !previewOnly && !inputDisabled && [self isConnected]; }
- (BOOL)lumenWantsPhysicalKeys { return [self acceptsFirstResponder]; }
- (void)reportFocus { [delegate displayFocusChanged:self]; }
- (BOOL)becomeFirstResponder {
    if (previewOnly) return NO;
    LMWindowSetInhibitsShortcuts([self window], YES);
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(reportFocus) object:nil];
    [self reportFocus];
    return YES;
}

- (NSString *)accessibilityLabel { return previewOnly ? @"Virtual machine preview" : @"Virtual machine screen"; }
- (NSString *)accessibilityRole { return NSAccessibilityImageRole; }
- (NSString *)accessibilityHelp {
    return previewOnly ? nil : @"Press to use the keyboard here. Tap Left Ctrl+Alt to return to LumenStep.";
}
- (BOOL)accessibilityPerformPress { return [self acceptsFirstResponder] && [[self window] makeFirstResponder:self]; }

- (void)windowLostFocus:(NSNotification *)note { [self releaseInput]; }
- (void)windowChangedScreen:(NSNotification *)note { [self scheduleGuestResize]; }

- (void)viewWillMoveToWindow:(NSWindow *)window {
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center removeObserver:self name:NSWindowDidResignKeyNotification object:[self window]];
    [center removeObserver:self name:NSWindowDidChangeScreenNotification object:[self window]];
    if ([self window] != window) [self releaseInput];
    if (window) {
        [center addObserver:self selector:@selector(windowLostFocus:)
                       name:NSWindowDidResignKeyNotification object:window];
        [center addObserver:self selector:@selector(windowChangedScreen:)
                       name:NSWindowDidChangeScreenNotification object:window];
        if (!previewOnly) [window setAcceptsMouseMovedEvents:YES];
    }
    [super viewWillMoveToWindow:window];
}

- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    [self scheduleGuestResize];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    delegate = nil;
    [self disconnect];
    [super dealloc];
}

- (void)disconnect {
    [self releaseInput];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(requestGuestResize:) object:link];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(guestResizeTimedOut:) object:link];
    [link stop];
    [link release]; link = nil;
    resizeSupported = resizePending = resizeUnavailable = soundSupported = soundActive = NO;
    requestedSize = NSZeroSize;
    [bitmap release]; bitmap = nil;
    [self setNeedsDisplay:YES];
}

- (void)connectToSocket:(NSString *)path {
    [self disconnect];
    link = [VMGuestLink new];
    link->view = self;
    [link setPreviewOnly:previewOnly];
    [NSThread detachNewThreadSelector:@selector(run:) toTarget:link withObject:path];
    [delegate display:self status:@"Connecting…"];
}

- (void)lostConnection:(VMGuestLink *)source {
    if (source != link) return;
    [self disconnect];
    [delegate display:self status:@"The display disconnected. Reopen the screen to reconnect."];
}

- (NSRect)screenRect {
    if (!bitmap) return NSZeroRect;
    NSRect bounds = [self bounds];
    CGFloat w = [bitmap pixelsWide], h = [bitmap pixelsHigh];
    CGFloat scale = MIN(NSWidth(bounds) / w, NSHeight(bounds) / h);
    w = round(w * scale);
    h = round(h * scale);
    return NSMakeRect(floor(NSMidX(bounds) - w / 2), floor(NSMidY(bounds) - h / 2), w, h);
}

- (void)acceptUpdate:(VMGuestLink *)source {
    if (source != link) return;
    BOOL scheduleResize = source->extendedResize && !resizeSupported;
    resizeSupported |= source->extendedResize;
    if (source->audioSupported && !soundSupported) {
        soundSupported = YES;
        if (soundEnabled) [self updateSound];
    }
    if (source->resizeResult >= 0 && resizePending) {
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(guestResizeTimedOut:) object:source];
        resizePending = NO;
        resizeUnavailable = source->resizeResult != 0 && source->resizeResult != 4;
        scheduleResize = YES;
    }
    if (!NSIsEmptyRect(source->dirty)) {
        scheduleResize |= !bitmap;
        [self acceptFrame:source];
    }
    if (source == link && scheduleResize) [self scheduleGuestResize];
}

- (void)acceptFrame:(VMGuestLink *)source {
    if (source != link) return;
    int w = source->width, h = source->height;
    BOOL first = !bitmap;
    BOOL resize = first || [bitmap pixelsWide] != w || [bitmap pixelsHigh] != h;
    NSRect change = source->dirty;
    if (resize) {
        [bitmap release];
        bitmap = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
            pixelsWide:w pixelsHigh:h bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES
            isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:w * 4 bitsPerPixel:32];
        change = NSMakeRect(0, 0, w, h);
    }
    uint32_t *dest = (uint32_t *)[bitmap bitmapData];
    if (!dest) { [self lostConnection:source]; return; }
    int x = NSMinX(change);
    for (int y = NSMinY(change); y < NSMaxY(change); y++) {
        int i = y * w + x;
        memcpy(dest + i, source->pixels + i, NSWidth(change) * 4);
    }
    if (resize) [self setNeedsDisplay:YES];
    else {
        NSRect rect = [self screenRect];
        CGFloat sx = NSWidth(rect) / w, sy = NSHeight(rect) / h;
        NSRect target = NSMakeRect(NSMinX(rect) + x * sx, NSMaxY(rect) - NSMaxY(change) * sy,
                                    NSWidth(change) * sx, NSHeight(change) * sy);
        [self setNeedsDisplayInRect:NSIntegralRect(NSInsetRect(target, -1, -1))];
    }
    if (first) [delegate display:self status:nil];
}

- (void)drawRect:(NSRect)dirty {
    [[NSColor blackColor] setFill];
    NSRectFill(dirty);
    NSRect rect = [self screenRect];
    if (!NSIsEmptyRect(rect)) [bitmap drawInRect:rect];
}

- (void)key:(uint8_t)code down:(BOOL)down {
    if (!code || !bitmap || ((inputDisabled || previewOnly) && down) || held[code] == down) return;
    held[code] = down;
    uint8_t message[] = { 255, 0, 0, down, 0, 0, 0, 0, 0, 0, 0, code };
    sendBytes(link->fd, message, sizeof message);
}

- (void)syncModifiers:(NSUInteger)flags {
    // A modifier can already be down when a click enters the guest.
    // Never add its left counterpart when the right one was delivered.
    if (!held[KEY_RIGHTSHIFT]) [self key:KEY_LEFTSHIFT down:(flags & NSShiftKeyMask) != 0];
    if (!held[guestKey(KEY_RIGHTCTRL)])
        [self key:KEY_LEFTCTRL down:(flags & (NSCommandKeyMask | NSControlKeyMask)) != 0];
    if (!held[guestKey(KEY_RIGHTALT)]) [self key:KEY_LEFTALT down:(flags & NSAlternateKeyMask) != 0];
}

- (BOOL)otherKeyHeld {
    for (int i = 1; i < 256; i++)
        if (i != KEY_LEFTCTRL && i != KEY_LEFTALT && held[i]) return YES;
    return NO;
}

- (BOOL)handleKeyEvent:(NSEvent *)event {
    NSEventType type = [event type];
    if (![self acceptsFirstResponder] || [[self window] firstResponder] != self ||
        (type != NSKeyDown && type != NSKeyUp && type != NSFlagsChanged)) return NO;
    if (type == NSFlagsChanged) {
        [self syncModifiers:[event modifierFlags]];
        if (!held[KEY_LEFTCTRL] && !held[KEY_LEFTALT])
            releaseChordArmed = releaseChordTainted = NO;
        return YES;
    }
    if ([event isARepeat] || [event keyCode] < 8) return YES;
    unsigned code = [event keyCode] - 8;
    BOOL down = type == NSKeyDown;
    BOOL isReleaseMod = code == KEY_LEFTCTRL || code == KEY_LEFTALT;
    if (!isReleaseMod) {
        releaseChordArmed = NO;
        if (held[KEY_LEFTCTRL] || held[KEY_LEFTALT]) releaseChordTainted = YES;
    }
    // Wayland reports an individual modifier before the aggregate changes.
    if (code != KEY_LEFTSHIFT && code != KEY_RIGHTSHIFT && code != KEY_LEFTCTRL &&
        code != KEY_RIGHTCTRL && code != KEY_LEFTALT && code != KEY_RIGHTALT)
        [self syncModifiers:[event modifierFlags]];
    [self key:guestKey(code) down:down];
    if (isReleaseMod) {
        if (down) {
            if ([self otherKeyHeld]) {
                releaseChordArmed = NO;
                releaseChordTainted = YES;
            } else if (held[KEY_LEFTCTRL] && held[KEY_LEFTALT] && !releaseChordTainted) {
                releaseChordArmed = YES;
            }
        } else if (!held[KEY_LEFTCTRL] && !held[KEY_LEFTALT]) {
            BOOL shouldRelease = releaseChordArmed && !releaseChordTainted;
            releaseChordArmed = releaseChordTainted = NO;
            if (shouldRelease) {
                if ([(id)delegate respondsToSelector:@selector(releaseKeyboard:)])
                    [(id)delegate performSelector:@selector(releaseKeyboard:) withObject:self];
                else
                    [self releaseInput];
            }
        }
    }
    return YES;
}

- (void)sendPointer:(uint8_t)mask {
    if (!bitmap) return;
    uint8_t message[] = { 5, mask, pointerX >> 8, pointerX, pointerY >> 8, pointerY };
    sendBytes(link->fd, message, sizeof message);
}

- (void)clearInput {
    for (int i = 1; i < 256; i++) if (held[i]) [self key:i down:NO];
    if (buttons) [self sendPointer:0];
    buttons = 0;
    wheel = 0;
    releaseChordArmed = releaseChordTainted = NO;
}

- (BOOL)resignFirstResponder {
    LMWindowSetInhibitsShortcuts([self window], NO);
    [self clearInput];
    // GNUstep updates firstResponder just after this callback returns.
    [self performSelector:@selector(reportFocus) withObject:nil afterDelay:0];
    return YES;
}

- (void)releaseInput {
    LMWindowSetInhibitsShortcuts([self window], NO);
    [self clearInput];
    if ([[self window] firstResponder] == self) [[self window] makeFirstResponder:nil];
}

- (void)sendCtrlAltDelete {
    [self clearInput];
    [self key:KEY_LEFTCTRL down:YES];
    [self key:KEY_LEFTALT down:YES];
    [self key:guestKey(KEY_DELETE) down:YES];
    [self key:guestKey(KEY_DELETE) down:NO];
    [self key:KEY_LEFTALT down:NO];
    [self key:KEY_LEFTCTRL down:NO];
}

- (void)sendEscape {
    [self clearInput];
    [self key:KEY_ESC down:YES];
    [self key:KEY_ESC down:NO];
}

- (void)sendF11 {
    [self clearInput];
    [self key:KEY_F11 down:YES];
    [self key:KEY_F11 down:NO];
}

- (void)pointerEvent:(NSEvent *)event press:(uint8_t)press release:(uint8_t)release {
    if (![self acceptsFirstResponder]) return;
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSRect rect = [self screenRect];
    if (NSIsEmptyRect(rect)) return;
    if (!buttons && !NSPointInRect(p, rect)) {
        if (press) [self releaseInput];
        return;
    }
    NSWindow *window = [self window];
    if (press && [window firstResponder] != self) [window makeFirstResponder:self];
    if ([window firstResponder] != self) return;
    int w = [bitmap pixelsWide], h = [bitmap pixelsHigh];
    pointerX = MIN(w - 1, MAX(0, (int)((p.x - NSMinX(rect)) * w / NSWidth(rect))));
    pointerY = MIN(h - 1, MAX(0, (int)((NSMaxY(rect) - p.y) * h / NSHeight(rect))));
    [self syncModifiers:[event modifierFlags]];
    if (press || [event type] == NSScrollWheel) {
        releaseChordArmed = NO;
        if (held[KEY_LEFTCTRL] || held[KEY_LEFTALT]) releaseChordTainted = YES;
    }
    buttons = (buttons | press) & ~release;
    if ([event type] == NSScrollWheel) {
        wheel += MAX(-12, MIN(12, [event deltaY]));
        while (fabs(wheel) >= 1) {
            [self sendPointer:buttons | (wheel > 0 ? 8 : 16)];
            [self sendPointer:buttons];
            wheel += wheel > 0 ? -1 : 1;
        }
    } else [self sendPointer:buttons];
}

- (void)mouseMoved:(NSEvent *)e { [self pointerEvent:e press:0 release:0]; }
- (void)mouseDragged:(NSEvent *)e { [self mouseMoved:e]; }
- (void)rightMouseDragged:(NSEvent *)e { [self mouseMoved:e]; }
- (void)otherMouseDragged:(NSEvent *)e { [self mouseMoved:e]; }
- (void)mouseDown:(NSEvent *)e { [self pointerEvent:e press:1 release:0]; }
- (void)mouseUp:(NSEvent *)e { [self pointerEvent:e press:0 release:1]; }
- (void)rightMouseDown:(NSEvent *)e { [self pointerEvent:e press:4 release:0]; }
- (void)rightMouseUp:(NSEvent *)e { [self pointerEvent:e press:0 release:4]; }
- (void)otherMouseDown:(NSEvent *)e { [self pointerEvent:e press:2 release:0]; }
- (void)otherMouseUp:(NSEvent *)e { [self pointerEvent:e press:0 release:2]; }
- (void)scrollWheel:(NSEvent *)e { [self mouseMoved:e]; }
@end
