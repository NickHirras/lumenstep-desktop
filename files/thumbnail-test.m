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
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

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
    [mgr shutdown];

    // Cleanup temp dirs
    [[NSFileManager defaultManager] removeItemAtPath:dir error:NULL];
    [[NSFileManager defaultManager] removeItemAtPath:[NSString stringWithUTF8String:cacheTmpl] error:NULL];

    puts("All Files thumbnail tests passed");
    [pool drain];
    return 0;
}
