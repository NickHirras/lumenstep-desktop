// SPDX-License-Identifier: GPL-2.0-or-later
#import "LPModels.h"
#import "../kit/LumenFormats.h"
#import "../kit/LumenInkCairo.h"
#import "../kit/LumenMotion.h"
#import "../kit/LumenPhoto.h"
#import "../kit/LumenWaiting.h"
#include <poppler.h>
#include <cairo.h>
#include <cairo-pdf.h>
#include <glib.h>
#include <math.h>
#include <string.h>
#include <stdlib.h>
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>
#include <libgen.h>
#include <sys/stat.h>

static NSString *const LPErrorDomain = @"org.lumenstep.preview";

// The most of a file that is kept in memory after reading it. A larger PDF is
// read from its path as pages are needed.
static const unsigned long long LPSourceInMemoryLimit = 512ULL * 1024 * 1024;

static NSError *LPMakeError(NSInteger code, NSString *msg) {
    return [NSError errorWithDomain:LPErrorDomain
                               code:code
                           userInfo:[NSDictionary dictionaryWithObject:(msg ?: @"Unknown error")
                                                                forKey:NSLocalizedDescriptionKey]];
}

static inline unsigned char clampByte(float v) {
    if (v <= 0.0f) return 0;
    if (v >= 255.0f) return 255;
    return (unsigned char)(v + 0.5f);
}

static void rgbFromHex(int hex, double *r, double *g, double *b) {
    *r = ((hex >> 16) & 255) / 255.0;
    *g = ((hex >> 8) & 255) / 255.0;
    *b = (hex & 255) / 255.0;
}

static int hexFromPopplerColor(const PopplerColor *c) {
    if (!c) return 0xf59e0b;
    int r = (int)((c->red / 65535.0) * 255.0 + 0.5);
    int g = (int)((c->green / 65535.0) * 255.0 + 0.5);
    int b = (int)((c->blue / 65535.0) * 255.0 + 0.5);
    if (r < 0) r = 0;
    if (r > 255) r = 255;
    if (g < 0) g = 0;
    if (g > 255) g = 255;
    if (b < 0) b = 0;
    if (b > 255) b = 255;
    return (r << 16) | (g << 8) | b;
}

static PopplerColor popplerColorFromHex(int hex) {
    PopplerColor c;
    c.red   = (guint16)(((hex >> 16) & 255) * 257);
    c.green = (guint16)(((hex >> 8) & 255) * 257);
    c.blue  = (guint16)((hex & 255) * 257);
    return c;
}

NSString *LPFileVersion(NSString *path) {
    struct stat st;
    if (stat([path fileSystemRepresentation], &st)) return errno == ENOENT ? @"missing" : nil;
    return [NSString stringWithFormat:@"%llu:%llu:%lld:%ld:%ld:%ld:%ld",
        (unsigned long long)st.st_dev, (unsigned long long)st.st_ino, (long long)st.st_size,
        st.st_mtim.tv_sec, st.st_mtim.tv_nsec, st.st_ctim.tv_sec, st.st_ctim.tv_nsec];
}

// --- Safe Atomic File Helpers ---

// Why a copy could not be saved, and what to do about it.
static NSError *LPSaveTrouble(NSInteger code, int err, NSString *destPath) {
    NSString *folder = LMWaitNameOf([[destPath stringByStandardizingPath] stringByDeletingLastPathComponent]);
    NSString *said = nil;
    switch (err) {
        case ENOSPC: case EDQUOT: case EFBIG:
            said = [NSString stringWithFormat:@"There is no room left in “%@”. Make room, or save the copy somewhere else.", folder]; break;
        case EACCES: case EPERM: case EROFS:
            said = [NSString stringWithFormat:@"You can’t save in “%@”. Choose another folder.", folder]; break;
        case ENAMETOOLONG: said = @"That name is too long. Choose a shorter one."; break;
        case ENOENT: case ENOTDIR: case ENODEV: case ENXIO: case EIO: case ESTALE: case ENOTCONN:
            said = [NSString stringWithFormat:@"“%@” can’t be reached any more. Connect its drive again, or save somewhere else.", folder]; break;
        default:
            said = [NSString stringWithFormat:@"The copy could not be saved in “%@”. Try again, or save it somewhere else.", folder];
    }
    return LPMakeError(code, said);
}

static NSString * const LPDamagedPDF = @"The PDF is damaged or incomplete. Try getting it again.";
static NSString * const LPDamagedPicture = @"The picture is damaged, or of a kind Preview doesn’t know.";
static NSString * const LPNotMade = @"The copy could not be made. The original is unchanged. Try again, or choose another format.";

BOOL LPValidateSafeOutputPath(NSString *destPath, NSError **outError) {
    if (![destPath length]) {
        if (outError) *outError = LPMakeError(100, @"Choose a name for the copy.");
        return NO;
    }
    NSString *expanded = [destPath stringByStandardizingPath];
    const char *cpath = [expanded fileSystemRepresentation];
    if (!cpath || !cpath[0]) {
        if (outError) *outError = LPMakeError(101, @"Choose another name for the copy.");
        return NO;
    }
    struct stat st;
    if (lstat(cpath, &st) == 0) {
        if (S_ISLNK(st.st_mode)) {
            if (outError) *outError = LPMakeError(102, @"That name belongs to a link to another file. Choose another name.");
            return NO;
        }
        if (S_ISDIR(st.st_mode)) {
            if (outError) *outError = LPMakeError(103, @"There is a folder with that name. Choose another name.");
            return NO;
        }
        if (!S_ISREG(st.st_mode) || st.st_nlink != 1) {
            if (outError) *outError = LPMakeError(104, @"That file can’t be replaced safely. Choose another name.");
            return NO;
        }
    } else if (errno != ENOENT) {
        if (outError) *outError = LPSaveTrouble(105, errno, expanded);
        return NO;
    }

    NSString *dir = [expanded stringByDeletingLastPathComponent];
    if (![dir length]) dir = @".";
    const char *cdir = [dir fileSystemRepresentation];
    struct stat dst;
    if (stat(cdir, &dst) != 0 || !S_ISDIR(dst.st_mode)) {
        if (outError) *outError = LPSaveTrouble(106, ENOENT, expanded);
        return NO;
    }
    if (access(cdir, W_OK | X_OK) != 0) {
        if (outError) *outError = LPSaveTrouble(107, EACCES, expanded);
        return NO;
    }
    return YES;
}

static BOOL LPCreateAtomicTempFile(NSString *destPath, NSString **outTmpPath, int *outFd, NSError **outError) {
    if (!LPValidateSafeOutputPath(destPath, outError)) return NO;
    NSString *expanded = [destPath stringByStandardizingPath];
    NSString *dir = [expanded stringByDeletingLastPathComponent];
    if (![dir length]) dir = @".";
    NSString *tmplStr = [dir stringByAppendingPathComponent:@".lumen-preview-tmp-XXXXXX"];
    const char *ctmpl = [tmplStr fileSystemRepresentation];
    char *buf = strdup(ctmpl);
    if (!buf) {
        if (outError) *outError = LPMakeError(108, @"There is not enough memory. Close something and try again.");
        return NO;
    }
    int fd = mkstemp(buf);
    if (fd < 0) {
        int err = errno;
        free(buf);
        if (outError) *outError = LPSaveTrouble(109, err, expanded);
        return NO;
    }
    *outTmpPath = [NSString stringWithUTF8String:buf];
    *outFd = fd;
    free(buf);
    return YES;
}

static void LPAbortAtomicTempFile(NSString *tmpPath, int fd) {
    if (fd >= 0) close(fd);
    if ([tmpPath length]) unlink([tmpPath fileSystemRepresentation]);
}

static BOOL LPCommitAtomicTempFile(NSString *tmpPath, int fd, NSString *destPath, NSError **outError) {
    NSString *expanded = [destPath stringByStandardizingPath];
    const char *ctmp = [tmpPath fileSystemRepresentation];
    const char *cdest = [expanded fileSystemRepresentation];

    // Re-check destination isn't a symlink right before rename
    struct stat destSt;
    mode_t targetMode = 0644;
    if (lstat(cdest, &destSt) == 0) {
        if (S_ISLNK(destSt.st_mode) || !S_ISREG(destSt.st_mode) || destSt.st_nlink != 1) {
            LPAbortAtomicTempFile(tmpPath, fd);
            if (outError) *outError = LPMakeError(110, @"That name now belongs to something else. Choose another name.");
            return NO;
        }
        targetMode = destSt.st_mode & 0777;
    } else if (errno == ENOENT) {
        targetMode = 0600;
    } else {
        LPAbortAtomicTempFile(tmpPath, fd);
        if (outError) *outError = LPSaveTrouble(110, errno, expanded);
        return NO;
    }
    int syncFd = fd >= 0 ? fd : open(ctmp, O_RDONLY | O_NOFOLLOW);
    struct stat temp;
    BOOL valid = syncFd >= 0 && !fstat(syncFd,&temp) && S_ISREG(temp.st_mode)
        && temp.st_nlink == 1 && temp.st_size > 0 && !fchmod(syncFd,targetMode) && !fsync(syncFd);
    if (syncFd >= 0 && close(syncFd)) valid = NO;
    if (!valid) {
        LPAbortAtomicTempFile(tmpPath,-1);
        if (outError) *outError = LPSaveTrouble(111, ENOSPC, expanded);
        return NO;
    }

    if (rename(ctmp, cdest) != 0) {
        int err = errno;
        unlink(ctmp);
        if (outError) *outError = LPSaveTrouble(112, err, expanded);
        return NO;
    }

    // Best-effort parent directory fsync
    NSString *dir = [expanded stringByDeletingLastPathComponent];
    int dfd = open([[dir length] ? dir : @"." fileSystemRepresentation], O_RDONLY | O_DIRECTORY);
    if (dfd >= 0) {
        fsync(dfd);
        close(dfd);
    }
    return YES;
}

BOOL LPWriteDataAtomically(NSData *data, NSString *destPath, NSError **outError) {
    if (![data length]) {
        if (outError) *outError = LPMakeError(113, LPNotMade);
        return NO;
    }
    NSString *tmpPath = nil;
    int fd = -1;
    if (!LPCreateAtomicTempFile(destPath, &tmpPath, &fd, outError)) return NO;

    const unsigned char *bytes = (const unsigned char *)[data bytes];
    NSUInteger total = [data length];
    NSUInteger written = 0;
    while (written < total) {
        ssize_t n = write(fd, bytes + written, total - written);
        if (n < 0) {
            if (errno == EINTR) continue;
            int err = errno;
            LPAbortAtomicTempFile(tmpPath, fd);
            if (outError) *outError = LPSaveTrouble(114, err, destPath);
            return NO;
        }
        written += (NSUInteger)n;
    }
    return LPCommitAtomicTempFile(tmpPath, fd, destPath, outError);
}

// --- LPAnnotation ---

@implementation LPAnnotation

+ (LPAnnotation *)annotationWithTool:(LPAnnotationTool)t page:(NSUInteger)page {
    LPAnnotation *a = [[[LPAnnotation alloc] init] autorelease];
    a->tool = t;
    a->pageIndex = page;
    a->colorHex = (t == LPToolHighlight) ? 0xfacc15 : 0xef4444;
    a->strokeWidth = (t == LPToolFreehand) ? 2.5 : 2.2;
    a->opacity = (t == LPToolHighlight) ? 0.38 : 1.0;
    return a;
}

- (id)init {
    self = [super init];
    if (self) {
        points = [[NSMutableArray alloc] init];
        text = [@"" copy];
        colorHex = 0xef4444;
        strokeWidth = 2.2;
        opacity = 1.0;
    }
    return self;
}

- (void)dealloc {
    [points release];
    [pressures release];
    [text release];
    [super dealloc];
}

- (id)copyWithZone:(NSZone *)zone {
    LPAnnotation *c = [[LPAnnotation allocWithZone:zone] init];
    c->uid = uid;
    c->tool = tool;
    c->pageIndex = pageIndex;
    c->rect = rect;
    c->startPoint = startPoint;
    c->endPoint = endPoint;
    [c->points release];
    c->points = [points mutableCopyWithZone:zone];
    c->pressures = [pressures mutableCopyWithZone:zone];
    [c->text release];
    c->text = [text copyWithZone:zone];
    c->colorHex = colorHex;
    c->strokeWidth = strokeWidth;
    c->opacity = opacity;
    c->fromSourcePDF = fromSourcePDF;
    return c;
}

- (void)addInkPoint:(NSPoint)point pressure:(CGFloat)pressure {
    if (!pressures) pressures = [NSMutableArray new];
    [points addObject:[NSValue valueWithPoint:point]];
    [pressures addObject:[NSNumber numberWithDouble:pressure]];
}

- (NSBezierPath *)inkOutline {
    NSUInteger count = [points count];
    if (!count || count != [pressures count]) return nil;
    LMInkSample *samples = calloc(count, sizeof(*samples));
    if (!samples) return nil;
    for (NSUInteger i = 0; i < count; i++) {
        samples[i].point = [[points objectAtIndex:i] pointValue];
        samples[i].pressure = [[pressures objectAtIndex:i] doubleValue];
    }
    NSBezierPath *path = LMInkOutline(samples, count, MAX(1.0, strokeWidth));
    free(samples);
    return path;
}

- (BOOL)inkTouches:(NSPoint)point {
    if (tool != LPToolFreehand || fromSourcePDF || ![points count]) return NO;
    NSPoint previous = [[points firstObject] pointValue];
    for (NSValue *value in points) {
        NSPoint sample = [value pointValue];
        if (LMInkDistanceToSegment(point, previous, sample) <= MAX(strokeWidth, 3.0)) return YES;
        previous = sample;
    }
    return NO;
}

- (NSString *)toolDisplayName {
    switch (tool) {
        case LPToolHighlight: return @"Highlight";
        case LPToolRectangle: return @"Box";
        case LPToolEllipse:   return @"Oval";
        case LPToolArrow:     return @"Arrow";
        case LPToolText:      return @"Text";
        case LPToolNote:      return @"Note";
        case LPToolFreehand:  return @"Pen";
        default:              return @"Markup";
    }
}

- (NSRect)boundingRect {
    if (tool == LPToolArrow) {
        CGFloat x1 = MIN(startPoint.x, endPoint.x) - 8;
        CGFloat y1 = MIN(startPoint.y, endPoint.y) - 8;
        CGFloat x2 = MAX(startPoint.x, endPoint.x) + 8;
        CGFloat y2 = MAX(startPoint.y, endPoint.y) + 8;
        return NSMakeRect(x1, y1, MAX(12, x2 - x1), MAX(12, y2 - y1));
    }
    if (tool == LPToolFreehand && [points count] > 0) {
        NSPoint p0 = [[points objectAtIndex:0] pointValue];
        CGFloat minX = p0.x, maxX = p0.x, minY = p0.y, maxY = p0.y;
        for (NSValue *v in points) {
            NSPoint p = [v pointValue];
            if (p.x < minX) minX = p.x;
            if (p.x > maxX) maxX = p.x;
            if (p.y < minY) minY = p.y;
            if (p.y > maxY) maxY = p.y;
        }
        return NSMakeRect(minX - 6, minY - 6, MAX(12, maxX - minX + 12), MAX(12, maxY - minY + 12));
    }
    return rect;
}

@end

// --- LPOutlineItem ---

@implementation LPOutlineItem
- (void)dealloc {
    [title release];
    [super dealloc];
}
@end

// --- LPSearchMatch ---

@implementation LPSearchMatch
@end

// --- LPPageState ---

@implementation LPPageState

- (id)init {
    self = [super init];
    if (self) {
        annotations = [[NSMutableArray alloc] init];
    }
    return self;
}

- (void)dealloc {
    [annotations release];
    [super dealloc];
}

- (id)copyWithZone:(NSZone *)zone {
    LPPageState *c = [[LPPageState allocWithZone:zone] init];
    c->rotationDegrees = rotationDegrees;
    c->flipHorizontal = flipHorizontal;
    c->flipVertical = flipVertical;
    c->hasCrop = hasCrop;
    c->cropRect = cropRect;
    for (LPAnnotation *a in annotations) {
        LPAnnotation *ac = [a copyWithZone:zone];
        [c->annotations addObject:ac];
        [ac release];
    }
    return c;
}

@end

// --- Internal Undo Snapshot ---

@interface LPUndoSnapshot : NSObject {
@public
    NSUInteger pageIndex;
    NSUInteger revision;
    LPPageState *pageState;
    LPImageAdjustments adjustments;
    BOOL fullDocument;
    LPDocumentKind kind;
    NSUInteger pageCount;
    unsigned long long fileSizeBytes;
    NSMutableArray *pageStates;
    NSMutableArray *outlineItems;
    NSData *sourceData;
    NSData *pixels;
    unsigned char *baseRGBA;
    NSInteger baseWidth;
    NSInteger baseHeight;
    NSInteger baseBitsPerSample;
    NSInteger baseSamplesPerPixel;
    BOOL baseHasAlpha;
    NSString *baseColorSpace;
    CGFloat baseDPI;
    NSString *formatLabel;
}
@end

@implementation LPUndoSnapshot
- (void)dealloc {
    [pageState release];
    [pageStates release];
    [outlineItems release];
    [sourceData release];
    [pixels release];
    [baseColorSpace release];
    [formatLabel release];
    [super dealloc];
}
@end

// --- Cairo Drawing Helpers ---

static void applyPageTransformToCairo(cairo_t *cr, LPPageState *st, NSSize sourceSize, double scale) {
    NSRect c = st->hasCrop ? st->cropRect : NSMakeRect(0, 0, sourceSize.width, sourceSize.height);
    double cw = c.size.width;
    double ch = c.size.height;
    NSInteger rot = ((st->rotationDegrees % 360) + 360) % 360;

    cairo_scale(cr, scale, scale);
    if (rot == 90) {
        cairo_translate(cr, ch, 0.0);
        cairo_rotate(cr, M_PI / 2.0);
    } else if (rot == 180) {
        cairo_translate(cr, cw, ch);
        cairo_rotate(cr, M_PI);
    } else if (rot == 270) {
        cairo_translate(cr, 0.0, cw);
        cairo_rotate(cr, -M_PI / 2.0);
    }
    if (st->flipHorizontal) {
        cairo_translate(cr, cw, 0.0);
        cairo_scale(cr, -1.0, 1.0);
    }
    if (st->flipVertical) {
        cairo_translate(cr, 0.0, ch);
        cairo_scale(cr, 1.0, -1.0);
    }
    cairo_translate(cr, -c.origin.x, -c.origin.y);
}

static void drawRoundedRectCairo(cairo_t *cr, double x, double y, double w, double h, double r) {
    if (r > w * 0.5) r = w * 0.5;
    if (r > h * 0.5) r = h * 0.5;
    cairo_new_sub_path(cr);
    cairo_arc(cr, x + w - r, y + r, r, -M_PI / 2.0, 0);
    cairo_arc(cr, x + w - r, y + h - r, r, 0, M_PI / 2.0);
    cairo_arc(cr, x + r, y + h - r, r, M_PI / 2.0, M_PI);
    cairo_arc(cr, x + r, y + r, r, M_PI, 3.0 * M_PI / 2.0);
    cairo_close_path(cr);
}

static void drawAnnotationCairo(cairo_t *cr, LPAnnotation *a) {
    if (a->fromSourcePDF) return; // Already rendered by Poppler itself
    double r, g, b;
    rgbFromHex(a->colorHex, &r, &g, &b);
    double sw = MAX(1.0, a->strokeWidth);

    cairo_save(cr);
    cairo_set_line_cap(cr, CAIRO_LINE_CAP_ROUND);
    cairo_set_line_join(cr, CAIRO_LINE_JOIN_ROUND);

    switch (a->tool) {
        case LPToolHighlight: {
            cairo_set_source_rgba(cr, r, g, b, a->opacity > 0.05 ? a->opacity : 0.36);
            drawRoundedRectCairo(cr, a->rect.origin.x, a->rect.origin.y,
                                 a->rect.size.width, a->rect.size.height, 2.5);
            cairo_fill(cr);
            break;
        }
        case LPToolRectangle: {
            cairo_set_source_rgba(cr, r, g, b, 0.10);
            drawRoundedRectCairo(cr, a->rect.origin.x, a->rect.origin.y,
                                 a->rect.size.width, a->rect.size.height, 3.0);
            cairo_fill_preserve(cr);
            cairo_set_source_rgba(cr, r, g, b, 0.96);
            cairo_set_line_width(cr, sw);
            cairo_stroke(cr);
            break;
        }
        case LPToolEllipse: {
            double cx = a->rect.origin.x + a->rect.size.width * 0.5;
            double cy = a->rect.origin.y + a->rect.size.height * 0.5;
            double rx = MAX(1.0, a->rect.size.width * 0.5);
            double ry = MAX(1.0, a->rect.size.height * 0.5);
            cairo_save(cr);
            cairo_translate(cr, cx, cy);
            cairo_scale(cr, rx, ry);
            cairo_arc(cr, 0.0, 0.0, 1.0, 0.0, 2.0 * M_PI);
            cairo_restore(cr);
            cairo_set_source_rgba(cr, r, g, b, 0.10);
            cairo_fill_preserve(cr);
            cairo_set_source_rgba(cr, r, g, b, 0.96);
            cairo_set_line_width(cr, sw);
            cairo_stroke(cr);
            break;
        }
        case LPToolArrow: {
            double x1 = a->startPoint.x, y1 = a->startPoint.y;
            double x2 = a->endPoint.x, y2 = a->endPoint.y;
            cairo_set_source_rgba(cr, r, g, b, 0.96);
            cairo_set_line_width(cr, sw);
            cairo_move_to(cr, x1, y1);
            cairo_line_to(cr, x2, y2);
            cairo_stroke(cr);

            double angle = atan2(y2 - y1, x2 - x1);
            double headLen = MAX(10.0, sw * 4.5);
            double spread = 0.45;
            cairo_move_to(cr, x2, y2);
            cairo_line_to(cr, x2 - headLen * cos(angle - spread), y2 - headLen * sin(angle - spread));
            cairo_move_to(cr, x2, y2);
            cairo_line_to(cr, x2 - headLen * cos(angle + spread), y2 - headLen * sin(angle + spread));
            cairo_stroke(cr);
            break;
        }
        case LPToolText: {
            NSString *txt = [a->text length] ? a->text : @"Annotation";
            double x = a->rect.origin.x, y = a->rect.origin.y;
            double w = MAX(90.0, a->rect.size.width);
            double h = MAX(26.0, a->rect.size.height);
            cairo_set_source_rgba(cr, 1.0, 1.0, 1.0, 0.92);
            drawRoundedRectCairo(cr, x, y, w, h, 4.0);
            cairo_fill_preserve(cr);
            cairo_set_source_rgba(cr, r, g, b, 0.92);
            cairo_set_line_width(cr, 1.4);
            cairo_stroke(cr);

            cairo_select_font_face(cr, "Google Sans Flex", CAIRO_FONT_SLANT_NORMAL, CAIRO_FONT_WEIGHT_BOLD);
            cairo_set_font_size(cr, 13.0);
            cairo_set_source_rgba(cr, r, g, b, 1.0);
            cairo_move_to(cr, x + 7.0, y + 17.5);
            cairo_show_text(cr, [txt UTF8String]);
            break;
        }
        case LPToolNote: {
            double x = a->rect.origin.x, y = a->rect.origin.y;
            double w = MAX(130.0, a->rect.size.width);
            double h = MAX(42.0, a->rect.size.height);
            // Warm sticky note badge
            cairo_set_source_rgba(cr, 0.996, 0.953, 0.780, 0.96);
            drawRoundedRectCairo(cr, x, y, w, h, 5.0);
            cairo_fill_preserve(cr);
            cairo_set_source_rgba(cr, 0.851, 0.467, 0.024, 0.92);
            cairo_set_line_width(cr, 1.3);
            cairo_stroke(cr);

            cairo_select_font_face(cr, "Google Sans Flex", CAIRO_FONT_SLANT_NORMAL, CAIRO_FONT_WEIGHT_BOLD);
            cairo_set_font_size(cr, 10.0);
            cairo_set_source_rgba(cr, 0.573, 0.251, 0.055, 1.0);
            cairo_move_to(cr, x + 8.0, y + 14.0);
            cairo_show_text(cr, "NOTE");

            NSString *txt = [a->text length] ? a->text : @"Sticky note";
            cairo_select_font_face(cr, "Google Sans Flex", CAIRO_FONT_SLANT_NORMAL, CAIRO_FONT_WEIGHT_NORMAL);
            cairo_set_font_size(cr, 11.5);
            cairo_set_source_rgba(cr, 0.18, 0.22, 0.29, 1.0);
            cairo_move_to(cr, x + 8.0, y + 30.0);
            cairo_show_text(cr, [txt UTF8String]);
            break;
        }
        case LPToolFreehand: {
            cairo_set_source_rgba(cr, r, g, b, 0.95);
            if (a->pressures) {
                LMInkAppendPath(cr, [a inkOutline]);
                cairo_fill(cr);
            } else if ([a->points count] >= 2) {
                // Drafts saved by previous releases keep their exact geometry.
                cairo_set_line_width(cr, sw);
                NSPoint p0 = [[a->points objectAtIndex:0] pointValue];
                cairo_move_to(cr, p0.x, p0.y);
                for (NSUInteger i = 1; i < [a->points count]; i++) {
                    NSPoint p = [[a->points objectAtIndex:i] pointValue];
                    cairo_line_to(cr, p.x, p.y);
                }
                cairo_stroke(cr);
            }
            break;
        }
        default:
            break;
    }
    cairo_restore(cr);
}

static NSImage *imageFromCairoARGB32Surface(cairo_surface_t *surface, NSSize logicalSize) {
    cairo_surface_flush(surface);
    int w = cairo_image_surface_get_width(surface);
    int h = cairo_image_surface_get_height(surface);
    int stride = cairo_image_surface_get_stride(surface);
    unsigned char *src = cairo_image_surface_get_data(surface);
    if (!src || w <= 0 || h <= 0) return nil;

    NSBitmapImageRep *rep = [[[NSBitmapImageRep alloc]
        initWithBitmapDataPlanes:NULL
                      pixelsWide:w
                      pixelsHigh:h
                   bitsPerSample:8
                 samplesPerPixel:4
                        hasAlpha:YES
                        isPlanar:NO
                  colorSpaceName:NSCalibratedRGBColorSpace
                     bytesPerRow:w * 4
                    bitsPerPixel:32] autorelease];
    unsigned char *dst = [rep bitmapData];
    for (int y = 0; y < h; y++) {
        const uint32_t *srow = (const uint32_t *)(src + y * stride);
        unsigned char *drow = dst + y * w * 4;
        for (int x = 0; x < w; x++) {
            uint32_t px = srow[x];
            unsigned char a = (unsigned char)((px >> 24) & 0xFF);
            unsigned char r = (unsigned char)((px >> 16) & 0xFF);
            unsigned char g = (unsigned char)((px >> 8) & 0xFF);
            unsigned char b = (unsigned char)(px & 0xFF);
            if (a > 0 && a < 255) {
                // Unpremultiply for AppKit calibrated RGB
                int ri = (r * 255) / a; if (ri > 255) ri = 255;
                int gi = (g * 255) / a; if (gi > 255) gi = 255;
                int bi = (b * 255) / a; if (bi > 255) bi = 255;
                r = (unsigned char)ri;
                g = (unsigned char)gi;
                b = (unsigned char)bi;
            }
            drow[x * 4 + 0] = r;
            drow[x * 4 + 1] = g;
            drow[x * 4 + 2] = b;
            drow[x * 4 + 3] = a;
        }
    }

    NSImage *img = [[[NSImage alloc] initWithSize:logicalSize] autorelease];
    [img addRepresentation:rep];
    return img;
}

static NSBitmapImageRep *bitmapRepFromCairoARGB32Surface(cairo_surface_t *surface, BOOL opaqueWhite) {
    cairo_surface_flush(surface);
    int w = cairo_image_surface_get_width(surface);
    int h = cairo_image_surface_get_height(surface);
    int stride = cairo_image_surface_get_stride(surface);
    unsigned char *src = cairo_image_surface_get_data(surface);
    if (!src || w <= 0 || h <= 0) return nil;

    NSInteger spp = opaqueWhite ? 3 : 4;
    NSBitmapImageRep *rep = [[[NSBitmapImageRep alloc]
        initWithBitmapDataPlanes:NULL
                      pixelsWide:w
                      pixelsHigh:h
                   bitsPerSample:8
                 samplesPerPixel:spp
                        hasAlpha:!opaqueWhite
                        isPlanar:NO
                  colorSpaceName:NSCalibratedRGBColorSpace
                     bytesPerRow:w * spp
                    bitsPerPixel:spp * 8] autorelease];
    unsigned char *dst = [rep bitmapData];
    for (int y = 0; y < h; y++) {
        const uint32_t *srow = (const uint32_t *)(src + y * stride);
        unsigned char *drow = dst + y * w * spp;
        for (int x = 0; x < w; x++) {
            uint32_t px = srow[x];
            unsigned char a = (unsigned char)((px >> 24) & 0xFF);
            unsigned char r = (unsigned char)((px >> 16) & 0xFF);
            unsigned char g = (unsigned char)((px >> 8) & 0xFF);
            unsigned char b = (unsigned char)(px & 0xFF);
            if (opaqueWhite) {
                // Blend premultiplied over white
                unsigned int invA = 255 - a;
                drow[x * 3 + 0] = (unsigned char)MIN(255U, r + invA);
                drow[x * 3 + 1] = (unsigned char)MIN(255U, g + invA);
                drow[x * 3 + 2] = (unsigned char)MIN(255U, b + invA);
            } else {
                if (a > 0 && a < 255) {
                    int ri = (r * 255) / a; if (ri > 255) ri = 255;
                    int gi = (g * 255) / a; if (gi > 255) gi = 255;
                    int bi = (b * 255) / a; if (bi > 255) bi = 255;
                    r = (unsigned char)ri;
                    g = (unsigned char)gi;
                    b = (unsigned char)bi;
                }
                drow[x * 4 + 0] = r;
                drow[x * 4 + 1] = g;
                drow[x * 4 + 2] = b;
                drow[x * 4 + 3] = a;
            }
        }
    }
    return rep;
}

#import "LPDrawing.inc"
#import "LPReading.inc"

// --- LPDocument ---

@implementation LPDocument

+ (NSArray *)supportedFileExtensions {
    return [NSArray arrayWithObjects:
        @"pdf", @"png", @"jpg", @"jpeg", @"tif", @"tiff", @"gif", @"bmp", @"ico", @"webp",
        @"ppm", @"pgm", @"pbm", nil];
}

+ (BOOL)isSupportedPath:(NSString *)path {
    NSString *ext = [[path pathExtension] lowercaseString];
    return [[self supportedFileExtensions] containsObject:ext];
}

+ (LPExportFormat)exportFormatForPath:(NSString *)path fallback:(LPExportFormat)fallback {
    NSString *ext = [[path pathExtension] lowercaseString];
    if ([ext isEqualToString:@"pdf"]) return LPExportFormatPDF;
    if ([ext isEqualToString:@"png"]) return LPExportFormatPNG;
    if ([ext isEqualToString:@"jpg"] || [ext isEqualToString:@"jpeg"]) return LPExportFormatJPEG;
    if ([ext isEqualToString:@"tif"] || [ext isEqualToString:@"tiff"]) return LPExportFormatTIFF;
    return fallback;
}

- (NSString *)sizeText:(NSSize)size {
    if (kind == LPDocumentKindImage) return [NSString stringWithFormat:@"%.0f × %.0f px", size.width, size.height];
    BOOL inches = LMPaperLetter();
    CGFloat unit = inches ? 72.0 : 72.0 / 2.54;
    return [NSString stringWithFormat:@"%.1f × %.1f %@", size.width / unit, size.height / unit, inches ? @"in" : @"cm"];
}

+ (NSString *)humanReadableFileSize:(unsigned long long)bytes {
    if (bytes < 1024ULL) return [NSString stringWithFormat:@"%llu B", bytes];
    if (bytes < 1024ULL * 1024ULL) return [NSString stringWithFormat:@"%.1f KB", bytes / 1024.0];
    if (bytes < 1024ULL * 1024ULL * 1024ULL) return [NSString stringWithFormat:@"%.2f MB", bytes / (1024.0 * 1024.0)];
    return [NSString stringWithFormat:@"%.2f GB", bytes / (1024.0 * 1024.0 * 1024.0)];
}

- (NSUInteger)pageForPDFDestination:(PopplerDest *)dest {
    PopplerDest *resolved = NULL;
    if (dest && dest->type == POPPLER_DEST_NAMED) {
        resolved = dest->named_dest
            ? poppler_document_find_dest((PopplerDocument *)popplerDoc, dest->named_dest) : NULL;
        dest = resolved;
    }
    NSUInteger index = dest && dest->page_num > 0 ? (NSUInteger)(dest->page_num - 1) : NSNotFound;
    if (resolved) poppler_dest_free(resolved);
    return index < pageCount ? index : NSNotFound;
}

- (NSUInteger)internalLinkPageAtDisplayPoint:(NSPoint)point onPage:(NSUInteger)index {
    if (!popplerDoc || index >= pageCount) return NSNotFound;
    PopplerPage *source = poppler_document_get_page((PopplerDocument *)popplerDoc, (int)index);
    if (!source) return NSNotFound;
    point = [self sourcePointFromDisplayPoint:point onPage:index];
    double height = 0;
    poppler_page_get_size(source, NULL, &height);
    point.y = height - point.y;
    NSUInteger target = NSNotFound;
    GList *links = poppler_page_get_link_mapping(source);
    for (GList *link = links; link; link = link->next) {
        PopplerLinkMapping *mapping = link->data;
        PopplerRectangle rect = mapping->area;
        if (mapping->action && mapping->action->type == POPPLER_ACTION_GOTO_DEST
            && point.x >= rect.x1 && point.x <= rect.x2 && point.y >= rect.y1 && point.y <= rect.y2) {
            target = [self pageForPDFDestination:mapping->action->goto_dest.dest];
            if (target != NSNotFound) break;
        }
    }
    poppler_page_free_link_mapping(links);
    g_object_unref(source);
    return target;
}

- (void)loadOutlineIter:(PopplerIndexIter *)iter depth:(NSUInteger)depth {
    // A damaged PDF can nest its chapters without end.
    if (!iter || depth > 32) return;
    do {
        PopplerAction *action = poppler_index_iter_get_action(iter);
        if (action) {
            if (action->type == POPPLER_ACTION_GOTO_DEST) {
                PopplerActionGotoDest *gd = (PopplerActionGotoDest *)action;
                NSUInteger pIdx = [self pageForPDFDestination:gd->dest];

                if (pIdx != NSNotFound && gd->title && gd->title[0]) {
                    LPOutlineItem *item = [[[LPOutlineItem alloc] init] autorelease];
                    item->title = [[NSString stringWithUTF8String:gd->title] copy];
                    item->pageIndex = pIdx;
                    item->depth = depth;
                    [outlineItems addObject:item];
                }
            }
            poppler_action_free(action);
        }
        PopplerIndexIter *child = poppler_index_iter_get_child(iter);
        if (child) {
            [self loadOutlineIter:child depth:depth + 1];
            poppler_index_iter_free(child);
        }
    } while ([outlineItems count] < 20000 && poppler_index_iter_next(iter));
}

- (void)loadExistingPDFAnnotations {
    if (!popplerDoc) return;
    PopplerDocument *pdoc = (PopplerDocument *)popplerDoc;
    for (NSUInteger i = 0; i < pageCount; i++) {
        PopplerPage *page = poppler_document_get_page(pdoc, (int)i);
        if (!page) continue;
        double pw = 0, ph = 0;
        poppler_page_get_size(page, &pw, &ph);
        GList *list = poppler_page_get_annot_mapping(page);
        LPPageState *st = [pageStates objectAtIndex:i];
        for (GList *l = list; l != NULL; l = l->next) {
            PopplerAnnotMapping *m = (PopplerAnnotMapping *)l->data;
            if (!m || !m->annot) continue;
            PopplerAnnotType atype = poppler_annot_get_annot_type(m->annot);
            LPAnnotationTool tool = LPToolNote;
            BOOL include = NO;
            if (atype == POPPLER_ANNOT_TEXT) { tool = LPToolNote; include = YES; }
            else if (atype == POPPLER_ANNOT_FREE_TEXT) { tool = LPToolText; include = YES; }
            else if (atype == POPPLER_ANNOT_HIGHLIGHT) { tool = LPToolHighlight; include = YES; }
            else if (atype == POPPLER_ANNOT_SQUARE) { tool = LPToolRectangle; include = YES; }
            else if (atype == POPPLER_ANNOT_CIRCLE) { tool = LPToolEllipse; include = YES; }
            else if (atype == POPPLER_ANNOT_LINE) { tool = LPToolArrow; include = YES; }
            else if (atype == POPPLER_ANNOT_INK) { tool = LPToolFreehand; include = YES; }
            if (!include) continue;

            LPAnnotation *a = [LPAnnotation annotationWithTool:tool page:i];
            a->uid = ++nextAnnotationUID;
            a->fromSourcePDF = YES;
            a->rect = NSMakeRect(m->area.x1, ph - m->area.y2,
                                 MAX(1.0, m->area.x2 - m->area.x1),
                                 MAX(1.0, m->area.y2 - m->area.y1));
            gchar *contents = poppler_annot_get_contents(m->annot);
            if (contents) {
                [a->text release];
                a->text = [[NSString stringWithUTF8String:contents] copy];
                g_free(contents);
            }
            PopplerColor *col = poppler_annot_get_color(m->annot);
            if (col) {
                a->colorHex = hexFromPopplerColor(col);
                poppler_color_free(col);
            }
            [st->annotations addObject:a];
        }
        poppler_page_free_annot_mapping(list);
        g_object_unref(page);
    }
}

- (NSString *)formatPopplerDateTime:(GDateTime *)dt {
    if (!dt) return @"";
    NSDate *date = [NSDate dateWithTimeIntervalSince1970:g_date_time_to_unix(dt)];
    g_date_time_unref(dt);
    return LMFormatDateTime(date, nil, LMDateYear);
}

static void LPReleaseSource(gpointer data) {
    [(NSData *)data release];
}

// The PDF from the bytes that were read when it was opened. A drive that
// answers late was waited for then, on a reader thread, and turning a page
// must not wait for it again. A file too large to keep is read from its path.
- (PopplerDocument *)newPopplerWithPassword:(NSString *)password error:(GError **)gerr {
    const char *secret = [password length] ? [password UTF8String] : NULL;
    if (sourceData) {
        GBytes *bytes = g_bytes_new_with_free_func([sourceData bytes], [sourceData length], LPReleaseSource,
                                                   [sourceData retain]);
        PopplerDocument *doc = poppler_document_new_from_bytes(bytes, secret, gerr);
        g_bytes_unref(bytes);
        return doc;
    }
    gchar *uri = [filePath length] ? g_filename_to_uri([filePath fileSystemRepresentation], NULL, gerr) : NULL;
    if (!uri) return NULL;
    PopplerDocument *doc = poppler_document_new_from_file(uri, secret, gerr);
    g_free(uri);
    return doc;
}

- (BOOL)loadPDFAtPath:(NSString *)path password:(NSString *)password error:(NSError **)outError {
    (void)path;
    GError *gerr = NULL;
    PopplerDocument *doc = [self newPopplerWithPassword:password error:&gerr];
    if (!doc) {
        NSInteger code = (gerr && gerr->code == POPPLER_ERROR_ENCRYPTED) ? 201 : 202;
        if (gerr) g_error_free(gerr);
        if (outError) *outError = LPMakeError(code, code == 202 ? LPDamagedPDF :
            [password length] ? @"That password doesn’t open this PDF." : @"This PDF needs a password.");
        return NO;
    }

    int n = poppler_document_get_n_pages(doc);
    if (n <= 0) {
        g_object_unref(doc);
        if (outError) *outError = LPMakeError(203, @"The PDF has no pages Preview can show. Try getting it again.");
        return NO;
    }

    popplerDoc = doc;
    kind = LPDocumentKindPDF;
    pageCount = (NSUInteger)n;
    formatLabel = [@"PDF Document" copy];
    isEncrypted = [password length] > 0;
    pdfPassword = [password copy];

    gchar *tmp = NULL;
    tmp = poppler_document_get_title(doc);
    metaTitle = tmp ? [[NSString stringWithUTF8String:tmp] copy] : [@"" copy];
    if (tmp) g_free(tmp);

    tmp = poppler_document_get_author(doc);
    metaAuthor = tmp ? [[NSString stringWithUTF8String:tmp] copy] : [@"" copy];
    if (tmp) g_free(tmp);

    tmp = poppler_document_get_subject(doc);
    metaSubject = tmp ? [[NSString stringWithUTF8String:tmp] copy] : [@"" copy];
    if (tmp) g_free(tmp);

    tmp = poppler_document_get_keywords(doc);
    metaKeywords = tmp ? [[NSString stringWithUTF8String:tmp] copy] : [@"" copy];
    if (tmp) g_free(tmp);

    tmp = poppler_document_get_creator(doc);
    metaCreator = tmp ? [[NSString stringWithUTF8String:tmp] copy] : [@"" copy];
    if (tmp) g_free(tmp);

    tmp = poppler_document_get_producer(doc);
    metaProducer = tmp ? [[NSString stringWithUTF8String:tmp] copy] : [@"" copy];
    if (tmp) g_free(tmp);

    tmp = poppler_document_get_pdf_version_string(doc);
    metaPDFVersion = tmp ? [[NSString stringWithUTF8String:tmp] copy] : [@"PDF" copy];
    if (tmp) g_free(tmp);

    metaCreationDate = [[self formatPopplerDateTime:poppler_document_get_creation_date_time(doc)] copy];
    metaModDate = [[self formatPopplerDateTime:poppler_document_get_modification_date_time(doc)] copy];

    for (NSUInteger i = 0; i < pageCount; i++) {
        LPPageState *st = [[[LPPageState alloc] init] autorelease];
        [pageStates addObject:st];
    }

    PopplerIndexIter *iter = poppler_index_iter_new(doc);
    if (iter) {
        [self loadOutlineIter:iter depth:0];
        poppler_index_iter_free(iter);
    }

    [self loadExistingPDFAnnotations];
    return YES;
}

static BOOL LPPictureTooLarge(LMPhotoFacts facts, NSError **outError) {
    if (!LMPhotoTooLarge(facts) && facts.wide <= 16384 && facts.high <= 16384) return NO;
    if (outError) *outError = LPMakeError(303, [NSString stringWithFormat:
        @"The picture is too large to open in Preview: %ld by %ld pixels.", facts.wide, facts.high]);
    return YES;
}

- (BOOL)loadImageData:(NSData *)data error:(NSError **)outError {
    if (fileSizeBytes > LPSourceInMemoryLimit) {
        if (outError) *outError = LPMakeError(303, @"The picture is too large to open in Preview.");
        return NO;
    }
    if (![data length]) {
        if (outError) *outError = LPMakeError(300, @"The file is empty. Try getting it again.");
        return NO;
    }

    // The header first: a small file can claim a picture that would fill the memory.
    LMPhotoFacts facts = LMPhotoLook(data);
    if (facts.broken) {
        if (outError) *outError = LPMakeError(301, LPDamagedPicture);
        return NO;
    }
    if (LPPictureTooLarge(facts, outError)) return NO;
    data = LMPhotoStill(data);
    if (![data length]) {
        if (outError) *outError = LPMakeError(301, LPDamagedPicture);
        return NO;
    }
    if (LPPictureTooLarge(LMPhotoLook(data), outError)) return NO;   // A frame has a size of its own.

    NSBitmapImageRep *rep = [NSBitmapImageRep imageRepWithData:data];
    if (!rep) {
        NSImage *img = [[[NSImage alloc] initWithData:data] autorelease];
        if (!img) {
            if (outError) *outError = LPMakeError(301, LPDamagedPicture);
            return NO;
        }
        NSData *tiff = [img TIFFRepresentation];
        rep = tiff ? [NSBitmapImageRep imageRepWithData:tiff] : nil;
    }
    if (!rep || [rep pixelsWide] <= 0 || [rep pixelsHigh] <= 0) {
        if (outError) *outError = LPMakeError(302, LPDamagedPicture);
        return NO;
    }

    NSInteger bps = [rep bitsPerSample];
    CGFloat dpi = [rep size].width > 0.5 ? [rep pixelsWide] * 72.0 / [rep size].width : 72.0;
    // A camera held on its side says so in the file.
    rep = LMPhotoUpright(rep, facts.turn, 32768);
    NSInteger w = [rep pixelsWide];
    NSInteger h = [rep pixelsHigh];
    if (LPPictureTooLarge((LMPhotoFacts){ w, h, 1, NO }, outError)) return NO;

    baseRGBA = (unsigned char *)calloc((size_t)w * (size_t)h * 4, 1);
    if (!baseRGBA) {
        if (outError) *outError = LPMakeError(304, @"There is not enough memory for this picture. Close something and try again.");
        return NO;
    }

    pixels = [[NSData alloc] initWithBytesNoCopy:baseRGBA length:(NSUInteger)w * h * 4 freeWhenDone:YES];

    NSInteger spp = [rep samplesPerPixel];
    BOOL planar = [rep isPlanar];
    NSBitmapFormat fmt = [rep bitmapFormat];
    BOOL alphaFirst = (fmt & NSAlphaFirstBitmapFormat) != 0;
    BOOL nonPremul = (fmt & NSAlphaNonpremultipliedBitmapFormat) != 0;
    BOOL hasAlpha = [rep hasAlpha];
    unsigned char *srcData = [rep bitmapData];
    NSInteger bpr = [rep bytesPerRow];

    if (!planar && [rep bitsPerSample] == 8 && srcData && (spp == 1 || spp == 2 || spp == 3 || spp == 4)) {
        for (NSInteger y = 0; y < h; y++) {
            const unsigned char *srow = srcData + y * bpr;
            unsigned char *drow = baseRGBA + y * w * 4;
            for (NSInteger x = 0; x < w; x++) {
                unsigned char r = 0, g = 0, b = 0, a = 255;
                if (spp == 1) {
                    r = g = b = srow[x];
                } else if (spp == 2) {
                    if (alphaFirst) { a = srow[x * 2]; r = g = b = srow[x * 2 + 1]; }
                    else { r = g = b = srow[x * 2]; a = srow[x * 2 + 1]; }
                } else if (spp == 3) {
                    r = srow[x * 3 + 0];
                    g = srow[x * 3 + 1];
                    b = srow[x * 3 + 2];
                } else {
                    if (alphaFirst) {
                        a = srow[x * 4 + 0];
                        r = srow[x * 4 + 1];
                        g = srow[x * 4 + 2];
                        b = srow[x * 4 + 3];
                    } else {
                        r = srow[x * 4 + 0];
                        g = srow[x * 4 + 1];
                        b = srow[x * 4 + 2];
                        a = hasAlpha ? srow[x * 4 + 3] : 255;
                    }
                }
                if (hasAlpha && !nonPremul && a > 0 && a < 255) {
                    int ri = (r * 255) / a; if (ri > 255) ri = 255;
                    int gi = (g * 255) / a; if (gi > 255) gi = 255;
                    int bi = (b * 255) / a; if (bi > 255) bi = 255;
                    r = (unsigned char)ri;
                    g = (unsigned char)gi;
                    b = (unsigned char)bi;
                }
                drow[x * 4 + 0] = r;
                drow[x * 4 + 1] = g;
                drow[x * 4 + 2] = b;
                drow[x * 4 + 3] = a;
            }
        }
    } else {
        for (NSInteger y = 0; y < h; y++) {
            unsigned char *drow = baseRGBA + y * w * 4;
            for (NSInteger x = 0; x < w; x++) {
                NSColor *col = [[rep colorAtX:x y:y] colorUsingColorSpaceName:NSCalibratedRGBColorSpace];
                if (col) {
                    drow[x * 4 + 0] = clampByte((float)([col redComponent] * 255.0));
                    drow[x * 4 + 1] = clampByte((float)([col greenComponent] * 255.0));
                    drow[x * 4 + 2] = clampByte((float)([col blueComponent] * 255.0));
                    drow[x * 4 + 3] = clampByte((float)([col alphaComponent] * 255.0));
                } else {
                    drow[x * 4 + 3] = 255;
                }
            }
        }
    }

    baseWidth = w;
    baseHeight = h;
    baseBitsPerSample = bps > 0 ? bps : 8;
    baseSamplesPerPixel = spp > 0 ? spp : 4;
    baseHasAlpha = hasAlpha;
    baseColorSpace = [[rep colorSpaceName] copy] ?: [@"RGB" copy];
    baseDPI = dpi;

    kind = LPDocumentKindImage;
    pageCount = 1;
    NSString *ext = [[([filePath length] ? filePath : fileName) pathExtension] uppercaseString];
    formatLabel = [[NSString stringWithFormat:@"%@ Image", [ext length] ? ext : @"Raster"] copy];

    LPPageState *st = [[[LPPageState alloc] init] autorelease];
    [pageStates addObject:st];
    return YES;
}

+ (LPDocument *)lockedPDFDocumentWithFilePath:(NSString *)path {
    NSString *expanded = [path stringByStandardizingPath];
    if (![expanded length]) return nil;
    LPDocument *doc = [[LPDocument alloc] init];
    if (!doc) return nil;
    doc->pageStates = [[NSMutableArray alloc] init];
    doc->outlineItems = [[NSMutableArray alloc] init];
    doc->pageCache = [[NSMutableDictionary alloc] init];
    doc->pageCacheOrder = [[NSMutableArray alloc] init];
    doc->thumbCache = [[NSMutableDictionary alloc] init];
    doc->undoStack = [NSMutableArray new];
    doc->redoStack = [NSMutableArray new];
    doc->adjustments = LPDefaultAdjustments();
    doc->filePath = [expanded copy];
    doc->fileName = [[expanded lastPathComponent] copy];
    doc->formatLabel = [@"PDF Document (Locked)" copy];
    doc->kind = LPDocumentKindPDF;
    doc->pageCount = 0;
    doc->isEncrypted = YES;
    doc->isLocked = YES;
    doc->metaTitle = [@"" copy];
    doc->metaAuthor = [@"" copy];
    doc->metaSubject = [@"" copy];
    doc->metaKeywords = [@"" copy];
    doc->metaCreator = [@"" copy];
    doc->metaProducer = [@"" copy];
    doc->metaPDFVersion = [@"PDF" copy];
    doc->metaCreationDate = [@"" copy];
    doc->metaModDate = [@"" copy];
    return [doc autorelease];
}

- (id)initWithFilePath:(NSString *)path password:(NSString *)password error:(NSError **)outError {
    return [self initWithFilePath:path readAs:nil password:password error:outError];
}

- (id)initWithFilePath:(NSString *)path readAs:(NSString *)held password:(NSString *)password error:(NSError **)outError {
    self = [super init];
    if (!self) return nil;

    pageStates = [[NSMutableArray alloc] init];
    outlineItems = [[NSMutableArray alloc] init];
    pageCache = [[NSMutableDictionary alloc] init];
    pageCacheOrder = [[NSMutableArray alloc] init];
    thumbCache = [[NSMutableDictionary alloc] init];
    undoStack = [NSMutableArray new];
    redoStack = [NSMutableArray new];
    adjustments = LPDefaultAdjustments();

    NSString *expanded = [path stringByStandardizingPath];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *from = held ?: expanded;
    BOOL isDir = NO;
    if (![expanded length] || ![fm fileExistsAtPath:from isDirectory:&isDir] || isDir) {
        if (outError) *outError = LPMakeError(1, @"The file is no longer there.");
        [self release];
        return nil;
    }

    struct stat source;
    if (stat([from fileSystemRepresentation],&source) || !S_ISREG(source.st_mode)) {
        if (outError) *outError = LPMakeError(2, @"Preview can’t open this. Choose a PDF or a picture.");
        [self release];
        return nil;
    }
    sourceVersion = [LPFileVersion(from) copy];
    filePath = [expanded copy];
    identityPath = [[expanded stringByResolvingSymlinksInPath] copy];
    fileName = [[expanded lastPathComponent] copy];
    fileSizeBytes = (unsigned long long)source.st_size;
    fileModifiedDate = [[NSDate dateWithTimeIntervalSince1970:source.st_mtim.tv_sec + source.st_mtim.tv_nsec / 1e9] retain];

    // The whole file, once. An app that opens a person's file has this done on
    // a reader thread (kit/LumenLoad.h), since the drive may answer late.
    NSData *bytes = fileSizeBytes <= LPSourceInMemoryLimit ? [NSData dataWithContentsOfFile:from] : nil;
    // Sniff magic bytes to distinguish PDF from raster images regardless of extension
    NSData *head = bytes;
    if (!head) {
        NSFileHandle *fh = [NSFileHandle fileHandleForReadingAtPath:from];
        head = fh ? [fh readDataOfLength:8] : nil;
        [fh closeFile];
    }

    BOOL isPDF = NO;
    if ([head length] >= 4 && memcmp([head bytes], "%PDF", 4) == 0) {
        isPDF = YES;
    } else if ([[[expanded pathExtension] lowercaseString] isEqualToString:@"pdf"]) {
        isPDF = YES;
    }

    BOOL ok = NO;
    @try {
        sourceData = [bytes retain];
        ok = isPDF ? [self loadPDFAtPath:expanded password:password error:outError]
                   : [self loadImageData:bytes error:outError];
    } @catch (NSException *exception) {
        if (outError) *outError = LPMakeError(3, @"The file is damaged. Try getting it again.");
    }

    if (!ok) {
        [self release];
        return nil;
    }
    return self;
}

+ (LPDocument *)documentWithData:(NSData *)data fileName:(NSString *)name error:(NSError **)outError {
    if (![data length]) {
        if (outError) *outError = LPMakeError(300, @"The file is empty. Try getting it again.");
        return nil;
    }
    LPDocument *doc = [[LPDocument alloc] init];
    if (!doc) return nil;
    doc->pageStates = [[NSMutableArray alloc] init];
    doc->outlineItems = [[NSMutableArray alloc] init];
    doc->pageCache = [[NSMutableDictionary alloc] init];
    doc->pageCacheOrder = [[NSMutableArray alloc] init];
    doc->thumbCache = [[NSMutableDictionary alloc] init];
    doc->undoStack = [NSMutableArray new];
    doc->redoStack = [NSMutableArray new];
    doc->adjustments = LPDefaultAdjustments();
    doc->filePath = [@"" copy];
    doc->identityPath = [@"" copy];
    doc->fileName = [(name ?: @"Document") copy];
    doc->fileSizeBytes = (unsigned long long)[data length];
    doc->sourceData = [data retain];
    BOOL isPDF = ([data length] >= 4 && memcmp([data bytes], "%PDF", 4) == 0) ||
                 [[[doc->fileName pathExtension] lowercaseString] isEqualToString:@"pdf"];
    BOOL ok = NO;
    @try {
        ok = isPDF ? [doc loadPDFAtPath:@"" password:nil error:outError]
                   : [doc loadImageData:data error:outError];
    } @catch (NSException *exception) {
        if (outError) *outError = LPMakeError(3, @"The file is damaged. Try getting it again.");
    }
    if (!ok) {
        [doc release];
        return nil;
    }
    return [doc autorelease];
}

- (NSData *)originalFileData {
    if ([sourceData length]) return sourceData;
    if (!isEncrypted && [filePath isAbsolutePath]) return [NSData dataWithContentsOfFile:filePath];
    return nil;
}

- (NSData *)lastSavedMilestoneData { return lastSavedData; }

- (void)setLastSavedMilestoneData:(NSData *)data {
    if (lastSavedData == data) return;
    [lastSavedData release];
    lastSavedData = [data copy];
}

- (NSData *)serializedDocumentData:(NSError **)outError {
    if (!dirty && [sourceData length]) return sourceData;
    char folder[] = "/tmp/lumen-preview-ver-XXXXXX";
    if (!mkdtemp(folder)) {
        if (outError) *outError = LPMakeError(425, LPNotMade);
        return nil;
    }
    NSString *dir = [NSString stringWithUTF8String:folder];
    LPExportFormat fmt = (kind == LPDocumentKindPDF) ? LPExportFormatPDF : LPExportFormatPNG;
    NSString *ext = (fmt == LPExportFormatPDF) ? @"pdf" : @"png";
    NSString *tmpPath = [dir stringByAppendingPathComponent:[@"snapshot." stringByAppendingString:ext]];
    NSData *result = nil;
    @try {
        LPDocument *snap = [self exportSnapshot];
        if ([snap ensurePopplerLoaded] && [snap exportToPath:tmpPath format:fmt currentPage:0 quality:0.92 error:outError]) {
            result = [NSData dataWithContentsOfFile:tmpPath];
        }
    } @finally {
        [[NSFileManager defaultManager] removeItemAtPath:dir error:NULL];
    }
    return result;
}

- (void)dealloc {
    if (drawer) [self stopDrawing];
    [self stopReading];
    if (popplerDoc) {
        g_object_unref((PopplerDocument *)popplerDoc);
        popplerDoc = NULL;
    }
    [pixels release];
    [standIn release];
    [baseColorSpace release];
    [sourceData release];
    [filePath release];
    [identityPath release];
    [fileName release];
    [formatLabel release];
    [fileModifiedDate release];
    [metaTitle release];
    [metaAuthor release];
    [metaSubject release];
    [metaKeywords release];
    [metaCreator release];
    [metaProducer release];
    [metaPDFVersion release];
    [metaCreationDate release];
    [metaModDate release];
    [pageStates release];
    [outlineItems release];
    [pageCache release];
    [pageCacheOrder release];
    [thumbCache release];
    [undoStack release];
    [redoStack release];
    [sourceVersion release];
    [lastSavedData release];
    [pdfPassword release];
    [pagesWithText release];
    [scannedPages release];
    [recognizedText release];
    [imageOwner release];
    [exportOperation release];
    [super dealloc];
}

// --- Getters ---

- (LPDocumentKind)kind { return kind; }
- (NSString *)filePath { return filePath; }
- (NSString *)identityPath { return identityPath ?: filePath; }
- (NSString *)fileName { return fileName; }
- (NSString *)formatLabel { return formatLabel; }
- (unsigned long long)fileSizeBytes { return fileSizeBytes; }
- (NSDate *)fileModifiedDate { return fileModifiedDate; }
- (NSUInteger)pageCount { return pageCount; }
- (BOOL)isDirty { return dirty; }

- (NSString *)metaTitle { return metaTitle ?: @""; }
- (NSString *)metaAuthor { return metaAuthor ?: @""; }
- (NSString *)metaSubject { return metaSubject ?: @""; }
- (NSString *)metaKeywords { return metaKeywords ?: @""; }
- (NSString *)metaCreator { return metaCreator ?: @""; }
- (NSString *)metaProducer { return metaProducer ?: @""; }
- (NSString *)metaPDFVersion { return metaPDFVersion ?: @""; }
- (NSString *)metaCreationDate { return metaCreationDate ?: @""; }
- (NSString *)metaModDate { return metaModDate ?: @""; }
- (BOOL)isEncrypted { return isEncrypted; }
- (BOOL)isLocked { return isLocked; }

- (NSInteger)imageWidth {
    if (kind != LPDocumentKindImage) return 0;
    NSSize s = [self displaySizeForPage:0];
    return (NSInteger)llround(s.width);
}
- (NSInteger)imageHeight {
    if (kind != LPDocumentKindImage) return 0;
    NSSize s = [self displaySizeForPage:0];
    return (NSInteger)llround(s.height);
}
- (NSInteger)imageBitsPerSample { return baseBitsPerSample; }
- (NSString *)imageColorSpace { return baseColorSpace ?: @"RGB"; }
- (CGFloat)imageDPI { return baseDPI; }
- (BOOL)imageHasAlpha { return baseHasAlpha; }
- (NSArray *)outlineItems { return outlineItems; }

- (NSUInteger)totalAnnotationCount {
    NSUInteger total = 0;
    for (LPPageState *st in pageStates) total += [st->annotations count];
    return total;
}

// --- Geometry & Transforms ---

- (NSSize)sourceSizeForPage:(NSUInteger)pageIndex {
    if (pageIndex >= pageCount) return NSZeroSize;
    if (kind == LPDocumentKindImage) {
        return NSMakeSize((CGFloat)baseWidth, (CGFloat)baseHeight);
    }
    if (kind == LPDocumentKindPDF && popplerDoc) {
        PopplerPage *page = poppler_document_get_page((PopplerDocument *)popplerDoc, (int)pageIndex);
        if (!page) return NSMakeSize(612, 792);
        double w = 612, h = 792;
        poppler_page_get_size(page, &w, &h);
        g_object_unref(page);
        return NSMakeSize((CGFloat)w, (CGFloat)h);
    }
    return NSZeroSize;
}

- (LPPageState *)stateForPage:(NSUInteger)pageIndex {
    if (pageIndex >= [pageStates count]) return nil;
    return [pageStates objectAtIndex:pageIndex];
}

- (NSSize)displaySizeForPage:(NSUInteger)pageIndex {
    if (pageIndex >= pageCount) return NSZeroSize;
    NSSize src = [self sourceSizeForPage:pageIndex];
    LPPageState *st = [pageStates objectAtIndex:pageIndex];
    CGFloat cw = st->hasCrop ? st->cropRect.size.width : src.width;
    CGFloat ch = st->hasCrop ? st->cropRect.size.height : src.height;
    NSInteger rot = ((st->rotationDegrees % 360) + 360) % 360;
    if (rot == 90 || rot == 270) return NSMakeSize(ch, cw);
    return NSMakeSize(cw, ch);
}

- (NSPoint)displayPointFromSourcePoint:(NSPoint)pt onPage:(NSUInteger)pageIndex {
    return [self displayPointFromSourcePoint:pt onPage:pageIndex sourceSize:[self sourceSizeForPage:pageIndex]];
}

- (NSPoint)displayPointFromSourcePoint:(NSPoint)pt onPage:(NSUInteger)pageIndex sourceSize:(NSSize)src {
    LPPageState *st = [self stateForPage:pageIndex];
    if (!st) return pt;
    NSRect c = st->hasCrop ? st->cropRect : NSMakeRect(0, 0, src.width, src.height);
    CGFloat cw = c.size.width, ch = c.size.height;
    CGFloat lx = pt.x - c.origin.x;
    CGFloat ly = pt.y - c.origin.y;
    if (st->flipHorizontal) lx = cw - lx;
    if (st->flipVertical) ly = ch - ly;
    NSInteger rot = ((st->rotationDegrees % 360) + 360) % 360;
    if (rot == 90)  return NSMakePoint(ch - ly, lx);
    if (rot == 180) return NSMakePoint(cw - lx, ch - ly);
    if (rot == 270) return NSMakePoint(ly, cw - lx);
    return NSMakePoint(lx, ly);
}

- (NSPoint)sourcePointFromDisplayPoint:(NSPoint)pt onPage:(NSUInteger)pageIndex {
    NSSize src = [self sourceSizeForPage:pageIndex];
    LPPageState *st = [self stateForPage:pageIndex];
    if (!st) return pt;
    NSRect c = st->hasCrop ? st->cropRect : NSMakeRect(0, 0, src.width, src.height);
    CGFloat cw = c.size.width, ch = c.size.height;
    NSInteger rot = ((st->rotationDegrees % 360) + 360) % 360;
    CGFloat lx = pt.x, ly = pt.y;
    if (rot == 90)       { lx = pt.y;      ly = ch - pt.x; }
    else if (rot == 180) { lx = cw - pt.x; ly = ch - pt.y; }
    else if (rot == 270) { lx = cw - pt.y; ly = pt.x; }
    if (st->flipHorizontal) lx = cw - lx;
    if (st->flipVertical) ly = ch - ly;
    return NSMakePoint(c.origin.x + lx, c.origin.y + ly);
}

- (NSRect)displayRectFromSourceRect:(NSRect)r onPage:(NSUInteger)pageIndex {
    NSPoint p1 = [self displayPointFromSourcePoint:NSMakePoint(NSMinX(r), NSMinY(r)) onPage:pageIndex];
    NSPoint p2 = [self displayPointFromSourcePoint:NSMakePoint(NSMaxX(r), NSMaxY(r)) onPage:pageIndex];
    return NSMakeRect(MIN(p1.x, p2.x), MIN(p1.y, p2.y), fabs(p2.x - p1.x), fabs(p2.y - p1.y));
}

- (NSRect)sourceRectFromDisplayRect:(NSRect)r onPage:(NSUInteger)pageIndex {
    NSPoint p1 = [self sourcePointFromDisplayPoint:NSMakePoint(NSMinX(r), NSMinY(r)) onPage:pageIndex];
    NSPoint p2 = [self sourcePointFromDisplayPoint:NSMakePoint(NSMaxX(r), NSMaxY(r)) onPage:pageIndex];
    return NSMakeRect(MIN(p1.x, p2.x), MIN(p1.y, p2.y), fabs(p2.x - p1.x), fabs(p2.y - p1.y));
}

// --- Image Pixel Pipeline (PRICE-inspired adjustments) ---

- (cairo_surface_t *)createAdjustedImageCairoSurface {
    if (kind != LPDocumentKindImage || !baseRGBA || baseWidth <= 0 || baseHeight <= 0) return NULL;
    cairo_surface_t *surf = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, (int)baseWidth, (int)baseHeight);
    if (cairo_surface_status(surf) != CAIRO_STATUS_SUCCESS) {
        cairo_surface_destroy(surf);
        return NULL;
    }
    int stride = cairo_image_surface_get_stride(surf);
    unsigned char *dst = cairo_image_surface_get_data(surf);

    float bright = adjustments.brightness * 120.0f;
    float c = adjustments.contrast;
    float contrastFactor = (c >= 0.0f) ? (1.0f + c * 2.0f) : (1.0f + c * 0.85f);
    float sat = 1.0f + adjustments.saturation;
    if (sat < 0.0f) sat = 0.0f;
    BOOL gray = adjustments.grayscale;
    BOOL inv = adjustments.invert;
    BOOL identity = LPAdjustmentsAreIdentity(adjustments);

    for (NSInteger y = 0; y < baseHeight; y++) {
        if (!(y%128) && [exportOperation isCancelled]) {
            cairo_surface_destroy(surf);
            return NULL;
        }
        const unsigned char *srow = baseRGBA + y * baseWidth * 4;
        uint32_t *drow = (uint32_t *)(dst + y * stride);
        for (NSInteger x = 0; x < baseWidth; x++) {
            float r = srow[x * 4 + 0];
            float g = srow[x * 4 + 1];
            float b = srow[x * 4 + 2];
            unsigned char a = srow[x * 4 + 3];

            if (!identity) {
                // Brightness & contrast
                r = (r - 127.5f) * contrastFactor + 127.5f + bright;
                g = (g - 127.5f) * contrastFactor + 127.5f + bright;
                b = (b - 127.5f) * contrastFactor + 127.5f + bright;

                // Rec. 709 luminance for saturation / grayscale
                float lum = 0.2126f * r + 0.7152f * g + 0.0722f * b;
                if (gray) {
                    r = g = b = lum;
                } else if (fabsf(sat - 1.0f) > 0.001f) {
                    r = lum + (r - lum) * sat;
                    g = lum + (g - lum) * sat;
                    b = lum + (b - lum) * sat;
                }
                if (inv) {
                    r = 255.0f - clampByte(r);
                    g = 255.0f - clampByte(g);
                    b = 255.0f - clampByte(b);
                }
            }

            unsigned char cr = clampByte(r);
            unsigned char cg = clampByte(g);
            unsigned char cb = clampByte(b);
            if (a < 255) {
                cr = (unsigned char)((cr * a + 127) / 255);
                cg = (unsigned char)((cg * a + 127) / 255);
                cb = (unsigned char)((cb * a + 127) / 255);
            }
            drow[x] = ((uint32_t)a << 24) | ((uint32_t)cr << 16) | ((uint32_t)cg << 8) | (uint32_t)cb;
        }
    }
    cairo_surface_mark_dirty(surf);
    return surf;
}

- (cairo_surface_t *)renderPageToCairoSurface:(NSUInteger)pageIndex
                                        scale:(CGFloat)scale
                           includeAnnotations:(BOOL)includeAnnotations
                                  forPrinting:(BOOL)forPrinting {
    if (pageIndex >= pageCount) return NULL;
    NSSize dsize = [self displaySizeForPage:pageIndex];
    NSSize ssize = [self sourceSizeForPage:pageIndex];
    if (dsize.width<=0 || dsize.height<=0 || !isfinite(dsize.width*scale) || !isfinite(dsize.height*scale) || scale<=0) return NULL;
    if (!forPrinting) {
        scale = MIN(scale, 8192./MAX(dsize.width,dsize.height));
        scale = MIN(scale, sqrt(12000000./(dsize.width*dsize.height)));
    } else if (dsize.width*scale>16384 || dsize.height*scale>16384) return NULL;
    int pxW = (int)MAX(1, llround(dsize.width * scale));
    int pxH = (int)MAX(1, llround(dsize.height * scale));

    cairo_surface_t *surf = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, pxW, pxH);
    if (cairo_surface_status(surf) != CAIRO_STATUS_SUCCESS) {
        cairo_surface_destroy(surf);
        return NULL;
    }
    cairo_t *cr = cairo_create(surf);

    if (kind == LPDocumentKindPDF) {
        // White paper backdrop
        cairo_set_source_rgb(cr, 1.0, 1.0, 1.0);
        cairo_paint(cr);
    } else {
        // Clear surface (transparent images keep alpha for PNG/TIFF export)
        cairo_set_operator(cr, CAIRO_OPERATOR_CLEAR);
        cairo_paint(cr);
        cairo_set_operator(cr, CAIRO_OPERATOR_OVER);
    }

    LPPageState *st = [pageStates objectAtIndex:pageIndex];
    cairo_save(cr);
    applyPageTransformToCairo(cr, st, ssize, scale);

    BOOL rendered = NO;
    if (kind == LPDocumentKindPDF && popplerDoc) {
        PopplerPage *page = poppler_document_get_page((PopplerDocument *)popplerDoc, (int)pageIndex);
        if (page) {
            rendered = YES;
            if (forPrinting) poppler_page_render_for_printing(page, cr);
            else poppler_page_render(page, cr);
            g_object_unref(page);
        }
    } else if (kind == LPDocumentKindImage) {
        cairo_surface_t *imgSurf = [self createAdjustedImageCairoSurface];
        if (imgSurf) {
            rendered = YES;
            cairo_set_source_surface(cr, imgSurf, 0.0, 0.0);
            cairo_pattern_set_filter(cairo_get_source(cr),
                scale > 1.5 ? CAIRO_FILTER_BILINEAR : CAIRO_FILTER_GOOD);
            cairo_paint(cr);
            cairo_surface_destroy(imgSurf);
        }
    }

    if (includeAnnotations) {
        for (LPAnnotation *a in st->annotations) {
            drawAnnotationCairo(cr, a);
        }
    }
    cairo_restore(cr);
    rendered = rendered && cairo_status(cr)==CAIRO_STATUS_SUCCESS;
    cairo_destroy(cr);
    if (!rendered) { cairo_surface_destroy(surf); return NULL; }
    return surf;
}

- (NSImage *)drawPage:(NSUInteger)pageIndex scale:(CGFloat)scale {
    cairo_surface_t *surf = [self renderPageToCairoSurface:pageIndex scale:scale includeAnnotations:YES forPrinting:NO];
    if (!surf) return nil;
    NSSize dsize = [self displaySizeForPage:pageIndex];
    NSImage *img = imageFromCairoARGB32Surface(surf, NSMakeSize(dsize.width * scale, dsize.height * scale));
    cairo_surface_destroy(surf);
    return img;
}

// A page that cannot be drawn is remembered too, or every redraw would try again.
- (void)keep:(NSImage *)image forKey:(NSString *)key page:(NSUInteger)pageIndex scale:(CGFloat)scale {
    id kept = image ? (id)image : [NSNull null];
    if (![key rangeOfString:@"@"].length) {
        if ([thumbCache count] >= 128) [thumbCache removeAllObjects];
        [thumbCache setObject:kept forKey:[NSNumber numberWithUnsignedInteger:pageIndex]];
        return;
    }
    if (standInPage == pageIndex) { [standIn release]; standIn = nil; }
    NSSize dsize = [self displaySizeForPage:pageIndex];
    if (![pageCache objectForKey:key]) [pageCacheOrder addObject:key];
    [pageCache setObject:kept forKey:key];
    // Retain fewer full-resolution zoom levels.
    while ([pageCacheOrder count] > (dsize.width*dsize.height*scale*scale>3000000 ? 2 : 10)) {
        [pageCache removeObjectForKey:[pageCacheOrder objectAtIndex:0]];
        [pageCacheOrder removeObjectAtIndex:0];
    }
}

- (NSImage *)renderedPage:(NSUInteger)pageIndex scale:(CGFloat)scale {
    if (pageIndex >= pageCount) return nil;
    // Reuse a render within one percentage point.
    NSString *key = [NSString stringWithFormat:@"%lu@%d", (unsigned long)pageIndex, (int)llround(scale * 100.0)];
    id cached = [pageCache objectForKey:key];
    if (!cached) {
        if (!drawer) [self keep:[self drawPage:pageIndex scale:scale] forKey:key page:pageIndex scale:scale];
        else if (![self askDrawer:key page:pageIndex scale:scale]) return [self standInForPage:pageIndex];
        cached = [pageCache objectForKey:key];
    }
    return cached == [NSNull null] ? nil : cached;
}

- (NSImage *)thumbnailForPage:(NSUInteger)pageIndex maxDimension:(CGFloat)maxDim {
    if (pageIndex >= pageCount) return nil;
    NSNumber *page = [NSNumber numberWithUnsignedInteger:pageIndex];
    id cached = [thumbCache objectForKey:page];
    if (!cached) {
        NSSize dsize = [self displaySizeForPage:pageIndex];
        CGFloat scale = MIN(1.0, maxDim / MAX(1.0, MAX(dsize.width, dsize.height)));
        NSString *key = [NSString stringWithFormat:@"%lu small", (unsigned long)pageIndex];
        if (!drawer) [self keep:[self drawPage:pageIndex scale:scale] forKey:key page:pageIndex scale:scale];
        else if (![self askDrawer:key page:pageIndex scale:scale]) return nil;
        cached = [thumbCache objectForKey:page];
    }
    return cached == [NSNull null] ? nil : cached;
}

- (void)invalidateCachesForPage:(NSUInteger)pageIndex {
    [self forgetDrawingsForPage:pageIndex];
    NSImage *was = drawer ? [self standInForPage:pageIndex] : nil;
    if (was) {
        [was retain];
        [standIn release];
        standIn = was;
        standInPage = pageIndex;
    }
    NSString *prefix = [NSString stringWithFormat:@"%lu@", (unsigned long)pageIndex];
    NSMutableArray *toRemove = [NSMutableArray array];
    for (NSString *k in pageCacheOrder) {
        if ([k hasPrefix:prefix]) [toRemove addObject:k];
    }
    for (NSString *k in toRemove) {
        [pageCache removeObjectForKey:k];
        [pageCacheOrder removeObject:k];
    }
    [thumbCache removeObjectForKey:[NSNumber numberWithUnsignedInteger:pageIndex]];
}

- (void)invalidateAllCaches {
    for (LPDrawing *job in [drawings allValues]) if (job->key) [self forgetDrawingsForPage:job->page];
    [standIn release];
    standIn = nil;
    [pageCache removeAllObjects];
    [pageCacheOrder removeAllObjects];
    [thumbCache removeAllObjects];
}

// --- Undo & Mutations ---

- (NSUInteger)revision { return revision; }
- (void)refreshDirtyState { dirty = revision != savedRevision; }
- (void)markSaved:(NSUInteger)value { savedRevision = value; dirty = revision != savedRevision; }

- (void)snapshotPage:(NSUInteger)pageIndex into:(NSMutableArray *)stack {
    LPUndoSnapshot *snap = [[[LPUndoSnapshot alloc] init] autorelease];
    snap->pageIndex = pageIndex;
    snap->revision = revision;
    snap->pageState = [[pageStates objectAtIndex:pageIndex] copy];
    snap->adjustments = adjustments;
    [stack addObject:snap];
    if ([stack count] > 40) [stack removeObjectAtIndex:0];
}

- (void)pushUndoForPage:(NSUInteger)pageIndex {
    [self snapshotPage:pageIndex into:undoStack];
    [redoStack removeAllObjects];
    revision = ++nextRevision;
}

- (BOOL)canUndo { return [undoStack count] > 0; }
- (BOOL)canRedo { return [redoStack count] > 0; }
- (NSUInteger)historyPage:(BOOL)forward {
    LPUndoSnapshot *snap = [(forward ? redoStack : undoStack) lastObject];
    return snap ? snap->pageIndex : NSNotFound;
}
- (void)snapshotFullDocumentInto:(NSMutableArray *)stack page:(NSUInteger)focusPage {
    LPUndoSnapshot *snap = [[[LPUndoSnapshot alloc] init] autorelease];
    snap->fullDocument = YES;
    snap->pageIndex = pageCount ? MIN(focusPage, pageCount - 1) : 0;
    snap->revision = revision;
    snap->adjustments = adjustments;
    snap->kind = kind;
    snap->pageCount = pageCount;
    snap->fileSizeBytes = fileSizeBytes;
    snap->pageStates = [[NSMutableArray alloc] initWithArray:pageStates copyItems:YES];
    snap->outlineItems = [[NSMutableArray alloc] initWithArray:outlineItems];
    snap->sourceData = [sourceData retain];
    snap->pixels = [pixels retain];
    snap->baseRGBA = baseRGBA;
    snap->baseWidth = baseWidth;
    snap->baseHeight = baseHeight;
    snap->baseBitsPerSample = baseBitsPerSample;
    snap->baseSamplesPerPixel = baseSamplesPerPixel;
    snap->baseHasAlpha = baseHasAlpha;
    snap->baseColorSpace = [baseColorSpace copy];
    snap->baseDPI = baseDPI;
    snap->formatLabel = [formatLabel copy];
    [stack addObject:snap];
    if ([stack count] > 40) [stack removeObjectAtIndex:0];
}

- (void)applyFullSnapshot:(LPUndoSnapshot *)snap {
    BOOL hadDrawer = (drawer != nil);
    if (hadDrawer) [self stopDrawing];
    [self stopReading];
    if (popplerDoc) {
        g_object_unref((PopplerDocument *)popplerDoc);
        popplerDoc = NULL;
    }
    kind = snap->kind;
    pageCount = snap->pageCount;
    fileSizeBytes = snap->fileSizeBytes;
    adjustments = snap->adjustments;
    [pageStates release];
    pageStates = [[NSMutableArray alloc] initWithArray:snap->pageStates copyItems:YES];
    [outlineItems release];
    outlineItems = [[NSMutableArray alloc] initWithArray:snap->outlineItems];
    [sourceData release];
    sourceData = [snap->sourceData retain];
    [pixels release];
    pixels = [snap->pixels retain];
    baseRGBA = snap->baseRGBA;
    baseWidth = snap->baseWidth;
    baseHeight = snap->baseHeight;
    baseBitsPerSample = snap->baseBitsPerSample;
    baseSamplesPerPixel = snap->baseSamplesPerPixel;
    baseHasAlpha = snap->baseHasAlpha;
    [baseColorSpace release];
    baseColorSpace = [snap->baseColorSpace copy];
    baseDPI = snap->baseDPI;
    [formatLabel release];
    formatLabel = [snap->formatLabel copy];
    [pagesWithText removeAllObjects];
    [scannedPages removeAllObjects];
    [recognizedText removeAllObjects];
    if (kind == LPDocumentKindPDF && [sourceData length]) {
        popplerDoc = [self newPopplerWithPassword:pdfPassword error:NULL];
    }
    [self invalidateAllCaches];
    if (hadDrawer) [self setDrawsLater:YES];
}

- (BOOL)replaceContentsWithDocument:(LPDocument *)replacement currentPage:(NSUInteger)focusPage {
    if (!replacement || [replacement isLocked]) return NO;
    [self snapshotFullDocumentInto:undoStack page:focusPage];
    [redoStack removeAllObjects];
    LPUndoSnapshot *next = [[[LPUndoSnapshot alloc] init] autorelease];
    next->fullDocument = YES;
    next->pageIndex = replacement->pageCount ? MIN(focusPage, replacement->pageCount - 1) : 0;
    next->kind = replacement->kind;
    next->pageCount = replacement->pageCount;
    next->fileSizeBytes = replacement->fileSizeBytes;
    next->adjustments = replacement->adjustments;
    next->pageStates = [[NSMutableArray alloc] initWithArray:replacement->pageStates copyItems:YES];
    next->outlineItems = [[NSMutableArray alloc] initWithArray:replacement->outlineItems];
    next->sourceData = [replacement->sourceData retain];
    next->pixels = [replacement->pixels retain];
    next->baseRGBA = replacement->baseRGBA;
    next->baseWidth = replacement->baseWidth;
    next->baseHeight = replacement->baseHeight;
    next->baseBitsPerSample = replacement->baseBitsPerSample;
    next->baseSamplesPerPixel = replacement->baseSamplesPerPixel;
    next->baseHasAlpha = replacement->baseHasAlpha;
    next->baseColorSpace = [replacement->baseColorSpace copy];
    next->baseDPI = replacement->baseDPI;
    next->formatLabel = [replacement->formatLabel copy];
    [self applyFullSnapshot:next];
    revision = ++nextRevision;
    dirty = YES;
    return YES;
}

- (BOOL)restoreFrom:(NSMutableArray *)stack to:(NSMutableArray *)inverse {
    LPUndoSnapshot *snap = [stack lastObject];
    if (!snap) return NO;
    if (snap->fullDocument) {
        [self snapshotFullDocumentInto:inverse page:snap->pageIndex];
        [self applyFullSnapshot:snap];
        revision = snap->revision;
        dirty = revision != savedRevision;
        [stack removeLastObject];
        return YES;
    }
    [self snapshotPage:snap->pageIndex into:inverse];
    [pageStates replaceObjectAtIndex:snap->pageIndex withObject:snap->pageState];
    adjustments = snap->adjustments;
    revision = snap->revision;
    dirty = revision != savedRevision;
    [self invalidateCachesForPage:snap->pageIndex];
    [stack removeLastObject];
    return YES;
}
- (BOOL)undo { return [self restoreFrom:undoStack to:redoStack]; }
- (BOOL)redo { return [self restoreFrom:redoStack to:undoStack]; }

- (void)rotatePage:(NSUInteger)pageIndex byDegrees:(NSInteger)delta {
    if (pageIndex >= pageCount) return;
    [self pushUndoForPage:pageIndex];
    LPPageState *st = [pageStates objectAtIndex:pageIndex];
    st->rotationDegrees = ((st->rotationDegrees + delta) % 360 + 360) % 360;
    dirty = YES;
    [self invalidateCachesForPage:pageIndex];
}

- (void)flipPageHorizontal:(NSUInteger)pageIndex {
    if (pageIndex >= pageCount) return;
    [self pushUndoForPage:pageIndex];
    LPPageState *st = [pageStates objectAtIndex:pageIndex];
    st->flipHorizontal = !st->flipHorizontal;
    dirty = YES;
    [self invalidateCachesForPage:pageIndex];
}

- (void)flipPageVertical:(NSUInteger)pageIndex {
    if (pageIndex >= pageCount) return;
    [self pushUndoForPage:pageIndex];
    LPPageState *st = [pageStates objectAtIndex:pageIndex];
    st->flipVertical = !st->flipVertical;
    dirty = YES;
    [self invalidateCachesForPage:pageIndex];
}

- (void)applyCropDisplayRect:(NSRect)displayRect onPage:(NSUInteger)pageIndex {
    if (pageIndex >= pageCount) return;
    NSSize dsize = [self displaySizeForPage:pageIndex];
    NSRect clamped = NSIntersectionRect(displayRect, NSMakeRect(0, 0, dsize.width, dsize.height));
    if (clamped.size.width < 12.0 || clamped.size.height < 12.0) return;

    NSRect srcRect = [self sourceRectFromDisplayRect:clamped onPage:pageIndex];
    NSSize ssize = [self sourceSizeForPage:pageIndex];
    srcRect = NSIntersectionRect(srcRect, NSMakeRect(0, 0, ssize.width, ssize.height));
    if (srcRect.size.width < 12.0 || srcRect.size.height < 12.0) return;

    [self pushUndoForPage:pageIndex];
    LPPageState *st = [pageStates objectAtIndex:pageIndex];
    st->hasCrop = YES;
    st->cropRect = srcRect;
    dirty = YES;
    [self invalidateCachesForPage:pageIndex];
}

- (void)resetCropOnPage:(NSUInteger)pageIndex {
    if (pageIndex >= pageCount) return;
    LPPageState *st = [pageStates objectAtIndex:pageIndex];
    if (!st->hasCrop) return;
    [self pushUndoForPage:pageIndex];
    st->hasCrop = NO;
    st->cropRect = NSZeroRect;
    dirty = YES;
    [self invalidateCachesForPage:pageIndex];
}

- (LPImageAdjustments)imageAdjustments {
    return adjustments;
}

- (void)setImageAdjustments:(LPImageAdjustments)adj recordUndo:(BOOL)recordUndo {
    if (adj.brightness == adjustments.brightness && adj.contrast == adjustments.contrast &&
        adj.saturation == adjustments.saturation && adj.grayscale == adjustments.grayscale &&
        adj.invert == adjustments.invert) return;
    if (recordUndo) [self pushUndoForPage:0];
    adjustments = adj;
    dirty = YES;
    [self invalidateCachesForPage:0];
}

- (void)resetImageAdjustments {
    if (LPAdjustmentsAreIdentity(adjustments)) return;
    [self pushUndoForPage:0];
    adjustments = LPDefaultAdjustments();
    dirty = YES;
    [self invalidateCachesForPage:0];
}

// --- Annotations ---

- (NSArray *)annotationsForPage:(NSUInteger)pageIndex {
    if (pageIndex >= [pageStates count]) return [NSArray array];
    LPPageState *st = [pageStates objectAtIndex:pageIndex];
    return st->annotations;
}

- (LPAnnotation *)addAnnotation:(LPAnnotation *)annot {
    if (!annot) return nil;
    return [[self addAnnotations:[NSArray arrayWithObject:annot] onPage:annot->pageIndex] firstObject];
}

- (BOOL)allowsPDFAnnotations {
    return kind == LPDocumentKindPDF && popplerDoc && !isLocked &&
        (poppler_document_get_permissions(popplerDoc) & POPPLER_PERMISSIONS_OK_TO_ADD_NOTES);
}

- (NSArray *)addAnnotations:(NSArray *)annotations onPage:(NSUInteger)pageIndex {
    if (![annotations count] || pageIndex >= pageCount) return nil;
    [self pushUndoForPage:pageIndex];
    LPPageState *st = [pageStates objectAtIndex:pageIndex];
    NSMutableArray *added = [NSMutableArray arrayWithCapacity:[annotations count]];
    for (LPAnnotation *annot in annotations) {
        LPAnnotation *copy = [[annot copy] autorelease];
        copy->uid = ++nextAnnotationUID;
        copy->fromSourcePDF = NO;
        copy->pageIndex = pageIndex;
        [added addObject:copy];
    }
    [st->annotations addObjectsFromArray:added];
    dirty = YES;
    [self invalidateCachesForPage:pageIndex];
    return added;
}

- (BOOL)removeAnnotationWithUID:(NSUInteger)uid onPage:(NSUInteger)pageIndex {
    if (pageIndex >= pageCount) return NO;
    LPPageState *st = [pageStates objectAtIndex:pageIndex];
    for (NSUInteger i = 0; i < [st->annotations count]; i++) {
        LPAnnotation *a = [st->annotations objectAtIndex:i];
        if (a->uid == uid && !a->fromSourcePDF) {
            [self pushUndoForPage:pageIndex];
            [st->annotations removeObjectAtIndex:i];
            dirty = YES;
            [self invalidateCachesForPage:pageIndex];
            return YES;
        }
    }
    return NO;
}

- (void)clearUserAnnotationsOnPage:(NSUInteger)pageIndex {
    if (pageIndex >= pageCount) return;
    LPPageState *st = [pageStates objectAtIndex:pageIndex];
    BOOL hasUser = NO;
    for (LPAnnotation *a in st->annotations) {
        if (!a->fromSourcePDF) { hasUser = YES; break; }
    }
    if (!hasUser) return;
    [self pushUndoForPage:pageIndex];
    NSMutableArray *kept = [NSMutableArray array];
    for (LPAnnotation *a in st->annotations) {
        if (a->fromSourcePDF) [kept addObject:a];
    }
    [st->annotations setArray:kept];
    dirty = YES;
    [self invalidateCachesForPage:pageIndex];
}

// --- PDF Text & Search ---

- (NSArray *)searchText:(NSString *)query onPage:(NSUInteger)pageIndex {
    NSMutableArray *results = [NSMutableArray array];
    if (kind != LPDocumentKindPDF || !popplerDoc || ![query length] || pageIndex >= pageCount) return results;

    const char *q = [query UTF8String];
    PopplerDocument *pdoc = (PopplerDocument *)popplerDoc;
    PopplerPage *page = poppler_document_get_page(pdoc, (int)pageIndex);
    if (!page) return results;
    double pw = 0, ph = 0;
    poppler_page_get_size(page, &pw, &ph);
    GList *matches = poppler_page_find_text_with_options(page, q, POPPLER_FIND_DEFAULT);
    for (GList *l = matches; l != NULL; l = l->next) {
        PopplerRectangle *pr = (PopplerRectangle *)l->data;
        if (!pr) continue;
        LPSearchMatch *m = [[[LPSearchMatch alloc] init] autorelease];
        m->pageIndex = pageIndex;
        // Poppler find_text returns bottom-left PDF user coordinates
        m->rect = NSMakeRect(pr->x1, ph - pr->y2,
                             MAX(2.0, pr->x2 - pr->x1),
                             MAX(2.0, pr->y2 - pr->y1));
        [results addObject:m];
    }
    g_list_free_full(matches, (GDestroyNotify)poppler_rectangle_free);
    g_object_unref(page);
    return [results count] ? results : [self recognizedMatchesFor:query onPage:pageIndex];
}

- (NSArray *)recognizedMatchesFor:(NSString *)query onPage:(NSUInteger)pageIndex {
    NSString *recognized = [self recognizedTextForPage:pageIndex];
    if (![query length] || !recognized ||
        [recognized rangeOfString:query options:NSCaseInsensitiveSearch].location == NSNotFound) return [NSArray array];
    LPSearchMatch *m = [[[LPSearchMatch alloc] init] autorelease];
    m->pageIndex = pageIndex;
    m->rect.size = [self sourceSizeForPage:pageIndex];
    m->wholePage = YES;
    return [NSArray arrayWithObject:m];
}

- (NSArray *)searchText:(NSString *)query {
    NSMutableArray *results = [NSMutableArray array];
    if (kind != LPDocumentKindPDF || !popplerDoc || ![query length]) return results;
    for (NSUInteger i = 0; i < pageCount; i++) {
        NSArray *pageMatches = [self searchText:query onPage:i];
        if ([pageMatches count]) [results addObjectsFromArray:pageMatches];
    }
    return results;
}

- (NSString *)textForPage:(NSUInteger)pageIndex {
    if (kind != LPDocumentKindPDF || !popplerDoc || pageIndex >= pageCount) return @"";
    if (drawer) return [self promptTextForPage:pageIndex];
    PopplerPage *page = poppler_document_get_page((PopplerDocument *)popplerDoc, (int)pageIndex);
    if (!page) return @"";
    char *txt = poppler_page_get_text(page);
    NSString *res = txt ? [NSString stringWithUTF8String:txt] : @"";
    if (txt) g_free(txt);
    g_object_unref(page);
    return res;
}

// --- Scanned Pages & Recognized Text ---

- (BOOL)canReadPage:(NSUInteger)pageIndex {
    return kind == LPDocumentKindPDF && popplerDoc && !isLocked && pageIndex < pageCount;
}

- (BOOL)hasEmbeddedTextOnPage:(NSUInteger)pageIndex {
    if (![self canReadPage:pageIndex]) return NO;
    NSNumber *key = [NSNumber numberWithUnsignedInteger:pageIndex];
    NSNumber *known = [pagesWithText objectForKey:key];
    if (!known && drawer) {
        [self askDrawer:nil page:pageIndex scale:1];
        return [[pagesWithText objectForKey:key] boolValue];
    }
    if (!known) {
        NSMutableCharacterSet *blank = [[[NSCharacterSet whitespaceAndNewlineCharacterSet] mutableCopy] autorelease];
        [blank formUnionWithCharacterSet:[NSCharacterSet controlCharacterSet]];
        known = [NSNumber numberWithBool:
            [[[self textForPage:pageIndex] stringByTrimmingCharactersInSet:blank] length] > 0];
        if (!pagesWithText) pagesWithText = [NSMutableDictionary new];
        [pagesWithText setObject:known forKey:key];
    }
    return [known boolValue];
}

// Draws the source page small, without edits, and looks for anything besides one flat color.
static BOOL pageShowsInk(PopplerPage *page) {
    double w = 0, h = 0;
    poppler_page_get_size(page, &w, &h);
    double scale = 96.0 / MAX(1.0, MAX(w, h));
    int pxW = MAX(1, (int)lround(w * scale)), pxH = MAX(1, (int)lround(h * scale));
    cairo_surface_t *surf = cairo_image_surface_create(CAIRO_FORMAT_RGB24, pxW, pxH);
    cairo_t *cr = cairo_create(surf);
    cairo_set_source_rgb(cr, 1, 1, 1);
    cairo_paint(cr);
    cairo_scale(cr, scale, scale);
    poppler_page_render(page, cr);
    cairo_destroy(cr);
    cairo_surface_flush(surf);
    const unsigned char *data = cairo_image_surface_get_data(surf);
    int stride = cairo_image_surface_get_stride(surf), low = 255, high = 0;
    for (int y = 0; data && y < pxH && high - low <= 12; y++) {
        const uint32_t *row = (const uint32_t *)(data + y * stride);
        for (int x = 0; x < pxW; x++)
            for (int shift = 0; shift < 24; shift += 8) {
                int value = (row[x] >> shift) & 0xff;
                low = MIN(low, value);
                high = MAX(high, value);
            }
    }
    cairo_surface_destroy(surf);
    return high - low > 12;
}

- (BOOL)isScannedPage:(NSUInteger)pageIndex {
    if (![self canReadPage:pageIndex] || [self hasEmbeddedTextOnPage:pageIndex]) return NO;
    NSNumber *key = [NSNumber numberWithUnsignedInteger:pageIndex];
    NSNumber *known = [scannedPages objectForKey:key];
    if (!known && !drawer) {
        PopplerPage *page = poppler_document_get_page((PopplerDocument *)popplerDoc, (int)pageIndex);
        if (!page) return NO;
        GList *images = poppler_page_get_image_mapping(page);
        known = [NSNumber numberWithBool:images || pageShowsInk(page)];
        if (images) poppler_page_free_image_mapping(images);
        g_object_unref(page);
        if (!scannedPages) scannedPages = [NSMutableDictionary new];
        [scannedPages setObject:known forKey:key];
    }
    return [known boolValue];
}

- (NSString *)recognizedTextForPage:(NSUInteger)pageIndex {
    return [recognizedText objectForKey:[NSNumber numberWithUnsignedInteger:pageIndex]];
}

- (void)setRecognizedText:(NSString *)text forPage:(NSUInteger)pageIndex {
    if (![self canReadPage:pageIndex]) return;
    NSNumber *key = [NSNumber numberWithUnsignedInteger:pageIndex];
    if (!recognizedText) recognizedText = [NSMutableDictionary new];
    if (text) [recognizedText setObject:[[text copy] autorelease] forKey:key];
    else [recognizedText removeObjectForKey:key];
}

- (NSString *)readableTextForPage:(NSUInteger)pageIndex {
    NSString *found = [self hasEmbeddedTextOnPage:pageIndex] ? nil : [self recognizedTextForPage:pageIndex];
    return [found length] ? found : [self textForPage:pageIndex];
}

- (NSString *)password { return pdfPassword; }
- (BOOL)sourceHasChanged { return ![LPFileVersion(filePath) isEqual:sourceVersion]; }

NSString *LPWriteRecognizedTextDraft(NSString *document, NSUInteger page, NSString *text, NSString **reason) {
    if (reason) *reason = @"Could not save the draft. Check free space in your home folder.";
    const char *configured = getenv("XDG_STATE_HOME");
    NSString *state = configured && configured[0] == '/' ? [NSString stringWithUTF8String:configured]
        : [NSHomeDirectory() stringByAppendingPathComponent:@".local/state"];
    NSString *folder = [state stringByAppendingPathComponent:@"lumenstep/preview-ocr"];
    [[NSFileManager defaultManager] createDirectoryAtPath:folder withIntermediateDirectories:YES
        attributes:[NSDictionary dictionaryWithObject:[NSNumber numberWithInt:0700] forKey:NSFilePosixPermissions]
             error:NULL];
    int dir = open([folder fileSystemRepresentation], O_DIRECTORY|O_RDONLY|O_NOFOLLOW|O_CLOEXEC);
    if (dir < 0) return nil;
    fchmod(dir, 0700);

    // Leave room in a 255-byte name for the page and a copy number.
    NSString *stem = [document stringByDeletingPathExtension];
    while ([stem lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > 200)
        stem = [stem substringToIndex:[stem rangeOfComposedCharacterSequenceAtIndex:[stem length] - 1].location];
    NSString *base = [NSString stringWithFormat:@"%@ - Page %lu", stem, (unsigned long)page], *file = nil;
    int fd = -1;
    for (int copy = 1; copy < 1000; copy++) {
        file = [base stringByAppendingString:copy > 1 ? [NSString stringWithFormat:@" %d.md", copy] : @".md"];
        fd = openat(dir, [file fileSystemRepresentation], O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC, 0600);
        if (fd >= 0 || errno != EEXIST) break;
    }
    if (fd < 0) { close(dir); return nil; }
    NSData *body = [[NSString stringWithFormat:@"# %@ — Page %lu\n\n%@", document, (unsigned long)page, text]
        dataUsingEncoding:NSUTF8StringEncoding];
    const char *bytes = [body bytes];
    size_t left = [body length];
    while (left) {
        ssize_t wrote = write(fd, bytes, left);
        if (wrote < 0 && errno == EINTR) continue;
        if (wrote <= 0) break;
        bytes += wrote;
        left -= wrote;
    }
    BOOL saved = !left && !fsync(fd);
    if (close(fd)) saved = NO;
    if (!saved) unlinkat(dir, [file fileSystemRepresentation], 0);
    close(dir);
    return saved ? [folder stringByAppendingPathComponent:file] : nil;
}

// --- Safe Atomic Save As / Export ---

- (BOOL)canUseNativePopplerSave {
    if (kind != LPDocumentKindPDF || !popplerDoc || isEncrypted) return NO;
    for (LPPageState *st in pageStates) {
        if (st->rotationDegrees != 0 || st->flipHorizontal || st->flipVertical || st->hasCrop) {
            return NO;
        }
        for (LPAnnotation *a in st->annotations) {
            if (a->fromSourcePDF) continue;
            // Arrow and Freehand render with custom vector styling via Cairo PDF export
            if (a->tool == LPToolArrow || a->tool == LPToolFreehand) return NO;
        }
    }
    return YES;
}

- (BOOL)saveNativePopplerPDFToTempPath:(NSString *)tmpPath error:(NSError **)outError {
    GError *gerr = NULL;
    PopplerDocument *cloneDoc = [self newPopplerWithPassword:nil error:&gerr];
    if (!cloneDoc) {
        if (outError) *outError = LPMakeError(402, LPNotMade);
        if (gerr) g_error_free(gerr);
        return NO;
    }

    for (NSUInteger i = 0; i < pageCount; i++) {
        LPPageState *st = [pageStates objectAtIndex:i];
        PopplerPage *page = poppler_document_get_page(cloneDoc, (int)i);
        if (!page || [exportOperation isCancelled]) {
            if (page) g_object_unref(page);
            g_object_unref(cloneDoc);
            if (outError) *outError = LPMakeError(405, LPNotMade);
            return NO;
        }
        double pw = 0, ph = 0;
        poppler_page_get_size(page, &pw, &ph);
        for (LPAnnotation *a in st->annotations) {
            if (a->fromSourcePDF) continue;
            PopplerRectangle pr;
            pr.x1 = a->rect.origin.x;
            pr.x2 = a->rect.origin.x + MAX(8.0, a->rect.size.width);
            pr.y1 = ph - (a->rect.origin.y + MAX(8.0, a->rect.size.height));
            pr.y2 = ph - a->rect.origin.y;
            PopplerColor pcol = popplerColorFromHex(a->colorHex);
            PopplerAnnot *pa = NULL;

            if (a->tool == LPToolNote) {
                pa = poppler_annot_text_new(cloneDoc, &pr);
            } else if (a->tool == LPToolText) {
                pa = poppler_annot_free_text_new(cloneDoc, &pr);
            } else if (a->tool == LPToolHighlight) {
                PopplerQuadrilateral quad;
                quad.p1.x = pr.x1; quad.p1.y = pr.y2;
                quad.p2.x = pr.x2; quad.p2.y = pr.y2;
                quad.p3.x = pr.x1; quad.p3.y = pr.y1;
                quad.p4.x = pr.x2; quad.p4.y = pr.y1;
                GArray *quads = g_array_new(FALSE, FALSE, sizeof(PopplerQuadrilateral));
                g_array_append_val(quads, quad);
                pa = poppler_annot_text_markup_new_highlight(cloneDoc, &pr, quads);
                g_array_unref(quads);
            } else if (a->tool == LPToolRectangle) {
                pa = poppler_annot_square_new(cloneDoc, &pr);
            } else if (a->tool == LPToolEllipse) {
                pa = poppler_annot_circle_new(cloneDoc, &pr);
            }

            if (pa) {
                poppler_annot_set_color(pa, &pcol);
                if ([a->text length]) {
                    poppler_annot_set_contents(pa, [a->text UTF8String]);
                }
                poppler_page_add_annot(page, pa);
                g_object_unref(pa);
            }
        }
        g_object_unref(page);
        if (exportProgressFn && pageCount > 1) {
            exportProgressFn(i + 1, pageCount, exportProgressCtx);
        }
    }

    gchar *dstUri = g_filename_to_uri([tmpPath fileSystemRepresentation], NULL, &gerr);
    if (!dstUri) {
        g_object_unref(cloneDoc);
        if (outError) *outError = LPMakeError(403, LPNotMade);
        if (gerr) g_error_free(gerr);
        return NO;
    }

    gboolean saved = poppler_document_save(cloneDoc, dstUri, &gerr);
    g_free(dstUri);
    g_object_unref(cloneDoc);
    if (!saved) {
        if (outError) *outError = LPMakeError(404, LPNotMade);
        if (gerr) g_error_free(gerr);
        return NO;
    }
    return YES;
}

- (BOOL)exportCairoPDFToTempPath:(NSString *)tmpPath error:(NSError **)outError {
    NSSize firstSize = [self displaySizeForPage:0];
    double initW = MAX(1.0, firstSize.width);
    double initH = MAX(1.0, firstSize.height);
    if (kind == LPDocumentKindImage) {
        double dpi = baseDPI > 1.0 ? baseDPI : 72.0;
        initW = initW * 72.0 / dpi;
        initH = initH * 72.0 / dpi;
    }

    cairo_surface_t *pdfSurf = cairo_pdf_surface_create([tmpPath fileSystemRepresentation], initW, initH);
    if (cairo_surface_status(pdfSurf) != CAIRO_STATUS_SUCCESS) {
        cairo_surface_destroy(pdfSurf);
        if (outError) *outError = LPSaveTrouble(410, errno, tmpPath);
        return NO;
    }

    if ([metaTitle length]) {
        cairo_pdf_surface_set_metadata(pdfSurf, CAIRO_PDF_METADATA_TITLE, [metaTitle UTF8String]);
    }
    if ([metaAuthor length]) {
        cairo_pdf_surface_set_metadata(pdfSurf, CAIRO_PDF_METADATA_AUTHOR, [metaAuthor UTF8String]);
    }
    if ([metaSubject length]) {
        cairo_pdf_surface_set_metadata(pdfSurf, CAIRO_PDF_METADATA_SUBJECT, [metaSubject UTF8String]);
    }
    cairo_pdf_surface_set_metadata(pdfSurf, CAIRO_PDF_METADATA_CREATOR, "Lumen Preview");

    cairo_t *cr = cairo_create(pdfSurf);
    cairo_surface_t *imgSurf = (kind == LPDocumentKindImage) ? [self createAdjustedImageCairoSurface] : NULL;

    BOOL complete = kind == LPDocumentKindPDF || imgSurf != NULL;
    for (NSUInteger i = 0; complete && i < pageCount; i++) {
        if ([exportOperation isCancelled]) { complete = NO; break; }
        NSSize dsize = [self displaySizeForPage:i];
        NSSize ssize = [self sourceSizeForPage:i];
        double outW = MAX(1.0, dsize.width);
        double outH = MAX(1.0, dsize.height);
        double scale = 1.0;
        if (kind == LPDocumentKindImage) {
            double dpi = baseDPI > 1.0 ? baseDPI : 72.0;
            scale = 72.0 / dpi;
            outW *= scale;
            outH *= scale;
        }
        cairo_pdf_surface_set_size(pdfSurf, outW, outH);

        LPPageState *st = [pageStates objectAtIndex:i];
        cairo_save(cr);
        // Clip output page cleanly
        cairo_rectangle(cr, 0.0, 0.0, outW, outH);
        cairo_clip(cr);

        applyPageTransformToCairo(cr, st, ssize, scale);
        if (kind == LPDocumentKindPDF && popplerDoc) {
            PopplerPage *page = poppler_document_get_page((PopplerDocument *)popplerDoc, (int)i);
            if (page) {
                poppler_page_render_for_printing(page, cr);
                g_object_unref(page);
            } else complete = NO;
        } else if (kind == LPDocumentKindImage && imgSurf) {
            cairo_set_source_surface(cr, imgSurf, 0.0, 0.0);
            cairo_paint(cr);
        }

        for (LPAnnotation *a in st->annotations) {
            drawAnnotationCairo(cr, a);
        }
        cairo_restore(cr);
        cairo_show_page(cr);
        if (exportProgressFn && pageCount > 1) {
            exportProgressFn(i + 1, pageCount, exportProgressCtx);
        }
    }

    if (imgSurf) cairo_surface_destroy(imgSurf);
    complete = complete && cairo_status(cr)==CAIRO_STATUS_SUCCESS;
    cairo_destroy(cr);
    cairo_surface_finish(pdfSurf);
    cairo_status_t st = cairo_surface_status(pdfSurf);
    cairo_surface_destroy(pdfSurf);
    if (!complete) {
        if (outError) *outError = LPMakeError(412, @"Not every page could be drawn, so no copy was saved. The PDF may be damaged.");
        return NO;
    }
    if (st != CAIRO_STATUS_SUCCESS) {
        if (outError) *outError = st == CAIRO_STATUS_WRITE_ERROR ? LPSaveTrouble(411, ENOSPC, tmpPath) : LPMakeError(411, LPNotMade);
        return NO;
    }
    return YES;
}

- (BOOL)saveAsPDFToPath:(NSString *)destPath error:(NSError **)outError {
    NSString *tmpPath = nil;
    int fd = -1;
    if (!LPCreateAtomicTempFile(destPath, &tmpPath, &fd, outError)) return NO;
    // Close fd before Poppler/Cairo writes by path, then commit re-opens & fsyncs
    close(fd);
    fd = -1;

    BOOL ok = NO;
    if ([self canUseNativePopplerSave]) {
        ok = [self saveNativePopplerPDFToTempPath:tmpPath error:outError];
    } else {
        ok = [self exportCairoPDFToTempPath:tmpPath error:outError];
    }

    if (!ok) {
        LPAbortAtomicTempFile(tmpPath, -1);
        return NO;
    }
    return LPCommitAtomicTempFile(tmpPath, -1, destPath, outError);
}

- (BOOL)exportPage:(NSUInteger)pageIndex
       toImagePath:(NSString *)destPath
            format:(LPExportFormat)format
           quality:(float)quality
             error:(NSError **)outError {
    if (pageIndex >= pageCount) {
        if (outError) *outError = LPMakeError(420, LPNotMade);
        return NO;
    }
    // Render PDFs at 2x (144 DPI) for crisp raster export; images at 1x native pixels
    CGFloat exportScale = (kind == LPDocumentKindPDF) ? 2.0 : 1.0;
    cairo_surface_t *surf = [self renderPageToCairoSurface:pageIndex
                                                     scale:exportScale
                                        includeAnnotations:YES
                                               forPrinting:YES];
    if (!surf) {
        if (outError) *outError = LPMakeError(421, LPNotMade);
        return NO;
    }

    if (format == LPExportFormatPNG) {
        NSString *tmpPath = nil;
        int fd = -1;
        if (!LPCreateAtomicTempFile(destPath, &tmpPath, &fd, outError)) {
            cairo_surface_destroy(surf);
            return NO;
        }
        close(fd);
        cairo_status_t st = cairo_surface_write_to_png(surf, [tmpPath fileSystemRepresentation]);
        cairo_surface_destroy(surf);
        if (st != CAIRO_STATUS_SUCCESS) {
            LPAbortAtomicTempFile(tmpPath, -1);
            if (outError) *outError = st == CAIRO_STATUS_WRITE_ERROR ? LPSaveTrouble(422, ENOSPC, destPath) : LPMakeError(422, LPNotMade);
            return NO;
        }
        return LPCommitAtomicTempFile(tmpPath, -1, destPath, outError);
    }

    BOOL opaqueWhite = (format == LPExportFormatJPEG);
    NSBitmapImageRep *rep = bitmapRepFromCairoARGB32Surface(surf, opaqueWhite);
    cairo_surface_destroy(surf);
    if (!rep) {
        if (outError) *outError = LPMakeError(423, LPNotMade);
        return NO;
    }

    NSData *encoded = nil;
    if (format == LPExportFormatJPEG) {
        NSDictionary *props = [NSDictionary dictionaryWithObject:[NSNumber numberWithFloat:MAX(0.1f, MIN(1.0f, quality))]
                                                          forKey:NSImageCompressionFactor];
        encoded = [rep representationUsingType:NSJPEGFileType properties:props];
    } else if (format == LPExportFormatTIFF) {
        encoded = [rep representationUsingType:NSTIFFFileType properties:nil];
    } else {
        encoded = [rep representationUsingType:NSPNGFileType properties:nil];
    }

    if (![encoded length]) {
        if (outError) *outError = LPMakeError(424, LPNotMade);
        return NO;
    }
    return LPWriteDataAtomically(encoded, destPath, outError);
}

- (BOOL)exportToPath:(NSString *)destPath
              format:(LPExportFormat)format
         currentPage:(NSUInteger)pageIndex
             quality:(float)quality
               error:(NSError **)outError {
    if (format == LPExportFormatPDF) {
        return [self saveAsPDFToPath:destPath error:outError];
    }
    return [self exportPage:pageIndex toImagePath:destPath format:format quality:quality error:outError];
}


// Only the mutable editing state is copied. The image buffer stays immutable.
// A PDF renderer gets a separate Poppler instance on its worker thread.
- (LPDocument *)exportSnapshot {
    LPDocument *copy = [[[LPDocument alloc] init] autorelease];
    copy->filePath = [filePath copy];
    copy->fileName = [fileName copy];
    copy->sourceVersion = [sourceVersion copy];
    copy->pageCount = pageCount;
    copy->pageStates = [[NSMutableArray alloc] initWithArray:pageStates copyItems:YES];
    copy->kind = kind;
    copy->adjustments = adjustments;
    copy->pixels = [pixels retain];
    copy->baseRGBA = baseRGBA;
    copy->baseWidth = baseWidth;
    copy->baseHeight = baseHeight;
    copy->baseDPI = baseDPI;
    copy->metaTitle = [metaTitle copy];
    copy->metaAuthor = [metaAuthor copy];
    copy->metaSubject = [metaSubject copy];
    copy->imageOwner = [self retain];
    copy->isEncrypted = isEncrypted;
    copy->pdfPassword = [pdfPassword copy];
    copy->sourceData = [sourceData retain];
    copy->pageCache = [[NSMutableDictionary alloc] init];
    copy->pageCacheOrder = [[NSMutableArray alloc] init];
    copy->thumbCache = [[NSMutableDictionary alloc] init];
    return copy;
}

static void lpGrayscaleCairoARGB32Surface(cairo_surface_t *surf) {
    if (!surf || cairo_surface_status(surf) != CAIRO_STATUS_SUCCESS) return;
    cairo_surface_flush(surf);
    int w = cairo_image_surface_get_width(surf);
    int h = cairo_image_surface_get_height(surf);
    int stride = cairo_image_surface_get_stride(surf);
    unsigned char *data = cairo_image_surface_get_data(surf);
    if (!data || w <= 0 || h <= 0) return;
    for (int y = 0; y < h; y++) {
        uint32_t *row = (uint32_t *)(data + y * stride);
        for (int x = 0; x < w; x++) {
            uint32_t px = row[x];
            uint32_t a = (px >> 24) & 0xff;
            uint32_t r = (px >> 16) & 0xff;
            uint32_t g = (px >> 8) & 0xff;
            uint32_t b = px & 0xff;
            uint32_t lum = (2126u * r + 7152u * g + 722u * b + 5000u) / 10000u;
            if (lum > a) lum = a;
            row[x] = (a << 24) | (lum << 16) | (lum << 8) | lum;
        }
    }
    cairo_surface_mark_dirty(surf);
}

static int lpGrayscaleHex(int hex) {
    int r = (hex >> 16) & 0xff;
    int g = (hex >> 8) & 0xff;
    int b = hex & 0xff;
    int lum = (int)((2126 * r + 7152 * g + 722 * b + 5000) / 10000);
    if (lum < 0) lum = 0;
    if (lum > 255) lum = 255;
    return (lum << 16) | (lum << 8) | lum;
}

static cairo_status_t lpCairoWriteToNSData(void *closure, const unsigned char *data, unsigned int length) {
    NSMutableData *out = (NSMutableData *)closure;
    if (!out) return CAIRO_STATUS_WRITE_ERROR;
    if (length > 0 && data) [out appendBytes:data length:length];
    return CAIRO_STATUS_SUCCESS;
}

- (BOOL)ensurePopplerLoaded {
    if (kind != LPDocumentKindPDF) return YES;
    if (popplerDoc) return YES;
    popplerDoc = [self newPopplerWithPassword:pdfPassword error:NULL];
    return popplerDoc != NULL;
}

static NSRect lpFittedPrintBox(NSSize docPoints, NSRect printableRect, CGFloat scaleFactor, BOOL fitToPrintable, CGFloat *outScale) {
    CGFloat dw = MAX(1.0, docPoints.width);
    CGFloat dh = MAX(1.0, docPoints.height);
    CGFloat s = fitToPrintable
        ? MIN(NSWidth(printableRect) / dw, NSHeight(printableRect) / dh)
        : MAX(0.1, MIN(4.0, scaleFactor));
    if (!isfinite(s) || s <= 0.0) s = 1.0;
    if (outScale) *outScale = s;
    CGFloat w = dw * s;
    CGFloat h = dh * s;
    CGFloat x = NSMinX(printableRect) + (NSWidth(printableRect) - w) * 0.5;
    CGFloat y = NSMinY(printableRect) + (NSHeight(printableRect) - h) * 0.5;
    return NSMakeRect(x, y, w, h);
}

- (void)drawPrintPage:(NSUInteger)pageIndex
               inRect:(NSRect)printableRect
          scaleFactor:(CGFloat)scaleFactor
       fitToPrintable:(BOOL)fitToPrintable
   includeAnnotations:(BOOL)includeAnnotations
           monochrome:(BOOL)monochrome {
    if (pageIndex >= pageCount || NSIsEmptyRect(printableRect)) return;
    if (![self ensurePopplerLoaded]) return;

    NSSize dsize = [self displaySizeForPage:pageIndex];
    if (dsize.width <= 0 || dsize.height <= 0) return;
    CGFloat baseScale = 1.0;
    if (kind == LPDocumentKindImage) {
        CGFloat dpi = baseDPI > 1.0 ? baseDPI : 72.0;
        baseScale = 72.0 / dpi;
    }
    NSSize docPts = NSMakeSize(dsize.width * baseScale, dsize.height * baseScale);
    CGFloat appliedScale = 1.0;
    NSRect destBox = lpFittedPrintBox(docPts, printableRect, scaleFactor, fitToPrintable, &appliedScale);

    CGFloat renderScale = MAX(0.25, MIN(2.5, (NSWidth(destBox) / MAX(1.0, dsize.width)) * 2.0));
    cairo_surface_t *surf = [self renderPageToCairoSurface:pageIndex
                                                     scale:renderScale
                                        includeAnnotations:includeAnnotations
                                               forPrinting:YES];
    if (!surf) return;
    if (monochrome) lpGrayscaleCairoARGB32Surface(surf);
    NSImage *img = imageFromCairoARGB32Surface(surf, destBox.size);
    cairo_surface_destroy(surf);
    if (!img) return;

    [NSGraphicsContext saveGraphicsState];
    NSRectClip(printableRect);
    [img drawInRect:destBox
           fromRect:NSZeroRect
          operation:NSCompositeSourceOver
           fraction:1.0
     respectFlipped:YES
              hints:nil];
    [NSGraphicsContext restoreGraphicsState];
}

- (NSData *)printPDFDataForPages:(NSArray *)oneBasedPages
                       paperSize:(NSSize)paperSize
                   printableRect:(NSRect)printableRect
                     scaleFactor:(CGFloat)scaleFactor
                  fitToPrintable:(BOOL)fitToPrintable
              includeAnnotations:(BOOL)includeAnnotations
                      monochrome:(BOOL)monochrome
                           error:(NSString **)outError {
    if (outError) *outError = nil;
    if (![oneBasedPages count] || pageCount == 0) {
        if (outError) *outError = @"No pages selected to print.";
        return nil;
    }
    if (![self ensurePopplerLoaded]) {
        if (outError) *outError = @"Could not open PDF document for printing.";
        return nil;
    }

    double pw = MAX(36.0, paperSize.width);
    double ph = MAX(36.0, paperSize.height);
    NSMutableData *pdfData = [NSMutableData dataWithCapacity:32768];
    cairo_surface_t *pdfSurf = cairo_pdf_surface_create_for_stream(lpCairoWriteToNSData, pdfData, pw, ph);
    if (cairo_surface_status(pdfSurf) != CAIRO_STATUS_SUCCESS) {
        cairo_surface_destroy(pdfSurf);
        if (outError) *outError = @"Could not initialize PDF print stream.";
        return nil;
    }
    if ([metaTitle length]) {
        cairo_pdf_surface_set_metadata(pdfSurf, CAIRO_PDF_METADATA_TITLE, [metaTitle UTF8String]);
    }
    cairo_pdf_surface_set_metadata(pdfSurf, CAIRO_PDF_METADATA_CREATOR, "Lumen Preview");

    LPImageAdjustments savedAdj = adjustments;
    if (kind == LPDocumentKindImage && monochrome) {
        adjustments.grayscale = YES;
    }
    cairo_surface_t *imgSurf = (kind == LPDocumentKindImage) ? [self createAdjustedImageCairoSurface] : NULL;
    adjustments = savedAdj;

    cairo_t *cr = cairo_create(pdfSurf);
    BOOL ok = (kind == LPDocumentKindPDF || imgSurf != NULL);

    for (NSNumber *num in oneBasedPages) {
        if (!ok) break;
        NSUInteger oneBased = [num unsignedIntegerValue];
        if (oneBased < 1 || oneBased > pageCount) continue;
        NSUInteger idx = oneBased - 1;

        cairo_pdf_surface_set_size(pdfSurf, pw, ph);
        NSSize dsize = [self displaySizeForPage:idx];
        NSSize ssize = [self sourceSizeForPage:idx];
        CGFloat baseScale = 1.0;
        if (kind == LPDocumentKindImage) {
            CGFloat dpi = baseDPI > 1.0 ? baseDPI : 72.0;
            baseScale = 72.0 / dpi;
        }
        NSSize docPts = NSMakeSize(MAX(1.0, dsize.width * baseScale), MAX(1.0, dsize.height * baseScale));
        CGFloat fitScale = 1.0;
        NSRect destBox = lpFittedPrintBox(docPts, printableRect, scaleFactor, fitToPrintable, &fitScale);
        double totalScale = baseScale * fitScale;

        cairo_save(cr);
        cairo_set_source_rgb(cr, 1.0, 1.0, 1.0);
        cairo_paint(cr);

        NSRect clipBox = NSIntersectionRect(printableRect, destBox);
        if (!NSIsEmptyRect(clipBox)) {
            cairo_rectangle(cr, NSMinX(clipBox), NSMinY(clipBox), NSWidth(clipBox), NSHeight(clipBox));
            cairo_clip(cr);

            cairo_translate(cr, NSMinX(destBox), NSMinY(destBox));
            LPPageState *st = [pageStates objectAtIndex:idx];
            applyPageTransformToCairo(cr, st, ssize, totalScale);

            if (kind == LPDocumentKindPDF && popplerDoc) {
                PopplerPage *page = poppler_document_get_page((PopplerDocument *)popplerDoc, (int)idx);
                if (page) {
                    poppler_page_render_for_printing(page, cr);
                    g_object_unref(page);
                } else {
                    ok = NO;
                }
            } else if (kind == LPDocumentKindImage && imgSurf) {
                cairo_set_source_surface(cr, imgSurf, 0.0, 0.0);
                cairo_paint(cr);
            }

            if (includeAnnotations) {
                for (LPAnnotation *a in st->annotations) {
                    if (monochrome) {
                        LPAnnotation *grayCopy = [[a copy] autorelease];
                        grayCopy->colorHex = lpGrayscaleHex(a->colorHex);
                        drawAnnotationCairo(cr, grayCopy);
                    } else {
                        drawAnnotationCairo(cr, a);
                    }
                }
            }
        }
        cairo_restore(cr);
        cairo_show_page(cr);
    }

    if (imgSurf) cairo_surface_destroy(imgSurf);
    ok = ok && (cairo_status(cr) == CAIRO_STATUS_SUCCESS);
    cairo_destroy(cr);
    cairo_surface_finish(pdfSurf);
    cairo_status_t surfSt = cairo_surface_status(pdfSurf);
    cairo_surface_destroy(pdfSurf);

    if (!ok || surfSt != CAIRO_STATUS_SUCCESS || [pdfData length] < 8) {
        if (outError) *outError = @"Could not render PDF pages for printing.";
        return nil;
    }
    return pdfData;
}

- (BOOL)writeCopy:(NSString *)path format:(LPExportFormat)format page:(NSUInteger)page
       operation:(NSOperation *)operation expected:(NSString *)version error:(NSError **)error {
    return [self writeCopy:path format:format page:page operation:operation expected:version
                  progress:NULL context:NULL error:error];
}

- (BOOL)writeCopy:(NSString *)path format:(LPExportFormat)format page:(NSUInteger)page
       operation:(NSOperation *)operation expected:(NSString *)version
        progress:(LPExportProgressFn)progressFn context:(void *)progressCtx error:(NSError **)error {
    if (!imageOwner || exportOperation || [operation isCancelled]) return NO;
    exportOperation = [operation retain];
    exportProgressFn = progressFn;
    exportProgressCtx = progressCtx;
    if ([version isEqual:sourceVersion] || [path isEqual:filePath] ||
        ![sourceVersion isEqual:LPFileVersion(filePath)]) {
        if (error) *error = LPMakeError(430, @"The original changed, or has that same name. Open it again, or choose another name.");
        return NO;
    }
    if (kind == LPDocumentKindPDF) {
        popplerDoc = [self newPopplerWithPassword:pdfPassword error:NULL];
        if (!popplerDoc) {
            if (error) *error = LPMakeError(432, LPDamagedPDF);
            return NO;
        }
    }
    NSString *stage = nil;
    int fd = -1;
    if (!LPCreateAtomicTempFile(path,&stage,&fd,error)) return NO;
    close(fd);
    BOOL ok = NO;
    @try {
        if (exportProgressFn && format == LPExportFormatPDF && pageCount > 1) {
            exportProgressFn(0, pageCount, exportProgressCtx);
        }
        ok = [self exportToPath:stage format:format currentPage:page quality:.92 error:error];
        if (ok && (![version isEqual:LPFileVersion(path)] || ![sourceVersion isEqual:LPFileVersion(filePath)])) {
            if (error) *error = LPMakeError(433, @"The original or the copy changed meanwhile, so nothing was replaced. Try again.");
            ok = NO;
        }
        if (ok && ![operation isCancelled]) {
            ok = LPCommitAtomicTempFile(stage,-1,path,error);
            stage = nil;
            return ok;
        }
    } @finally {
        if (stage) unlink([stage fileSystemRepresentation]);
    }
    return NO;
}

#import "LPDraft.inc"
@end
