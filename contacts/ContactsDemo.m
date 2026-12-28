// SPDX-License-Identifier: GPL-2.0-or-later
// Standalone LumenContacts application.
#import <AppKit/AppKit.h>
#import <GNUstepGUI/GSTheme.h>
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/stat.h>
#include <unistd.h>
#import "LMAddresses.h"
#import "LMAddresses.inc"
#import "../kit/LumenIcons.h"
#import "../kit/LumenPeople.h"
#import "../kit/LumenFormats.h"
#import "../kit/LumenLayout.h"
#import "../kit/LumenAccessibleCollection.h"
#import "../kit/LumenSelection.inc"
#import "../kit/LumenRowList.inc"
#import "../kit/LumenSegments.inc"
#import "../kit/LumenTransition.inc"
#import "../kit/LumenProgress.inc"
#import "../kit/LumenClipboard.h"
#import "../kit/LumenForm.inc"
#import "../kit/LumenCheckpoint.inc"
#import "../kit/LumenLifetime.inc"
#define LUMEN_PRINT_EXTERNAL_PROGRESS 1
#import "../kit/LumenPrint.inc"
#import "../kit/LumenLoad.inc"
#import "../kit/GoogleView.h"
#import "../kit/AccountClient.h"

// Only disposable test runs may print fixture data.
#define ContactRecoveryLimit (32UL << 20)   // drafts and Trash together
#define ContactLog(...) do { if (!getenv("LUMEN_INSTALLED") || getenv("LUMEN_FIXTURE_LOG")) NSLog(__VA_ARGS__); } while (0)

enum {
    ToolbarHeight = LMSizeHeader,
    SidebarHeaderHeight = LMSizeHeader,
    SidebarFooterHeight = 54,
    OnlinePageSize = 100
};

static NSString *const FavoriteProperty = @"LumenFavorite";

// ---- Local AddressBook helpers ----

static NSString *property(ADRecord *record, NSString *key) {
    id value = [record valueForProperty:key];
    return [value isKindOfClass:[NSString class]] ? value : @"";
}
static BOOL isFavorite(ADPerson *person) {
    return person && [property(person, FavoriteProperty) isEqualToString:@"YES"];
}
static NSString *primaryText(ADPerson *person, NSString *key);
static NSString *personName(ADPerson *person) {
    NSString *name = [[NSString stringWithFormat:@"%@ %@", property(person, ADFirstNameProperty),
                        property(person, ADLastNameProperty)]
                      stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    if (![name length]) name = property(person, ADOrganizationProperty);
    if (![name length]) name = primaryText(person, ADEmailProperty);
    if (![name length]) name = primaryText(person, ADPhoneProperty);
    return [name length] ? name : @"Unnamed contact";
}
static NSInteger compareContacts(id a, id b, void *context) {
    return [personName(a) localizedCaseInsensitiveCompare:personName(b)];
}
static NSInteger compareLists(id a, id b, void *context) {
    return [property(a, ADGroupNameProperty) localizedCaseInsensitiveCompare:property(b, ADGroupNameProperty)];
}
static NSArray *multiEntries(ADPerson *person, NSString *key) {
    ADMultiValue *values = [person valueForProperty:key];
    NSMutableArray *entries = [NSMutableArray array];
    for (NSUInteger i = 0; i < [values count]; i++) {
        id value = [values valueAtIndex:i];
        if (value) [entries addObject:value];
    }
    return entries;
}
static NSString *primaryText(ADPerson *person, NSString *key) {
    return [multiEntries(person, key) firstObject] ?: @"";
}
static void setPrimaryText(ADPerson *person, NSString *key, NSString *label, NSString *text) {
    ADMultiValue *prior = [person valueForProperty:key];
    ADMutableMultiValue *values = prior ? [[prior mutableCopy] autorelease] :
        [[[ADMutableMultiValue alloc] initWithType:ADMultiStringProperty] autorelease];
    if ([text length]) {
        if ([values count]) [values replaceValueAtIndex:0 withValue:text];
        else [values addValue:text withLabel:label];
    } else if ([values count]) {
        [values removeValueAndLabelAtIndex:0];
    }
    if ([values count]) [person setValue:values forProperty:key];
    else [person removeValueForProperty:key];
}

// ---- Safe JSON & online contact helpers ----

static NSString *jsonString(NSDictionary *dict, NSString *key) {
    if (![dict isKindOfClass:[NSDictionary class]]) return @"";
    id value = [dict objectForKey:key];
    return [value isKindOfClass:[NSString class]] ? value : @"";
}
static BOOL jsonBool(NSDictionary *dict, NSString *key) {
    if (![dict isKindOfClass:[NSDictionary class]]) return NO;
    id value = [dict objectForKey:key];
    return ([value isKindOfClass:[NSNumber class]] || [value isKindOfClass:[NSString class]])
        ? [value boolValue] : NO;
}
static NSInteger jsonInt(NSDictionary *dict, NSString *key, NSInteger fallback) {
    if (![dict isKindOfClass:[NSDictionary class]]) return fallback;
    id value = [dict objectForKey:key];
    return [value isKindOfClass:[NSNumber class]] ? [value integerValue] : fallback;
}
static NSArray *jsonStringList(NSDictionary *dict, NSString *key) {
    if (![dict isKindOfClass:[NSDictionary class]]) return [NSArray array];
    id raw = [dict objectForKey:key];
    if (![raw isKindOfClass:[NSArray class]]) return [NSArray array];
    NSMutableArray *out = [NSMutableArray array];
    for (id item in raw) {
        if ([item isKindOfClass:[NSString class]]) {
            NSString *trimmed = [item stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if ([trimmed length]) [out addObject:trimmed];
        }
    }
    return out;
}
static NSArray *onlineRowValues(NSDictionary *row) {
    NSMutableArray *vals = [NSMutableArray arrayWithCapacity:4];
    id raw = [row isKindOfClass:[NSDictionary class]] ? [row objectForKey:@"values"] : nil;
    NSArray *arr = [raw isKindOfClass:[NSArray class]] ? raw : nil;
    for (NSUInteger i = 0; i < 4; i++) {
        id item = (arr && i < [arr count]) ? [arr objectAtIndex:i] : nil;
        [vals addObject:[item isKindOfClass:[NSString class]] ? item : @""];
    }
    return vals;
}
static NSArray *onlineEditorValues(NSDictionary *row, BOOL work) {
    NSArray *base = onlineRowValues(row);
    if (!work) return base;
    return [base arrayByAddingObjectsFromArray:[NSArray arrayWithObjects:
        jsonString(row, @"company"), jsonString(row, @"job"), nil]];
}
static NSArray *onlineRowEmails(NSDictionary *row) {
    NSMutableArray *list = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    NSString *primary = [[onlineRowValues(row) objectAtIndex:2]
        stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([primary length]) {
        [list addObject:primary];
        [seen addObject:[primary lowercaseString]];
    }
    for (NSString *e in jsonStringList(row, @"emails")) {
        NSString *lower = [e lowercaseString];
        if (![seen containsObject:lower]) {
            [seen addObject:lower];
            [list addObject:e];
        }
    }
    return list;
}
static NSArray *onlineRowPhones(NSDictionary *row) {
    NSMutableArray *list = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    NSString *primary = [[onlineRowValues(row) objectAtIndex:3]
        stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([primary length]) {
        [list addObject:primary];
        [seen addObject:primary];
    }
    for (NSString *p in jsonStringList(row, @"phones")) {
        if (![seen containsObject:p]) {
            [seen addObject:p];
            [list addObject:p];
        }
    }
    return list;
}
static NSString *onlineRowTitle(NSDictionary *row) {
    if (!row) return @"New Contact";
    NSString *title = [jsonString(row, @"title") stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([title length] && ![title isEqual:@"(Unnamed)"]) return title;
    NSArray *vals = onlineRowValues(row);
    NSString *joined = [[NSString stringWithFormat:@"%@ %@", [vals objectAtIndex:0], [vals objectAtIndex:1]]
        stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    if ([joined length]) return joined;
    NSString *company = [jsonString(row, @"company") stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([company length]) return company;
    NSString *email = [onlineRowEmails(row) firstObject];
    if ([email length]) return email;
    NSString *phone = [onlineRowPhones(row) firstObject];
    if ([phone length]) return phone;
    return @"Unnamed contact";
}
static NSString *onlineRowSubtitle(NSDictionary *row) {
    if (!row) return @"";
    NSString *company = jsonString(row, @"company");
    if ([company length] && ![company isEqual:onlineRowTitle(row)]) return company;
    NSString *sub = jsonString(row, @"subtitle");
    if ([sub length]) return sub;
    NSString *job = jsonString(row, @"job");
    if ([job length]) return job;
    NSString *email = [onlineRowEmails(row) firstObject];
    if ([email length]) return email;
    return [onlineRowPhones(row) firstObject] ?: @"";
}
static NSString *firstInitial(NSString *name) {
    NSString *trimmed = [name stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![trimmed length]) return @"#";
    return [[trimmed substringWithRange:[trimmed rangeOfComposedCharacterSequenceAtIndex:0]] uppercaseString];
}
static NSString *formatNumber(NSInteger value) {
    if (value < 0) return @"0";
    NSString *raw = [NSString stringWithFormat:@"%ld", (long)value];
    NSUInteger len = [raw length];
    if (len <= 3) return raw;
    NSMutableString *out = [NSMutableString stringWithCapacity:len + len / 3];
    NSUInteger first = len % 3;
    if (first == 0) first = 3;
    [out appendString:[raw substringToIndex:first]];
    for (NSUInteger i = first; i < len; i += 3) {
        [out appendString:@","];
        [out appendString:[raw substringWithRange:NSMakeRange(i, 3)]];
    }
    return out;
}
static NSString *formatCompactNumber(NSInteger value) {
    if (value < 0) return @"";
    if (value >= 1000000) return [NSString stringWithFormat:@"%.1fm", value / 1000000.0];
    if (value >= 10000) return [NSString stringWithFormat:@"%ldk", (long)(value / 1000)];
    if (value >= 1000) return [NSString stringWithFormat:@"%.1fk", value / 1000.0];
    return [NSString stringWithFormat:@"%ld", (long)value];
}
static inline BOOL hasControlChars(NSString *text) {
    NSUInteger len = [text length];
    for (NSUInteger i = 0; i < len; i++) {
        if ([text characterAtIndex:i] < 32) return YES;
    }
    return NO;
}
static NSString *vcardEscape(NSString *value) {
    if (![value length]) return @"";
    NSMutableString *s = [NSMutableString stringWithString:value];
    [s replaceOccurrencesOfString:@"\\" withString:@"\\\\" options:0 range:NSMakeRange(0, [s length])];
    [s replaceOccurrencesOfString:@"\r\n" withString:@"\\n" options:0 range:NSMakeRange(0, [s length])];
    [s replaceOccurrencesOfString:@"\n" withString:@"\\n" options:0 range:NSMakeRange(0, [s length])];
    [s replaceOccurrencesOfString:@";" withString:@"\\;" options:0 range:NSMakeRange(0, [s length])];
    [s replaceOccurrencesOfString:@"," withString:@"\\," options:0 range:NSMakeRange(0, [s length])];
    return s;
}
static NSString *onlineRowVCard(NSDictionary *row) {
    NSArray *vals = onlineRowValues(row);
    NSString *given = [vals objectAtIndex:0];
    NSString *family = [vals objectAtIndex:1];
    NSString *title = onlineRowTitle(row);
    NSMutableString *vcf = [NSMutableString string];
    [vcf appendString:@"BEGIN:VCARD\r\nVERSION:3.0\r\n"];
    [vcf appendFormat:@"N:%@;%@;;;\r\n", vcardEscape(family), vcardEscape(given)];
    [vcf appendFormat:@"FN:%@\r\n", vcardEscape(title)];
    NSString *company = jsonString(row, @"company");
    if ([company length]) [vcf appendFormat:@"ORG:%@\r\n", vcardEscape(company)];
    NSString *job = jsonString(row, @"job");
    if ([job length]) [vcf appendFormat:@"TITLE:%@\r\n", vcardEscape(job)];
    NSArray *emails = onlineRowEmails(row);
    for (NSUInteger i = 0; i < [emails count]; i++)
        [vcf appendFormat:@"EMAIL;TYPE=INTERNET%s:%@\r\n", i == 0 ? ",PREF" : "", vcardEscape([emails objectAtIndex:i])];
    NSArray *phones = onlineRowPhones(row);
    for (NSUInteger i = 0; i < [phones count]; i++)
        [vcf appendFormat:@"TEL;TYPE=%s:%@\r\n", i == 0 ? "CELL,PREF" : "VOICE", vcardEscape([phones objectAtIndex:i])];
    NSString *notes = jsonString(row, @"notes");
    if ([notes length]) [vcf appendFormat:@"NOTE:%@\r\n", vcardEscape(notes)];
    [vcf appendString:@"END:VCARD\r\n"];
    return vcf;
}
static BOOL isWarningStatus(NSString *status) {
    if (![status length]) return NO;
    NSString *low = [status lowercaseString];
    if ([low isEqualToString:@"ok"] || [low isEqualToString:@"ready"] ||
        [low isEqualToString:@"synced"] || [low isEqualToString:@"idle"] ||
        [low isEqualToString:@"connected"])
        return NO;
    return [low rangeOfString:@"sign in"].location != NSNotFound || [low rangeOfString:@"error"].location != NSNotFound ||
           [low rangeOfString:@"fail"].location != NSNotFound ||
           [low rangeOfString:@"offline"].location != NSNotFound ||
           [low rangeOfString:@"auth"].location != NSNotFound ||
           [low rangeOfString:@"expired"].location != NSNotFound ||
           [low rangeOfString:@"stale"].location != NSNotFound;
}

// ---- Wrapped semantic text drawing & measurement (GNUstep 0.32 safe) ----

static void drawSemanticText(NSString *s, NSRect rect, CGFloat size, BOOL bold,
                             NSColor *color, BOOL rtl) {
    if (![s length] || NSWidth(rect) < 1 || NSHeight(rect) < 1 || !color) return;
    NSFont *font = LMFont(size, bold);
    if (!rtl) {
        LMDrawLabel(s, rect, font, color);
        return;
    }
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        font, NSFontAttributeName, color, NSForegroundColorAttributeName, nil];
    NSString *fit = LMFit(s, NSWidth(rect), attrs);
    NSSize ext = [fit sizeWithAttributes:attrs];
    [fit drawAtPoint:NSMakePoint(NSMaxX(rect) - ext.width, NSMinY(rect)) withAttributes:attrs];
}

static NSArray *wrapLines(NSString *text, CGFloat width, NSDictionary *attrs, NSUInteger maxLines) {
    if (![text length] || width < 20) return [NSArray array];
    NSMutableArray *lines = [NSMutableArray array];
    NSArray *paragraphs = [text componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];
    for (NSString *para in paragraphs) {
        if (![para length]) {
            [lines addObject:@""];
            if (maxLines && [lines count] >= maxLines) break;
            continue;
        }
        NSArray *words = [para componentsSeparatedByString:@" "];
        NSMutableString *current = [NSMutableString string];
        for (NSString *word in words) {
            NSString *candidate = [current length] ? [NSString stringWithFormat:@"%@ %@", current, word] : word;
            if ([candidate sizeWithAttributes:attrs].width <= width || ![current length]) {
                [current setString:candidate];
            } else {
                [lines addObject:[[current copy] autorelease]];
                [current setString:word];
                if (maxLines && [lines count] >= maxLines) break;
            }
        }
        if (maxLines && [lines count] >= maxLines) break;
        if ([current length]) [lines addObject:[[current copy] autorelease]];
        if (maxLines && [lines count] >= maxLines) break;
    }
    return lines;
}
static CGFloat drawWrappedSemanticLabel(NSString *text, NSRect area, CGFloat fontSize,
                                        BOOL bold, NSColor *color, NSUInteger maxLines, BOOL rtl) {
    if (![text length] || NSWidth(area) < 20 || !color) return 0;
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(fontSize, bold), NSFontAttributeName,
        color, NSForegroundColorAttributeName, nil];
    NSArray *lines = wrapLines(text, NSWidth(area), attrs, maxLines);
    CGFloat lineH = floor(fontSize * 1.42 + 1);
    for (NSUInteger i = 0; i < [lines count]; i++) {
        NSString *line = LMFit([lines objectAtIndex:i], NSWidth(area), attrs);
        NSRect row = NSMakeRect(NSMinX(area), NSMinY(area) + i * lineH, NSWidth(area), lineH + 4);
        if (rtl) {
            NSSize ext = [line sizeWithAttributes:attrs];
            [line drawAtPoint:NSMakePoint(NSMaxX(row) - ext.width, NSMinY(row)) withAttributes:attrs];
        } else {
            [line drawInRect:row withAttributes:attrs];
        }
    }
    return [lines count] * lineH;
}

// The middle square of an ordinary color picture, averaged down. Nil for other kinds.
// Drawing the whole of it instead would leave GNUstep holding a full-size copy.
static NSBitmapImageRep *middleSquare(NSBitmapImageRep *from, NSInteger size) {
    if (![from isKindOfClass:[NSBitmapImageRep class]]) return nil;
    NSInteger parts = [from samplesPerPixel], stride = [from bytesPerRow], step = [from bitsPerPixel] / 8;
    if ([from bitsPerSample] != 8 || [from isPlanar] ||
        parts != ([from hasAlpha] ? 4 : 3) || ([from bitmapFormat] & ~NSAlphaNonpremultipliedBitmapFormat) ||
        ![[NSArray arrayWithObjects:NSCalibratedRGBColorSpace,NSDeviceRGBColorSpace,nil]
            containsObject:[from colorSpaceName]]) return nil;
    NSInteger side = MIN([from pixelsWide], [from pixelsHigh]);
    const uint8_t *in = [from bitmapData] + ([from pixelsHigh] - side) / 2 * stride + ([from pixelsWide] - side) / 2 * step;
    NSBitmapImageRep *to = [[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:size pixelsHigh:size
        bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:[from colorSpaceName]
        bytesPerRow:size * 4 bitsPerPixel:32] autorelease];
    uint8_t *out = [to bitmapData];
    BOOL plain = ([from bitmapFormat] & NSAlphaNonpremultipliedBitmapFormat) != 0;
    for (NSInteger y = 0; y < size; y++) for (NSInteger x = 0; x < size; x++, out += 4) {
        NSInteger top = y * side / size, bottom = (y + 1) * side / size;
        NSInteger left = x * side / size, right = (x + 1) * side / size;
        uint64_t sum[4] = {0, 0, 0, 0}, count = (uint64_t)((bottom - top) * (right - left));
        for (NSInteger row = top; row < bottom; row++) {
            const uint8_t *px = in + row * stride + left * step;
            for (NSInteger column = left; column < right; column++, px += step) {
                unsigned alpha = parts == 4 ? px[3] : 255, weight = plain ? alpha : 255;
                for (int i = 0; i < 3; i++) sum[i] += px[i] * weight;
                sum[3] += alpha;
            }
        }
        for (int i = 0; i < 3; i++) out[i] = (uint8_t)(sum[i] / (count * 255));
        out[3] = (uint8_t)(sum[3] / count);
    }
    return to;
}

// A picture as the avatar needs it: twice the card's largest, so it stays sharp at 200%. A
// photo from a camera takes tens of megabytes once it is decoded, and only this is kept.
static NSImage *avatarPhoto(NSData *data) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSImage *whole = [[[NSImage alloc] initWithData:data] autorelease], *kept = nil;
    CGFloat side = MIN([whole size].width, [whole size].height);
    NSBitmapImageRep *rep = (NSBitmapImageRep *)[[whole representations] firstObject];
    NSInteger limit = 144;
    if (side > 0 && MIN([rep pixelsWide], [rep pixelsHigh]) > limit && (rep = middleSquare(rep, limit))) {
        kept = [[NSImage alloc] initWithSize:NSMakeSize(limit, limit)];
        [rep setSize:[kept size]];
        [kept addRepresentation:rep];
    } else if (side > 0) kept = [whole retain];
    [pool drain];
    return [kept autorelease];
}

static NSImage *personPhoto(ADPerson *person) {
    if (!person) return nil;
    static NSMutableDictionary *cache = nil;
    if (!cache) cache = [[NSMutableDictionary alloc] init];
    NSData *data = [person imageData];
    if (![data length] && [[person imageDataFile] length]) data = [NSData dataWithContentsOfFile:[person imageDataFile]];
    if (![data length]) return nil;
    NSString *uid = [person uniqueId] ?: [NSString stringWithFormat:@"%p", person];
    id mod = [person valueForProperty:ADModificationDateProperty];
    NSString *cacheKey = [NSString stringWithFormat:@"%@-%@-%lu", uid, mod ?: @"", (unsigned long)[data length]];
    id cached = [cache objectForKey:cacheKey];
    if (cached) return [cached isKindOfClass:[NSImage class]] ? cached : nil;
    if ([cache count] > 96) [cache removeAllObjects];
    NSImage *img = avatarPhoto(data);
    [cache setObject:img ?: (id)[NSNull null] forKey:cacheKey];
    return img;
}

// Center-anchored 6% avatar press compression via LMDrawPersonAvatar.
static void drawCompressedAvatar(NSString *displayName, NSImage *photo, NSRect rect, CGFloat press) {
    if (NSIsEmptyRect(rect)) return;
    CGFloat p = LMReducedMotion() ? 0.0 : MAX(0.0, MIN(1.0, press));
    CGFloat d = MIN(NSWidth(rect), NSHeight(rect));
    CGFloat inset = d * LMSpringCompression * p * 0.5;
    LMDrawPersonAvatar(displayName, photo, NSInsetRect(rect, inset, inset));
}

static void drawPersonCompressedAvatar(ADPerson *person, NSImage *overridePhoto, BOOL forceNoPhoto,
                                       NSRect rect, CGFloat press) {
    NSImage *photo = forceNoPhoto ? nil : (overridePhoto ?: personPhoto(person));
    drawCompressedAvatar(person ? personName(person) : @"New Contact", photo, rect, press);
}

// ---- Domain Vector Glyphs & Expressive LMBarButton / LMBarField ----

typedef NS_ENUM(NSInteger, ContactGlyph) {
    ContactGlyphNone = 0,
    ContactGlyphBook,
    ContactGlyphGroup,
    ContactGlyphHeart,
    ContactGlyphPerson,
    ContactGlyphEdit,
    ContactGlyphExport,
    ContactGlyphImport,
    ContactGlyphMerge,
    ContactGlyphStar,
    ContactGlyphCamera,
    ContactGlyphCloud,
    ContactGlyphLock,
    ContactGlyphSettings
};

static void drawContactGlyph(ContactGlyph kind, NSRect box, NSColor *strokeColor,
                             BOOL starFilled, LMPalette pal, unsigned surfaceHex) {
    if (kind == ContactGlyphNone || NSIsEmptyRect(box)) return;
    if (kind == ContactGlyphStar) {
        LMDrawStar(box, starFilled, pal, surfaceHex);
        return;
    }
    CGFloat scale = MIN(NSWidth(box), NSHeight(box)) / (CGFloat)LMSizeIcon;
    NSBezierPath *line = [NSBezierPath bezierPath];
#define CMOVE(a,b) [line moveToPoint:NSMakePoint((a), (b))]
#define CLINE(a,b) [line lineToPoint:NSMakePoint((a), (b))]
#define COVAL(a,b,c,d) [line appendBezierPathWithOvalInRect:NSMakeRect((a), (b), (c), (d))]
#define CRECT(a,b,c,d,e) [line appendBezierPathWithRoundedRect:NSMakeRect((a), (b), (c), (d)) xRadius:(e) yRadius:(e)]
    switch (kind) {
        case ContactGlyphBook:
            CRECT(3.5, 2.5, 13, 15, 2); COVAL(8, 5.2, 4, 4);
            CMOVE(6.8, 14.2); CLINE(6.8, 13); CLINE(8.5, 11.5); CLINE(11.5, 11.5); CLINE(13.2, 13); CLINE(13.2, 14.2);
            CMOVE(2, 6.2); CLINE(4.2, 6.2); CMOVE(2, 13.8); CLINE(4.2, 13.8);
            break;
        case ContactGlyphGroup:
            COVAL(3.8, 3.5, 5.4, 5.4); COVAL(11.2, 4.4, 4.4, 4.4);
            CMOVE(2, 16); CLINE(2, 13.2); CLINE(4.4, 10.8); CLINE(9.2, 10.8); CLINE(11.6, 13.2); CLINE(11.6, 16);
            CMOVE(13, 11.2); CLINE(15.2, 11.2); CLINE(17.6, 13.2); CLINE(17.6, 16);
            break;
        case ContactGlyphHeart:
            CMOVE(10, 16.2);
            [line curveToPoint:NSMakePoint(2.5, 7.2) controlPoint1:NSMakePoint(7.5, 14.2) controlPoint2:NSMakePoint(2.5, 10.2)];
            [line curveToPoint:NSMakePoint(10, 5.8) controlPoint1:NSMakePoint(2.5, 3.2) controlPoint2:NSMakePoint(7.5, 2.2)];
            [line curveToPoint:NSMakePoint(17.5, 7.2) controlPoint1:NSMakePoint(12.5, 2.2) controlPoint2:NSMakePoint(17.5, 3.2)];
            [line curveToPoint:NSMakePoint(10, 16.2) controlPoint1:NSMakePoint(17.5, 10.2) controlPoint2:NSMakePoint(12.5, 14.2)];
            break;
        case ContactGlyphPerson:
            COVAL(6.5, 3, 7, 7); CMOVE(4, 16.8); CLINE(4, 14.4);
            CLINE(6.5, 12); CLINE(13.5, 12); CLINE(16, 14.4); CLINE(16, 16.8);
            break;
        case ContactGlyphEdit:
            CMOVE(3.5, 16); CLINE(4.5, 12); CLINE(13.2, 3.3); CLINE(16.5, 6.6);
            CLINE(7.8, 15.3); [line closePath]; CMOVE(11.5, 5.0); CLINE(14.8, 8.3);
            break;
        case ContactGlyphExport:
            CMOVE(6.5, 7.5); CLINE(3.5, 7.5); CLINE(3.5, 17); CLINE(16.5, 17); CLINE(16.5, 7.5); CLINE(13.5, 7.5);
            CMOVE(10, 12.5); CLINE(10, 2.5); CMOVE(6.8, 5.7); CLINE(10, 2.5); CLINE(13.2, 5.7);
            break;
        case ContactGlyphImport:
            CMOVE(6.5, 7.5); CLINE(3.5, 7.5); CLINE(3.5, 17); CLINE(16.5, 17); CLINE(16.5, 7.5); CLINE(13.5, 7.5);
            CMOVE(10, 2.5); CLINE(10, 12.5); CMOVE(6.8, 9.3); CLINE(10, 12.5); CLINE(13.2, 9.3);
            break;
        case ContactGlyphMerge:
            CMOVE(4, 5); CLINE(8.5, 5); CLINE(11.5, 10); CLINE(16.5, 10);
            CMOVE(4, 15); CLINE(8.5, 15); CLINE(11.5, 10);
            CMOVE(13.5, 7); CLINE(16.5, 10); CLINE(13.5, 13);
            break;
        case ContactGlyphCamera:
            CRECT(2.8, 5.8, 14.4, 10.4, 2);
            CMOVE(6.8, 5.8); CLINE(7.8, 3.8); CLINE(12.2, 3.8); CLINE(13.2, 5.8);
            COVAL(7.5, 8.5, 5, 5);
            break;
        case ContactGlyphCloud:
            CMOVE(5.8, 14.8); CLINE(14.2, 14.8);
            [line curveToPoint:NSMakePoint(14.8, 8.5) controlPoint1:NSMakePoint(17.8, 14.8) controlPoint2:NSMakePoint(18, 8.8)];
            [line curveToPoint:NSMakePoint(7, 7) controlPoint1:NSMakePoint(14.4, 3.8) controlPoint2:NSMakePoint(7.8, 3.5)];
            [line curveToPoint:NSMakePoint(5.8, 14.8) controlPoint1:NSMakePoint(2.5, 7.5) controlPoint2:NSMakePoint(2.2, 14.8)];
            break;
        case ContactGlyphLock:
            CRECT(4.8, 8.8, 10.4, 7.4, 1.8);
            CMOVE(7.2, 8.8); CLINE(7.2, 6.4);
            [line curveToPoint:NSMakePoint(12.8, 6.4) controlPoint1:NSMakePoint(7.2, 3.2) controlPoint2:NSMakePoint(12.8, 3.2)];
            CLINE(12.8, 8.8);
            break;
        case ContactGlyphSettings:
            COVAL(7, 7, 6, 6);
            CMOVE(10, 2.8); CLINE(10, 4.8); CMOVE(10, 15.2); CLINE(10, 17.2);
            CMOVE(2.8, 10); CLINE(4.8, 10); CMOVE(15.2, 10); CLINE(17.2, 10);
            CMOVE(4.8, 4.8); CLINE(6.3, 6.3); CMOVE(13.7, 13.7); CLINE(15.2, 15.2);
            CMOVE(15.2, 4.8); CLINE(13.7, 6.3); CMOVE(6.3, 13.7); CLINE(4.8, 15.2);
            break;
        case ContactGlyphNone:
        case ContactGlyphStar:
            break;
    }
#undef CMOVE
#undef CLINE
#undef COVAL
#undef CRECT
    NSAffineTransform *xf = [NSAffineTransform transform];
    [xf translateXBy:NSMidX(box) yBy:NSMidY(box)];
    [xf scaleBy:scale];
    [xf translateXBy:-LMSizeIcon / 2.0 yBy:-LMSizeIcon / 2.0];
    [line transformUsingAffineTransform:xf];
    [line setLineWidth:LMStrokeIcon * scale];
    [line setLineCapStyle:NSRoundLineCapStyle];
    [line setLineJoinStyle:NSRoundLineJoinStyle];
    [NSGraphicsContext saveGraphicsState];
    [strokeColor setStroke];
    [line stroke];
    [NSGraphicsContext restoreGraphicsState];
}

@interface LMContactBarButton : LMBarButton {
    ContactGlyph customGlyph;
    BOOL starFilled;
}
- (void)setCustomGlyph:(ContactGlyph)glyph;
- (void)setStarFilled:(BOOL)flag;
@end

@implementation LMContactBarButton
- (void)setCustomGlyph:(ContactGlyph)glyph { customGlyph = glyph; [self setNeedsDisplay:YES]; }
- (void)setStarFilled:(BOOL)flag { starFilled = flag; [self setNeedsDisplay:YES]; }
- (void)drawRect:(NSRect)dirtyRect {
    if (customGlyph == ContactGlyphNone) {
        [super drawRect:dirtyRect];
        return;
    }
    NSRect box = [self bounds];
    BOOL enabled = [self isEnabled];
    LMControlUpdate(&motion, self, enabled, hover, held || [[self cell] isHighlighted], marked);
    NSRect face = NSInsetRect(box, LMStrokeFocus, LMStrokeFocus);
    CGFloat press = MAX(0, motion.press.value);
    CGFloat pillR = MIN((CGFloat)LMRadiusButton, MIN(NSWidth(face), NSHeight(face)) * 0.5);
    CGFloat baseRadius = marked ? MIN(pillR, (CGFloat)LMRadiusControlSelected) : pillR;
    CGFloat activeRadius = marked ? LMRadiusControl : MIN(baseRadius, (CGFloat)LMRadiusButtonPressed);
    CGFloat radius = LMInterpolateRadius(baseRadius, activeRadius, press);
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:face xRadius:radius yRadius:radius];
    BOOL fillSelected = marked && !hideSelectedBg;
    unsigned surfaceHex = palette.buttonBg ? palette.buttonBg : palette.controlBg;
    if (primary && enabled) {
        surfaceHex = barDestructive ? palette.criticalFill : palette.accentFill;
        [LMRawColor(surfaceHex) set]; [path fill];
        [[[NSColor blackColor] colorWithAlphaComponent:motion.wash.value] set]; [path fill];
    } else {
        if (barOutlined && !fillSelected) {
            surfaceHex = enabled
                ? (barDestructive ? LMMixHex(palette.controlBg, palette.critical, palette.dark ? 0.14 : 0.07)
                                  : (palette.buttonBg ? palette.buttonBg : palette.controlBg))
                : palette.disabledButtonBg;
            [LMRawColor(surfaceHex) set]; [path fill];
        } else if (fillSelected) {
            surfaceHex = palette.accentSoft;
            [LMRawColor(surfaceHex) set]; [path fill];
        }
        if (motion.wash.value > 0.0) {
            unsigned washHex = barDestructive ? palette.critical : palette.ink;
            [[LMRawColor(washHex) colorWithAlphaComponent:motion.wash.value] set]; [path fill];
        }
        if (barOutlined) {
            unsigned baseEdge = palette.buttonBorder ? palette.buttonBorder : palette.outline;
            unsigned edgeHex = !enabled ? palette.disabledButtonBorder :
                fillSelected ? palette.accentBorder :
                (barDestructive ? LMMixHex(baseEdge, palette.critical, 0.45) : baseEdge);
            [LMRawColor(edgeHex) setStroke]; [path setLineWidth:LMStrokeRule]; [path stroke];
        }
    }
    if ([[self window] isKeyWindow] && [[self window] firstResponder] == self) {
        if (primary) path = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(box, 1, 1)
            xRadius:radius + 1.0 yRadius:radius + 1.0];
        [LMRawColor(primary ? palette.ink : (barDestructive ? palette.critical : palette.accentText)) set];
        [path setLineWidth:LMStrokeFocus]; [path stroke];
    }
    unsigned inkHex = !enabled ? palette.disabledText : primary ? palette.onAccent :
        barDestructive ? palette.critical : marked ? palette.accentText : palette.ink;
    BOOL rtl = LMViewIsRTL(self);
    CGFloat iconScale = 1.0 - (LMReducedMotion() ? 0.0 : LMSpringCompression * press);
    NSString *title = [self title] ?: @"";
    if (![title length]) {
        CGFloat side = LMSizeIcon * iconScale;
        NSRect iconBox = NSMakeRect(NSMidX(box) - side / 2.0, NSMidY(box) - side / 2.0, side, side);
        drawContactGlyph(customGlyph, iconBox, LMRawColor(inkHex), starFilled && enabled, palette, surfaceHex);
        return;
    }
    NSFont *font = marked ? LMFont([[self font] pointSize], YES) : [self font];
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:font, NSFontAttributeName,
        LMRawColor(inkHex), NSForegroundColorAttributeName, nil];
    CGFloat iconReserve = LMSizeIcon + LMSpace2;
    NSString *s = LMFit(title, MAX(0, NSWidth(box) - iconReserve - LMSpace2), attrs);
    NSSize size = [s sizeWithAttributes:attrs];
    CGFloat totalW = iconReserve + size.width;
    CGFloat startX = round(NSMidX(box) - totalW / 2.0);
    NSRect slot = LMLogicalRect(box, NSMakeRect(startX, NSMidY(box) - LMSizeIcon / 2.0, LMSizeIcon, LMSizeIcon), rtl);
    CGFloat inset = LMSizeIcon * (1.0 - iconScale) / 2.0;
    drawContactGlyph(customGlyph, NSInsetRect(slot, inset, inset), LMRawColor(inkHex),
                     starFilled && enabled, palette, surfaceHex);
    NSRect labelRect = LMLogicalRect(box, NSMakeRect(startX + iconReserve,
                                     round(NSMidY(box) - size.height / 2.0), size.width, size.height), rtl);
    [s drawAtPoint:labelRect.origin withAttributes:attrs];
}
@end

static LMContactBarButton *contactBarButton(NSView *parent, NSString *name, NSString *label,
                                            NSInteger lmIcon, ContactGlyph glyph,
                                            BOOL outlined, BOOL primary, SEL action) {
    LMContactBarButton *b = [[[LMContactBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    if (lmIcon >= 0) [b setIcon:lmIcon];
    if (glyph != ContactGlyphNone) [b setCustomGlyph:glyph];
    [b setOutlined:outlined];
    [b setPrimary:primary];
    [b configure:name label:label selected:NO palette:LMPaletteCurrent()];
    [b setTarget:parent];
    [b setAction:action];
    [parent addSubview:b];
    return b;
}

@interface LMContactSearchCell : NSTextFieldCell {
@public
    BOOL reserveClear;
}
@end

@implementation LMContactSearchCell
- (NSRect)drawingRectForBounds:(NSRect)theRect {
    BOOL rtl = NO;
    if ([self controlView]) rtl = LMViewIsRTL([self controlView]);
    CGFloat lead = 30.0, trail = reserveClear ? 32.0 : 8.0;
    CGFloat left = rtl ? trail : lead;
    CGFloat w = MAX(16.0, NSWidth(theRect) - lead - trail);
    CGFloat textH = [[self font] pointSize] + 6.0;
    CGFloat y = floor(NSMidY(theRect) - textH / 2.0);
    return NSMakeRect(NSMinX(theRect) + left, y, w, textH);
}
- (NSRect)titleRectForBounds:(NSRect)theRect {
    return [self drawingRectForBounds:theRect];
}
- (void)editWithFrame:(NSRect)aRect inView:(NSView *)controlView editor:(NSText *)textObj
             delegate:(id)anObject event:(NSEvent *)theEvent {
    [super editWithFrame:[self drawingRectForBounds:aRect] inView:controlView
                  editor:textObj delegate:anObject event:theEvent];
}
- (void)selectWithFrame:(NSRect)aRect inView:(NSView *)controlView editor:(NSText *)textObj
               delegate:(id)anObject start:(NSInteger)selStart length:(NSInteger)selLength {
    [super selectWithFrame:[self drawingRectForBounds:aRect] inView:controlView
                    editor:textObj delegate:anObject start:selStart length:selLength];
}
@end

@interface LMContactSearchField : LMBarField {
    BOOL showsClear;
}
- (NSString *)currentValue;
- (void)setShowsClearButton:(BOOL)flag;
@end

@implementation LMContactSearchField
+ (Class)cellClass { return [LMContactSearchCell class]; }
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        LMContactSearchCell *c = [[[LMContactSearchCell alloc] initTextCell:@""] autorelease];
        [c setEditable:YES];
        [c setSelectable:YES];
        [c setScrollable:YES];
        [c setBezeled:NO];
        [c setBordered:NO];
        [c setDrawsBackground:NO];
        [self setCell:c];
        [self setBordered:NO];
        [self setBezeled:NO];
        [self setDrawsBackground:NO];
    }
    return self;
}
- (NSString *)accessibilityLabel { return @"Search contacts"; }
- (NSString *)currentValue {
    return [self currentEditor] ? [[self currentEditor] string] : [self stringValue];
}
- (void)setShowsClearButton:(BOOL)flag {
    if (showsClear == flag) return;
    showsClear = flag;
    if ([[self cell] isKindOfClass:[LMContactSearchCell class]])
        ((LMContactSearchCell *)[self cell])->reserveClear = flag;
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    NSRect b = [self bounds];
    BOOL enabled = [self isEnabled];
    BOOL focused = [self currentEditor] != nil && [[self window] isKeyWindow];
    CGFloat pillR = MIN(NSWidth(b), NSHeight(b)) * 0.5;
    NSBezierPath *bg = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b, 0.5, 0.5)
        xRadius:MAX(0, pillR - 0.5) yRadius:MAX(0, pillR - 0.5)];
    unsigned wellHex = !enabled ? p.disabledButtonBg : (focused ? p.canvas : p.fieldBg);
    [LMRawColor(wellHex) setFill];
    [bg fill];
    NSText *ed = [self currentEditor];
    if (ed) [ed setBackgroundColor:LMRawColor(p.canvas)];
    [super drawRect:dirty];
    if (![[self currentValue] length] && ![self currentEditor]) {
        NSString *ph = [[self cell] placeholderString];
        if ([ph length]) {
            NSRect tr = [[self cell] drawingRectForBounds:b];
            drawSemanticText(ph, tr, [[self font] pointSize], NO,
                             LMRawColor(enabled ? p.mutedStrong : p.disabledText), LMViewIsRTL(self));
        }
    }
    BOOL rtl = LMViewIsRTL(self);
    NSRect iconSlot = LMLogicalRect(b, NSMakeRect(10, floor(NSMidY(b) - 8), 16, 16), rtl);
    LMDrawIcon(LMIconSearch, iconSlot, LMRawColor(focused ? p.accentText : p.mutedStrong), rtl);
    CGFloat strokeW = focused ? LMStrokeFocus : LMStrokeRule;
    NSBezierPath *ring = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b, strokeW / 2.0, strokeW / 2.0)
        xRadius:MAX(0, pillR - strokeW / 2.0) yRadius:MAX(0, pillR - strokeW / 2.0)];
    [ring setLineWidth:strokeW];
    [LMRawColor(!enabled ? p.disabledButtonBorder : focused ? p.accentFocus : p.fieldBorder) setStroke];
    [ring stroke];
}
@end

@interface LMContactOutlinedBarField : LMBarField
- (NSString *)currentValue;
@end

@implementation LMContactOutlinedBarField
- (NSString *)currentValue {
    return [self currentEditor] ? [[self currentEditor] string] : [self stringValue];
}
- (void)drawRect:(NSRect)dirty {
    [super drawRect:dirty];
    LMPalette p = LMPaletteCurrent();
    BOOL focus = [self currentEditor] != nil;
    CGFloat stroke = focus ? LMStrokeFocus : LMStrokeRule;
    NSBezierPath *outline = [NSBezierPath bezierPathWithRoundedRect:
        NSInsetRect([self bounds], stroke / 2.0, stroke / 2.0)
        xRadius:LMRadiusControl yRadius:LMRadiusControl];
    [outline setLineWidth:stroke];
    [LMRawColor(focus ? p.accentText : p.outline) setStroke];
    [outline stroke];
}
@end

@class ContactCollection;
@class ContactCard;

@interface ContactsSurface : NSView <LMAccountObserver, NSWindowDelegate, LMTransitionLayout>
{
    ADAddressBook *book;
    ADGroup *group;
    BOOL favoritesOnly;
    ADPerson *selection;
    NSArray *groups, *visible;
    NSMutableArray *rowPositions;
    NSMutableArray *rowInitials;
    LMContactSearchField *search;
    LMContactBarButton *clearSearchButton;
    LMScrollView *sidebarScroll, *listScroll, *cardScroll;
    ContactCollection *sidebarView, *list;
    CGFloat SidebarWidth, workTop, subBarHeight;
    LMLayout panes;
    LMPane page;
    LMContactBarButton *back, *remedy, *trash;
    NSDictionary *trashTarget;
    NSInteger trashIndex;
    NSInvocation *trashRetry;
    enum { TrashAsk, TrashMakeRoom, TrashSkip } trashAnswer, trashOffer;
    NSTextField *feedback;
    LMProgress *progressBar;
    LMLoadingIndicator *busyLoader;
    LMTransition *detailTransition;
    double detailTransitionProgress;
    LMSpring warningNudge;
    NSTimeInterval nudgeRequested;
    NSArray *rowKeys;
    NSMutableArray *members, *detailLabels, *copyButtons;
    NSArray *detailValues;
    NSString *searchAnchor;
    CGFloat searchOffset;
    NSUInteger restoreCount;
    BOOL searchActive, restoring, uncertain, verified, disconnected;
    NSUInteger focusField;
    NSRange focusRange;
    LMCheckpoint *store;
    NSMutableDictionary *recovery;
    NSDictionary *reviewRow, *localBase;
    NSArray *serverValues;
    NSMutableArray *merged;
    NSMutableIndexSet *conflicts;
    NSUndoManager *history;
    NSRect avatarFrame;
    NSMutableArray *keyOrder;
    ContactCard *card;

    LMContactBarButton *add, *importButton, *mergeButton, *edit, *exportButton, *favoriteButton;
    LMContactBarButton *cancel, *done, *deleteButton;
    LMContactBarButton *photoButton, *clearPhotoButton, *editFavoriteButton, *newGroupButton;
    LMContactBarButton *emptyPrimaryButton, *emptySecondaryButton;
    LMContactBarButton *mergeTargetButton;
    LMSegments *mergeSegments;
    NSArray *mergeCandidates;
    ADPerson *mergeDonor;
    BOOL merging;

    LMContactOutlinedBarField *groupField;
    NSMutableArray *fields;
    NSArray *originalEdits;
    NSMutableSet *editGroupIDs;
    NSData *pendingPhotoData;
    NSImage *pendingPhotoImage;
    NSString *pendingPhotoType;
    BOOL photoModified, editFavorite;
    BOOL editing, creating, saving, creatingGroup, discardRecovery;
    BOOL editingOnline;
    NSDictionary *editingRow;
    NSDictionary *pendingDeleteRow, *pendingDeleteSource;
    NSUInteger extraEmailCount;
    NSString *deletingSource, *deletingId;
    LMContactBarButton *addWork;
    NSString *notice;
    BOOL noticeIsError, noticeIsPositive, saidDraftWaits;
    CGFloat statusRows;

    // Online accounts state
    LMAccountClient *accountClient;
    BOOL onlineAvailable;
    BOOL onlineSourcesLoaded, choseInitialBook;
    NSArray *onlineSources;
    NSString *sourcesError;
    NSMutableDictionary *sourceTotals;
    NSDictionary *activeOnlineSource, *capabilityBook;

    NSMutableArray *onlineRows;
    NSMutableSet *onlineRowIds;
    BOOL onlineMore;
    NSInteger onlineTotal;
    NSString *onlineStatus;
    BOOL onlineLoading;
    BOOL onlineLoadingMore;
    NSString *onlineError;
    NSUInteger onlinePagingGen;
    NSUInteger pendingMoreGen;
    NSString *onlineListSource;
    NSString *onlineListQuery;
    BOOL pendingRefreshPreserveScroll;
    BOOL deferredContactRefresh;
    CGFloat savedOnlineScrollY;

    NSDictionary *selectedOnlineRow;
    NSDictionary *selectedOnlineDetail;
    NSString *selectedOnlineId;
    BOOL onlineDetailLoading;

    BOOL onlineWriting;
    NSString *pendingWriteAction;
    // A contact to show once the online address books have answered.
    NSDictionary *pendingContact;
    NSMutableArray *pendingBooks;
    BOOL pendingSearched;

    NSMutableArray *sidebarTargets;
    CGFloat sidebarContentHeight;
    NSRect loadMoreRowRect;
    BOOL hasLoadMoreRow;
}
- (void)install;
- (BOOL)canBrowse;
- (CGFloat)textScale;
- (BOOL)isTouchInput;
- (void)styleReview:(LMReview *)sheet;
- (void)syncProgressIndicator;
- (void)triggerDetailTransition;
- (NSRect)frameAt:(NSUInteger)index books:(BOOL)books;
- (NSString *)labelAt:(NSUInteger)index books:(BOOL)books;
- (void)selectIndex:(NSUInteger)i books:(BOOL)books enter:(BOOL)enter;
- (void)commitEdits:(id)sender;
- (void)beginEdit:(id)sender;
- (void)beginMerge:(id)sender;
- (void)goBack:(id)sender;
- (void)updateStatus;
- (NSString *)statusText;
- (CGFloat)editStatusRows;
- (CGFloat)editFooterHeight;
- (BOOL)draftWaits;
- (void)showPage:(LMPane)destination;
- (void)advanceFocus:(BOOL)reverse;
- (void)focusControl:(NSView *)control;
- (void)showEditForm;
- (void)addWorkDetails:(id)sender;
- (NSArray *)editValues;
- (void)restoreDraft;
- (void)startRecovery;
- (BOOL)hasDirtyDraft;
- (void)clearGroupDraft;
- (BOOL)checkpoint:(BOOL)sync;
- (void)nextConflict;
- (void)compareRow:(NSDictionary *)row;
- (void)checkReply:(NSDictionary *)reply book:(BOOL)checkingBook;
- (void)openOnlineSettings:(id)sender;
- (NSDictionary *)localSnapshot:(ADPerson *)person;
- (void)applyHistory:(NSDictionary *)snapshot expected:(NSDictionary *)expected name:(NSString *)name;
- (BOOL)mergeDonor:(ADPerson *)donor intoPrimary:(ADPerson *)primary combineMultiValues:(BOOL)combine;
- (void)undoContact:(id)sender;
- (void)showTrash:(id)sender;
- (BOOL)clearTrashSnapshot:(NSDictionary *)snapshot;
- (BOOL)preserveInTrash:(NSDictionary *)snapshot name:(NSString *)name retry:(NSInvocation *)retry;
- (NSInvocation *)retry:(SEL)selector;
- (void)expireTrash;
- (BOOL)workFieldsBlocked;
- (void)deleteSelectedContact:(id)sender;
- (void)redoContact:(id)sender;
- (void)chooseRow:(NSInteger)index;
- (void)moveSelection:(NSInteger)delta;
- (void)cancelEdit:(id)sender;
- (void)renderSidebar;
- (CGFloat)contactListWidth;
- (void)sidebarClick:(NSPoint)point;
- (void)renderListInRect:(NSRect)dirty;
- (void)renderCard;
- (void)cardAvatarActivated;
- (NSRect)cardAvatarRect;
- (void)choosePhoto:(id)sender;
- (void)reloadContacts;
- (void)listClick:(NSPoint)point;
- (void)cancelNewGroup;
- (void)focusSearch:(id)sender;
- (BOOL)canCloseNow:(BOOL)showFailureSheet;
- (BOOL)lumenPrepareSessionExit;
- (void)loadMoreOnlineContacts;
- (NSUInteger)firstVisibleRowForY:(CGFloat)minY;
- (void)clearSearch:(id)sender;
- (void)performOnlineSearch;
- (void)requestOnlineSources;
- (void)switchToOnlineSource:(NSDictionary *)source;
- (void)switchToLocalGroup:(ADGroup *)targetGroup favorites:(BOOL)favs;
- (void)rebuildRowPositions;
- (void)layoutControls;
- (void)showNotice:(NSString *)message;
- (void)noteUnreadableBook;
- (void)showNotice:(NSString *)message isError:(BOOL)err isPositive:(BOOL)pos;
- (void)closeEditForm;
- (void)beginNew:(id)sender;
- (BOOL)importVCardFiles:(NSArray *)paths;
- (BOOL)importVCardTexts:(NSArray *)texts;
- (BOOL)lumenOpenURLs:(NSArray *)urls action:(NSString *)action options:(NSDictionary *)options;
- (BOOL)lumenActivateWithOptions:(NSDictionary *)options;
- (NSDictionary *)openContact:(NSString *)identifier query:(NSString *)query;
- (NSDictionary *)openContactFailed:(NSString *)reason;
- (void)handleReply:(NSDictionary *)reply tag:(NSString *)tag;
- (void)continuePendingContact;
- (void)forgetPendingContact;
@end

#import "Collections.inc"

@interface ContactCard : NSView {
@public
    LMControlMotion avatarMotion;
    BOOL avatarPressed, avatarInside;
}
@end

@implementation ContactCard
- (BOOL)isFlipped { return YES; }
- (ContactsSurface *)contactsSurface {
    return (ContactsSurface *)[[self enclosingScrollView] superview];
}
- (void)drawRect:(NSRect)dirty {
    ContactsSurface *s = [self contactsSurface];
    LMControlUpdate(&avatarMotion, self, YES, NO, avatarPressed && avatarInside, NO);
    [s renderCard];
}
- (void)mouseDown:(NSEvent *)event {
    ContactsSurface *s = [self contactsSurface];
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    NSRect av = [s cardAvatarRect];
    if (!NSIsEmptyRect(av) && NSPointInRect(pt, av)) {
        avatarPressed = avatarInside = YES;
        [self setNeedsDisplay:YES];
        return;
    }
    [s mouseDown:event];
}
- (void)mouseDragged:(NSEvent *)event {
    if (!avatarPressed) return;
    ContactsSurface *s = [self contactsSurface];
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    BOOL inside = NSPointInRect(pt, [s cardAvatarRect]);
    if (inside != avatarInside) {
        avatarInside = inside;
        [self setNeedsDisplay:YES];
    }
}
- (void)mouseUp:(NSEvent *)event {
    if (!avatarPressed) return;
    BOOL fire = avatarInside;
    avatarPressed = avatarInside = NO;
    [self setNeedsDisplay:YES];
    if (fire) [[self contactsSurface] cardAvatarActivated];
}
@end

@implementation ContactsSurface
- (NSUserInterfaceLayoutDirection)userInterfaceLayoutDirection {
    return [[NSUserDefaults standardUserDefaults] boolForKey:@"LumenRightToLeft"]
        ? NSUserInterfaceLayoutDirectionRightToLeft : [super userInterfaceLayoutDirection];
}
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (NSRect)cardAvatarRect { return avatarFrame; }
- (void)cardAvatarActivated {
    if (editing && !editingOnline) [self choosePhoto:photoButton];
}

- (BOOL)performKeyEquivalent:(NSEvent *)event {
    NSUInteger mods = [event modifierFlags] & (NSControlKeyMask | NSCommandKeyMask | NSAlternateKeyMask | NSShiftKeyMask);
    LMPrintSheet *printSheet = [LMPrintSheet activeIn:[self window]];
    if (printSheet) {
        NSString *k = [[event charactersIgnoringModifiers] lowercaseString];
        BOOL ctrlOnly = (mods == NSCommandKeyMask || mods == NSControlKeyMask);
        if (ctrlOnly && [k isEqual:@"w"]) { [printSheet cancel:self]; return YES; }
        if (ctrlOnly && [k isEqual:@"q"]) { [NSApp terminate:self]; return YES; }
        return [printSheet performKeyEquivalent:event];
    }
    if ([LMReview activeIn:[self window]]) return [super performKeyEquivalent:event];
    NSString *chars = [[event charactersIgnoringModifiers] lowercaseString];
    unichar key = [chars length] ? [chars characterAtIndex:0] : 0;
    // Keep unmodified F10 completely free so LumenHeader toggles the XWayland menu bar.
    if (key == NSF10FunctionKey && !mods) return [super performKeyEquivalent:event];
    BOOL ctrl = mods == NSCommandKeyMask || mods == NSControlKeyMask;
    if (key=='z' && (mods & (NSControlKeyMask|NSCommandKeyMask)) && !editing && !merging &&
        ![[[self window] firstResponder] isKindOfClass:[NSText class]]) {
        if (mods & NSShiftKeyMask) [self redoContact:nil]; else [self undoContact:nil];
        return YES;
    }
    if (key == NSDeleteFunctionKey && [[self window] firstResponder]==list) {
        if (![event isARepeat]) { [deleteButton acknowledgePress]; [self deleteSelectedContact:nil]; }
        return YES;
    }
    if (ctrl && key=='s' && (editing || merging)) {
        if (![event isARepeat]) { [done acknowledgePress]; [self commitEdits:nil]; }
        return YES;
    }
    if (ctrl && key=='n') {
        if (![event isARepeat]) { [add acknowledgePress]; [self beginNew:nil]; }
        return YES;
    }
    if (ctrl && key=='e') {
        if (![event isARepeat]) { [edit acknowledgePress]; [self beginEdit:nil]; }
        return YES;
    }
    if (ctrl && key=='f' && [self canBrowse]) {
        [self focusSearch:nil];
        return YES;
    }
    if (ctrl && key=='p' && [self canBrowse]) {
        if (![event isARepeat]) [self performSelector:@selector(printContacts:) withObject:nil];
        return YES;
    }
    if (ctrl && key=='m' && [self canBrowse]) {
        if (![event isARepeat]) { [mergeButton acknowledgePress]; [self beginMerge:nil]; }
        return YES;
    }
    if (key==NSTabCharacter || key==NSBackTabCharacter) {
        [self advanceFocus:key==NSBackTabCharacter || (mods&NSShiftKeyMask)];
        return YES;
    }
    id responder = [[self window] firstResponder];
    if (key==NSF6FunctionKey && [self canBrowse]) {
        [self showPage:responder==sidebarView ? LMList : responder==list ? LMDetail : LMNavigation];
        return YES;
    }
    if (key==27) {
        if (editing || merging) { [cancel acknowledgePress]; [self cancelEdit:nil]; }
        else if (creatingGroup) [self cancelNewGroup];
        else if ([[search currentValue] length]) { [clearSearchButton acknowledgePress]; [self clearSearch:nil]; }
        else [self goBack:nil];
        return YES;
    }
    if (key=='\r' && [search currentEditor]) { [self showPage:LMList]; return YES; }
    if (key=='\r' && [responder isKindOfClass:[LMBarButton class]]) {
        if (![event isARepeat]) [(LMBarButton *)responder accessibilityPerformPress];
        return YES;
    }
    if (key=='\r' && [responder isKindOfClass:[NSButton class]]) {
        if (![event isARepeat]) [responder performClick:self];
        return YES;
    }
    // The native Wayland backend reports physical Ctrl as Command.
    BOOL shiftCtrl = mods == (NSControlKeyMask | NSShiftKeyMask) || mods == (NSCommandKeyMask | NSShiftKeyMask);
    if ((ctrl && (key == 'w' || key == 'q')) || (shiftCtrl && key == 'w')) {
        [[self window] performClose:self];
        return YES;
    }
    return [super performKeyEquivalent:event];
}

- (BOOL)isOnlineMode {
    return activeOnlineSource != nil;
}

- (NSDictionary *)currentOnlineContact {
    return selectedOnlineDetail ?: selectedOnlineRow;
}

- (BOOL)onlineSourceIsReadOnly {
    return activeOnlineSource && (disconnected || jsonBool(activeOnlineSource, @"readonly"));
}

- (BOOL)onlineContactCanEdit:(NSDictionary *)row {
    if (!row || [self onlineSourceIsReadOnly]) return NO;
    if (jsonBool(row, @"restricted")) return NO;
    return [jsonString(row, @"id") length] > 0 && [jsonString(row, @"version") length] > 0;
}

- (void)keyDown:(NSEvent *)event {
    NSString *chars = [event charactersIgnoringModifiers];
    if ([chars length]) {
        unichar key = [chars characterAtIndex:0];
        if (key == NSDownArrowFunctionKey || key == NSUpArrowFunctionKey) {
            [self moveSelection:key == NSDownArrowFunctionKey ? 1 : -1];
            return;
        }
        if (key == 27) {
            if (editing || merging) { [cancel acknowledgePress]; [self cancelEdit:nil]; return; }
            if (creatingGroup) { [self cancelNewGroup]; return; }
            if ([[search currentValue] length]) {
                [clearSearchButton acknowledgePress];
                [self clearSearch:nil];
                return;
            }
        }
        if (key == '/' && !editing && !merging && !creatingGroup) {
            [[self window] makeFirstResponder:search];
            LMSyncTextFieldEditor(search);
            return;
        }
    }
    [super keyDown:event];
}

- (void)dealloc {
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [detailTransition setLayoutDelegate:nil];
    [detailTransition stop];
    [detailTransition release];
    [accountClient invalidate];
    [accountClient release];
    accountClient = nil;
    [mergeCandidates release];
    [pendingDeleteRow release];
    [pendingDeleteSource release];
    [trashTarget release]; [trashRetry release]; [capabilityBook release];
    [recovery release]; [store release]; [localBase release]; [history release];
    [reviewRow release]; [serverValues release]; [merged release]; [conflicts release];
    [members release]; [detailLabels release]; [detailValues release]; [copyButtons release];
    [keyOrder release]; [rowKeys release]; [searchAnchor release];
    [visible release];
    [groups release];
    [rowPositions release];
    [rowInitials release];
    [fields release];
    [originalEdits release];
    [editGroupIDs release];
    [pendingPhotoData release];
    [pendingPhotoImage release];
    [pendingPhotoType release];
    [notice release];
    [onlineSources release];
    [sourcesError release];
    [sourceTotals release];
    [activeOnlineSource release];
    [onlineRows release];
    [onlineRowIds release];
    [onlineStatus release];
    [onlineError release];
    [onlineListSource release];
    [onlineListQuery release];
    [selectedOnlineRow release];
    [selectedOnlineDetail release];
    [selectedOnlineId release];
    [pendingWriteAction release];
    [pendingContact release]; [pendingBooks release];
    [editingRow release];
    [deletingSource release]; [deletingId release];
    [sidebarTargets release];
    [super dealloc];
}

- (void)install {
    page = LMList;
    workTop = LMSizeHeader;
    detailTransitionProgress = 1.0;
    detailTransition = [[LMTransition alloc] initWithSpring:LMSpringSpatialDefault];
    [detailTransition seek:1.0];
    [detailTransition setLayoutDelegate:self];

    members = [NSMutableArray new];
    detailLabels = [NSMutableArray new];
    copyButtons = [NSMutableArray new];
    keyOrder = [NSMutableArray new];
    history = [NSUndoManager new];
    book = [ADAddressBook sharedAddressBook];
    rowPositions = [NSMutableArray new];
    rowInitials = [NSMutableArray new];
    fields = [NSMutableArray new];
    editGroupIDs = [NSMutableSet new];
    onlineRows = [NSMutableArray new];
    onlineRowIds = [NSMutableSet new];
    sourceTotals = [NSMutableDictionary new];
    sidebarTargets = [NSMutableArray new];
    onlineTotal = -1;

    sidebarView = [[[ContactCollection alloc] initWithSurface:self books:YES] autorelease];
    sidebarScroll = [[[LMScrollView alloc] initWithFrame:NSZeroRect] autorelease];
    [sidebarScroll setBorderType:NSNoBorder];
    [sidebarScroll setHasVerticalScroller:YES];
    [sidebarScroll setHasHorizontalScroller:NO];
    [sidebarScroll setAutohidesScrollers:YES];
    [sidebarScroll setDrawsBackground:YES];
    [sidebarScroll setVerticalLineScroll:28];
    [sidebarScroll setDocumentView:sidebarView];
    [self addSubview:sidebarScroll];

    search = [[[LMContactSearchField alloc] initWithFrame:NSZeroRect] autorelease];
    [[search cell] setPlaceholderString:@"Search contacts"];
    [search setFont:LMFont(LMTypeLabelSize, NO)];
    [search setDelegate:(id)self];
    [self addSubview:search];

    clearSearchButton = contactBarButton(self, @"Clear search", @"", LMIconClose, ContactGlyphNone,
                                         NO, NO, @selector(clearSearch:));
    [clearSearchButton setHidden:YES];

    list = [[[ContactCollection alloc] initWithSurface:self books:NO] autorelease];
    listScroll = [[[LMScrollView alloc] initWithFrame:NSZeroRect] autorelease];
    [listScroll setBorderType:NSNoBorder];
    [listScroll setHasVerticalScroller:YES];
    [listScroll setHasHorizontalScroller:NO];
    [listScroll setAutohidesScrollers:NO];
    [listScroll setDrawsBackground:YES];
    [listScroll setVerticalLineScroll:51];
    [listScroll setVerticalPageScroll:255];
    [[listScroll contentView] setPostsBoundsChangedNotifications:YES];
    [listScroll setDocumentView:list];
    [self addSubview:listScroll];

    add = contactBarButton(self, @"New contact", @"New Contact", LMIconPlus, ContactGlyphNone,
                           NO, YES, @selector(beginNew:));
    importButton = contactBarButton(self, @"Import vCard", @"Import", -1, ContactGlyphImport,
                                    YES, NO, @selector(importVCard:));
    mergeButton = contactBarButton(self, @"Merge contacts", @"Merge", -1, ContactGlyphMerge,
                                   YES, NO, @selector(beginMerge:));
    trash = contactBarButton(self, @"Trash", @"", LMIconTrash, ContactGlyphNone,
                             YES, NO, @selector(showTrash:));
    back = contactBarButton(self, @"Lists", @"Lists", LMIconSidebarTrailing, ContactGlyphNone,
                            YES, NO, @selector(goBack:));
    feedback = LMFormLabel(self, @"");
    [feedback setFont:LMFont(LMTypeCaptionSize, YES)];
    remedy = contactBarButton(self, @"Review", @"Review", LMIconInfo, ContactGlyphNone,
                              YES, NO, @selector(reviewStatus:));
    done = contactBarButton(self, @"Save", @"Save", LMIconCheck, ContactGlyphNone,
                            NO, YES, @selector(commitEdits:));
    cancel = contactBarButton(self, @"Cancel", @"Cancel", -1, ContactGlyphNone,
                              YES, NO, @selector(cancelEdit:));

    progressBar = [[[LMProgress alloc] initWithFrame:NSZeroRect] autorelease];
    [progressBar setWavy:YES];
    [progressBar setActive:NO];
    [self addSubview:progressBar];
    busyLoader = [[[LMLoadingIndicator alloc] initWithFrame:NSMakeRect(0, 0, LMSizeLoading, LMSizeLoading)] autorelease];
    [busyLoader setActive:NO];
    [self addSubview:busyLoader];

    cardScroll = [[[LMScrollView alloc] initWithFrame:NSZeroRect] autorelease];
    [cardScroll setBorderType:NSNoBorder];
    [cardScroll setDrawsBackground:YES];
    [cardScroll setVerticalLineScroll:32];
    card = [[[ContactCard alloc] initWithFrame:NSZeroRect] autorelease];
    [cardScroll setDocumentView:card];
    [self addSubview:cardScroll];

    edit = contactBarButton(card, @"Edit contact", @"Edit", -1, ContactGlyphEdit,
                            YES, NO, @selector(beginEdit:));
    [edit setTarget:self];
    exportButton = contactBarButton(card, @"Export vCard", @"", -1, ContactGlyphExport,
                                    YES, NO, @selector(exportContact:));
    [exportButton setTarget:self];
    favoriteButton = contactBarButton(card, @"Toggle favorite", @"", -1, ContactGlyphStar,
                                      YES, NO, @selector(toggleFavorite:));
    [favoriteButton setTarget:self];
    deleteButton = contactBarButton(card, @"Move to Trash", @"", LMIconTrash, ContactGlyphNone,
                                    YES, NO, @selector(deleteSelectedContact:));
    [deleteButton setTarget:self];
    addWork = contactBarButton(card, @"Add work details", @"Add work details", LMIconPlus, ContactGlyphNone,
                               YES, NO, @selector(addWorkDetails:));
    [addWork setTarget:self];
    photoButton = contactBarButton(card, @"Choose contact photo", @"Photo…", -1, ContactGlyphCamera,
                                   YES, NO, @selector(choosePhoto:));
    [photoButton setTarget:self];
    clearPhotoButton = contactBarButton(card, @"Clear photo", @"", LMIconClose, ContactGlyphNone,
                                        YES, NO, @selector(clearPhoto:));
    [clearPhotoButton setTarget:self];
    editFavoriteButton = contactBarButton(card, @"Toggle favorite", @"", -1, ContactGlyphStar,
                                          YES, NO, @selector(toggleEditFavorite:));
    [editFavoriteButton setTarget:self];
    emptyPrimaryButton = contactBarButton(card, @"New contact", @"New contact", LMIconPlus, ContactGlyphNone,
                                          NO, YES, @selector(emptyPrimaryAction:));
    [emptyPrimaryButton setTarget:self];
    emptySecondaryButton = contactBarButton(card, @"Online Accounts…", @"Online Accounts…", -1, ContactGlyphSettings,
                                            YES, NO, @selector(openOnlineSettings:));
    [emptySecondaryButton setTarget:self];

    mergeTargetButton = contactBarButton(card, @"Choose contact to merge", @"Merge from…", LMIconChevronDown, ContactGlyphNone,
                                         YES, NO, @selector(chooseMergeCandidate:));
    [mergeTargetButton setTarget:self];
    [mergeTargetButton setHidden:YES];

    mergeSegments = [[[LMSegments alloc] initWithFrame:NSMakeRect(0, 0, 320, LMSizeControl)
        labels:[NSArray arrayWithObjects:@"Combine Fields", @"Fill Blank Only", nil]
        target:self action:@selector(mergeModeChanged:)] autorelease];
    [mergeSegments setHidden:YES];
    [card addSubview:mergeSegments];

    newGroupButton = contactBarButton(self, @"New list", @"New List", LMIconPlus, ContactGlyphNone,
                                      YES, NO, @selector(beginNewGroup:));
    groupField = [[[LMContactOutlinedBarField alloc] initWithFrame:NSZeroRect] autorelease];
    [[groupField cell] setPlaceholderString:@"List name…"];
    [groupField setDelegate:(id)self];
    [groupField setFont:LMFont(LMTypeLabelSize, NO)];
    [groupField setBezeled:YES];
    [groupField setDrawsBackground:YES];
    [groupField setTarget:self];
    [groupField setAction:@selector(commitNewGroup:)];
    [groupField setHidden:YES];
    [self addSubview:groupField];

    onlineAvailable = [LMAccountClient available];
    if (onlineAvailable) {
        accountClient = [[LMAccountClient alloc] initWithService:@"contacts" target:self];
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(contactsFocused:)
                                                     name:NSWindowDidBecomeKeyNotification object:nil];
    }

    [self reloadContacts];

    if (onlineAvailable) {
        [self requestOnlineSources];
    }

    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self selector:@selector(bookChanged:) name:ADDatabaseChangedNotification object:nil];
    [nc addObserver:self selector:@selector(appearanceChanged:) name:LMAppearanceDidChangeNotification object:nil];
    [nc addObserver:self selector:@selector(appearanceChanged:) name:GSThemeDidActivateNotification object:nil];
    [nc addObserver:self selector:@selector(appearanceChanged:) name:NSSystemColorsDidChangeNotification object:nil];
    [nc addObserver:self selector:@selector(appearanceChanged:) name:NSUserDefaultsDidChangeNotification object:nil];
    [nc addObserver:self selector:@selector(listBoundsChanged:) name:NSViewBoundsDidChangeNotification
             object:[listScroll contentView]];
}

- (void)appearanceChanged:(NSNotification *)notification {
    LMAppearanceRefresh();
    LMPalette p = LMPaletteCurrent();
    CGFloat scale = [self textScale];
    [search setFont:LMFont(LMTypeLabelSize * scale, NO)];
    [search setTextColor:LMRawColor(p.ink)];
    [search setBackgroundColor:LMRawColor(p.controlBg)];
    LMSyncTextFieldEditor(search);

    [groupField setFont:LMFont(LMTypeLabelSize * scale, NO)];
    [groupField setTextColor:LMRawColor(p.ink)];
    [groupField setBackgroundColor:LMRawColor(p.controlBg)];
    LMSyncTextFieldEditor(groupField);

    for (LMLabeledField *field in fields) {
        [field setTextColor:LMRawColor(p.ink)];
        [field setBackgroundColor:LMRawColor(p.controlBg)];
        LMSyncTextFieldEditor(field);
    }
    [self styleReview:[LMReview activeIn:[self window]]];
    [self layoutControls];
}

- (void)bookChanged:(NSNotification *)notification {
    if (!saving) [self performSelector:@selector(reloadContacts) withObject:nil afterDelay:0];
}

- (NSUInteger)favoriteCount {
    NSUInteger count = 0;
    for (ADPerson *p in [book people])
        if (isFavorite(p)) count++;
    return count;
}

- (CGFloat)favoritesDocY {
    return 44 + ([groups count] + 1) * 43 + 14;
}

- (BOOL)editHasPhoto {
    if (editingOnline) return NO;
    if (photoModified) return pendingPhotoImage != nil;
    return !creating && personPhoto(selection) != nil;
}

// ---- Online AccountClient requests & replies ----

- (void)openOnlineSettings:(id)sender {
    if ([sender isKindOfClass:[LMBarButton class]]) [(LMBarButton *)sender acknowledgePress];
    if (onlineAvailable) {
        [LMAccountClient openSettings];
        ContactLog(@"Online accounts settings opened");
    }
}

- (void)requestOnlineSources {
    if (!onlineAvailable || !accountClient) return;
    [self syncProgressIndicator];
    NSDictionary *req = [NSDictionary dictionaryWithObject:@"sources" forKey:@"op"];
    [accountClient request:req tag:@"sources"];
}

- (void)fetchOnlineListReset:(BOOL)reset preserveScroll:(BOOL)preserveScroll {
    if (!onlineAvailable || !accountClient || !activeOnlineSource) return;
    NSString *srcId = jsonString(activeOnlineSource, @"source");
    if (![srcId length]) return;
    NSString *query = [[search currentValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];

    onlinePagingGen++;
    [onlineListSource release]; onlineListSource = [srcId copy];
    [onlineListQuery release]; onlineListQuery = [query copy];

    NSUInteger limit = OnlinePageSize;
    if (preserveScroll) {
        NSUInteger cur = MAX([onlineRows count],searchActive && ![query length] ? restoreCount : 0);
        if (cur > limit) limit = MIN((NSUInteger)200, cur);
        pendingRefreshPreserveScroll = YES;
    } else {
        pendingRefreshPreserveScroll = NO;
    }

    if (reset) {
        [onlineRows removeAllObjects];
        [onlineRowIds removeAllObjects];
        onlineMore = NO;
        onlineTotal = -1;
        [onlineError release]; onlineError = nil;
        onlineLoading = YES;
        onlineLoadingMore = NO;
        [self rebuildRowPositions];
    } else {
        onlineLoading = YES;
        onlineLoadingMore = NO;
    }

    NSMutableDictionary *req = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        @"list", @"op",
        srcId, @"source",
        [NSNumber numberWithInteger:0], @"offset",
        [NSNumber numberWithUnsignedInteger:limit], @"limit",
        nil];
    if ([query length]) [req setObject:query forKey:@"q"];
    [accountClient request:req tag:@"list"];
    [self syncProgressIndicator];
    [self layoutControls];
}

- (void)loadMoreOnlineContacts {
    if (!onlineAvailable || !accountClient || !activeOnlineSource) return;
    if (!onlineMore || onlineLoading || onlineLoadingMore || onlineError) return;
    NSString *srcId = jsonString(activeOnlineSource, @"source");
    if (![srcId length]) return;

    onlineLoadingMore = YES;
    pendingMoreGen = onlinePagingGen;
    NSMutableDictionary *req = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        @"list", @"op",
        srcId, @"source",
        [NSNumber numberWithUnsignedInteger:[onlineRows count]], @"offset",
        [NSNumber numberWithInteger:OnlinePageSize], @"limit",
        nil];
    if ([onlineListQuery length]) [req setObject:onlineListQuery forKey:@"q"];
    [accountClient request:req tag:@"list-more"];
    [self syncProgressIndicator];
    [list setNeedsDisplay:YES];
}

- (void)fetchOnlineDetailForRow:(NSDictionary *)row {
    if (!onlineAvailable || !accountClient || !activeOnlineSource || !row) return;
    NSString *srcId = jsonString(activeOnlineSource, @"source");
    NSString *rowId = jsonString(row, @"id");
    if (![srcId length] || ![rowId length]) return;
    onlineDetailLoading = YES;
    NSDictionary *req = [NSDictionary dictionaryWithObjectsAndKeys:
        @"get", @"op",
        srcId, @"source",
        rowId, @"id",
        nil];
    [accountClient request:req tag:@"get"];
}

- (void)performOnlineSearch {
    if (![self isOnlineMode] || editing || merging) return;
    [[listScroll contentView] scrollToPoint:NSZeroPoint];
    [selectedOnlineRow release]; selectedOnlineRow = nil;
    [selectedOnlineDetail release]; selectedOnlineDetail = nil;
    [selectedOnlineId release]; selectedOnlineId = nil;
    [self fetchOnlineListReset:YES preserveScroll:NO];
}

- (void)clearSearch:(id)sender {
    BOOL restoreSearchFocus = ([search currentEditor] != nil) ||
        ([[self window] firstResponder] == search) || (sender == clearSearchButton);
    // GNUstep keeps an independent field editor while the search has focus.
    // Clearing just the cell leaves the old query visible and editable.
    [[search currentEditor] setString:@""];
    [search setStringValue:@""];
    [search setShowsClearButton:NO];
    [clearSearchButton setHidden:YES];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(performOnlineSearch) object:nil];
    if ([self isOnlineMode]) {
        [selectedOnlineRow release]; selectedOnlineRow = nil;
        [selectedOnlineDetail release]; selectedOnlineDetail = nil;
        [selectedOnlineId release]; selectedOnlineId = [searchAnchor copy];
        savedOnlineScrollY = searchOffset;
        [self fetchOnlineListReset:YES preserveScroll:YES];
    } else {
        if (searchAnchor) selection = (ADPerson *)[book recordForUniqueId:searchAnchor];
        [self reloadContacts];
        [[listScroll contentView] scrollToPoint:NSMakePoint(0,searchOffset)];
    }
    searchActive = NO;
    [searchAnchor release]; searchAnchor = nil;
    if (restoreSearchFocus && ![search isHiddenOrHasHiddenAncestor]) {
        [[self window] makeFirstResponder:search];
        LMSyncTextFieldEditor(search);
    }
}

- (void)listBoundsChanged:(NSNotification *)notification {
    if (![self isOnlineMode] || !onlineMore || onlineLoading || onlineLoadingMore || onlineError) return;
    NSRect visibleRect = [[listScroll contentView] bounds];
    // Keep half a page ahead of the viewport, with at most one fetch in flight.
    NSUInteger end = [self firstVisibleRowForY:NSMaxY(visibleRect)];
    if (end + OnlinePageSize / 2 >= [onlineRows count]) {
        [self loadMoreOnlineContacts];
    }
}

- (void)checkVisibleCard {
    if (![self isOnlineMode] || editing || merging || ![[self window] isVisible] || [[self window] isMiniaturized]) return;
    NSString *source = jsonString(activeOnlineSource, @"source");
    if ([source length] && [selectedOnlineId length])
        [accountClient request:[NSDictionary dictionaryWithObjectsAndKeys:
            @"checkCard", @"op", source, @"source", selectedOnlineId, @"id", nil] tag:@"checkCard"];
}

- (void)scheduleCardCheck {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(checkVisibleCard) object:nil];
    [self performSelector:@selector(checkVisibleCard) withObject:nil afterDelay:1.2];
}

- (void)syncSelectedBook {
    if (![self isOnlineMode] || editing || merging || ![[self window] isVisible] || [[self window] isMiniaturized]) return;
    NSString *source = jsonString(activeOnlineSource, @"source");
    if ([source length])
        [accountClient request:[NSDictionary dictionaryWithObjectsAndKeys:
            @"sync", @"op", source, @"source", nil] tag:@"sync"];
    [self scheduleCardCheck];
}

- (void)checkSelectedBook {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(syncSelectedBook) object:nil];
    if (![self isOnlineMode] || editing || merging) return;
    // Let rapid switches settle. One follow-up catches a quick web edit
    // during the service cooldown. Neither query repeats on an idle desktop.
    [self performSelector:@selector(syncSelectedBook) withObject:nil afterDelay:0.4];
    [self performSelector:@selector(syncSelectedBook) withObject:nil afterDelay:80];
}

- (void)contactsFocused:(NSNotification *)note {
    if ([note object] == [self window]) [self checkSelectedBook];
}

- (void)accountsChanged {
    if (!onlineAvailable) return;
    ContactLog(@"Online accounts changed: refreshing");
    [self requestOnlineSources];
    if ([self isOnlineMode] && editing) deferredContactRefresh = YES;
    if ([self isOnlineMode] && !editing) {
        savedOnlineScrollY = [[listScroll contentView] bounds].origin.y;
        // A refresh page is bounded. Never drop the tail of a long list
        // underneath someone browsing it. Still update the open card.
        if ([onlineRows count] <= 200 || savedOnlineScrollY <= 0)
            [self fetchOnlineListReset:NO preserveScroll:YES];
        if ([selectedOnlineId length]) {
            NSDictionary *stub = [NSDictionary dictionaryWithObject:selectedOnlineId forKey:@"id"];
            [self fetchOnlineDetailForRow:stub];
        }
    }
}

- (void)accountReply:(NSDictionary *)reply tag:(NSString *)tag {
    if (![reply isKindOfClass:[NSDictionary class]]) return;
    [self handleReply:reply tag:tag];
    if ([[NSArray arrayWithObjects:@"sources",@"list",@"list-more",nil] containsObject:tag]) [self continuePendingContact];
}

- (void)handleReply:(NSDictionary *)reply tag:(NSString *)tag {
    NSString *err = jsonString(reply, @"error");

    if ([tag isEqual:@"recoveryCapabilities"]) {
        BOOL current = editingOnline && !disconnected && capabilityBook == activeOnlineSource;
        [capabilityBook release]; capabilityBook = nil;
        if (!current || [err length] || ![reply objectForKey:@"workFields"]) return;
        NSMutableDictionary *bookInfo = (NSMutableDictionary *)activeOnlineSource;
        [bookInfo setObject:[reply objectForKey:@"workFields"] forKey:@"workFields"];
        if ([reply objectForKey:@"readonly"]) [bookInfo setObject:[reply objectForKey:@"readonly"] forKey:@"readonly"];
        if (![self workFieldsBlocked] && ![self onlineSourceIsReadOnly])
            [self showNotice:@"Work details available. Review your draft before saving."];
        [self layoutControls];
        ContactLog(@"Recovered work capability %d",jsonBool(bookInfo,@"workFields"));
        return;
    }
    if ([tag isEqual:@"verifyBook"] || [tag isEqual:@"verifyRow"]) {
        [self checkReply:reply book:[tag isEqual:@"verifyBook"]];
        return;
    }
    if ([tag isEqualToString:@"sync"] || [tag isEqualToString:@"checkCard"]) return; // Revisions arrive separately.
    if ([tag isEqualToString:@"sources"]) {
        onlineSourcesLoaded = YES;
        if ([err length]) {
            [sourcesError release]; sourcesError = [err copy];
            ContactLog(@"Online sources error: %@", err);
        } else {
            [sourcesError release]; sourcesError = nil;
            id raw = [reply objectForKey:@"sources"];
            NSArray *listSources = [raw isKindOfClass:[NSArray class]] ? raw : [NSArray array];
            NSMutableArray *books = [NSMutableArray array];
            for (NSDictionary *entry in listSources)
                if ([entry isKindOfClass:[NSDictionary class]]) [books addObject:[NSMutableDictionary dictionaryWithDictionary:entry]];
            [onlineSources release]; onlineSources = [books copy];
            ContactLog(@"Online sources loaded: %lu", (unsigned long)[onlineSources count]);

            if (!choseInitialBook && [onlineSources count]) {
                choseInitialBook = YES;
                if (!activeOnlineSource && !editing && !merging && !creatingGroup && !group && !favoritesOnly &&
                    ![[book people] count] && ![[search currentValue] length]) {
                    [self switchToOnlineSource:[onlineSources objectAtIndex:0]];
                }
            }
            if (activeOnlineSource) {
                NSString *curId = jsonString(activeOnlineSource, @"source");
                NSDictionary *matched = nil;
                for (NSDictionary *s in onlineSources) {
                    if ([jsonString(s, @"source") isEqualToString:curId] &&
                        [jsonString(s,@"account") isEqual:jsonString(activeOnlineSource,@"account")]) {
                        matched = s;
                        break;
                    }
                }
                disconnected = !matched;
                if (matched) {
                    if (!editingOnline && ![matched objectForKey:@"workFields"] && [activeOnlineSource objectForKey:@"workFields"])
                        [(NSMutableDictionary *)matched setObject:[activeOnlineSource objectForKey:@"workFields"] forKey:@"workFields"];
                    [activeOnlineSource release];
                    activeOnlineSource = [matched retain];
                } else {
                    if (editing || onlineWriting) {
                        [self showNotice:@"Original account disconnected. Check access to continue." isError:YES isPositive:NO];
                        [self layoutControls];
                        return;
                    }
                    [activeOnlineSource release]; activeOnlineSource = nil;
                    [onlineRows removeAllObjects];
                    [onlineRowIds removeAllObjects];
                    [selectedOnlineRow release]; selectedOnlineRow = nil;
                    [selectedOnlineDetail release]; selectedOnlineDetail = nil;
                    [selectedOnlineId release]; selectedOnlineId = nil;
                    [self reloadContacts];
                    [self showNotice:@"Online address book disconnected." isError:YES isPositive:NO];
                }
            }
        }
        if (!editing && !merging && [recovery objectForKey:@"online"]) [self restoreDraft];
        if ([self workFieldsBlocked] && !uncertain && !disconnected) {
            [self showNotice:@"Work fields unavailable. Copy your draft or check account access." isError:YES isPositive:NO];
            if (![activeOnlineSource objectForKey:@"workFields"] && ![err length] && capabilityBook!=activeOnlineSource) {
                [capabilityBook release]; capabilityBook = [activeOnlineSource retain];
                [accountClient request:[NSDictionary dictionaryWithObjectsAndKeys:@"list",@"op",
                    jsonString(capabilityBook,@"source"),@"source",[NSNumber numberWithInt:1],@"limit",nil]
                    tag:@"recoveryCapabilities"];
            }
        }
        [self syncProgressIndicator];
        [self layoutControls];
        return;
    }

    if ([tag isEqual:@"list"] || [tag isEqual:@"list-more"]) {
        NSString *live = [search currentValue];
        if (![onlineListQuery isEqual:[live stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]]) return;
    }
    if ([tag isEqualToString:@"list"]) {
        if (editing) { deferredContactRefresh=YES; onlineLoading=onlineLoadingMore=NO; [self syncProgressIndicator]; return; }
        if (![self isOnlineMode]) return;
        if (![jsonString(activeOnlineSource, @"source") isEqualToString:onlineListSource ?: @""]) return;
        onlineLoading = NO;
        [self syncProgressIndicator];
        if ([err length]) {
            [onlineError release]; onlineError = [err copy];
            onlineMore = NO;
            [self rebuildRowPositions];
            [self layoutControls];
            ContactLog(@"Online list error: %@", err);
            return;
        }
        [onlineError release]; onlineError = nil;
        for (NSString *key in [NSArray arrayWithObjects:@"readonly", @"workFields", nil])
            if ([reply objectForKey:key] && [activeOnlineSource isKindOfClass:[NSMutableDictionary class]])
                [(NSMutableDictionary *)activeOnlineSource setObject:[reply objectForKey:key] forKey:key];
        id rawRows = [reply objectForKey:@"rows"];
        NSArray *rows = [rawRows isKindOfClass:[NSArray class]] ? rawRows : [NSArray array];
        [onlineRows removeAllObjects];
        [onlineRowIds removeAllObjects];
        for (id item in rows) {
            if (![item isKindOfClass:[NSDictionary class]]) continue;
            NSString *rid = jsonString(item, @"id");
            if (![rid length] || [onlineRowIds containsObject:rid] ||
                ![jsonString(item,@"source") isEqual:onlineListSource]) continue;
            [onlineRowIds addObject:rid];
            [onlineRows addObject:item];
        }
        onlineMore = jsonBool(reply, @"more");
        onlineTotal = jsonInt(reply, @"total", -1);
        [onlineStatus release];
        onlineStatus = [jsonString(reply, @"status") copy];
        if ([reply objectForKey:@"bookTotal"])
            [sourceTotals setObject:[reply objectForKey:@"bookTotal"] forKey:onlineListSource];
        NSString *sync = jsonString(reply, @"deleteStatus");
        if ([sync length] && !editing && !onlineWriting)
            [self showNotice:sync isError:jsonBool(reply, @"deleteError") isPositive:NO];
        else if ([notice isEqual:@"Deletion pending sync"]) [self showNotice:nil];
        if (![onlineListQuery length]) {
            NSInteger countForBadge = onlineTotal >= 0 ? onlineTotal : (!onlineMore ? (NSInteger)[onlineRows count] : -1);
            if (countForBadge >= 0 && [onlineListSource length]) {
                [sourceTotals setObject:[NSNumber numberWithInteger:countForBadge] forKey:onlineListSource];
            }
        }

        if (pendingRefreshPreserveScroll && restoreCount>[onlineRows count] && onlineMore && ![onlineListQuery length]) {
            [self rebuildRowPositions];
            [self layoutControls];
            [self loadMoreOnlineContacts];
            return;
        }
        NSDictionary *matchedRow = nil;
        if ([selectedOnlineId length]) {
            for (NSDictionary *r in onlineRows) {
                if ([jsonString(r, @"id") isEqualToString:selectedOnlineId]) {
                    matchedRow = r;
                    break;
                }
            }
        }
        if (matchedRow) {
            [selectedOnlineRow release]; selectedOnlineRow = [matchedRow retain];
            if (!selectedOnlineDetail) [self fetchOnlineDetailForRow:matchedRow];
        } else if (!pendingRefreshPreserveScroll || !onlineMore || ![selectedOnlineDetail isKindOfClass:[NSDictionary class]]) {
            [selectedOnlineRow release]; selectedOnlineRow = [[onlineRows firstObject] retain];
            [selectedOnlineDetail release]; selectedOnlineDetail = nil;
            [selectedOnlineId release];
            selectedOnlineId = selectedOnlineRow ? [jsonString(selectedOnlineRow, @"id") copy] : nil;
            if (selectedOnlineRow) [self fetchOnlineDetailForRow:selectedOnlineRow];
            if (selectedOnlineRow && !pendingRefreshPreserveScroll) [self scheduleCardCheck];
        }

        [self rebuildRowPositions];
        [self layoutControls];

        if (pendingRefreshPreserveScroll) {
            pendingRefreshPreserveScroll = NO;
            if (![onlineListQuery length]) restoreCount = 0;
            CGFloat maxScrollY = MAX(0, NSHeight([list bounds]) - NSHeight([[listScroll contentView] bounds]));
            CGFloat targetY = MIN(MAX(0, savedOnlineScrollY), maxScrollY);
            [[listScroll contentView] scrollToPoint:NSMakePoint(0, targetY)];
            [listScroll reflectScrolledClipView:[listScroll contentView]];
        }
        ContactLog(@"Online contacts view: %lu loaded (total %ld, more %d)",
              (unsigned long)[onlineRows count], (long)onlineTotal, (int)onlineMore);
        return;
    }

    if ([tag isEqualToString:@"list-more"]) {
        if (editing) { deferredContactRefresh=YES; onlineLoading=onlineLoadingMore=NO; [self syncProgressIndicator]; return; }
        if (![self isOnlineMode] || pendingMoreGen != onlinePagingGen) return;
        onlineLoadingMore = NO;
        [self syncProgressIndicator];
        if ([err length]) {
            [self showNotice:err isError:YES isPositive:NO];
            [list setNeedsDisplay:YES];
            return;
        }
        id rawRows = [reply objectForKey:@"rows"];
        NSArray *rows = [rawRows isKindOfClass:[NSArray class]] ? rawRows : [NSArray array];
        NSUInteger added = 0;
        for (id item in rows) {
            if (![item isKindOfClass:[NSDictionary class]]) continue;
            NSString *rid = jsonString(item, @"id");
            if (![rid length] || [onlineRowIds containsObject:rid] ||
                ![jsonString(item,@"source") isEqual:onlineListSource]) continue;
            [onlineRowIds addObject:rid];
            [onlineRows addObject:item];
            added++;
        }
        onlineMore = added > 0 && jsonBool(reply, @"more");
        NSInteger maybeTotal = jsonInt(reply, @"total", -1);
        if (maybeTotal >= 0) {
            onlineTotal = maybeTotal;
            if (![onlineListQuery length] && [onlineListSource length]) {
                [sourceTotals setObject:[NSNumber numberWithInteger:onlineTotal] forKey:onlineListSource];
            }
        }
        [self rebuildRowPositions];
        [self layoutControls];
        if (pendingRefreshPreserveScroll && restoreCount && ![onlineListQuery length]) {
            if (onlineMore && [onlineRows count]<restoreCount) [self loadMoreOnlineContacts];
            else {
                restoreCount = 0;
                pendingRefreshPreserveScroll = NO;
                NSUInteger index = [[onlineRows valueForKey:@"id"] indexOfObject:selectedOnlineId];
                [selectedOnlineId release]; selectedOnlineId = nil;
                [self chooseRow:index == NSNotFound ? 0 : index];
                [list scrollPoint:NSMakePoint(0,savedOnlineScrollY)];
                ContactLog(@"Restored contact %@ at %.0f",selectedOnlineId,NSMinY([[listScroll contentView] bounds]));
            }
        }
        ContactLog(@"Online contacts paged: +%lu (now %lu, more %d)",
              (unsigned long)added, (unsigned long)[onlineRows count], (int)onlineMore);
        return;
    }

    if ([tag isEqualToString:@"get"]) {
        onlineDetailLoading = NO;
        if (![self isOnlineMode]) return;
        if ([err length]) {
            ContactLog(@"Online get error: %@", err);
            [card setNeedsDisplay:YES];
            return;
        }
        id rawRow = [reply objectForKey:@"row"];
        if (![rawRow isKindOfClass:[NSDictionary class]]) return;
        NSString *rid = jsonString(rawRow, @"id");
        if (editing || ![rid length] || ![rid isEqualToString:selectedOnlineId ?: @""] ||
            ![jsonString(rawRow,@"source") isEqual:jsonString(activeOnlineSource,@"source")]) return;
        [selectedOnlineDetail release];
        selectedOnlineDetail = [rawRow retain];
        for (NSUInteger i = 0; i < [onlineRows count]; i++) {
            NSDictionary *existing = [onlineRows objectAtIndex:i];
            if ([jsonString(existing, @"id") isEqualToString:rid]) {
                [onlineRows replaceObjectAtIndex:i withObject:rawRow];
                [selectedOnlineRow release];
                selectedOnlineRow = [rawRow retain];
                break;
            }
        }
        [self layoutControls];
        ContactLog(@"Online contact detail loaded: %@", onlineRowTitle(rawRow));
        return;
    }

    if ([tag isEqualToString:@"write"]) {
        onlineWriting = NO;
        [self syncProgressIndicator];
        NSString *act = [[pendingWriteAction copy] autorelease];
        [pendingWriteAction release]; pendingWriteAction = nil;
        BOOL sameBook = [deletingSource isEqual:jsonString(activeOnlineSource, @"source")];
        BOOL sameCard = sameBook && [deletingId isEqual:selectedOnlineId];
        [deletingSource release]; deletingSource = nil;
        [deletingId release]; deletingId = nil;
        BOOL deleting = [act isEqual:@"delete"];
        BOOL cancelled = deleting && [err isEqual:@"Change cancelled."];
        BOOL acknowledged = ![err length] && !jsonBool(reply,@"uncertain") && [jsonString(reply,@"status") length];
        if (deleting && (cancelled || acknowledged)) {
            [recovery removeObjectForKey:@"deletion"];
            [store flush:recovery];
        }
        if (cancelled) {
            [self showNotice:nil];
            [self layoutControls];
            return;
        }
        // The service says when it cannot tell whether a change arrived. Any other
        // refusal is final: nothing was saved, and the draft can be changed and sent again.
        BOOL refused = [err length] && !jsonBool(reply,@"uncertain") &&
            ![err hasPrefix:@"Could not confirm"] && ![err hasPrefix:@"Could not load"];
        if (refused) {
            if (deleting) { [recovery removeObjectForKey:@"deletion"]; [store flush:recovery]; }
            else { uncertain = verified = NO; [self checkpoint:YES]; }
            [self showNotice:deleting ? [NSString stringWithFormat:@"Not deleted. %@", err] :
                [NSString stringWithFormat:@"Not saved. %@", err] isError:YES isPositive:NO];
            [self layoutControls];
            ContactLog(@"Online contact write refused (%@): %@", act ?: @"", err);
            return;
        }
        if (!acknowledged) {
            [self showNotice:deleting ? @"Deletion unconfirmed. Check the account." :
                @"Save unconfirmed. Check the account. Your draft is safe here." isError:YES isPositive:NO];
            [self layoutControls];
            ContactLog(@"Online contact write failed (%@): %@", act ?: @"", err);
            return;
        }
        NSString *status = jsonString(reply, @"status");

        if (editing && editingOnline) {
            deferredContactRefresh = YES;
            [self closeEditForm];
        } else {
            [self layoutControls];
        }
        if (sameBook) {
            if (sameCard) {
                [selectedOnlineRow release]; selectedOnlineRow = nil;
                [selectedOnlineDetail release]; selectedOnlineDetail = nil;
                [selectedOnlineId release]; selectedOnlineId = nil;
            }
            [self fetchOnlineListReset:YES preserveScroll:NO];
        }
        [self showNotice:status isError:NO isPositive:YES];
        ContactLog(@"Online contact write accepted (%@): %@", act ?: @"", status);
        return;
    }
}

// ---- Row layout (shared O(N) builder, O(log N) viewport rendering & click) ----

- (void)rebuildRowPositions {
    NSMutableArray *keys = [NSMutableArray array];
    if ([self isOnlineMode]) {
        for (NSDictionary *row in onlineRows)
            [keys addObject:[NSString stringWithFormat:@"book/%@/%@",jsonString(activeOnlineSource,@"source"),jsonString(row,@"id")]];
    } else {
        for (ADPerson *person in visible) [keys addObject:[@"local/" stringByAppendingString:[person uniqueId]]];
    }
    [rowKeys release]; rowKeys = [keys copy];
    [rowPositions removeAllObjects];
    [rowInitials removeAllObjects];
    NSString *last = nil;
    CGFloat y = 0;
    if ([self isOnlineMode]) {
        for (NSDictionary *row in onlineRows) {
            NSString *initial = firstInitial(onlineRowTitle(row));
            if (![initial isEqual:last]) y += 23;
            [rowPositions addObject:[NSNumber numberWithDouble:y]];
            [rowInitials addObject:initial];
            y += 51;
            last = initial;
        }
        hasLoadMoreRow = ([onlineRows count] > 0 && !onlineError);
        if (hasLoadMoreRow) {
            loadMoreRowRect = NSMakeRect(12, y + 10, [self contactListWidth] - 24, 34);
        } else {
            loadMoreRowRect = NSZeroRect;
        }
    } else {
        for (ADPerson *person in visible) {
            NSString *initial = firstInitial(personName(person));
            if (![initial isEqual:last]) y += 23;
            [rowPositions addObject:[NSNumber numberWithDouble:y]];
            [rowInitials addObject:initial];
            y += 51;
            last = initial;
        }
        hasLoadMoreRow = NO;
        loadMoreRowRect = NSZeroRect;
    }
}

- (CGFloat)listDocumentHeight {
    if (![rowPositions count]) return 0;
    CGFloat base = [[rowPositions lastObject] doubleValue] + 52;
    if (hasLoadMoreRow) base += 56;
    return base;
}

// ---- Sidebar layout & targets ----

- (CGFloat)contactListWidth {
    return NSWidth(panes.list);
}

- (void)rebuildSidebarLayout {
    [sidebarTargets removeAllObjects];
    BOOL rtl = LMViewIsRTL(self);
    NSRect sideBand = NSMakeRect(0, 0, SidebarWidth, 4000);
    CGFloat docY = 44;
    for (NSUInteger index = 0; index <= [groups count]; index++) {
        ADGroup *item = index ? [groups objectAtIndex:index - 1] : nil;
        NSRect r = NSMakeRect(10, docY + index * 43, MAX(0, SidebarWidth - 20), 37);
        NSMutableDictionary *entry = [NSMutableDictionary dictionaryWithObjectsAndKeys:
            [NSValue valueWithRect:r], @"rect",
            @"local", @"kind",
            nil];
        if (item) [entry setObject:item forKey:@"group"];
        [sidebarTargets addObject:entry];
    }

    CGFloat favDocY = [self favoritesDocY];
    [sidebarTargets addObject:[NSDictionary dictionaryWithObjectsAndKeys:
        [NSValue valueWithRect:NSMakeRect(10, favDocY, MAX(0, SidebarWidth - 20), 37)], @"rect",
        @"favorites", @"kind",
        nil]];

    CGFloat bottomY = favDocY + 46;

    if (onlineAvailable) {
        CGFloat headerY = favDocY + 58;
        NSRect gearRect = LMLogicalRect(sideBand, NSMakeRect(SidebarWidth - 35, headerY - 4, 24, 24), rtl);
        [sidebarTargets addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            [NSValue valueWithRect:gearRect], @"rect",
            @"settings", @"kind",
            nil]];

        CGFloat y = headerY + 26;
        if (!onlineSourcesLoaded) {
            y += 32;
        } else if ([sourcesError length]) {
            [sidebarTargets addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                [NSValue valueWithRect:LMLogicalRect(sideBand, NSMakeRect(20, y + 58, 72, 26), rtl)], @"rect",
                @"retry-sources", @"kind",
                nil]];
            [sidebarTargets addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                [NSValue valueWithRect:LMLogicalRect(sideBand, NSMakeRect(98, y + 58, 82, 26), rtl)], @"rect",
                @"settings", @"kind",
                nil]];
            y += 98;
        } else if (![onlineSources count]) {
            [sidebarTargets addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                [NSValue valueWithRect:NSMakeRect(20, y + 60, MAX(0, SidebarWidth - 40), 27)], @"rect",
                @"settings", @"kind",
                nil]];
            y += 102;
        } else {
            NSMutableArray *accountOrder = [NSMutableArray array];
            NSMutableDictionary *byAccount = [NSMutableDictionary dictionary];
            for (NSDictionary *src in onlineSources) {
                NSString *acct = jsonString(src, @"account");
                if (![acct length]) acct = @"Online";
                NSMutableArray *bucket = [byAccount objectForKey:acct];
                if (!bucket) {
                    bucket = [NSMutableArray array];
                    [byAccount setObject:bucket forKey:acct];
                    [accountOrder addObject:acct];
                }
                [bucket addObject:src];
            }
            for (NSUInteger a = 0; a < [accountOrder count]; a++) {
                NSString *acct = [accountOrder objectAtIndex:a];
                if (a > 0) y += 6;
                y += 22;
                for (NSDictionary *src in [byAccount objectForKey:acct]) {
                    NSRect r = NSMakeRect(10, y, MAX(0, SidebarWidth - 20), 37);
                    [sidebarTargets addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                        [NSValue valueWithRect:r], @"rect",
                        @"online", @"kind",
                        src, @"source",
                        nil]];
                    y += 41;
                }
            }
        }
        bottomY = y + 12;
    }

    sidebarContentHeight = bottomY;
}

#import "Presentation.inc"
#import "Recovery.inc"
#import "Local.inc"

- (void)resizeSubviewsWithOldSize:(NSSize)oldSize {
    [super resizeSubviewsWithOldSize:oldSize];
    if ([detailTransition isRunning]) {
        [detailTransition stop];
        detailTransitionProgress = 1.0;
        if (card) [card setBoundsOrigin:NSZeroPoint];
    }
    if (list) [self layoutControls];
}

- (void)reloadContacts {
    if (editing || merging) return;
    [groups autorelease];
    groups = [[[book groups] sortedArrayUsingFunction:compareLists context:NULL] retain];
    if (group && ![[groups valueForKey:@"uniqueId"] containsObject:[group uniqueId]]) group = nil;
    if ([self isOnlineMode]) {
        [self layoutControls];
        return;
    }
    NSArray *all;
    if (favoritesOnly) {
        NSMutableArray *favs = [NSMutableArray array];
        for (ADPerson *p in [book people])
            if (isFavorite(p)) [favs addObject:p];
        all = favs;
    } else {
        all = group ? [group members] : [book people];
    }
    NSMutableArray *results = [NSMutableArray array];
    NSString *query = [[search currentValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    for (ADPerson *person in all) {
        NSMutableString *extra = [NSMutableString stringWithString:property(person, ADNoteProperty)];
        NSDictionary *addr = [multiEntries(person, ADAddressProperty) firstObject];
        if (addr) {
            [extra appendFormat:@" %@ %@ %@",
                [addr objectForKey:ADAddressStreetKey] ?: @"",
                [addr objectForKey:ADAddressCityKey] ?: @"",
                [addr objectForKey:ADAddressStateKey] ?: @""];
        }
        NSString *details = [NSString stringWithFormat:@"%@ %@ %@ %@ %@ %@", personName(person),
            property(person, ADOrganizationProperty), property(person, ADJobTitleProperty),
            [multiEntries(person, ADEmailProperty) componentsJoinedByString:@" "],
            [multiEntries(person, ADPhoneProperty) componentsJoinedByString:@" "], extra];
        if (![query length] || [details rangeOfString:query options:NSCaseInsensitiveSearch|NSDiacriticInsensitiveSearch].location != NSNotFound)
            [results addObject:person];
    }
    NSString *selectedID = [[selection uniqueId] copy];
    [visible autorelease];
    visible = [[results sortedArrayUsingFunction:compareContacts context:NULL] retain];
    selection = [visible firstObject];
    for (ADPerson *person in visible) {
        if ([[person uniqueId] isEqual:selectedID]) {
            selection = person;
            break;
        }
    }
    [selectedID release];

    [self rebuildRowPositions];
    [[[self window] contentView] setNeedsDisplay:YES];
    [[self window] setTitle:@"Contacts"];
    [self layoutControls];
    ContactLog(@"Contacts view: %lu visible", (unsigned long)[visible count]);
}

- (void)controlTextDidChange:(NSNotification *)notification {
    if (editing && [fields containsObject:[notification object]]) {
        [self checkpoint:NO];
        return;
    }
    if (creatingGroup && [notification object] == groupField) {
        [self checkpoint:NO];
        return;
    }
    if ([notification object] == search) {
        [self forgetPendingContact];
        NSString *query = [search currentValue];
        BOOL hasText = [query length] > 0;
        [search setShowsClearButton:hasText];
        [clearSearchButton setHidden:!hasText];
        if (!searchActive && hasText) {
            searchActive = YES;
            restoreCount = [onlineRows count];
            searchOffset = NSMinY([[listScroll contentView] bounds]);
            [searchAnchor release];
            searchAnchor = [([self isOnlineMode] ? selectedOnlineId : [selection uniqueId]) copy];
        }
        if (searchActive && !hasText) { [self clearSearch:nil]; return; }
        if ([self isOnlineMode]) {
            [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(performOnlineSearch) object:nil];
            NSString *q = [query stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if ([q isEqualToString:onlineListQuery]) return;
            if (![q length]) [self performOnlineSearch];
            else [self performSelector:@selector(performOnlineSearch) withObject:nil afterDelay:0.15];
        } else {
            [[listScroll contentView] scrollToPoint:NSZeroPoint];
            [self reloadContacts];
        }
    }
}

// ---- Virtualized O(log N) Contact List Rendering ----

- (NSUInteger)firstVisibleRowForY:(CGFloat)minY {
    NSUInteger count = [rowPositions count];
    if (!count) return 0;
    NSUInteger lo = 0, hi = count;
    while (lo < hi) {
        NSUInteger mid = lo + (hi - lo) / 2;
        CGFloat y = [[rowPositions objectAtIndex:mid] doubleValue];
        if (y + 51 < minY) lo = mid + 1;
        else hi = mid;
    }
    return lo;
}

- (void)renderListInRect:(NSRect)dirty {
    NSRect listBounds = [list bounds];
    CGFloat width = NSWidth(listBounds);
    LMPalette pal = LMPaletteCurrent();
    BOOL rtl = LMViewIsRTL(self);
    [LMRawColor(pal.windowBg) setFill];
    NSRectFill(dirty);

    if ([self isOnlineMode]) {
        if (onlineLoading && ![onlineRows count]) {
            drawSemanticText(@"Loading contacts…", NSMakeRect(19, 18, MAX(1, width - 38), 20),
                             13.5, NO, LMRawColor(pal.mutedStrong), rtl);
            return;
        }
        if ([onlineError length] && ![onlineRows count]) {
            drawSemanticText(@"Unable to load contacts", NSMakeRect(19, 18, MAX(1, width - 38), 20),
                             13.5, YES, LMRawColor(pal.critical), rtl);
            drawWrappedSemanticLabel(onlineError, NSMakeRect(19, 40, MAX(20, width - 38), 60),
                                     12, NO, LMRawColor(pal.mutedStrong), 3, rtl);
            return;
        }
        NSUInteger count = [onlineRows count];
        if (!count && editingOnline && ![onlineListSource length]) {
            // A draft brought back at launch opens before the book is read.
            drawWrappedSemanticLabel(@"The contacts in this book come back when you save or cancel this draft.",
                NSMakeRect(19, 18, MAX(20, width - 38), 80), 13.5, NO, LMRawColor(pal.mutedStrong), 4, rtl);
            return;
        }
        if (!count) {
            NSString *q = [[search currentValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            NSString *empty = [q length] ? [NSString stringWithFormat:@"No matches for “%@”", q] : @"No contacts in this book";
            drawSemanticText(empty, NSMakeRect(19, 18, MAX(1, width - 38), 20),
                             13.5, NO, LMRawColor(pal.mutedStrong), rtl);
            return;
        }

        CGFloat minY = NSMinY(dirty) - 24;
        CGFloat maxY = NSMaxY(dirty) + 24;
        NSUInteger start = [self firstVisibleRowForY:minY];
        for (NSUInteger i = start; i < count; i++) {
            CGFloat y = [[rowPositions objectAtIndex:i] doubleValue];
            if (y > maxY) break;
            NSDictionary *row = [onlineRows objectAtIndex:i];
            NSString *initial = [rowInitials objectAtIndex:i];
            if (i == 0 || ![initial isEqualToString:[rowInitials objectAtIndex:i - 1]]) {
                NSRect hdr = LMLogicalRect(listBounds, NSMakeRect(19, y - 19, MAX(1, width - 38), 16), rtl);
                drawSemanticText(initial, hdr, 11.5, YES, LMRawColor(pal.mutedStrong), rtl);
            }
            NSRect rowRect = [self frameAt:i books:NO];
            [list drawRowChrome:i inRect:rowRect];
            NSString *rid = jsonString(row, @"id");
            BOOL isSelected = [rid length] && [rid isEqualToString:selectedOnlineId ?: @""];
            NSString *name = onlineRowTitle(row);
            NSRect avRect = LMLogicalRect(listBounds, NSMakeRect(17, y + 8, 31, 31), rtl);
            drawCompressedAvatar(name, nil, avRect, [list pressFractionForRow:i]);
            NSColor *nameCol = LMRawColor(isSelected ? pal.accentText : pal.ink);
            NSColor *subCol = LMRawColor(pal.mutedStrong);
            NSRect nameRect = LMLogicalRect(listBounds, NSMakeRect(58, y + 7, MAX(1, width - 70), 19), rtl);
            NSRect subRect = LMLogicalRect(listBounds, NSMakeRect(58, y + 26, MAX(1, width - 70), 17), rtl);
            drawSemanticText(name, nameRect, 14, YES, nameCol, rtl);
            drawSemanticText([onlineRowEmails(row) firstObject] ?: onlineRowSubtitle(row),
                             subRect, 11.5, NO, subCol, rtl);
        }

        if (hasLoadMoreRow && NSIntersectsRect(dirty, NSInsetRect(loadMoreRowRect, -4, -4))) {
            NSRect r = NSMakeRect(12, loadMoreRowRect.origin.y, MAX(1, width - 24), 34);
            if (onlineLoadingMore) {
                [LMRawColor(pal.surfaceAltBg) setFill];
                [[NSBezierPath bezierPathWithRoundedRect:r xRadius:LMRadiusControl yRadius:LMRadiusControl] fill];
                drawSemanticText(@"Loading more contacts…", NSMakeRect(24, r.origin.y + 8, MAX(1, NSWidth(r) - 28), 18),
                                 12, NO, LMRawColor(pal.mutedStrong), rtl);
            } else if (onlineMore) {
                NSBezierPath *morePath = [NSBezierPath bezierPathWithRoundedRect:r xRadius:LMRadiusControl yRadius:LMRadiusControl];
                [LMRawColor(pal.accentSoft) setFill];
                [morePath fill];
                [LMRawColor(pal.accentBorder) setStroke];
                [morePath setLineWidth:LMStrokeRule];
                [morePath stroke];
                NSString *moreText = onlineTotal >= 0
                    ? [NSString stringWithFormat:@"Load more (%@ of %@)", formatNumber((NSInteger)count), formatNumber(onlineTotal)]
                    : [NSString stringWithFormat:@"Load more (%@ loaded)", formatNumber((NSInteger)count)];
                drawSemanticText(moreText, NSMakeRect(24, r.origin.y + 8, MAX(1, NSWidth(r) - 24), 18),
                                 12, YES, LMRawColor(pal.accentText), rtl);
            } else if (count > 1) {
                NSString *endText = [onlineListQuery length]
                    ? [NSString stringWithFormat:@"End of %@ matches", formatNumber((NSInteger)count)]
                    : [NSString stringWithFormat:@"All %@ contacts loaded", formatNumber((NSInteger)count)];
                drawSemanticText(endText, NSMakeRect(19, r.origin.y + 8, MAX(1, width - 38), 18),
                                 11.5, NO, LMRawColor(pal.mutedStrong), rtl);
            }
        }
        return;
    }

    NSUInteger count = [visible count];
    if (!count) {
        NSString *empty = [[search currentValue] length] ? @"No matching contacts" :
                          favoritesOnly ? @"No favorite contacts" : @"No contacts";
        drawSemanticText(empty, NSMakeRect(19, 16, MAX(1, width - 38), 20),
                         14, NO, LMRawColor(pal.mutedStrong), rtl);
        return;
    }
    CGFloat minY = NSMinY(dirty) - 24;
    CGFloat maxY = NSMaxY(dirty) + 24;
    NSUInteger start = [self firstVisibleRowForY:minY];
    for (NSUInteger i = start; i < count; i++) {
        CGFloat y = [[rowPositions objectAtIndex:i] doubleValue];
        if (y > maxY) break;
        ADPerson *person = [visible objectAtIndex:i];
        NSString *name = personName(person);
        NSString *initial = [rowInitials objectAtIndex:i];
        if (i == 0 || ![initial isEqualToString:[rowInitials objectAtIndex:i - 1]]) {
            NSRect hdr = LMLogicalRect(listBounds, NSMakeRect(19, y - 19, MAX(1, width - 38), 16), rtl);
            drawSemanticText(initial, hdr, 11.5, YES, LMRawColor(pal.mutedStrong), rtl);
        }
        NSRect rowRect = [self frameAt:i books:NO];
        [list drawRowChrome:i inRect:rowRect];
        BOOL isSelected = (person == selection);
        NSRect avRect = LMLogicalRect(listBounds, NSMakeRect(17, y + 8, 31, 31), rtl);
        drawPersonCompressedAvatar(person, nil, NO, avRect, [list pressFractionForRow:i]);
        BOOL fav = isFavorite(person);
        NSColor *nameCol = LMRawColor(isSelected ? pal.accentText : pal.ink);
        NSColor *subCol = LMRawColor(pal.mutedStrong);
        NSRect nameRect = LMLogicalRect(listBounds, NSMakeRect(58, y + 7, MAX(1, width - (fav ? 92 : 70)), 19), rtl);
        drawSemanticText(name, nameRect, 14, YES, nameCol, rtl);
        if (fav) {
            unsigned surfHex = isSelected ? pal.accentSoft : pal.windowBg;
            NSRect starRect = LMLogicalRect(listBounds, NSMakeRect(width - 33, y + 10, 14, 14), rtl);
            LMDrawStar(starRect, YES, pal, surfHex);
        }
        NSString *subtitle = [multiEntries(person, ADEmailProperty) firstObject] ?: property(person, ADOrganizationProperty);
        NSRect subRect = LMLogicalRect(listBounds, NSMakeRect(58, y + 26, MAX(1, width - 70), 17), rtl);
        drawSemanticText(subtitle, subRect, 11.5, NO, subCol, rtl);
    }
}

- (void)chooseRow:(NSInteger)index {
    if (editing || merging) return;
    if ([self isOnlineMode]) {
        if (index < 0 || index >= (NSInteger)[onlineRows count]) return;
        NSDictionary *row = [onlineRows objectAtIndex:index];
        NSString *rid = jsonString(row, @"id");
        BOOL same = [rid length] && [rid isEqualToString:selectedOnlineId ?: @""];
        [selectedOnlineRow release]; selectedOnlineRow = [row retain];
        if (!same) {
            [selectedOnlineDetail release]; selectedOnlineDetail = nil;
            [selectedOnlineId release]; selectedOnlineId = [rid copy];
            [self fetchOnlineDetailForRow:row];
        }
        [self scheduleCardCheck];
        [notice release]; notice = nil;
        noticeIsError = NO; noticeIsPositive = NO;
        [list scrollRectToVisible:NSMakeRect(0, [[rowPositions objectAtIndex:index] doubleValue] - 20, 1, 70)];
        [self layoutControls];
        [card scrollPoint:NSZeroPoint];
        ContactLog(@"Online contact selected: %@", onlineRowTitle(row));
        if (onlineMore && !onlineLoadingMore && index >= (NSInteger)[onlineRows count] - 12) {
            [self loadMoreOnlineContacts];
        }
        return;
    }

    if (index < 0 || index >= (NSInteger)[visible count]) return;
    selection = [visible objectAtIndex:index];
    [notice release];
    notice = nil;
    noticeIsError = NO; noticeIsPositive = NO;
    [list scrollRectToVisible:NSMakeRect(0,[[rowPositions objectAtIndex:index] doubleValue]-20,1,70)];
    [self layoutControls];
    [card scrollPoint:NSZeroPoint];
    ContactLog(@"Contact selected: %@", personName(selection));
}

- (void)moveSelection:(NSInteger)delta {
    [self forgetPendingContact];
    if ([self isOnlineMode]) {
        if (![onlineRows count]) return;
        NSInteger cur = -1;
        for (NSUInteger i = 0; i < [onlineRows count]; i++) {
            if ([jsonString([onlineRows objectAtIndex:i], @"id") isEqualToString:selectedOnlineId ?: @""]) {
                cur = (NSInteger)i;
                break;
            }
        }
        if (cur >= 0) [self chooseRow:cur + delta];
        return;
    }
    NSUInteger index = [visible indexOfObjectIdenticalTo:selection];
    if (index != NSNotFound) [self chooseRow:(NSInteger)index+delta];
}

- (void)listClick:(NSPoint)point {
    [self forgetPendingContact];
    if ([self isOnlineMode] && hasLoadMoreRow && onlineMore && !onlineLoadingMore) {
        NSRect hit = NSMakeRect(8, loadMoreRowRect.origin.y - 2, NSWidth([list bounds]) - 16, 38);
        if (NSPointInRect(point, hit)) {
            [self loadMoreOnlineContacts];
            return;
        }
    }
    NSUInteger count = [rowPositions count];
    if (!count) return;
    NSUInteger start = [self firstVisibleRowForY:point.y - 4];
    for (NSUInteger i = start; i < count; i++) {
        CGFloat y = [[rowPositions objectAtIndex:i] doubleValue];
        if (y > point.y) break;
        if (point.y >= y && point.y < y + 47) {
            [self selectIndex:i books:NO enter:NSIsEmptyRect(panes.detail)];
            return;
        }
    }
}

// ---- Sidebar Rendering & Interaction ----

- (void)renderSidebar {
    NSRect sideBounds = [sidebarView bounds];
    LMPalette pal = LMPaletteCurrent();
    BOOL rtl = LMViewIsRTL(self);
    [LMRawColor(pal.sidebarBg) setFill];
    NSRectFill(sideBounds);

    NSRect localHdr = LMLogicalRect(sideBounds, NSMakeRect(19, 19, MAX(1, SidebarWidth - 38), 16), rtl);
    drawSemanticText(@"Local address book", localHdr, 11.5, YES, LMRawColor(pal.mutedStrong), rtl);

    NSUInteger rowIdx = 0;
    for (NSUInteger index = 0; index <= [groups count]; index++) {
        ADGroup *item = index ? [groups objectAtIndex:index - 1] : nil;
        CGFloat y = 44 + index * 43;
        NSString *name = item ? property(item, ADGroupNameProperty) : @"All Contacts";
        BOOL active = ![self isOnlineMode] && !favoritesOnly && (item == group);
        NSRect rowRect = NSMakeRect(10, y, MAX(0, SidebarWidth - 20), 37);
        [sidebarView drawRowChrome:rowIdx++ inRect:rowRect];

        ContactGlyph g = !item ? ContactGlyphBook :
            [name isEqual:@"Family"] ? ContactGlyphPerson :
            [name isEqual:@"Friends"] ? ContactGlyphHeart : ContactGlyphGroup;
        NSRect iconBox = LMLogicalRect(sideBounds, NSMakeRect(19, y + 9, 19, 19), rtl);
        drawContactGlyph(g, iconBox, LMRawColor(active ? pal.accentText : pal.mutedStrong),
                         NO, pal, active ? pal.accentSoft : pal.sidebarBg);

        NSRect lblBox = LMLogicalRect(sideBounds, NSMakeRect(47, y + 10, MAX(1, SidebarWidth - 92), 18), rtl);
        drawSemanticText(name, lblBox, 13, active, LMRawColor(active ? pal.accentText : pal.ink), rtl);

        NSUInteger count = item ? [[item members] count] : [[book people] count];
        NSString *number = [NSString stringWithFormat:@"%lu", (unsigned long)count];
        NSRect cntBox = LMLogicalRect(sideBounds, NSMakeRect(SidebarWidth - 41, y + 10, 24, 18), rtl);
        drawSemanticText(number, cntBox, 12, NO, LMRawColor(active ? pal.accentText : pal.mutedStrong), !rtl);
    }

    CGFloat favY = [self favoritesDocY];
    [LMRawColor(pal.border) setFill];
    NSRectFill(NSMakeRect(16, favY - 9, MAX(0, SidebarWidth - 32), 1));
    BOOL favActive = ![self isOnlineMode] && favoritesOnly;
    NSRect favRect = NSMakeRect(10, favY, MAX(0, SidebarWidth - 20), 37);
    [sidebarView drawRowChrome:rowIdx++ inRect:favRect];
    NSRect favIcon = LMLogicalRect(sideBounds, NSMakeRect(19, favY + 9, 19, 19), rtl);
    LMDrawStar(favIcon, favActive, pal, favActive ? pal.accentSoft : pal.sidebarBg);
    NSRect favLbl = LMLogicalRect(sideBounds, NSMakeRect(47, favY + 10, MAX(1, SidebarWidth - 92), 18), rtl);
    drawSemanticText(@"Favorites", favLbl, 13, favActive, LMRawColor(favActive ? pal.accentText : pal.ink), rtl);
    NSRect favCnt = LMLogicalRect(sideBounds, NSMakeRect(SidebarWidth - 41, favY + 10, 24, 18), rtl);
    drawSemanticText([NSString stringWithFormat:@"%lu", (unsigned long)[self favoriteCount]],
                     favCnt, 12, NO, LMRawColor(favActive ? pal.accentText : pal.mutedStrong), !rtl);

    if (!onlineAvailable) return;

    CGFloat headerY = favY + 58;
    [LMRawColor(pal.border) setFill];
    NSRectFill(NSMakeRect(16, favY + 47, MAX(0, SidebarWidth - 32), 1));
    NSRect onlineHdr = LMLogicalRect(sideBounds, NSMakeRect(19, headerY, MAX(1, SidebarWidth - 58), 16), rtl);
    drawSemanticText(@"Online accounts", onlineHdr, 11.5, YES, LMRawColor(pal.mutedStrong), rtl);
    NSRect gearIcon = LMLogicalRect(sideBounds, NSMakeRect(SidebarWidth - 32, headerY - 2, 18, 18), rtl);
    [sidebarView drawRowChrome:rowIdx++ inRect:NSInsetRect(gearIcon, -3, -3)];
    drawContactGlyph(ContactGlyphSettings, gearIcon, LMRawColor(pal.mutedStrong), NO, pal, pal.sidebarBg);

    CGFloat y = headerY + 26;
    if (!onlineSourcesLoaded) {
        drawSemanticText(@"Loading books…", LMLogicalRect(sideBounds, NSMakeRect(19, y + 4, MAX(1, SidebarWidth - 38), 18), rtl),
                         12, NO, LMRawColor(pal.mutedStrong), rtl);
        return;
    }

    if ([sourcesError length]) {
        NSRect box = NSMakeRect(12, y, MAX(1, SidebarWidth - 24), 92);
        NSBezierPath *cardPath = [NSBezierPath bezierPathWithRoundedRect:box xRadius:LMRadiusControl yRadius:LMRadiusControl];
        [LMRawColor(pal.controlBg) setFill]; [cardPath fill];
        [LMRawColor(pal.border) setStroke]; [cardPath setLineWidth:LMStrokeRule]; [cardPath stroke];
        drawSemanticText(@"Accounts unavailable", LMLogicalRect(sideBounds, NSMakeRect(20, y + 9, NSWidth(box) - 16, 17), rtl),
                         12, YES, LMRawColor(pal.ink), rtl);
        drawWrappedSemanticLabel(@"Check Online Accounts in Settings.",
                                 LMLogicalRect(sideBounds, NSMakeRect(20, y + 27, MAX(20, NSWidth(box) - 16), 30), rtl),
                                 10.5, NO, LMRawColor(pal.mutedStrong), 2, rtl);

        NSRect retryR = LMLogicalRect(sideBounds, NSMakeRect(20, y + 58, 72, 26), rtl);
        NSBezierPath *rp = [NSBezierPath bezierPathWithRoundedRect:retryR xRadius:6 yRadius:6];
        [LMRawColor(pal.controlBg) setFill]; [rp fill];
        [LMRawColor(pal.outline) setStroke]; [rp setLineWidth:LMStrokeRule]; [rp stroke];
        [sidebarView drawRowChrome:rowIdx++ inRect:retryR];
        drawSemanticText(@"Retry", NSMakeRect(NSMinX(retryR) + 18, y + 63, 44, 16), 11.5, YES, LMRawColor(pal.ink), NO);

        NSRect setR = LMLogicalRect(sideBounds, NSMakeRect(98, y + 58, 82, 26), rtl);
        NSBezierPath *sp = [NSBezierPath bezierPathWithRoundedRect:setR xRadius:6 yRadius:6];
        [LMRawColor(pal.accentFill) setFill]; [sp fill];
        rowIdx++;
        drawSemanticText(@"Settings", NSMakeRect(NSMinX(setR) + 16, y + 63, 56, 16), 11.5, YES, LMRawColor(pal.onAccent), NO);
        return;
    }

    if (![onlineSources count]) {
        NSRect box = NSMakeRect(12, y, MAX(1, SidebarWidth - 24), 96);
        NSBezierPath *cardPath = [NSBezierPath bezierPathWithRoundedRect:box xRadius:LMRadiusControl yRadius:LMRadiusControl];
        [LMRawColor(pal.controlBg) setFill]; [cardPath fill];
        [LMRawColor(pal.border) setStroke]; [cardPath setLineWidth:LMStrokeRule]; [cardPath stroke];
        drawSemanticText(@"No online books", LMLogicalRect(sideBounds, NSMakeRect(20, y + 10, NSWidth(box) - 16, 17), rtl),
                         12, YES, LMRawColor(pal.ink), rtl);
        drawWrappedSemanticLabel(@"Connect an account to browse synced contacts.",
                                 LMLogicalRect(sideBounds, NSMakeRect(20, y + 28, MAX(20, NSWidth(box) - 16), 30), rtl),
                                 10.5, NO, LMRawColor(pal.mutedStrong), 2, rtl);
        NSRect btnR = NSMakeRect(20, y + 60, MAX(1, SidebarWidth - 40), 27);
        NSBezierPath *bp = [NSBezierPath bezierPathWithRoundedRect:btnR xRadius:6 yRadius:6];
        [LMRawColor(pal.accentFill) setFill]; [bp fill];
        rowIdx++;
        NSString *btnTitle = @"Online Accounts…";
        NSDictionary *btnAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(11.5, YES), NSFontAttributeName, LMRawColor(pal.onAccent), NSForegroundColorAttributeName, nil];
        CGFloat tw = [btnTitle sizeWithAttributes:btnAttrs].width;
        CGFloat tx = btnR.origin.x + MAX(6, floor((NSWidth(btnR) - tw) / 2.0));
        [LMFit(btnTitle, NSWidth(btnR) - 12, btnAttrs)
            drawInRect:NSMakeRect(tx, btnR.origin.y + 5.5, NSWidth(btnR) - 12, 17) withAttributes:btnAttrs];
        return;
    }

    NSMutableArray *accountOrder = [NSMutableArray array];
    NSMutableDictionary *byAccount = [NSMutableDictionary dictionary];
    for (NSDictionary *src in onlineSources) {
        NSString *acct = jsonString(src, @"account");
        if (![acct length]) acct = @"Online";
        NSMutableArray *bucket = [byAccount objectForKey:acct];
        if (!bucket) {
            bucket = [NSMutableArray array];
            [byAccount setObject:bucket forKey:acct];
            [accountOrder addObject:acct];
        }
        [bucket addObject:src];
    }

    unsigned dotPalette[] = {pal.accentText, pal.success, 0x8b5cf6, pal.warning, 0xdb2777};
    NSString *activeId = activeOnlineSource ? jsonString(activeOnlineSource, @"source") : nil;

    for (NSUInteger a = 0; a < [accountOrder count]; a++) {
        NSString *acct = [accountOrder objectAtIndex:a];
        if (a > 0) y += 6;
        unsigned dotColor = dotPalette[[acct hash] % 5];
        NSRect dotR = LMLogicalRect(sideBounds, NSMakeRect(19, y + 6, 7, 7), rtl);
        [LMRawColor(dotColor) setFill];
        [[NSBezierPath bezierPathWithOvalInRect:dotR] fill];
        NSRect acctR = LMLogicalRect(sideBounds, NSMakeRect(31, y + 2, MAX(1, SidebarWidth - 44), 16), rtl);
        drawSemanticText(acct, acctR, 10.5, YES, LMRawColor(pal.mutedStrong), rtl);
        y += 22;

        for (NSDictionary *src in [byAccount objectForKey:acct]) {
            NSString *sid = jsonString(src, @"source");
            NSString *sname = jsonString(src, @"name");
            if (![sname length]) sname = @"Address Book";
            BOOL ro = jsonBool(src, @"readonly");
            BOOL warn = isWarningStatus(jsonString(src, @"status"));
            BOOL active = activeId && [sid isEqualToString:activeId];

            NSRect rowR = NSMakeRect(10, y, MAX(0, SidebarWidth - 20), 37);
            [sidebarView drawRowChrome:rowIdx++ inRect:rowR];
            NSRect cloudR = LMLogicalRect(sideBounds, NSMakeRect(19, y + 9, 19, 19), rtl);
            drawContactGlyph(ContactGlyphCloud, cloudR,
                             LMRawColor(active ? pal.accentText : pal.mutedStrong),
                             NO, pal, active ? pal.accentSoft : pal.sidebarBg);

            NSNumber *knownTotal = [sourceTotals objectForKey:sid];
            NSString *badge = knownTotal ? formatCompactNumber([knownTotal integerValue]) : @"";
            CGFloat rightReserve = 16;
            if ([badge length]) {
                NSDictionary *bAttrs = [NSDictionary dictionaryWithObject:LMFont(11.5, NO) forKey:NSFontAttributeName];
                CGFloat bw = ceil([badge sizeWithAttributes:bAttrs].width);
                CGFloat bx = SidebarWidth - 18 - bw;
                NSRect bRect = LMLogicalRect(sideBounds, NSMakeRect(bx, y + 10, bw + 4, 17), rtl);
                drawSemanticText(badge, bRect, 11.5, NO,
                                 LMRawColor(active ? pal.accentText : pal.mutedStrong), rtl);
                rightReserve = (SidebarWidth - bx) + 8;
            } else if (ro) {
                NSRect lockR = LMLogicalRect(sideBounds, NSMakeRect(SidebarWidth - 34, y + 10, 17, 17), rtl);
                drawContactGlyph(ContactGlyphLock, lockR,
                                 LMRawColor(active ? pal.accentText : pal.mutedStrong),
                                 NO, pal, active ? pal.accentSoft : pal.sidebarBg);
                rightReserve += 24;
            }
            if (warn) {
                NSRect warnR = LMLogicalRect(sideBounds, NSMakeRect(SidebarWidth - rightReserve - 8, y + 15, 6, 6), rtl);
                [LMRawColor(pal.warning) setFill];
                [[NSBezierPath bezierPathWithOvalInRect:warnR] fill];
                rightReserve += 12;
            }
            NSRect snameR = LMLogicalRect(sideBounds,
                NSMakeRect(47, y + 10, MAX(1, SidebarWidth - 47 - rightReserve), 18), rtl);
            drawSemanticText(sname, snameR, 13, active,
                             LMRawColor(active ? pal.accentText : pal.ink), rtl);
            y += 41;
        }
    }
}

- (void)switchToLocalGroup:(ADGroup *)targetGroup favorites:(BOOL)favs {
    if (editing || merging || onlineWriting) return;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(performOnlineSearch) object:nil];
    [activeOnlineSource release]; activeOnlineSource = nil;
    [onlineRows removeAllObjects];
    [onlineRowIds removeAllObjects];
    [selectedOnlineRow release]; selectedOnlineRow = nil;
    [selectedOnlineDetail release]; selectedOnlineDetail = nil;
    [selectedOnlineId release]; selectedOnlineId = nil;
    [onlineError release]; onlineError = nil;
    onlineLoading = NO; onlineLoadingMore = NO;
    [self syncProgressIndicator];
    [notice release]; notice = nil;
    noticeIsError = NO; noticeIsPositive = NO;

    searchActive = NO; restoreCount = 0;
    favoritesOnly = favs;
    group = targetGroup;
    [[search currentEditor] setString:@""];
    [search setStringValue:@""];
    [search setShowsClearButton:NO];
    [clearSearchButton setHidden:YES];
    selection = nil;
    [[listScroll contentView] scrollToPoint:NSZeroPoint];
    [self reloadContacts];
    if (favs) ContactLog(@"Contact filter: Favorites");
}

- (void)switchToOnlineSource:(NSDictionary *)source {
    if (editing || merging || onlineWriting || !source) return;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(performOnlineSearch) object:nil];
    if (creatingGroup) [self cancelNewGroup];

    NSString *newId = jsonString(source, @"source");
    BOOL same = activeOnlineSource && [jsonString(activeOnlineSource, @"source") isEqualToString:newId];
    [activeOnlineSource release];
    activeOnlineSource = [source retain];
    disconnected = NO;
    [self checkSelectedBook];
    favoritesOnly = NO;
    group = nil;
    [notice release]; notice = nil;
    noticeIsError = NO; noticeIsPositive = NO;
    if (!same) {
        searchActive = NO; restoreCount = 0;
        [[search currentEditor] setString:@""];
        [search setStringValue:@""];
        [search setShowsClearButton:NO];
        [clearSearchButton setHidden:YES];
        [selectedOnlineRow release]; selectedOnlineRow = nil;
        [selectedOnlineDetail release]; selectedOnlineDetail = nil;
        [selectedOnlineId release]; selectedOnlineId = nil;
        [[listScroll contentView] scrollToPoint:NSZeroPoint];
        [self fetchOnlineListReset:YES preserveScroll:NO];
        ContactLog(@"Online source selected: %@ (%@)", jsonString(source, @"name"), jsonString(source, @"account"));
    } else {
        [self layoutControls];
    }
}

- (void)sidebarClick:(NSPoint)point {
    if (editing || merging) return;
    [self forgetPendingContact];
    if (creatingGroup) [self cancelNewGroup];

    for (NSDictionary *target in sidebarTargets) {
        NSRect r = [[target objectForKey:@"rect"] rectValue];
        if (!NSPointInRect(point, r)) continue;
        NSString *kind = [target objectForKey:@"kind"];
        if ([kind isEqualToString:@"local"]) {
            [self switchToLocalGroup:[target objectForKey:@"group"] favorites:NO];
            return;
        } else if ([kind isEqualToString:@"favorites"]) {
            [self switchToLocalGroup:nil favorites:YES];
            return;
        } else if ([kind isEqualToString:@"online"]) {
            [self switchToOnlineSource:[target objectForKey:@"source"]];
            return;
        } else if ([kind isEqualToString:@"settings"]) {
            [self openOnlineSettings:nil];
            return;
        } else if ([kind isEqualToString:@"retry-sources"]) {
            [sourcesError release]; sourcesError = nil;
            onlineSourcesLoaded = NO;
            [self layoutControls];
            [self requestOnlineSources];
            return;
        }
    }
}

- (void)emptyPrimaryAction:(id)sender {
    if ([sender isKindOfClass:[LMBarButton class]]) [(LMBarButton *)sender acknowledgePress];
    if (![self isOnlineMode]) return;
    if ([onlineError length]) {
        [self fetchOnlineListReset:YES preserveScroll:NO];
        return;
    }
    NSString *q = [[search currentValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([q length]) {
        [self clearSearch:sender];
        return;
    }
    if (![self onlineSourceIsReadOnly]) {
        [self beginNew:nil];
    }
}

- (NSString *)onlineListCountText {
    if (editingOnline && ![onlineListSource length]) return @"Unsaved draft";
    if (onlineLoading && ![onlineRows count]) return @"Loading…";
    if ([onlineError length] && ![onlineRows count]) return @"Unavailable";
    NSUInteger loaded = [onlineRows count];
    BOOL searching = [onlineListQuery length] > 0;
    NSString *unit = searching ? (loaded == 1 && !onlineMore ? @"match" : @"matches")
                               : (loaded == 1 && !onlineMore ? @"contact" : @"contacts");
    if (onlineTotal >= 0) {
        if ((NSInteger)loaded < onlineTotal && onlineMore) {
            if ([self contactListWidth] < 220)
                return [NSString stringWithFormat:@"%@ of %@", formatNumber((NSInteger)loaded), formatNumber(onlineTotal)];
            return [NSString stringWithFormat:@"%@ of %@ %@", formatNumber((NSInteger)loaded), formatNumber(onlineTotal), unit];
        }
        return [NSString stringWithFormat:@"%@ %@", formatNumber(onlineTotal),
            onlineTotal == 1 ? (searching ? @"match" : @"contact") : unit];
    }
    if (onlineMore) return [NSString stringWithFormat:@"%@+ %@", formatNumber((NSInteger)loaded), unit];
    return [NSString stringWithFormat:@"%@ %@", formatNumber((NSInteger)loaded), unit];
}

- (void)drawRect:(NSRect)dirty {
    if (LMSpringAdvance(&warningNudge, LMMotionNow())) {
        [self updateStatus];
        LMRequestFrame(self, &nudgeRequested);
    }
    LMPalette pal = LMPaletteCurrent();
    BOOL rtl = LMViewIsRTL(self);
    NSRect bounds = [self bounds];
    CGFloat width = NSWidth(bounds), height = NSHeight(bounds);

    // Base continuous work surface
    [LMRawColor(pal.windowBg) setFill];
    NSRectFill(bounds);

    // Unified 48px header surface (when LumenHeader is absent, paint matching unified chrome)
    if (!LMHeaderClass()) {
        BOOL active = [[self window] isKeyWindow];
        unsigned hdrBg = active ? LMMixHex(pal.headerBg, pal.accent, LMOpacityHeaderTint) : pal.headerBg;
        unsigned hdrRule = active ? LMMixHex(pal.border, pal.accent, LMOpacityHeaderEdge) : pal.border;
        [LMRawColor(hdrBg) setFill];
        NSRectFill(NSMakeRect(0, 0, width, LMSizeHeader));
        [LMRawColor(hdrRule) setFill];
        NSRectFill(NSMakeRect(0, LMSizeHeader - LMStrokeRule, width, LMStrokeRule));

        NSRect chip = LMLogicalRect(bounds, NSMakeRect(11, 11, 26, 26), rtl);
        [[LMRawColor(active ? pal.accentText : pal.ink) colorWithAlphaComponent:pal.dark ? 0.14 : 0.11] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:chip xRadius:8 yRadius:8] fill];
        drawContactGlyph(ContactGlyphBook, NSInsetRect(chip, 4, 4),
                         LMRawColor(active ? pal.accentText : pal.mutedStrong), NO, pal, hdrBg);
        NSRect titleBox = LMLogicalRect(bounds, NSMakeRect(LMHeaderLeadingInset(), 14, 130, 22), rtl);
        drawSemanticText(@"Contacts", titleBox, LMTypeActionSize, YES,
                         LMRawColor(active ? pal.headerInk : pal.mutedStrong), rtl);
    }

    if (subBarHeight > 0) {
        [LMRawColor(pal.headerBg) setFill];
        NSRectFill(NSMakeRect(0, LMSizeHeader, width, subBarHeight));
        [LMRawColor(pal.border) setFill];
        NSRectFill(NSMakeRect(0, workTop - LMStrokeRule, width, LMStrokeRule));
    }

    // Sidebar region below 48px header
    if (SidebarWidth > 0) {
        NSRect sideRect = NSMakeRect(NSMinX(panes.navigation), workTop, SidebarWidth, MAX(0, height - workTop));
        [LMRawColor(pal.sidebarBg) setFill];
        NSRectFill(sideRect);
        CGFloat sideDividerX = rtl ? NSMinX(sideRect) : (NSMaxX(sideRect) - LMStrokeRule);
        [LMRawColor(pal.border) setFill];
        NSRectFill(NSMakeRect(sideDividerX, workTop, LMStrokeRule, NSHeight(sideRect)));
        NSRect footerRule = NSMakeRect(NSMinX(sideRect), height - SidebarFooterHeight, SidebarWidth, LMStrokeRule);
        NSRectFill(footerRule);
    }

    // Detail region background & divider
    if (!NSIsEmptyRect(panes.detail)) {
        NSRect detRect = NSMakeRect(NSMinX(panes.detail), workTop, NSWidth(panes.detail), MAX(0, height - workTop));
        [LMRawColor(pal.canvas) setFill];
        NSRectFill(detRect);
        if (!NSIsEmptyRect(panes.list) || SidebarWidth > 0) {
            CGFloat detDividerX = rtl ? (NSMaxX(detRect) - LMStrokeRule) : NSMinX(detRect);
            [LMRawColor(pal.border) setFill];
            NSRectFill(NSMakeRect(detDividerX, workTop, LMStrokeRule, NSHeight(detRect)));
        }
        if (editing || merging) {
            CGFloat footerTop = height - [self editFooterHeight];
            [LMRawColor(pal.border) setFill];
            NSRectFill(NSMakeRect(NSMinX(detRect), footerTop, NSWidth(detRect), LMStrokeRule));
        }
    }

    if (NSIsEmptyRect(panes.list)) return;
    CGFloat lx = NSMinX(panes.list), lw = [self contactListWidth];
    NSRect listBand = NSMakeRect(lx, 0, lw, height);

    BOOL searchBelowSubBar = (subBarHeight > 0 && NSMinY([search frame]) >= workTop);
    CGFloat hdrTop = searchBelowSubBar
        ? (workTop + LMSpace2 + MAX(LMSizeControl, ceil(LMTypeActionHeight * [self textScale]) + LMSpace3) + 8)
        : (workTop + 8);
    if ([self isOnlineMode]) {
        NSString *heading = jsonString(activeOnlineSource, @"name");
        if (![heading length]) heading = @"Online Contacts";
        BOOL ro = [self onlineSourceIsReadOnly];
        NSRect hBox = LMLogicalRect(listBand, NSMakeRect(lx + 18, hdrTop, MAX(1, lw - (ro ? 104 : 36)), 23), rtl);
        drawSemanticText(heading, hBox, 17, YES, LMRawColor(pal.ink), rtl);
        if (ro) {
            NSRect badgeR = LMLogicalRect(listBand, NSMakeRect(lx + lw - 82, hdrTop + 2, 68, 19), rtl);
            [LMRawColor(pal.surfaceAltBg) setFill];
            [[NSBezierPath bezierPathWithRoundedRect:badgeR xRadius:6 yRadius:6] fill];
            drawSemanticText(@"Read-only", NSMakeRect(NSMinX(badgeR) + 7, NSMinY(badgeR) + 2, 56, 15),
                             10.5, YES, LMRawColor(pal.mutedStrong), NO);
        }
        NSRect cBox = LMLogicalRect(listBand, NSMakeRect(lx + 19, hdrTop + 23, MAX(1, lw - 38), 16), rtl);
        drawSemanticText([self onlineListCountText], cBox, 11.5, NO, LMRawColor(pal.mutedStrong), rtl);
    } else {
        NSString *heading = favoritesOnly ? @"Favorites" : group ? property(group, ADGroupNameProperty) : @"All Contacts";
        NSRect hBox = LMLogicalRect(listBand, NSMakeRect(lx + 18, hdrTop, MAX(1, lw - 36), 23), rtl);
        drawSemanticText(heading, hBox, 17, YES, LMRawColor(pal.ink), rtl);
        NSString *count = [NSString stringWithFormat:@"%lu %@", (unsigned long)[visible count],
            [visible count] == 1 ? @"contact" : @"contacts"];
        NSRect cBox = LMLogicalRect(listBand, NSMakeRect(lx + 19, hdrTop + 23, MAX(1, lw - 38), 16), rtl);
        drawSemanticText(count, cBox, 11.5, NO, LMRawColor(pal.mutedStrong), rtl);
    }
}

- (void)renderCard {
    LMPalette pal = LMPaletteCurrent();
    [LMRawColor(pal.canvas) setFill];
    NSRectFill([card bounds]);
    if (!NSIsEmptyRect(avatarFrame)) {
        CGFloat press = MAX(0.0, MIN(1.0, card->avatarMotion.press.value));
        if ([self isOnlineMode]) {
            drawCompressedAvatar(onlineRowTitle([self currentOnlineContact]), nil, avatarFrame, press);
        } else {
            drawPersonCompressedAvatar(creating ? nil : selection,
                                       photoModified ? pendingPhotoImage : nil,
                                       photoModified && !pendingPhotoImage,
                                       avatarFrame, press);
        }
    }
}

- (void)showNotice:(NSString *)message isError:(BOOL)err isPositive:(BOOL)pos {
    if (![message isEqual:notice]) LMAnnounce(self, message);
    if (err && [message length]) {
        LMSpringImpulse(&warningNudge, 95.0, LMMotionNow(), LMReducedMotion());
        if (warningNudge.end) LMRequestFrame(self, &nudgeRequested);
    }
    [notice autorelease];
    notice = [message copy];
    noticeIsError = err;
    noticeIsPositive = pos;
    [self updateStatus];
    // Longer or shorter words can move the line to or from its own row.
    if (!restoring && (merging || [fields count]) && statusRows != [self editStatusRows]) [self layoutControls];
    [card setNeedsDisplay:YES];
    [self setNeedsDisplay:YES];
}

- (void)noteUnreadableBook {
    if (![book unreadable]) return;
    [self showNotice:@"Your contacts couldn’t be read, so the list is empty. The old file is kept when you add someone."
             isError:YES isPositive:NO];
    ContactLog(@"Contacts unreadable");
}

- (void)showNotice:(NSString *)message {
    [self showNotice:message isError:NO isPositive:NO];
}

// ---- Local actions, Merge flow & editing ----

- (void)toggleFavorite:(id)sender {
    [favoriteButton acknowledgePress];
    if (!store) return;
    if (editing || merging || [self isOnlineMode] || !selection || [selection readOnly]) return;
    NSDictionary *prior = [self localSnapshot:selection];
    BOOL next = !isFavorite(selection);
    saving = YES;
    if (next) [selection setValue:@"YES" forProperty:FavoriteProperty];
    else [selection removeValueForProperty:FavoriteProperty];
    BOOL saved = [book save];
    saving = NO;
    if (!saved) { [self restoreLocal:prior to:selection]; [self showNotice:@"Couldn’t save favorite. Try again." isError:YES isPositive:NO]; return; }
    [self remember:prior current:selection name:@"Favorite"];
    ContactLog(@"Contact favorite: %@ %@", personName(selection), next ? @"YES" : @"NO");
    if (favoritesOnly && !next) [self reloadContacts];
    else [self layoutControls];
    [self showNotice:next ? @"Added to Favorites" : @"Removed from Favorites"];
}

- (void)toggleEditFavorite:(id)sender {
    [editFavoriteButton acknowledgePress];
    editFavorite = !editFavorite;
    [self checkpoint:NO];
    [self layoutControls];
}

- (void)choosePhoto:(id)sender {
    [photoButton acknowledgePress];
    if (card) LMControlActivate(&card->avatarMotion, card);
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setCanChooseDirectories:NO];
    [panel setAllowsMultipleSelection:NO];
    [panel setTitle:@"Choose Contact Photo"];
    NSArray *types = [NSArray arrayWithObjects:@"png", @"jpg", @"jpeg", @"tiff", @"tif", @"gif", nil];
    if ([panel runModalForTypes:types] != NSOKButton) return;
    // The picture may be on a drive that answers late: a reader thread fetches it.
    [LMLoad open:[panel filename] work:LMLoadBytes context:[NSNumber numberWithUnsignedLongLong:64ULL << 20]
              in:[self window] target:self action:@selector(photoRead:)];
}

- (void)photoRead:(LMLoad *)load {
    if ([load isStopped] || !editing) return;
    NSString *path = [load path];
    NSData *data = [load result];
    if (!data && [load failureCode] != EFBIG) {
        [self showNotice:[load failureMessage] isError:YES isPositive:NO];
        return;
    }
    NSImage *img = data ? avatarPhoto(data) : nil;
    if (!img) {
        [self showNotice:@"Selected file is not a supported image." isError:YES isPositive:NO];
        return;
    }
    [pendingPhotoData release]; pendingPhotoData = [data retain];
    [pendingPhotoImage release]; pendingPhotoImage = [img retain];
    [pendingPhotoType release]; pendingPhotoType = [[[path pathExtension] lowercaseString] copy];
    photoModified = YES;
    [self checkpoint:NO];
    [self layoutControls];
    ContactLog(@"Contact photo staged: %@", path);
}

- (void)clearPhoto:(id)sender {
    [clearPhotoButton acknowledgePress];
    if (card) LMControlActivate(&card->avatarMotion, card);
    [pendingPhotoData release]; pendingPhotoData = nil;
    [pendingPhotoImage release]; pendingPhotoImage = nil;
    [pendingPhotoType release]; pendingPhotoType = nil;
    photoModified = YES;
    [self checkpoint:NO];
    [self layoutControls];
}

- (void)beginNewGroup:(id)sender {
    [newGroupButton acknowledgePress];
    if (!store) return;
    if (editing || merging || onlineWriting || LMWindowHasActiveSheet([self window])) return;
    creatingGroup = YES;
    page = LMNavigation;
    [groupField setStringValue:@""];
    [self layoutControls];
    [[self window] makeFirstResponder:groupField];
    LMSyncTextFieldEditor(groupField);
}

- (void)cancelNewGroup {
    creatingGroup = NO;
    [[groupField currentEditor] setString:@""];
    [groupField setStringValue:@""];
    [self clearGroupDraft];
    [self layoutControls];
    [[self window] makeFirstResponder:list];
}

- (void)commitNewGroup:(id)sender {
    NSString *name = [[groupField currentValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    creatingGroup = NO;
    [[groupField currentEditor] setString:@""];
    [groupField setStringValue:@""];
    if (![name length]) {
        [self clearGroupDraft];
        [self layoutControls];
        return;
    }
    saving = YES;
    ADGroup *created = [[[ADGroup alloc] init] autorelease];
    [created setValue:name forProperty:ADGroupNameProperty];
    BOOL added = [book addRecord:created];
    BOOL ok = added && [book save];
    if (added && !ok) [book removeRecord:[book recordForUniqueId:[created uniqueId]]];
    saving = NO;
    if (ok) {
        [self clearGroupDraft];
        [activeOnlineSource release]; activeOnlineSource = nil;
        favoritesOnly = NO;
        group = (ADGroup *)[book recordForUniqueId:[created uniqueId]];
        [self reloadContacts];
        [self showNotice:[NSString stringWithFormat:@"Created list %@", name]];
        ContactLog(@"Group created: %@", name);
    } else {
        creatingGroup = YES;
        [groupField setStringValue:name];
        [self checkpoint:NO];
        [self layoutControls];
        [self focusControl:groupField];
        [self showNotice:@"Could not create list. Try again." isError:YES isPositive:NO];
    }
}

- (NSArray *)buildMergeCandidatesFor:(ADPerson *)primary {
    if (!primary) return [NSArray array];
    NSString *pName = [personName(primary) lowercaseString];
    NSString *pLast = [property(primary, ADLastNameProperty) lowercaseString];
    NSString *pEmail = [[multiEntries(primary, ADEmailProperty) firstObject] lowercaseString] ?: @"";
    NSMutableArray *exact = [NSMutableArray array];
    NSMutableArray *related = [NSMutableArray array];
    NSMutableArray *others = [NSMutableArray array];
    NSArray *sorted = [[book people] sortedArrayUsingFunction:compareContacts context:NULL];
    for (ADPerson *p in sorted) {
        if (p == primary || [p readOnly]) continue;
        NSString *cName = [personName(p) lowercaseString];
        NSString *cEmail = [[multiEntries(p, ADEmailProperty) firstObject] lowercaseString] ?: @"";
        if ([cName isEqual:pName] || ([pEmail length] && [cEmail isEqual:pEmail])) [exact addObject:p];
        else if ([pLast length] && [[property(p, ADLastNameProperty) lowercaseString] isEqual:pLast]) [related addObject:p];
        else [others addObject:p];
    }
    return [[exact arrayByAddingObjectsFromArray:related] arrayByAddingObjectsFromArray:others];
}

- (void)beginMerge:(id)sender {
    [mergeButton acknowledgePress];
    if (editing || merging || onlineWriting || creatingGroup || [self isOnlineMode] || LMWindowHasActiveSheet([self window])) return;
    if (!store) { ContactLog(@"Edit blocked by protected recovery"); [self explainRecovery]; return; }
    if (!selection || [selection readOnly]) return;
    NSArray *cands = [self buildMergeCandidatesFor:selection];
    if (![cands count]) {
        [self showNotice:@"Need at least two writable local contacts to merge." isError:YES isPositive:NO];
        return;
    }
    [mergeCandidates release];
    mergeCandidates = [cands retain];
    mergeDonor = [mergeCandidates firstObject];
    [mergeSegments setSelectedIndex:0];
    merging = YES;
    page = LMDetail;
    [self showNotice:nil];
    [search setEnabled:NO];
    [add setEnabled:NO];
    [self layoutControls];
    [card scrollPoint:NSZeroPoint];
    [self triggerDetailTransition];
    [[self window] makeFirstResponder:[mergeCandidates count] > 1 ? (NSView *)mergeTargetButton : (NSView *)done];
}

- (void)chooseMergeCandidate:(id)sender {
    if (!merging || [mergeCandidates count] <= 1) return;
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Merge Contact"] autorelease];
    for (NSUInteger i = 0; i < [mergeCandidates count]; i++) {
        ADPerson *cand = [mergeCandidates objectAtIndex:i];
        NSString *email = [multiEntries(cand, ADEmailProperty) firstObject];
        NSString *label = [email length] ? [NSString stringWithFormat:@"%@ · %@", personName(cand), email] : personName(cand);
        NSMenuItem *item = [menu addItemWithTitle:label action:@selector(pickMergeCandidate:) keyEquivalent:@""];
        [item setTarget:self];
        [item setTag:(NSInteger)i];
        [item setState:(cand == mergeDonor) ? NSOnState : NSOffState];
    }
    [mergeTargetButton showMenu:menu];
}

- (void)pickMergeCandidate:(NSMenuItem *)item {
    NSUInteger idx = (NSUInteger)[item tag];
    if (!merging || idx >= [mergeCandidates count]) return;
    mergeDonor = [mergeCandidates objectAtIndex:idx];
    [self layoutControls];
}

- (void)mergeModeChanged:(id)sender {
    if (!merging) return;
    [self layoutControls];
}

- (void)closeMergeForm {
    merging = NO;
    mergeDonor = nil;
    [mergeCandidates release];
    mergeCandidates = nil;
    [search setEnabled:YES];
    [add setEnabled:YES];
    [card scrollPoint:NSZeroPoint];
    [self reloadContacts];
    [self triggerDetailTransition];
    [self showPage:NSIsEmptyRect(panes.list) ? LMDetail : LMList];
}

- (void)addWorkDetails:(id)sender {
    [addWork acknowledgePress];
    if (!editingOnline || onlineWriting || [fields count] != 4 + extraEmailCount || (!restoring && !jsonBool(activeOnlineSource, @"workFields"))) return;
    for (NSUInteger i = 0; i < 2; i++) {
        LMLabeledField *field = [[[LMLabeledField alloc] initWithFrame:NSZeroRect] autorelease];
        [field setDelegate:(id)self];
        [field setFont:LMFont(14, NO)];
        [[fields lastObject] setNextKeyView:field];
        [card addSubview:field];
        [fields addObject:field];
    }
    [[fields lastObject] setNextKeyView:[fields firstObject]];
    if (restoring) return;
    [self layoutControls];
    [[self window] makeFirstResponder:[fields objectAtIndex:4 + extraEmailCount]];
    [card scrollRectToVisible:NSUnionRect([[fields objectAtIndex:4 + extraEmailCount] frame], [[fields lastObject] frame])];
}

- (NSArray *)editValues {
    NSMutableArray *values = [NSMutableArray array];
    for (LMLabeledField *field in fields)
        [values addObject:[NSString stringWithString:[field currentValue]]];
    if (editingOnline) {
        while ([values count] < 6 + extraEmailCount) [values addObject:@""];
    } else {
        [values addObject:[NSNumber numberWithBool:editFavorite]];
        [values addObject:[NSSet setWithSet:editGroupIDs]];
    }
    return values;
}

- (void)discardFailedCheckpoint:(LMReview *)sheet {
    if (![sheet confirmed]) return;
    discardRecovery = YES;
    [NSApp terminate:self];
}

- (BOOL)lumenPrepareSessionExit {
    return !saving && !onlineWriting && ![LMReview activeIn:[self window]] && ![LMPrintSheet activeIn:[self window]]
        && ([self checkpoint:YES] || ![self hasDirtyDraft]);
}
- (BOOL)canCloseNow:(BOOL)showFailureSheet {
    if (discardRecovery) return YES;
    if ([LMReview activeIn:[self window]] || [LMPrintSheet activeIn:[self window]]) return NO;
    if (saving || onlineWriting) return NO;
    if (![self checkpoint:YES] && [self hasDirtyDraft]) {
        if (showFailureSheet) {
            LMReview *sheet = [LMReview presentCheckpointFailureIn:[self window] header:LMSizeHeader
                explanation:@"Contacts couldn’t save your latest draft edits. Cancel to keep working, or close without saving."
                target:self action:@selector(discardFailedCheckpoint:)];
            [self styleReview:sheet];
        }
        return NO;
    }
    return YES;
}
- (BOOL)windowShouldClose:(id)sender {
    if (discardRecovery) return YES;
    if ([LMPrintSheet cancelActiveIn:[self window]]) return NO;
    if ([LMReview cancelActiveIn:[self window]]) return NO;
    return [self canCloseNow:YES];
}

- (void)showEditForm {
    page = LMDetail;
    focusField = 0; focusRange = NSMakeRange(0,0);
    editing = YES;
    merging = NO;
    editingOnline = [self isOnlineMode];
    creatingGroup = NO;
    [self showNotice:nil];
    [search setEnabled:NO];
    [add setEnabled:NO];

    if (editingOnline) {
        editingRow = creating ? nil : [[self currentOnlineContact] copy];
        BOOL work = !restoring && jsonBool(activeOnlineSource, @"workFields") &&
            ([jsonString(editingRow, @"company") length] || [jsonString(editingRow, @"job") length]);
        NSMutableArray *vals = [NSMutableArray arrayWithArray:onlineEditorValues(editingRow, work)];
        NSArray *emails = jsonStringList(editingRow, @"emails");
        extraEmailCount = [emails count] > 1 ? MIN(3, [emails count] - 1) : 0;
        for (NSUInteger i = 0; i < extraEmailCount; i++)
            [vals insertObject:[emails objectAtIndex:i + 1] atIndex:i + 3];
        for (NSUInteger i = 0; i < [vals count]; i++) {
            LMLabeledField *field = [[[LMLabeledField alloc] initWithFrame:NSZeroRect] autorelease];
            [field setDelegate:(id)self];
            [field setFont:LMFont(14, NO)];
            [field setStringValue:[vals objectAtIndex:i]];
            [card addSubview:field];
            [fields addObject:field];
        }
        for (NSUInteger i = 1; i < [fields count]; i++)
            [[fields objectAtIndex:i - 1] setNextKeyView:[fields objectAtIndex:i]];
        [[fields lastObject] setNextKeyView:[fields firstObject]];
        originalEdits = [[self editValues] copy];
        [self layoutControls];
        [card scrollPoint:NSZeroPoint];
        if (!restoring) [self triggerDetailTransition];
        [[self window] makeFirstResponder:[fields firstObject]];
        LMSyncTextFieldEditor([fields firstObject]);
        return;
    }

    ADPerson *person = creating ? nil : selection;
    [localBase release]; localBase = [[self localSnapshot:person] retain];
    photoModified = NO;
    [pendingPhotoData release]; pendingPhotoData = nil;
    [pendingPhotoImage release]; pendingPhotoImage = nil;
    [pendingPhotoType release]; pendingPhotoType = nil;
    editFavorite = creating ? favoritesOnly : isFavorite(person);
    [editGroupIDs removeAllObjects];
    if (creating) {
        if (group && [group uniqueId]) [editGroupIDs addObject:[group uniqueId]];
    } else if (person) {
        for (ADGroup *item in groups) {
            if ([[[item members] valueForKey:@"uniqueId"] containsObject:[person uniqueId]])
                [editGroupIDs addObject:[item uniqueId]];
        }
    }
    NSString *values[] = {
        property(person,ADFirstNameProperty), property(person,ADLastNameProperty),
        property(person,ADJobTitleProperty), property(person,ADOrganizationProperty),
        primaryText(person,ADEmailProperty), primaryText(person,ADPhoneProperty),
        property(person,ADNoteProperty)
    };
    for (NSUInteger i = 0; i < sizeof(values)/sizeof(*values); i++) {
        LMLabeledField *field = [[[LMLabeledField alloc] initWithFrame:NSZeroRect] autorelease];
        [field setDelegate:(id)self];
        [field setFont:LMFont(14,NO)];
        [field setStringValue:values[i]];
        [card addSubview:field];
        [fields addObject:field];
    }
    for (NSUInteger i = 1; i < [fields count]; i++)
        [[fields objectAtIndex:i-1] setNextKeyView:[fields objectAtIndex:i]];
    [[fields lastObject] setNextKeyView:[fields firstObject]];
    originalEdits = [[self editValues] copy];
    [self layoutControls];
    [card scrollPoint:NSZeroPoint];
    if (!restoring) [self triggerDetailTransition];
    [[self window] makeFirstResponder:[fields firstObject]];
    LMSyncTextFieldEditor([fields firstObject]);
}

- (void)beginNew:(id)sender {
    [add acknowledgePress];
    if (editing || merging || onlineWriting || creatingGroup || LMWindowHasActiveSheet([self window])) return;
    if (!store) { ContactLog(@"Edit blocked by protected recovery"); [self explainRecovery]; return; }
    if ([recovery objectForKey:activeOnlineSource ? @"online" : @"local"]) { [self restoreDraft]; return; }
    if ([self isOnlineMode] && [self onlineSourceIsReadOnly]) return;
    creating = YES;
    [self showEditForm];
}

- (void)beginEdit:(id)sender {
    [edit acknowledgePress];
    if (editing || merging || onlineWriting || creatingGroup || LMWindowHasActiveSheet([self window])) return;
    if (!store) { ContactLog(@"Edit blocked by protected recovery"); [self explainRecovery]; return; }
    if ([recovery objectForKey:activeOnlineSource ? @"online" : @"local"]) { [self restoreDraft]; return; }
    if ([self isOnlineMode]) {
        if (![self onlineContactCanEdit:[self currentOnlineContact]]) return;
        creating = NO;
        [self showEditForm];
        return;
    }
    if (!selection || [selection readOnly]) return;
    creating = NO;
    [self showEditForm];
}

- (void)closeEditForm {
    [recovery removeObjectForKey:editingOnline ? @"online" : @"local"];
    BOOL cleared = [store flush:recovery];
    uncertain = NO;
    [localBase release]; localBase = nil;
    [originalEdits release]; originalEdits = nil;
    [[self window] makeFirstResponder:nil];
    for (LMLabeledField *field in fields) {
        [field->fieldLabel removeFromSuperview];
        [field removeFromSuperview];
    }
    for (NSButton *member in members) [member removeFromSuperview];
    [members removeAllObjects];
    [card scrollPoint:NSZeroPoint];
    [fields removeAllObjects];
    [editGroupIDs removeAllObjects];
    photoModified = NO;
    [pendingPhotoData release]; pendingPhotoData = nil;
    [pendingPhotoImage release]; pendingPhotoImage = nil;
    [pendingPhotoType release]; pendingPhotoType = nil;
    [editingRow release]; editingRow = nil;
    extraEmailCount = 0;
    BOOL wasOnline = editingOnline;
    editing = NO;
    editingOnline = NO;
    creating = NO;
    [search setEnabled:YES];
    [add setEnabled:YES];
    if (wasOnline) {
        [self layoutControls];
        if (deferredContactRefresh) {
            deferredContactRefresh = NO;
            [self performSelector:@selector(accountsChanged) withObject:nil afterDelay:0];
        }
    } else [self reloadContacts];
    [self triggerDetailTransition];
    [self showPage:NSIsEmptyRect(panes.list) ? LMDetail : LMList];
    if (!cleared) [self showNotice:@"Couldn’t clear the recovery copy." isError:YES isPositive:NO];
}

- (void)cancelEdit:(id)sender {
    [cancel acknowledgePress];
    if (merging) {
        [self showNotice:nil];
        [self closeMergeForm];
        return;
    }
    if (editingOnline && onlineWriting) return;
    if (uncertain) { [self reviewStatus:nil]; return; }
    if (!editing) return;
    [self showNotice:nil];
    [self closeEditForm];
}

- (void)confirmOnlineDelete:(LMReview *)review {
    NSDictionary *row = [[pendingDeleteRow retain] autorelease];
    NSDictionary *src = [[pendingDeleteSource retain] autorelease];
    [pendingDeleteRow release]; pendingDeleteRow = nil;
    [pendingDeleteSource release]; pendingDeleteSource = nil;
    if (![review confirmed] || !row || !src) return;

    NSString *srcId = jsonString(src, @"source");
    NSString *rid = jsonString(row, @"id");
    NSString *ver = jsonString(row, @"version");
    NSDictionary *live = [self currentOnlineContact];
    if (![self isOnlineMode] || ![srcId isEqual:jsonString(activeOnlineSource, @"source")] ||
        ![self onlineContactCanEdit:live] || ![rid isEqual:jsonString(live, @"id")] ||
        ![ver isEqual:jsonString(live, @"version")]) {
        [self showNotice:@"The contact changed before deletion. Review it again." isError:YES isPositive:NO];
        return;
    }
    [recovery setObject:[NSDictionary dictionaryWithObjectsAndKeys:srcId,@"source",rid,@"id",ver,@"version",
        jsonString(activeOnlineSource,@"account"),@"account",onlineRowTitle(row),@"name",nil] forKey:@"deletion"];
    if (![store flush:recovery]) {
        [recovery removeObjectForKey:@"deletion"];
        [self showNotice:@"Couldn’t record the deletion. Free space and try again." isError:YES isPositive:NO];
        return;
    }
    onlineWriting = YES;
    [self syncProgressIndicator];
    [pendingWriteAction release]; pendingWriteAction = [@"delete" copy];
    deletingSource = [srcId copy]; deletingId = [rid copy];
    [self showNotice:@"Waiting for confirmation…" isError:NO isPositive:NO];
    [self layoutControls];
    NSDictionary *req = [NSDictionary dictionaryWithObjectsAndKeys:
        @"write", @"op",
        srcId, @"source",
        @"delete", @"action",
        rid, @"id",
        ver, @"version",
        nil];
    [accountClient request:req tag:@"write"];
    ContactLog(@"Online contact delete queued: %@", onlineRowTitle(row));
}

- (void)deleteSelectedContact:(id)sender {
    [deleteButton acknowledgePress];
    if (!store) return;
    if (editing || merging || onlineWriting || LMWindowHasActiveSheet([self window])) return;
    if ([self isOnlineMode]) {
        if (![onlineRows containsObject:selectedOnlineRow] ||
            ![onlineListQuery isEqual:[[search currentValue] stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceAndNewlineCharacterSet]]]) return;
        if (creating || [recovery objectForKey:@"deletion"]) return;
        NSDictionary *row = editingRow ?: [self currentOnlineContact];
        if (![self onlineContactCanEdit:row]) return;
        [pendingDeleteRow release]; pendingDeleteRow = [row copy];
        [pendingDeleteSource release]; pendingDeleteSource = [activeOnlineSource copy];
        NSString *msg = [NSString stringWithFormat:@"%@ · %@\n\nThis removes the contact from the online address book. "
            @"The account provider controls retention.",
            jsonString(activeOnlineSource, @"name"), jsonString(activeOnlineSource, @"account")];
        LMReview *sheet = [LMReview presentIn:[self window] header:LMSizeHeader
            title:[NSString stringWithFormat:@"Delete %@?", onlineRowTitle(row)]
            explanation:msg confirm:@"Delete" target:self action:@selector(confirmOnlineDelete:)];
        [self styleReview:sheet];
        return;
    }

    if (!selection || [selection readOnly]) return;
    NSString *name = [[personName(selection) copy] autorelease];
    NSDictionary *prior = [self localSnapshot:selection];
    if (![self preserveInTrash:prior name:name retry:[self retry:_cmd]]) return;
    NSUInteger index = [visible indexOfObjectIdenticalTo:selection];
    saving = YES;
    [self removeLocal:selection];
    if (![book save]) {
        selection = [self restoreLocal:prior to:nil];
        BOOL rolledBack = selection && [book save];
        saving = NO;
        if (rolledBack) rolledBack = [self clearTrashSnapshot:prior];
        [self reloadContacts];
        [self showNotice:rolledBack ? @"Couldn’t delete. Try again." :
            @"Couldn’t confirm recovery. Check the contact and Trash." isError:YES isPositive:NO];
        return;
    }
    saving = NO;
    [self remember:prior current:nil name:@"Move to Trash"];
    selection = nil;
    [self reloadContacts];
    if ([visible count]) [self chooseRow:MIN(index,[visible count]-1)];
    [self showNotice:@"Contact moved to Trash"];
    ContactLog(@"Contact deleted: %@", name);
}

- (void)commitEdits:(id)sender {
    [done acknowledgePress];
    if (merging) {
        if (!store || !selection || !mergeDonor || saving || LMWindowHasActiveSheet([self window])) return;
        NSString *donorName = [[personName(mergeDonor) copy] autorelease];
        BOOL combine = [mergeSegments selectedIndex] == 0;
        if ([self mergeDonor:mergeDonor intoPrimary:selection combineMultiValues:combine]) {
            [self closeMergeForm];
            NSUInteger idx = [visible indexOfObjectIdenticalTo:selection];
            if (idx != NSNotFound) [self chooseRow:(NSInteger)idx];
            [self showNotice:[NSString stringWithFormat:@"Merged %@", donorName] isError:NO isPositive:YES];
        }
        return;
    }

    if (!editing || onlineWriting || saving || uncertain || [LMReview activeIn:[self window]]) return;
    if (!verified && ![self checkpoint:YES]) return;
    [[self window] makeFirstResponder:nil];

    if (editingOnline) {
        if ([self workFieldsBlocked]) {
            [self showNotice:@"Work fields unavailable. Copy your draft or check account access." isError:YES isPositive:NO];
            ContactLog(@"Save blocked for unavailable work fields");
            return;
        }
        if (onlineWriting || !activeOnlineSource || [self onlineSourceIsReadOnly]) {
            [self showNotice:@"Check access to this address book. Draft kept locally." isError:YES isPositive:NO];
            return;
        }
        NSMutableArray *vals = [NSMutableArray arrayWithCapacity:[fields count]];
        BOOL anyNonEmpty = NO;
        for (NSUInteger i = 0; i < [fields count]; i++) {
            NSString *v = [[(LMLabeledField *)[fields objectAtIndex:i] currentValue]
                stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if ([v length] > 512) {
                [self showNotice:@"Fields must be 512 characters or fewer." isError:YES isPositive:NO];
                [self focusControl:[fields objectAtIndex:i]];
                return;
            }
            if (hasControlChars(v)) {
                [self showNotice:@"Remove control characters before saving." isError:YES isPositive:NO];
                [self focusControl:[fields objectAtIndex:i]];
                return;
            }
            if (i != 5 + extraEmailCount && [v length]) anyNonEmpty = YES;
            [vals addObject:v];
        }
        if (!anyNonEmpty) {
            [self showNotice:jsonBool(activeOnlineSource, @"workFields")
                ? @"Enter a name, company, email, or mobile number."
                : @"Enter a name, email, or mobile number." isError:YES isPositive:NO];
            [self focusControl:[fields firstObject]];
            return;
        }
        NSString *srcId = jsonString(activeOnlineSource, @"source");
        NSMutableDictionary *req = [NSMutableDictionary dictionaryWithObjectsAndKeys:
            @"write", @"op",
            srcId, @"source",
            creating ? @"create" : @"edit", @"action",
            [NSNumber numberWithBool:YES], @"contactSave",
            vals, @"values",
            nil];
        if (!creating) {
            NSDictionary *cur = editingRow;
            if (![self onlineContactCanEdit:cur]) {
                [self showNotice:@"This contact can no longer be edited." isError:YES isPositive:NO];
                return;
            }
            if (extraEmailCount) {
                NSRange range = NSMakeRange(3, extraEmailCount);
                NSArray *extra = [vals subarrayWithRange:range];
                NSArray *before = [jsonStringList(cur, @"emails") subarrayWithRange:NSMakeRange(1, extraEmailCount)];
                if (![extra isEqualToArray:before]) [req setObject:extra forKey:@"extraEmails"];
                [vals removeObjectsInRange:range];
            }
            if (![req objectForKey:@"extraEmails"] && [vals isEqualToArray:onlineEditorValues(cur, [vals count] == 6)]) {
                [self showNotice:@"No changes to save." isError:YES isPositive:NO];
                return;
            }
            [req setObject:jsonString(cur, @"id") forKey:@"id"];
            [req setObject:jsonString(cur, @"version") forKey:@"version"];
        }
        if (!verified) { [self beginCheck]; return; }
        uncertain = YES;
        if (![self checkpoint:YES]) { uncertain = NO; return; }
        onlineWriting = YES;
        [self syncProgressIndicator];
        [pendingWriteAction release]; pendingWriteAction = [(creating ? @"create" : @"edit") copy];
        [self showNotice:nil];
        [self layoutControls];
        [accountClient request:req tag:@"write"];
        ContactLog(@"Online contact write submitted: %@", creating ? @"create" : @"edit");
        return;
    }

    NSString *values[7];
    for (NSUInteger i = 0; i < [fields count]; i++)
        values[i] = [[(LMLabeledField *)[fields objectAtIndex:i] currentValue] stringByTrimmingCharactersInSet:
                    [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!values[0].length && !values[1].length && !values[3].length && !values[4].length && !values[5].length) {
        [self showNotice:@"Enter a name, company, email, or mobile number." isError:YES isPositive:NO];
        [[self window] makeFirstResponder:[fields firstObject]];
        return;
    }
    if (!creating && ([selection readOnly] || ![localBase isEqual:[self localSnapshot:selection]])) {
        [self showNotice:@"Local contact changed. Copy your draft before reopening." isError:YES isPositive:NO];
        return;
    }
    ADPerson *previous = selection;
    ADPerson *person = creating ? [[[ADPerson alloc] init] autorelease] : selection;
    saving = YES;
    NSString *keys[] = {ADFirstNameProperty, ADLastNameProperty, ADJobTitleProperty, ADOrganizationProperty};
    for (NSUInteger i = 0; i < sizeof(keys)/sizeof(*keys); i++)
        if (values[i].length) [person setValue:values[i] forProperty:keys[i]];
        else [person removeValueForProperty:keys[i]];
    setPrimaryText(person, ADEmailProperty, ADEmailWorkLabel, values[4]);
    setPrimaryText(person, ADPhoneProperty, ADPhoneMobileLabel, values[5]);
    if (values[6].length) [person setValue:values[6] forProperty:ADNoteProperty];
    else [person removeValueForProperty:ADNoteProperty];
    if (editFavorite) [person setValue:@"YES" forProperty:FavoriteProperty];
    else [person removeValueForProperty:FavoriteProperty];
    if (photoModified) {
        if (pendingPhotoData) {
            [person setImageData:pendingPhotoData];
            if ([pendingPhotoType length]) [person setValue:pendingPhotoType forProperty:ADImageTypeProperty];
        } else {
            [person removeValueForProperty:ADImageProperty];
            [person removeValueForProperty:ADImageTypeProperty];
        }
    }
    if (creating) {
        if (![book addRecord:person]) {
            saving = NO;
            [self showNotice:@"The address book could not add this contact." isError:YES isPositive:NO];
            return;
        }
        selection = (ADPerson *)[book recordForUniqueId:[person uniqueId]];
    }
    ADPerson *stored = selection;
    for (ADGroup *item in groups) {
        BOOL want = [editGroupIDs containsObject:[item uniqueId]];
        BOOL has = [[[item members] valueForKey:@"uniqueId"] containsObject:[stored uniqueId]];
        if (want && !has) [item addMember:stored];
        else if (!want && has) [item removeMember:stored];
    }
    BOOL saved = [book save];
    if (!saved) {
        [self restoreLocal:localBase to:stored];
        selection = previous;
        saving = NO;
        [self showNotice:@"Couldn’t save. Your draft is here. Try Save again." isError:YES isPositive:NO];
        [self layoutControls];
        return;
    }
    saving = NO;
    [self remember:localBase current:stored name:creating ? @"Create Contact" : @"Edit Contact"];
    [[search currentEditor] setString:@""];
    [search setStringValue:@""];
    [search setShowsClearButton:NO];
    [clearSearchButton setHidden:YES];
    searchActive = NO;
    [self closeEditForm];
    NSUInteger index = [visible indexOfObjectIdenticalTo:selection];
    if (index != NSNotFound) [self chooseRow:index];
    [self showNotice:@"Changes saved" isError:NO isPositive:YES];
    ContactLog(@"Contact saved: %@", personName(person));
}

- (void)exportContact:(id)sender {
    [exportButton acknowledgePress];
    if (editing || merging) return;
    NSString *exportName = nil;
    NSString *vcf = nil;
    if ([self isOnlineMode]) {
        NSDictionary *cur = [self currentOnlineContact];
        if (!cur) return;
        exportName = onlineRowTitle(cur);
        vcf = onlineRowVCard(cur);
    } else {
        if (!selection) return;
        exportName = personName(selection);
        ADVCFConverter *conv = [[[ADVCFConverter alloc] initForOutput] autorelease];
        [conv storeRecord:selection];
        vcf = [conv string];
    }
    NSSavePanel *panel = [NSSavePanel savePanel];
    [panel setRequiredFileType:@"vcf"];
    [panel setTitle:[NSString stringWithFormat:@"Export %@", exportName]];
    NSString *dir = [[NSUserDefaults standardUserDefaults] objectForKey:@"ExportDirectory"] ?: NSHomeDirectory();
    NSString *defaultFile = [[exportName stringByReplacingOccurrencesOfString:@"/" withString:@"-"]
        stringByAppendingPathExtension:@"vcf"];
    if ([panel runModalForDirectory:dir file:defaultFile] != NSOKButton) return;
    [[NSUserDefaults standardUserDefaults] setObject:[panel directory] forKey:@"ExportDirectory"];
    NSString *path = [panel filename];
    NSError *err = nil;
    if ([vcf writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:&err]) {
        [self showNotice:[NSString stringWithFormat:@"Exported %@", [path lastPathComponent]]];
        ContactLog(@"Exported vCard: %@", path);
    } else {
        [self showNotice:@"Could not export vCard." isError:YES isPositive:NO];
    }
}

static NSAttributedString *contactsBuildCardAttributed(NSString *name,
                                                       NSString *roleLine,
                                                       NSArray *pairs,
                                                       NSString *notes) {
    NSMutableAttributedString *doc = [[[NSMutableAttributedString alloc] init] autorelease];
    NSColor *ink = [NSColor colorWithCalibratedRed:0.10 green:0.13 blue:0.19 alpha:1.0];
    NSColor *muted = [NSColor colorWithCalibratedRed:0.35 green:0.40 blue:0.49 alpha:1.0];

    NSMutableParagraphStyle *headPara = [[[NSMutableParagraphStyle alloc] init] autorelease];
    [headPara setParagraphSpacing:4.0];
    [doc appendAttributedString:[[[NSAttributedString alloc]
        initWithString:[([name length] ? name : @"Unnamed contact") stringByAppendingString:@"\n"]
            attributes:[NSDictionary dictionaryWithObjectsAndKeys:
                LMFont(18.0, YES), NSFontAttributeName,
                ink, NSForegroundColorAttributeName,
                headPara, NSParagraphStyleAttributeName, nil]] autorelease]];

    if ([roleLine length]) {
        NSMutableParagraphStyle *subPara = [[[NSMutableParagraphStyle alloc] init] autorelease];
        [subPara setParagraphSpacing:10.0];
        [doc appendAttributedString:[[[NSAttributedString alloc]
            initWithString:[roleLine stringByAppendingString:@"\n"]
                attributes:[NSDictionary dictionaryWithObjectsAndKeys:
                    LMFont(12.0, NO), NSFontAttributeName,
                    muted, NSForegroundColorAttributeName,
                    subPara, NSParagraphStyleAttributeName, nil]] autorelease]];
    } else {
        [doc appendAttributedString:[[[NSAttributedString alloc]
            initWithString:@"\n"
                attributes:[NSDictionary dictionaryWithObject:LMFont(6.0, NO) forKey:NSFontAttributeName]] autorelease]];
    }

    NSMutableParagraphStyle *rowPara = [[[NSMutableParagraphStyle alloc] init] autorelease];
    [rowPara setLineSpacing:2.5];
    [rowPara setParagraphSpacing:5.0];
    for (NSArray *pair in pairs) {
        if ([pair count] < 2 || ![[pair objectAtIndex:1] length]) continue;
        [doc appendAttributedString:[[[NSAttributedString alloc]
            initWithString:[NSString stringWithFormat:@"%@:  ", [pair objectAtIndex:0]]
                attributes:[NSDictionary dictionaryWithObjectsAndKeys:
                    LMFont(10.5, YES), NSFontAttributeName,
                    muted, NSForegroundColorAttributeName,
                    rowPara, NSParagraphStyleAttributeName, nil]] autorelease]];
        [doc appendAttributedString:[[[NSAttributedString alloc]
            initWithString:[[pair objectAtIndex:1] stringByAppendingString:@"\n"]
                attributes:[NSDictionary dictionaryWithObjectsAndKeys:
                    LMFont(11.0, NO), NSFontAttributeName,
                    ink, NSForegroundColorAttributeName,
                    rowPara, NSParagraphStyleAttributeName, nil]] autorelease]];
    }

    NSString *trimmedNotes = [(notes ?: @"") stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([trimmedNotes length]) {
        [doc appendAttributedString:[[[NSAttributedString alloc]
            initWithString:@"\nNotes\n"
                attributes:[NSDictionary dictionaryWithObjectsAndKeys:
                    LMFont(10.5, YES), NSFontAttributeName,
                    muted, NSForegroundColorAttributeName, nil]] autorelease]];
        [doc appendAttributedString:[[[NSAttributedString alloc]
            initWithString:[trimmedNotes stringByAppendingString:@"\n"]
                attributes:[NSDictionary dictionaryWithObjectsAndKeys:
                    LMFont(11.0, NO), NSFontAttributeName,
                    ink, NSForegroundColorAttributeName,
                    rowPara, NSParagraphStyleAttributeName, nil]] autorelease]];
    }
    return doc;
}

- (void)printContacts:(id)sender {
    (void)sender;
    if (![self canBrowse] || [LMReview activeIn:[self window]] || [LMPrintSheet activeIn:[self window]]) return;

    NSColor *ink = [NSColor colorWithCalibratedRed:0.10 green:0.13 blue:0.19 alpha:1.0];
    NSColor *muted = [NSColor colorWithCalibratedRed:0.35 green:0.40 blue:0.49 alpha:1.0];
    NSMutableParagraphStyle *dirNamePara = [[[NSMutableParagraphStyle alloc] init] autorelease];
    [dirNamePara setParagraphSpacing:1.5];
    NSMutableParagraphStyle *dirMetaPara = [[[NSMutableParagraphStyle alloc] init] autorelease];
    [dirMetaPara setParagraphSpacing:8.0];
    [dirMetaPara setLineSpacing:1.5];

    NSAttributedString *cardDoc = nil;
    NSString *cardTitle = nil;
    NSMutableAttributedString *dirDoc = [[[NSMutableAttributedString alloc] init] autorelease];
    NSString *scopeName = @"Contacts";

    if ([self isOnlineMode]) {
        scopeName = jsonString(activeOnlineSource, @"name");
        if (![scopeName length]) scopeName = @"Online Contacts";
        NSDictionary *cur = [self currentOnlineContact];
        if (cur) {
            cardTitle = onlineRowTitle(cur);
            NSString *job = jsonString(cur, @"job");
            NSString *org = jsonString(cur, @"company");
            NSString *role = ([job length] && [org length]) ? [NSString stringWithFormat:@"%@ · %@", job, org] : ([job length] ? job : org);
            NSMutableArray *pairs = [NSMutableArray array];
            NSArray *emails = jsonStringList(cur, @"emails");
            if (![emails count] && [jsonString(cur, @"email") length]) emails = [NSArray arrayWithObject:jsonString(cur, @"email")];
            for (NSString *em in emails) [pairs addObject:[NSArray arrayWithObjects:@"Email", em, nil]];
            if ([jsonString(cur, @"phone") length]) [pairs addObject:[NSArray arrayWithObjects:@"Phone", jsonString(cur, @"phone"), nil]];
            cardDoc = contactsBuildCardAttributed(cardTitle, role, pairs, jsonString(cur, @"note"));
        }
        NSUInteger limit = MIN((NSUInteger)500, [onlineRows count]);
        for (NSUInteger i = 0; i < limit; i++) {
            NSDictionary *r = [onlineRows objectAtIndex:i];
            NSString *nm = onlineRowTitle(r);
            NSMutableArray *bits = [NSMutableArray array];
            if ([jsonString(r, @"company") length]) [bits addObject:jsonString(r, @"company")];
            if ([jsonString(r, @"email") length]) [bits addObject:jsonString(r, @"email")];
            if ([jsonString(r, @"phone") length]) [bits addObject:jsonString(r, @"phone")];
            [dirDoc appendAttributedString:[[[NSAttributedString alloc]
                initWithString:[nm stringByAppendingString:@"\n"]
                    attributes:[NSDictionary dictionaryWithObjectsAndKeys:
                        LMFont(11.5, YES), NSFontAttributeName, ink, NSForegroundColorAttributeName,
                        dirNamePara, NSParagraphStyleAttributeName, nil]] autorelease]];
            NSString *sub = [bits count] ? [bits componentsJoinedByString:@"   ·   "] : @"—";
            [dirDoc appendAttributedString:[[[NSAttributedString alloc]
                initWithString:[sub stringByAppendingString:@"\n"]
                    attributes:[NSDictionary dictionaryWithObjectsAndKeys:
                        LMFont(10.0, NO), NSFontAttributeName, muted, NSForegroundColorAttributeName,
                        dirMetaPara, NSParagraphStyleAttributeName, nil]] autorelease]];
        }
    } else {
        scopeName = favoritesOnly ? @"Favorites" : (group ? property(group, ADGroupNameProperty) : @"All Contacts");
        if (selection) {
            cardTitle = personName(selection);
            NSString *job = property(selection, ADJobTitleProperty);
            NSString *org = property(selection, ADOrganizationProperty);
            NSString *role = ([job length] && [org length]) ? [NSString stringWithFormat:@"%@ · %@", job, org] : ([job length] ? job : org);
            NSMutableArray *pairs = [NSMutableArray array];
            for (NSString *em in multiEntries(selection, ADEmailProperty))
                [pairs addObject:[NSArray arrayWithObjects:@"Email", em, nil]];
            for (NSString *ph in multiEntries(selection, ADPhoneProperty))
                [pairs addObject:[NSArray arrayWithObjects:@"Phone", ph, nil]];
            cardDoc = contactsBuildCardAttributed(cardTitle, role, pairs, property(selection, ADNoteProperty));
        }
        NSUInteger limit = MIN((NSUInteger)500, [visible count]);
        for (NSUInteger i = 0; i < limit; i++) {
            ADPerson *p = [visible objectAtIndex:i];
            NSString *nm = personName(p);
            NSMutableArray *bits = [NSMutableArray array];
            NSString *org = property(p, ADOrganizationProperty);
            NSString *em = primaryText(p, ADEmailProperty);
            NSString *ph = primaryText(p, ADPhoneProperty);
            if ([org length]) [bits addObject:org];
            if ([em length]) [bits addObject:em];
            if ([ph length]) [bits addObject:ph];
            [dirDoc appendAttributedString:[[[NSAttributedString alloc]
                initWithString:[nm stringByAppendingString:@"\n"]
                    attributes:[NSDictionary dictionaryWithObjectsAndKeys:
                        LMFont(11.5, YES), NSFontAttributeName, ink, NSForegroundColorAttributeName,
                        dirNamePara, NSParagraphStyleAttributeName, nil]] autorelease]];
            NSString *sub = [bits count] ? [bits componentsJoinedByString:@"   ·   "] : @"—";
            [dirDoc appendAttributedString:[[[NSAttributedString alloc]
                initWithString:[sub stringByAppendingString:@"\n"]
                    attributes:[NSDictionary dictionaryWithObjectsAndKeys:
                        LMFont(10.0, NO), NSFontAttributeName, muted, NSForegroundColorAttributeName,
                        dirMetaPara, NSParagraphStyleAttributeName, nil]] autorelease]];
        }
    }

    if (!cardDoc && ![dirDoc length]) return;
    LMTextPrintSource *src = nil;
    if (cardDoc && [dirDoc length]) {
        src = [LMTextPrintSource sourceWithTitle:cardTitle attributedText:cardDoc subtitle:scopeName];
        [src setAlternateAttributedText:dirDoc
                            optionLabel:@"Content"
                           primaryTitle:@"Selected Contact"
                         alternateTitle:[NSString stringWithFormat:@"%@ Directory", scopeName]
                           defaultIndex:0];
    } else if (cardDoc) {
        src = [LMTextPrintSource sourceWithTitle:cardTitle attributedText:cardDoc subtitle:scopeName];
    } else {
        src = [LMTextPrintSource sourceWithTitle:scopeName attributedText:dirDoc subtitle:@"Contact Directory"];
    }

    LMPrintSheet *ps = [LMPrintSheet presentIn:[self window]
                                        header:(LMHeaderClass() ? LMSizeHeader : 0)
                                        source:src
                                      delegate:nil];
    if (ps) {
        CGFloat sc = MAX(1.0, MIN(2.0, [[NSUserDefaults standardUserDefaults] doubleForKey:@"LumenTextScale"]));
        [ps setTextScale:sc touch:NO rightToLeft:LMViewIsRTL(self)];
    }
}

- (BOOL)personHasContent:(ADPerson *)person {
    return property(person, ADFirstNameProperty).length > 0 ||
           property(person, ADLastNameProperty).length > 0 ||
           property(person, ADOrganizationProperty).length > 0 ||
           primaryText(person, ADEmailProperty).length > 0 ||
           primaryText(person, ADPhoneProperty).length > 0;
}

static int contactsHexDigit(unsigned char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

static NSString *contactsPathFromURI(NSString *raw) {
    if (![raw isKindOfClass:[NSString class]]) return nil;
    NSString *s = [raw stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"\r\n"]];
    if (![s length]) return nil;
    if ([s length] >= 7 && [[s substringToIndex:7] caseInsensitiveCompare:@"file://"] == NSOrderedSame) {
        NSString *rest = [s substringFromIndex:7];
        NSRange slash = [rest rangeOfString:@"/"];
        if (slash.location == NSNotFound) return nil;
        NSString *host = [rest substringToIndex:slash.location];
        if ([host length] && [host caseInsensitiveCompare:@"localhost"] != NSOrderedSame) return nil;
        NSString *encoded = [rest substringFromIndex:slash.location];
        NSData *utf8 = [encoded dataUsingEncoding:NSUTF8StringEncoding];
        if (!utf8) return nil;
        const unsigned char *bytes = (const unsigned char *)[utf8 bytes];
        NSUInteger len = [utf8 length];
        NSMutableData *out = [NSMutableData dataWithCapacity:len];
        for (NSUInteger i = 0; i < len; i++) {
            unsigned char b = bytes[i];
            if (b == '%' && i + 2 < len) {
                int hi = contactsHexDigit(bytes[i + 1]), lo = contactsHexDigit(bytes[i + 2]);
                if (hi >= 0 && lo >= 0) {
                    unsigned char decoded = (unsigned char)((hi << 4) | lo);
                    if (decoded == 0) return nil;
                    [out appendBytes:&decoded length:1];
                    i += 2;
                    continue;
                }
            }
            if (b == 0) return nil;
            [out appendBytes:&b length:1];
        }
        NSString *decodedPath = [[[NSString alloc] initWithData:out encoding:NSUTF8StringEncoding] autorelease];
        return [decodedPath hasPrefix:@"/"] ? decodedPath : nil;
    }
    return [s hasPrefix:@"/"] ? s : nil;
}

static NSString *contactsReadVCardFile(NSString *path) {
    if (![path isAbsolutePath]) return nil;
    static const size_t kMaxVCardSize = 64U * 1024U * 1024U;
    int fd = open([path fileSystemRepresentation], O_RDONLY | O_CLOEXEC);
    if (fd < 0) return nil;
    struct stat st;
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size <= 0 || (size_t)st.st_size > kMaxVCardSize) {
        close(fd);
        return nil;
    }
    NSMutableData *data = [NSMutableData dataWithCapacity:(NSUInteger)st.st_size];
    char buf[32768];
    for (;;) {
        ssize_t n = read(fd, buf, sizeof(buf));
        if (n < 0 && errno == EINTR) continue;
        if (n < 0) { close(fd); return nil; }
        if (n == 0) break;
        if ([data length] + (NSUInteger)n > kMaxVCardSize) { close(fd); return nil; }
        [data appendBytes:buf length:(NSUInteger)n];
    }
    close(fd);
    if (![data length]) return nil;
    NSString *content = [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
    if (!content) content = [[[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding] autorelease];
    return content;
}

// The text of each chosen vCard, on a reader thread: any of them may be on a
// drive that answers late. context: the paths. One that cannot be read is "".
static id contactsReadVCards(NSString *first, id context, LMDiskAsk *ask) {
    (void)first;
    NSMutableArray *texts = [NSMutableArray array];
    for (id path in context) {
        if ([ask isCancelled]) return nil;
        [texts addObject:([path isKindOfClass:[NSString class]] ? contactsReadVCardFile(path) : nil) ?: @""];
    }
    return texts;
}

- (BOOL)importVCardFiles:(NSArray *)paths {
    if (!store || ![paths isKindOfClass:[NSArray class]] || ![paths count]) return NO;
    [LMLoad open:[[paths objectAtIndex:0] description] work:contactsReadVCards context:paths in:[self window]
          target:self action:@selector(vCardsRead:)];
    return YES;
}

- (void)vCardsRead:(LMLoad *)load {
    if ([load isStopped] || !store) return;
    // Something else was begun while the files were on their way. They wait their turn.
    if (editing || merging || creatingGroup || saving || LMWindowHasActiveSheet([self window])) {
        [self performSelector:_cmd withObject:load afterDelay:0.3];
        return;
    }
    if (![load result]) {
        [self showNotice:[load failureMessage] isError:YES isPositive:NO];
        return;
    }
    if ([self isOnlineMode]) [self switchToLocalGroup:nil favorites:NO];
    [self importVCardTexts:[load result]];
}

- (BOOL)importVCardTexts:(NSArray *)paths {
    [progressBar setWavy:YES];
    [progressBar setCompleted:0 total:[paths count] label:@"Importing vCards"];
    [progressBar setWorkingDelayed:YES];

    NSMutableArray *importedPeople = [NSMutableArray array];
    NSUInteger imported = 0, fileIdx = 0, unread = 0;
    ADPerson *firstImported = nil;
    saving = YES;
    for (NSString *content in paths) {
        fileIdx++;
        [progressBar setCompleted:fileIdx total:[paths count] label:@"Importing vCards"];
        if (![content length]) { unread++; continue; }
        ADVCFConverter *conv = [[[ADVCFConverter alloc] initForInput] autorelease];
        [conv useString:content];
        ADRecord *rec = nil;
        while ((rec = [conv nextRecord])) {
            if (![rec isKindOfClass:[ADPerson class]]) continue;
            ADPerson *person = (ADPerson *)rec;
            if (![self personHasContent:person]) continue;
            if (favoritesOnly) [person setValue:@"YES" forProperty:FavoriteProperty];
            if ([book addRecord:person]) {
                ADPerson *stored = (ADPerson *)[book recordForUniqueId:[person uniqueId]];
                if (group && stored) [group addMember:stored];
                [importedPeople addObject:stored];
                if (!firstImported) firstImported = stored;
                imported++;
            }
        }
    }
    BOOL saved = imported ? [book save] : NO;
    if (!saved) for (ADPerson *person in importedPeople) [self removeLocal:person];
    saving = NO;
    [progressBar setWorkingDelayed:NO];
    if (imported && saved) {
        [history beginUndoGrouping];
        for (ADPerson *person in importedPeople) [self remember:nil current:person name:@"Import Contacts"];
        [history endUndoGrouping];
        [history setActionName:@"Import Contacts"];
        [[search currentEditor] setString:@""];
        [search setStringValue:@""];
        [search setShowsClearButton:NO];
        [clearSearchButton setHidden:YES];
        selection = firstImported;
        [self reloadContacts];
        [self triggerDetailTransition];
        NSString *said = [NSString stringWithFormat:@"Imported %lu %@", (unsigned long)imported,
            imported == 1 ? @"contact" : @"contacts"];
        if (unread) said = [said stringByAppendingFormat:@". %lu %@ couldn’t be read.", (unsigned long)unread,
            unread == 1 ? @"file" : @"files"];
        [self showNotice:said isError:unread > 0 isPositive:!unread];
        ContactLog(@"Imported vCard: %lu contacts", (unsigned long)imported);
        return YES;
    } else if (!imported) {
        [self showNotice:unread ? @"This vCard can’t be read. It may be damaged or larger than 64 MB." :
            @"This file has no contacts to add." isError:YES isPositive:NO];
        return NO;
    } else {
        [self showNotice:@"Could not save imported contacts." isError:YES isPositive:NO];
        return NO;
    }
}

- (void)importVCard:(id)sender {
    [importButton acknowledgePress];
    if (!store) return;
    if (editing || merging || [self isOnlineMode] || LMWindowHasActiveSheet([self window])) return;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setCanChooseDirectories:NO];
    [panel setAllowsMultipleSelection:YES];
    [panel setTitle:@"Import vCard"];
    NSString *dir = [[NSUserDefaults standardUserDefaults] objectForKey:@"ImportDirectory"] ?: NSHomeDirectory();
    NSArray *types = [NSArray arrayWithObjects:@"vcf", @"vcard", nil];
    if ([panel runModalForDirectory:dir file:nil types:types] != NSOKButton) return;
    [[NSUserDefaults standardUserDefaults] setObject:[panel directory] forKey:@"ImportDirectory"];
    [self importVCardFiles:[panel filenames]];
}

static NSString *contactsPercentDecode(NSString *raw) {
    if (![raw length]) return @"";
    NSString *plusFixed = [raw stringByReplacingOccurrencesOfString:@"+" withString:@" "];
    NSString *decoded = [plusFixed stringByReplacingPercentEscapesUsingEncoding:NSUTF8StringEncoding];
    return decoded ?: plusFixed;
}

- (BOOL)openContactDraftURI:(NSString *)rawURI {
    NSString *s = [rawURI stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *low = [s lowercaseString];
    if (![low hasPrefix:@"lumen-contact-draft:"] && ![low hasPrefix:@"lumen-contacts-draft:"]) return NO;
    if (editing || merging || creatingGroup || onlineWriting || [LMReview activeIn:[self window]]) {
        [self showNotice:@"Finish or cancel your current edit before opening a new contact draft." isError:YES isPositive:NO];
        return YES;
    }
    NSRange q = [s rangeOfString:@"?"];
    NSString *query = (q.location != NSNotFound) ? [s substringFromIndex:q.location + 1] : @"";
    NSString *first = @"", *last = @"", *fullName = @"", *email = @"", *phone = @"", *org = @"", *job = @"", *note = @"";
    for (NSString *pair in [query componentsSeparatedByString:@"&"]) {
        NSRange eq = [pair rangeOfString:@"="];
        if (eq.location == NSNotFound) continue;
        NSString *k = [[pair substringToIndex:eq.location] lowercaseString];
        NSString *v = contactsPercentDecode([pair substringFromIndex:eq.location + 1]);
        if ([k isEqualToString:@"first"] || [k isEqualToString:@"first_name"]) first = v;
        else if ([k isEqualToString:@"last"] || [k isEqualToString:@"last_name"]) last = v;
        else if ([k isEqualToString:@"name"]) fullName = v;
        else if ([k isEqualToString:@"email"]) email = v;
        else if ([k isEqualToString:@"phone"] || [k isEqualToString:@"mobile"]) phone = v;
        else if ([k isEqualToString:@"org"] || [k isEqualToString:@"organization"] || [k isEqualToString:@"company"]) org = v;
        else if ([k isEqualToString:@"title"] || [k isEqualToString:@"job_title"]) job = v;
        else if ([k isEqualToString:@"note"] || [k isEqualToString:@"notes"]) note = v;
    }
    if (![first length] && ![last length] && [fullName length]) {
        NSRange sp = [fullName rangeOfString:@" "];
        if (sp.location == NSNotFound) { first = fullName; }
        else {
            first = [fullName substringToIndex:sp.location];
            last = [[fullName substringFromIndex:sp.location + 1] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        }
    }
    if ([self isOnlineMode]) {
        [self switchToLocalGroup:nil favorites:NO];
    }
    if (!store) { [self explainRecovery]; return YES; }
    creating = YES;
    [self showEditForm];
    if (editing && !editingOnline && [fields count] >= 7) {
        NSArray *vals = [NSArray arrayWithObjects:first, last, job, org, email, phone, note, nil];
        for (NSUInteger i = 0; i < 7; i++) {
            [[fields objectAtIndex:i] setStringValue:[vals objectAtIndex:i]];
        }
        [self controlTextDidChange:nil];
    }
    if ([self window]) [[self window] makeKeyAndOrderFront:nil];
    return YES;
}

- (BOOL)lumenOpenURLs:(NSArray *)urls action:(NSString *)action options:(NSDictionary *)options {
    if (![urls isKindOfClass:[NSArray class]] || ![urls count]) return NO;
    for (id item in urls) {
        if ([item isKindOfClass:[NSString class]] && [self openContactDraftURI:item]) {
            return YES;
        }
    }
    NSMutableArray *paths = [NSMutableArray array];
    for (id item in urls) {
        NSString *p = contactsPathFromURI(item);
        if (p) [paths addObject:p];
    }
    if (![paths count]) return NO;
    if (editing || merging || creatingGroup || [LMReview activeIn:[self window]]) {
        [self showNotice:@"Finish or cancel your current edit before importing contacts." isError:YES isPositive:NO];
        return YES;
    }
    if (onlineWriting) {
        [self showNotice:@"Wait for the current online change to finish before importing contacts." isError:YES isPositive:NO];
        return YES;
    }
    if ([self isOnlineMode]) {
        [self switchToLocalGroup:nil favorites:NO];
    }
    [self importVCardFiles:paths];
    return YES;
}

- (NSDictionary *)lumenMCPContext {
    NSMutableDictionary *ctx = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        ([self isOnlineMode] ? @"online" : @"local"), @"mode",
        [NSNumber numberWithBool:editing], @"editing",
        nil];
    if ([self isOnlineMode]) {
        NSDictionary *row = [self currentOnlineContact];
        if ([row isKindOfClass:[NSDictionary class]]) {
            [ctx setObject:[NSDictionary dictionaryWithObjectsAndKeys:
                jsonString(row, @"id"), @"contact_id",
                jsonString(row, @"id"), @"id",
                jsonString(row, @"title"), @"name",
                jsonString(row, @"email"), @"email",
                jsonString(row, @"phone"), @"phone",
                jsonString(row, @"company"), @"organization",
                nil] forKey:@"selected_contact"];
        }
    } else if (selection) {
        NSString *fn = property(selection, ADFirstNameProperty);
        NSString *ln = property(selection, ADLastNameProperty);
        NSString *disp = [[NSString stringWithFormat:@"%@ %@", fn, ln] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        [ctx setObject:[NSDictionary dictionaryWithObjectsAndKeys:
            ([selection uniqueId] ?: @""), @"contact_id",
            ([selection uniqueId] ?: @""), @"id",
            disp, @"name",
            primaryText(selection, ADEmailProperty), @"email",
            primaryText(selection, ADPhoneProperty), @"phone",
            property(selection, ADOrganizationProperty), @"organization",
            property(selection, ADJobTitleProperty), @"job_title",
            nil] forKey:@"selected_contact"];
    }
    return ctx;
}

// How well a name and its addresses answer a query. Zero is no match.
static NSInteger queryRank(NSString *query, NSString *name, NSArray *emails) {
    if (![query length]) return 0;
    if ([name caseInsensitiveCompare:query] == NSOrderedSame) return 4;
    for (NSString *email in emails)
        if ([email caseInsensitiveCompare:query] == NSOrderedSame) return 3;
    NSStringCompareOptions loose = NSCaseInsensitiveSearch|NSDiacriticInsensitiveSearch;
    if ([name rangeOfString:query options:loose].location != NSNotFound) return 2;
    return [[emails componentsJoinedByString:@"\n"] rangeOfString:query options:loose].location != NSNotFound;
}

- (ADPerson *)personMatching:(NSString *)query {
    ADPerson *best = nil;
    NSInteger bestRank = 0;
    for (ADPerson *person in [[book people] sortedArrayUsingFunction:compareContacts context:NULL]) {
        NSInteger rank = queryRank(query, personName(person), multiEntries(person, ADEmailProperty));
        if (rank > bestRank) { best = person; bestRank = rank; }
    }
    return best;
}

- (NSUInteger)onlineRowWithID:(NSString *)identifier query:(NSString *)query {
    NSUInteger best = NSNotFound;
    NSInteger bestRank = 0;
    for (NSUInteger i = 0; i < [onlineRows count]; i++) {
        NSDictionary *row = [onlineRows objectAtIndex:i];
        if ([identifier length] && [jsonString(row, @"id") isEqual:identifier]) return i;
        NSInteger rank = queryRank(query, onlineRowTitle(row), onlineRowEmails(row));
        if (rank > bestRank) { best = i; bestRank = rank; }
    }
    return best;
}

- (NSDictionary *)showRow:(NSUInteger)index {
    [self forgetPendingContact];
    [self selectIndex:index books:NO enter:NSIsEmptyRect(panes.detail)];
    if (!NSIsEmptyRect(panes.list)) [[self window] makeFirstResponder:list];
    [self lumenActivateWithOptions:nil];
    BOOL online = [self isOnlineMode];
    return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:YES], @"ok",
        (online ? selectedOnlineId : [selection uniqueId]) ?: @"", @"contact_id",
        online ? onlineRowTitle(selectedOnlineRow) : personName(selection), @"name", nil];
}

- (NSDictionary *)showPerson:(ADPerson *)person {
    if (creatingGroup) [self cancelNewGroup];
    if ([self isOnlineMode] || [visible indexOfObjectIdenticalTo:person] == NSNotFound)
        [self switchToLocalGroup:nil favorites:NO];
    NSUInteger index = [visible indexOfObjectIdenticalTo:person];
    return index == NSNotFound ? [self openContactFailed:@"Contact not found."] : [self showRow:index];
}

- (NSDictionary *)openContactFailed:(NSString *)reason {
    [self forgetPendingContact];
    [self showNotice:reason isError:YES isPositive:NO];
    return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:NO], @"ok", reason, @"error", nil];
}

- (void)forgetPendingContact {
    [pendingContact release]; pendingContact = nil;
    [pendingBooks release]; pendingBooks = nil;
    pendingSearched = NO;
}

// Shows one contact from a citation, Activities or the command line. An exact
// record id wins over words. Online books answer later, so they are searched
// after this returns.
- (NSDictionary *)openContact:(NSString *)identifier query:(NSString *)query {
    [self forgetPendingContact];
    if (![identifier length] && ![query length]) return [self openContactFailed:@"Contact not found."];
    if (![self canBrowse]) return [self openContactFailed:@"Finish the open edit or review in Contacts first."];
    ADRecord *record = [identifier length] ? [book recordForUniqueId:identifier] : nil;
    if ([record isKindOfClass:[ADPerson class]]) return [self showPerson:(ADPerson *)record];

    // Words alone can be answered here. An unknown id may be an online record,
    // so a local person with the same name must not take its place yet.
    BOOL wordsOnly = ![identifier length] || [identifier isEqual:query];
    if ([self isOnlineMode]) {
        NSUInteger row = [self onlineRowWithID:identifier query:wordsOnly ? query : nil];
        if (row != NSNotFound) return [self showRow:row];
    }
    BOOL searchOnline = onlineAvailable && ![sourcesError length] && (!onlineSourcesLoaded || [onlineSources count]);
    if (wordsOnly || !searchOnline) {
        ADPerson *person = [self personMatching:query];
        if (person) return [self showPerson:person];
        if (!searchOnline) return [self openContactFailed:@"Contact not found."];
    }
    pendingContact = [[NSDictionary alloc] initWithObjectsAndKeys:identifier ?: @"", @"contact_id",
        query ?: @"", @"query", wordsOnly ? query : @"", @"words", nil];
    [self lumenActivateWithOptions:nil];
    [self continuePendingContact];
    return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:YES], @"ok",
        [NSNumber numberWithBool:YES], @"pending", identifier ?: @"", @"contact_id", query ?: @"", @"name", nil];
}

// Runs after each account answer until a book holds the contact. A large book is
// searched for the name after its first page. Without a name, more pages load.
- (void)continuePendingContact {
    if (!pendingContact || (!onlineSourcesLoaded && ![sourcesError length])) return;
    if (![self canBrowse]) { [self forgetPendingContact]; return; }
    NSDictionary *wanted = [[pendingContact retain] autorelease];
    if (!pendingBooks) {
        pendingBooks = [onlineSources mutableCopy] ?: [[NSMutableArray alloc] init];
        // The open book already has rows, so look there first.
        for (NSDictionary *source in onlineSources)
            if ([jsonString(source, @"source") isEqual:jsonString(activeOnlineSource, @"source")]) {
                [pendingBooks removeObject:source];
                [pendingBooks insertObject:source atIndex:0];
            }
    }
    while ([pendingBooks count]) {
        NSDictionary *source = [pendingBooks objectAtIndex:0];
        if (![self isOnlineMode] || ![jsonString(activeOnlineSource, @"source") isEqual:jsonString(source, @"source")]) {
            [self switchToOnlineSource:source];
            return;
        }
        if (onlineLoading || onlineLoadingMore) return;
        NSUInteger row = [self onlineRowWithID:[wanted objectForKey:@"contact_id"] query:[wanted objectForKey:@"words"]];
        if (row != NSNotFound) { [self showRow:row]; return; }
        if (!pendingSearched) {
            if ([onlineListQuery length]) { [self clearSearch:nil]; return; }
            BOOL more = onlineMore && ![onlineError length];
            if (more && [[wanted objectForKey:@"query"] length]) {
                pendingSearched = YES;
                searchActive = YES;
                restoreCount = [onlineRows count];
                searchOffset = 0;
                [searchAnchor release]; searchAnchor = [selectedOnlineId copy];
                [search setStringValue:[wanted objectForKey:@"query"]];
                [search setShowsClearButton:YES];
                [clearSearchButton setHidden:NO];
                [self performOnlineSearch];
                return;
            }
            if (more && [onlineRows count] < 2000) { [self loadMoreOnlineContacts]; return; }
        }
        pendingSearched = NO;
        [pendingBooks removeObjectAtIndex:0];
    }
    ADPerson *person = [self personMatching:[wanted objectForKey:@"query"]];
    if (person) { [self showPerson:person]; return; }
    if ([[book people] count]) [self switchToLocalGroup:nil favorites:NO];
    else if ([onlineListQuery length]) [self clearSearch:nil];
    [self openContactFailed:@"Contact not found."];
}

- (NSDictionary *)lumenMCPPerform:(NSString *)op arguments:(NSDictionary *)args {
    if ([op isEqualToString:@"open_contact"]) {
        id identifier = [args objectForKey:@"contact_id"], query = [args objectForKey:@"query"];
        return [self openContact:[identifier isKindOfClass:[NSString class]] ? identifier : nil
                           query:[query isKindOfClass:[NSString class]] ? query : nil];
    }
    if ([op isEqualToString:@"reload_contacts"]) {
        if (!editing && !merging) {
            [book release];
            book = [[ADAddressBook alloc] init];
            [self reloadContacts];
        }
        return [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:YES] forKey:@"ok"];
    }
    return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:NO], @"ok", @"Unknown Contacts MCP operation.", @"error", nil];
}

- (BOOL)lumenActivateWithOptions:(NSDictionary *)options {
    NSWindow *win = [self window];
    if (win) [win makeKeyAndOrderFront:nil];
    return YES;
}

- (void)focusSearch:(id)sender {
    if (![self canBrowse]) return;
    [self showPage:LMList];
    [[self window] makeFirstResponder:search];
    [search selectText:self];
    LMSyncTextFieldEditor(search);
}

- (void)keepOnDesktop:(id)sender {
    (void)sender;
    if (![self canBrowse]) return;
    NSString *name, *email, *phone, *city = @"";
    if ([self isOnlineMode]) {
        NSDictionary *row = [self currentOnlineContact];
        if (!row) return;
        name = onlineRowTitle(row);
        email = [onlineRowEmails(row) firstObject];
        phone = [onlineRowPhones(row) firstObject];
    } else {
        if (!selection) return;
        name = personName(selection);
        email = primaryText(selection, ADEmailProperty);
        phone = primaryText(selection, ADPhoneProperty);
        NSDictionary *address = [multiEntries(selection, ADAddressProperty) firstObject];
        city = [address objectForKey:ADAddressCityKey];
    }
    int result = LMWidgetPinObject(@"contact", [NSDictionary dictionaryWithObjectsAndKeys:
        name, @"name",
        email ?: @"", @"email", phone ?: @"", @"phone", city ?: @"", @"city", nil]);
    [self showNotice:LMWidgetSendMessage(result) isError:result == 0 isPositive:result == 1];
}

- (BOOL)validateMenuItem:(id<NSMenuItem>)item {
    SEL action = [item action];
    if ([LMReview activeIn:[self window]] || [LMPrintSheet activeIn:[self window]]) return NO;
    if (sel_isEqual(action,@selector(undoContact:)) || sel_isEqual(action,@selector(redoContact:))) {
        BOOL undo = sel_isEqual(action,@selector(undoContact:));
        NSUndoManager *manager = [self currentHistory];
        [item setTitle:undo ? [manager undoMenuItemTitle] ?: @"Undo" : [manager redoMenuItemTitle] ?: @"Redo"];
        return undo ? [manager canUndo] : [manager canRedo];
    }
    if (sel_isEqual(action,@selector(commitEdits:))) return (editing || merging) && [done isEnabled];
    if (sel_isEqual(action,@selector(openOnlineSettings:))) return onlineAvailable;
    if (![self canBrowse]) return NO;
    if (sel_isEqual(action,@selector(focusSearch:))) return YES;
    if (sel_isEqual(action,@selector(beginNew:))) return [add isEnabled];
    if (sel_isEqual(action,@selector(exportContact:)) || sel_isEqual(action,@selector(keepOnDesktop:)))
        return [self isOnlineMode] ? [self currentOnlineContact] != nil : selection != nil;
    if (sel_isEqual(action,@selector(printContacts:)))
        return [self isOnlineMode] ? ([self currentOnlineContact] != nil || [onlineRows count] > 0)
                                   : (selection != nil || [visible count] > 0);
    if (!store) return NO;
    if (sel_isEqual(action,@selector(beginNewGroup:)) || sel_isEqual(action,@selector(showTrash:))) return YES;
    if (sel_isEqual(action,@selector(importVCard:))) return !activeOnlineSource;
    if (sel_isEqual(action,@selector(beginMerge:)))
        return !activeOnlineSource && selection && ![selection readOnly] && [[book people] count] >= 2;
    if (sel_isEqual(action,@selector(deleteSelectedContact:)) || sel_isEqual(action,@selector(beginEdit:)))
        return activeOnlineSource ? [self onlineContactCanEdit:[self currentOnlineContact]] : selection && ![selection readOnly];
    return YES;
}
@end

@interface LumenContactsAppDelegate : NSObject {
    NSWindow *window;
    ContactsSurface *surface;
    GSTheme *lumenTheme;
}
@end

@implementation LumenContactsAppDelegate
- (void)dealloc {
    [surface release];
    [window release];
    [lumenTheme release];
    [super dealloc];
}

- (void)loadLumenTheme {
    if ([NSStringFromClass([[GSTheme theme] class]) isEqual:@"LumenTheme"]) {
        lumenTheme = [[GSTheme theme] retain];
        return;
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *exeDir = [[[NSBundle mainBundle] executablePath] stringByDeletingLastPathComponent];
    NSArray *candidates = [NSArray arrayWithObjects:
        [[NSUserDefaults standardUserDefaults] stringForKey:@"GSTheme"] ?: @"",
        @"/theme/Lumen.theme",
        @"/work/build/Lumen.theme",
        [exeDir stringByAppendingPathComponent:@"../../Lumen.theme"],
        nil];
    for (NSString *path in candidates) {
        if (![path length] || ![fm fileExistsAtPath:path]) continue;
        GSTheme *t = [GSTheme loadThemeNamed:path];
        if (t && [NSStringFromClass([t class]) isEqual:@"LumenTheme"]) {
            lumenTheme = [t retain];
            [[NSUserDefaults standardUserDefaults] registerDefaults:[NSDictionary dictionaryWithObject:path forKey:@"GSTheme"]];
            [GSTheme setTheme:lumenTheme];
            break;
        }
    }
}

- (NSMenuItem *)menuItem:(NSString *)title in:(NSMenu *)menu action:(SEL)action target:(id)target key:(NSString *)key mask:(NSUInteger)mask {
    NSMenuItem *item = [menu addItemWithTitle:title action:action keyEquivalent:key ?: @""];
    [item setTarget:target];
    if ([key length]) [item setKeyEquivalentModifierMask:mask];
    return item;
}

- (void)installMainMenu {
    NSMenu *main = [[[NSMenu alloc] initWithTitle:@"Contacts"] autorelease];
    NSUInteger cmd = NSCommandKeyMask, cmdShift = NSCommandKeyMask | NSShiftKeyMask;
    NSMenu *app = [[[NSMenu alloc] initWithTitle:@"Contacts"] autorelease];
    [[main addItemWithTitle:@"Contacts" action:NULL keyEquivalent:@""] setSubmenu:app];
    [self menuItem:@"Online Accounts…" in:app action:@selector(openOnlineSettings:) target:surface key:@"" mask:0];
    [app addItem:[NSMenuItem separatorItem]];
    [self menuItem:@"Quit Contacts" in:app action:@selector(terminate:) target:NSApp key:@"q" mask:cmd];

    NSMenu *file = [[[NSMenu alloc] initWithTitle:@"File"] autorelease];
    [[main addItemWithTitle:@"File" action:NULL keyEquivalent:@""] setSubmenu:file];
    [self menuItem:@"Import vCard…" in:file action:@selector(importVCard:) target:surface key:@"" mask:0];
    [self menuItem:@"Export vCard…" in:file action:@selector(exportContact:) target:surface key:@"" mask:0];
    [self menuItem:@"Keep on Desktop" in:file action:@selector(keepOnDesktop:) target:surface key:@"" mask:0];
    [file addItem:[NSMenuItem separatorItem]];
    [self menuItem:@"Print…" in:file action:@selector(printContacts:) target:surface key:@"p" mask:cmd];
    [file addItem:[NSMenuItem separatorItem]];
    [self menuItem:@"Close" in:file action:@selector(performClose:) target:nil key:@"w" mask:cmd];

    NSMenu *editMenu = [[[NSMenu alloc] initWithTitle:@"Edit"] autorelease];
    [[main addItemWithTitle:@"Edit" action:NULL keyEquivalent:@""] setSubmenu:editMenu];
    [self menuItem:@"Undo" in:editMenu action:@selector(undoContact:) target:surface key:@"z" mask:cmd];
    [self menuItem:@"Redo" in:editMenu action:@selector(redoContact:) target:surface key:@"Z" mask:cmdShift];
    [editMenu addItem:[NSMenuItem separatorItem]];
    [self menuItem:@"Cut" in:editMenu action:@selector(cut:) target:nil key:@"x" mask:cmd];
    [self menuItem:@"Copy" in:editMenu action:@selector(copy:) target:nil key:@"c" mask:cmd];
    [self menuItem:@"Paste" in:editMenu action:@selector(paste:) target:nil key:@"v" mask:cmd];
    [self menuItem:@"Select All" in:editMenu action:@selector(selectAll:) target:nil key:@"a" mask:cmd];
    [editMenu addItem:[NSMenuItem separatorItem]];
    [self menuItem:@"Find" in:editMenu action:@selector(focusSearch:) target:surface key:@"f" mask:cmd];

    NSMenu *view = [[[NSMenu alloc] initWithTitle:@"View"] autorelease];
    [[main addItemWithTitle:@"View" action:NULL keyEquivalent:@""] setSubmenu:view];
    [self menuItem:@"Trash" in:view action:@selector(showTrash:) target:surface key:@"" mask:0];

    NSMenu *person = [[[NSMenu alloc] initWithTitle:@"Person"] autorelease];
    [[main addItemWithTitle:@"Person" action:NULL keyEquivalent:@""] setSubmenu:person];
    [self menuItem:@"New Contact" in:person action:@selector(beginNew:) target:surface key:@"n" mask:cmd];
    [self menuItem:@"New List" in:person action:@selector(beginNewGroup:) target:surface key:@"" mask:0];
    [self menuItem:@"Edit Contact" in:person action:@selector(beginEdit:) target:surface key:@"e" mask:cmd];
    [self menuItem:@"Save Contact" in:person action:@selector(commitEdits:) target:surface key:@"s" mask:cmd];
    [self menuItem:@"Merge Contact…" in:person action:@selector(beginMerge:) target:surface key:@"m" mask:cmd];
    [person addItem:[NSMenuItem separatorItem]];
    [self menuItem:@"Delete Contact" in:person action:@selector(deleteSelectedContact:) target:surface key:@"" mask:0];

    NSMenu *win = [[[NSMenu alloc] initWithTitle:@"Window"] autorelease];
    [[main addItemWithTitle:@"Window" action:NULL keyEquivalent:@""] setSubmenu:win];
    [self menuItem:@"Minimize" in:win action:@selector(performMiniaturize:) target:nil key:@"" mask:0];
    [self menuItem:@"Close Window" in:win action:@selector(performClose:) target:nil key:@"" mask:0];

    [NSApp setWindowsMenu:win];
    [NSApp setMainMenu:main];
    [[[NSApp mainMenu] itemAtIndex:0] setTitle:@"Contacts"];
}

- (void)openInitialURLs {
    NSMutableArray *items = [NSMutableArray array];
    const char *openEnv = getenv("LUMEN_CONTACTS_OPEN");
    if (openEnv && openEnv[0]) {
        NSString *raw = [NSString stringWithUTF8String:openEnv];
        unsetenv("LUMEN_CONTACTS_OPEN");
        for (NSString *line in [raw componentsSeparatedByString:@"\n"]) {
            if ([line length]) [items addObject:line];
        }
    }
    NSArray *args = [[NSProcessInfo processInfo] arguments];
    NSString *contact = nil;
    BOOL endOpts = NO;
    for (NSUInteger i = 1; i < [args count]; i++) {
        NSString *arg = [args objectAtIndex:i];
        if (!endOpts) {
            if ([arg isEqualToString:@"--"]) { endOpts = YES; continue; }
            if ([arg isEqualToString:@"-SelectContact"]) {
                if (i + 1 < [args count]) contact = [args objectAtIndex:++i];
                continue;
            }
            if ([arg hasPrefix:@"-GS"] || [arg hasPrefix:@"-NS"] || [arg hasPrefix:@"-Lumen"]) {
                if (i + 1 < [args count] && ![[args objectAtIndex:i + 1] hasPrefix:@"-"]) i++;
                continue;
            }
            if ([arg hasPrefix:@"-"]) continue;
        }
        if ([arg length]) [items addObject:arg];
    }
    if ([items count]) [surface lumenOpenURLs:items action:nil options:nil];
    if ([contact length]) [surface openContact:contact query:contact];
}

- (BOOL)lumenOpenURLs:(NSArray *)urls action:(NSString *)action options:(NSDictionary *)options {
    return [surface lumenOpenURLs:urls action:action options:options];
}

- (BOOL)lumenActivateWithOptions:(NSDictionary *)options {
    return [surface lumenActivateWithOptions:options];
}

- (NSDictionary *)lumenMCPContext {
    return [surface lumenMCPContext];
}

- (NSDictionary *)lumenMCPPerform:(NSString *)op arguments:(NSDictionary *)args {
    return [surface lumenMCPPerform:op arguments:args];
}

- (BOOL)lumenPrepareSessionExit {
    return [surface lumenPrepareSessionExit];
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    [[LMLifetime shared] handleTerminationOnMainThread];
    [self loadLumenTheme];
    NSScreen *screen = [NSScreen mainScreen] ?: [[NSScreen screens] firstObject];
    NSRect screenFrame = screen ? [screen visibleFrame] : NSMakeRect(0, 0, 1280, 800);
    CGFloat width = MIN(1116, NSWidth(screenFrame) - 36);
    CGFloat height = MIN(704, NSHeight(screenFrame) - 74);
    window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, width, height)
        styleMask:NSTitledWindowMask | NSClosableWindowMask | NSMiniaturizableWindowMask | NSResizableWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    [window setContentMinSize:NSMakeSize(LMLayoutCompactMin, 360)];
    [window setTitle:@"Contacts"];
    [window center];

    surface = [[ContactsSurface alloc] initWithFrame:[[window contentView] bounds]];
    [window setDelegate:surface];
    [surface setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [window setContentView:surface];
    [surface install];
    [self installMainMenu];
    [surface showPage:LMList];
    [surface startRecovery];
    [LMGoogleView install:@"contacts" title:@"Google Contacts"];
    [LMHeaderClass() attachTo:surface title:@"Contacts"];
    [[LMLifetime shared] openWindow:window];
    [window makeKeyAndOrderFront:nil];
    [self openInitialURLs];
    [surface noteUnreadableBook];
    ContactLog(@"Contacts demo ready");
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)app {
    return YES;
}

- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)app {
    return [surface canCloseNow:YES] ? NSTerminateNow : NSTerminateCancel;
}
@end

int main(int argc, const char *argv[]) {
    signal(SIGPIPE, SIG_IGN);
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    [[NSUserDefaults standardUserDefaults] registerDefaults:[NSDictionary dictionaryWithObject:@"YES" forKey:@"GSSuppressAppIcon"]];
    [NSApplication sharedApplication];
    LumenContactsAppDelegate *delegate = [[LumenContactsAppDelegate alloc] init];
    [NSApp setDelegate:delegate];
    [NSApp run];
    [delegate release];
    [pool drain];
    return 0;
}
