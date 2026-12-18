// SPDX-License-Identifier: GPL-2.0-or-later
#import "StoreViews.h"
#import <GNUstepGUI/GSTheme.h>
#include <math.h>
#include <string.h>

static const CGFloat kSidebarW = 224.0;
static const CGFloat kToolbarH = 64.0;
static const CGFloat kBannerH = 38.0;

static const int kInk = 0x1e2636;
static const int kMuted = 0x636e82;
static const int kBlue = 0x2266e3;
static const int kBlueDark = 0x1850ba;
static const int kBlueSoft = 0xe3edff;
static const int kSidebarBg = 0xf2f5fb;
static const int kCanvasBg = 0xf6f8fc;
static const int kWhite = 0xffffff;
static const int kHair = 0xe2e7f0;
static const int kGreen = 0x1a8255;
static const int kGreenSoft = 0xe3f6ed;
static const int kRed = 0xc93549;
static const int kRedSoft = 0xfdebed;

typedef enum {
    SGDiscover = 0,
    SGCreate,
    SGProductivity,
    SGDeveloper,
    SGInternet,
    SGGames,
    SGScience,
    SGSystem,
    SGInstalled,
    SGUpdates,
    SGRepos,
    SGLocalDeb,
    SGSearch,
    SGBack,
    SGPlus,
    SGRefresh,
    SGShield,
    SGPackageDrop,
    SGStoreBag
} StoreGlyph;

static void drawStoreGlyph(StoreGlyph g, CGFloat x, CGFloat y, int hex, CGFloat width) {
    NSBezierPath *p = [NSBezierPath bezierPath];
    [p setLineWidth:width];
    [p setLineCapStyle:NSRoundLineCapStyle];
    [p setLineJoinStyle:NSRoundLineJoinStyle];
#define M(a,b) [p moveToPoint:NSMakePoint(x+(a), y+(b))]
#define L(a,b) [p lineToPoint:NSMakePoint(x+(a), y+(b))]
#define O(a,b,c,d) [p appendBezierPathWithOvalInRect:NSMakeRect(x+(a), y+(b), (c), (d))]
#define R(a,b,c,d,r) [p appendBezierPathWithRoundedRect:NSMakeRect(x+(a), y+(b), (c), (d)) xRadius:(r) yRadius:(r)]
    switch (g) {
        case SGDiscover:
            M(8,1.5); L(9.8,6); L(14.5,6.4); L(10.8,9.5); L(12,14.2);
            L(8,11.6); L(4,14.2); L(5.2,9.5); L(1.5,6.4); L(6.2,6); [p closePath];
            break;
        case SGCreate:
            O(2,2,12,12);
            O(5.2,5.2,1.6,1.6); O(9.4,5.2,1.6,1.6); O(5.2,9.4,1.6,1.6);
            break;
        case SGProductivity:
            R(3,1.5,10,13,1.5); M(5.5,5.5); L(10.5,5.5); M(5.5,8.5); L(10.5,8.5); M(5.5,11.5); L(8.8,11.5);
            break;
        case SGDeveloper:
            M(5.5,4.5); L(2,8); L(5.5,11.5); M(10.5,4.5); L(14,8); L(10.5,11.5); M(9,3.5); L(7,12.5);
            break;
        case SGInternet:
            O(2,2,12,12); M(2,8); L(14,8); M(8,2); L(8,14);
            O(5,2,6,12);
            break;
        case SGGames:
            R(1.5,4.5,13,7.5,3.2); M(4.5,8.2); L(7.5,8.2); M(6,6.7); L(6,9.7);
            O(10.2,6.8,1.2,1.2); O(11.8,8.5,1.2,1.2);
            break;
        case SGScience:
            M(6,2); L(10,2); M(6.8,2); L(6.8,6.2); L(3.2,13); L(12.8,13); L(9.2,6.2); L(9.2,2);
            M(5,10); L(11,10);
            break;
        case SGSystem:
            M(2.5,5); L(13.5,5); M(2.5,11); L(13.5,11);
            O(4.5,3.5,3,3); O(8.5,9.5,3,3);
            break;
        case SGInstalled:
            O(2,2,12,12); M(5,8.3); L(7.2,10.5); L(11.3,5.8);
            break;
        case SGUpdates:
            O(2,2,12,12); M(8,11.5); L(8,4.8); M(5.2,7.5); L(8,4.6); L(10.8,7.5);
            break;
        case SGRepos:
            R(2,2.2,12,4,1.2); R(2,9.8,12,4,1.2);
            M(4.5,4.2); L(6,4.2); M(4.5,11.8); L(6,11.8);
            break;
        case SGLocalDeb:
            R(2.5,4,11,9.5,1.8); M(8,1.5); L(8,9.5); M(5.5,7); L(8,9.6); L(10.5,7);
            break;
        case SGSearch:
            O(2,2,8.5,8.5); M(9.4,9.4); L(13.8,13.8);
            break;
        case SGBack:
            M(10.5,3); L(5.5,8); L(10.5,13);
            break;
        case SGPlus:
            M(8,3); L(8,13); M(3,8); L(13,8);
            break;
        case SGRefresh:
            [p appendBezierPathWithArcWithCenter:NSMakePoint(x+8, y+8) radius:5.2 startAngle:35 endAngle:315 clockwise:NO];
            M(11.8,3.2); L(13.3,6.2); L(10,6);
            break;
        case SGShield:
            M(8,1.5); L(13.5,3.8); L(13.5,8.2); L(8,14.5); L(2.5,8.2); L(2.5,3.8); [p closePath];
            M(5.6,8); L(7.3,9.8); L(10.8,6);
            break;
        case SGPackageDrop:
            M(8,1.5); L(14,4.8); L(14,11.2); L(8,14.5); L(2,11.2); L(2,4.8); [p closePath];
            M(2,4.8); L(8,8); L(14,4.8); M(8,8); L(8,14.5);
            break;
        case SGStoreBag:
            R(2.5,5,11,9.5,2); M(5.5,5); L(5.5,3.6); M(10.5,5); L(10.5,3.6);
            [p appendBezierPathWithArcWithCenter:NSMakePoint(x+8, y+3.6) radius:2.5 startAngle:180 endAngle:360 clockwise:NO];
            break;
    }
#undef M
#undef L
#undef O
#undef R
    [LMColor(hex) setStroke];
    [p stroke];
}

// Use Debian's installed file list and let GIO interpret desktop Exec field codes.
// Never execute package names or catalog strings as commands.
static NSArray *launchArguments(StorePackage *pkg) {
    if (![pkg isInstalled]) return nil;
    NSString *name = [pkg name];
    if (![name length] || [name rangeOfString:@"/"].location != NSNotFound) return nil;
    NSFileManager *fm = [NSFileManager defaultManager];
    if ([fm isExecutableFileAtPath:@"/usr/bin/gio"]) {
        for (NSString *key in [NSArray arrayWithObjects:name,
                [NSString stringWithFormat:@"%@:%@", name, [pkg architecture]], nil]) {
            if ([key rangeOfString:@"/"].location != NSNotFound) continue;
            NSString *list = [NSString stringWithFormat:@"/var/lib/dpkg/info/%@.list", key];
            NSString *files = [NSString stringWithContentsOfFile:list encoding:NSUTF8StringEncoding error:NULL];
            NSString *candidate = nil;
            for (NSString *path in [files componentsSeparatedByString:@"\n"]) {
                if (![[path stringByDeletingLastPathComponent] isEqual:@"/usr/share/applications"] ||
                    ![path hasSuffix:@".desktop"]) continue;
                NSString *entry = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
                BOOL mainGroup = NO, executable = NO, hidden = NO;
                for (NSString *line in [entry componentsSeparatedByString:@"\n"]) {
                    if ([line hasPrefix:@"["]) mainGroup = [line isEqual:@"[Desktop Entry]"];
                    if (!mainGroup) continue;
                    if ([line hasPrefix:@"Exec="] && [line length] > 5) executable = YES;
                    if ([line isEqual:@"Hidden=true"] || [line isEqual:@"NoDisplay=true"]) hidden = YES;
                }
                if (!executable || hidden) continue;
                // A package can ship a preferences launcher before its main app.
                NSString *stem = [[path lastPathComponent] stringByDeletingPathExtension];
                if ([stem isEqual:name] || [stem hasSuffix:[@"." stringByAppendingString:name]]) {
                    candidate = path;
                    break;
                }
                if (!candidate) candidate = path;
            }
            if (candidate) return [NSArray arrayWithObjects:@"/usr/bin/gio", @"launch", candidate, nil];
        }
    }
    NSDictionary *apps = [NSDictionary dictionaryWithObjectsAndKeys:
        @"GWorkspace", @"gworkspace.app", @"SimpleAgenda", @"agenda.app", @"GNUMail", @"gnumail.app",
        @"featherpad", @"featherpad", @"mousepad", @"mousepad", nil];
    NSString *binary = [apps objectForKey:name];
    if (!binary) return nil;
    NSString *path = [@"/usr/bin" stringByAppendingPathComponent:binary];
    return [fm isExecutableFileAtPath:path] ? [NSArray arrayWithObject:path] : nil;
}

static void drawAppBadge(StorePackage *pkg, CGFloat x, CGFloat y, CGFloat size) {
    CGFloat radius = size >= 60 ? 16 : (size >= 44 ? 11 : 8);
    NSRect rect = NSMakeRect(x, y, size, size);
    NSBezierPath *tile = [NSBezierPath bezierPathWithRoundedRect:rect xRadius:radius yRadius:radius];
    NSColor *accent = LMRawColor([pkg accentFgHex]);
    if (LMIsDark()) {
        [[LMRawColor(0x171c27) blendedColorWithFraction:0.35 ofColor:accent] setFill];
        [tile fill];
    } else {
        NSGradient *grad = [[[NSGradient alloc] initWithStartingColor:LMRawColor([pkg accentBgHex])
                                                          endingColor:[NSColor whiteColor]] autorelease];
        [grad drawInBezierPath:tile angle:115];
        [LMRawColor([pkg accentBgHex]) setStroke];
        [tile stroke];
    }

    NSString *mono = [pkg monogram];
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(size * 0.34, YES), NSFontAttributeName,
        (LMIsDark() ? LMRawColor([pkg accentBgHex]) : accent), NSForegroundColorAttributeName, nil];
    NSSize ts = [mono sizeWithAttributes:attrs];
    [mono drawAtPoint:NSMakePoint(x + (size - ts.width) / 2.0, y + (size - ts.height) / 2.0 - 1.0)
       withAttributes:attrs];
}

static CGFloat drawWrappedText(NSString *text, NSRect rect, CGFloat fontSize, BOOL bold, int hex, NSInteger maxLines) {
    if (![text length] || NSWidth(rect) < 20) return 0;
    NSMutableParagraphStyle *ps = [[[NSMutableParagraphStyle alloc] init] autorelease];
    [ps setLineBreakMode:NSLineBreakByWordWrapping];
    [ps setLineSpacing:2.5];
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(fontSize, bold), NSFontAttributeName,
        LMColor(hex), NSForegroundColorAttributeName,
        ps, NSParagraphStyleAttributeName, nil];
    CGFloat lineH = fontSize + 5.5;
    if (maxLines > 0) {
        NSRect clipped = NSMakeRect(NSMinX(rect), NSMinY(rect), NSWidth(rect), MIN(NSHeight(rect), lineH * maxLines));
        [text drawInRect:clipped withAttributes:attrs];
        return NSHeight(clipped);
    }
    NSRect bounds = [text boundingRectWithSize:NSMakeSize(NSWidth(rect), 4000)
                                       options:NSStringDrawingUsesLineFragmentOrigin
                                    attributes:attrs];
    CGFloat h = ceil(NSHeight(bounds)) + 6;
    [text drawInRect:NSMakeRect(NSMinX(rect), NSMinY(rect), NSWidth(rect), h) withAttributes:attrs];
    return h;
}

static CGFloat measureWrappedHeight(NSString *text, CGFloat width, CGFloat fontSize, BOOL bold) {
    if (![text length] || width < 20) return 0;
    NSMutableParagraphStyle *ps = [[[NSMutableParagraphStyle alloc] init] autorelease];
    [ps setLineBreakMode:NSLineBreakByWordWrapping];
    [ps setLineSpacing:2.5];
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(fontSize, bold), NSFontAttributeName,
        ps, NSParagraphStyleAttributeName, nil];
    NSRect b = [text boundingRectWithSize:NSMakeSize(width, 4000)
                                  options:NSStringDrawingUsesLineFragmentOrigin
                               attributes:attrs];
    return ceil(NSHeight(b)) + 8;
}

// --- StorePillButton ---

typedef enum {
    StoreBtnPrimary = 0,
    StoreBtnSecondary,
    StoreBtnInstalled,
    StoreBtnDestructive,
    StoreBtnHeroWhite,
    StoreBtnHeroGlass
} StoreBtnStyle;

@interface StorePillButton : NSButton {
    StoreBtnStyle btnStyle;
    StoreGlyph glyphKind;
    BOOL hasGlyph;
    id representedObj;
}
- (void)setBtnStyle:(StoreBtnStyle)style;
- (void)setGlyph:(StoreGlyph)g;
- (id)representedObj;
- (void)setRepresentedObj:(id)obj;
@end

@implementation StorePillButton
- (void)dealloc {
    [representedObj release];
    [super dealloc];
}
- (BOOL)isFlipped { return YES; }
- (void)setBtnStyle:(StoreBtnStyle)style { btnStyle = style; [self setNeedsDisplay:YES]; }
- (void)setGlyph:(StoreGlyph)g { glyphKind = g; hasGlyph = YES; [self setNeedsDisplay:YES]; }
- (id)representedObj { return representedObj; }
- (void)setRepresentedObj:(id)obj { [obj retain]; [representedObj release]; representedObj = obj; }

- (void)drawRect:(NSRect)dirty {
    NSRect r = [self bounds];
    BOOL down = [[self cell] isHighlighted];
    BOOL enabled = [self isEnabled];
    CGFloat radius = NSHeight(r) >= 34 ? 9.0 : 8.0;
    int bg = kWhite, border = kHair, fg = kInk;

    switch (btnStyle) {
        case StoreBtnPrimary:
            bg = !enabled ? 0xc5d3ee : (down ? kBlueDark : kBlue);
            border = 0;
            fg = kWhite;
            break;
        case StoreBtnSecondary:
            bg = !enabled ? 0xf3f5f9 : (down ? 0xe6ecf7 : kWhite);
            border = 0xd7dfec;
            fg = !enabled ? 0x9aa4b6 : 0x2c384e;
            break;
        case StoreBtnInstalled:
            bg = down ? 0xd2f0e2 : kGreenSoft;
            border = 0xbde6d2;
            fg = kGreen;
            break;
        case StoreBtnDestructive:
            bg = !enabled ? 0xf5ecee : (down ? 0xfad7dc : kRedSoft);
            border = 0xf4c2ca;
            fg = kRed;
            break;
        case StoreBtnHeroWhite:
            bg = down ? 0xe7eefc : kWhite;
            border = 0;
            fg = kBlueDark;
            break;
        case StoreBtnHeroGlass:
            bg = down ? 0x3b67dd : 0x325fd4;
            border = 0x7798f6;
            fg = kWhite;
            break;
    }

    if (btnStyle == StoreBtnHeroWhite) {
        [LMRawColor(bg) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:r xRadius:radius yRadius:radius] fill];
    } else if (border) {
        LMFill(r, border, radius);
        LMFill(NSInsetRect(r, 1, 1), bg, MAX(1, radius - 1));
    } else {
        LMFill(r, bg, radius);
    }

    NSString *title = [self title] ?: @"";
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(12.5, YES), NSFontAttributeName,
        (btnStyle == StoreBtnHeroWhite ? LMRawColor(fg) : LMColor(fg)), NSForegroundColorAttributeName, nil];
    NSSize ts = [title sizeWithAttributes:attrs];
    CGFloat contentW = ts.width + (hasGlyph ? ([title length] ? 21 : 16) : 0);
    CGFloat startX = floor((NSWidth(r) - contentW) / 2.0);
    if (hasGlyph) {
        drawStoreGlyph(glyphKind, startX, floor((NSHeight(r) - 16) / 2.0), fg, 1.5);
        startX += 21;
    }
    if ([title length]) {
        [title drawAtPoint:NSMakePoint(startX, floor((NSHeight(r) - ts.height) / 2.0) - 0.5)
            withAttributes:attrs];
    }
}
@end

static StorePillButton *makePillButton(NSView *parent, NSString *title, NSRect frame,
                                       StoreBtnStyle style, id target, SEL action) {
    StorePillButton *b = [[[StorePillButton alloc] initWithFrame:frame] autorelease];
    [b setTitle:title];
    [b setBordered:NO];
    [b setButtonType:NSMomentaryPushInButton];
    [b setBtnStyle:style];
    [b setTarget:target];
    [b setAction:action];
    [parent addSubview:b];
    return b;
}

// --- StoreClickZone ---

@interface StoreClickZone : NSObject {
    NSRect rect;
    NSString *kind;
    id payload;
    NSInteger index;
}
+ (StoreClickZone *)zoneWithRect:(NSRect)r kind:(NSString *)k payload:(id)p index:(NSInteger)i;
- (NSRect)rect;
- (NSString *)kind;
- (id)payload;
- (NSInteger)index;
@end

@implementation StoreClickZone
+ (StoreClickZone *)zoneWithRect:(NSRect)r kind:(NSString *)k payload:(id)p index:(NSInteger)i {
    StoreClickZone *z = [[[StoreClickZone alloc] init] autorelease];
    z->rect = r;
    z->kind = [k copy];
    z->payload = [p retain];
    z->index = i;
    return z;
}
- (void)dealloc {
    [kind release];
    [payload release];
    [super dealloc];
}
- (NSRect)rect { return rect; }
- (NSString *)kind { return kind; }
- (id)payload { return payload; }
- (NSInteger)index { return index; }
@end

// --- Sidebar Layout Helpers ---

typedef struct {
    StoreCategory cat;
    StoreGlyph glyph;
    const char *label;
    int group; // 0 = Explore, 1 = Manage
} SidebarEntry;

static const SidebarEntry kSidebarEntries[] = {
    { StoreCategoryDiscover,     SGDiscover,     "Discover",          0 },
    { StoreCategoryCreate,       SGCreate,       "Create & Design",   0 },
    { StoreCategoryProductivity, SGProductivity, "Productivity",      0 },
    { StoreCategoryDeveloper,    SGDeveloper,    "Developer Tools",   0 },
    { StoreCategoryInternet,     SGInternet,     "Internet & Media",  0 },
    { StoreCategoryGames,        SGGames,        "Games",             0 },
    { StoreCategoryScience,      SGScience,      "Science & Math",    0 },
    { StoreCategorySystem,       SGSystem,       "System & Utilities",0 },
    { StoreCategoryInstalled,    SGInstalled,    "Installed",         1 },
    { StoreCategoryUpdates,      SGUpdates,      "Updates",           1 },
    { StoreCategoryRepositories, SGRepos,        "Repositories",      1 },
    { StoreCategoryLocalDeb,     SGLocalDeb,     "Local .deb",        1 }
};
static const NSUInteger kSidebarCount = sizeof(kSidebarEntries) / sizeof(kSidebarEntries[0]);

static CGFloat sidebarRowY(NSUInteger idx, CGFloat height) {
    // Remove the extra space for standalone branding before tightening rows.
    CGFloat pitch = MIN(34, MAX(30, floor((height-136)/kSidebarCount)));
    CGFloat base = MIN(LMHeaderClass() ? 134 : 92, MAX(92, height-44-kSidebarCount*pitch));
    return base + idx*pitch + (kSidebarEntries[idx].group ? 36 : 0);
}

// --- StoreSurfaceView ---

@implementation StoreSurfaceView

- (id)initWithFrame:(NSRect)frame controller:(StoreAppController *)ctrl {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    controller = ctrl;
    [self registerForDraggedTypes:[NSArray arrayWithObjects:
        NSFilenamesPboardType, NSURLPboardType, NSStringPboardType, nil]];
    return self;
}

- (void)dealloc {
    [dragHint release];
    [super dealloc];
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }

- (void)setDragHover:(BOOL)hover hint:(NSString *)hint {
    // The scroll view normally paints over the surface's drop indicator.
    for (NSView *child in [self subviews])
        if ([child isKindOfClass:[NSScrollView class]]) [child setHidden:hover];
    dragHover = hover;
    [hint retain];
    [dragHint release];
    dragHint = hint;
    [self setNeedsDisplay:YES];
}

- (BOOL)ownsHeaderPoint:(NSPoint)point {
    return point.x >= kSidebarW && point.x < kSidebarW+55;
}

- (void)resizeSubviewsWithOldSize:(NSSize)oldSize {
    [super resizeSubviewsWithOldSize:oldSize];
    [controller layoutMainWindow];
}

- (NSString *)extractDebPathFromPasteboard:(NSPasteboard *)pb {
    NSString *path = nil;
    if ([[pb types] containsObject:NSFilenamesPboardType]) {
        NSArray *files = [pb propertyListForType:NSFilenamesPboardType];
        if (![files isKindOfClass:[NSArray class]] || [files count] != 1) return nil;
        path = [files objectAtIndex:0];
    } else {
        NSURL *url = nil;
        if ([[pb types] containsObject:NSURLPboardType]) url = [NSURL URLFromPasteboard:pb];
        else {
            NSString *str = [[pb stringForType:NSStringPboardType]
                stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if ([str hasPrefix:@"file:/"]) url = [NSURL URLWithString:str];
        }
        if (![url isFileURL] || ([[url host] length] && ![[url host] isEqual:@"localhost"])) return nil;
        path = [url path];
    }
    if (![path isKindOfClass:[NSString class]] || ![path hasPrefix:@"/"] ||
        [path hasPrefix:@"//"] || ![path hasSuffix:@".deb"]) return nil;
    return path;
}

- (NSDragOperation)draggingEntered:(id <NSDraggingInfo>)sender {
    NSPasteboard *pb = [sender draggingPasteboard];
    // Wayland only delivers plain text after release. File offers are available at hover.
    BOOL textOnly = ![[pb types] containsObject:NSFilenamesPboardType] &&
        ![[pb types] containsObject:NSURLPboardType];
    NSString *path = textOnly ? nil : [self extractDebPathFromPasteboard:pb];
    if (!textOnly && !path) return NSDragOperationNone;
    NSString *name = path ? [path lastPathComponent] : @"a local .deb URL";
    [self setDragHover:YES hint:[NSString stringWithFormat:@"Drop %@ to inspect", name]];
    return NSDragOperationCopy;
}

- (NSDragOperation)draggingUpdated:(id <NSDraggingInfo>)sender {
    return dragHover ? NSDragOperationCopy : NSDragOperationNone;
}

- (void)draggingExited:(id <NSDraggingInfo>)sender {
    [self setDragHover:NO hint:nil];
}

- (BOOL)prepareForDragOperation:(id <NSDraggingInfo>)sender {
    return YES;
}

- (BOOL)performDragOperation:(id <NSDraggingInfo>)sender {
    NSString *path = [self extractDebPathFromPasteboard:[sender draggingPasteboard]];
    [self setDragHover:NO hint:nil];
    if ([path length]) {
        [controller inspectLocalDebPath:path];
        return YES;
    }
    return NO;
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    if (pt.x < kSidebarW) {
        if ([controller handleSidebarClickAtPoint:pt]) return;
    }
    [super mouseDown:event];
}

- (void)drawRect:(NSRect)dirty {
    NSRect b = [self bounds];
    CGFloat w = NSWidth(b), h = NSHeight(b);

    // Background fills
    LMFill(NSMakeRect(0, 0, kSidebarW, h), kSidebarBg, 0);
    LMFill(NSMakeRect(kSidebarW, 0, w - kSidebarW, kToolbarH), kWhite, 0);
    LMFill(NSMakeRect(kSidebarW, kToolbarH, w - kSidebarW, h - kToolbarH), kCanvasBg, 0);

    // Hairline borders
    LMFill(NSMakeRect(kSidebarW - 1, 0, 1, h), kHair, 0);
    LMFill(NSMakeRect(kSidebarW, kToolbarH - 1, w - kSidebarW, 1), kHair, 0);

    // Sidebar brand header
    CGFloat brandY = LMHeaderClass() ? 58.0 : 16.0;
    if (!LMHeaderClass()) {
        NSRect iconRect = NSMakeRect(18, brandY, 34, 34);
        NSGradient *g = [[[NSGradient alloc] initWithStartingColor:LMColor(0x2867eb)
                                                       endingColor:LMColor(0x527bf7)] autorelease];
        [g drawInBezierPath:[NSBezierPath bezierPathWithRoundedRect:iconRect xRadius:9 yRadius:9] angle:120];
        drawStoreGlyph(SGStoreBag, 27, brandY + 9, kWhite, 1.6);
        LMLabel(@"Store", 62, brandY + 3, 140, 17, YES, kInk);
        LMLabel(@"Debian APT", 62, brandY + 22, 140, 10.5, NO, kMuted);
    }

    // Section headers
    CGFloat exploreHdrY = sidebarRowY(0, h) - 24;
    LMLabel(@"EXPLORE", 20, exploreHdrY, 160, 10.5, YES, 0x7c879b);
    CGFloat manageHdrY = sidebarRowY(8, h) - 22.0;
    LMLabel(@"MANAGE", 20, manageHdrY, 160, 10.5, YES, 0x7c879b);

    StoreCategory active = [controller activeCategory];
    BOOL inDetail = ([controller detailPackage] != nil);

    for (NSUInteger i = 0; i < kSidebarCount; i++) {
        CGFloat ry = sidebarRowY(i, h);
        BOOL selected = (!inDetail && kSidebarEntries[i].cat == active);
        NSRect rowRect = NSMakeRect(12, ry, kSidebarW - 24, 30);
        if (selected) {
            LMFill(rowRect, kBlueSoft, 8);
        }
        int col = selected ? kBlue : 0x455166;
        drawStoreGlyph(kSidebarEntries[i].glyph, 22, ry + 7, col, 1.5);
        LMLabel([NSString stringWithUTF8String:kSidebarEntries[i].label],
                46, ry + 6.5, 126, 13, selected, selected ? kBlue : kInk);

        // Live counts in Manage section
        NSString *badge = nil;
        int badgeBg = 0xe3e8f2, badgeFg = 0x556278;
        if (kSidebarEntries[i].cat == StoreCategoryInstalled && [controller catalogLoaded]) {
            badge = [NSString stringWithFormat:@"%lu", (unsigned long)[controller installedCount]];
        } else if (kSidebarEntries[i].cat == StoreCategoryUpdates && [controller upgradableCount] > 0) {
            badge = [NSString stringWithFormat:@"%lu", (unsigned long)[controller upgradableCount]];
            badgeBg = kBlue; badgeFg = kWhite;
        } else if (kSidebarEntries[i].cat == StoreCategoryRepositories && [controller catalogLoaded]) {
            badge = [NSString stringWithFormat:@"%lu", (unsigned long)[[controller repositories] count]];
        }
        if (badge) {
            NSDictionary *ba = [NSDictionary dictionaryWithObjectsAndKeys:
                LMFont(10.5, YES), NSFontAttributeName, LMColor(badgeFg), NSForegroundColorAttributeName, nil];
            NSSize bs = [badge sizeWithAttributes:ba];
            CGFloat bw = MAX(20, ceil(bs.width) + 10);
            NSRect br = NSMakeRect(kSidebarW - 20 - bw, ry + 6, bw, 18);
            LMFill(br, badgeBg, 9);
            [badge drawAtPoint:NSMakePoint(NSMinX(br) + (bw - bs.width) / 2.0, NSMinY(br) + 2) withAttributes:ba];
        }
    }

    // Toolbar page title
    NSString *title = nil;
    if ([controller detailPackage]) {
        title = [[controller detailPackage] displayName];
    } else if ([[controller searchQuery] length] > 0) {
        title = [NSString stringWithFormat:@"Search “%@”", [controller searchQuery]];
    } else {
        title = [StoreValidators titleForCategory:active];
    }
    CGFloat titleX = kSidebarW + ([controller detailPackage] ? 54 : 24);
    LMLabel(title, titleX, 20, 270, 18, YES, kInk);

    // Status banner if active
    NSString *banner = [controller statusBannerText];
    if ([banner length]) {
        NSRect br = NSMakeRect(kSidebarW, kToolbarH, w - kSidebarW, kBannerH);
        BOOL isErr = [controller statusBannerIsError];
        LMFill(br, isErr ? kRedSoft : kBlueSoft, 0);
        LMFill(NSMakeRect(kSidebarW, kToolbarH + kBannerH - 1, w - kSidebarW, 1),
               isErr ? 0xf2c5cd : 0xcadbfa, 0);
        LMLabel(banner, kSidebarW + 24, kToolbarH + 10, w - kSidebarW - 220, 12.5, YES,
                isErr ? kRed : kBlueDark);
    }

    // Drag-and-drop translucent overlay
    if (dragHover) {
        [[LMColor(0x1b57d6) colorWithAlphaComponent:0.12] setFill];
        NSRectFillUsingOperation(b, NSCompositeSourceOver);
        NSRect card = NSInsetRect(NSMakeRect(kSidebarW + 32, kToolbarH + 32,
                                             w - kSidebarW - 64, h - kToolbarH - 64), 0, 0);
        LMFill(card, kWhite, 18);
        NSBezierPath *dash = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(card, 12, 12) xRadius:14 yRadius:14];
        CGFloat pattern[2] = { 8.0, 6.0 };
        [dash setLineDash:pattern count:2 phase:0];
        [dash setLineWidth:2.2];
        [LMColor(kBlue) setStroke];
        [dash stroke];
        CGFloat cx = NSMidX(card), cy = NSMidY(card);
        LMFill(NSMakeRect(cx - 32, cy - 62, 64, 64), kBlueSoft, 18);
        [NSGraphicsContext saveGraphicsState];
        NSAffineTransform *tr = [NSAffineTransform transform];
        [tr translateXBy:cx - 16 yBy:cy - 46];
        [tr scaleBy:2.0];
        [tr concat];
        drawStoreGlyph(SGPackageDrop, 0, 0, kBlue, 1.3);
        [NSGraphicsContext restoreGraphicsState];
        NSString *msg = dragHint ?: @"Drop a Debian package to inspect it";
        NSDictionary *ma = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(18, YES), NSFontAttributeName, LMColor(kInk), NSForegroundColorAttributeName, nil];
        NSSize ms = [msg sizeWithAttributes:ma];
        [msg drawAtPoint:NSMakePoint(cx - ms.width / 2.0, cy + 14) withAttributes:ma];
        NSString *sub = @"Review the package and its dependencies before deciding whether to install.";
        NSDictionary *sa = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(13, NO), NSFontAttributeName, LMColor(kMuted), NSForegroundColorAttributeName, nil];
        NSSize ss = [sub sizeWithAttributes:sa];
        [sub drawAtPoint:NSMakePoint(cx - ss.width / 2.0, cy + 42) withAttributes:sa];
    }
}

@end

// --- StoreStageView ---

@implementation StoreStageView

- (id)initWithFrame:(NSRect)frame controller:(StoreAppController *)ctrl {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    controller = ctrl;
    interactiveRects = [[NSArray alloc] init];
    return self;
}

- (void)dealloc {
    [interactiveRects release];
    [super dealloc];
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }

- (void)clearSubviewsKeepingRepoForm:(BOOL)keepForm {
    NSArray *subs = [[[self subviews] copy] autorelease];
    NSArray *formViews = keepForm ? [NSArray arrayWithObjects:
        [controller repoIdField], [controller repoUriField], [controller repoSuiteField],
        [controller repoCompField], [controller repoKeyField], nil] : [NSArray array];
    for (NSView *v in subs) {
        if (![formViews containsObject:v]) {
            [v removeFromSuperview];
        }
    }
}

- (void)actionButtonClicked:(StorePillButton *)sender {
    NSDictionary *info = [sender representedObj];
    if (![info isKindOfClass:[NSDictionary class]]) return;
    NSString *op = [info objectForKey:@"op"];
    if ([op isEqual:@"open"]) {
        NSArray *args = [info objectForKey:@"args"];
        @try {
            [NSTask launchedTaskWithLaunchPath:[args objectAtIndex:0]
                                     arguments:[args subarrayWithRange:NSMakeRange(1, [args count] - 1)]];
        } @catch (NSException *exception) {
            NSRunAlertPanel(@"Unable to open application", @"%@", @"OK", nil, nil, [exception reason]);
        }
    } else if ([op isEqual:@"detail"]) {
        [controller openPackageDetail:[info objectForKey:@"pkg"]];
    } else if ([op isEqual:@"pkg-action"]) {
        [controller requestAction:[info objectForKey:@"action"] forPackage:[info objectForKey:@"pkg"]];
    } else if ([op isEqual:@"remove-repo"]) {
        [controller requestRemoveRepo:[info objectForKey:@"repoId"]];
    } else if ([op isEqual:@"filter"]) {
        [controller setFilterMode:[[info objectForKey:@"mode"] integerValue]];
    } else if ([op isEqual:@"category"]) {
        [controller selectCategory:(StoreCategory)[[info objectForKey:@"cat"] integerValue]];
    }
}

- (void)rebuildContentForWidth:(CGFloat)width {
    CGFloat contentW = MAX(680, width);
    CGFloat pad = 28.0;
    CGFloat innerW = contentW - pad * 2;
    NSMutableArray *zones = [NSMutableArray array];

    BOOL isReposView = (![controller detailPackage] &&
                        ![[controller searchQuery] length] &&
                        [controller activeCategory] == StoreCategoryRepositories);
    [self clearSubviewsKeepingRepoForm:isReposView];

    CGFloat y = 24.0;

    if (![controller catalogLoaded] && [controller activeCategory] != StoreCategoryLocalDeb) {
        NSProgressIndicator *ind = [[[NSProgressIndicator alloc] initWithFrame:NSMakeRect(contentW / 2 - 16, 170, 32, 32)] autorelease];
        [ind setStyle:NSProgressIndicatorSpinningStyle];
        [ind setIndeterminate:YES];
        [ind startAnimation:nil];
        [self addSubview:ind];
        y = 460;
    } else if ([controller detailPackage]) {
        // PACKAGE DETAIL PAGE
        StorePackage *pkg = [controller detailPackage];
        CGFloat heroH = 136;
        // Action buttons inside hero card
        CGFloat btnX = pad + innerW - 144;
        NSArray *args = launchArguments(pkg);
        if (args) {
            StorePillButton *open = makePillButton(self, @"Open", NSMakeRect(btnX, y + ([pkg isUpgradable] ? 14 : 24), 120, 32),
                                                   StoreBtnPrimary, self, @selector(actionButtonClicked:));
            [open setRepresentedObj:[NSDictionary dictionaryWithObjectsAndKeys:@"open", @"op", args, @"args", nil]];
            [open setEnabled:![controller busyTransaction]];
        }
        if ([pkg isUpgradable]) {
            StorePillButton *up = makePillButton(self, @"Upgrade", NSMakeRect(btnX, y + (args ? 52 : 26), 120, 34),
                                                 StoreBtnPrimary, self, @selector(actionButtonClicked:));
            [up setRepresentedObj:[NSDictionary dictionaryWithObjectsAndKeys:@"pkg-action", @"op", @"upgrade-pkg", @"action", pkg, @"pkg", nil]];
            [up setEnabled:![controller busyTransaction]];
            StorePillButton *rm = makePillButton(self, @"Remove", NSMakeRect(btnX, y + (args ? 92 : 72), 120, 34),
                                                 StoreBtnDestructive, self, @selector(actionButtonClicked:));
            [rm setRepresentedObj:[NSDictionary dictionaryWithObjectsAndKeys:@"pkg-action", @"op", @"remove-pkg", @"action", pkg, @"pkg", nil]];
            [rm setEnabled:![controller busyTransaction]];
        } else if ([pkg isInstalled]) {
            StorePillButton *rm = makePillButton(self, @"Remove", NSMakeRect(btnX, y + (args ? 64 : 50), 120, 36),
                                                 StoreBtnDestructive, self, @selector(actionButtonClicked:));
            [rm setRepresentedObj:[NSDictionary dictionaryWithObjectsAndKeys:@"pkg-action", @"op", @"remove-pkg", @"action", pkg, @"pkg", nil]];
            [rm setEnabled:![controller busyTransaction]];
        } else {
            StorePillButton *inst = makePillButton(self, @"Install", NSMakeRect(btnX, y + 48, 120, 38),
                                                   StoreBtnPrimary, self, @selector(actionButtonClicked:));
            [inst setRepresentedObj:[NSDictionary dictionaryWithObjectsAndKeys:@"pkg-action", @"op", @"install-pkg", @"action", pkg, @"pkg", nil]];
            [inst setEnabled:![controller busyTransaction]];
        }
        y += heroH + 18;

        // Screenshots card
        NSArray *shots = [controller detailScreenshots];
        CGFloat shotCardH = ([shots count] > 0) ? 258 : 114;
        if ([controller loadingScreenshots]) {
            NSProgressIndicator *sp = [[[NSProgressIndicator alloc] initWithFrame:NSMakeRect(pad + 22, y + 56, 22, 22)] autorelease];
            [sp setStyle:NSProgressIndicatorSpinningStyle];
            [sp setIndeterminate:YES];
            [sp startAnimation:nil];
            [self addSubview:sp];
        } else if ([shots count] > 0) {
            NSUInteger count = MIN([shots count], (NSUInteger)3);
            CGFloat gap = 16.0;
            CGFloat thumbW = floor((innerW - 44 - gap * (count - 1)) / count);
            CGFloat thumbH = 168.0;
            for (NSUInteger i = 0; i < count; i++) {
                NSRect tr = NSMakeRect(pad + 22 + i * (thumbW + gap), y + 54, thumbW, thumbH);
                [zones addObject:[StoreClickZone zoneWithRect:tr kind:@"screenshot" payload:[shots objectAtIndex:i] index:(NSInteger)i]];
            }
        }
        y += shotCardH + 18;

        // About + Metadata card height
        CGFloat descH = measureWrappedHeight([pkg fullDescription], innerW - 44, 13.5, NO);
        CGFloat depH = [[pkg depends] length] ? measureWrappedHeight([pkg depends], innerW - 44, 12, NO) + 28 : 0;
        CGFloat aboutH = 74 + descH + 136 + depH;
        y += aboutH + 28;
    } else if ([[controller searchQuery] length] > 0 ||
               ([controller activeCategory] != StoreCategoryDiscover &&
                [controller activeCategory] != StoreCategoryRepositories &&
                [controller activeCategory] != StoreCategoryLocalDeb)) {
        // CATEGORY / SEARCH / INSTALLED / UPDATES LIST VIEW
        BOOL showFilters = ([controller activeCategory] != StoreCategoryInstalled &&
                            [controller activeCategory] != StoreCategoryUpdates);
        if (showFilters) {
            NSArray *fTitles = [NSArray arrayWithObjects:@"All", @"Installed", @"Available", nil];
            CGFloat fx = pad + innerW - 252;
            for (NSInteger m = 0; m < 3; m++) {
                StorePillButton *fb = makePillButton(self, [fTitles objectAtIndex:m],
                    NSMakeRect(fx + m * 86, y + 4, 80, 30),
                    ([controller filterMode] == m) ? StoreBtnPrimary : StoreBtnSecondary,
                    self, @selector(actionButtonClicked:));
                [fb setRepresentedObj:[NSDictionary dictionaryWithObjectsAndKeys:@"filter", @"op",
                                       [NSNumber numberWithInteger:m], @"mode", nil]];
            }
        }
        y += 56;

        NSArray *list = [controller filteredPackages];
        NSUInteger shown = MIN([list count], [controller visibleLimit]);
        for (NSUInteger i = 0; i < shown; i++) {
            StorePackage *pkg = [list objectAtIndex:i];
            NSRect rowR = NSMakeRect(pad, y, innerW, 76);
            [zones addObject:[StoreClickZone zoneWithRect:rowR kind:@"package" payload:pkg index:(NSInteger)i]];

            NSString *bTitle = [pkg isUpgradable] ? @"Update" : ([pkg isInstalled] ? @"Installed" : @"Get");
            StoreBtnStyle st = [pkg isUpgradable] ? StoreBtnPrimary : ([pkg isInstalled] ? StoreBtnInstalled : StoreBtnPrimary);
            StorePillButton *btn = makePillButton(self, bTitle,
                NSMakeRect(pad + innerW - 108, y + 21, 90, 32), st, self, @selector(actionButtonClicked:));
            if ([pkg isUpgradable]) {
                [btn setRepresentedObj:[NSDictionary dictionaryWithObjectsAndKeys:@"pkg-action", @"op", @"upgrade-pkg", @"action", pkg, @"pkg", nil]];
            } else if ([pkg isInstalled]) {
                [btn setRepresentedObj:[NSDictionary dictionaryWithObjectsAndKeys:@"detail", @"op", pkg, @"pkg", nil]];
            } else {
                [btn setRepresentedObj:[NSDictionary dictionaryWithObjectsAndKeys:@"pkg-action", @"op", @"install-pkg", @"action", pkg, @"pkg", nil]];
            }
            [btn setEnabled:![controller busyTransaction]];
            y += 84;
        }
        if ([list count] > shown) {
            makePillButton(self, [NSString stringWithFormat:@"Load More (%lu remaining)",
                                  (unsigned long)([list count] - shown)],
                           NSMakeRect(pad + (innerW - 220) / 2.0, y + 8, 220, 36),
                           StoreBtnSecondary, controller, @selector(loadMorePackages:));
            y += 58;
        }
        if ([list count] == 0) {
            y += 180;
        }
        y += 28;
    } else if ([controller activeCategory] == StoreCategoryDiscover) {
        // DISCOVER HOME
        NSArray *featured = [controller featuredPackages];
        if ([featured count] > 0) {
            StorePackage *hero = [featured objectAtIndex:0];
            StorePillButton *viewBtn = makePillButton(self, @"View Details",
                NSMakeRect(pad + 28, y + 122, 126, 36), StoreBtnHeroWhite, self, @selector(actionButtonClicked:));
            [viewBtn setRepresentedObj:[NSDictionary dictionaryWithObjectsAndKeys:@"detail", @"op", hero, @"pkg", nil]];

            StorePillButton *actBtn = makePillButton(self, [hero isInstalled] ? @"Installed" : @"Install",
                NSMakeRect(pad + 166, y + 122, 108, 36), StoreBtnHeroGlass, self, @selector(actionButtonClicked:));
            if ([hero isInstalled]) {
                [actBtn setRepresentedObj:[NSDictionary dictionaryWithObjectsAndKeys:@"detail", @"op", hero, @"pkg", nil]];
            } else {
                [actBtn setRepresentedObj:[NSDictionary dictionaryWithObjectsAndKeys:@"pkg-action", @"op", @"install-pkg", @"action", hero, @"pkg", nil]];
            }
            [actBtn setEnabled:![controller busyTransaction]];
            [zones addObject:[StoreClickZone zoneWithRect:NSMakeRect(pad, y, innerW, 180) kind:@"package" payload:hero index:0]];
            y += 198;
        }

        // Local .deb quick callout strip
        StorePillButton *debBtn = makePillButton(self, @"Open .deb…",
            NSMakeRect(pad + innerW - 140, y + 16, 122, 34), StoreBtnSecondary, controller, @selector(openLocalDebPanel:));
        [debBtn setGlyph:SGLocalDeb];
        [zones addObject:[StoreClickZone zoneWithRect:NSMakeRect(pad, y, innerW - 152, 66) kind:@"open-localdeb" payload:nil index:0]];
        y += 88;

        // Featured grid header
        y += 34;
        NSUInteger startIdx = ([featured count] > 1) ? 1 : 0;
        CGFloat colGap = 16.0;
        CGFloat cardW = floor((innerW - colGap) / 2.0);
        CGFloat cardH = 104.0;
        NSUInteger idx = 0;
        for (NSUInteger i = startIdx; i < [featured count] && idx < 12; i++, idx++) {
            StorePackage *pkg = [featured objectAtIndex:i];
            CGFloat cx = pad + (idx % 2) * (cardW + colGap);
            CGFloat cy = y + (idx / 2) * (cardH + 14.0);
            NSRect cr = NSMakeRect(cx, cy, cardW, cardH);
            [zones addObject:[StoreClickZone zoneWithRect:cr kind:@"package" payload:pkg index:(NSInteger)i]];

            NSString *bt = [pkg isUpgradable] ? @"Update" : ([pkg isInstalled] ? @"Installed" : @"Get");
            StoreBtnStyle st = [pkg isUpgradable] ? StoreBtnPrimary : ([pkg isInstalled] ? StoreBtnInstalled : StoreBtnPrimary);
            StorePillButton *b = makePillButton(self, bt,
                NSMakeRect(cx + cardW - 92, cy + 36, 76, 30), st, self, @selector(actionButtonClicked:));
            if ([pkg isInstalled] && ![pkg isUpgradable]) {
                [b setRepresentedObj:[NSDictionary dictionaryWithObjectsAndKeys:@"detail", @"op", pkg, @"pkg", nil]];
            } else {
                [b setRepresentedObj:[NSDictionary dictionaryWithObjectsAndKeys:@"pkg-action", @"op",
                    [pkg isUpgradable] ? @"upgrade-pkg" : @"install-pkg", @"action", pkg, @"pkg", nil]];
            }
            [b setEnabled:![controller busyTransaction]];
        }
        NSUInteger rows = (idx + 1) / 2;
        y += rows * (cardH + 14.0) + 22;

        // Category pills strip
        y += 32;
        NSUInteger pillCats[] = { StoreCategoryCreate, StoreCategoryProductivity, StoreCategoryDeveloper,
                                  StoreCategoryInternet, StoreCategoryGames, StoreCategoryScience };
        CGFloat px = pad;
        for (int i = 0; i < 6; i++) {
            NSString *ct = [StoreValidators titleForCategory:(StoreCategory)pillCats[i]];
            CGFloat pw = floor((innerW - 5 * 10) / 6.0);
            StorePillButton *cb = makePillButton(self, ct, NSMakeRect(px, y, pw, 34),
                                                 StoreBtnSecondary, self, @selector(actionButtonClicked:));
            [cb setRepresentedObj:[NSDictionary dictionaryWithObjectsAndKeys:@"category", @"op",
                                   [NSNumber numberWithUnsignedInteger:pillCats[i]], @"cat", nil]];
            px += pw + 10;
        }
        y += 48 + 20 + 36; // category row, statistics and bottom margin
    } else if ([controller activeCategory] == StoreCategoryRepositories) {
        // REPOSITORIES MANAGER
        CGFloat formY = y;
        CGFloat halfW = floor((innerW - 60) / 2.0);
        NSTextField *idF = [controller repoIdField];
        NSTextField *uriF = [controller repoUriField];
        NSTextField *suiteF = [controller repoSuiteField];
        NSTextField *compF = [controller repoCompField];
        NSTextField *keyF = [controller repoKeyField];

        [idF setFrame:NSMakeRect(pad + 22, formY + 114, halfW, 32)];
        [uriF setFrame:NSMakeRect(pad + 38 + halfW, formY + 114, halfW, 32)];
        [suiteF setFrame:NSMakeRect(pad + 22, formY + 174, halfW, 32)];
        [compF setFrame:NSMakeRect(pad + 38 + halfW, formY + 174, halfW, 32)];
        [keyF setFrame:NSMakeRect(pad + 22, formY + 234, innerW - 172, 32)];

        NSArray *fields = [NSArray arrayWithObjects:idF, uriF, suiteF, compF, keyF, nil];
        for (NSTextField *f in fields) {
            if ([f superview] != self) [self addSubview:f];
        }

        makePillButton(self, @"Browse Key…", NSMakeRect(pad + innerW - 140, formY + 234, 118, 32),
                       StoreBtnSecondary, controller, @selector(browseKeyringFile:));
        StorePillButton *addB = makePillButton(self, @"Preview & Add Signed Repository",
            NSMakeRect(pad + 22, formY + 282, 248, 36), StoreBtnPrimary, controller, @selector(requestAddRepoFromForm:));
        [addB setGlyph:SGShield];
        [addB setEnabled:![controller busyTransaction]];

        CGFloat formH = [[controller repoFormError] length] ? 366 : 338;
        y += formH + 26;

        // Configured repos list
        y += 32;
        NSArray *repos = [controller repositories];
        for (NSUInteger i = 0; i < [repos count]; i++) {
            StoreRepository *r = [repos objectAtIndex:i];
            if ([r isManagedByStore]) {
                StorePillButton *rb = makePillButton(self, @"Remove",
                    NSMakeRect(pad + innerW - 108, y + 26, 88, 32),
                    StoreBtnDestructive, self, @selector(actionButtonClicked:));
                [rb setRepresentedObj:[NSDictionary dictionaryWithObjectsAndKeys:
                    @"remove-repo", @"op", [r repoId], @"repoId", nil]];
                [rb setEnabled:![controller busyTransaction]];
            }
            y += 102;
        }
        y += 28;
    } else if ([controller activeCategory] == StoreCategoryLocalDeb) {
        // LOCAL .DEB INSTALLER
        makePillButton(self, @"Choose .deb File…",
            NSMakeRect(pad + (innerW - 180) / 2.0, y + 96, 180, 36),
            StoreBtnPrimary, controller, @selector(openLocalDebPanel:));
        y += 168;

        if ([controller inspectingDeb]) {
            NSProgressIndicator *sp = [[[NSProgressIndicator alloc] initWithFrame:NSMakeRect(pad + 22, y + 28, 22, 22)] autorelease];
            [sp setStyle:NSProgressIndicatorSpinningStyle];
            [sp setIndeterminate:YES];
            [sp startAnimation:nil];
            [self addSubview:sp];
            y += 96;
        } else if ([[controller localDebError] length]) {
            y += 110;
        } else if ([controller localDebPackage]) {
            StorePackage *pkg = [controller localDebPackage];
            StoreTransactionPreview *prev = [controller localDebPreview];
            StorePillButton *instBtn = makePillButton(self, (getenv("LUMEN_STORE_PREVIEW") ? @"Preview changes" : @"Preview & Install .deb"),
                NSMakeRect(pad + innerW - 208, y + 36, 186, 38), StoreBtnPrimary,
                controller, @selector(requestInstallCurrentLocalDeb:));
            [instBtn setEnabled:(prev && [prev isOk] && ![controller busyTransaction])];
            y += 156;

            // Description + simulation preview card
            CGFloat descH = measureWrappedHeight([pkg fullDescription], innerW - 44, 13, NO);
            y += descH + 220;
            if ([[pkg debContents] length]) {
                CGFloat contH = measureWrappedHeight([pkg debContents], innerW - 44, 11.5, NO);
                y += MIN(contH, 240) + 74;
            }
        }
        y += 32;
    }

    [interactiveRects release];
    interactiveRects = [zones copy];

    CGFloat minH = NSHeight([[self superview] bounds]);
    [self setFrame:NSMakeRect(0, 0, contentW, MAX(minH, y))];
    [self setNeedsDisplay:YES];
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    for (StoreClickZone *z in interactiveRects) {
        if (NSPointInRect(pt, [z rect])) {
            if ([[z kind] isEqual:@"package"]) {
                [controller openPackageDetail:[z payload]];
                return;
            } else if ([[z kind] isEqual:@"screenshot"]) {
                [controller openScreenshotAtIndex:[z index]];
                return;
            } else if ([[z kind] isEqual:@"open-localdeb"]) {
                [controller selectCategory:StoreCategoryLocalDeb];
                return;
            }
        }
    }
    [super mouseDown:event];
}

- (void)drawCardAt:(NSRect)r radius:(CGFloat)rad {
    LMFill(r, kHair, rad);
    LMFill(NSInsetRect(r, 1, 1), kWhite, MAX(1, rad - 1));
}

- (void)drawRect:(NSRect)dirty {
    NSRect b = [self bounds];
    CGFloat w = NSWidth(b);
    CGFloat pad = 28.0;
    CGFloat innerW = w - pad * 2;
    LMFill(b, kCanvasBg, 0);

    CGFloat y = 24.0;

    if (![controller catalogLoaded] && [controller activeCategory] != StoreCategoryLocalDeb) {
        LMLabel(@"Loading real Debian APT package catalog…", w / 2 - 150, 214, 320, 14, YES, kMuted);
        return;
    }

    if ([controller detailPackage]) {
        StorePackage *pkg = [controller detailPackage];
        // Hero card
        NSRect heroR = NSMakeRect(pad, y, innerW, 136);
        [self drawCardAt:heroR radius:14];
        drawAppBadge(pkg, pad + 24, y + 30, 76);
        LMLabel([pkg displayName], pad + 118, y + 24, innerW - 280, 22, YES, kInk);
        NSString *sub = [NSString stringWithFormat:@"%@  ·  Version %@  ·  %@  ·  %@",
            [pkg name], [pkg version], [pkg architecture], [pkg formattedInstalledSize]];
        LMLabel(sub, pad + 118, y + 54, innerW - 280, 12.5, NO, kMuted);
        // Pills
        CGFloat px = pad + 118;
        NSString *secTag = [NSString stringWithFormat:@"Section: %@", [pkg section]];
        NSDictionary *ta = [NSDictionary dictionaryWithObjectsAndKeys:LMFont(11, YES), NSFontAttributeName, nil];
        CGFloat tw = ceil([secTag sizeWithAttributes:ta].width) + 18;
        LMFill(NSMakeRect(px, y + 84, tw, 24), 0xedf2fa, 12);
        LMLabel(secTag, px + 9, y + 89, tw - 12, 11, YES, 0x4b5870);
        px += tw + 8;
        if ([pkg isInstalled]) {
            CGFloat textW = [@"Installed" sizeWithAttributes:ta].width;
            CGFloat pillW = ceil(textW) + 24;
            LMFill(NSMakeRect(px, y + 84, pillW, 24), kGreenSoft, 12);
            LMLabel(@"Installed", px + (pillW - textW) / 2.0, y + 89, ceil(textW) + 2, 11, YES, kGreen);
        }
        y += 136 + 18;

        // Screenshots card
        NSArray *shots = [controller detailScreenshots];
        CGFloat shotCardH = ([shots count] > 0) ? 258 : 114;
        [self drawCardAt:NSMakeRect(pad, y, innerW, shotCardH) radius:14];
        LMLabel(@"Screenshots", pad + 22, y + 18, 220, 15, YES, kInk);
        LMLabel(@"screenshots.debian.net", pad + innerW - 178, y + 20, 156, 11.5, NO, kMuted);
        if ([controller loadingScreenshots]) {
            LMLabel(@"Fetching screenshots from https://screenshots.debian.net/…",
                    pad + 54, y + 58, innerW - 80, 13, NO, kMuted);
        } else if ([shots count] > 0) {
            NSUInteger count = MIN([shots count], (NSUInteger)3);
            CGFloat gap = 16.0;
            CGFloat thumbW = floor((innerW - 44 - gap * (count - 1)) / count);
            CGFloat thumbH = 168.0;
            for (NSUInteger i = 0; i < count; i++) {
                StoreScreenshot *sh = [shots objectAtIndex:i];
                NSRect tr = NSMakeRect(pad + 22 + i * (thumbW + gap), y + 54, thumbW, thumbH);
                LMFill(tr, kHair, 10);
                LMFill(NSInsetRect(tr, 1, 1), 0xf3f6fb, 9);
                NSImage *img = [sh smallImage];
                if (img) {
                    NSSize isz = [img size];
                    if (isz.width > 0 && isz.height > 0) {
                        CGFloat availW = thumbW - 10, availH = thumbH - 10;
                        CGFloat scale = MIN(availW / isz.width, availH / isz.height);
                        CGFloat dw = floor(isz.width * scale), dh = floor(isz.height * scale);
                        NSRect dr = NSMakeRect(NSMinX(tr) + (thumbW - dw) / 2.0,
                                               NSMinY(tr) + (thumbH - dh) / 2.0, dw, dh);
                        [img drawInRect:dr fromRect:NSZeroRect
                              operation:NSCompositeSourceOver fraction:1.0
                         respectFlipped:YES hints:nil];
                    }
                }
                NSString *cap = [[sh version] length]
                    ? [NSString stringWithFormat:@"Debian v%@ · Click to enlarge", [sh version]]
                    : @"Click to enlarge";
                LMLabel(cap, NSMinX(tr) + 4, NSMaxY(tr) + 7, thumbW - 8, 11, NO, kMuted);
            }
        } else {
            NSString *st = [[controller screenshotStatus] length]
                ? [controller screenshotStatus]
                : @"No screenshots available on screenshots.debian.net for this package.";
            LMLabel(st, pad + 22, y + 58, innerW - 44, 13, NO, kMuted);
        }
        y += shotCardH + 18;

        // About & Metadata card
        CGFloat descH = measureWrappedHeight([pkg fullDescription], innerW - 44, 13.5, NO);
        CGFloat depH = [[pkg depends] length] ? measureWrappedHeight([pkg depends], innerW - 44, 12, NO) + 28 : 0;
        CGFloat aboutH = 74 + descH + 136 + depH;
        [self drawCardAt:NSMakeRect(pad, y, innerW, aboutH) radius:14];
        LMLabel(@"About this package", pad + 22, y + 20, 260, 15, YES, kInk);
        drawWrappedText([pkg fullDescription], NSMakeRect(pad + 22, y + 50, innerW - 44, descH + 8), 13.5, NO, 0x2d374a, 0);

        CGFloat my = y + 60 + descH;
        LMLine(pad + 22, my, pad + innerW - 22, my, kHair, 1.0);
        my += 16;
        CGFloat half = (innerW - 60) / 2.0;
        LMLabel(@"PACKAGE NAME", pad + 22, my, half, 10.5, YES, kMuted);
        LMLabel([pkg name], pad + 22, my + 16, half, 13, YES, kInk);
        LMLabel(@"MAINTAINER", pad + 38 + half, my, half, 10.5, YES, kMuted);
        LMLabel([[pkg maintainer] length] ? [pkg maintainer] : @"Debian Maintainers",
                pad + 38 + half, my + 16, half, 12.5, NO, kInk);
        my += 48;
        LMLabel(@"VERSION / ARCH", pad + 22, my, half, 10.5, YES, kMuted);
        LMLabel([NSString stringWithFormat:@"%@ (%@)", [pkg version], [pkg architecture]],
                pad + 22, my + 16, half, 12.5, NO, kInk);
        LMLabel(@"HOMEPAGE", pad + 38 + half, my, half, 10.5, YES, kMuted);
        LMLabel([[pkg homepage] length] ? [pkg homepage] : @"Not listed",
                pad + 38 + half, my + 16, half, 12.5, NO, [[pkg homepage] length] ? kBlue : kMuted);
        if ([[pkg depends] length]) {
            my += 52;
            LMLabel(@"DEPENDENCIES", pad + 22, my, innerW - 44, 10.5, YES, kMuted);
            drawWrappedText([pkg depends], NSMakeRect(pad + 22, my + 18, innerW - 44, depH), 12, NO, 0x4b566c, 0);
        }
        return;
    }

    if ([[controller searchQuery] length] > 0 ||
        ([controller activeCategory] != StoreCategoryDiscover &&
         [controller activeCategory] != StoreCategoryRepositories &&
         [controller activeCategory] != StoreCategoryLocalDeb)) {
        NSArray *list = [controller filteredPackages];
        NSUInteger shown = MIN([list count], [controller visibleLimit]);
        NSString *hdr = [[controller searchQuery] length]
            ? [NSString stringWithFormat:@"%lu matching Debian packages", (unsigned long)[list count]]
            : [NSString stringWithFormat:@"%lu packages in %@", (unsigned long)[list count],
               [StoreValidators titleForCategory:[controller activeCategory]]];
        LMLabel(hdr, pad, y + 2, innerW - 280, 15, YES, kInk);
        NSString *sub = [NSString stringWithFormat:@"Showing %lu of %lu real APT entries",
                         (unsigned long)shown, (unsigned long)[list count]];
        LMLabel(sub, pad, y + 24, innerW - 280, 12, NO, kMuted);
        y += 56;

        if ([list count] == 0) {
            [self drawCardAt:NSMakeRect(pad, y, innerW, 120) radius:14];
            NSString *empty = ([controller activeCategory] == StoreCategoryUpdates)
                ? @"All installed Debian packages are up to date."
                : @"No packages match the current filter or search query.";
            LMLabel(empty, pad + 24, y + 48, innerW - 48, 14, YES, kMuted);
            return;
        }

        for (NSUInteger i = 0; i < shown; i++) {
            StorePackage *pkg = [list objectAtIndex:i];
            NSRect rowR = NSMakeRect(pad, y, innerW, 76);
            if (NSIntersectsRect(rowR, dirty)) {
                [self drawCardAt:rowR radius:12];
                drawAppBadge(pkg, pad + 16, y + 16, 44);
                LMLabel([pkg displayName], pad + 74, y + 13, innerW - 280, 14.5, YES, kInk);
                NSString *meta = [NSString stringWithFormat:@"%@  ·  %@  ·  %@  ·  %@",
                                  [pkg name], [pkg version], [pkg section], [pkg formattedInstalledSize]];
                LMLabel(meta, pad + 74, y + 33, innerW - 210, 11.5, NO, 0x7b869a);
                LMLabel([pkg summary], pad + 74, y + 50, innerW - 210, 12.5, NO, 0x455167);
            }
            y += 84;
        }
        return;
    }

    if ([controller activeCategory] == StoreCategoryDiscover) {
        NSArray *featured = [controller featuredPackages];
        if ([featured count] > 0) {
            StorePackage *hero = [featured objectAtIndex:0];
            NSRect hr = NSMakeRect(pad, y, innerW, 180);
            NSColor *from = LMColor(0x1b52cf), *to = LMColor(0x4b74f3);
            if (LMIsDark()) {
                // LMColor lightens accents for dark surfaces. White text needs a deeper fill.
                unsigned int accent = LMPaletteCurrent().accentFill;
                from = LMRawColor(LMMixHex(accent, 0x000000, 0.36));
                to = LMRawColor(LMMixHex(accent, 0x000000, 0.20));
            }
            NSGradient *hg = [[[NSGradient alloc] initWithStartingColor:from endingColor:to] autorelease];
            NSBezierPath *cardPath = [NSBezierPath bezierPathWithRoundedRect:hr xRadius:16 yRadius:16];
            [hg drawInBezierPath:cardPath angle:25];
            // Decorative translucent rings on right, clipped to the card
            [NSGraphicsContext saveGraphicsState];
            [cardPath addClip];
            [[LMColor(kWhite) colorWithAlphaComponent:0.10] setFill];
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(NSMaxX(hr) - 210, y - 30, 220, 220)] fill];
            [[LMColor(kWhite) colorWithAlphaComponent:0.08] setFill];
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(NSMaxX(hr) - 140, y + 40, 130, 130)] fill];
            [NSGraphicsContext restoreGraphicsState];
            drawAppBadge(hero, NSMaxX(hr) - 134, y + 48, 84);

            LMFill(NSMakeRect(pad + 28, y + 22, 148, 22), 0x3769e2, 11);
            LMLabel(@"FEATURED DEBIAN APP", pad + 38, y + 26, 136, 10.5, YES, 0xe7efff);
            LMLabel([hero displayName], pad + 28, y + 50, innerW - 200, 26, YES, kWhite);
            LMLabel([hero summary], pad + 28, y + 86, innerW - 210, 13.5, NO, 0xe4ecff);
            y += 198;
        }

        // Local .deb drop callout strip
        NSRect stripR = NSMakeRect(pad, y, innerW, 66);
        [self drawCardAt:stripR radius:12];
        LMFill(NSMakeRect(pad + 16, y + 14, 38, 38), kBlueSoft, 10);
        drawStoreGlyph(SGPackageDrop, pad + 27, y + 25, kBlue, 1.5);
        LMLabel(@"Drop a local .deb package to review it", pad + 66, y + 14, innerW - 220, 14, YES, kInk);
        LMLabel(@"Inspects control metadata, file list, and runs a real APT dependency simulation first.",
                pad + 66, y + 36, innerW - 220, 12, NO, kMuted);
        y += 88;

        // Featured grid
        LMLabel(@"Featured Debian Apps", pad, y, 300, 17, YES, kInk);
        LMLabel(@"Click any app to view screenshots from screenshots.debian.net", pad + 206, y + 4, innerW - 220, 12, NO, kMuted);
        y += 34;

        NSUInteger startIdx = ([featured count] > 1) ? 1 : 0;
        CGFloat colGap = 16.0;
        CGFloat cardW = floor((innerW - colGap) / 2.0);
        CGFloat cardH = 104.0;
        NSUInteger idx = 0;
        for (NSUInteger i = startIdx; i < [featured count] && idx < 12; i++, idx++) {
            StorePackage *pkg = [featured objectAtIndex:i];
            CGFloat cx = pad + (idx % 2) * (cardW + colGap);
            CGFloat cy = y + (idx / 2) * (cardH + 14.0);
            NSRect cr = NSMakeRect(cx, cy, cardW, cardH);
            [self drawCardAt:cr radius:13];
            drawAppBadge(pkg, cx + 16, cy + 25, 52);
            LMLabel([pkg displayName], cx + 80, cy + 16, cardW - 184, 15, YES, kInk);
            LMLabel([NSString stringWithFormat:@"%@ · %@", [pkg name], [pkg formattedInstalledSize]],
                    cx + 80, cy + 38, cardW - 184, 11.5, NO, 0x7b869a);
            drawWrappedText([pkg summary], NSMakeRect(cx + 80, cy + 56, cardW - 184, 38), 12, NO, 0x475368, 2);
        }
        NSUInteger rows = (idx + 1) / 2;
        y += rows * (cardH + 14.0) + 22;

        LMLabel(@"Browse Categories", pad, y, 240, 15, YES, kInk);
        y += 32;
        y += 48;

        NSString *stats = [NSString stringWithFormat:@"%lu real Debian APT packages available  ·  %lu installed  ·  %lu configured repositories",
            (unsigned long)[[controller allPackages] count],
            (unsigned long)[controller installedCount],
            (unsigned long)[[controller repositories] count]];
        LMLabel(stats, pad, y, innerW, 12, NO, kMuted);
        return;
    }

    if ([controller activeCategory] == StoreCategoryRepositories) {
        CGFloat formY = y;
        CGFloat formH = [[controller repoFormError] length] ? 366 : 338;
        [self drawCardAt:NSMakeRect(pad, formY, innerW, formH) radius:14];
        LMLabel(@"Add Signed APT Repository", pad + 22, formY + 18, 300, 16, YES, kInk);

        // Security bar
        LMFill(NSMakeRect(pad + 22, formY + 48, innerW - 44, 36), kGreenSoft, 9);
        drawStoreGlyph(SGShield, pad + 34, formY + 58, kGreen, 1.5);
        NSString *secMsg = [controller allowFileRepos]
            ? @"Signed repositories only (OpenPGP keyring required). HTTPS & sandbox file:/// fixtures allowed; unsigned repos rejected."
            : @"Signed repositories only (OpenPGP keyring required). HTTPS required; unsigned or trusted=yes sources are rejected.";
        LMLabel(secMsg, pad + 58, formY + 58, innerW - 92, 12, YES, kGreen);

        CGFloat halfW = floor((innerW - 60) / 2.0);
        LMLabel(@"Repository ID (slug)", pad + 22, formY + 95, halfW, 11.5, YES, kMuted);
        LMLabel(@"Repository URI", pad + 38 + halfW, formY + 95, halfW, 11.5, YES, kMuted);
        LMLabel(@"Suite (e.g. trixie)", pad + 22, formY + 155, halfW, 11.5, YES, kMuted);
        LMLabel(@"Components (e.g. main)", pad + 38 + halfW, formY + 155, halfW, 11.5, YES, kMuted);
        LMLabel(@"OpenPGP Signing Keyring (.gpg or .asc)", pad + 22, formY + 215, innerW - 180, 11.5, YES, kMuted);

        if ([[controller repoFormError] length]) {
            LMLabel([controller repoFormError], pad + 22, formY + 332, innerW - 44, 12, YES, kRed);
        }

        y += formH + 26;
        LMLabel(@"Configured APT Sources", pad, y, 280, 16, YES, kInk);
        y += 32;

        for (StoreRepository *r in [controller repositories]) {
            [self drawCardAt:NSMakeRect(pad, y, innerW, 92) radius:12];
            LMFill(NSMakeRect(pad + 18, y + 18, 36, 36), [r isManagedByStore] ? kBlueSoft : 0xedf2fa, 9);
            drawStoreGlyph(SGRepos, pad + 28, y + 28, [r isManagedByStore] ? kBlue : 0x4b5b75, 1.5);

            NSString *title = [r isManagedByStore]
                ? [NSString stringWithFormat:@"%@  (Store-managed)", [r repoId]]
                : [[r filePath] lastPathComponent];
            LMLabel(title, pad + 68, y + 14, innerW - 220, 14, YES, kInk);
            NSString *line1 = [NSString stringWithFormat:@"%@   ·   Suites: %@   ·   Components: %@",
                               [r uris], [r suites], [r components]];
            LMLabel(line1, pad + 68, y + 36, innerW - 190, 12, NO, 0x3b475d);
            NSString *keyLine = [[r signedBy] length]
                ? [NSString stringWithFormat:@"Signed-By: %@  (%@)", [r signedBy], [r format]]
                : [NSString stringWithFormat:@"Format: %@", [r format]];
            LMLabel(keyLine, pad + 68, y + 58, innerW - 190, 11.5, NO, kGreen);
            y += 102;
        }
        return;
    }

    if ([controller activeCategory] == StoreCategoryLocalDeb) {
        // Dropzone card
        NSRect dz = NSMakeRect(pad, y, innerW, 150);
        [self drawCardAt:dz radius:16];
        NSBezierPath *dash = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(dz, 10, 10) xRadius:12 yRadius:12];
        CGFloat pattern[2] = { 6.0, 5.0 };
        [dash setLineDash:pattern count:2 phase:0];
        [dash setLineWidth:1.6];
        [LMColor(0x9fb8eb) setStroke];
        [dash stroke];
        LMFill(NSMakeRect(pad + innerW / 2 - 20, y + 18, 40, 40), kBlueSoft, 12);
        drawStoreGlyph(SGPackageDrop, pad + innerW / 2 - 8, y + 30, kBlue, 1.5);
        NSString *dzTitle = @"Drag & drop a local .deb package anywhere in Store";
        NSDictionary *da = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(15, YES), NSFontAttributeName, LMColor(kInk), NSForegroundColorAttributeName, nil];
        NSSize ds = [dzTitle sizeWithAttributes:da];
        [dzTitle drawAtPoint:NSMakePoint(pad + (innerW - ds.width) / 2.0, y + 66) withAttributes:da];
        y += 168;

        if ([controller inspectingDeb]) {
            [self drawCardAt:NSMakeRect(pad, y, innerW, 78) radius:12];
            LMLabel(@"Inspecting Debian package & simulating APT dependencies…", pad + 56, y + 30, innerW - 80, 13.5, YES, kMuted);
            return;
        }
        if ([[controller localDebError] length]) {
            LMFill(NSMakeRect(pad, y, innerW, 88), 0xf4c2ca, 12);
            LMFill(NSInsetRect(NSMakeRect(pad, y, innerW, 88), 1, 1), kRedSoft, 11);
            LMLabel(@"Unable to open local package", pad + 20, y + 16, innerW - 40, 14, YES, kRed);
            drawWrappedText([controller localDebError], NSMakeRect(pad + 20, y + 40, innerW - 40, 42), 12.5, NO, kRed, 2);
            return;
        }
        if ([controller localDebPackage]) {
            StorePackage *pkg = [controller localDebPackage];
            StoreTransactionPreview *prev = [controller localDebPreview];
            // Package summary card
            [self drawCardAt:NSMakeRect(pad, y, innerW, 138) radius:14];
            drawAppBadge(pkg, pad + 22, y + 28, 68);
            LMLabel([pkg displayName], pad + 106, y + 20, innerW - 330, 20, YES, kInk);
            NSString *meta = [NSString stringWithFormat:@"%@  ·  Version %@  ·  %@  ·  %@",
                [pkg name], [pkg version], [pkg architecture], [pkg formattedInstalledSize]];
            LMLabel(meta, pad + 106, y + 48, innerW - 330, 12.5, NO, kMuted);
            LMLabel([NSString stringWithFormat:@"File: %@", [pkg localDebPath]],
                    pad + 106, y + 72, innerW - 330, 11.5, NO, 0x52627b);
            LMLabel([NSString stringWithFormat:@"Maintainer: %@", [pkg maintainer]],
                    pad + 106, y + 94, innerW - 330, 11.5, NO, kMuted);
            y += 156;

            // Description + dry-run preview card
            CGFloat descH = measureWrappedHeight([pkg fullDescription], innerW - 44, 13, NO);
            CGFloat cardH = descH + 200;
            [self drawCardAt:NSMakeRect(pad, y, innerW, cardH) radius:14];
            LMLabel(@"Package Description & Dry-Run Preview", pad + 22, y + 18, 360, 15, YES, kInk);
            drawWrappedText([pkg fullDescription], NSMakeRect(pad + 22, y + 46, innerW - 44, descH + 6), 13, NO, 0x2f3a4f, 0);

            CGFloat py = y + 58 + descH;
            LMLine(pad + 22, py, pad + innerW - 22, py, kHair, 1.0);
            py += 14;
            if (prev && [prev isOk]) {
                LMFill(NSMakeRect(pad + 22, py, innerW - 44, 34), kGreenSoft, 8);
                NSString *sum = [NSString stringWithFormat:@"APT dry-run passed: %lu to install, %lu to upgrade, %lu to remove.",
                    (unsigned long)[[prev toInstall] count],
                    (unsigned long)[[prev toUpgrade] count],
                    (unsigned long)[[prev toRemove] count]];
                LMLabel(sum, pad + 34, py + 9, innerW - 68, 12.5, YES, kGreen);
                py += 44;
                if ([[prev downloadSummary] length]) {
                    LMLabel([prev downloadSummary], pad + 22, py, innerW - 44, 12, NO, kMuted);
                    py += 20;
                }
                if ([[prev diskSummary] length]) {
                    LMLabel([prev diskSummary], pad + 22, py, innerW - 44, 12, NO, kMuted);
                    py += 20;
                }
                if ([[pkg depends] length]) {
                    LMLabel([NSString stringWithFormat:@"Depends: %@", [pkg depends]],
                            pad + 22, py + 4, innerW - 44, 11.5, NO, 0x52627b);
                }
            } else if (prev) {
                LMFill(NSMakeRect(pad + 22, py, innerW - 44, 68), kRedSoft, 8);
                LMLabel(@"APT dependency simulation reported an error:", pad + 34, py + 10, innerW - 68, 12.5, YES, kRed);
                drawWrappedText([prev errorMessage], NSMakeRect(pad + 34, py + 30, innerW - 68, 34), 11.5, NO, kRed, 2);
            }
            y += cardH + 18;

            if ([[pkg debContents] length]) {
                CGFloat contH = MIN(measureWrappedHeight([pkg debContents], innerW - 44, 11.5, NO), 240);
                [self drawCardAt:NSMakeRect(pad, y, innerW, contH + 56) radius:14];
                LMLabel(@"Archive Contents (dpkg-deb --contents)", pad + 22, y + 16, 360, 14, YES, kInk);
                drawWrappedText([pkg debContents], NSMakeRect(pad + 22, y + 42, innerW - 44, contH), 11.5, NO, 0x455167, 0);
            }
        }
    }
}

@end

// --- StoreAppController ---

@implementation StoreAppController

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [searchTimer invalidate];
    [backend release];
    [allPackages release];
    [packagesByName release];
    [featuredPackages release];
    [repositories release];
    [statusBannerText release];
    [lastTransactionLog release];
    [searchQuery release];
    [filteredPackages release];
    [detailPackage release];
    [detailScreenshots release];
    [screenshotStatus release];
    [localDebPackage release];
    [localDebPreview release];
    [localDebError release];
    [repoIdField release];
    [repoUriField release];
    [repoSuiteField release];
    [repoCompField release];
    [repoKeyField release];
    [repoFormError release];
    [pendingPreview release];
    [startupLocalDeb release];
    [startupPackage release];
    [startupView release];
    [lumenTheme release];
    [confirmWindow close]; [confirmWindow release];
    [lightboxWindow close]; [lightboxWindow release];
    [window close]; [window release];
    [super dealloc];
}

- (void)parseLaunchArguments {
    NSArray *args = [[NSProcessInfo processInfo] arguments];
    for (NSUInteger i = 1; i < [args count]; i++) {
        NSString *a = [args objectAtIndex:i];
        if ([a isEqual:@"-LocalDeb"] && i + 1 < [args count]) {
            [startupLocalDeb release];
            startupLocalDeb = [[args objectAtIndex:++i] copy];
        } else if ([a isEqual:@"-Package"] && i + 1 < [args count]) {
            [startupPackage release];
            startupPackage = [[args objectAtIndex:++i] copy];
        } else if ([a isEqual:@"-View"] && i + 1 < [args count]) {
            [startupView release];
            startupView = [[args objectAtIndex:++i] copy];
        } else if ([[a lowercaseString] hasSuffix:@".deb"] && [a hasPrefix:@"/"]) {
            [startupLocalDeb release];
            startupLocalDeb = [a copy];
        }
    }
}

- (void)loadLumenTheme {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *bundleParent = [[[NSBundle mainBundle] bundlePath] stringByDeletingLastPathComponent];
    NSString *grandParent = [bundleParent stringByDeletingLastPathComponent];
    NSArray *candidates = [NSArray arrayWithObjects:
        [[NSUserDefaults standardUserDefaults] stringForKey:@"GSTheme"] ?: @"",
        @"/work/build/Lumen.theme",
        @"/theme/Lumen.theme",
        [bundleParent stringByAppendingPathComponent:@"Lumen.theme"],
        [grandParent stringByAppendingPathComponent:@"Lumen.theme"],
        nil];

    for (NSString *path in candidates) {
        if (![path length] || ![fm fileExistsAtPath:path]) continue;
        GSTheme *t = [GSTheme loadThemeNamed:path];
        if (t && [NSStringFromClass([t class]) isEqual:@"LumenTheme"]) {
            lumenTheme = [t retain];
            [[NSUserDefaults standardUserDefaults] registerDefaults:
                [NSDictionary dictionaryWithObject:path forKey:@"GSTheme"]];
            [GSTheme setTheme:lumenTheme];
            break;
        }
    }
}

- (void)installMainMenu {
    NSMenu *mainMenu = [[[NSMenu alloc] initWithTitle:@"Lumen Store"] autorelease];

    NSMenu *storeMenu = [[[NSMenu alloc] initWithTitle:@"Lumen Store"] autorelease];
    [[mainMenu addItemWithTitle:@"Lumen Store" action:NULL keyEquivalent:@""] setSubmenu:storeMenu];
    [[storeMenu addItemWithTitle:@"Refresh APT Catalog" action:@selector(refreshCatalog:) keyEquivalent:@"r"] setTarget:self];
    [[storeMenu addItemWithTitle:@"Open Local .deb…" action:@selector(openLocalDebPanel:) keyEquivalent:@"o"] setTarget:self];
    [[storeMenu addItemWithTitle:@"Manage Repositories" action:@selector(openRepositoriesView:) keyEquivalent:@"k"] setTarget:self];
    [storeMenu addItem:[NSMenuItem separatorItem]];
    [storeMenu addItemWithTitle:@"Quit Store" action:@selector(terminate:) keyEquivalent:@"q"];

    NSMenu *browseMenu = [[[NSMenu alloc] initWithTitle:@"Browse"] autorelease];
    [[mainMenu addItemWithTitle:@"Browse" action:NULL keyEquivalent:@""] setSubmenu:browseMenu];
    for (NSUInteger i = 0; i < kSidebarCount; i++) {
        NSString *eq = (i < 9) ? [NSString stringWithFormat:@"%lu", (unsigned long)(i + 1)] : @"";
        NSMenuItem *it = [browseMenu addItemWithTitle:[NSString stringWithUTF8String:kSidebarEntries[i].label]
                                               action:@selector(menuSelectCategory:)
                                        keyEquivalent:eq];
        [it setTag:(NSInteger)kSidebarEntries[i].cat];
        [it setTarget:self];
    }

    NSMenu *editMenu = [[[NSMenu alloc] initWithTitle:@"Edit"] autorelease];
    [[mainMenu addItemWithTitle:@"Edit" action:NULL keyEquivalent:@""] setSubmenu:editMenu];
    [[editMenu addItemWithTitle:@"Find Packages" action:@selector(focusSearch:) keyEquivalent:@"f"] setTarget:self];
    [editMenu addItem:[NSMenuItem separatorItem]];
    [editMenu addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
    [editMenu addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
    [editMenu addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
    [editMenu addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];

    [NSApp setMainMenu:mainMenu];
}

- (void)menuSelectCategory:(NSMenuItem *)sender {
    [self selectCategory:(StoreCategory)[sender tag]];
}

- (void)focusSearch:(id)sender {
    [window makeFirstResponder:searchField];
}

- (NSTextField *)makeFormFieldWithPlaceholder:(NSString *)placeholder {
    NSTextField *tf = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 200, 32)];
    [tf setBezeled:YES];
    [tf setFont:LMFont(13, NO)];
    [tf setTextColor:LMColor(kInk)];
    [[tf cell] setPlaceholderString:placeholder];
    return tf;
}

// AppKit controls keep the colors they are given. Views that draw themselves
// resolve colors on each pass and only need a redraw.
- (void)appearanceChanged:(NSNotification *)note {
    NSColor *canvas = LMColor(kCanvasBg), *ink = LMColor(kInk);
    [stageScroll setBackgroundColor:canvas];
    [[stageScroll contentView] setBackgroundColor:canvas];
    [stageScroll setNeedsDisplay:YES];
    for (NSTextField *field in [NSArray arrayWithObjects:searchField, repoIdField, repoUriField,
                                repoSuiteField, repoCompField, repoKeyField, nil])
        [field setTextColor:ink];
    [lightboxCaption setTextColor:ink];
    for (NSView *view in [[confirmWindow contentView] subviews]) {
        if ([view isKindOfClass:[NSScrollView class]]) {
            NSScrollView *preview = (NSScrollView *)view;
            NSTextView *text = [preview documentView];
            [text setBackgroundColor:LMColorSurfaceBg()];
            [text setTextColor:ink];
            [preview setBackgroundColor:LMColorSurfaceBg()];
            [[preview contentView] setBackgroundColor:LMColorSurfaceBg()];
            [preview setNeedsDisplay:YES];
        }
    }
    [surface setNeedsDisplay:YES];
    [stageView setNeedsDisplay:YES];
}

- (void)startApplication {
    [self parseLaunchArguments];
    [self loadLumenTheme];
    if (getenv("LUMEN_DESKTOP")) {
        [self installMainMenu];
    }

    allPackages = [[NSArray alloc] init];
    packagesByName = [[NSDictionary alloc] init];
    featuredPackages = [[NSArray alloc] init];
    repositories = [[NSArray alloc] init];
    filteredPackages = [[NSArray alloc] init];
    detailScreenshots = [[NSArray alloc] init];
    searchQuery = [@"" copy];
    activeCategory = StoreCategoryDiscover;
    visibleLimit = 80;

    backend = [[StoreAPTBackend alloc] initWithDelegate:self];

    // Persistent form fields for Repositories page
    repoIdField = [self makeFormFieldWithPlaceholder:@"e.g. fieldwork-extras"];
    repoUriField = [self makeFormFieldWithPlaceholder:
        [backend allowFileRepos] ? @"https://packages.example.org/debian or file:///..." : @"https://packages.example.org/debian"];
    repoSuiteField = [self makeFormFieldWithPlaceholder:@"trixie"];
    repoCompField = [self makeFormFieldWithPlaceholder:@"main"];
    repoKeyField = [self makeFormFieldWithPlaceholder:@"/path/to/signing-key.gpg or .asc"];

    NSRect frame = NSMakeRect(0, 0, 1200, 760);
    window = [[NSWindow alloc] initWithContentRect:frame
        styleMask:NSTitledWindowMask | NSClosableWindowMask | NSMiniaturizableWindowMask | NSResizableWindowMask
          backing:NSBackingStoreBuffered defer:NO];
    [window setReleasedWhenClosed:NO];
    [window setMinSize:NSMakeSize(980, 500)];
    [window setTitle:@"Lumen Store"];

    surface = [[[StoreSurfaceView alloc] initWithFrame:frame controller:self] autorelease];
    [window setContentView:surface];

    // Toolbar controls
    backBtn = makePillButton(surface, @"", NSMakeRect(kSidebarW + 16, 16, 32, 32),
                             StoreBtnSecondary, self, @selector(navigateBack:));
    [(StorePillButton *)backBtn setGlyph:SGBack];
    [backBtn setHidden:YES];

    searchField = [[[NSSearchField alloc] initWithFrame:NSMakeRect(600, 16, 280, 32)] autorelease];
    [searchField setFont:LMFont(13, NO)];
    [searchField setTextColor:LMColor(kInk)];
    [[searchField cell] setPlaceholderString:@"Search apps and packages…"];
    [searchField setTarget:self];
    [searchField setAction:@selector(searchSubmitted:)];
    [surface addSubview:searchField];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(searchTextDidChange:)
                                                 name:NSControlTextDidChangeNotification
                                               object:searchField];

    openDebBtn = makePillButton(surface, @"Open .deb", NSMakeRect(0, 16, 98, 32),
                                StoreBtnSecondary, self, @selector(openLocalDebPanel:));
    [(StorePillButton *)openDebBtn setGlyph:SGLocalDeb];

    addRepoBtn = makePillButton(surface, @"Add Repo", NSMakeRect(0, 16, 96, 32),
                                StoreBtnSecondary, self, @selector(openRepositoriesView:));
    [(StorePillButton *)addRepoBtn setGlyph:SGPlus];

    refreshBtn = makePillButton(surface, @"", NSMakeRect(0, 16, 32, 32),
                                StoreBtnSecondary, self, @selector(refreshCatalog:));
    [(StorePillButton *)refreshBtn setGlyph:SGRefresh];

    spinner = [[[NSProgressIndicator alloc] initWithFrame:NSMakeRect(0, 22, 20, 20)] autorelease];
    [spinner setStyle:NSProgressIndicatorSpinningStyle];
    [spinner setIndeterminate:YES];
    [spinner setHidden:YES];
    [surface addSubview:spinner];

    // Main scrollable stage
    stageScroll = [[[NSScrollView alloc] initWithFrame:NSMakeRect(kSidebarW, kToolbarH, 976, 696)] autorelease];
    [stageScroll setBorderType:NSNoBorder];
    [stageScroll setHasVerticalScroller:YES];
    [stageScroll setHasHorizontalScroller:NO];
    // Reserve the gutter from the first layout. Auto-hiding would resize
    // the clip while its document is still computing the minimum height.
    [stageScroll setAutohidesScrollers:NO];
    [stageScroll setDrawsBackground:YES];
    stageView = [[[StoreStageView alloc] initWithFrame:(NSRect){NSZeroPoint, [stageScroll contentSize]} controller:self] autorelease];
    [stageScroll setDocumentView:stageView];
    [surface addSubview:stageScroll];
    [self appearanceChanged:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(appearanceChanged:)
                                                 name:LMAppearanceDidChangeNotification
                                               object:nil];

    if (LMHeaderClass()) {
        [LMHeaderClass() attachTo:surface title:@"Store" menuX:178];
    }

    [self layoutMainWindow];
    [window center];
    [window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];

    if ([startupView isEqual:@"repositories"]) activeCategory = StoreCategoryRepositories;
    else if ([startupView isEqual:@"localdeb"]) activeCategory = StoreCategoryLocalDeb;
    else if ([startupView isEqual:@"installed"]) activeCategory = StoreCategoryInstalled;
    else if ([startupView isEqual:@"updates"]) activeCategory = StoreCategoryUpdates;

    if ([startupLocalDeb length]) {
        [self inspectLocalDebPath:startupLocalDeb];
    }

    [self refreshCatalog:nil];
}

- (BOOL)application:(NSApplication *)app openFile:(NSString *)filename {
    if ([[filename lowercaseString] hasSuffix:@".deb"]) {
        [self inspectLocalDebPath:filename];
        return YES;
    }
    return NO;
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(id)app { return YES; }

- (void)layoutMainWindow {
    NSRect b = [surface bounds];
    CGFloat w = NSWidth(b), h = NSHeight(b);

    [refreshBtn setFrame:NSMakeRect(w - 48, 16, 32, 32)];
    [spinner setFrame:NSMakeRect(w - 42, 22, 20, 20)];
    [addRepoBtn setFrame:NSMakeRect(w - 152, 16, 96, 32)];
    [openDebBtn setFrame:NSMakeRect(w - 258, 16, 98, 32)];

    CGFloat searchW = MAX(220, MIN(320, w - kSidebarW - 580));
    CGFloat searchX = w - 274 - searchW;
    [searchField setFrame:NSMakeRect(searchX, 16, searchW, 32)];

    CGFloat topY = kToolbarH + ([statusBannerText length] ? kBannerH : 0);
    [stageScroll setFrame:NSMakeRect(kSidebarW, topY, w - kSidebarW, MAX(120, h - topY - 12))];

    // Banner action buttons (re-added cleanly on surface if banner active)
    for (NSView *v in [[[surface subviews] copy] autorelease]) {
        if ([v tag] == 9901 || [v tag] == 9902) [v removeFromSuperview];
    }
    if ([statusBannerText length]) {
        if ([lastTransactionLog length]) {
            StorePillButton *logB = makePillButton(surface, @"View Log",
                NSMakeRect(w - 176, kToolbarH + 6, 80, 26), StoreBtnSecondary, self, @selector(showLastTransactionLog:));
            [logB setTag:9901];
        }
        StorePillButton *disB = makePillButton(surface, @"Dismiss",
            NSMakeRect(w - 88, kToolbarH + 6, 72, 26), StoreBtnSecondary, self, @selector(dismissStatusBanner:));
        [disB setTag:9902];
    }

    [stageView rebuildContentForWidth:[stageScroll contentSize].width];
    [surface setNeedsDisplay:YES];
}

- (void)setStatusBanner:(NSString *)text isError:(BOOL)isError log:(NSString *)logText {
    [text retain]; [statusBannerText release]; statusBannerText = text;
    statusBannerIsError = isError;
    if (logText) {
        [logText retain]; [lastTransactionLog release]; lastTransactionLog = logText;
    }
    [self layoutMainWindow];
}

- (void)dismissStatusBanner:(id)sender {
    [self setStatusBanner:nil isError:NO log:nil];
}

- (void)showLastTransactionLog:(id)sender {
    if (![lastTransactionLog length]) return;
    NSAlert *alert = [[[NSAlert alloc] init] autorelease];
    [alert setMessageText:@"APT Transaction Output"];
    [alert setInformativeText:([lastTransactionLog length] > 1800)
        ? [lastTransactionLog substringFromIndex:[lastTransactionLog length] - 1800]
        : lastTransactionLog];
    [alert addButtonWithTitle:@"Close"];
    [alert runModal];
}

- (BOOL)handleSidebarClickAtPoint:(NSPoint)pt {
    for (NSUInteger i = 0; i < kSidebarCount; i++) {
        NSRect r = NSMakeRect(10, sidebarRowY(i, NSHeight([surface bounds])), kSidebarW - 20, 30);
        if (NSPointInRect(pt, r)) {
            [self selectCategory:kSidebarEntries[i].cat];
            return YES;
        }
    }
    return NO;
}

// --- Navigation & Filtering ---

- (void)selectCategory:(StoreCategory)cat {
    activeCategory = cat;
    [detailPackage release]; detailPackage = nil;
    [backBtn setHidden:YES];
    visibleLimit = 80;
    filterMode = 0;
    if ([searchQuery length]) {
        [searchQuery release]; searchQuery = [@"" copy];
        [searchField setStringValue:@""];
    }
    [self recomputeFilteredPackages];
    [self layoutMainWindow];
    [[stageScroll documentView] scrollPoint:NSZeroPoint];
    if (getenv("LUMEN_STORE_TEST")) {
        NSLog(@"Store: view=%@ count=%lu", [StoreValidators titleForCategory:cat],
              (unsigned long)[filteredPackages count]);
    }
}

- (void)openRepositoriesView:(id)sender {
    [self selectCategory:StoreCategoryRepositories];
    [window makeFirstResponder:repoIdField];
}

- (void)openPackageDetail:(StorePackage *)pkg {
    if (!pkg) return;
    returnCategory = activeCategory;
    [pkg retain]; [detailPackage release]; detailPackage = pkg;
    [backBtn setHidden:NO];
    [detailScreenshots release]; detailScreenshots = [[NSArray alloc] init];
    [screenshotStatus release]; screenshotStatus = [@"" copy];
    loadingScreenshots = YES;
    screenshotGeneration++;

    [self layoutMainWindow];
    [[stageScroll documentView] scrollPoint:NSZeroPoint];

    if (![pkg detailsLoaded] && ![pkg localDebPath]) {
        [backend loadDetailsForPackageAsync:[pkg name]];
    }
    [backend fetchScreenshotsForPackageAsync:[pkg name] generation:screenshotGeneration];

    if (getenv("LUMEN_STORE_TEST")) {
        NSLog(@"Store: detail=%@ version=%@ installed=%d",
              [pkg name], [pkg version], [pkg isInstalled] ? 1 : 0);
    }
}

- (void)navigateBack:(id)sender {
    [detailPackage release]; detailPackage = nil;
    [backBtn setHidden:YES];
    activeCategory = returnCategory;
    [self layoutMainWindow];
    [[stageScroll documentView] scrollPoint:NSZeroPoint];
}

- (void)searchTextDidChange:(NSNotification *)note {
    [searchTimer invalidate];
    searchTimer = [NSTimer scheduledTimerWithTimeInterval:0.15
                                                   target:self
                                                 selector:@selector(applySearchTimer:)
                                                 userInfo:nil
                                                  repeats:NO];
}

- (void)searchSubmitted:(id)sender {
    [searchTimer invalidate];
    searchTimer = nil;
    [self applySearchNow];
}

- (void)applySearchTimer:(NSTimer *)t {
    searchTimer = nil;
    [self applySearchNow];
}

- (void)applySearchNow {
    NSString *q = [[searchField stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    [searchQuery release];
    searchQuery = [q copy];
    if ([searchQuery length]) {
        [detailPackage release]; detailPackage = nil;
        [backBtn setHidden:YES];
    }
    visibleLimit = 80;
    [self recomputeFilteredPackages];
    [self layoutMainWindow];
    [[stageScroll documentView] scrollPoint:NSZeroPoint];
    if (getenv("LUMEN_STORE_TEST")) {
        NSLog(@"Store: search=<%@> matches=%lu", searchQuery, (unsigned long)[filteredPackages count]);
    }
}

- (void)clearSearch:(id)sender {
    [searchField setStringValue:@""];
    [self applySearchNow];
}

- (void)setFilterMode:(NSInteger)mode {
    filterMode = mode;
    visibleLimit = 80;
    [self recomputeFilteredPackages];
    [self layoutMainWindow];
}

- (void)loadMorePackages:(id)sender {
    visibleLimit += 100;
    [self layoutMainWindow];
}

- (void)recomputeFilteredPackages {
    NSMutableArray *exact = [NSMutableArray array];
    NSMutableArray *prefix = [NSMutableArray array];
    NSMutableArray *rest = [NSMutableArray array];
    NSString *q = [searchQuery lowercaseString];
    BOOL searching = ([q length] > 0);

    for (StorePackage *pkg in allPackages) {
        if (!searching) {
            if (activeCategory == StoreCategoryInstalled) {
                if (![pkg isInstalled]) continue;
            } else if (activeCategory == StoreCategoryUpdates) {
                if (![pkg isUpgradable]) continue;
            } else if (activeCategory != StoreCategoryDiscover &&
                       activeCategory != StoreCategoryRepositories &&
                       activeCategory != StoreCategoryLocalDeb) {
                if ([pkg category] != activeCategory) continue;
            } else {
                continue;
            }
        }
        if (filterMode == 1 && ![pkg isInstalled]) continue;
        if (filterMode == 2 && [pkg isInstalled]) continue;

        if (searching) {
            NSString *n = [[pkg name] lowercaseString];
            NSString *dn = [[pkg displayName] lowercaseString];
            if ([n isEqual:q] || [dn isEqual:q]) {
                [exact addObject:pkg];
            } else if ([n hasPrefix:q] || [dn hasPrefix:q]) {
                [prefix addObject:pkg];
            } else if ([n rangeOfString:q].location != NSNotFound ||
                       [[pkg summary] rangeOfString:q options:NSCaseInsensitiveSearch].location != NSNotFound ||
                       [[pkg section] rangeOfString:q options:NSCaseInsensitiveSearch].location != NSNotFound) {
                [rest addObject:pkg];
            }
        } else {
            if ([pkg isFeatured]) [exact addObject:pkg];
            else [rest addObject:pkg];
        }
    }

    NSMutableArray *combined = [NSMutableArray arrayWithCapacity:[exact count] + [prefix count] + [rest count]];
    [combined addObjectsFromArray:exact];
    [combined addObjectsFromArray:prefix];
    [combined addObjectsFromArray:rest];
    [filteredPackages release];
    filteredPackages = [combined retain];
}

// --- Refresh & Local .deb ---

- (void)refreshCatalog:(id)sender {
    [refreshBtn setHidden:YES];
    [spinner setHidden:NO];
    [spinner startAnimation:nil];
    [backend loadCatalogAsync];
}

- (void)openLocalDebPanel:(id)sender {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setCanChooseFiles:YES];
    [panel setCanChooseDirectories:NO];
    [panel setAllowsMultipleSelection:NO];
    [panel setTitle:@"Choose a Local Debian Package (.deb)"];
    if ([panel runModal] == NSOKButton) {
        NSString *path = [[panel filenames] firstObject];
        if ([path length]) {
            [self inspectLocalDebPath:path];
        }
    }
}

- (void)inspectLocalDebPath:(NSString *)path {
    activeCategory = StoreCategoryLocalDeb;
    [detailPackage release]; detailPackage = nil;
    [backBtn setHidden:YES];
    [localDebPackage release]; localDebPackage = nil;
    [localDebPreview release]; localDebPreview = nil;
    [localDebError release]; localDebError = nil;
    inspectingDeb = YES;
    [self layoutMainWindow];
    [[stageScroll documentView] scrollPoint:NSZeroPoint];
    [backend inspectLocalDebAsync:path];
}

- (void)browseKeyringFile:(id)sender {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setCanChooseFiles:YES];
    [panel setCanChooseDirectories:NO];
    [panel setAllowsMultipleSelection:NO];
    [panel setTitle:@"Select OpenPGP Repository Signing Key (.gpg or .asc)"];
    if ([panel runModal] == NSOKButton) {
        NSString *path = [[panel filenames] firstObject];
        if ([path length]) {
            [repoKeyField setStringValue:path];
        }
    }
}

// --- Transaction Preview & Confirmation Flow ---

- (void)requestAction:(NSString *)action forPackage:(StorePackage *)pkg {
    if (!pkg || busyTransaction) return;
    [self setStatusBanner:[NSString stringWithFormat:@"Running read-only APT simulation for %@…", [pkg name]]
                  isError:NO log:nil];
    [backend previewPackageActionAsync:action packageName:[pkg name]];
}

- (void)requestInstallCurrentLocalDeb:(id)sender {
    if (!localDebPreview || ![localDebPreview isOk] || busyTransaction) return;
    [self showConfirmationWindowForPreview:localDebPreview];
}

- (void)requestAddRepoFromForm:(id)sender {
    if (busyTransaction) return;
    [repoFormError release]; repoFormError = nil;
    [self setStatusBanner:@"Validating repository settings and OpenPGP signing keyring…" isError:NO log:nil];
    [backend previewAddRepoAsync:[repoIdField stringValue]
                             uri:[repoUriField stringValue]
                           suite:[repoSuiteField stringValue]
                      components:[repoCompField stringValue]
                     keyringPath:[repoKeyField stringValue]];
}

- (void)requestRemoveRepo:(NSString *)repoId {
    if (![repoId length] || busyTransaction) return;
    [backend previewRemoveRepoAsync:repoId];
}

- (void)showConfirmationWindowForPreview:(StoreTransactionPreview *)preview {
    [confirmWindow close];
    [confirmWindow release];
    confirmWindow = nil;
    [pendingPreview release];
    pendingPreview = [preview retain];

    NSRect wr = NSMakeRect(0, 0, 560, 420);
    confirmWindow = [[NSWindow alloc] initWithContentRect:wr
        styleMask:NSTitledWindowMask | NSClosableWindowMask
          backing:NSBackingStoreBuffered defer:NO];
    [confirmWindow setReleasedWhenClosed:NO];
    [confirmWindow setTitle:@"Confirm System Change"];

    NSView *cv = [[[NSView alloc] initWithFrame:wr] autorelease];
    [confirmWindow setContentView:cv];

    // Header
    NSTextField *hdr = [[[NSTextField alloc] initWithFrame:NSMakeRect(24, 372, 512, 28)] autorelease];
    [hdr setBezeled:NO]; [hdr setDrawsBackground:NO]; [hdr setEditable:NO]; [hdr setSelectable:NO];
    [hdr setFont:LMFont(18, YES)]; [hdr setTextColor:LMColor(kInk)];
    [hdr setStringValue:[preview title]];
    [cv addSubview:hdr];

    // Summary line
    NSMutableString *sum = [NSMutableString string];
    if ([[preview action] isEqual:@"add-repo"]) {
        [sum appendFormat:@"Signed repository '%@' (%@ %@)", [preview repoId], [preview repoURI], [preview repoSuite]];
    } else if ([[preview action] isEqual:@"remove-repo"]) {
        [sum appendFormat:@"Remove Store-managed repository '%@'", [preview repoId]];
    } else {
        [sum appendFormat:@"To install: %lu   ·   To upgrade: %lu   ·   To remove: %lu",
            (unsigned long)[[preview toInstall] count],
            (unsigned long)[[preview toUpgrade] count],
            (unsigned long)[[preview toRemove] count]];
    }
    NSTextField *sub = [[[NSTextField alloc] initWithFrame:NSMakeRect(24, 344, 512, 22)] autorelease];
    [sub setBezeled:NO]; [sub setDrawsBackground:NO]; [sub setEditable:NO]; [sub setSelectable:NO];
    [sub setFont:LMFont(13, YES)]; [sub setTextColor:LMColor(kBlueDark)];
    [sub setStringValue:sum];
    [cv addSubview:sub];

    // Scrollable preview details
    NSScrollView *sv = [[[NSScrollView alloc] initWithFrame:NSMakeRect(24, 114, 512, 218)] autorelease];
    [sv setBorderType:NSBezelBorder];
    [sv setHasVerticalScroller:YES];
    NSTextView *tv = [[[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, 496, 218)] autorelease];
    [tv setEditable:NO];
    [tv setFont:[NSFont fontWithName:@"DejaVu Sans Mono" size:11.5] ?: LMFont(11.5, NO)];
    [tv setString:[preview rawOutput]];
    [sv setDocumentView:tv];
    [cv addSubview:sv];

    // Privilege boundary notice
    NSTextField *sec = [[[NSTextField alloc] initWithFrame:NSMakeRect(24, 68, 512, 36)] autorelease];
    [sec setBezeled:NO]; [sec setDrawsBackground:NO]; [sec setEditable:NO]; [sec setSelectable:NO];
    [sec setFont:LMFont(11.5, NO)]; [sec setTextColor:LMColor(kMuted)];
    BOOL previewOnly = getenv("LUMEN_STORE_PREVIEW") != NULL;
    [sec setStringValue:previewOnly ? @"Preview only. This session cannot change packages or repositories." :
        @"Only install packages and signing keys from sources you trust. Packages can run code with administrator privileges."];
    [cv addSubview:sec];

    // Buttons
    makePillButton(cv, @"Cancel", NSMakeRect(306, 20, 100, 36), StoreBtnSecondary, self, @selector(cancelConfirmation:));
    if (!previewOnly) makePillButton(cv, @"Confirm & Apply", NSMakeRect(416, 20, 120, 36), StoreBtnPrimary, self, @selector(confirmTransaction:));

    [self appearanceChanged:nil];
    [confirmWindow center];
    [confirmWindow makeKeyAndOrderFront:nil];

    if (getenv("LUMEN_STORE_TEST")) {
        NSLog(@"Store: preview-ready action=%@ target=%@ ok=1",
              [preview action], [[preview targetName] length] ? [preview targetName] : [preview repoId]);
    }
}

- (void)cancelConfirmation:(id)sender {
    [confirmWindow close];
    [pendingPreview release];
    pendingPreview = nil;
}

- (void)confirmTransaction:(id)sender {
    if (!pendingPreview) return;
    StoreTransactionPreview *tx = [[pendingPreview retain] autorelease];
    [confirmWindow close];
    [pendingPreview release];
    pendingPreview = nil;

    busyTransaction = YES;
    [refreshBtn setHidden:YES];
    [spinner setHidden:NO];
    [spinner startAnimation:nil];
    [self setStatusBanner:[NSString stringWithFormat:@"Applying: %@…", [tx title]] isError:NO log:nil];
    [backend executeTransactionAsync:tx];
}

// --- Screenshot Lightbox ---

- (void)openScreenshotAtIndex:(NSInteger)index {
    if (index < 0 || index >= (NSInteger)[detailScreenshots count]) return;
    lightboxIndex = index;
    StoreScreenshot *shot = [detailScreenshots objectAtIndex:(NSUInteger)index];

    if (!lightboxWindow) {
        NSRect wr = NSMakeRect(0, 0, 840, 580);
        lightboxWindow = [[NSWindow alloc] initWithContentRect:wr
            styleMask:NSTitledWindowMask | NSClosableWindowMask | NSResizableWindowMask
              backing:NSBackingStoreBuffered defer:NO];
        [lightboxWindow setReleasedWhenClosed:NO];
        NSView *cv = [[[NSView alloc] initWithFrame:wr] autorelease];
        [lightboxWindow setContentView:cv];

        lightboxImageView = [[[NSImageView alloc] initWithFrame:NSMakeRect(20, 62, 800, 498)] autorelease];
        [lightboxImageView setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
        [lightboxImageView setImageScaling:NSImageScaleProportionallyUpOrDown];
        [lightboxImageView setImageFrameStyle:NSImageFrameGroove];
        [cv addSubview:lightboxImageView];

        lightboxCaption = [[[NSTextField alloc] initWithFrame:NSMakeRect(20, 20, 490, 26)] autorelease];
        [lightboxCaption setBezeled:NO]; [lightboxCaption setDrawsBackground:NO]; [lightboxCaption setEditable:NO]; [lightboxCaption setSelectable:NO];
        [lightboxCaption setFont:LMFont(13, YES)]; [lightboxCaption setTextColor:LMColor(kInk)];
        [cv addSubview:lightboxCaption];

        makePillButton(cv, @"Previous", NSMakeRect(536, 16, 88, 32), StoreBtnSecondary, self, @selector(lightboxPrev:));
        makePillButton(cv, @"Next", NSMakeRect(632, 16, 88, 32), StoreBtnSecondary, self, @selector(lightboxNext:));
        makePillButton(cv, @"Close", NSMakeRect(728, 16, 92, 32), StoreBtnPrimary, self, @selector(lightboxClose:));
    }

    [lightboxWindow setTitle:[NSString stringWithFormat:@"%@ — Screenshot (%ld/%lu)",
        [detailPackage displayName], (long)(index + 1), (unsigned long)[detailScreenshots count]]];
    [lightboxImageView setImage:[shot fullImage] ?: [shot smallImage]];
    [lightboxCaption setStringValue:[NSString stringWithFormat:@"%@  ·  Debian v%@  ·  screenshots.debian.net",
        [detailPackage name], [shot version]]];
    [lightboxWindow center];
    [lightboxWindow makeKeyAndOrderFront:nil];

    if (![shot fullImage]) {
        [backend fetchFullScreenshotAsync:shot packageName:[detailPackage name]];
    }
}

- (void)lightboxPrev:(id)sender {
    if (![detailScreenshots count]) return;
    NSInteger next = (lightboxIndex - 1 + (NSInteger)[detailScreenshots count]) % (NSInteger)[detailScreenshots count];
    [self openScreenshotAtIndex:next];
}

- (void)lightboxNext:(id)sender {
    if (![detailScreenshots count]) return;
    NSInteger next = (lightboxIndex + 1) % (NSInteger)[detailScreenshots count];
    [self openScreenshotAtIndex:next];
}

- (void)lightboxClose:(id)sender {
    [lightboxWindow orderOut:nil];
}

// --- StoreAPTBackendDelegate ---

- (void)backend:(StoreAPTBackend *)b didLoadCatalog:(NSDictionary *)catalog {
    [allPackages release];
    allPackages = [[catalog objectForKey:@"packages"] retain];
    [packagesByName release];
    packagesByName = [[catalog objectForKey:@"byName"] retain];
    [repositories release];
    repositories = [[catalog objectForKey:@"repositories"] retain];
    installedCount = [[catalog objectForKey:@"installedCount"] unsignedIntegerValue];
    upgradableCount = [[catalog objectForKey:@"upgradableCount"] unsignedIntegerValue];
    catalogLoaded = YES;

    // Build curated featured list dynamically from packages genuinely present in the system APT cache
    NSMutableArray *feat = [NSMutableArray array];
    for (NSString *fname in [StoreValidators featuredPackageNames]) {
        StorePackage *p = [packagesByName objectForKey:fname];
        if (p) [feat addObject:p];
    }
    if (![feat count]) {
        for (NSUInteger i = 0; i < MIN([allPackages count], (NSUInteger)8); i++) {
            [feat addObject:[allPackages objectAtIndex:i]];
        }
    }
    [featuredPackages release];
    featuredPackages = [feat retain];

    // Refresh currently viewed detail package instance if present
    if (detailPackage && ![detailPackage localDebPath]) {
        StorePackage *updated = [packagesByName objectForKey:[detailPackage name]];
        if (updated) {
            if ([detailPackage detailsLoaded]) {
                [updated setFullDescription:[detailPackage fullDescription]];
                [updated setDepends:[detailPackage depends]];
                [updated setDetailsLoaded:YES];
            }
            [updated retain];
            [detailPackage release];
            detailPackage = updated;
        }
    }

    if (!busyTransaction) {
        [spinner stopAnimation:nil];
        [spinner setHidden:YES];
        [refreshBtn setHidden:NO];
    }

    [self recomputeFilteredPackages];
    [self layoutMainWindow];

    if (getenv("LUMEN_STORE_TEST")) {
        NSLog(@"Store: catalog-loaded total=%lu installed=%lu upgradable=%lu repos=%lu featured=%lu",
              (unsigned long)[allPackages count], (unsigned long)installedCount,
              (unsigned long)upgradableCount, (unsigned long)[repositories count],
              (unsigned long)[featuredPackages count]);
    }

    if ([startupPackage length]) {
        StorePackage *target = [packagesByName objectForKey:startupPackage];
        [startupPackage release]; startupPackage = nil;
        if (target) [self openPackageDetail:target];
    }
}

- (void)backend:(StoreAPTBackend *)b didFailCatalog:(NSString *)error {
    [spinner stopAnimation:nil];
    [spinner setHidden:YES];
    [refreshBtn setHidden:NO];
    [self setStatusBanner:error isError:YES log:error];
}

- (void)backend:(StoreAPTBackend *)b didLoadDetails:(NSDictionary *)details forPackage:(NSString *)pkgName {
    StorePackage *pkg = [packagesByName objectForKey:pkgName];
    if (!pkg) return;
    if ([details objectForKey:@"fullDescription"]) [pkg setFullDescription:[details objectForKey:@"fullDescription"]];
    if ([details objectForKey:@"depends"]) [pkg setDepends:[details objectForKey:@"depends"]];
    if ([details objectForKey:@"homepage"]) [pkg setHomepage:[details objectForKey:@"homepage"]];
    if ([details objectForKey:@"maintainer"]) [pkg setMaintainer:[details objectForKey:@"maintainer"]];
    if ([details objectForKey:@"version"]) [pkg setVersion:[details objectForKey:@"version"]];
    if ([details objectForKey:@"installedSizeKB"]) [pkg setInstalledSizeKB:[[details objectForKey:@"installedSizeKB"] longLongValue]];
    [pkg setDetailsLoaded:YES];

    if (detailPackage && [[detailPackage name] isEqual:pkgName]) {
        [self layoutMainWindow];
    }
}

- (void)backend:(StoreAPTBackend *)b didLoadScreenshots:(NSArray *)screenshots
     forPackage:(NSString *)pkgName generation:(NSInteger)gen status:(NSString *)status {
    if (gen != screenshotGeneration || !detailPackage || ![[detailPackage name] isEqual:pkgName]) return;
    [detailScreenshots release];
    detailScreenshots = [screenshots retain];
    [screenshotStatus release];
    screenshotStatus = [status copy];
    loadingScreenshots = NO;
    [self layoutMainWindow];

    if (getenv("LUMEN_STORE_TEST")) {
        NSLog(@"Store: screenshots pkg=%@ count=%lu status=<%@>",
              pkgName, (unsigned long)[detailScreenshots count], screenshotStatus ?: @"");
    }
}

- (void)backend:(StoreAPTBackend *)b didLoadFullImage:(NSImage *)image forScreenshot:(StoreScreenshot *)shot {
    if (!image || !lightboxWindow || ![lightboxWindow isVisible]) return;
    if (lightboxIndex >= 0 && lightboxIndex < (NSInteger)[detailScreenshots count] &&
        [detailScreenshots objectAtIndex:(NSUInteger)lightboxIndex] == shot) {
        [lightboxImageView setImage:image];
    }
}

- (void)backend:(StoreAPTBackend *)b didInspectLocalDeb:(StorePackage *)pkg
        preview:(StoreTransactionPreview *)preview error:(NSString *)error {
    inspectingDeb = NO;
    [localDebPackage release]; localDebPackage = [pkg retain];
    [localDebPreview release]; localDebPreview = [preview retain];
    [localDebError release]; localDebError = [error copy];
    [self layoutMainWindow];

    if (getenv("LUMEN_STORE_TEST")) {
        NSLog(@"Store: local-deb pkg=%@ ok=%d err=<%@>",
              pkg ? [pkg name] : @"none", (preview && [preview isOk]) ? 1 : 0, error ?: @"");
    }
}

- (void)backend:(StoreAPTBackend *)b didPreparePreview:(StoreTransactionPreview *)preview {
    [self dismissStatusBanner:nil];
    if (![preview isOk]) {
        if ([[preview action] isEqual:@"add-repo"]) {
            [repoFormError release];
            repoFormError = [[preview errorMessage] copy];
            [self layoutMainWindow];
        }
        [self setStatusBanner:[preview errorMessage] isError:YES log:[preview rawOutput]];
        if (getenv("LUMEN_STORE_TEST")) {
            NSLog(@"Store: preview-failed action=%@ err=<%@>", [preview action], [preview errorMessage]);
        }
        return;
    }
    [self showConfirmationWindowForPreview:preview];
}

- (void)backend:(StoreAPTBackend *)b didFinishTransaction:(StoreTransactionPreview *)preview
         status:(int)exitCode output:(NSString *)output {
    busyTransaction = NO;
    [spinner stopAnimation:nil];
    [spinner setHidden:YES];
    [refreshBtn setHidden:NO];

    if (exitCode == 0) {
        if ([[preview action] isEqual:@"add-repo"]) {
            [repoIdField setStringValue:@""];
            [repoUriField setStringValue:@""];
            [repoKeyField setStringValue:@""];
            [repoFormError release]; repoFormError = nil;
        }
        [self setStatusBanner:[NSString stringWithFormat:@"Completed: %@", [preview title]]
                      isError:NO log:output];
        [self refreshCatalog:nil];
    } else {
        [self setStatusBanner:[NSString stringWithFormat:@"Failed (%d): %@", exitCode, [preview title]]
                      isError:YES log:output];
    }

    if (getenv("LUMEN_STORE_TEST")) {
        NSLog(@"Store: transaction-done action=%@ status=%d", [preview action], exitCode);
    }
}

// --- Accessors ---

- (StoreCategory)activeCategory { return activeCategory; }
- (StorePackage *)detailPackage { return detailPackage; }
- (NSArray *)featuredPackages { return featuredPackages; }
- (NSArray *)filteredPackages { return filteredPackages; }
- (NSArray *)allPackages { return allPackages; }
- (NSArray *)repositories { return repositories; }
- (NSUInteger)installedCount { return installedCount; }
- (NSUInteger)upgradableCount { return upgradableCount; }
- (BOOL)catalogLoaded { return catalogLoaded; }
- (BOOL)busyTransaction { return busyTransaction; }
- (NSString *)statusBannerText { return statusBannerText; }
- (BOOL)statusBannerIsError { return statusBannerIsError; }
- (NSString *)searchQuery { return searchQuery; }
- (NSInteger)filterMode { return filterMode; }
- (NSUInteger)visibleLimit { return visibleLimit; }
- (NSArray *)detailScreenshots { return detailScreenshots; }
- (NSString *)screenshotStatus { return screenshotStatus; }
- (BOOL)loadingScreenshots { return loadingScreenshots; }
- (StorePackage *)localDebPackage { return localDebPackage; }
- (StoreTransactionPreview *)localDebPreview { return localDebPreview; }
- (NSString *)localDebError { return localDebError; }
- (BOOL)inspectingDeb { return inspectingDeb; }
- (NSString *)repoFormError { return repoFormError; }
- (NSTextField *)repoIdField { return repoIdField; }
- (NSTextField *)repoUriField { return repoUriField; }
- (NSTextField *)repoSuiteField { return repoSuiteField; }
- (NSTextField *)repoCompField { return repoCompField; }
- (NSTextField *)repoKeyField { return repoKeyField; }
- (BOOL)allowFileRepos { return [backend allowFileRepos]; }

@end
