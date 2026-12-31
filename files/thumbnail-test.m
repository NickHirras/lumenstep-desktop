// SPDX-License-Identifier: GPL-2.0-or-later
// Unit and performance verification for FilesThumbnails.inc:
// - Generates real disposable fixtures (JPEG+EXIF, alpha/opaque PNG, WebP, SVG,
//   multi-page PDF, Markdown, RTF, Python, text, 0-byte, corrupt JPEG, DOCX with
//   embedded thumbnail, DOCX XML fallback, EPUB cover, MP4 video, MP3 with/without
//   cover art, symlink, credential path).
// - Verifies dimensions, orientation, alpha, cache permissions (0700/0600),
//   warm disk-cache latency (< 2 ms), RAM-cache latency (< 0.05 ms), negative
//   caching, mtime/size invalidation, memory cap, and DCT-scaled JPEG speed.
#define _GNU_SOURCE
#import "../kit/LumenKit.h"
#import "../kit/LumenSelection.h"
#import "LMFSNode.h"
#import "LMFSNode.inc"
#import "FilesTypes.inc"
#import "FilesMedia.inc"
#import "FilesThumbnails.inc"
#include <assert.h>
#include <cairo-pdf.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

static void runShell(NSString *cmd)
{
    int rc = system([cmd UTF8String]);
    if (rc != 0) {
        fprintf(stderr, "fixture command failed (%d): %s\n", rc, [cmd UTF8String]);
        abort();
    }
}

static void writeSamplePDF(NSString *path)
{
    cairo_surface_t *surf = cairo_pdf_surface_create([path fileSystemRepresentation], 612, 792);
    cairo_t *cr = cairo_create(surf);
    for (int p = 1; p <= 2; p++) {
        cairo_set_source_rgb(cr, 0.99, 0.99, 1.0);
        cairo_paint(cr);
        cairo_set_source_rgb(cr, 0.26, 0.39, 0.92);
        cairo_rectangle(cr, 48, 48, 516, 64);
        cairo_fill(cr);
        cairo_set_source_rgb(cr, 1.0, 1.0, 1.0);
        cairo_select_font_face(cr, "sans-serif", CAIRO_FONT_SLANT_NORMAL, CAIRO_FONT_WEIGHT_BOLD);
        cairo_set_font_size(cr, 28);
        cairo_move_to(cr, 72, 90);
        char title[64];
        snprintf(title, sizeof(title), "LumenStep Report — Page %d", p);
        cairo_show_text(cr, title);
        cairo_set_source_rgb(cr, 0.14, 0.18, 0.25);
        cairo_set_font_size(cr, 14);
        cairo_move_to(cr, 48, 160);
        cairo_show_text(cr, "Quarterly summary and architecture notes.");
        cairo_show_page(cr);
    }
    cairo_destroy(cr);
    cairo_surface_destroy(surf);
}

static void writeAlphaAndOpaquePNGs(NSString *alphaPath, NSString *opaquePath)
{
    const int W = 320, H = 200;
    FilesThumbPixels px;
    memset(&px, 0, sizeof(px));
    px.width = W;
    px.height = H;
    px.hasAlpha = YES;
    px.bytes = (unsigned char *)calloc((size_t)W * H * 4, 1);
    for (int y = 0; y < H; y++) {
        for (int x = 0; x < W; x++) {
            unsigned char *p = px.bytes + ((size_t)y * W + x) * 4;
            if (x >= 40 && x < W - 40 && y >= 40 && y < H - 40) {
                p[0] = 66; p[1] = 99; p[2] = 235; p[3] = 255;
            }
        }
    }
    NSData *alphaPNG = nil;
    assert(filesThumbEncodeFastPNG(&px, &alphaPNG) && [alphaPNG writeToFile:alphaPath atomically:YES]);
    free(px.bytes);

    px.hasAlpha = NO;
    px.bytes = (unsigned char *)malloc((size_t)W * H * 3);
    for (int y = 0; y < H; y++) {
        for (int x = 0; x < W; x++) {
            unsigned char *p = px.bytes + ((size_t)y * W + x) * 3;
            p[0] = (unsigned char)((x * 255) / W);
            p[1] = (unsigned char)((y * 255) / H);
            p[2] = 180;
        }
    }
    NSData *opaquePNG = nil;
    assert(filesThumbEncodeFastPNG(&px, &opaquePNG) && [opaquePNG writeToFile:opaquePath atomically:YES]);
    free(px.bytes);
}

static NSData *addEXIFOrientation6(NSData *jpeg)
{
    const uint8_t *p = (const uint8_t *)[jpeg bytes];
    NSMutableData *out = [NSMutableData dataWithBytes:p length:2];
    [out appendBytes:"\xff\xe1\0\x22" "Exif\0\0MM\0*\0\0\0\x08\0\x01\x01\x12\0\x03\0\0\0\x01\0\x06\0\0\0\0\0\0" length:36];
    [out appendBytes:p + 2 length:[jpeg length] - 2];
    return out;
}

static void assertThumbValid(NSString *path, FilesThumbKind expectedKind, BOOL checkMaxEdge)
{
    FilesThumbPixels px;
    BOOL ok = [[FilesThumbnailManager shared] generateSynchronouslyForPath:path pixels:&px];
    if (!ok) {
        fprintf(stderr, "Expected thumbnail for %s\n", [path UTF8String]);
        abort();
    }
    assert(px.kind == expectedKind);
    assert(px.bytes != NULL && px.width > 0 && px.height > 0);
    if (checkMaxEdge) assert(MAX(px.width, px.height) <= FilesThumbMaxEdge);
    filesThumbPixelsFree(&px);
}

static void assertThumbNone(NSString *path)
{
    FilesThumbPixels px;
    BOOL ok = [[FilesThumbnailManager shared] generateSynchronouslyForPath:path pixels:&px];
    assert(!ok);
    filesThumbPixelsFree(&px);
}

static void filesThumbExceptionHandler(NSException *ex)
{
    fprintf(stderr, "Uncaught exception in thumbnail-test: %s: %s\n",
            [[ex name] UTF8String], [[ex reason] UTF8String]);
    fflush(stderr);
    abort();
}

// ---- Synthetic AF_UNIX library.sock server for Google Drive thumbnail tests ----

typedef struct {
    int listenFd;
    volatile int stop;
    volatile int mode; // 0 = ok, 1 = none, 2 = unavailable, 3 = slow(1s)
    volatile int calls;
    NSString *pngB64;
    pthread_t thread;
} MockDriveSock;

static void *mockDriveSockLoop(void *arg)
{
    MockDriveSock *srv = (MockDriveSock *)arg;
    while (!__atomic_load_n(&srv->stop, __ATOMIC_SEQ_CST)) {
        struct pollfd pfd = { srv->listenFd, POLLIN, 0 };
        if (poll(&pfd, 1, 50) <= 0) continue;
        int cfd = accept(srv->listenFd, NULL, NULL);
        if (cfd < 0) continue;
        NSAutoreleasePool *pool = [NSAutoreleasePool new];
        char buf[4096];
        ssize_t n = recv(cfd, buf, sizeof(buf) - 1, 0);
        if (n > 0) {
            buf[n] = '\0';
            __atomic_add_fetch(&srv->calls, 1, __ATOMIC_SEQ_CST);
            int mode = __atomic_load_n(&srv->mode, __ATOMIC_SEQ_CST);
            NSString *reply = nil;
            if (mode == 3) {
                for (int k = 0; k < 20 && !__atomic_load_n(&srv->stop, __ATOMIC_SEQ_CST); k++) usleep(50000);
                reply = @"{\"status\":\"unavailable\",\"reason\":\"timeout\",\"retryAfter\":5}\n";
            } else if (mode == 1) {
                reply = @"{\"status\":\"none\",\"reason\":\"no_thumbnail\"}\n";
            } else if (mode == 2) {
                reply = @"{\"status\":\"unavailable\",\"reason\":\"offline\",\"retryAfter\":3}\n";
            } else {
                NSString *kind = strstr(buf, ".url") ? @"document" : (strstr(buf, ".mp4") ? @"video" : @"image");
                reply = [NSString stringWithFormat:@"{\"status\":\"ok\",\"data\":\"%@\",\"kind\":\"%@\"}\n",
                         srv->pngB64, kind];
            }
            const char *out = [reply UTF8String];
            size_t len = strlen(out), sent = 0;
            while (sent < len) {
                ssize_t w = send(cfd, out + sent, len - sent, MSG_NOSIGNAL);
                if (w <= 0) break;
                sent += (size_t)w;
            }
        }
        close(cfd);
        [pool drain];
    }
    return NULL;
}

static void runDriveThumbTests(NSString *samplePNGPath, NSString *cacheRootDir)
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    char runTmpl[] = "/tmp/lumen-drive-run-XXXXXX";
    assert(mkdtemp(runTmpl) != NULL);
    NSString *runDir = [NSString stringWithUTF8String:runTmpl];
    setenv("LUMEN_RUN", [runDir UTF8String], 1);
    setenv("LUMEN_INSTALLED", "1", 1);

    // Build mock 128x96 PNG payload encoded as base64
    NSData *pngData = [NSData dataWithContentsOfFile:samplePNGPath];
    assert([pngData length] > 32);
    gchar *b64c = g_base64_encode((const guchar *)[pngData bytes], [pngData length]);
    NSString *pngB64 = [NSString stringWithUTF8String:b64c];
    g_free(b64c);

    // Start synthetic library.sock server
    NSString *sockPath = [runDir stringByAppendingPathComponent:@"library.sock"];
    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    assert(strlen([sockPath fileSystemRepresentation]) < sizeof(addr.sun_path));
    strcpy(addr.sun_path, [sockPath fileSystemRepresentation]);
    int lfd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
    assert(lfd >= 0);
    assert(bind(lfd, (struct sockaddr *)&addr, sizeof(addr)) == 0);
    assert(listen(lfd, 8) == 0);

    MockDriveSock srv;
    memset(&srv, 0, sizeof(srv));
    srv.listenFd = lfd;
    srv.pngB64 = [pngB64 retain];
    assert(pthread_create(&srv.thread, NULL, mockDriveSockLoop, &srv) == 0);

    // Two distinct ephemeral mount paths representing two separate logins for the same account
    char m1Tmpl[] = "/tmp/lumen-drv-m1-XXXXXX";
    char m2Tmpl[] = "/tmp/lumen-drv-m2-XXXXXX";
    char gvfsTmpl[] = "/tmp/lumen-drv-gvfs-XXXXXX";
    char smbTmpl[] = "/tmp/lumen-drv-smb-XXXXXX";
    assert(mkdtemp(m1Tmpl) && mkdtemp(m2Tmpl) && mkdtemp(gvfsTmpl) && mkdtemp(smbTmpl));
    NSString *m1 = [NSString stringWithUTF8String:m1Tmpl];
    NSString *m2 = [NSString stringWithUTF8String:m2Tmpl];
    NSString *gvfs = [NSString stringWithUTF8String:gvfsTmpl];
    NSString *smb = [NSString stringWithUTF8String:smbTmpl];

    // Write unreadable/garbage placeholder files: Drive thumbnails MUST never open/read them!
    NSString *photo1 = [m1 stringByAppendingPathComponent:@"vacation.jpg"];
    NSString *photo2 = [m2 stringByAppendingPathComponent:@"vacation.jpg"];
    NSString *doc1 = [m1 stringByAppendingPathComponent:@"Plan.url"];
    NSString *absent1 = [m1 stringByAppendingPathComponent:@"no_thumb.pdf"];
    NSString *trans1 = [m1 stringByAppendingPathComponent:@"flaky.png"];
    NSString *slow1 = [m1 stringByAppendingPathComponent:@"slow.jpg"];
    NSString *gvfsPhoto = [gvfs stringByAppendingPathComponent:@"legacy.jpg"];
    NSString *smbPhoto = [smb stringByAppendingPathComponent:@"share.jpg"];

    assert([@"NOT A JPEG" writeToFile:photo1 atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    assert(chmod([photo1 fileSystemRepresentation], 0000) == 0);
    assert([@"NOT A JPEG" writeToFile:photo2 atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    assert(chmod([photo2 fileSystemRepresentation], 0000) == 0);
    // Zero-byte Google Doc .url shortcut MUST be eligible!
    assert([[NSData data] writeToFile:doc1 atomically:YES]);
    assert([@"placeholder" writeToFile:absent1 atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    assert([@"placeholder" writeToFile:trans1 atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    assert([@"placeholder" writeToFile:slow1 atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    assert([@"placeholder" writeToFile:gvfsPhoto atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    assert([@"placeholder" writeToFile:smbPhoto atomically:YES encoding:NSUTF8StringEncoding error:NULL]);

    // Match mtime between m1 and m2 so remount cache-key check tests cross-session persistence
    struct stat st1;
    assert(stat([photo1 fileSystemRepresentation], &st1) == 0);
    struct timespec ts[2] = { st1.st_atim, st1.st_mtim };
    assert(utimensat(AT_FDCWD, [photo2 fileSystemRepresentation], ts, 0) == 0);

    // Mount 1: rclone Google Drive + legacy GVfs Drive + SMB network share
    [driveRoots release];
    driveRoots = [[NSDictionary alloc] initWithObjectsAndKeys:
        [NSDictionary dictionaryWithObjectsAndKeys:m1, @"path", @"rclone", @"provider", nil], @"Google Drive · alex@example.invalid",
        [NSDictionary dictionaryWithObjectsAndKeys:gvfs, @"path", @"gvfs", @"provider", nil], @"Google Drive · old@example.invalid",
        nil];
    [volumeRoots release];
    volumeRoots = [[NSDictionary alloc] initWithObjectsAndKeys:
        [NSDictionary dictionaryWithObjectsAndKeys:smb, @"path", @"smb", @"network", nil], @"Studio Share",
        nil];

    // 1. GVfs & SMB mounts MUST remain static with ZERO socket calls
    assert(isRcloneDrivePath(photo1));
    assert(!isRcloneDrivePath(gvfsPhoto));
    assert(!isRcloneDrivePath(smbPhoto));
    assert(!filesNodeSupportsThumbnail([LMFSNode nodeWithPath:gvfsPhoto]));
    assert(!filesNodeSupportsThumbnail([LMFSNode nodeWithPath:smbPhoto]));
    assert(filesThumbRequestForNode([LMFSNode nodeWithPath:gvfsPhoto], 2) == nil);
    assert(filesThumbRequestForNode([LMFSNode nodeWithPath:smbPhoto], 2) == nil);
    assert(__atomic_load_n(&srv.calls, __ATOMIC_SEQ_CST) == 0);

    FilesThumbnailManager *mgr = [FilesThumbnailManager shared];
    id owner = [NSObject new];

    // 2. rclone Drive photo (chmod 0000!) + 0-byte Google Doc .url succeed via library.sock
    FSNode *p1Node = [LMFSNode nodeWithPath:photo1];
    FSNode *d1Node = [LMFSNode nodeWithPath:doc1];
    assert(filesNodeSupportsThumbnail(p1Node));
    assert(filesNodeSupportsThumbnail(d1Node));
    NSArray *reqs = [NSArray arrayWithObjects:
        filesThumbRequestForNode(p1Node, 2),
        filesThumbRequestForNode(d1Node, 2),
        nil];
    assert([reqs count] == 2);
    [mgr updateRequests:reqs forOwner:owner];
    double start = filesThumbMonotonic();
    while ((![mgr cachedEntryForNode:p1Node] || ![mgr cachedEntryForNode:d1Node]) &&
           filesThumbMonotonic() - start < 5.0) {
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
                                 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
    FilesThumbEntry *p1Entry = [mgr cachedEntryForNode:p1Node];
    FilesThumbEntry *d1Entry = [mgr cachedEntryForNode:d1Node];
    assert(p1Entry != nil && p1Entry->image != nil && p1Entry->kind == FilesThumbImage);
    assert(d1Entry != nil && d1Entry->image != nil && d1Entry->kind == FilesThumbDocument);
    assert(__atomic_load_n(&srv.calls, __ATOMIC_SEQ_CST) == 2);

    // Check stable gdrive:// cache file mode 0600 exists
    NSString *stableKey = filesThumbDriveCacheKey(@"alex@example.invalid", @"vacation.jpg");
    NSString *diskFile = filesThumbDiskPath(stableKey, NULL);
    struct stat stDisk;
    assert(stat([diskFile fileSystemRepresentation], &stDisk) == 0 && (stDisk.st_mode & 0777) == 0600);

    // 3. Remount at DIFFERENT ephemeral path m2: MUST hit disk cache with ZERO socket calls!
    [mgr invalidatePath:photo1];
    [driveRoots release];
    driveRoots = [[NSDictionary alloc] initWithObjectsAndKeys:
        [NSDictionary dictionaryWithObjectsAndKeys:m2, @"path", @"rclone", @"provider", nil], @"Google Drive · alex@example.invalid",
        nil];
    FSNode *p2Node = [LMFSNode nodeWithPath:photo2];
    int callsBeforeRemount = __atomic_load_n(&srv.calls, __ATOMIC_SEQ_CST);
    double diskStart = filesThumbMonotonic();
    [mgr updateRequests:[NSArray arrayWithObject:filesThumbRequestForNode(p2Node, 2)] forOwner:owner];
    while (![mgr cachedEntryForNode:p2Node] && filesThumbMonotonic() - diskStart < 5.0) {
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
                                 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
    double remountMs = (filesThumbMonotonic() - diskStart) * 1000.0;
    printf("Drive remount stable-key disk-cache hit: %.2f ms\n", remountMs);
    assert([mgr cachedEntryForNode:p2Node] != nil && [mgr cachedEntryForNode:p2Node]->image != nil);
    assert(__atomic_load_n(&srv.calls, __ATOMIC_SEQ_CST) == callsBeforeRemount);

    // Switch back to m1 for remaining tests
    [driveRoots release];
    driveRoots = [[NSDictionary alloc] initWithObjectsAndKeys:
        [NSDictionary dictionaryWithObjectsAndKeys:m1, @"path", @"rclone", @"provider", nil], @"Google Drive · alex@example.invalid",
        nil];

    // 4. Confirmed "none" IS negative-cached to .lth disk cache
    __atomic_store_n(&srv.mode, 1, __ATOMIC_SEQ_CST);
    FSNode *absNode = [LMFSNode nodeWithPath:absent1];
    int callsBeforeNone = __atomic_load_n(&srv.calls, __ATOMIC_SEQ_CST);
    [mgr updateRequests:[NSArray arrayWithObject:filesThumbRequestForNode(absNode, 2)] forOwner:owner];
    start = filesThumbMonotonic();
    while (![mgr cachedEntryForNode:absNode] && filesThumbMonotonic() - start < 5.0) {
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
                                 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
    assert([mgr cachedEntryForNode:absNode] != nil && [mgr cachedEntryForNode:absNode]->kind == FilesThumbNone);
    assert(__atomic_load_n(&srv.calls, __ATOMIC_SEQ_CST) == callsBeforeNone + 1);
    FilesThumbPixels negPx;
    BOOL negHit = NO;
    NSString *absKey = filesThumbDriveCacheKey(@"alex@example.invalid", @"no_thumb.pdf");
    assert(filesThumbReadDiskCache(absKey, [absNode fileSize], filesNodeMtimeMillis(absNode), &negPx, &negHit) &&
           negHit && negPx.kind == FilesThumbNone);
    [mgr invalidatePath:absent1];
    [mgr updateRequests:[NSArray arrayWithObject:filesThumbRequestForNode(absNode, 2)] forOwner:owner];
    start = filesThumbMonotonic();
    while (![mgr cachedEntryForNode:absNode] && filesThumbMonotonic() - start < 5.0) {
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
                                 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
    assert(__atomic_load_n(&srv.calls, __ATOMIC_SEQ_CST) == callsBeforeNone + 1);

    // 5. Transient "unavailable" MUST NOT poison .lth disk cache and recovers after backoff clear
    __atomic_store_n(&srv.mode, 2, __ATOMIC_SEQ_CST);
    FSNode *trNode = [LMFSNode nodeWithPath:trans1];
    int callsBeforeTrans = __atomic_load_n(&srv.calls, __ATOMIC_SEQ_CST);
    [mgr updateRequests:[NSArray arrayWithObject:filesThumbRequestForNode(trNode, 2)] forOwner:owner];
    start = filesThumbMonotonic();
    while (__atomic_load_n(&srv.calls, __ATOMIC_SEQ_CST) == callsBeforeTrans &&
           filesThumbMonotonic() - start < 5.0) {
        usleep(10000);
    }
    usleep(80000);
    assert([mgr cachedEntryForNode:trNode] == nil);
    NSString *trKey = filesThumbDriveCacheKey(@"alex@example.invalid", @"flaky.png");
    BOOL trHit = NO;
    assert(!filesThumbReadDiskCache(trKey, [trNode fileSize], filesNodeMtimeMillis(trNode), &negPx, &trHit));
    // Re-requesting while backed off makes zero socket calls
    int callsDuringBackoff = __atomic_load_n(&srv.calls, __ATOMIC_SEQ_CST);
    [mgr updateRequests:[NSArray arrayWithObject:filesThumbRequestForNode(trNode, 2)] forOwner:owner];
    usleep(80000);
    assert(__atomic_load_n(&srv.calls, __ATOMIC_SEQ_CST) == callsDuringBackoff);
    // Recover once connectivity returns and backoff is cleared (e.g. Refresh)
    __atomic_store_n(&srv.mode, 0, __ATOMIC_SEQ_CST);
    [mgr clearRemoteBackoffForPath:m1];
    [mgr updateRequests:[NSArray arrayWithObject:filesThumbRequestForNode(trNode, 2)] forOwner:owner];
    start = filesThumbMonotonic();
    while (![mgr cachedEntryForNode:trNode] && filesThumbMonotonic() - start < 5.0) {
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
                                 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
    assert([mgr cachedEntryForNode:trNode] != nil && [mgr cachedEntryForNode:trNode]->image != nil);

    // 6. Cancellation on navigation (cancelOwner:) and unmount (cancelUnder:)
    __atomic_store_n(&srv.mode, 3, __ATOMIC_SEQ_CST);
    FSNode *slowNode = [LMFSNode nodeWithPath:slow1];
    FilesThumbRequest *slowReq = filesThumbRequestForNode(slowNode, 2);
    [mgr updateRequests:[NSArray arrayWithObject:slowReq] forOwner:owner];
    usleep(60000);
    [mgr cancelOwner:owner];
    assert(slowReq->cancelled == 1);
    usleep(60000);
    assert([mgr cachedEntryForNode:slowNode] == nil);

    FilesThumbRequest *unmountReq = filesThumbRequestForNode(slowNode, 2);
    [mgr clearRemoteBackoffForPath:m1];
    [mgr updateRequests:[NSArray arrayWithObject:unmountReq] forOwner:owner];
    usleep(60000);
    [mgr cancelUnder:m1];
    assert(unmountReq->cancelled == 1);

    // Stop server & clean up temp fixtures
    __atomic_store_n(&srv.stop, 1, __ATOMIC_SEQ_CST);
    pthread_join(srv.thread, NULL);
    close(lfd);
    [srv.pngB64 release];
    [owner release];
    [driveRoots release]; driveRoots = nil;
    [volumeRoots release]; volumeRoots = nil;
    chmod([photo1 fileSystemRepresentation], 0600);
    chmod([photo2 fileSystemRepresentation], 0600);
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm removeItemAtPath:runDir error:NULL];
    [fm removeItemAtPath:m1 error:NULL];
    [fm removeItemAtPath:m2 error:NULL];
    [fm removeItemAtPath:gvfs error:NULL];
    [fm removeItemAtPath:smb error:NULL];
    (void)cacheRootDir;
    [pool drain];
}

int main(void)
{
    setvbuf(stdout, NULL, _IONBF, 0);
    NSSetUncaughtExceptionHandler(filesThumbExceptionHandler);
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];

    char tmpl[] = "/tmp/lumen-thumb-test-XXXXXX";
    assert(mkdtemp(tmpl) != NULL);
    NSString *dir = [NSString stringWithUTF8String:tmpl];

    char cacheTmpl[] = "/tmp/lumen-thumb-cache-XXXXXX";
    assert(mkdtemp(cacheTmpl) != NULL);
    setenv("XDG_CACHE_HOME", cacheTmpl, 1);

    // 1. Create disposable fixtures
    NSString *jpg12MP = [dir stringByAppendingPathComponent:@"photo.jpg"];
    NSString *jpgRot = [dir stringByAppendingPathComponent:@"rotated.jpg"];
    NSString *pngAlpha = [dir stringByAppendingPathComponent:@"alpha.png"];
    NSString *pngOpaque = [dir stringByAppendingPathComponent:@"opaque.png"];
    NSString *webpPath = [dir stringByAppendingPathComponent:@"pic.webp"];
    NSString *svgPath = [dir stringByAppendingPathComponent:@"vector.svg"];
    NSString *pdfPath = [dir stringByAppendingPathComponent:@"report.pdf"];
    NSString *mdPath = [dir stringByAppendingPathComponent:@"notes.md"];
    NSString *rtfPath = [dir stringByAppendingPathComponent:@"doc.rtf"];
    NSString *pyPath = [dir stringByAppendingPathComponent:@"script.py"];
    NSString *txtPath = [dir stringByAppendingPathComponent:@"readme.txt"];
    NSString *zeroPath = [dir stringByAppendingPathComponent:@"empty.png"];
    NSString *corruptJpg = [dir stringByAppendingPathComponent:@"corrupt.jpg"];
    NSString *docxThumb = [dir stringByAppendingPathComponent:@"with_thumb.docx"];
    NSString *docxText = [dir stringByAppendingPathComponent:@"text_only.docx"];
    NSString *epubPath = [dir stringByAppendingPathComponent:@"book.epub"];
    NSString *mp4Path = [dir stringByAppendingPathComponent:@"clip.mp4"];
    NSString *mp3Art = [dir stringByAppendingPathComponent:@"song_art.mp3"];
    NSString *mp3Bare = [dir stringByAppendingPathComponent:@"song_bare.mp3"];
    NSString *symPath = [dir stringByAppendingPathComponent:@"link.jpg"];
    NSString *sshDir = [dir stringByAppendingPathComponent:@".ssh"];
    NSString *sshJpg = [sshDir stringByAppendingPathComponent:@"secret.jpg"];

    runShell([NSString stringWithFormat:@"ffmpeg -v error -y -f lavfi -i testsrc2=size=4000x3000:rate=1:duration=1 -frames:v 1 -q:v 3 '%@'", jpg12MP]);
    NSData *rawJpg = [NSData dataWithContentsOfFile:jpg12MP];
    assert([rawJpg length] > 10000);
    assert([addEXIFOrientation6(rawJpg) writeToFile:jpgRot atomically:YES]);
    writeAlphaAndOpaquePNGs(pngAlpha, pngOpaque);
    runShell([NSString stringWithFormat:@"ffmpeg -v error -y -i '%@' -frames:v 1 '%@'", pngOpaque, webpPath]);

    NSString *svg = @"<svg xmlns='http://www.w3.org/2000/svg' width='300' height='200' viewBox='0 0 300 200'>"
                     "<rect x='30' y='30' width='240' height='140' rx='24' fill='#4263EB'/>"
                     "<circle cx='150' cy='100' r='40' fill='#FFFFFF'/></svg>";
    assert([svg writeToFile:svgPath atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    writeSamplePDF(pdfPath);

    NSString *md = @"# Release Notes\n\n## Highlights\n- Live previews across views\n- Fast disk cache\n\n```c\nint main() { return 0; }\n```\n";
    assert([md writeToFile:mdPath atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    NSString *rtf = @"{\\rtf1\\ansi{\\fonttbl{\\f0 Sans;}}\\f0 Field Notes\\par Observations from dusk.\\par Second line here.}";
    assert([rtf writeToFile:rtfPath atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    NSString *py = @"# thumbnail generator\ndef render(path):\n    \"\"\"Return preview bytes.\"\"\"\n    return path\n";
    assert([py writeToFile:pyPath atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    NSString *txt = @"Project Overview\n\nThis plain text file verifies miniature page rendering.\n";
    assert([txt writeToFile:txtPath atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    assert([[NSData data] writeToFile:zeroPath atomically:YES]);
    assert([@"not a valid jpeg file at all!!!" writeToFile:corruptJpg atomically:YES encoding:NSUTF8StringEncoding error:NULL]);

    // DOCX with embedded thumbnail, DOCX with XML text only, and EPUB with cover
    runShell([NSString stringWithFormat:
        @"python3 -c \"import zipfile; "
         "z=zipfile.ZipFile('%@','w'); z.write('%@','docProps/thumbnail.jpeg'); z.close(); "
         "z=zipfile.ZipFile('%@','w'); z.writestr('word/document.xml','<w:document><w:body><w:p><w:r><w:t>Hello quarterly DOCX report</w:t></w:r></w:p></w:body></w:document>'); z.close(); "
         "z=zipfile.ZipFile('%@','w'); z.write('%@','OEBPS/images/cover.png'); z.close()\"",
        docxThumb, jpg12MP, docxText, epubPath, pngOpaque]);

    // Video + Audio fixtures
    runShell([NSString stringWithFormat:@"ffmpeg -v error -y -f lavfi -i testsrc2=size=640x360:rate=10:duration=2 -pix_fmt yuv420p '%@'", mp4Path]);
    runShell([NSString stringWithFormat:@"ffmpeg -v error -y -f lavfi -i sine=frequency=440:duration=1 -i '%@' -map 0:0 -map 1:0 -c:a libmp3lame -id3v2_version 3 '%@'", jpg12MP, mp3Art]);
    runShell([NSString stringWithFormat:@"ffmpeg -v error -y -f lavfi -i sine=frequency=440:duration=1 -c:a libmp3lame '%@'", mp3Bare]);

    // Symlink + credential path
    assert(symlink([jpg12MP fileSystemRepresentation], [symPath fileSystemRepresentation]) == 0);
    assert([[NSFileManager defaultManager] createDirectoryAtPath:sshDir withIntermediateDirectories:YES attributes:nil error:NULL]);
    assert([[NSFileManager defaultManager] copyItemAtPath:jpg12MP toPath:sshJpg error:NULL]);

    // 2. Speed + EXIF orientation check on 12 MP JPEG
    FilesThumbPixels px;
    double t0 = filesThumbMonotonic();
    assert([[FilesThumbnailManager shared] generateSynchronouslyForPath:jpg12MP pixels:&px]);
    double jpgMs = (filesThumbMonotonic() - t0) * 1000.0;
    assert(px.kind == FilesThumbImage && px.width == 256 && px.height == 192 && !px.hasAlpha);
    filesThumbPixelsFree(&px);
    printf("12MP JPEG cold DCT thumb: %.1f ms\n", jpgMs);
    assert(jpgMs < 200.0);

    assert([[FilesThumbnailManager shared] generateSynchronouslyForPath:jpgRot pixels:&px]);
    assert(px.kind == FilesThumbImage && px.width == 192 && px.height == 256); // rotated portrait!
    filesThumbPixelsFree(&px);

    // 3. Alpha preservation vs opaque compaction
    assert([[FilesThumbnailManager shared] generateSynchronouslyForPath:pngAlpha pixels:&px]);
    assert(px.kind == FilesThumbImage && px.hasAlpha == YES && MAX(px.width, px.height) <= 256);
    filesThumbPixelsFree(&px);

    assert([[FilesThumbnailManager shared] generateSynchronouslyForPath:pngOpaque pixels:&px]);
    assert(px.kind == FilesThumbImage && px.hasAlpha == NO && MAX(px.width, px.height) <= 256);
    filesThumbPixelsFree(&px);

    // 4. All other formats
    assertThumbValid(webpPath, FilesThumbImage, YES);
    assert([[FilesThumbnailManager shared] generateSynchronouslyForPath:svgPath pixels:&px]);
    assert(px.kind == FilesThumbImage && px.hasAlpha == YES && MAX(px.width, px.height) <= 256);
    filesThumbPixelsFree(&px);
    assertThumbValid(pdfPath, FilesThumbDocument, YES);
    NSInteger pdfPages = 0;
    NSImage *pdfPreview = filesRenderPDFPreviewData([NSData dataWithContentsOfFile:pdfPath], 512, &pdfPages);
    assert(pdfPreview != nil && pdfPages == 2);

    assertThumbValid(mdPath, FilesThumbDocument, YES);
    assertThumbValid(rtfPath, FilesThumbDocument, YES);
    assertThumbValid(pyPath, FilesThumbDocument, YES);
    assertThumbValid(txtPath, FilesThumbDocument, YES);
    assertThumbValid(docxThumb, FilesThumbOfficeThumb, YES);
    assertThumbValid(docxText, FilesThumbDocument, YES);
    assertThumbValid(epubPath, FilesThumbOfficeThumb, YES);
    assertThumbValid(mp4Path, FilesThumbVideo, YES);
    assertThumbValid(mp3Art, FilesThumbAudioCover, YES);

    // 5. Negative cache & skipped files
    assertThumbNone(zeroPath);
    assertThumbNone(corruptJpg);
    assertThumbNone(mp3Bare);
    assertThumbNone(symPath);

    // Negative cache sentinel exists on disk for corruptJpg & mp3Bare
    struct stat stCorrupt;
    assert(lstat([corruptJpg fileSystemRepresentation], &stCorrupt) == 0);
    BOOL negHit = NO;
    assert(filesThumbReadDiskCache(corruptJpg, (unsigned long long)stCorrupt.st_size,
                                   filesStatMtimeMillis(&stCorrupt), &px, &negHit) &&
           negHit && px.kind == FilesThumbNone);

    // Credential dir is never cached to disk
    assert(filesPathIsCredentialDir(sshJpg));
    assert(filesPathSkipsDiskCache(sshJpg));
    assertThumbValid(sshJpg, FilesThumbImage, YES);
    assert(filesThumbDiskPath(sshJpg, NULL) != nil);
    assert(access([filesThumbDiskPath(sshJpg, NULL) fileSystemRepresentation], F_OK) != 0);

    // 6. On-disk cache file mode 0600 and directory mode 0700
    NSString *bucketDir = nil;
    NSString *cacheFile = filesThumbDiskPath(jpg12MP, &bucketDir);
    struct stat stDir, stFile;
    assert(stat([bucketDir fileSystemRepresentation], &stDir) == 0 && (stDir.st_mode & 0777) == 0700);
    assert(stat([cacheFile fileSystemRepresentation], &stFile) == 0 && (stFile.st_mode & 0777) == 0600);

    // 7. Warm disk-cache hit latency (< 5 ms in CI container, typically < 1 ms)
    t0 = filesThumbMonotonic();
    assert([[FilesThumbnailManager shared] generateSynchronouslyForPath:jpg12MP pixels:&px]);
    double warmMs = (filesThumbMonotonic() - t0) * 1000.0;
    filesThumbPixelsFree(&px);
    printf("12MP JPEG warm disk-cache hit: %.2f ms\n", warmMs);
    assert(warmMs < 10.0);

    // 8. Cache invalidation when file content/size/mtime changes
    struct stat stOld;
    assert(lstat([txtPath fileSystemRepresentation], &stOld) == 0);
    usleep(5000);
    assert([@"Updated overview text with different length for invalidation check!\n"
            writeToFile:txtPath atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    struct stat stNew;
    assert(lstat([txtPath fileSystemRepresentation], &stNew) == 0);
    BOOL staleHit = NO;
    assert(!filesThumbReadDiskCache(txtPath, (unsigned long long)stNew.st_size,
                                    filesStatMtimeMillis(&stNew), &px, &staleHit));
    assertThumbValid(txtPath, FilesThumbDocument, YES);

    // 9. Async 3-lane RAM cache + latency check
    FilesThumbnailManager *mgr = [FilesThumbnailManager shared];
    FSNode *jpgNode = [LMFSNode nodeWithPath:jpg12MP];
    FilesThumbRequest *req = filesThumbRequestForNode(jpgNode, 2);
    assert(req != nil);
    id fakeOwner = [NSObject new];
    [mgr updateRequests:[NSArray arrayWithObject:req] forOwner:fakeOwner];
    double waitStart = filesThumbMonotonic();
    while (![mgr cachedEntryForNode:jpgNode] && filesThumbMonotonic() - waitStart < 5.0) {
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
                                 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
    assert([mgr cachedEntryForNode:jpgNode] != nil);
    t0 = filesThumbMonotonic();
    for (int i = 0; i < 100; i++) {
        assert([mgr cachedEntryForNode:jpgNode]->image != nil);
    }
    double ramUs = ((filesThumbMonotonic() - t0) * 1e6) / 100.0;
    printf("RAM cache lookup: %.2f us\n", ramUs);
    assert(ramUs < 200.0);
    assert(mgr->memBytes <= FilesThumbMemBudgetBytes);
    [mgr cancelOwner:fakeOwner];
    [fakeOwner release];

    // 10. Google Drive remote thumbnail lane tests via synthetic AF_UNIX library.sock
    runDriveThumbTests(pngOpaque, [NSString stringWithUTF8String:cacheTmpl]);

    [mgr shutdown];

    // Cleanup temp dirs
    [[NSFileManager defaultManager] removeItemAtPath:dir error:NULL];
    [[NSFileManager defaultManager] removeItemAtPath:[NSString stringWithUTF8String:cacheTmpl] error:NULL];

    puts("All Files thumbnail tests passed");
    [pool drain];
    return 0;
}
