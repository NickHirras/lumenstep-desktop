// SPDX-License-Identifier: GPL-2.0-or-later
// Alternate window presentation for Debian AddressManager 0.5.
#import <AppKit/AppKit.h>
#import <Addresses/Addresses.h>
#import "../kit/LumenKit.h"
#import "../kit/GoogleView.h"
#import "../kit/AccountClient.h"

// Only disposable test runs may print fixture data.
#define ContactLog(...) do { if (!getenv("LUMEN_INSTALLED") || getenv("LUMEN_FIXTURE_LOG")) NSLog(__VA_ARGS__); } while (0)

enum {
    SidebarWidth = 201,
    ToolbarHeight = 64,
    SidebarHeaderHeight = 64,
    SidebarFooterHeight = 54,
    OnlinePageSize = 100
};

static const int ink = 0x20242c, muted = 0x676f7e, blue = 0x1569df, hair = 0xe3e7ee;
static const int amber = 0xd98a0b, amberFill = 0xfff6dc, amberBorder = 0xebd398;
static const int danger = 0xc23b45, dangerFill = 0xfff3f4, dangerBorder = 0xebc6ca;
static const int successGreen = 0x1f7a4c, successFill = 0xeaf7f0, successBorder = 0xb9e0cb;
static NSString *const FavoriteProperty = @"LumenFavorite";

@interface NSObject (AddressManagerController)
- (void)selectGroup:(ADGroup *)group;
- (void)selectPerson:(ADPerson *)person;
- (void)doExportPerson:(id)sender;
@end

// ---- Local AddressBook helpers ----

static NSString *property(ADRecord *record, NSString *key) {
    id value = [record valueForProperty:key];
    return [value isKindOfClass:[NSString class]] ? value : @"";
}
static BOOL isFavorite(ADPerson *person) {
    return person && [property(person, FavoriteProperty) isEqualToString:@"YES"];
}
static NSString *personName(ADPerson *person) {
    NSString *name = [[NSString stringWithFormat:@"%@ %@", property(person, ADFirstNameProperty),
                        property(person, ADLastNameProperty)]
                      stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    if (![name length]) name = property(person, ADOrganizationProperty);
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
    return [low rangeOfString:@"error"].location != NSNotFound ||
           [low rangeOfString:@"fail"].location != NSNotFound ||
           [low rangeOfString:@"offline"].location != NSNotFound ||
           [low rangeOfString:@"auth"].location != NSNotFound ||
           [low rangeOfString:@"expired"].location != NSNotFound ||
           [low rangeOfString:@"stale"].location != NSNotFound;
}

// ---- Wrapped text drawing & measurement (GNUstep 0.32 safe) ----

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
static CGFloat drawWrappedLabel(NSString *text, CGFloat x, CGFloat y, CGFloat width,
                                CGFloat fontSize, BOOL bold, int hex, NSUInteger maxLines) {
    if (![text length] || width < 20) return 0;
    LMPalette p = LMPaletteCurrent();
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(fontSize, bold), NSFontAttributeName,
        LMRawColor(LMMapForegroundHexForPalette(hex, &p)), NSForegroundColorAttributeName, nil];
    NSArray *lines = wrapLines(text, width, attrs, maxLines);
    CGFloat lineH = floor(fontSize * 1.42 + 1);
    for (NSUInteger i = 0; i < [lines count]; i++) {
        NSString *line = [lines objectAtIndex:i];
        if (maxLines && i + 1 == maxLines) line = LMFit(line, width, attrs);
        else line = LMFit(line, width, attrs);
        [line drawInRect:NSMakeRect(x, y + i * lineH, width, lineH + 4) withAttributes:attrs];
    }
    return [lines count] * lineH;
}
static CGFloat measureWrappedHeight(NSString *text, CGFloat width, CGFloat fontSize, BOOL bold, NSUInteger maxLines) {
    if (![text length] || width < 20) return 0;
    NSDictionary *attrs = [NSDictionary dictionaryWithObject:LMFont(fontSize, bold) forKey:NSFontAttributeName];
    NSArray *lines = wrapLines(text, width, attrs, maxLines);
    CGFloat lineH = floor(fontSize * 1.42 + 1);
    return [lines count] * lineH;
}

static NSImage *personPhoto(ADPerson *person) {
    if (!person) return nil;
    static NSMutableDictionary *cache = nil;
    if (!cache) cache = [[NSMutableDictionary alloc] init];
    NSData *data = [person imageData];
    NSString *file = (!data || ![data length]) ? [person imageDataFile] : nil;
    if ((!data || ![data length]) && ![file length]) return nil;
    NSString *uid = [person uniqueId] ?: [NSString stringWithFormat:@"%p", person];
    id mod = [person valueForProperty:ADModificationDateProperty];
    NSString *cacheKey = [NSString stringWithFormat:@"%@-%@-%lu", uid, mod ?: @"", (unsigned long)[data length]];
    id cached = [cache objectForKey:cacheKey];
    if (cached) return [cached isKindOfClass:[NSImage class]] ? cached : nil;
    if ([cache count] > 96) [cache removeAllObjects];
    NSImage *img = nil;
    if ([data length]) img = [[[NSImage alloc] initWithData:data] autorelease];
    if ((!img || [img size].width <= 0) && [file length])
        img = [[[NSImage alloc] initWithContentsOfFile:file] autorelease];
    if (img && [img size].width > 0 && [img size].height > 0) {
        [cache setObject:img forKey:cacheKey];
        return img;
    }
    [cache setObject:[NSNull null] forKey:cacheKey];
    return nil;
}

typedef NS_ENUM(NSInteger, Glyph) {
    Book, Group, Heart, PersonIcon, SearchIcon, Plus, Pencil, CopyIcon,
    ExportIcon, ImportIcon, CloseIcon, StarIcon, StarFilledIcon, CameraIcon,
    TrashIcon, CheckIcon, CloudIcon, LockIcon, SettingsIcon, RefreshIcon, InfoIcon
};

static void drawStarPath(CGFloat cx, CGFloat cy, CGFloat outerR, CGFloat innerR, int color, BOOL filled) {
    NSBezierPath *star = [NSBezierPath bezierPath];
    for (int i = 0; i < 10; i++) {
        double angle = -M_PI / 2.0 + i * (M_PI / 5.0);
        double r = (i % 2 == 0) ? outerR : innerR;
        NSPoint p = NSMakePoint(cx + cos(angle) * r, cy + sin(angle) * r);
        if (i == 0) [star moveToPoint:p];
        else [star lineToPoint:p];
    }
    [star closePath];
    [star setLineWidth:1.35];
    [star setLineJoinStyle:NSRoundLineJoinStyle];
    if (filled) {
        [LMColor(color) setFill];
        [star fill];
    }
    [LMColor(color) setStroke];
    [star stroke];
}

static void glyph(Glyph kind, CGFloat x, CGFloat y, int color) {
    if (kind == StarIcon || kind == StarFilledIcon) {
        drawStarPath(x + 9.5, y + 9.5, 7.2, 3.3, color, kind == StarFilledIcon);
        return;
    }
    [LMColor(color) setStroke];
    NSBezierPath *line = [NSBezierPath bezierPath];
    [line setLineWidth:1.45];
    [line setLineCapStyle:NSRoundLineCapStyle];
    [line setLineJoinStyle:NSRoundLineJoinStyle];
#define MOVE(a,b) [line moveToPoint:NSMakePoint(x+(a), y+(b))]
#define LINE(a,b) [line lineToPoint:NSMakePoint(x+(a), y+(b))]
#define OVAL(a,b,c,d) [line appendBezierPathWithOvalInRect:NSMakeRect(x+(a), y+(b), (c), (d))]
#define RECT(a,b,c,d,e) [line appendBezierPathWithRoundedRect:NSMakeRect(x+(a), y+(b), (c), (d)) xRadius:(e) yRadius:(e)]
    switch (kind) {
        case Book:
            RECT(3,2,13,16,2); OVAL(7.5,5,4,4); MOVE(6.5,14); LINE(6.5,12.8);
            LINE(8.2,11.3); LINE(11,11.3); LINE(12.7,12.8); LINE(12.7,14);
            MOVE(1.5,6); LINE(4,6); MOVE(1.5,14); LINE(4,14);
            break;
        case Group:
            OVAL(3.5,3,5.5,5.5); OVAL(11,4,4.4,4.4);
            MOVE(1.5,16); LINE(1.5,13); LINE(4,10.5); LINE(9,10.5);
            LINE(11.5,13); LINE(11.5,16); MOVE(13,11); LINE(15,11); LINE(17.5,13); LINE(17.5,16);
            break;
        case Heart:
            MOVE(9.5,16);
            [line curveToPoint:NSMakePoint(x+2,y+7) controlPoint1:NSMakePoint(x+7,y+14) controlPoint2:NSMakePoint(x+2,y+10)];
            [line curveToPoint:NSMakePoint(x+9.5,y+5.5) controlPoint1:NSMakePoint(x+2,y+3) controlPoint2:NSMakePoint(x+7,y+2)];
            [line curveToPoint:NSMakePoint(x+17,y+7) controlPoint1:NSMakePoint(x+12,y+2) controlPoint2:NSMakePoint(x+17,y+3)];
            [line curveToPoint:NSMakePoint(x+9.5,y+16) controlPoint1:NSMakePoint(x+17,y+10) controlPoint2:NSMakePoint(x+12,y+14)];
            break;
        case PersonIcon:
            OVAL(6,2.5,7,7); MOVE(3.5,17); LINE(3.5,14.5);
            LINE(6,12); LINE(13,12); LINE(15.5,14.5); LINE(15.5,17);
            break;
        case SearchIcon:
            OVAL(2,2,10.7,10.7); MOVE(11.5,11.5); LINE(16.5,16.5); break;
        case Plus:
            MOVE(4,9.5); LINE(15,9.5); MOVE(9.5,4); LINE(9.5,15); break;
        case Pencil:
            MOVE(3,15.5); LINE(4,11.5); LINE(12.8,2.7); LINE(16.1,6);
            LINE(7.3,14.8); LINE(3,15.5); MOVE(11.2,4.3); LINE(14.5,7.6); break;
        case CopyIcon:
            RECT(6,2.5,9.5,12,1.5); MOVE(12,16.8); LINE(3,16.8); LINE(3,6); break;
        case ExportIcon:
            MOVE(6.5,7); LINE(3,7); LINE(3,17); LINE(16,17); LINE(16,7); LINE(12.5,7);
            MOVE(9.5,12); LINE(9.5,1.8); MOVE(6.5,4.8); LINE(9.5,1.8); LINE(12.5,4.8);
            break;
        case ImportIcon:
            MOVE(6.5,7); LINE(3,7); LINE(3,17); LINE(16,17); LINE(16,7); LINE(12.5,7);
            MOVE(9.5,1.8); LINE(9.5,12.2); MOVE(6.5,9.2); LINE(9.5,12.2); LINE(12.5,9.2);
            break;
        case CloseIcon:
            MOVE(5.5,5.5); LINE(13.5,13.5); MOVE(13.5,5.5); LINE(5.5,13.5); break;
        case CameraIcon:
            RECT(2.5,5.5,14,10.5,2);
            MOVE(6.5,5.5); LINE(7.5,3.5); LINE(11.5,3.5); LINE(12.5,5.5);
            OVAL(7,8.2,5,5);
            break;
        case TrashIcon:
            MOVE(4,5.5); LINE(15,5.5); MOVE(7.5,5.5); LINE(7.5,3.5); LINE(11.5,3.5); LINE(11.5,5.5);
            MOVE(5.5,5.5); LINE(6.2,16); LINE(12.8,16); LINE(13.5,5.5);
            MOVE(8.2,8.5); LINE(8.2,13.2); MOVE(10.8,8.5); LINE(10.8,13.2);
            break;
        case CheckIcon:
            MOVE(3.5,10.0); LINE(7.5,14.0); LINE(15.5,5.5);
            break;
        case CloudIcon:
            MOVE(5.5,14.5); LINE(14,14.5);
            [line curveToPoint:NSMakePoint(x+14.5,y+8.2) controlPoint1:NSMakePoint(x+17.5,y+14.5) controlPoint2:NSMakePoint(x+17.8,y+8.5)];
            [line curveToPoint:NSMakePoint(x+6.8,y+6.8) controlPoint1:NSMakePoint(x+14.2,y+3.5) controlPoint2:NSMakePoint(x+7.5,y+3.2)];
            [line curveToPoint:NSMakePoint(x+5.5,y+14.5) controlPoint1:NSMakePoint(x+2.2,y+7.2) controlPoint2:NSMakePoint(x+2.0,y+14.5)];
            break;
        case LockIcon:
            RECT(4.5,8.5,10,7.5,1.8);
            MOVE(6.8,8.5); LINE(6.8,6.2);
            [line curveToPoint:NSMakePoint(x+12.2,y+6.2) controlPoint1:NSMakePoint(x+6.8,y+3.0) controlPoint2:NSMakePoint(x+12.2,y+3.0)];
            LINE(12.2,8.5);
            break;
        case SettingsIcon:
            OVAL(6.5,6.5,6,6);
            MOVE(9.5,2.5); LINE(9.5,4.5); MOVE(9.5,14.5); LINE(9.5,16.5);
            MOVE(2.5,9.5); LINE(4.5,9.5); MOVE(14.5,9.5); LINE(16.5,9.5);
            MOVE(4.5,4.5); LINE(6.0,6.0); MOVE(13.0,13.0); LINE(14.5,14.5);
            MOVE(14.5,4.5); LINE(13.0,6.0); MOVE(6.0,13.0); LINE(4.5,14.5);
            break;
        case RefreshIcon:
            [line appendBezierPathWithArcWithCenter:NSMakePoint(x+9.5, y+9.5) radius:5.8 startAngle:35 endAngle:315 clockwise:NO];
            MOVE(13.5,3.8); LINE(15.2,6.8); LINE(12.0,7.0);
            break;
        case InfoIcon:
            OVAL(2.5,2.5,14,14);
            MOVE(9.5,8.5); LINE(9.5,13.2);
            MOVE(9.5,5.8); LINE(9.5,6.2);
            break;
        case StarIcon:
        case StarFilledIcon:
            break;
    }
    [line stroke];
#undef MOVE
#undef LINE
#undef OVAL
#undef RECT
}

static void drawAvatarWithName(NSString *displayName, NSImage *photo, CGFloat x, CGFloat y, CGFloat diameter) {
    NSRect frame = NSMakeRect(x, y, diameter, diameter);
    if (photo && [photo size].width > 0 && [photo size].height > 0) {
        NSSize sz = [photo size];
        CGFloat side = MIN(sz.width, sz.height);
        NSRect src = NSMakeRect((sz.width - side) / 2.0, (sz.height - side) / 2.0, side, side);
        [NSGraphicsContext saveGraphicsState];
        NSBezierPath *clip = [NSBezierPath bezierPathWithOvalInRect:frame];
        [clip addClip];
        [photo drawInRect:frame fromRect:src operation:NSCompositeSourceOver fraction:1.0 respectFlipped:YES hints:nil];
        [NSGraphicsContext restoreGraphicsState];
        [clip setLineWidth:1.0];
        [LMColor(0xd5dce6) setStroke];
        [clip stroke];
        return;
    }

    NSString *name = [displayName length] ? displayName : @"New Contact";
    NSArray *parts = [name componentsSeparatedByString:@" "];
    NSMutableString *initials = [NSMutableString string];
    for (NSString *part in parts) {
        if ([part length] && [initials length] < 2)
            [initials appendString:[[part substringWithRange:[part rangeOfComposedCharacterSequenceAtIndex:0]] uppercaseString]];
    }
    if (![initials length]) [initials appendString:@"?"];
    int accents[][2] = {{0xdeebff,0x3562b2}, {0xe8e2f8,0x7351a6},
                        {0xd8eeeb,0x347f77}, {0xf6e4d7,0x985b36}, {0xf1e1eb,0x965981}};
    NSUInteger index = [name isEqual:@"Avery Morgan"] ? 0 : [name hash] % 5;
    if (diameter >= 70) {
        NSGradient *gradient = [[[NSGradient alloc] initWithStartingColor:LMColor(0xeaf3ff)
                         endingColor:LMColor(accents[index][0])] autorelease];
        [gradient drawInBezierPath:[NSBezierPath bezierPathWithOvalInRect:frame] angle:75];
    } else LMFill(frame, accents[index][0], diameter / 2);

    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(diameter * .32, YES), NSFontAttributeName, LMColor(accents[index][1]), NSForegroundColorAttributeName, nil];
    NSSize size = [initials sizeWithAttributes:attrs];
    [initials drawAtPoint:NSMakePoint(x + (diameter-size.width)/2, y + (diameter-size.height)/2) withAttributes:attrs];
}

static void drawAvatar(ADPerson *person, NSImage *overridePhoto, BOOL forceNoPhoto, CGFloat x, CGFloat y, CGFloat diameter) {
    NSImage *photo = forceNoPhoto ? nil : (overridePhoto ?: personPhoto(person));
    drawAvatarWithName(person ? personName(person) : @"New Contact", photo, x, y, diameter);
}

static void avatar(ADPerson *person, CGFloat x, CGFloat y, CGFloat diameter) {
    drawAvatar(person, nil, NO, x, y, diameter);
}

@interface ContactButton : NSButton {
    Glyph icon;
    BOOL iconOnly;
    BOOL prominent;
    BOOL warmActive;
    BOOL destructive;
}
- (void)setIcon:(Glyph)value only:(BOOL)only prominent:(BOOL)primary;
- (void)setWarmActive:(BOOL)active;
- (void)setDestructive:(BOOL)value;
@end

@implementation ContactButton
- (BOOL)isFlipped { return YES; }
- (void)setIcon:(Glyph)value only:(BOOL)only prominent:(BOOL)primary {
    icon = value;
    iconOnly = only;
    prominent = primary;
    [self setNeedsDisplay:YES];
}
- (void)setWarmActive:(BOOL)active {
    warmActive = active;
    [self setNeedsDisplay:YES];
}
- (void)setDestructive:(BOOL)value {
    destructive = value;
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    NSRect frame = [self bounds];
    BOOL enabled = [self isEnabled];
    BOOL down = enabled && [[self cell] isHighlighted];
    if (!enabled) {
        LMPalette pal = LMPaletteCurrent();
        [LMRawColor(pal.disabledButtonBorder) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:frame xRadius:7 yRadius:7] fill];
        [LMRawColor(pal.disabledButtonBg) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(frame, 1, 1) xRadius:6 yRadius:6] fill];
        CGFloat x = iconOnly ? (NSWidth(frame)-19)/2 : 10;
        glyph(icon, x, (NSHeight(frame)-19)/2, (int)pal.disabledText);
        if (!iconOnly) {
            NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
                LMFont(12.5, YES), NSFontAttributeName,
                LMRawColor(pal.disabledText), NSForegroundColorAttributeName, nil];
            [LMFit([self title], NSWidth(frame)-x-27, attrs)
                drawInRect:NSMakeRect(x+23, (NSHeight(frame)-17)/2, NSWidth(frame)-x-27, 19) withAttributes:attrs];
        }
        return;
    }
    int border = prominent ? (down ? 0x1058cd : 0x2375ee) : warmActive ? amberBorder : destructive ? 0xebcfd2 : 0xe0e5ec;
    int fill = prominent ? (down ? 0x1058cd : 0x2375ee) :
               warmActive ? (down ? 0xf7e7bc : amberFill) :
               destructive ? (down ? 0xf9e1e4 : 0xfff5f6) :
               (down ? 0xe5ebf3 : 0xf6f8fb);
    LMFill(frame, border, 7);
    LMFill(NSInsetRect(frame, 1, 1), fill, 6);
    int color = prominent ? 0xffffff : warmActive ? amber : destructive ? danger : 0x4a586d;
    CGFloat x = iconOnly ? (NSWidth(frame)-19)/2 : 10;
    glyph(icon, x, (NSHeight(frame)-19)/2, color);
    if (!iconOnly) LMLabel([self title], x+23, (NSHeight(frame)-17)/2, NSWidth(frame)-x-27, 12.5, YES, color);
}
@end

@interface ContactsSurface : NSView <LMAccountObserver, NSWindowDelegate>
{
    ADAddressBook *book;
    id controller;
    ADGroup *group;
    BOOL favoritesOnly;
    ADPerson *selection;
    NSArray *groups, *visible;
    NSMutableArray *rowPositions;
    NSMutableArray *rowInitials;
    NSTextField *search;
    NSScrollView *sidebarScroll, *listScroll, *cardScroll;
    NSView *sidebarView;
    NSView *card;
    NSView *list;
    ContactButton *add, *importButton, *edit, *exportButton, *favoriteButton;
    ContactButton *copyEmail, *copyPhone, *cancel, *done, *deleteButton;
    ContactButton *photoButton, *clearPhotoButton, *editFavoriteButton, *newGroupButton;
    ContactButton *emptyPrimaryButton, *emptySecondaryButton;
    NSTextField *groupField;
    NSMutableArray *fields;
    NSArray *originalEdits;
    NSMutableSet *editGroupIDs;
    NSData *pendingPhotoData;
    NSImage *pendingPhotoImage;
    NSString *pendingPhotoType;
    BOOL photoModified, editFavorite;
    BOOL editing, creating, saving, creatingGroup;
    BOOL editingOnline;
    NSDictionary *editingRow;
    NSUInteger extraEmailCount;
    NSString *deletingSource, *deletingId;
    ContactButton *addWork;
    NSString *notice;
    BOOL noticeIsError, noticeIsPositive;

    // Online accounts state
    LMAccountClient *accountClient;
    BOOL onlineAvailable;
    BOOL onlineSourcesLoaded, choseInitialBook;
    NSArray *onlineSources;
    NSString *sourcesError;
    NSMutableDictionary *sourceTotals;
    NSDictionary *activeOnlineSource;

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

    NSMutableArray *sidebarTargets;
    CGFloat sidebarContentHeight;
    NSRect loadMoreRowRect;
    BOOL hasLoadMoreRow;
    CGFloat onlineCopyEmailY, onlineCopyPhoneY;
}
- (void)installWithController:(id)value;
- (void)chooseRow:(NSInteger)index;
- (void)moveSelection:(NSInteger)delta;
- (void)cancelEdit:(id)sender;
- (void)renderSidebar;
- (CGFloat)contactListWidth;
- (void)sidebarClick:(NSPoint)point;
- (void)renderListInRect:(NSRect)dirty;
- (void)renderCard;
- (void)reloadContacts;
- (void)listClick:(NSPoint)point;
- (void)cancelNewGroup;
- (void)connectMenu:(NSMenu *)menu;
- (void)loadMoreOnlineContacts;
- (NSUInteger)firstVisibleRowForY:(CGFloat)minY;
- (void)clearSearch:(id)sender;
- (void)performOnlineSearch;
- (void)requestOnlineSources;
- (void)switchToOnlineSource:(NSDictionary *)source;
- (void)rebuildRowPositions;
- (void)layoutControls;
- (void)showNotice:(NSString *)message;
- (void)showNotice:(NSString *)message isError:(BOOL)err isPositive:(BOOL)pos;
- (void)closeEditForm;
- (void)beginNew:(id)sender;
@end

@interface ContactSidebar : NSView {
    ContactsSurface *surface;
}
- (id)initWithSurface:(ContactsSurface *)value;
@end

@implementation ContactSidebar
- (id)initWithSurface:(ContactsSurface *)value {
    if ((self = [super initWithFrame:NSZeroRect])) surface = value;
    return self;
}
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty { [surface renderSidebar]; }
- (void)mouseDown:(NSEvent *)event {
    [surface sidebarClick:[self convertPoint:[event locationInWindow] fromView:nil]];
}
@end

@interface ContactCard : NSView
@end

@implementation ContactCard
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    [(ContactsSurface *)[[self enclosingScrollView] superview] renderCard];
}
- (void)mouseDown:(NSEvent *)event {
    [[[self enclosingScrollView] superview] mouseDown:event];
}
@end

@interface ContactList : NSView {
    ContactsSurface *surface;
}
- (id)initWithSurface:(ContactsSurface *)value;
@end

@implementation ContactList
- (id)initWithSurface:(ContactsSurface *)value {
    if ((self = [super initWithFrame:NSZeroRect])) surface = value;
    return self;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (void)drawRect:(NSRect)dirty { [surface renderListInRect:dirty]; }
- (void)mouseDown:(NSEvent *)event {
    [[self window] makeFirstResponder:self];
    [surface listClick:[self convertPoint:[event locationInWindow] fromView:nil]];
}
- (void)keyDown:(NSEvent *)event {
    NSString *chars = [event charactersIgnoringModifiers];
    if ([chars length]) {
        unichar key = [chars characterAtIndex:0];
        if (key == NSDownArrowFunctionKey || key == NSUpArrowFunctionKey) {
            [surface moveSelection:key == NSDownArrowFunctionKey ? 1 : -1];
            return;
        }
        if (key == NSPageDownFunctionKey || key == NSPageUpFunctionKey) {
            [surface moveSelection:key == NSPageDownFunctionKey ? 10 : -10];
            return;
        }
        if (key == NSHomeFunctionKey) {
            [surface chooseRow:0];
            return;
        }
    }
    [super keyDown:event];
}
@end

static ContactButton *button(NSView *view, NSString *title, Glyph icon, BOOL iconOnly,
                             BOOL primary, SEL action) {
    ContactButton *control = [[[ContactButton alloc] initWithFrame:NSZeroRect] autorelease];
    [control setTitle:title];
    [control setToolTip:title];
    [control setButtonType:NSMomentaryPushInButton];
    [control setBordered:NO];
    [control setIcon:icon only:iconOnly prominent:primary];
    [control setTarget:view];
    [control setAction:action];
    [view addSubview:control];
    return control;
}

@implementation ContactsSurface
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }

- (BOOL)performKeyEquivalent:(NSEvent *)event {
    NSUInteger mods = [event modifierFlags] & (NSControlKeyMask | NSCommandKeyMask | NSAlternateKeyMask | NSShiftKeyMask);
    // The native Wayland backend reports physical Ctrl as Command.
    if ((mods == NSControlKeyMask || mods == NSCommandKeyMask) &&
        [[[event charactersIgnoringModifiers] lowercaseString] isEqual:@"w"]) {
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
    return jsonBool(activeOnlineSource, @"readonly");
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
            if (editing) { [self cancelEdit:nil]; return; }
            if (creatingGroup) { [self cancelNewGroup]; return; }
            if ([[search stringValue] length]) {
                [self clearSearch:nil];
                return;
            }
        }
        if (key == '/' && !editing && !creatingGroup) {
            [[self window] makeFirstResponder:search];
            return;
        }
    }
    [super keyDown:event];
}

- (void)dealloc {
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [accountClient invalidate];
    [accountClient release];
    accountClient = nil;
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
    [editingRow release];
    [deletingSource release]; [deletingId release];
    [sidebarTargets release];
    [super dealloc];
}

- (void)installWithController:(id)value {
    controller = value;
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

    sidebarView = [[[ContactSidebar alloc] initWithSurface:self] autorelease];
    sidebarScroll = [[[NSScrollView alloc] initWithFrame:NSZeroRect] autorelease];
    [sidebarScroll setBorderType:NSNoBorder];
    [sidebarScroll setHasVerticalScroller:YES];
    [sidebarScroll setHasHorizontalScroller:NO];
    [sidebarScroll setAutohidesScrollers:YES];
    [sidebarScroll setDrawsBackground:NO];
    [[sidebarScroll contentView] setDrawsBackground:NO];
    [sidebarScroll setVerticalLineScroll:28];
    [sidebarScroll setDocumentView:sidebarView];
    [self addSubview:sidebarScroll];

    search = [[[NSSearchField alloc] initWithFrame:NSZeroRect] autorelease];
    [[search cell] setPlaceholderString:@"Search contacts"];
    [search setFont:LMFont(13, NO)];
    NSButtonCell *searchCancel = [[search cell] cancelButtonCell];
    [searchCancel setTarget:self];
    [searchCancel setAction:@selector(clearSearch:)];
    [search setDelegate:(id)self];
    [self addSubview:search];

    list = [[[ContactList alloc] initWithSurface:self] autorelease];
    listScroll = [[[NSScrollView alloc] initWithFrame:NSZeroRect] autorelease];
    [listScroll setBorderType:NSNoBorder];
    [listScroll setHasVerticalScroller:YES];
    [listScroll setHasHorizontalScroller:NO];
    [listScroll setAutohidesScrollers:NO];
    [listScroll setDrawsBackground:NO];
    [listScroll setVerticalLineScroll:51];
    [listScroll setVerticalPageScroll:255];
    [[listScroll contentView] setDrawsBackground:NO];
    [[listScroll contentView] setPostsBoundsChangedNotifications:YES];
    [listScroll setDocumentView:list];
    [self addSubview:listScroll];

    add = button(self, @"New contact", Plus, NO, YES, @selector(beginNew:));
    importButton = button(self, @"Import", ImportIcon, NO, NO, @selector(importVCard:));
    edit = button(self, @"Edit", Pencil, NO, NO, @selector(beginEdit:));
    exportButton = button(self, @"Export vCard", ExportIcon, YES, NO, @selector(exportContact:));
    favoriteButton = button(self, @"Toggle favorite", StarIcon, YES, NO, @selector(toggleFavorite:));
    copyEmail = button(self, @"Copy email address", CopyIcon, YES, NO, @selector(copyEmail:));
    copyPhone = button(self, @"Copy phone number", CopyIcon, YES, NO, @selector(copyPhone:));
    addWork = button(self, @"Add work details", Plus, NO, NO, @selector(addWorkDetails:));
    done = button(self, @"Done", CheckIcon, NO, YES, @selector(commitEdits:));
    cancel = button(self, @"Cancel", CloseIcon, NO, NO, @selector(cancelEdit:));
    deleteButton = button(self, @"Delete", TrashIcon, NO, NO, @selector(deleteSelectedContact:));
    [deleteButton setDestructive:YES];
    photoButton = button(self, @"Photo…", CameraIcon, NO, NO, @selector(choosePhoto:));
    clearPhotoButton = button(self, @"Clear photo", CloseIcon, YES, NO, @selector(clearPhoto:));
    editFavoriteButton = button(self, @"Toggle favorite", StarIcon, YES, NO, @selector(toggleEditFavorite:));
    emptyPrimaryButton = button(self, @"New contact", Plus, NO, YES, @selector(emptyPrimaryAction:));
    emptySecondaryButton = button(self, @"Online Accounts…", SettingsIcon, NO, NO, @selector(openOnlineSettings:));

    cardScroll = [[[NSScrollView alloc] initWithFrame:NSZeroRect] autorelease];
    [cardScroll setBorderType:NSNoBorder];
    [cardScroll setVerticalLineScroll:32];
    card = [[[ContactCard alloc] initWithFrame:NSZeroRect] autorelease];
    [cardScroll setDocumentView:card];
    [self addSubview:cardScroll];
    for (NSView *v in [NSArray arrayWithObjects:edit, exportButton, favoriteButton,
         copyEmail, copyPhone, done, cancel, deleteButton, addWork, photoButton, clearPhotoButton,
         editFavoriteButton, emptyPrimaryButton, emptySecondaryButton, nil])
        [card addSubview:v];

    newGroupButton = button(self, @"New list", Plus, NO, NO, @selector(beginNewGroup:));
    groupField = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
    [[groupField cell] setPlaceholderString:@"List name…"];
    [groupField setFont:LMFont(12.5, NO)];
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

    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(bookChanged:)
                                                 name:ADDatabaseChangedNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(appearanceChanged:)
                                                 name:LMAppearanceDidChangeNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(listBoundsChanged:)
                                                 name:NSViewBoundsDidChangeNotification
                                               object:[listScroll contentView]];
}

- (void)appearanceChanged:(NSNotification *)notification {
    [self setNeedsDisplay:YES];
    [sidebarView setNeedsDisplay:YES];
    [list setNeedsDisplay:YES];
    [card setNeedsDisplay:YES];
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

- (CGFloat)favoritesRowY {
    return 108 + ([groups count] + 1) * 43 + 14;
}

- (BOOL)editHasPhoto {
    if (editingOnline) return NO;
    if (photoModified) return pendingPhotoImage != nil;
    return !creating && personPhoto(selection) != nil;
}

// ---- Online AccountClient requests & replies ----

- (void)openOnlineSettings:(id)sender {
    if (onlineAvailable) {
        [LMAccountClient openSettings];
        ContactLog(@"Online accounts settings opened");
    }
}

- (void)requestOnlineSources {
    if (!onlineAvailable || !accountClient) return;
    NSDictionary *req = [NSDictionary dictionaryWithObject:@"sources" forKey:@"op"];
    [accountClient request:req tag:@"sources"];
}

- (void)fetchOnlineListReset:(BOOL)reset preserveScroll:(BOOL)preserveScroll {
    if (!onlineAvailable || !accountClient || !activeOnlineSource) return;
    NSString *srcId = jsonString(activeOnlineSource, @"source");
    if (![srcId length]) return;
    NSString *query = [[search stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];

    onlinePagingGen++;
    [onlineListSource release]; onlineListSource = [srcId copy];
    [onlineListQuery release]; onlineListQuery = [query copy];

    NSUInteger limit = OnlinePageSize;
    if (preserveScroll) {
        NSUInteger cur = [onlineRows count];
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
    if (![self isOnlineMode]) return;
    [[listScroll contentView] scrollToPoint:NSZeroPoint];
    [selectedOnlineRow release]; selectedOnlineRow = nil;
    [selectedOnlineDetail release]; selectedOnlineDetail = nil;
    [selectedOnlineId release]; selectedOnlineId = nil;
    [self fetchOnlineListReset:YES preserveScroll:NO];
}

- (void)clearSearch:(id)sender {
    // GNUstep keeps an independent field editor while the search has focus.
    // Clearing just the cell leaves the old query visible and editable.
    [[search currentEditor] setString:@""];
    [search setStringValue:@""];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(performOnlineSearch) object:nil];
    if ([self isOnlineMode]) [self performOnlineSearch];
    else {
        [[listScroll contentView] scrollToPoint:NSZeroPoint];
        [self reloadContacts];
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
    if (![self isOnlineMode] || editing || ![[self window] isVisible] || [[self window] isMiniaturized]) return;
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
    if (![self isOnlineMode] || editing || ![[self window] isVisible] || [[self window] isMiniaturized]) return;
    NSString *source = jsonString(activeOnlineSource, @"source");
    if ([source length])
        [accountClient request:[NSDictionary dictionaryWithObjectsAndKeys:
            @"sync", @"op", source, @"source", nil] tag:@"sync"];
    [self scheduleCardCheck];
}

- (void)checkSelectedBook {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(syncSelectedBook) object:nil];
    if (![self isOnlineMode] || editing) return;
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
    NSString *err = jsonString(reply, @"error");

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
                if (!activeOnlineSource && !editing && !creatingGroup && !group && !favoritesOnly &&
                    ![[book people] count] && ![[search stringValue] length]) {
                    [self switchToOnlineSource:[onlineSources objectAtIndex:0]];
                }
            }
            if (activeOnlineSource) {
                NSString *curId = jsonString(activeOnlineSource, @"source");
                NSDictionary *matched = nil;
                for (NSDictionary *s in onlineSources) {
                    if ([jsonString(s, @"source") isEqualToString:curId]) {
                        matched = s;
                        break;
                    }
                }
                if (matched) {
                    if (![matched objectForKey:@"workFields"] && [activeOnlineSource objectForKey:@"workFields"])
                        [(NSMutableDictionary *)matched setObject:[activeOnlineSource objectForKey:@"workFields"] forKey:@"workFields"];
                    [activeOnlineSource release];
                    activeOnlineSource = [matched retain];
                } else {
                    if (editing) [self closeEditForm];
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
        [self layoutControls];
        return;
    }

    if ([tag isEqualToString:@"list"]) {
        if (![self isOnlineMode]) return;
        if (![jsonString(activeOnlineSource, @"source") isEqualToString:onlineListSource ?: @""]) return;
        onlineLoading = NO;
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
            if ([rid length] && [onlineRowIds containsObject:rid]) continue;
            if ([rid length]) [onlineRowIds addObject:rid];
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

        // Preserve selection by ID if present, otherwise select first row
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
        if (![self isOnlineMode] || pendingMoreGen != onlinePagingGen) return;
        onlineLoadingMore = NO;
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
            if ([rid length] && [onlineRowIds containsObject:rid]) continue;
            if ([rid length]) [onlineRowIds addObject:rid];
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
        if (![rid length] || ![rid isEqualToString:selectedOnlineId ?: @""]) return;
        [selectedOnlineDetail release];
        selectedOnlineDetail = [rawRow retain];
        // Update matching row in list cache as well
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
        NSString *act = [[pendingWriteAction copy] autorelease];
        [pendingWriteAction release]; pendingWriteAction = nil;
        BOOL sameBook = [deletingSource isEqual:jsonString(activeOnlineSource, @"source")];
        BOOL sameCard = sameBook && [deletingId isEqual:selectedOnlineId];
        [deletingSource release]; deletingSource = nil;
        [deletingId release]; deletingId = nil;
        if ([err isEqual:@"Change cancelled."] || ([act isEqual:@"delete"] && !sameBook)) {
            [self showNotice:nil];
            [self layoutControls];
            return;
        }
        if ([err length]) {
            [self showNotice:err isError:YES isPositive:NO];
            [self layoutControls];
            ContactLog(@"Online contact write failed (%@): %@", act ?: @"", err);
            return;
        }
        NSString *status = jsonString(reply, @"status");
        if (![status length]) status = @"Change accepted";
        if (editing && editingOnline) {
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
    return MIN(284, MAX(180, NSWidth([self bounds]) - 660));
}

- (void)rebuildSidebarLayout {
    [sidebarTargets removeAllObjects];
    CGFloat docY = 44; // window y=108
    for (NSUInteger index = 0; index <= [groups count]; index++) {
        ADGroup *item = index ? [groups objectAtIndex:index - 1] : nil;
        NSRect r = NSMakeRect(10, docY + index * 43, SidebarWidth - 20, 37);
        NSMutableDictionary *entry = [NSMutableDictionary dictionaryWithObjectsAndKeys:
            [NSValue valueWithRect:r], @"rect",
            @"local", @"kind",
            nil];
        if (item) [entry setObject:item forKey:@"group"];
        [sidebarTargets addObject:entry];
    }

    CGFloat favDocY = [self favoritesRowY] - SidebarHeaderHeight;
    [sidebarTargets addObject:[NSDictionary dictionaryWithObjectsAndKeys:
        [NSValue valueWithRect:NSMakeRect(10, favDocY, SidebarWidth - 20, 37)], @"rect",
        @"favorites", @"kind",
        nil]];

    CGFloat bottomY = favDocY + 46;

    if (onlineAvailable) {
        CGFloat headerY = favDocY + 58;
        // Small settings trigger on the right of "Online accounts"
        [sidebarTargets addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            [NSValue valueWithRect:NSMakeRect(SidebarWidth - 35, headerY - 4, 24, 24)], @"rect",
            @"settings", @"kind",
            nil]];

        CGFloat y = headerY + 26;
        if (!onlineSourcesLoaded) {
            y += 32;
        } else if ([sourcesError length]) {
            // Card with Retry and Settings buttons
            [sidebarTargets addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                [NSValue valueWithRect:NSMakeRect(20, y + 58, 72, 26)], @"rect",
                @"retry-sources", @"kind",
                nil]];
            [sidebarTargets addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                [NSValue valueWithRect:NSMakeRect(98, y + 58, 82, 26)], @"rect",
                @"settings", @"kind",
                nil]];
            y += 98;
        } else if (![onlineSources count]) {
            [sidebarTargets addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                [NSValue valueWithRect:NSMakeRect(20, y + 60, SidebarWidth - 40, 27)], @"rect",
                @"settings", @"kind",
                nil]];
            y += 102;
        } else {
            // Group sources by account in order of appearance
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
                y += 22; // account email subheader
                for (NSDictionary *src in [byAccount objectForKey:acct]) {
                    NSRect r = NSMakeRect(10, y, SidebarWidth - 20, 37);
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

// ---- Card height & layout ----

- (CGFloat)onlineCardRequiredHeightForWidth:(CGFloat)cw {
    CGFloat contentW = MAX(180, cw - 80);
    if (editing && editingOnline) return MAX(610, 220 + 53 * [fields count]);
    NSDictionary *row = [self currentOnlineContact];
    if (!row) return 480;
    CGFloat y = 240;
    NSArray *emails = onlineRowEmails(row);
    y += 46 + (MAX((NSUInteger)1, [emails count]) - 1) * 26;
    y += 22;
    NSArray *phones = onlineRowPhones(row);
    y += 46 + (MAX((NSUInteger)1, [phones count]) - 1) * 26;
    y += 22;
    NSString *notes = jsonString(row, @"notes");
    if ([notes length]) {
        CGFloat nh = measureWrappedHeight(notes, contentW, 14, NO, 12);
        y += 24 + nh + 28;
    } else if (![emails count] && ![phones count]) {
        NSString *detailText = jsonString(row, @"detail");
        if ([detailText length] && ![detailText isEqualToString:onlineRowTitle(row)]) {
            CGFloat dh = measureWrappedHeight(detailText, contentW, 13.5, NO, 10);
            y += 24 + dh + 28;
        }
    }
    // Account section + notice room
    y += 88;
    return y - ToolbarHeight + 36;
}

- (void)layoutControls {
    CGFloat width = NSWidth([self bounds]), height = NSHeight([self bounds]);
    CGFloat detail = SidebarWidth + [self contactListWidth];

    [self rebuildSidebarLayout];
    CGFloat sidebarAvail = MAX(1, height - SidebarHeaderHeight - SidebarFooterHeight);
    [sidebarScroll setFrame:NSMakeRect(0, SidebarHeaderHeight, SidebarWidth, sidebarAvail)];
    [sidebarScroll setHasVerticalScroller:sidebarContentHeight > sidebarAvail];
    [sidebarView setFrameSize:NSMakeSize(NSWidth([[sidebarScroll contentView] bounds]),
        MAX(sidebarAvail, sidebarContentHeight))];

    // Use Lumen's standard centered field metrics for both the cell and editor.
    [search setFrame:NSMakeRect(SidebarWidth+15, (ToolbarHeight-32)/2, [self contactListWidth]-30, 32)];
    if ([self isOnlineMode]) {
        NSString *bname = jsonString(activeOnlineSource, @"name");
        [[search cell] setPlaceholderString:[bname length] ?
            [NSString stringWithFormat:@"Search %@…", bname] : @"Search online book…"];
    } else {
        [[search cell] setPlaceholderString:@"Search contacts"];
    }

    [listScroll setFrame:NSMakeRect(SidebarWidth+1, 118, [self contactListWidth]-1, MAX(1,height-118))];
    CGFloat listDocH = [self listDocumentHeight];
    [listScroll setHasVerticalScroller:listDocH > height-118];
    [list setFrameSize:NSMakeSize(NSWidth([[listScroll contentView] bounds]),
        MAX(NSHeight([[listScroll contentView] bounds]), listDocH))];

    [add setFrame:NSMakeRect(width-145, 16, 121, 31)];
    [importButton setFrame:NSMakeRect(width-243, 16, 90, 31)];

    CGFloat available = MAX(1, height-ToolbarHeight);
    CGFloat minCardH = 650 - ToolbarHeight;
    if ([self isOnlineMode]) minCardH = MAX(minCardH, [self onlineCardRequiredHeightForWidth:MAX(1, width - detail - 1)]);
    CGFloat ch = MAX(minCardH, available);
    [cardScroll setFrame:NSMakeRect(detail+1, ToolbarHeight, MAX(1,width-detail-1), available)];
    [cardScroll setHasVerticalScroller:ch > available];
    CGFloat cw = [cardScroll contentSize].width;
    [card setFrameSize:NSMakeSize(cw,ch)];

    [edit setFrame:NSMakeRect(cw-115, 89-ToolbarHeight, 75, 30)];
    BOOL editVisible = [self isOnlineMode]
        ? (!editing && [self currentOnlineContact] && [self onlineContactCanEdit:[self currentOnlineContact]])
        : (!editing && selection && ![selection readOnly]);
    [exportButton setFrame:NSMakeRect(editVisible ? cw-155 : cw-72, 89-ToolbarHeight, 32, 30)];
    [favoriteButton setFrame:NSMakeRect(cw-195, 89-ToolbarHeight, 32, 30)];

    // Position copy buttons dynamically for online multi-value cards, exact for local
    if ([self isOnlineMode]) {
        NSDictionary *row = [self currentOnlineContact];
        NSArray *emails = onlineRowEmails(row);
        onlineCopyEmailY = 244;
        CGFloat emailExtra = (MAX((NSUInteger)1, [emails count]) - 1) * 26;
        onlineCopyPhoneY = 311 + emailExtra;
        [copyEmail setFrame:NSMakeRect(cw-72, onlineCopyEmailY-ToolbarHeight, 31, 29)];
        [copyPhone setFrame:NSMakeRect(cw-72, onlineCopyPhoneY-ToolbarHeight, 31, 29)];
    } else {
        [copyEmail setFrame:NSMakeRect(cw-72, 244-ToolbarHeight, 31, 29)];
        [copyPhone setFrame:NSMakeRect(cw-72, 311-ToolbarHeight, 31, 29)];
    }

    BOOL compactCard = cw < 402;
    [cancel setFrame:NSMakeRect(compactCard ? 14 : 40, ch-66, compactCard ? 75 : 92, 32)];
    BOOL onCard = [self isOnlineMode] && !editing;
    [deleteButton setIcon:TrashIcon only:onCard prominent:NO];
    [deleteButton setToolTip:@"Delete contact…"];
    [deleteButton setFrame:onCard ? NSMakeRect(cw-195, 89-ToolbarHeight, 32, 30) : NSMakeRect(compactCard ? 97 : 142, ch-66, 86, 32)];
    CGFloat doneW = editingOnline ? 116 : 86;
    [done setFrame:NSMakeRect(cw-(compactCard ? 14 : 40)-doneW, ch-66, doneW, 32)];
    BOOL committing = onlineWriting && ![pendingWriteAction isEqual:@"delete"];
    NSString *action = creating ? @"Create" : @"Save";
    [done setTitle:editingOnline ? (committing ? @"Saving…" : action) : @"Done"];
    [done setToolTip:editingOnline && creating ? @"Create contact" : @"Save changes"];
    [cancel setEnabled:!editingOnline || !onlineWriting];
    [addWork setHidden:!editingOnline || [fields count] != 4 + extraEmailCount || !jsonBool(activeOnlineSource, @"workFields")];
    [addWork setFrame:NSMakeRect(40, 378 + 53 * extraEmailCount - ToolbarHeight, MIN(174, cw - 80), 32)];
    [addWork setEnabled:!onlineWriting];
    if (editingOnline) {
        for (NSTextField *field in fields)
            if ([field isEditable] == onlineWriting) [field setEditable:!onlineWriting];
    }

    BOOL hasPhoto = [self editHasPhoto];
    if (hasPhoto) {
        [clearPhotoButton setFrame:NSMakeRect(cw-72, 89-ToolbarHeight, 32, 30)];
        [photoButton setFrame:NSMakeRect(cw-170, 89-ToolbarHeight, 92, 30)];
        [editFavoriteButton setFrame:NSMakeRect(cw-210, 89-ToolbarHeight, 32, 30)];
    } else {
        [photoButton setFrame:NSMakeRect(cw-132, 89-ToolbarHeight, 92, 30)];
        [editFavoriteButton setFrame:NSMakeRect(cw-172, 89-ToolbarHeight, 32, 30)];
    }
    [newGroupButton setFrame:NSMakeRect(14, height-44, SidebarWidth-28, 30)];
    [groupField setFrame:NSMakeRect(14, height-44, SidebarWidth-28, 29)];

    BOOL online = [self isOnlineMode];
    BOOL canCreateOnline = online && ![self onlineSourceIsReadOnly];
    [add setEnabled:!editing && !onlineWriting && (!online || canCreateOnline)];
    [add setToolTip:online && !canCreateOnline ? @"This online address book is read-only" : @"New contact"];
    [importButton setEnabled:!editing && !online];
    [importButton setToolTip:online ? @"Switch to Local address book to import vCards" : @"Import"];

    if (online) {
        NSDictionary *cur = [self currentOnlineContact];
        BOOL canEdit = [self onlineContactCanEdit:cur];
        BOOL hasEmail = [onlineRowEmails(cur) count] > 0;
        BOOL hasPhone = [onlineRowPhones(cur) count] > 0;
        [edit setHidden:editing || !cur || !canEdit];
        [exportButton setHidden:editing || !cur];
        [favoriteButton setHidden:YES];
        [copyEmail setHidden:editing || !cur || !hasEmail];
        [copyPhone setHidden:editing || !cur || !hasPhone];
        [cancel setHidden:!editing];
        [done setHidden:!editing];
        [done setEnabled:!onlineWriting && ![self onlineSourceIsReadOnly]];
        [deleteButton setHidden:creating || !cur || !canEdit];
        [edit setEnabled:!onlineWriting];
        [deleteButton setEnabled:!onlineWriting];
        [photoButton setHidden:YES];
        [clearPhotoButton setHidden:YES];
        [editFavoriteButton setHidden:YES];

        // Configure empty/error state buttons on the card
        BOOL showEmptyState = !editing && !cur && !onlineLoading;
        if (showEmptyState) {
            CGFloat btnY = 266 - ToolbarHeight;
            if ([onlineError length]) {
                [emptyPrimaryButton setTitle:@"Retry"];
                [emptyPrimaryButton setIcon:RefreshIcon only:NO prominent:YES];
                [emptyPrimaryButton setFrame:NSMakeRect(40, btnY, 94, 32)];
                [emptyPrimaryButton setHidden:NO];
                [emptySecondaryButton setTitle:@"Online Accounts…"];
                [emptySecondaryButton setIcon:SettingsIcon only:NO prominent:NO];
                [emptySecondaryButton setFrame:NSMakeRect(144, btnY, 174, 32)];
                [emptySecondaryButton setHidden:NO];
            } else if ([[search stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].length > 0) {
                [emptyPrimaryButton setTitle:@"Clear search"];
                [emptyPrimaryButton setIcon:CloseIcon only:NO prominent:YES];
                [emptyPrimaryButton setFrame:NSMakeRect(40, btnY, 126, 32)];
                [emptyPrimaryButton setHidden:NO];
                [emptySecondaryButton setHidden:YES];
            } else {
                if (canCreateOnline) {
                    [emptyPrimaryButton setTitle:@"New contact"];
                    [emptyPrimaryButton setIcon:Plus only:NO prominent:YES];
                    [emptyPrimaryButton setFrame:NSMakeRect(40, btnY, 124, 32)];
                    [emptyPrimaryButton setHidden:NO];
                    [emptySecondaryButton setTitle:@"Online Accounts…"];
                    [emptySecondaryButton setIcon:SettingsIcon only:NO prominent:NO];
                    [emptySecondaryButton setFrame:NSMakeRect(174, btnY, 174, 32)];
                    [emptySecondaryButton setHidden:NO];
                } else {
                    [emptyPrimaryButton setHidden:YES];
                    [emptySecondaryButton setTitle:@"Online Accounts…"];
                    [emptySecondaryButton setIcon:SettingsIcon only:NO prominent:NO];
                    [emptySecondaryButton setFrame:NSMakeRect(40, btnY, 174, 32)];
                    [emptySecondaryButton setHidden:NO];
                }
            }
        } else {
            [emptyPrimaryButton setHidden:YES];
            [emptySecondaryButton setHidden:YES];
        }
    } else {
        BOOL fav = isFavorite(selection);
        [favoriteButton setIcon:fav ? StarFilledIcon : StarIcon only:YES prominent:NO];
        [favoriteButton setWarmActive:fav];
        [editFavoriteButton setIcon:editFavorite ? StarFilledIcon : StarIcon only:YES prominent:NO];
        [editFavoriteButton setWarmActive:editFavorite];

        [edit setHidden:editing || !selection || [selection readOnly]];
        [exportButton setHidden:editing || !selection];
        [favoriteButton setHidden:editing || !selection || [selection readOnly]];
        [copyEmail setHidden:editing || ![primaryText(selection, ADEmailProperty) length]];
        [copyPhone setHidden:editing || ![primaryText(selection, ADPhoneProperty) length]];
        [cancel setHidden:!editing];
        [done setHidden:!editing];
        [done setEnabled:YES];
        [deleteButton setHidden:!editing || creating || !selection || [selection readOnly]];
        [deleteButton setEnabled:YES];
        [photoButton setHidden:!editing];
        [clearPhotoButton setHidden:!editing || !hasPhoto];
        [editFavoriteButton setHidden:!editing];
        [emptyPrimaryButton setHidden:YES];
        [emptySecondaryButton setHidden:YES];
    }

    [newGroupButton setHidden:editing || creatingGroup];
    [groupField setHidden:editing || !creatingGroup];

    CGFloat fieldTop = editingOnline ? (166 - ToolbarHeight) : (146 - ToolbarHeight);
    for (NSUInteger i = 0; i < [fields count]; i++)
        [[fields objectAtIndex:i] setFrame:NSMakeRect(151, fieldTop + i*53, cw-191, 30)];

    [self setNeedsDisplay:YES];
    [sidebarView setNeedsDisplay:YES];
    [list setNeedsDisplay:YES];
    [card setNeedsDisplay:YES];
}

- (void)resizeSubviewsWithOldSize:(NSSize)oldSize {
    [super resizeSubviewsWithOldSize:oldSize];
    if (list) [self layoutControls];
}

- (void)reloadContacts {
    if (editing) return;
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
    NSString *query = [[search stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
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
    [controller selectPerson:selection];
    [[[self window] contentView] setNeedsDisplay:YES];
    [[self window] setTitle:@"Contacts"];
    [self layoutControls];
    ContactLog(@"Contacts view: %lu visible", (unsigned long)[visible count]);
}

- (void)controlTextDidChange:(NSNotification *)notification {
    if ([notification object] == search) {
        if ([self isOnlineMode]) {
            [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(performOnlineSearch) object:nil];
            NSString *text = [[search currentEditor] string] ?: [search stringValue];
            NSString *q = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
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
    CGFloat width = NSWidth([list bounds]);
    LMPalette pal = LMPaletteCurrent();
    LMFill(dirty, 0xffffff, 0);

    if ([self isOnlineMode]) {
        if (onlineLoading && ![onlineRows count]) {
            LMLabel(@"Loading contacts…", 19, 18, width - 38, 13.5, NO, muted);
            return;
        }
        if ([onlineError length] && ![onlineRows count]) {
            LMLabel(@"Unable to load contacts", 19, 18, width - 38, 13.5, YES, danger);
            drawWrappedLabel(onlineError, 19, 40, width - 38, 12, NO, muted, 3);
            return;
        }
        NSUInteger count = [onlineRows count];
        if (!count) {
            NSString *q = [[search stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            NSString *empty = [q length] ? [NSString stringWithFormat:@"No matches for “%@”", q] : @"No contacts in this book";
            LMLabel(empty, 19, 18, width - 38, 13.5, NO, muted);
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
                LMLabel(initial, 19, y - 20, 165, 11, YES, muted);
            }
            NSString *rid = jsonString(row, @"id");
            BOOL isSelected = [rid length] && [rid isEqualToString:selectedOnlineId ?: @""];
            if (isSelected) LMFill(NSMakeRect(9, y, width - 18, 47), 0xeaf2ff, 7);
            NSString *name = onlineRowTitle(row);
            drawAvatarWithName(name, nil, 17, y + 8, 31);
            int nameHex = isSelected ? (pal.dark ? 0xffffff : 0x1d5fb8) : ink;
            int subHex = (isSelected && pal.dark) ? 0xd8e2f3 : muted;
            LMLabel(name, 58, y + 7, width - 70, 14, YES, nameHex);
            LMLabel(onlineRowSubtitle(row), 58, y + 26, width - 70, 11.5, NO, subHex);
        }

        if (hasLoadMoreRow && NSIntersectsRect(dirty, NSInsetRect(loadMoreRowRect, -4, -4))) {
            NSRect r = NSMakeRect(12, loadMoreRowRect.origin.y, width - 24, 34);
            if (onlineLoadingMore) {
                LMFill(r, 0xf1f4f9, 8);
                LMLabel(@"Loading more contacts…", 26, r.origin.y + 8, NSWidth(r) - 28, 12, NO, muted);
            } else if (onlineMore) {
                LMFill(r, 0xdde6f5, 8);
                LMFill(NSInsetRect(r, 1, 1), 0xf4f8ff, 7);
                NSString *moreText = onlineTotal >= 0
                    ? [NSString stringWithFormat:@"Load more (%@ of %@)", formatNumber((NSInteger)count), formatNumber(onlineTotal)]
                    : [NSString stringWithFormat:@"Load more (%@ loaded)", formatNumber((NSInteger)count)];
                LMLabel(moreText, 24, r.origin.y + 8, NSWidth(r) - 24, 12, YES, blue);
            } else if (count > 1) {
                NSString *endText = [onlineListQuery length]
                    ? [NSString stringWithFormat:@"End of %@ matches", formatNumber((NSInteger)count)]
                    : [NSString stringWithFormat:@"All %@ contacts loaded", formatNumber((NSInteger)count)];
                LMLabel(endText, 19, r.origin.y + 8, width - 38, 11.5, NO, muted);
            }
        }
        return;
    }

    // Local contacts (also viewport-culled for speed)
    NSUInteger count = [visible count];
    if (!count) {
        NSString *empty = [search stringValue].length ? @"No matching contacts" :
                          favoritesOnly ? @"No favorite contacts" : @"No contacts";
        LMLabel(empty, 19, 16, width-38, 14, NO, muted);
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
            LMLabel(initial, 19, y-20, 165, 11, YES, muted);
        }
        BOOL isSelected = (person == selection);
        if (isSelected) LMFill(NSMakeRect(9,y,width-18,47), 0xeaf2ff, 7);
        avatar(person, 17, y+8, 31);
        BOOL fav = isFavorite(person);
        int nameHex = isSelected ? (pal.dark ? 0xffffff : 0x1d5fb8) : ink;
        int subHex = (isSelected && pal.dark) ? 0xd8e2f3 : muted;
        LMLabel(name, 58, y+7, width-(fav ? 92 : 70), 14, YES, nameHex);
        if (fav) drawStarPath(width-26, y+16, 5.2, 2.3, amber, YES);
        NSString *subtitle = property(person, ADOrganizationProperty);
        LMLabel(subtitle, 58, y+26, width-70, 11.5, NO, subHex);
    }
}

- (void)chooseRow:(NSInteger)index {
    if (editing) return;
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
    [controller selectPerson:selection];
    [list scrollRectToVisible:NSMakeRect(0,[[rowPositions objectAtIndex:index] doubleValue]-20,1,70)];
    [self layoutControls];
    [card scrollPoint:NSZeroPoint];
    ContactLog(@"Contact selected: %@", personName(selection));
}

- (void)moveSelection:(NSInteger)delta {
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
            [self chooseRow:(NSInteger)i];
            return;
        }
    }
}

// ---- Sidebar Rendering & Interaction ----

- (void)renderSidebar {
    CGFloat w = NSWidth([sidebarView bounds]), h = NSHeight([sidebarView bounds]);
    LMFill(NSMakeRect(0, 0, w, h), 0xf1f4f9, 0);
    LMPalette pal = LMPaletteCurrent();

    LMLabel(@"Local address book", 19, 19, 160, 11.5, YES, muted);
    for (NSUInteger index = 0; index <= [groups count]; index++) {
        ADGroup *item = index ? [groups objectAtIndex:index-1] : nil;
        CGFloat y = 44 + index * 43;
        NSString *name = item ? property(item, ADGroupNameProperty) : @"All Contacts";
        BOOL active = ![self isOnlineMode] && !favoritesOnly && (item == group);
        if (active) LMFill(NSMakeRect(10, y, SidebarWidth-20, 37), 0xdfeaff, 8);
        glyph(!item ? Book : [name isEqual:@"Family"] ? PersonIcon : [name isEqual:@"Friends"] ? Heart : Group,
              19, y+9, active ? (pal.dark ? 0xffffff : blue) : 0x65758a);
        LMLabel(name, 47, y+10, 119, 13, active, active ? (pal.dark ? 0xffffff : 0x194e99) : 0x354256);
        NSUInteger count = item ? [[item members] count] : [[book people] count];
        NSString *number = [NSString stringWithFormat:@"%lu",(unsigned long)count];
        LMLabel(number, SidebarWidth-41, y+10, 24, 12, NO, active ? (pal.dark ? 0xd8e2f3 : 0x3561a2) : 0x687589);
    }

    // Favorites filter section cleanly placed below groups
    CGFloat favY = [self favoritesRowY] - SidebarHeaderHeight;
    LMFill(NSMakeRect(16, favY-9, SidebarWidth-32, 1), 0xdfe4ec, 0);
    BOOL favActive = ![self isOnlineMode] && favoritesOnly;
    if (favActive) LMFill(NSMakeRect(10, favY, SidebarWidth-20, 37), 0xdfeaff, 8);
    glyph(favActive ? StarFilledIcon : StarIcon, 19, favY+9, favActive ? amber : 0x65758a);
    LMLabel(@"Favorites", 47, favY+10, 119, 13, favActive, favActive ? (pal.dark ? 0xffffff : 0x194e99) : 0x354256);
    LMLabel([NSString stringWithFormat:@"%lu", (unsigned long)[self favoriteCount]],
            SidebarWidth-41, favY+10, 24, 12, NO, favActive ? (pal.dark ? 0xd8e2f3 : 0x3561a2) : 0x687589);

    if (!onlineAvailable) return;

    // Online accounts section below Favorites
    CGFloat headerY = favY + 58;
    LMFill(NSMakeRect(16, favY + 47, SidebarWidth-32, 1), 0xdfe4ec, 0);
    LMLabel(@"Online accounts", 19, headerY, 136, 11.5, YES, muted);
    glyph(SettingsIcon, SidebarWidth - 32, headerY - 2, muted);

    CGFloat y = headerY + 26;
    if (!onlineSourcesLoaded) {
        LMLabel(@"Loading books…", 19, y + 4, SidebarWidth - 38, 12, NO, muted);
        return;
    }

    if ([sourcesError length]) {
        NSRect box = NSMakeRect(12, y, SidebarWidth - 24, 92);
        LMFill(box, 0xdce2ec, 9);
        LMFill(NSInsetRect(box, 1, 1), 0xffffff, 8);
        LMLabel(@"Accounts unavailable", 20, y + 9, NSWidth(box) - 16, 12, YES, ink);
        drawWrappedLabel(@"Check Online Accounts in Settings.", 20, y + 27, NSWidth(box) - 16, 10.5, NO, muted, 2);
        LMFill(NSMakeRect(20, y + 58, 72, 26), 0xdfe5ef, 6);
        LMFill(NSMakeRect(21, y + 59, 70, 24), 0xf6f8fb, 5);
        LMLabel(@"Retry", 39, y + 63, 44, 11.5, YES, 0x354256);
        LMFill(NSMakeRect(98, y + 58, 82, 26), 0x2375ee, 6);
        LMLabel(@"Settings", 114, y + 63, 56, 11.5, YES, 0xffffff);
        return;
    }

    if (![onlineSources count]) {
        NSRect box = NSMakeRect(12, y, SidebarWidth - 24, 96);
        LMFill(box, 0xdce2ec, 9);
        LMFill(NSInsetRect(box, 1, 1), 0xffffff, 8);
        LMLabel(@"No online books", 20, y + 10, NSWidth(box) - 16, 12, YES, ink);
        drawWrappedLabel(@"Connect an account to browse synced contacts.", 20, y + 28, NSWidth(box) - 16, 10.5, NO, muted, 2);
        NSRect btnR = NSMakeRect(20, y + 60, SidebarWidth - 40, 27);
        LMFill(btnR, 0x2375ee, 6);
        NSString *btnTitle = @"Online Accounts…";
        NSDictionary *btnAttrs = [NSDictionary dictionaryWithObject:LMFont(11.5, YES) forKey:NSFontAttributeName];
        CGFloat tw = [btnTitle sizeWithAttributes:btnAttrs].width;
        CGFloat tx = btnR.origin.x + MAX(6, floor((NSWidth(btnR) - tw) / 2.0));
        LMLabel(btnTitle, tx, btnR.origin.y + 5.5, NSWidth(btnR) - 12, 11.5, YES, 0xffffff);
        return;
    }

    // Group sources by account preserving server order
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

    int dotPalette[] = {0x2375ee, 0x2a8f6f, 0x8b5cf6, 0xd97706, 0xdb2777};
    NSString *activeId = activeOnlineSource ? jsonString(activeOnlineSource, @"source") : nil;

    for (NSUInteger a = 0; a < [accountOrder count]; a++) {
        NSString *acct = [accountOrder objectAtIndex:a];
        if (a > 0) y += 6;
        int dotColor = dotPalette[[acct hash] % 5];
        LMFill(NSMakeRect(19, y + 6, 7, 7), dotColor, 3.5);
        LMLabel(acct, 31, y + 2, SidebarWidth - 44, 10.5, YES, muted);
        y += 22;

        for (NSDictionary *src in [byAccount objectForKey:acct]) {
            NSString *sid = jsonString(src, @"source");
            NSString *sname = jsonString(src, @"name");
            if (![sname length]) sname = @"Address Book";
            BOOL ro = jsonBool(src, @"readonly");
            BOOL warn = isWarningStatus(jsonString(src, @"status"));
            BOOL active = activeId && [sid isEqualToString:activeId];

            if (active) LMFill(NSMakeRect(10, y, SidebarWidth - 20, 37), 0xdfeaff, 8);
            glyph(CloudIcon, 19, y + 9, active ? (pal.dark ? 0xffffff : blue) : 0x65758a);

            NSNumber *knownTotal = [sourceTotals objectForKey:sid];
            NSString *badge = knownTotal ? formatCompactNumber([knownTotal integerValue]) : @"";
            CGFloat rightReserve = 16;
            if ([badge length]) {
                NSDictionary *bAttrs = [NSDictionary dictionaryWithObject:LMFont(11.5, NO) forKey:NSFontAttributeName];
                CGFloat bw = ceil([badge sizeWithAttributes:bAttrs].width);
                CGFloat bx = SidebarWidth - 18 - bw;
                LMLabel(badge, bx, y + 10, bw + 4, 11.5, NO,
                        active ? (pal.dark ? 0xd8e2f3 : 0x3561a2) : 0x687589);
                rightReserve = (SidebarWidth - bx) + 8;
            } else if (ro) {
                glyph(LockIcon, SidebarWidth - 34, y + 9, active ? (pal.dark ? 0xd8e2f3 : 0x3561a2) : 0x8a96a8);
                rightReserve += 24;
            }
            if (warn) {
                LMFill(NSMakeRect(SidebarWidth - rightReserve - 8, y + 15, 6, 6), amber, 3);
                rightReserve += 12;
            }
            LMLabel(sname, 47, y + 10, SidebarWidth - 47 - rightReserve, 13, active,
                    active ? (pal.dark ? 0xffffff : 0x194e99) : 0x354256);
            y += 41;
        }
    }
}

- (void)switchToLocalGroup:(ADGroup *)targetGroup favorites:(BOOL)favs {
    if (editing) return;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(performOnlineSearch) object:nil];
    [activeOnlineSource release]; activeOnlineSource = nil;
    [onlineRows removeAllObjects];
    [onlineRowIds removeAllObjects];
    [selectedOnlineRow release]; selectedOnlineRow = nil;
    [selectedOnlineDetail release]; selectedOnlineDetail = nil;
    [selectedOnlineId release]; selectedOnlineId = nil;
    [onlineError release]; onlineError = nil;
    onlineLoading = NO; onlineLoadingMore = NO;
    [notice release]; notice = nil;
    noticeIsError = NO; noticeIsPositive = NO;

    favoritesOnly = favs;
    group = targetGroup;
    [controller selectGroup:group];
    [search setStringValue:@""];
    selection = nil;
    [[listScroll contentView] scrollToPoint:NSZeroPoint];
    [self reloadContacts];
    if (favs) ContactLog(@"Contact filter: Favorites");
}

- (void)switchToOnlineSource:(NSDictionary *)source {
    if (editing || !source) return;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(performOnlineSearch) object:nil];
    if (creatingGroup) [self cancelNewGroup];

    NSString *newId = jsonString(source, @"source");
    BOOL same = activeOnlineSource && [jsonString(activeOnlineSource, @"source") isEqualToString:newId];
    [activeOnlineSource release];
    activeOnlineSource = [source retain];
    [self checkSelectedBook];
    favoritesOnly = NO;
    group = nil;
    [notice release]; notice = nil;
    noticeIsError = NO; noticeIsPositive = NO;
    if (!same) {
        [search setStringValue:@""];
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
    if (editing) return;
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
    if (![self isOnlineMode]) return;
    if ([onlineError length]) {
        [self fetchOnlineListReset:YES preserveScroll:NO];
        return;
    }
    NSString *q = [[search stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([q length]) {
        [self clearSearch:sender];
        return;
    }
    if (![self onlineSourceIsReadOnly]) {
        [self beginNew:nil];
    }
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint point = [self convertPoint:[event locationInWindow] fromView:nil];
    if (editing) {
        if (editingOnline) return;
        point = [card convertPoint:[event locationInWindow] fromView:nil];
        point.y += ToolbarHeight;
        CGFloat width = NSWidth([card bounds]);
        // Clickable group membership chips in Edit mode (y = 509..535)
        if (point.x >= 151 && point.y >= 507 && point.y <= 537 && [groups count]) {
            CGFloat chipX = 151;
            for (ADGroup *item in groups) {
                NSString *name = property(item, ADGroupNameProperty);
                CGFloat chipW = MIN(132, 26 + [name sizeWithAttributes:
                    [NSDictionary dictionaryWithObject:LMFont(12, YES) forKey:NSFontAttributeName]].width);
                if (chipX + chipW > width - 40) break;
                if (point.x >= chipX && point.x <= chipX + chipW) {
                    NSString *uid = [item uniqueId];
                    if ([editGroupIDs containsObject:uid]) [editGroupIDs removeObject:uid];
                    else [editGroupIDs addObject:uid];
                    [card setNeedsDisplay:YES];
                    return;
                }
                chipX += chipW + 8;
            }
        }
        return;
    }

    if (creatingGroup && (point.x >= SidebarWidth || point.y < NSHeight([self bounds]) - 56))
        [self cancelNewGroup];
}

// ---- Card Drawing (Local & Online) ----

- (void)drawPill:(NSString *)text x:(CGFloat)x y:(CGFloat)y bg:(int)bgHex fg:(int)fgHex border:(int)borderHex outWidth:(CGFloat *)outW {
    NSDictionary *attrs = [NSDictionary dictionaryWithObject:LMFont(11.5, YES) forKey:NSFontAttributeName];
    CGFloat w = MIN(260, 20 + [text sizeWithAttributes:attrs].width);
    NSRect r = NSMakeRect(x, y, w, 23);
    if (borderHex >= 0) {
        LMFill(r, borderHex, 7);
        LMFill(NSInsetRect(r, 1, 1), bgHex, 6);
    } else {
        LMFill(r, bgHex, 7);
    }
    LMLabel(text, x + 10, y + 3.5, w - 18, 11.5, YES, fgHex);
    if (outW) *outW = w;
}

- (void)drawOnlineCardAt:(CGFloat)x width:(CGFloat)width {
    if (editing && editingOnline) {
        LMLabel(creating ? @"New contact" : @"Edit contact", x, 93, width - 80, width < 420 ? 18 : 25, YES, ink);
        NSString *acct = jsonString(activeOnlineSource, @"account");
        NSString *bname = jsonString(activeOnlineSource, @"name");
        NSString *sub = [acct length] ? [NSString stringWithFormat:@"%@ · %@", bname, acct] : bname;
        LMLabel(sub, x, 128, width - 80, 12.5, NO, muted);

        if (!creating) drawAvatarWithName(onlineRowTitle(editingRow), nil, x + width - 44, 88, 42);
        NSString *labels[] = {@"First name", @"Last name", @"Email", @"Mobile", @"Company", @"Job title"};
        for (NSUInteger i = 0; i < [fields count]; i++) {
            NSString *label = i < 3 ? labels[i] : i < 3 + extraEmailCount
                ? [NSString stringWithFormat:@"Email %lu", (unsigned long)i - 1] : labels[i - extraEmailCount];
            LMLabel(label, x, 171 + i * 53, 105, 13, NO, muted);
        }

        if (notice) {
            CGFloat ny = NSHeight([card bounds]) + ToolbarHeight - 106;
            NSRect nr = NSMakeRect(x, ny, width, 30);
            LMFill(nr, noticeIsError ? dangerBorder : 0xcbdcf7, 7);
            LMFill(NSInsetRect(nr, 1, 1), noticeIsError ? dangerFill : 0xf3f7ff, 6);
            LMLabel(notice, x + 12, ny + 6, width - 24, 12.5, YES, noticeIsError ? danger : 0x194e99);
        }
        return;
    }

    if (onlineLoading && ![onlineRows count]) {
        LMFill(NSMakeRect(x, 114, 52, 52), 0xeef3fb, 26);
        glyph(CloudIcon, x + 16.5, 130.5, blue);
        LMLabel(@"Loading contacts…", x, 182, width, 22, YES, ink);
        NSString *acct = jsonString(activeOnlineSource, @"account");
        LMLabel([acct length] ? [NSString stringWithFormat:@"Fetching %@ from %@", jsonString(activeOnlineSource, @"name"), acct]
                              : @"Fetching address book…",
                x, 214, width, 13.5, NO, muted);
        return;
    }

    NSDictionary *row = [self currentOnlineContact];
    if (!row) {
        if ([onlineError length]) {
            LMFill(NSMakeRect(x, 114, 52, 52), dangerFill, 26);
            glyph(InfoIcon, x + 16.5, 130.5, danger);
            LMLabel(@"Could not load contacts", x, 182, width, 22, YES, ink);
            drawWrappedLabel(onlineError, x, 214, width, 13.5, NO, muted, 3);
            return;
        }
        NSString *q = [[search stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if ([q length]) {
            LMFill(NSMakeRect(x, 114, 52, 52), 0xeef3fb, 26);
            glyph(SearchIcon, x + 16.5, 130.5, blue);
            LMLabel(@"No matching contacts", x, 182, width, 22, YES, ink);
            NSString *msg = [NSString stringWithFormat:@"No contacts in %@ match “%@”.",
                jsonString(activeOnlineSource, @"name"), q];
            drawWrappedLabel(msg, x, 214, width, 13.5, NO, muted, 2);
            return;
        }
        LMFill(NSMakeRect(x, 114, 52, 52), 0xeef3fb, 26);
        glyph(Book, x + 16.5, 130.5, blue);
        LMLabel(@"This address book is empty", x, 182, width, 22, YES, ink);
        NSString *acct = jsonString(activeOnlineSource, @"account");
        NSString *msg = [self onlineSourceIsReadOnly]
            ? ([acct length] ? [NSString stringWithFormat:@"Synced contacts from %@ will appear here.", acct]
                             : @"Synced contacts will appear here.")
            : @"Add a contact here or check Online Accounts in Settings.";
        drawWrappedLabel(msg, x, 214, width, 13.5, NO, muted, 2);
        return;
    }

    NSString *title = onlineRowTitle(row);
    drawAvatarWithName(title, nil, x, 101, 80);
    BOOL stack = width < 490;
    LMLabel(title, x + 99, stack ? 118 : 104, stack ? width - 100 : width - 280, width < 340 ? 20 : 26, YES, ink);

    NSString *job = jsonString(row, @"job");
    NSString *company = jsonString(row, @"company");
    NSString *line1 = [job length] ? job : company;
    NSString *line2 = ([job length] && [company length] && ![job isEqualToString:company]) ? company : @"";
    if ([line1 length]) LMLabel(line1, x + 100, stack ? 152 : 140, width - 110, 14, NO, muted);
    if ([line2 length]) LMLabel(line2, x + 100, stack ? 171 : 160, width - 110, 13, NO, muted);

    // Subtle source & read-only pills under header
    CGFloat pillY = [line2 length] ? (stack ? 191 : 182) : ([line1 length] ? (stack ? 174 : 166) : (stack ? 154 : 144));
    CGFloat pillX = x + 100;
    CGFloat pw = 0;
    NSString *bookPill = jsonString(activeOnlineSource, @"name");
    if ([bookPill length]) {
        [self drawPill:bookPill x:pillX y:pillY bg:0xeaf2ff fg:0x1d5fb8 border:-1 outWidth:&pw];
        pillX += pw + 8;
    }
    if ([self onlineSourceIsReadOnly] || jsonBool(row, @"restricted")) {
        [self drawPill:@"Read-only" x:pillX y:pillY bg:0xf1f4f9 fg:muted border:0xdce2ec outWidth:&pw];
    }

    LMFill(NSMakeRect(x, 216, width, 1), hair, 0);

    // Emails
    NSArray *emails = onlineRowEmails(row);
    CGFloat y = 240;
    LMLabel([emails count] > 1 ? @"Email addresses" : @"Email", x, y, width, 12, YES, muted);
    if ([emails count]) {
        for (NSUInteger i = 0; i < [emails count]; i++) {
            LMLabel([emails objectAtIndex:i], x, y + 21 + i * 26, width - (i == 0 ? 42 : 0), 15, NO, blue);
        }
        y += 46 + ([emails count] - 1) * 26;
    } else {
        LMLabel(@"—", x, y + 21, width - 42, 15, NO, muted);
        y += 46;
    }
    LMFill(NSMakeRect(x, y, width, 1), hair, 0);
    y += 21;

    // Phones
    NSArray *phones = onlineRowPhones(row);
    LMLabel([phones count] > 1 ? @"Phone numbers" : @"Phone", x, y, width, 12, YES, muted);
    if ([phones count]) {
        for (NSUInteger i = 0; i < [phones count]; i++) {
            LMLabel([phones objectAtIndex:i], x, y + 21 + i * 26, width - (i == 0 ? 42 : 0), 15, NO, ink);
        }
        y += 46 + ([phones count] - 1) * 26;
    } else {
        LMLabel(@"—", x, y + 21, width - 42, 15, NO, muted);
        y += 46;
    }
    LMFill(NSMakeRect(x, y, width, 1), hair, 0);
    y += 21;

    // Notes or fallback detail
    NSString *notes = jsonString(row, @"notes");
    if ([notes length]) {
        LMLabel(@"Notes", x, y, width, 12, YES, muted);
        CGFloat nh = drawWrappedLabel(notes, x, y + 22, width, 14, NO, ink, 12);
        y += 22 + nh + 14;
        LMFill(NSMakeRect(x, y, width, 1), hair, 0);
        y += 21;
    } else if (![emails count] && ![phones count]) {
        NSString *detailText = jsonString(row, @"detail");
        if ([detailText length] && ![detailText isEqualToString:title]) {
            LMLabel(@"Details", x, y, width, 12, YES, muted);
            CGFloat dh = drawWrappedLabel(detailText, x, y + 22, width, 13.5, NO, ink, 10);
            y += 22 + dh + 14;
            LMFill(NSMakeRect(x, y, width, 1), hair, 0);
            y += 21;
        }
    }

    // Account metadata footer
    NSString *acct = jsonString(activeOnlineSource, @"account");
    NSString *srcStatus = [onlineStatus length] ? onlineStatus : jsonString(activeOnlineSource, @"status");
    LMLabel(@"Account", x, y, width, 12, YES, muted);
    NSString *acctLine = [acct length]
        ? [NSString stringWithFormat:@"%@ · %@", acct, jsonString(activeOnlineSource, @"name")]
        : jsonString(activeOnlineSource, @"name");
    LMLabel(acctLine, x, y + 20, width, 13.5, NO, ink);
    if ([srcStatus length]) {
        LMLabel(srcStatus, x, y + 40, width, 12, NO, isWarningStatus(srcStatus) ? amber : muted);
    }
}

- (void)drawCardAt:(CGFloat)x width:(CGFloat)width {
    if ([self isOnlineMode]) {
        [self drawOnlineCardAt:x width:width];
        return;
    }
    if (editing) {
        LMLabel(creating ? @"New contact" : @"Edit contact", x, 93, width-226, width < 420 ? 18 : 25, YES, ink);
        NSImage *preview = photoModified ? pendingPhotoImage : nil;
        CGFloat avatarX = NSWidth([card bounds]) - ([self editHasPhoto] ? 260 : 222);
        drawAvatar(creating ? nil : selection, preview, photoModified && !pendingPhotoImage, avatarX, 84, 40);
        NSString *labels[] = {@"First name", @"Last name", @"Job title", @"Company", @"Email", @"Phone", @"Notes"};
        for (NSUInteger i = 0; i < [fields count]; i++)
            LMLabel(labels[i], x, 151+i*53, 105, 13, NO, muted);
        if ([groups count]) {
            LMPalette pal = LMPaletteCurrent();
            LMLabel(@"Lists", x, 514, 105, 13, NO, muted);
            CGFloat chipX = x + 111;
            for (ADGroup *item in groups) {
                NSString *name = property(item, ADGroupNameProperty);
                BOOL member = [editGroupIDs containsObject:[item uniqueId]];
                CGFloat chipW = MIN(132, 26 + [name sizeWithAttributes:
                    [NSDictionary dictionaryWithObject:LMFont(12, YES) forKey:NSFontAttributeName]].width);
                if (chipX + chipW > x + width) break;
                if (pal.dark && member) {
                    NSRect chipRect = NSMakeRect(chipX, 509, chipW, 26);
                    [LMRawColor(pal.accentBorder) setFill];
                    [[NSBezierPath bezierPathWithRoundedRect:chipRect xRadius:7 yRadius:7] fill];
                    [LMRawColor(pal.accentSoft) setFill];
                    [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(chipRect, 1, 1) xRadius:6 yRadius:6] fill];
                    LMLabel(name, chipX+12, 514, chipW-22, 12, YES, 0xeef3ff);
                } else {
                    LMFill(NSMakeRect(chipX, 509, chipW, 26), member ? 0x2375ee : 0xdce2ec, 7);
                    LMFill(NSMakeRect(chipX+1, 510, chipW-2, 24), member ? 0xeaf2ff : 0xf7f9fc, 6);
                    LMLabel(name, chipX+12, 514, chipW-22, 12, member, member ? 0x194e99 : muted);
                }
                chipX += chipW + 8;
            }
        }
        if (notice) LMLabel(notice, x, NSHeight([card bounds])+ToolbarHeight-104, width, 13, NO, 0xb0393d);
        return;
    }
    if (!selection) {
        LMLabel(@"No contact selected", x, 97, width, 24, YES, ink);
        return;
    }
    avatar(selection, x, 101, 80);
    BOOL stack = width < 490;
    LMLabel(personName(selection), x+99, stack ? 122 : 106, stack ? width-100 : width-265, 27, YES, ink);
    NSString *work = property(selection, ADJobTitleProperty);
    if (!work.length) work = property(selection, ADOrganizationProperty);
    LMLabel(work, x+100, stack ? 158 : 145, width-110, 14, NO, muted);
    if (![work isEqual:property(selection, ADOrganizationProperty)])
        LMLabel(property(selection, ADOrganizationProperty), x+100, stack ? 177 : 166, width-110, 13, NO, muted);

    LMFill(NSMakeRect(x,216,width,1), hair, 0);
    LMLabel(@"Work email", x, 240, width, 12, YES, muted);
    LMLabel(primaryText(selection,ADEmailProperty).length ? primaryText(selection,ADEmailProperty) : @"—",
        x, 261, width-39, 15, NO, blue);
    LMFill(NSMakeRect(x,286,width,1), hair, 0);
    LMLabel(@"Mobile", x, 307, width, 12, YES, muted);
    LMLabel(primaryText(selection,ADPhoneProperty).length ? primaryText(selection,ADPhoneProperty) : @"—",
        x, 328, width-39, 15, NO, ink);
    LMFill(NSMakeRect(x,353,width,1), hair, 0);

    NSDictionary *address = [multiEntries(selection, ADAddressProperty) firstObject];
    CGFloat y = 374;
    if (address) {
        LMLabel(@"Work address", x, y, width, 12, YES, muted);
        LMLabel([address objectForKey:ADAddressStreetKey], x, y+22, width, 14, NO, ink);
        NSString *city = [NSString stringWithFormat:@"%@, %@ %@", [address objectForKey:ADAddressCityKey] ?: @"",
            [address objectForKey:ADAddressStateKey] ?: @"", [address objectForKey:ADAddressZIPKey] ?: @""];
        LMLabel(city, x, y+43, width, 14, NO, ink);
        LMLabel([address objectForKey:ADAddressCountryKey], x, y+64, width, 14, NO, ink);
        LMFill(NSMakeRect(x,y+97,width,1), hair, 0);
        y += 117;
    }
    NSString *note = property(selection, ADNoteProperty);
    if ([note length]) {
        LMLabel(@"Notes", x, y, width, 12, YES, muted);
        LMLabel(note, x, y+22, width, 14, NO, ink);
        LMFill(NSMakeRect(x,y+52,width,1), hair, 0);
        y += 69;
    }
    NSMutableArray *memberships = [NSMutableArray array];
    for (ADGroup *item in groups) {
        if ([[[item members] valueForKey:@"uniqueId"] containsObject:[selection uniqueId]])
            [memberships addObject:item];
    }
    if ([memberships count] || isFavorite(selection)) {
        LMLabel(@"Lists", x, y, width, 12, YES, muted);
        CGFloat chipX = x;
        if (isFavorite(selection)) {
            LMFill(NSMakeRect(chipX, y+23, 86, 25), amberFill, 7);
            drawStarPath(chipX+14, y+35.5, 5.2, 2.3, amber, YES);
            LMLabel(@"Favorite", chipX+25, y+27, 56, 12, YES, amber);
            chipX += 94;
        }
        LMPalette pal = LMPaletteCurrent();
        for (ADGroup *membership in memberships) {
            NSString *name = property(membership, ADGroupNameProperty);
            CGFloat chipWidth = MIN(130, 22 + [name sizeWithAttributes:
                [NSDictionary dictionaryWithObject:LMFont(12,YES) forKey:NSFontAttributeName]].width);
            if (chipX+chipWidth > x+width) break;
            NSRect pillRect = NSMakeRect(chipX, y+23, chipWidth, 25);
            if (pal.dark) {
                [LMRawColor(pal.accentBorder) setFill];
                [[NSBezierPath bezierPathWithRoundedRect:pillRect xRadius:7 yRadius:7] fill];
                [LMRawColor(pal.accentSoft) setFill];
                [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(pillRect, 1, 1) xRadius:6 yRadius:6] fill];
                LMLabel(name, chipX+11, y+27, chipWidth-20, 12, YES, 0xeef3ff);
            } else {
                LMFill(pillRect, 0xeaf2ff, 7);
                LMLabel(name, chipX+11, y+27, chipWidth-20, 12, YES, 0x1d5fb8);
            }
            chipX += chipWidth+8;
        }
    }
}

- (NSString *)onlineListCountText {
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
    CGFloat width = NSWidth([self bounds]), height = NSHeight([self bounds]);
    CGFloat detail = SidebarWidth + [self contactListWidth];
    LMFill([self bounds], 0xffffff, 0);

    // Sidebar fixed header & footer background
    LMFill(NSMakeRect(0, 0, SidebarWidth, height), 0xf1f4f9, 0);
    if (!LMHeaderClass()) {
        LMFill(NSMakeRect(16,15,35,35), 0xdceaff, 9);
        glyph(Book, 24, 23, blue);
        LMLabel(@"Contacts", 61, 19, 134, 19, YES, ink);
    }
    if (sidebarContentHeight > height - SidebarHeaderHeight - SidebarFooterHeight) {
        LMFill(NSMakeRect(0, height - SidebarFooterHeight, SidebarWidth, 1), 0xdfe4ec, 0);
    }

    LMFill(NSMakeRect(SidebarWidth,0,width-SidebarWidth,ToolbarHeight), 0xfafbfd, 0);
    LMFill(NSMakeRect(SidebarWidth,ToolbarHeight-1,width-SidebarWidth,1), hair, 0);
    LMFill(NSMakeRect(SidebarWidth,0,1,height), hair, 0);
    LMFill(NSMakeRect(detail,ToolbarHeight,1,height-ToolbarHeight), hair, 0);

    if ([self isOnlineMode]) {
        NSString *heading = jsonString(activeOnlineSource, @"name");
        if (![heading length]) heading = @"Online Contacts";
        BOOL ro = [self onlineSourceIsReadOnly];
        LMLabel(heading, SidebarWidth + 18, 77, [self contactListWidth] - (ro ? 104 : 36), 18, YES, ink);
        if (ro) {
            LMFill(NSMakeRect(SidebarWidth + [self contactListWidth] - 82, 79, 68, 19), 0xe6ebf3, 6);
            LMLabel(@"Read-only", SidebarWidth + [self contactListWidth] - 76, 81, 58, 10.5, YES, muted);
        }
        LMLabel([self onlineListCountText], SidebarWidth + 19, 100, [self contactListWidth] - 38, 11.5, NO, muted);
    } else {
        NSString *heading = favoritesOnly ? @"Favorites" : group ? property(group,ADGroupNameProperty) : @"All Contacts";
        LMLabel(heading, SidebarWidth+18, 77, [self contactListWidth]-36, 18, YES, ink);
        NSString *count = [NSString stringWithFormat:@"%lu %@", (unsigned long)[visible count],
            [visible count] == 1 ? @"contact" : @"contacts"];
        LMLabel(count, SidebarWidth+19, 100, [self contactListWidth]-38, 11.5, NO, muted);
    }
}

- (void)renderCard {
    LMFill([card bounds], 0xffffff, 0);
    // Card drawing uses positions measured from the top of the window.
    NSAffineTransform *offset = [NSAffineTransform transform];
    [offset translateXBy:0 yBy:-ToolbarHeight];
    [offset concat];
    CGFloat width = NSWidth([card bounds]) - 80;
    [self drawCardAt:40 width:width];
    if (notice && !editing) {
        if (noticeIsPositive || noticeIsError) {
            CGFloat bannerY = NSHeight([card bounds]) + ToolbarHeight - 52;
            NSRect br = NSMakeRect(40, bannerY, width, 32);
            int borderHex = noticeIsError ? dangerBorder : successBorder;
            int fillHex = noticeIsError ? dangerFill : successFill;
            int textHex = noticeIsError ? danger : successGreen;
            LMFill(br, borderHex, 8);
            LMFill(NSInsetRect(br, 1, 1), fillHex, 7);
            glyph(noticeIsError ? InfoIcon : CheckIcon, 50, bannerY + 6.5, textHex);
            LMLabel(notice, 75, bannerY + 7.5, width - 46, 12.5, YES, textHex);
        } else {
            LMLabel(notice, 40, NSHeight([card bounds]) + ToolbarHeight - 35, width, 12, YES, muted);
        }
    }
}

- (void)showNotice:(NSString *)message isError:(BOOL)err isPositive:(BOOL)pos {
    [notice release];
    notice = [message copy];
    noticeIsError = err;
    noticeIsPositive = pos;
    [card setNeedsDisplay:YES];
    [self setNeedsDisplay:YES];
}

- (void)showNotice:(NSString *)message {
    [self showNotice:message isError:NO isPositive:NO];
}

// ---- Local actions & editing ----

- (void)toggleFavorite:(id)sender {
    if (editing || [self isOnlineMode] || !selection || [selection readOnly]) return;
    BOOL next = !isFavorite(selection);
    saving = YES;
    if (next) [selection setValue:@"YES" forProperty:FavoriteProperty];
    else [selection removeValueForProperty:FavoriteProperty];
    BOOL saved = [book save];
    saving = NO;
    ContactLog(@"Contact favorite: %@ %@", personName(selection), next ? @"YES" : @"NO");
    if (favoritesOnly && !next) [self reloadContacts];
    else [self layoutControls];
    [self showNotice:saved ? (next ? @"Added to Favorites" : @"Removed from Favorites") : @"Could not save favorite."];
}

- (void)toggleEditFavorite:(id)sender {
    editFavorite = !editFavorite;
    [self layoutControls];
}

- (void)choosePhoto:(id)sender {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setCanChooseDirectories:NO];
    [panel setAllowsMultipleSelection:NO];
    [panel setTitle:@"Choose Contact Photo"];
    NSArray *types = [NSArray arrayWithObjects:@"png", @"jpg", @"jpeg", @"tiff", @"tif", @"gif", nil];
    if ([panel runModalForTypes:types] != NSOKButton) return;
    NSString *path = [panel filename];
    NSData *data = [NSData dataWithContentsOfFile:path];
    NSImage *img = data ? [[[NSImage alloc] initWithData:data] autorelease] : nil;
    if (!img || [img size].width <= 0 || [img size].height <= 0) {
        [self showNotice:@"Selected file is not a supported image."];
        return;
    }
    [pendingPhotoData release]; pendingPhotoData = [data retain];
    [pendingPhotoImage release]; pendingPhotoImage = [img retain];
    [pendingPhotoType release]; pendingPhotoType = [[[path pathExtension] lowercaseString] copy];
    photoModified = YES;
    [self layoutControls];
    ContactLog(@"Contact photo staged: %@", path);
}

- (void)clearPhoto:(id)sender {
    [pendingPhotoData release]; pendingPhotoData = nil;
    [pendingPhotoImage release]; pendingPhotoImage = nil;
    [pendingPhotoType release]; pendingPhotoType = nil;
    photoModified = YES;
    [self layoutControls];
}

- (void)beginNewGroup:(id)sender {
    if (editing) return;
    creatingGroup = YES;
    [groupField setStringValue:@""];
    [self layoutControls];
    [[self window] makeFirstResponder:groupField];
}

- (void)cancelNewGroup {
    creatingGroup = NO;
    [groupField setStringValue:@""];
    [self layoutControls];
    [[self window] makeFirstResponder:list];
}

- (void)commitNewGroup:(id)sender {
    NSString *name = [[groupField stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    creatingGroup = NO;
    [groupField setStringValue:@""];
    if (![name length]) {
        [self layoutControls];
        return;
    }
    saving = YES;
    ADGroup *created = [[[ADGroup alloc] init] autorelease];
    [created setValue:name forProperty:ADGroupNameProperty];
    BOOL ok = [book addRecord:created] && [book save];
    saving = NO;
    if (ok) {
        [activeOnlineSource release]; activeOnlineSource = nil;
        favoritesOnly = NO;
        group = (ADGroup *)[book recordForUniqueId:[created uniqueId]];
        [self reloadContacts];
        [self showNotice:[NSString stringWithFormat:@"Created list %@", name]];
        ContactLog(@"Group created: %@", name);
    } else {
        [self layoutControls];
        [self showNotice:@"Could not create list."];
    }
}

- (void)addWorkDetails:(id)sender {
    if (!editingOnline || onlineWriting || [fields count] != 4 + extraEmailCount || !jsonBool(activeOnlineSource, @"workFields")) return;
    for (NSUInteger i = 0; i < 2; i++) {
        NSTextField *field = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
        [field setFont:LMFont(14, NO)];
        [[fields lastObject] setNextKeyView:field];
        [card addSubview:field];
        [fields addObject:field];
    }
    [[fields lastObject] setNextKeyView:[fields firstObject]];
    [self layoutControls];
    [[self window] makeFirstResponder:[fields objectAtIndex:4 + extraEmailCount]];
    [card scrollRectToVisible:NSUnionRect([[fields objectAtIndex:4 + extraEmailCount] frame], [[fields lastObject] frame])];
}

- (NSArray *)editValues {
    NSMutableArray *values = [NSMutableArray array];
    for (NSTextField *field in fields)
        [values addObject:[NSString stringWithString:([[field currentEditor] string] ?: [field stringValue])]];
    if (editingOnline) {
        // Revealing the optional work fields alone isn't an edit.
        while ([values count] < 6 + extraEmailCount) [values addObject:@""];
    } else {
        [values addObject:[NSNumber numberWithBool:editFavorite]];
        [values addObject:[NSSet setWithSet:editGroupIDs]];
    }
    return values;
}

- (BOOL)windowShouldClose:(id)sender {
    if (saving || onlineWriting) return NO;
    if (editing && (photoModified || ![originalEdits isEqual:[self editValues]])) {
        ContactLog(@"Contacts close deferred for unsaved edits");
        [self showNotice:@"Save or cancel your edits before closing."];
        [card scrollRectToVisible:[done frame]];
        return NO;
    }
    if (creatingGroup && [([[groupField currentEditor] string] ?: [groupField stringValue]) length]) {
        [self showNotice:@"Finish or cancel the new list before closing."];
        return NO;
    }
    // AddressManager owns the address book and can cancel termination.
    [NSApp terminate:sender];
    return NO;
}

- (void)showEditForm {
    editing = YES;
    editingOnline = [self isOnlineMode];
    creatingGroup = NO;
    [self showNotice:nil];
    [search setEnabled:NO];
    [add setEnabled:NO];

    if (editingOnline) {
        // A delayed detail response must never change the revision behind this form.
        editingRow = creating ? nil : [[self currentOnlineContact] copy];
        BOOL work = jsonBool(activeOnlineSource, @"workFields") &&
            ([jsonString(editingRow, @"company") length] || [jsonString(editingRow, @"job") length]);
        NSMutableArray *vals = [NSMutableArray arrayWithArray:onlineEditorValues(editingRow, work)];
        NSArray *emails = jsonStringList(editingRow, @"emails");
        extraEmailCount = [emails count] > 1 ? MIN(3, [emails count] - 1) : 0;
        for (NSUInteger i = 0; i < extraEmailCount; i++)
            [vals insertObject:[emails objectAtIndex:i + 1] atIndex:i + 3];
        for (NSUInteger i = 0; i < [vals count]; i++) {
            NSTextField *field = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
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
        [[self window] makeFirstResponder:[fields firstObject]];
        return;
    }

    ADPerson *person = creating ? nil : selection;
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
        NSTextField *field = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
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
    [[self window] makeFirstResponder:[fields firstObject]];
}

- (void)beginNew:(id)sender {
    if (editing || onlineWriting) return;
    if ([self isOnlineMode] && [self onlineSourceIsReadOnly]) return;
    creating = YES;
    [self showEditForm];
}

- (void)beginEdit:(id)sender {
    if (editing || onlineWriting) return;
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
    [originalEdits release]; originalEdits = nil;
    [[self window] makeFirstResponder:list];
    for (NSTextField *field in fields) [field removeFromSuperview];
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
}

- (void)cancelEdit:(id)sender {
    if (editingOnline && onlineWriting) return;
    [self showNotice:nil];
    [self closeEditForm];
}

- (void)deleteSelectedContact:(id)sender {
    if ([self isOnlineMode]) {
        if (onlineWriting || creating) return;
        NSDictionary *row = editingRow ?: [self currentOnlineContact];
        if (![self onlineContactCanEdit:row]) return;
        NSString *srcId = jsonString(activeOnlineSource, @"source");
        NSString *rid = jsonString(row, @"id");
        NSString *ver = jsonString(row, @"version");
        onlineWriting = YES;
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
        return;
    }

    if (!selection || [selection readOnly]) return;
    NSString *name = [[personName(selection) copy] autorelease];
    ADPerson *victim = selection;
    saving = YES;
    for (ADGroup *item in groups) {
        if ([[[item members] valueForKey:@"uniqueId"] containsObject:[victim uniqueId]])
            [item removeMember:victim];
    }
    [book removeRecord:victim];
    BOOL saved = [book save];
    saving = NO;
    selection = nil;
    if (editing) [self closeEditForm];
    else [self reloadContacts];
    [self showNotice:saved ? @"Contact deleted" : @"Could not delete contact."];
    ContactLog(@"Contact deleted: %@", name);
}

- (void)commitEdits:(id)sender {
    [[self window] makeFirstResponder:nil];

    if (editingOnline) {
        if (onlineWriting || !activeOnlineSource || [self onlineSourceIsReadOnly]) return;
        NSMutableArray *vals = [NSMutableArray arrayWithCapacity:[fields count]];
        BOOL anyNonEmpty = NO;
        for (NSUInteger i = 0; i < [fields count]; i++) {
            NSString *v = [[[fields objectAtIndex:i] stringValue]
                stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if ([v length] > 512) {
                [self showNotice:@"Fields must be 512 characters or fewer." isError:YES isPositive:NO];
                [[self window] makeFirstResponder:[fields objectAtIndex:i]];
                return;
            }
            if (hasControlChars(v)) {
                [self showNotice:@"Remove control characters before saving." isError:YES isPositive:NO];
                [[self window] makeFirstResponder:[fields objectAtIndex:i]];
                return;
            }
            if (i != 5 + extraEmailCount && [v length]) anyNonEmpty = YES;
            [vals addObject:v];
        }
        if (!anyNonEmpty) {
            [self showNotice:jsonBool(activeOnlineSource, @"workFields")
                ? @"Enter a name, company, email, or mobile number."
                : @"Enter a name, email, or mobile number." isError:YES isPositive:NO];
            [[self window] makeFirstResponder:[fields firstObject]];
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
            // Keep the original four/six-field protocol for unchanged addresses.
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
        onlineWriting = YES;
        [pendingWriteAction release]; pendingWriteAction = [(creating ? @"create" : @"edit") copy];
        [self showNotice:nil];
        [self layoutControls];
        [accountClient request:req tag:@"write"];
        ContactLog(@"Online contact write submitted: %@", creating ? @"create" : @"edit");
        return;
    }

    NSString *values[7];
    for (NSUInteger i = 0; i < [fields count]; i++)
        values[i] = [[[fields objectAtIndex:i] stringValue] stringByTrimmingCharactersInSet:
                    [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!values[0].length && !values[1].length && !values[3].length) {
        [self showNotice:@"Enter a name or company."];
        [[self window] makeFirstResponder:[fields firstObject]];
        return;
    }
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
            [self showNotice:@"The address book could not add this contact."];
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
    saving = NO;
    [search setStringValue:@""];
    [self closeEditForm];
    NSUInteger index = [visible indexOfObjectIdenticalTo:selection];
    if (index != NSNotFound) [self chooseRow:index];
    [self showNotice:saved ? @"Changes saved" : @"The address book could not save these changes."];
    ContactLog(@"Contact saved: %@", personName(person));
}

- (void)copyText:(NSString *)text notice:(NSString *)message {
    if (![text length]) return;
    NSPasteboard *pasteboard = [NSPasteboard generalPasteboard];
    [pasteboard declareTypes:[NSArray arrayWithObject:NSStringPboardType] owner:nil];
    if ([pasteboard setString:text forType:NSStringPboardType]) [self showNotice:message];
}

- (void)copyEmail:(id)sender {
    if ([self isOnlineMode]) {
        [self copyText:[onlineRowEmails([self currentOnlineContact]) firstObject] notice:@"Email address copied"];
        return;
    }
    [self copyText:primaryText(selection,ADEmailProperty) notice:@"Email address copied"];
}

- (void)copyPhone:(id)sender {
    if ([self isOnlineMode]) {
        [self copyText:[onlineRowPhones([self currentOnlineContact]) firstObject] notice:@"Phone number copied"];
        return;
    }
    [self copyText:primaryText(selection,ADPhoneProperty) notice:@"Phone number copied"];
}

- (void)exportContact:(id)sender {
    if (editing) return;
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

- (BOOL)personHasContent:(ADPerson *)person {
    return property(person, ADFirstNameProperty).length > 0 ||
           property(person, ADLastNameProperty).length > 0 ||
           property(person, ADOrganizationProperty).length > 0 ||
           primaryText(person, ADEmailProperty).length > 0 ||
           primaryText(person, ADPhoneProperty).length > 0;
}

- (void)importVCard:(id)sender {
    if (editing || [self isOnlineMode]) return;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setCanChooseDirectories:NO];
    [panel setAllowsMultipleSelection:YES];
    [panel setTitle:@"Import vCard"];
    NSString *dir = [[NSUserDefaults standardUserDefaults] objectForKey:@"ImportDirectory"] ?: NSHomeDirectory();
    NSArray *types = [NSArray arrayWithObjects:@"vcf", @"vcard", nil];
    if ([panel runModalForDirectory:dir file:nil types:types] != NSOKButton) return;
    [[NSUserDefaults standardUserDefaults] setObject:[panel directory] forKey:@"ImportDirectory"];

    NSUInteger imported = 0;
    ADPerson *firstImported = nil;
    saving = YES;
    for (NSString *path in [panel filenames]) {
        NSError *err = nil;
        NSString *content = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:&err];
        if (!content) content = [NSString stringWithContentsOfFile:path encoding:NSISOLatin1StringEncoding error:&err];
        if (![content length]) continue;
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
                if (!firstImported) firstImported = stored;
                imported++;
            }
        }
    }
    BOOL saved = imported ? [book save] : NO;
    saving = NO;
    if (imported && saved) {
        [search setStringValue:@""];
        selection = firstImported;
        [self reloadContacts];
        [self showNotice:[NSString stringWithFormat:@"Imported %lu %@", (unsigned long)imported,
            imported == 1 ? @"contact" : @"contacts"]];
        ContactLog(@"Imported vCard: %lu contacts", (unsigned long)imported);
    } else if (!imported) {
        [self showNotice:@"No contacts found in vCard."];
    } else {
        [self showNotice:@"Could not save imported contacts."];
    }
}

- (void)connectMenu:(NSMenu *)menu {
    for (NSMenuItem *item in [menu itemArray]) {
        if ([item hasSubmenu]) [self connectMenu:[item submenu]];
        SEL action = [item action];
        if (!action) continue;
        if (sel_isEqual(action,@selector(terminate:))) {
            [item setTarget:[self window]];
            [item setAction:@selector(performClose:)];
        } else if (sel_isEqual(action,@selector(doEditPerson:)) ||
            sel_isEqual(action,@selector(doTogglePersonEditable:))) {
            [item setTarget:self];
            [item setAction:@selector(beginEdit:)];
        } else if (sel_isEqual(action,@selector(doCreatePerson:))) {
            [item setTarget:self];
            [item setAction:@selector(beginNew:)];
        } else if (sel_isEqual(action,@selector(doDeletePerson:))) {
            [item setTarget:self];
            [item setAction:@selector(deleteSelectedContact:)];
        } else if (sel_isEqual(action,@selector(doExportPerson:))) {
            [item setTarget:self];
            [item setAction:@selector(exportContact:)];
        } else if (sel_isEqual(action,@selector(doImportPerson:))) {
            [item setTarget:self];
            [item setAction:@selector(importVCard:)];
        } else if (sel_isEqual(action,@selector(doCreateGroup:))) {
            [item setTarget:self];
            [item setAction:@selector(beginNewGroup:)];
        }
    }
}
@end

@interface ContactsDemo : NSObject
@end

@implementation ContactsDemo
- (id)init {
    if ((self = [super init]))
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(started:)
                             name:NSApplicationDidFinishLaunchingNotification object:nil];
    return self;
}
- (void)started:(NSNotification *)notification {
    [self performSelector:@selector(install) withObject:nil afterDelay:.15];
}
- (void)install {
    id controller = [NSApp delegate];
    NSBrowser *browser = [controller valueForKey:@"groupsBrowser"];
    NSWindow *host = [browser window];
    if (!host) return;
    NSRect screen = [[host screen] visibleFrame];
    [host orderOut:nil];
    // AddressManager's nib omits NSClosableWindowMask. GNUstep fixes the
    // style at construction, so leave its browser in the hidden host window.
    CGFloat width = MIN(1116, NSWidth(screen)-36), height = MIN(704, NSHeight(screen)-74);
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,width,height)
        styleMask:[host styleMask] | NSClosableWindowMask backing:NSBackingStoreBuffered defer:NO];
    [window setContentMinSize:NSMakeSize(750,440)];
    [window center];
    NSView *root = [window contentView];
    ContactsSurface *surface = [[[ContactsSurface alloc] initWithFrame:[root bounds]] autorelease];
    [window setDelegate:surface];
    [surface setAutoresizingMask:NSViewWidthSizable|NSViewHeightSizable];
    [root addSubview:surface];
    [surface installWithController:controller];
    [surface connectMenu:[NSApp mainMenu]];
    [window makeFirstResponder:surface];
    [LMGoogleView install:@"contacts" title:@"Google Contacts"];
    [LMHeaderClass() attachTo:surface title:@"Contacts" menuX:180];
    [window makeKeyAndOrderFront:nil];
    ContactLog(@"Contacts demo ready");
}
@end
