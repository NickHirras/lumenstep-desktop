// SPDX-License-Identifier: GPL-2.0-or-later
#import "FontCatalog.h"
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static NSString *firstCommaItem(NSString *raw) {
    if (![raw length]) return @"";
    NSRange r = [raw rangeOfString:@","];
    NSString *part = (r.location == NSNotFound) ? raw : [raw substringToIndex:r.location];
    return [part stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

static NSString *runToolCapture(NSString *launchPath, NSArray *args, int *outStatus) {
    if (outStatus) *outStatus = -1;
    if (![[NSFileManager defaultManager] isExecutableFileAtPath:launchPath]) {
        return nil;
    }
    NSTask *task = [[[NSTask alloc] init] autorelease];
    NSPipe *pipe = [NSPipe pipe];
    NSPipe *errPipe = [NSPipe pipe];
    [task setLaunchPath:launchPath];
    [task setArguments:args ?: [NSArray array]];
    [task setStandardOutput:pipe];
    [task setStandardError:errPipe];

    NSString *result = nil;
    @try {
        [task launch];
        NSData *data = [[pipe fileHandleForReading] readDataToEndOfFile];
        [[errPipe fileHandleForReading] readDataToEndOfFile];
        [task waitUntilExit];
        if (outStatus) *outStatus = [task terminationStatus];
        if (data) {
            result = [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
            if (!result) {
                result = [[[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding] autorelease];
            }
        }
    } @catch (NSException *ex) {
        NSLog(@"LumenFonts: failed running %@: %@", launchPath, ex);
        result = nil;
    }
    return result;
}

static NSString *canonicalPath(NSString *path) {
    if (![path length]) return nil;
    char resolved[PATH_MAX];
    if (realpath([path fileSystemRepresentation], resolved) != NULL) {
        return [NSString stringWithUTF8String:resolved];
    }
    return [path stringByStandardizingPath];
}

static BOOL pathIsInsideDirectory(NSString *path, NSString *dir) {
    NSString *cPath = canonicalPath(path);
    NSString *cDir = canonicalPath(dir);
    if (![cPath length] || ![cDir length]) return NO;
    if (![cDir hasSuffix:@"/"]) cDir = [cDir stringByAppendingString:@"/"];
    return [cPath hasPrefix:cDir];
}

static uint16_t readBE16(const uint8_t *p) {
    return (uint16_t)(((uint16_t)p[0] << 8) | (uint16_t)p[1]);
}

static uint32_t readBE32(const uint8_t *p) {
    return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) |
           ((uint32_t)p[2] << 8) | (uint32_t)p[3];
}

static BOOL isValidSFNTHeader(NSData *data) {
    if (!data || [data length] < 12) return NO;
    const uint8_t *b = (const uint8_t *)[data bytes];
    uint32_t tag = readBE32(b);
    return tag == 0x00010000U || // TrueType
           tag == 0x4F54544FU || // 'OTTO' OpenType CFF
           tag == 0x74727565U || // 'true' Apple TrueType
           tag == 0x74746366U;   // 'ttcf' TrueType Collection
}

// Bounds-checked OpenType/TrueType 'name' table reader for Copyright, Version,
// Designer, Manufacturer and License strings.
static NSDictionary *parseSFNTNameTable(NSString *path, NSInteger faceIndex) {
    if (![path length]) return nil;
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data || [data length] < 16 || [data length] > (64 * 1024 * 1024)) return nil;
    if (!isValidSFNTHeader(data)) return nil;

    const uint8_t *bytes = (const uint8_t *)[data bytes];
    NSUInteger len = [data length];
    NSUInteger sfntOffset = 0;

    if (readBE32(bytes) == 0x74746366U) { // ttcf
        if (len < 16) return nil;
        uint32_t numFonts = readBE32(bytes + 8);
        if (numFonts == 0) return nil;
        uint32_t idx = (faceIndex >= 0 && (uint32_t)faceIndex < numFonts) ? (uint32_t)faceIndex : 0;
        NSUInteger offPos = 12 + (NSUInteger)idx * 4;
        if (offPos + 4 > len) return nil;
        sfntOffset = readBE32(bytes + offPos);
    }

    if (sfntOffset + 12 > len) return nil;
    uint16_t numTables = readBE16(bytes + sfntOffset + 4);
    NSUInteger tableDir = sfntOffset + 12;
    if (tableDir + (NSUInteger)numTables * 16 > len) return nil;

    uint32_t nameOffset = 0;
    uint32_t nameLength = 0;
    for (uint16_t i = 0; i < numTables; i++) {
        const uint8_t *rec = bytes + tableDir + (NSUInteger)i * 16;
        if (readBE32(rec) == 0x6E616D65U) { // 'name'
            nameOffset = readBE32(rec + 8);
            nameLength = readBE32(rec + 12);
            break;
        }
    }
    if (nameOffset == 0 || nameLength < 6 || (NSUInteger)nameOffset + (NSUInteger)nameLength > len) {
        return nil;
    }

    const uint8_t *nt = bytes + nameOffset;
    uint16_t count = readBE16(nt + 2);
    uint16_t storageOffset = readBE16(nt + 4);
    if (6 + (NSUInteger)count * 12 > nameLength || storageOffset > nameLength) {
        return nil;
    }

    NSMutableDictionary *bestStrings = [NSMutableDictionary dictionary];
    NSMutableDictionary *bestScores = [NSMutableDictionary dictionary];

    for (uint16_t i = 0; i < count; i++) {
        const uint8_t *r = nt + 6 + (NSUInteger)i * 12;
        uint16_t platformID = readBE16(r + 0);
        uint16_t encodingID = readBE16(r + 2);
        uint16_t languageID = readBE16(r + 4);
        uint16_t nameID = readBE16(r + 6);
        uint16_t strLen = readBE16(r + 8);
        uint16_t strOff = readBE16(r + 10);

        if (nameID != 0 && nameID != 5 && nameID != 8 && nameID != 9 && nameID != 13) continue;
        NSUInteger absOff = (NSUInteger)storageOffset + (NSUInteger)strOff;
        if (absOff + strLen > nameLength || strLen == 0) continue;

        NSString *decoded = nil;
        int score = 0;
        if (platformID == 3 && (encodingID == 1 || encodingID == 10)) {
            decoded = [[[NSString alloc] initWithBytes:(nt + absOff)
                                                length:strLen
                                              encoding:NSUTF16BigEndianStringEncoding] autorelease];
            score = (languageID == 0x0409) ? 100 : 80;
        } else if (platformID == 0) {
            decoded = [[[NSString alloc] initWithBytes:(nt + absOff)
                                                length:strLen
                                              encoding:NSUTF16BigEndianStringEncoding] autorelease];
            score = 70;
        } else if (platformID == 1 && encodingID == 0) {
            decoded = [[[NSString alloc] initWithBytes:(nt + absOff)
                                                length:strLen
                                              encoding:NSMacOSRomanStringEncoding] autorelease];
            score = (languageID == 0) ? 60 : 40;
        }

        if (![decoded length]) continue;
        decoded = [decoded stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (![decoded length]) continue;

        NSNumber *key = [NSNumber numberWithUnsignedShort:nameID];
        NSNumber *prev = [bestScores objectForKey:key];
        if (!prev || score > [prev intValue]) {
            [bestScores setObject:[NSNumber numberWithInt:score] forKey:key];
            [bestStrings setObject:decoded forKey:key];
        }
    }

    return bestStrings;
}

static NSInteger parseCharsetCount(NSString *charsetSpec) {
    if (![charsetSpec length]) return 0;
    NSInteger total = 0;
    NSArray *tokens = [charsetSpec componentsSeparatedByCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    for (NSString *tok in tokens) {
        if (![tok length]) continue;
        NSRange dash = [tok rangeOfString:@"-"];
        if (dash.location == NSNotFound) {
            unsigned long v = strtoul([tok UTF8String], NULL, 16);
            if (v <= 0x10FFFFUL) total += 1;
        } else {
            NSString *loStr = [tok substringToIndex:dash.location];
            NSString *hiStr = [tok substringFromIndex:dash.location + 1];
            unsigned long lo = strtoul([loStr UTF8String], NULL, 16);
            unsigned long hi = strtoul([hiStr UTF8String], NULL, 16);
            if (hi >= lo && hi <= 0x10FFFFUL) {
                total += (NSInteger)(hi - lo + 1);
            }
        }
    }
    return total;
}

@implementation LFTypefaceFace

- (id)initWithFile:(NSString *)aFile
            family:(NSString *)aFamily
             style:(NSString *)aStyle
    postscriptName:(NSString *)aPS
          fullName:(NSString *)aFull
            weight:(NSInteger)aWeight
             slant:(NSInteger)aSlant
           spacing:(NSInteger)aSpacing
        fontFormat:(NSString *)aFormat
           foundry:(NSString *)aFoundry
     versionString:(NSString *)aVersion
         faceIndex:(NSInteger)aIndex
     userInstalled:(BOOL)isUser {
    self = [super init];
    if (!self) return nil;
    filePath = [aFile copy];
    family = [aFamily copy];
    style = [[aStyle length] ? aStyle : @"Regular" copy];
    postscriptName = [aPS copy];
    fullName = [aFull copy];
    weight = aWeight;
    slant = aSlant;
    spacing = aSpacing;
    fontFormat = [aFormat copy];
    foundry = [aFoundry copy];
    versionString = [aVersion copy];
    faceIndex = aIndex;
    userInstalled = isUser;

    struct stat st;
    if ([filePath length] && stat([filePath fileSystemRepresentation], &st) == 0) {
        fileSizeBytes = (unsigned long long)st.st_size;
    }
    return self;
}

- (void)dealloc {
    [family release];
    [style release];
    [postscriptName release];
    [fullName release];
    [filePath release];
    [fontFormat release];
    [foundry release];
    [versionString release];
    [languages release];
    [copyrightNotice release];
    [licenseInfo release];
    [designer release];
    [manufacturer release];
    [sfntVersion release];
    [super dealloc];
}

- (NSString *)family { return family; }
- (NSString *)style { return style; }
- (NSString *)postscriptName { return postscriptName; }
- (NSString *)fullName { return [fullName length] ? fullName : [NSString stringWithFormat:@"%@ %@", family, style]; }
- (NSString *)filePath { return filePath; }
- (NSString *)fontFormat { return [fontFormat length] ? fontFormat : @"Unknown"; }
- (NSString *)foundry { return [foundry length] ? foundry : @"Unknown"; }
- (NSString *)versionString {
    if ([sfntVersion length]) return sfntVersion;
    if ([versionString length]) {
        long long raw = [versionString longLongValue];
        if (raw > 0) {
            long long maj = raw / 65536;
            long long min = ((raw % 65536) * 1000) / 65536;
            return [NSString stringWithFormat:@"%lld.%03lld", maj, min];
        }
        return versionString;
    }
    return @"—";
}
- (NSInteger)weight { return weight; }
- (NSInteger)slant { return slant; }
- (NSInteger)spacing { return spacing; }
- (NSInteger)faceIndex { return faceIndex; }
- (BOOL)isUserInstalled { return userInstalled; }
- (unsigned long long)fileSizeBytes { return fileSizeBytes; }

- (BOOL)metadataLoaded { return metadataLoaded; }
- (NSInteger)glyphCount { return glyphCount; }
- (NSArray *)languages { return languages ?: [NSArray array]; }
- (NSString *)copyrightNotice { return copyrightNotice; }
- (NSString *)licenseInfo { return licenseInfo; }
- (NSString *)designer { return designer; }
- (NSString *)manufacturer { return manufacturer; }
- (NSString *)sfntVersion { return sfntVersion; }

- (NSString *)weightLabel {
    if (weight <= 0) return @"Thin";
    if (weight <= 40) return @"ExtraLight";
    if (weight <= 50) return @"Light";
    if (weight <= 75) return @"Book";
    if (weight <= 80) return @"Regular";
    if (weight <= 100) return @"Medium";
    if (weight <= 180) return @"SemiBold";
    if (weight <= 200) return @"Bold";
    if (weight <= 205) return @"ExtraBold";
    return @"Black";
}

- (NSString *)slantLabel {
    if (slant >= 110) return @"Oblique";
    if (slant >= 100) return @"Italic";
    return @"Roman";
}

- (NSString *)spacingLabel {
    if (spacing >= 110) return @"Charcell";
    if (spacing >= 100) return @"Monospace";
    if (spacing >= 90) return @"Dual";
    return @"Proportional";
}

- (NSString *)formattedFileSize {
    double bytes = (double)fileSizeBytes;
    if (bytes >= 1024.0 * 1024.0) {
        return [NSString stringWithFormat:@"%.2f MiB", bytes / (1024.0 * 1024.0)];
    }
    if (bytes >= 1024.0) {
        return [NSString stringWithFormat:@"%.1f KiB", bytes / 1024.0];
    }
    return [NSString stringWithFormat:@"%llu B", fileSizeBytes];
}

- (NSFont *)appKitFontOfSize:(CGFloat)size {
    if (size < 6.0) size = 6.0;
    NSFont *font = nil;

    if ([postscriptName length]) {
        font = [NSFont fontWithName:postscriptName size:size];
    }
    if (!font && [fullName length]) {
        font = [NSFont fontWithName:fullName size:size];
    }
    if (!font && [family length] && [style length]) {
        NSString *dashed = [NSString stringWithFormat:@"%@-%@",
            [family stringByReplacingOccurrencesOfString:@" " withString:@""],
            [style stringByReplacingOccurrencesOfString:@" " withString:@""]];
        font = [NSFont fontWithName:dashed size:size];
    }
    if (!font && [family length]) {
        NSFontManager *fm = [NSFontManager sharedFontManager];
        NSArray *members = [fm availableMembersOfFontFamily:family];
        NSString *targetStyle = [style lowercaseString];
        for (NSArray *member in members) {
            if ([member count] >= 2) {
                NSString *mName = [member objectAtIndex:0];
                NSString *mStyle = [[member objectAtIndex:1] lowercaseString];
                if ([mStyle isEqualToString:targetStyle]) {
                    font = [NSFont fontWithName:mName size:size];
                    if (font) break;
                }
            }
        }
        if (!font) {
            NSFontTraitMask traits = 0;
            if (slant >= 100) traits |= NSItalicFontMask;
            if (weight >= 180) traits |= NSBoldFontMask;
            NSInteger nsWeight = 5;
            if (weight <= 50) nsWeight = 3;
            else if (weight >= 200) nsWeight = 9;
            else if (weight >= 180) nsWeight = 8;
            else if (weight >= 100) nsWeight = 6;
            font = [fm fontWithFamily:family traits:traits weight:nsWeight size:size];
        }
        if (!font) {
            font = [NSFont fontWithName:family size:size];
        }
    }
    if (!font) {
        font = (weight >= 180) ? [NSFont boldSystemFontOfSize:size] : [NSFont systemFontOfSize:size];
    }
    return font;
}

- (void)ensureMetadataLoaded {
    if (metadataLoaded) return;
    metadataLoaded = YES;

    if ([filePath length]) {
        int status = 0;
        NSString *out = runToolCapture(@"/usr/bin/fc-query",
            [NSArray arrayWithObjects:
                @"--format=%{index}\t%{lang}\t%{charset}\n",
                filePath, nil],
            &status);
        if (status == 0 && [out length]) {
            NSArray *lines = [out componentsSeparatedByString:@"\n"];
            NSString *matchedLine = nil;
            for (NSString *line in lines) {
                if (![line length]) continue;
                NSArray *cols = [line componentsSeparatedByString:@"\t"];
                if ([cols count] >= 3) {
                    NSInteger idx = [[cols objectAtIndex:0] integerValue];
                    if (idx == faceIndex || !matchedLine) {
                        matchedLine = line;
                        if (idx == faceIndex) break;
                    }
                }
            }
            if (matchedLine) {
                NSArray *cols = [matchedLine componentsSeparatedByString:@"\t"];
                if ([cols count] >= 3) {
                    NSString *langRaw = [cols objectAtIndex:1];
                    if ([langRaw length]) {
                        NSArray *parts = [langRaw componentsSeparatedByString:@"|"];
                        NSMutableArray *clean = [NSMutableArray array];
                        for (NSString *p in parts) {
                            NSString *t = [p stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                            if ([t length]) [clean addObject:t];
                        }
                        [languages release];
                        languages = [clean copy];
                    }
                    glyphCount = parseCharsetCount([cols objectAtIndex:2]);
                }
            }
        }

        NSDictionary *sfnt = parseSFNTNameTable(filePath, faceIndex);
        if (sfnt) {
            copyrightNotice = [[sfnt objectForKey:[NSNumber numberWithUnsignedShort:0]] copy];
            sfntVersion = [[sfnt objectForKey:[NSNumber numberWithUnsignedShort:5]] copy];
            manufacturer = [[sfnt objectForKey:[NSNumber numberWithUnsignedShort:8]] copy];
            designer = [[sfnt objectForKey:[NSNumber numberWithUnsignedShort:9]] copy];
            licenseInfo = [[sfnt objectForKey:[NSNumber numberWithUnsignedShort:13]] copy];
        }
    }
}

@end

@implementation LFTypefaceFamily

- (id)initWithName:(NSString *)familyName {
    self = [super init];
    if (!self) return nil;
    name = [familyName copy];
    faces = [[NSMutableArray alloc] init];
    classification = LFCollectionDisplay;
    return self;
}

- (void)dealloc {
    [name release];
    [faces release];
    [super dealloc];
}

- (NSString *)name { return name; }
- (NSArray *)faces { return faces; }
- (LFCollection)classification { return classification; }
- (BOOL)hasUserInstalledFace { return hasUserInstalledFace; }

- (NSString *)classificationLabel {
    switch (classification) {
        case LFCollectionSans: return @"Sans-Serif";
        case LFCollectionSerif: return @"Serif";
        case LFCollectionMonospace: return @"Monospace";
        default: return @"Display";
    }
}

- (void)addFace:(LFTypefaceFace *)face {
    if (!face) return;
    // Deduplicate identical style + file pairs
    for (LFTypefaceFace *existing in faces) {
        if ([[existing style] isEqualToString:[face style]] &&
            [[existing filePath] isEqualToString:[face filePath]]) {
            return;
        }
    }
    [faces addObject:face];
    if ([face isUserInstalled]) hasUserInstalledFace = YES;
}

static NSInteger compareFaces(id a, id b, void *ctx) {
    LFTypefaceFace *fa = (LFTypefaceFace *)a;
    LFTypefaceFace *fb = (LFTypefaceFace *)b;
    // Prefer Regular/Book Roman closest to weight 80 as first face
    BOOL aReg = ([fa slant] == 0 && ([fa weight] >= 75 && [fa weight] <= 85));
    BOOL bReg = ([fb slant] == 0 && ([fb weight] >= 75 && [fb weight] <= 85));
    if (aReg != bReg) return aReg ? NSOrderedAscending : NSOrderedDescending;
    if ([fa weight] != [fb weight]) return ([fa weight] < [fb weight]) ? NSOrderedAscending : NSOrderedDescending;
    if ([fa slant] != [fb slant]) return ([fa slant] < [fb slant]) ? NSOrderedAscending : NSOrderedDescending;
    return [[fa style] caseInsensitiveCompare:[fb style]];
}

- (void)finalizeSorting {
    [faces sortUsingFunction:compareFaces context:NULL];

    NSString *lower = [name lowercaseString];
    BOOL isMono = NO;
    for (LFTypefaceFace *f in faces) {
        if ([f spacing] >= 100) {
            isMono = YES;
            break;
        }
    }
    if (isMono ||
        [lower rangeOfString:@"mono"].location != NSNotFound ||
        [lower rangeOfString:@"courier"].location != NSNotFound ||
        [lower rangeOfString:@"console"].location != NSNotFound ||
        [lower rangeOfString:@"code"].location != NSNotFound ||
        [lower rangeOfString:@"typewriter"].location != NSNotFound) {
        classification = LFCollectionMonospace;
    } else if ([lower rangeOfString:@"display"].location != NSNotFound ||
               [lower rangeOfString:@"script"].location != NSNotFound ||
               [lower rangeOfString:@"chancery"].location != NSNotFound ||
               [lower rangeOfString:@"dingbat"].location != NSNotFound ||
               [lower rangeOfString:@"symbol"].location != NSNotFound ||
               [lower rangeOfString:@"emoji"].location != NSNotFound ||
               [lower rangeOfString:@"z003"].location != NSNotFound ||
               [lower rangeOfString:@"d050"].location != NSNotFound) {
        classification = LFCollectionDisplay;
    } else if ([lower rangeOfString:@"serif"].location != NSNotFound &&
               [lower rangeOfString:@"sans"].location == NSNotFound) {
        classification = LFCollectionSerif;
    } else if ([lower rangeOfString:@"bookman"].location != NSNotFound ||
               [lower rangeOfString:@"roman"].location != NSNotFound ||
               [lower rangeOfString:@"times"].location != NSNotFound ||
               [lower rangeOfString:@"garamond"].location != NSNotFound ||
               [lower rangeOfString:@"palatino"].location != NSNotFound ||
               [lower rangeOfString:@"charter"].location != NSNotFound ||
               [lower rangeOfString:@"p052"].location != NSNotFound ||
               [lower rangeOfString:@"c059"].location != NSNotFound ||
               [lower rangeOfString:@"century"].location != NSNotFound ||
               [lower rangeOfString:@"georgia"].location != NSNotFound) {
        classification = LFCollectionSerif;
    } else if ([lower rangeOfString:@"sans"].location != NSNotFound ||
               [lower rangeOfString:@"inter"].location != NSNotFound ||
               [lower rangeOfString:@"gothic"].location != NSNotFound ||
               [lower rangeOfString:@"helvetica"].location != NSNotFound ||
               [lower rangeOfString:@"arial"].location != NSNotFound ||
               [lower rangeOfString:@"cantarell"].location != NSNotFound ||
               [lower rangeOfString:@"roboto"].location != NSNotFound ||
               [lower rangeOfString:@"ubuntu"].location != NSNotFound ||
               [lower rangeOfString:@"noto"].location != NSNotFound ||
               [lower rangeOfString:@"liberation"].location != NSNotFound ||
               [lower rangeOfString:@"nimbus"].location != NSNotFound) {
        classification = LFCollectionSans;
    } else {
        classification = LFCollectionDisplay;
    }
}

- (LFTypefaceFace *)defaultFace {
    return [faces count] > 0 ? [faces objectAtIndex:0] : nil;
}

@end

@interface LFFontCatalog (Private)
- (void)loadFavorites;
@end

@implementation LFFontCatalog

+ (NSString *)defaultUserFontsDirectory {
    const char *override = getenv("LUMEN_FONTS_USER_DIR");
    if (override && override[0] != '\0') {
        return [NSString stringWithUTF8String:override];
    }
    return [[NSHomeDirectory() stringByAppendingPathComponent:@".local/share/fonts"]
        stringByAppendingPathComponent:@"LumenFonts"];
}

+ (NSString *)defaultFavoritesFilePath {
    const char *cfgOverride = getenv("LUMEN_FONTS_CONFIG_DIR");
    if (cfgOverride && cfgOverride[0] != '\0') {
        return [[NSString stringWithUTF8String:cfgOverride]
            stringByAppendingPathComponent:@"fonts-favorites.plist"];
    }
    const char *xdgCfg = getenv("XDG_CONFIG_HOME");
    NSString *base = (xdgCfg && xdgCfg[0] != '\0')
        ? [NSString stringWithUTF8String:xdgCfg]
        : [NSHomeDirectory() stringByAppendingPathComponent:@".config"];
    return [[base stringByAppendingPathComponent:@"lumenstep"]
        stringByAppendingPathComponent:@"fonts-favorites.plist"];
}

- (id)init {
    self = [super init];
    if (!self) return nil;
    families = [[NSMutableArray alloc] init];
    favorites = [[NSMutableSet alloc] init];
    favoritesPath = [[[self class] defaultFavoritesFilePath] copy];
    userFontsDir = [[[self class] defaultUserFontsDirectory] copy];
    [self loadFavorites];
    [self reloadCatalog];
    return self;
}

- (void)dealloc {
    [families release];
    [favorites release];
    [favoritesPath release];
    [userFontsDir release];
    [super dealloc];
}

- (NSString *)userFontsDirectory { return userFontsDir; }
- (NSArray *)allFamilies { return families; }
- (NSUInteger)totalFaceCount { return totalFaceCount; }

- (void)loadFavorites {
    [favorites removeAllObjects];
    NSArray *saved = [NSArray arrayWithContentsOfFile:favoritesPath];
    if ([saved isKindOfClass:[NSArray class]]) {
        for (id item in saved) {
            if ([item isKindOfClass:[NSString class]] && [(NSString *)item length] > 0) {
                [favorites addObject:item];
            }
        }
    }
}

- (void)saveFavorites {
    NSString *dir = [favoritesPath stringByDeletingLastPathComponent];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:NULL];
    NSArray *sorted = [[favorites allObjects] sortedArrayUsingSelector:@selector(caseInsensitiveCompare:)];
    [sorted writeToFile:favoritesPath atomically:YES];
}

- (BOOL)isFavoriteFamily:(NSString *)familyName {
    if (![familyName length]) return NO;
    return [favorites containsObject:familyName];
}

- (BOOL)toggleFavoriteFamily:(NSString *)familyName {
    if (![familyName length]) return NO;
    BOOL nowFav = NO;
    if ([favorites containsObject:familyName]) {
        [favorites removeObject:familyName];
        nowFav = NO;
    } else {
        [favorites addObject:familyName];
        nowFav = YES;
    }
    [self saveFavorites];
    return nowFav;
}

- (BOOL)isPathUserInstalled:(NSString *)filePath {
    NSString *homeLocal = [NSHomeDirectory() stringByAppendingPathComponent:@".local/share/fonts"];
    NSString *homeDotFonts = [NSHomeDirectory() stringByAppendingPathComponent:@".fonts"];
    return pathIsInsideDirectory(filePath, userFontsDir) ||
           pathIsInsideDirectory(filePath, homeLocal) ||
           pathIsInsideDirectory(filePath, homeDotFonts);
}

static NSInteger compareFamilies(id a, id b, void *ctx) {
    return [[(LFTypefaceFamily *)a name] caseInsensitiveCompare:[(LFTypefaceFamily *)b name]];
}

- (void)reloadCatalog {
    [families removeAllObjects];
    totalFaceCount = 0;

    int status = 0;
    NSString *out = runToolCapture(@"/usr/bin/fc-list",
        [NSArray arrayWithObjects:
            @"--format=%{file}\t%{family}\t%{style}\t%{postscriptname}\t%{fullname}\t%{weight}\t%{slant}\t%{spacing}\t%{fontformat}\t%{foundry}\t%{fontversion}\t%{index}\n",
            nil],
        &status);

    NSMutableDictionary *byFamily = [NSMutableDictionary dictionary];

    if (status == 0 && [out length]) {
        NSArray *lines = [out componentsSeparatedByString:@"\n"];
        for (NSString *line in lines) {
            if (![line length]) continue;
            NSArray *cols = [line componentsSeparatedByString:@"\t"];
            if ([cols count] < 12) continue;

            NSString *file = [cols objectAtIndex:0];
            NSString *fam = firstCommaItem([cols objectAtIndex:1]);
            NSString *sty = firstCommaItem([cols objectAtIndex:2]);
            NSString *ps = firstCommaItem([cols objectAtIndex:3]);
            NSString *full = firstCommaItem([cols objectAtIndex:4]);
            NSInteger wt = [[cols objectAtIndex:5] length] ? [[cols objectAtIndex:5] integerValue] : 80;
            NSInteger sl = [[cols objectAtIndex:6] integerValue];
            NSInteger sp = [[cols objectAtIndex:7] integerValue];
            NSString *fmt = [cols objectAtIndex:8];
            NSString *fnd = [cols objectAtIndex:9];
            NSString *ver = [cols objectAtIndex:10];
            NSInteger idx = [[cols objectAtIndex:11] integerValue];

            if (![fam length] || ![file length]) continue;

            BOOL isUser = [self isPathUserInstalled:file];
            LFTypefaceFace *face = [[[LFTypefaceFace alloc]
                initWithFile:file
                      family:fam
                       style:sty
              postscriptName:ps
                    fullName:full
                      weight:wt
                       slant:sl
                     spacing:sp
                  fontFormat:fmt
                     foundry:fnd
               versionString:ver
                   faceIndex:idx
               userInstalled:isUser] autorelease];

            LFTypefaceFamily *group = [byFamily objectForKey:fam];
            if (!group) {
                group = [[[LFTypefaceFamily alloc] initWithName:fam] autorelease];
                [byFamily setObject:group forKey:fam];
            }
            NSUInteger before = [[group faces] count];
            [group addFace:face];
            if ([[group faces] count] > before) {
                totalFaceCount++;
            }
        }
    }

    // Fallback to NSFontManager if fc-list produced nothing
    if ([byFamily count] == 0) {
        NSFontManager *fm = [NSFontManager sharedFontManager];
        for (NSString *fam in [fm availableFontFamilies]) {
            LFTypefaceFamily *group = [[[LFTypefaceFamily alloc] initWithName:fam] autorelease];
            LFTypefaceFace *face = [[[LFTypefaceFace alloc]
                initWithFile:@""
                      family:fam
                       style:@"Regular"
              postscriptName:fam
                    fullName:fam
                      weight:80
                       slant:0
                     spacing:0
                  fontFormat:@"System"
                     foundry:@"System"
               versionString:@""
                   faceIndex:0
               userInstalled:NO] autorelease];
            [group addFace:face];
            [byFamily setObject:group forKey:fam];
            totalFaceCount++;
        }
    }

    for (LFTypefaceFamily *group in [byFamily allValues]) {
        [group finalizeSorting];
        [families addObject:group];
    }
    [families sortUsingFunction:compareFamilies context:NULL];
}

- (BOOL)family:(LFTypefaceFamily *)fam matchesCollection:(LFCollection)collection {
    switch (collection) {
        case LFCollectionAll: return YES;
        case LFCollectionFavorites: return [self isFavoriteFamily:[fam name]];
        case LFCollectionUser: return [fam hasUserInstalledFace];
        case LFCollectionSans: return [fam classification] == LFCollectionSans;
        case LFCollectionSerif: return [fam classification] == LFCollectionSerif;
        case LFCollectionMonospace: return [fam classification] == LFCollectionMonospace;
        case LFCollectionDisplay: return [fam classification] == LFCollectionDisplay;
    }
    return YES;
}

- (NSArray *)familiesInCollection:(LFCollection)collection matchingQuery:(NSString *)query {
    NSString *q = [[query ?: @"" stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
    NSMutableArray *result = [NSMutableArray array];
    for (LFTypefaceFamily *fam in families) {
        if (![self family:fam matchesCollection:collection]) continue;
        if (![q length]) {
            [result addObject:fam];
            continue;
        }
        BOOL matched = ([[[fam name] lowercaseString] rangeOfString:q].location != NSNotFound) ||
                       ([[[fam classificationLabel] lowercaseString] rangeOfString:q].location != NSNotFound);
        if (!matched) {
            for (LFTypefaceFace *face in [fam faces]) {
                if ([[[face style] lowercaseString] rangeOfString:q].location != NSNotFound ||
                    [[[face foundry] lowercaseString] rangeOfString:q].location != NSNotFound ||
                    [[[face postscriptName] lowercaseString] rangeOfString:q].location != NSNotFound ||
                    [[[face fontFormat] lowercaseString] rangeOfString:q].location != NSNotFound ||
                    [[[[face filePath] lastPathComponent] lowercaseString] rangeOfString:q].location != NSNotFound) {
                    matched = YES;
                    break;
                }
            }
        }
        if (matched) [result addObject:fam];
    }
    return result;
}

- (NSUInteger)countForCollection:(LFCollection)collection {
    NSUInteger count = 0;
    for (LFTypefaceFamily *fam in families) {
        if ([self family:fam matchesCollection:collection]) count++;
    }
    return count;
}

- (BOOL)canRemoveFace:(LFTypefaceFace *)face {
    if (!face || ![[face filePath] length]) return NO;
    return [self isPathUserInstalled:[face filePath]];
}

- (BOOL)installFontFileAtPath:(NSString *)sourcePath
              installedFamily:(NSString **)outFamily
                 installedPath:(NSString **)outPath
                         error:(NSString **)outError {
    if (outFamily) *outFamily = nil;
    if (outPath) *outPath = nil;
    if (outError) *outError = nil;

    if (![sourcePath length]) {
        if (outError) *outError = @"No font file path provided.";
        return NO;
    }

    NSString *ext = [[sourcePath pathExtension] lowercaseString];
    if (![ext isEqualToString:@"ttf"] && ![ext isEqualToString:@"otf"] && ![ext isEqualToString:@"ttc"]) {
        if (outError) *outError = @"Only TrueType (.ttf), OpenType (.otf) and TrueType Collection (.ttc) fonts are supported.";
        return NO;
    }

    struct stat st;
    if (stat([sourcePath fileSystemRepresentation], &st) != 0 || !S_ISREG(st.st_mode)) {
        if (outError) *outError = @"Selected item is not a readable regular file.";
        return NO;
    }
    if (st.st_size < 64 || st.st_size > (32LL * 1024LL * 1024LL)) {
        if (outError) *outError = @"Font file size is out of safe bounds (64 B – 32 MiB).";
        return NO;
    }

    NSFileHandle *fh = [NSFileHandle fileHandleForReadingAtPath:sourcePath];
    NSData *header = [fh readDataOfLength:16];
    [fh closeFile];
    if (!isValidSFNTHeader(header)) {
        if (outError) *outError = @"File header is not a valid TrueType or OpenType font.";
        return NO;
    }

    // Confirm fontconfig parses a valid family name before copying
    int qStatus = 0;
    NSString *qOut = runToolCapture(@"/usr/bin/fc-query",
        [NSArray arrayWithObjects:@"--format=%{family}\n", sourcePath, nil],
        &qStatus);
    NSString *detectedFamily = nil;
    if (qStatus == 0 && [qOut length]) {
        NSArray *lines = [qOut componentsSeparatedByString:@"\n"];
        for (NSString *l in lines) {
            NSString *f = firstCommaItem(l);
            if ([f length]) {
                detectedFamily = f;
                break;
            }
        }
    }
    if (![detectedFamily length]) {
        if (outError) *outError = @"Fontconfig could not verify a valid font family in this file.";
        return NO;
    }

    NSFileManager *fm = [NSFileManager defaultManager];
    NSError *dirErr = nil;
    if (![fm createDirectoryAtPath:userFontsDir withIntermediateDirectories:YES attributes:nil error:&dirErr]) {
        if (outError) *outError = [NSString stringWithFormat:@"Could not create user font folder: %@",
            [dirErr localizedDescription] ?: userFontsDir];
        return NO;
    }

    // Sanitize filename to basename only
    NSString *rawName = [sourcePath lastPathComponent];
    NSMutableString *safeName = [NSMutableString string];
    for (NSUInteger i = 0; i < [rawName length]; i++) {
        unichar c = [rawName characterAtIndex:i];
        if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
            (c >= '0' && c <= '9') || c == '.' || c == '-' || c == '_') {
            [safeName appendFormat:@"%C", c];
        } else {
            [safeName appendString:@"_"];
        }
    }
    while ([safeName hasPrefix:@"."]) {
        [safeName deleteCharactersInRange:NSMakeRange(0, 1)];
    }
    if (![safeName length]) {
        [safeName appendFormat:@"font.%@", ext];
    }

    NSString *destPath = [userFontsDir stringByAppendingPathComponent:safeName];
    if ([fm fileExistsAtPath:destPath]) {
        NSString *stem = [safeName stringByDeletingPathExtension];
        for (int n = 1; n < 1000; n++) {
            NSString *cand = [userFontsDir stringByAppendingPathComponent:
                [NSString stringWithFormat:@"%@-%d.%@", stem, n, ext]];
            if (![fm fileExistsAtPath:cand]) {
                destPath = cand;
                break;
            }
        }
    }

    NSString *tmpPath = [destPath stringByAppendingString:@".tmp"];
    [fm removeItemAtPath:tmpPath error:NULL];
    NSError *copyErr = nil;
    if (![fm copyItemAtPath:sourcePath toPath:tmpPath error:&copyErr]) {
        if (outError) *outError = [NSString stringWithFormat:@"Failed to copy font: %@",
            [copyErr localizedDescription] ?: @"I/O error"];
        return NO;
    }
    chmod([tmpPath fileSystemRepresentation], 0644);
    if (rename([tmpPath fileSystemRepresentation], [destPath fileSystemRepresentation]) != 0) {
        [fm removeItemAtPath:tmpPath error:NULL];
        if (outError) *outError = @"Failed to finalize font installation.";
        return NO;
    }

    // Refresh user fontconfig cache cleanly
    NSString *cacheDir = [NSHomeDirectory() stringByAppendingPathComponent:@".local/share/fonts"];
    if (!pathIsInsideDirectory(destPath, cacheDir)) {
        cacheDir = userFontsDir;
    }
    runToolCapture(@"/usr/bin/fc-cache", [NSArray arrayWithObjects:@"-f", cacheDir, nil], NULL);
    [self reloadCatalog];

    if (outFamily) *outFamily = detectedFamily;
    if (outPath) *outPath = destPath;
    return YES;
}

- (BOOL)removeUserFontFace:(LFTypefaceFace *)face error:(NSString **)outError {
    if (outError) *outError = nil;
    if (![self canRemoveFace:face]) {
        if (outError) *outError = @"System fonts are read-only and cannot be removed.";
        return NO;
    }
    NSString *target = canonicalPath([face filePath]);
    if (![target length] || ![self isPathUserInstalled:target]) {
        if (outError) *outError = @"Refused to remove file outside user font directory.";
        return NO;
    }

    NSError *rmErr = nil;
    if (![[NSFileManager defaultManager] removeItemAtPath:target error:&rmErr]) {
        if (outError) *outError = [NSString stringWithFormat:@"Could not remove font file: %@",
            [rmErr localizedDescription] ?: @"permission denied"];
        return NO;
    }

    NSString *cacheDir = [NSHomeDirectory() stringByAppendingPathComponent:@".local/share/fonts"];
    if (!pathIsInsideDirectory(target, cacheDir)) {
        cacheDir = userFontsDir;
    }
    runToolCapture(@"/usr/bin/fc-cache", [NSArray arrayWithObjects:@"-f", cacheDir, nil], NULL);
    [self reloadCatalog];
    return YES;
}

@end
