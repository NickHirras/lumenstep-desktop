// SPDX-License-Identifier: GPL-2.0-or-later
// Lumen Camera photo items, libexif EXIF parser, FIPS 180-4 SHA-256,
// and safe non-destructive atomic import engine.

#define _GNU_SOURCE
#import "LCModels.h"
#import "../kit/LumenFormats.h"
#include <errno.h>
#include <libexif/exif-data.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

// ============================================================================
// Self-contained FIPS 180-4 SHA-256 (avoids external OpenSSL dependency)
// ============================================================================

typedef struct {
    uint32_t state[8];
    uint64_t bitlen;
    uint8_t data[64];
    size_t datalen;
} LCSha256Ctx;

static const uint32_t kSha256K[64] = {
    0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,
    0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,
    0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,
    0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,
    0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,
    0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,
    0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,
    0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2
};

static inline uint32_t rotr32(uint32_t x, uint32_t n) { return (x >> n) | (x << (32 - n)); }

static void sha256Transform(LCSha256Ctx *ctx, const uint8_t block[64]) {
    uint32_t w[64];
    for (int i = 0; i < 16; i++) {
        w[i] = ((uint32_t)block[i*4] << 24) | ((uint32_t)block[i*4+1] << 16)
             | ((uint32_t)block[i*4+2] << 8) | (uint32_t)block[i*4+3];
    }
    for (int i = 16; i < 64; i++) {
        uint32_t s0 = rotr32(w[i-15], 7) ^ rotr32(w[i-15], 18) ^ (w[i-15] >> 3);
        uint32_t s1 = rotr32(w[i-2], 17) ^ rotr32(w[i-2], 19) ^ (w[i-2] >> 10);
        w[i] = w[i-16] + s0 + w[i-7] + s1;
    }
    uint32_t a=ctx->state[0], b=ctx->state[1], c=ctx->state[2], d=ctx->state[3];
    uint32_t e=ctx->state[4], f=ctx->state[5], g=ctx->state[6], h=ctx->state[7];
    for (int i = 0; i < 64; i++) {
        uint32_t S1 = rotr32(e, 6) ^ rotr32(e, 11) ^ rotr32(e, 25);
        uint32_t ch = (e & f) ^ ((~e) & g);
        uint32_t t1 = h + S1 + ch + kSha256K[i] + w[i];
        uint32_t S0 = rotr32(a, 2) ^ rotr32(a, 13) ^ rotr32(a, 22);
        uint32_t maj = (a & b) ^ (a & c) ^ (b & c);
        uint32_t t2 = S0 + maj;
        h = g; g = f; f = e; e = d + t1;
        d = c; c = b; b = a; a = t1 + t2;
    }
    ctx->state[0]+=a; ctx->state[1]+=b; ctx->state[2]+=c; ctx->state[3]+=d;
    ctx->state[4]+=e; ctx->state[5]+=f; ctx->state[6]+=g; ctx->state[7]+=h;
}

static void sha256Init(LCSha256Ctx *ctx) {
    ctx->datalen = 0; ctx->bitlen = 0;
    ctx->state[0]=0x6a09e667; ctx->state[1]=0xbb67ae85; ctx->state[2]=0x3c6ef372; ctx->state[3]=0xa54ff53a;
    ctx->state[4]=0x510e527f; ctx->state[5]=0x9b05688c; ctx->state[6]=0x1f83d9ab; ctx->state[7]=0x5be0cd19;
}

static void sha256Update(LCSha256Ctx *ctx, const uint8_t *buf, size_t len) {
    for (size_t i = 0; i < len; i++) {
        ctx->data[ctx->datalen++] = buf[i];
        if (ctx->datalen == 64) {
            sha256Transform(ctx, ctx->data);
            ctx->bitlen += 512;
            ctx->datalen = 0;
        }
    }
}

static void sha256Final(LCSha256Ctx *ctx, uint8_t out[32]) {
    size_t i = ctx->datalen;
    ctx->bitlen += ctx->datalen * 8;
    ctx->data[i++] = 0x80;
    if (i > 56) {
        while (i < 64) ctx->data[i++] = 0;
        sha256Transform(ctx, ctx->data);
        i = 0;
    }
    while (i < 56) ctx->data[i++] = 0;
    for (int j = 0; j < 8; j++) {
        ctx->data[63 - j] = (uint8_t)((ctx->bitlen >> (j * 8)) & 0xff);
    }
    sha256Transform(ctx, ctx->data);
    for (int j = 0; j < 8; j++) {
        out[j*4]   = (ctx->state[j] >> 24) & 0xff;
        out[j*4+1] = (ctx->state[j] >> 16) & 0xff;
        out[j*4+2] = (ctx->state[j] >> 8) & 0xff;
        out[j*4+3] = ctx->state[j] & 0xff;
    }
}

NSString *LCComputeFileSHA256(NSString *path) {
    if (![path length]) return nil;
    int fd = open([path fileSystemRepresentation], O_RDONLY|O_NOFOLLOW|O_NONBLOCK);
    if (fd < 0) return nil;
    struct stat st;
    if (fstat(fd,&st) || !S_ISREG(st.st_mode)) { close(fd); return nil; }
    FILE *fp = fdopen(fd,"rb");
    if (!fp) { close(fd); return nil; }
    LCSha256Ctx ctx;
    sha256Init(&ctx);
    uint8_t buf[16384];
    size_t n;
    while ((n = fread(buf, 1, sizeof(buf), fp)) > 0) {
        if ([[NSThread currentThread] isCancelled]) break;
        sha256Update(&ctx, buf, n);
    }
    BOOL complete = feof(fp) && !ferror(fp);
    fclose(fp);
    if (!complete) return nil;
    uint8_t digest[32];
    sha256Final(&ctx, digest);
    char hex[65];
    for (int i = 0; i < 32; i++) sprintf(hex + i * 2, "%02x", digest[i]);
    hex[64] = '\0';
    return [NSString stringWithUTF8String:hex];
}

// ============================================================================
// EXIF & Dimension Helpers
// ============================================================================

static NSString *exifString(ExifData *ed, ExifIfd ifd, ExifTag tag) {
    if (!ed) return nil;
    ExifEntry *e = exif_content_get_entry(ed->ifd[ifd], tag);
    if (!e) return nil;
    char buf[256];
    exif_entry_get_value(e, buf, sizeof(buf));
    buf[sizeof(buf) - 1] = '\0';
    NSString *s = [NSString stringWithUTF8String:buf];
    s = [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return [s length] ? s : nil;
}

static BOOL readImageDimensions(NSString *path, NSInteger *wOut, NSInteger *hOut) {
    FILE *fp = fopen([path fileSystemRepresentation], "rb");
    if (!fp) return NO;
    unsigned char hdr[24];
    size_t n = fread(hdr, 1, sizeof(hdr), fp);
    if (n >= 24 && hdr[0] == 0x89 && hdr[1] == 'P' && hdr[2] == 'N' && hdr[3] == 'G') {
        *wOut = (hdr[16] << 24) | (hdr[17] << 16) | (hdr[18] << 8) | hdr[19];
        *hOut = (hdr[20] << 24) | (hdr[21] << 16) | (hdr[22] << 8) | hdr[23];
        fclose(fp);
        return YES;
    }
    if (n >= 2 && hdr[0] == 0xFF && hdr[1] == 0xD8) {
        // Scan JPEG markers for SOF0..SOF3
        fseek(fp, 2, SEEK_SET);
        while (!feof(fp)) {
            int b = fgetc(fp);
            if (b != 0xFF) break;
            int marker = fgetc(fp);
            while (marker == 0xFF) marker = fgetc(fp);
            if (marker == EOF || marker == 0xD9 || marker == 0xDA) break;
            int lenHi = fgetc(fp), lenLo = fgetc(fp);
            if (lenHi == EOF || lenLo == EOF) break;
            int segLen = (lenHi << 8) | lenLo;
            if (segLen < 2) break;
            if ((marker >= 0xC0 && marker <= 0xC3) || (marker >= 0xC5 && marker <= 0xC7)
                || (marker >= 0xC9 && marker <= 0xCB) || (marker >= 0xCD && marker <= 0xCF)) {
                unsigned char sof[5];
                if (fread(sof, 1, 5, fp) == 5) {
                    *hOut = (sof[1] << 8) | sof[2];
                    *wOut = (sof[3] << 8) | sof[4];
                    fclose(fp);
                    return YES;
                }
                break;
            }
            fseek(fp, segLen - 2, SEEK_CUR);
        }
    }
    fclose(fp);
    return NO;
}

static NSString *formatFromPath(NSString *path) {
    NSString *ext = [[path pathExtension] lowercaseString];
    if ([ext isEqualToString:@"jpg"] || [ext isEqualToString:@"jpeg"]) return @"JPEG";
    if ([ext isEqualToString:@"png"]) return @"PNG";
    if ([ext isEqualToString:@"tif"] || [ext isEqualToString:@"tiff"]) return @"TIFF";
    if ([ext isEqualToString:@"bmp"]) return @"BMP";
    if ([ext isEqualToString:@"gif"]) return @"GIF";
    return [[ext uppercaseString] length] ? [ext uppercaseString] : @"IMAGE";
}

// ============================================================================
// LCPhotoItem
// ============================================================================

@implementation LCPhotoItem

+ (BOOL)isSupportedImagePath:(NSString *)path {
    NSString *ext = [[path pathExtension] lowercaseString];
    static NSSet *exts = nil;
    if (!exts) {
        exts = [[NSSet alloc] initWithObjects:@"jpg", @"jpeg", @"png", @"tif", @"tiff", @"bmp", @"gif", nil];
    }
    return [exts containsObject:ext];
}

+ (LCPhotoItem *)itemFromLocalFile:(NSString *)path relativeTo:(NSString *)root kind:(LCSourceKind)kind {
    LCPhotoItem *it = [[[LCPhotoItem alloc] init] autorelease];
    it->sourcePath = [[path stringByStandardizingPath] copy];
    it->filename = [[path lastPathComponent] copy];
    NSString *parent = [it->sourcePath stringByDeletingLastPathComponent];
    NSString *stdRoot = [root stringByStandardizingPath];
    if ([stdRoot length] && [parent hasPrefix:stdRoot] && [parent length] > [stdRoot length]) {
        NSString *rel = [parent substringFromIndex:[stdRoot length]];
        if ([rel hasPrefix:@"/"]) rel = [rel substringFromIndex:1];
        it->relativeFolder = [rel copy];
    } else {
        it->relativeFolder = [[parent lastPathComponent] copy];
    }
    it->sourceRoot = [[stdRoot stringByResolvingSymlinksInPath] copy];
    it->itemId = [it->sourcePath copy];
    it->sourceKind = kind;
    it->format = [formatFromPath(it->sourcePath) copy];
    [it loadMetadataAndHash];
    return it;
}

+ (LCPhotoItem *)itemFromGPhotoCamera:(LCDigitalCamera *)camera file:(LCDigitalCameraFile *)file {
    LCPhotoItem *it = [[[LCPhotoItem alloc] init] autorelease];
    it->gphotoCamera = [camera retain];
    it->gphotoFile = [file retain];
    it->filename = [[file filename] copy];
    it->relativeFolder = [[file folder] copy];
    it->itemId = [[NSString stringWithFormat:@"gp://%@%@/%@",
        [camera portName], [file folder], [file filename]] copy];
    it->sourceKind = LCSourceKindGPhoto;
    it->fileSize = [file fileSize];
    it->format = [formatFromPath(it->filename) copy];
    it->cameraModel = [[camera name] copy];
    it->captureDateDisplay = [@"On USB Camera" copy];
    it->captureDateDay = [@"Undated" copy];
    return it;
}

- (void)dealloc {
    [itemId release]; [sourceRoot release];
    [filename release];
    [relativeFolder release];
    [sourcePath release];
    [gphotoCamera release];
    [gphotoFile release];
    [format release];
    [sha256 release];
    [captureDateDisplay release];
    [captureDateDay release];
    [cameraMake release];
    [cameraModel release];
    [lensModel release];
    [exposureTime release];
    [aperture release];
    [isoSpeed release];
    [focalLength release];
    [caption release];
    [importedPath release];
    [cachedThumbnail release];
    [super dealloc];
}

- (void)loadMetadataAndHash {
    if (![sourcePath length]) return;
    struct stat st;
    if (stat([sourcePath fileSystemRepresentation], &st) == 0) {
        fileSize = (unsigned long long)st.st_size;
        struct tm tmv;
        localtime_r(&st.st_mtime, &tmv);
        char dbuf[32], daybuf[16];
        strftime(dbuf, sizeof(dbuf), "%Y-%m-%d %H:%M", &tmv);
        strftime(daybuf, sizeof(daybuf), "%Y-%m-%d", &tmv);
        [captureDateDisplay release]; captureDateDisplay = [[NSString stringWithUTF8String:dbuf] copy];
        [captureDateDay release]; captureDateDay = [[NSString stringWithUTF8String:daybuf] copy];
    }

    readImageDimensions(sourcePath, &pixelWidth, &pixelHeight);
    [sha256 release];
    sha256 = [LCComputeFileSHA256(sourcePath) copy];

    ExifData *ed = exif_data_new_from_file([sourcePath fileSystemRepresentation]);
    if (ed) {
        NSString *mk = exifString(ed, EXIF_IFD_0, EXIF_TAG_MAKE);
        NSString *md = exifString(ed, EXIF_IFD_0, EXIF_TAG_MODEL);
        NSString *cap = exifString(ed, EXIF_IFD_0, EXIF_TAG_IMAGE_DESCRIPTION);
        NSString *dt = exifString(ed, EXIF_IFD_EXIF, EXIF_TAG_DATE_TIME_ORIGINAL)
                    ?: exifString(ed, EXIF_IFD_0, EXIF_TAG_DATE_TIME);
        NSString *exp = exifString(ed, EXIF_IFD_EXIF, EXIF_TAG_EXPOSURE_TIME);
        NSString *fn = exifString(ed, EXIF_IFD_EXIF, EXIF_TAG_FNUMBER);
        NSString *iso = exifString(ed, EXIF_IFD_EXIF, EXIF_TAG_ISO_SPEED_RATINGS);
        NSString *fl = exifString(ed, EXIF_IFD_EXIF, EXIF_TAG_FOCAL_LENGTH);
        NSString *lens = exifString(ed, EXIF_IFD_EXIF, 0xA434); // EXIF_TAG_LENS_MODEL

        if (mk) { [cameraMake release]; cameraMake = [mk copy]; }
        if (md) { [cameraModel release]; cameraModel = [md copy]; }
        if (cap) { [caption release]; caption = [cap copy]; }
        if (lens) { [lensModel release]; lensModel = [lens copy]; }
        if (exp) {
            exp = [exp stringByReplacingOccurrencesOfString:@" sec." withString:@" s"];
            [exposureTime release]; exposureTime = [exp copy];
        }
        if (fn) { [aperture release]; aperture = [fn copy]; }
        if (iso) {
            [isoSpeed release];
            isoSpeed = [[NSString stringWithFormat:@"ISO %@", iso] copy];
        }
        if (fl) { [focalLength release]; focalLength = [fl copy]; }

        if ([dt length] >= 10) {
            // Convert "YYYY:MM:DD HH:MM:SS" -> "YYYY-MM-DD HH:MM"
            NSString *day = [[dt substringToIndex:10] stringByReplacingOccurrencesOfString:@":" withString:@"-"];
            if ([day rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:@"0123456789-"] invertedSet]].location != NSNotFound)
                day = @"Undated";
            NSString *hm = ([dt length] >= 16) ? [dt substringWithRange:NSMakeRange(11, 5)] : @"00:00";
            [captureDateDay release]; captureDateDay = [day copy];
            [captureDateDisplay release];
            captureDateDisplay = [[NSString stringWithFormat:@"%@ %@", day, hm] copy];
        }
        exif_data_unref(ed);
    }
}

- (NSImage *)thumbnailImage {
    if (cachedThumbnail) return cachedThumbnail;
    NSImage *full = nil;
    if (sourceKind == LCSourceKindGPhoto && gphotoCamera && gphotoFile) {
        NSData *data = [gphotoCamera previewDataForFile:gphotoFile];
        if (data) full = [[[NSImage alloc] initWithData:data] autorelease];
    } else if ([sourcePath length]) {
        full = [[[NSImage alloc] initWithContentsOfFile:sourcePath] autorelease];
    }
    if (!full) return nil;

    // Create a crisp downscaled thumbnail (320x214 max) for smooth scrolling
    NSSize orig = [full size];
    if (orig.width <= 0 || orig.height <= 0) {
        cachedThumbnail = [full retain];
        return cachedThumbnail;
    }
    CGFloat maxW = 320.0, maxH = 220.0;
    CGFloat scale = MIN(maxW / orig.width, maxH / orig.height);
    if (scale >= 1.0) {
        cachedThumbnail = [full retain];
        return cachedThumbnail;
    }
    NSSize thumbSz = NSMakeSize(floor(orig.width * scale), floor(orig.height * scale));
    NSImage *thumb = [[NSImage alloc] initWithSize:thumbSz];
    [thumb lockFocus];
    [[NSGraphicsContext currentContext] setImageInterpolation:NSImageInterpolationHigh];
    [full drawInRect:NSMakeRect(0, 0, thumbSz.width, thumbSz.height)
            fromRect:NSZeroRect
           operation:NSCompositeCopy
            fraction:1.0];
    [thumb unlockFocus];
    cachedThumbnail = thumb;
    return cachedThumbnail;
}

- (NSImage *)fullPreviewImage {
    if (sourceKind == LCSourceKindGPhoto && gphotoCamera && gphotoFile) {
        NSData *data = [gphotoCamera previewDataForFile:gphotoFile];
        if (data) return [[[NSImage alloc] initWithData:data] autorelease];
    }
    if ([sourcePath length]) {
        return [[[NSImage alloc] initWithContentsOfFile:sourcePath] autorelease];
    }
    return [self thumbnailImage];
}

- (NSString *)formattedFileSize {
    if (fileSize >= 1024ULL * 1024ULL) {
        return [NSString stringWithFormat:@"%@ MB", LMFormatNumber((double)fileSize / (1024.0 * 1024.0), 2)];
    }
    if (fileSize >= 1024ULL) {
        return [NSString stringWithFormat:@"%@ KB", LMFormatNumber((double)fileSize / 1024.0, 0)];
    }
    return [NSString stringWithFormat:@"%@ B", LMFormatInteger((long long)fileSize)];
}

- (NSString *)shortHash {
    return ([sha256 length] >= 12) ? [sha256 substringToIndex:12] : (sha256 ?: @"—");
}

- (NSString *)cameraDisplayName {
    if ([cameraMake length] && [cameraModel length]) {
        if ([[cameraModel lowercaseString] hasPrefix:[cameraMake lowercaseString]]) return cameraModel;
        return [NSString stringWithFormat:@"%@ %@", cameraMake, cameraModel];
    }
    if ([cameraModel length]) return cameraModel;
    if ([cameraMake length]) return cameraMake;
    return @"Digital Image";
}

- (NSString *)itemId { return itemId; }
- (NSString *)filename { return filename; }
- (NSString *)relativeFolder { return relativeFolder; }
- (NSString *)sourcePath { return sourcePath; }
- (LCDigitalCamera *)gphotoCamera { return gphotoCamera; }
- (LCDigitalCameraFile *)gphotoFile { return gphotoFile; }
- (LCSourceKind)sourceKind { return sourceKind; }
- (unsigned long long)fileSize { return fileSize; }
- (NSInteger)pixelWidth { return pixelWidth; }
- (NSInteger)pixelHeight { return pixelHeight; }
- (NSString *)format { return format; }
- (NSString *)sha256 { return sha256; }
- (NSString *)captureDateDisplay { return captureDateDisplay; }
- (NSString *)captureDateDay { return captureDateDay; }
- (NSString *)cameraMake { return cameraMake; }
- (NSString *)cameraModel { return cameraModel; }
- (NSString *)lensModel { return lensModel; }
- (NSString *)exposureTime { return exposureTime; }
- (NSString *)aperture { return aperture; }
- (NSString *)isoSpeed { return isoSpeed; }
- (NSString *)focalLength { return focalLength; }
- (NSString *)caption { return caption; }
- (NSString *)sourceRoot { return sourceRoot; }
- (BOOL)isImported { return imported; }
- (void)setImported:(BOOL)flag { imported = flag; }
- (NSString *)importedPath { return importedPath; }
- (void)setImportedPath:(NSString *)path { [path retain]; [importedPath release]; importedPath = [path copy]; [path release]; }
@end

// ============================================================================
// LCPhotoSource
// ============================================================================

@implementation LCPhotoSource

- (id)initFolderSourceNamed:(NSString *)aName path:(NSString *)aPath kind:(LCSourceKind)aKind {
    self = [super init];
    if (!self) return nil;
    rootPath = [[aPath stringByStandardizingPath] copy];
    sourceId = aKind==LCSourceKindImported ? [@"library" copy] : [rootPath copy];
    name = [aName copy];
    subtitle = [(aKind == LCSourceKindImported ? @"Your imported photos" : @"Card or folder") copy];
    kind = aKind;
    items = [[NSMutableArray alloc] init];
    return self;
}

- (id)initGPhotoSourceWithCamera:(LCDigitalCamera *)camera {
    self = [super init];
    if (!self) return nil;
    gphotoCamera = [camera retain];
    sourceId = [[NSString stringWithFormat:@"gp://%@", [camera portName]] copy];
    name = [[camera name] copy];
    subtitle = [[camera portName] copy];
    kind = LCSourceKindGPhoto;
    items = [[NSMutableArray alloc] init];
    return self;
}

- (void)dealloc {
    [sourceId release];
    [name release];
    [subtitle release];
    [rootPath release];
    [gphotoCamera release];
    [items release];
    [super dealloc];
}

- (NSString *)sourceId { return sourceId; }
- (NSString *)name { return name; }
- (NSString *)subtitle { return subtitle; }
- (NSString *)rootPath { return rootPath; }
- (LCSourceKind)kind { return kind; }
- (LCDigitalCamera *)gphotoCamera { return gphotoCamera; }
- (NSMutableArray *)items { return items; }

- (NSUInteger)reloadItems {
    return [self reloadItemsWithProgressTarget:nil];
}

- (NSUInteger)reloadItemsWithProgressTarget:(id)target {
    NSMutableArray *loaded = [NSMutableArray array];
    if (kind == LCSourceKindGPhoto && gphotoCamera) {
        if (target) {
            [target performSelectorOnMainThread:@selector(scanProgress:)
                withObject:[NSArray arrayWithObjects:[NSNumber numberWithUnsignedInteger:0],
                            [NSNumber numberWithUnsignedInteger:0], name ?: @"Camera", nil]
                waitUntilDone:NO];
        }
        NSArray *remote = [gphotoCamera availableFiles];
        NSMutableArray *eligible = [NSMutableArray array];
        for (LCDigitalCameraFile *f in remote) {
            if ([LCPhotoItem isSupportedImagePath:[f filename]]) [eligible addObject:f];
        }
        NSUInteger total = [eligible count], idx = 0;
        for (LCDigitalCameraFile *f in eligible) {
            if ([[NSThread currentThread] isCancelled]) break;
            [loaded addObject:[LCPhotoItem itemFromGPhotoCamera:gphotoCamera file:f]];
            idx++;
            if (target) {
                [target performSelectorOnMainThread:@selector(scanProgress:)
                    withObject:[NSArray arrayWithObjects:[NSNumber numberWithUnsignedInteger:idx],
                                [NSNumber numberWithUnsignedInteger:total], name ?: @"Camera", nil]
                    waitUntilDone:NO];
            }
        }
        if ([NSThread isMainThread]) {
            [items setArray:loaded];
        } else {
            @synchronized (self) { [items setArray:loaded]; }
        }
        return [loaded count];
    }

    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL isDir = NO;
    if (![rootPath length] || ![fm fileExistsAtPath:rootPath isDirectory:&isDir] || !isDir) {
        [items removeAllObjects];
        return 0;
    }

    if (target) {
        [target performSelectorOnMainThread:@selector(scanProgress:)
            withObject:[NSArray arrayWithObjects:[NSNumber numberWithUnsignedInteger:0],
                        [NSNumber numberWithUnsignedInteger:0], name ?: @"Source", nil]
            waitUntilDone:NO];
    }

    NSDirectoryEnumerator *en = [fm enumeratorAtPath:rootPath];
    NSMutableArray *paths = [NSMutableArray array];
    NSString *rel;
    while ((rel = [en nextObject]) != nil) {
        if ([[NSThread currentThread] isCancelled]) break;
        if ([[rel lastPathComponent] hasPrefix:@"."]) continue;
        NSString *full = [rootPath stringByAppendingPathComponent:rel];
        struct stat st;
        if (lstat([full fileSystemRepresentation],&st) || !S_ISREG(st.st_mode)) continue;
        if ([LCPhotoItem isSupportedImagePath:full]) {
            [paths addObject:full];
        }
    }
    [paths sortUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
    NSUInteger total = [paths count], idx = 0;
    if (target && total > 0) {
        [target performSelectorOnMainThread:@selector(scanProgress:)
            withObject:[NSArray arrayWithObjects:[NSNumber numberWithUnsignedInteger:0],
                        [NSNumber numberWithUnsignedInteger:total], name ?: @"Source", nil]
            waitUntilDone:NO];
    }
    for (NSString *p in paths) {
        if ([[NSThread currentThread] isCancelled]) break;
        NSAutoreleasePool *inner = [NSAutoreleasePool new];
        LCPhotoItem *it = [LCPhotoItem itemFromLocalFile:p relativeTo:rootPath kind:kind];
        if (it) [loaded addObject:it];
        [inner drain];
        idx++;
        if (target) {
            [target performSelectorOnMainThread:@selector(scanProgress:)
                withObject:[NSArray arrayWithObjects:[NSNumber numberWithUnsignedInteger:idx],
                            [NSNumber numberWithUnsignedInteger:total], name ?: @"Source", nil]
                waitUntilDone:NO];
        }
    }
    if ([NSThread isMainThread]) {
        [items setArray:loaded];
    } else {
        @synchronized (self) { [items setArray:loaded]; }
    }
    return [loaded count];
}
@end

// ============================================================================
// LCImportResult & LCImportEngine (Safe Non-Destructive Atomic Import)
// ============================================================================

@implementation LCImportResult
- (id)init {
    self = [super init];
    if (!self) return nil;
    importedPaths = [[NSMutableArray alloc] init];
    return self;
}
- (void)dealloc {
    [failedItems release]; [canceledItems release]; [details release]; [pathsByID release];
    [importedPaths release];
    [super dealloc];
}
- (NSUInteger)importedCount { return importedCount; }
- (NSUInteger)skippedDuplicates { return skippedDuplicates; }
- (NSUInteger)failedCount { return failedCount; }
- (NSArray *)importedPaths { return importedPaths; }
- (NSString *)summaryMessage {
    return [NSString stringWithFormat:@"%lu copied · %lu duplicates · %lu failed · %lu canceled",
        (unsigned long)importedCount,(unsigned long)skippedDuplicates,(unsigned long)failedCount,(unsigned long)canceledCount];
}
- (void)retainCompletedFrom:(LCImportResult *)previous {
    // A retry replaces only the failed rows. Canceled items still need
    // separate consent and completed items are never submitted again.
    importedCount += previous->importedCount;
    skippedDuplicates += previous->skippedDuplicates;
    [importedPaths addObjectsFromArray:previous->importedPaths];
    [pathsByID addEntriesFromDictionary:previous->pathsByID];
    NSUInteger start = previous->failedCount + previous->canceledCount;
    [details addObjectsFromArray:[previous->details subarrayWithRange:NSMakeRange(start,[previous->details count]-start)]];
    if (previous->failedCount) {
        for (LCPhotoItem *it in previous->canceledItems) {
            [canceledItems addObject:it];
            [details insertObject:[NSString stringWithFormat:@"%@ — Canceled",[it filename]] atIndex:failedCount];
            canceledCount++;
        }
    }
}
@end

@implementation LCImportEngine

- (id)initWithDestination:(NSString *)destDir dataDirectory:(NSString *)dataDir {
    self = [super init];
    if (!self) return nil;
    destinationDirectory = [[destDir stringByStandardizingPath] copy];
    importedByHash = [[NSMutableDictionary alloc] init];
    organizeByDate = YES;
    skipDuplicates = YES;

    if ([dataDir length]) {
        [[NSFileManager defaultManager] createDirectoryAtPath:dataDir
                                  withIntermediateDirectories:YES
                                                   attributes:nil
                                                        error:NULL];
        manifestPath = [[dataDir stringByAppendingPathComponent:@"import-manifest.plist"] copy];
    }
    [self refreshImportedIndex];
    return self;
}

- (void)dealloc {
    [destinationDirectory release];
    [readOnlyRoots release];
    [manifestPath release];
    [importedByHash release];
    [super dealloc];
}

- (NSString *)destinationDirectory { return destinationDirectory; }
- (void)setDestinationDirectory:(NSString *)destDir {
    NSString *next = [[destDir stringByStandardizingPath] copy];
    [destinationDirectory release];
    destinationDirectory = next;
    [self refreshImportedIndex];
}
- (BOOL)organizeByDate { return organizeByDate; }
- (void)setOrganizeByDate:(BOOL)flag { organizeByDate = flag; }
- (BOOL)skipDuplicates { return skipDuplicates; }
- (void)setSkipDuplicates:(BOOL)flag { skipDuplicates = flag; }

- (void)saveManifest {
    if ([manifestPath length] && [self canWriteTo:manifestPath]) {
        [importedByHash writeToFile:manifestPath atomically:YES];
    }
}

- (void)refreshImportedIndex {
    [importedByHash removeAllObjects];
    NSFileManager *fm = [NSFileManager defaultManager];

    // A manifest is only a cache. Rebuild from the chosen destination so
    // deleted, changed or previously selected copies cannot suppress imports.
    BOOL isDir = NO;
    if ([destinationDirectory length] && [fm fileExistsAtPath:destinationDirectory isDirectory:&isDir] && isDir) {
        NSDirectoryEnumerator *en = [fm enumeratorAtPath:destinationDirectory];
        NSString *rel;
        while ((rel = [en nextObject]) != nil) {
            if ([[rel lastPathComponent] hasPrefix:@"."]) continue;
            NSString *full = [destinationDirectory stringByAppendingPathComponent:rel];
            BOOL sub = NO;
            if (![fm fileExistsAtPath:full isDirectory:&sub] || sub) continue;
            if (![LCPhotoItem isSupportedImagePath:full]) continue;
            NSString *h = LCComputeFileSHA256(full);
            if ([h length] && ![importedByHash objectForKey:h]) {
                [importedByHash setObject:full forKey:h];
            }
        }
    }
}

- (void)annotateItemsWithImportStatus:(NSArray *)items {
    for (LCPhotoItem *it in items) {
        NSString *h = [it sha256];
        NSString *existing = [h length] ? [importedByHash objectForKey:h] : nil;
        if (existing && [[NSFileManager defaultManager] fileExistsAtPath:existing]) {
            [it setImported:YES];
            [it setImportedPath:existing];
        } else {
            [it setImported:NO];
            [it setImportedPath:nil];
        }
    }
}

- (void)setReadOnlyRoots:(NSArray *)roots {
    [readOnlyRoots release];
    readOnlyRoots = [roots copy];
}

static BOOL within(NSString *path, NSString *root) {
    return [root length] && ([root isEqual:@"/"] || [path isEqual:root] ||
        [path hasPrefix:[root stringByAppendingString:@"/"]]);
}

- (BOOL)canWriteTo:(NSString *)path {
    if (![path isAbsolutePath]) return NO;
    NSString *resolved = [path stringByResolvingSymlinksInPath];
    for (NSString *root in readOnlyRoots)
        if (within(resolved,[root stringByResolvingSymlinksInPath])) return NO;
    return YES;
}

// Keep a single open directory across staging, publication and cleanup.
// Neither camera filenames nor EXIF fields may select a different directory.
- (NSString *)copyItem:(LCPhotoItem *)item duplicate:(BOOL *)duplicate reason:(NSString **)reason {
    NSString *name = [item filename];
    NSString *dir = destinationDirectory;
    if (organizeByDate) dir = [dir stringByAppendingPathComponent:[item captureDateDay] ?: @"Undated"];
    *reason = @"Choose a folder that is not on the camera or card.";
    if (![self canWriteTo:destinationDirectory] || ![self canWriteTo:dir] ||
        within([destinationDirectory stringByResolvingSymlinksInPath],[item sourceRoot]) ||
        within([dir stringByResolvingSymlinksInPath],[item sourceRoot])) return nil;
    *reason = @"This file’s name can’t be used for a photo.";
    if (![name length] || [name hasPrefix:@"."] || ![name isEqual:[name lastPathComponent]] || ![LCPhotoItem isSupportedImagePath:name]) return nil;
    *reason = @"The folder you import to can’t be opened. Choose another one.";
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm createDirectoryAtPath:destinationDirectory withIntermediateDirectories:YES attributes:nil error:NULL]) return nil;
    int folder = open([destinationDirectory fileSystemRepresentation],O_DIRECTORY|O_RDONLY);
    if (folder < 0) return nil;
    if (organizeByDate) {
        const char *day = [[dir lastPathComponent] fileSystemRepresentation];
        mkdirat(folder,day,0700);
        int sub = openat(folder,day,O_DIRECTORY|O_RDONLY|O_NOFOLLOW);
        close(folder);
        if (sub < 0) return nil;
        folder = sub;
    }
    NSString *temp = [@".camera-" stringByAppendingString:[[NSUUID UUID] UUIDString]];
    const char *stage = [temp fileSystemRepresentation];
    int out = openat(folder,stage,O_CREAT|O_EXCL|O_WRONLY,0600);
    if (out < 0) { close(folder); return nil; }

    NSString *path = nil;
    NSData *bytes = nil;
    int input = -1;
    BOOL device = [item sourceKind]==LCSourceKindGPhoto;
    NSThread *thread = [NSThread currentThread];
    *reason = @"The photo can’t be read. Reconnect the camera or card, then try again.";
    if (device) {
        bytes = [[item gphotoCamera] originalDataForFile:[item gphotoFile]];
        if (![bytes length] || ([item fileSize] && [item fileSize]!=[bytes length])) goto done;
    } else {
        if (![[item sha256] length]) goto done;
        input = open([[item sourcePath] fileSystemRepresentation],O_RDONLY|O_NOFOLLOW|O_NONBLOCK);
        struct stat st;
        if (input < 0 || fstat(input,&st) || !S_ISREG(st.st_mode)) goto done;
    }
    LCSha256Ctx ctx;
    sha256Init(&ctx);
    uint8_t buffer[65536];
    NSUInteger offset = 0;
    while (![thread isCancelled]) {
        ssize_t n;
        if (device) {
            n = MIN(sizeof(buffer),[bytes length]-offset);
            if (n) memcpy(buffer,(const uint8_t *)[bytes bytes]+offset,n);
        } else n = read(input,buffer,sizeof(buffer));
        if (n < 0) goto done;
        if (!n) break;
        sha256Update(&ctx,buffer,n);
        offset += n;
        for (ssize_t sent=0; sent<n;) {
            ssize_t k = write(out,buffer+sent,n-sent);
            if (k <= 0) { *reason = @"There is not enough free space. Make some room, then try again."; goto done; }
            sent += k;
        }
    }
    *reason = @"The copy was not finished. Check the free space, then try again.";
    if ([thread isCancelled] || fsync(out)) goto done;
    uint8_t digest[32];
    char hex[65];
    sha256Final(&ctx,digest);
    for (int i=0;i<32;i++) sprintf(hex+2*i,"%02x",digest[i]);
    NSString *hash = [NSString stringWithUTF8String:hex];
    *reason = @"The copy did not match the original, so it was not kept. Try again.";
    NSString *staged = [NSString stringWithFormat:@"/proc/self/fd/%d/%@",folder,temp];
    if ((!device && ![hash isEqual:[item sha256]]) || ![hash isEqual:LCComputeFileSHA256(staged)]) goto done;
    NSString *existing = [importedByHash objectForKey:hash];
    if (skipDuplicates && existing && [hash isEqual:LCComputeFileSHA256(existing)]) {
        *duplicate = YES;
        path = existing;
        goto done;
    }
    *reason = @"The copy can’t be saved in the folder you import to. Choose another one.";
    for (NSUInteger suffix=1; ![thread isCancelled]; suffix++) {
        NSString *candidate = suffix==1 ? name : [NSString stringWithFormat:@"%@_%lu.%@",
            [name stringByDeletingPathExtension],(unsigned long)suffix,[name pathExtension]];
        if (!renameat2(folder,stage,folder,[candidate fileSystemRepresentation],RENAME_NOREPLACE)) {
            path = [dir stringByAppendingPathComponent:candidate];
            [importedByHash setObject:path forKey:hash];
            fsync(folder);
            break;
        }
        if (errno != EEXIST) break;
    }
done:
    if (input>=0) close(input);
    close(out);
    if (!path || *duplicate) unlinkat(folder,stage,0);
    close(folder);
    return path;
}

- (LCImportResult *)importItems:(NSArray *)items {
    return [self importItems:items progressTarget:nil];
}

- (LCImportResult *)importItems:(NSArray *)items progressTarget:(id)target {
    LCImportResult *r = [[[LCImportResult alloc] init] autorelease];
    r->failedItems = [NSMutableArray new];
    r->canceledItems = [NSMutableArray new];
    r->pathsByID = [NSMutableDictionary new];
    r->details = [NSMutableArray new];
    for (LCPhotoItem *item in items) {
        NSAutoreleasePool *pool = [NSAutoreleasePool new];
        NSString *reason = nil;
        BOOL duplicate = NO;
        NSString *path = [[NSThread currentThread] isCancelled] ? nil :
            [self copyItem:item duplicate:&duplicate reason:&reason];
        if (path) {
            [r->pathsByID setObject:path forKey:[item itemId]];
            if (duplicate) r->skippedDuplicates++;
            else { r->importedCount++; [r->importedPaths addObject:path]; }
            reason = [NSString stringWithFormat:@"%@ · %@",duplicate ? @"Duplicate" : @"Copied",path];
        } else if ([[NSThread currentThread] isCancelled]) {
            [r->canceledItems addObject:item];
            r->canceledCount++;
            reason = @"Canceled";
        } else {
            [r->failedItems addObject:item];
            r->failedCount++;
        }
        [r->details insertObject:[NSString stringWithFormat:@"%@ — %@",[item filename],reason]
                         atIndex:path ? [r->details count] : 0];
        if (target && path)
            [target performSelectorOnMainThread:@selector(importProgress:)
                                     withObject:[NSNumber numberWithUnsignedInteger:r->importedCount + r->skippedDuplicates] waitUntilDone:NO];
        [pool drain];
    }
    [self saveManifest];
    return r;
}
@end

// ============================================================================
// LCPhotoText (recognized text and private drafts)
// ============================================================================

@implementation LCPhotoText
+ (LCPhotoText *)textFromHelperOutput:(NSData *)json {
    LCPhotoText *found = [[LCPhotoText new] autorelease];
    NSDictionary *reply = [json length] ? [NSJSONSerialization JSONObjectWithData:json options:0 error:NULL] : nil;
    if (![reply isKindOfClass:[NSDictionary class]]) reply = nil;
    if (![[reply objectForKey:@"ok"] boolValue]) {
        NSString *reason = [reply objectForKey:@"error"];
        found->error = [[reason isKindOfClass:[NSString class]] && [reason length] ? reason :
            @"Text recognition stopped unexpectedly" copy];
        return found;
    }
    NSString *text = [reply objectForKey:@"text"];
    if ([text isKindOfClass:[NSString class]])
        found->text = [[text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] copy];
    NSMutableArray *codes = [NSMutableArray array];
    id listed = [reply objectForKey:@"codes"];
    if ([listed isKindOfClass:[NSArray class]]) for (NSDictionary *code in listed) {
        if (![code isKindOfClass:[NSDictionary class]]) continue;
        NSString *type = [code objectForKey:@"type"], *data = [code objectForKey:@"data"];
        if ([type isKindOfClass:[NSString class]] && [data isKindOfClass:[NSString class]] && [data length])
            [codes addObject:[NSDictionary dictionaryWithObjectsAndKeys:type,@"type",data,@"data",nil]];
    }
    found->codes = [codes copy];
    found->truncated = [[reply objectForKey:@"truncated"] boolValue];
    found->staged = [[reply objectForKey:@"staged"] boolValue];
    return found;
}
- (void)dealloc { [text release]; [error release]; [codes release]; [super dealloc]; }
- (NSString *)text { return text ?: @""; }
- (NSArray *)codes { return codes ?: [NSArray array]; }
- (NSString *)error { return error; }
- (BOOL)isTruncated { return truncated; }
- (BOOL)isStaged { return staged; }
- (NSString *)joinedWithCodePrefix:(NSString *)prefix {
    NSMutableArray *parts = [NSMutableArray array], *lines = [NSMutableArray array];
    if ([text length]) [parts addObject:text];
    for (NSDictionary *code in codes)
        [lines addObject:[NSString stringWithFormat:@"%@%@: %@",prefix,[code objectForKey:@"type"],[code objectForKey:@"data"]]];
    if ([lines count]) [parts addObject:[lines componentsJoinedByString:@"\n"]];
    return [parts componentsJoinedByString:@"\n\n"];
}
- (NSString *)plainText { return [self joinedWithCodePrefix:@""]; }
- (NSString *)writeDraftForPhotoNamed:(NSString *)name error:(NSString **)reason {
    *reason = @"Could not save the draft. Check free space in your home folder.";
    const char *configured = getenv("XDG_STATE_HOME");
    NSString *state = configured && configured[0]=='/' ? [NSString stringWithUTF8String:configured] :
        [NSHomeDirectory() stringByAppendingPathComponent:@".local/state"];
    NSString *folder = [state stringByAppendingPathComponent:@"lumenstep/drafts"];
    [[NSFileManager defaultManager] createDirectoryAtPath:folder withIntermediateDirectories:YES
        attributes:[NSDictionary dictionaryWithObject:[NSNumber numberWithInt:0700] forKey:NSFilePosixPermissions] error:NULL];
    int dir = open([folder fileSystemRepresentation],O_DIRECTORY|O_RDONLY|O_NOFOLLOW|O_CLOEXEC);
    if (dir < 0) return nil;
    fchmod(dir,0700);

    NSDateFormatter *stamp = [[NSDateFormatter new] autorelease];
    [stamp setDateFormat:@"yyyyMMdd-HHmmss"];
    NSString *base = [@"photo-ocr-" stringByAppendingString:[stamp stringFromDate:[NSDate date]]], *file = nil;
    int fd = -1;
    for (int copy=1; copy<100; copy++) {
        file = [base stringByAppendingString:copy>1 ? [NSString stringWithFormat:@"-%d.md",copy] : @".md"];
        fd = openat(dir,[file fileSystemRepresentation],O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0600);
        if (fd >= 0 || errno != EEXIST) break;
    }
    if (fd < 0) { close(dir); return nil; }
    NSData *body = [[NSString stringWithFormat:@"# Text from %@\n\n%@\n",name,[self joinedWithCodePrefix:@"- "]]
        dataUsingEncoding:NSUTF8StringEncoding];
    const char *bytes = [body bytes];
    size_t left = [body length];
    while (left) {
        ssize_t wrote = write(fd,bytes,left);
        if (wrote < 0 && errno == EINTR) continue;
        if (wrote <= 0) break;
        bytes += wrote; left -= wrote;
    }
    BOOL saved = !fsync(fd) && !left;
    if (close(fd)) saved = NO;
    if (!saved) unlinkat(dir,[file fileSystemRepresentation],0);
    close(dir);
    return saved ? [folder stringByAppendingPathComponent:file] : nil;
}
@end
