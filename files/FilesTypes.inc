// SPDX-License-Identifier: GPL-2.0-or-later
// Shared types, glyphs, helpers and tab model for the Lumen Files viewer.

static BOOL installedSession(void) { return getenv("LUMEN_INSTALLED") != NULL; }

#import "../kit/LumenIcons.h"
#import "Drive.inc"

// Files' settings live in the home folder, and a home folder can be on a
// share or a disk that is waking up. They are written on a writer thread,
// one write for any number of changes made before it starts, and the window
// never waits for it. AppKit writes once more when the app quits.
static id filesSettingsWork(NSString *path, id context, LMDiskAsk *ask)
{
    (void)path; (void)context; (void)ask;
    [[NSUserDefaults standardUserDefaults] synchronize];
    return nil;
}

static void filesSaveSettings(void)
{
    static LMDiskAsk *last;
    // A write nobody has begun will carry this change too.
    if (last && !last->started && !last->finished) return;
    LMDiskAsk *ask = [[LMDisk shared] carryOut:filesSettingsWork path:NSHomeDirectory() context:nil
        target:nil then:@selector(self)];
    [last release]; last = [ask retain];
}

// For a test: where a button of a waiting state is, from the top left of the
// window, and the name a screen reader is given for it. Said once per change.
@interface NSObject (FilesSpokenName)
- (NSString *)accessibilityLabel;
@end
static void filesLogButton(NSString *title, NSButton *button)
{
    static NSMutableDictionary *said;
    if (!getenv("LUMEN_FILES_TEST")) return;
    if (!said) said = [NSMutableDictionary new];
    NSRect in = [button convertRect:[button bounds] toView:nil];
    NSString *line = [button isHidden] || ![button window] ? @"" : [NSString stringWithFormat:@"[%@ %d %d] named “%@”",
        title, (int)NSMidX(in), (int)(NSHeight([[button window] frame]) - NSMidY(in)), [(id)button accessibilityLabel]];
    if ([[said objectForKey:title] isEqual:line]) return;
    [said setObject:line forKey:title];
    if ([line length]) NSLog(@"FilesButton: %@", line);
}

static NSString *documentsRoot(void)
{
    if (installedSession()) return NSHomeDirectory();
    if (getenv("LUMEN_PERSONAL")) {
        return LMFSReal([NSHomeDirectory() stringByAppendingPathComponent:@"Documents"]);
    }
    return @"/tmp/Studio";
}

static NSString *navigationRoot(void)
{
    return installedSession() ? @"/" : LMFSReal(documentsRoot());
}

static BOOL isInsideRoot(NSString *path)
{
    if (![path length]) return NO;
    NSString *arcFile = nil;
    if (LMArchiveParseVirtualPath(path, &arcFile, NULL)) path = arcFile;
    if (installedSession()) return [path isAbsolutePath];
    NSString *root = LMFSReal(documentsRoot());
    NSString *real = LMFSReal(path);
    return [real isEqual:root] || [real hasPrefix:[root stringByAppendingString:@"/"]];
}

static BOOL isStrictlyInsideRoot(NSString *path)
{
    if (![path length]) return NO;
    NSString *arcFile = nil;
    if (LMArchiveParseVirtualPath(path, &arcFile, NULL)) path = arcFile;
    if (installedSession()) return [path isAbsolutePath] && ![LMFSReal(path) isEqual:@"/"];
    NSString *root = LMFSReal(documentsRoot());
    NSString *real = LMFSReal(path);
    return [real hasPrefix:[root stringByAppendingString:@"/"]];
}

static BOOL isDescendantOrSame(NSString *candidate, NSString *ancestor)
{
    if (![candidate length] || ![ancestor length]) return NO;
    NSString *c = LMFSReal(candidate);
    NSString *a = LMFSReal(ancestor);
    return [c isEqual:a] || [c hasPrefix:[a stringByAppendingString:@"/"]];
}

static const CGFloat Preview = LMLayoutInspector, Footer = 32, TabBarHeight = 32;
static const int Ink = 0x242c39, Muted = 0x697488, Blue = 0x1272ce, Border = 0xe2e7ee;

typedef enum {
    Back = LMIconBack, Forward = LMIconForward, Up = LMIconUp,
    Home = LMIconHome, Folder = LMIconFolder, Image = LMIconImage,
    Document = LMIconDocument, Archive = LMIconArchive, List = LMIconList,
    Grid = LMIconGrid, Columns = LMIconColumns, Search = LMIconSearch,
    Chevron = LMIconChevron, Plus = LMIconPlus, SidebarRight = LMIconSidebarTrailing,
    Close = LMIconClose, Pin = LMIconPin, Package = LMIconPackage,
    Video = LMIconVideo, Audio = LMIconAudio, Copy = LMIconCopy
} Glyph;

typedef enum {
    ViewList = 0,
    ViewGrid = 1,
    ViewColumns = 2
} FilesViewMode;

// How the folder in view stands with its disk is an LMWaitPhase. See FilesWaiting.inc.

typedef enum {
    SortByName = 0,
    SortByKind = 1,
    SortByDate = 2, SortBySize, SortByPermissions, SortByOwner, SortByGroup
} FilesSortKey;

typedef enum {
    DropTargetNone = 0,
    DropTargetFolder = 1,
    DropTargetPinFavorite = 2
} FilesDropTargetKind;

static inline void stroke(NSBezierPath *path, int color, CGFloat width)
{
    [path setLineWidth:width];
    [path setLineCapStyle:NSRoundLineCapStyle];
    [path setLineJoinStyle:NSRoundLineJoinStyle];
    [LMColor(color) setStroke];
    [path stroke];
}

static inline void glyph(Glyph kind, CGFloat x, CGFloat y, int color)
{
    // Existing call sites pass the origin of the 16-unit live area.
    CGFloat inset = (LMSizeIcon - 16) / 2.0;
    BOOL rtl = [[NSView focusView] userInterfaceLayoutDirection] == NSUserInterfaceLayoutDirectionRightToLeft;
    LMDrawIcon((LMIcon)kind, NSMakeRect(x-inset,y-inset,LMSizeIcon,LMSizeIcon),
               color == Blue ? LMColorAccentText() : LMColor(color), rtl);
}

static NSString *extension(FSNode *node)
{
    return [[displayNodeName(node) pathExtension] lowercaseString];
}

static BOOL isImageExtension(NSString *ext)
{
    return [[NSArray arrayWithObjects:@"png", @"jpg", @"jpeg", @"gif", @"webp", @"tif", @"tiff", @"bmp", @"ico", @"icns", nil]
            containsObject:ext];
}

static BOOL isSVGExtension(NSString *ext)
{
    return [ext isEqual:@"svg"] || [ext isEqual:@"svgz"];
}

static BOOL isPDFExtension(NSString *ext)
{
    return [ext isEqual:@"pdf"];
}

static BOOL isOfficeOrEbookExtension(NSString *ext)
{
    return [[NSArray arrayWithObjects:@"docx", @"pptx", @"xlsx", @"odt", @"odp", @"ods", @"epub", nil]
            containsObject:ext];
}

static BOOL isThumbnailTextExtension(NSString *ext)
{
    return [[NSArray arrayWithObjects:@"txt", @"md", @"markdown", @"mdown", @"mkd", @"rtf",
             @"m", @"h", @"c", @"cpp", @"cc", @"hpp", @"py", @"sh", @"json", @"plist", @"xml",
             @"html", @"htm", @"css", @"js", @"ts", @"tsx", @"jsx", @"rs", @"go", @"rb",
             @"java", @"sql", @"toml", @"csv", @"yml", @"yaml", @"ini", @"cfg", @"conf", @"log", nil]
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

static NSString *plainKind(FSNode *node)
{
    if ([node isVirtualArchiveEntry] && ![[node virtualArchiveInnerPath] length]) {
        return LMArchiveKindDescription(LMArchiveFormatForFilename([node virtualArchiveFilePath]));
    }
    if ([node isDirectory]) return @"Folder";
    if (driveRoot([node path]) && [extension(node) isEqual:@"url"]) return @"Web shortcut";
    LMArchiveFormat arcFmt = LMArchiveFormatForFilename(displayNodeName(node));
    if (arcFmt != LMArchiveFormatUnknown) return LMArchiveKindDescription(arcFmt);
    static NSDictionary *types;
    if (!types) types = [[NSDictionary alloc] initWithObjectsAndKeys:
        @"PNG image", @"png",
        @"JPEG image", @"jpg",
        @"JPEG image", @"jpeg",
        @"GIF image", @"gif",
        @"TIFF image", @"tiff",
        @"TIFF image", @"tif",
        @"HEIC image", @"heic",
        @"WebP image", @"webp",
        @"Bitmap image", @"bmp",
        @"Vector image", @"svg",
        @"PDF document", @"pdf",
        @"Word document", @"doc",
        @"Word document", @"docx",
        @"Text document", @"odt",
        @"Excel spreadsheet", @"xls",
        @"Excel spreadsheet", @"xlsx",
        @"Spreadsheet", @"ods",
        @"Table", @"csv",
        @"PowerPoint slides", @"ppt",
        @"PowerPoint slides", @"pptx",
        @"Presentation", @"odp",
        @"E-book", @"epub",
        @"Web page", @"html",
        @"Web page", @"htm",
        @"Rich text", @"rtf",
        @"Plain text", @"txt",
        @"Markdown", @"md",
        @"Markdown", @"markdown",
        @"Markdown", @"mdown",
        @"Markdown", @"mkd",
        @"Debian package", @"deb",
        @"Disc image", @"iso",
        @"Disk image", @"img",
        @"Archive", @"tar",
        @"Archive", @"gz",
        @"Archive", @"zip",
        @"Shell script", @"sh",
        @"Python script", @"py",
        @"App shortcut", @"desktop",
        @"Program", @"run",
        @"Program", @"appimage",
        @"Windows program", @"exe",
        @"Windows program", @"com",
        @"Windows program", @"scr",
        @"Windows program", @"pif",
        @"Windows program", @"bat",
        @"Windows program", @"cmd",
        @"Windows installer", @"msi",
        @"Windows shortcut", @"lnk",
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

// A name that passes for something else is told apart where its kind is shown.
static NSString *kind(FSNode *node)
{
    NSString *plain = plainKind(node);
    if (![node nameMisleads]) return plain;
    if ([[node shownName] isEqual:[node name]]) return [plain stringByAppendingString:@", despite its name"];
    return [plain stringByAppendingString:@", misleading name"];
}

static Glyph nodeGlyph(FSNode *node)
{
    if ([node isVirtualArchiveEntry] && ![[node virtualArchiveInnerPath] length]) return Archive;
    if ([node isDirectory]) return Folder;
    NSString *ext = extension(node);
    if (isImageExtension(ext) || [ext isEqual:@"svg"]) return Image;
    if (isVideoExtension(ext)) return Video;
    if (isAudioExtension(ext)) return Audio;
    if ([ext isEqual:@"deb"]) return Package;
    if (LMArchiveIsFilename(displayNodeName(node)) || [node isDiskImage]) return Archive;
    return Document;
}

static void nodeIcon(FSNode *node, CGFloat x, CGFloat y, CGFloat size)
{
    LMDrawFileIcon((LMIcon)nodeGlyph(node), NSMakeRect(x,y,size,size));
    if (![node nameMisleads]) return;
    CGFloat badge = MAX(14, floor(size * .42));
    NSRect r = NSMakeRect(x + size - badge * .8, y + size - badge * .8, badge, badge);
    [LMRawColor(LMPaletteCurrent().canvas) setFill];
    [[NSBezierPath bezierPathWithOvalInRect:NSInsetRect(r, -1, -1)] fill];
    LMDrawIcon(LMIconWarning, r, LMRawColor(LMPaletteCurrent().critical), NO);
}

static NSArray *listKeys(void)
{
    static NSArray *keys;
    if (!keys) keys = [[NSArray alloc] initWithObjects:@"name",@"kind",@"modified",@"size",@"permissions",@"owner",@"group",nil];
    return keys;
}

static NSString *listTitle(NSString *key)
{
    static NSArray *titles;
    if (!titles) titles = [[NSArray alloc] initWithObjects:@"Name",@"Kind",@"Date modified",@"Size",@"Permissions",@"Owner",@"Group",nil];
    return [titles objectAtIndex:[listKeys() indexOfObject:key]];
}

static NSString *modifiedDate(FSNode *node, BOOL full, BOOL time)
{
    NSDate *date = [node modificationDate];
    if (!date) return @"—";
    unsigned parts = LMDateYear | (full ? LMDateLong : 0);
    return time ? LMFormatDateTime(date,nil,parts) : LMFormatDate(date,nil,parts);
}
static NSString *formatDate(FSNode *node, BOOL full) { return modifiedDate(node,full,NO); }

static NSString *modeText(unsigned long mode)
{
    char text[] = "rwxrwxrwx";
    for (int i=0; i<9; i++) if (!(mode & (0400 >> i))) text[i] = '-';
    if (mode & 04000) text[2] = mode & 0100 ? 's' : 'S';
    if (mode & 02000) text[5] = mode & 0010 ? 's' : 'S';
    if (mode & 01000) text[8] = mode & 0001 ? 't' : 'T';
    return [NSString stringWithFormat:@"%s  %04lo",text,mode & 07777];
}

static NSString *listValue(FSNode *node, FilesSortKey field, BOOL time)
{
    // Listed by its folder, with its size, date and owner still on their way.
    if ([node awaitsDetails] && field != SortByName && field != SortByKind) return @"…";
    switch (field) {
        case SortByName: return displayNodeName(node);
        case SortByKind: return kind(node);
        case SortByDate: return modifiedDate(node,NO,time);
        case SortBySize: return [node isDirectory] ? @"—" :
            ([[node sizeDescription] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]] ?: @"—");
        case SortByPermissions: return modeText([node permissions]);
        case SortByOwner: return [node owner] ?: [[node ownerId] stringValue] ?: @"—";
        case SortByGroup: return [node group] ?: [[node groupId] stringValue] ?: @"—";
    }
    return @"—";
}

static NSString *formatPermissions(FSNode *node)
{
    if ([node isVirtualArchiveEntry]) return @"Read Only (Archive)";
    BOOL read = [[LMFSNode nodeWithPath:[node path]] isReadable];
    BOOL write = [[LMFSNode nodeWithPath:[node path]] isWritable];
    if (read) return write ? @"Read & Write" : @"Read Only";
    return write ? @"Write Only" : @"No Access";
}

static BOOL isTrashDirectory(NSString *path);

// What the sidebar calls a place, where it is shown as one: nobody put their
// photos in "/", and Trash is not "files".
static NSString *placeTitle(NSString *path)
{
    if (installedSession()) {
        if ([path isEqual:@"/"]) return @"File System";
        if ([path isEqual:documentsRoot()]) return @"Home";
        if (isTrashDirectory(path)) return @"Trash";
    }
    return displayPathName(path);
}

// Where the path bar starts: the place a person knows, as in the sidebar. Up
// and File System go beyond it.
static NSString *placeRoot(NSString *real)
{
    if (!installedSession()) return navigationRoot();
    const char *trash = getenv("LUMEN_TRASH");
    NSString *places[] = { trash ? LMFSReal([NSString stringWithUTF8String:trash]) : nil, LMFSReal(documentsRoot()) };
    for (int i = 0; i < 2; i++)
        if ([places[i] length] > 1 && ([real isEqual:places[i]] || [real hasPrefix:[places[i] stringByAppendingString:@"/"]]))
            return places[i];
    return navigationRoot();
}

// As much of a place as fits, from its end: the folder nearest to the item says most.
static NSString *fittedPlace(NSString *place, CGFloat width)
{
    NSDictionary *attrs = [NSDictionary dictionaryWithObject:LMFont(12, NO) forKey:NSFontAttributeName];
    NSMutableArray *parts = [NSMutableArray arrayWithArray:[place componentsSeparatedByString:@" / "]];
    NSString *fitted = place;
    while ([fitted sizeWithAttributes:attrs].width > width && [parts count] > 1) {
        [parts removeObjectAtIndex:0];
        fitted = [@"… / " stringByAppendingString:[parts componentsJoinedByString:@" / "]];
    }
    return fitted;
}

// Typing "Sunset.jpg" over the name of "IMG_4025.jpg", whose ending stays
// unselected, means that and not "Sunset.jpg.jpg".
static NSString *nameWithOneEnding(NSString *name, NSString *old)
{
    NSString *ending = [old pathExtension], *stem = [name stringByDeletingPathExtension];
    if (![ending length] || [[name pathExtension] caseInsensitiveCompare:ending] || ![[stem stringByDeletingPathExtension] length] ||
        [[stem pathExtension] caseInsensitiveCompare:ending] ||
        ![[[old stringByDeletingPathExtension] pathExtension] caseInsensitiveCompare:ending]) return name;
    return stem;
}

static NSString *relativeDisplayPath(NSString *path)
{
    NSString *arcFile = nil, *arcInner = nil;
    if (LMArchiveParseVirtualPath(path, &arcFile, &arcInner)) {
        NSString *arcRel = relativeDisplayPath(arcFile);
        if (![arcInner length]) return arcRel;
        return [NSString stringWithFormat:@"%@ / %@", arcRel, [[arcInner pathComponents] componentsJoinedByString:@" / "]];
    }
    NSString *real = LMFSReal(path);
    NSString *root = remoteRoot(real) ?: (installedSession() ? placeRoot(real) : LMFSReal(documentsRoot()));
    NSString *rootName = remoteRoot(real) ? displayPathName(root) : placeTitle(root);
    if ([real isEqual:root]) return rootName;
    if ([real hasPrefix:[root stringByAppendingString:@"/"]]) {
        NSString *rel = [real substringFromIndex:[root length] + 1];
        NSArray *parts = [rel pathComponents];
        return [NSString stringWithFormat:@"%@ / %@", rootName, [parts componentsJoinedByString:@" / "]];
    }
    return installedSession() ? real : [real lastPathComponent];
}

// Set when a preview was asked for and its disk has not handed it over yet.
// The view that asked looks again when the answer arrives.
static BOOL filesPreviewPending;

static NSData *readBoundedNodeData(FSNode *node, unsigned long long maxBytes)
{
    if (!node || [node isDirectory] || [node isLink]) return nil;
    if (![node isVirtualArchiveEntry] && [node fileSize] > maxBytes) return nil;
    BOOL pending = NO;
    NSData *data = LMFSData([node path], maxBytes, &pending);
    if (pending) filesPreviewPending = YES;
    return data;
}

// A photo from a phone can take more than 16 MB.
static const unsigned long long FilesPictureLimit = 64ULL << 20;

// The picture a song carries: as small as it is shown and upright, nil when it is damaged or claims to be huge.
static NSImage *coverPicture(NSData *data)
{
    return LMPhotoMake(data, LMFSPictureEdge, NULL);
}

static NSImage *readNodePicture(FSNode *node, unsigned long long maxBytes)
{
    if (!node || [node isDirectory] || [node isLink]) return nil;
    if (![node isVirtualArchiveEntry] && [node fileSize] > maxBytes) return nil;
    BOOL pending = NO;
    NSImage *picture = LMFSPicture([node path], maxBytes, &pending);
    if (pending) filesPreviewPending = YES;
    return picture;
}

// The text in a file, or nil when it holds something else. Notes from an older
// Windows are not UTF-8: Notepad saved UTF-16 with its mark, or one byte a letter.
static NSString *filesTextIn(NSData *data)
{
    const unsigned char *bytes = [data bytes];
    NSUInteger length = [data length];
    if (length >= 2 && !(length % 2) && ((bytes[0] == 0xff && bytes[1] == 0xfe) || (bytes[0] == 0xfe && bytes[1] == 0xff))) {
        NSStringEncoding order = bytes[0] == 0xff ? NSUTF16LittleEndianStringEncoding : NSUTF16BigEndianStringEncoding;
        return [[[NSString alloc] initWithData:[data subdataWithRange:NSMakeRange(2, length - 2)] encoding:order] autorelease];
    }
    if (!data || memchr(bytes, '\0', length)) return nil;
    NSString *text = [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
    if (text) return text;
    for (NSUInteger i = 0; i < length; i++) if (bytes[i] < 32 && !strchr("\t\n\r\f\v\033", bytes[i])) return nil;
    return [[[NSString alloc] initWithData:data encoding:NSWindowsCP1252StringEncoding] autorelease]
        ?: [[[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding] autorelease];
}

// How many lines a text has, without counting empty ones at its end, and where
// line `limit` ends. The two characters that end a Windows line are one ending.
static NSUInteger filesLineCount(NSString *text, NSUInteger limit, NSUInteger *end)
{
    unichar part[1024], before = 0;
    NSUInteger length = [text length], breaks = 0, last = 0;
    if (end) *end = length;
    for (NSUInteger at = 0; at < length; at += 1024) {
        NSUInteger n = MIN((NSUInteger)1024, length - at);
        [text getCharacters:part range:NSMakeRange(at, n)];
        for (NSUInteger i = 0; i < n; before = part[i++]) {
            unichar c = part[i];
            if (c == '\n' && before == '\r') continue;
            if (c != '\n' && c != '\r' && c != 0x2028 && c != 0x2029) last = breaks + 1;
            else if (++breaks == limit && end) *end = at + i;
        }
    }
    return last;
}

static NSString *extractTextPreview(FSNode *node, NSUInteger *outLineCount)
{
    if (outLineCount) *outLineCount = 0;
    if (!node || [node isDirectory] || [node isLink]) return nil;
    if ([node fileSize] > 1024 * 1024) return nil;
    NSString *ext = extension(node);
    if (!isTextExtension(ext)) return nil;
    NSData *data = readBoundedNodeData(node, 1024 * 1024);
    if (!data || ![data length]) return nil;
    NSString *plain = nil;
    if ([ext isEqual:@"rtf"]) {
        NSAttributedString *attr = [[[NSAttributedString alloc] initWithRTF:data documentAttributes:NULL] autorelease];
        plain = [attr string];
    } else {
        plain = filesTextIn(data);
    }
    if (![plain length]) return nil;
    // The Preview pane shows its beginning, and lays that out each time it draws.
    NSUInteger end = 0, lines = filesLineCount(plain, 40, &end);
    if (outLineCount) *outLineCount = MAX((NSUInteger)1, lines);
    if (end > 4000) end = [plain rangeOfComposedCharacterSequenceAtIndex:4000].location;
    return [plain substringToIndex:end];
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
    } else if (key == SortBySize || key == SortByPermissions) {
        FSNode *a = left, *b = right;
        unsigned long long l = key == SortBySize ? ([a isDirectory] ? 0 : [a fileSize]) : [a permissions] & 07777;
        unsigned long long r = key == SortBySize ? ([b isDirectory] ? 0 : [b fileSize]) : [b permissions] & 07777;
        res = l < r ? NSOrderedAscending : l > r ? NSOrderedDescending : NSOrderedSame;
    } else if (key == SortByOwner || key == SortByGroup) {
        res = [listValue(left,key,NO) localizedCaseInsensitiveCompare:listValue(right,key,NO)];
    }
    if (res == NSOrderedSame) {
        res = [displayNodeName(left) localizedCaseInsensitiveCompare:displayNodeName(right)];
    }
    if (!ascending && res != NSOrderedSame) {
        res = (res == NSOrderedAscending) ? NSOrderedDescending : NSOrderedAscending;
    }
    return res;
}

// Whether a place for drives has one. The system keeps an empty folder for
// each account in /media.
static BOOL holdsDrives(NSString *path)
{
    for (FSNode *node in [LMFSNode nodesInFolder:path])
        if (![[node name] isEqual:NSUserName()] || [[LMFSNode nodesInFolder:[node path]] count]) return YES;
    return NO;
}

static NSArray *favorites(void)
{
    if (installedSession()) {
        NSMutableArray *names = [NSMutableArray arrayWithObjects:@"Home", @"Documents", @"Pictures", @"Downloads", @"File System", nil];
        if (driveRoots) [names addObjectsFromArray:[[driveRoots allKeys] sortedArrayUsingSelector:@selector(compare:)]];
        [names addObjectsFromArray:[[volumeRoots allKeys] sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)]];
        for (NSString *entry in [NSArray arrayWithObjects:@"Devices", @"Mounts", @"Trash", nil]) {
            NSString *path = nil;
            if ([entry isEqual:@"Devices"]) path = @"/media";
            if ([entry isEqual:@"Mounts"]) path = @"/mnt";
            if ([entry isEqual:@"Trash"]) path = [NSString stringWithUTF8String:getenv("LUMEN_TRASH") ?: ""];
            BOOL dir = NO;
            if (LMFSExists(path, &dir) && dir && ([entry isEqual:@"Trash"] || holdsDrives(path))) [names addObject:entry];
        }
        return names;
    }
    return [NSArray arrayWithObjects:[documentsRoot() lastPathComponent], @"Projects", @"Assets", @"Notes", @"Archive", nil];
}

static NSString *favoritePath(NSString *name)
{
    if (installedSession()) {
        if ([driveRoots objectForKey:name]) return [[driveRoots objectForKey:name] objectForKey:@"path"];
        if ([volumeRoots objectForKey:name]) return [[volumeRoots objectForKey:name] objectForKey:@"path"];
        if ([name isEqual:@"Home"]) return NSHomeDirectory();
        if ([name isEqual:@"File System"]) return @"/";
        if ([name isEqual:@"Devices"]) return @"/media";
        if ([name isEqual:@"Mounts"]) return @"/mnt";
        const char *dir = getenv([[@"LUMEN_" stringByAppendingString:[name uppercaseString]] UTF8String]);
        if (dir && dir[0] == '/') return [NSString stringWithUTF8String:dir];
    }
    return [name isEqual:[documentsRoot() lastPathComponent]] ? documentsRoot() : [documentsRoot() stringByAppendingPathComponent:name];
}

static BOOL isBuiltInFavoritePath(NSString *path)
{
    NSString *real = LMFSReal(path);
    for (NSString *name in favorites()) {
        if ([LMFSReal(favoritePath(name)) isEqual:real]) return YES;
    }
    return NO;
}

// Whether a name is taken, also by a link that leads nowhere.
static BOOL nameTaken(NSString *path) { return [[LMFSNode nodeWithPath:path] isValid]; }

static NSString *uniqueDestinationPath(NSString *destDir, NSString *filename)
{
    NSString *candidate = [destDir stringByAppendingPathComponent:filename];
    if (!nameTaken(candidate)) return candidate;
    NSString *arcSuffix = LMArchiveSuffixForFilename(filename);
    NSString *dotExt = nil;
    NSString *stem = nil;
    if (arcSuffix && [filename length] > [arcSuffix length]) {
        dotExt = arcSuffix;
        stem = [filename substringToIndex:[filename length] - [arcSuffix length]];
    } else {
        NSString *ext = [filename pathExtension];
        dotExt = [ext length] ? [@"." stringByAppendingString:ext] : @"";
        stem = [ext length] ? [filename stringByDeletingPathExtension] : filename;
    }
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
        NSString *ending = [suffix stringByAppendingString:dotExt];
        // A name holds 255 bytes. A long one gives up its last letters for the ending.
        while ([stem length] > 1 && strlen([[stem stringByAppendingString:ending] fileSystemRepresentation]) > 255)
            stem = [stem substringToIndex:[stem rangeOfComposedCharacterSequenceAtIndex:[stem length] - 1].location];
        candidate = [destDir stringByAppendingPathComponent:[stem stringByAppendingString:ending]];
        if (!nameTaken(candidate)) return candidate;
    }
    return candidate;
}

static NSString *uniqueNewFolderPath(NSString *destDir)
{
    NSString *base = @"Untitled Folder";
    NSString *candidate = [destDir stringByAppendingPathComponent:base];
    if (!nameTaken(candidate)) return candidate;
    for (NSUInteger i = 2; i < 1000; i++) {
        candidate = [destDir stringByAppendingPathComponent:
            [NSString stringWithFormat:@"%@ %lu", base, (unsigned long)i]];
        if (!nameTaken(candidate)) return candidate;
    }
    return candidate;
}

static BOOL isProtectedItemPath(NSString *path)
{
    if (![path length] || LMArchiveIsVirtualPath(path)) return YES;
    NSString *real = LMFSReal(path);
    // Studio sidebar shortcuts are ordinary sample folders.
    if (!isStrictlyInsideRoot(real) || (installedSession() && isBuiltInFavoritePath(real))) return YES;
    NSString *parent = [real stringByDeletingLastPathComponent];
    return ![[LMFSNode nodeWithPath:parent] isWritable] || ![[LMFSNode nodeWithPath:parent] isExecutable];
}

static BOOL isTrashDirectory(NSString *path)
{
    if (!installedSession() || ![path length]) return NO;
    const char *env = getenv("LUMEN_TRASH");
    if (!env || !env[0]) return NO;
    NSString *trash = LMFSReal([NSString stringWithUTF8String:env]);
    return [LMFSReal(path) isEqual:trash];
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

static NSString *percentDecodeUTF8Bytes(NSString *encoded)
{
    if (!encoded) return nil;
    const char *src = [encoded UTF8String];
    if (!src) return nil;
    size_t len = strlen(src);
    char *buf = (char *)malloc(len + 1);
    if (!buf) return nil;
    size_t out = 0;
    for (size_t i = 0; i < len; i++) {
        unsigned char c = (unsigned char)src[i];
        if (c == '%') {
            if (i + 2 >= len) { free(buf); return nil; }
            int hi = lmHexVal((unsigned char)src[i + 1]);
            int lo = lmHexVal((unsigned char)src[i + 2]);
            if (hi < 0 || lo < 0) { free(buf); return nil; }
            unsigned char byte = (unsigned char)((hi << 4) | lo);
            if (byte == 0) { free(buf); return nil; }
            buf[out++] = (char)byte;
            i += 2;
        } else {
            buf[out++] = (char)c;
        }
    }
    buf[out] = '\0';
    NSString *decoded = [[[NSString alloc] initWithBytes:buf length:out encoding:NSUTF8StringEncoding] autorelease];
    free(buf);
    return decoded;
}

static NSString *localPathFromURIOrPath(NSString *raw)
{
    if (![raw isKindOfClass:[NSString class]] || ![raw length]) return nil;
    NSString *path = nil;
    unichar first = [raw characterAtIndex:0];
    NSUInteger colon = NSNotFound;
    if ((first >= 'A' && first <= 'Z') || (first >= 'a' && first <= 'z')) {
        for (NSUInteger i = 1; i < [raw length]; i++) {
            unichar ch = [raw characterAtIndex:i];
            if (ch == ':') { colon = i; break; }
            if (!((ch >= 'A' && ch <= 'Z') || (ch >= 'a' && ch <= 'z') ||
                  (ch >= '0' && ch <= '9') || ch == '+' || ch == '-' || ch == '.')) {
                break;
            }
        }
    }
    if (colon != NSNotFound) {
        NSString *scheme = [[raw substringToIndex:colon] lowercaseString];
        if (![scheme isEqual:@"file"]) return nil;
        NSString *rest = [raw substringFromIndex:colon + 1];
        NSRange cutoff = [rest rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"?#"]];
        if (cutoff.location != NSNotFound) rest = [rest substringToIndex:cutoff.location];
        if ([rest hasPrefix:@"//"]) {
            NSString *afterSlashes = [rest substringFromIndex:2];
            NSRange slash = [afterSlashes rangeOfString:@"/"];
            if (slash.location == NSNotFound) return nil;
            NSString *host = [[afterSlashes substringToIndex:slash.location] lowercaseString];
            if ([host length] && ![host isEqual:@"localhost"]) return nil;
            path = percentDecodeUTF8Bytes([afterSlashes substringFromIndex:slash.location]);
        } else if ([rest hasPrefix:@"/"]) {
            path = percentDecodeUTF8Bytes(rest);
        } else {
            return nil;
        }
    } else {
        path = raw;
    }
    if (![path isAbsolutePath]) return nil;
    path = [path stringByStandardizingPath];
    if (LMFSExists(path, NULL)) {
        path = LMFSReal(path);
    }
    return path;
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
    if (LMFSExists(s, NULL)) {
        s = LMFSReal(s);
    }
    return s;
}

@interface FilesTab : NSObject
{
@public
    NSString *currentPath;
    NSMutableArray *history;
    NSInteger historyIndex;
    NSMutableDictionary *visits;
    NSDictionary *beforeSearch;
    NSString *searchQuery;
    BOOL searchRecursive;
    CGFloat scrollOffset;
    CGFloat gridZoom;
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
    visits = [NSMutableDictionary new];
    historyIndex = 0;
    searchQuery = [@"" copy];
    columnOffsets = [[NSMutableDictionary alloc] init];
    viewMode = ViewList;
    gridZoom = 1;
    sortKey = SortByName;
    sortAscending = YES;
    return self;
}
- (void)dealloc
{
    [currentPath release];
    [history release];
    [visits release];
    [beforeSearch release];
    [searchQuery release];
    [columnOffsets release];
    [super dealloc];
}
@end
