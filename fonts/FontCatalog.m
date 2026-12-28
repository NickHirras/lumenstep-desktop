// SPDX-License-Identifier: GPL-2.0-or-later
#define _GNU_SOURCE
#import "FontCatalog.h"
#include <fcntl.h>
#include <dirent.h>
#include <errno.h>
#include <gio/gio.h>
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

// Never promote a redirected font root (including a symlink to a system
// directory) to writable user scope. Legacy ~/.fonts remains supported.
static BOOL userPath(NSString *path) {
    NSString *home = NSHomeDirectory();
    for (NSString *dir in [NSArray arrayWithObjects:@".local/share/fonts", @".fonts", nil]) {
        NSString *prefix = [[home stringByAppendingPathComponent:dir] stringByAppendingString:@"/"];
        if ([path hasPrefix:prefix] && [[path stringByStandardizingPath] isEqual:path]) return YES;
    }
    return NO;
}

static BOOL directPath(NSString *path) {
    char resolved[PATH_MAX];
    const char *name = [path fileSystemRepresentation];
    return name && realpath(name, resolved) && strcmp(resolved, name) == 0;
}

// Walk from home one component at a time, never following a symlink.
static int openUserDirectory(NSString *dir, BOOL create) {
    if (!userPath([dir stringByAppendingPathComponent:@"file"])) return -1;
    int flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC;
    int fd = open([NSHomeDirectory() fileSystemRepresentation], flags);
    NSString *relative = [dir substringFromIndex:[NSHomeDirectory() length]+1];
    for (NSString *part in [relative pathComponents]) {
        if (fd < 0) return -1;
        const char *name = [part fileSystemRepresentation];
        if (!strcmp(name, "..") || !strcmp(name, "/")) { close(fd); return -1; }
        if (create) mkdirat(fd, name, 0755);
        int next = openat(fd, name, flags);
        close(fd);
        fd = next;
    }
    return fd;
}

// The file in this folder that holds the same bytes, whatever it is called.
static NSString *sameFile(int directory, int fd, off_t size) {
    int copy = openat(directory,".",O_RDONLY|O_DIRECTORY|O_CLOEXEC);
    DIR *listing = copy < 0 ? NULL : fdopendir(copy);
    if (!listing) { if (copy >= 0) close(copy); return nil; }
    NSString *found = nil;
    struct dirent *entry;
    while (!found && (entry = readdir(listing))) {
        struct stat st;
        if (fstatat(directory,entry->d_name,&st,AT_SYMLINK_NOFOLLOW) || !S_ISREG(st.st_mode) || st.st_size != size) continue;
        int other = openat(directory,entry->d_name,O_RDONLY|O_NONBLOCK|O_NOFOLLOW|O_CLOEXEC);
        if (other < 0) continue;
        char ours[65536], theirs[65536];
        off_t at = 0;
        while (at < size) {
            ssize_t n = pread(fd,ours,MIN((off_t)sizeof ours,size-at),at);
            if (n <= 0 || pread(other,theirs,n,at) != n || memcmp(ours,theirs,n)) break;
            at += n;
        }
        close(other);
        if (at == size) found = [[NSFileManager defaultManager]
            stringWithFileSystemRepresentation:entry->d_name length:strlen(entry->d_name)];
    }
    closedir(listing);
    return found;
}

static NSString *stringValue(FcPattern *pattern, const char *key) {
    FcChar8 *value;
    if (FcPatternGetString(pattern,key,0,&value) != FcResultMatch) return @"";
    return [NSString stringWithUTF8String:(const char *)value] ?: @"";
}
static int intValue(FcPattern *pattern,const char *key,int fallback) {
    int value;
    return FcPatternGetInteger(pattern,key,0,&value) == FcResultMatch ? value : fallback;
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
    struct stat info;
    if (stat([path fileSystemRepresentation], &info) || !S_ISREG(info.st_mode) ||
        info.st_size > 64 * 1024 * 1024) return nil;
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

@implementation LFTypefaceFace
- (id)initWithPattern:(FcPattern *)pattern {
    if (!(self = [super init])) return nil;
    family = [stringValue(pattern,FC_FAMILY) copy];
    filePath = [stringValue(pattern,FC_FILE) copy];
    NSString *label = stringValue(pattern,FC_STYLE);
    style = [([label length] ? label : @"Regular") copy];
    postscriptName = [stringValue(pattern,FC_POSTSCRIPT_NAME) copy];
    fullName = [stringValue(pattern,FC_FULLNAME) copy];
    fontFormat = [stringValue(pattern,FC_FONTFORMAT) copy];
    foundry = [stringValue(pattern,FC_FOUNDRY) copy];
    versionString = [[NSString alloc] initWithFormat:@"%d",intValue(pattern,FC_FONTVERSION,0)];
    weight = intValue(pattern,FC_WEIGHT,FC_WEIGHT_REGULAR);
    slant = intValue(pattern,FC_SLANT,0);
    spacing = intValue(pattern,FC_SPACING,0);
    faceIndex = intValue(pattern,FC_INDEX,0);
    if (!lstat([filePath fileSystemRepresentation],&identity)) {
        fileSizeBytes = identity.st_size;
        userInstalled = userPath(filePath) && directPath(filePath) &&
            S_ISREG(identity.st_mode) && identity.st_uid == geteuid();
    }
    FcCharSet *chars;
    if (FcPatternGetCharSet(pattern,FC_CHARSET,0,&chars) == FcResultMatch) {
        coverage = FcCharSetCopy(chars);
        glyphCount = FcCharSetCount(chars);
    }
    FcChar8 *lang = FcPatternFormat(pattern,(const FcChar8 *)"%{lang}");
    if (lang && *lang) languages = [[[NSString stringWithUTF8String:(const char *)lang]
        componentsSeparatedByString:@"|"] copy];
    if (lang) FcStrFree(lang);
    return self;
}

- (BOOL)covers:(unichar)character { return coverage && FcCharSetHasChar(coverage,character); }

- (BOOL)matches:(NSString *)query {
    if (![query length]) return YES;
    for (NSString *s in [NSArray arrayWithObjects:[self fullName],style,foundry,postscriptName,
        fontFormat,[filePath lastPathComponent],nil])
        if ([s rangeOfString:query options:NSCaseInsensitiveSearch].location!=NSNotFound) return YES;
    return NO;
}

- (BOOL)matchesFile {
    struct stat current;
    return userInstalled && directPath(filePath) && !lstat([filePath fileSystemRepresentation],&current) &&
        current.st_dev == identity.st_dev && current.st_ino == identity.st_ino &&
        current.st_ctim.tv_sec == identity.st_ctim.tv_sec &&
        current.st_ctim.tv_nsec == identity.st_ctim.tv_nsec && current.st_size == identity.st_size;
}

- (void)dealloc {
    if (coverage) FcCharSetDestroy(coverage);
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

- (BOOL)metadataLoaded { return __atomic_load_n(&metadataLoaded,__ATOMIC_ACQUIRE); }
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
    if ([self metadataLoaded]) return;

    if ([filePath length]) {
        NSDictionary *sfnt = parseSFNTNameTable(filePath, faceIndex & 0xffff);
        if (sfnt) {
            copyrightNotice = [[sfnt objectForKey:[NSNumber numberWithUnsignedShort:0]] copy];
            sfntVersion = [[sfnt objectForKey:[NSNumber numberWithUnsignedShort:5]] copy];
            manufacturer = [[sfnt objectForKey:[NSNumber numberWithUnsignedShort:8]] copy];
            designer = [[sfnt objectForKey:[NSNumber numberWithUnsignedShort:9]] copy];
            licenseInfo = [[sfnt objectForKey:[NSNumber numberWithUnsignedShort:13]] copy];
        }
    }
    __atomic_store_n(&metadataLoaded,YES,__ATOMIC_RELEASE);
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
    // Deduplicate identical face indexes within a file
    for (LFTypefaceFace *existing in faces) {
        if ([existing faceIndex] == [face faceIndex] &&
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
    NSInteger order = [[fa style] caseInsensitiveCompare:[fb style]];
    if (!order) order = [[fa filePath] compare:[fb filePath]];
    return order ?: [fa faceIndex] - [fb faceIndex];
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
- (BOOL)setAsideDamagedFavorites;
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
    cancellation = g_cancellable_new();
    [self loadFavorites];
    return self;
}

- (void)dealloc {
    g_object_unref(cancellation);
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

- (BOOL)saveFavorites {
    NSString *dir = [favoritesPath stringByDeletingLastPathComponent];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:NULL];
    NSArray *sorted = [[favorites allObjects] sortedArrayUsingSelector:@selector(caseInsensitiveCompare:)];
    return [sorted writeToFile:favoritesPath atomically:YES];
}

- (BOOL)isFavoriteFamily:(NSString *)familyName {
    if (![familyName length]) return NO;
    return [favorites containsObject:familyName];
}

- (BOOL)toggleFavoriteFamily:(NSString *)familyName {
    if (![familyName length]) return NO;
    BOOL nowFav = ![favorites containsObject:familyName];
    NSFileManager *files = [NSFileManager defaultManager];
    if ([files fileExistsAtPath:favoritesPath]) {
        // Another window may have saved since: change its list, not an old copy of it.
        if ([NSArray arrayWithContentsOfFile:favoritesPath]) [self loadFavorites];
        // A damaged list cannot be read or added to. It stays beside the new one.
        else if (![self setAsideDamagedFavorites]) return !nowFav;
    }
    NSSet *before = [[favorites copy] autorelease];
    if (nowFav) [favorites addObject:familyName];
    else [favorites removeObject:familyName];
    if ([self saveFavorites]) return nowFav;
    [favorites setSet:before];
    return !nowFav;
}

- (BOOL)setAsideDamagedFavorites {
    NSString *stem = [[favoritesPath stringByDeletingPathExtension] stringByAppendingString:@"-damaged"];
    for (int i=0; i<100; i++) {
        NSString *aside = [i ? [NSString stringWithFormat:@"%@-%d",stem,i] : stem stringByAppendingPathExtension:@"plist"];
        // Link, then unlink: a file that is already there is never replaced.
        if (!link([favoritesPath fileSystemRepresentation],[aside fileSystemRepresentation]))
            return !unlink([favoritesPath fileSystemRepresentation]);
        if (errno != EEXIST) return NO;
    }
    return NO;
}

static NSInteger compareFamilies(id a, id b, void *ctx) {
    return [[(LFTypefaceFamily *)a name] caseInsensitiveCompare:[(LFTypefaceFamily *)b name]];
}

- (BOOL)reloadCatalog {
    // Read typed fields, including coverage for each TTC face. Tabs, commas
    // and newlines in untrusted names must never become record delimiters.
    FcConfig *config = FcInitLoadConfigAndFonts();
    if (!config) return NO;
    FcFontSet *set = FcConfigGetFonts(config,FcSetSystem);
    NSMutableDictionary *byFamily = [NSMutableDictionary dictionary];
    for (int i=0; set && i<set->nfont; i++) {
        LFTypefaceFace *face = [[[LFTypefaceFace alloc] initWithPattern:set->fonts[i]] autorelease];
        NSString *name = [face family];
        if (![name length] || ![[face filePath] length]) continue;
        LFTypefaceFamily *group = [byFamily objectForKey:name];
        if (!group) {
            group = [[[LFTypefaceFamily alloc] initWithName:name] autorelease];
            [byFamily setObject:group forKey:name];
        }
        [group addFace:face];
    }
    FcConfigDestroy(config);
    if (![byFamily count]) return NO;
    [families removeAllObjects];
    totalFaceCount = 0;
    for (LFTypefaceFamily *group in [byFamily allValues]) {
        [group finalizeSorting];
        [families addObject:group];
        totalFaceCount += [[group faces] count];
    }
    [families sortUsingFunction:compareFamilies context:NULL];
    return YES;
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
                if (collection == LFCollectionUser && ![face isUserInstalled]) continue;
                if ([face matches:q]) {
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
    return [face isUserInstalled] && userPath([face filePath]) && [face matchesFile];
}

- (void)cancel { g_cancellable_cancel(cancellation); }

- (BOOL)refreshCache:(NSString *)directory {
    if (!directPath(directory) || !userPath([directory stringByAppendingPathComponent:@"file"])) return NO;
    // A cache object in memory does not prove that writing the disk cache
    // succeeded. Check the tool's exit status, on the catalog worker.
    if (g_cancellable_is_cancelled(cancellation)) return NO;
    GSubprocess *task = g_subprocess_new(G_SUBPROCESS_FLAGS_STDOUT_SILENCE|G_SUBPROCESS_FLAGS_STDERR_SILENCE,
        NULL,"/usr/bin/fc-cache","-f","--",[directory fileSystemRepresentation],NULL);
    if (!task) return NO;
    BOOL ok = g_subprocess_wait_check(task,cancellation,NULL);
    if (g_cancellable_is_cancelled(cancellation)) {
        g_subprocess_force_exit(task);
        g_subprocess_wait(task,NULL,NULL);
    }
    g_object_unref(task);
    return ok;
}

- (BOOL)installFontFileAtPath:(NSString *)sourcePath installedFamily:(NSString **)outFamily
                installedPath:(NSString **)outPath error:(NSString **)outError {
    NSString *ext = [[sourcePath pathExtension] lowercaseString];
    NSString *problem = @"Choose a .ttf, .otf or .ttc font.";
    int source = -1, directory = -1, temporary = -1;
    NSString *name = nil, *detected = nil;
    BOOL installed = NO;
    struct stat st;
    alreadyInstalled = NO;
    if (outFamily) *outFamily = nil;
    if (outPath) *outPath = nil;
    if (![ext length] || ![[NSArray arrayWithObjects:@"ttf", @"otf", @"ttc", nil] containsObject:ext]) goto done;

    problem = @"Choose a font file of up to 256 MB.";
    source = open([sourcePath fileSystemRepresentation],O_RDONLY|O_NONBLOCK|O_NOFOLLOW|O_CLOEXEC);
    if (source < 0 || fstat(source,&st) || !S_ISREG(st.st_mode) ||
        st.st_size < 64 || st.st_size > 256*1024*1024) goto done;
    problem = @"Couldn’t copy this font. Check your free space.";
    directory = openUserDirectory(userFontsDir,YES);
    if (directory < 0) goto done;
    // The validated inode is the one we publish. No predictable .tmp name,
    // unchecked second read of the source, or replacement of an existing file.
    temporary = openat(directory,".",O_TMPFILE|O_RDWR|O_CLOEXEC,0600);
    if (temporary < 0) goto done;
    char buffer[65536];
    for (off_t left=st.st_size; left>0;) {
        if (g_cancellable_is_cancelled(cancellation)) { problem = @"Installation canceled."; goto done; }
        ssize_t n = read(source,buffer,MIN((off_t)sizeof buffer,left));
        if (n <= 0 || write(temporary,buffer,n) != n) goto done;
        left -= n;
    }
    if (fsync(temporary)) goto done;
    problem = @"This file isn’t a font, or it is damaged.";
    if (pread(temporary,buffer,16,0) != 16 ||
        !isValidSFNTHeader([NSData dataWithBytes:buffer length:16])) goto done;
    char proc[64];
    snprintf(proc,sizeof proc,"/proc/self/fd/%d",temporary);
    int count = 0;
    FcPattern *pattern = FcFreeTypeQuery((const FcChar8 *)proc,0,NULL,&count);
    if (!pattern) goto done;
    detected = stringValue(pattern,FC_FAMILY);
    FcPatternDestroy(pattern);
    if (![detected length] || !count) goto done;
    if ((name = sameFile(directory,temporary,st.st_size))) {
        alreadyInstalled = installed = YES;
        goto finish;
    }

    NSString *stem = [[sourcePath lastPathComponent] stringByDeletingPathExtension];
    while ([stem hasPrefix:@"."]) stem = [stem substringFromIndex:1];
    if (![stem length]) stem = @"Font";
    problem = @"Could not save this font. Try a shorter or different filename.";
    if (fchmod(temporary,0644)) goto done;
    for (NSUInteger i=0; i<1000; i++) {
        name = i ? [NSString stringWithFormat:@"%@-%lu.%@",stem,(unsigned long)i,ext] :
            [stem stringByAppendingPathExtension:ext];
        if (g_cancellable_is_cancelled(cancellation)) { problem = @"Installation canceled."; goto done; }
        if (!linkat(AT_FDCWD,proc,directory,[name fileSystemRepresentation],AT_SYMLINK_FOLLOW)) {
            installed = YES;
            break;
        }
        if (errno != EEXIST) break;
    }
finish:
    if (installed) {
        if (outFamily) *outFamily = detected;
        if (outPath) *outPath = [userFontsDir stringByAppendingPathComponent:name];
        problem = [self refreshCache:userFontsDir] ? nil : @"Installed. Press Ctrl+R so other apps find it.";
    }
done:
    if (temporary >= 0) close(temporary);
    if (directory >= 0) close(directory);
    if (source >= 0) close(source);
    if (outError) *outError = problem;
    return installed;
}

- (BOOL)alreadyInstalled { return alreadyInstalled; }

- (BOOL)removeUserFontFace:(LFTypefaceFace *)face error:(NSString **)outError {
    if (![self canRemoveFace:face]) {
        if (outError) *outError = @"This file changed or can’t be removed. Press Ctrl+R and try again.";
        return NO;
    }
    GFile *file = g_file_new_for_path([[face filePath] fileSystemRepresentation]);
    BOOL moved = g_file_trash(file,cancellation,NULL);
    g_object_unref(file);
    if (!moved) {
        if (outError) *outError = g_cancellable_is_cancelled(cancellation) ? @"Removal canceled." :
            @"Couldn’t move this font to Trash.";
        return NO;
    }
    BOOL cached = [self refreshCache:[[face filePath] stringByDeletingLastPathComponent]];
    if (outError) *outError = cached ? nil : @"Moved to Trash. Press Ctrl+R so other apps notice.";
    return YES;
}
@end
