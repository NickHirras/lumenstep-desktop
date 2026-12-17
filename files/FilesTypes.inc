// SPDX-License-Identifier: GPL-2.0-or-later
// Shared types, glyphs, helpers and tab model for the Lumen Files viewer.

static BOOL installedSession(void) { return getenv("LUMEN_INSTALLED") != NULL; }

#import "Drive.inc"

static NSString *documentsRoot(void)
{
    if (installedSession()) return NSHomeDirectory();
    if (getenv("LUMEN_PERSONAL")) {
        return [[NSHomeDirectory() stringByAppendingPathComponent:@"Documents"] stringByResolvingSymlinksInPath];
    }
    return @"/tmp/Studio";
}

static NSString *navigationRoot(void)
{
    return installedSession() ? @"/" : [documentsRoot() stringByResolvingSymlinksInPath];
}

static BOOL isInsideRoot(NSString *path)
{
    if (![path length]) return NO;
    if (installedSession()) return [path isAbsolutePath];
    NSString *root = [documentsRoot() stringByResolvingSymlinksInPath];
    NSString *real = [path stringByResolvingSymlinksInPath];
    return [real isEqual:root] || [real hasPrefix:[root stringByAppendingString:@"/"]];
}

static BOOL isStrictlyInsideRoot(NSString *path)
{
    if (![path length]) return NO;
    if (installedSession()) return [path isAbsolutePath] && ![[path stringByResolvingSymlinksInPath] isEqual:@"/"];
    NSString *root = [documentsRoot() stringByResolvingSymlinksInPath];
    NSString *real = [path stringByResolvingSymlinksInPath];
    return [real hasPrefix:[root stringByAppendingString:@"/"]];
}

static BOOL isDescendantOrSame(NSString *candidate, NSString *ancestor)
{
    if (![candidate length] || ![ancestor length]) return NO;
    NSString *c = [candidate stringByResolvingSymlinksInPath];
    NSString *a = [ancestor stringByResolvingSymlinksInPath];
    return [c isEqual:a] || [c hasPrefix:[a stringByAppendingString:@"/"]];
}

static const CGFloat Rail = 192, Preview = 266, Toolbar = 63, Footer = 32, TabBarHeight = 32;
static const int Ink = 0x242c39, Muted = 0x697488, Blue = 0x1272ce, Border = 0xe2e7ee;

typedef enum {
    Back, Forward, Up, Home, Folder, Image, Document, Archive,
    List, Grid, Columns, Search, Chevron, Plus, SidebarRight, Close, Pin, Package,
    Video, Audio, Copy
} Glyph;

typedef enum {
    ViewList = 0,
    ViewGrid = 1,
    ViewColumns = 2
} FilesViewMode;

typedef enum {
    SortByName = 0,
    SortByKind = 1,
    SortByDate = 2
} FilesSortKey;

typedef enum {
    DropTargetNone = 0,
    DropTargetFolder = 1,
    DropTargetPinFavorite = 2
} FilesDropTargetKind;

static void stroke(NSBezierPath *path, int color, CGFloat width)
{
    [path setLineWidth:width];
    [path setLineCapStyle:NSRoundLineCapStyle];
    [path setLineJoinStyle:NSRoundLineJoinStyle];
    [LMColor(color) setStroke];
    [path stroke];
}

static void glyph(Glyph kind, CGFloat x, CGFloat y, int color)
{
    NSBezierPath *p = [NSBezierPath bezierPath];
#define M(a,b) [p moveToPoint:NSMakePoint(x+(a), y+(b))]
#define L(a,b) [p lineToPoint:NSMakePoint(x+(a), y+(b))]
    switch (kind) {
        case Back: M(10,3); L(5,8); L(10,13); break;
        case Forward: case Chevron: M(6,3); L(11,8); L(6,13); break;
        case Up: M(3,9); L(8,4); L(13,9); M(8,4); L(8,14); break;
        case Home: M(1,8); L(8,2); L(15,8); M(3,7); L(3,14); L(13,14); L(13,7); break;
        case Folder: M(1,13); L(1,3); L(6,3); L(8,5); L(15,5); L(15,13); [p closePath]; break;
        case Image: [p appendBezierPathWithRoundedRect:NSMakeRect(x+1,y+2,14,12) xRadius:2 yRadius:2];
            M(2,12); L(6,8); L(9,11); L(11,9); L(14,12);
            [p appendBezierPathWithOvalInRect:NSMakeRect(x+10,y+5,2,2)]; break;
        case Document: M(3,1); L(9,1); L(13,5); L(13,15); L(3,15); [p closePath];
            M(9,1); L(9,5); L(13,5); M(5.5,8); L(10.5,8); M(5.5,11); L(10.5,11); break;
        case Archive: M(2,6); L(2,14); L(14,14); L(14,6); M(6,9); L(10,9);
            [p appendBezierPathWithRect:NSMakeRect(x+1,y+2,14,4)]; break;
        case List:
            for (int i=0; i<3; i++) { M(2,4+i*4); L(3,4+i*4); M(6,4+i*4); L(14,4+i*4); }
            break;
        case Grid:
            for (int i=0; i<4; i++) [p appendBezierPathWithRoundedRect:NSMakeRect(x+2+(i%2)*7,y+2+(i/2)*7,5,5) xRadius:1 yRadius:1];
            break;
        case Columns:
            [p appendBezierPathWithRoundedRect:NSMakeRect(x+1.5,y+2,13,12) xRadius:1.5 yRadius:1.5];
            M(6,2); L(6,14); M(10.5,2); L(10.5,14);
            break;
        case Search:
            [p appendBezierPathWithOvalInRect:NSMakeRect(x+2,y+2,8,8)]; M(9,9); L(14,14); break;
        case Plus:
            M(8,3); L(8,13); M(3,8); L(13,8); break;
        case SidebarRight:
            [p appendBezierPathWithRoundedRect:NSMakeRect(x+1.5,y+2.5,13,11) xRadius:2 yRadius:2];
            M(10.5,2.5); L(10.5,13.5);
            break;
        case Close:
            M(4.5,4.5); L(11.5,11.5); M(11.5,4.5); L(4.5,11.5); break;
        case Pin:
            M(8,2); L(11,5); L(9.5,9.5); L(12,11); L(4,11); L(6.5,9.5); L(5,5); [p closePath];
            M(8,11); L(8,14.5); break;
        case Package:
            M(8,1.5); L(14,4.5); L(14,11.5); L(8,14.5); L(2,11.5); L(2,4.5); [p closePath];
            M(2,4.5); L(8,7.5); L(14,4.5); M(8,7.5); L(8,14.5); break;
        case Video:
            [p appendBezierPathWithRoundedRect:NSMakeRect(x+1,y+2.5,14,11) xRadius:2 yRadius:2];
            M(6.4,5.4); L(11.4,8); L(6.4,10.6); [p closePath]; break;
        case Audio:
            M(5.8,11.8); L(5.8,4.0); L(12.8,2.8); L(12.8,10.6);
            [p appendBezierPathWithOvalInRect:NSMakeRect(x+2.6,y+10.4,3.4,2.6)];
            [p appendBezierPathWithOvalInRect:NSMakeRect(x+9.6,y+9.2,3.4,2.6)]; break;
        case Copy:
            [p appendBezierPathWithRoundedRect:NSMakeRect(x+5.5,y+5.0,8.5,9.5) xRadius:1.6 yRadius:1.6];
            M(4.0,11.5); L(3.2,11.5); L(2.2,10.5); L(2.2,3.0); L(3.2,2.0); L(10.0,2.0); L(11.0,3.0); L(11.0,3.6);
            break;
    }
#undef M
#undef L
    stroke(p, color, 1.45);
}

static NSString *extension(FSNode *node)
{
    return [[displayNodeName(node) pathExtension] lowercaseString];
}

static BOOL isImageExtension(NSString *ext)
{
    return [[NSArray arrayWithObjects:@"png", @"jpg", @"jpeg", @"gif", @"tif", @"tiff", @"bmp", @"ico", @"icns", nil]
            containsObject:ext];
}

static BOOL isVideoExtension(NSString *ext)
{
    return [[NSArray arrayWithObjects:@"mp4", @"m4v", @"mov", @"mkv", @"webm", @"avi",
             @"ogv", @"mpeg", @"mpg", @"ts", @"flv", @"wmv", @"3gp", nil]
            containsObject:ext];
}

static BOOL isAudioExtension(NSString *ext)
{
    return [[NSArray arrayWithObjects:@"mp3", @"m4a", @"aac", @"wav", @"flac", @"ogg",
             @"oga", @"opus", @"aif", @"aiff", @"wma", @"mka", nil]
            containsObject:ext];
}

static BOOL isMediaExtension(NSString *ext)
{
    return isVideoExtension(ext) || isAudioExtension(ext);
}

static NSString *formatMediaDuration(double seconds)
{
    if (!isfinite(seconds) || seconds < 0.0) return @"0:00";
    long total = (long)floor(seconds + 0.0001);
    long h = total / 3600;
    long m = (total % 3600) / 60;
    long s = total % 60;
    if (h > 0) return [NSString stringWithFormat:@"%ld:%02ld:%02ld", h, m, s];
    return [NSString stringWithFormat:@"%ld:%02ld", m, s];
}

static BOOL isTextExtension(NSString *ext)
{
    return [[NSArray arrayWithObjects:@"txt", @"md", @"markdown", @"mdown", @"mkd", @"rtf", @"m", @"h", @"c", @"py", @"sh",
             @"json", @"plist", @"xml", @"html", @"css", @"js", @"yml", @"yaml", @"ini", @"cfg", @"conf", @"log", nil]
            containsObject:ext];
}

static BOOL isMarkdownExtension(NSString *ext)
{
    return [[NSArray arrayWithObjects:@"md", @"markdown", @"mdown", @"mkd", nil] containsObject:ext];
}

static BOOL isCodeExtension(NSString *ext)
{
    return [[NSArray arrayWithObjects:@"m", @"h", @"c", @"py", @"sh", @"json", @"plist", @"xml",
             @"html", @"css", @"js", @"yml", @"yaml", @"ini", @"cfg", @"conf", @"log", nil]
            containsObject:ext];
}

static NSString *kind(FSNode *node)
{
    if ([node isDirectory]) return @"Folder";
    if (driveRoot([node path]) && [extension(node) isEqual:@"url"]) return @"Web shortcut";
    NSDictionary *types = [NSDictionary dictionaryWithObjectsAndKeys:
        @"PNG image", @"png",
        @"JPEG image", @"jpg",
        @"JPEG image", @"jpeg",
        @"GIF image", @"gif",
        @"TIFF image", @"tiff",
        @"TIFF image", @"tif",
        @"Vector image", @"svg",
        @"Rich text", @"rtf",
        @"Plain text", @"txt",
        @"Markdown", @"md",
        @"Markdown", @"markdown",
        @"Markdown", @"mdown",
        @"Markdown", @"mkd",
        @"Debian package", @"deb",
        @"Archive", @"tar",
        @"Archive", @"gz",
        @"Archive", @"zip",
        @"Shell script", @"sh",
        @"Python script", @"py",
        @"Objective-C", @"m",
        @"Header", @"h",
        @"JSON", @"json",
        @"MPEG-4 movie", @"mp4",
        @"M4V movie", @"m4v",
        @"QuickTime movie", @"mov",
        @"Matroska video", @"mkv",
        @"WebM video", @"webm",
        @"AVI video", @"avi",
        @"Ogg video", @"ogv",
        @"MPEG video", @"mpeg",
        @"MPEG video", @"mpg",
        @"MPEG transport stream", @"ts",
        @"Flash video", @"flv",
        @"Windows Media video", @"wmv",
        @"3GP video", @"3gp",
        @"MP3 audio", @"mp3",
        @"MPEG-4 audio", @"m4a",
        @"AAC audio", @"aac",
        @"WAV audio", @"wav",
        @"FLAC audio", @"flac",
        @"Ogg audio", @"ogg",
        @"Ogg audio", @"oga",
        @"Opus audio", @"opus",
        @"AIFF audio", @"aif",
        @"AIFF audio", @"aiff",
        @"Windows Media audio", @"wma",
        @"Matroska audio", @"mka",
        nil];
    return [types objectForKey:extension(node)] ?: @"Document";
}

static Glyph nodeGlyph(FSNode *node)
{
    if ([node isDirectory]) return Folder;
    NSString *ext = extension(node);
    if (isImageExtension(ext) || [ext isEqual:@"svg"]) return Image;
    if (isVideoExtension(ext)) return Video;
    if (isAudioExtension(ext)) return Audio;
    if ([ext isEqual:@"deb"]) return Package;
    if ([ext isEqual:@"zip"] || [ext isEqual:@"tar"] || [ext isEqual:@"gz"]) return Archive;
    return Document;
}

static void nodeIcon(FSNode *node, CGFloat x, CGFloat y, CGFloat size)
{
    Glyph g = nodeGlyph(node);
    int fill = g==Folder ? 0xe1efff
             : (g==Image ? 0xeee9ff
             : (g==Video ? 0xfbe9ec
             : (g==Audio ? 0xe4f5f4
             : (g==Package ? 0xe6f4ec : 0xeaf0f6))));
    int ink  = g==Folder ? Blue
             : (g==Image ? 0x6f50bf
             : (g==Video ? 0xc63a5c
             : (g==Audio ? 0x167c78
             : (g==Package ? 0x1d7a4c : 0x52708b))));
    LMFill(NSMakeRect(x,y,size,size),fill,size>40?12:(size<24?5:6));
    CGFloat factor = size>40 ? 2.0 : (size<24 ? 0.78 : 1.0);
    [NSGraphicsContext saveGraphicsState];
    NSAffineTransform *transform=[NSAffineTransform transform];
    [transform translateXBy:x+(size-16*factor)/2 yBy:y+(size-16*factor)/2];
    [transform scaleBy:factor];
    [transform concat];
    glyph(g,0,0,ink);
    [NSGraphicsContext restoreGraphicsState];
}

static NSString *formatDate(FSNode *node, BOOL full)
{
    NSDate *date = [node modificationDate];
    if (!date) return @"—";
    NSDateFormatter *formatter=[[[NSDateFormatter alloc] init] autorelease];
    [formatter setLocale:[[[NSLocale alloc] initWithLocaleIdentifier:@"en_US"] autorelease]];
    [formatter setDateFormat:full ? @"MMMM d, yyyy" : @"MMM d, yyyy"];
    return [formatter stringFromDate:date];
}

static NSString *formatPermissions(FSNode *node)
{
    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL read = [fm isReadableFileAtPath:[node path]];
    BOOL write = [fm isWritableFileAtPath:[node path]];
    if (read) return write ? @"Read & Write" : @"Read Only";
    return write ? @"Write Only" : @"No Access";
}

static NSString *relativeDisplayPath(NSString *path)
{
    NSString *root = [documentsRoot() stringByResolvingSymlinksInPath];
    NSString *real = [path stringByResolvingSymlinksInPath];
    root = driveRoot(real) ?: root;
    NSString *rootName = displayPathName(root);
    if ([real isEqual:root]) return rootName;
    if ([real hasPrefix:[root stringByAppendingString:@"/"]]) {
        NSString *rel = [real substringFromIndex:[root length] + 1];
        NSArray *parts = [rel pathComponents];
        return [NSString stringWithFormat:@"%@ / %@", rootName, [parts componentsJoinedByString:@" / "]];
    }
    return installedSession() ? real : [real lastPathComponent];
}

static NSString *extractTextPreview(FSNode *node, NSUInteger *outLineCount)
{
    if (outLineCount) *outLineCount = 0;
    if (!node || [node isDirectory] || [node isLink]) return nil;
    if ([node fileSize] > 1024 * 1024) return nil;
    NSString *ext = extension(node);
    if (!isTextExtension(ext)) return nil;
    NSData *data = [NSData dataWithContentsOfFile:[node path]];
    if (!data || ![data length]) return nil;
    NSString *plain = nil;
    if ([ext isEqual:@"rtf"]) {
        NSAttributedString *attr = [[[NSAttributedString alloc] initWithRTF:data documentAttributes:NULL] autorelease];
        plain = [attr string];
    } else {
        if (memchr([data bytes], '\0', [data length]) != NULL) return nil;
        plain = [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
    }
    if (![plain length]) return nil;
    if (outLineCount) {
        NSArray *lines = [plain componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];
        NSUInteger count = [lines count];
        while (count > 0 && ![[lines objectAtIndex:count - 1] length]) count--;
        *outLineCount = MAX(1, count);
    }
    return plain;
}

typedef struct {
    FilesSortKey key;
    BOOL ascending;
} SortContext;

static NSInteger compareNodes(id left, id right, void *ctx)
{
    SortContext *sc = (SortContext *)ctx;
    FilesSortKey key = sc ? sc->key : SortByName;
    BOOL ascending = sc ? sc->ascending : YES;
    if ([left isDirectory] != [right isDirectory]) {
        return [left isDirectory] ? NSOrderedAscending : NSOrderedDescending;
    }
    NSComparisonResult res = NSOrderedSame;
    if (key == SortByKind) {
        res = [kind(left) localizedCaseInsensitiveCompare:kind(right)];
    } else if (key == SortByDate) {
        NSDate *ld = [left modificationDate];
        NSDate *rd = [right modificationDate];
        if (ld && rd) res = [ld compare:rd];
    }
    if (res == NSOrderedSame) {
        res = [displayNodeName(left) localizedCaseInsensitiveCompare:displayNodeName(right)];
    }
    if (!ascending && res != NSOrderedSame) {
        res = (res == NSOrderedAscending) ? NSOrderedDescending : NSOrderedAscending;
    }
    return res;
}

static NSArray *favorites(void)
{
    if (installedSession()) {
        NSMutableArray *names = [NSMutableArray arrayWithObjects:@"Home", @"Documents", @"Pictures", @"Downloads", @"File System", nil];
        if (driveRoots) [names addObjectsFromArray:[[driveRoots allKeys] sortedArrayUsingSelector:@selector(compare:)]];
        for (NSString *entry in [NSArray arrayWithObjects:@"Devices", @"Mounts", @"Network", @"Trash", nil]) {
            NSString *path = nil;
            if ([entry isEqual:@"Devices"]) path = @"/media";
            if ([entry isEqual:@"Mounts"]) path = @"/mnt";
            if ([entry isEqual:@"Network"]) path = [NSString stringWithFormat:@"%s/gvfs", getenv("XDG_RUNTIME_DIR")];
            if ([entry isEqual:@"Trash"]) path = [NSString stringWithUTF8String:getenv("LUMEN_TRASH") ?: ""];
            BOOL dir = NO;
            if ([[NSFileManager defaultManager] fileExistsAtPath:path isDirectory:&dir] && dir) [names addObject:entry];
        }
        return names;
    }
    return [NSArray arrayWithObjects:[documentsRoot() lastPathComponent], @"Projects", @"Assets", @"Notes", @"Archive", nil];
}

static NSString *favoritePath(NSString *name)
{
    if (installedSession()) {
        if ([driveRoots objectForKey:name]) return [[driveRoots objectForKey:name] objectForKey:@"path"];
        if ([name isEqual:@"Home"]) return NSHomeDirectory();
        if ([name isEqual:@"File System"]) return @"/";
        if ([name isEqual:@"Devices"]) return @"/media";
        if ([name isEqual:@"Mounts"]) return @"/mnt";
        if ([name isEqual:@"Network"]) return [NSString stringWithFormat:@"%s/gvfs", getenv("XDG_RUNTIME_DIR")];
        const char *dir = getenv([[@"LUMEN_" stringByAppendingString:[name uppercaseString]] UTF8String]);
        if (dir && dir[0] == '/') return [NSString stringWithUTF8String:dir];
    }
    return [name isEqual:[documentsRoot() lastPathComponent]] ? documentsRoot() : [documentsRoot() stringByAppendingPathComponent:name];
}

static CGFloat favoriteY(NSUInteger index)
{
    return (LMHeaderClass() ? 46 : 0) + (index >= 4 ? 237 + (index - 4) * 34 : 51 + index * 34);
}

static CGFloat pinnedSectionY(void)
{
    return favoriteY([favorites() count] - 1) + 52;
}

static CGFloat pinnedItemY(NSUInteger index)
{
    return pinnedSectionY() + 24 + index * 34;
}

static BOOL isBuiltInFavoritePath(NSString *path)
{
    NSString *real = [path stringByResolvingSymlinksInPath];
    for (NSString *name in favorites()) {
        if ([[favoritePath(name) stringByResolvingSymlinksInPath] isEqual:real]) return YES;
    }
    return NO;
}

static NSString *uniqueDestinationPath(NSString *destDir, NSString *filename)
{
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *candidate = [destDir stringByAppendingPathComponent:filename];
    if (![fm fileExistsAtPath:candidate]) return candidate;
    NSString *ext = [filename pathExtension];
    NSString *stem = [ext length] ? [filename stringByDeletingPathExtension] : filename;
    // Avoid chaining " copy copy" when duplicating an existing copy.
    if ([stem hasSuffix:@" copy"]) {
        stem = [stem substringToIndex:[stem length] - 5];
    } else {
        NSRange copyRange = [stem rangeOfString:@" copy " options:NSBackwardsSearch];
        if (copyRange.location != NSNotFound && NSMaxRange(copyRange) < [stem length]) {
            NSString *tail = [stem substringFromIndex:NSMaxRange(copyRange)];
            BOOL allDigits = YES;
            for (NSUInteger j = 0; j < [tail length]; j++) {
                unichar ch = [tail characterAtIndex:j];
                if (ch < '0' || ch > '9') { allDigits = NO; break; }
            }
            if (allDigits) stem = [stem substringToIndex:copyRange.location];
        }
    }
    for (NSUInteger i = 1; i < 1000; i++) {
        NSString *suffix = (i == 1) ? @" copy" : [NSString stringWithFormat:@" copy %lu", (unsigned long)i];
        NSString *name = [ext length] ? [NSString stringWithFormat:@"%@%@.%@", stem, suffix, ext]
                                      : [stem stringByAppendingString:suffix];
        candidate = [destDir stringByAppendingPathComponent:name];
        if (![fm fileExistsAtPath:candidate]) return candidate;
    }
    return candidate;
}

static NSString *uniqueNewFolderPath(NSString *destDir)
{
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *base = @"Untitled Folder";
    NSString *candidate = [destDir stringByAppendingPathComponent:base];
    if (![fm fileExistsAtPath:candidate]) return candidate;
    for (NSUInteger i = 2; i < 1000; i++) {
        candidate = [destDir stringByAppendingPathComponent:
            [NSString stringWithFormat:@"%@ %lu", base, (unsigned long)i]];
        if (![fm fileExistsAtPath:candidate]) return candidate;
    }
    return candidate;
}

static BOOL isProtectedItemPath(NSString *path)
{
    if (![path length]) return YES;
    NSString *real = [path stringByResolvingSymlinksInPath];
    // Studio sidebar shortcuts are ordinary sample folders.
    if (!isStrictlyInsideRoot(real) || (installedSession() && isBuiltInFavoritePath(real))) return YES;
    NSString *parent = [real stringByDeletingLastPathComponent];
    NSFileManager *fm = [NSFileManager defaultManager];
    return ![fm isWritableFileAtPath:parent] || ![fm isExecutableFileAtPath:parent];
}

static BOOL isTrashDirectory(NSString *path)
{
    if (!installedSession() || ![path length]) return NO;
    const char *env = getenv("LUMEN_TRASH");
    if (!env || !env[0]) return NO;
    NSString *trash = [[NSString stringWithUTF8String:env] stringByResolvingSymlinksInPath];
    return [[path stringByResolvingSymlinksInPath] isEqual:trash];
}

static NSString *formatByteSize(unsigned long long bytes)
{
    if (bytes < 1024ULL) return [NSString stringWithFormat:@"%llu B", bytes];
    double val = (double)bytes / 1024.0;
    if (val < 1024.0) return [NSString stringWithFormat:@"%.1f KB", val];
    val /= 1024.0;
    if (val < 1024.0) return [NSString stringWithFormat:@"%.1f MB", val];
    val /= 1024.0;
    return [NSString stringWithFormat:@"%.2f GB", val];
}

static NSString *normalizeUserPathInput(NSString *raw, NSString *currentDir)
{
    if (!raw) return nil;
    NSString *s = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([s length] >= 2) {
        unichar first = [s characterAtIndex:0];
        unichar last = [s characterAtIndex:[s length] - 1];
        if ((first == '"' && last == '"') || (first == '\'' && last == '\'')) {
            s = [s substringWithRange:NSMakeRange(1, [s length] - 2)];
        }
    }
    if (![s length]) return nil;
    if ([s isEqual:@"~"]) {
        s = installedSession() ? NSHomeDirectory() : documentsRoot();
    } else if ([s hasPrefix:@"~/"]) {
        NSString *home = installedSession() ? NSHomeDirectory() : documentsRoot();
        s = [home stringByAppendingPathComponent:[s substringFromIndex:2]];
    } else if (![s isAbsolutePath]) {
        NSString *base = [currentDir length] ? currentDir : documentsRoot();
        s = [base stringByAppendingPathComponent:s];
    }
    s = [s stringByStandardizingPath];
    if ([[NSFileManager defaultManager] fileExistsAtPath:s]) {
        s = [s stringByResolvingSymlinksInPath];
    }
    return s;
}

@interface FilesTab : NSObject
{
@public
    NSString *currentPath;
    NSMutableArray *history;
    NSInteger historyIndex;
    NSString *selectionPath;
    NSString *searchQuery;
    BOOL searchRecursive;
    CGFloat scrollOffset;
    CGFloat columnScrollX;
    NSMutableDictionary *columnOffsets;
    FilesViewMode viewMode;
    FilesSortKey sortKey;
    BOOL sortAscending;
}
- (id)initWithPath:(NSString *)path;
@end

@implementation FilesTab
- (id)initWithPath:(NSString *)path
{
    self = [super init];
    if (!self) return nil;
    currentPath = [path copy];
    history = [[NSMutableArray alloc] initWithObjects:path, nil];
    historyIndex = 0;
    searchQuery = [@"" copy];
    columnOffsets = [[NSMutableDictionary alloc] init];
    viewMode = ViewList;
    sortKey = SortByName;
    sortAscending = YES;
    return self;
}
- (void)dealloc
{
    [currentPath release];
    [history release];
    [selectionPath release];
    [searchQuery release];
    [columnOffsets release];
    [super dealloc];
}
@end
