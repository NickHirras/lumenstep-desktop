// SPDX-License-Identifier: LGPL-2.1-or-later
// The Open panel with a very large folder and photos from a camera. The app
// behind it must go on answering while the rows and the preview are made.
#import <AppKit/AppKit.h>
#include <objc/runtime.h>
#include <fcntl.h>
#include <unistd.h>

static void Require(BOOL yes, const char *what) {
    if (yes) return;
    fprintf(stderr, "panel: %s\n", what);
    exit(1);
}

@interface NSObject (LMPanelProbe)
- (NSView *)lmPreviewView;
- (NSString *)accessibilityValue;
+ (id)shared;
- (id)known:(NSString *)kind path:(NSString *)path;
@end

static double longest, last;
static double now(void) { return [NSDate timeIntervalSinceReferenceDate]; }
@interface Beat : NSObject
@end
@implementation Beat
+ (void)beat:(NSTimer *)timer {
    (void)timer;
    double at = now();
    longest = MAX(longest, at - last);
    last = at;
}
@end
static void start(void) { longest = 0; last = now(); }
static void spin(double seconds) {
    double until = now() + seconds;
    while (now() < until) {
        NSAutoreleasePool *pool = [NSAutoreleasePool new];
        NSEvent *event = [NSApp nextEventMatchingMask:NSAnyEventMask untilDate:[NSDate dateWithTimeIntervalSinceNow:.01]
            inMode:NSDefaultRunLoopMode dequeue:YES];
        if (event) [NSApp sendEvent:event];
        [pool drain];
    }
}
static NSBrowser *browserIn(NSView *view) {
    if ([view isKindOfClass:[NSBrowser class]]) return (id)view;
    for (NSView *child in [view subviews]) {
        NSBrowser *found = browserIn(child);
        if (found) return found;
    }
    return nil;
}

// A bitmap whose top half is red and whose bottom half is green, with `alpha`.
static NSBitmapImageRep *flag(NSInteger w, NSInteger h, int alpha, BOOL gray) {
    int parts = gray ? 1 : alpha < 255 ? 4 : 3;
    NSBitmapImageRep *rep = [[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:w pixelsHigh:h
        bitsPerSample:8 samplesPerPixel:parts hasAlpha:parts == 4 isPlanar:NO
        colorSpaceName:gray ? NSCalibratedWhiteColorSpace : NSCalibratedRGBColorSpace
        bitmapFormat:parts == 4 ? NSAlphaNonpremultipliedBitmapFormat : 0
        bytesPerRow:w * parts bitsPerPixel:8 * parts] autorelease];
    unsigned char *p = [rep bitmapData];
    for (NSInteger y = 0; y < h; y++)
        for (NSInteger x = 0; x < w; x++, p += parts) {
            BOOL top = y < h / 2;
            p[0] = top ? 220 : 40;
            if (parts > 1) { p[1] = top ? 40 : 200; p[2] = 30; }
            if (parts > 3) p[3] = (unsigned char)alpha;
        }
    return rep;
}
static NSImage *shown(id preview) {
    NSImage *image = nil;
    object_getInstanceVariable(preview, "_previewImage", (void **)&image);
    return image;
}
// What the preview draws of a picture, over white.
static void colors(NSImage *image, CGFloat top[3], CGFloat bottom[3]) {
    NSImage *page = [[[NSImage alloc] initWithSize:NSMakeSize(60, 60)] autorelease];
    [page lockFocus];
    [[NSColor whiteColor] set];
    NSRectFill(NSMakeRect(0, 0, 60, 60));
    [image drawInRect:NSMakeRect(0, 0, 60, 60) fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1];
    NSBitmapImageRep *rep = [[[NSBitmapImageRep alloc] initWithFocusedViewRect:NSMakeRect(0, 0, 60, 60)] autorelease];
    [page unlockFocus];
    for (int half = 0; half < 2; half++) {
        NSColor *color = [[rep colorAtX:30 y:half ? 50 : 10] colorUsingColorSpaceName:NSCalibratedRGBColorSpace];
        CGFloat *to = half ? bottom : top;
        to[0] = [color redComponent] * 255; to[1] = [color greenComponent] * 255; to[2] = [color blueComponent] * 255;
    }
}
static BOOL near(CGFloat *is, int r, int g, int b) {
    return fabs(is[0] - r) < 9 && fabs(is[1] - g) < 9 && fabs(is[2] - b) < 9;
}
// Files that GNUstep's own reader crashes on: a GIF without colors, one with an
// empty note before its picture, one cut off in that note, and one for more than 4 GB.
static NSArray *damaged(void) {
    static const char gif[] = "GIF89a\2\0\2\0\0\0\0,\0\0\0\0\2\0\2\0\0\2\2\204Q\0;",
        note[] = "GIF89a\2\0\2\0\200\0\0\0\0\0\377\377\377!\371\0,\0\0\0\0\2\0\2\0\0\2\2\204Q\0;";
    return [NSArray arrayWithObjects:[NSData dataWithBytes:gif length:sizeof gif - 1],
        [NSData dataWithBytes:note length:sizeof note - 1], [NSData dataWithBytes:note length:22], nil];
}
// The photo as a camera held on its side stores it.
static NSData *turned(NSData *jpeg) {
    NSMutableData *to = [NSMutableData dataWithBytes:"\xff\xd8\xff\xe1\0\x22" "Exif\0\0" length:12];
    [to appendBytes:"MM\0*\0\0\0\x08\0\x01\x01\x12\0\x03\0\0\0\x01\0\x06\0\0\0\0\0\0" length:26];
    [to appendData:[jpeg subdataWithRange:NSMakeRange(2, [jpeg length] - 2)]];
    return to;
}
static NSString *folder(NSString *root, NSString *name) {
    NSString *path = [root stringByAppendingPathComponent:name];
    [[NSFileManager defaultManager] createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:NULL];
    return path;
}

// Types into the name field of a running panel, and presses Open when it may.
@interface Typist : NSObject {
@public
    NSOpenPanel *panel;
    NSString *text;
    BOOL enabled, stayed;
}
@end
static id field(NSOpenPanel *panel, const char *name) {
    id value = nil;
    object_getInstanceVariable(panel, name, (void **)&value);
    return value;
}
@implementation Typist
- (void)after:(SEL)next {
    [self performSelector:next withObject:nil afterDelay:.4
        inModes:[NSArray arrayWithObjects:NSModalPanelRunLoopMode, NSDefaultRunLoopMode, nil]];
}
- (void)type {
    NSForm *form = field(panel, "_form");
    [form selectTextAtIndex:0];
    NSText *editor = [panel fieldEditor:NO forObject:form];
    [editor setSelectedRange:NSMakeRange(0, [[editor string] length])];
    [editor insertText:text];
    [self after:@selector(open)];
}
- (void)open {
    enabled = [field(panel, "_okButton") isEnabled];
    if (getenv("LUMEN_TEST_SHOT_TYPED") && enabled && access(getenv("LUMEN_TEST_SHOT_TYPED"), F_OK))
        Require(!system([[NSString stringWithFormat:@"import -window root '%s'", getenv("LUMEN_TEST_SHOT_TYPED")] UTF8String]), "picture");
    [field(panel, "_okButton") performClick:nil];
    [self after:@selector(leave)];
}
- (void)leave {
    stayed = YES;
    [panel cancel:nil];
}
@end
static Typist *typing(NSOpenPanel *panel, NSString *start, NSString *text, NSArray *types, NSInteger *result) {
    Typist *typist = [[Typist new] autorelease];
    typist->panel = panel;
    typist->text = text;
    [typist after:@selector(type)];
    *result = [panel runModalForDirectory:start file:nil types:types];
    [NSObject cancelPreviousPerformRequestsWithTarget:typist];
    return typist;
}
static void typed(NSOpenPanel *panel, NSString *root) {
    NSString *away = folder(root, @"Away/Deep"), *file = [away stringByAppendingPathComponent:@"letter.txt"];
    [@"Dear" writeToFile:file atomically:NO encoding:NSUTF8StringEncoding error:NULL];
    NSArray *txt = [NSArray arrayWithObject:@"txt"], *png = [NSArray arrayWithObject:@"png"];
    NSInteger result;
    Typist *typist = typing(panel, root, file, txt, &result);
    Require(typist->enabled, "a whole path leaves Open disabled");
    Require(!typist->stayed && result == NSOKButton && [[panel filename] isEqual:file] &&
        [[panel filenames] isEqual:[NSArray arrayWithObject:file]] && [[panel directory] isEqual:away],
        "a whole path is not what the panel opens");
    typist = typing(panel, root, file, png, &result);
    Require(!typist->enabled && result != NSOKButton, "a typed file of the wrong kind can be opened");
    typist = typing(panel, root, [away stringByAppendingPathComponent:@"none.txt"], txt, &result);
    Require(!typist->enabled && result != NSOKButton, "a typed file that is not there can be opened");
    // A folder is gone into, unless folders are what is asked for.
    [panel setCanChooseDirectories:NO];
    typist = typing(panel, root, away, txt, &result);
    Require(typist->enabled && typist->stayed && [[panel directory] isEqual:away], "Open does not go to a typed folder");
    [panel setCanChooseDirectories:YES];
    [panel setCanChooseFiles:NO];
    typist = typing(panel, root, away, nil, &result);
    Require(typist->enabled && result == NSOKButton && [[panel filename] isEqual:away], "a typed folder is not chosen");
    typist = typing(panel, root, file, nil, &result);
    Require(!typist->enabled, "a typed file can be chosen as a folder");
    [panel setCanChooseFiles:YES];
    puts("Open panel: typed paths passed");
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    [NSApp finishLaunching];
    NSString *root = folder(NSTemporaryDirectory(), [NSString stringWithFormat:@"panel-test-%d", getpid()]);
    NSString *many = folder(root, @"Many"), *photos = folder(root, @"Photos");
    enum { Files = 10000, Photos = 6 };
    for (int i = 0; i < Files; i++) {
        char name[4096];
        snprintf(name, sizeof name, "%s/IMG_%05d.txt", [many fileSystemRepresentation], i);
        close(open(name, O_CREAT | O_WRONLY, 0600));
    }
    // Photos of 24 megapixels, then the kinds of picture that are laid out otherwise.
    NSData *photo = [flag(6000, 4000, 255, NO) representationUsingType:NSJPEGFileType properties:nil];
    for (int i = 0; i < Photos; i++)
        [photo writeToFile:[photos stringByAppendingPathComponent:[NSString stringWithFormat:@"%d.jpg", i]] atomically:NO];
    NSArray *others = [NSArray arrayWithObjects:@"clear.png", @"gray.png", @"gray.jpg", @"small.tiff", @"upright.jpg", nil];
    [[flag(900, 600, 128, NO) representationUsingType:NSPNGFileType properties:nil]
        writeToFile:[photos stringByAppendingPathComponent:@"clear.png"] atomically:NO];
    [[flag(900, 600, 255, YES) representationUsingType:NSPNGFileType properties:nil]
        writeToFile:[photos stringByAppendingPathComponent:@"gray.png"] atomically:NO];
    [[flag(900, 600, 255, YES) representationUsingType:NSJPEGFileType properties:nil]
        writeToFile:[photos stringByAppendingPathComponent:@"gray.jpg"] atomically:NO];
    [[flag(30, 20, 255, NO) TIFFRepresentation]
        writeToFile:[photos stringByAppendingPathComponent:@"small.tiff"] atomically:NO];
    [turned([flag(900, 600, 255, NO) representationUsingType:NSJPEGFileType properties:nil])
        writeToFile:[photos stringByAppendingPathComponent:@"upright.jpg"] atomically:NO];
    for (NSData *data in damaged()) {
        [data writeToFile:[photos stringByAppendingPathComponent:[NSString stringWithFormat:@"a%lu.gif",
            (unsigned long)[data length]]] atomically:NO];
        Require(![[[NSImage alloc] initWithData:data] autorelease] && ![NSBitmapImageRep imageRepWithData:data] &&
            ![[[NSBitmapImageRep alloc] initWithData:data] autorelease], "a damaged GIF is taken for a picture");
    }
    [[@"not a picture" dataUsingEncoding:NSUTF8StringEncoding]
        writeToFile:[photos stringByAppendingPathComponent:@"torn.jpg"] atomically:NO];
    last = now();
    [NSTimer scheduledTimerWithTimeInterval:.005 target:[Beat class] selector:@selector(beat:) userInfo:nil repeats:YES];

    NSOpenPanel *panel = [NSOpenPanel openPanel];
    typed(panel, root);
    [panel setDirectory:root];
    [panel makeKeyAndOrderFront:nil];
    spin(1);
    start();
    [panel setDirectory:many];
    spin(2);
    double wait = longest;
    NSBrowser *browser = browserIn([panel contentView]);
    NSInteger rows = [[browser matrixInColumn:[browser lastColumn]] numberOfRows];
    Require(rows == Files, "a folder of ten thousand files does not show them all");
    Require(wait < .6, "a folder of ten thousand files holds the app up");

    [panel setDirectory:photos];
    spin(.5);
    id preview = [(id)panel lmPreviewView];
    NSMatrix *files = [browser matrixInColumn:[browser lastColumn]];
    start();
    [browser selectRow:0 inColumn:[browser lastColumn]];
    spin(2);
    double one = longest;
    Require([[preview accessibilityValue] rangeOfString:@"6000 × 4000 px"].location != NSNotFound && shown(preview),
        "a photo has no preview");
    printf("longest wait: folder %.0f ms, photo %.0f ms\n", wait * 1000, one * 1000);
    Require(one < .2, "the app stands still while a photo is made small");

    // Down through the photos with the arrow key held, then left on the last.
    start();
    for (int i = 0; i < Photos; i++) {
        [browser selectRow:i inColumn:[browser lastColumn]];
        spin(.12);
    }
    spin(2.5);
    printf("longest wait: one photo after another %.0f ms\n", longest * 1000);
    Require(longest < .2, "the app stands still while photos are gone through");
    Require([[preview accessibilityValue] hasPrefix:[NSString stringWithFormat:@"%d.jpg", Photos - 1]] && shown(preview),
        "the last photo gone to is not the one shown");
    // The panel lives as long as the app. The files it has shown must not.
    id disk = [NSClassFromString(@"LMThemeDisk") shared];
    for (int i = 0; i < Photos; i++)
        Require(![disk known:@"panel-preview" path:[photos stringByAppendingPathComponent:[NSString stringWithFormat:@"%d.jpg", i]]],
            "a photo that was looked at stays in memory");

    CGFloat top[3], bottom[3];
    colors(shown(preview), top, bottom);
    Require(near(top, 220, 40, 30) && near(bottom, 40, 200, 30), "a photo has other colors in its preview");
    for (NSString *name in others) {
        for (NSInteger row = 0; row < [files numberOfRows]; row++)
            if ([[[files cellAtRow:row column:0] stringValue] isEqual:name]) [browser selectRow:row inColumn:[browser lastColumn]];
        spin(.5);
        Require([[preview accessibilityValue] hasPrefix:name] && shown(preview), [name UTF8String]);
        colors(shown(preview), top, bottom);
        // Its red top is on the right once it stands. Down the middle both halves are half and half.
        if ([name isEqual:@"upright.jpg"]) {
            Require([[preview accessibilityValue] rangeOfString:@"600 × 900 px"].location != NSNotFound &&
                [shown(preview) size].height > [shown(preview) size].width, "a photo taken upright lies on its side");
            continue;
        }
        BOOL right = [name isEqual:@"clear.png"] ? near(top, 237, 147, 142) && near(bottom, 147, 227, 142)
            : [name hasPrefix:@"gray"] ? near(top, 220, 220, 220) && near(bottom, 40, 40, 40)
            : near(top, 220, 40, 30) && near(bottom, 40, 200, 30);
        if (!right) fprintf(stderr, "%s: %.0f %.0f %.0f, %.0f %.0f %.0f\n", [name UTF8String],
            top[0], top[1], top[2], bottom[0], bottom[1], bottom[2]);
        Require(right, "a picture has other colors in its preview");
    }
    for (NSInteger row = 0; row < [files numberOfRows]; row++) {
        if (![[[files cellAtRow:row column:0] stringValue] hasSuffix:@".gif"]) continue;
        [browser selectRow:row inColumn:[browser lastColumn]];
        spin(.4);
        Require([[preview accessibilityValue] hasPrefix:@"a"] && !shown(preview), "a damaged GIF has a preview");
    }
    for (NSInteger row = 0; row < [files numberOfRows]; row++)
        if ([[[files cellAtRow:row column:0] stringValue] isEqual:@"torn.jpg"]) [browser selectRow:row inColumn:[browser lastColumn]];
    spin(.5);
    Require([[preview accessibilityValue] hasPrefix:@"torn.jpg"] && !shown(preview), "a file that is no picture has a preview");

    if (getenv("LUMEN_TEST_SHOT")) {
        [browser selectRow:0 inColumn:[browser lastColumn]];
        spin(1);
        if (system([[NSString stringWithFormat:@"import -window root '%s'", getenv("LUMEN_TEST_SHOT")] UTF8String])) return 1;
    }
    [panel orderOut:nil];
    [[NSFileManager defaultManager] removeItemAtPath:root error:NULL];
    puts("Open panel: ten thousand files, photos, one after another, and other kinds of picture passed");
    [pool drain];
    return 0;
}
