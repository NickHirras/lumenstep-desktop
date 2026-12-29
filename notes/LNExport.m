// SPDX-License-Identifier: GPL-2.0-or-later
#import "LNExport.h"
#import "LNCanvas.h"
#import "LNArtboard.h"
#import "LNPagesCairo.h"
#import "../kit/LumenInkCairo.h"
#import "../kit/LumenTokens.h"
#include <cairo-pdf.h>
#include <cairo-svg.h>
#include <arpa/inet.h>

static NSData *failure(NSError **error, NSString *reason) {
    if (error) *error = [NSError errorWithDomain:@"LumenNotes.Export" code:1
        userInfo:[NSDictionary dictionaryWithObject:reason forKey:NSLocalizedDescriptionKey]];
    return nil;
}

// A recording can retain all the source images until a vector page is
// finished. Limit their combined decoded size independently of the output.
enum {
    maxSourcePixels = 24 * 1024 * 1024, // Allow a full-resolution picture accepted by Paste.
    // One full import at LNImport's longest edge plus ordinary pasted images.
    maxDocumentPixels = 64 * 1584 * 1584 + maxSourcePixels,
    maxGrainElements = 2000000,
    maxRasterPixels = 16 * 1024 * 1024,
    maxRasterEdge = 8192,
    maxBytes = 32 * 1024 * 1024
};

static cairo_status_t appendBytes(void *context, const unsigned char *bytes, unsigned length) {
    NSMutableData *result = context;
    if (length > maxBytes - [result length]) return CAIRO_STATUS_WRITE_ERROR;
    [result appendBytes:bytes length:length];
    return CAIRO_STATUS_SUCCESS;
}

typedef struct {
    const unsigned char *next;
    NSUInteger left;
} PNGReader;

static cairo_status_t readBytes(void *context, unsigned char *bytes, unsigned length) {
    PNGReader *reader = context;
    if (length > reader->left) return CAIRO_STATUS_READ_ERROR;
    memcpy(bytes, reader->next, length);
    reader->next += length;
    reader->left -= length;
    return CAIRO_STATUS_SUCCESS;
}

static cairo_surface_t *decodeImage(NSString *png, NSUInteger *pixels) {
    NSData *data = [[[NSData alloc] initWithBase64EncodedString:png options:0] autorelease];
    PNGReader reader = { [data bytes], [data length] };
    if (reader.left < 24 || memcmp(reader.next, "\211PNG\r\n\032\n\0\0\0\rIHDR", 16))
        return NULL;
    uint32_t size[2];
    memcpy(size, reader.next + 16, sizeof(size));
    uint32_t width = ntohl(size[0]), height = ntohl(size[1]);
    if (!width || !height || width > 16384 || height > 16384 ||
        width * height > MIN(*pixels, maxSourcePixels))
        return NULL;
    *pixels -= width * height;
    cairo_surface_t *image = cairo_image_surface_create_from_png_stream(readBytes, &reader);
    if (cairo_surface_status(image)) {
        cairo_surface_destroy(image);
        return NULL;
    }
    // Re-encode pixels only, without the original file's ancillary data.
    cairo_surface_set_mime_data(image, CAIRO_MIME_TYPE_PNG, NULL, 0, NULL, NULL);
    return image;
}

static BOOL drawImage(cairo_t *cr, NSString *png, double w, double h, double alpha, NSUInteger *pixels) {
    if (w <= 0 || h <= 0) return NO;
    cairo_surface_t *image = decodeImage(png, pixels);
    if (!image) return NO;
    int width = cairo_image_surface_get_width(image), height = cairo_image_surface_get_height(image);
    cairo_scale(cr, w / width, h / height);
    cairo_set_source_surface(cr, image, 0, 0);
    cairo_rectangle(cr, 0, 0, width, height);
    cairo_clip(cr);
    cairo_paint_with_alpha(cr,alpha);
    cairo_surface_destroy(image);
    return YES;
}

static void color(cairo_t *cr, unsigned rgb, double alpha) {
    cairo_set_source_rgba(cr, (rgb >> 16) / 255., ((rgb >> 8) & 255) / 255., (rgb & 255) / 255., alpha);
}

// Use the very same pressure envelope and smoothing as the canvas. A single
// fill keeps translucent strokes even where the pen doubles back.
static BOOL drawInk(cairo_t *cr, NSDictionary *object, double width, unsigned rgb, double alpha, NSUInteger *grainBudget) {
    NSArray *layers = LNInkLayers(object, width);
    NSBezierPath *path = [layers firstObject];
    if (![path elementCount]) return NO;
    LMInkAppendPath(cr, path);
    if ([layers count] == 2) {
        NSUInteger cost = [[layers lastObject] elementCount];
        if (cost > *grainBudget) return NO;
        *grainBudget -= cost;
        color(cr, rgb, alpha*LNPencilBaseOpacity);
        cairo_fill_preserve(cr);
        cairo_clip(cr);
        color(cr, rgb, alpha*LNPencilGrainOpacity);
        LMInkAppendPath(cr, [layers lastObject]);
    }
    cairo_fill(cr);
    return YES;
}

static void drawText(cairo_t *cr, NSString *text, double width) {
    cairo_select_font_face(cr, "Google Sans Flex", CAIRO_FONT_SLANT_NORMAL, CAIRO_FONT_WEIGHT_NORMAL);
    cairo_set_font_size(cr, LMTypeBodySize);
    cairo_text_extents_t space;
    cairo_text_extents(cr, " ", &space);
    double y = LMTypeBodySize;
    text = [text stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"];
    text = [text stringByReplacingOccurrencesOfString:@"\t" withString:@"    "];
    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
        double x = 0;
        for (NSString *word in [line componentsSeparatedByString:@" "]) {
            const char *s = [word UTF8String];
            cairo_text_extents_t bounds;
            cairo_text_extents(cr, s, &bounds);
            if (x && width > 0 && x + bounds.x_advance > width) {
                x = 0;
                y += LMTypeBodyHeight;
            }
            if (width > 0 && bounds.x_advance > width) {
                // Wrap long links and unspaced writing at character boundaries.
                NSUInteger start = 0;
                for (NSUInteger i = 0; i < [word length];) {
                    NSRange range = [word rangeOfComposedCharacterSequenceAtIndex:i];
                    cairo_text_extents(cr, [[word substringWithRange:range] UTF8String], &bounds);
                    if (i > start && x + bounds.x_advance > width) {
                        cairo_move_to(cr, 0, y);
                        cairo_show_text(cr, [[word substringWithRange:NSMakeRange(start, i-start)] UTF8String]);
                        start = i;
                        x = 0;
                        y += LMTypeBodyHeight;
                    }
                    x += bounds.x_advance;
                    i = NSMaxRange(range);
                }
                cairo_move_to(cr, 0, y);
                cairo_show_text(cr, [[word substringFromIndex:start] UTF8String]);
            } else {
                cairo_move_to(cr, x, y);
                cairo_show_text(cr, s);
                x += bounds.x_advance;
            }
            x += space.x_advance;
        }
        y += LMTypeBodyHeight;
    }
}

// Imported text is already split into fixed rows. Reflowing it would
// separate handwritten annotations from the lines they refer to.
static void drawRows(cairo_t *cr, NSString *text, double width, double height) {
    cairo_rectangle(cr, 0, 0, width, height);
    cairo_clip(cr);
    cairo_select_font_face(cr, "Geist Mono", CAIRO_FONT_SLANT_NORMAL, CAIRO_FONT_WEIGHT_NORMAL);
    cairo_set_font_size(cr, LMTypeLabelSize);
    double y = LMTypeLabelSize;
    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
        cairo_move_to(cr, 0, y);
        cairo_show_text(cr, [line UTF8String]);
        y += LMTypeLabelHeight;
    }
}

// Keep labels as text in vector exports. Measure with the export font even
// when the command runs without a display, and break long identifiers only
// between composed characters. A manually resized node can be very small.
static void drawLabel(cairo_t *cr, NSDictionary *object, double alpha) {
    NSString *text = [object objectForKey:@"text"];
    if (![text length]) return;
    NSRect r = LNDiagramLabelRect(object);
    if (LNConnector(object)) {
        color(cr,LMPaletteLightCanvas,alpha);
        cairo_rectangle(cr,NSMinX(r),NSMinY(r),NSWidth(r),NSHeight(r));
        cairo_fill(cr);
        r = NSInsetRect(r,LMSpace1,0);
    }
    color(cr,LMPaletteLightInk,alpha);
    cairo_select_font_face(cr,"Google Sans Flex",CAIRO_FONT_SLANT_NORMAL,CAIRO_FONT_WEIGHT_NORMAL);
    cairo_set_font_size(cr,LMTypeBodySize);
    NSCharacterSet *space = [NSCharacterSet whitespaceCharacterSet];
    NSMutableArray *lines = [NSMutableArray array];
    double widest = 1;
    for (NSString *line in [text componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
        for (NSUInteger start=0; start<[line length];) {
            double width = 0;
            NSUInteger end = start, word = start;
            cairo_text_extents_t bounds;
            while (end<[line length]) {
                NSRange range = [line rangeOfComposedCharacterSequenceAtIndex:end];
                cairo_text_extents(cr,[[line substringWithRange:range] UTF8String],&bounds);
                if ([space characterIsMember:[line characterAtIndex:end]]) word = NSMaxRange(range);
                if (end>start && width+bounds.x_advance>NSWidth(r)) {
                    if (word>start) end = word;
                    break;
                }
                end = NSMaxRange(range);
                width += bounds.x_advance;
            }
            NSString *part = [[line substringWithRange:NSMakeRange(start,end-start)] stringByTrimmingCharactersInSet:space];
            start = end;
            if (![part length]) continue;
            [lines addObject:part];
            cairo_text_extents(cr,[part UTF8String],&bounds);
            widest = MAX(widest,bounds.width);
        }
    }
    if (![lines count]) return;
    double height = [lines count]*LMTypeBodyHeight;
    double scale = MIN(1,MIN(NSWidth(r)/widest,NSHeight(r)/height));
    cairo_translate(cr,NSMidX(r),NSMidY(r));
    cairo_scale(cr,scale,scale);
    double y = (LMTypeBodyHeight-height)/2;
    for (NSString *part in lines) {
        cairo_text_extents_t bounds;
        cairo_text_extents(cr,[part UTF8String],&bounds);
        cairo_move_to(cr,-bounds.x_bearing-bounds.width/2,y-bounds.y_bearing-bounds.height/2);
        cairo_show_text(cr,[part UTF8String]);
        y += LMTypeBodyHeight;
    }
}

// Only Notes can resolve a reference. Build its public representation from
// scratch so even a cached label, thumbnail or style cannot follow it out.
static NSDictionary *placeholder(NSDictionary *reference) {
    NSString *label = [[reference objectForKey:@"ids"] count] ? @"Live excerpt" : @"Linked note";
    return [NSDictionary dictionaryWithObjectsAndKeys:@"text",@"type",label,@"text",
        [reference objectForKey:@"x"],@"x",[reference objectForKey:@"y"],@"y",
        [reference objectForKey:@"w"],@"w",[reference objectForKey:@"h"],@"h",
        LNKey(reference),@"id",nil];
}

static BOOL drawObject(cairo_t *cr, NSDictionary *object, double alpha, NSUInteger *pixels, NSUInteger *grainBudget) {
    NSString *kind = [object objectForKey:@"type"];
    if ([kind isEqual:@"reference"]) {
        NSDictionary *label = placeholder(object);
        NSRect box = LNFrame(label);
        CGFloat radius = MIN(LMRadiusPlate,MIN(NSWidth(box),NSHeight(box))/2);
        LMInkAppendPath(cr,[NSBezierPath bezierPathWithRoundedRect:box xRadius:radius yRadius:radius]);
        color(cr,LMPaletteLightField,alpha);
        cairo_fill_preserve(cr);
        cairo_clip(cr);
        drawLabel(cr,label,alpha);
        return YES;
    }
    NSString *hex = [object objectForKey:@"color"];
    unsigned rgb = LMPaletteLightInk;
    if ([hex length] == 7) sscanf([hex UTF8String], "#%6x", &rgb);
    color(cr, rgb, alpha * ([[object objectForKey:@"marker"] boolValue] ? LMOpacityInkHighlighter : 1));
    double width = LNValue(object,@"width");
    if (width <= 0) width = 2;
    cairo_set_line_width(cr, width);
    if ([kind isEqual:@"ink"]) return drawInk(cr, object, width, rgb, alpha, grainBudget);

    if (LNConnector(object) || LNShape(object)) {
        LMInkAppendPath(cr, LNDiagramPath(object));
        cairo_stroke(cr);
        drawLabel(cr,object,alpha);
        return YES;
    }
    cairo_translate(cr, LNValue(object,@"x"), LNValue(object,@"y"));
    double w = LNValue(object,@"w"), h = LNValue(object,@"h");
    if ([kind isEqual:@"image"]) return drawImage(cr, [object objectForKey:@"png"], w, h, alpha, pixels);
    if ([kind isEqual:@"text"] || [kind isEqual:@"check"]) {
        if ([kind isEqual:@"check"]) {
            BOOL done = [[object objectForKey:@"checked"] boolValue];
            NSRect box = NSMakeRect(0, 2, LMSizeChoiceMark, LMSizeChoiceMark);
            LMInkAppendPath(cr, [NSBezierPath bezierPathWithRoundedRect:box
                xRadius:LMRadiusCheckbox yRadius:LMRadiusCheckbox]);
            color(cr, done ? LMPaletteLightAccentText : LMPaletteLightOutline, alpha);
            if (done) {
                cairo_fill(cr);
                color(cr, LMPaletteLightCanvas, alpha);
                cairo_move_to(cr, 5, 12);
                cairo_line_to(cr, 9, 16);
                cairo_line_to(cr, 16, 8);
            }
            cairo_set_line_width(cr, done ? 2 : 1);
            cairo_stroke(cr);
            color(cr, done ? LMPaletteLightSecondary : rgb, alpha);
            cairo_translate(cr, LMSizeChoiceMark + LMSpace2, 0);
            w -= LMSizeChoiceMark + LMSpace2;
        }
        if ([[object objectForKey:@"locked"] boolValue]) drawRows(cr, [object objectForKey:@"text"], w, h);
        else drawText(cr, [object objectForKey:@"text"], w);
    } else return NO;
    cairo_stroke(cr);
    return YES;
}

// Align the paper to document coordinates even when only part is exported.
// Thin out dots on very large sheets so they don't dwarf the actual drawing.
static void drawPaper(cairo_t *cr, NSString *paper, double x, double y, double w, double h, double scale) {
    color(cr, LMPaletteLightCanvas, 1);
    cairo_paint(cr);
    if (LNNotebook(paper)) {
        cairo_save(cr);
        cairo_scale(cr, scale, scale);
        cairo_translate(cr, -x, -y);
        for (NSUInteger i = LNPageAtY(y); i <= LNPageAtY(y+h); i++)
            LNDrawPageGuidesCairo(cr, paper, i, scale);
        cairo_restore(cr);
        return;
    }
    BOOL dots = [paper isEqual:@"dots"], grid = [paper isEqual:@"grid"];
    if (!dots && !grid && ![paper isEqual:@"ruled"]) return;
    double step = LMSpace6;
    while (step * scale < LMSpace3 || (dots && w*h > 16384 * step*step)) step *= 2;
    cairo_save(cr);
    cairo_scale(cr, scale, scale);
    cairo_translate(cr, -x, -y);
    color(cr, LMPaletteLightSecondary, dots ? .32 : .18);
    cairo_set_line_width(cr, (dots ? 1.7 : .7) / scale);
    cairo_set_line_cap(cr, CAIRO_LINE_CAP_ROUND);
    for (double row = ceil(y/step)*step; row < y+h; row += step) {
        if (dots) {
            for (double col = ceil(x/step)*step; col < x+w; col += step) {
                cairo_move_to(cr, col, row);
                cairo_line_to(cr, col + .01, row);
            }
        } else {
            cairo_move_to(cr, x, row);
            cairo_line_to(cr, x+w, row);
        }
    }
    if (grid) for (double col = ceil(x/step)*step; col < x+w; col += step) {
        cairo_move_to(cr, col, y);
        cairo_line_to(cr, col, y+h);
    }
    cairo_stroke(cr);
    cairo_restore(cr);
}

typedef struct {
    NSUInteger pixels, grain;
} DrawingBudget;

BOOL LNArtworkTouchesSheet(NSDictionary *object, NSRect sheet) {
    CGFloat pad = [LNKind(object) isEqual:@"ink"] || LNConnector(object) || LNShape(object) ?
        MAX(2, LNValue(object,@"width")) * 2 + LMSpace3 : 0;
    return NSIntersectsRect(sheet, NSInsetRect(LNFrame(object), -pad, -pad));
}

static BOOL drawObjects(cairo_t *cr, NSDictionary *note, NSArray *objects, NSRect sheet, DrawingBudget *budget) {
    cairo_set_line_cap(cr, CAIRO_LINE_CAP_ROUND);
    cairo_set_line_join(cr, CAIRO_LINE_JOIN_ROUND);
    NSUInteger allowance = MIN(maxSourcePixels, budget->pixels), pixels = allowance;
    for (NSDictionary *object in objects) {
        if (!NSIsEmptyRect(sheet) && !LNArtworkTouchesSheet(object,sheet)) continue;
        NSAutoreleasePool *pool = [NSAutoreleasePool new];
        cairo_save(cr);
        BOOL ok = drawObject(cr, object, LNArtworkOpacity(note,object), &pixels, &budget->grain);
        cairo_restore(cr);
        [pool drain];
        if (!ok || cairo_status(cr)) return NO;
    }
    budget->pixels -= allowance - pixels;
    return !cairo_status(cr);
}

// Selection snapshots can supply just the pen samples. Reconstruct missing
// frames for pagination without changing the source or the editable export.
static NSArray *framedObjects(NSArray *objects) {
    NSMutableArray *result = [NSMutableArray arrayWithCapacity:[objects count]];
    for (NSDictionary *item in objects) {
        if ([LNKind(item) isEqual:@"ink"] && (![item objectForKey:@"x"] || ![item objectForKey:@"y"] ||
            ![item objectForKey:@"w"] || ![item objectForKey:@"h"])) {
            NSRect box = NSZeroRect;
            for (NSArray *sample in [item objectForKey:@"points"]) {
                NSPoint p = NSMakePoint([[sample objectAtIndex:0] doubleValue], [[sample objectAtIndex:1] doubleValue]);
                box = NSUnionRect(box, LNBox(p,p));
            }
            NSMutableDictionary *copy = [NSMutableDictionary dictionaryWithDictionary:item];
            LNSetFrame(copy, box);
            [result addObject:copy];
        } else [result addObject:item];
    }
    return result;
}

// PDF pages have separate media boxes. SVG has one viewport, so keep the
// document coordinates and leave the gutters transparent. Clip *each* sheet
// before drawing its guides and ink, including strokes crossing the gutter.
static NSData *notebookVector(NSDictionary *note, BOOL svg, NSError **error) {
    DrawingBudget budget = { maxDocumentPixels, maxGrainElements };
    NSArray *objects = framedObjects([note objectForKey:@"objects"]);
    NSUInteger count = LNPageCount(objects, [[note objectForKey:@"pages"] unsignedIntegerValue]);
    NSMutableData *result = [NSMutableData data];
    cairo_surface_t *target = svg ?
        cairo_svg_surface_create_for_stream(appendBytes, result, LNPageWidth, NSMaxY(LNPageRect(count))) :
        cairo_pdf_surface_create_for_stream(appendBytes, result, LNPageWidth, LNPageHeight);
    if (svg) cairo_svg_surface_set_document_unit(target, CAIRO_SVG_UNIT_PT);
    cairo_t *cr = cairo_create(target);
    BOOL ok = YES;
    for (NSUInteger i = 1; i <= count && ok; i++) {
        NSAutoreleasePool *pool = [NSAutoreleasePool new];
        NSRect sheet = LNPageRect(i);
        cairo_save(cr);
        if (!svg) cairo_translate(cr, 0, -NSMinY(sheet));
        cairo_rectangle(cr, NSMinX(sheet), NSMinY(sheet), NSWidth(sheet), NSHeight(sheet));
        cairo_clip(cr);
        color(cr, LMPaletteLightCanvas, 1);
        cairo_paint(cr);
        LNDrawPageGuidesCairo(cr, [note objectForKey:@"paper"], i, 1);
        ok = drawObjects(cr, note, objects, sheet, &budget);
        cairo_restore(cr);
        if (ok && !svg) cairo_show_page(cr);
        ok = ok && !cairo_status(cr);
        [pool drain];
    }
    cairo_destroy(cr);
    cairo_surface_finish(target);
    ok = ok && !cairo_surface_status(target);
    cairo_surface_destroy(target);
    if (!ok || ![result length]) return failure(error, @"Couldn’t export the notebook. Check the pictures and page sizes.");
    return result;
}

// Other targets crop to painted marks. Keep paths in SVG and freeform PDF.
static NSData *render(NSDictionary *note, NSString *format, NSError **error, NSInteger edge) {
    if (LNNotebook([note objectForKey:@"paper"]) && ![format isEqual:@"png"])
        return notebookVector(note, [format isEqual:@"svg"], error);
    DrawingBudget budget = { maxSourcePixels, maxGrainElements };
    cairo_surface_t *page = cairo_recording_surface_create(CAIRO_CONTENT_COLOR_ALPHA, NULL);
    cairo_t *cr = cairo_create(page);
    BOOL ok = drawObjects(cr, note, [note objectForKey:@"objects"], NSZeroRect, &budget);
    cairo_destroy(cr);
    if (!ok) {
        cairo_surface_destroy(page);
        return failure(error, @"An item couldn’t be drawn. Check the pictures or select fewer items.");
    }

    double x, y, w, h;
    cairo_recording_surface_ink_extents(page, &x, &y, &w, &h);
    double margin = LMSpace3;
    w += 2 * margin;
    h += 2 * margin;
    BOOL png = [format isEqual:@"png"];
    double scale = MIN(1, (png ? edge : 14400.) / MAX(w, h));
    // Leave room for both axes to round up to whole pixels.
    if (png) scale = MIN(scale, sqrt((maxRasterPixels - 2 * maxRasterEdge) / (w*h)));
    double width = ceil(w * scale), height = ceil(h * scale);
    NSMutableData *result = [NSMutableData data];
    cairo_surface_t *target;
    if (png) target = cairo_image_surface_create(CAIRO_FORMAT_RGB24, width, height);
    else if ([format isEqual:@"pdf"])
        target = cairo_pdf_surface_create_for_stream(appendBytes, result, width, height);
    else {
        target = cairo_svg_surface_create_for_stream(appendBytes, result, width, height);
        cairo_svg_surface_set_document_unit(target, CAIRO_SVG_UNIT_PX);
    }
    cr = cairo_create(target);
    drawPaper(cr, [note objectForKey:@"paper"], x-margin, y-margin, w, h, scale);
    cairo_scale(cr, scale, scale);
    cairo_set_source_surface(cr, page, margin - x, margin - y);
    cairo_paint(cr);
    ok = !cairo_status(cr);
    cairo_destroy(cr);
    if (png && ok) ok = !cairo_surface_write_to_png_stream(target, appendBytes, result);
    cairo_surface_finish(target);
    ok = ok && !cairo_surface_status(target);
    cairo_surface_destroy(target);
    cairo_surface_destroy(page);
    if (!ok || ![result length]) return failure(error, @"This export is too large. Select fewer items.");
    return result;
}

// A note is plain text. Don't activate pasted HTML or Markdown image links.
static NSString *literal(NSString *text) {
    NSMutableString *value = [NSMutableString stringWithString:text ?: @""];
    for (NSString *special in [NSArray arrayWithObjects:@"\\", @"<", @"[", @"*", @"_", @"`", nil])
        [value replaceOccurrencesOfString:special withString:[@"\\" stringByAppendingString:special]
            options:NSLiteralSearch range:NSMakeRange(0, [value length])];
    return value;
}

static NSData *markdown(NSDictionary *note, NSError **error) {
    NSMutableString *body = [NSMutableString string];
    NSString *title = [note objectForKey:@"title"];
    if ([title length]) [body appendFormat:@"# %@\n\n", literal(title)];
    BOOL picture = NO;
    NSArray *objects = [note objectForKey:@"objects"];
    for (NSDictionary *object in objects) {
        NSDictionary *o = [LNKind(object) isEqual:@"reference"] ? placeholder(object) : object;
        NSString *kind = [o objectForKey:@"type"];
        if ([kind isEqual:@"check"]) {
            NSString *text = [literal([o objectForKey:@"text"]) stringByReplacingOccurrencesOfString:@"\n"
                                                                                       withString:@"\n  "];
            [body appendFormat:@"- [%@] %@\n", [[o objectForKey:@"checked"] boolValue] ? @"x" : @" ", text];
        } else if ([kind isEqual:@"text"]) {
            if ([body length] && ![body hasSuffix:@"\n\n"]) [body appendString:@"\n"];
            [body appendFormat:@"%@\n\n", literal([o objectForKey:@"text"])];
        } else picture = YES;
    }
    NSMutableData *data = [NSMutableData dataWithData:[body dataUsingEncoding:NSUTF8StringEncoding]];
    if (picture) {
        NSData *png = render(note, @"png", error, maxRasterEdge);
        if (!png) return nil;
        if ([png length] > (maxBytes - [data length] - 64) * 3 / 4)
            return failure(error, @"The picture is too large for Markdown. Export as PNG instead.");
        [data appendData:[@"\n![Canvas](data:image/png;base64," dataUsingEncoding:NSUTF8StringEncoding]];
        [data appendData:[png base64EncodedDataWithOptions:0]];
        [data appendBytes:")\n" length:2];
    }
    return data;
}

static BOOL coordinate(id value) {
    return [value isKindOfClass:[NSNumber class]] && fabs([value doubleValue]) <= 1000000;
}

static BOOL validString(id value, NSUInteger limit) {
    return !value || ([value isKindOfClass:[NSString class]] && [value length] <= limit);
}

static BOOL validSnapshot(NSDictionary *note) {
    if (![note isKindOfClass:[NSDictionary class]] || !validString([note objectForKey:@"title"], 4096) ||
        !validString([note objectForKey:@"paper"], 4096))
        return NO;
    NSNumber *pages = [note objectForKey:@"pages"];
    if (pages && (!coordinate(pages) || !strcmp([pages objCType],@encode(BOOL)) ||
        [pages doubleValue] != [pages integerValue] || [pages integerValue] < 1 ||
        [pages unsignedIntegerValue] > LNPageAtY(1000000))) return NO;
    NSArray *objects = [note objectForKey:@"objects"];
    if (![objects isKindOfClass:[NSArray class]] || [objects count] > 10000) return NO;
    NSArray *layers = [note objectForKey:@"layers"];
    if (layers && ![layers isKindOfClass:[NSArray class]]) return NO;
    NSMutableSet *layerIDs = [NSMutableSet set];
    for (NSDictionary *layer in layers) {
        if (![layer isKindOfClass:[NSDictionary class]]) return NO;
        NSString *key = LNKey(layer);
        NSNumber *opacity = [layer objectForKey:@"opacity"], *hidden = [layer objectForKey:@"hidden"];
        if (!validString(key,128) || ![key length] || [layerIDs containsObject:key] ||
            (hidden && !coordinate(hidden)) ||
            (opacity && (!coordinate(opacity) || [opacity doubleValue]<0 || [opacity doubleValue]>1))) return NO;
        [layerIDs addObject:key];
    }
    NSUInteger samples = 120000, letters = 65536, encoded = maxBytes, links = 120000;
    // A document can hold 64 pages of prewrapped text or up to 32 MiB
    // of PNGs before base64 encoding. Leave room for annotations as well.
    NSUInteger rows = 64 * 35 * (2 * 55 + 1), pictures = 4 * (maxBytes / 3 + 64);
    NSArray *kinds = [NSArray arrayWithObjects:@"rect", @"ellipse", @"diamond", @"line", @"arrow", @"text", @"check", @"ink", @"image", nil];
    NSArray *frame = [NSArray arrayWithObjects:@"x", @"y", @"w", @"h", nil];
    NSArray *numbers = [frame arrayByAddingObjectsFromArray:[NSArray arrayWithObjects:@"width", @"checked", @"marker", nil]];
    NSString *nul = [NSString stringWithFormat:@"%C", (unichar)0];
    for (NSDictionary *o in objects) {
        if (![o isKindOfClass:[NSDictionary class]] || !validString([o objectForKey:@"layer"],128)) return NO;
        NSString *kind = [o objectForKey:@"type"], *text = [o objectForKey:@"text"];
        if ([kind isEqual:@"reference"]) {
            if ([o objectForKey:@"track"]) return NO;
            for (NSString *key in frame) {
                NSNumber *n = [o objectForKey:key];
                if (!coordinate(n) || !strcmp([n objCType],@encode(BOOL))) return NO;
            }
            NSString *target = [o objectForKey:@"target"];
            NSArray *ids = [o objectForKey:@"ids"];
            if (!validString(LNKey(o),128) || ![LNKey(o) length] ||
                !validString(target,128) || ![target length] ||
                ![ids isKindOfClass:[NSArray class]] || [ids count] > links ||
                LNValue(o,@"w") <= 0 || LNValue(o,@"h") <= 0) return NO;
            links -= [ids count];
            for (id key in ids) if (!validString(key,128) || ![key length]) return NO;
            continue;
        }
        for (NSString *key in numbers) {
            id n = [o objectForKey:key];
            if (n && !coordinate(n)) return NO;
        }
        NSNumber *locked = [o objectForKey:@"locked"];
        if (locked && ((![kind isEqual:@"image"] && ![kind isEqual:@"text"]) ||
            !coordinate(locked) || ([locked doubleValue] != 0 && [locked doubleValue] != 1))) return NO;
        NSUInteger *remaining = [locked boolValue] && [kind isEqual:@"text"] ? &rows : &letters;
        if (![kinds containsObject:kind] || !validString([o objectForKey:@"color"], 7) ||
            !validString(text, *remaining) || LNValue(o,@"width") > 1024) return NO;
        id route = [o objectForKey:@"route"];
        if (route && (![kind isEqual:@"arrow"] || ![route isEqual:@"elbow"])) return NO;
        id track = [o objectForKey:@"track"];
        if (track && (![kind isEqual:@"arrow"] || !coordinate(track) || ![track doubleValue] ||
                      !strcmp([track objCType],@encode(BOOL)))) return NO;
        if (text && [text rangeOfString:nul].location != NSNotFound) return NO;
        *remaining -= [text length];
        if ([kind isEqual:@"image"]) {
            NSString *png = [o objectForKey:@"png"];
            NSUInteger *budget = [locked boolValue] ? &pictures : &encoded;
            if (!validString(png, *budget) || ![png hasPrefix:@"iVBORw0KGgo"]) return NO;
            *budget -= [png length];
        }
        if ([kind isEqual:@"ink"]) {
            NSString *brush = [o objectForKey:@"brush"];
            BOOL supportsTilt = [brush isEqual:@"pencil"] || [brush isEqual:@"fountain"];
            if (brush && !supportsTilt && ![brush isEqual:@"fineliner"] && ![brush isEqual:@"brush"]) return NO;
            NSNumber *angle = [o objectForKey:@"nibAngle"];
            if (angle && (![brush isEqual:@"fountain"] || !coordinate(angle) ||
                          !strcmp([angle objCType],@encode(BOOL)) || [angle doubleValue] < 0 ||
                          [angle doubleValue] >= 180)) return NO;
            NSNumber *smoothing = [o objectForKey:@"smoothing"];
            if (smoothing && (!coordinate(smoothing) || [smoothing doubleValue] != [smoothing integerValue] ||
                              [smoothing integerValue] < LMInkRaw || [smoothing integerValue] > LMInkSteady)) return NO;
            NSArray *points = [o objectForKey:@"points"];
            if (![points isKindOfClass:[NSArray class]] || ![points count] || [points count] > samples)
                return NO;
            samples -= [points count];
            for (NSArray *p in points) {
                if (![p isKindOfClass:[NSArray class]] || [p count] < 2 ||
                    ([p count] > 3 && !(supportsTilt && [p count] == 5))) return NO;
                for (id n in p) if (!coordinate(n)) return NO;
                if ([p count] == 5 && (fabs([[p objectAtIndex:3] doubleValue]) > 90 ||
                                       fabs([[p objectAtIndex:4] doubleValue]) > 90)) return NO;
            }
        }
    }
    return YES;
}

// Only export document fields. A store may also supply a search preview,
// previous revisions or proposals that aren't in the authorized selection.
static NSData *editable(NSDictionary *note, NSError **error) {
    NSMutableDictionary *record = [NSMutableDictionary dictionary];
    for (NSString *key in [NSArray arrayWithObjects:@"id", @"title", @"paper", nil]) {
        id value = [note objectForKey:key];
        if (!validString(value, 4096)) return failure(error, @"Check the note’s title and paper.");
        if (value) [record setObject:value forKey:key];
    }
    if ([note objectForKey:@"pages"]) [record setObject:[note objectForKey:@"pages"] forKey:@"pages"];
    id revision = [note objectForKey:@"revision"];
    if (revision) {
        if (!validString(revision, 128) && !([revision isKindOfClass:[NSNumber class]] && isfinite([revision doubleValue])))
            return failure(error, @"The note’s revision is invalid.");
        [record setObject:revision forKey:@"revision"];
    }
    NSArray *collections = [note objectForKey:@"collections"];
    if (collections) {
        if (![collections isKindOfClass:[NSArray class]] || [collections count] > 1024)
            return failure(error, @"Check the note’s collections.");
        for (id name in collections)
            if (!validString(name, 1024)) return failure(error, @"Check the collection names.");
        [record setObject:collections forKey:@"collections"];
    }
    NSMutableSet *included = [NSMutableSet set];
    for (NSDictionary *o in [note objectForKey:@"objects"]) {
        NSString *key = [o objectForKey:@"id"];
        if (!validString(key, 128)) return failure(error, @"An item’s identifier is invalid.");
        if (key) [included addObject:key];
    }
    NSArray *fields = [NSArray arrayWithObjects:@"id", @"type", @"x", @"y", @"w", @"h", @"text",
        @"checked", @"width", @"marker", @"color", @"route", @"track", @"locked", nil];
    NSArray *ends = [NSArray arrayWithObjects:@"from", @"to", nil];
    NSMutableArray *objects = [NSMutableArray array];
    NSUInteger pixels = maxDocumentPixels, remaining = maxBytes;
    for (NSDictionary *o in [note objectForKey:@"objects"]) {
        if ([LNKind(o) isEqual:@"reference"]) {
            [objects addObject:placeholder(o)];
            continue;
        }
        NSMutableDictionary *item = [NSMutableDictionary dictionary];
        for (NSString *key in fields) if ([o objectForKey:key]) [item setObject:[o objectForKey:key] forKey:key];
        NSString *kind = [o objectForKey:@"type"];
        if ([kind isEqual:@"ink"]) {
            [item setObject:[o objectForKey:@"points"] forKey:@"points"];
            if ([o objectForKey:@"brush"]) [item setObject:[o objectForKey:@"brush"] forKey:@"brush"];
            if ([o objectForKey:@"nibAngle"]) [item setObject:[o objectForKey:@"nibAngle"] forKey:@"nibAngle"];
            if ([o objectForKey:@"smoothing"]) [item setObject:[o objectForKey:@"smoothing"] forKey:@"smoothing"];
        }
        if ([kind isEqual:@"image"]) {
            NSAutoreleasePool *pool = [NSAutoreleasePool new];
            NSString *png = LNCleanPicture([o objectForKey:@"png"], &pixels);
            [item removeObjectForKey:@"text"];
            if (!png || [png length] > remaining) {
                [pool drain];
                return failure(error, @"A picture couldn’t be exported. Check the pictures or select fewer items.");
            }
            remaining -= [png length];
            [item setObject:png forKey:@"png"];
            [pool drain];
        }
        if (LNConnector(o)) for (NSString *key in ends) {
            NSString *target = [o objectForKey:key];
            if (target && validString(target, 128) && [included containsObject:target])
                [item setObject:target forKey:key];
        }
        [objects addObject:item];
    }
    [record setObject:objects forKey:@"objects"];
    NSData *data = [NSJSONSerialization dataWithJSONObject:record options:0 error:error];
    if ([data length] > maxBytes) return failure(error, @"This export is too large. Select fewer items.");
    return data;
}

NSData *LNExport(NSDictionary *note, NSString *format, NSError **error) {
    if (error) *error = nil;
    if (!validSnapshot(note))
        return failure(error, @"Some items are invalid or too large to export. Try a smaller selection.");
    if ([[note objectForKey:@"layers"] count]) {
        NSMutableDictionary *visible = [NSMutableDictionary dictionaryWithDictionary:note];
        [visible setObject:LNVisibleArtwork(note) forKey:@"objects"];
        note = visible;
    }
    if ([format isEqual:@"json"]) return editable(note, error);
    if ([format isEqual:@"md"]) return markdown(note, error);
    if ([format isEqual:@"png"] || [format isEqual:@"svg"] || [format isEqual:@"pdf"])
        return render(note, format, error, maxRasterEdge);
    return failure(error, @"Choose PNG, PDF, SVG, Markdown or JSON.");
}

NSData *LNRegionPNG(NSArray *objects) {
    if (![objects count] || [objects count]>64) return nil;
    for (NSDictionary *object in objects) {
        NSString *type=LNKind(object);
        if ([[object objectForKey:@"locked"] boolValue] || !(LNShape(object) || LNConnector(object) ||
                [type isEqual:@"text"] || [type isEqual:@"check"])) return nil;
    }
    NSDictionary *snapshot=[NSDictionary dictionaryWithObject:objects forKey:@"objects"];
    if (!validSnapshot(snapshot)) return nil;
    NSData *png=render(snapshot,@"png",NULL,1536);
    return [png length]<=1024*1024 ? png : nil;
}

BOOL LNValidSnapshot(NSDictionary *note) {
    return validSnapshot(note);
}

NSString *LNCleanPicture(NSString *base64, NSUInteger *pixels) {
    cairo_surface_t *image=decodeImage(base64,pixels);
    if (!image) return nil;
    NSMutableData *clean=[NSMutableData data];
    cairo_status_t status=cairo_surface_write_to_png_stream(image,appendBytes,clean);
    cairo_surface_destroy(image);
    return status ? nil : [clean base64EncodedStringWithOptions:0];
}
