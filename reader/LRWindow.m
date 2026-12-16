// SPDX-License-Identifier: GPL-3.0-or-later
// Lumen Reader — Main Window Controller & Native LumenKit Views
#import "LRWindow.h"
#import "LRHTMLRenderer.h"
#import "LROPMLCodec.h"
#import "LRFeedParser.h"
#include <math.h>
#include <stdlib.h>

static const CGFloat kHeaderDesktopH = 59.0;
static const CGFloat kHeaderStandaloneH = 52.0;
static const CGFloat kBannerH = 36.0;
static const CGFloat kSidebarW = 236.0;
static const CGFloat kListW = 344.0;
static const CGFloat kSubHeaderH = 44.0;
static CGFloat readerToolbarHeight(CGFloat width) {
    return width < 660 ? kSubHeaderH + 34 : kSubHeaderH;
}
static const CGFloat kSidebarFooterH = 44.0;
static const CGFloat kArticleHeaderH = 114.0;

// LumenStep Palette
static const int kInk = 0x1e2636;
static const int kMuted = 0x5c687e;
static const int kMutedLight = 0x8692a6;
static const int kBlue = 0x2266e3;
static const int kBlueDark = 0x1850ba;
static const int kBlueSoft = 0xe3edff;
static const int kBlueBorder = 0xa6c3fa;
static const int kHeaderBg = 0xf4f6fb;
static const int kSidebarBg = 0xf1f4fa;
static const int kListBg = 0xf9fafd;
static const int kWhite = 0xffffff;
static const int kHair = 0xdfe5f0;
static const int kHairStrong = 0xcad3e3;
static const int kAmber = 0xd97706;
static const int kAmberSoft = 0xfef3c7;
static const int kGreen = 0x1a8255;
static const int kGreenSoft = 0xe3f6ed;
static const int kRed = 0xc93549;
static const int kRedSoft = 0xfdebed;

static const int kDarkInk = 0xe5ebf5;
static const int kDarkMuted = 0x9aa7be;

// The color LMFill paints for a pane-sized surface, for scroll and clip views.
static NSColor *lrSurfaceColor(int hex) {
    LMPalette p = LMPaletteCurrent();
    return LMRawColor(LMMapFillHexForPalette(hex, NSMakeRect(0, 0, 100, 100), &p));
}

static void lrSetScrollBackground(NSScrollView *scroll, NSColor *color) {
    [scroll setBackgroundColor:color];
    [[scroll contentView] setBackgroundColor:color];
}

static CGFloat lrClipHeight(NSView *documentView) {
    NSScrollView *scroll = [documentView enclosingScrollView];
    return scroll ? NSHeight([[scroll contentView] bounds]) : 0;
}

// Reading theme colors are already resolved and must not be remapped.
static void lrRawFill(NSRect r, unsigned int hex) {
    [LMRawColor(hex) setFill];
    NSRectFill(r);
}

static void lrRawRule(CGFloat x, CGFloat x2, CGFloat y, unsigned int hex) {
    lrRawFill(NSMakeRect(x, y, x2 - x, 1), hex);
}

static void lrRawLabel(NSString *s, CGFloat x, CGFloat y, CGFloat width, CGFloat size, BOOL bold, unsigned int hex) {
    if (![s length] || width < 1) return;
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(size, bold), NSFontAttributeName,
        LMRawColor(hex), NSForegroundColorAttributeName, nil];
    [LMFit(s, width, attrs) drawInRect:NSMakeRect(x, y, width, size + 6) withAttributes:attrs];
}

static CGFloat lrHeaderHeight(void) {
    return LMHeaderClass() ? kHeaderDesktopH : kHeaderStandaloneH;
}

typedef enum {
    LRGlyphNone = 0,
    LRGlyphRSS,
    LRGlyphAll,
    LRGlyphUnread,
    LRGlyphStar,
    LRGlyphStarFilled,
    LRGlyphRefresh,
    LRGlyphPlus,
    LRGlyphCheckAll,
    LRGlyphBook,
    LRGlyphPrev,
    LRGlyphNext,
    LRGlyphLink,
    LRGlyphExternal,
    LRGlyphImport,
    LRGlyphExport,
    LRGlyphTheme
} LRGlyph;

static void lrDrawGlyphColor(LRGlyph g, CGFloat x, CGFloat y, NSColor *color, CGFloat width) {
    if (g == LRGlyphNone) return;
    NSBezierPath *p = [NSBezierPath bezierPath];
    [p setLineWidth:width];
    [p setLineCapStyle:NSRoundLineCapStyle];
    [p setLineJoinStyle:NSRoundLineJoinStyle];
#define M(a,b) [p moveToPoint:NSMakePoint(x+(a), y+(b))]
#define L(a,b) [p lineToPoint:NSMakePoint(x+(a), y+(b))]
#define O(a,b,c,d) [p appendBezierPathWithOvalInRect:NSMakeRect(x+(a), y+(b), (c), (d))]
#define R(a,b,c,d,r) [p appendBezierPathWithRoundedRect:NSMakeRect(x+(a), y+(b), (c), (d)) xRadius:(r) yRadius:(r)]
    switch (g) {
        case LRGlyphNone: break;
        case LRGlyphRSS:
            O(2.6, 10.6, 2.6, 2.6);
            [p appendBezierPathWithArcWithCenter:NSMakePoint(x + 3.5, y + 12.5) radius:5.0 startAngle:270 endAngle:360 clockwise:NO];
            [p moveToPoint:NSMakePoint(x + 3.5, y + 3.5)];
            [p appendBezierPathWithArcWithCenter:NSMakePoint(x + 3.5, y + 12.5) radius:9.0 startAngle:270 endAngle:360 clockwise:NO];
            break;
        case LRGlyphAll:
            R(2.2, 2.4, 11.6, 11.2, 2.0);
            M(4.8, 5.8); L(11.2, 5.8);
            M(4.8, 8.6); L(11.2, 8.6);
            M(4.8, 11.2); L(8.8, 11.2);
            break;
        case LRGlyphUnread:
            O(3.2, 3.2, 9.6, 9.6);
            break;
        case LRGlyphStar:
        case LRGlyphStarFilled:
            M(8.0, 1.8); L(9.9, 5.8); L(14.3, 6.4); L(11.1, 9.5); L(11.9, 13.9);
            L(8.0, 11.8); L(4.1, 13.9); L(4.9, 9.5); L(1.7, 6.4); L(6.1, 5.8);
            [p closePath];
            break;
        case LRGlyphRefresh:
            [p appendBezierPathWithArcWithCenter:NSMakePoint(x + 8.0, y + 8.0) radius:4.8 startAngle:35 endAngle:315 clockwise:NO];
            M(11.4, 3.4); L(12.8, 6.2); L(9.6, 6.0);
            break;
        case LRGlyphPlus:
            M(8.0, 3.2); L(8.0, 12.8);
            M(3.2, 8.0); L(12.8, 8.0);
            break;
        case LRGlyphCheckAll:
            M(2.4, 8.4); L(5.4, 11.4); L(11.0, 4.6);
            M(6.8, 11.4); L(8.4, 11.4); L(13.8, 4.8);
            break;
        case LRGlyphBook:
            M(2.2, 3.5); L(6.8, 3.5); L(8.0, 4.8); L(8.0, 12.8); L(6.6, 11.8); L(2.2, 11.8); [p closePath];
            M(13.8, 3.5); L(9.2, 3.5); L(8.0, 4.8); L(8.0, 12.8); L(9.4, 11.8); L(13.8, 11.8); [p closePath];
            break;
        case LRGlyphPrev:
            M(10.0, 3.6); L(5.6, 8.0); L(10.0, 12.4);
            break;
        case LRGlyphNext:
            M(6.0, 3.6); L(10.4, 8.0); L(6.0, 12.4);
            break;
        case LRGlyphLink:
            R(2.2, 5.6, 6.4, 4.8, 2.4);
            R(7.4, 5.6, 6.4, 4.8, 2.4);
            break;
        case LRGlyphExternal:
            M(9.2, 3.0); L(13.0, 3.0); L(13.0, 6.8);
            M(7.4, 8.6); L(13.0, 3.0);
            M(11.4, 9.2); L(11.4, 12.6); L(3.4, 12.6); L(3.4, 4.6); L(6.8, 4.6);
            break;
        case LRGlyphImport:
            M(8.0, 2.4); L(8.0, 10.2);
            M(5.2, 7.6); L(8.0, 10.4); L(10.8, 7.6);
            M(3.0, 12.8); L(13.0, 12.8);
            break;
        case LRGlyphExport:
            M(8.0, 10.4); L(8.0, 2.6);
            M(5.2, 5.2); L(8.0, 2.4); L(10.8, 5.2);
            M(3.0, 12.8); L(13.0, 12.8);
            break;
        case LRGlyphTheme:
            O(2.6, 2.6, 10.8, 10.8);
            M(8.0, 2.8); L(8.0, 13.2);
            break;
    }
#undef M
#undef L
#undef O
#undef R
    if (g == LRGlyphStarFilled || g == LRGlyphUnread) {
        [color setFill];
        [p fill];
    } else {
        [color setStroke];
        [p stroke];
    }
}

static void lrDrawGlyph(LRGlyph g, CGFloat x, CGFloat y, int hex, CGFloat width) {
    lrDrawGlyphColor(g, x, y, LMColor(hex), width);
}

static NSString *lrRelativeTimeString(NSDate *date) {
    if (!date) return @"";
    NSTimeInterval diff = [[NSDate date] timeIntervalSinceDate:date];
    if (diff < 0) diff = 0;
    if (diff < 60) return @"Just now";
    if (diff < 3600) return [NSString stringWithFormat:@"%dm ago", (int)(diff / 60)];
    if (diff < 86400) return [NSString stringWithFormat:@"%dh ago", (int)(diff / 3600)];
    if (diff < 172800) return @"Yesterday";
    NSDateFormatter *df = [[[NSDateFormatter alloc] init] autorelease];
    [df setDateFormat:@"MMM d"];
    return [df stringFromDate:date] ?: @"";
}

static NSString *lrFullDateString(NSDate *date) {
    if (!date) return @"";
    NSDateFormatter *df = [[[NSDateFormatter alloc] init] autorelease];
    [df setDateFormat:@"MMM d, yyyy · HH:mm"];
    return [df stringFromDate:date] ?: @"";
}

// ============================================================================
// LRPillButton — Crisp LumenKit toolbar / action button
// ============================================================================

// A manual reading theme can differ from the desktop. Its toolbar buttons then
// use fixed light or dark colors instead of the desktop's semantic ones.
typedef enum {
    LRBtnToneDesktop = 0,
    LRBtnToneLight,
    LRBtnToneDark
} LRPillTone;

typedef enum {
    LRBtnSecondary = 0,
    LRBtnPrimary,
    LRBtnGhost,
    LRBtnActiveSoft,
    LRBtnAmberSoft
} LRPillStyle;

@interface LRPillButton : NSView {
    NSString *title;
    LRPillStyle style;
    LRGlyph glyph;
    id target;
    SEL action;
    BOOL hover;
    BOOL pressed;
    BOOL enabled;
    LRPillTone tone;
}
- (id)initWithFrame:(NSRect)frame title:(NSString *)t style:(LRPillStyle)st glyph:(LRGlyph)g target:(id)tgt action:(SEL)act;
- (void)setTitle:(NSString *)t;
- (void)setStyle:(LRPillStyle)st;
- (void)setGlyph:(LRGlyph)g;
- (void)setEnabled:(BOOL)en;
- (void)setTone:(LRPillTone)t;
@end

@implementation LRPillButton

- (id)initWithFrame:(NSRect)frame title:(NSString *)t style:(LRPillStyle)st glyph:(LRGlyph)g target:(id)tgt action:(SEL)act {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    title = [t copy];
    style = st;
    glyph = g;
    target = tgt;
    action = act;
    enabled = YES;
    return self;
}

- (void)dealloc {
    [title release];
    [super dealloc];
}

- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { (void)e; return YES; }

- (void)setTitle:(NSString *)t { [title release]; title = [t copy]; [self setNeedsDisplay:YES]; }
- (void)setStyle:(LRPillStyle)st { style = st; [self setNeedsDisplay:YES]; }
- (void)setGlyph:(LRGlyph)g { glyph = g; [self setNeedsDisplay:YES]; }
- (void)setEnabled:(BOOL)en { enabled = en; [self setNeedsDisplay:YES]; }
- (void)setTone:(LRPillTone)t { tone = t; [self setNeedsDisplay:YES]; }

- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    NSRect b = [self bounds];
    CGFloat radius = 7.0;
    BOOL darkMode = (tone == LRBtnToneDark);
    BOOL raw = (tone != LRBtnToneDesktop);
    int bg = darkMode ? 0x242c3c : kWhite;
    int border = darkMode ? 0x354055 : kHairStrong;
    int fg = darkMode ? kDarkInk : kInk;

    if (style == LRBtnPrimary) {
        bg = pressed ? kBlueDark : (hover ? 0x1c5bd0 : kBlue);
        border = bg;
        fg = kWhite;
    } else if (style == LRBtnActiveSoft) {
        bg = darkMode ? 0x203558 : (pressed ? 0xd2e3ff : kBlueSoft);
        border = darkMode ? 0x3b63a8 : kBlueBorder;
        fg = darkMode ? 0x8cc0ff : kBlueDark;
    } else if (style == LRBtnAmberSoft) {
        bg = darkMode ? 0x3b2f1c : kAmberSoft;
        border = darkMode ? 0x7a5c28 : 0xf5c96e;
        fg = darkMode ? 0xfbbf24 : 0xb45309;
    } else if (style == LRBtnGhost) {
        bg = pressed ? (darkMode ? 0x2a3447 : 0xe4eaf5) : (hover ? (darkMode ? 0x222a3a : 0xedf1f8) : -1);
        border = -1;
        fg = darkMode ? kDarkMuted : kMuted;
    } else {
        if (pressed) bg = darkMode ? 0x2d374a : 0xe9eef8;
        else if (hover) bg = darkMode ? 0x273042 : 0xf4f7fc;
    }

    if (!enabled) {
        fg = darkMode ? 0x5c687e : 0xa5b0c2;
    }

    if (bg >= 0) {
        if (raw) {
            [LMRawColor(bg) setFill];
            [[NSBezierPath bezierPathWithRoundedRect:b xRadius:radius yRadius:radius] fill];
        } else {
            LMFill(b, bg, radius);
        }
    }
    if (border >= 0) {
        NSBezierPath *ring = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b, 0.5, 0.5) xRadius:radius yRadius:radius];
        [ring setLineWidth:1.0];
        [(raw ? LMRawColor(border) : LMColor(border)) setStroke];
        [ring stroke];
    }

    NSColor *ink = raw ? LMRawColor(fg) : LMColor(fg);
    BOOL hasTitle = [title length] > 0;
    BOOL hasGlyph = (glyph != LRGlyphNone);
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(12.0, (style == LRBtnPrimary || style == LRBtnActiveSoft)), NSFontAttributeName,
        ink, NSForegroundColorAttributeName, nil];
    NSSize ts = hasTitle ? [title sizeWithAttributes:attrs] : NSZeroSize;
    CGFloat contentW = (hasGlyph ? 16.0 : 0.0) + ((hasGlyph && hasTitle) ? 5.0 : 0.0) + ts.width;
    CGFloat x = floor((NSWidth(b) - contentW) / 2.0);
    if (hasGlyph) {
        lrDrawGlyphColor(glyph, x, floor((NSHeight(b) - 16.0) / 2.0), ink, 1.5);
        x += 21.0;
    }
    if (hasTitle) {
        [title drawAtPoint:NSMakePoint(x, floor((NSHeight(b) - ts.height) / 2.0) - 0.5) withAttributes:attrs];
    }
}

- (void)mouseDown:(NSEvent *)e {
    (void)e;
    if (!enabled) return;
    pressed = YES;
    [self setNeedsDisplay:YES];
}

- (void)mouseUp:(NSEvent *)e {
    if (!pressed) return;
    pressed = NO;
    NSPoint p = [self convertPoint:[e locationInWindow] fromView:nil];
    [self setNeedsDisplay:YES];
    if (enabled && NSPointInRect(p, [self bounds]) && target && action) {
        [target performSelector:action withObject:self];
    }
}

@end

// ============================================================================
// LRSidebarView — Smart Views + Grouped Feed Subscriptions + Unread Badges
// ============================================================================

@interface LRSidebarRow : NSObject {
@public
    BOOL isHeader;
    BOOL isSmart;
    LRArticleFilter smartFilter;
    NSString *feedId;
    NSString *title;
    NSString *monogram;
    int accentHex;
    NSUInteger badgeCount;
    BOOL badgeHighlighted;
    BOOL fetching;
    BOOL hasError;
    NSRect frame;
}
@end

@implementation LRSidebarRow
- (void)dealloc {
    [feedId release];
    [title release];
    [monogram release];
    [super dealloc];
}
@end

@interface LRSidebarView : NSView {
    LRReaderController *controller;
    NSMutableArray *rows;
}
- (id)initWithFrame:(NSRect)frame controller:(LRReaderController *)ctrl;
- (void)rebuildForWidth:(CGFloat)w;
@end

@implementation LRSidebarView

- (id)initWithFrame:(NSRect)frame controller:(LRReaderController *)ctrl {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    controller = ctrl;
    rows = [[NSMutableArray alloc] init];
    return self;
}

- (void)dealloc {
    [rows release];
    [super dealloc];
}

- (BOOL)isFlipped { return YES; }

- (void)rebuildForWidth:(CGFloat)w {
    [rows removeAllObjects];
    LRStore *st = [controller store];
    CGFloat y = 12.0;

    // Smart Views header
    LRSidebarRow *sh = [[[LRSidebarRow alloc] init] autorelease];
    sh->isHeader = YES;
    sh->title = [@"LIBRARY" copy];
    sh->frame = NSMakeRect(14, y, w - 28, 20);
    [rows addObject:sh];
    y += 22.0;

    struct { NSString *label; LRArticleFilter f; NSUInteger count; BOOL hl; } smarts[3] = {
        { @"All Articles", LRFilterAll, [st totalArticleCount], NO },
        { @"Unread", LRFilterUnread, [st totalUnreadCount], YES },
        { @"Favorites", LRFilterFavorites, [st totalFavoriteCount], NO }
    };
    for (int i = 0; i < 3; i++) {
        LRSidebarRow *r = [[[LRSidebarRow alloc] init] autorelease];
        r->isSmart = YES;
        r->smartFilter = smarts[i].f;
        r->title = [smarts[i].label copy];
        r->badgeCount = smarts[i].count;
        r->badgeHighlighted = smarts[i].hl;
        r->frame = NSMakeRect(10, y, w - 20, 32);
        [rows addObject:r];
        y += 34.0;
    }

    y += 10.0;

    // Grouped folders
    NSArray *folders = [st folderNames];
    for (NSString *folder in folders) {
        LRSidebarRow *fh = [[[LRSidebarRow alloc] init] autorelease];
        fh->isHeader = YES;
        fh->title = [[folder uppercaseString] copy];
        fh->frame = NSMakeRect(14, y, w - 28, 22);
        [rows addObject:fh];
        y += 23.0;

        for (LRFeed *feed in [st feedsInFolder:folder]) {
            LRSidebarRow *fr = [[[LRSidebarRow alloc] init] autorelease];
            fr->feedId = [[feed feedId] copy];
            fr->title = [[feed title] copy];
            fr->monogram = [[feed monogram] copy];
            fr->accentHex = [feed accentHex];
            fr->badgeCount = [feed unreadCount];
            fr->badgeHighlighted = ([feed unreadCount] > 0);
            fr->fetching = [feed isFetching];
            fr->hasError = ([[feed lastError] length] > 0);
            fr->frame = NSMakeRect(10, y, w - 20, 34);
            [rows addObject:fr];
            y += 36.0;
        }
        y += 8.0;
    }

    [self setFrame:NSMakeRect(0, 0, w, MAX(MAX(y + 12.0, 200.0), lrClipHeight(self)))];
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    LMFill([self bounds], kSidebarBg, 0);

    NSString *selFeed = [controller selectedFeedId];
    LRArticleFilter curFilter = [controller activeFilter];

    for (LRSidebarRow *r in rows) {
        if (r->isHeader) {
            LMLabel(r->title, NSMinX(r->frame), NSMinY(r->frame) + 3, NSWidth(r->frame), 10.5, YES, kMutedLight);
            continue;
        }
        BOOL selected = r->isSmart ? (selFeed == nil && curFilter == r->smartFilter)
                                   : (selFeed != nil && [selFeed isEqualToString:r->feedId]);
        if (selected) {
            LMFill(r->frame, kBlueSoft, 8.0);
        }

        CGFloat textX = NSMinX(r->frame) + 34.0;
        if (r->isSmart) {
            LRGlyph g = LRGlyphAll;
            int gHex = selected ? kBlueDark : kMuted;
            if (r->smartFilter == LRFilterUnread) {
                g = LRGlyphUnread;
                gHex = kBlue;
            } else if (r->smartFilter == LRFilterFavorites) {
                g = LRGlyphStarFilled;
                gHex = kAmber;
            }
            lrDrawGlyph(g, NSMinX(r->frame) + 10.0, NSMinY(r->frame) + 8.0, gHex, 1.5);
        } else {
            NSRect badgeR = NSMakeRect(NSMinX(r->frame) + 8.0, NSMinY(r->frame) + 7.0, 20.0, 20.0);
            LMFill(badgeR, r->accentHex, 5.5);
            NSDictionary *ma = [NSDictionary dictionaryWithObjectsAndKeys:
                LMFont(9.0, YES), NSFontAttributeName,
                LMColor(kWhite), NSForegroundColorAttributeName, nil];
            NSSize ms = [r->monogram sizeWithAttributes:ma];
            [r->monogram drawAtPoint:NSMakePoint(NSMinX(badgeR) + (20.0 - ms.width) / 2.0,
                                                 NSMinY(badgeR) + (20.0 - ms.height) / 2.0 - 0.5)
                      withAttributes:ma];
        }

        CGFloat badgeReserve = 10.0;
        if (r->badgeCount > 0 || r->fetching) {
            NSString *bStr = r->fetching ? @"…" : [NSString stringWithFormat:@"%lu", (unsigned long)r->badgeCount];
            NSDictionary *ba = [NSDictionary dictionaryWithObjectsAndKeys:
                LMFont(10.5, YES), NSFontAttributeName,
                LMColor(selected ? kWhite : (r->badgeHighlighted ? kBlueDark : kMuted)), NSForegroundColorAttributeName, nil];
            NSSize bs = [bStr sizeWithAttributes:ba];
            CGFloat pillW = MAX(22.0, bs.width + 12.0);
            NSRect pillR = NSMakeRect(NSMaxX(r->frame) - pillW - 8.0, NSMinY(r->frame) + (NSHeight(r->frame) - 18.0) / 2.0, pillW, 18.0);
            int pillBg = selected ? kBlue : (r->badgeHighlighted ? 0xdbe8ff : 0xe3e8f2);
            if (r->isSmart && r->smartFilter == LRFilterFavorites && !selected) {
                pillBg = kAmberSoft;
                ba = [NSDictionary dictionaryWithObjectsAndKeys:
                    LMFont(10.5, YES), NSFontAttributeName,
                    LMColor(0xb45309), NSForegroundColorAttributeName, nil];
            }
            LMFill(pillR, pillBg, 9.0);
            [bStr drawAtPoint:NSMakePoint(NSMinX(pillR) + (pillW - bs.width) / 2.0,
                                          NSMinY(pillR) + (18.0 - bs.height) / 2.0 - 0.5)
               withAttributes:ba];
            badgeReserve = pillW + 16.0;
        }

        CGFloat availW = NSWidth(r->frame) - 34.0 - badgeReserve;
        LMLabel(r->title, textX, NSMinY(r->frame) + (NSHeight(r->frame) - 16.0) / 2.0, availW,
                12.5, (selected || (!r->isSmart && r->badgeCount > 0)),
                selected ? kBlueDark : kInk);
    }
}

- (void)mouseDown:(NSEvent *)e {
    NSPoint p = [self convertPoint:[e locationInWindow] fromView:nil];
    for (LRSidebarRow *r in rows) {
        if (r->isHeader) continue;
        if (NSPointInRect(p, r->frame)) {
            if (r->isSmart) [controller selectSmartFilter:r->smartFilter];
            else [controller selectFeedWithId:r->feedId];
            return;
        }
    }
}

@end

// ============================================================================
// LRArticleListView — Editorial Article Cards with Unread Dots & Star Toggle
// ============================================================================

static const CGFloat kArticleCardH = 92.0;

@interface LRArticleListView : NSView {
    LRReaderController *controller;
}
- (id)initWithFrame:(NSRect)frame controller:(LRReaderController *)ctrl;
- (void)rebuildForWidth:(CGFloat)w;
@end

@implementation LRArticleListView

- (id)initWithFrame:(NSRect)frame controller:(LRReaderController *)ctrl {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    controller = ctrl;
    return self;
}

- (BOOL)isFlipped { return YES; }

- (void)rebuildForWidth:(CGFloat)w {
    NSUInteger count = [[controller visibleArticles] count];
    CGFloat totalH = count > 0 ? (10.0 + count * (kArticleCardH + 6.0) + 12.0) : 240.0;
    [self setFrame:NSMakeRect(0, 0, w, MAX(MAX(totalH, 240.0), lrClipHeight(self)))];
    [self setNeedsDisplay:YES];
}

- (NSRect)starRectForCardRect:(NSRect)card {
    return NSMakeRect(NSMaxX(card) - 30.0, NSMinY(card) + 8.0, 22.0, 22.0);
}

- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    LMFill([self bounds], kListBg, 0);

    NSArray *articles = [controller visibleArticles];
    if ([articles count] == 0) {
        NSString *msg = [[controller searchQuery] length]
            ? @"No articles match your search"
            : @"No articles in this view";
        LMLabel(msg, 24.0, 48.0, NSWidth([self bounds]) - 48.0, 13.0, YES, kMuted);
        LMLabel(@"Try switching filters or refreshing feeds.", 24.0, 72.0, NSWidth([self bounds]) - 48.0, 12.0, NO, kMutedLight);
        return;
    }

    LRArticle *selected = [controller selectedArticle];
    LRStore *st = [controller store];
    CGFloat w = NSWidth([self bounds]);
    CGFloat y = 10.0;

    for (NSUInteger i = 0; i < [articles count]; i++) {
        LRArticle *art = [articles objectAtIndex:i];
        NSRect card = NSMakeRect(10.0, y, w - 20.0, kArticleCardH);
        y += kArticleCardH + 6.0;
        if (!NSIntersectsRect(card, dirty)) continue;

        BOOL isSel = (selected != nil && [[selected articleId] isEqualToString:[art articleId]]);
        BOOL isUnread = ![art isRead];

        LMFill(card, isSel ? kWhite : (isUnread ? 0xffffff : 0xf6f8fc), 9.0);
        NSBezierPath *ring = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(card, 0.5, 0.5) xRadius:9.0 yRadius:9.0];
        [ring setLineWidth:1.0];
        [LMColor(isSel ? kBlueBorder : kHair) setStroke];
        [ring stroke];

        if (isSel) {
            LMFill(NSMakeRect(NSMinX(card) + 1.0, NSMinY(card) + 10.0, 3.5, NSHeight(card) - 20.0), kBlue, 1.75);
        }

        // Top meta row: Feed accent dot + Feed name + relative time
        LRFeed *feed = [st feedWithId:[art feedId]];
        CGFloat x = NSMinX(card) + 14.0;
        if (isUnread) {
            LMFill(NSMakeRect(x, NSMinY(card) + 14.0, 7.0, 7.0), kBlue, 3.5);
            x += 12.0;
        }
        NSString *feedName = [feed title] ?: @"Feed";
        NSString *relTime = lrRelativeTimeString([art publishedAt]);
        NSString *meta = [NSString stringWithFormat:@"%@  ·  %@", feedName, relTime];
        LMLabel(meta, x, NSMinY(card) + 10.0, NSMaxX(card) - x - 34.0, 10.5, isUnread, isSel ? kBlueDark : kMuted);

        // Star icon (clickable)
        NSRect sr = [self starRectForCardRect:card];
        lrDrawGlyph([art isFavorite] ? LRGlyphStarFilled : LRGlyphStar,
                    NSMinX(sr) + 3.0, NSMinY(sr) + 3.0,
                    [art isFavorite] ? kAmber : 0xc0cadb, 1.3);

        // Headline
        LMLabel([art title], NSMinX(card) + 14.0, NSMinY(card) + 30.0, NSWidth(card) - 28.0,
                13.0, isUnread, isUnread ? kInk : 0x4b566a);

        // Excerpt (2 lines via wrapped rect)
        NSString *excerpt = [art plainText];
        if ([excerpt length] > 180) excerpt = [excerpt substringToIndex:180];
        NSMutableParagraphStyle *ps = [[[NSMutableParagraphStyle alloc] init] autorelease];
        [ps setLineBreakMode:NSLineBreakByWordWrapping];
        [ps setLineSpacing:1.8];
        NSDictionary *ea = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(11.5, NO), NSFontAttributeName,
            LMColor(kMuted), NSForegroundColorAttributeName,
            ps, NSParagraphStyleAttributeName, nil];
        [excerpt drawInRect:NSMakeRect(NSMinX(card) + 14.0, NSMinY(card) + 52.0, NSWidth(card) - 28.0, 32.0)
             withAttributes:ea];
    }
}

- (void)mouseDown:(NSEvent *)e {
    NSPoint p = [self convertPoint:[e locationInWindow] fromView:nil];
    NSArray *articles = [controller visibleArticles];
    CGFloat w = NSWidth([self bounds]);
    CGFloat y = 10.0;
    for (NSUInteger i = 0; i < [articles count]; i++) {
        NSRect card = NSMakeRect(10.0, y, w - 20.0, kArticleCardH);
        y += kArticleCardH + 6.0;
        if (NSPointInRect(p, card)) {
            LRArticle *art = [articles objectAtIndex:i];
            if (NSPointInRect(p, [self starRectForCardRect:card])) {
                [controller toggleFavoriteForArticle:art];
            } else {
                [controller selectArticleAtIndex:i];
            }
            return;
        }
    }
}

@end

// ============================================================================
// LRArticleHeaderView — Editorial Headline, Feed Monogram, Byline & Meta
// ============================================================================

@interface LRArticleHeaderView : NSView {
    LRReaderController *controller;
}
- (id)initWithFrame:(NSRect)frame controller:(LRReaderController *)ctrl;
@end

@implementation LRArticleHeaderView

- (id)initWithFrame:(NSRect)frame controller:(LRReaderController *)ctrl {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    controller = ctrl;
    return self;
}

- (BOOL)isFlipped { return YES; }

- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    LRReaderPalette pal = [LRHTMLRenderer paletteForTheme:[controller readerTheme]];

    NSRect b = [self bounds];
    BOOL focus = [controller isReadingMode];
    lrRawFill(b, focus ? pal.outer : pal.paper);

    CGFloat colW = focus ? MIN(760.0, NSWidth(b) - 48.0) : NSWidth(b);
    CGFloat colX = focus ? floor((NSWidth(b) - colW) / 2.0) : 0.0;
    if (focus) {
        lrRawFill(NSMakeRect(colX, 0, colW, NSHeight(b)), pal.paper);
    }

    LRArticle *art = [controller selectedArticle];
    if (!art) {
        lrRawLabel(@"Select an article to begin reading", colX + 32.0, 44.0, colW - 64.0, 15.0, YES, pal.muted);
        lrRawRule(colX + 24.0, colX + colW - 24.0, NSHeight(b) - 1.0, pal.hair);
        return;
    }

    LRFeed *feed = [[controller store] feedWithId:[art feedId]];
    CGFloat padX = colX + 32.0;
    CGFloat contentW = colW - 64.0;

    // Feed monogram pill + feed name + date + reading time
    NSRect monoR = NSMakeRect(padX, 16.0, 22.0, 22.0);
    LMFill(monoR, feed ? [feed accentHex] : kBlue, 6.0);
    NSString *mono = feed ? [feed monogram] : @"LR";
    NSDictionary *ma = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(9.5, YES), NSFontAttributeName,
        LMColor(kWhite), NSForegroundColorAttributeName, nil];
    NSSize ms = [mono sizeWithAttributes:ma];
    [mono drawAtPoint:NSMakePoint(NSMinX(monoR) + (22.0 - ms.width) / 2.0,
                                  NSMinY(monoR) + (22.0 - ms.height) / 2.0 - 0.5)
       withAttributes:ma];

    NSMutableString *meta = [NSMutableString stringWithString:(feed ? [feed title] : @"Subscription")];
    if ([[art author] length] > 0) [meta appendFormat:@"  ·  %@", [art author]];
    [meta appendFormat:@"  ·  %@", lrFullDateString([art publishedAt])];
    [meta appendFormat:@"  ·  %ld min read", (long)[art readingMinutes]];
    lrRawLabel(meta, padX + 30.0, 19.0, contentW - 30.0, 11.5, NO, pal.muted);

    // Editorial headline (up to 2 lines)
    NSMutableParagraphStyle *ps = [[[NSMutableParagraphStyle alloc] init] autorelease];
    [ps setLineBreakMode:NSLineBreakByWordWrapping];
    [ps setLineSpacing:2.5];
    NSFont *hFont = [controller readerUseSerif]
        ? ([NSFont fontWithName:@"DejaVuSerif-Bold" size:20.0] ?: LMFont(20.0, YES))
        : LMFont(20.0, YES);
    NSDictionary *ha = [NSDictionary dictionaryWithObjectsAndKeys:
        hFont, NSFontAttributeName,
        LMRawColor(pal.ink), NSForegroundColorAttributeName,
        ps, NSParagraphStyleAttributeName, nil];
    [[art title] drawInRect:NSMakeRect(padX, 46.0, contentW, 56.0) withAttributes:ha];

    lrRawRule(padX, padX + contentW, NSHeight(b) - 1.0, pal.hair);
}

@end

// ============================================================================
// LRSurfaceView — Root container drawing unified header chrome & pane dividers
// ============================================================================

@implementation LRSurfaceView

- (id)initWithFrame:(NSRect)frame controller:(LRReaderController *)ctrl {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    controller = ctrl;
    return self;
}

- (BOOL)isFlipped { return YES; }

- (BOOL)ownsHeaderPoint:(NSPoint)point {
    return [controller ownsHeaderPoint:point];
}

- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    NSRect b = [self bounds];
    CGFloat w = NSWidth(b), h = NSHeight(b);
    CGFloat hdrH = lrHeaderHeight();
    BOOL focus = [controller isReadingMode];

    // Unified header bar
    LMFill(NSMakeRect(0, 0, w, hdrH), kHeaderBg, 0);
    LMLine(0, hdrH - 0.5, w, hdrH - 0.5, kHair, 1.0);

    if (!LMHeaderClass()) {
        // Standalone fallback title badge
        NSRect iconR = NSMakeRect(14, (hdrH - 26) / 2.0, 26, 26);
        LMFill(iconR, kBlue, 7.0);
        lrDrawGlyph(LRGlyphRSS, NSMinX(iconR) + 5, NSMinY(iconR) + 5, kWhite, 1.8);
        LMLabel(@"Lumen Reader", 48, (hdrH - 18) / 2.0, 140, 14.0, YES, kInk);
    }

    CGFloat topY = hdrH;

    // Optional status banner
    NSString *banner = [controller bannerText];
    if ([banner length] > 0) {
        BOOL isErr = [controller bannerIsError];
        LMFill(NSMakeRect(0, topY, w, kBannerH), isErr ? kRedSoft : kGreenSoft, 0);
        LMLine(0, topY + kBannerH - 0.5, w, topY + kBannerH - 0.5, isErr ? 0xf5c2c9 : 0xbae6d2, 1.0);
        LMLabel(banner, 16, topY + 10, w - 110, 12.0, YES, isErr ? kRed : kGreen);
        topY += kBannerH;
    }

    CGFloat bodyH = h - topY;
    if (!focus) {
        // Left sidebar background + footer divider
        LMFill(NSMakeRect(0, topY, kSidebarW, bodyH), kSidebarBg, 0);
        LMLine(0, h - kSidebarFooterH + 0.5, kSidebarW, h - kSidebarFooterH + 0.5, kHair, 1.0);
        LMLine(kSidebarW - 0.5, topY, kSidebarW - 0.5, h, kHair, 1.0);

        // Middle list subheader
        LMFill(NSMakeRect(kSidebarW, topY, kListW, kSubHeaderH), kListBg, 0);
        LMLine(kSidebarW, topY + kSubHeaderH - 0.5, kSidebarW + kListW, topY + kSubHeaderH - 0.5, kHair, 1.0);
        LMLine(kSidebarW + kListW - 0.5, topY, kSidebarW + kListW - 0.5, h, kHair, 1.0);

        NSString *paneTitle = @"All Articles";
        if ([controller selectedFeedId]) {
            LRFeed *f = [[controller store] feedWithId:[controller selectedFeedId]];
            paneTitle = [f title] ?: @"Feed";
        } else if ([controller activeFilter] == LRFilterUnread) {
            paneTitle = @"Unread";
        } else if ([controller activeFilter] == LRFilterFavorites) {
            paneTitle = @"Favorites";
        }
        LMLabel(paneTitle, kSidebarW + 14.0, topY + 13.0, 150.0, 13.0, YES, kInk);
    }

    // Right reader pane toolbar strip & background
    CGFloat readerX = focus ? 0.0 : (kSidebarW + kListW);
    CGFloat readerW = w - readerX;
    LRReaderPalette pal = [LRHTMLRenderer paletteForTheme:[controller readerTheme]];

    lrRawFill(NSMakeRect(readerX, topY, readerW, bodyH), focus ? pal.outer : pal.paper);
    CGFloat toolbarH = readerToolbarHeight(readerW);
    lrRawFill(NSMakeRect(readerX, topY, readerW, toolbarH), pal.paper);
    lrRawRule(readerX, readerX + readerW, topY + toolbarH - 1.0, pal.hair);
}

@end

// ============================================================================
// LRReaderWindow — Key equivalents & Reading Mode Escape handling
// ============================================================================

@interface LRReaderWindow : NSWindow {
    LRReaderController *readerController;
}
- (void)setReaderController:(LRReaderController *)ctrl;
@end

@implementation LRReaderWindow
- (void)setReaderController:(LRReaderController *)ctrl { readerController = ctrl; }
- (void)keyDown:(NSEvent *)event {
    NSString *chars = [event charactersIgnoringModifiers];
    NSUInteger mods = [event modifierFlags] & (NSCommandKeyMask | NSControlKeyMask | NSAlternateKeyMask);
    id first = [self firstResponder];
    BOOL typingInField = [first isKindOfClass:[NSTextView class]] && [(NSTextView *)first isEditable];

    if (!typingInField && mods == 0 && [chars length] == 1) {
        unichar c = [chars characterAtIndex:0];
        if (c == 27 && [readerController isReadingMode]) {
            [readerController toggleReadingMode:nil];
            return;
        }
        if (c == 'j' || c == NSDownArrowFunctionKey) {
            [readerController selectNextArticle:nil];
            return;
        }
        if (c == 'k' || c == NSUpArrowFunctionKey) {
            [readerController selectPreviousArticle:nil];
            return;
        }
        if (c == 'm') {
            [readerController toggleSelectedRead:nil];
            return;
        }
        if (c == 'f') {
            [readerController toggleSelectedFavorite:nil];
            return;
        }
        if (c == 'r') {
            [readerController toggleReadingMode:nil];
            return;
        }
        if (c == '/') {
            [readerController focusSearchField:nil];
            return;
        }
    }
    [super keyDown:event];
}
@end

// ============================================================================
// LRReaderController
// ============================================================================

@interface LRReaderController (Private)
- (void)layoutAll;
- (void)reloadDataAndSelectFirst:(BOOL)selectFirst;
- (void)updateReaderControlsState;
- (void)restyleReader;
@end

@implementation LRReaderController

- (id)init {
    self = [super init];
    if (!self) return nil;
    store = [[LRStore alloc] initWithStoragePath:[LRStore defaultStoragePath]];
    fetcher = [[LRFeedFetcher alloc] initWithDelegate:self];
    activeFilter = LRFilterAll;
    searchQuery = [@"" copy];
    visibleArticles = [[NSArray alloc] init];
    readerFontSize = 15.0;
    readerUseSerif = NO;
    readerTheme = LRThemeAuto;
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [store release];
    [fetcher release];
    [window release];
    [subscribePanel release];
    [bannerText release];
    [selectedFeedId release];
    [searchQuery release];
    [visibleArticles release];
    [selectedArticleId release];
    [super dealloc];
}

- (LRStore *)store { return store; }
- (NSWindow *)window { return window; }
- (NSString *)selectedFeedId { return selectedFeedId; }
- (LRArticleFilter)activeFilter { return activeFilter; }
- (NSString *)searchQuery { return searchQuery; }
- (NSArray *)visibleArticles { return visibleArticles; }
- (BOOL)isReadingMode { return readingMode; }
- (CGFloat)readerFontSize { return readerFontSize; }
- (BOOL)readerUseSerif { return readerUseSerif; }
- (LRReaderTheme)readerTheme { return readerTheme; }
- (NSString *)bannerText { return bannerText; }
- (BOOL)bannerIsError { return bannerIsError; }
- (BOOL)isOfflineMode { return [fetcher isOfflineMode]; }

- (LRArticle *)selectedArticle {
    if (![selectedArticleId length]) return nil;
    for (LRArticle *a in visibleArticles) {
        if ([[a articleId] isEqualToString:selectedArticleId]) return a;
    }
    for (LRFeed *f in [store feeds]) {
        for (LRArticle *a in [f articles]) {
            if ([[a articleId] isEqualToString:selectedArticleId]) return a;
        }
    }
    return nil;
}

- (BOOL)ownsHeaderPoint:(NSPoint)point {
    if (point.y > lrHeaderHeight()) return YES;
    NSArray *controls = [NSArray arrayWithObjects:searchField, refreshBtn, subscribeBtn, markReadBtn, focusBtn, nil];
    for (NSView *v in controls) {
        if (v && ![v isHidden] && NSPointInRect(point, NSInsetRect([v frame], -4, -4))) {
            return YES;
        }
    }
    return NO;
}

- (void)setBanner:(NSString *)text isError:(BOOL)isErr {
    [bannerText release];
    bannerText = [text copy];
    bannerIsError = isErr;
    [self layoutAll];
}

- (void)dismissBanner:(id)sender {
    (void)sender;
    [self setBanner:nil isError:NO];
}

- (void)startApplication {
    [store loadOrSeedDemo];

    // Apply optional startup flags from NSUserDefaults (CLI args: -ReadingMode YES, -Theme Sepia, etc.)
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    if ([ud boolForKey:@"ReadingMode"]) readingMode = YES;
    NSString *themeArg = [[ud stringForKey:@"Theme"] lowercaseString];
    if ([themeArg isEqualToString:@"sepia"]) readerTheme = LRThemeSepia;
    else if ([themeArg isEqualToString:@"dark"]) readerTheme = LRThemeDark;
    else if ([themeArg isEqualToString:@"light"]) readerTheme = LRThemeLight;
    if ([ud boolForKey:@"Serif"]) readerUseSerif = YES;

    NSUInteger mask = NSTitledWindowMask | NSClosableWindowMask | NSMiniaturizableWindowMask | NSResizableWindowMask;
    LRReaderWindow *win = [[LRReaderWindow alloc] initWithContentRect:NSMakeRect(100, 100, 1280, 820)
                                                            styleMask:mask
                                                              backing:NSBackingStoreBuffered
                                                                defer:NO];
    [win setTitle:@"Lumen Reader"];
    [win setMinSize:NSMakeSize(860, 560)];
    [win setDelegate:(id)self];
    [win setReaderController:self];
    window = win;

    surface = [[[LRSurfaceView alloc] initWithFrame:NSMakeRect(0, 0, 1280, 820) controller:self] autorelease];
    [surface setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [window setContentView:surface];

    // Unified header interactive controls
    searchField = [[[NSSearchField alloc] initWithFrame:NSMakeRect(260, 13, 240, 32)] autorelease];
    [searchField setFont:LMFont(12.5, NO)];
    [searchField setTextColor:LMColor(kInk)];
    [[searchField cell] setPlaceholderString:@"Search articles & feeds…"];
    [searchField setTarget:self];
    [searchField setAction:@selector(searchSubmitted:)];
    [surface addSubview:searchField];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(searchTextDidChange:)
                                                 name:NSControlTextDidChangeNotification
                                               object:searchField];

    subscribeBtn = [[[LRPillButton alloc] initWithFrame:NSZeroRect title:@"Subscribe" style:LRBtnPrimary
                                                  glyph:LRGlyphPlus target:self action:@selector(showSubscribePanel:)] autorelease];
    [surface addSubview:subscribeBtn];

    refreshBtn = [[[LRPillButton alloc] initWithFrame:NSZeroRect title:@"Refresh" style:LRBtnSecondary
                                                glyph:LRGlyphRefresh target:self action:@selector(refreshAllFeeds:)] autorelease];
    [surface addSubview:refreshBtn];

    markReadBtn = [[[LRPillButton alloc] initWithFrame:NSZeroRect title:@"Mark Read" style:LRBtnSecondary
                                                 glyph:LRGlyphCheckAll target:self action:@selector(markAllReadAction:)] autorelease];
    [surface addSubview:markReadBtn];

    focusBtn = [[[LRPillButton alloc] initWithFrame:NSZeroRect title:@"Focus" style:LRBtnSecondary
                                              glyph:LRGlyphBook target:self action:@selector(toggleReadingMode:)] autorelease];
    [surface addSubview:focusBtn];

    spinner = [[[NSProgressIndicator alloc] initWithFrame:NSMakeRect(0, 0, 18, 18)] autorelease];
    [spinner setStyle:NSProgressIndicatorSpinningStyle];
    [spinner setIndeterminate:YES];
    [spinner setHidden:YES];
    [surface addSubview:spinner];

    bannerDismissBtn = [[[LRPillButton alloc] initWithFrame:NSZeroRect title:@"Dismiss" style:LRBtnSecondary
                                                      glyph:LRGlyphNone target:self action:@selector(dismissBanner:)] autorelease];
    [bannerDismissBtn setHidden:YES];
    [surface addSubview:bannerDismissBtn];

    // Left sidebar scroll + OPML footer buttons
    sidebarScroll = [[[NSScrollView alloc] initWithFrame:NSZeroRect] autorelease];
    [sidebarScroll setBorderType:NSNoBorder];
    [sidebarScroll setHasVerticalScroller:YES];
    [sidebarScroll setHasHorizontalScroller:NO];
    [sidebarScroll setAutohidesScrollers:YES];
    [sidebarScroll setDrawsBackground:YES];
    sidebarDocView = [[[LRSidebarView alloc] initWithFrame:NSMakeRect(0, 0, kSidebarW, 400) controller:self] autorelease];
    [sidebarScroll setDocumentView:sidebarDocView];
    [surface addSubview:sidebarScroll];

    importOpmlBtn = [[[LRPillButton alloc] initWithFrame:NSZeroRect title:@"Import OPML" style:LRBtnSecondary
                                                   glyph:LRGlyphImport target:self action:@selector(importOPMLAction:)] autorelease];
    [surface addSubview:importOpmlBtn];

    exportOpmlBtn = [[[LRPillButton alloc] initWithFrame:NSZeroRect title:@"Export" style:LRBtnSecondary
                                                   glyph:LRGlyphExport target:self action:@selector(exportOPMLAction:)] autorelease];
    [surface addSubview:exportOpmlBtn];

    // Middle article list filter pills + scroll
    filterAllBtn = [[[LRPillButton alloc] initWithFrame:NSZeroRect title:@"All" style:LRBtnActiveSoft
                                                  glyph:LRGlyphNone target:self action:@selector(filterAllAction:)] autorelease];
    filterUnreadBtn = [[[LRPillButton alloc] initWithFrame:NSZeroRect title:@"Unread" style:LRBtnGhost
                                                     glyph:LRGlyphNone target:self action:@selector(filterUnreadAction:)] autorelease];
    filterFavBtn = [[[LRPillButton alloc] initWithFrame:NSZeroRect title:@"★" style:LRBtnGhost
                                                  glyph:LRGlyphNone target:self action:@selector(filterFavoritesAction:)] autorelease];
    [surface addSubview:filterAllBtn];
    [surface addSubview:filterUnreadBtn];
    [surface addSubview:filterFavBtn];

    listScroll = [[[NSScrollView alloc] initWithFrame:NSZeroRect] autorelease];
    [listScroll setBorderType:NSNoBorder];
    [listScroll setHasVerticalScroller:YES];
    [listScroll setHasHorizontalScroller:NO];
    [listScroll setAutohidesScrollers:YES];
    [listScroll setDrawsBackground:YES];
    listDocView = [[[LRArticleListView alloc] initWithFrame:NSMakeRect(0, 0, kListW, 400) controller:self] autorelease];
    [listScroll setDocumentView:listDocView];
    [surface addSubview:listScroll];

    // Right reader action toolbar
    prevArtBtn = [[[LRPillButton alloc] initWithFrame:NSZeroRect title:@"" style:LRBtnGhost
                                                glyph:LRGlyphPrev target:self action:@selector(selectPreviousArticle:)] autorelease];
    nextArtBtn = [[[LRPillButton alloc] initWithFrame:NSZeroRect title:@"" style:LRBtnGhost
                                                glyph:LRGlyphNext target:self action:@selector(selectNextArticle:)] autorelease];
    toggleReadBtn = [[[LRPillButton alloc] initWithFrame:NSZeroRect title:@"Unread" style:LRBtnSecondary
                                                   glyph:LRGlyphNone target:self action:@selector(toggleSelectedRead:)] autorelease];
    toggleFavBtn = [[[LRPillButton alloc] initWithFrame:NSZeroRect title:@"Favorite" style:LRBtnSecondary
                                                  glyph:LRGlyphStar target:self action:@selector(toggleSelectedFavorite:)] autorelease];
    fontDownBtn = [[[LRPillButton alloc] initWithFrame:NSZeroRect title:@"A-" style:LRBtnSecondary
                                                 glyph:LRGlyphNone target:self action:@selector(decreaseFontSize:)] autorelease];
    fontUpBtn = [[[LRPillButton alloc] initWithFrame:NSZeroRect title:@"A+" style:LRBtnSecondary
                                               glyph:LRGlyphNone target:self action:@selector(increaseFontSize:)] autorelease];
    serifBtn = [[[LRPillButton alloc] initWithFrame:NSZeroRect title:@"Serif" style:LRBtnSecondary
                                              glyph:LRGlyphNone target:self action:@selector(toggleSerifFont:)] autorelease];
    themeBtn = [[[LRPillButton alloc] initWithFrame:NSZeroRect title:@"Auto" style:LRBtnSecondary
                                              glyph:LRGlyphTheme target:self action:@selector(cycleReaderTheme:)] autorelease];
    copyLinkBtn = [[[LRPillButton alloc] initWithFrame:NSZeroRect title:@"Copy Link" style:LRBtnSecondary
                                                 glyph:LRGlyphLink target:self action:@selector(copySelectedLink:)] autorelease];
    openLinkBtn = [[[LRPillButton alloc] initWithFrame:NSZeroRect title:@"Open" style:LRBtnSecondary
                                                 glyph:LRGlyphExternal target:self action:@selector(openSelectedLink:)] autorelease];
    NSArray *readerBtns = [NSArray arrayWithObjects:
        prevArtBtn, nextArtBtn, toggleReadBtn, toggleFavBtn,
        fontDownBtn, fontUpBtn, serifBtn, themeBtn, copyLinkBtn, openLinkBtn, nil];
    for (NSView *b in readerBtns) [surface addSubview:b];

    // Article editorial header + scrollable text view
    articleHeaderView = [[[LRArticleHeaderView alloc] initWithFrame:NSZeroRect controller:self] autorelease];
    [surface addSubview:articleHeaderView];

    articleScroll = [[[NSScrollView alloc] initWithFrame:NSZeroRect] autorelease];
    [articleScroll setBorderType:NSNoBorder];
    [articleScroll setHasVerticalScroller:YES];
    [articleScroll setHasHorizontalScroller:NO];
    [articleScroll setAutohidesScrollers:YES];
    [articleScroll setDrawsBackground:YES];

    articleTextView = [[[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, 620, 480)] autorelease];
    [articleTextView setEditable:NO];
    [articleTextView setSelectable:YES];
    [articleTextView setDrawsBackground:YES];
    [articleTextView setVerticallyResizable:YES];
    [articleTextView setHorizontallyResizable:NO];
    [articleTextView setTextContainerInset:NSMakeSize(32.0, 20.0)];
    [[articleTextView textContainer] setWidthTracksTextView:YES];
    [articleScroll setDocumentView:articleTextView];
    [surface addSubview:articleScroll];

    if (LMHeaderClass()) {
        [LMHeaderClass() attachTo:surface title:@"Reader" menuX:196];
    }

    // Handle optional startup OPML import or feed subscription via defaults
    NSString *importArg = [ud stringForKey:@"ImportOPML"];
    if ([importArg length]) [self importOPMLFromPath:importArg];
    NSString *subArg = [ud stringForKey:@"SubscribeURL"];
    if ([subArg length]) [self subscribeToURL:subArg title:nil folder:@"Subscriptions"];

    [self reloadDataAndSelectFirst:YES];
    [self layoutAll];

    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:self selector:@selector(appearanceChanged:) name:LMAppearanceDidChangeNotification object:nil];
    [center addObserver:self selector:@selector(appearanceChanged:) name:@"GSThemeDidActivateNotification" object:nil];
    [center addObserver:self selector:@selector(appearanceChanged:) name:NSSystemColorsDidChangeNotification object:nil];

    [window center];
    [window makeKeyAndOrderFront:nil];
    [window makeFirstResponder:articleTextView];
    [NSApp activateIgnoringOtherApps:YES];
}

- (void)appearanceChanged:(NSNotification *)note {
    (void)note;
    [searchField setTextColor:LMColor(kInk)];
    [self restyleReader];
    [[window contentView] setNeedsDisplay:YES];
    for (NSView *view in [surface subviews]) [view setNeedsDisplay:YES];
    for (NSScrollView *scroll in [NSArray arrayWithObjects:sidebarScroll, listScroll, articleScroll, nil]) {
        [[scroll contentView] setNeedsDisplay:YES];
        [[scroll documentView] setNeedsDisplay:YES];
    }
}

- (void)windowDidResize:(NSNotification *)note {
    (void)note;
    [self layoutAll];
}

- (void)layoutAll {
    if (!surface) return;
    NSRect b = [surface bounds];
    CGFloat w = NSWidth(b), h = NSHeight(b);
    CGFloat hdrH = lrHeaderHeight();
    CGFloat btnY = floor((hdrH - 30.0) / 2.0);

    // Header bar controls (right-aligned, leaving left side clear for LumenHeader)
    CGFloat rx = w - 14.0;
    [(LRPillButton *)focusBtn setTitle:(readingMode ? @"Exit Focus" : @"Focus")];
    [(LRPillButton *)focusBtn setStyle:(readingMode ? LRBtnActiveSoft : LRBtnSecondary)];
    CGFloat focusW = readingMode ? 98.0 : 78.0;
    rx -= focusW;
    [focusBtn setFrame:NSMakeRect(rx, btnY, focusW, 30.0)];

    rx -= 98.0;
    [markReadBtn setFrame:NSMakeRect(rx, btnY, 92.0, 30.0)];

    rx -= 90.0;
    [refreshBtn setFrame:NSMakeRect(rx, btnY, 84.0, 30.0)];

    rx -= 104.0;
    [subscribeBtn setFrame:NSMakeRect(rx, btnY, 98.0, 30.0)];

    [spinner setFrame:NSMakeRect(rx - 26.0, floor((hdrH - 18.0) / 2.0), 18.0, 18.0)];

    CGFloat leftMin = LMHeaderClass() ? 226.0 : 204.0;
    CGFloat searchRight = rx - (activeFetchCount > 0 ? 34.0 : 12.0);
    CGFloat searchW = MAX(150.0, MIN(280.0, searchRight - leftMin));
    [searchField setFrame:NSMakeRect(searchRight - searchW, floor((hdrH - 30.0) / 2.0), searchW, 30.0)];
    [searchField setHidden:(readingMode && w < 900)];

    CGFloat topY = hdrH;
    if ([bannerText length] > 0) {
        [bannerDismissBtn setHidden:NO];
        [bannerDismissBtn setFrame:NSMakeRect(w - 84.0, topY + 5.0, 72.0, 26.0)];
        topY += kBannerH;
    } else {
        [bannerDismissBtn setHidden:YES];
    }

    CGFloat bodyH = MAX(180.0, h - topY);

    // Hide or show left & middle panes based on Reading Mode
    [sidebarScroll setHidden:readingMode];
    [importOpmlBtn setHidden:readingMode];
    [exportOpmlBtn setHidden:readingMode];
    [filterAllBtn setHidden:readingMode];
    [filterUnreadBtn setHidden:readingMode];
    [filterFavBtn setHidden:readingMode];
    [listScroll setHidden:readingMode];

    if (!readingMode) {
        [sidebarScroll setFrame:NSMakeRect(0, topY, kSidebarW - 1.0, MAX(120.0, bodyH - kSidebarFooterH))];
        CGFloat sbInnerW = MAX(160.0, NSWidth([[sidebarScroll contentView] bounds]));
        [(LRSidebarView *)sidebarDocView rebuildForWidth:sbInnerW];

        CGFloat footY = h - kSidebarFooterH + 8.0;
        [importOpmlBtn setFrame:NSMakeRect(10.0, footY, 122.0, 28.0)];
        [exportOpmlBtn setFrame:NSMakeRect(138.0, footY, 86.0, 28.0)];

        // Middle list filter buttons
        CGFloat lx = kSidebarW + kListW - 12.0;
        [filterFavBtn setFrame:NSMakeRect(lx - 30.0, topY + 9.0, 30.0, 26.0)];
        [filterUnreadBtn setFrame:NSMakeRect(lx - 90.0, topY + 9.0, 56.0, 26.0)];
        [filterAllBtn setFrame:NSMakeRect(lx - 132.0, topY + 9.0, 38.0, 26.0)];

        [(LRPillButton *)filterAllBtn setStyle:(activeFilter == LRFilterAll ? LRBtnActiveSoft : LRBtnGhost)];
        [(LRPillButton *)filterUnreadBtn setStyle:(activeFilter == LRFilterUnread ? LRBtnActiveSoft : LRBtnGhost)];
        [(LRPillButton *)filterFavBtn setStyle:(activeFilter == LRFilterFavorites ? LRBtnAmberSoft : LRBtnGhost)];

        [listScroll setFrame:NSMakeRect(kSidebarW, topY + kSubHeaderH, kListW - 1.0, MAX(120.0, bodyH - kSubHeaderH))];
        CGFloat listInnerW = MAX(220.0, NSWidth([[listScroll contentView] bounds]));
        [(LRArticleListView *)listDocView rebuildForWidth:listInnerW];
    }

    // Right reader pane
    CGFloat readerX = readingMode ? 0.0 : (kSidebarW + kListW);
    CGFloat readerW = w - readerX;
    BOOL isDark = ([LRHTMLRenderer resolvedTheme:readerTheme] == LRThemeDark);
    LRPillTone tone = (isDark == LMIsDark()) ? LRBtnToneDesktop : (isDark ? LRBtnToneDark : LRBtnToneLight);

    NSArray *rBtns = [NSArray arrayWithObjects:
        prevArtBtn, nextArtBtn, toggleReadBtn, toggleFavBtn,
        fontDownBtn, fontUpBtn, serifBtn, themeBtn, copyLinkBtn, openLinkBtn, nil];
    for (LRPillButton *btn in rBtns) [btn setTone:tone];

    CGFloat ty = topY + 8.0;
    CGFloat leftX = readerX + 14.0;
    [prevArtBtn setFrame:NSMakeRect(leftX, ty, 28.0, 28.0)]; leftX += 32.0;
    [nextArtBtn setFrame:NSMakeRect(leftX, ty, 28.0, 28.0)]; leftX += 36.0;
    [toggleReadBtn setFrame:NSMakeRect(leftX, ty, 82.0, 28.0)]; leftX += 88.0;
    [toggleFavBtn setFrame:NSMakeRect(leftX, ty, 86.0, 28.0)];

    // Wrap the type controls below navigation in narrow split views.
    CGFloat toolbarH = readerToolbarHeight(readerW);
    ty += toolbarH - kSubHeaderH;
    CGFloat rightX = readerX + readerW - 14.0;
    [openLinkBtn setHidden:readerW < 410];
    [copyLinkBtn setHidden:readerW < 410];
    if (readerW >= 410) {
        [openLinkBtn setFrame:NSMakeRect(rightX - 68.0, ty, 68.0, 28.0)]; rightX -= 74.0;
        [copyLinkBtn setFrame:NSMakeRect(rightX - 88.0, ty, 88.0, 28.0)]; rightX -= 96.0;
    }
    [themeBtn setFrame:NSMakeRect(rightX - 72.0, ty, 72.0, 28.0)]; rightX -= 78.0;
    [serifBtn setFrame:NSMakeRect(rightX - 54.0, ty, 54.0, 28.0)]; rightX -= 60.0;
    [fontUpBtn setFrame:NSMakeRect(rightX - 34.0, ty, 34.0, 28.0)]; rightX -= 38.0;
    [fontDownBtn setFrame:NSMakeRect(rightX - 34.0, ty, 34.0, 28.0)];

    CGFloat contentTop = topY + toolbarH;
    CGFloat headerH = kArticleHeaderH;
    [articleHeaderView setFrame:NSMakeRect(readerX, contentTop, readerW, headerH)];

    CGFloat scrollY = contentTop + headerH;
    CGFloat scrollH = MAX(100.0, h - scrollY);
    if (readingMode) {
        CGFloat colW = MIN(760.0, readerW - 48.0);
        CGFloat colX = floor((readerW - colW) / 2.0);
        [articleScroll setFrame:NSMakeRect(readerX + colX, scrollY, colW, scrollH)];
    } else {
        [articleScroll setFrame:NSMakeRect(readerX, scrollY, readerW, scrollH)];
    }
    CGFloat tvW = MAX(1.0, NSWidth([[articleScroll contentView] bounds]));
    [articleTextView setFrame:NSMakeRect(0, 0, tvW, scrollH)];
    [[articleTextView textContainer] setContainerSize:NSMakeSize(MAX(200.0, tvW - 64.0), 1e7)];

    LRReaderPalette pal = [LRHTMLRenderer paletteForTheme:readerTheme];
    lrSetScrollBackground(sidebarScroll, lrSurfaceColor(kSidebarBg));
    lrSetScrollBackground(listScroll, lrSurfaceColor(kListBg));
    lrSetScrollBackground(articleScroll, LMRawColor(pal.paper));
    [articleTextView setBackgroundColor:LMRawColor(pal.paper)];
    [articleTextView setLinkTextAttributes:[NSDictionary dictionaryWithObjectsAndKeys:
        LMRawColor(pal.link), NSForegroundColorAttributeName,
        [NSNumber numberWithInt:NSUnderlineStyleSingle], NSUnderlineStyleAttributeName, nil]];

    [self updateReaderControlsState];
    [articleHeaderView setNeedsDisplay:YES];
    [surface setNeedsDisplay:YES];
}

- (void)updateReaderControlsState {
    LRArticle *art = [self selectedArticle];
    BOOL hasArt = (art != nil);
    [(LRPillButton *)toggleReadBtn setEnabled:hasArt];
    [(LRPillButton *)toggleFavBtn setEnabled:hasArt];
    [(LRPillButton *)copyLinkBtn setEnabled:(hasArt && [[art link] length] > 0)];
    [(LRPillButton *)openLinkBtn setEnabled:(hasArt && [[art link] length] > 0)];

    [(LRPillButton *)toggleReadBtn setTitle:(hasArt && [art isRead] ? @"Unread" : @"Read")];
    [(LRPillButton *)toggleFavBtn setTitle:(hasArt && [art isFavorite] ? @"Favorited" : @"Favorite")];
    [(LRPillButton *)toggleFavBtn setGlyph:(hasArt && [art isFavorite] ? LRGlyphStarFilled : LRGlyphStar)];
    [(LRPillButton *)toggleFavBtn setStyle:(hasArt && [art isFavorite] ? LRBtnAmberSoft : LRBtnSecondary)];

    [(LRPillButton *)serifBtn setStyle:(readerUseSerif ? LRBtnActiveSoft : LRBtnSecondary)];
    NSString *names[] = { @"Auto", @"Light", @"Sepia", @"Dark" };
    [(LRPillButton *)themeBtn setTitle:names[readerTheme]];
}

- (void)renderSelectedArticle {
    LRArticle *art = [self selectedArticle];
    [self updateReaderControlsState];
    [articleHeaderView setNeedsDisplay:YES];
    if (!art) {
        [[articleTextView textStorage] setAttributedString:[[[NSAttributedString alloc] initWithString:@""] autorelease]];
        return;
    }
    NSString *html = [[art contentHTML] length] ? [art contentHTML] : [art summary];
    NSAttributedString *rendered = [LRHTMLRenderer attributedStringFromHTML:html
                                                                   fontSize:readerFontSize
                                                                   useSerif:readerUseSerif
                                                                      theme:readerTheme];
    [[articleTextView textStorage] setAttributedString:rendered];
    [articleTextView scrollPoint:NSZeroPoint];
}

// Recolor the article without losing the reader's place.
- (void)restyleReader {
    NSPoint origin = [[articleScroll contentView] bounds].origin;
    [self layoutAll];
    [self renderSelectedArticle];
    [articleTextView sizeToFit];
    [articleTextView scrollPoint:origin];
}

- (void)reloadDataAndSelectFirst:(BOOL)selectFirst {
    NSArray *arts = [store articlesForFeedId:selectedFeedId filter:activeFilter searchQuery:searchQuery];
    [visibleArticles release];
    visibleArticles = [arts retain];

    BOOL foundCurrent = NO;
    if ([selectedArticleId length]) {
        for (LRArticle *a in visibleArticles) {
            if ([[a articleId] isEqualToString:selectedArticleId]) {
                foundCurrent = YES;
                break;
            }
        }
    }
    if (!foundCurrent && selectFirst && [visibleArticles count] > 0) {
        LRArticle *first = [visibleArticles objectAtIndex:0];
        [selectedArticleId release];
        selectedArticleId = [[first articleId] copy];
    } else if ([visibleArticles count] == 0) {
        [selectedArticleId release];
        selectedArticleId = nil;
    }

    CGFloat sbW = NSWidth([[sidebarScroll contentView] bounds]);
    CGFloat lsW = NSWidth([[listScroll contentView] bounds]);
    [(LRSidebarView *)sidebarDocView rebuildForWidth:(sbW > 10 ? sbW : kSidebarW - 16)];
    [(LRArticleListView *)listDocView rebuildForWidth:(lsW > 10 ? lsW : kListW - 16)];
    [self renderSelectedArticle];
    [surface setNeedsDisplay:YES];
}

- (void)selectSmartFilter:(LRArticleFilter)filter {
    [selectedFeedId release];
    selectedFeedId = nil;
    activeFilter = filter;
    [self reloadDataAndSelectFirst:YES];
    [self layoutAll];
}

- (void)selectFeedWithId:(NSString *)feedId {
    [selectedFeedId release];
    selectedFeedId = [feedId copy];
    if (activeFilter != LRFilterAll) activeFilter = LRFilterAll;
    [self reloadDataAndSelectFirst:YES];
    [self layoutAll];
}

- (void)selectArticleAtIndex:(NSUInteger)index {
    if (index >= [visibleArticles count]) return;
    LRArticle *art = [visibleArticles objectAtIndex:index];
    [selectedArticleId release];
    selectedArticleId = [[art articleId] copy];
    if (![art isRead]) {
        [art setRead:YES];
        [store saveToDisk:NULL];
    }
    [(LRSidebarView *)sidebarDocView rebuildForWidth:NSWidth([sidebarScroll bounds]) > 10 ? NSWidth([sidebarScroll bounds]) : kSidebarW - 1];
    [listDocView setNeedsDisplay:YES];
    [self renderSelectedArticle];
}

- (void)toggleFavoriteForArticle:(LRArticle *)article {
    if (!article) return;
    [article setFavorite:![article isFavorite]];
    [store saveToDisk:NULL];
    [self reloadDataAndSelectFirst:NO];
}

- (void)toggleReadForArticle:(LRArticle *)article {
    if (!article) return;
    [article setRead:![article isRead]];
    [store saveToDisk:NULL];
    [self reloadDataAndSelectFirst:NO];
}

// ============================================================================
// Search
// ============================================================================

- (void)searchTextDidChange:(NSNotification *)note {
    (void)note;
    [searchQuery release];
    searchQuery = [[searchField stringValue] copy] ?: [@"" copy];
    [self reloadDataAndSelectFirst:YES];
}

- (void)searchSubmitted:(id)sender {
    (void)sender;
    [searchQuery release];
    searchQuery = [[searchField stringValue] copy] ?: [@"" copy];
    [self reloadDataAndSelectFirst:YES];
}

- (void)focusSearchField:(id)sender {
    (void)sender;
    if (readingMode) {
        readingMode = NO;
        [self layoutAll];
    }
    [window makeFirstResponder:searchField];
}

- (void)clearSearch:(id)sender {
    (void)sender;
    [searchField setStringValue:@""];
    [searchQuery release];
    searchQuery = [@"" copy];
    [self reloadDataAndSelectFirst:YES];
}

// ============================================================================
// Article Navigation & Actions
// ============================================================================

- (void)selectNextArticle:(id)sender {
    (void)sender;
    if ([visibleArticles count] == 0) return;
    NSUInteger idx = 0;
    for (NSUInteger i = 0; i < [visibleArticles count]; i++) {
        if ([[[visibleArticles objectAtIndex:i] articleId] isEqualToString:selectedArticleId]) {
            idx = (i + 1 < [visibleArticles count]) ? (i + 1) : i;
            break;
        }
    }
    [self selectArticleAtIndex:idx];
}

- (void)selectPreviousArticle:(id)sender {
    (void)sender;
    if ([visibleArticles count] == 0) return;
    NSUInteger idx = 0;
    for (NSUInteger i = 0; i < [visibleArticles count]; i++) {
        if ([[[visibleArticles objectAtIndex:i] articleId] isEqualToString:selectedArticleId]) {
            idx = (i > 0) ? (i - 1) : 0;
            break;
        }
    }
    [self selectArticleAtIndex:idx];
}

- (void)toggleSelectedRead:(id)sender {
    (void)sender;
    [self toggleReadForArticle:[self selectedArticle]];
}

- (void)toggleSelectedFavorite:(id)sender {
    (void)sender;
    [self toggleFavoriteForArticle:[self selectedArticle]];
}

- (void)markAllReadAction:(id)sender {
    (void)sender;
    NSUInteger changed = [store markAllReadForFeedId:selectedFeedId];
    [store saveToDisk:NULL];
    [self reloadDataAndSelectFirst:NO];
    if (changed > 0) {
        [self setBanner:[NSString stringWithFormat:@"Marked %lu article%@ as read",
            (unsigned long)changed, changed == 1 ? @"" : @"s"] isError:NO];
    }
}

- (void)toggleReadingMode:(id)sender {
    (void)sender;
    readingMode = !readingMode;
    [self layoutAll];
    [self renderSelectedArticle];
}

- (void)increaseFontSize:(id)sender {
    (void)sender;
    if (readerFontSize < 22.0) {
        readerFontSize += 1.0;
        [self renderSelectedArticle];
    }
}

- (void)decreaseFontSize:(id)sender {
    (void)sender;
    if (readerFontSize > 12.0) {
        readerFontSize -= 1.0;
        [self renderSelectedArticle];
    }
}

- (void)resetFontSize:(id)sender {
    (void)sender;
    readerFontSize = 15.0;
    [self renderSelectedArticle];
}

- (void)toggleSerifFont:(id)sender {
    (void)sender;
    readerUseSerif = !readerUseSerif;
    [self updateReaderControlsState];
    [self renderSelectedArticle];
}

- (void)cycleReaderTheme:(id)sender {
    (void)sender;
    readerTheme = (LRReaderTheme)((readerTheme + 1) % 4);
    [self restyleReader];
}

- (void)setThemeAuto:(id)sender  { (void)sender; readerTheme = LRThemeAuto;  [self restyleReader]; }
- (void)setThemeLight:(id)sender { (void)sender; readerTheme = LRThemeLight; [self restyleReader]; }
- (void)setThemeSepia:(id)sender { (void)sender; readerTheme = LRThemeSepia; [self restyleReader]; }
- (void)setThemeDark:(id)sender  { (void)sender; readerTheme = LRThemeDark;  [self restyleReader]; }

- (void)filterAllAction:(id)sender { (void)sender; activeFilter = LRFilterAll; [self reloadDataAndSelectFirst:YES]; [self layoutAll]; }
- (void)filterUnreadAction:(id)sender { (void)sender; activeFilter = LRFilterUnread; [self reloadDataAndSelectFirst:YES]; [self layoutAll]; }
- (void)filterFavoritesAction:(id)sender { (void)sender; activeFilter = LRFilterFavorites; [self reloadDataAndSelectFirst:YES]; [self layoutAll]; }

- (void)copySelectedLink:(id)sender {
    (void)sender;
    LRArticle *art = [self selectedArticle];
    if (!art || ![[art link] length]) return;
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    [pb declareTypes:[NSArray arrayWithObject:NSStringPboardType] owner:nil];
    [pb setString:[art link] forType:NSStringPboardType];
    [self setBanner:[NSString stringWithFormat:@"Copied article link: %@", [art link]] isError:NO];
}

- (void)openSelectedLink:(id)sender {
    (void)sender;
    LRArticle *art = [self selectedArticle];
    if (!art || ![LRStore isSafeWebURL:[art link]]) return;
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *opener = @"/usr/lib/lumenstep/bin/xdg-open";
    if (![fm isExecutableFileAtPath:opener]) {
        opener = @"/usr/bin/xdg-open";
    }
    if ([fm isExecutableFileAtPath:opener]) {
        NS_DURING
            [NSTask launchedTaskWithLaunchPath:opener arguments:[NSArray arrayWithObject:[art link]]];
            [self setBanner:[NSString stringWithFormat:@"Opened %@ in browser", [art link]] isError:NO];
        NS_HANDLER
            [self copySelectedLink:nil];
        NS_ENDHANDLER
    } else {
        [self copySelectedLink:nil];
    }
}

// ============================================================================
// Real Async Feed Updates
// ============================================================================

- (void)startFetchForFeed:(LRFeed *)feed {
    if (!feed || [feed isFetching]) return;
    [feed setFetching:YES];
    [feed setLastError:nil];
    activeFetchCount++;
    [spinner setHidden:NO];
    [spinner startAnimation:nil];
    [fetcher fetchFeed:feed];
}

- (void)refreshAllFeeds:(id)sender {
    (void)sender;
    if ([fetcher isOfflineMode]) {
        [self setBanner:@"Offline mode active — displaying cached articles" isError:NO];
        return;
    }
    NSUInteger queued = 0;
    for (LRFeed *feed in [store feeds]) {
        if ([feed isDemoOnly]) continue;
        [self startFetchForFeed:feed];
        queued++;
    }
    if (queued == 0) {
        [self setBanner:@"Built-in demo library is up to date — subscribe to a live RSS/Atom URL or import OPML to fetch updates" isError:NO];
    } else {
        [self layoutAll];
        [(LRSidebarView *)sidebarDocView rebuildForWidth:kSidebarW - 1];
    }
}

- (void)refreshSelectedFeed:(id)sender {
    (void)sender;
    LRFeed *feed = [store feedWithId:selectedFeedId];
    if (!feed) {
        [self refreshAllFeeds:nil];
        return;
    }
    if ([feed isDemoOnly]) {
        [self setBanner:[NSString stringWithFormat:@"%@ is a bundled demo feed (offline fixture)", [feed title]] isError:NO];
        return;
    }
    [self startFetchForFeed:feed];
    [self layoutAll];
}

- (void)feedFetcherDidFinish:(LRFetchResult *)result {
    if (activeFetchCount > 0) activeFetchCount--;
    if (activeFetchCount == 0) {
        [spinner stopAnimation:nil];
        [spinner setHidden:YES];
    }

    LRFeed *feed = [store feedWithId:[result feedId]];
    if (feed) {
        [feed setFetching:NO];
        if ([result isSuccess]) {
            [feed setLastError:nil];
            [feed setLastFetchedAt:[NSDate date]];
            if ([result etag]) [feed setEtag:[result etag]];
            if ([result lastModified]) [feed setLastModified:[result lastModified]];

            if ([result isNotModified]) {
                [self setBanner:[NSString stringWithFormat:@"%@ is up to date (304 Not Modified)", [feed title]] isError:NO];
            } else if ([result parsedFeed]) {
                LRParsedFeed *pf = [result parsedFeed];
                if ([[pf title] length]) [feed setTitle:[pf title]];
                if ([[pf subtitle] length]) [feed setSubtitle:[pf subtitle]];
                if ([[pf siteURL] length]) [feed setSiteURL:[pf siteURL]];
                NSUInteger added = [feed mergeArticles:[pf articles]];
                [store saveToDisk:NULL];
                [self setBanner:[NSString stringWithFormat:@"Updated %@ (%@) — %lu new article%@",
                    [feed title], [pf formatName], (unsigned long)added, added == 1 ? @"" : @"s"] isError:NO];
            }
        } else {
            [feed setLastError:[result errorMessage]];
            [self setBanner:[NSString stringWithFormat:@"%@: %@", [feed title], [result errorMessage] ?: @"Update failed"] isError:YES];
        }
    }

    [self reloadDataAndSelectFirst:(selectedArticleId == nil)];
    [self layoutAll];
}

// ============================================================================
// Subscribe Panel & OPML / Legacy Grr Import & Export
// ============================================================================

- (void)showSubscribePanel:(id)sender {
    (void)sender;
    if (!subscribePanel) {
        subscribePanel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 460, 232)
                                                    styleMask:(NSTitledWindowMask | NSClosableWindowMask)
                                                      backing:NSBackingStoreBuffered
                                                        defer:NO];
        [subscribePanel setTitle:@"Subscribe to Feed"];
        NSView *cv = [subscribePanel contentView];

        NSTextField *urlLbl = [[[NSTextField alloc] initWithFrame:NSMakeRect(20, 186, 420, 18)] autorelease];
        [urlLbl setBezeled:NO]; [urlLbl setDrawsBackground:NO]; [urlLbl setEditable:NO]; [urlLbl setSelectable:NO];
        [urlLbl setFont:LMFont(12, YES)]; [urlLbl setTextColor:LMColor(kInk)];
        [urlLbl setStringValue:@"RSS or Atom Feed URL (http:// or https://)"];
        [cv addSubview:urlLbl];

        subURLField = [[[NSTextField alloc] initWithFrame:NSMakeRect(20, 156, 420, 26)] autorelease];
        [subURLField setFont:LMFont(12.5, NO)];
        [[subURLField cell] setPlaceholderString:@"https://example.org/feed.xml"];
        [cv addSubview:subURLField];

        NSTextField *titleLbl = [[[NSTextField alloc] initWithFrame:NSMakeRect(20, 124, 200, 18)] autorelease];
        [titleLbl setBezeled:NO]; [titleLbl setDrawsBackground:NO]; [titleLbl setEditable:NO]; [titleLbl setSelectable:NO];
        [titleLbl setFont:LMFont(12, YES)]; [titleLbl setTextColor:LMColor(kInk)];
        [titleLbl setStringValue:@"Custom Title (optional)"];
        [cv addSubview:titleLbl];

        subTitleField = [[[NSTextField alloc] initWithFrame:NSMakeRect(20, 94, 200, 26)] autorelease];
        [subTitleField setFont:LMFont(12.5, NO)];
        [cv addSubview:subTitleField];

        NSTextField *folderLbl = [[[NSTextField alloc] initWithFrame:NSMakeRect(236, 124, 204, 18)] autorelease];
        [folderLbl setBezeled:NO]; [folderLbl setDrawsBackground:NO]; [folderLbl setEditable:NO]; [folderLbl setSelectable:NO];
        [folderLbl setFont:LMFont(12, YES)]; [folderLbl setTextColor:LMColor(kInk)];
        [folderLbl setStringValue:@"Folder"];
        [cv addSubview:folderLbl];

        subFolderField = [[[NSTextField alloc] initWithFrame:NSMakeRect(236, 94, 204, 26)] autorelease];
        [subFolderField setFont:LMFont(12.5, NO)];
        [subFolderField setStringValue:@"Subscriptions"];
        [cv addSubview:subFolderField];

        subErrorLabel = [[[NSTextField alloc] initWithFrame:NSMakeRect(20, 62, 420, 22)] autorelease];
        [subErrorLabel setBezeled:NO]; [subErrorLabel setDrawsBackground:NO]; [subErrorLabel setEditable:NO]; [subErrorLabel setSelectable:NO];
        [subErrorLabel setFont:LMFont(11.5, NO)]; [subErrorLabel setTextColor:LMColor(kRed)];
        [subErrorLabel setStringValue:@""];
        [cv addSubview:subErrorLabel];

        NSButton *cancelBtn = [[[NSButton alloc] initWithFrame:NSMakeRect(238, 18, 92, 32)] autorelease];
        [cancelBtn setTitle:@"Cancel"];
        [cancelBtn setBezelStyle:NSRoundedBezelStyle];
        [cancelBtn setTarget:self];
        [cancelBtn setAction:@selector(cancelSubscribePanel:)];
        [cv addSubview:cancelBtn];

        NSButton *okBtn = [[[NSButton alloc] initWithFrame:NSMakeRect(338, 18, 102, 32)] autorelease];
        [okBtn setTitle:@"Subscribe"];
        [okBtn setBezelStyle:NSRoundedBezelStyle];
        [okBtn setKeyEquivalent:@"\r"];
        [okBtn setTarget:self];
        [okBtn setAction:@selector(confirmSubscribePanel:)];
        [cv addSubview:okBtn];
    }
    [subURLField setStringValue:@""];
    [subTitleField setStringValue:@""];
    [subFolderField setStringValue:@"Subscriptions"];
    [subErrorLabel setStringValue:@""];
    [subscribePanel center];
    [subscribePanel makeKeyAndOrderFront:nil];
    [subscribePanel makeFirstResponder:subURLField];
}

- (void)cancelSubscribePanel:(id)sender {
    (void)sender;
    [subscribePanel orderOut:nil];
}

- (void)confirmSubscribePanel:(id)sender {
    (void)sender;
    NSString *url = [[subURLField stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![LRStore isSafeWebURL:url]) {
        [subErrorLabel setStringValue:@"Enter a valid http:// or https:// feed URL."];
        return;
    }
    NSString *t = [subTitleField stringValue];
    NSString *f = [subFolderField stringValue];
    [subscribePanel orderOut:nil];
    [self subscribeToURL:url title:t folder:f];
}

- (BOOL)subscribeToURL:(NSString *)url title:(NSString *)title folder:(NSString *)folder {
    LRFeed *feed = [store addFeedWithURL:url title:title folder:folder];
    if (!feed) {
        [self setBanner:@"Blocked unsafe feed URL (only http:// and https:// allowed)" isError:YES];
        return NO;
    }
    [store saveToDisk:NULL];
    [selectedFeedId release];
    selectedFeedId = [[feed feedId] copy];
    [self reloadDataAndSelectFirst:YES];
    [self startFetchForFeed:feed];
    [self layoutAll];
    return YES;
}

- (void)unsubscribeSelectedFeed:(id)sender {
    (void)sender;
    if (![selectedFeedId length]) return;
    LRFeed *f = [store feedWithId:selectedFeedId];
    NSString *name = [f title] ?: @"Feed";
    if ([store removeFeedWithId:selectedFeedId]) {
        [selectedFeedId release];
        selectedFeedId = nil;
        [store saveToDisk:NULL];
        [self reloadDataAndSelectFirst:YES];
        [self setBanner:[NSString stringWithFormat:@"Unsubscribed from %@", name] isError:NO];
    }
}

- (BOOL)importOPMLFromPath:(NSString *)path {
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (![data length]) {
        [self setBanner:[NSString stringWithFormat:@"Could not read OPML file: %@", [path lastPathComponent]] isError:YES];
        return NO;
    }
    NSString *err = nil;
    NSArray *subs = [LROPMLCodec parseOPMLData:data error:&err];
    if (!subs) {
        [self setBanner:[NSString stringWithFormat:@"OPML import blocked: %@", err ?: @"Invalid OPML"] isError:YES];
        return NO;
    }
    NSUInteger count = 0;
    for (LROPMLSubscription *s in subs) {
        LRFeed *f = [store addFeedWithURL:[s feedURL] title:[s title] folder:[s folderName]];
        if (f) {
            if ([[s siteURL] length]) [f setSiteURL:[s siteURL]];
            count++;
        }
    }
    [store saveToDisk:NULL];
    [self reloadDataAndSelectFirst:NO];
    [self setBanner:[NSString stringWithFormat:@"Imported %lu subscription%@ from %@",
        (unsigned long)count, count == 1 ? @"" : @"s", [path lastPathComponent]] isError:NO];
    return YES;
}

- (BOOL)exportOPMLToPath:(NSString *)path {
    NSData *data = [LROPMLCodec exportOPMLDataForStore:store title:@"Lumen Reader Subscriptions"];
    if (![data writeToFile:path atomically:YES]) {
        [self setBanner:@"Failed to write OPML export file" isError:YES];
        return NO;
    }
    [self setBanner:[NSString stringWithFormat:@"Exported %lu subscriptions to %@",
        (unsigned long)[[store feeds] count], [path lastPathComponent]] isError:NO];
    return YES;
}

- (void)importOPMLAction:(id)sender {
    (void)sender;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setTitle:@"Import OPML Subscriptions"];
    [panel setCanChooseFiles:YES];
    [panel setCanChooseDirectories:NO];
    [panel setAllowsMultipleSelection:NO];
    [panel setAllowedFileTypes:[NSArray arrayWithObjects:@"opml", @"xml", nil]];
    if ([panel runModal] == NSOKButton) {
        NSString *p = [[panel URL] path];
        if ([p length]) [self importOPMLFromPath:p];
    }
}

- (void)exportOPMLAction:(id)sender {
    (void)sender;
    NSSavePanel *panel = [NSSavePanel savePanel];
    [panel setTitle:@"Export OPML Subscriptions"];
    [panel setNameFieldStringValue:@"LumenReader-Subscriptions.opml"];
    if ([panel runModal] == NSOKButton) {
        NSString *p = [[panel URL] path];
        if ([p length]) [self exportOPMLToPath:p];
    }
}

- (void)importLegacyGrrAction:(id)sender {
    (void)sender;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setTitle:@"Import Classic GNUstep Grr Library (.plist)"];
    [panel setCanChooseFiles:YES];
    [panel setCanChooseDirectories:NO];
    [panel setAllowsMultipleSelection:NO];
    if ([panel runModal] == NSOKButton) {
        NSString *p = [[panel URL] path];
        if ([p length]) {
            NSString *err = nil;
            NSUInteger count = [store importLegacyGrrPlistAtPath:p error:&err];
            if (count > 0) {
                [store saveToDisk:NULL];
                [self reloadDataAndSelectFirst:NO];
                [self setBanner:[NSString stringWithFormat:@"Migrated %lu feed%@ from legacy Grr library",
                    (unsigned long)count, count == 1 ? @"" : @"s"] isError:NO];
            } else {
                [self setBanner:(err ?: @"No feeds imported from Grr plist") isError:YES];
            }
        }
    }
}

- (void)showAboutPanel:(id)sender {
    (void)sender;
    NSRunInformationalAlertPanel(@"Lumen Reader",
        @"Modernized GNUstep Grr RSS & Atom Reader for LumenStep.\n\n"
        @"• Native AppKit + LumenKit on Wayland\n"
        @"• Non-executing HTML typography (reuses Grr HTML-Entities.plist)\n"
        @"• XXE-hardened RSS 2.0, RSS 1.0/RDF, Atom 1.0 & OPML 2.0\n"
        @"• Licensed under GPL-3.0-or-later",
        @"OK", nil, nil);
}

@end
