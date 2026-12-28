// SPDX-License-Identifier: LGPL-2.1-or-later
#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#include <math.h>
#include <cairo-ft.h>
#include <fontconfig/fontconfig.h>
#include <harfbuzz/hb.h>
#include <unictype.h>
#include <unigbrk.h>
#import "cairo/LumenGlyphs.h"

// NSControlGlyph and GSAttachmentGlyph sit at 0xffffff, well above this range.
enum { FirstCluster = 0x110000, MaxClusters = 0x10000 };

// Noto draws emoji 1.245 em wide. This fits two terminal cells and the line.
static const double EmojiScale = 0.96;

typedef struct {
    cairo_font_face_t *cairo;
    hb_font_t *shaper;
    double em;
} Face;

typedef struct {
    Face *face; // NULL hides the cluster
    double advance, scale; // advance in em units, before scale
    unsigned count;
    struct { unsigned long index; double x, y; } glyphs[];
} Cluster;

static Cluster **clusters;
static unsigned clusterCount;

// Fonts and shaping

static Face *faceFor(ucs4_t character, BOOL emoji)
{
    static NSMutableDictionary *faces;
    FcPattern *want = FcPatternCreate(), *found;
    FcCharSet *set = FcCharSetCreate(), *covered = NULL;
    FcChar8 *file = NULL;
    FcResult result;
    int index = 0;
    Face *face = NULL;

    FcCharSetAddChar(set, character);
    FcPatternAddCharSet(want, FC_CHARSET, set);
    FcPatternAddString(want, FC_FAMILY,
                       (const FcChar8 *)(emoji ? "Noto Color Emoji" : "sans-serif"));
    FcConfigSubstitute(NULL, want, FcMatchPattern);
    FcDefaultSubstitute(want);
    found = FcFontMatch(NULL, want, &result);
    if (found && FcPatternGetCharSet(found, FC_CHARSET, 0, &covered) == FcResultMatch
        && FcCharSetHasChar(covered, character)
        && FcPatternGetString(found, FC_FILE, 0, &file) == FcResultMatch) {
        FcPatternGetInteger(found, FC_INDEX, 0, &index);
        NSString *key = [NSString stringWithFormat:@"%d:%s", index, file];
        face = [[faces objectForKey:key] pointerValue];
        if (!face) {
            // The match also carries a size and matrix meant for another request.
            // Cairo skips color bitmaps unless the pattern allows them.
            FcPattern *exact = FcPatternCreate();
            FcPatternAddBool(exact, FC_EMBEDDED_BITMAP, FcTrue);
            FcPatternAddString(exact, FC_FILE, file);
            FcPatternAddInteger(exact, FC_INDEX, index);
            hb_blob_t *blob = hb_blob_create_from_file((const char *)file);
            hb_face_t *shape = hb_face_create(blob, index & 0xffff);
            face = calloc(1, sizeof(*face));
            face->cairo = cairo_ft_font_face_create_for_pattern(exact);
            face->shaper = hb_font_create(shape);
            face->em = hb_face_get_upem(shape);
            hb_face_destroy(shape);
            hb_blob_destroy(blob);
            FcPatternDestroy(exact);
            if (!faces) faces = [NSMutableDictionary new];
            [faces setObject:[NSValue valueWithPointer:face] forKey:key];
        }
    }
    if (found) FcPatternDestroy(found);
    FcCharSetDestroy(set);
    FcPatternDestroy(want);
    return face;
}

static Cluster *shape(const unichar *text, unsigned length, ucs4_t first, BOOL emoji)
{
    Face *face = faceFor(first, emoji);
    if (!face) return NULL;
    hb_buffer_t *buffer = hb_buffer_create();
    hb_buffer_add_utf16(buffer, text, length, 0, length);
    hb_buffer_guess_segment_properties(buffer);
    hb_shape(face->shaper, buffer, NULL, 0);
    unsigned count;
    hb_glyph_info_t *info = hb_buffer_get_glyph_infos(buffer, &count);
    hb_glyph_position_t *position = hb_buffer_get_glyph_positions(buffer, &count);
    Cluster *cluster = calloc(1, sizeof(*cluster) + count * sizeof(cluster->glyphs[0]));
    cluster->face = face;
    cluster->scale = emoji ? EmojiScale : 1;
    cluster->count = count;
    for (unsigned i = 0; i < count; i++) {
        if (!info[i].codepoint) { // no glyph in this font
            free(cluster);
            cluster = NULL;
            break;
        }
        cluster->glyphs[i].index = info[i].codepoint;
        cluster->glyphs[i].x = cluster->advance + position[i].x_offset / face->em;
        cluster->glyphs[i].y = position[i].y_offset / face->em;
        cluster->advance += position[i].x_advance / face->em;
    }
    hb_buffer_destroy(buffer);
    return cluster;
}

// The first cluster takes up characters without drawing or advancing.
static NSGlyph hiddenGlyph(void)
{
    if (!clusters) {
        clusters = calloc(MaxClusters, sizeof(*clusters));
        clusters[clusterCount++] = calloc(1, sizeof(Cluster));
    }
    return FirstCluster;
}

// NSNullGlyph when no installed font can draw the cluster.
static NSGlyph clusterGlyph(const unichar *text, unsigned length, ucs4_t first, BOOL emoji)
{
    static NSMutableDictionary *known[2];
    NSString *key = [NSString stringWithCharacters:text length:length];
    NSNumber *number = [known[emoji] objectForKey:key];
    if (number) return [number unsignedIntValue];

    NSGlyph glyph = NSNullGlyph;
    hiddenGlyph();
    if (clusterCount == MaxClusters) return glyph;
    Cluster *cluster = shape(text, length, first, emoji);
    if (cluster) {
        glyph = FirstCluster + clusterCount;
        clusters[clusterCount++] = cluster;
    }
    if (!known[emoji]) known[emoji] = [NSMutableDictionary new];
    [known[emoji] setObject:[NSNumber numberWithUnsignedInt:glyph] forKey:key];
    return glyph;
}

BOOL LumenIsClusterGlyph(NSGlyph glyph)
{
    return glyph >= FirstCluster && glyph - FirstCluster < clusterCount;
}

CGFloat LumenClusterAdvance(NSGlyph glyph, CGFloat size)
{
    Cluster *cluster = clusters[glyph - FirstCluster];
    return ceil(cluster->advance * cluster->scale * fabs(size));
}

static void drawCluster(CairoFontInfo *font, NSGlyph glyph, cairo_t *ct)
{
    Cluster *cluster = clusters[glyph - FirstCluster];
    if (!cluster->face) return;
    cairo_matrix_t matrix;
    cairo_glyph_t glyphs[cluster->count];
    double x, y, red, green, blue, alpha = 1;

    cairo_get_current_point(ct, &x, &y);
    cairo_scaled_font_get_font_matrix(font->_scaled, &matrix);
    cairo_matrix_scale(&matrix, cluster->scale, cluster->scale);
    for (unsigned i = 0; i < cluster->count; i++) {
        double dx = cluster->glyphs[i].x, dy = -cluster->glyphs[i].y;
        cairo_matrix_transform_distance(&matrix, &dx, &dy);
        glyphs[i] = (cairo_glyph_t){ cluster->glyphs[i].index, x + dx, y + dy };
    }
    cairo_save(ct);
    // Color glyphs ignore the text color, so apply its opacity separately.
    cairo_pattern_get_rgba(cairo_get_source(ct), &red, &green, &blue, &alpha);
    if (alpha < 1) cairo_push_group(ct);
    cairo_set_source_rgb(ct, red, green, blue);
    cairo_set_font_face(ct, cluster->face->cairo);
    cairo_set_font_matrix(ct, &matrix);
    cairo_show_glyphs(ct, glyphs, cluster->count);
    if (alpha < 1) {
        cairo_pop_group_to_source(ct);
        cairo_paint_with_alpha(ct, alpha);
    }
    cairo_restore(ct);
    cairo_move_to(ct, x + [font advancementForGlyph:glyph].width, y);
}

void LumenShowText(CairoFontInfo *font, const char *text, cairo_t *ct)
{
    double x = 0, y = 0;
    cairo_glyph_t *glyphs = NULL;
    int count = 0;
    cairo_text_extents_t extents;

    if (cairo_has_current_point(ct)) cairo_get_current_point(ct, &x, &y);
    if (cairo_scaled_font_text_to_glyphs(font->_scaled, x, y, text, -1, &glyphs, &count,
                                         NULL, NULL, NULL) != CAIRO_STATUS_SUCCESS) {
        cairo_show_text(ct, text);
        return;
    }
    cairo_show_glyphs(ct, glyphs, count);
    cairo_scaled_font_glyph_extents(font->_scaled, glyphs, count, &extents);
    cairo_glyph_free(glyphs);
    cairo_move_to(ct, x + extents.x_advance, y + extents.y_advance);
}

BOOL LumenDrawClusters(CairoFontInfo *font, const NSGlyph *glyphs, int length, cairo_t *ct)
{
    int i = 0, start = 0;
    while (i < length && !LumenIsClusterGlyph(glyphs[i])) i++;
    if (i == length) return NO;
    for (; i < length; i++) {
        if (!LumenIsClusterGlyph(glyphs[i])) continue;
        if (i > start) [font drawGlyphs:glyphs + start length:i - start on:ct];
        drawCluster(font, glyphs[i], ct);
        start = i + 1;
    }
    if (length > start) [font drawGlyphs:glyphs + start length:length - start on:ct];
    return YES;
}

// Glyph generation

static BOOL isVariation(ucs4_t c)
{
    return (c >= 0xfe00 && c <= 0xfe0f) || (c >= 0xe0100 && c <= 0xe01ef);
}

// Characters that can continue an emoji cluster on their own.
static BOOL joins(unichar c)
{
    return (c >= 0xd800 && c <= 0xdfff) || c == 0x200d || c == 0x20e3 || isVariation(c);
}

// Whether a cluster may run across this index. The joiner also binds the plain
// symbol after it, such as the heart in a couple or the sign in a shrug.
static BOOL bound(NSString *string, NSUInteger at)
{
    return at && at < [string length]
        && (joins([string characterAtIndex:at]) || [string characterAtIndex:at - 1] == 0x200d);
}

static ucs4_t characterAt(const unichar *text, NSUInteger length)
{
    if (length > 1 && (text[0] & 0xfc00) == 0xd800 && (text[1] & 0xfc00) == 0xdc00)
        return 0x10000 + ((text[0] & 0x3ff) << 10) + (text[1] & 0x3ff);
    return text[0];
}

// Follow the text's own request, then the character's Unicode default. "✓" and
// "©" stay text unless a variation selector or joiner asks for an emoji.
static BOOL isEmoji(const unichar *text, NSUInteger length)
{
    ucs4_t first = characterAt(text, length);
    NSUInteger next = first > 0xffff ? 2 : 1;
    if (!uc_is_property_emoji(first) && !uc_is_property_extended_pictographic(first)) return NO;
    if (next < length && text[next] == 0xfe0e) return NO;
    if (uc_is_property_emoji_presentation(first)) return YES;
    for (NSUInteger i = next; i < length; i++) {
        if (text[i] == 0xfe0f) return YES;
        if (uc_is_property_extended_pictographic(first)
            && (text[i] == 0x200d || uc_is_property_emoji_modifier(characterAt(text + i, length - i))))
            return YES;
    }
    return NO;
}

// Whether the font has no glyph for a character it should draw. GNUstep would show "?".
static BOOL lacks(GSFontInfo *font, unichar c)
{
    return c >= 0x80 && c != NSAttachmentCharacter && [font glyphForCharacter:c] == NSNullGlyph
        && ![[NSCharacterSet controlCharacterSet] characterIsMember:c];
}

// Widen a range so that every cluster it touches is whole.
static NSRange wholeClusters(NSString *string, NSRange range)
{
    NSUInteger start = range.location, end = NSMaxRange(range);
    while (bound(string, start)) start--;
    while (bound(string, end)) end++;
    return NSMakeRange(start, end - start);
}

typedef void (*GenerateGlyphs)(id, SEL, id, NSUInteger, NSUInteger *, NSUInteger *);
static GenerateGlyphs generatePlain;

static void generateGlyphs(id self, SEL _cmd, id <NSGlyphStorage> storage, NSUInteger count,
                           NSUInteger *glyph, NSUInteger *index)
{
    NSUInteger start = *index, end = start + count, plain = start;
    NSAttributedString *attributed = [storage attributedString];
    NSString *string = [attributed string];
    // GNUstep asks for one run at a time, so one font covers the range.
    NSFont *face = count ? [attributed attribute:NSFontAttributeName atIndex:start effectiveRange:NULL] : nil;
    GSFontInfo *font = [face ?: [NSFont userFontOfSize:0] fontInfo];
    NSRange text = wholeClusters(string, NSMakeRange(start, count));
    NSMutableData *data = nil;
    unichar local[256], *characters = local;
    char localBreaks[256], *breaks = localBreaks;

    if (text.length > 256) {
        data = [[NSMutableData alloc] initWithLength:text.length * (sizeof(unichar) + 1)];
        characters = [data mutableBytes];
        breaks = (char *)(characters + text.length);
    }
    [string getCharacters:characters range:text];
    NSUInteger i = 0;
    // BMP emoji such as U+2705 start at U+231A.
    while (i < text.length && characters[i] < 0x231a && !joins(characters[i]) && !lacks(font, characters[i])) i++;
    if (i == text.length) {
        generatePlain(self, _cmd, storage, count, glyph, index);
        [data release];
        return;
    }
    u16_grapheme_breaks(characters, text.length, breaks);

    // Plain stretches keep GNUstep's generator, including its ligatures.
    for (NSUInteger at = start; at < end;) {
        NSUInteger offset = at - text.location, from = offset, to = offset + 1;
        while (from && !breaks[from]) from--;
        while (to < text.length && !breaks[to]) to++;
        const unichar *here = characters + offset;
        NSUInteger used = 1;
        NSGlyph special = NSNullGlyph;
        ucs4_t c = characterAt(here, to - offset);

        if (isEmoji(characters + from, to - from)) {
            used = to - offset;
            // An attribute change can split a cluster. The first run draws it.
            special = from < offset ? hiddenGlyph()
                : clusterGlyph(here, used, c, YES);
        } else if (offset > from && (here[0] & 0xfc00) == 0xdc00
                   && (here[-1] & 0xfc00) == 0xd800) {
            special = hiddenGlyph(); // the other half of a split pair
        } else if (isVariation(c)) {
            used = c > 0xffff ? 2 : 1;
            special = hiddenGlyph();
        } else if (c > 0xffff) {
            used = 2;
            special = clusterGlyph(here, used, c, NO);
        } else if (lacks(font, here[0])) {
            special = clusterGlyph(here, used, c, NO);
        } else {
            at++;
            continue;
        }

        if (special == NSNullGlyph) { // no installed font has it
            unichar missing = 0xfffd;
            special = clusterGlyph(&missing, 1, missing, NO) ?: '?';
        }
        if (at > plain) {
            NSUInteger position = plain;
            generatePlain(self, _cmd, storage, at - plain, glyph, &position);
        }
        [storage insertGlyphs:&special length:1 forStartingGlyphAtIndex:*glyph characterIndex:at];
        ++*glyph;
        at = MIN(at + used, end);
        plain = at;
    }
    if (end > plain) generatePlain(self, _cmd, storage, end - plain, glyph, &plain);
    *index = end;
    [data release];
}

// Edits

// An edit next to a cluster can change it, for example when a skin tone or a
// joiner is typed or deleted. Regenerate the whole cluster, not only the edit.
typedef unsigned (*SafeBreak)(id, SEL, unsigned);
static SafeBreak breakBackward, breakForward;

static unsigned safeBackward(NSLayoutManager *self, SEL _cmd, unsigned at)
{
    NSString *string = [[self textStorage] string];
    // The last character may have lost what followed it, even at the end.
    if (at && joins([string characterAtIndex:at - 1])) at--;
    while (bound(string, at)) at--;
    return breakBackward(self, _cmd, at);
}

static unsigned safeForward(NSLayoutManager *self, SEL _cmd, unsigned at)
{
    NSString *string = [[self textStorage] string];
    at = breakForward(self, _cmd, at);
    while (bound(string, at)) at++;
    return at;
}

@interface LumenGlyphs : NSObject
@end

@implementation LumenGlyphs
+ (void)load
{
    Method method = class_getInstanceMethod([NSGlyphGenerator class],
        @selector(generateGlyphsForGlyphStorage:desiredNumberOfCharacters:glyphIndex:characterIndex:));
    Class layout = objc_getClass("GSLayoutManager");
    generatePlain = (GenerateGlyphs)method_setImplementation(method, (IMP)generateGlyphs);
    method = class_getInstanceMethod(layout, sel_registerName("_findSafeBreakMovingBackwardFrom:"));
    if (method) breakBackward = (SafeBreak)method_setImplementation(method, (IMP)safeBackward);
    method = class_getInstanceMethod(layout, sel_registerName("_findSafeBreakMovingForwardFrom:"));
    if (method) breakForward = (SafeBreak)method_setImplementation(method, (IMP)safeForward);
}
@end
