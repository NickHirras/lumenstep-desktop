// SPDX-License-Identifier: GPL-2.0-or-later
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#import "StoreViews.h"
#import "../kit/LumenNavigation.h"
#import "StorePlan.h"
#import "../kit/LumenChoice.h"
#include "StoreWorker.inc"

@interface StoreValidators (SystemRestore)
+ (BOOL)hasSystemRestore;
+ (BOOL)isUpdateTransactionAction:(NSString *)action;
+ (NSArray *)systemRestoreLaunchArguments;
@end

@interface StoreRestoreReceiptBar : NSView {
    NSTextField *label;
    NSButton *openButton;
}
- (NSButton *)openButton;
- (CGFloat)preferredHeightForWidth:(CGFloat)width scale:(CGFloat)scale;
- (void)layoutForScale:(CGFloat)scale rtl:(BOOL)rtl;
@end

static CGFloat storeRestoreTextHeight(NSString *text, NSFont *font, CGFloat width) {
    if (![text length]) return 0;
    return ceil([text boundingRectWithSize:NSMakeSize(MAX(1.0, width), CGFLOAT_MAX)
        options:NSStringDrawingUsesLineFragmentOrigin
        attributes:[NSDictionary dictionaryWithObject:font forKey:NSFontAttributeName]].size.height);
}

@implementation StoreRestoreReceiptBar
- (BOOL)isFlipped { return YES; }
- (id)initWithFrame:(NSRect)frame target:(id)target action:(SEL)action {
    if (!(self = [super initWithFrame:frame])) return nil;
    label = [[NSTextField alloc] initWithFrame:NSZeroRect];
    [label setEditable:NO];
    [label setSelectable:NO];
    [label setBordered:NO];
    [label setBezeled:NO];
    [label setDrawsBackground:NO];
    [[label cell] setWraps:YES];
    [label setStringValue:@"Saved copy created before update"];
    [self addSubview:label];

    openButton = [[NSButton alloc] initWithFrame:NSZeroRect];
    [openButton setTitle:@"Open Restore LumenStep…"];
    [openButton setTarget:target];
    [openButton setAction:action];
    [self addSubview:openButton];
    return self;
}
- (void)dealloc {
    [label release];
    [openButton release];
    [super dealloc];
}
- (NSButton *)openButton { return openButton; }
- (CGFloat)buttonWidthForScale:(CGFloat)scale {
    CGFloat sc = MAX(1.0, scale);
    return MAX(ceil(120.0 * sc), ceil([LMFont(LMTypeLabelSize * sc, NO) widthOfString:[openButton title]]) + LMSpace6);
}
- (CGFloat)preferredHeightForWidth:(CGFloat)width scale:(CGFloat)scale {
    CGFloat sc = MAX(1.0, scale);
    CGFloat btnH = MAX(LMSizeTarget, ceil(LMTypeLabelHeight * sc) + LMSpace2);
    CGFloat innerW = MAX(80.0, width - LMSpace4 * 2);
    CGFloat btnW = MIN(innerW, [self buttonWidthForScale:sc]);
    if (innerW >= btnW + LMSpace3 + 180.0) {
        return ceil(MAX(btnH, LMTypeLabelHeight * sc) + LMSpace2 * 2);
    }
    CGFloat textH = storeRestoreTextHeight([label stringValue], LMFont(LMTypeLabelSize * sc, NO), innerW);
    return ceil(LMSpace2 + textH + LMSpace2 + btnH + LMSpace2);
}
- (void)layoutForScale:(CGFloat)scale rtl:(BOOL)rtl {
    CGFloat sc = MAX(1.0, scale);
    LMPalette p = LMPaletteCurrent();
    [label setFont:LMFont(LMTypeLabelSize * sc, NO)];
    [label setTextColor:LMRawColor(p.ink)];
    [openButton setFont:LMFont(LMTypeLabelSize * sc, NO)];
    NSRect b = [self bounds];
    CGFloat padX = LMSpace4;
    CGFloat innerW = MAX(80.0, NSWidth(b) - padX * 2);
    CGFloat btnH = MAX(LMSizeTarget, ceil(LMTypeLabelHeight * sc) + LMSpace2);
    CGFloat btnW = MIN(innerW, [self buttonWidthForScale:sc]);
    if (innerW >= btnW + LMSpace3 + 180.0) {
        CGFloat textW = innerW - btnW - LMSpace3;
        CGFloat textH = storeRestoreTextHeight([label stringValue], [label font], textW);
        [label setAlignment:rtl ? NSRightTextAlignment : NSLeftTextAlignment];
        [label setFrame:LMLogicalRect(b, NSMakeRect(padX, floor((NSHeight(b) - textH) / 2.0), textW, textH + 2), rtl)];
        [openButton setFrame:LMLogicalRect(b, NSMakeRect(padX + innerW - btnW, floor((NSHeight(b) - btnH) / 2.0), btnW, btnH), rtl)];
    } else {
        CGFloat textH = storeRestoreTextHeight([label stringValue], [label font], innerW);
        [label setAlignment:rtl ? NSRightTextAlignment : NSLeftTextAlignment];
        [label setFrame:LMLogicalRect(b, NSMakeRect(padX, LMSpace2, innerW, textH + 2), rtl)];
        [openButton setFrame:LMLogicalRect(b, NSMakeRect(padX, LMSpace2 + textH + LMSpace2, btnW, btnH), rtl)];
    }
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    NSRect box = NSInsetRect([self bounds], 1, 1);
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:box xRadius:LMRadiusControl yRadius:LMRadiusControl];
    [LMRawColor(p.controlBg) setFill];
    [path fill];
    [LMRawColor(p.border) setStroke];
    [path setLineWidth:LMStrokeRule];
    [path stroke];
}
@end

static NSMutableDictionary *storeRestoreStates(void) {
    static NSMutableDictionary *map = nil;
    if (!map) map = [[NSMutableDictionary alloc] init];
    return map;
}

static NSMutableDictionary *storeRestoreStateFor(id controller, BOOL create) {
    NSValue *key = [NSValue valueWithNonretainedObject:controller];
    NSMutableDictionary *state = [storeRestoreStates() objectForKey:key];
    if (!state && create) {
        state = [NSMutableDictionary dictionary];
        [storeRestoreStates() setObject:state forKey:key];
    }
    return state;
}

static BOOL storeRestoreVisible(id controller) {
    return [[storeRestoreStateFor(controller, NO) objectForKey:@"visible"] boolValue];
}

static StoreRestoreReceiptBar *storeRestoreBarFor(id controller) {
    return [storeRestoreStateFor(controller, NO) objectForKey:@"bar"];
}
#import "StoreKinds.h"
#import "../kit/LumenUtility.inc"
#import "../kit/LumenSidebar.inc"
#import "../kit/LumenMenu.h"
#import "../kit/LumenSegments.inc"
#import "../kit/LumenTransition.inc"
#import "../kit/LumenForm.inc"
#import "../kit/LumenSelection.inc"
#import "../kit/LumenRowList.inc"
#import "../kit/LumenIcons.h"
#import "../kit/LumenProgress.inc"
#import "../kit/LumenCheckpoint.inc"
#import "../kit/LumenFormats.h"
#import <GNUstepGUI/GSTheme.h>

@interface StoreAppController (NavigationSources)
- (NSDictionary *)availableApps;
@end

#define F(...) [NSString stringWithFormat:__VA_ARGS__]
// A count of packages as the account writes numbers: "3,001". A catalog has tens of thousands.
#define N(count) LMFormatInteger((long long)(count))
// Said in the footer after a Cancel that the helper did not take.
static NSString *const kCancelTooLate = @"Too late to cancel, it had begun";
// Said in the main window to send a person to Activity, and left out there.
static NSString *const kActivityHasReason = @" Activity has the reason.";
static NSString *const kActivityHasDetails = @" Activity has the details.";
// The offer of StoreUnfinished.inc, said in the list, in the footer and on a package's page.
static NSString *const kUnfinishedOffer = @"An installation didn’t finish. Store can finish it now.";
static CGFloat controlHeight(CGFloat scale) {
    return MAX(LMSizeTarget, ceil(LMTypeActionHeight * scale) + LMSpace3);
}
static void replace(id *slot, id value) {
    [value retain];
    [*slot release];
    *slot = value;
}

static LMBarButton *barButton(NSView *parent, NSString *name, NSString *label,
                              NSInteger icon, BOOL outlined, id target, SEL action) {
    LMBarButton *b = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [b setIcon:icon];
    [b setOutlined:outlined];
    [b configure:name label:label selected:NO palette:LMPaletteCurrent()];
    [b setTarget:target];
    [b setAction:action];
    [parent addSubview:b];
    return b;
}

static CGFloat barButtonWidth(NSString *label, NSInteger icon, CGFloat scale, CGFloat pad) {
    CGFloat textW = [label length] ? ceil([LMFont(LMTypeActionSize * scale, YES) widthOfString:label]) : 0;
    CGFloat iconW = icon >= 0 ? (LMSizeIcon + ([label length] ? LMSpace2 : 0)) : 0;
    return MAX(LMSizeTarget, textW + iconW + 2 * pad);
}

static LMScrollView *pane(NSView *parent, NSView *document) {
    LMScrollView *s = [[[LMScrollView alloc] initWithFrame:[parent bounds]] autorelease];
    [s setBorderType:NSNoBorder];
    [s setHasVerticalScroller:YES];
    [s setAutohidesScrollers:NO];
    [s setDocumentView:document];
    [parent addSubview:s];
    return s;
}

static void weightedLine(NSString *s, NSRect rect, CGFloat size, int weight,
                            NSColor *color, NSTextAlignment align) {
    if (![s length] || NSWidth(rect) <= 0 || NSHeight(rect) <= 0) return;
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFontWeight(size, weight), NSFontAttributeName,
        color, NSForegroundColorAttributeName, nil];
    NSString *fitted = LMFit(s, NSWidth(rect), attrs);
    NSSize extent = [fitted sizeWithAttributes:attrs];
    CGFloat x = NSMinX(rect);
    if (align == NSRightTextAlignment) x = NSMaxX(rect) - extent.width;
    else if (align == NSCenterTextAlignment) x = round(NSMidX(rect) - extent.width / 2.0);
    CGFloat y = floor(NSMidY(rect) - extent.height / 2.0);
    [fitted drawAtPoint:NSMakePoint(x, y) withAttributes:attrs];
}

static void textLineAligned(NSString *s, NSRect rect, CGFloat size, BOOL bold,
                            NSColor *color, NSTextAlignment align) {
    weightedLine(s, rect, size, bold ? LMTypeSemiBoldWeight : LMTypeRegularWeight, color, align);
}

static void textLine(NSString *s, NSRect rect, CGFloat size, BOOL bold, NSColor *color, BOOL rtl) {
    textLineAligned(s, rect, size, bold, color, rtl ? NSRightTextAlignment : NSLeftTextAlignment);
}

// Use Debian's installed file list and let GIO interpret desktop Exec field codes.
// Never execute package names or catalog strings as commands.
// The sites an app source is read from, without the parts of the address
// only APT needs.
static NSString *hostsOf(NSString *addresses) {
    NSMutableArray *hosts = [NSMutableArray array];
    for (NSString *word in [addresses componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]) {
        NSString *host = [[NSURL URLWithString:word] host] ?: ([word hasPrefix:@"file:"] ? @"A folder on this computer" : nil);
        if ([host length] && ![hosts containsObject:host]) [hosts addObject:host];
    }
    return [hosts count] ? [hosts componentsJoinedByString:@", "] : @"This source";
}

// "\n\nFingerprint  ABCD …" from what gpg says about a key file. Every key in
// the file is trusted, so every one is shown.
static NSString *keyFingerprint(NSString *summary) {
    NSMutableString *text = [NSMutableString string];
    BOOL primary = NO;
    for (NSString *raw in [summary componentsSeparatedByString:@"\n"]) {
        NSString *line = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if ([line hasPrefix:@"pub"]) primary = YES;
        else if (primary && [line length] >= 40) {
            NSRange equals = [line rangeOfString:@"= "];
            [text appendFormat:@"\n\nFingerprint  %@", equals.location == NSNotFound ? line : [line substringFromIndex:NSMaxRange(equals)]];
            primary = NO;
        }
    }
    return text;
}

static NSString *withNote(NSString *text, NSString *note) {
    return [note length] ? [NSString stringWithFormat:@"%@ %@", text, note] : text;
}
static NSString *lowerFirst(NSString *text) {
    return [text length] ? [[[text substringToIndex:1] lowercaseString] stringByAppendingString:[text substringFromIndex:1]] : text;
}

static BOOL flatpakFile(NSString *path) {
    NSString *type = [[path pathExtension] lowercaseString];
    return [type isEqual:@"flatpak"] || [type isEqual:@"flatpakrepo"] || [type isEqual:@"flatpakref"];
}
static BOOL packageFile(NSString *path) {
    return [[[path pathExtension] lowercaseString] isEqual:@"deb"] || flatpakFile(path);
}

static NSArray *launchArguments(StorePackage *pkg) {
    if (![pkg isInstalled]) return nil;
    if ([pkg edition]) {
        NSString *entry = [[pkg edition] objectForKey:@"desktop"];
        if (![entry hasSuffix:@".desktop"] || ![[entry lastPathComponent] isEqual:entry] || [entry hasPrefix:@"-"]) return nil;
        // Flatpak's exported desktop entry can resolve to a different
        // installation of the same app. Bind Open to the local ref.
        if ([[pkg provider] isEqual:@"flatpak"]) {
            NSDictionary *item = [pkg edition];
            NSString *installation = [item objectForKey:@"installation"];
            NSArray *ref = [[item objectForKey:@"ref"] componentsSeparatedByString:@"/"];
            if (![installation length] || [ref count] != 4 || ![[ref firstObject] isEqual:@"app"] ||
                ![[ref objectAtIndex:1] isEqual:[pkg packageID]] || [[pkg packageID] hasPrefix:@"-"]) return nil;
            NSString *scope = [[item objectForKey:@"scope"] isEqual:@"user"] ? @"--user" :
                [installation isEqual:@"default"] ? @"--system" : F(@"--installation=%@", installation);
            return [NSArray arrayWithObjects:@"/usr/bin/flatpak", @"run", scope,
                F(@"--arch=%@", [ref objectAtIndex:2]), F(@"--branch=%@", [ref objectAtIndex:3]), [pkg packageID], nil];
        }
        return [NSArray arrayWithObjects:@"/usr/bin/gio", @"launch",
            [@"/var/lib/snapd/desktop/applications" stringByAppendingPathComponent:entry], nil];
    }
    NSString *name = [pkg name];
    if (![name length] || [name rangeOfString:@"/"].location != NSNotFound) return nil;
    NSFileManager *fm = [NSFileManager defaultManager];
    if ([fm isExecutableFileAtPath:@"/usr/bin/gio"]) {
        NSString *entry = [StoreAPTBackend desktopEntryForPackage:name architecture:[pkg architecture]];
        if (entry) return [NSArray arrayWithObjects:@"/usr/bin/gio", @"launch", entry, nil];
    }
    NSDictionary *apps = [NSDictionary dictionaryWithObjectsAndKeys:
        @"GWorkspace", @"gworkspace.app", @"SimpleAgenda", @"agenda.app", @"GNUMail", @"gnumail.app",
        @"featherpad", @"featherpad", @"mousepad", @"mousepad", nil];
    NSString *binary = [apps objectForKey:name];
    if (!binary) return nil;
    NSString *path = [@"/usr/bin" stringByAppendingPathComponent:binary];
    return [fm isExecutableFileAtPath:path] ? [NSArray arrayWithObject:path] : nil;
}

static NSArray *activityMonitorLaunchArguments(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray *scripts = [NSArray arrayWithObjects:
        @"/usr/lib/lumenstep/work/activity/start-installed",
        @"/work/activity/start",
        nil];
    for (NSString *script in scripts) {
        if ([fm isExecutableFileAtPath:script]) {
            return [NSArray arrayWithObjects:@"/bin/bash", script, nil];
        }
    }
    NSArray *bins = [NSArray arrayWithObjects:
        @"/usr/lib/lumenstep/opt/LumenActivity.app/LumenActivity",
        @"/opt/LumenActivity.app/LumenActivity",
        nil];
    for (NSString *bin in bins) {
        if ([fm isExecutableFileAtPath:bin]) {
            return [NSArray arrayWithObject:bin];
        }
    }
    return nil;
}

// What Activity shows of a finished run's log. A run of thousands of packages
// writes tens of thousands of lines, more than a page can lay out without
// stalling, so a long log is shown as its errors and its end. Copy Log still
// copies every line.
static NSString *logForActivity(NSString *log) {
    static NSString *source, *shown;
    static const NSUInteger kEnd = 300, kErrors = 40;
    if (log == source) return shown;
    NSArray *lines = [log componentsSeparatedByString:@"\n"];
    NSString *text = log;
    if ([lines count] > kEnd + kErrors) {
        NSUInteger hidden = [lines count] - kEnd;
        NSMutableArray *errors = [NSMutableArray array];
        BOOL within = NO;
        for (NSUInteger i = 0; i < hidden && [errors count] < kErrors; i++) {
            NSString *line = [lines objectAtIndex:i];
            // APT's and dpkg's own marks, and the indented lines that finish what they say.
            BOOL marked = [line hasPrefix:@"E: "] || [line hasPrefix:@"Err:"] || [line hasPrefix:@"W: "] ||
                [line hasPrefix:@"dpkg: error"] || [line hasPrefix:@"dpkg: dependency problems"];
            within = marked || (within && [line hasPrefix:@" "]);
            if (within) [errors addObject:line];
        }
        text = F(@"The last %lu of %lu lines. Copy Log copies all of them.%@\n\n%@",
            (unsigned long)kEnd, (unsigned long)[lines count],
            [errors count] ? F(@"\n\nErrors from earlier in the log:\n%@", [errors componentsJoinedByString:@"\n"]) : @"",
            [[lines subarrayWithRange:NSMakeRange(hidden, kEnd)] componentsJoinedByString:@"\n"]);
    }
    replace(&source, log);
    replace(&shown, text);
    return shown;
}

static NSString *formatElapsedClock(NSTimeInterval elapsed) {
    NSInteger secs = (NSInteger)floor(MAX(0.0, elapsed));
    NSInteger mins = secs / 60;
    NSInteger rem = secs % 60;
    return [NSString stringWithFormat:@"%ld:%02ld", (long)mins, (long)rem];
}

// Monograms identify packages, including those without desktop entries.
// Supports tactile 6% press compression and squircle corner morphing (12 -> 8).
static void drawPackageBadge(StorePackage *pkg, NSRect r, CGFloat press) {
    if (NSIsEmptyRect(r)) return;
    if ([pkg artwork]) {
        [[pkg artwork] drawInRect:r fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1
                     respectFlipped:YES hints:nil];
        return;
    }
    LMPalette p = LMPaletteCurrent();
    unsigned roles[] = {p.accentText, p.success, p.warning, p.critical};
    unsigned roleHex = roles[[[pkg name] hash] % 4];
    NSColor *ink = LMRawColor(roleHex);
    CGFloat factor = 1.0 - (LMReducedMotion() ? 0.0 : LMSpringCompression * MAX(0.0, MIN(1.0, press)));
    CGFloat insetX = NSWidth(r) * (1.0 - factor) * 0.5;
    CGFloat insetY = NSHeight(r) * (1.0 - factor) * 0.5;
    NSRect box = NSInsetRect(r, insetX, insetY);
    CGFloat radius = LMInterpolateRadius(LMRadiusControlSelected, LMRadiusControl, MAX(0.0, MIN(1.0, press)));
    unsigned baseSurface = p.dark ? p.surfaceAltBg : p.controlBg;
    unsigned fillHex = LMMixHex(baseSurface, roleHex, p.dark ? LMAccentSelectionDark : LMAccentSelectionLight);
    NSBezierPath *shape = [NSBezierPath bezierPathWithRoundedRect:box xRadius:radius yRadius:radius];
    [LMRawColor(fillHex) setFill];
    [shape fill];
    [LMRawColor(LMMixHex(fillHex, roleHex, 0.28)) setStroke];
    [shape setLineWidth:LMStrokeRule];
    [shape stroke];
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(round(NSHeight(box) / 3.0), YES), NSFontAttributeName,
        ink, NSForegroundColorAttributeName, nil];
    NSSize size = [[pkg monogram] sizeWithAttributes:attrs];
    [[pkg monogram] drawAtPoint:NSMakePoint(round(NSMidX(box) - size.width / 2.0),
        round(NSMidY(box) - size.height / 2.0)) withAttributes:attrs];
}

static const StoreCategory categories[] = {
    StoreCategoryDiscover, StoreCategoryInstalled, StoreCategoryUpdates, StoreCategoryFirmware,
    StoreCategoryCreate, StoreCategoryProductivity, StoreCategoryDeveloper,
    StoreCategoryInternet, StoreCategoryGames, StoreCategoryScience, StoreCategorySystem,
    StoreCategoryAPT, StoreCategorySnap, StoreCategoryFlatpak, StoreCategoryRepositories, StoreCategoryLocalDeb
};
static const NSUInteger categoryCount = sizeof(categories)/sizeof(*categories);
static const NSUInteger kSidebarCategoriesIndex = 4;
static const NSUInteger kSidebarSourcesIndex = 11;

static LMIcon iconForCategory(StoreCategory cat) {
    switch (cat) {
        case StoreCategoryDiscover:     return LMIconHome;
        case StoreCategoryInstalled:    return LMIconCheck;
        case StoreCategoryUpdates:      return LMIconUpdates;
        case StoreCategoryFirmware:     return LMIconChip;
        case StoreCategoryCreate:       return LMIconImage;
        case StoreCategoryProductivity: return LMIconDocument;
        case StoreCategoryDeveloper:    return LMIconColumns;
        case StoreCategoryInternet:     return LMIconVideo;
        case StoreCategoryGames:        return LMIconGrid;
        case StoreCategoryScience:      return LMIconSearch;
        case StoreCategorySystem:       return LMIconFolder;
        case StoreCategoryAPT: return LMIconPackage;
        case StoreCategorySnap: return LMIconGrid;
        case StoreCategoryFlatpak: return LMIconColumns;
        case StoreCategoryRepositories: return LMIconArchive;
        case StoreCategoryLocalDeb:     return LMIconPackage;
        case StoreCategoryOpens:        return LMIconPackage;
    }
    return LMIconPackage;
}

// Segmented filter (All / Installed / Available) with asymmetric traveling spring mark.
@interface StoreSegments : LMSegments
- (BOOL)isMarkAnimating;
@end

@implementation StoreSegments
- (BOOL)isMarkAnimating {
    return mark.spring.left.end != 0 || mark.spring.right.end != 0;
}
@end

@interface StoreList : LMRowList {
@public
    StoreAppController *controller;
    NSArray *items;
    BOOL sidebar, pressedInside;
    CGFloat scale;
    NSUInteger installed, updates, firmwareUpdates;
    LMCollectionLayout grid;
    NSString *pressed, *hoveredKey, *activeMotionKey;
    LMControlMotion activeMotion;
    NSTrackingRectTag hoverTracking;
}
- (void)display:(NSArray *)rows selected:(NSString *)key;
- (void)fit:(NSSize)size;
- (NSString *)selected;
@end

@implementation StoreList
- (void)dealloc {
    [items release];
    [pressed release];
    [hoveredKey release];
    [activeMotionKey release];
    [super dealloc];
}
- (NSString *)selected { return [[rowSelection selectedKeys] anyObject]; }

- (void)refreshHoverTracking {
    if (hoverTracking) { [self removeTrackingRect:hoverTracking]; hoverTracking = 0; }
    NSRect vis = [self visibleRect];
    if ([self window] && !NSIsEmptyRect(vis))
        hoverTracking = [self addTrackingRect:vis owner:self userData:NULL assumeInside:NO];
}
- (void)viewWillMoveToWindow:(NSWindow *)newWindow {
    if (!newWindow && hoverTracking) {
        [self removeTrackingRect:hoverTracking];
        hoverTracking = 0;
        replace(&hoveredKey, nil);
    }
    [super viewWillMoveToWindow:newWindow];
}
- (void)resetCursorRects {
    [super resetCursorRects];
    [self refreshHoverTracking];
}
- (void)display:(NSArray *)rows selected:(NSString *)key {
    replace(&items, rows);
    NSArray *keys = sidebar ? items : [items valueForKey:@"name"];
    if (key && ![keys containsObject:key]) {
        NSArray *prior = [rowSelection keys];
        key = LMCollectionNeighborKey(prior, [prior indexOfObject:key], [NSSet setWithArray:keys]);
    }
    if (hoveredKey && ![keys containsObject:hoveredKey]) replace(&hoveredKey, nil);
    if (activeMotionKey && ![keys containsObject:activeMotionKey]) {
        replace(&activeMotionKey, nil);
        activeMotion = (LMControlMotion){0};
    }
    [self publishRows:keys selected:key];
    [self fit:[[self enclosingScrollView] contentSize]];
}
- (void)fit:(NSSize)size {
    CGFloat margin = sidebar ? LMSpace2 : LMPageInset(size.width);
    CGFloat gap = sidebar ? 2 : LMSpace3;
    NSUInteger columns = sidebar ? 1 : MAX(1, MIN(3, floor((size.width - 2 * margin + gap) / (LMLayoutListInitial * scale + gap))));
    CGFloat h = ceil((sidebar ? LMSizeRow : LMSizeMessageRow + LMSpace3) * scale);
    CGFloat w = floor((size.width - 2 * margin + gap) / columns) - gap;
    grid = (LMCollectionLayout){ NSMakePoint(margin, sidebar ? LMSpace3 : LMSpace1),
        NSMakeSize(w + gap, h + gap), NSMakeSize(MAX(1, w), h), columns, [items count] };
    CGFloat height = grid.count ? NSMaxY([self rectForRow:grid.count - 1]) + margin : 0;
    [self setFrameSize:NSMakeSize(size.width, MAX(height, size.height))];
    [self refreshHoverTracking];
    [self setNeedsDisplay:YES];
}
- (NSRect)rectForRow:(NSUInteger)i {
    NSRect r = LMCollectionRect(grid, i);
    if (sidebar) r.origin.y += (i >= kSidebarCategoriesIndex ? LMSpace7 : 0) + (i >= kSidebarSourcesIndex ? LMSpace7 : 0);
    return r;
}
- (NSString *)accessibilityLabel { return sidebar ? @"Store sections" : @"Apps"; }
- (NSString *)findTitleForRow:(NSUInteger)i {
    id item = i < [items count] ? [items objectAtIndex:i] : nil;
    return !item || sidebar ? item : [(StorePackage *)item displayName];
}
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    if (i >= [items count]) return nil;
    if (sidebar) {
        NSString *title = [items objectAtIndex:i];
        StoreCategory cat = i < categoryCount ? categories[i] : StoreCategoryDiscover;
        if (cat == StoreCategoryInstalled) return F(@"%@, %@", title, N(installed));
        if (cat == StoreCategoryUpdates) return F(@"%@, %@", title, N(updates));
        if (cat == StoreCategoryFirmware && firmwareUpdates > 0) return F(@"%@, %lu", title, (unsigned long)firmwareUpdates);
        return title;
    }
    StorePackage *pkg = [items objectAtIndex:i];
    return F(@"%@, %@, %@, %@", [pkg displayName], [pkg sourceTitle], [pkg cardSummary],
        [controller queuedLabelFor:pkg] ?: ([pkg isUpgradable] ? @"Update available" : [pkg isInstalled] ? @"Installed" : @"Available"));
}
- (BOOL)selectRow:(NSUInteger)i {
    if (![controller canNavigate] || (i != NSNotFound && i >= grid.count)) return NO;
    [rowSelection setIndexes:i == NSNotFound ? [NSIndexSet indexSet] : [NSIndexSet indexSetWithIndex:i]];
    [self setNeedsDisplay:YES];
    LMAccessibilityCollectionDidChange(self);
    return YES;
}
- (BOOL)activateRow:(NSUInteger)i {
    if (i >= grid.count || ![self selectRow:i]) return NO;
    if (sidebar) [controller selectCategory:categories[i]];
    else [controller openPackageDetail:[items objectAtIndex:i]];
    return YES;
}
- (NSUInteger)indexAt:(NSEvent *)event {
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    if (!sidebar) return LMCollectionIndexAtPoint(grid, pt);
    for (NSUInteger i = 0; i < grid.count; i++)
        if (NSPointInRect(pt, [self rectForRow:i])) return i;
    return NSNotFound;
}
- (void)updateHoveredRow:(NSEvent *)event {
    NSUInteger i = [controller canNavigate] ? [self indexAt:event] : NSNotFound;
    NSArray *keys = [rowSelection keys];
    NSString *next = (i != NSNotFound && i < [keys count]) ? [keys objectAtIndex:i] : nil;
    if ((next == hoveredKey) || (next && [next isEqual:hoveredKey])) return;
    replace(&hoveredKey, next);
    if (hoveredKey && ![hoveredKey isEqual:activeMotionKey] && !pressed) {
        replace(&activeMotionKey, hoveredKey);
        activeMotion = (LMControlMotion){0};
    }
    [self setNeedsDisplay:YES];
}
- (void)mouseEntered:(NSEvent *)event {
    if (![controller canNavigate]) return;
    [[self window] setAcceptsMouseMovedEvents:YES];
    [self updateHoveredRow:event];
}
- (void)mouseMoved:(NSEvent *)event { [self updateHoveredRow:event]; }
- (void)mouseExited:(NSEvent *)event {
    if (hoveredKey) {
        replace(&hoveredKey, nil);
        [self setNeedsDisplay:YES];
    }
}
- (void)mouseDown:(NSEvent *)event {
    NSUInteger i = [controller canNavigate] ? [self indexAt:event] : NSNotFound;
    replace(&pressed, nil);
    pressedInside = NO;
    if (i == NSNotFound || i >= [[rowSelection keys] count]) return;
    NSString *key = [[rowSelection keys] objectAtIndex:i];
    replace(&pressed, key);
    pressedInside = YES;
    if (![key isEqual:activeMotionKey]) {
        replace(&activeMotionKey, key);
        activeMotion = (LMControlMotion){0};
    }
    [[self window] makeFirstResponder:self];
    [self setNeedsDisplay:YES];
}
- (void)mouseDragged:(NSEvent *)event {
    if (!pressed) return;
    NSUInteger i = [self indexAt:event];
    NSArray *keys = [rowSelection keys];
    BOOL inside = (i != NSNotFound && i < [keys count] && [pressed isEqual:[keys objectAtIndex:i]]);
    if (inside != pressedInside) {
        pressedInside = inside;
        [self setNeedsDisplay:YES];
    }
}
- (void)mouseUp:(NSEvent *)event {
    if (!pressed) return;
    NSUInteger i = [self indexAt:event];
    NSArray *keys = [rowSelection keys];
    NSString *targetKey = [[pressed retain] autorelease];
    BOOL activate = i < [keys count] && pressedInside && [targetKey isEqual:[keys objectAtIndex:i]];
    replace(&pressed, nil);
    pressedInside = NO;
    [self setNeedsDisplay:YES];
    if (activate) [self activateRow:i];
}
- (void)keyDown:(NSEvent *)e {
    NSString *s = [e charactersIgnoringModifiers];
    unichar c = [s length] ? [s characterAtIndex:0] : 0;
    if (c >= NSUpArrowFunctionKey && c <= NSRightArrowFunctionKey) {
        BOOL rtl = LMViewIsRTL(self);
        unichar navKey = c;
        if (rtl && grid.columns > 1) {
            if (c == NSLeftArrowFunctionKey) navKey = NSRightArrowFunctionKey;
            else if (c == NSRightArrowFunctionKey) navKey = NSLeftArrowFunctionKey;
        }
        NSUInteger next = LMCollectionMove(grid, [rowSelection focusIndex], navKey);
        if ([self lumenAccessibilityFocusAtIndex:next] && !([e modifierFlags] & NSControlKeyMask))
            [self selectRow:next];
    } else if (c == '\t') [[self window] selectNextKeyView:self];
    else [super keyDown:e];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    BOOL rtl = LMViewIsRTL(self);
    BOOL canAct = [controller canNavigate];
    BOOL keyWin = [[self window] isKeyWindow];
    BOOL listFocused = keyWin && [[self window] firstResponder] == self;
    [LMRawColor(sidebar ? p.sidebarBg : p.windowBg) setFill];
    NSRectFill(dirty);

    if (sidebar) {
        [LMRawColor(p.border) setFill];
        NSRectFill(NSMakeRect(rtl ? 0 : NSWidth([self bounds]) - LMStrokeRule,
                              NSMinY(dirty), LMStrokeRule, NSHeight(dirty)));
    } else if (!grid.count) {
        BOOL busy = [controller isCatalogOrSearchBusy];
        CGFloat inset = LMPageInset(NSWidth([self bounds]));
        CGFloat cardW = MIN(520 * scale, MAX(220, NSWidth([self bounds]) - 2 * inset));
        CGFloat cardH = ceil(112 * scale);
        NSRect card = NSMakeRect(floor((NSWidth([self bounds]) - cardW) / 2.0),
                                 LMSpace5, cardW, cardH);
        NSBezierPath *plate = [NSBezierPath bezierPathWithRoundedRect:card
            xRadius:LMRadiusWindow yRadius:LMRadiusWindow];
        [LMRawColor(p.controlBg) setFill];
        [plate fill];
        [LMRawColor(p.border) setStroke];
        [plate setLineWidth:LMStrokeRule];
        [plate stroke];

        CGFloat iconSide = LMSizeIcon * scale;
        NSRect iconBox = LMLogicalRect(card,
            NSMakeRect(NSMinX(card) + LMSpace4, round(NSMidY(card) - iconSide / 2.0), iconSide, iconSide), rtl);
        LMDrawIcon(busy ? LMIconPackage : LMIconSearch, iconBox,
                   LMRawColor(busy ? p.accentText : p.mutedStrong), rtl);

        CGFloat textX = NSMinX(card) + LMSpace4 + iconSide + LMSpace3;
        CGFloat textW = MAX(1, NSWidth(card) - 2 * LMSpace4 - iconSide - LMSpace3);
        CGFloat line1H = ceil(LMTypeHeadingHeight * scale);
        CGFloat line2H = ceil(LMTypeLabelHeight * scale);
        CGFloat topY = round(NSMidY(card) - (line1H + LMSpace1 + line2H) / 2.0);
        textLine([controller emptyCatalogHeading],
                 LMLogicalRect(card, NSMakeRect(textX, topY, textW, line1H), rtl),
                 LMTypeHeadingSize * scale, !busy,
                 LMRawColor(busy ? p.mutedStrong : p.ink), rtl);
        textLine([controller emptyCatalogDetail],
                 LMLogicalRect(card, NSMakeRect(textX, topY + line1H + LMSpace1, textW, line2H), rtl),
                 LMTypeLabelSize * scale, NO, LMRawColor(p.muted), rtl);
        return;
    }

    NSUInteger selectedIdx = [[rowSelection indexes] firstIndex];
    BOOL drewSelected = NO;
    NSArray *keys = [rowSelection keys];
    NSUInteger first = sidebar ? 0 : MAX(0, floor(NSMinY(dirty) / MAX(1, grid.stride.height)) - 1) * grid.columns;
    for (NSUInteger i = first; i < grid.count; i++) {
        NSRect r = [self rectForRow:i];
        if (sidebar && (i == kSidebarCategoriesIndex || i == kSidebarSourcesIndex)) {
            NSRect hdr = LMLogicalRect([self bounds],
                NSMakeRect(NSMinX(r) + LMSpace3, NSMinY(r) - LMSpace7 + LMSpace1,
                           MAX(1, NSWidth(r) - LMSpace4), LMSpace6), rtl);
            textLine(i == kSidebarCategoriesIndex ? @"Categories" : @"Sources", hdr,
                     LMTypeCaptionSize * scale, YES, LMRawColor(p.mutedStrong), rtl);
        }
        if (NSMinY(r) > NSMaxY(dirty) + LMSpace8) break;
        if (!NSIntersectsRect(dirty, r)) continue;

        NSString *rowKey = i < [keys count] ? [keys objectAtIndex:i] : nil;
        BOOL rowSelected = selectedIdx == i;
        BOOL rowFocused = listFocused && [rowSelection focusIndex] == i;
        BOOL isActiveRow = rowKey && activeMotionKey && [rowKey isEqual:activeMotionKey];
        CGFloat rowPress = 0.0, rowWash = 0.0;
        if (isActiveRow) {
            BOOL isHov = hoveredKey && [hoveredKey isEqual:rowKey];
            BOOL isDown = pressed && [pressed isEqual:rowKey] && pressedInside;
            LMControlUpdate(&activeMotion, self, canAct, isHov, isDown, rowSelected);
            rowPress = MAX(0.0, activeMotion.press.value);
            rowWash = activeMotion.wash.value;
        }

        if (sidebar) {
            [self drawSelectionForRow:i inRect:r];
            drewSelected |= rowSelected;
            if (rowWash > 0.001) {
                CGFloat rad = LMInterpolateRadius(LMRadiusSelection, LMRadiusControlPressed, MIN(1.0, rowPress));
                NSBezierPath *washShape = [NSBezierPath bezierPathWithRoundedRect:
                    NSInsetRect(r, LMStrokeFocus / 2.0, LMStrokeFocus / 2.0) xRadius:rad yRadius:rad];
                // Never stack full hover wash over an already-selected row; only give crisp press feedback.
                CGFloat alpha = rowSelected ? MAX(0.0, rowWash - LMOpacityHover) : rowWash;
                if (alpha > 0.001) {
                    [[LMRawColor(p.ink) colorWithAlphaComponent:alpha] setFill];
                    [washShape fill];
                }
            }
            NSRect inner = NSInsetRect(r, LMSpace3, 0);
            CGFloat iconScale = 1.0 - (LMReducedMotion() ? 0.0 : LMSpringCompression * MIN(1.0, rowPress));
            CGFloat iconSide = LMSizeIcon * iconScale;
            NSRect iconSlot = LMLogicalRect(r, NSMakeRect(NSMinX(inner), NSMidY(r) - LMSizeIcon / 2.0,
                LMSizeIcon, LMSizeIcon), rtl);
            NSRect iconDraw = NSMakeRect(NSMidX(iconSlot) - iconSide / 2.0,
                                         NSMidY(iconSlot) - iconSide / 2.0, iconSide, iconSide);
            unsigned iconHex = rowSelected ? p.accentText :
                (i < kSidebarCategoriesIndex || i >= kSidebarSourcesIndex ? p.accentFocus : p.mutedStrong);
            LMDrawIcon(iconForCategory(categories[i]), iconDraw, LMRawColor(iconHex), rtl);

            CGFloat lead = LMSizeIcon + LMSpace2;
            CGFloat trail = 0;
            StoreCategory cat = i < categoryCount ? categories[i] : StoreCategoryDiscover;
            BOOL hasCount = (cat == StoreCategoryInstalled) || (cat == StoreCategoryUpdates) ||
                            (cat == StoreCategoryFirmware && firmwareUpdates > 0);
            if (hasCount && scale < 1.6) {
                NSUInteger countVal = (cat == StoreCategoryInstalled) ? installed :
                    (cat == StoreCategoryUpdates) ? updates : firmwareUpdates;
                NSString *n = N(countVal);
                CGFloat pillTextW = ceil([LMFont(LMTypeCaptionSize * scale, YES) widthOfString:n]);
                BOOL highlightPill = ((cat == StoreCategoryUpdates || cat == StoreCategoryFirmware) && countVal > 0);
                CGFloat pillW = pillTextW + (highlightPill ? 2 * LMSpace2 : LMSpace1);
                CGFloat pillH = ceil(LMTypeCaptionHeight * scale) + 2;
                NSRect pillRect = LMLogicalRect(r, NSMakeRect(NSMaxX(inner) - pillW,
                    round(NSMidY(r) - pillH / 2.0), pillW, pillH), rtl);
                if (highlightPill && !rowSelected) {
                    [[NSBezierPath bezierPathWithRoundedRect:pillRect
                        xRadius:pillH / 2.0 yRadius:pillH / 2.0] setLineWidth:LMStrokeRule];
                    [LMRawColor(p.accentSoft) setFill];
                    [[NSBezierPath bezierPathWithRoundedRect:pillRect
                        xRadius:pillH / 2.0 yRadius:pillH / 2.0] fill];
                }
                textLineAligned(n, pillRect, LMTypeCaptionSize * scale, YES,
                                LMRawColor(highlightPill || rowSelected ? p.accentText : p.mutedStrong),
                                highlightPill ? NSCenterTextAlignment : (rtl ? NSLeftTextAlignment : NSRightTextAlignment));
                trail = pillW + LMSpace2;
            }
            NSRect labelRect = LMLogicalRect(r, NSMakeRect(NSMinX(inner) + lead, NSMinY(r),
                MAX(0, NSWidth(inner) - lead - trail), NSHeight(r)), rtl);
            weightedLine([items objectAtIndex:i], labelRect, LMTypeLabelSize * scale,
                         rowSelected ? LMTypeSemiBoldWeight : LMTypeMediumWeight,
                         LMRawColor(p.ink), rtl ? NSRightTextAlignment : NSLeftTextAlignment);
        } else {
            NSUInteger col = i % MAX(1, grid.columns);
            NSRect logicalCard = LMLogicalRect([self bounds], r, rtl);
            if (rtl && grid.columns > 1) {
                NSRect rowBand = NSMakeRect(grid.origin.x, r.origin.y,
                    grid.columns * grid.stride.width - (grid.stride.width - grid.cell.width), grid.cell.height);
                logicalCard = LMLogicalRect(rowBand,
                    NSMakeRect(grid.origin.x + col * grid.stride.width, r.origin.y, r.size.width, r.size.height), YES);
            }
            CGFloat cardRadius = LMInterpolateRadius(LMRadiusControlSelected, LMRadiusControl, MIN(1.0, rowPress));
            NSRect cardFace = NSInsetRect(logicalCard, 0.5, 0.5);
            NSBezierPath *cardPath = [NSBezierPath bezierPathWithRoundedRect:cardFace
                xRadius:cardRadius yRadius:cardRadius];
            unsigned baseCardHex = rowSelected
                ? LMSelectionOnSurface(&p, p.controlBg, keyWin)
                : p.controlBg;
            [LMRawColor(baseCardHex) setFill];
            [cardPath fill];
            if (rowWash > 0.001) {
                CGFloat alpha = rowSelected ? MAX(0.0, rowWash - LMOpacityHover) : rowWash;
                if (alpha > 0.001) {
                    [[LMRawColor(p.ink) colorWithAlphaComponent:alpha] setFill];
                    [cardPath fill];
                }
            }
            [LMRawColor(rowSelected ? p.accentBorder : p.border) setStroke];
            [cardPath setLineWidth:LMStrokeRule];
            [cardPath stroke];
            if (rowFocused) {
                NSBezierPath *focusRing = [NSBezierPath bezierPathWithRoundedRect:
                    NSInsetRect(logicalCard, LMStrokeFocus / 2.0, LMStrokeFocus / 2.0)
                    xRadius:cardRadius yRadius:cardRadius];
                [LMRawColor(p.accentFocus) setStroke];
                [focusRing setLineWidth:LMStrokeFocus];
                [focusRing stroke];
            }
            drewSelected |= rowSelected;

            StorePackage *pkg = [items objectAtIndex:i];
            NSRect inner = NSInsetRect(logicalCard, LMSpace3, 0);
            CGFloat side = MIN(LMSpace9 * scale, NSWidth(inner) / 4.0);
            NSRect badgeRect = LMLogicalRect(logicalCard,
                NSMakeRect(NSMinX(inner), round(NSMidY(logicalCard) - side / 2.0), side, side), rtl);
            drawPackageBadge(pkg, badgeRect, rowPress);

            CGFloat textLead = side + LMSpace3;
            CGFloat textW = MAX(0, NSWidth(inner) - textLead);
            CGFloat nameH = LMTypeCardTitleHeight * scale, summaryH = LMTypeLabelHeight * scale;
            CGFloat metaH = LMTypeMetadataHeight * scale;
            CGFloat top = round(NSMidY(logicalCard) - (nameH + summaryH + metaH) / 2.0);
            NSTextAlignment align = rtl ? NSRightTextAlignment : NSLeftTextAlignment;
            weightedLine([pkg displayName],
                LMLogicalRect(logicalCard, NSMakeRect(NSMinX(inner) + textLead, top, textW, nameH), rtl),
                LMTypeCardTitleSize * scale, LMTypeCardTitleWeight, LMRawColor(p.ink), align);
            textLine([pkg cardSummary],
                LMLogicalRect(logicalCard, NSMakeRect(NSMinX(inner) + textLead, top + nameH, textW, summaryH), rtl),
                LMTypeLabelSize * scale, NO, LMRawColor(p.muted), rtl);
            NSString *queued = [controller queuedLabelFor:pkg];
            unsigned stateHex = queued || [pkg isUpgradable] ? p.accentText :
                ([pkg isInstalled] ? p.success : p.mutedStrong);
            weightedLine(queued ?: [pkg cardState],
                LMLogicalRect(logicalCard, NSMakeRect(NSMinX(inner) + textLead, top + nameH + summaryH, textW, metaH), rtl),
                LMTypeMetadataSize * scale, LMTypeMetadataWeight, LMRawColor(stateHex), align);
        }
    }
    if (sidebar && !drewSelected && selectedIdx != NSNotFound && selectedIdx < grid.count) {
        [self drawSelectionForRow:selectedIdx inRect:[self rectForRow:selectedIdx]];
    }
}
@end

// Tactile screenshot thumbnail card with squircle press morphing and keyboard focus ring.
@interface StoreShotButton : NSButton {
    LMControlMotion motion;
    BOOL hover, held;
    NSTrackingRectTag tracking;
    NSImage *shotImage;
    NSString *caption;
}
- (void)configureTitle:(NSString *)title image:(NSImage *)img;
- (BOOL)isHovered;
@end

@implementation StoreShotButton
- (BOOL)isHovered { return hover; }
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        [self setBordered:NO];
        [self setButtonType:NSMomentaryChangeButton];
    }
    return self;
}
- (void)dealloc {
    [shotImage release];
    [caption release];
    [super dealloc];
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return [self isEnabled]; }
- (BOOL)becomeFirstResponder { [self setNeedsDisplay:YES]; return YES; }
- (BOOL)resignFirstResponder { held = NO; [self setNeedsDisplay:YES]; return YES; }
- (NSString *)accessibilityLabel { return caption ?: [self title]; }
- (void)configureTitle:(NSString *)title image:(NSImage *)img {
    replace(&caption, title);
    replace(&shotImage, img);
    [self setTitle:title ?: @"Screenshot"];
    [self setToolTip:title];
    [self setNeedsDisplay:YES];
}
- (BOOL)accessibilityPerformPress {
    if (![self isEnabled] || [self isHiddenOrHasHiddenAncestor]) return NO;
    LMControlActivate(&motion, self);
    return [self sendAction:[self action] to:[self target]];
}
- (void)keyDown:(NSEvent *)event {
    NSString *key = [event charactersIgnoringModifiers];
    if ([key isEqual:@" "]) { held = YES; [self setNeedsDisplay:YES]; }
    else if ([key isEqual:@"\r"] || [key isEqual:@"\003"]) {
        if (![event isARepeat]) [self accessibilityPerformPress];
    } else [super keyDown:event];
}
- (void)keyUp:(NSEvent *)event {
    if (held && [[event charactersIgnoringModifiers] isEqual:@" "]) {
        held = NO;
        [self accessibilityPerformPress];
    } else [super keyUp:event];
}
- (void)refreshTracking {
    if (tracking) { [self removeTrackingRect:tracking]; tracking = 0; }
    if ([self window] && !NSIsEmptyRect([self bounds]))
        tracking = [self addTrackingRect:[self bounds] owner:self userData:NULL assumeInside:NO];
}
- (void)viewWillMoveToWindow:(NSWindow *)newWindow {
    if (!newWindow && tracking) { [self removeTrackingRect:tracking]; tracking = 0; hover = held = NO; }
    [super viewWillMoveToWindow:newWindow];
}
- (void)setFrame:(NSRect)frame {
    [super setFrame:frame];
    if (tracking) [self refreshTracking];
}
- (void)resetCursorRects {
    [super resetCursorRects];
    [self refreshTracking];
    hover = NO;
}
- (void)mouseEntered:(NSEvent *)event {
    if (!LMWindowHasActiveSheet([self window]) &&
        LMViewAcceptsPointerAtWindowPoint(self, [event locationInWindow])) {
        hover = YES;
        [self setNeedsDisplay:YES];
    }
}
- (void)mouseExited:(NSEvent *)event {
    (void)event;
    if (hover) { hover = NO; [self setNeedsDisplay:YES]; }
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    NSRect box = [self bounds];
    BOOL enabled = [self isEnabled];
    LMControlUpdate(&motion, self, enabled, hover, held || [[self cell] isHighlighted], NO);
    CGFloat press = MAX(0.0, MIN(1.0, motion.press.value));
    CGFloat radius = LMInterpolateRadius(LMRadiusControlSelected, LMRadiusControl, press);
    NSRect face = NSInsetRect(box, LMStrokeFocus, LMStrokeFocus);
    NSBezierPath *clip = [NSBezierPath bezierPathWithRoundedRect:face xRadius:radius yRadius:radius];
    [LMRawColor(p.surfaceAltBg) setFill];
    [clip fill];

    if (shotImage && [shotImage size].width > 0 && [shotImage size].height > 0) {
        [NSGraphicsContext saveGraphicsState];
        [clip addClip];
        NSSize imgSize = [shotImage size];
        NSRect stage = NSInsetRect(face, LMSpace1, LMSpace1);
        CGFloat scaleFactor = MIN(NSWidth(stage) / imgSize.width, NSHeight(stage) / imgSize.height);
        CGFloat pressScale = 1.0 - (LMReducedMotion() ? 0.0 : 0.03 * press);
        CGFloat dw = round(imgSize.width * scaleFactor * pressScale);
        CGFloat dh = round(imgSize.height * scaleFactor * pressScale);
        NSRect dest = NSMakeRect(round(NSMidX(stage) - dw / 2.0), round(NSMidY(stage) - dh / 2.0), dw, dh);
        [shotImage drawInRect:dest fromRect:NSZeroRect operation:NSCompositeSourceOver
                     fraction:1.0 respectFlipped:YES hints:nil];
        [NSGraphicsContext restoreGraphicsState];
    } else {
        NSRect iconBox = NSMakeRect(NSMidX(face) - LMSizeIcon / 2.0, NSMidY(face) - LMSizeIcon / 2.0,
                                    LMSizeIcon, LMSizeIcon);
        LMDrawIcon(LMIconImage, iconBox, LMRawColor(p.mutedStrong), LMViewIsRTL(self));
    }

    if (motion.wash.value > 0.001) {
        [[LMRawColor(p.ink) colorWithAlphaComponent:motion.wash.value] setFill];
        [clip fill];
    }
    [LMRawColor(p.border) setStroke];
    [clip setLineWidth:LMStrokeRule];
    [clip stroke];

    if ([[self window] isKeyWindow] && [[self window] firstResponder] == self) {
        NSBezierPath *ring = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(box, 1.0, 1.0)
            xRadius:radius + 1.0 yRadius:radius + 1.0];
        [LMRawColor(p.accentFocus) setStroke];
        [ring setLineWidth:LMStrokeFocus];
        [ring stroke];
    }
}
@end

// Keep action controls and selectable text alive through resize, metadata
// delivery and appearance changes. Only a different page resets the viewport.
@interface StorePage : NSView {
    NSMutableDictionary *controls;
    NSMutableSet *used;
    NSMutableArray *wells;
    NSMutableArray *cards;
    NSMutableArray *pills;
    StorePackage *heroPackage;
    NSRect heroBadgeRect, heroPillRect, dropCardRect;
    NSString *heroPillText, *dropCardTitle, *dropCardSubtitle;
    unsigned heroPillBg, heroPillFg;
    LMLoadingIndicator *inlineLoader;
    CGFloat x, y, width, scale, settleOffset, actionX, actionRowH;
    BOOL inActions, rtl, dropCardBusy, dropCardShowingLoader;
    NSSize viewport;
    id target;
    NSView *last;
}
- (void)begin:(id)owner scale:(CGFloat)value settle:(CGFloat)offset rtl:(BOOL)rightToLeft;
- (void)packageHeader:(StorePackage *)pkg local:(BOOL)local;
- (void)dropWellTitle:(NSString *)title subtitle:(NSString *)sub busy:(BOOL)busy showLoader:(BOOL)showLoader;
- (void)infoCard:(NSString *)key title:(NSString *)title body:(NSString *)body accent:(BOOL)accent;
- (void)firmwareCard:(StoreFirmwareDevice *)dev index:(NSUInteger)idx enabled:(BOOL)enabled;
- (void)appCard:(NSString *)key icon:(NSImage *)icon badge:(StorePackage *)badge title:(NSString *)title
           body:(NSString *)body note:(NSString *)note buttons:(NSArray *)buttons tag:(NSInteger)tag;
- (void)line:(NSString *)key text:(NSString *)text;
- (void)loadingLine:(NSString *)key text:(NSString *)text label:(NSString *)label active:(BOOL)active;
- (void)codeBlock:(NSString *)key text:(NSString *)text;
- (void)section:(NSString *)text;
- (void)beginActions;
- (void)endActions;
- (LMBarButton *)action:(NSString *)title selector:(SEL)action key:(NSString *)key
                   icon:(NSInteger)icon primary:(BOOL)isPrimary;
- (void)gallery:(NSArray *)shots;
- (void)end;
@end

@implementation StorePage
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (void)dealloc {
    [controls release];
    [used release];
    [wells release];
    [cards release];
    [pills release];
    [heroPackage release];
    [heroPillText release];
    [dropCardTitle release];
    [dropCardSubtitle release];
    [super dealloc];
}
- (void)flushActions {
    if (inActions) {
        if (actionX > x) y += actionRowH + LMSpace3;
        inActions = NO;
    }
}
- (void)begin:(id)owner scale:(CGFloat)value settle:(CGFloat)offset rtl:(BOOL)rightToLeft {
    if (!controls) {
        controls = [NSMutableDictionary new];
        used = [NSMutableSet new];
        wells = [NSMutableArray new];
        cards = [NSMutableArray new];
        pills = [NSMutableArray new];
    }
    [used removeAllObjects];
    [wells removeAllObjects];
    [cards removeAllObjects];
    [pills removeAllObjects];
    replace(&heroPackage, nil);
    replace(&heroPillText, nil);
    replace(&dropCardTitle, nil);
    replace(&dropCardSubtitle, nil);
    heroBadgeRect = heroPillRect = dropCardRect = NSZeroRect;
    dropCardShowingLoader = NO;
    if (inlineLoader) [inlineLoader setActive:NO];
    target = owner;
    viewport = [[self enclosingScrollView] contentSize];
    scale = value;
    settleOffset = offset;
    rtl = rightToLeft;
    inActions = NO;
    CGFloat pad = LMPageInset(viewport.width);
    y = pad + settleOffset;
    width = LMFormWidth(viewport.width, pad);
    x = floor((viewport.width - width) / 2.0);
    last = self;
}

- (NSTextField *)labelForKey:(NSString *)key {
    NSTextField *field = [controls objectForKey:key];
    if (!field || ![field isKindOfClass:[NSTextField class]]) {
        field = LMFormLabel(self, @"");
        [field setSelectable:YES];
        [controls setObject:field forKey:key];
    }
    [used addObject:key];
    [field setAlignment:rtl ? NSRightTextAlignment : NSLeftTextAlignment];
    [field setHidden:NO];
    return field;
}

- (void)packageHeader:(StorePackage *)pkg local:(BOOL)local {
    [self flushActions];
    replace(&heroPackage, pkg);
    LMPalette p = LMPaletteCurrent();
    CGFloat badgeSide = round(56.0 * scale);
    CGFloat startY = y;
    heroBadgeRect = LMLogicalRect(NSMakeRect(x, startY, width, badgeSide),
                                  NSMakeRect(x, startY, badgeSide, badgeSide), rtl);
    CGFloat lead = badgeSide + LMSpace4;
    CGFloat textW = MAX(1, width - lead);
    CGFloat textX = rtl ? x : (x + lead);

    NSTextField *titleField = [self labelForKey:@"title"];
    [titleField setFont:LMFont(LMTypeTitleSize * scale, YES)];
    [titleField setTextColor:LMRawColor(p.ink)];
    if (![[titleField stringValue] isEqual:[pkg displayName]]) [titleField setStringValue:[pkg displayName]];
    CGFloat ty = LMPlaceLabel(titleField, textX, startY, textW, LMTypeTitleHeight * scale, nil) + 2;

    // The package's own name, version and architecture are under Show Details.
    NSString *metaText = local ? @"A file on this computer" : [pkg isComponent] ? @"System component" : [pkg categoryTitle];
    if ([pkg installedSizeKB] > 0 && ![pkg isPackageGroup])
        metaText = F(@"%@  ·  %@", metaText, [pkg formattedInstalledSize]);
    if ([pkg edition]) {
        NSString *who = [[pkg maintainer] length] ? [pkg maintainer] : [pkg packageID];
        metaText = F(@"%@%@", who, [[[pkg edition] objectForKey:@"verified"] boolValue] ? @" (verified publisher)" : @"");
    }
    NSTextField *metaField = [self labelForKey:@"meta"];
    [metaField setFont:LMFont(LMTypeLabelSize * scale, NO)];
    [metaField setTextColor:LMRawColor(p.muted)];
    if (![[metaField stringValue] isEqual:metaText]) [metaField setStringValue:metaText];
    ty = LMPlaceLabel(metaField, textX, ty, textW, LMTypeLabelHeight * scale, nil) + LMSpace2;

    NSString *pill = local ? @"From a file" : [pkg isUpgradable] ? @"Update available" :
        [pkg isInstalled] ? @"Installed" :
        [pkg installsSnap] ? @"From the Snap Store" : [pkg edition] ? [pkg sourceTitle] : nil;
    NSString *queued = local ? nil : [target queuedLabelFor:pkg];
    if (queued) pill = queued;
    replace(&heroPillText, pill);
    if (!pill) {
        heroPillRect = NSZeroRect;
        y = MAX(startY + badgeSide, ty - LMSpace2) + LMSpace4;
        return;
    }
    unsigned role = local ? p.warning : (queued || [pkg isUpgradable] ? p.accentText : ([pkg isInstalled] ? p.success : p.accentText));
    heroPillFg = role;
    heroPillBg = LMMixHex(p.controlBg, role, p.dark ? 0.22 : 0.12);
    CGFloat pillW = MIN(textW, ceil([LMFont(LMTypeCaptionSize * scale, YES) widthOfString:pill]) + 2 * LMSpace3);
    CGFloat pillH = ceil(LMTypeCaptionHeight * scale) + LMSpace1;
    heroPillRect = NSMakeRect(rtl ? (textX + textW - pillW) : textX, ty, pillW, pillH);
    y = MAX(startY + badgeSide, NSMaxY(heroPillRect)) + LMSpace4;
}

- (void)dropWellTitle:(NSString *)title subtitle:(NSString *)sub busy:(BOOL)busy showLoader:(BOOL)showLoader {
    [self flushActions];
    replace(&dropCardTitle, title);
    replace(&dropCardSubtitle, sub);
    dropCardBusy = busy;
    dropCardShowingLoader = busy && showLoader;
    CGFloat cardH = ceil(116 * scale);
    dropCardRect = NSMakeRect(x, y, width, cardH);
    if (dropCardShowingLoader) {
        if (!inlineLoader) {
            inlineLoader = [[[LMLoadingIndicator alloc] initWithFrame:NSZeroRect] autorelease];
            [self addSubview:inlineLoader];
        }
        CGFloat iconSide = round(28.0 * scale);
        [inlineLoader setContained:NO];
        [inlineLoader setLabel:@"Checking the file"];
        [inlineLoader setFrame:NSMakeRect(round(NSMidX(dropCardRect) - iconSide / 2.0),
                                          NSMinY(dropCardRect) + LMSpace4, iconSide, iconSide)];
        [inlineLoader setWorking:YES];
        [inlineLoader setActive:YES];
    }
    y += cardH + LMSpace3;
}

- (void)infoCard:(NSString *)key title:(NSString *)title body:(NSString *)body accent:(BOOL)accent {
    [self flushActions];
    LMPalette p = LMPaletteCurrent();
    CGFloat pad = LMSpace4;
    CGFloat startY = y;
    CGFloat innerX = x + pad;
    CGFloat innerW = MAX(1, width - 2 * pad);
    CGFloat cy = startY + pad;

    if ([title length]) {
        NSTextField *tf = [self labelForKey:F(@"card.%@.title", key)];
        if (![[tf stringValue] isEqual:title]) [tf setStringValue:title];
        [tf setFont:LMFont(LMTypeHeadingSize * scale, YES)];
        [tf setTextColor:LMRawColor(p.ink)];
        cy = LMPlaceLabel(tf, innerX, cy, innerW, LMTypeHeadingHeight * scale, nil) + LMSpace2;
    }
    if ([body length]) {
        NSTextField *bf = [self labelForKey:F(@"card.%@.body", key)];
        if (![[bf stringValue] isEqual:body]) [bf setStringValue:body];
        [bf setFont:LMFont(LMTypeLabelSize * scale, NO)];
        [bf setTextColor:LMRawColor(p.muted)];
        cy = LMPlaceLabel(bf, innerX, cy, innerW, LMTypeLabelHeight * scale, nil) + LMSpace1;
    }
    NSRect box = NSMakeRect(x, startY, width, MAX(48, (cy - startY) + pad - LMSpace1));
    [cards addObject:[NSDictionary dictionaryWithObjectsAndKeys:
        [NSValue valueWithRect:box], @"rect",
        [NSNumber numberWithBool:accent], @"accent",
        nil]];
    y = NSMaxY(box) + LMSpace3;
}

- (void)firmwareCard:(StoreFirmwareDevice *)dev index:(NSUInteger)idx enabled:(BOOL)enabled {
    [self flushActions];
    LMPalette p = LMPaletteCurrent();
    NSString *keyBase = F(@"fw.%@", [dev deviceId]);
    CGFloat pad = LMSpace4;
    CGFloat startY = y;
    CGFloat innerX = x + pad;
    CGFloat innerW = MAX(1, width - 2 * pad);
    CGFloat cy = startY + pad;

    NSTextField *nameField = [self labelForKey:F(@"%@.name", keyBase)];
    if (![[nameField stringValue] isEqual:[dev name]]) [nameField setStringValue:[dev name]];
    [nameField setFont:LMFont(LMTypeHeadingSize * scale, YES)];
    [nameField setTextColor:LMRawColor(p.ink)];
    cy = LMPlaceLabel(nameField, innerX, cy, innerW, LMTypeHeadingHeight * scale, nil) + 2;

    NSMutableArray *metaParts = [NSMutableArray array];
    if ([[dev vendor] length]) [metaParts addObject:[dev vendor]];
    if ([[dev currentVersion] length]) [metaParts addObject:[dev hasUpdate]
        ? F(@"Version %@, can be updated to %@", [dev currentVersion], [dev updateVersion])
        : F(@"Version %@", [dev currentVersion])];
    if ([metaParts count]) {
        NSString *metaText = [metaParts componentsJoinedByString:@"  ·  "];
        NSTextField *metaField = [self labelForKey:F(@"%@.meta", keyBase)];
        if (![[metaField stringValue] isEqual:metaText]) [metaField setStringValue:metaText];
        [metaField setFont:LMFont(LMTypeLabelSize * scale, NO)];
        [metaField setTextColor:LMRawColor(p.muted)];
        cy = LMPlaceLabel(metaField, innerX, cy, innerW, LMTypeLabelHeight * scale, nil) + LMSpace2;
    }

    NSString *pillText = [dev hasUpdate] ? @"Update available" : @"Up to date";
    unsigned pillFg = [dev hasUpdate] ? p.accentText : p.success;
    unsigned pillBg = LMMixHex(p.controlBg, pillFg, p.dark ? 0.22 : 0.12);
    CGFloat pillW = MIN(innerW, ceil([LMFont(LMTypeCaptionSize * scale, YES) widthOfString:pillText]) + 2 * LMSpace3);
    CGFloat pillH = ceil(LMTypeCaptionHeight * scale) + LMSpace1;
    NSRect pillRect = NSMakeRect(rtl ? (innerX + innerW - pillW) : innerX, cy, pillW, pillH);
    [pills addObject:[NSDictionary dictionaryWithObjectsAndKeys:
        [NSValue valueWithRect:pillRect], @"rect",
        pillText, @"text",
        [NSNumber numberWithUnsignedInt:pillBg], @"bg",
        [NSNumber numberWithUnsignedInt:pillFg], @"fg",
        nil]];
    cy = NSMaxY(pillRect) + LMSpace2;

    NSMutableArray *reqs = [NSMutableArray array];
    if ([dev isACPowerMissing]) [reqs addObject:@"Plug in the power adapter before updating"];
    else if ([dev requiresAC]) [reqs addObject:@"Needs the power adapter"];
    if ([dev needsShutdown]) [reqs addObject:@"Shuts down to finish"];
    else if ([dev needsReboot]) [reqs addObject:@"Restarts to finish"];
    if ([[dev formattedUpdateSize] length]) [reqs addObject:F(@"Download %@", [dev formattedUpdateSize])];
    if ([reqs count]) {
        NSString *reqText = [reqs componentsJoinedByString:@"  ·  "];
        NSTextField *reqField = [self labelForKey:F(@"%@.req", keyBase)];
        if (![[reqField stringValue] isEqual:reqText]) [reqField setStringValue:reqText];
        [reqField setFont:LMFont(LMTypeCaptionSize * scale, YES)];
        [reqField setTextColor:LMRawColor([dev isACPowerMissing] ? p.warning : p.mutedStrong)];
        cy = LMPlaceLabel(reqField, innerX, cy, innerW, LMTypeCaptionHeight * scale, nil) + LMSpace2;
    }

    NSString *detail = [dev hasUpdate]
        ? ([[dev updateSummary] length] ? [dev updateSummary] : [dev summary])
        : [dev summary];
    if ([detail length]) {
        NSTextField *sumField = [self labelForKey:F(@"%@.summary", keyBase)];
        if (![[sumField stringValue] isEqual:detail]) [sumField setStringValue:detail];
        [sumField setFont:LMFont(LMTypeLabelSize * scale, NO)];
        [sumField setTextColor:LMRawColor([dev hasUpdate] ? p.ink : p.muted)];
        cy = LMPlaceLabel(sumField, innerX, cy, innerW, LMTypeLabelHeight * scale, nil) + LMSpace2;
    }

    if ([dev hasUpdate]) {
        NSString *btnKey = F(@"%@.update", keyBase);
        NSString *btnLabel = @"Update…";
        NSString *accName = F(@"Update %@", [dev name]);
        LMBarButton *b = [controls objectForKey:btnKey];
        if (!b || ![b isKindOfClass:[LMBarButton class]]) {
            b = barButton(self, accName, btnLabel, LMIconUpdates, NO, target, @selector(updateFirmwareDevice:));
            [controls setObject:b forKey:btnKey];
        }
        [used addObject:btnKey];
        [b setTarget:target];
        [b setAction:@selector(updateFirmwareDevice:)];
        [b setTag:(NSInteger)idx];
        [b setIcon:LMIconUpdates];
        [b setPrimary:YES];
        [b setDestructive:NO];
        [b setOutlined:NO];
        [b setFont:LMFont(LMTypeActionSize * scale, YES)];
        [b configure:accName label:btnLabel selected:NO palette:p];
        [b setEnabled:enabled];
        [b setHidden:NO];
        CGFloat bh = controlHeight(scale);
        CGFloat bw = MIN(innerW, barButtonWidth(btnLabel, LMIconUpdates, scale, LMSpace4));
        NSRect logical = LMLogicalRect(NSMakeRect(innerX, cy, innerW, bh), NSMakeRect(innerX, cy, bw, bh), rtl);
        [b setFrame:logical];
        [last setNextKeyView:b];
        last = b;
        cy += bh + LMSpace1;
    }

    NSRect box = NSMakeRect(x, startY, width, MAX(60, (cy - startY) + pad - LMSpace1));
    [cards addObject:[NSDictionary dictionaryWithObjectsAndKeys:
        [NSValue valueWithRect:box], @"rect",
        [NSNumber numberWithBool:[dev hasUpdate]], @"accent",
        nil]];
    y = NSMaxY(box) + LMSpace3;
}

// One app in a short list: its picture, its name, one line about it and its
// buttons. Each button is a dictionary of title, name, action and, where
// they apply, primary and disabled. A missing picture becomes a monogram.
- (void)appCard:(NSString *)key icon:(NSImage *)icon badge:(StorePackage *)badge title:(NSString *)title
           body:(NSString *)body note:(NSString *)note buttons:(NSArray *)buttons tag:(NSInteger)tag {
    [self flushActions];
    LMPalette p = LMPaletteCurrent();
    CGFloat pad = LMSpace4, startY = y, side = round(48.0 * scale);
    NSRect inner = NSMakeRect(x + pad, startY + pad, MAX(1, width - 2 * pad), side);
    NSRect iconRect = LMLogicalRect(inner, NSMakeRect(NSMinX(inner), NSMinY(inner), side, side), rtl);
    CGFloat lead = side + LMSpace4;
    CGFloat textW = MAX(1, NSWidth(inner) - lead), textX = rtl ? NSMinX(inner) : NSMinX(inner) + lead;
    CGFloat cy = NSMinY(inner);

    NSTextField *nameField = [self labelForKey:F(@"%@.name", key)];
    if (![[nameField stringValue] isEqual:title]) [nameField setStringValue:title];
    [nameField setFont:LMFont(LMTypeHeadingSize * scale, YES)];
    [nameField setTextColor:LMRawColor(p.ink)];
    cy = LMPlaceLabel(nameField, textX, cy, textW, LMTypeHeadingHeight * scale, nil) + 2;
    for (NSUInteger i = 0; i < 2; i++) {
        NSString *text = i ? note : body;
        if (![text length]) continue;
        NSTextField *field = [self labelForKey:F(@"%@.%@", key, i ? @"note" : @"body")];
        if (![[field stringValue] isEqual:text]) [field setStringValue:text];
        [field setFont:LMFont(LMTypeLabelSize * scale, NO)];
        [field setTextColor:LMRawColor(i ? p.mutedStrong : p.muted)];
        cy = LMPlaceLabel(field, textX, cy, textW, LMTypeLabelHeight * scale, nil) + LMSpace1;
    }
    if ([buttons count]) cy += LMSpace2;
    CGFloat bx = textX, bh = controlHeight(scale);
    NSUInteger index = 0;
    for (NSDictionary *spec in buttons) {
        NSString *label = [spec objectForKey:@"title"], *spoken = [spec objectForKey:@"name"] ?: label;
        SEL action = NSSelectorFromString([spec objectForKey:@"action"]);
        BOOL primary = [[spec objectForKey:@"primary"] boolValue];
        NSString *buttonKey = F(@"%@.button%lu", key, (unsigned long)index++);
        LMBarButton *b = [controls objectForKey:buttonKey];
        if (!b || ![b isKindOfClass:[LMBarButton class]]) {
            b = barButton(self, spoken, label, -1, !primary, target, action);
            [controls setObject:b forKey:buttonKey];
        }
        [used addObject:buttonKey];
        [b setTarget:target];
        [b setAction:action];
        [b setTag:tag];
        [b setIcon:-1];
        [b setPrimary:primary];
        [b setDestructive:NO];
        [b setOutlined:!primary];
        [b setFont:LMFont(LMTypeActionSize * scale, primary)];
        [b configure:spoken label:label selected:NO palette:p];
        [b setEnabled:![[spec objectForKey:@"disabled"] boolValue]];
        [b setHidden:NO];
        CGFloat bw = MIN(textW, barButtonWidth(label, -1, scale, LMSpace4));
        // A button that does not fit beside the last one starts a new row.
        if (bx > textX && bx + bw > textX + textW) { bx = textX; cy += bh + LMSpace2; }
        [b setFrame:LMLogicalRect(NSMakeRect(textX, cy, textW, bh), NSMakeRect(bx, cy, bw, bh), rtl)];
        bx += bw + LMSpace2;
        [last setNextKeyView:b];
        last = b;
    }
    if ([buttons count]) cy += bh + LMSpace1;

    NSRect box = NSMakeRect(x, startY, width, MAX(side + 2 * pad, (cy - startY) + pad - LMSpace1));
    [cards addObject:[NSDictionary dictionaryWithObjectsAndKeys:
        [NSValue valueWithRect:box], @"rect",
        [NSNumber numberWithBool:NO], @"accent",
        [NSValue valueWithRect:iconRect], @"iconRect",
        badge, @"badge", icon, @"icon", nil]];
    y = NSMaxY(box) + LMSpace3;
}

- (void)line:(NSString *)key text:(NSString *)text {
    if (![text length]) return;
    [self flushActions];
    LMPalette p = LMPaletteCurrent();
    NSTextField *field = [self labelForKey:key];
    BOOL prose = [key isEqual:@"description"];
    BOOL isSection = [key hasPrefix:@"section."], isTitle = [key isEqual:@"title"];
    if (isSection) y += LMSpace4;
    if (![[field stringValue] isEqual:text]) [field setStringValue:text];
    [field setFont:LMFont((isTitle ? LMTypeTitleSize : isSection ? LMTypeHeadingSize :
        prose ? LMTypeBodySize : LMTypeLabelSize) * scale, isTitle || isSection)];
    unsigned fg = [key isEqual:@"error"] || [key hasPrefix:@"problem."] ? p.critical :
        ([key isEqual:@"trust"] ? p.warning :
        ([key isEqual:@"meta"] || [key isEqual:@"screenshots"] ? p.muted : p.ink));
    [field setTextColor:LMRawColor(fg)];
    y = LMPlaceLabel(field, x, y, width, (isTitle ? LMTypeTitleHeight : isSection ? LMTypeHeadingHeight : prose ? LMTypeBodyHeight : LMTypeLabelHeight) * scale, nil) + LMSpace2;
}

- (void)codeBlock:(NSString *)key text:(NSString *)text {
    if (![text length]) return;
    [self flushActions];
    LMPalette p = LMPaletteCurrent();
    NSTextField *field = [self labelForKey:key];
    if (![[field stringValue] isEqual:text]) [field setStringValue:text];
    NSFont *mono = LMCodeFont(LMTypeCodeSize * scale, NO);
    [field setFont:mono];
    [field setTextColor:LMRawColor(p.ink)];
    CGFloat pad = LMSpace3;
    CGFloat startY = y;
    CGFloat endY = LMPlaceLabel(field, x + pad, startY + pad, MAX(1, width - 2 * pad), LMTypeCodeHeight * scale, nil);
    NSRect box = NSMakeRect(x, startY, width, (endY - startY) + pad);
    [wells addObject:[NSValue valueWithRect:box]];
    y = NSMaxY(box) + LMSpace3;
}

- (void)section:(NSString *)text { [self line:F(@"section.%@", text) text:text]; }

- (void)loadingLine:(NSString *)key text:(NSString *)text label:(NSString *)label active:(BOOL)active {
    if (![text length] && !active) return;
    [self flushActions];
    if (!active) {
        [self line:key text:text];
        return;
    }
    if (!inlineLoader) {
        inlineLoader = [[[LMLoadingIndicator alloc] initWithFrame:NSZeroRect] autorelease];
        [self addSubview:inlineLoader];
    }
    LMPalette p = LMPaletteCurrent();
    CGFloat side = round(LMSizeLoading * scale);
    CGFloat lineH = MAX(side, ceil(LMTypeLabelHeight * scale));
    NSRect rowBand = NSMakeRect(x, y, width, lineH);
    NSRect iconLocal = NSMakeRect(x, round(y + (lineH - side) * 0.5), side, side);
    [inlineLoader setContained:NO];
    [inlineLoader setLabel:label];
    [inlineLoader setFrame:LMLogicalRect(rowBand, iconLocal, rtl)];
    [inlineLoader setWorking:YES];
    [inlineLoader setActive:YES];

    CGFloat lead = side + LMSpace2;
    CGFloat textW = MAX(1, width - lead);
    CGFloat textX = rtl ? x : (x + lead);
    NSTextField *field = [self labelForKey:key];
    if (![[field stringValue] isEqual:text]) [field setStringValue:text];
    [field setFont:LMFont(LMTypeLabelSize * scale, NO)];
    [field setTextColor:LMRawColor(p.muted)];
    CGFloat textEnd = LMPlaceLabel(field, textX, y + MAX(0, floor((lineH - LMTypeLabelHeight * scale) * 0.5)),
                                   textW, LMTypeLabelHeight * scale, nil);
    y = MAX(y + lineH, textEnd) + LMSpace2;
}

- (void)beginActions {
    [self flushActions];
    inActions = YES;
    actionX = x;
    actionRowH = controlHeight(scale);
}

- (void)endActions {
    [self flushActions];
}

- (LMBarButton *)action:(NSString *)title selector:(SEL)action key:(NSString *)key
                   icon:(NSInteger)icon primary:(BOOL)isPrimary {
    LMBarButton *b = [controls objectForKey:key];
    if (!b || ![b isKindOfClass:[LMBarButton class]]) {
        b = barButton(self, title, title, icon, !isPrimary, target, action);
        [controls setObject:b forKey:key];
    }
    [used addObject:key];
    [b setTarget:target];
    [b setAction:action];
    [b setIcon:icon];
    [b setPrimary:isPrimary];
    [b setOutlined:!isPrimary];
    [b setFont:LMFont(LMTypeActionSize * scale, isPrimary)];
    [b configure:title label:title selected:NO palette:LMPaletteCurrent()];
    [b setHidden:NO];

    CGFloat h = controlHeight(scale);
    CGFloat w = MIN(width, barButtonWidth(title, icon, scale, LMSpace4));
    if (inActions) {
        actionRowH = h;
        if (actionX > x && actionX + w > x + width) {
            y += h + LMSpace2;
            actionX = x;
        }
        NSRect logical = LMLogicalRect(NSMakeRect(x, y, width, h), NSMakeRect(actionX, y, w, h), rtl);
        [b setFrame:logical];
        actionX += w + LMSpace2;
    } else {
        NSRect logical = LMLogicalRect(NSMakeRect(x, y, width, h), NSMakeRect(x, y, w, h), rtl);
        [b setFrame:logical];
        y += h + LMSpace2;
    }
    [last setNextKeyView:b];
    last = b;
    return b;
}

- (void)choice:(NSString *)key names:(NSArray *)titles keys:(NSArray *)keys current:(NSString *)current
      selector:(SEL)action enabled:(BOOL)enabled {
    [self flushActions];
    LMChoice *picker = [controls objectForKey:key];
    if (!picker) {
        picker = [[[LMChoice alloc] initWithFrame:NSZeroRect pullsDown:NO] autorelease];
        [picker setTarget:target]; [picker setAction:action];
        [controls setObject:picker forKey:key]; [self addSubview:picker];
    }
    [used addObject:key];
    if (![picker accessibilityExpanded]) {
        if (![[picker itemTitles] isEqual:titles]) {
            [picker removeAllItems];
            [picker addItemsWithTitles:titles];
        }
        for (NSUInteger i = 0; i < [keys count]; i++)
            [[picker itemAtIndex:i] setRepresentedObject:[NSArray arrayWithObject:[keys objectAtIndex:i]]];
        NSUInteger index = [keys indexOfObject:current ?: @""];
        [picker selectItemAtIndex:index == NSNotFound ? 0 : index];
    }
    [picker setEnabled:enabled]; [picker setHidden:NO];
    [picker setFont:LMFont(LMTypeBodySize * scale, NO)];
    [picker setToolTip:[picker titleOfSelectedItem]];
    CGFloat h = controlHeight(scale);
    [picker setFrame:NSMakeRect(x, y, width, h)];
    y += h + LMSpace3;
    [last setNextKeyView:picker]; last = picker;
}
- (void)gallery:(NSArray *)shots {
    if (![shots count]) return;
    [self flushActions];
    NSUInteger columns = MAX(1, MIN(3, floor(width / LMLayoutNavigationMin)));
    CGFloat w = floor((width + LMSpace2) / columns) - LMSpace2, h = round(w * 0.62);
    for (NSUInteger i = 0; i < [shots count]; i++) {
        CGFloat start = y;
        NSString *key = F(@"image.%lu", (unsigned long)i);
        NSString *title = F(@"Screenshot %lu", (unsigned long)i + 1);
        StoreShotButton *b = [controls objectForKey:key];
        if (!b || ![b isKindOfClass:[StoreShotButton class]]) {
            b = [[[StoreShotButton alloc] initWithFrame:NSZeroRect] autorelease];
            [self addSubview:b];
            [controls setObject:b forKey:key];
        }
        [used addObject:key];
        [b setTag:i];
        [b setTarget:target];
        [b setAction:@selector(showImage:)];
        [b setEnabled:YES];
        [b setHidden:NO];
        [b configureTitle:title image:[[shots objectAtIndex:i] smallImage]];
        NSRect slot = NSMakeRect(x + (i % columns) * (w + LMSpace2), start, w, h);
        [b setFrame:LMLogicalRect(NSMakeRect(x, start, width, h), slot, rtl)];
        [last setNextKeyView:b];
        last = b;
        y = start + ((i + 1) % columns && i + 1 < [shots count] ? 0 : h + LMSpace3);
    }
}

- (void)end {
    [self flushActions];
    for (NSString *key in [controls allKeys]) if (![used containsObject:key]) {
        NSView *v = [controls objectForKey:key];
        if ([[self window] firstResponder] == v) [[self window] makeFirstResponder:self];
        [v setHidden:YES];
        // Queue IDs never repeat. Retire their controls after the current
        // event so an old Cancel click cannot be redirected to another app.
        if ([key hasPrefix:@"waiting."] || [key hasPrefix:@"cancel."]) {
            [[v retain] autorelease];
            [v removeFromSuperview];
            [controls removeObjectForKey:key];
        }
    }
    [last setNextKeyView:self];
    [self setFrameSize:NSMakeSize(viewport.width, MAX(viewport.height, y + LMSpace6))];
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    [LMRawColor(p.canvas) setFill];
    NSRectFill(dirty);

    if (heroPackage && !NSIsEmptyRect(heroBadgeRect)) {
        drawPackageBadge(heroPackage, heroBadgeRect, 0.0);
    }
    if ([heroPillText length] && !NSIsEmptyRect(heroPillRect)) {
        NSBezierPath *pill = [NSBezierPath bezierPathWithRoundedRect:heroPillRect
            xRadius:NSHeight(heroPillRect) / 2.0 yRadius:NSHeight(heroPillRect) / 2.0];
        [LMRawColor(heroPillBg) setFill];
        [pill fill];
        [LMRawColor(LMMixHex(heroPillBg, heroPillFg, 0.35)) setStroke];
        [pill setLineWidth:LMStrokeRule];
        [pill stroke];
        textLineAligned(heroPillText, heroPillRect, LMTypeCaptionSize * scale, YES,
                        LMRawColor(heroPillFg), NSCenterTextAlignment);
    }
    if (!NSIsEmptyRect(dropCardRect)) {
        NSBezierPath *card = [NSBezierPath bezierPathWithRoundedRect:dropCardRect
            xRadius:LMRadiusWindow yRadius:LMRadiusWindow];
        [LMRawColor(dropCardBusy ? p.accentSoft : p.controlBg) setFill];
        [card fill];
        [LMRawColor(dropCardBusy ? p.accentBorder : p.borderStrong) setStroke];
        [card setLineWidth:LMStrokeRule];
        [card stroke];
        CGFloat iconSide = 28.0 * scale;
        NSRect iconRect = NSMakeRect(NSMidX(dropCardRect) - iconSide / 2.0,
                                     NSMinY(dropCardRect) + LMSpace4, iconSide, iconSide);
        if (!dropCardShowingLoader)
            LMDrawIcon(LMIconPackage, iconRect, LMRawColor(p.accentText), rtl);
        CGFloat line1Y = NSMaxY(iconRect) + LMSpace2;
        textLineAligned(dropCardTitle, NSMakeRect(NSMinX(dropCardRect) + LMSpace4, line1Y,
            MAX(1, NSWidth(dropCardRect) - 2 * LMSpace4), LMTypeActionHeight * scale),
            LMTypeActionSize * scale, YES, LMRawColor(p.ink), NSCenterTextAlignment);
        textLineAligned(dropCardSubtitle, NSMakeRect(NSMinX(dropCardRect) + LMSpace4,
            line1Y + LMTypeActionHeight * scale + 2,
            MAX(1, NSWidth(dropCardRect) - 2 * LMSpace4), LMTypeCaptionHeight * scale),
            LMTypeCaptionSize * scale, NO, LMRawColor(p.muted), NSCenterTextAlignment);
    }
    for (NSDictionary *cardInfo in cards) {
        NSRect box = [[cardInfo objectForKey:@"rect"] rectValue];
        if (!NSIntersectsRect(dirty, box)) continue;
        BOOL isAccent = [[cardInfo objectForKey:@"accent"] boolValue];
        NSBezierPath *plate = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(box, 0.5, 0.5)
            xRadius:LMRadiusWindow yRadius:LMRadiusWindow];
        [LMRawColor(p.controlBg) setFill];
        [plate fill];
        [LMRawColor(isAccent ? p.accentBorder : p.border) setStroke];
        [plate setLineWidth:LMStrokeRule];
        [plate stroke];
        NSImage *picture = [cardInfo objectForKey:@"icon"];
        if (picture) {
            [picture drawInRect:[[cardInfo objectForKey:@"iconRect"] rectValue]
                fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1.0 respectFlipped:YES hints:nil];
        } else if ([cardInfo objectForKey:@"badge"]) {
            drawPackageBadge([cardInfo objectForKey:@"badge"], [[cardInfo objectForKey:@"iconRect"] rectValue], 0.0);
        }
    }
    for (NSDictionary *pillInfo in pills) {
        NSRect pr = [[pillInfo objectForKey:@"rect"] rectValue];
        if (!NSIntersectsRect(dirty, pr)) continue;
        unsigned bg = [[pillInfo objectForKey:@"bg"] unsignedIntValue];
        unsigned fg = [[pillInfo objectForKey:@"fg"] unsignedIntValue];
        NSBezierPath *pill = [NSBezierPath bezierPathWithRoundedRect:pr
            xRadius:NSHeight(pr) / 2.0 yRadius:NSHeight(pr) / 2.0];
        [LMRawColor(bg) setFill];
        [pill fill];
        [LMRawColor(LMMixHex(bg, fg, 0.35)) setStroke];
        [pill setLineWidth:LMStrokeRule];
        [pill stroke];
        textLineAligned([pillInfo objectForKey:@"text"], pr, LMTypeCaptionSize * scale, YES,
                        LMRawColor(fg), NSCenterTextAlignment);
    }
    for (NSValue *val in wells) {
        NSRect box = [val rectValue];
        if (!NSIntersectsRect(dirty, box)) continue;
        NSBezierPath *plate = [NSBezierPath bezierPathWithRoundedRect:box
            xRadius:LMRadiusControl yRadius:LMRadiusControl];
        [LMRawColor(p.surfaceAltBg) setFill];
        [plate fill];
        [LMRawColor(p.border) setStroke];
        [plate setLineWidth:LMStrokeRule];
        [plate stroke];
    }
}

- (void)keyDown:(NSEvent *)event {
    NSString *s = [event charactersIgnoringModifiers];
    if ([s isEqual:@"\t"]) [[self window] selectNextKeyView:self];
    else if ([s length] && ([s characterAtIndex:0] == NSDownArrowFunctionKey || [s characterAtIndex:0] == NSUpArrowFunctionKey)) {
        CGFloat dy = [s characterAtIndex:0] == NSDownArrowFunctionKey ? 1 : -1;
        [self scrollPoint:NSMakePoint(0, NSMinY([self visibleRect]) + dy * LMTypeBodyHeight * scale)];
    } else [super keyDown:event];
}
@end

// Clean flipped screenshot lightbox surface without 3D grooved frames.
@interface StoreLightboxView : NSView {
@public
    StoreAppController *controller;
    NSImage *image;
}
- (void)setScreenshotImage:(NSImage *)img;
@end

@implementation StoreLightboxView
- (void)dealloc { [image release]; [super dealloc]; }
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (void)setScreenshotImage:(NSImage *)img {
    replace(&image, img);
    [self setNeedsDisplay:YES];
}
- (NSRect)stageRect {
    NSRect b = [self bounds];
    CGFloat top = LMSpace4;
    CGFloat footerH = NSWidth(b) < 500 ? 102 : 64;
    return NSMakeRect(LMSpace5, top, MAX(1, NSWidth(b) - 2 * LMSpace5),
                      MAX(1, NSHeight(b) - top - footerH));
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    [LMRawColor(p.windowBg) setFill];
    NSRectFill(dirty);
    NSRect stage = [self stageRect];
    NSBezierPath *plate = [NSBezierPath bezierPathWithRoundedRect:stage
        xRadius:LMRadiusWindow yRadius:LMRadiusWindow];
    [LMRawColor(p.controlBg) setFill];
    [plate fill];
    if (image && [image size].width > 0 && [image size].height > 0) {
        [NSGraphicsContext saveGraphicsState];
        [plate addClip];
        NSRect inner = NSInsetRect(stage, LMSpace3, LMSpace3);
        NSSize sz = [image size];
        CGFloat factor = MIN(NSWidth(inner) / sz.width, NSHeight(inner) / sz.height);
        CGFloat dw = round(sz.width * factor), dh = round(sz.height * factor);
        NSRect dest = NSMakeRect(round(NSMidX(inner) - dw / 2.0), round(NSMidY(inner) - dh / 2.0), dw, dh);
        [image drawInRect:dest fromRect:NSZeroRect operation:NSCompositeSourceOver
                 fraction:1.0 respectFlipped:YES hints:nil];
        [NSGraphicsContext restoreGraphicsState];
    }
    [LMRawColor(p.border) setStroke];
    [plate setLineWidth:LMStrokeRule];
    [plate stroke];
}
@end

@interface StoreLightboxWindow : LMUtilityWindow {
@public
    StoreAppController *owner;
}
@end

@implementation StoreLightboxWindow
- (void)sendEvent:(NSEvent *)event {
    if ([event type] == NSKeyDown && owner) {
        NSString *s = [event charactersIgnoringModifiers];
        unichar c = [s length] == 1 ? [s characterAtIndex:0] : 0;
        if (c == 0x1b) { [self close]; return; }
        if (c == NSLeftArrowFunctionKey) { [owner performSelector:@selector(lightboxPrev:) withObject:self]; return; }
        if (c == NSRightArrowFunctionKey) { [owner performSelector:@selector(lightboxNext:) withObject:self]; return; }
    }
    [super sendEvent:event];
}
@end

@interface StoreActivityRoot : NSView
@end
@implementation StoreActivityRoot
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    [LMRawColor(p.canvas) setFill];
    NSRectFill(dirty);
}
@end

@interface StoreSurfaceView : NSView {
@public
    StoreAppController *controller;
    BOOL dragHover;
    NSString *dragHint;
    NSMutableArray *dragHiddenViews;
    CGFloat toolbarBottomY, toolbarStartX, toolbarWidth, footerTopY;
    NSRect searchIconRect;
    BOOL showSearchIcon;
}
@end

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
    [dragHiddenViews release];
    [dragHint release];
    [super dealloc];
}
- (NSUserInterfaceLayoutDirection)userInterfaceLayoutDirection {
    return [[NSUserDefaults standardUserDefaults] boolForKey:@"LumenRightToLeft"]
        ? NSUserInterfaceLayoutDirectionRightToLeft : [super userInterfaceLayoutDirection];
}
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }

- (void)setDragHover:(BOOL)hover hint:(NSString *)hint {
    dragHover = hover;
    replace(&dragHint, hint);
    if (hover) {
        if (!dragHiddenViews) dragHiddenViews = [NSMutableArray new];
        Class headerCls = LMHeaderClass();
        for (NSView *v in [self subviews]) {
            if ([v isHidden] || (headerCls && [v isKindOfClass:headerCls])) continue;
            [v setHidden:YES];
            [dragHiddenViews addObject:v];
        }
    } else {
        for (NSView *v in dragHiddenViews) [v setHidden:NO];
        [dragHiddenViews removeAllObjects];
        [controller layoutMainWindow];
    }
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    NSRect b = [self bounds];
    [LMRawColor(p.windowBg) setFill];
    NSRectFill(dirty);

    if (toolbarBottomY > 0 && !LMHeaderClass()) {
        [LMRawColor(p.headerBg) setFill];
        NSRectFill(NSMakeRect(toolbarStartX, 0, toolbarWidth, toolbarBottomY));
    }
    if (toolbarBottomY > 0) {
        [LMRawColor(p.border) setFill];
        CGFloat rx = LMHeaderClass() ? 0 : toolbarStartX;
        CGFloat rw = LMHeaderClass() ? NSWidth(b) : toolbarWidth;
        NSRectFill(NSMakeRect(rx, toolbarBottomY - LMStrokeRule, rw, LMStrokeRule));
    }
    if (showSearchIcon && !NSIsEmptyRect(searchIconRect)) {
        LMDrawIcon(LMIconSearch, searchIconRect, LMRawColor(p.mutedStrong), LMViewIsRTL(self));
    }
    if (footerTopY > 0 && footerTopY < NSHeight(b)) {
        [LMRawColor(p.headerBg) setFill];
        NSRectFill(NSMakeRect(0, footerTopY, NSWidth(b), NSHeight(b) - footerTopY));
        [LMRawColor(p.border) setFill];
        NSRectFill(NSMakeRect(0, footerTopY, NSWidth(b), LMStrokeRule));
    }

    if (dragHover) {
        NSRect r = NSInsetRect(b, LMSpace6, LMSizeHeader * 1.5);
        NSBezierPath *dropCard = [NSBezierPath bezierPathWithRoundedRect:r
            xRadius:LMRadiusWindow yRadius:LMRadiusWindow];
        [LMRawColor(p.accentSoft) setFill];
        [dropCard fill];
        [LMRawColor(p.accentBorder) setStroke];
        [dropCard setLineWidth:LMStrokeFocus];
        [dropCard stroke];
        CGFloat iconSide = 36.0;
        NSRect iconRect = NSMakeRect(NSMidX(r) - iconSide / 2.0, NSMidY(r) - iconSide - LMSpace1,
                                     iconSide, iconSide);
        LMDrawIcon(LMIconPackage, iconRect, LMRawColor(p.accentText), LMViewIsRTL(self));
        textLineAligned(dragHint, NSMakeRect(NSMinX(r) + LMSpace4, NSMidY(r) + LMSpace1,
            MAX(1, NSWidth(r) - 2 * LMSpace4), LMTypeHeadingHeight + LMSpace2),
            LMTypeHeadingSize, YES, LMRawColor(p.accentText), NSCenterTextAlignment);
    }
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
        [path hasPrefix:@"//"] || !packageFile(path)) return nil;
    return path;
}
- (NSDragOperation)draggingEntered:(id <NSDraggingInfo>)sender {
    if (![controller canNavigate] || [controller hasPackageWork]) return NSDragOperationNone;
    NSPasteboard *pb = [sender draggingPasteboard];
    // Wayland only delivers plain text after release. File offers are available at hover.
    BOOL textOnly = ![[pb types] containsObject:NSFilenamesPboardType] &&
        ![[pb types] containsObject:NSURLPboardType];
    NSString *path = textOnly ? nil : [self extractDebPathFromPasteboard:pb];
    if (!textOnly && !path) return NSDragOperationNone;
    NSString *name = path ? [path lastPathComponent] : @"a file";
    [self setDragHover:YES hint:[NSString stringWithFormat:@"Drop %@ to inspect", name]];
    return NSDragOperationCopy;
}
- (NSDragOperation)draggingUpdated:(id <NSDraggingInfo>)sender {
    return dragHover ? NSDragOperationCopy : NSDragOperationNone;
}
- (void)draggingExited:(id <NSDraggingInfo>)sender { [self setDragHover:NO hint:nil]; }
- (BOOL)prepareForDragOperation:(id <NSDraggingInfo>)sender { return YES; }
- (BOOL)performDragOperation:(id <NSDraggingInfo>)sender {
    NSString *path = [self extractDebPathFromPasteboard:[sender draggingPasteboard]];
    [self setDragHover:NO hint:nil];
    if ([path length]) {
        [controller inspectLocalDebPath:path];
        return YES;
    }
    return NO;
}
@end

@interface StoreWindow : LMDocumentWindow
@end
@implementation StoreWindow
- (void)sendEvent:(NSEvent *)event {
    if ([event type] == NSKeyDown && ![LMReview activeIn:self] && ![[self firstResponder] isKindOfClass:[LMChoiceMenu class]]) {
        id resp = [self firstResponder];
        BOOL composing = [resp respondsToSelector:@selector(hasMarkedText)] && [(NSTextView *)resp hasMarkedText];
        if (!composing) {
            NSString *chars = [event charactersIgnoringModifiers];
            unichar ch = [chars length] == 1 ? [chars characterAtIndex:0] : 0;
            if (ch == 0x1b) {
                [(StoreAppController *)[self delegate] navigateBack:self];
                return;
            }
            if (ch == NSF6FunctionKey) {
                [(StoreAppController *)[self delegate] performSelector:@selector(cycleRegionFocus:) withObject:event];
                return;
            }
        }
    }
    [super sendEvent:event];
}
@end

@interface StoreSearch : LMBarField
@end
@implementation StoreSearch
- (NSString *)accessibilityLabel { return @"Search for apps"; }
@end

static NSString *namesInWords(NSArray *names, NSUInteger limit, NSString *more);

@interface StoreAppController (QueuePrivate)
- (BOOL)isCatalogChange:(StoreTransactionPreview *)preview;
- (BOOL)canReviewPreview:(StoreTransactionPreview *)preview;
- (void)enqueuePackagePreview:(StoreTransactionPreview *)preview;
- (void)cancelPackageReview:(id)sender;
- (NSDictionary *)runningChangeFor:(StorePackage *)pkg;
- (void)showQueuedActions:(StorePackage *)pkg;
- (void)renderChangeQueue;
- (void)renderWaitingChanges;
- (void)skipWaitingChanges;
- (void)queueChangeCanceled;
- (void)refreshAfterQueue;
@end

@implementation StoreAppController
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [searchTimer invalidate];
    [txPulseTimer invalidate];
    [txPulseTimer release];
    [pageTransition setLayoutDelegate:nil];
    [pageTransition stop];
    [pageTransition release];
    [window setDelegate:nil]; [activityWindow setDelegate:nil];
    [window release]; [activityWindow release]; [lightboxWindow release];
    [workers release]; [requests release]; [inventory release]; [sourceErrors release];
    [sourceResults release]; [iconPaths release]; [iconBatch release]; [appIDs release]; [appNames release]; [sourceReview release];
    [matches release]; [remotes release]; [editions release]; [preferredSource release]; [selectedChannel release]; [sourceProgress release]; [issueEdition release];
    [lumenTheme release]; [backend release];
    [allPackages release]; [featuredPackages release]; [repositories release]; [packagesByName release];
    [firmwareDevices release]; [firmwareStatus release]; [firmwareError release];
    [searchQuery release]; [savedSelection release]; [catalogError release];
    [navigationBack release]; [navigationForward release]; [navigationPending release];
    [detailPackage release]; [detailScreenshots release]; [screenshotStatus release];
    [startupLocalDeb release]; [startupPackage release]; [startupView release];
    [kinds cancel]; [kinds release];
    [localPreview release]; [pending release]; [reviewPreview release];
    [planningPackage release]; [waitingChanges release]; [runningChanges release]; [changeResults release];
    [txStep release]; [txLockHolder release]; [txLiveOutput release]; [recoveryRecord release];
    [launchCommand release]; [outcome release]; [diagnostic release]; [checkpoint release];
    [listsRefreshed release]; [refreshOutcome release]; [meantQuery release]; [sourceProblems release]; [unfinished release];
    [storeRestoreStates() removeObjectForKey:[NSValue valueWithNonretainedObject:self]];
    [super dealloc];
}

- (void)setRestoreReceiptVisible:(BOOL)visible {
    NSMutableDictionary *st = storeRestoreStateFor(self, YES);
    BOOL prev = [[st objectForKey:@"visible"] boolValue];
    [st setObject:[NSNumber numberWithBool:visible] forKey:@"visible"];
    if (visible && ![st objectForKey:@"bar"] && surface) {
        StoreRestoreReceiptBar *bar = [[[StoreRestoreReceiptBar alloc]
            initWithFrame:NSZeroRect target:self action:@selector(openRestoreLumenStep:)] autorelease];
        [bar setHidden:YES];
        [surface addSubview:bar];
        [st setObject:bar forKey:@"bar"];
    }
    if (prev != visible) {
        [self layoutMainWindow];
        if (activityWindow && [activityWindow isVisible]) [self updateStatus];
    }
}

- (void)openRestoreLumenStep:(id)sender {
    (void)sender;
    NSArray *args = [StoreValidators systemRestoreLaunchArguments];
    if (![args count]) {
        if (getenv("LUMEN_STORE_TEST")) NSLog(@"Store: open-restore requested (binary absent)");
        return;
    }
    @try {
        [NSTask launchedTaskWithLaunchPath:[args firstObject]
                                 arguments:[args subarrayWithRange:NSMakeRange(1, [args count] - 1)]];
    } @catch (NSException *error) {
        (void)error;
    }
}

- (void)transition:(LMTransition *)change layoutAtProgress:(CGFloat)p {
    if (change == pageTransition) {
        pageProgress = p;
        if (page && ![pageScroll isHidden]) [self updatePage];
        if (form && ![form isHidden]) {
            NSRect f = [form frame];
            CGFloat settle = round((1.0 - MIN(1.0, MAX(0.0, p))) * LMSpace3);
            [[form documentView] setBoundsOrigin:NSMakePoint(0, -settle)];
            [form setNeedsDisplay:YES];
            (void)f;
        }
    }
}

- (void)triggerPageSettle {
    if (!pageTransition) return;
    if (![window isVisible] || LMReducedMotion()) {
        [pageTransition seek:1.0];
        pageProgress = 1.0;
        return;
    }
    [pageTransition seek:0.0];
    [pageTransition setExpanded:YES animated:YES];
}

- (void)cycleRegionFocus:(NSEvent *)event {
    if (![self canNavigate]) return;
    BOOL reverse = ([event modifierFlags] & NSShiftKeyMask) != 0;
    NSMutableArray *regions = [NSMutableArray array];
    if (![sidebar isHidden]) [regions addObject:navigation];
    if (![searchField isHidden]) [regions addObject:searchField];
    if (![form isHidden]) {
        NSTextField *firstField = [form fieldForKey:@"id"];
        if (firstField) [regions addObject:firstField];
    } else if (![pageScroll isHidden]) [regions addObject:page];
    else if (![listScroll isHidden]) [regions addObject:results];
    if (![regions count]) return;
    id resp = [window firstResponder];
    if ([resp isKindOfClass:[NSText class]] && [(NSText *)resp isFieldEditor]) resp = [(NSText *)resp delegate];
    NSUInteger idx = [regions indexOfObjectIdenticalTo:resp];
    NSUInteger next = idx == NSNotFound ? 0 : (idx + (reverse ? [regions count] - 1 : 1)) % [regions count];
    [window makeFirstResponder:[regions objectAtIndex:next]];
}

static NSString *StoreDecodeLocalPath(NSString *entry) {
    if (![entry isKindOfClass:[NSString class]] || ![entry length]) return nil;
    if ([entry rangeOfString:@"file://" options:NSCaseInsensitiveSearch | NSAnchoredSearch].location != NSNotFound) {
        NSURL *url = [NSURL URLWithString:entry];
        if ([url isFileURL]) {
            NSString *host = [url host];
            if ([host length] && [host caseInsensitiveCompare:@"localhost"] != NSOrderedSame) return nil;
            NSString *path = [url path];
            return [path isAbsolutePath] ? path : nil;
        }
        NSString *rest = [entry substringFromIndex:7];
        if ([rest rangeOfString:@"localhost/" options:NSCaseInsensitiveSearch | NSAnchoredSearch].location != NSNotFound) {
            rest = [rest substringFromIndex:9];
        } else if (![rest hasPrefix:@"/"]) {
            return nil;
        }
        NSString *decoded = [rest stringByReplacingPercentEscapesUsingEncoding:NSUTF8StringEncoding];
        return [decoded isAbsolutePath] ? decoded : nil;
    }
    if ([entry rangeOfString:@"://"].location != NSNotFound) return nil;
    if (![entry isAbsolutePath]) {
        NSString *caller = [[[NSProcessInfo processInfo] environment] objectForKey:@"LUMEN_CALLER_PWD"];
        NSString *base = [caller isAbsolutePath] ? caller : [[NSFileManager defaultManager] currentDirectoryPath];
        return [[base stringByAppendingPathComponent:entry] stringByStandardizingPath];
    }
    return entry;
}

- (void)parseLaunchArguments {
    NSArray *args = [[NSProcessInfo processInfo] arguments];
    NSMutableDictionary *asked = [NSMutableDictionary dictionary];
    BOOL literal = NO;
    for (NSUInteger i = 1; i < [args count]; i++) {
        NSString *a = [args objectAtIndex:i];
        if (!literal && [a isEqual:@"--"]) { literal = YES; continue; }
        if (!literal && ([a hasPrefix:@"-GS"] || [a hasPrefix:@"-NS"])) {
            if (i + 1 < [args count]) i++;
            continue;
        }
        // The shared opener asks for apps that open one kind of file.
        if (!literal && i + 1 < [args count] &&
            ([a isEqual:@"-OpensKind"] || [a isEqual:@"-KindName"] || [a isEqual:@"-ForFile"])) {
            [asked setObject:[args objectAtIndex:++i] forKey:a];
            continue;
        }
        if (!literal && [a isEqual:@"-LocalDeb"] && i + 1 < [args count]) {
            NSString *decoded = StoreDecodeLocalPath([args objectAtIndex:++i]);
            if ([decoded length]) {
                [startupLocalDeb release];
                startupLocalDeb = [decoded copy];
            }
        } else if (!literal && [a isEqual:@"-Package"] && i + 1 < [args count]) {
            [startupPackage release];
            startupPackage = [[args objectAtIndex:++i] copy];
        } else if (!literal && [a isEqual:@"-View"] && i + 1 < [args count]) {
            [startupView release];
            startupView = [[args objectAtIndex:++i] copy];
        } else if (literal || ![a hasPrefix:@"-"]) {
            NSString *decoded = StoreDecodeLocalPath(a);
            if ([decoded length] && packageFile(decoded)) {
                [startupLocalDeb release];
                startupLocalDeb = [decoded copy];
            }
        }
    }
    if ([asked objectForKey:@"-OpensKind"])
        kinds = [[StoreKinds alloc] initWithType:[asked objectForKey:@"-OpensKind"]
            name:[asked objectForKey:@"-KindName"] file:[asked objectForKey:@"-ForFile"] delegate:self];
}

- (void)loadLumenTheme {
    if ([NSStringFromClass([[GSTheme theme] class]) isEqualToString:@"LumenTheme"]) return;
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
    NSMenu *browse = LMUtilityMenu(@"Store", @"Browse", YES);
    NSMenu *edit = [[[NSApp mainMenu] itemAtIndex:1] submenu];
    [[edit addItemWithTitle:@"Find" action:@selector(focusSearch:) keyEquivalent:@"f"] setTarget:self];
    [[browse addItemWithTitle:@"Back" action:@selector(navigateBack:) keyEquivalent:@"["] setTarget:self];
    [[browse addItemWithTitle:@"Forward" action:@selector(navigateForward:) keyEquivalent:@"]"] setTarget:self];
    [[browse addItemWithTitle:@"Open a File…" action:@selector(openLocal:) keyEquivalent:@"o"] setTarget:self];
    [[browse addItemWithTitle:@"Reload" action:@selector(refreshCatalog:) keyEquivalent:@"r"] setTarget:self];
    [[browse addItemWithTitle:@"Check for Updates" action:@selector(checkForUpdates:) keyEquivalent:@"R"] setTarget:self];
    [[browse addItemWithTitle:@"Update System Software…" action:@selector(updateAll:) keyEquivalent:@"U"] setTarget:self];
    [[browse addItemWithTitle:@"Finish Installing" action:@selector(finishInstalling:) keyEquivalent:@"F"] setTarget:self];
    [browse addItem:[NSMenuItem separatorItem]];
    for (NSUInteger i = 0; i < categoryCount; i++) {
        StoreCategory cat = categories[i];
        NSString *eq = cat < 9 ? F(@"%d", cat + 1) : cat == StoreCategoryRepositories ? @"k" :
            cat == StoreCategoryUpdates ? @"0" : cat == StoreCategoryFirmware ? @"u" : @"";
        NSMenuItem *item = [browse addItemWithTitle:[StoreValidators titleForCategory:cat]
            action:@selector(menuCategory:) keyEquivalent:eq];
        [item setTag:cat]; [item setTarget:self];
    }
    [[[NSApp windowsMenu] addItemWithTitle:@"Activity" action:@selector(showActivity:) keyEquivalent:@""] setTarget:self];
    [[[NSApp windowsMenu] addItemWithTitle:@"Store" action:@selector(reopen:) keyEquivalent:@""] setTarget:self];
}
- (BOOL)validateMenuItem:(NSMenuItem *)item {
    if (sel_isEqual([item action], @selector(showActivity:)) || sel_isEqual([item action], @selector(reopen:))) return YES;
    if (![self canNavigate]) return NO;
    if (sel_isEqual([item action], @selector(navigateForward:))) return [self navigationAvailable:1];
    if (sel_isEqual([item action], @selector(refreshCatalog:))) return !job && !loading && !refreshing;
    if (sel_isEqual([item action], @selector(openLocal:))) return !job;
    if (sel_isEqual([item action], @selector(checkForUpdates:))) return [self canCheckForUpdates];
    if (sel_isEqual([item action], @selector(updateAll:))) return [self canUpdateAll];
    if (sel_isEqual([item action], @selector(finishInstalling:))) return [self canFinishInstalling];
    if (sel_isEqual([item action], @selector(menuCategory:))) [item setState:[item tag] == activeCategory && ![searchQuery length]];
    return YES;
}
- (void)menuCategory:(NSMenuItem *)sender { [self selectCategory:[sender tag]]; }
- (void)reopen:(id)sender {
    if ([window isMiniaturized]) [window deminiaturize:nil];
    [window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
}

- (void)buildForm {
    form = [[[LMForm alloc] initWithFrame:[surface bounds] title:@"Add an App Source"
        action:@"Continue…" resultExample:@"Check the key file and try again." delegate:self] autorelease];
    [surface addSubview:form];
    [form addField:@"id" label:@"Short name" required:YES value:@"" help:@"Your own name for it, in lowercase letters, numbers or hyphens."
        remedy:@"Enter a name of 2 to 48 characters."];
    LMInputField *address = (LMInputField *)[form addField:@"uri" label:@"Address" required:YES value:@"" help:@"From the publisher’s instructions, for example https://packages.example.org/debian"
        remedy:@"Enter an address that starts with https://."];
    [address setInputPurpose:LMInputURL hints:LMInputNoHints];
    [form addField:@"suite" label:@"Release" required:YES value:@"" help:@"The word after the address in the instructions, such as stable. Also called the suite."
        remedy:@"Enter the release, such as stable."];
    [form addField:@"components" label:@"Sections" required:YES value:@"main" help:@"Usually main. Separate several with spaces. Also called components."
        remedy:@"Enter at least one section, such as main."];
    [form addField:@"key" label:@"Key file" required:YES value:@"" help:@"A .gpg or .asc file from the publisher. It proves that downloads are genuine."
        remedy:@"Choose the publisher’s key file."];
    [form addAction:@"Choose Key File…" target:self selector:@selector(chooseKey:)];
    [form addAction:@"Cancel" target:self selector:@selector(navigateBack:)];
}
- (BOOL)form:(LMForm *)f acceptsValue:(NSString *)v forKey:(NSString *)key {
    if ([key isEqual:@"id"]) return [StoreValidators isValidRepoId:v];
    if ([key isEqual:@"uri"]) return [StoreValidators isValidRepoURI:v allowFile:[backend allowFileRepos]];
    if ([key isEqual:@"suite"]) return [StoreValidators isValidSuite:v];
    if ([key isEqual:@"components"]) return [StoreValidators isValidComponents:v normalizedCSV:NULL];
    return [v isAbsolutePath];
}
- (StoreAPTBackend *)newBackend { return [[StoreAPTBackend alloc] initWithDelegate:self]; }

- (void)startApplication {
    [self parseLaunchArguments];
    [self loadLumenTheme];
    [self installMainMenu];
    backend = [self newBackend];
    workers = [NSOperationQueue new];
    [workers setMaxConcurrentOperationCount:4];
    // gnustep-base 1.31.1 fills in what a method takes and returns the first time that is asked, with no lock,
    // and every method of one shape shares the answer. Operations that finished together on this queue asked for
    // it first at the same moment, and Store closed as it started. So one empty operation finishes alone first.
    NSOperation *first = [[NSOperation new] autorelease];
    [workers addOperation:first];
    [first waitUntilFinished];
    requests = [NSMutableDictionary new]; inventory = [NSMutableDictionary new];
    sourceErrors = [NSMutableDictionary new]; sourceResults = [NSMutableDictionary new];
    preferredSource = [[[NSUserDefaults standardUserDefaults] stringForKey:@"StorePreferredSource"] copy];
    searchQuery = [@"" copy];
    navigationBack = [NSMutableArray new]; navigationForward = [NSMutableArray new];
    pageProgress = 1.0;
    pageTransition = [[LMTransition alloc] initWithSpring:LMSpringSpatialDefault];
    [pageTransition seek:1.0];
    [pageTransition setLayoutDelegate:self];

    NSRect frame = NSMakeRect(0, 0, 1100, 760);
    window = [[StoreWindow alloc] initWithContentRect:frame styleMask:NSTitledWindowMask |
        NSClosableWindowMask | NSMiniaturizableWindowMask | NSResizableWindowMask backing:NSBackingStoreBuffered defer:NO];
    [window setReleasedWhenClosed:NO]; [window setDelegate:self];
    [window setContentMinSize:NSMakeSize(LMLayoutCompactMin, LMLayoutDetailMin)];
    [window setTitle:@"Lumen Store"];
    surface = [[[StoreSurfaceView alloc] initWithFrame:frame controller:self] autorelease];
    [window setContentView:surface];

    navigation = [[[StoreList alloc] initWithFrame:frame] autorelease];
    navigation->controller = self; navigation->sidebar = YES;
    sidebar = pane(surface, navigation);
    results = [[[StoreList alloc] initWithFrame:frame] autorelease];
    results->controller = self;
    listScroll = pane(surface, results);
    page = [[[StorePage alloc] initWithFrame:frame] autorelease];
    pageScroll = pane(surface, page);
    [self buildForm];

    searchField = [[[StoreSearch alloc] initWithFrame:NSZeroRect] autorelease];
    [searchField setSearchMode:YES];
    [surface addSubview:searchField];
    [searchField setDelegate:self]; [searchField setTarget:self]; [searchField setAction:@selector(searchSubmitted:)];
    [[searchField cell] setPlaceholderString:@"Search for apps"];
    [searchField setToolTip:@"Search for apps (Ctrl+F)"];

    back = barButton(surface, @"Browse", @"Browse", LMIconSidebarTrailing, YES, self, @selector(navigateBack:));
    clear = barButton(surface, @"Clear search", @"Clear", LMIconClose, YES, self, @selector(clearSearch:));
    reload = barButton(surface, @"Read this computer’s software lists again without going online (Ctrl+R)", @"Reload", LMIconRefresh, YES, self, @selector(refreshCatalog:));
    checkButton = barButton(surface, @"Download the latest software lists (Ctrl+Shift+R)", @"Check for Updates", LMIconUpdates, YES, self, @selector(checkForUpdates:));
    updateAllButton = barButton(surface, @"See what will be updated, then update (Ctrl+Shift+U)", @"Update System Software…", LMIconUpdates, NO, self, @selector(updateAll:));
    [updateAllButton setPrimary:YES];
    finishButton = barButton(surface, @"Finish the installation that was cut off (Ctrl+Shift+F)", @"Finish Installing", LMIconForward, NO, self, @selector(finishInstalling:));
    [finishButton setPrimary:YES];

    filter = [[[StoreSegments alloc] initWithFrame:NSMakeRect(0, 0, 240, LMSizeTarget)
        labels:[NSArray arrayWithObjects:@"All", @"Installed", @"Available", nil]
        target:self action:@selector(filterChanged:)] autorelease];
    [surface addSubview:filter];

    heading = LMFormLabel(surface, @"");
    subtitle = LMFormLabel(surface, @"");
    status = LMFormLabel(surface, @"");

    cancel = barButton(surface, @"Cancel current check", @"Cancel", -1, YES, self, @selector(stop:));
    activityButton = barButton(surface, @"Show Store Activity", @"Activity", -1, YES, self, @selector(showActivity:));

    progress = [[[LMProgress alloc] initWithFrame:NSZeroRect] autorelease];
    [surface addSubview:progress];
    if (LMHeaderClass()) [LMHeaderClass() attachTo:surface title:@"Store"];

    NSString *state = [[[NSProcessInfo processInfo] environment] objectForKey:@"XDG_STATE_HOME"];
    if (![state isAbsolutePath]) state = [NSHomeDirectory() stringByAppendingPathComponent:@".local/state"];
    NSString *path = [state stringByAppendingPathComponent:@"lumenstep/store/result.plist"];
    // Room for what Update All should leave installed: at most the size of a plan.
    // Update All keeps "name version" for each update it set out to install.
    // The limit keeps a damaged file from being read into memory at launch,
    // and leaves room for more updates than Debian has packages.
    checkpoint = [[LMCheckpoint alloc] initWithPath:path byteLimit:8 * 1024 * 1024];
    NSDictionary *record = [NSPropertyListSerialization propertyListWithData:[NSData dataWithContentsOfFile:path]
        options:NSPropertyListImmutable format:NULL error:NULL];
    if ([record isKindOfClass:[NSDictionary class]] && [[record objectForKey:@"issue"] isKindOfClass:[NSString class]]) {
        recoveryRecord = [record retain];
        outcome = [[record objectForKey:@"issue"] copy];
        failed = needsReload = YES;
    }

    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:self selector:@selector(appearanceChanged:) name:LMAppearanceDidChangeNotification object:nil];
    [center addObserver:self selector:@selector(appearanceChanged:) name:GSThemeDidActivateNotification object:nil];
    [center addObserver:self selector:@selector(appearanceChanged:) name:NSSystemColorsDidChangeNotification object:nil];
    [center addObserver:self selector:@selector(windowFocusChanged:) name:NSWindowDidBecomeKeyNotification object:window];
    [center addObserver:self selector:@selector(windowFocusChanged:) name:NSWindowDidResignKeyNotification object:window];

    [self appearanceChanged:nil];
    [[LMLifetime shared] handleTerminationOnMainThread];
    [(LMDocumentWindow *)window restoreUtilityGeometry:nil];
    [window center]; [window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    for (NSUInteger i = 0; i < categoryCount; i++) {
        StoreCategory cat = categories[i];
        if (startupView && ([startupView caseInsensitiveCompare:[StoreValidators nameForCategory:cat]] == NSOrderedSame ||
            [startupView caseInsensitiveCompare:[StoreValidators titleForCategory:cat]] == NSOrderedSame)) activeCategory = cat;
    }
    if ([[startupView lowercaseString] isEqual:@"localdeb"]) activeCategory = StoreCategoryLocalDeb;
    if (kinds) activeCategory = StoreCategoryOpens;
    [self selectCategory:activeCategory];
    if (activeCategory == StoreCategoryDiscover && ![startupLocalDeb length] &&
        ![searchField isHiddenOrHasHiddenAncestor] && [searchField isEnabled])
        [window makeFirstResponder:searchField];
    [kinds load];
    [self refreshCatalog:nil];
    [self readSources:NO];
    [self refreshFirmware:nil];
    if ([startupLocalDeb length]) [self inspectLocalDebPath:startupLocalDeb];
}

- (void)windowFocusChanged:(NSNotification *)note {
    [navigation setNeedsDisplay:YES];
    [results setNeedsDisplay:YES];
}

- (void)refreshLightboxAppearance {
    if (!lightboxWindow) return;
    LMPalette p = LMPaletteCurrent();
    [lightboxCaption setFont:LMFont(LMTypeActionSize * MIN(1.25, scale), YES)];
    [lightboxCaption setTextColor:LMRawColor(p.ink)];
    [lightboxMeta setFont:LMFont(LMTypeCaptionSize * MIN(1.25, scale), NO)];
    [lightboxMeta setTextColor:LMRawColor(p.muted)];
    [lightboxPrevButton setFont:LMFont(LMTypeActionSize, NO)];
    [lightboxNextButton setFont:LMFont(LMTypeActionSize, NO)];
    [lightboxCloseButton setFont:LMFont(LMTypeActionSize, NO)];
    [lightboxPrevButton configure:@"Previous screenshot" label:@"Previous" selected:NO palette:p];
    [lightboxNextButton configure:@"Next screenshot" label:@"Next" selected:NO palette:p];
    [lightboxCloseButton configure:@"Close screenshot" label:@"Close" selected:NO palette:p];
    [lightboxSurface setNeedsDisplay:YES];
}

- (void)appearanceChanged:(NSNotification *)note {
    LMAppearanceRefresh();
    LMPalette p = LMPaletteCurrent();
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    scale = MIN(2, MAX(1, [ud doubleForKey:@"LumenTextScale"]));
    touch = [ud boolForKey:@"LumenTouch"];
    rtl = LMViewIsRTL(surface);
    results->scale = navigation->scale = scale;

    for (LMBarButton *b in [NSArray arrayWithObjects:back, clear, reload, checkButton, cancel, activityButton, nil]) {
        [b setFont:LMFont(LMTypeActionSize * scale, NO)];
        [b configure:[b command] label:[b title] selected:NO palette:p];
    }
    [filter setSegmentFont:LMFont(LMTypeActionSize * scale, NO)];
    [filter setNeedsDisplay:YES];

    [searchField setFont:LMFont(LMTypeLabelSize * scale, NO)];
    [searchField setTextColor:LMRawColor(p.ink)];
    [searchField setBackgroundColor:LMRawColor(p.controlBg)];
    LMSyncTextFieldEditor(searchField);

    [heading setFont:LMFont(LMTypeTitleSize * scale, YES)];
    [heading setTextColor:LMRawColor(p.ink)];
    [heading setAlignment:rtl ? NSRightTextAlignment : NSLeftTextAlignment];
    [subtitle setFont:LMFont(LMTypeLabelSize * scale, NO)];
    [subtitle setTextColor:LMRawColor(p.muted)];
    [subtitle setAlignment:[heading alignment]];
    [status setFont:LMFont(LMTypeCaptionSize * scale, NO)];
    [status setAlignment:[heading alignment]];

    for (LMScrollView *s in [NSArray arrayWithObjects:sidebar, listScroll, pageScroll, activityScroll, nil]) {
        [s setScrollTextScale:scale];
        [s setBackgroundColor:s == sidebar ? LMRawColor(p.sidebarBg) :
            s == listScroll ? LMRawColor(p.windowBg) : LMRawColor(p.canvas)];
    }
    [navigation setNeedsDisplay:YES];
    [results setNeedsDisplay:YES];
    [page setNeedsDisplay:YES];
    [activityPage setNeedsDisplay:YES];
    [form setTextScale:scale touch:touch];
    [[LMReview activeIn:window] setTextScale:scale touch:touch rightToLeft:rtl];
    [self refreshLightboxAppearance];
    [surface setNeedsDisplay:YES];
    [self layoutMainWindow];
}

- (BOOL)canNavigate { return ![LMReview activeIn:window] && !planningPackage && (!job || [self hasPackageWork]); }
- (BOOL)showPage {
    return detailPackage || [self needsSourceSetup] || (![searchQuery length] &&
        (activeCategory == StoreCategoryRepositories || activeCategory == StoreCategoryLocalDeb ||
         activeCategory == StoreCategoryFirmware || activeCategory == StoreCategoryOpens));
}
- (BOOL)isCatalogOrSearchBusy {
    return (!catalogLoaded && ![catalogError length]) || loading || searchTimer != nil ||
        (refreshing && [self catalogMissing]);
}
- (NSString *)emptyCatalogHeading {
    if (!catalogLoaded && ![catalogError length]) return @"Getting the list of apps…";
    if (loading) return @"Reading the list of apps…";
    if ([self sourceHint]) return [self sourceHint];
    if (searchTimer != nil) return @"Searching…";
    if ([catalogError length]) return @"Store can’t show apps right now";
    if ([self missingCatalogHeading]) return [self missingCatalogHeading];
    if ([searchQuery length]) return @"Nothing found";
    // No update can be planned around a package that is half-way, so none is known.
    if (activeCategory == StoreCategoryUpdates && unfinished) return @"Finish the installation first";
    if (activeCategory == StoreCategoryUpdates) return @"No updates listed";
    return @"Nothing here";
}
- (NSString *)emptyCatalogDetail {
    if ((!catalogLoaded && ![catalogError length]) || loading)
        return @"This can take a moment.";
    if ([self sourceHint]) return activeCategory == StoreCategoryFlatpak && ![remotes count] ?
        @"Open App Sources to add Flathub or another source." : @"";
    if (searchTimer != nil) return @"";
    if ([catalogError length]) return @"Choose Reload to try again. Activity has the details.";
    if ([self missingCatalogHeading]) return [self missingCatalogDetail];
    // Without Flathub, many well-known apps are not there to be found.
    if ([searchQuery length]) return [appProviders() containsObject:@"flatpak"] && ![remotes count]
        ? @"Add Flathub in App Sources to find more apps."
        : @"It may have another name here.";
    if (activeCategory == StoreCategoryUpdates && unfinished) return @"Updates are shown here once it is finished.";
    if (activeCategory == StoreCategoryUpdates) return getenv("LUMEN_STORE_PREVIEW")
        ? @"The preview does not look for newer versions." : @"Choose Check for Updates to look for newer versions.";
    return @"Choose another section, or show All.";
}

- (void)sidebarShowPage:(LMPane)destination { showNavigation = destination == LMNavigation; }
- (void)layoutMainWindow {
    if (arranging || !activityButton) return;
    arranging = YES;
    LMPalette p = LMPaletteCurrent();
    rtl = LMViewIsRTL(surface);
    NSRect bounds = [surface bounds];
    CGFloat w = NSWidth(bounds), h = NSHeight(bounds);
    CGFloat inset = LMPageInset(w);
    BOOL hasDesktopHeader = LMHeaderClass() != Nil;
    CGFloat header = hasDesktopHeader ? LMSizeHeader : 0;
    CGFloat buttonH = controlHeight(scale);
    CGFloat foot = h - buttonH - LMSpace6;

    // Determine whether the search & navigation strip integrates into the 48-unit
    // unified LumenHeader while respecting LMHeaderLeadingInset() (48) and the
    // 164-unit trailing controls + drag reservation (LMHeaderControlsInset() + LMSizeDragMin).
    CGFloat trailingHeaderReserve = LMHeaderControlsInset() + LMSizeDragMin; // 164
    CGFloat preliminaryNavW = (w >= ceil(LMLayoutNavigationMin * scale) + LMLayoutDetailMin)
        ? LMPreferredWidth(LMSidebarPreferences(surface).navigationWidth, LMLayoutNavigationInitial, ceil(LMLayoutNavigationMin * scale), LMLayoutNavigationMax) : 0;
    CGFloat integratedLead = MAX(preliminaryNavW + inset, LMHeaderLeadingInset() + 72);
    CGFloat integratedSpan = (w - trailingHeaderReserve) - integratedLead;
    integratedHeader = hasDesktopHeader && (buttonH <= LMSizeHeader - LMSpace2) && (integratedSpan >= 260 * scale);

    CGFloat workTop = integratedHeader ? LMSizeHeader : header;
    NSRect work = NSMakeRect(0, workTop, w, MAX(1, foot - workTop));
    LMColumnOptions options = {
        .hasNavigation = YES,
        .rtl = rtl,
        .page = showNavigation ? LMNavigation : LMDetail,
        .navigationMin = ceil(LMLayoutNavigationMin * scale)
    };
    LMLayout layout = LMSidebarColumns(surface,self,@selector(layoutMainWindow),work,options);
    CGFloat paneEnd = hasDesktopHeader ? LMSidebarHeaderButtons(surface,@"Store",@"Sidebar",nil) : 0;
    BOOL compact = NSIsEmptyRect(layout.navigation) || NSIsEmptyRect(layout.detail);
    if (!compact) showNavigation = NO;
    BOOL navOnly = NSIsEmptyRect(layout.detail);
    BOOL showPage = [self showPage], list = !showPage && !editingRepo;
    BOOL focusPage = showPage && [window firstResponder] == results;
    BOOL focusResults = list && [window firstResponder] == page;
    BOOL leavingNavigation = NSIsEmptyRect(layout.navigation) && [window firstResponder] == navigation;
    [sidebar setHidden:NSIsEmptyRect(layout.navigation)];
    if (![sidebar isHidden]) {
        [sidebar setFrame:layout.navigation];
        [navigation fit:[sidebar contentSize]];
    }

    CGFloat detailX = NSMinX(layout.detail);
    CGFloat detailW = NSWidth(layout.detail);
    NSRect detailBand = NSMakeRect(detailX, 0, detailW, h);
    surface->toolbarStartX = detailX;
    surface->toolbarWidth = detailW;
    CGFloat x = detailX + inset;
    CGFloat width = MAX(1, detailW - 2 * inset);
    CGFloat y = integratedHeader ? floor((LMSizeHeader - buttonH) / 2.0) : (header + LMSpace3);
    if (integratedHeader) {
        CGFloat minLead = compact ? (LMHeaderLeadingInset() + 68) : inset;
        minLead = MAX(minLead, paneEnd - (w - detailW));
        x = detailX + minLead;
        width = MAX(1, detailW - minLead - trailingHeaderReserve);
    }

    BOOL goBack = detailPackage || editingRepo || [searchQuery length] || [self navigationAvailable:-1];
    BOOL showBack = compact || goBack;
    BOOL narrow = width < LMLayoutInspectorOverlayMin * scale;
    NSString *backLabel = goBack ? @"Back" : @"Browse";
    [back setIcon:goBack ? LMIconBack : LMIconSidebarTrailing];
    [back configure:goBack ? @"Back" : @"Browse sections" label:backLabel selected:NO palette:p];
    [back setHidden:navOnly || !showBack];
    CGFloat backW = MIN(width, barButtonWidth(backLabel, [back icon], scale, LMSpace3));
    [back setFrame:LMLogicalRect(detailBand, NSMakeRect(x, y, backW, buttonH), rtl)];
    CGFloat left = showBack ? (x + backW + LMSpace2) : x;

    BOOL searching = [searchQuery length] > 0;
    [clear setHidden:navOnly || !searching || narrow];
    [reload setHidden:navOnly || narrow];
    CGFloat reloadW = barButtonWidth(@"Reload", LMIconRefresh, scale, LMSpace3);
    CGFloat clearW = barButtonWidth(@"Clear", LMIconClose, scale, LMSpace3);
    [reload setFrame:LMLogicalRect(detailBand, NSMakeRect(x + width - reloadW, y, reloadW, buttonH), rtl)];
    [clear setFrame:LMLogicalRect(detailBand, NSMakeRect(x + width - reloadW - LMSpace2 - clearW, y, clearW, buttonH), rtl)];

    BOOL hideSearch = navOnly || editingRepo || (showPage && narrow);
    [searchField setHidden:hideSearch];
    CGFloat rightEdge = narrow ? (x + width) : (x + width - reloadW - LMSpace2 - (searching ? clearW + LMSpace2 : 0));
    surface->showSearchIcon = NO;
    surface->searchIconRect = NSZeroRect;
    CGFloat availSearchW = MAX(1, rightEdge - left);
    CGFloat searchW = integratedHeader ? MIN(ceil(440 * scale), availSearchW) : MIN(ceil(540 * scale), availSearchW);
    [searchField setFrame:LMLogicalRect(detailBand,
        NSMakeRect(left, y, searchW, buttonH), rtl)];

    BOOL canNav = [self canNavigate];
    NSString *placeholder = activeCategory == StoreCategorySnap ? @"Search the Snap Store" :
        activeCategory == StoreCategoryFlatpak ? @"Search Flatpak apps" :
        activeCategory == StoreCategoryAPT ? @"Search system software" : @"Search for apps";
    if (![[[searchField cell] placeholderString] isEqual:placeholder]) [[searchField cell] setPlaceholderString:placeholder];
    [searchField setEnabled:canNav];
    [back setEnabled:canNav];
    [clear setEnabled:canNav];
    [reload setEnabled:!job && !loading && !refreshing && canNav];

    if (integratedHeader) {
        surface->toolbarBottomY = LMSizeHeader;
        y = LMSizeHeader + LMSpace3;
        x = detailX + inset;
        width = MAX(1, detailW - 2 * inset);
    } else {
        y += buttonH + LMSpace3;
        surface->toolbarBottomY = hasDesktopHeader ? LMSizeHeader : y;
        if (!hasDesktopHeader) y += LMSpace3;
    }

    // Where there is nothing to filter yet, or in Updates, the same place holds Check for Updates.
    BOOL showCheck = list && !navOnly && [self showsCheckButton];
    BOOL showFilter = list && !navOnly && !showCheck && (searching || activeCategory < StoreCategoryInstalled || (activeCategory >= StoreCategoryAPT && activeCategory <= StoreCategoryFlatpak));
    // Update All sits after Check for Updates, as Update All Firmware does on its page.
    // While an installation is unfinished, Finish Installing has that place.
    BOOL showFinish = list && !navOnly && [self showsFinishOffer];
    BOOL showAll = list && !navOnly && [self showsUpdateAllButton];
    LMBarButton *allButton = showFinish ? finishButton : updateAllButton;
    [checkButton setHidden:!showCheck];
    [checkButton setEnabled:[self canCheckForUpdates]];
    [updateAllButton setHidden:!showAll];
    [updateAllButton setEnabled:[self canUpdateAll]];
    [finishButton setHidden:!showFinish];
    [finishButton setEnabled:[self canFinishInstalling]];
    showAll |= showFinish;
    [filter setHidden:!showFilter];
    [filter setEnabled:canNav];
    [heading setHidden:navOnly || !list];
    [subtitle setHidden:navOnly || !list];
    if (list && !navOnly) {
        CGFloat checkW = showCheck ? barButtonWidth([checkButton title], [checkButton icon], scale, LMSpace3) : 0;
        CGFloat allW = showAll ? barButtonWidth([allButton title], [allButton icon], scale, LMSpace3) : 0;
        CGFloat gap = showCheck && showAll ? LMSpace2 : 0;
        BOOL wrapAll = gap > 0 && checkW + gap + allW > width;
        CGFloat fw = MIN(width, !(showCheck || showAll) ? ceil(248 * scale) :
            wrapAll ? MAX(checkW, allW) : checkW + gap + allW);
        BOOL trailing = showFilter || showCheck || showAll;
        BOOL stack = trailing && (wrapAll || width - fw < LMLayoutListMin * scale);
        CGFloat labelW = trailing && !stack ? (width - fw - LMSpace2) : width;
        NSString *title = searching ? @"Search results" : [StoreValidators titleForCategory:activeCategory];
        BOOL shortWindow = foot - y < LMSizeMessageRow * 3 * scale;
        [heading setFont:LMFont((shortWindow ? LMTypeHeadingSize : LMTypeTitleSize) * scale, YES)];
        [heading setStringValue:shortWindow ? LMFit(title, MAX(1, labelW - LMSpace2),
            [NSDictionary dictionaryWithObject:[heading font] forKey:NSFontAttributeName]) : title];

        NSString *hint = nil;
        if ([self sourceHint]) {
            hint = [self sourceHint];
        } else if (!catalogLoaded) {
            hint = catalogError ? @"Store can’t show apps right now." : @"Reading the list of apps…";
        } else if (loading && !results->grid.count) {
            hint = @"Reading the list of apps…";
        } else if ([self showsFinishOffer]) {
            hint = kUnfinishedOffer;
        } else if ([self listsHint]) {
            hint = [self listsHint];
        } else if (searchTimer != nil && !results->grid.count) {
            hint = @"Searching…";
        } else if (searching && !results->grid.count) {
            hint = @"Check the spelling, or try a shorter word.";
        } else if (activeCategory == StoreCategoryUpdates && !results->grid.count && !searching) {
            hint = @"Everything is up to date.";
        } else if (!searching && activeCategory == StoreCategoryDiscover && ![filter selectedIndex]) {
            hint = @"Apps to try from your software sources";
        } else if (activeCategory == StoreCategoryUpdates && !searching) {
            hint = results->grid.count == 1 ? @"1 update is ready" : F(@"%@ updates are ready", N(results->grid.count));
        } else {
            hint = [self countHint];
            if (searching && [meantQuery length]) hint = F(@"Results for “%@” · %@", meantQuery, hint);
        }
        [subtitle setStringValue:hint];
        CGFloat start = y;
        NSRect headingRect = LMLogicalRect(detailBand, NSMakeRect(x, y, labelW, 1), rtl);
        y = LMPlaceLabel(heading, headingRect.origin.x, y, labelW,
                         (shortWindow ? LMTypeHeadingHeight : LMTypeTitleHeight) * scale, nil);
        [subtitle setHidden:shortWindow && results->grid.count];
        if (![subtitle isHidden]) {
            NSRect subRect = LMLogicalRect(detailBand, NSMakeRect(x, y, labelW, 1), rtl);
            y = LMPlaceLabel(subtitle, subRect.origin.x, y, labelW, LMTypeLabelHeight * scale, nil);
        }
        y += LMSpace3;
        NSRect filterLocal = NSMakeRect(stack ? x : (x + width - fw), stack ? y : (start + LMSpace2), fw, buttonH);
        if (showCheck || showAll) {
            NSRect checkLocal = filterLocal, allLocal = filterLocal;
            checkLocal.size.width = MIN(width, checkW);
            allLocal.size.width = MIN(width, allW);
            if (wrapAll) allLocal.origin.y += buttonH + LMSpace2;
            else allLocal.origin.x += checkW + gap;
            if (showCheck) [checkButton setFrame:LMLogicalRect(detailBand, checkLocal, rtl)];
            if (showAll) [allButton setFrame:LMLogicalRect(detailBand, allLocal, rtl)];
        } else [filter setFrame:LMLogicalRect(detailBand, filterLocal, rtl)];
        if (stack) y += (wrapAll ? 2 : 1) * (buttonH + LMSpace2);
    }

    NSRect body = NSMakeRect(NSMinX(layout.detail), y, NSWidth(layout.detail), MAX(1, foot - y));
    StoreRestoreReceiptBar *receiptBar = storeRestoreBarFor(self);
    BOOL showReceiptBar = !navOnly && list && storeRestoreVisible(self) && receiptBar != nil;
    if (receiptBar) [receiptBar setHidden:!showReceiptBar];
    if (showReceiptBar) {
        CGFloat margin = LMPageInset(NSWidth(body));
        CGFloat barW = MAX(80.0, NSWidth(body) - margin * 2);
        CGFloat barH = [receiptBar preferredHeightForWidth:barW scale:scale];
        [receiptBar setFrame:NSMakeRect(NSMinX(body) + margin, NSMinY(body), barW, barH)];
        [receiptBar layoutForScale:scale rtl:rtl];
        [[receiptBar openButton] setEnabled:[StoreValidators hasSystemRestore]];
        body.origin.y += barH + LMSpace2;
        body.size.height = MAX(1, body.size.height - barH - LMSpace2);
    }
    [form setHidden:navOnly || !editingRepo];
    [listScroll setHidden:navOnly || !list];
    [pageScroll setHidden:navOnly || !showPage || editingRepo];
    if (![form isHidden]) [form setFrame:body];
    if (![listScroll isHidden]) { [listScroll setFrame:body]; [results fit:[listScroll contentSize]]; }
    if (![pageScroll isHidden]) { [pageScroll setFrame:body]; [self updatePage]; }

    if (navOnly && [self canNavigate]) [window makeFirstResponder:navigation];
    if (leavingNavigation) [window makeFirstResponder:back];
    if (!navOnly && focusPage) [window makeFirstResponder:page];
    if (!navOnly && focusResults) [window makeFirstResponder:results];
    surface->footerTopY = foot;
    CGFloat aw = MAX(ceil(80 * scale), barButtonWidth(@"Activity", -1, scale, LMSpace3));
    NSRect actLocal = NSMakeRect(w - inset - aw, foot + LMSpace3, aw, buttonH);
    [activityButton setFrame:LMLogicalRect(bounds, actLocal, rtl)];
    CGFloat cx = NSMinX(actLocal) - LMSpace2 - aw;
    NSRect cancelLocal = NSMakeRect(cx, foot + LMSpace3, aw, buttonH);
    [cancel setFrame:LMLogicalRect(bounds, cancelLocal, rtl)];
    CGFloat statusW = MAX(1, ([job canStop] ? cx : NSMinX(actLocal)) - LMSpace2 - inset);
    [status setFrame:LMLogicalRect(bounds, NSMakeRect(inset, foot + LMSpace3, statusW, buttonH), rtl)];
    [progress setFrame:NSMakeRect(inset, foot + 1, MAX(1, w - 2 * inset), LMSizeProgressHeight)];

    if (!editingRepo && ![LMReview activeIn:window]) {
        NSView *prior = nil, *first = nil;
        NSView *filterStop = ![filter isHidden] ? [filter selectedButton] : nil;
        NSArray *candidates = [NSArray arrayWithObjects:
            navigation, back, searchField, clear, reload, checkButton, updateAllButton, finishButton,
            filterStop ?: (NSView *)[NSNull null],
            (receiptBar && ![receiptBar isHidden]) ? (NSView *)[receiptBar openButton] : (NSView *)[NSNull null],
            results, activityButton, cancel, nil];
        for (id item in candidates) {
            if (item == [NSNull null]) continue;
            NSView *v = (NSView *)item;
            if ([v isHiddenOrHasHiddenAncestor]) continue;
            if (!first) first = v;
            [prior setNextKeyView:v];
            prior = v;
        }
        [prior setNextKeyView:first];
    }
    [self updateStatus];
    [surface setNeedsDisplay:YES];
    arranging = NO;
}
- (void)windowDidResize:(NSNotification *)note {
    if ([note object] == lightboxWindow) {
        [self layoutLightbox];
        return;
    }
    if (activityWindow && [note object] == activityWindow) {
        [self layoutActivity];
        [self updateStatus];
        return;
    }
    if ([note object] != window) return;
    if ([pageTransition isRunning]) {
        [pageTransition stop];
        pageProgress = 1.0;
    }
    [self layoutMainWindow];
}

- (NSString *)snapNoticeForPackage:(StorePackage *)pkg {
    if (pkg == detailPackage && ![pkg isInstalled] && ![pkg localDebPath]) {
        for (StorePackage *other in editions) {
            if ([other isInstalled] && [[other provider] isEqual:@"snap"])
                return F(@"%@ is already installed from the Snap Store. You don’t need this copy too.", [pkg displayName]);
        }
    }
    return F(@"%@ comes from the Snap Store, for everyone on this computer. It downloads separately.", [pkg displayName]);
}

- (void)updatePage {
    CGFloat settle = [pageTransition isRunning]
        ? round((1.0 - MIN(1.0, MAX(0.0, pageProgress))) * LMSpace4) : 0.0;
    [page begin:self scale:scale settle:settle rtl:rtl];
    BOOL enabled = !job && [self canNavigate] && !loading && !refreshing && !needsReload && !catalogError;
    if (detailPackage) {
        StorePackage *pkg = detailPackage;
        BOOL local = [[pkg localDebPath] length] > 0;
        BOOL blocked = ![pkg edition] && [self blockedByUnfinished:local];
        [page packageHeader:pkg local:local];
        if (!local) enabled = [self canQueuePackage:pkg];
        [self renderFinishOffer:blocked];
        if (local) {
            [page line:@"path" text:F(@"%@, in %@", [[pkg localDebPath] lastPathComponent],
                [[[pkg localDebPath] stringByDeletingLastPathComponent] lastPathComponent])];
            [page line:@"trust" text:@"Only install files from people and websites you trust. An app from a file can change anything on this computer, and may not get updates."];
            if (![localPreview isOk]) [page line:@"error" text:[localPreview errorMessage]];
            [page beginActions];
            if ([localPreview isOk]) {
                [[page action:@"Install…" selector:@selector(change:) key:@"install-deb"
                         icon:LMIconDown primary:!blocked] setEnabled:enabled && !blocked];
            }
            [page action:@"Choose Another File…" selector:@selector(openLocal:) key:@"local"
                    icon:LMIconFolder primary:NO];
            [page endActions];
            [self renderLiveTransactionOnPage];
        } else {
            BOOL switchChannel = selectedChannel && ![selectedChannel isEqual:[[pkg edition] objectForKey:@"channel"]];
            BOOL canUpgradeOrInstall = ![pkg isInstalled] || [pkg isUpgradable] || switchChannel;
            [page beginActions];
            if ([pkg isInstalled] && [kinds file] && [kinds appForPackage:[pkg name]]) {
                [page action:F(StoreText(@"opens.open"), [kinds fileName]) selector:@selector(openKindFile:)
                         key:@"open-file" icon:LMIconForward primary:!canUpgradeOrInstall];
            } else if (launchCommand) {
                [page action:@"Open" selector:@selector(launch:) key:@"launch"
                        icon:LMIconForward primary:!canUpgradeOrInstall];
            }
            if (planningPackage) {
                [page action:@"Cancel Check" selector:@selector(cancelPackageReview:) key:@"cancel-check"
                          icon:LMIconClose primary:NO];
            } else if ([self queuedLabelFor:pkg]) {
                [self showQueuedActions:pkg];
            } else if (canUpgradeOrInstall) {
                [[page action:[pkg isInstalled] ? (switchChannel ? @"Change Release…" : @"Update…") : @"Install…"
                     selector:@selector(change:) key:@"change"
                         icon:[pkg isInstalled] ? LMIconUpdates : LMIconDown
                      primary:!blocked] setEnabled:enabled && !blocked];
            }
            if (!planningPackage && ![self queuedLabelFor:pkg] && [pkg isInstalled]) {
                [[page action:@"Remove…" selector:@selector(remove:) key:@"remove"
                         icon:LMIconTrash primary:NO] setEnabled:enabled && !blocked];
            }
            [page endActions];
            [self renderLiveTransactionOnPage];
        }
        if (storeRestoreVisible(self)) {
            [page line:@"restore-receipt" text:@"Saved copy created before update"];
            [page beginActions];
            [[page action:@"Open Restore LumenStep…" selector:@selector(openRestoreLumenStep:)
                     key:@"restore-open" icon:LMIconForward primary:NO]
                setEnabled:[StoreValidators hasSystemRestore]];
            [page endActions];
        }
        [page line:@"review-error" text:[sourceErrors objectForKey:F(@"review.%@", [pkg name])]];
        if ([issueEdition isEqual:[pkg name]] && failed && [outcome length] && !job)
            [page line:@"app-error" text:outcome];
        if ([pkg installsSnap])
            [page line:@"snap-bridge" text:[pkg isInstalled] ?
                @"Removing this may leave the app itself installed. Look for it in Installed." :
                [self snapNoticeForPackage:pkg]];
        if (!local) [self showEditions];
        NSString *about = [pkg fullDescription];
        if (!local && [pkg isPackageGroup] && [about isEqual:[pkg summary]])
            about = [pkg installsSnap] ? nil : [pkg cardSummary];
        if ([about length]) {
            [page section:@"About"];
            [page line:@"description" text:about];
        }
        if ([pkg edition]) {
            if ([detailScreenshots count]) [page gallery:detailScreenshots];
            else if (screenshotsFetching && screenshotProgressVisible)
                [page loadingLine:@"details" text:@"Getting app details…" label:@"Getting app details" active:YES];
            if ([screenshotStatus length]) [page line:@"source-note" text:screenshotStatus];
            [page line:@"identifier" text:[[pkg version] length] ? F(@"%@  ·  %@  ·  Version %@", [pkg sourceTitle], [pkg packageID], [pkg version])
                : F(@"%@  ·  %@", [pkg sourceTitle], [pkg packageID])];
            [page end];
            return;
        }
        if (!local && ([detailScreenshots count] || screenshotsFetching)) {
            [page section:@"Screenshots"];
            if ([detailScreenshots count]) {
                [page gallery:detailScreenshots];
            } else {
                [page loadingLine:@"screenshots"
                             text:screenshotStatus ?: @"Looking for screenshots…"
                            label:@"Fetching screenshots"
                           active:screenshotsFetching && screenshotProgressVisible];
            }
        }
        [page section:@"Information"];
        if (![pkg isPackageGroup]) {
            if ([pkg downloadSizeBytes]) [page line:@"download" text:F(@"Download   %.1f MB", [pkg downloadSizeBytes] / 1e6)];
            if ([pkg installedSizeKB] > 0) [page line:@"size" text:F(@"Space on this computer   %@", [pkg formattedInstalledSize])];
        }
        [page line:@"homepage" text:[pkg homepage]];
        [[page action:showTechnical ? @"Hide Details" : @"Show Details" selector:@selector(togglePackageDetails:)
                  key:@"show-deps" icon:-1 primary:NO] setEnabled:[self canNavigate]];
        if (showTechnical) {
            NSString *kept = [[pkg installedVersion] length] && ![[pkg installedVersion] isEqual:[pkg version]]
                ? F(@"\nInstalled version   %@", [pkg installedVersion]) : @"";
            [page line:@"package" text:F(@"Package   %@\nVersion   %@%@\nMade for   %@", [pkg name], [pkg version], kept, [pkg architecture])];
            [page line:@"maintainer" text:[[pkg maintainer] length] ? F(@"Looked after by   %@", [pkg maintainer]) : nil];
            if ([[pkg depends] length]) [page line:@"depends" text:F(@"Needs   %@", [pkg depends])];
        }
        if (local && showTechnical) {
            [page line:@"fullpath" text:[pkg localDebPath]];
            [page section:@"What would change"];
            [page codeBlock:@"apt" text:[localPreview rawOutput]];
            [page section:@"What is inside · first 30 files"];
            [page codeBlock:@"contents" text:[pkg debContents]];
        }
    } else if ([self needsSourceSetup]) {
        [self showSourceSetup];
    } else if (activeCategory == StoreCategoryRepositories) {
        [page line:@"title" text:@"App Sources"];
        [page line:@"meta" text:@"The places Store gets apps from. Most people never need to change these."];
        [self showSourceProblems];
        [[page action:@"Add Another Source…" selector:@selector(addSource:) key:@"add"
                 icon:LMIconPlus primary:NO] setEnabled:!job && !loading && [self canNavigate]];
        [self renderLiveTransactionOnPage];
        [self showSourceSettings];
        [page section:@"System software"];
        for (StoreRepository *repo in repositories) {
            NSString *rid = [repo repoId], *purpose = [repo purpose];
            NSUInteger index = [repositories indexOfObjectIdenticalTo:repo];
            [page line:F(@"section.repo.%lu", (unsigned long)index)
                  text:F(@"%@  ·  %@", [repo displayName],
                    [self hasSourceProblem:repo] ? @"Not working" : [repo isEnabled] ? @"On" : @"Off")];
            // Where it comes from matters for a source that Store does not know.
            NSString *hosts = hostsOf([repo uris]);
            [page line:F(@"repo.where.%lu", (unsigned long)index)
                  text:purpose ?: [hosts isEqual:[repo displayName]] ? nil : hosts];
            if (showTechnical) [page codeBlock:F(@"repo.%lu", (unsigned long)index) text:F(@"%@\n%@   %@\n%@\n%@",
                [repo uris], [repo suites], [repo components], [repo filePath],
                [[repo signedBy] length] ? F(@"Key  %@", [repo signedBy]) : @"No key of its own")];
            if ([repo isManagedByStore]) {
                LMBarButton *b = [page action:@"Remove…" selector:@selector(removeSource:)
                                          key:F(@"remove.%@", rid) icon:LMIconTrash primary:NO];
                [b setTag:[repositories indexOfObjectIdenticalTo:repo]];
                [b setEnabled:enabled];
            }
        }
        if ([repositories count])
            [[page action:showTechnical ? @"Hide Details" : @"Show Details" selector:@selector(togglePackageDetails:)
                      key:@"show-sources" icon:-1 primary:NO] setEnabled:[self canNavigate]];
    } else if (activeCategory == StoreCategoryOpens) {
        [self buildKindsPage];
    } else if (activeCategory == StoreCategoryFirmware) {
        [page line:@"title" text:@"Device Updates"];
        if (!firmwareLoaded && firmwareLoading) {
            [page loadingLine:@"meta" text:@"Looking for devices…"
                        label:@"Looking for devices" active:firmwareProgressVisible];
        } else if (!firmwareInstalled) {
            [page line:@"meta" text:@"The computer itself, docks, keyboards and other devices have built-in software of their own. Their makers send updates that fix problems and keep them safe."];
            [page infoCard:@"fwupd-optional"
                     title:@"Set up device updates"
                      body:@"This computer can’t look for them yet. Setting it up adds a small free helper called fwupd. You choose each update before it is installed. Ubuntu also uses it to keep the computer’s startup secure, so it is worth having."
                    accent:YES];
            BOOL canInstallFwupd = [self canPlan] && [packagesByName objectForKey:@"fwupd"] != nil;
            [page beginActions];
            [[page action:@"Set Up Device Updates…" selector:@selector(installFwupd:) key:@"fwupd.install"
                     icon:LMIconDown primary:YES] setEnabled:canInstallFwupd];
            [page endActions];
            [self renderLiveTransactionOnPage];
            if (catalogLoaded && ![packagesByName objectForKey:@"fwupd"]) {
                [page line:@"meta" text:@"Store can’t find the helper yet. Open Updates, choose Check for Updates, then come back."];
            }
        } else {
            NSUInteger devCount = [firmwareDevices count];
            NSString *summary = firmwareLoading ? @"Looking for devices…" :
                firmwareUpdateCount > 0 ? F(@"%lu of your %lu %@ can be updated.", (unsigned long)firmwareUpdateCount,
                    (unsigned long)devCount, devCount == 1 ? @"device" : @"devices") :
                devCount > 0 ? (devCount == 1 ? @"Your device is up to date." :
                    F(@"All %lu devices are up to date.", (unsigned long)devCount)) :
                @"Nothing on this computer gets updates this way.";
            [page loadingLine:@"meta" text:summary
                        label:@"Looking for devices" active:firmwareLoading && firmwareProgressVisible];

            BOOL fwActionEnabled = !job && [self canNavigate] && !firmwareLoading && !needsReload;
            BOOL offline = (getenv("LUMEN_STORE_OFFLINE") != NULL && strcmp(getenv("LUMEN_STORE_OFFLINE"), "1") == 0);
            [page beginActions];
            [[page action:@"Check for Device Updates…" selector:@selector(checkFirmwareUpdates:) key:@"fwupd.check"
                     icon:LMIconRefresh primary:(firmwareUpdateCount == 0 && fwActionEnabled && !offline)]
                setEnabled:fwActionEnabled && !offline];
            if (firmwareUpdateCount > 1) {
                [[page action:@"Update All Devices…" selector:@selector(updateAllFirmware:) key:@"fwupd.updateall"
                         icon:LMIconUp primary:YES] setEnabled:fwActionEnabled];
            }
            [page endActions];
            [self renderLiveTransactionOnPage];

            if (firmwareRebootPending) {
                [page line:@"trust" text:@"An update is ready to finish. Plug in the power adapter, then restart the computer."];
            }
            if ([firmwareStatus length]) {
                [page line:@"fwupd-status" text:firmwareStatus];
            }
            if ([firmwareError length]) {
                [page line:@"error" text:firmwareError];
            }
            if (!devCount && !firmwareLoading && ![firmwareError length]) {
                [page infoCard:@"fwupd-empty"
                         title:@"No devices to update"
                          body:@"Many devices never need this. If you have a dock or another accessory, plug it in and choose Check for Device Updates."
                        accent:NO];
            }
            for (NSUInteger i = 0; i < devCount; i++) {
                [page firmwareCard:[firmwareDevices objectAtIndex:i] index:i enabled:fwActionEnabled];
            }
        }
    } else {
        [page line:@"title" text:@"Open a File"];
        [page line:@"meta" text:@"If you downloaded an app as a file, open it here to install it. Look for a file ending in .deb, .flatpak, .flatpakref or .flatpakrepo."];
        [page dropWellTitle:inspecting ? @"Checking the file…" : @"Drop the file here"
                   subtitle:inspecting ? @"Looking at what it needs…"
                                       : @"Nothing is installed until you say so."
                       busy:inspecting
                 showLoader:inspecting && showProgress];
        [[page action:@"Choose File…" selector:@selector(openLocal:) key:@"local"
                 icon:LMIconFolder primary:YES] setEnabled:!job];
        if (failed) [page line:@"error" text:outcome];
    }
    [page end];
}

- (void)togglePackageDetails:(id)sender {
    if (![self canNavigate]) return;
    showTechnical = !showTechnical;
    [self updatePage];
}

- (void)launch:(id)sender {
    if (![self canNavigate]) return;
    NSArray *args = launchArguments(detailPackage);
    if (![args count]) return;
    @try {
        [NSTask launchedTaskWithLaunchPath:[args firstObject] arguments:
            [args subarrayWithRange:NSMakeRange(1, [args count] - 1)]];
    } @catch (NSException *error) {
        replace(&outcome, @"This app didn’t open. Try removing it and installing it again.");
        replace(&diagnostic, [error reason]);
        failed = YES;
        [self updateStatus];
    }
}

// Most of what a computer has are parts that apps need. An app is what the
// catalog calls one, what Store suggests, what another store offers and what
// put an entry in the launcher. Known once the app catalog has been read.
- (void)markApps {
    if (![appIDs count] && ![appNames count]) return;
    NSMutableSet *apps = [NSMutableSet setWithArray:[appIDs allValues] ?: [NSArray array]];
    [apps addObjectsFromArray:[appNames allKeys]];
    [apps addObjectsFromArray:[StoreValidators featuredPackageNames]];
    appInstalledCount = 0;
    for (StorePackage *pkg in allPackages) {
        BOOL app = [apps containsObject:[pkg name]] || [pkg installsSnap];
        [pkg setComponent:!app];
        if (!app) continue;
        // Names Store has shortened itself, such as GIMP, stay as they are.
        if ([[pkg displayName] isEqual:[pkg name]])
            [pkg adoptAppName:[appNames objectForKey:[pkg name]]];
        if ([pkg isInstalled]) appInstalledCount++;
    }
    appsKnown = YES;
}
// Apps come first and keep their order, and every part stays reachable
// after them. What was typed in full stays at the top, whatever it is.
- (void)putAppsFirst:(NSMutableArray *)rows {
    shownComponents = 0;
    if (!appsKnown) return;
    NSMutableArray *first = [NSMutableArray array], *apps = [NSMutableArray array], *parts = [NSMutableArray array];
    for (StorePackage *pkg in rows) {
        if ([searchQuery length] && ([[pkg name] isEqual:searchQuery] ||
            [[pkg displayName] caseInsensitiveCompare:searchQuery] == NSOrderedSame)) [first addObject:pkg];
        else [[pkg isComponent] ? parts : apps addObject:pkg];
        if ([pkg isComponent]) shownComponents++;
    }
    [first addObjectsFromArray:apps];
    [first addObjectsFromArray:parts];
    [rows setArray:first];
}
- (NSString *)countHint {
    NSUInteger total = results->grid.count, parts = MIN(shownComponents, total), apps = total - parts;
    if (!appsKnown) return total == 1 ? @"1 result" : F(@"%@ results", N(total));
    NSString *some = apps == 1 ? @"1 app" : F(@"%@ apps", N(apps));
    if (!parts) return some;
    NSString *rest = parts == 1 ? @"1 system component" : F(@"%@ system components", N(parts));
    return apps ? F(@"%@, then %@", some, rest) : rest;
}

- (void)publishResults:(NSString *)selected {
    BOOL searching = [searchQuery length] > 0;
    NSInteger mode = [filter selectedIndex];
    NSArray *source = searching ? matches : activeCategory == StoreCategoryDiscover ? featuredPackages : allPackages;
    NSMutableArray *rows = [NSMutableArray array];
    // Browsing starts with graphical apps. A typed search still reaches
    // every system package, including command-line tools and libraries.
    if (!searching && activeCategory == StoreCategoryAPT) {
        NSMutableSet *names = [NSMutableSet setWithArray:[appIDs allValues] ?: [NSArray array]];
        [names addObjectsFromArray:[featuredPackages valueForKey:@"name"]];
        NSMutableArray *apps = [NSMutableArray array];
        for (NSString *name in [[names allObjects] sortedArrayUsingSelector:@selector(compare:)]) {
            StorePackage *app = [packagesByName objectForKey:name];
            if (app) [apps addObject:app];
        }
        if ([apps count]) source = apps;
    }
    if (activeCategory != StoreCategorySnap && activeCategory != StoreCategoryFlatpak) {
        for (StorePackage *pkg in source) {
            if (!searching) {
                if (activeCategory == StoreCategoryInstalled && ![pkg isInstalled]) continue;
                if (activeCategory == StoreCategoryUpdates && ![pkg isUpgradable]) continue;
                if (activeCategory > StoreCategoryDiscover && activeCategory < StoreCategoryInstalled &&
                    [pkg category] != activeCategory) continue;
                if (activeCategory >= StoreCategoryRepositories && activeCategory != StoreCategoryAPT) break;
            }
            if ((mode == 1 && ![pkg isInstalled]) || (mode == 2 && [pkg isInstalled])) continue;
            [rows addObject:pkg];
        }
    }
    [self mergeApps:rows];
    [self putAppsFirst:rows];
    BOOL restoreVisit = navigationPending && [searchQuery isEqual:[navigationPending objectForKey:@"query"]] &&
        activeCategory == [[navigationPending objectForKey:@"category"] integerValue] &&
        ![requests objectForKey:@"matches"] && ![requests objectForKey:@"find.snap"] &&
        ![requests objectForKey:@"find.flatpak"];
    if (restoreVisit) selected = [navigationPending objectForKey:@"selection"];
    [results display:rows selected:selected];
    if (restoreVisit) {
        [results scrollPoint:[[navigationPending objectForKey:@"listPosition"] pointValue]];
        [navigationPending release]; navigationPending = nil;
    }
    [self loadIcons];
    NSMutableArray *titles = [NSMutableArray array];
    for (NSUInteger i = 0; i < categoryCount; i++) [titles addObject:[StoreValidators titleForCategory:categories[i]]];
    [navigation display:titles selected:searching || activeCategory == StoreCategoryOpens ? nil
        : [StoreValidators titleForCategory:activeCategory]];
    [self layoutMainWindow];
}

- (void)revealScreenshotProgress:(NSNumber *)genObj {
    if (!screenshotsFetching || [genObj integerValue] != screenshotGeneration) return;
    screenshotProgressVisible = YES;
    if (detailPackage && ![pageScroll isHidden]) [self updatePage];
}

- (void)leaveDetail {
    for (NSString *key in [NSArray arrayWithObjects:@"detail", @"media", nil]) {
        [[requests objectForKey:key] stopReading]; [requests removeObjectForKey:key];
    }
    showTechnical = showChannels = reloadEdition = NO;
    replace(&editions, nil); replace(&selectedChannel, nil);
    screenshotGeneration++;
    screenshotsFetching = screenshotProgressVisible = lightboxLoadingFull = NO;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(revealLightboxProgress) object:nil];
    if (lightboxLoader) [lightboxLoader setActive:NO];
    replace(&detailPackage, nil);
    replace(&detailScreenshots, nil);
    replace(&screenshotStatus, nil);
    replace(&localPreview, nil);
    replace(&launchCommand, nil);
    [lightboxWindow close];
}

// A history entry records only browsing state. It never records a transaction,
// an authorization, or the repository editor and cannot replay those actions.
- (NSDictionary *)navigationPlace {
    return [NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithInteger:activeCategory], @"category",
        searchQuery ?: @"", @"query",
        detailPackage ? [detailPackage name] : @"", @"package",
        [detailPackage provider] ?: @"", @"provider",
        [results selected] ?: @"", @"selection",
        [NSNumber numberWithInteger:[filter selectedIndex]], @"filter",
        [NSValue valueWithPoint:[results visibleRect].origin], @"listPosition",
        [NSValue valueWithPoint:[page visibleRect].origin], @"pagePosition", nil];
}
- (void)rememberNavigation {
    if (restoringNavigation || editingRepo || !navigationBack) return;
    [navigationPending release]; navigationPending = nil;
    LMNavigationPush(navigationBack, [self navigationPlace]);
    [navigationForward removeAllObjects];
}
- (StorePackage *)navigationPackage:(NSDictionary *)place {
    NSString *name = [place objectForKey:@"package"], *provider = [place objectForKey:@"provider"];
    if (![provider length] || [provider isEqual:@"apt"]) return [packagesByName objectForKey:name];
    for (StorePackage *pkg in [[self availableApps] allValues])
        if ([[pkg name] isEqual:name] && [[pkg provider] isEqual:provider]) return pkg;
    return nil;
}
- (BOOL)navigationAvailable:(NSInteger)direction {
    if (![window isKeyWindow] || ![self canNavigate] || editingRepo || [lightboxWindow isVisible]) return NO;
    NSArray *stack = direction == -1 ? navigationBack : direction == 1 ? navigationForward : nil;
    NSDictionary *place = [stack lastObject];
    NSString *name = [place objectForKey:@"package"];
    return place && (![name length] || [self navigationPackage:place]);
}
- (NSString *)lumenNavigationTitle:(NSInteger)direction at:(NSPoint)point {
    (void)point;
    if (![self navigationAvailable:direction]) return nil;
    NSDictionary *place = [(direction < 0 ? navigationBack : navigationForward) lastObject];
    NSString *name = [place objectForKey:@"package"];
    if ([name length]) return [[self navigationPackage:place] displayName] ?: name;
    NSString *query = [place objectForKey:@"query"];
    return [query length] ? query : [StoreValidators nameForCategory:[[place objectForKey:@"category"] integerValue]];
}
- (void)lumenNavigate:(NSInteger)direction at:(NSPoint)point {
    if (![self lumenNavigationTitle:direction at:point]) return;
    NSMutableArray *from = direction < 0 ? navigationBack : navigationForward;
    NSMutableArray *to = direction < 0 ? navigationForward : navigationBack;
    NSDictionary *place = [[LMNavigationPop(from) retain] autorelease];
    // Resolve before changing the query, which clears transient provider results.
    StorePackage *target = [[self navigationPackage:place] retain];
    LMNavigationPush(to, [self navigationPlace]);
    restoringNavigation = YES;
    [self selectCategory:[[place objectForKey:@"category"] integerValue]];
    NSString *query = [place objectForKey:@"query"];
    [navigationPending release]; navigationPending = [query length] ? [place copy] : nil;
    if ([query length]) { [searchField setStringValue:query]; [self applySearchNow]; }
    [filter setSelectedIndex:[[place objectForKey:@"filter"] integerValue]];
    [self publishResults:[place objectForKey:@"selection"]];
    [results scrollPoint:[[place objectForKey:@"listPosition"] pointValue]];
    NSString *name = [place objectForKey:@"package"];
    if ([name length]) [self openPackageDetail:target];
    [target release];
    [page scrollPoint:[[place objectForKey:@"pagePosition"] pointValue]];
    restoringNavigation = NO;
}

- (void)selectCategory:(StoreCategory)cat {
    if (![self canNavigate]) return;
    if (detailPackage || [searchQuery length] || cat != activeCategory) [self rememberNavigation];
    [self reopen:nil];
    [window makeFirstResponder:nil];
    [searchTimer invalidate];
    searchTimer = nil;
    [self leaveDetail];
    if (cat != StoreCategoryOpens) { [kinds cancel]; replace(&kinds, nil); }
    showNavigation = editingRepo = NO;
    activeCategory = cat;
    replace(&searchQuery, @"");
    [searchField setStringValue:@""];
    [filter setSelectedIndex:0];
    if (cat >= StoreCategoryRepositories) [self triggerPageSettle];
    [self searchSources];
    [self publishResults:nil];
    [results scrollPoint:NSZeroPoint];
    [page scrollPoint:NSZeroPoint];
    [window makeFirstResponder:[self showPage] ? (NSView *)page : results];
    if (getenv("LUMEN_STORE_TEST")) NSLog(@"Store: view=%@ count=%lu",
        [StoreValidators nameForCategory:cat], (unsigned long)results->grid.count);
}

- (void)openPackageDetail:(StorePackage *)pkg fetchMedia:(BOOL)fetch {
    submitAfterSearch = NO;
    if (!pkg || ![self canNavigate]) return;
    if ([pkg edition]) {
        if (detailPackage != pkg) [self rememberNavigation];
        [self openEdition:pkg]; return;
    }
    if ([packagesByName objectForKey:[pkg name]] != pkg) return;
    if (detailPackage != pkg) [self rememberNavigation];
    [self leaveDetail];
    replace(&detailPackage, pkg);
    replace(&launchCommand, launchArguments(pkg));
    screenshotsFetching = YES;
    screenshotProgressVisible = NO;
    [self performSelector:@selector(revealScreenshotProgress:)
               withObject:[NSNumber numberWithInteger:screenshotGeneration]
               afterDelay:LMTimeActivityDelay / 1000.0];
    [self triggerPageSettle];
    [self layoutMainWindow];
    [page scrollPoint:NSZeroPoint];
    [window makeFirstResponder:page];
    [self findEditions];
    [self updatePage];
    if (![pkg detailsLoaded]) [backend loadDetailsForPackageAsync:[pkg name] generation:screenshotGeneration];
    if (!fetch) screenshotsFetching = NO;
    else [backend fetchScreenshotsForPackageAsync:[pkg name] generation:screenshotGeneration];
    if (getenv("LUMEN_STORE_TEST")) NSLog(@"Store: detail=%@ version=%@ source=%@", [pkg name], [pkg version], [pkg sourceTitle]);
}

- (void)openPackageDetail:(StorePackage *)pkg {
    [self openPackageDetail:pkg fetchMedia:YES];
}

- (void)navigateBack:(id)sender {
    submitAfterSearch = NO;
    if (![self canNavigate]) return;
    if (!editingRepo && [self navigationAvailable:-1]) { [self lumenNavigate:-1 at:NSMakePoint(-1, -1)]; return; }
    if (detailPackage || editingRepo) {
        BOOL local = [[detailPackage localDebPath] length] > 0;
        [window makeFirstResponder:nil];
        [self leaveDetail];
        editingRepo = NO;
        if ([pageTransition isRunning]) { [pageTransition stop]; pageProgress = 1.0; }
        if (local) { [self selectCategory:StoreCategoryLocalDeb]; return; }
        [self layoutMainWindow];
        [window makeFirstResponder:[self showPage] ? (NSView *)page : results];
    } else if ([searchQuery length] || [[searchField stringValue] length]) {
        [self clearSearch:nil];
    } else {
        showNavigation = !showNavigation;
        [self layoutMainWindow];
        [window makeFirstResponder:showNavigation ? (NSView *)navigation : [self showPage] ? (NSView *)page : results];
    }
}

- (void)navigateForward:(id)sender { (void)sender; [self lumenNavigate:1 at:NSMakePoint(-1, -1)]; }

- (void)focusSearch:(id)sender {
    if (![self canNavigate]) return;
    [window makeFirstResponder:nil];
    [self reopen:nil];
    showNavigation = editingRepo = NO;
    if (detailPackage) [self leaveDetail];
    if ([self showPage] && ![searchQuery length] && ![self needsSourceSetup]) [self selectCategory:StoreCategoryDiscover];
    [self layoutMainWindow];
    [searchField selectText:nil];
}

- (void)controlTextDidChange:(NSNotification *)note {
    if ([note object] != searchField || ![self canNavigate]) return;
    submitAfterSearch = NO;
    [searchTimer invalidate];
    searchTimer = [NSTimer scheduledTimerWithTimeInterval:LMTimeActivityDelay / 1000.0
        target:self selector:@selector(searchTimer:) userInfo:nil repeats:NO];
    if (!results->grid.count) {
        [results setNeedsDisplay:YES];
        [self layoutMainWindow];
    }
}
- (void)searchTimer:(NSTimer *)timer { searchTimer = nil; [self applySearchNow]; }
- (void)searchSubmitted:(id)sender {
    if (![self canNavigate]) return;
    [self applySearchNow];
    if ([searchQuery length] && ([requests objectForKey:@"matches"] || (!results->grid.count &&
        ([requests objectForKey:@"find.snap"] || [requests objectForKey:@"find.flatpak"])))) submitAfterSearch = YES;
    else if ([searchQuery length] && results->grid.count) [results activateRow:0];
}
- (BOOL)control:(NSControl *)control textView:(NSTextView *)editor doCommandBySelector:(SEL)command {
    if (control != searchField || [editor hasMarkedText]) return NO;
    if (sel_isEqual(command, @selector(cancelOperation:))) { [self clearSearch:nil]; return YES; }
    if (sel_isEqual(command, @selector(moveDown:))) {
        [self applySearchNow];
        [results lumenAccessibilityFocusAtIndex:0];
        [results selectRow:0];
        return YES;
    }
    return NO;
}
- (void)clearSearch:(id)sender {
    if (![self canNavigate]) return;
    [searchTimer invalidate];
    searchTimer = nil;
    [window makeFirstResponder:nil];
    [searchField setStringValue:@""];
    [self applySearchNow];
    [window makeFirstResponder:[self showPage] ? (NSView *)page : results];
}
- (void)applySearchNow {
    [searchTimer invalidate];
    searchTimer = nil;
    if (![self canNavigate]) return;
    NSString *q = [[[searchField stringValue] stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
    if (!restoringNavigation && ![q isEqual:searchQuery]) { [navigationPending release]; navigationPending = nil; }
    if ([q isEqual:searchQuery]) {
        [results setNeedsDisplay:YES];
        [self layoutMainWindow];
        return;
    }
    if (([q length] == 0) != ([searchQuery length] == 0)) [self rememberNavigation];
    if (![searchQuery length]) {
        savedPosition = [results visibleRect].origin;
        replace(&savedSelection, [results selected]);
        savedFilter = [filter selectedIndex];
        [filter setSelectedIndex:0];
    }
    if (![q length]) [filter setSelectedIndex:savedFilter];
    [self leaveDetail];
    replace(&searchQuery, q);
    [self searchSources];
    [self publishResults:[q length] ? nil : savedSelection];
    [results scrollPoint:[q length] ? NSZeroPoint : savedPosition];
    if (getenv("LUMEN_STORE_TEST")) NSLog(@"Store: search=<%@>", q);
}
- (void)filterChanged:(id)sender {
    submitAfterSearch = NO;
    [self publishResults:[results selected]];
    [results scrollPoint:NSZeroPoint];
}

- (void)revealCatalogProgress {
    if (!loading) return;
    catalogProgressVisible = YES;
    [self updateStatus];
}

- (void)refreshCatalog:(id)sender {
    if (job || loading || refreshing || ![self canNavigate]) return;
    if (sender && needsReload) {
        recovering = YES;
        if ([[detailPackage localDebPath] length]) [self selectCategory:StoreCategoryLocalDeb];
    }
    loading = YES;
    catalogProgressVisible = NO;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(revealCatalogProgress) object:nil];
    [self performSelector:@selector(revealCatalogProgress) withObject:nil afterDelay:LMTimeActivityDelay / 1000.0];
    [results setNeedsDisplay:YES];
    [self layoutMainWindow];
    [backend loadCatalogAsync];
    if (sender) { [self reloadApps]; [self refreshFirmware:nil]; }
}

- (void)revealFirmwareProgress {
    if (!firmwareLoading) return;
    firmwareProgressVisible = YES;
    if (activeCategory == StoreCategoryFirmware && ![pageScroll isHidden]) [self updatePage];
    [self updateStatus];
}

- (void)refreshFirmware:(id)sender {
    if (firmwareLoading) return;
    if (sender && ![self canNavigate]) return;
    firmwareLoading = YES;
    firmwareProgressVisible = NO;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(revealFirmwareProgress) object:nil];
    [self performSelector:@selector(revealFirmwareProgress) withObject:nil afterDelay:LMTimeActivityDelay / 1000.0];
    if (activeCategory == StoreCategoryFirmware && ![pageScroll isHidden]) [self updatePage];
    [self updateStatus];
    [backend loadFirmwareAsync];
}

- (void)backend:(StoreAPTBackend *)b didLoadFirmware:(NSDictionary *)firmware {
    firmwareLoading = firmwareProgressVisible = NO;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(revealFirmwareProgress) object:nil];
    firmwareLoaded = YES;
    firmwareInstalled = [[firmware objectForKey:@"installed"] boolValue];
    replace(&firmwareDevices, [firmware objectForKey:@"devices"] ?: [NSArray array]);
    firmwareUpdateCount = [[firmware objectForKey:@"updateCount"] unsignedIntegerValue];
    replace(&firmwareStatus, [firmware objectForKey:@"status"]);
    replace(&firmwareError, [firmware objectForKey:@"error"]);
    navigation->firmwareUpdates = firmwareInstalled ? firmwareUpdateCount : 0;
    [navigation setNeedsDisplay:YES];
    if (activeCategory == StoreCategoryFirmware && ![pageScroll isHidden]) [self updatePage];
    [self updateStatus];
    if (getenv("LUMEN_STORE_TEST")) {
        NSLog(@"Store: firmware-loaded installed=%d devices=%lu updates=%lu",
              firmwareInstalled ? 1 : 0, (unsigned long)[firmwareDevices count],
              (unsigned long)firmwareUpdateCount);
    }
}

- (void)backend:(StoreAPTBackend *)b didLoadCatalog:(NSDictionary *)catalog {
    if (!loading) return;
    loading = catalogProgressVisible = NO;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(revealCatalogProgress) object:nil];
    catalogLoaded = YES;
    replace(&catalogError, nil);
    replace(&allPackages, [catalog objectForKey:@"packages"]);
    replace(&packagesByName, [catalog objectForKey:@"byName"]);
    replace(&repositories, [catalog objectForKey:@"repositories"]);
    navigation->installed = installedCount = [[catalog objectForKey:@"installedCount"] unsignedIntegerValue];
    navigation->updates = upgradableCount = [[catalog objectForKey:@"upgradableCount"] unsignedIntegerValue];
    batchCount = [[catalog objectForKey:@"batchCount"] unsignedIntegerValue];
    // A preview changes nothing, so it has nothing to finish.
    replace(&unfinished, getenv("LUMEN_STORE_PREVIEW") ? nil : [catalog objectForKey:@"unfinished"]);
    NSMutableArray *featured = [NSMutableArray array];
    for (NSString *key in [StoreValidators featuredPackageNames]) {
        StorePackage *pkg = [packagesByName objectForKey:key];
        if (pkg) [featured addObject:pkg];
    }
    // Sources without any of the usual suggestions still have something to offer.
    // What is already installed is never a suggestion.
    if (![featured count] && [[[backend listState] objectForKey:@"count"] unsignedIntegerValue])
        for (StorePackage *pkg in allPackages)
            if (![pkg isInstalled] && [featured count] < 8) [featured addObject:pkg];
    replace(&featuredPackages, featured);
    [self markApps];
    BOOL wasUpgradeAll = [[recoveryRecord objectForKey:@"action"] isEqual:@"upgrade-all"];
    BOOL settledAll = [self settleUpdateAll];
    if (settledAll || [self settleFinishing]) {
        if (settledAll && wasUpgradeAll && !failed && !batchUnfinished && [StoreValidators hasSystemRestore]) {
            [self setRestoreReceiptVisible:YES];
        }
        recovering = NO;
    } else if (recovering) {
        recovering = NO;
        if ([self saveIssue:nil]) {
            needsReload = failed = NO;
            replace(&recoveryRecord, nil);
            replace(&outcome, @"Store is up to date with what is installed. You can go on.");
        } else [self recordFailure:@"Store could not write to your home folder. Free up some space, then choose Check Again." details:nil];
    } else if (needsReload && failed) {
        [self reconcileRecoveryWithCatalog];
    }
    [self noteUnfinished];
    if (detailPackage && [self canNavigate] && ![detailPackage edition] && ![[detailPackage localDebPath] length]) {
        StorePackage *updated = [packagesByName objectForKey:[detailPackage name]];
        if (backgroundReload && updated) {
            // Keep the current view, scroll position and keyboard focus.
            replace(&detailPackage, updated);
            replace(&launchCommand, launchArguments(updated));
            [self findEditions];
            if (![updated detailsLoaded]) [backend loadDetailsForPackageAsync:[updated name] generation:screenshotGeneration];
        } else {
            [self leaveDetail];
            if (updated) [self openPackageDetail:updated fetchMedia:!localReload];
        }
    }
    // A new search reply will replace the rows in one step. Clearing them
    // first loses the selection and scroll anchor while the user is browsing.
    BOOL keepResults = backgroundReload && [matches count] && [searchQuery length];
    backgroundReload = NO;
    [self filterSystemPackages];
    if (!keepResults) [self publishResults:[results selected]];
    [self considerListRefresh];
    [self layoutMainWindow];
    if (getenv("LUMEN_STORE_TEST")) NSLog(@"Store: catalog-loaded total=%lu installed=%lu upgradable=%lu lists=%lu featured=%lu",
        (unsigned long)[allPackages count], (unsigned long)installedCount, (unsigned long)upgradableCount,
        (unsigned long)listCount, (unsigned long)[featuredPackages count]);
    if (getenv("LUMEN_STORE_TEST")) NSLog(@"Store: updates batch=%lu held=%lu", (unsigned long)batchCount,
        (unsigned long)(upgradableCount - MIN(upgradableCount, batchCount)));
    if ([startupPackage length]) {
        StorePackage *pkg = [packagesByName objectForKey:startupPackage];
        replace(&startupPackage, nil);
        if (!detailPackage && ![searchQuery length]) [self openPackageDetail:pkg];
    }
    // The table answered alone, and the catalog may have arrived since.
    if ([kinds apps] && ![kinds isComplete]) [kinds load];
    [self openFileInInstalledKindApp];
}

- (void)backend:(StoreAPTBackend *)b didFailCatalog:(NSString *)reason {
    loading = recovering = catalogProgressVisible = backgroundReload = NO;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(revealCatalogProgress) object:nil];
    replace(&catalogError, @"Store can’t show apps right now. Choose Reload to try again.");
    replace(&diagnostic, reason);
    if (getenv("LUMEN_STORE_TEST")) NSLog(@"Store: catalog-failed %@", reason);
    [results setNeedsDisplay:YES];
    [self layoutMainWindow];
}

- (void)backend:(StoreAPTBackend *)b didLoadDetails:(NSDictionary *)details forPackage:(NSString *)pkgName generation:(NSInteger)gen {
    if (gen != screenshotGeneration) return;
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
     forPackage:(NSString *)pkgName generation:(NSInteger)gen status:(NSString *)message {
    if (gen != screenshotGeneration || !detailPackage || ![[detailPackage name] isEqual:pkgName]) return;
    screenshotsFetching = screenshotProgressVisible = NO;
    [detailScreenshots release];
    detailScreenshots = [screenshots retain];
    [screenshotStatus release];
    screenshotStatus = [message copy];
    [self layoutMainWindow];

    if (getenv("LUMEN_STORE_TEST")) {
        NSLog(@"Store: screenshots pkg=%@ count=%lu status=<%@>",
              pkgName, (unsigned long)[detailScreenshots count], screenshotStatus ?: @"");
    }
}

- (void)revealLightboxProgress {
    if (!lightboxLoadingFull || !lightboxWindow || ![lightboxWindow isVisible]) return;
    [lightboxLoader setLabel:@"Loading full-resolution screenshot"];
    [lightboxLoader setWorking:YES];
    [lightboxLoader setActive:YES];
}

- (void)backend:(StoreAPTBackend *)b didLoadFullImage:(NSImage *)image forScreenshot:(StoreScreenshot *)shot {
    if (!lightboxWindow || ![lightboxWindow isVisible]) return;
    if (lightboxIndex >= 0 && lightboxIndex < (NSInteger)[detailScreenshots count] &&
        [detailScreenshots objectAtIndex:(NSUInteger)lightboxIndex] == shot) {
        lightboxLoadingFull = NO;
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(revealLightboxProgress) object:nil];
        [lightboxLoader setActive:NO];
        if (image) [lightboxSurface setScreenshotImage:image];
    }
}

- (void)layoutLightbox {
    if (!lightboxSurface) return;
    NSRect b = [lightboxSurface bounds];
    CGFloat w = NSWidth(b), h = NSHeight(b);
    CGFloat btnY = h - 48;
    // Close stays anchored at (w-112 .. w-20, h-48 .. h-16) => (728..820, 532..564) at 840x580.
    [lightboxPrevButton setFrame:NSMakeRect(w - 326, btnY, 106, 32)];
    [lightboxNextButton setFrame:NSMakeRect(w - 212, btnY, 92, 32)];
    [lightboxCloseButton setFrame:NSMakeRect(w - 112, btnY, 92, 32)];
    if (w < 500) {
        CGFloat capW = MAX(120, w - 40);
        [lightboxCaption setFrame:NSMakeRect(20, h - 92, capW, 18)];
        [lightboxMeta setFrame:NSMakeRect(20, h - 74, capW, 16)];
    } else {
        CGFloat capW = MAX(120, w - 354);
        [lightboxCaption setFrame:NSMakeRect(20, btnY - 2, capW, 18)];
        [lightboxMeta setFrame:NSMakeRect(20, btnY + 16, capW, 16)];
    }
    NSRect stage = [lightboxSurface stageRect];
    CGFloat side = LMSizeLoadingContainer;
    NSRect badgeLocal = NSMakeRect(NSMaxX(stage) - side - LMSpace3, NSMinY(stage) + LMSpace3, side, side);
    [lightboxLoader setFrame:LMLogicalRect(stage, badgeLocal, LMViewIsRTL(lightboxSurface))];
    [lightboxSurface setNeedsDisplay:YES];
}

- (void)showImage:(NSButton *)sender { [self openScreenshotAtIndex:[sender tag]]; }
- (void)openScreenshotAtIndex:(NSInteger)index {
    if (index < 0 || index >= (NSInteger)[detailScreenshots count]) return;
    lightboxIndex = index;
    StoreScreenshot *shot = [detailScreenshots objectAtIndex:(NSUInteger)index];

    if (!lightboxWindow) {
        NSRect wr = NSMakeRect(0, 0, 840, 580);
        StoreLightboxWindow *lw = [[StoreLightboxWindow alloc] initWithContentRect:wr
            styleMask:NSTitledWindowMask | NSClosableWindowMask | NSResizableWindowMask
              backing:NSBackingStoreBuffered defer:NO];
        lw->owner = self;
        [lw setReleasedWhenClosed:NO];
        [lw setMenu:nil];
        [lw setDelegate:self];
        [lw setContentMinSize:NSMakeSize(360, 320)];
        lightboxWindow = lw;

        lightboxSurface = [[[StoreLightboxView alloc] initWithFrame:wr] autorelease];
        lightboxSurface->controller = self;
        [lightboxWindow setContentView:lightboxSurface];

        lightboxCaption = LMFormLabel(lightboxSurface, @"");
        [[lightboxCaption cell] setWraps:NO];
        lightboxMeta = LMFormLabel(lightboxSurface, @"");
        [[lightboxMeta cell] setWraps:NO];

        lightboxLoader = [[[LMLoadingIndicator alloc] initWithFrame:NSZeroRect] autorelease];
        [lightboxLoader setContained:YES];
        [lightboxLoader setActive:NO];
        [lightboxSurface addSubview:lightboxLoader];

        lightboxPrevButton = barButton(lightboxSurface, @"Previous screenshot", @"Previous",
                                       LMIconBack, YES, self, @selector(lightboxPrev:));
        lightboxNextButton = barButton(lightboxSurface, @"Next screenshot", @"Next",
                                       LMIconForward, YES, self, @selector(lightboxNext:));
        lightboxCloseButton = barButton(lightboxSurface, @"Close screenshot", @"Close",
                                        -1, YES, self, @selector(lightboxClose:));
        [lightboxPrevButton setNextKeyView:lightboxNextButton];
        [lightboxNextButton setNextKeyView:lightboxCloseButton];
        [lightboxCloseButton setNextKeyView:lightboxPrevButton];
        [self refreshLightboxAppearance];
    }

    NSUInteger count = [detailScreenshots count];
    [lightboxPrevButton setEnabled:count > 1];
    [lightboxNextButton setEnabled:count > 1];
    [lightboxWindow setTitle:[NSString stringWithFormat:@"%@ — Screenshot (%ld/%lu)",
        [detailPackage displayName], (long)(index + 1), (unsigned long)count]];
    [lightboxSurface setScreenshotImage:[shot fullImage] ?: [shot smallImage]];
    [lightboxCaption setStringValue:[detailPackage displayName]];
    [lightboxMeta setStringValue:[detailPackage edition] ? [detailPackage sourceTitle] : [NSString stringWithFormat:@"%@  ·  v%@  ·  screenshots.debian.net",
        [detailPackage name], [shot version]]];
    [self layoutLightbox];
    if (![lightboxWindow isVisible]) [lightboxWindow center];
    [lightboxWindow makeKeyAndOrderFront:nil];

    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(revealLightboxProgress) object:nil];
    if (![shot fullImage]) {
        lightboxLoadingFull = YES;
        [lightboxLoader setActive:NO];
        [self performSelector:@selector(revealLightboxProgress) withObject:nil
                   afterDelay:LMTimeActivityDelay / 1000.0];
        [backend fetchFullScreenshotAsync:shot packageName:[detailPackage name]];
    } else {
        lightboxLoadingFull = NO;
        [lightboxLoader setActive:NO];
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
    lightboxLoadingFull = NO;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(revealLightboxProgress) object:nil];
    [lightboxLoader setActive:NO];
    [lightboxWindow close];
}

// --- StoreAPTBackendDelegate ---

// One foreground plan or submitted transaction. A read can be canceled up to
// the main-thread handoff. While pkexec is still awaiting Polkit authorization
// (before lumen-store-helper starts), the user may safely cancel. Never kill
// dpkg or assume an interrupted post-commit apply failed.
- (void)startTxPulseTimer {
    [txPulseTimer invalidate];
    [txPulseTimer release];
    txPulseTimer = [[NSTimer timerWithTimeInterval:1.0
                                            target:self
                                          selector:@selector(txPulseTick:)
                                          userInfo:nil
                                           repeats:YES] retain];
    [[NSRunLoop mainRunLoop] addTimer:txPulseTimer forMode:NSDefaultRunLoopMode];
    [[NSRunLoop mainRunLoop] addTimer:txPulseTimer forMode:NSEventTrackingRunLoopMode];
}
- (void)stopTxPulseTimer {
    [txPulseTimer invalidate];
    [txPulseTimer release];
    txPulseTimer = nil;
}
- (void)txPulseTick:(NSTimer *)timer {
    (void)timer;
    if (!job || !applying) {
        [self stopTxPulseTimer];
        return;
    }
    if (![pageScroll isHidden] && (![self hasPackageWork] || [self runningChangeFor:detailPackage])) [self updatePage];
    [self updateStatus];
}
- (void)transitionJobLabel:(NSString *)label canStop:(BOOL)safe {
    if (!job) {
        [self beginJob:label canStop:safe];
        return;
    }
    LMActivity *oldJob = job;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(revealProgress:) object:oldJob];
    LMActivity *nextJob = [LMActivity begin:label owner:self show:@selector(reopen:) stop:safe ? @selector(cancelJob:) : NULL];
    [nextJob setAppIdentifier:@"org.lumenstep.store"];
    if (txTotal > 0) [nextJob setProgressCompleted:txCompleted total:txTotal];
    job = nextJob;
    [oldJob finish];
    [self layoutMainWindow];
}
- (void)reconcileRecoveryWithCatalog {
    NSString *rawIssue = [recoveryRecord objectForKey:@"issue"] ?: outcome ?: @"";
    // "Outcome unknown" is how a record of an earlier Store says it.
    if (![recoveryRecord objectForKey:@"batchTargets"] && ![[recoveryRecord objectForKey:@"unsure"] boolValue] &&
        [rawIssue rangeOfString:@"Outcome unknown"].location == NSNotFound) return;
    NSString *action = [recoveryRecord objectForKey:@"action"] ?: @"";
    NSString *target = [recoveryRecord objectForKey:@"target"] ?: @"";
    NSString *title = [recoveryRecord objectForKey:@"title"] ?: @"";
    if (![target length]) {
        NSRange dot = [rawIssue rangeOfString:@" · "];
        NSString *head = (dot.location != NSNotFound) ? [rawIssue substringToIndex:dot.location] : rawIssue;
        if (![title length]) title = head;
        if ([head hasPrefix:@"Install local package "]) {
            action = @"install-deb";
            target = [head substringFromIndex:22];
        } else if ([head hasPrefix:@"Install "]) {
            action = @"install-pkg";
            target = [head substringFromIndex:8];
        } else if ([head hasPrefix:@"Update "]) {
            action = @"upgrade-pkg";
            target = [head substringFromIndex:7];
        } else if ([head hasPrefix:@"Remove "]) {
            action = @"remove-pkg";
            target = [head substringFromIndex:7];
        }
    }
    NSArray *targets = [recoveryRecord objectForKey:@"batchTargets"];
    if ([targets isKindOfClass:[NSArray class]] && [targets count]) {
        NSMutableArray *states = [NSMutableArray array];
        for (NSString *name in targets) {
            if (![name isKindOfClass:[NSString class]] || ![StoreValidators isValidPackageName:name]) continue;
            StorePackage *pkg = [packagesByName objectForKey:name];
            NSString *state = [pkg isInstalled] ? F(@"Installed · %@", [pkg installedVersion]) : @"Not installed";
            [states addObject:F(@"%@ · %@", [pkg displayName] ?: name, state)];
        }
        replace(&outcome, F(@"%@\n%@\nChoose Check Again in Activity to go on.", rawIssue,
            [states componentsJoinedByString:@"\n"]));
        return;
    }
    if (![StoreValidators isValidPackageName:target]) return;
    StorePackage *pkg = [packagesByName objectForKey:target];
    NSString *app = [pkg displayName] ?: [StoreValidators humanDisplayNameForPackage:target];
    NSString *next = @"Choose Check Again in Activity to go on.";
    if ([action isEqual:@"remove-pkg"]) {
        if (!pkg || ![pkg isInstalled]) {
            replace(&outcome, F(@"%@ was removed. %@", app, next));
        } else {
            replace(&outcome, F(@"%@ is still installed. %@", app, next));
        }
    } else {
        if (pkg && [pkg isInstalled]) {
            replace(&outcome, F(@"%@ is installed. %@", app, next));
        } else {
            replace(&outcome, F(@"%@ isn’t installed. %@", app, next));
        }
    }
}
// What a change is doing, how it ended and how it did not, in words for the
// person who asked for it. The tools' own words are under Show Details.
- (NSString *)nameOfTarget:(StoreTransactionPreview *)preview {
    NSString *target = [preview targetName];
    if ([[preview batchTargets] count] > 1) {
        NSMutableArray *names = [NSMutableArray array];
        for (NSString *name in [preview batchTargets])
            [names addObject:[[packagesByName objectForKey:name] displayName] ?: name];
        return namesInWords(names, 2, @"more");
    }
    if (![target length]) return @"it";
    if ([[preview action] hasPrefix:@"fwupd-"]) return target;
    return [[packagesByName objectForKey:target] displayName] ?: [StoreValidators humanDisplayNameForPackage:target];
}
- (NSString *)doing:(StoreTransactionPreview *)preview {
    NSString *action = [preview action], *name = [self nameOfTarget:preview];
    if ([action isEqual:@"add-repo"]) return @"Adding the app source";
    if ([action isEqual:@"remove-repo"]) return @"Removing the app source";
    if ([action isEqual:@"fwupd-refresh"]) return @"Checking for device updates";
    if ([action isEqual:@"remove-pkg"]) return F(@"Removing %@", name);
    if ([action isEqual:@"upgrade-pkg"] || [action hasPrefix:@"fwupd-"]) return F(@"Updating %@", name);
    return F(@"Installing %@", name);
}
- (NSString *)done:(StoreTransactionPreview *)preview {
    NSString *action = [preview action], *name = [self nameOfTarget:preview];
    if ([[preview batchTargets] count] > 1)
        return F([action isEqual:@"remove-pkg"] ? @"%@ were removed." :
            [action isEqual:@"install-pkg"] ? @"%@ were installed." : @"%@ were updated.", name);
    if ([action isEqual:@"add-repo"]) return withNote(@"The app source was added.", [self sourceProblemNote]);
    if ([action isEqual:@"remove-repo"])
        return withNote(@"The app source was removed. Apps you already have stay.", [self sourceProblemNote]);
    if ([action isEqual:@"fwupd-refresh"]) return @"Checked for device updates just now.";
    if ([action isEqual:@"fwupd-update-all"]) return @"Your devices were updated.";
    return F([action isEqual:@"remove-pkg"] ? @"%@ was removed." :
        [action isEqual:@"install-pkg"] || [action isEqual:@"install-deb"] ? @"%@ was installed." : @"%@ was updated.", name);
}
- (NSString *)notDone:(StoreTransactionPreview *)preview {
    NSString *action = [preview action], *name = [self nameOfTarget:preview];
    if ([[preview batchTargets] count] > 1)
        return F([action isEqual:@"remove-pkg"] ? @"%@ weren’t removed." :
            [action isEqual:@"install-pkg"] ? @"%@ weren’t installed." : @"%@ weren’t updated.", name);
    if ([action isEqual:@"add-repo"]) return @"The app source wasn’t added.";
    if ([action isEqual:@"remove-repo"]) return @"The app source wasn’t removed.";
    if ([action isEqual:@"fwupd-refresh"]) return @"Store couldn’t check for device updates.";
    if ([action isEqual:@"fwupd-update-all"]) return @"Your devices weren’t updated.";
    return F([action isEqual:@"remove-pkg"] ? @"%@ wasn’t removed." :
        [action isEqual:@"install-pkg"] || [action isEqual:@"install-deb"] ? @"%@ wasn’t installed." : @"%@ wasn’t updated.", name);
}
- (NSString *)liveTransactionHeading {
    if (sourceApplying) return [job label];
    if ([self isUpdateAll:pending]) return [self updateAllHeading];
    if ([self isFinishing:pending]) return [self finishHeading];
    if (cancelingAuth || cancelingWait) return @"Canceling…";
    switch (txPhase) {
        case StoreTxPhaseAuthorizing: return @"Waiting for your password";
        case StoreTxPhaseWaitingLock: return @"Waiting for another installation to finish";
        default: {
            NSString *title = [self doing:pending];
            if ([[pending action] hasPrefix:@"fwupd-"])
                return txTotal > 1 ? F(@"%@ · %ld of %ld", title, (long)txCompleted, (long)txTotal) : title;
            return txTotal > 0 ? F(@"%@ · %ld%%", title, (long)txCompleted) : title;
        }
    }
}
- (NSString *)liveApplyingSummary {
    if (sourceApplying) return sourceProgress ? F(@"%@ · %@", [job label], sourceProgress) : [job label];
    if ([self isUpdateAll:pending]) return [self updateAllSummary];
    if ([self isFinishing:pending]) return [self finishSummary];
    if (cancelingAuth || cancelingWait) return @"Canceling…";
    NSString *title = [self doing:pending];
    if (cancelTooLate) title = F(@"%@ · %@", title, kCancelTooLate);
    NSTimeInterval elapsed = txStartedAt > 0 ? MAX(0.0, LMMotionNow() - txStartedAt) : 0.0;
    switch (txPhase) {
        case StoreTxPhaseAuthorizing:
            return elapsed >= 12.0 ? F(@"%@ · Waiting for your password. The question may be behind another window.", title)
                                   : F(@"%@ · Waiting for your password…", title);
        case StoreTxPhaseWaitingLock: return F(@"%@ · Waiting for another installation to finish…", title);
        case StoreTxPhaseVerifying: return F(@"%@ · Getting ready…", title);
        case StoreTxPhaseDownloading:
            return txTotal > 0 ? F(@"%@ · Downloading, %ld%%", title, (long)txCompleted) : F(@"%@ · Downloading…", title);
        default:
            return txTotal > 1 && ![[pending action] hasPrefix:@"fwupd-"] ? F(@"%@ · %ld%%", title, (long)txCompleted)
                                                                          : F(@"%@…", title);
    }
}
// While another package manager is at work. Before the helper has begun it
// waits up to ten minutes and can be told to stop. Once it has begun, APT
// itself waits for a lock taken in between.
- (NSString *)lockWaitGuidance:(NSString *)goesOn {
    NSString *first = F(@"Another program is installing software right now, usually this computer’s own automatic updates. %@ by itself when that finishes.", goesOn);
    if (txCommitted) return first;
    return F(@"%@ Nothing has been changed yet%@. If it is still busy after ten minutes, Store stops without changing anything.",
        first, [job canStop] ? @", and Cancel stops here" : @"");
}
// A cancel the helper did not take, because it had begun.
- (NSString *)cancelTooLateNote {
    return cancelTooLate ? @"Cancel came a moment too late: the installation had begun, and stopping it part-way would leave software half installed.\n" : @"";
}
- (NSString *)liveTransactionGuidance {
    if (sourceApplying) return @"You can close Store. Activity will show how the change finishes.";
    if ([self isUpdateAll:pending]) return [self updateAllGuidance];
    if ([self isFinishing:pending]) return [self finishGuidance];
    NSTimeInterval now = LMMotionNow();
    NSTimeInterval elapsed = txStartedAt > 0 ? MAX(0.0, now - txStartedAt) : 0.0;
    NSTimeInterval quiet = txLastUpdateAt > 0 ? MAX(0.0, now - txLastUpdateAt) : elapsed;
    if (cancelingAuth || cancelingWait) return @"Stopping before anything is changed.";
    switch (txPhase) {
        case StoreTxPhaseAuthorizing:
            return elapsed >= 12.0
                ? @"Look for the password question behind your other windows. Nothing has been changed yet, and Cancel stops here."
                : @"Type an administrator’s password in the window that opened. Nothing has been changed yet, and Cancel stops here.";
        case StoreTxPhaseWaitingLock: return [self lockWaitGuidance:@"Store goes on"];
        case StoreTxPhaseVerifying: return @"Store is checking that this is still exactly what you agreed to.";
        case StoreTxPhaseDownloading: return @"You can keep using the computer. Keep it connected to the internet until this finishes.";
        default:
            if ([[pending action] hasPrefix:@"fwupd-"])
                return @"Don’t turn off or unplug the computer or the device until this finishes.";
            return F(@"%@%@You can keep using the computer. Don’t turn it off until this finishes.", [self cancelTooLateNote],
                quiet >= 15.0 ? @"This step is taking a while. That is normal for some apps. " : @"");
    }
}
- (NSString *)livePipelineText {
    if ([self isFinishing:pending]) return [self finishStages];
    NSString *action = [pending action];
    BOOL source = [action isEqual:@"add-repo"] || [action isEqual:@"remove-repo"], device = [action hasPrefix:@"fwupd-"];
    StoreAuthRoute route = txRoute;
    NSString *permission = txPhase == StoreTxPhaseAuthorizing ? @"●  Waiting for your password"
        : route == StoreAuthRouteSudo || route == StoreAuthRouteRoot ? @"✓  No password needed" : @"✓  Password accepted";
    if (source || device)
        return F(@"%@\n%@  %@", permission, txPhase < (device ? StoreTxPhaseApplying : StoreTxPhaseDownloading) ? @"○" : @"●",
            [self doing:pending]);
    BOOL waiting = txPhase == StoreTxPhaseWaitingLock, loading_ = txPhase == StoreTxPhaseDownloading,
        putting = txPhase == StoreTxPhaseApplying;
    NSMutableString *text = [NSMutableString stringWithString:permission];
    if (waiting) [text appendString:@"\n●  Waiting for another installation to finish"];
    if (![action isEqual:@"remove-pkg"] && ![[pending targetPath] length])
        [text appendFormat:@"\n%@  Download%@", putting ? @"✓" : loading_ ? @"●" : @"○",
            loading_ && txTotal > 0 ? F(@" · %ld%%", (long)txCompleted) : @""];
    [text appendFormat:@"\n%@  %@%@", putting ? @"●" : @"○", [self doing:pending],
        putting && txTotal > 0 ? F(@" · %ld%%", (long)txCompleted) : @""];
    return text;
}
- (void)renderLiveTransactionOnPage {
    if (!job || !applying || ([self hasPackageWork] && ![self runningChangeFor:detailPackage])) return;
    [page infoCard:@"live-tx"
             title:[self liveTransactionHeading]
              body:[self liveTransactionGuidance]
            accent:YES];
    [page beginActions];
    [page action:@"Show Activity" selector:@selector(showActivity:) key:@"live.activity"
            icon:LMIconDocument primary:NO];
    if ([job canStop]) {
        [page action:@"Cancel" selector:@selector(stop:) key:@"live.cancel"
                icon:LMIconClose primary:NO];
    }
    if ([self canStopSetupStep]) {
        [page action:F(@"Stop Setting Up %@", txUnit) selector:@selector(stopSetupStep:) key:@"live.stopstep"
                icon:LMIconClose primary:NO];
    }
    NSTimeInterval quiet = txLastUpdateAt > 0 ? MAX(0.0, LMMotionNow() - txLastUpdateAt) : 0.0;
    if ((txPhase == StoreTxPhaseWaitingLock || quiet >= 15.0) && [activityMonitorLaunchArguments() count]) {
        [page action:@"Activity Monitor" selector:@selector(openActivityMonitor:) key:@"live.monitor"
                icon:LMIconForward primary:NO];
    }
    [page endActions];
}
- (void)openActivityMonitor:(id)sender {
    (void)sender;
    NSArray *args = activityMonitorLaunchArguments();
    if (![args count]) return;
    @try {
        [NSTask launchedTaskWithLaunchPath:[args firstObject]
                                 arguments:[args subarrayWithRange:NSMakeRange(1, [args count] - 1)]];
    } @catch (NSException *error) {
        (void)error;
    }
}
- (void)copyTransactionLog:(id)sender {
    (void)sender;
    NSString *text = (job && [txLiveOutput length]) ? txLiveOutput : diagnostic;
    if (![text length]) return;
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    [pb declareTypes:[NSArray arrayWithObject:NSStringPboardType] owner:nil];
    [pb setString:text forType:NSStringPboardType];
    LMAnnounce(status, @"Copied the log.");
}
- (void)revealProgress:(LMActivity *)activity {
    if (activity != job) return;
    showProgress = YES;
    if (inspecting && ![pageScroll isHidden]) [self updatePage];
    [self updateStatus];
}
- (void)beginJob:(NSString *)label canStop:(BOOL)safe {
    NSAssert(!job, @"Concurrent Store transaction");
    batchUnfinished = finishLeft = NO;
    replace(&issueEdition, nil);
    job = [LMActivity begin:label owner:self show:@selector(reopen:) stop:safe ? @selector(cancelJob:) : NULL];
    [job setAppIdentifier:@"org.lumenstep.store"];
    if (applying) showProgress = YES;
    else [self performSelector:@selector(revealProgress:) withObject:job afterDelay:LMTimeActivityDelay / 1000.0];
    [self layoutMainWindow];
    LMAnnounce(status, label);
}
- (void)finishJob {
    [self stopTxPulseTimer];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(revealProgress:) object:job];
    LMActivity *done = job;
    job = nil;
    showProgress = canceling = cancelingAuth = cancelingWait = cancelTooLate = txCommitted = applying = inspecting = NO;
    txPhase = StoreTxPhaseNone;
    txCompleted = txTotal = txUnitsDone = 0;
    txStartedAt = txLastUpdateAt = 0;
    replace(&txStep, nil);
    replace(&txUnit, nil);
    replace(&txLockHolder, nil);
    replace(&txLiveOutput, nil);
    [done finish];
    [self layoutMainWindow];
    if (quitPending) {
        quitPending = NO;
        [NSApp performSelector:@selector(terminate:) withObject:self afterDelay:0];
    }
}
- (void)cancelJob:(LMActivity *)sender {
    if (sender != job || canceling || cancelingAuth || cancelingWait) return;
    if (!planningPackage && [requests objectForKey:@"review"]) { [self cancelSourceReview]; return; }
    if (applying) {
        // Before the password, the request is withdrawn. While the helper
        // waits for another package manager, it is asked to stop and answers
        // itself. At any other moment there is nothing that can be stopped.
        if ([backend cancelPendingAuthorization]) cancelingAuth = YES;
        else if ([backend cancelWaitingHelper]) cancelingWait = YES;
        else [sender stopFailed];
        if (getenv("LUMEN_STORE_TEST")) NSLog(@"Store: cancel asked auth=%d wait=%d", cancelingAuth, cancelingWait);
        [self layoutMainWindow];
        return;
    }
    canceling = YES;
    [self layoutMainWindow];
}
- (void)stop:(id)sender { [job stop:sender]; }
- (BOOL)discardCanceled {
    if (!canceling) return NO;
    replace(&pending, nil);
    replace(&outcome, @"Canceled. Nothing was changed.");
    [self finishJob];
    [self queueChangeCanceled];
    return YES;
}
- (void)recordFailure:(NSString *)message details:(NSString *)details {
    failed = YES;
    batchUnfinished = finishLeft = NO;
    replace(&outcome, message);
    replace(&diagnostic, details);
    [self layoutMainWindow];
    LMAnnounce(status, message);
}

- (void)updateStatus {
    LMPalette p = LMPaletteCurrent();
    NSString *liveJobSummary = nil;
    if (job) {
        if (applying) liveJobSummary = [self liveApplyingSummary];
        else if (canceling) liveJobSummary = @"Canceling…";
        else liveJobSummary = [job label];
        if ([waitingChanges count]) liveJobSummary = F(@"%@ queued  ·  %@", N([waitingChanges count]), liveJobSummary);
        [job setStatusText:liveJobSummary];
    }
    NSString *summary = job ? liveJobSummary :
        planningPackage ? F(@"Checking changes for %@…", [planningPackage displayName]) :
        loading ? @"Reading the list of apps…" :
        refreshing ? F(@"%@%@", listCount ? @"Checking for updates…" : @"Getting the list of apps…",
            refreshPercent > 0 ? F(@" %ld%%", (long)refreshPercent) : @"") :
        (firmwareLoading && activeCategory == StoreCategoryFirmware) ? @"Looking for devices…" :
        catalogError ?: outcome ?: [self idleStatus];
    BOOL warnIdleAuth = (job && applying && txPhase == StoreTxPhaseAuthorizing &&
                         txStartedAt > 0 && (LMMotionNow() - txStartedAt) >= 12.0);
    BOOL warnLock = (job && applying && txPhase == StoreTxPhaseWaitingLock);
    unsigned statusHex = (!job && (failed || catalogError)) ? p.critical :
        ((warnIdleAuth || warnLock) ? p.warning : p.muted);
    BOOL inlineIssue = !job && failed && !catalogError && summary == outcome &&
        ([issueEdition isEqual:[detailPackage name]] || [self needsSourceSetup] ||
         (activeCategory == StoreCategoryLocalDeb && !detailPackage && ![pageScroll isHidden]));
    // Keep the full issue in Activity and by the action that can resolve it.
    [status setTextColor:LMRawColor(statusHex)];
    [status setToolTip:inlineIssue ? nil : summary];
    [status setStringValue:LMFit(inlineIssue ? @"" : summary, MAX(1, NSWidth([status frame]) - LMSpace2),
        [NSDictionary dictionaryWithObject:[status font] forKey:NSFontAttributeName])];
    [cancel setHidden:![job canStop]];

    BOOL barActive = (job && showProgress) || (loading && catalogProgressVisible) ||
        (refreshing && refreshProgressVisible);
    BOOL awaitingExternal = (job && applying &&
        (txPhase == StoreTxPhaseAuthorizing || txPhase == StoreTxPhaseWaitingLock));
    NSUInteger doneUnits = 0;
    NSUInteger totalUnits = 0;
    if (job && applying && !awaitingExternal && txTotal > 0) {
        doneUnits = (NSUInteger)MAX(0, MIN(txCompleted, txTotal));
        totalUnits = (NSUInteger)txTotal;
    } else if (!job && !loading && refreshing && refreshPercent > 0) {
        doneUnits = (NSUInteger)MIN(refreshPercent, 100);
        totalUnits = 100;
    }
    BOOL waveWorking = barActive && !canceling && !cancelingAuth && !cancelingWait && !awaitingExternal;
    for (LMProgress *indicator in [NSArray arrayWithObjects:progress, activityProgress, nil]) {
        [indicator setCompleted:doneUnits total:totalUnits label:summary];
        [indicator setWorking:waveWorking];
        [indicator setActive:barActive && [[indicator window] isVisible]];
    }

    if (![activityWindow isVisible]) return;
    [activityPage begin:self scale:scale settle:0.0 rtl:rtl];
    NSString *actTitle = @"Store activity";
    if (job) {
        actTitle = applying ? [self liveTransactionHeading] : (canceling ? @"Canceling…" : @"Checking what will change");
    } else if (failed || catalogError) {
        actTitle = @"Something needs your attention";
    }
    [activityPage line:@"title" text:actTitle];
    // "Activity has the reason." sends a person here from the main window. Here it is left out.
    NSString *here = summary;
    for (NSString *pointer in [NSArray arrayWithObjects:kActivityHasReason, kActivityHasDetails, nil])
        here = [here stringByReplacingOccurrencesOfString:pointer withString:@""];
    if ([self hasPackageWork] && applying) {
        here = sourceApplying ? sourceProgress : [self liveTransactionGuidance];
    }
    if (![actTitle isEqual:here]) [activityPage line:@"meta" text:here];
    if ([self hasPackageWork] && applying && !sourceApplying && [txStep length] && ![txStep isEqual:here])
        [activityPage line:@"step" text:txStep];
    [self renderWaitingChanges];
    static NSString *said;
    if (getenv("LUMEN_STORE_TEST") && !job && ![here isEqual:said]) {
        replace(&said, here);
        NSLog(@"Store: activity says <%@>", here);
    }
    if (job) {
        if (sourceApplying && ![self hasPackageWork]) {
            [activityPage line:@"guidance" text:@"You can keep working. Leave the computer on until this finishes."];
        } else if (applying && ![self hasPackageWork]) {
            [activityPage infoCard:@"pipeline"
                             title:@"Progress"
                              body:[self livePipelineText]
                            accent:YES];
            [activityPage infoCard:@"guidance"
                             title:(txPhase == StoreTxPhaseAuthorizing) ? @"Action needed" :
                                   (txPhase == StoreTxPhaseWaitingLock) ? @"Another program is installing software" : @"What happens now"
                              body:[self liveTransactionGuidance]
                            accent:(txPhase == StoreTxPhaseAuthorizing || txPhase == StoreTxPhaseWaitingLock)];
        } else if (!applying) {
            [activityPage line:@"pending" text:canceling
                ? @"Store is stopping. Nothing will be changed."
                : @"Store is looking at what this needs. Nothing is changed yet."];
        }
        [activityPage beginActions];
        if ([job canStop]) {
            [activityPage action:@"Cancel" selector:@selector(stop:) key:@"stop"
                            icon:LMIconClose primary:NO];
        }
        if ([self canStopSetupStep]) {
            [activityPage action:F(@"Stop Setting Up %@", txUnit) selector:@selector(stopSetupStep:) key:@"stopstep"
                            icon:LMIconClose primary:NO];
        }
        if (applying && [txLiveOutput length]) {
            [activityPage action:@"Copy Log" selector:@selector(copyTransactionLog:) key:@"copylog"
                            icon:LMIconCopy primary:NO];
        }
        if (applying && [activityMonitorLaunchArguments() count]) {
            [activityPage action:@"Activity Monitor" selector:@selector(openActivityMonitor:) key:@"monitor"
                            icon:LMIconForward primary:NO];
        }
        [activityPage action:@"Show Store" selector:@selector(reopen:) key:@"return"
                        icon:-1 primary:NO];
        [activityPage endActions];
        if (applying && !sourceApplying) [self offerLog];
        if (applying && !sourceApplying && showLog) {
            [activityPage codeBlock:@"log" text:[txLiveOutput length] ? txLiveOutput :
                (txPhase == StoreTxPhaseAuthorizing
                    ? @"Nothing yet. The password comes first."
                    : @"Nothing yet.")];
        }
    } else {
        if (catalogError && outcome) [activityPage line:@"issue" text:outcome];
        if (!failed && !catalogError && storeRestoreVisible(self)) {
            [activityPage line:@"restore-receipt" text:@"Saved copy created before update"];
        }
        [activityPage beginActions];
        // Store has already read what is installed after trying to finish an
        // installation. What is left to do there is to pass the log on.
        if ((failed || catalogError) && !finishLeft) {
            [[activityPage action:@"Check Again" selector:@selector(recover:) key:@"recover"
                             icon:-1 primary:YES] setEnabled:!loading];
        }
        if (!failed && !catalogError && storeRestoreVisible(self)) {
            [[activityPage action:@"Open Restore LumenStep…" selector:@selector(openRestoreLumenStep:)
                             key:@"restore-open" icon:LMIconForward primary:NO]
                setEnabled:[StoreValidators hasSystemRestore]];
        }
        if ([diagnostic length]) {
            [activityPage action:@"Copy Log" selector:@selector(copyTransactionLog:) key:@"copylog"
                            icon:LMIconCopy primary:finishLeft];
        }
        if (failed && [activityMonitorLaunchArguments() count]) {
            [activityPage action:@"Activity Monitor" selector:@selector(openActivityMonitor:) key:@"monitor"
                            icon:LMIconForward primary:NO];
        }
        [activityPage action:@"Show Store" selector:@selector(reopen:) key:@"return"
                        icon:-1 primary:NO];
        [activityPage endActions];
        if (failed || catalogError) {
            [activityPage line:@"help" text:finishLeft ?
                @"What could be finished is finished. The details say what stopped the rest." :
                batchUnfinished ?
                @"Updates that were installed stay installed. The details say what stopped the others. When that is put right, choose Update System Software again." :
                needsReload ?
                @"Choose Check Again. Store then looks at what is installed now, and you can try again." :
                @"Nothing was changed."];
        }
        if ([diagnostic length]) {
            [self offerLog];
            if (showLog) [activityPage codeBlock:@"log" text:logForActivity(diagnostic)];
        }
    }
    [self renderChangeQueue];
    [activityPage end];
}

// What the package tools printed, for whoever wants it or helps with it.
- (void)offerLog {
    [activityPage action:showLog ? @"Hide Details" : @"Show Details" selector:@selector(toggleLog:) key:@"showlog"
                    icon:-1 primary:NO];
}
- (void)toggleLog:(id)sender {
    showLog = !showLog;
    [self updateStatus];
}

- (void)layoutActivity {
    NSRect bounds = [[activityWindow contentView] bounds];
    [activityScroll setFrame:NSMakeRect(0, 0, NSWidth(bounds), NSHeight(bounds) - LMSizeProgressHeight - LMSpace4)];
    [activityProgress setFrame:NSMakeRect(LMSpace6, NSHeight(bounds) - LMSizeProgressHeight - LMSpace2,
        NSWidth(bounds) - 2 * LMSpace6, LMSizeProgressHeight)];
}

- (void)showActivity:(id)sender {
    if (!activityWindow) {
        NSRect frame = NSMakeRect(0, 0, LMLayoutSettingsWidth, LMSizeSheet);
        activityWindow = [[LMDocumentWindow alloc] initWithContentRect:frame styleMask:NSTitledWindowMask |
            NSClosableWindowMask | NSResizableWindowMask | NSMiniaturizableWindowMask backing:NSBackingStoreBuffered defer:NO];
        [activityWindow setTitle:@"Store Activity"];
        [activityWindow setReleasedWhenClosed:NO];
        [activityWindow setContentMinSize:NSMakeSize(LMLayoutCompactMin, LMLayoutNavigationMin)];
        StoreActivityRoot *root = [[[StoreActivityRoot alloc] initWithFrame:frame] autorelease];
        [activityWindow setContentView:root];
        activityPage = [[[StorePage alloc] initWithFrame:frame] autorelease];
        activityScroll = pane(root, activityPage);
        activityProgress = [[[LMProgress alloc] initWithFrame:NSZeroRect] autorelease];
        [root addSubview:activityProgress];
        [self layoutActivity];
        [activityWindow setDelegate:self];
        [activityWindow center];
    }
    [activityWindow makeKeyAndOrderFront:nil];
    [activityWindow makeFirstResponder:activityPage];
    [self appearanceChanged:nil];
    [activityPage scrollPoint:NSZeroPoint];
}

- (BOOL)windowShouldClose:(NSWindow *)owner {
    if (owner == lightboxWindow) {
        lightboxLoadingFull = NO;
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(revealLightboxProgress) object:nil];
        [lightboxLoader setActive:NO];
        return YES;
    }
    LMReview *review = [LMReview activeIn:owner];
    if (review) { [review cancel:self]; return NO; }
    if (owner == window && planningPackage) [self cancelPackageReview:nil];
    if (job && owner == window) {
        if (!applying && ![self hasPackageWork]) [self stop:nil];
        [self showActivity:nil];
    } else if (job && owner == activityWindow && ![window isVisible]) [self reopen:nil];
    return YES;
}
- (NSApplicationTerminateReply)requestQuit {
    if ([LMReview activeIn:window]) { [[LMReview activeIn:window] cancel:self]; return NSTerminateCancel; }
    if (!job) {
        for (NSOperation *operation in [requests allValues]) {
            if ([operation isKindOfClass:[StoreWorker class]]) [(StoreWorker *)operation stopReading];
            else [operation cancel];
        }
        return NSTerminateNow;
    }
    if (applying || [self hasPackageWork]) [self showActivity:nil];
    else { quitPending = YES; [self stop:nil]; }
    return NSTerminateCancel;
}
- (void)recover:(id)sender {
    if (job || loading || ![self canNavigate]) return;
    [self reopen:nil];
    if ([[detailPackage localDebPath] length]) [self selectCategory:StoreCategoryLocalDeb];
    recovering = YES;
    [self refreshCatalog:nil];
    [self reloadApps];
    [self refreshFirmware:nil];
}
- (BOOL)application:(NSApplication *)app openFile:(NSString *)filename {
    if (job || ![self canNavigate] || !packageFile(filename)) return NO;
    [self inspectLocalDebPath:filename];
    return YES;
}
- (BOOL)openURLs:(NSArray *)urls {
    [self reopen:nil];
    if (![urls count]) return YES;
    BOOL opened = NO;
    for (NSString *entry in urls) {
        NSString *path = StoreDecodeLocalPath(entry);
        if ([path length] && [self application:NSApp openFile:path]) opened = YES;
    }
    return opened;
}
- (void)openLocal:(id)sender {
    if (job || ![self canNavigate]) return;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setAllowsMultipleSelection:NO];
    [panel setCanChooseDirectories:NO];
    [panel setTitle:@"Open a File"];
    if ([panel runModal] == NSOKButton) [self inspectLocalDebPath:[[panel filenames] firstObject]];
}
- (void)inspectLocalDebPath:(NSString *)path {
    if (job || ![self canNavigate]) return;
    [self selectCategory:StoreCategoryLocalDeb];
    if (flatpakFile(path)) { [self inspectFlatpak:path]; return; }
    inspecting = YES;
    [self beginJob:@"Checking the file…" canStop:YES];
    [backend inspectLocalDebAsync:path];
}
- (void)backend:(StoreAPTBackend *)b didInspectLocalDeb:(StorePackage *)pkg
        preview:(StoreTransactionPreview *)preview error:(NSString *)error {
    if (!inspecting || [self discardCanceled]) return;
    [self finishJob];
    if (pkg) {
        replace(&detailPackage, pkg);
        replace(&localPreview, preview);
        [self triggerPageSettle];
        [self layoutMainWindow];
        [page scrollPoint:NSZeroPoint];
        [window makeFirstResponder:page];
    } else [self recordFailure:error ?: @"Store can’t read this file. It may be damaged. Download it again, or choose another file." details:nil];
    if (getenv("LUMEN_STORE_TEST")) NSLog(@"Store: local-deb pkg=%@ ok=%d", [pkg name], [preview isOk]);
}
- (void)addSource:(id)sender {
    if (job || ![self canNavigate]) return;
    [window makeFirstResponder:nil];
    editingRepo = YES;
    [self triggerPageSettle];
    [self layoutMainWindow];
    if (getenv("LUMEN_STORE_TEST")) NSLog(@"Store: repository form");
    [window makeFirstResponder:[form fieldForKey:@"id"]];
}
- (void)chooseKey:(id)sender {
    if (![self canNavigate]) return;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setAllowsMultipleSelection:NO];
    [panel setCanChooseDirectories:NO];
    if ([panel runModal] == NSOKButton) [[form fieldForKey:@"key"] setStringValue:[[panel filenames] firstObject]];
}
- (BOOL)canPlan { return !job && [self canNavigate] && !loading && !refreshing && !catalogError && !needsReload && catalogLoaded; }
- (BOOL)canPlanFirmware { return !job && [self canNavigate] && !firmwareLoading && !needsReload && firmwareInstalled; }
- (void)installFwupd:(id)sender {
    if (![self canPlan] || ![packagesByName objectForKey:@"fwupd"]) return;
    [self beginJob:@"Checking what’s needed…" canStop:YES];
    [backend previewPackageActionAsync:@"install-pkg" packageName:@"fwupd"];
}
- (void)checkFirmwareUpdates:(id)sender {
    if (![self canPlanFirmware]) return;
    BOOL offline = (getenv("LUMEN_STORE_OFFLINE") != NULL && strcmp(getenv("LUMEN_STORE_OFFLINE"), "1") == 0);
    if (offline) {
        replace(&firmwareStatus, @"You’re offline. These are the updates found last time.");
        [self refreshFirmware:nil];
        return;
    }
    [self beginJob:@"Getting ready to look for device updates…" canStop:YES];
    [backend previewFirmwareRefreshAsync];
}
- (void)updateFirmwareDevice:(id)sender {
    if (![self canPlanFirmware]) return;
    NSInteger idx = [sender respondsToSelector:@selector(tag)] ? [sender tag] : -1;
    if (idx < 0 || idx >= (NSInteger)[firmwareDevices count]) return;
    StoreFirmwareDevice *dev = [firmwareDevices objectAtIndex:(NSUInteger)idx];
    if (![dev hasUpdate]) return;
    [self beginJob:F(@"Checking the update for %@…", [dev name]) canStop:YES];
    [backend previewFirmwareUpdateAsync:dev];
}
- (void)updateAllFirmware:(id)sender {
    if (![self canPlanFirmware] || firmwareUpdateCount == 0) return;
    [self beginJob:@"Checking the device updates…" canStop:YES];
    [backend previewFirmwareUpdateAllAsync:firmwareDevices];
}
- (void)submitForm:(LMForm *)sender {
    if (![self canPlan] || !editingRepo) { [form showResult:@"Store is busy. Look in Activity, then try again."]; return; }
    [self beginJob:@"Checking the key file…" canStop:YES];
    [backend previewAddRepoAsync:[form stringForKey:@"id"] uri:[form stringForKey:@"uri"]
        suite:[form stringForKey:@"suite"] components:[form stringForKey:@"components"]
        keyringPath:[form stringForKey:@"key"]];
}
- (void)removeSource:(NSButton *)sender {
    if (![self canPlan] || [sender tag] < 0 || [sender tag] >= (NSInteger)[repositories count]) return;
    StoreRepository *r = [repositories objectAtIndex:[sender tag]];
    if (![r isManagedByStore]) return;
    [self beginJob:@"Checking the source…" canStop:YES];
    [backend previewRemoveRepoAsync:[r repoId]];
}
- (void)change:(id)sender {
    if ([detailPackage edition]) {
        [self requestChange:[detailPackage isInstalled] ? @"update" : @"install"]; return;
    }
    if (!(localPreview ? [self canPlan] : [self canQueuePackage:detailPackage]) || [self blockedByUnfinished:localPreview != nil]) return;
    if (localPreview) { [self showReview:localPreview]; return; }
    [self beginPackageReview:detailPackage];
    [backend previewPackageActionAsync:[detailPackage isInstalled] ? @"upgrade-pkg" : @"install-pkg"
        packageName:[detailPackage name]];
}
- (void)remove:(id)sender {
    if ([detailPackage edition]) { [self requestChange:@"remove"]; return; }
    if (![self canQueuePackage:detailPackage] || ![detailPackage isInstalled] || [self blockedByUnfinished:NO]) return;
    [self beginPackageReview:detailPackage];
    [backend previewPackageActionAsync:@"remove-pkg" packageName:[detailPackage name]];
}
- (void)backend:(StoreAPTBackend *)b didPreparePreview:(StoreTransactionPreview *)preview {
    if (planningPackage) {
        BOOL discard = cancelPlanning || ![window isVisible] || ![[planningPackage name] isEqual:[preview targetName]];
        [self endPackageReview];
        if (discard || (!job && [self offerRepairInstead:preview])) return;
        if (![preview isOk]) {
            NSString *reason = F(@"%@ %@", [self notDone:preview], [preview errorMessage]);
            if ([self hasPackageWork]) {
                [sourceErrors setObject:reason forKey:F(@"review.%@", [preview targetName])];
                [self updatePage];
                LMAnnounce(status, reason);
            } else {
                [self recordFailure:reason details:[preview rawOutput]];
                [self showActivity:nil];
            }
        } else [self showReview:preview];
        return;
    }
    if (!job || applying || pending || [self discardCanceled]) return;
    [self finishJob];
    if ([self explainUpdateAllStop:preview] || [self explainRepairStop:preview] ||
        [self offerRepairInstead:preview]) return;
    if (![preview isOk]) {
        if (editingRepo) [form showResult:[preview errorMessage]];
        NSString *why = [preview errorMessage];
        if ([[preview action] hasSuffix:@"-pkg"]) why = F(@"%@ %@", [self notDone:preview], why);
        [self recordFailure:why details:[preview rawOutput]];
        [self showActivity:nil];
        return;
    }
    [self showReview:preview];
}
// The same size and name formatting used for system updates.
static NSString *batchEntryName(NSString *entry);
static NSString *batchSizes(StoreTransactionPreview *preview);

// Keep the exact simulation available to inspect and copy. Opening the
// disclosure never requests another plan or changes the approved target.
static NSString *packagePlanDetails(StoreTransactionPreview *preview) {
    NSMutableString *body = [NSMutableString stringWithFormat:@"Remove %@   ·   Install %@   ·   Update %@",
        N([[preview toRemove] count]), N([[preview toInstall] count]), N([[preview toUpgrade] count])];
    // Put the requested package first even in very large plans. APT
    // also emits Conf for ordinary installs. Call those out once.
    NSString *prefix = F(@"%@ ", [preview targetName]);
    NSArray *groups = [NSArray arrayWithObjects:[preview toRemove], [preview toInstall], [preview toUpgrade], nil];
    NSArray *titles = [NSArray arrayWithObjects:@"Remove", @"Install", @"Update", nil];
    NSMutableSet *configured = [NSMutableSet set];
    NSMutableString *dependencies = [NSMutableString string];
    for (NSUInteger i = 0; i < [groups count]; i++) {
        NSMutableArray *others = [NSMutableArray array];
        for (NSString *entry in [groups objectAtIndex:i]) {
            if (i) [configured addObject:[[entry componentsSeparatedByString:@" "] firstObject]];
            if ([entry hasPrefix:prefix]) [body appendFormat:@"\n\n%@ %@", [titles objectAtIndex:i], entry];
            else [others addObject:entry];
        }
        if ([others count]) [dependencies appendFormat:@"\n\nAlso %@\n%@",
            [[titles objectAtIndex:i] lowercaseString], [others componentsJoinedByString:@"\n"]];
    }
    [body appendString:@"\n\nParts of an installation run as administrator and can restart services."];
    if ([[preview targetPath] length])
        [body appendFormat:@"\n\nFile from outside your app sources\n%@\nSHA-256  %@", [preview targetPath], [preview digest]];
    else [body appendString:@"\n\nEverything comes from your app sources and is checked against their keys."];
    [body appendString:dependencies];
    NSMutableArray *configure = [NSMutableArray array];
    for (NSString *line in [[preview plan] componentsSeparatedByString:@"\n"]) {
        if (![line hasPrefix:@"Conf "]) continue;
        NSString *entry = [line substringFromIndex:5];
        if (![configured containsObject:[[entry componentsSeparatedByString:@" "] firstObject]])
            [configure addObject:entry];
    }
    if ([configured count]) [body appendString:@"\n\nWhat is installed and updated is also set up."];
    if ([configure count]) [body appendFormat:@"\n\nAlso set up\n%@", [configure componentsJoinedByString:@"\n"]];
    for (NSString *info in [NSArray arrayWithObjects:[preview downloadSummary], [preview diskSummary], nil])
        if ([info length]) [body appendFormat:@"\n%@", info];
    return body;
}

- (void)showReview:(StoreTransactionPreview *)preview {
    NSString *action = [preview action];
    if (![self canReviewPreview:preview] || ![preview isOk]) return;
    if ([action isEqual:@"add-repo"]) {
        NSString *csv = nil;
        [StoreValidators isValidComponents:[form stringForKey:@"components"] normalizedCSV:&csv];
        if (![[preview repoId] isEqual:[form stringForKey:@"id"]] ||
            ![[preview repoURI] isEqual:[form stringForKey:@"uri"]] ||
            ![[preview repoSuite] isEqual:[form stringForKey:@"suite"]] ||
            ![[preview repoComponents] isEqual:csv] ||
            ![[preview repoKeyringPath] isEqual:[form stringForKey:@"key"]]) {
            [form showResult:@"The form changed while Store was checking. Choose Continue again."];
            return;
        }
    }
    BOOL simulation = getenv("LUMEN_STORE_PREVIEW") != NULL;
    NSString *question = [self isUpdateAll:preview] ? @"Update System Software?" : F(@"%@?", [preview title]);
    NSString *details = nil;
    NSString *scope = [self authorizationScopeFor:action];
    NSString *verb = @"Install";
    NSMutableString *body = [NSMutableString stringWithString:scope];
    if (simulation && ([action isEqual:@"install-pkg"] || [action isEqual:@"install-deb"] ||
                       [action isEqual:@"remove-pkg"] || [action isEqual:@"upgrade-pkg"]))
        [body insertString:@"For everyone on this computer. " atIndex:0];
    // APT estimates cover only system packages. Say when an app comes
    // from the Snap Store too, including a wrapper pulled in as a dependency.
    for (NSArray *changes in [NSArray arrayWithObjects:[preview toInstall], [preview toUpgrade], nil]) {
        for (NSString *entry in changes) {
            NSString *name = [[entry componentsSeparatedByString:@" "] firstObject];
            StorePackage *pkg = [[preview targetPath] length] && [name isEqual:[preview targetName]] ?
                detailPackage : [packagesByName objectForKey:name];
            if ([pkg installsSnap])
                [body appendFormat:@"\n\n%@", [self snapNoticeForPackage:pkg]];
        }
    }
    if ([action isEqual:@"remove-pkg"] && [[packagesByName objectForKey:[preview targetName]] installsSnap])
        [body appendString:@"\n\nThe app itself may stay installed. Look for it in Installed."];
    if ([action isEqual:@"add-repo"]) {
        verb = @"Add Source";
        [body appendFormat:@"\n\n%@ will be able to install and replace any software on this computer. Only add it if you trust its publisher, and if the fingerprint of its key matches the one they publish.%@",
            hostsOf([preview repoURI]), keyFingerprint([preview keySummary])];
        details = F(@"%@\n\n%@", [preview repoURI], [preview rawOutput]);
    } else if ([action isEqual:@"remove-repo"]) {
        verb = @"Remove Source";
        [body appendString:@"\n\nApps you installed from it stay, but may stop getting updates."];
        details = F(@"%@\n%@", [preview repoURI], [preview rawOutput]);
    } else if ([action isEqual:@"fwupd-refresh"]) {
        verb = @"Check Now";
        [body appendString:@"\n\nStore gets the current list of updates and compares it with your devices. Nothing is updated yet."];
        details = @"Downloads signed metadata from the Linux Vendor Firmware Service (LVFS) with fwupdmgr refresh.";
    } else if ([action isEqual:@"fwupd-update"]) {
        verb = @"Update";
        NSString *vendor = [[preview firmwareVendor] length] ? F(@" (%@)", [preview firmwareVendor]) : @"";
        [body appendFormat:@"\n\n%@%@ goes from version %@ to %@.",
            [preview targetName], vendor, [preview firmwareCurrentVersion], [preview firmwareTargetVersion]];
        if ([[preview downloadSummary] length]) [body appendFormat:@" The download is %@.", [preview downloadSummary]];
        details = F(@"Device  %@%@", [preview firmwareDeviceId],
            [[preview firmwareRemote] length] ? F(@"\nSource  %@", [preview firmwareRemote]) : @"");
        [body appendString:@"\n\nDon’t turn off or unplug the computer or the device until this finishes. Stopping part-way can damage it."];
        if ([preview firmwareNeedsShutdown]) {
            [body appendString:@"\n\nThe computer must shut down to finish the update."];
        } else if ([preview firmwareNeedsReboot]) {
            [body appendString:@"\n\nThe update finishes the next time you restart the computer."];
        }
        if ([preview firmwareACMissing]) {
            [body appendString:@"\n\nThe power adapter isn’t connected. Plug it in first."];
        } else if ([preview firmwareRequiresAC]) {
            [body appendString:@"\n\nKeep the power adapter plugged in."];
        }
        if ([[preview firmwareUpdateSummary] length]) {
            [body appendFormat:@"\n\nWhat is new\n%@", [preview firmwareUpdateSummary]];
        }
    } else if ([action isEqual:@"fwupd-update-all"]) {
        verb = @"Update All";
        [body appendString:@"\n"];
        for (NSString *item in [preview firmwarePlanItems])
            [body appendFormat:@"\n%@", [[item componentsSeparatedByString:@"\n"] firstObject]];
        details = [[preview firmwarePlanItems] componentsJoinedByString:@"\n\n"];
        [body appendString:@"\n\nDon’t turn off or unplug the computer or the device until this finishes. Stopping part-way can damage it."];
        if ([preview firmwareNeedsShutdown]) {
            [body appendString:@"\n\nThe computer must shut down to finish."];
        } else if ([preview firmwareNeedsReboot]) {
            [body appendString:@"\n\nThe updates finish the next time you restart the computer."];
        }
        if ([preview firmwareACMissing]) {
            [body appendString:@"\n\nThe power adapter isn’t connected. Plug it in first."];
        } else if ([preview firmwareRequiresAC]) {
            [body appendString:@"\n\nKeep the power adapter plugged in."];
        }
    } else if ([self isUpdateAll:preview]) {
        verb = @"Update";
        [body appendFormat:@"\n\n%@", [self updateAllExplanation:preview]];
    } else if ([action isEqual:@"repair"]) {
        verb = @"Finish Installing";
        [body appendFormat:@"\n\n%@", [self repairExplanation:preview]];
    } else {
        if ([action isEqual:@"remove-pkg"]) verb = @"Remove";
        if ([action isEqual:@"upgrade-pkg"]) verb = @"Update";
        NSString *target = [preview targetName];
        NSString *name = [self nameOfTarget:preview];
        question = F(@"%@ %@?", verb, name);
        BOOL file = [[preview targetPath] length] > 0;
        if (file) {
            [body appendFormat:@"\n\nFrom the file “%@”. Only go on if you trust whoever made it. It can change anything on this computer.", [[preview targetPath] lastPathComponent]];
        }
        // A removal is a consequence, even when APT calls it a dependency.
        NSMutableArray *removed = [NSMutableArray array];
        for (NSString *entry in [preview toRemove]) {
            NSString *other = batchEntryName(entry);
            if (![other isEqual:target] || ![action isEqual:@"remove-pkg"])
                [removed addObject:[StoreValidators humanDisplayNameForPackage:other]];
        }
        if ([removed count])
            [body appendFormat:@"\n\nThis will also remove %@.", namesInWords(removed, [removed count], nil)];
        NSString *sizes = batchSizes(preview);
        if ([sizes length]) [body appendFormat:@"\n\n%@", sizes];
        details = packagePlanDetails(preview);
    }
    replace(&reviewPreview, preview);
    LMReview *sheet = [LMReview presentIn:window header:LMHeaderClass() ? LMSizeHeader : 0
        title:question explanation:body confirm:simulation ? nil : verb target:self action:@selector(reviewed:)];
    // Removing software or a source is the loss this sheet confirms. Installing and checking lose nothing.
    [sheet setConstructive:![verb hasPrefix:@"Remove"] && ![[preview toRemove] count]];
    [sheet offerDetails:details];
    if ([self isUpdateAll:preview]) {
        // The names and versions of every package, for whoever asks. A preview has no second button to ask with.
        if (batchExpanded || simulation) [sheet setDocument:[self updateAllDocument:preview]];
        [sheet offerAlternative:batchExpanded ? @"Show Less" : @"Show All Updates"];
    }
    [sheet setTextScale:scale touch:touch rightToLeft:rtl];
    if (sheet) [self layoutMainWindow];
    else replace(&reviewPreview, nil);
    if (getenv("LUMEN_STORE_TEST")) NSLog(@"Store: preview-ready action=%@ target=%@ route=%@", action,
        [preview targetName], [self authorizationRouteName]);
}
- (void)reviewed:(LMReview *)review {
    if ([review choseAlternative] && [self isUpdateAll:reviewPreview]) {
        // The same frozen plan, shown with more or less of its detail.
        StoreTransactionPreview *same = [[reviewPreview retain] autorelease];
        batchExpanded = !batchExpanded;
        replace(&reviewPreview, nil);
        [self showReview:same];
        return;
    }
    if (![review confirmed] || !reviewPreview || getenv("LUMEN_STORE_PREVIEW") ||
        ![self canReviewPreview:reviewPreview]) {
        replace(&reviewPreview, nil);
        [self refreshAfterQueue];
        [self layoutMainWindow];
        return;
    }
    if ([self isCatalogChange:reviewPreview]) {
        [self enqueuePackagePreview:reviewPreview];
        replace(&reviewPreview, nil);
        return;
    }
    replace(&pending, reviewPreview);
    replace(&reviewPreview, nil);
    [self beginJob:@"Checking once more…" canStop:YES];
    [backend checkTransactionAsync:pending];
}
- (BOOL)saveCheckpointForPreview:(StoreTransactionPreview *)preview issue:(NSString *)issue {
    if (!issue) {
        replace(&recoveryRecord, nil);
        return [checkpoint flush:[NSDictionary dictionary]];
    }
    NSMutableDictionary *dict = [NSMutableDictionary dictionaryWithObject:issue forKey:@"issue"];
    if ([[preview action] length]) [dict setObject:[preview action] forKey:@"action"];
    if ([[preview targetName] length]) [dict setObject:[preview targetName] forKey:@"target"];
    if ([[preview title] length]) [dict setObject:[preview title] forKey:@"title"];
    if ([[preview batchTargets] count]) [dict setObject:[preview batchTargets] forKey:@"batchTargets"];
    if ([self isUpdateAll:preview]) [dict setObject:[self updateAllTargets:preview] forKey:@"targets"];
    if (applying == NO) [dict setObject:[NSNumber numberWithBool:YES] forKey:@"unsure"];
    replace(&recoveryRecord, dict);
    return [checkpoint flush:dict];
}
- (BOOL)saveIssue:(NSString *)issue {
    return [self saveCheckpointForPreview:pending issue:issue];
}
- (void)backend:(StoreAPTBackend *)b checked:(StoreTransactionPreview *)preview current:(BOOL)current {
    if (pending != preview || !job || applying || [self discardCanceled]) return;
    [self finishJob];
    NSString *uncertain = [self isFinishing:preview] ? @"Store was closed before the installation was finished."
        : F(@"Store was closed before it could see how this ended: %@.", [self doing:preview]);
    if (!current || ![self saveCheckpointForPreview:preview issue:uncertain]) {
        replace(&pending, nil);
        needsReload = current || ![self hasPackageWork];
        if (!current && [self hasPackageWork]) queueRefresh = YES;
        [self recordFailure:current ? @"Nothing was changed. Store could not write to your home folder. Free up some space, then try again." :
            @"Nothing was changed. The software lists or the file changed while you were deciding. Choose Check Again, then try again." details:nil];
        [self queueChangeFinished:NO];
        if (!job && ![LMReview activeIn:window]) [self showActivity:nil];
        return;
    }
    applying = YES;
    [self setRestoreReceiptVisible:NO];
    cancelingAuth = cancelingWait = cancelTooLate = txCommitted = stopAsked = NO;
    // A later review can discover a new policy while this job is running.
    BOOL usesPolkit = [backend requiresPolkitAuthorization];
    txRoute = usesPolkit ? StoreAuthRoutePolkit : [backend authorizationRoute];
    txPhase = usesPolkit ? StoreTxPhaseAuthorizing : StoreTxPhaseVerifying;
    txCompleted = txTotal = 0;
    txStartedAt = txLastUpdateAt = LMMotionNow();
    replace(&txStep, usesPolkit ? @"Waiting for your password…" : @"Checking once more…");
    replace(&txLockHolder, nil);
    replace(&txLiveOutput, nil);
    [self startTxPulseTimer];
    [self beginJob:[self liveApplyingSummary] canStop:usesPolkit];
    [backend executeTransactionAsync:preview];
}
- (void)backend:(StoreAPTBackend *)b didUpdateTransaction:(StoreTransactionPreview *)preview
           info:(NSDictionary *)info {
    if (!applying || preview != pending || !job) return;
    txLastUpdateAt = LMMotionNow();
    StoreTxPhase earlier = txPhase;
    if ([info objectForKey:@"phase"]) txPhase = [[info objectForKey:@"phase"] intValue];
    if (getenv("LUMEN_STORE_TEST") && txPhase != earlier && txPhase == StoreTxPhaseWaitingLock)
        NSLog(@"Store: waiting for another package manager holder=%@", [info objectForKey:@"lockHolder"]);
    if ([info objectForKey:@"completed"]) txCompleted = [[info objectForKey:@"completed"] integerValue];
    if ([info objectForKey:@"total"]) txTotal = [[info objectForKey:@"total"] integerValue];
    if ([info objectForKey:@"step"]) replace(&txStep, [info objectForKey:@"step"]);
    replace(&txLockHolder, [info objectForKey:@"lockHolder"]);
    if ([info objectForKey:@"liveOutput"]) replace(&txLiveOutput, [info objectForKey:@"liveOutput"]);
    txUnitsDone = [[info objectForKey:@"unitsDone"] integerValue];
    if (![txUnit isEqual:[info objectForKey:@"unit"]]) stopAsked = NO;
    replace(&txUnit, [info objectForKey:@"unit"]);

    BOOL helperStarted = [[info objectForKey:@"helperStarted"] boolValue];
    txCommitted = [[info objectForKey:@"committed"] boolValue];
    // Cancel is offered before the password, and again while the helper waits
    // for another package manager and says it is listening. The helper has
    // the last word: a cancel it did not take is said, and the run goes on.
    BOOL waiting = helperStarted && !txCommitted && txPhase == StoreTxPhaseWaitingLock &&
        [[info objectForKey:@"listening"] boolValue];
    if (cancelingWait && txCommitted) {
        cancelingWait = NO;
        cancelTooLate = YES;
        if (getenv("LUMEN_STORE_TEST")) NSLog(@"Store: cancel came too late");
        LMAnnounce(status, @"It had already begun, so it was not canceled.");
    }
    if (helperStarted && !cancelingWait && [job canStop] != waiting) {
        cancelingAuth = NO;
        [self transitionJobLabel:[self liveApplyingSummary] canStop:waiting];
    }
    if (txTotal > 0 && txPhase != StoreTxPhaseAuthorizing && txPhase != StoreTxPhaseWaitingLock) {
        [job setProgressCompleted:txCompleted total:txTotal];
    } else {
        [job setProgressCompleted:0 total:0];
    }
    if (![pageScroll isHidden] && (![self hasPackageWork] || [self runningChangeFor:detailPackage])) [self updatePage];
    [self updateStatus];
}
- (void)backend:(StoreAPTBackend *)b didFinishTransaction:(StoreTransactionPreview *)preview
         status:(int)code output:(NSString *)output {
    if (!applying || preview != pending) return;
    NSString *action = [preview action];
    BOOL isFwupdAction = [action hasPrefix:@"fwupd-"];
    BOOL installedFwupd = ([action isEqual:@"install-pkg"] && [[preview targetName] isEqual:@"fwupd"]);
    if (kinds && !code && [action isEqual:@"install-pkg"]) {
        for (NSString *name in [preview batchTargets] ?: [NSArray arrayWithObject:[preview targetName]])
            if ([kinds appForPackage:name]) { [kinds setInstalling:name]; break; }
    }
    BOOL stagedReboot = (!code && ([action isEqual:@"fwupd-update"] || [action isEqual:@"fwupd-update-all"]) &&
                         [preview firmwareNeedsReboot]);
    if (getenv("LUMEN_STORE_TEST")) NSLog(@"Store: transaction-done action=%@ status=%d", action, code);

    BOOL helperStarted = [backend didLastTransactionStartHelper];
    BOOL commitStarted = [backend didLastTransactionStartCommit];
    BOOL usesPolkit = txRoute == StoreAuthRoutePolkit;
    NSString *lowOut = [(output ?: @"") lowercaseString];
    BOOL promptDismissed = usesPolkit && !helperStarted && code != 0 &&
        ([lowOut rangeOfString:@"dismissed"].location != NSNotFound ||
         [lowOut rangeOfString:@"canceled"].location != NSNotFound ||
         [lowOut rangeOfString:@"cancelled"].location != NSNotFound);
    if ((cancelingAuth && !helperStarted) || [backend wasLastTransactionCanceledBeforeAuth] || promptDismissed) {
        [self saveCheckpointForPreview:nil issue:nil];
        failed = needsReload = NO;
        replace(&outcome, @"Canceled. Nothing was changed.");
        replace(&diagnostic, output);
        replace(&pending, nil);
        [self finishJob];
        LMAnnounce(status, outcome);
        [self queueChangeCanceled];
        return;
    }
    // sudo or polkit said no before the helper ran. Ask sudo again next time: its rule may have changed.
    BOOL viaSudo = txRoute == StoreAuthRouteSudo;
    if ((usesPolkit || viaSudo) && !helperStarted && code != 0) {
        [self saveCheckpointForPreview:nil issue:nil];
        failed = YES;
        needsReload = NO;
        if (viaSudo) [backend forgetAuthorizationRoute];
        replace(&outcome, viaSudo
            ? @"Nothing was changed. This account now needs a password for that. Try again and type it."
            : @"Nothing was changed, because an administrator’s password was not given.");
        replace(&diagnostic, output);
        replace(&pending, nil);
        [self finishJob];
        LMAnnounce(status, outcome);
        [self queueChangeFinished:NO];
        if (!job && ![LMReview activeIn:window]) [self showActivity:nil];
        return;
    }

    // The helper left while it was still waiting, because it was asked to or
    // because the other program never finished. It says itself that nothing
    // was changed, and the list is as it was.
    if (helperStarted && !commitStarted && (code == STORE_CANCELLED || code == STORE_BUSY)) {
        BOOL batch = [self isUpdateAll:preview];
        [self saveCheckpointForPreview:nil issue:nil];
        failed = needsReload = NO;
        replace(&outcome, code == STORE_CANCELLED
            ? (batch ? @"Update System Software was canceled while it waited. Nothing was changed, and the updates are still here."
                     : F(@"Canceled while it waited. %@", [self notDone:preview]))
            : (batch ? @"Another program was still installing software after ten minutes, so nothing was updated. Choose Update System Software again when it has finished."
                     : F(@"%@ Another program was still installing software after ten minutes. Try again when it has finished.", [self notDone:preview])));
        replace(&diagnostic, output);
        replace(&pending, nil);
        [self finishJob];
        LMAnnounce(status, outcome);
        if (code == STORE_CANCELLED) [self queueChangeCanceled];
        else {
            [self queueChangeFinished:NO];
            [self refreshCatalog:nil];
        }
        return;
    }

    if ([self isUpdateAll:preview]) {
        [self finishUpdateAll:preview status:code output:output];
        return;
    }
    if ([self isFinishing:preview]) {
        [self finishedFinishing:preview status:code output:output];
        return;
    }

    if ([[preview action] hasSuffix:@"-repo"] && [output rangeOfString:@"ed repository lumen-store-"].location != NSNotFound)
        replace(&sourceProblems, [StoreValidators sourceProblems:output]);
    NSString *message = nil;
    if (!code) {
        message = stagedReboot
            ? @"Almost done. Restart the computer to finish the update."
            : [self done:preview];
    }
    else if (code == STORE_STALE) {
        message = F(@"%@ The software lists changed in the meantime. Review the change again.", [self notDone:preview]);
    }
    else if (code == STORE_UNFINISHED) {
        // The helper found an earlier run cut off, and changed nothing. The catalog read below finds it too.
        message = kUnfinishedOffer;
    }
    else if (code == 126 && geteuid() != 0) {
        message = @"Nothing was changed, because an administrator’s password was not given.";
    }
    else if ([output length] && [output rangeOfString:@"Removed repository lumen-store-"].location != NSNotFound) {
        message = [sourceProblems count] ? [self done:preview]
            : @"The app source was removed, but Store could not read the others afterwards. Choose Check for Updates to try again.";
    }
    else if (commitStarted && [[preview action] isEqual:@"add-repo"]) {
        // Judged by itself and taken away again.
        NSString *why = [StoreValidators plainReason:output];
        if ([why hasPrefix:@"The download didn’t work"])
            why = @"Nothing answered at its address. Check the address and your internet connection, then try again.";
        message = F(@"%@ %@", [self notDone:preview], why ?: @"Activity has the details.");
    }
    else if ([lowOut rangeOfString:@"could not get lock"].location != NSNotFound) {
        message = F(@"%@ %@", [self notDone:preview], [StoreValidators plainReason:@"Could not get lock"]);
    }
    else if (helperStarted && !commitStarted) {
        message = F(@"%@ %@", [self notDone:preview], [StoreValidators plainReason:output] ?: @"It stopped before anything was changed.");
    }
    else {
        message = F(@"Store could not finish %@. %@", lowerFirst([self doing:preview]), [StoreValidators plainReason:output] ?: @"Activity has the details.");
    }
    failed = code != 0 && code != STORE_UNFINISHED;
    // A refused plan changed nothing. Other approved changes can still run.
    needsReload = failed && !([self hasPackageWork] && !commitStarted && code == STORE_STALE);
    if (![self saveCheckpointForPreview:preview issue:needsReload ? message : nil]) {
        message = F(@"%@ Store could not write to your home folder. Free up some space.", message);
        failed = needsReload = YES;
    }
    if (stagedReboot) firmwareRebootPending = YES;
    replace(&outcome, message);
    replace(&diagnostic, output);
    replace(&pending, nil);
    [self finishJob];
    LMAnnounce(status, message);
    if ([self hasPackageWork]) {
        if (code == STORE_UNFINISHED) [self skipWaitingChanges];
        queueRefresh = YES;
        if (installedFwupd) [self refreshFirmware:nil];
        [self queueChangeFinished:code == 0];
        if (failed && !job && ![LMReview activeIn:window]) [self showActivity:nil];
        return;
    }
    if (failed) [self showActivity:nil];
    else {
        if (!code && [StoreValidators isUpdateTransactionAction:action] && [StoreValidators hasSystemRestore]) {
            [self setRestoreReceiptVisible:YES];
        }
        if ([[detailPackage localDebPath] length]) [self selectCategory:StoreCategoryInstalled];
        if (editingRepo) [self selectCategory:StoreCategoryRepositories];
        if (isFwupdAction || installedFwupd) {
            [self refreshFirmware:nil];
        }
        if (!isFwupdAction) {
            [self reloadApps];
            [self refreshCatalog:nil];
        }
    }
}

// ---- Apps that open one kind of file ----------------------------------------
// The page the shared opener leads to when no app here opens a file. See
// "A file with no app" in docs/hig/workflows.md.

- (void)kindsDidLoad:(StoreKinds *)loaded {
    if (loaded != kinds) return;
    if (getenv("LUMEN_STORE_TEST")) NSLog(@"Store: opens type=%@ full-list=%d apps=%@", [kinds type],
        (int)[kinds isComplete], [[[kinds apps] valueForKey:@"package"] componentsJoinedByString:@","]);
    if (activeCategory == StoreCategoryOpens && !detailPackage && ![pageScroll isHidden]) [self updatePage];
}

- (void)buildKindsPage {
    NSString *words = [kinds name];
    [page line:@"title" text:[words length] ? F(StoreText(@"opens.title"), words) : StoreText(@"opens.title.plain")];
    if ([kinds file]) [page line:@"meta" text:F(StoreText(@"opens.for"), [kinds fileName])];
    if (![kinds apps]) {
        [page loadingLine:@"looking" text:StoreText(@"opens.looking")
                    label:StoreText(@"opens.looking.label") active:[kinds isLoading]];
        return;
    }
    if (![[kinds apps] count]) {
        BOOL full = [kinds isComplete];
        [page infoCard:@"opens-none" title:StoreText(full ? @"opens.none.title" : @"opens.nolist.title")
                  body:!full ? StoreText(@"opens.nolist.body") : [words length]
                      ? F(StoreText(@"opens.none.body"), words) : StoreText(@"opens.none.body.plain")
                accent:NO];
        return;
    }
    NSInteger index = 0;
    for (StoreKindApp *app in [kinds apps]) {
        StorePackage *pkg = [packagesByName objectForKey:app->package];
        NSNumber *first = [NSNumber numberWithBool:index == 0], *off = [NSNumber numberWithBool:![self canQueuePackage:pkg]];
        NSMutableArray *buttons = [NSMutableArray array];
        NSString *note = nil;
        if ([self queuedLabelFor:pkg]) {
            note = [self queuedLabelFor:pkg];
        } else if ([pkg isInstalled] && [kinds file]) {
            [buttons addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                F(StoreText(@"opens.open"), [kinds fileName]), @"title",
                F(StoreText(@"opens.open.name"), [kinds fileName], app->name), @"name",
                @"openKindApp:", @"action", first, @"primary", nil]];
        } else if (![pkg isInstalled] && (pkg || !catalogLoaded)) {
            [buttons addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                StoreText(@"opens.install"), @"title", F(StoreText(@"opens.install.name"), app->name), @"name",
                @"installKindApp:", @"action", first, @"primary", off, @"disabled", nil]];
        } else if (!pkg) {
            note = StoreText(@"opens.unavailable");
        }
        if (pkg) [buttons addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            StoreText(@"opens.details"), @"title", F(StoreText(@"opens.details.name"), app->name), @"name",
            @"showKindApp:", @"action", nil]];
        StorePackage *badge = [[StorePackage new] autorelease];
        [badge setName:app->package];
        [badge setDisplayName:app->name];
        [page appCard:F(@"opens.%@", app->package) icon:app->icon badge:badge title:app->name
                 body:app->summary note:note buttons:buttons tag:index++];
    }
    if (![kinds isComplete]) [page infoCard:@"opens-wellknown" title:nil body:StoreText(@"opens.wellknown") accent:NO];
}

- (StoreKindApp *)kindAppForControl:(id)sender {
    NSInteger index = [sender tag];
    NSArray *apps = [kinds apps];
    return index >= 0 && index < (NSInteger)[apps count] ? [apps objectAtIndex:index] : nil;
}

- (StorePackage *)kindPackageForControl:(id)sender {
    StoreKindApp *app = [self kindAppForControl:sender];
    return app ? [packagesByName objectForKey:app->package] : nil;
}

- (void)showKindApp:(id)sender { [self openPackageDetail:[self kindPackageForControl:sender]]; }

// The app's own page, with the Store's usual review over it.
- (void)installKindApp:(id)sender {
    StorePackage *pkg = [self kindPackageForControl:sender];
    if (![self canQueuePackage:pkg]) return;
    [self openPackageDetail:pkg];
    if (detailPackage == pkg) [self change:nil];
}

- (void)openFileInKindApp:(StoreKindApp *)app {
    if (!app || ![kinds file]) return;
    [kinds setInstalling:nil];
    BOOL opened = [kinds openWith:app];
    if (opened && failed) return;   // An earlier problem keeps the status line.
    replace(&outcome, opened ? F(StoreText(@"opens.opened"), [kinds fileName], app->name)
                             : F(StoreText(@"opens.failed"), [kinds fileName]));
    replace(&diagnostic, nil);
    failed = !opened;
    [self updateStatus];
    LMAnnounce(status, outcome);
    if (getenv("LUMEN_STORE_TEST")) NSLog(@"Store: opens file=%@ app=%@ opened=%d",
        [kinds fileName], app->package, (int)opened);
}

- (void)openKindApp:(id)sender { [self openFileInKindApp:[self kindAppForControl:sender]]; }
- (void)openKindFile:(id)sender { [self openFileInKindApp:[kinds appForPackage:[detailPackage name]]]; }

// The install the person started from the list has finished. While they are
// still looking at the Store, their file opens in the new app. Otherwise the
// app's page keeps offering it.
- (void)openFileInInstalledKindApp {
    StoreKindApp *app = [kinds appForPackage:[kinds installing]];
    if (!app) return;
    [kinds setInstalling:nil];
    if ([[packagesByName objectForKey:app->package] isInstalled] && [window isKeyWindow])
        [self openFileInKindApp:app];
}

static NSDictionary *bridgeError(NSString *text) {
    return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:NO], @"ok", text, @"error", nil];
}
- (NSDictionary *)bridgeContext {
    return [NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:YES], @"ok", @"LumenStore", @"app",
        [StoreValidators nameForCategory:activeCategory], @"active_section",
        searchQuery ?: @"", @"search_query",
        [detailPackage name] ?: startupPackage ?: @"", @"selected_package",
        [NSNumber numberWithBool:catalogLoaded && !loading], @"catalog_ready",
        [NSNumber numberWithUnsignedInteger:results->grid.count], @"result_count",
        [NSNumber numberWithBool:YES], @"preview_only", nil];
}
// Only the four navigation commands below exist here. Never add a path to a transaction, its
// review or the privileged helper: those need a person's click and polkit.
- (NSDictionary *)bridgePerform:(NSString *)op arguments:(NSDictionary *)args {
    BOOL search = [op isEqual:@"search_packages"], open = [op isEqual:@"open_package"];
    BOOL kind = [op isEqual:@"open_kind"];
    if (!search && !open && !kind && ![op isEqual:@"open_firmware"])
        return bridgeError(@"Store does not support this operation. Package changes need the user in Store.");
    if (![self canNavigate]) return bridgeError(@"Store is busy with a review or a check.");
    if (search) {
        NSString *query = [args objectForKey:@"query"];
        if (![query isKindOfClass:[NSString class]] || [query length] > 255)
            return bridgeError(@"Give a search of at most 255 characters.");
        [self focusSearch:nil];
        // End editing first, or the field editor keeps the old text.
        [window makeFirstResponder:nil];
        [searchField setStringValue:query];
        [self applySearchNow];
    } else if (open) {
        NSString *name = [args objectForKey:@"package"];
        if (![StoreValidators isValidPackageName:name]) return bridgeError(@"Give a plain package name.");
        StorePackage *pkg = [packagesByName objectForKey:name];
        if (!pkg && catalogLoaded) return bridgeError([NSString stringWithFormat:@"%@ is not in the catalog.", name]);
        [self reopen:nil];
        if (pkg) [self openPackageDetail:pkg];
        else {
            // The catalog opens this package once it has loaded, as it does for -Package.
            if ([searchQuery length]) [self clearSearch:nil];
            replace(&startupPackage, name);
        }
    } else if (kind) {
        // The shared opener reaches a Store that is already running this way.
        StoreKinds *asked = [[[StoreKinds alloc] initWithType:[args objectForKey:@"type"]
            name:[args objectForKey:@"name"] file:[args objectForKey:@"file"] delegate:self] autorelease];
        if (!asked) return bridgeError(@"Give the kind of file as a type, such as application/msword.");
        [self reopen:nil];
        [self selectCategory:StoreCategoryOpens];
        replace(&kinds, asked);
        [kinds load];
        [self layoutMainWindow];
    } else [self selectCategory:StoreCategoryFirmware];
    return [self bridgeContext];
}
@end

#include "StoreQueue.inc"
#include "StoreUpdateAll.inc"
#include "StoreSources.inc"
#include "StoreCatalogRefresh.inc"
#include "StoreUnfinished.inc"
