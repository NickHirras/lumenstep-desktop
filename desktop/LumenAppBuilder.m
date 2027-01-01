// SPDX-License-Identifier: GPL-2.0-or-later
// LumenAppBuilder: flagship conversational + visual personal app studio for ~/Apps/
#define _GNU_SOURCE
#import "../kit/LumenUtility.inc"
#import "../kit/LumenBar.inc"
#import "../kit/LumenSegments.inc"
#import "../kit/LumenForm.inc"
#import "../kit/LumenRowList.inc"
#import "../kit/LumenSelection.inc"
#import "../kit/LumenChoice.h"
#import "../kit/LumenMenu.h"
#import "../kit/LumenIcons.h"
#import "../kit/LumenProgress.inc"
#import "../kit/LumenMeter.inc"
#import "../kit/LumenDisclosureRow.inc"
#import "../kit/LumenMarkdown.inc"
#import "../kit/LumenTask.h"
#include "app-icons.h"
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

// ============================================================================
// Small JSON, Color & Icon Helpers
// ============================================================================

static NSString *bStr(id d, NSString *key) {
    if (![d isKindOfClass:[NSDictionary class]]) return @"";
    id v = [(NSDictionary *)d objectForKey:key];
    if ([v isKindOfClass:[NSString class]]) return (NSString *)v;
    if ([v respondsToSelector:@selector(stringValue)]) return [v stringValue];
    return @"";
}

static NSArray *bArr(id d, NSString *key) {
    if (![d isKindOfClass:[NSDictionary class]]) return [NSArray array];
    id v = [(NSDictionary *)d objectForKey:key];
    return [v isKindOfClass:[NSArray class]] ? (NSArray *)v : [NSArray array];
}

static NSDictionary *bDict(id d, NSString *key) {
    if (![d isKindOfClass:[NSDictionary class]]) return [NSDictionary dictionary];
    id v = [(NSDictionary *)d objectForKey:key];
    return [v isKindOfClass:[NSDictionary class]] ? (NSDictionary *)v : [NSDictionary dictionary];
}

static BOOL bBool(id d, NSString *key) {
    if (![d isKindOfClass:[NSDictionary class]]) return NO;
    id v = [(NSDictionary *)d objectForKey:key];
    return [v respondsToSelector:@selector(boolValue)] ? [v boolValue] : NO;
}

static NSInteger bInt(id d, NSString *key) {
    if (![d isKindOfClass:[NSDictionary class]]) return 0;
    id v = [(NSDictionary *)d objectForKey:key];
    return [v respondsToSelector:@selector(integerValue)] ? [v integerValue] : 0;
}

static LMIcon bIconEnum(NSString *name) {
    NSString *n = [name lowercaseString] ?: @"";
    if ([n isEqualToString:@"plus"]) return LMIconPlus;
    if ([n isEqualToString:@"folder"]) return LMIconFolder;
    if ([n isEqualToString:@"search"]) return LMIconSearch;
    if ([n isEqualToString:@"trash"]) return LMIconTrash;
    if ([n isEqualToString:@"share"]) return LMIconSend;
    if ([n isEqualToString:@"camera"]) return LMIconImage;
    if ([n isEqualToString:@"mic"]) return LMIconAudio;
    if ([n isEqualToString:@"globe"]) return LMIconGlobe;
    if ([n isEqualToString:@"check"]) return LMIconCheck;
    if ([n isEqualToString:@"edit"]) return LMIconEdit;
    if ([n isEqualToString:@"play"]) return LMIconPlay;
    if ([n isEqualToString:@"settings"]) return LMIconSliders;
    if ([n isEqualToString:@"notes"]) return LMIconDocument;
    if ([n isEqualToString:@"chart"]) return LMIconHistory;
    if ([n isEqualToString:@"contacts"]) return LMIconPerson;
    if ([n isEqualToString:@"calendar"]) return LMIconCalendar;
    if ([n isEqualToString:@"mail"]) return LMIconMail;
    if ([n isEqualToString:@"sparkles"]) return LMIconStar;
    if ([n isEqualToString:@"gauge"]) return LMIconClock;
    if ([n isEqualToString:@"table"]) return LMIconGrid;
    if ([n isEqualToString:@"code"]) return LMIconTerminal;
    if ([n isEqualToString:@"layers"]) return LMIconColumns;
    return LMIconPackage;
}

static NSColor *bIconTint(NSString *name, BOOL dark) {
    NSString *n = [name lowercaseString] ?: @"";
    if ([n isEqualToString:@"cobalt"]) return dark ? LMRawColor(0x6BA6FF) : LMRawColor(0x2B5FD9);
    if ([n isEqualToString:@"emerald"]) return dark ? LMRawColor(0x4DD9C0) : LMRawColor(0x0E8A78);
    if ([n isEqualToString:@"sunset"]) return dark ? LMRawColor(0xFF9E66) : LMRawColor(0xD9463E);
    if ([n isEqualToString:@"violet"]) return dark ? LMRawColor(0xB39DFF) : LMRawColor(0x6246EA);
    if ([n isEqualToString:@"rose"]) return dark ? LMRawColor(0xFF8AB2) : LMRawColor(0xC42D6F);
    if ([n isEqualToString:@"amber"]) return dark ? LMRawColor(0xFFC466) : LMRawColor(0xC96408);
    if ([n isEqualToString:@"slate"]) return dark ? LMRawColor(0x94A6C0) : LMRawColor(0x475569);
    if ([n isEqualToString:@"gauge"]) return dark ? LMRawColor(0x6BA6FF) : LMRawColor(0x2B5FD9);
    if ([n isEqualToString:@"contacts"]) return dark ? LMRawColor(0xB39DFF) : LMRawColor(0x6246EA);
    if ([n isEqualToString:@"camera"]) return dark ? LMRawColor(0x4DD9C0) : LMRawColor(0x0E8A78);
    if ([n isEqualToString:@"chart"]) return dark ? LMRawColor(0xFFB366) : LMRawColor(0xC96408);
    if ([n isEqualToString:@"sparkles"]) return dark ? LMRawColor(0x9FA8FF) : LMRawColor(0x4C35DE);
    if ([n isEqualToString:@"notes"]) return dark ? LMRawColor(0x63C5FF) : LMRawColor(0x1672C4);
    if ([n isEqualToString:@"table"]) return dark ? LMRawColor(0x52D1A0) : LMRawColor(0x137F58);
    if ([n isEqualToString:@"layers"]) return dark ? LMRawColor(0xA99BFF) : LMRawColor(0x5E43E8);
    return dark ? LMRawColor(0x88A8FF) : LMRawColor(0x3B5BDB);
}

static NSString *bFormatClock(NSTimeInterval secs) {
    NSInteger s = MAX(0, (NSInteger)secs);
    NSInteger m = s / 60;
    NSInteger r = s % 60;
    return [NSString stringWithFormat:@"%ld:%02ld", (long)m, (long)r];
}

static NSString *bFormatEffortLabel(NSString *eff) {
    NSString *low = [[eff ?: @"" stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
    if (![low length]) return @"";
    if ([low isEqualToString:@"xhigh"]) return @"XHigh";
    return [low capitalizedString];
}

static NSArray *bExtractPromptKeywords(NSString *prompt) {
    static const char *const pairs[][2] = {
        {"canvas", "2D Canvas"}, {"draw", "2D Canvas"}, {"sketch", "2D Canvas"}, {"diagram", "2D Canvas"},
        {"website", "Web Preview"}, {"html", "Web Preview"}, {"page", "Web Preview"}, {"site", "Web Preview"},
        {"timer", "Timers"}, {"pomodoro", "Timers"}, {"clock", "Timers"}, {"stopwatch", "Timers"},
        {"markdown", "Rich Editor"}, {"editor", "Rich Editor"}, {"write", "Rich Editor"}, {"draft", "Rich Editor"},
        {"csv", "Data Tools"}, {"json", "Data Tools"}, {"convert", "Data Tools"}, {"format", "Data Tools"}, {"clean", "Data Tools"},
        {"photo", "Images"}, {"image", "Images"}, {"picture", "Images"}, {"gallery", "Images"},
        {"chart", "Charts"}, {"graph", "Charts"}, {"analytics", "Charts"}, {"dashboard", "Charts"},
        {"table", "Records"}, {"inventory", "Records"}, {"catalog", "Records"}, {"tracker", "Records"},
        {"schedule", "Schedules"}, {"recurring", "Schedules"}, {"remind", "Schedules"}, {"calendar", "Schedules"},
        {"search", "Search"}, {"filter", "Search"}, {"tag", "Search"},
        {"export", "Export"}, {"report", "Export"}, {"pdf", "Export"},
        {"ocr", "Offline OCR"}, {"scan", "Offline OCR"}, {"receipt", "Offline OCR"},
        {"voice", "Voice"}, {"audio", "Voice"}, {"transcribe", "Voice"},
        {"habit", "Progress"}, {"workout", "Progress"}, {"goal", "Progress"}, {"streak", "Progress"},
        {"budget", "Finance"}, {"expense", "Finance"}, {"finance", "Finance"}, {"invoice", "Finance"},
        {"crm", "Contacts"}, {"contact", "Contacts"}, {"client", "Contacts"}, {"deal", "Contacts"},
        {"vehicle", "Vehicles"}, {"car", "Vehicles"}, {"maintenance", "Vehicles"},
        {"note", "Notes"}, {"journal", "Notes"}, {"wiki", "Notes"},
        {NULL, NULL}
    };
    NSString *low = [prompt lowercaseString] ?: @"";
    NSMutableArray *found = [NSMutableArray array];
    for (int i = 0; pairs[i][0] != NULL && [found count] < 6; i++) {
        NSString *needle = [NSString stringWithUTF8String:pairs[i][0]];
        NSString *label = [NSString stringWithUTF8String:pairs[i][1]];
        if ([low rangeOfString:needle].location != NSNotFound && ![found containsObject:label]) {
            [found addObject:label];
        }
    }
    if (![found count]) {
        [found addObject:@"Native Wayland UI"];
        [found addObject:@"Sandboxed Runtime"];
        [found addObject:@"4-Layout Checks"];
    }
    return found;
}

static void bDrawFourPointStar(NSPoint center, CGFloat outerR, CGFloat angleRad, NSColor *fill) {
    if (outerR <= 0.4) return;
    CGFloat innerR = outerR * 0.28;
    NSBezierPath *path = [NSBezierPath bezierPath];
    for (int i = 0; i < 8; i++) {
        double a = angleRad + (double)i * (M_PI * 0.25);
        CGFloat r = (i % 2 == 0) ? outerR : innerR;
        NSPoint pt = NSMakePoint(center.x + (CGFloat)cos(a) * r, center.y + (CGFloat)sin(a) * r);
        if (i == 0) [path moveToPoint:pt];
        else [path lineToPoint:pt];
    }
    [path closePath];
    [fill setFill];
    [path fill];
}

static void bDrawAuroraRect(NSRect r, CGFloat radius, double phase, BOOL dark, CGFloat strength) {
    NSBezierPath *clip = [NSBezierPath bezierPathWithRoundedRect:r xRadius:radius yRadius:radius];
    [NSGraphicsContext saveGraphicsState];
    [clip addClip];
    NSColor *c0 = dark ? LMRawColor(0x161E34) : LMRawColor(0xEEF2FF);
    NSColor *c1 = dark ? LMRawColor(0x1D1E3B) : LMRawColor(0xF3EEFF);
    NSColor *c2 = dark ? LMRawColor(0x132635) : LMRawColor(0xE8F7FC);
    NSGradient *bg = [[[NSGradient alloc] initWithColors:[NSArray arrayWithObjects:c0, c1, c2, nil]] autorelease];
    [bg drawInBezierPath:clip angle:(CGFloat)(18.0 + 18.0 * sin(phase * 0.5))];

    CGFloat ox = (CGFloat)(0.5 + 0.34 * cos(phase * 0.7));
    CGFloat oy = (CGFloat)(0.18 + 0.14 * sin(phase * 0.9));
    NSPoint glowCenter = NSMakePoint(NSMinX(r) + ox * NSWidth(r), NSMinY(r) + oy * NSHeight(r));
    CGFloat glowR = MAX(NSWidth(r), NSHeight(r)) * 0.62;
    NSColor *gA = [LMRawColor(0x5E7BFF) colorWithAlphaComponent:(dark ? 0.24 : 0.14) * strength];
    NSColor *gB = [LMRawColor(0xA66BFF) colorWithAlphaComponent:(dark ? 0.14 : 0.09) * strength];
    NSColor *gC = [NSColor colorWithCalibratedRed:0 green:0 blue:0 alpha:0];
    NSGradient *orb = [[[NSGradient alloc] initWithColors:[NSArray arrayWithObjects:gA, gB, gC, nil]] autorelease];
    [orb drawFromCenter:glowCenter radius:0 toCenter:glowCenter radius:glowR options:0];

    CGFloat ox2 = (CGFloat)(0.5 - 0.36 * cos(phase * 0.55));
    CGFloat oy2 = (CGFloat)(0.82 - 0.18 * sin(phase * 0.65));
    NSPoint glow2 = NSMakePoint(NSMinX(r) + ox2 * NSWidth(r), NSMinY(r) + oy2 * NSHeight(r));
    NSColor *tA = [LMRawColor(0x2EC4B6) colorWithAlphaComponent:(dark ? 0.16 : 0.10) * strength];
    NSGradient *orb2 = [[[NSGradient alloc] initWithColors:[NSArray arrayWithObjects:tA, gC, nil]] autorelease];
    [orb2 drawFromCenter:glow2 radius:0 toCenter:glow2 radius:glowR * 0.75 options:0];
    [NSGraphicsContext restoreGraphicsState];

    NSColor *edgeA = [LMRawColor(dark ? 0x6F8BFF : 0x4C6EF5) colorWithAlphaComponent:(dark ? 0.68 : 0.50) * strength];
    NSColor *edgeB = [LMRawColor(dark ? 0xA882FF : 0x7950F2) colorWithAlphaComponent:(dark ? 0.55 : 0.42) * strength];
    NSColor *edgeC = [LMRawColor(dark ? 0x45D9C4 : 0x12B886) colorWithAlphaComponent:(dark ? 0.48 : 0.36) * strength];
    NSGradient *borderGrad = [[[NSGradient alloc] initWithColors:[NSArray arrayWithObjects:edgeA, edgeB, edgeC, edgeA, nil]] autorelease];
    [NSGraphicsContext saveGraphicsState];
    NSBezierPath *outer = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r, 0.75, 0.75) xRadius:radius yRadius:radius];
    [outer setLineWidth:1.6];
    NSBezierPath *inner = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r, 2.25, 2.25) xRadius:MAX(2, radius - 1.5) yRadius:MAX(2, radius - 1.5)];
    NSBezierPath *ring = [NSBezierPath bezierPath];
    [ring appendBezierPath:outer];
    [ring appendBezierPath:inner];
    [ring setWindingRule:NSEvenOddWindingRule];
    [borderGrad drawInBezierPath:ring angle:(CGFloat)(phase * 38.0)];
    [NSGraphicsContext restoreGraphicsState];
}

static CGFloat bTextHeight(NSString *text, NSFont *font, CGFloat width) {
    if (![text length] || width <= 8.0) return 0.0;
    NSDictionary *attrs = [NSDictionary dictionaryWithObject:font forKey:NSFontAttributeName];
    NSRect r = [text boundingRectWithSize:NSMakeSize(width, 1e6)
                                  options:NSStringDrawingUsesLineFragmentOrigin
                               attributes:attrs];
    return ceil(NSHeight(r));
}

static CGFloat bDrawPill(NSString *text, NSPoint origin, NSColor *bg, NSColor *stroke, NSColor *fg, NSFont *font, CGFloat height) {
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        font, NSFontAttributeName,
        fg, NSForegroundColorAttributeName, nil];
    NSSize ts = [text sizeWithAttributes:attrs];
    CGFloat w = ceil(ts.width) + 18.0;
    NSRect pr = NSMakeRect(origin.x, origin.y, w, height);
    NSBezierPath *pill = [NSBezierPath bezierPathWithRoundedRect:pr xRadius:height * 0.5 yRadius:height * 0.5];
    [bg setFill];
    [pill fill];
    if (stroke) {
        [stroke setStroke];
        [pill setLineWidth:1.0];
        [pill stroke];
    }
    [text drawAtPoint:NSMakePoint(floor(NSMinX(pr) + (w - ts.width) * 0.5),
                                  floor(NSMinY(pr) + (height - ts.height) * 0.5))
       withAttributes:attrs];
    return w;
}

static NSString *bDesktopDir(void) {
    NSArray *cands = [NSArray arrayWithObjects:
        @"/desktop",
        @"/usr/lib/lumenstep/desktop",
        [[[NSFileManager defaultManager] currentDirectoryPath] stringByAppendingPathComponent:@"desktop"],
        nil];
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *dir in cands) {
        if ([fm fileExistsAtPath:[dir stringByAppendingPathComponent:@"app_builder_backend.py"]])
            return dir;
    }
    return @"/usr/lib/lumenstep/desktop";
}

static NSDictionary *bCallBackend(NSDictionary *request) {
    NSData *payload = [NSJSONSerialization dataWithJSONObject:request options:0 error:NULL];
    if (!payload) return [NSDictionary dictionaryWithObject:@"Invalid request" forKey:@"error"];
    NSString *script = [bDesktopDir() stringByAppendingPathComponent:@"app_builder_backend.py"];
    NSTask *task = [[[NSTask alloc] init] autorelease];
    [task setLaunchPath:@"/usr/bin/python3"];
    [task setArguments:[NSArray arrayWithObjects:@"-B", script, nil]];
    NSPipe *inPipe = [NSPipe pipe];
    NSPipe *outPipe = [NSPipe pipe];
    [task setStandardInput:inPipe];
    [task setStandardOutput:outPipe];
    [task launch];
    [[inPipe fileHandleForWriting] writeData:payload];
    [[inPipe fileHandleForWriting] closeFile];
    NSData *outData = [[outPipe fileHandleForReading] readDataToEndOfFile];
    LMTaskEnded(task);
    id parsed = [NSJSONSerialization JSONObjectWithData:outData options:0 error:NULL];
    return [parsed isKindOfClass:[NSDictionary class]]
        ? (NSDictionary *)parsed
        : [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:NO], @"ok", @"Backend failed", @"error", nil];
}

static LMBarButton *bMakeButton(NSString *label, NSString *tip, id target, SEL action, NSRect frame) {
    LMBarButton *btn = [[[LMBarButton alloc] initWithFrame:frame] autorelease];
    [btn configure:label ?: @"" label:label ?: @"" selected:NO palette:LMPaletteCurrent()];
    [btn setTarget:target];
    [btn setAction:action];
    if ([tip length]) [btn setToolTip:tip];
    return btn;
}

static NSString *bResolveSettingsBinary(void) {
    NSArray *cands = [NSArray arrayWithObjects:
        @"/usr/bin/lumen-settings",
        @"/usr/lib/lumenstep/show-apps",
        nil];
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *p in cands) {
        if ([fm isExecutableFileAtPath:p]) return p;
    }
    return nil;
}

@interface LMBuilderFlipped : NSView
@end
@implementation LMBuilderFlipped
- (BOOL)isFlipped { return YES; }
@end

@interface LMBuilderPlate : LMBuilderFlipped {
    BOOL drawsBorder;
    CGFloat cornerRadius;
}
@property (nonatomic, assign) BOOL drawsBorder;
@property (nonatomic, assign) CGFloat cornerRadius;
@end
@implementation LMBuilderPlate
@synthesize drawsBorder, cornerRadius;
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        drawsBorder = YES;
        cornerRadius = LMRadiusPlate;
    }
    return self;
}
- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    LMPalette p = LMPaletteCurrent();
    NSRect r = NSInsetRect([self bounds], 0.5, 0.5);
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:r xRadius:cornerRadius yRadius:cornerRadius];
    [LMRawColor(p.controlBg) setFill];
    [path fill];
    if (drawsBorder) {
        [LMRawColor(p.border) setStroke];
        [path setLineWidth:LMStrokeRule];
        [path stroke];
    }
}
@end

@interface LMBuilderPromptView : NSTextView {
    id promptOwner;
    SEL sendSel;
    NSString *placeholder;
}
@property (nonatomic, assign) id promptOwner;
@property (nonatomic, assign) SEL sendSel;
@property (nonatomic, copy) NSString *placeholder;
@end
@implementation LMBuilderPromptView
@synthesize promptOwner, sendSel, placeholder;
- (void)dealloc { [placeholder release]; [super dealloc]; }
- (void)keyDown:(NSEvent *)event {
    NSString *chars = [event charactersIgnoringModifiers];
    unichar ch = [chars length] ? [chars characterAtIndex:0] : 0;
    NSUInteger mods = [event modifierFlags] & (NSControlKeyMask | NSCommandKeyMask);
    if ((ch == '\r' || ch == '\n') && mods && promptOwner && sendSel) {
        [promptOwner performSelector:sendSel withObject:self];
        return;
    }
    [super keyDown:event];
}
- (void)drawRect:(NSRect)dirty {
    [super drawRect:dirty];
    if (![[[self textStorage] string] length] && [placeholder length]) {
        LMPalette p = LMPaletteCurrent();
        NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFontWeight(14, 400), NSFontAttributeName,
            LMRawColor(p.muted), NSForegroundColorAttributeName, nil];
        NSSize inset = [self textContainerInset];
        NSRect r = NSMakeRect(inset.width + 4.0, inset.height,
                              MAX(0.0, NSWidth([self bounds]) - inset.width * 2.0 - 8.0),
                              MAX(0.0, NSHeight([self bounds]) - inset.height * 2.0));
        [placeholder drawInRect:r withAttributes:attrs];
    }
}
@end

// ============================================================================
// Sidebar List with Vector Icon Squircle Tiles
// ============================================================================

@interface LMBuilderList : LMRowList {
    NSArray *rows;
    NSString *selectedKey;
    NSString *listTitle;
    BOOL showIcons;
    id owner;
    SEL selectSel;
}
@property (nonatomic, assign) id owner;
@property (nonatomic, assign) SEL selectSel;
@property (nonatomic, copy) NSString *listTitle;
@property (nonatomic, assign) BOOL showIcons;
- (void)setRows:(NSArray *)newRows selected:(NSString *)sel;
@end
@implementation LMBuilderList
@synthesize owner, selectSel, listTitle, showIcons;
- (BOOL)isFlipped { return YES; }
- (void)dealloc { [rows release]; [selectedKey release]; [listTitle release]; [super dealloc]; }
- (void)setRows:(NSArray *)newRows selected:(NSString *)sel {
    [rows release]; rows = [(newRows ?: [NSArray array]) copy];
    [selectedKey release]; selectedKey = [(sel ?: @"") copy];
    NSMutableArray *keys = [NSMutableArray array];
    for (NSDictionary *r in rows) [keys addObject:bStr(r, @"key")];
    [self publishRows:keys selected:[selectedKey length] ? selectedKey : nil];
    [self setNeedsDisplay:YES];
}
- (NSString *)accessibilityLabel { return listTitle ?: @"Items"; }
- (NSString *)findTitleForRow:(NSUInteger)i { return i < [rows count] ? bStr([rows objectAtIndex:i], @"title") : nil; }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    if (i >= [rows count]) return @"";
    NSDictionary *r = [rows objectAtIndex:i];
    return [NSString stringWithFormat:@"%@ %@", bStr(r, @"title"), bStr(r, @"detail")];
}
- (NSRect)rectForRow:(NSUInteger)i {
    CGFloat h = showIcons ? 48.0 : 44.0;
    return NSMakeRect(0, (CGFloat)i * h, NSWidth([self bounds]), h - 2.0);
}
- (BOOL)selectRow:(NSUInteger)i {
    if (i == NSNotFound || i >= [rows count]) return YES;
    NSDictionary *r = [rows objectAtIndex:i];
    NSString *k = bStr(r, @"key");
    [selectedKey release]; selectedKey = [k copy];
    [self publishRows:[rowSelection keys] selected:k];
    if (owner && selectSel) [owner performSelector:selectSel withObject:k];
    [self setNeedsDisplay:YES];
    return YES;
}
- (BOOL)activateRow:(NSUInteger)i { return [self selectRow:i]; }
- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    [[self window] makeFirstResponder:self];
    for (NSUInteger i = 0; i < [rows count]; i++) {
        if (!NSPointInRect(p, [self rectForRow:i])) continue;
        [self lumenAccessibilityFocusAtIndex:i];
        [self selectRow:i];
        return;
    }
}
- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    LMPalette p = LMPaletteCurrent();
    for (NSUInteger i = 0; i < [rows count]; i++) {
        NSRect r = [self rectForRow:i];
        [self drawSelectionForRow:i inRect:r];
        NSDictionary *row = [rows objectAtIndex:i];
        CGFloat textX = 10.0;
        if (showIcons) {
            NSString *iconName = bStr(row, @"icon");
            NSColor *tint = bIconTint(iconName, p.dark);
            NSRect tile = NSMakeRect(8, floor(NSMidY(r) - 14.0), 28, 28);
            NSBezierPath *tp = [NSBezierPath bezierPathWithRoundedRect:tile xRadius:8 yRadius:8];
            [[tint colorWithAlphaComponent:p.dark ? 0.22 : 0.14] setFill];
            [tp fill];
            [[tint colorWithAlphaComponent:p.dark ? 0.40 : 0.28] setStroke];
            [tp setLineWidth:1.0];
            [tp stroke];
            LMDrawIcon(bIconEnum(iconName), NSInsetRect(tile, 6, 6), tint, NO);
            textX = 44.0;
        }
        NSDictionary *ta = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFontWeight(13, 500), NSFontAttributeName, LMRawColor(p.ink), NSForegroundColorAttributeName, nil];
        NSDictionary *da = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFontWeight(11, 400), NSFontAttributeName, LMRawColor(p.muted), NSForegroundColorAttributeName, nil];
        [bStr(row, @"title") drawInRect:NSMakeRect(textX, NSMinY(r) + 7, MAX(0, NSWidth(r) - textX - 10), 17) withAttributes:ta];
        [bStr(row, @"detail") drawInRect:NSMakeRect(textX, NSMinY(r) + 25, MAX(0, NSWidth(r) - textX - 10), 15) withAttributes:da];
    }
}
@end

// ============================================================================
// Flagship Studio Feed Stage (Hero Playground, Live Synthesis Theatre, Artifact & Diff Cards)
// ============================================================================

@interface LMStudioIdea : NSObject {
@public
    NSString *icon;
    NSString *title;
    NSString *desc;
    NSArray *tags;
    NSString *prompt;
}
@end
@implementation LMStudioIdea
- (void)dealloc {
    [icon release]; [title release]; [desc release]; [tags release]; [prompt release];
    [super dealloc];
}
@end

@interface LMStudioTurn : NSObject {
@public
    NSString *kind;           // @"user", @"artifact", @"error", @"info"
    NSString *text;
    NSString *note;
    NSString *infoTitle;
    NSString *agent;
    NSString *appName;
    NSString *appIcon;
    NSString *appAccent;
    NSString *appPath;
    NSString *detail;
    NSString *elapsed;
    NSString *unifiedDiff;
    NSDictionary *artifact;
    BOOL repaired;
    BOOL expanded;            // user full prompt OR artifact diff drawer
    BOOL runningLive;
    BOOL pinned;
    NSRect hitRect;
}
@end
@implementation LMStudioTurn
- (void)dealloc {
    [kind release]; [text release]; [note release]; [infoTitle release]; [agent release]; [appName release]; [appIcon release];
    [appAccent release]; [appPath release]; [detail release]; [elapsed release]; [unifiedDiff release];
    [artifact release];
    [super dealloc];
}
@end

@class LMAppBuilderController;

@interface LMStudioFeedView : LMBuilderFlipped {
@public
    LMAppBuilderController *controller;
    NSMutableArray *turns;
    NSArray *ideas;
    NSMutableArray *ideaRects;
    NSInteger hoveredIdea;
    BOOL showHero;
    BOOL isSynthesizing;
    NSTimeInterval synthStartAt;
    NSTimeInterval celebrationUntil;
    NSTimeInterval celebrationStart;
    NSArray *promptKeywords;
    NSDictionary *telemetry;
    NSString *synthAgentLabel;
    NSString *synthPromptTitle;
    LMLoadingIndicator *theatreSpinner;
    LMProgress *theatreProgress;
    NSMutableArray *dynamicControls;
    NSMutableDictionary *diffToggleByIdx;
    NSMutableDictionary *userToggleByIdx;
    double animPhase;
    NSTimeInterval frameReq;
    NSTimer *fallbackAnimTimer;
    BOOL lastHadMotion;
}
- (void)layoutFeedForWidth:(CGFloat)w;
- (void)syncAnimationState;
@end

static NSArray *bDefaultIdeas(void) {
    NSMutableArray *list = [NSMutableArray array];
    const struct { const char *icon; const char *title; const char *desc; const char *t1; const char *t2; const char *prompt; } specs[] = {
        {
            "layers",
            "Page & Layout Studio",
            "Arrange sections on a visual canvas and preview responsive HTML output.",
            "2D Canvas", "Live Preview",
            "Build a Page & Layout Studio app with a visual 2D canvas of page blocks (Header, Hero, Feature Grid, Footer) that I can add, select, edit text and colors for, reorder, preview in a live HTML preview pane, open in a browser preview, and export as index.html. No database needed."
        },
        {
            "notes",
            "Markdown & Note Desk",
            "Draft documents in a clean editor with live Markdown rendering and export.",
            "Live Preview", "File Export",
            "Build a Markdown & Note Desk app with a sidebar list of notes, search bar, Markdown editor, live rendered preview pane, word count stat, and one-click export to Markdown or HTML files."
        },
        {
            "table",
            "CSV & Data Cleaner",
            "Open CSV or JSON files, filter and normalize columns, chart values & export.",
            "Open/Save", "Charts",
            "Build a CSV & Data Cleaner utility where I can open a local CSV or JSON file, preview rows in a table, filter by keyword, trim whitespace or remove duplicate rows, view column summary stats and a bar chart, and save the cleaned result back to a file. No database needed."
        },
        {
            "chart",
            "Habit & Focus Tracker",
            "Log daily habits or focus sessions, visualize streaks, and stay on target.",
            "Charts", "SQLite",
            "Build a Habit & Focus Tracker app with a list of daily habits, one-click completion logging, streak KPI cards, a weekly progress bar chart, optional notes, SQLite persistence, and a Markdown summary export."
        },
    };
    for (int i = 0; i < 4; i++) {
        LMStudioIdea *it = [[LMStudioIdea new] autorelease];
        it->icon = [[NSString stringWithUTF8String:specs[i].icon] copy];
        it->title = [[NSString stringWithUTF8String:specs[i].title] copy];
        it->desc = [[NSString stringWithUTF8String:specs[i].desc] copy];
        it->tags = [[NSArray arrayWithObjects:[NSString stringWithUTF8String:specs[i].t1], [NSString stringWithUTF8String:specs[i].t2], nil] retain];
        it->prompt = [[NSString stringWithUTF8String:specs[i].prompt] copy];
        [list addObject:it];
    }
    return list;
}

static NSString *const bMicroNarrations[] = {
    @"Planning your layout & workflows…",
    @"Shaping native Wayland windows & spacing…",
    @"Balancing Light, Dark & compact layouts…",
    @"Wiring zero-freeze Python handlers…",
    @"Checking accessibility labels & contrast…",
    @"Polishing finishing touches for instant launch…",
};
static const int bMicroNarrationCount = 6;

@interface LMAppBuilderController : NSObject <NSApplicationDelegate, NSWindowDelegate, LMFormDelegate, NSTextViewDelegate> {
    LMDocumentWindow *window;
    NSView *contentHost;
    LMBuilderList *appsList;
    LMBarButton *newIdeaBtn;
    LMBarButton *newAppBtn;
    LMSegments *modeSegments;
    LMBarButton *runBtn;
    LMBarButton *undoBtn;
    LMBarButton *redoBtn;
    LMBarButton *pickBtn;
    LMBarButton *shareBtn;
    LMBarButton *filesBtn;
    NSTextField *statusLabel;

    // Build mode (Flagship Stage + Composer Dock)
    NSView *buildPane;
    LMScrollView *feedScroll;
    LMStudioFeedView *feedView;
    LMBuilderPlate *composerDock;
    LMBuilderPromptView *promptView;
    LMBarButton *sendPromptBtn;
    NSMenuItem *autoRunMenuItem;
    NSTextField *agentLbl;
    LMChoice *providerChoice;
    NSTextField *modelLbl;
    LMChoice *modelChoice;
    NSTextField *effortLbl;
    LMChoice *effortChoice;
    LMBarButton *connectAIBtn;
    LMLoadingIndicator *aiSpinner;
    LMMeter *budgetMeter;
    NSTextField *budgetLabel;
    LMBarButton *budgetSwitchBtn;
    NSString *suggestedCloudProviderID;
    BOOL budgetBarVisible;

    // Inspector mode
    NSView *inspectorPane;
    NSTextField *identityLabel;
    LMChoice *appIconChoice;
    LMChoice *appAccentChoice;
    LMBarButton *pinDockBtn;
    LMBuilderList *outlineList;
    LMForm *propForm;
    LMChoice *roleChoice;
    LMChoice *iconChoice;
    NSButton *destructiveSwitch;
    LMBarButton *applyNodeBtn;

    // Code mode
    NSView *codePane;
    LMSegments *fileSegments;
    NSTextView *codeView;
    LMBarButton *saveCodeBtn;
    LMBuilderList *diagList;

    NSMutableArray *apps;
    NSArray *providersCatalog;
    NSMutableArray *currentModelIDs;
    NSMutableArray *currentEffortIDs;
    NSString *selectedProviderID;
    NSString *selectedModelID;
    NSString *selectedEffortID;
    NSArray *templates;
    NSArray *icons;
    NSArray *outlineNodes;
    NSArray *diagnostics;
    NSMutableArray *undoStack;
    NSMutableArray *redoStack;
    NSString *currentAppPath;
    NSString *currentAppIcon;
    NSString *currentAppAccent;
    BOOL currentAppPinned;
    NSString *currentManifestText;
    NSString *currentAppPy;
    NSString *preTurnManifestText;
    NSString *preTurnAppPy;
    NSString *selectedNodeID;
    NSString *pendingBundlePath;
    NSDictionary *pendingFixError;
    NSString *initialArgPath;
    NSString *initialErrorPath;
    NSString *initialPickPath;
    NSString *lastSentPrompt;
    NSString *aiProgressPath;
    NSTimer *aiProgressTimer;
    NSString *pickReplyPath;
    NSTimer *pickPollTimer;
    NSTimeInterval pickDeadline;
    NSInteger activeMode;
    NSInteger activeCodeFile;
    BOOL buildingPrompt;
    BOOL autoRunAfterBuild;
    BOOL syncingPickers;
}
- (id)initWithOpenPath:(NSString *)path fixError:(NSString *)errPath pickFile:(NSString *)pickPath;
- (void)syncActionButtons;
- (void)pollAIProgress:(NSTimer *)timer;
- (void)pollPickElement:(NSTimer *)timer;
- (void)applyPickedElementFile:(NSString *)path;
- (void)pickElementClicked:(id)sender;
- (void)previewFreshSampleData:(id)sender;
- (void)togglePinDock:(id)sender;
- (void)appIdentityChanged:(id)sender;
- (void)syncIdentityControls;
- (BOOL)canUndoUpdate;
- (void)undoRevision:(id)sender;
- (void)applyLoadedAppResult:(NSDictionary *)res;
- (void)finishStartupLoad:(NSDictionary *)bundle;
- (void)finishAITurn:(NSDictionary *)res;
- (void)loadAppAtPath:(NSString *)path;
- (void)syncInspectorOutline;
- (void)populateInspectorForNodeID:(NSString *)nid;
- (void)syncCodeView;
- (void)updateDiagnosticsFromValidation:(NSDictionary *)validation;
- (void)layoutAll;
- (void)presentBundleReview:(NSString *)bundlePath;
- (void)prefillPrompt:(NSString *)text;
- (void)launchAppFromCard:(id)sender;
- (void)switchToMode:(NSInteger)mode;
- (void)showNewAppSheet:(id)sender;
- (void)openAISettings:(id)sender;
- (void)sendAIPrompt:(id)sender;
- (void)rebuildModelPickerForProviderIndex:(NSInteger)pIdx preferredModel:(NSString *)wantModel preferredEffort:(NSString *)wantEffort;
- (void)rebuildEffortPickerForModel:(NSDictionary *)modelObj preferredEffort:(NSString *)wantEffort;
- (void)persistAuthorSelectionAsync;
- (NSString *)activeAuthorDisplayStamp;
- (NSString *)activeAuthorKey;
- (NSArray *)sidebarRows;
- (void)relayoutFeedKeepingBottom:(BOOL)scrollBottom;
- (void)updateModelBudgetBar;
- (void)switchToSuggestedCloud:(id)sender;
@end

static void bUpdateTheatreProgress(LMProgress *bar, NSDictionary *tele) {
    if (!bar) return;
    NSInteger stageIdx = bInt(tele, @"stage_index");
    NSInteger tokens = bInt(tele, @"tokens");
    NSString *hl = bStr(tele, @"headline");
    if (stageIdx <= 0 && tokens <= 0) {
        [bar setCompleted:0 total:0 label:hl];
        return;
    }
    NSInteger pct = 8;
    if (stageIdx == 0) pct = 8 + MIN((NSInteger)16, tokens / 12);
    else if (stageIdx == 1) pct = 26 + MIN((NSInteger)30, tokens / 22);
    else if (stageIdx == 2) pct = 58 + MIN((NSInteger)28, tokens / 28);
    else if (stageIdx == 3) pct = 91;
    else pct = 96;
    [bar setCompleted:(NSUInteger)MAX(1, MIN(99, pct)) total:100 label:hl];
}

// ============================================================================
// LMStudioFeedView Implementation
// ============================================================================

@implementation LMStudioFeedView

- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        turns = [NSMutableArray new];
        ideas = [bDefaultIdeas() retain];
        ideaRects = [NSMutableArray new];
        hoveredIdea = -1;
        showHero = YES;
        dynamicControls = [NSMutableArray new];
        diffToggleByIdx = [NSMutableDictionary new];
        userToggleByIdx = [NSMutableDictionary new];

        theatreSpinner = [[[LMLoadingIndicator alloc] initWithFrame:NSMakeRect(0, 0, 24, 24)] autorelease];
        [theatreSpinner setHidden:YES];
        [self addSubview:theatreSpinner];

        theatreProgress = [[[LMProgress alloc] initWithFrame:NSMakeRect(0, 0, 200, 12)] autorelease];
        [theatreProgress setStyle:LMProgressStyleLinear];
        [theatreProgress setWavy:YES];
        [theatreProgress setHidden:YES];
        [self addSubview:theatreProgress];
    }
    return self;
}

- (void)dealloc {
    [fallbackAnimTimer invalidate];
    [fallbackAnimTimer release];
    [turns release];
    [ideas release];
    [ideaRects release];
    [promptKeywords release];
    [telemetry release];
    [synthAgentLabel release];
    [synthPromptTitle release];
    [dynamicControls release];
    [diffToggleByIdx release];
    [userToggleByIdx release];
    [super dealloc];
}

- (BOOL)wantsAnim {
    if (!isSynthesizing && celebrationUntil <= LMMotionNow()) return NO;
    return YES;
}

- (void)stopAnimTimer {
    if (fallbackAnimTimer) {
        [fallbackAnimTimer invalidate];
        [fallbackAnimTimer release];
        fallbackAnimTimer = nil;
    }
}

- (void)animTick:(NSTimer *)t {
    (void)t;
    if (![self wantsAnim]) {
        [self stopAnimTimer];
        [theatreSpinner setWorking:NO];
        [theatreProgress setWorking:NO];
        [self setNeedsDisplay:YES];
        return;
    }
    if (!LMReducedMotion()) {
        animPhase += 0.065;
    }
    [self setNeedsDisplay:YES];
}

- (void)syncAnimationState {
    BOOL active = [self wantsAnim];
    if (active) {
        if (!LMReducedMotion() && !fallbackAnimTimer) {
            fallbackAnimTimer = [[NSTimer scheduledTimerWithTimeInterval:(1.0 / 30.0)
                                                                  target:self
                                                                selector:@selector(animTick:)
                                                                userInfo:nil
                                                                 repeats:YES] retain];
        }
        [theatreSpinner setHidden:!isSynthesizing];
        [theatreSpinner setWorking:isSynthesizing];
        [theatreProgress setHidden:!isSynthesizing];
        [theatreProgress setWorking:isSynthesizing];
        if (isSynthesizing) {
            bUpdateTheatreProgress(theatreProgress, telemetry);
        }
    } else {
        [self stopAnimTimer];
        [theatreSpinner setWorking:NO];
        [theatreSpinner setHidden:YES];
        [theatreProgress setWorking:NO];
        [theatreProgress setHidden:YES];
    }
    lastHadMotion = active;
    [self setNeedsDisplay:YES];
}

- (void)resetCursorRects {
    [super resetCursorRects];
    for (NSUInteger i = 0; i < [ideaRects count]; i++) {
        NSRect r = [[ideaRects objectAtIndex:i] rectValue];
        [self addCursorRect:r cursor:[NSCursor pointingHandCursor]];
    }
}

- (void)mouseMoved:(NSEvent *)event {
    if (!showHero || isSynthesizing) {
        if (hoveredIdea >= 0) { hoveredIdea = -1; [self setNeedsDisplay:YES]; }
        return;
    }
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSInteger found = -1;
    for (NSUInteger i = 0; i < [ideaRects count]; i++) {
        if (NSPointInRect(p, [[ideaRects objectAtIndex:i] rectValue])) {
            found = (NSInteger)i;
            break;
        }
    }
    if (found != hoveredIdea) {
        hoveredIdea = found;
        [self setNeedsDisplay:YES];
    }
}

- (void)mouseDown:(NSEvent *)event {
    if (!showHero || isSynthesizing || !controller) return;
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    for (NSUInteger i = 0; i < [ideaRects count]; i++) {
        if (NSPointInRect(p, [[ideaRects objectAtIndex:i] rectValue]) && i < [ideas count]) {
            LMStudioIdea *it = [ideas objectAtIndex:i];
            [controller prefillPrompt:it->prompt];
            return;
        }
    }
}

- (void)clearDynamicControls {
    for (NSView *v in dynamicControls) {
        [v removeFromSuperview];
    }
    [dynamicControls removeAllObjects];
}

- (void)toggleDiffClicked:(id)sender {
    NSInteger idx = [sender tag];
    if (idx < 0 || idx >= (NSInteger)[turns count]) return;
    LMStudioTurn *turn = [turns objectAtIndex:(NSUInteger)idx];
    turn->expanded = !turn->expanded;
    if (controller) [controller relayoutFeedKeepingBottom:NO];
}

- (void)togglePromptClicked:(id)sender {
    NSInteger idx = [sender tag];
    if (idx < 0 || idx >= (NSInteger)[turns count]) return;
    LMStudioTurn *turn = [turns objectAtIndex:(NSUInteger)idx];
    turn->expanded = !turn->expanded;
    if (controller) [controller relayoutFeedKeepingBottom:NO];
}

- (void)suggestionClicked:(id)sender {
    NSString *title = [sender title] ?: @"";
    if (![title length] || !controller) return;
    NSString *clean = [title hasPrefix:@"✦ "] ? [title substringFromIndex:2] : title;
    [controller prefillPrompt:[NSString stringWithFormat:@"%@ while preserving all existing data and records.", clean]];
}

- (void)inspectClicked:(id)sender { (void)sender; [controller switchToMode:1]; }
- (void)codeClicked:(id)sender { (void)sender; [controller switchToMode:2]; }
- (void)templateLinkClicked:(id)sender { [controller showNewAppSheet:sender]; }
- (void)launchCardClicked:(id)sender { [controller launchAppFromCard:sender]; }
- (void)pinCardClicked:(id)sender { (void)sender; [controller togglePinDock:sender]; }
- (void)undoCardClicked:(id)sender { (void)sender; [controller undoRevision:sender]; }

- (CGFloat)diffViewHeight:(NSString *)diffText {
    if (![diffText length]) return 60.0;
    NSArray *lines = [diffText componentsSeparatedByString:@"\n"];
    NSUInteger shown = MIN((NSUInteger)220, [lines count]);
    return MAX(64.0, MIN(340.0, (CGFloat)shown * 16.0 + 20.0));
}

- (void)layoutFeedForWidth:(CGFloat)w {
    [self clearDynamicControls];
    [ideaRects removeAllObjects];
    CGFloat contentW = MAX(280.0, w - 32.0);
    CGFloat x = 16.0;
    CGFloat y = 14.0;
    LMPalette pal = LMPaletteCurrent();

    if (showHero && ![turns count] && !isSynthesizing) {
        CGFloat heroH = 148.0;
        y += heroH + 16.0;
        BOOL twoCol = contentW >= 500.0;
        CGFloat gap = 12.0;
        CGFloat cardW = twoCol ? floor((contentW - gap) * 0.5) : contentW;
        CGFloat cardH = 104.0;
        for (NSUInteger i = 0; i < [ideas count]; i++) {
            NSUInteger col = twoCol ? (i % 2) : 0;
            NSUInteger row = twoCol ? (i / 2) : i;
            NSRect cr = NSMakeRect(x + (CGFloat)col * (cardW + gap), y + (CGFloat)row * (cardH + gap), cardW, cardH);
            [ideaRects addObject:[NSValue valueWithRect:cr]];
        }
        NSUInteger rows = twoCol ? 2 : [ideas count];
        y += (CGFloat)rows * cardH + (CGFloat)(rows - 1) * gap + 18.0;

        LMBarButton *tplBtn = bMakeButton(@"Or start instantly from an offline template…", @"Open built-in template picker", self, @selector(templateLinkClicked:), NSMakeRect(x, y, MIN(contentW, 310.0), 32.0));
        [tplBtn setOutlined:YES];
        [self addSubview:tplBtn];
        [dynamicControls addObject:tplBtn];
        y += 46.0;
    }

    NSInteger latestArtifactIdx = -1;
    for (NSInteger ti = 0; ti < (NSInteger)[turns count]; ti++) {
        LMStudioTurn *t = [turns objectAtIndex:(NSUInteger)ti];
        if ([t->kind isEqualToString:@"artifact"]) latestArtifactIdx = ti;
    }

    for (NSInteger ti = 0; ti < (NSInteger)[turns count]; ti++) {
        LMStudioTurn *t = [turns objectAtIndex:(NSUInteger)ti];
        if ([t->kind isEqualToString:@"user"]) {
            CGFloat bubbleMaxW = floor(contentW * 0.80);
            CGFloat innerW = MAX(120.0, bubbleMaxW - 28.0);
            NSFont *uf = LMFontWeight(13.5, 400);
            CGFloat fullH = bTextHeight(t->text, uf, innerW);
            BOOL needsCollapse = fullH > 88.0;
            CGFloat shownH = (needsCollapse && !t->expanded) ? 74.0 : fullH;
            CGFloat bh = shownH + 26.0 + (needsCollapse ? 26.0 : 0.0);
            CGFloat bx = x + contentW - bubbleMaxW;
            t->hitRect = NSMakeRect(bx, y, bubbleMaxW, bh);
            if (needsCollapse) {
                LMBarButton *tb = bMakeButton(t->expanded ? @"Show less" : @"Show full prompt",
                                              @"Expand or collapse prompt",
                                              self,
                                              @selector(togglePromptClicked:),
                                              NSMakeRect(bx + 12.0, y + shownH + 20.0, 128.0, 24.0));
                [tb setTag:ti];
                [tb setOutlined:YES];
                [self addSubview:tb];
                [dynamicControls addObject:tb];
            }
            y += bh + 14.0;
        } else if ([t->kind isEqualToString:@"artifact"]) {
            CGFloat cardTop = y;
            CGFloat mdW = MAX(160.0, contentW - 36.0);
            NSString *fullMd = [t->note length]
                ? [NSString stringWithFormat:@"%@\n\n**Note:** %@", [t->text length] ? t->text : @"Your personal app is ready.", t->note]
                : ([t->text length] ? t->text : @"Your personal app is ready.");
            NSAttributedString *mdAttr = renderMarkdown(fullMd);
            LumenMarkdownFlow *mdFlow = [[[LumenMarkdownFlow alloc] initWithText:mdAttr width:mdW] autorelease];
            CGFloat mdH = MAX(22.0, [mdFlow size].height);
            CGFloat innerY = cardTop + 42.0 + mdH + 14.0;
            // Minted App Showcase Banner (102px tall + action buttons row)
            CGFloat bannerH = 102.0;
            CGFloat btnY = innerY + bannerH - 42.0;
            CGFloat btnX = x + 18.0 + 16.0;
            CGFloat launchW = t->runningLive ? 182.0 : 144.0;
            LMBarButton *launchBtn = bMakeButton(t->runningLive ? @"Open Live Window" : @"Launch App",
                                                 @"Launch or reload app in ~/Apps/",
                                                 self, @selector(launchCardClicked:),
                                                 NSMakeRect(btnX, btnY, launchW, 32.0));
            [launchBtn setPrimary:YES];
            [launchBtn setIcon:LMIconPlay];
            [launchBtn setTag:ti];
            [self addSubview:launchBtn];
            [dynamicControls addObject:launchBtn];

            LMBarButton *inspBtn = bMakeButton(@"Inspect", @"Open Control Inspector", self, @selector(inspectClicked:),
                                               NSMakeRect(btnX + launchW + 8.0, btnY, 92.0, 32.0));
            [inspBtn setOutlined:YES];
            [self addSubview:inspBtn];
            [dynamicControls addObject:inspBtn];

            LMBarButton *codeBtn = bMakeButton(@"Code", @"Inspect app.json & app.py", self, @selector(codeClicked:),
                                               NSMakeRect(btnX + launchW + 108.0, btnY, 80.0, 32.0));
            [codeBtn setOutlined:YES];
            [self addSubview:codeBtn];
            [dynamicControls addObject:codeBtn];

            CGFloat nextBtnX = btnX + launchW + 196.0;
            BOOL isPinned = t->pinned;
            NSString *pinLbl = isPinned ? @"Pinned ✓" : @"Pin to Dock";
            CGFloat pinW = isPinned ? 104.0 : 114.0;
            if (nextBtnX + pinW <= x + contentW - 24.0) {
                LMBarButton *pinBtn = bMakeButton(pinLbl, @"Pin or unpin this app on your Dock", self, @selector(pinCardClicked:),
                                                  NSMakeRect(nextBtnX, btnY, pinW, 32.0));
                [pinBtn setTonal:YES];
                [pinBtn setIcon:isPinned ? LMIconCheck : LMIconStar];
                [self addSubview:pinBtn];
                [dynamicControls addObject:pinBtn];
                nextBtnX += pinW + 8.0;
            }
            if (ti == latestArtifactIdx && [controller canUndoUpdate] && nextBtnX + 86.0 <= x + contentW - 24.0) {
                LMBarButton *uBtn = bMakeButton(@"Undo", @"Undo this update (keeps your saved data)", self, @selector(undoCardClicked:),
                                                NSMakeRect(nextBtnX, btnY, 82.0, 32.0));
                [uBtn setOutlined:YES];
                [uBtn setIcon:LMIconUndo];
                [self addSubview:uBtn];
                [dynamicControls addObject:uBtn];
            }

            innerY += bannerH + 12.0;

            // LMDisclosureRow for Blueprint & Unified Diff (only when a diff is present)
            if ([t->unifiedDiff length]) {
                NSInteger added = bInt(t->artifact, @"added_lines");
                NSInteger removed = bInt(t->artifact, @"removed_lines");
                NSString *rowTitle = [NSString stringWithFormat:@"Blueprint & changes · app.json, app.py (+%ld / −%ld)", (long)added, (long)removed];
                LMDisclosureRow *drow = [[[LMDisclosureRow alloc] initWithFrame:NSMakeRect(x + 18.0, innerY, mdW, 32.0)] autorelease];
                NSAttributedString *lAttr = [[[NSAttributedString alloc] initWithString:rowTitle
                    attributes:[NSDictionary dictionaryWithObjectsAndKeys:
                        LMFontWeight(12.5, 500), NSFontAttributeName,
                        LMRawColor(pal.mutedStrong), NSForegroundColorAttributeName, nil]] autorelease];
                [drow setLabel:lAttr suffix:nil trailing:nil];
                [drow setSymbol:LMIconTerminal ink:LMRawColor(pal.accentText)];
                [drow setExpanded:t->expanded];
                [drow setSpoken:rowTitle help:@"Expand to inspect unified diff of generated changes"];
                [drow setTag:ti];
                [drow setTarget:self];
                [drow setAction:@selector(toggleDiffClicked:)];
                [self addSubview:drow];
                [dynamicControls addObject:drow];
                innerY += 36.0;
            }

            if (t->expanded && [t->unifiedDiff length]) {
                CGFloat dh = [self diffViewHeight:t->unifiedDiff];
                LMScrollView *dsv = [[[LMScrollView alloc] initWithFrame:NSMakeRect(x + 18.0, innerY, mdW, dh)] autorelease];
                [dsv setHasVerticalScroller:YES];
                [dsv setBorderType:NSLineBorder];
                NSTextView *dtv = [[[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, MAX(120.0, mdW - 18.0), dh)] autorelease];
                [dtv setEditable:NO];
                [dtv setSelectable:YES];
                [dtv setDrawsBackground:YES];
                [dtv setBackgroundColor:LMRawColor(pal.surfaceAltBg)];
                [dtv setTextContainerInset:NSMakeSize(10, 8)];
                [dtv setVerticallyResizable:YES];
                [dtv setHorizontallyResizable:NO];
                [dtv setAutoresizingMask:NSViewWidthSizable];
                [[dtv textContainer] setWidthTracksTextView:YES];

                NSMutableAttributedString *diffAttr = [[[NSMutableAttributedString alloc] init] autorelease];
                NSFont *cf = LMCodeFont(11.5, NO);
                NSArray *lines = [t->unifiedDiff componentsSeparatedByString:@"\n"];
                for (NSUInteger li = 0; li < [lines count]; li++) {
                    NSString *ln = [[lines objectAtIndex:li] stringByAppendingString:@"\n"];
                    NSColor *fg = LMRawColor(pal.ink);
                    NSColor *bg = nil;
                    if ([ln hasPrefix:@"+"] && ![ln hasPrefix:@"+++"]) {
                        fg = LMRawColor(pal.success);
                        bg = [LMRawColor(pal.success) colorWithAlphaComponent:pal.dark ? 0.14 : 0.10];
                    } else if ([ln hasPrefix:@"-"] && ![ln hasPrefix:@"---"]) {
                        fg = LMRawColor(pal.critical);
                        bg = [LMRawColor(pal.critical) colorWithAlphaComponent:pal.dark ? 0.14 : 0.10];
                    } else if ([ln hasPrefix:@"@@"] || [ln hasPrefix:@"+++"] || [ln hasPrefix:@"---"]) {
                        fg = LMRawColor(pal.accentText);
                    }
                    NSMutableDictionary *da = [NSMutableDictionary dictionaryWithObjectsAndKeys:
                        cf, NSFontAttributeName,
                        fg, NSForegroundColorAttributeName, nil];
                    if (bg) [da setObject:bg forKey:NSBackgroundColorAttributeName];
                    NSAttributedString *seg = [[[NSAttributedString alloc] initWithString:ln attributes:da] autorelease];
                    [diffAttr appendAttributedString:seg];
                }
                [[dtv textStorage] setAttributedString:diffAttr];
                [dsv setDocumentView:dtv];
                [self addSubview:dsv];
                [dynamicControls addObject:dsv];
                innerY += dh + 10.0;
            }

            if (ti == latestArtifactIdx) {
                NSArray *suggs = bArr(t->artifact, @"next_suggestions");
                if ([suggs count]) {
                    CGFloat sx = x + 18.0;
                    CGFloat sy = innerY + 4.0;
                    for (NSString *sg in suggs) {
                        NSString *lbl = [NSString stringWithFormat:@"✦ %@", sg];
                        CGFloat sw = MIN(mdW, ceil(LMStableTextWidth(lbl, 13.0, 500)) + 44.0);
                        if (sx > x + 18.0 && sx + sw > x + 18.0 + mdW) {
                            sx = x + 18.0;
                            sy += 34.0;
                        }
                        LMBarButton *sb = bMakeButton(lbl, @"Pre-fill this idea in the composer", self, @selector(suggestionClicked:), NSMakeRect(sx, sy, sw, 28.0));
                        [sb setTonal:YES];
                        [self addSubview:sb];
                        [dynamicControls addObject:sb];
                        sx += sw + 8.0;
                    }
                    innerY = sy + 36.0;
                }
            }

            CGFloat cardH = innerY - cardTop + 10.0;
            t->hitRect = NSMakeRect(x, cardTop, contentW, cardH);
            y += cardH + 14.0;
        } else {
            // error or info card
            CGFloat innerW = MAX(140.0, contentW - 36.0);
            NSString *full = [t->detail length] ? [NSString stringWithFormat:@"%@\n%@", t->text ?: @"", t->detail] : (t->text ?: @"");
            CGFloat th = MAX(22.0, bTextHeight(full, LMFontWeight(13.0, 400), innerW));
            CGFloat cardH = 38.0 + th + 14.0;
            t->hitRect = NSMakeRect(x, y, contentW, cardH);
            y += cardH + 12.0;
        }
    }

    if (isSynthesizing) {
        CGFloat cardH = 356.0;
        [theatreSpinner setFrame:NSMakeRect(x + 22.0, y + 26.0, 22.0, 22.0)];
        [theatreProgress setFrame:NSMakeRect(x + 20.0, y + 142.0, MAX(120.0, contentW - 40.0), 12.0)];
        y += cardH + 16.0;
    }

    CGFloat totalH = MAX(y + 12.0, [[self enclosingScrollView] contentSize].height);
    [self setFrame:NSMakeRect(0, 0, w, totalH)];
    [[self window] invalidateCursorRectsForView:self];
    [self setNeedsDisplay:YES];
}

- (void)drawWireframeInRect:(NSRect)r palette:(LMPalette)p stage:(NSInteger)stage widgets:(NSArray *)widgets phase:(double)phase {
    (void)stage;
    BOOL dark = p.dark;
    NSColor *shellBg = dark ? LMRawColor(0x0E1320) : LMRawColor(0xFFFFFF);
    NSBezierPath *wp = [NSBezierPath bezierPathWithRoundedRect:r xRadius:10 yRadius:10];
    [shellBg setFill];
    [wp fill];
    [[LMRawColor(p.border) colorWithAlphaComponent:0.9] setStroke];
    [wp setLineWidth:1.0];
    [wp stroke];

    // Tiny header bar
    NSRect hdr = NSMakeRect(NSMinX(r), NSMinY(r), NSWidth(r), 20.0);
    NSBezierPath *hp = [NSBezierPath bezierPathWithRoundedRect:hdr xRadius:10 yRadius:10];
    [[LMRawColor(p.surfaceAltBg) colorWithAlphaComponent:0.95] setFill];
    [hp fill];
    NSRectFill(NSMakeRect(NSMinX(r) + 1, NSMaxY(hdr) - 8, NSWidth(r) - 2, 8));
    [LMRawColor(p.border) setFill];
    NSRectFill(NSMakeRect(NSMinX(r), NSMaxY(hdr), NSWidth(r), 1));
    // App chip + trailing dots
    LMFill(NSMakeRect(NSMinX(r) + 8, NSMinY(r) + 5, 10, 10), p.accentFill, 3);
    LMFill(NSMakeRect(NSMinX(r) + 23, NSMinY(r) + 7, 56, 6), p.muted, 3);
    LMFill(NSMakeRect(NSMaxX(r) - 36, NSMinY(r) + 6, 16, 8), p.border, 4);
    LMFill(NSMakeRect(NSMaxX(r) - 16, NSMinY(r) + 6, 8, 8), p.border, 4);

    NSSet *wset = [NSSet setWithArray:widgets ?: [NSArray array]];
    NSColor *blockTint = [LMRawColor(p.accentFill) colorWithAlphaComponent:dark ? 0.22 : 0.14];
    NSColor *blockMuted = [LMRawColor(p.ink) colorWithAlphaComponent:dark ? 0.08 : 0.06];
    NSColor *blockLine = [LMRawColor(p.accentBorder) colorWithAlphaComponent:dark ? 0.50 : 0.35];

    CGFloat bx = NSMinX(r) + 8.0, by = NSMaxY(hdr) + 8.0;
    CGFloat bw = NSWidth(r) - 16.0, bh = NSHeight(r) - 36.0;

    if ([wset count] == 0) {
        double pulse = LMReducedMotion() ? 0.65 : (0.50 + 0.30 * sin(phase * 2.2));
        NSColor *skel = [LMRawColor(p.ink) colorWithAlphaComponent:(CGFloat)((dark ? 0.12 : 0.09) * pulse)];
        NSColor *skelAccent = [LMRawColor(p.accentFill) colorWithAlphaComponent:(CGFloat)((dark ? 0.26 : 0.18) * pulse)];
        [skelAccent setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(bx, by + 4.0, floor(bw * 0.42), 10.0) xRadius:4 yRadius:4] fill];
        [skel setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(bx, by + 22.0, bw, 22.0) xRadius:5 yRadius:5] fill];
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(bx, by + 50.0, floor(bw * 0.72), 12.0) xRadius:4 yRadius:4] fill];
    } else {
        BOOL hasSplit = [wset containsObject:@"split"];
        BOOL hasTabs = [wset containsObject:@"tabs"] || [wset containsObject:@"tab_sidebar"];
        BOOL hasImage = [wset containsObject:@"image"];
        BOOL hasStat = [wset containsObject:@"stat"];
        BOOL hasChart = [wset containsObject:@"chart"];
        BOOL hasCanvas = [wset containsObject:@"canvas"];
        BOOL hasDoc = [wset containsObject:@"editor"] || [wset containsObject:@"markdown"] ||
                      [wset containsObject:@"reader"] || [wset containsObject:@"html_preview"];
        BOOL hasTable = [wset containsObject:@"table"] || [wset containsObject:@"list"];
        BOOL hasForm = [wset containsObject:@"form"];
        BOOL drewAny = (hasSplit || hasTabs || hasImage || hasStat || hasChart || hasCanvas || hasDoc || hasTable || hasForm);
        CGFloat sbW = hasSplit ? floor(bw * 0.26) : 0.0;

        if (hasSplit) {
            NSRect sbr = NSMakeRect(bx, by, sbW, bh);
            [[blockMuted colorWithAlphaComponent:dark ? 0.10 : 0.08] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:sbr xRadius:6 yRadius:6] fill];
            for (int i = 0; i < 4; i++) {
                NSRect rr = NSMakeRect(NSMinX(sbr) + 6, NSMinY(sbr) + 8 + i * 18, sbW - 12, 12);
                [(i == 0 ? blockTint : blockMuted) setFill];
                [[NSBezierPath bezierPathWithRoundedRect:rr xRadius:3 yRadius:3] fill];
            }
            bx += sbW + 8.0;
            bw -= sbW + 8.0;
        }

        if (hasTabs) {
            CGFloat tx = bx;
            for (int i = 0; i < 4; i++) {
                CGFloat tw = 32.0 + (i % 2) * 10.0;
                if (tx + tw > bx + bw) break;
                NSRect tr = NSMakeRect(tx, by, tw, 12);
                [(i == 0 ? blockTint : blockMuted) setFill];
                [[NSBezierPath bezierPathWithRoundedRect:tr xRadius:6 yRadius:6] fill];
                tx += tw + 5.0;
            }
            by += 18.0;
            bh -= 18.0;
        }

        if (hasImage || hasStat) {
            CGFloat topH = 38.0;
            CGFloat curX = bx;
            if (hasImage) {
                NSRect ir = NSMakeRect(curX, by, 52.0, topH);
                [blockTint setFill];
                NSBezierPath *ip = [NSBezierPath bezierPathWithRoundedRect:ir xRadius:6 yRadius:6];
                [ip fill];
                [blockLine setStroke]; [ip setLineWidth:1.0]; [ip stroke];
                LMDrawIcon(LMIconImage, NSInsetRect(ir, 16, 10), LMRawColor(p.accentText), NO);
                curX += 58.0;
            }
            if (hasStat) {
                CGFloat rem = MAX(30.0, (bx + bw) - curX);
                CGFloat sw = floor((rem - 8.0) / 3.0);
                for (int i = 0; i < 3; i++) {
                    NSRect sr = NSMakeRect(curX + i * (sw + 4.0), by, sw, topH);
                    [blockMuted setFill];
                    [[NSBezierPath bezierPathWithRoundedRect:sr xRadius:6 yRadius:6] fill];
                    LMFill(NSMakeRect(NSMinX(sr) + 6, NSMinY(sr) + 8, MAX(8, sw * 0.55), 5), p.muted, 2);
                    LMFill(NSMakeRect(NSMinX(sr) + 6, NSMinY(sr) + 20, MAX(12, sw * 0.7), 9), i == 1 ? p.accentFill : p.ink, 3);
                }
            }
            by += topH + 8.0;
            bh -= topH + 8.0;
        }

        if (hasCanvas && bh > 28.0) {
            CGFloat cvH = (hasDoc || hasTable || hasForm) ? floor(bh * (hasDoc ? 0.54 : 0.60)) : bh;
            NSRect ar = NSMakeRect(bx, by, bw, cvH);
            [[LMRawColor(p.surfaceAltBg) colorWithAlphaComponent:dark ? 0.85 : 0.90] setFill];
            NSBezierPath *ap = [NSBezierPath bezierPathWithRoundedRect:ar xRadius:6 yRadius:6];
            [ap fill];
            [blockLine setStroke];
            CGFloat dash[2] = {3.0, 2.5};
            [ap setLineDash:dash count:2 phase:0.0];
            [ap setLineWidth:1.0];
            [ap stroke];
            CGFloat innerH = MAX(12.0, cvH - 12.0);
            CGFloat cardW = floor((bw - 18.0) * 0.5);
            NSRect c1 = NSMakeRect(bx + 6.0, by + 6.0, cardW, innerH);
            NSRect c2 = NSMakeRect(bx + 12.0 + cardW, by + 6.0, MAX(12.0, bw - cardW - 18.0), innerH);
            [blockTint setFill];
            [[NSBezierPath bezierPathWithRoundedRect:c1 xRadius:4 yRadius:4] fill];
            [blockMuted setFill];
            [[NSBezierPath bezierPathWithRoundedRect:c2 xRadius:4 yRadius:4] fill];
            LMFill(NSMakeRect(NSMinX(c1) + 5.0, NSMinY(c1) + 5.0, MAX(8.0, cardW * 0.55), 4.0), p.accentFill, 2);
            LMFill(NSMakeRect(NSMinX(c2) + 5.0, NSMinY(c2) + 5.0, MAX(8.0, NSWidth(c2) * 0.60), 4.0), p.muted, 2);
            by += cvH + 6.0;
            bh -= cvH + 6.0;
        }

        if (hasDoc && bh > 20.0) {
            CGFloat docH = (hasTable || hasForm) ? floor(bh * 0.54) : bh;
            NSRect dr = NSMakeRect(bx, by, bw, docH);
            [blockMuted setFill];
            NSBezierPath *dp = [NSBezierPath bezierPathWithRoundedRect:dr xRadius:5 yRadius:5];
            [dp fill];
            LMFill(NSMakeRect(bx + 8.0, by + 6.0, MAX(16.0, bw * 0.36), 5.0), p.accentFill, 2);
            if (docH >= 24.0) {
                LMFill(NSMakeRect(bx + 8.0, by + 15.0, MAX(20.0, bw - 22.0), 3.0), p.muted, 1.5);
            }
            if (docH >= 34.0) {
                LMFill(NSMakeRect(bx + 8.0, by + 22.0, MAX(18.0, (bw - 22.0) * 0.72), 3.0), p.muted, 1.5);
            }
            by += docH + 6.0;
            bh -= docH + 6.0;
        }

        if (hasChart && bh > 30.0) {
            CGFloat chH = (hasTable || hasForm) ? floor(bh * 0.50) : bh;
            for (int i = 0; i < 6; i++) {
                double wave = LMReducedMotion() ? 0.0 : sin(phase * 1.4 + i * 0.9) * 0.12;
                CGFloat frac = (CGFloat)(0.35 + (i % 3) * 0.22 + wave);
                CGFloat barH = MAX(8.0, chH * frac);
                CGFloat slot = bw / 6.0;
                NSRect br = NSMakeRect(bx + i * slot + 3.0, by + chH - barH, MAX(6.0, slot - 8.0), barH);
                [(i == 5 ? LMRawColor(p.accentFill) : blockTint) setFill];
                [[NSBezierPath bezierPathWithRoundedRect:br xRadius:3 yRadius:3] fill];
            }
            by += chH + 6.0;
            bh -= chH + 6.0;
        }

        if (hasTable && bh > 20.0) {
            CGFloat rowH = hasForm ? 12.0 : 14.0;
            int maxRows = MIN(3, (int)((bh - 4.0) / (rowH + 4.0)));
            for (int i = 0; i < maxRows; i++) {
                NSRect tr = NSMakeRect(bx, by + i * (rowH + 4.0), bw, rowH);
                [(i == 0 ? blockTint : blockMuted) setFill];
                [[NSBezierPath bezierPathWithRoundedRect:tr xRadius:3 yRadius:3] fill];
            }
            by += (CGFloat)maxRows * (rowH + 4.0) + 4.0;
            bh -= (CGFloat)maxRows * (rowH + 4.0) + 4.0;
        }

        if (hasForm && bh >= 14.0) {
            NSRect fr = NSMakeRect(bx, by, MAX(36.0, bw - 54.0), 14.0);
            [blockMuted setFill];
            [[NSBezierPath bezierPathWithRoundedRect:fr xRadius:4 yRadius:4] fill];
            NSRect saveBtnR = NSMakeRect(bx + bw - 48.0, by, 48.0, 14.0);
            [LMRawColor(p.accentFill) setFill];
            [[NSBezierPath bezierPathWithRoundedRect:saveBtnR xRadius:7 yRadius:7] fill];
        }

        if (!drewAny) {
            [blockTint setFill];
            [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(bx, by + 6.0, floor(bw * 0.55), 14.0) xRadius:7 yRadius:7] fill];
            [blockMuted setFill];
            [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(bx, by + 28.0, bw, 16.0) xRadius:4 yRadius:4] fill];
        }
    }

    // Subtle shimmer sweep across blueprint while synthesizing
    if (!LMReducedMotion()) {
        CGFloat sweepX = NSMinX(r) + (CGFloat)fmod(phase * 90.0, NSWidth(r) + 120.0) - 60.0;
        NSRect band = NSMakeRect(sweepX, NSMinY(r), 60.0, NSHeight(r));
        [NSGraphicsContext saveGraphicsState];
        [wp addClip];
        NSColor *clr = [NSColor colorWithCalibratedRed:1 green:1 blue:1 alpha:0];
        NSColor *mid = [NSColor colorWithCalibratedRed:1 green:1 blue:1 alpha:dark ? 0.05 : 0.22];
        NSGradient *sh = [[[NSGradient alloc] initWithColors:[NSArray arrayWithObjects:clr, mid, clr, nil]] autorelease];
        [sh drawInRect:band angle:0];
        [NSGraphicsContext restoreGraphicsState];
    }
}

- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    LMPalette p = LMPaletteCurrent();
    CGFloat w = NSWidth([self bounds]);
    CGFloat contentW = MAX(280.0, w - 32.0);
    CGFloat x = 16.0;
    CGFloat y = 14.0;

    // 1. Hero Creation Playground
    if (showHero && ![turns count] && !isSynthesizing) {
        NSRect heroR = NSMakeRect(x, y, contentW, 148.0);
        bDrawAuroraRect(heroR, 16.0, 0.4, p.dark, 0.85);

        NSPoint emblem = NSMakePoint(NSMinX(heroR) + 46.0, NSMidY(heroR) - 4.0);
        NSBezierPath *ring = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(emblem.x - 24, emblem.y - 24, 48, 48)];
        [[LMRawColor(p.accentFill) colorWithAlphaComponent:p.dark ? 0.28 : 0.16] setFill];
        [ring fill];
        [[LMRawColor(p.accentBorder) colorWithAlphaComponent:0.55] setStroke];
        [ring setLineWidth:1.2];
        [ring stroke];
        bDrawFourPointStar(emblem, 14.0, 0.0, bIconTint(@"sparkles", p.dark));
        bDrawFourPointStar(NSMakePoint(emblem.x + 15, emblem.y - 13), 5.0, 0.2, LMRawColor(0x45D9C4));
        bDrawFourPointStar(NSMakePoint(emblem.x - 16, emblem.y + 14), 3.8, 0.5, LMRawColor(0xFFBE55));

        CGFloat tx = NSMinX(heroR) + 88.0;
        CGFloat tw = MAX(140.0, NSWidth(heroR) - 108.0);
        NSDictionary *htAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFontWeight(24, 600), NSFontAttributeName,
            LMRawColor(p.ink), NSForegroundColorAttributeName, nil];
        [@"What tool should we build today?" drawInRect:NSMakeRect(tx, NSMinY(heroR) + 32.0, tw, 34.0) withAttributes:htAttrs];

        NSDictionary *hsAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFontWeight(14, 400), NSFontAttributeName,
            LMRawColor(p.mutedStrong), NSForegroundColorAttributeName, nil];
        [@"Describe any utility, creative tool, or tracker below — App Builder crafts a native Wayland app in ~/Apps/."
            drawInRect:NSMakeRect(tx, NSMinY(heroR) + 68.0, tw, 44.0) withAttributes:hsAttrs];

        bDrawPill(@"✦ Live Hot-Reload", NSMakePoint(tx, NSMinY(heroR) + 110.0),
                  [LMRawColor(p.controlBg) colorWithAlphaComponent:0.75], LMRawColor(p.border), LMRawColor(p.accentText), LMFontWeight(11, 600), 22.0);
        bDrawPill(@"Bubblewrap Sandboxed", NSMakePoint(tx + 124.0, NSMinY(heroR) + 110.0),
                  [LMRawColor(p.controlBg) colorWithAlphaComponent:0.75], LMRawColor(p.border), LMRawColor(p.mutedStrong), LMFontWeight(11, 500), 22.0);

        for (NSUInteger i = 0; i < [ideaRects count] && i < [ideas count]; i++) {
            NSRect cr = [[ideaRects objectAtIndex:i] rectValue];
            LMStudioIdea *it = [ideas objectAtIndex:i];
            BOOL hov = ((NSInteger)i == hoveredIdea);
            NSColor *tint = bIconTint(it->icon, p.dark);
            NSBezierPath *cp = [NSBezierPath bezierPathWithRoundedRect:cr xRadius:12 yRadius:12];
            [LMRawColor(hov ? p.accentSoft : p.controlBg) setFill];
            [cp fill];
            [(hov ? tint : LMRawColor(p.border)) setStroke];
            [cp setLineWidth:hov ? 1.5 : 1.0];
            [cp stroke];

            NSRect iconBox = NSMakeRect(NSMinX(cr) + 14.0, NSMinY(cr) + 14.0, 34.0, 34.0);
            NSBezierPath *ip = [NSBezierPath bezierPathWithRoundedRect:iconBox xRadius:9 yRadius:9];
            [[tint colorWithAlphaComponent:p.dark ? 0.24 : 0.14] setFill];
            [ip fill];
            LMDrawIcon(bIconEnum(it->icon), NSInsetRect(iconBox, 7, 7), tint, NO);

            NSDictionary *ta = [NSDictionary dictionaryWithObjectsAndKeys:
                LMFontWeight(14, 600), NSFontAttributeName,
                LMRawColor(p.ink), NSForegroundColorAttributeName, nil];
            [it->title drawInRect:NSMakeRect(NSMinX(cr) + 58.0, NSMinY(cr) + 13.0, MAX(60.0, NSWidth(cr) - 70.0), 20.0) withAttributes:ta];

            NSDictionary *da = [NSDictionary dictionaryWithObjectsAndKeys:
                LMFontWeight(12, 400), NSFontAttributeName,
                LMRawColor(p.muted), NSForegroundColorAttributeName, nil];
            [it->desc drawInRect:NSMakeRect(NSMinX(cr) + 58.0, NSMinY(cr) + 34.0, MAX(60.0, NSWidth(cr) - 70.0), 34.0) withAttributes:da];

            CGFloat px = NSMinX(cr) + 58.0;
            for (NSString *tag in it->tags) {
                px += bDrawPill(tag, NSMakePoint(px, NSMaxY(cr) - 29.0),
                                [tint colorWithAlphaComponent:p.dark ? 0.18 : 0.10], nil, tint, LMFontWeight(10.5, 600), 19.0) + 6.0;
            }
        }
        return;
    }

    // 2. Historical & Completed Turns
    NSTimeInterval now = LMMotionNow();
    BOOL celebrating = (celebrationUntil > now) && !LMReducedMotion();
    NSInteger latestArtifactIdx = -1;
    for (NSInteger ti = 0; ti < (NSInteger)[turns count]; ti++) {
        LMStudioTurn *t = [turns objectAtIndex:(NSUInteger)ti];
        if ([t->kind isEqualToString:@"artifact"]) latestArtifactIdx = ti;
    }

    for (NSInteger ti = 0; ti < (NSInteger)[turns count]; ti++) {
        LMStudioTurn *t = [turns objectAtIndex:(NSUInteger)ti];
        NSRect cardR = t->hitRect;
        if (NSIsEmptyRect(cardR)) continue;

        if ([t->kind isEqualToString:@"user"]) {
            NSBezierPath *bp = [NSBezierPath bezierPathWithRoundedRect:cardR xRadius:14 yRadius:14];
            [LMRawColor(p.surfaceAltBg) setFill];
            [bp fill];
            [LMRawColor(p.border) setStroke];
            [bp setLineWidth:1.0];
            [bp stroke];
            CGFloat innerW = MAX(120.0, NSWidth(cardR) - 28.0);
            CGFloat textH = MAX(18.0, NSHeight(cardR) - 20.0 - (bTextHeight(t->text, LMFontWeight(13.5, 400), innerW) > 88.0 ? 28.0 : 0.0));
            NSDictionary *ua = [NSDictionary dictionaryWithObjectsAndKeys:
                LMFontWeight(13.5, 400), NSFontAttributeName,
                LMRawColor(p.ink), NSForegroundColorAttributeName, nil];
            [t->text drawInRect:NSMakeRect(NSMinX(cardR) + 14.0, NSMinY(cardR) + 10.0, innerW, textH) withAttributes:ua];
        } else if ([t->kind isEqualToString:@"artifact"]) {
            NSBezierPath *cp = [NSBezierPath bezierPathWithRoundedRect:cardR xRadius:14 yRadius:14];
            [LMRawColor(p.controlBg) setFill];
            [cp fill];
            [LMRawColor(p.border) setStroke];
            [cp setLineWidth:1.0];
            [cp stroke];

            // Header: ✦ Agent · Model · Effort  |  elapsed
            NSPoint starPt = NSMakePoint(NSMinX(cardR) + 24.0, NSMinY(cardR) + 22.0);
            bDrawFourPointStar(starPt, 6.5, 0.0, LMRawColor(p.accentText));
            NSDictionary *hdrA = [NSDictionary dictionaryWithObjectsAndKeys:
                LMFontWeight(12.5, 600), NSFontAttributeName,
                LMRawColor(p.accentText), NSForegroundColorAttributeName, nil];
            [([t->agent length] ? t->agent : @"App Builder")
                drawInRect:NSMakeRect(NSMinX(cardR) + 36.0, NSMinY(cardR) + 14.0, MAX(120.0, NSWidth(cardR) - 220.0), 18.0)
                withAttributes:hdrA];
            if ([t->elapsed length]) {
                NSString *meta = t->repaired
                    ? [NSString stringWithFormat:@"Auto-repaired · %@", t->elapsed]
                    : [NSString stringWithFormat:@"Built in %@", t->elapsed];
                NSDictionary *ma = [NSDictionary dictionaryWithObjectsAndKeys:
                    LMFontWeight(11.5, 500), NSFontAttributeName,
                    LMRawColor(p.muted), NSForegroundColorAttributeName, nil];
                NSSize ms = LMMeasureTabularString(meta, ma);
                LMDrawTabularString(meta, NSMakePoint(NSMaxX(cardR) - 18.0 - ms.width, NSMinY(cardR) + 15.0), ma);
            }

            // Markdown Summary (+ optional honest caveat note)
            CGFloat mdW = MAX(160.0, NSWidth(cardR) - 36.0);
            NSString *fullMd = [t->note length]
                ? [NSString stringWithFormat:@"%@\n\n**Note:** %@", [t->text length] ? t->text : @"Your personal app is ready.", t->note]
                : ([t->text length] ? t->text : @"Your personal app is ready.");
            NSAttributedString *mdAttr = renderMarkdown(fullMd);
            LumenMarkdownFlow *mdFlow = [[[LumenMarkdownFlow alloc] initWithText:mdAttr width:mdW] autorelease];
            CGFloat mdH = MAX(22.0, [mdFlow size].height);
            [mdFlow drawAtPoint:NSMakePoint(NSMinX(cardR) + 18.0, NSMinY(cardR) + 40.0) links:NO];

            // Minted App Showcase Banner
            CGFloat bannerY = NSMinY(cardR) + 42.0 + mdH + 14.0;
            NSRect br = NSMakeRect(NSMinX(cardR) + 18.0, bannerY, mdW, 102.0);
            bDrawAuroraRect(br, 12.0, (celebrating && ti == latestArtifactIdx) ? animPhase * 2.0 : 0.25, p.dark, 0.55);

            NSColor *tint = bIconTint(([t->appAccent length] && ![t->appAccent isEqualToString:@"default"]) ? t->appAccent : t->appIcon, p.dark);
            NSRect iconR = NSMakeRect(NSMinX(br) + 14.0, NSMinY(br) + 10.0, 34.0, 34.0);
            NSBezierPath *ip = [NSBezierPath bezierPathWithRoundedRect:iconR xRadius:9 yRadius:9];
            [[tint colorWithAlphaComponent:p.dark ? 0.30 : 0.18] setFill];
            [ip fill];
            [[tint colorWithAlphaComponent:0.55] setStroke];
            [ip setLineWidth:1.0];
            [ip stroke];
            LMDrawIcon(bIconEnum(t->appIcon), NSInsetRect(iconR, 7, 7), tint, NO);

            NSDictionary *anA = [NSDictionary dictionaryWithObjectsAndKeys:
                LMFontWeight(17, 600), NSFontAttributeName,
                LMRawColor(p.ink), NSForegroundColorAttributeName, nil];
            [([t->appName length] ? t->appName : @"Personal App")
                drawInRect:NSMakeRect(NSMinX(br) + 58.0, NSMinY(br) + 10.0, MAX(120.0, NSWidth(br) - 290.0), 24.0)
                withAttributes:anA];

            // Compact Anatomy & Verification Pills on top-right / second line
            CGFloat px = NSMinX(br) + 58.0;
            NSString *p1 = @"✓ 4/4 Layouts";
            px += bDrawPill(p1, NSMakePoint(px, NSMinY(br) + 33.0),
                            [LMRawColor(p.success) colorWithAlphaComponent:p.dark ? 0.18 : 0.12], nil,
                            LMRawColor(p.success), LMFontWeight(10.5, 600), 17.0) + 6.0;
            NSInteger tabsC = bInt(t->artifact, @"tabs_count");
            NSInteger ctrlC = MAX((NSInteger)1, bInt(t->artifact, @"controls_count"));
            NSInteger tblC = bInt(t->artifact, @"tables_count");
            NSInteger actC = bInt(t->artifact, @"actions_count");
            NSMutableArray *statParts = [NSMutableArray array];
            if (tabsC > 0) {
                [statParts addObject:[NSString stringWithFormat:@"%ld %@", (long)tabsC, tabsC == 1 ? @"view" : @"views"]];
            } else {
                [statParts addObject:[NSString stringWithFormat:@"%ld %@", (long)ctrlC, ctrlC == 1 ? @"control" : @"controls"]];
            }
            if (tblC > 0) {
                [statParts addObject:[NSString stringWithFormat:@"%ld %@", (long)tblC, tblC == 1 ? @"table" : @"tables"]];
            }
            if (actC > 0) {
                [statParts addObject:[NSString stringWithFormat:@"%ld %@", (long)actC, actC == 1 ? @"action" : @"actions"]];
            }
            NSString *statsLine = [statParts componentsJoinedByString:@" · "];
            if (px + 100.0 < NSMaxX(br) - 12.0) {
                NSDictionary *sa = [NSDictionary dictionaryWithObjectsAndKeys:
                    LMFontWeight(11, 500), NSFontAttributeName,
                    LMRawColor(p.mutedStrong), NSForegroundColorAttributeName, nil];
                [statsLine drawInRect:NSMakeRect(px + 2.0, NSMinY(br) + 34.0, MAX(40.0, NSMaxX(br) - 14.0 - px), 16.0) withAttributes:sa];
            }

            // Bounded 900ms dopamine starburst on completion
            if (celebrating && ti == latestArtifactIdx) {
                double prog = MIN(1.0, MAX(0.0, (now - celebrationStart) / 0.90));
                double fade = 1.0 - prog;
                NSPoint c = NSMakePoint(NSMidX(iconR), NSMidY(iconR));
                for (int s = 0; s < 12; s++) {
                    double a = (double)s * (M_PI * 2.0 / 12.0) + prog * 0.6;
                    CGFloat dist = (CGFloat)(18.0 + prog * 54.0);
                    NSColor *sc = (s % 3 == 0) ? LMRawColor(0xFFCB5C) : ((s % 3 == 1) ? LMRawColor(0x6F8BFF) : LMRawColor(0x45D9C4));
                    bDrawFourPointStar(NSMakePoint(c.x + cos(a) * dist, c.y + sin(a) * dist),
                                       (CGFloat)(6.5 * fade + 1.0), a, [sc colorWithAlphaComponent:(CGFloat)(fade * 0.92)]);
                }
            }
        } else {
            BOOL isErr = [t->kind isEqualToString:@"error"];
            NSBezierPath *ep = [NSBezierPath bezierPathWithRoundedRect:cardR xRadius:12 yRadius:12];
            [LMRawColor(p.controlBg) setFill];
            [ep fill];
            if (!isErr) {
                [[LMRawColor(p.accentFill) colorWithAlphaComponent:p.dark ? 0.10 : 0.06] setFill];
                [ep fill];
            }
            [LMRawColor(isErr ? p.critical : p.accentBorder) setStroke];
            [ep setLineWidth:1.0];
            [ep stroke];
            NSString *hdr = isErr
                ? @"⚠ Needs another try"
                : ([t->infoTitle length] ? [NSString stringWithFormat:@"✦ %@", t->infoTitle] : @"✦ App Builder");
            NSDictionary *et = [NSDictionary dictionaryWithObjectsAndKeys:
                LMFontWeight(12.5, 600), NSFontAttributeName,
                LMRawColor(isErr ? p.critical : p.accentText), NSForegroundColorAttributeName, nil];
            [hdr drawInRect:NSMakeRect(NSMinX(cardR) + 16.0, NSMinY(cardR) + 12.0, NSWidth(cardR) - 32.0, 18.0) withAttributes:et];
            NSString *full = [t->detail length] ? [NSString stringWithFormat:@"%@\n%@", t->text ?: @"", t->detail] : (t->text ?: @"");
            NSDictionary *eb = [NSDictionary dictionaryWithObjectsAndKeys:
                LMFontWeight(13.0, 400), NSFontAttributeName,
                LMRawColor(p.ink), NSForegroundColorAttributeName, nil];
            [full drawInRect:NSMakeRect(NSMinX(cardR) + 16.0, NSMinY(cardR) + 34.0, NSWidth(cardR) - 32.0, MAX(20.0, NSHeight(cardR) - 44.0))
              withAttributes:eb];
        }
        y = NSMaxY(cardR) + 14.0;
    }

    // 3. Live AI Synthesis Theatre Card
    if (isSynthesizing) {
        NSRect thR = NSMakeRect(x, y, contentW, 356.0);
        bDrawAuroraRect(thR, 16.0, LMReducedMotion() ? 0.6 : animPhase, p.dark, 1.0);

        NSTimeInterval elapsed = MAX(0.0, now - synthStartAt);
        NSInteger stageIdx = bInt(telemetry, @"stage_index");
        NSString *liveName = bStr(telemetry, @"app_name");
        NSString *liveIcon = bStr(telemetry, @"app_icon");
        NSString *headline = bStr(telemetry, @"headline");
        if (![headline length]) headline = @"Synthesizing your native LumenStep app…";
        NSString *thinkLine = bStr(telemetry, @"thinking_line");
        NSInteger tokens = bInt(telemetry, @"tokens");
        NSInteger attempt = MAX((NSInteger)1, bInt(telemetry, @"attempt"));

        // Orbiting sparkles around morphing app icon badge
        NSPoint badgeC = NSMakePoint(NSMinX(thR) + 66.0, NSMinY(thR) + 38.0);
        NSRect badgeR = NSMakeRect(badgeC.x - 18.0, badgeC.y - 18.0, 36.0, 36.0);
        NSColor *tint = bIconTint([liveIcon length] ? liveIcon : @"sparkles", p.dark);
        NSBezierPath *bp = [NSBezierPath bezierPathWithRoundedRect:badgeR xRadius:10 yRadius:10];
        [[tint colorWithAlphaComponent:p.dark ? 0.30 : 0.18] setFill];
        [bp fill];
        [[tint colorWithAlphaComponent:0.70] setStroke];
        [bp setLineWidth:1.2];
        [bp stroke];
        if ([liveIcon length]) {
            LMDrawIcon(bIconEnum(liveIcon), NSInsetRect(badgeR, 8, 8), tint, NO);
        } else {
            bDrawFourPointStar(badgeC, 11.0, LMReducedMotion() ? 0.0 : animPhase * 0.6, tint);
        }
        if (!LMReducedMotion()) {
            for (int o = 0; o < 3; o++) {
                double a = animPhase * 1.4 + o * (M_PI * 2.0 / 3.0);
                NSPoint sp = NSMakePoint(badgeC.x + cos(a) * 23.0, badgeC.y + sin(a) * 23.0);
                NSColor *sc = (o == 0) ? LMRawColor(0xFFCB5C) : ((o == 1) ? LMRawColor(0x6F8BFF) : LMRawColor(0x45D9C4));
                bDrawFourPointStar(sp, 3.6, a, sc);
            }
        }

        // Title & live model stamp
        NSString *title = [liveName length] ? liveName : (synthPromptTitle ?: @"Crafting your new app…");
        NSDictionary *ttA = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFontWeight(19, 600), NSFontAttributeName,
            LMRawColor(p.ink), NSForegroundColorAttributeName, nil];
        [title drawInRect:NSMakeRect(NSMinX(thR) + 96.0, NSMinY(thR) + 17.0, MAX(120.0, NSWidth(thR) - 270.0), 26.0) withAttributes:ttA];

        NSString *sub = attempt > 1
            ? [NSString stringWithFormat:@"%@ · Auto-polishing pass %ld/3", synthAgentLabel ?: @"Assistant", (long)attempt]
            : (synthAgentLabel ?: @"Assistant");
        NSDictionary *stA = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFontWeight(11.5, 500), NSFontAttributeName,
            LMRawColor(p.mutedStrong), NSForegroundColorAttributeName, nil];
        [sub drawInRect:NSMakeRect(NSMinX(thR) + 96.0, NSMinY(thR) + 42.0, MAX(120.0, NSWidth(thR) - 270.0), 16.0) withAttributes:stA];

        // Tabular Live Clock & Token Counter Pill
        NSString *tele = tokens > 0
            ? [NSString stringWithFormat:@"%@ · %ld tok", bFormatClock(elapsed), (long)tokens]
            : [NSString stringWithFormat:@"%@ · Thinking", bFormatClock(elapsed)];
        NSDictionary *teleA = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFontWeight(11.5, 600), NSFontAttributeName,
            LMRawColor(p.accentText), NSForegroundColorAttributeName, nil];
        NSSize ts = LMMeasureTabularString(tele, teleA);
        NSRect tpr = NSMakeRect(NSMaxX(thR) - 20.0 - ts.width - 20.0, NSMinY(thR) + 22.0, ts.width + 20.0, 26.0);
        NSBezierPath *tpp = [NSBezierPath bezierPathWithRoundedRect:tpr xRadius:13 yRadius:13];
        [[LMRawColor(p.controlBg) colorWithAlphaComponent:0.85] setFill];
        [tpp fill];
        [[LMRawColor(p.accentBorder) colorWithAlphaComponent:0.65] setStroke];
        [tpp setLineWidth:1.0];
        [tpp stroke];
        LMDrawTabularString(tele, NSMakePoint(NSMinX(tpr) + 10.0, NSMinY(tpr) + 5.0), teleA);

        // Prompt Understanding Chips
        CGFloat kwX = NSMinX(thR) + 20.0;
        CGFloat kwY = NSMinY(thR) + 72.0;
        for (NSString *kw in promptKeywords) {
            NSString *kl = [NSString stringWithFormat:@"✦ %@", kw];
            CGFloat kwW = ceil([kl sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFontWeight(11, 600) forKey:NSFontAttributeName]].width) + 18.0;
            if (kwX + kwW > NSMaxX(thR) - 20.0) break;
            kwX += bDrawPill(kl, NSMakePoint(kwX, kwY),
                             [LMRawColor(p.accentFill) colorWithAlphaComponent:p.dark ? 0.22 : 0.12],
                             [LMRawColor(p.accentBorder) colorWithAlphaComponent:0.45],
                             LMRawColor(p.accentText), LMFontWeight(11, 600), 21.0) + 6.0;
        }

        // 5-Stage Pipeline Stepper
        static NSString *const stageNames[5] = {@"Architecture", @"Interface", @"App Logic", @"4-Layout HIG", @"Sandbox Boot"};
        CGFloat stepY = NSMinY(thR) + 108.0;
        CGFloat stepW = (NSWidth(thR) - 40.0) / 5.0;
        for (int s = 0; s < 5; s++) {
            CGFloat sx = NSMinX(thR) + 20.0 + (CGFloat)s * stepW;
            BOOL done = (s < stageIdx);
            BOOL active = (s == stageIdx);
            NSRect dotR = NSMakeRect(sx, stepY + 2.0, 16.0, 16.0);
            NSBezierPath *dp = [NSBezierPath bezierPathWithOvalInRect:dotR];
            if (done) {
                [LMRawColor(p.success) setFill];
                [dp fill];
                LMDrawIcon(LMIconCheck, NSInsetRect(dotR, 3, 3), [NSColor colorWithCalibratedRed:1 green:1 blue:1 alpha:1], NO);
            } else if (active) {
                [LMRawColor(p.accentFill) setFill];
                [dp fill];
                bDrawFourPointStar(NSMakePoint(NSMidX(dotR), NSMidY(dotR)), 4.5, LMReducedMotion() ? 0.0 : animPhase * 1.1, [NSColor colorWithCalibratedRed:1 green:1 blue:1 alpha:1]);
            } else {
                [[LMRawColor(p.border) colorWithAlphaComponent:0.8] setFill];
                [dp fill];
            }
            NSDictionary *sa = [NSDictionary dictionaryWithObjectsAndKeys:
                LMFontWeight(11, (active || done) ? 600 : 400), NSFontAttributeName,
                LMRawColor(done ? p.success : (active ? p.ink : p.muted)), NSForegroundColorAttributeName, nil];
            [stageNames[s] drawInRect:NSMakeRect(sx + 21.0, stepY + 2.0, MAX(20.0, stepW - 24.0), 16.0) withAttributes:sa];
        }

        // Micro-narration or live model thought line (below LMProgress at y+142)
        NSString *narration = [thinkLine length]
            ? thinkLine
            : bMicroNarrations[(NSInteger)(elapsed / 3.2) % bMicroNarrationCount];
        NSDictionary *narA = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFontWeight(12, 500), NSFontAttributeName,
            LMRawColor(p.mutedStrong), NSForegroundColorAttributeName, nil];
        [[NSString stringWithFormat:@"%@  —  %@", headline, narration]
            drawInRect:NSMakeRect(NSMinX(thR) + 20.0, NSMinY(thR) + 160.0, NSWidth(thR) - 40.0, 18.0) withAttributes:narA];

        // Live Mini-Window Wireframe + Materialized Anatomy Panel
        CGFloat bodyY = NSMinY(thR) + 186.0;
        CGFloat wireW = MIN(320.0, floor((NSWidth(thR) - 56.0) * 0.56));
        NSRect wireR = NSMakeRect(NSMinX(thR) + 20.0, bodyY, wireW, 108.0);
        [self drawWireframeInRect:wireR palette:p stage:stageIdx widgets:bArr(telemetry, @"widget_kinds") phase:animPhase];

        CGFloat anatX = NSMaxX(wireR) + 16.0;
        CGFloat anatW = MAX(100.0, NSMaxX(thR) - 20.0 - anatX);
        NSArray *views = bArr(telemetry, @"views");
        NSArray *tables = bArr(telemetry, @"tables");
        NSArray *caps = bArr(telemetry, @"capabilities");
        NSArray *widgets = bArr(telemetry, @"widget_kinds");
        NSArray *actions = bArr(telemetry, @"actions");
        NSDictionary *labA = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFontWeight(10.5, 600), NSFontAttributeName,
            LMRawColor(p.muted), NSForegroundColorAttributeName, nil];
        NSDictionary *valA = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFontWeight(11.5, 500), NSFontAttributeName,
            LMRawColor(p.ink), NSForegroundColorAttributeName, nil];

        [@"VIEWS" drawAtPoint:NSMakePoint(anatX, bodyY + 2.0) withAttributes:labA];
        NSString *viewsTxt = [views count] ? [views componentsJoinedByString:@" · "] : @"Drafting screens…";
        [viewsTxt drawInRect:NSMakeRect(anatX, bodyY + 16.0, anatW, 18.0) withAttributes:valA];

        NSString *midLabel = @"COMPONENTS";
        NSString *midTxt = @"Choosing native LumenKit controls…";
        if ([tables count] > 0) {
            midLabel = @"DATABASE";
            midTxt = [tables componentsJoinedByString:@", "];
        } else if ([caps count] > 0) {
            midLabel = @"CAPABILITIES";
            midTxt = [caps componentsJoinedByString:@" · "];
        } else if ([widgets count] > 0) {
            midLabel = @"COMPONENTS";
            midTxt = [widgets componentsJoinedByString:@" · "];
        }
        [midLabel drawAtPoint:NSMakePoint(anatX, bodyY + 40.0) withAttributes:labA];
        [midTxt drawInRect:NSMakeRect(anatX, bodyY + 54.0, anatW, 18.0) withAttributes:valA];

        [@"ACTIONS" drawAtPoint:NSMakePoint(anatX, bodyY + 78.0) withAttributes:labA];
        NSString *actTxt = [actions count]
            ? [NSString stringWithFormat:@"%lu %@ (%@…)", (unsigned long)[actions count], [actions count] == 1 ? @"handler" : @"handlers", [actions objectAtIndex:0]]
            : @"Connecting Python handlers…";
        [actTxt drawInRect:NSMakeRect(anatX, bodyY + 92.0, anatW, 18.0) withAttributes:valA];

        // 3-Line Live Code Matrix Ticker
        NSRect tickR = NSMakeRect(NSMinX(thR) + 20.0, NSMinY(thR) + 302.0, NSWidth(thR) - 40.0, 44.0);
        NSBezierPath *tkp = [NSBezierPath bezierPathWithRoundedRect:tickR xRadius:8 yRadius:8];
        [(p.dark ? LMRawColor(0x0A0F1A) : LMRawColor(0x141B2D)) setFill];
        [tkp fill];
        NSArray *tail = bArr(telemetry, @"code_tail");
        NSFont *cf = LMCodeFont(10.5, NO);
        if ([tail count]) {
            NSUInteger start = [tail count] > 2 ? [tail count] - 2 : 0;
            for (NSUInteger i = start; i < [tail count]; i++) {
                BOOL newest = (i + 1 == [tail count]);
                NSDictionary *ca = [NSDictionary dictionaryWithObjectsAndKeys:
                    cf, NSFontAttributeName,
                    newest ? LMRawColor(0x7EE7B8) : LMRawColor(0x8899BB), NSForegroundColorAttributeName, nil];
                [[tail objectAtIndex:i] drawInRect:NSMakeRect(NSMinX(tickR) + 10.0,
                                                              NSMinY(tickR) + 6.0 + (CGFloat)(i - start) * 16.0,
                                                              NSWidth(tickR) - 20.0, 15.0)
                                    withAttributes:ca];
            }
        } else {
            NSDictionary *ca = [NSDictionary dictionaryWithObjectsAndKeys:
                cf, NSFontAttributeName,
                LMRawColor(0x8899BB), NSForegroundColorAttributeName, nil];
            [@"▸ awaiting first synthesized tokens from model…" drawInRect:NSMakeRect(NSMinX(tickR) + 10.0, NSMinY(tickR) + 14.0, NSWidth(tickR) - 20.0, 16.0) withAttributes:ca];
        }
    }
}

@end

// ============================================================================
// LMAppBuilderController Implementation
// ============================================================================

@implementation LMAppBuilderController

- (id)initWithOpenPath:(NSString *)path fixError:(NSString *)errPath pickFile:(NSString *)pickPath {
    if ((self = [super init])) {
        apps = [NSMutableArray new];
        currentModelIDs = [NSMutableArray new];
        currentEffortIDs = [NSMutableArray new];
        undoStack = [NSMutableArray new];
        redoStack = [NSMutableArray new];
        initialArgPath = [path copy];
        initialErrorPath = [errPath copy];
        initialPickPath = [pickPath copy];
        selectedNodeID = [@"" copy];
        selectedProviderID = [@"" copy];
        selectedModelID = [@"" copy];
        selectedEffortID = [@"" copy];
        currentAppIcon = [@"box" copy];
        currentAppAccent = [@"default" copy];
        autoRunAfterBuild = YES;
    }
    return self;
}

- (void)dealloc {
    [aiProgressTimer invalidate];
    [pickPollTimer invalidate];
    [apps release]; [providersCatalog release]; [currentModelIDs release]; [currentEffortIDs release];
    [suggestedCloudProviderID release];
    [selectedProviderID release]; [selectedModelID release]; [selectedEffortID release];
    [templates release]; [icons release]; [outlineNodes release];
    [diagnostics release]; [undoStack release]; [redoStack release];
    [currentAppPath release]; [currentAppIcon release]; [currentAppAccent release];
    [currentManifestText release]; [currentAppPy release];
    [preTurnManifestText release]; [preTurnAppPy release];
    [selectedNodeID release]; [pendingBundlePath release];
    [pendingFixError release]; [initialArgPath release]; [initialErrorPath release]; [initialPickPath release]; [lastSentPrompt release];
    [aiProgressPath release]; [pickReplyPath release];
    [super dealloc];
}

- (BOOL)canUndoUpdate { return [undoStack count] > 0; }

- (void)relayoutFeedKeepingBottom:(BOOL)scrollBottom {
    NSSize cs = [feedScroll contentSize];
    [feedView layoutFeedForWidth:MAX(280.0, cs.width)];
    if (scrollBottom) {
        CGFloat docH = NSHeight([feedView frame]);
        CGFloat visH = NSHeight([[feedScroll contentView] bounds]);
        CGFloat targetY = MAX(0.0, docH - visH);
        [[feedScroll contentView] scrollToPoint:NSMakePoint(0, targetY)];
        [feedScroll reflectScrolledClipView:[feedScroll contentView]];
    }
}

- (void)prefillPrompt:(NSString *)text {
    [self switchToMode:0];
    [promptView setString:text ?: @""];
    [promptView setNeedsDisplay:YES];
    [self updateModelBudgetBar];
    [window makeFirstResponder:promptView];
    [statusLabel setStringValue:@"Prompt ready — tweak anything and press ✦ Build (Ctrl+Enter)."];
}

- (void)switchToMode:(NSInteger)mode {
    activeMode = mode;
    [modeSegments setSelectedIndex:mode];
    [self layoutAll];
    NSView *start = (mode == 2) ? (NSView *)codeView : (mode == 1) ? (NSView *)outlineList : (NSView *)promptView;
    [window makeFirstResponder:[currentAppPath length] || mode == 0 ? start : newAppBtn];
}

- (void)openAISettings:(id)sender {
    (void)sender;
    NSString *bin = bResolveSettingsBinary();
    if (!bin) {
        [statusLabel setStringValue:@"Open System Settings → Actions & AI to configure models."];
        return;
    }
    [NSTask launchedTaskWithLaunchPath:bin arguments:[NSArray arrayWithObjects:@"--page", @"actions", nil]];
}

- (void)toggleAutoRun:(id)sender {
    (void)sender;
    autoRunAfterBuild = !autoRunAfterBuild;
    [autoRunMenuItem setState:autoRunAfterBuild ? NSOnState : NSOffState];
}

- (void)startNewIdea:(id)sender {
    (void)sender;
    [currentAppPath release]; currentAppPath = nil;
    [currentAppIcon release]; currentAppIcon = [@"box" copy];
    [currentManifestText release]; currentManifestText = nil;
    [currentAppPy release]; currentAppPy = nil;
    [outlineNodes release]; outlineNodes = nil;
    [pendingFixError release]; pendingFixError = nil;
    [feedView->turns removeAllObjects];
    feedView->showHero = YES;
    [appsList setRows:[self sidebarRows] selected:nil];
    [window setTitle:@"App Builder"];
    [self switchToMode:0];
    [self syncActionButtons];
    [self relayoutFeedKeepingBottom:NO];
    [promptView setString:@""];
    [promptView setNeedsDisplay:YES];
    [self updateModelBudgetBar];
    [window makeFirstResponder:promptView];
    [statusLabel setStringValue:@"Pick a starter idea or describe your dream app below."];
}

- (NSArray *)sidebarRows {
    NSMutableArray *listRows = [NSMutableArray array];
    for (NSDictionary *a in apps) {
        NSString *okind = bStr(a, @"origin_kind");
        NSString *sub = @"My app";
        if ([okind isEqualToString:@"imported"]) sub = @"Imported";
        else if ([okind isEqualToString:@"folder"]) sub = @"Local folder";
        else if ([bStr(a, @"origin") isEqualToString:@"imported"]) sub = @"Imported";
        [listRows addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            bStr(a, @"path"), @"key",
            bStr(a, @"name"), @"title",
            bStr(a, @"icon"), @"icon",
            sub, @"detail", nil]];
    }
    return listRows;
}

- (NSString *)activeAuthorKey {
    if (![selectedProviderID length]) return @"";
    return [NSString stringWithFormat:@"%@:%@", selectedProviderID, selectedModelID ?: @""];
}

- (NSString *)activeAuthorDisplayStamp {
    for (NSDictionary *prov in providersCatalog) {
        if (![bStr(prov, @"id") isEqualToString:selectedProviderID]) continue;
        NSString *pname = bStr(prov, @"name");
        NSString *mlbl = selectedModelID ?: @"";
        for (NSDictionary *m in bArr(prov, @"models")) {
            if ([bStr(m, @"id") isEqualToString:selectedModelID]) {
                mlbl = bStr(m, @"label");
                break;
            }
        }
        NSString *elbl = bFormatEffortLabel(selectedEffortID);
        if ([elbl length]) return [NSString stringWithFormat:@"%@ · %@ · %@", pname, mlbl, elbl];
        if ([mlbl length]) return [NSString stringWithFormat:@"%@ · %@", pname, mlbl];
        return pname;
    }
    return @"App Builder";
}

- (void)applyProviderTree:(NSDictionary *)tree {
    [providersCatalog release];
    providersCatalog = [bArr(tree, @"providers") retain];
    NSString *wantProv = bStr(tree, @"selected_provider");
    NSString *wantModel = bStr(tree, @"selected_model");
    NSString *wantEffort = bStr(tree, @"selected_effort");

    syncingPickers = YES;
    [providerChoice removeAllItems];
    if (![providersCatalog count]) {
        [providerChoice setHidden:YES];
        [modelChoice setHidden:YES];
        [effortChoice setHidden:YES];
        [agentLbl setHidden:YES];
        [modelLbl setHidden:YES];
        [effortLbl setHidden:YES];
        [connectAIBtn setHidden:NO];
        syncingPickers = NO;
        [self layoutAll];
        return;
    }
    [connectAIBtn setHidden:YES];
    [agentLbl setHidden:NO];
    [providerChoice setHidden:NO];
    [modelLbl setHidden:NO];
    [modelChoice setHidden:NO];
    NSInteger selP = 0;
    for (NSUInteger i = 0; i < [providersCatalog count]; i++) {
        NSDictionary *pr = [providersCatalog objectAtIndex:i];
        [providerChoice addItemWithTitle:bStr(pr, @"name")];
        if ([bStr(pr, @"id") isEqualToString:wantProv]) selP = (NSInteger)i;
    }
    [providerChoice selectItemAtIndex:selP];
    [self rebuildModelPickerForProviderIndex:selP preferredModel:wantModel preferredEffort:wantEffort];
    syncingPickers = NO;
    [self updateModelBudgetBar];
    [self layoutAll];
}

- (NSDictionary *)selectedProviderDict {
    for (NSDictionary *pr in providersCatalog) {
        if ([bStr(pr, @"id") isEqualToString:selectedProviderID]) return pr;
    }
    return nil;
}

- (NSDictionary *)firstCloudProviderDict {
    for (NSDictionary *pr in providersCatalog) {
        NSString *pid = bStr(pr, @"id");
        NSString *proto = bStr(pr, @"protocol");
        if (![proto isEqualToString:@"inference"] && ![pid isEqualToString:@"local"] && ![pid isEqualToString:@"fixture"]) {
            return pr;
        }
    }
    return nil;
}

- (void)updateModelBudgetBar {
    if (!budgetMeter || !budgetLabel || !budgetSwitchBtn) return;
    NSDictionary *prov = [self selectedProviderDict];
    NSString *pid = bStr(prov, @"id");
    NSString *proto = bStr(prov, @"protocol");
    BOOL isLocal = [pid isEqualToString:@"local"] || ([proto isEqualToString:@"inference"] && [pid isEqualToString:@"on-device"]);

    BOOL wasVisible = budgetBarVisible;
    budgetBarVisible = isLocal;
    if (!isLocal) {
        [budgetMeter setHidden:YES];
        [budgetLabel setHidden:YES];
        [budgetSwitchBtn setHidden:YES];
        [suggestedCloudProviderID release]; suggestedCloudProviderID = nil;
        if (wasVisible) [self layoutAll];
        return;
    }

    NSString *promptText = [[[promptView textStorage] string] copy] ?: @"";
    NSUInteger appChars = [currentManifestText length] + [currentAppPy length];
    NSUInteger promptChars = [promptText length];
    // Mirrors app_author.assess_model_budget (the model's context - 1,150 reply reserve; ~892 guide tokens).
    NSInteger context = 4096;
    for (NSDictionary *m in bArr(prov, @"models"))
        if ([bStr(m, @"id") isEqualToString:selectedModelID] && [[m objectForKey:@"context"] integerValue] > 0)
            context = [[m objectForKey:@"context"] integerValue];
    double usedToks = 892.0 + ceil((double)(appChars + promptChars) / 3.8);
    double usableToks = context - 1150.0;
    double ratio = usedToks / usableToks;
    NSInteger roomPct = (NSInteger)MAX(0, MIN(100, llround((1.0 - ratio) * 100.0)));

    NSString *low = [promptText lowercaseString];
    static const char *ambitiousTerms[] = {
        "multi-tab", "multi-page", "dashboard", "animated", "animation", "spinner",
        "wheel", "confetti", "3d", "trivia", "game", "kanban", "calendar", "analytics",
        "report", "pdf", "print", "ocr", "transcribe", "database", "sqlite", "chart"
    };
    int hits = 0;
    for (size_t i = 0; i < sizeof(ambitiousTerms) / sizeof(ambitiousTerms[0]); i++) {
        if ([low rangeOfString:[NSString stringWithUTF8String:ambitiousTerms[i]]].location != NSNotFound) hits++;
    }
    NSUInteger wordCount = [[promptText componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] count];
    BOOL ambitious = (hits >= 3) || (wordCount >= 55 && [promptText length] > 260);
    [promptText release];

    NSDictionary *cloud = [self firstCloudProviderDict];
    [suggestedCloudProviderID release];
    suggestedCloudProviderID = cloud ? [bStr(cloud, @"id") copy] : nil;
    NSString *cloudName = cloud ? bStr(cloud, @"name") : nil;

    LMPalette p = LMPaletteCurrent();
    NSString *msg = nil;
    NSColor *txtCol = LMRawColor(p.muted);
    BOOL showSwitch = NO;
    NSInteger meterPct = roomPct;
    if (ratio >= 0.95) {
        meterPct = MIN(roomPct, (NSInteger)LMPowerCriticalPercent);
        txtCol = LMRawColor(p.critical);
        showSwitch = YES;
        msg = [cloudName length]
            ? [NSString stringWithFormat:@"Over on-device room (~%d / %d tokens) — switch to %@ or trim this edit", (int)usedToks, (int)usableToks, cloudName]
            : [NSString stringWithFormat:@"Over on-device room (~%d / %d tokens) — trim this edit or connect a cloud model", (int)usedToks, (int)usableToks];
    } else if (ratio >= 0.72 || ambitious) {
        meterPct = MIN(roomPct, (NSInteger)LMPowerLowPercent);
        txtCol = LMRawColor(p.warning);
        showSwitch = YES;
        msg = [cloudName length]
            ? [NSString stringWithFormat:@"Getting ambitious for on-device (%ld%% room left) — keep it focused or switch to %@", (long)roomPct, cloudName]
            : [NSString stringWithFormat:@"Getting ambitious for on-device (%ld%% room left) — keep it focused or connect a cloud model", (long)roomPct];
    } else {
        msg = [NSString stringWithFormat:@"On-device room: %ld%% left (~%d / %d tokens) · Best for focused apps", (long)roomPct, (int)usedToks, (int)usableToks];
    }

    [budgetMeter setLeft:meterPct];
    [budgetMeter setLabel:msg];
    [budgetMeter setHidden:NO];
    [budgetLabel setStringValue:msg];
    [budgetLabel setTextColor:txtCol];
    [budgetLabel setHidden:NO];

    if (showSwitch) {
        NSString *btnTitle = [cloudName length]
            ? [NSString stringWithFormat:@"Switch to %@", cloudName]
            : @"Connect Cloud…";
        [budgetSwitchBtn setTitle:btnTitle];
        [budgetSwitchBtn setHidden:NO];
    } else {
        [budgetSwitchBtn setHidden:YES];
    }
    [budgetMeter setNeedsDisplay:YES];
    [self layoutAll];
}

- (void)switchToSuggestedCloud:(id)sender {
    (void)sender;
    if (![suggestedCloudProviderID length]) {
        [self openAISettings:nil];
        return;
    }
    for (NSUInteger i = 0; i < [providersCatalog count]; i++) {
        NSDictionary *pr = [providersCatalog objectAtIndex:i];
        if ([bStr(pr, @"id") isEqualToString:suggestedCloudProviderID]) {
            syncingPickers = YES;
            [providerChoice selectItemAtIndex:(NSInteger)i];
            [self rebuildModelPickerForProviderIndex:(NSInteger)i preferredModel:@"" preferredEffort:@""];
            syncingPickers = NO;
            [self updateModelBudgetBar];
            [self layoutAll];
            [self persistAuthorSelectionAsync];
            [statusLabel setStringValue:[NSString stringWithFormat:@"Switched to %@ for larger & richer apps.", bStr(pr, @"name")]];
            return;
        }
    }
}

- (void)textDidChange:(NSNotification *)note {
    if ([note object] == promptView) {
        [self updateModelBudgetBar];
    }
}

- (void)rebuildModelPickerForProviderIndex:(NSInteger)pIdx preferredModel:(NSString *)wantModel preferredEffort:(NSString *)wantEffort {
    if (pIdx < 0 || pIdx >= (NSInteger)[providersCatalog count]) return;
    NSDictionary *prov = [providersCatalog objectAtIndex:(NSUInteger)pIdx];
    [selectedProviderID release];
    selectedProviderID = [bStr(prov, @"id") copy];

    NSArray *models = bArr(prov, @"models");
    NSMutableSet *distinctGroups = [NSMutableSet set];
    for (NSDictionary *m in models) {
        NSString *g = bStr(m, @"group");
        if ([g length]) [distinctGroups addObject:g];
    }
    BOOL showGroupHeaders = ([distinctGroups count] > 1);

    [currentModelIDs removeAllObjects];
    [modelChoice setAutoenablesItems:NO];
    [modelChoice removeAllItems];
    [[modelChoice menu] setAutoenablesItems:NO];

    NSString *defModel = [wantModel length] ? wantModel : bStr(prov, @"defaultModel");
    NSInteger selMenuIdx = -1;
    NSDictionary *selModelObj = nil;
    NSString *lastGroup = @"";

    for (NSUInteger mi = 0; mi < [models count]; mi++) {
        NSDictionary *mObj = [models objectAtIndex:mi];
        NSString *mid = bStr(mObj, @"id");
        NSString *mlbl = bStr(mObj, @"label");
        NSString *grp = bStr(mObj, @"group");
        if (showGroupHeaders && [grp length] && ![grp isEqualToString:lastGroup]) {
            NSMenuItem *hdr = [[[NSMenuItem alloc] initWithTitle:grp action:NULL keyEquivalent:@""] autorelease];
            [[modelChoice menu] addItem:hdr];
            [hdr setEnabled:NO];
            [currentModelIDs addObject:@"__HDR__"];
            lastGroup = grp;
        }
        NSMenuItem *item = [[[NSMenuItem alloc] initWithTitle:([mlbl length] ? mlbl : mid)
                                                       action:NULL
                                                keyEquivalent:@""] autorelease];
        [item setOnStateImage:nil];
        [[modelChoice menu] addItem:item];
        [currentModelIDs addObject:mid];
        if ([mid isEqualToString:defModel] || !selModelObj) {
            if ([mid isEqualToString:defModel] || selMenuIdx < 0) {
                selMenuIdx = (NSInteger)([currentModelIDs count] - 1);
                selModelObj = mObj;
            }
        }
    }
    if (selMenuIdx >= 0 && selMenuIdx < [modelChoice numberOfItems]) {
        [modelChoice selectItemAtIndex:selMenuIdx];
    }
    for (NSUInteger i = 0; i < [currentModelIDs count] && (NSInteger)i < [modelChoice numberOfItems]; i++) {
        if ([[currentModelIDs objectAtIndex:i] isEqualToString:@"__HDR__"]) {
            [[modelChoice itemAtIndex:(NSInteger)i] setEnabled:NO];
        }
    }
    [selectedModelID release];
    selectedModelID = [bStr(selModelObj, @"id") copy];
    [self rebuildEffortPickerForModel:selModelObj preferredEffort:wantEffort];
}

- (void)rebuildEffortPickerForModel:(NSDictionary *)modelObj preferredEffort:(NSString *)wantEffort {
    NSArray *effs = bArr(modelObj, @"efforts");
    [currentEffortIDs removeAllObjects];
    [effortChoice removeAllItems];
    if (![effs count]) {
        [selectedEffortID release]; selectedEffortID = [@"" copy];
        [effortChoice setHidden:YES];
        [effortLbl setHidden:YES];
        return;
    }
    NSString *defEff = [wantEffort length] ? [wantEffort lowercaseString] : [bStr(modelObj, @"defaultEffort") lowercaseString];
    NSInteger selIdx = 0;
    for (NSUInteger i = 0; i < [effs count]; i++) {
        NSString *eid = [[[effs objectAtIndex:i] description] lowercaseString];
        [currentEffortIDs addObject:eid];
        [effortChoice addItemWithTitle:bFormatEffortLabel(eid)];
        if ([eid isEqualToString:defEff]) selIdx = (NSInteger)i;
    }
    [effortChoice selectItemAtIndex:selIdx];
    [effortChoice setHidden:NO];
    [effortLbl setHidden:NO];
    [selectedEffortID release];
    selectedEffortID = [[currentEffortIDs objectAtIndex:(NSUInteger)selIdx] copy];
}

- (void)saveAuthorPrefsThread:(NSDictionary *)req {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    bCallBackend(req);
    [pool drain];
}

- (void)persistAuthorSelectionAsync {
    NSString *akey = [self activeAuthorKey];
    if (![akey length]) return;
    NSDictionary *req = [NSDictionary dictionaryWithObjectsAndKeys:
        @"select_author", @"op",
        akey, @"author_key",
        selectedEffortID ?: @"", @"effort",
        nil];
    [NSThread detachNewThreadSelector:@selector(saveAuthorPrefsThread:) toTarget:self withObject:req];
}

- (void)providerChoiceChanged:(id)sender {
    (void)sender;
    if (syncingPickers) return;
    NSInteger pIdx = [providerChoice indexOfSelectedItem];
    syncingPickers = YES;
    [self rebuildModelPickerForProviderIndex:pIdx preferredModel:@"" preferredEffort:@""];
    syncingPickers = NO;
    [self updateModelBudgetBar];
    [self layoutAll];
    [self persistAuthorSelectionAsync];
}

- (void)modelChoiceChanged:(id)sender {
    (void)sender;
    if (syncingPickers) return;
    NSInteger mIdx = [modelChoice indexOfSelectedItem];
    if (mIdx < 0 || mIdx >= (NSInteger)[currentModelIDs count]) return;
    NSString *mid = [currentModelIDs objectAtIndex:(NSUInteger)mIdx];
    if ([mid isEqualToString:@"__HDR__"]) return;
    [selectedModelID release];
    selectedModelID = [mid copy];
    NSDictionary *mObj = nil;
    for (NSDictionary *pr in providersCatalog) {
        if (![bStr(pr, @"id") isEqualToString:selectedProviderID]) continue;
        for (NSDictionary *cand in bArr(pr, @"models")) {
            if ([bStr(cand, @"id") isEqualToString:mid]) { mObj = cand; break; }
        }
        break;
    }
    syncingPickers = YES;
    [self rebuildEffortPickerForModel:mObj preferredEffort:selectedEffortID];
    syncingPickers = NO;
    [self layoutAll];
    [self persistAuthorSelectionAsync];
}

- (void)effortChoiceChanged:(id)sender {
    (void)sender;
    if (syncingPickers) return;
    NSInteger eIdx = [effortChoice indexOfSelectedItem];
    if (eIdx < 0 || eIdx >= (NSInteger)[currentEffortIDs count]) return;
    [selectedEffortID release];
    selectedEffortID = [[currentEffortIDs objectAtIndex:(NSUInteger)eIdx] copy];
    [self persistAuthorSelectionAsync];
}

- (void)pushUndoSnapshot {
    if (!currentManifestText || !currentAppPy) return;
    [undoStack addObject:[NSDictionary dictionaryWithObjectsAndKeys:
        currentManifestText, @"manifest_text",
        currentAppPy, @"app_py", nil]];
    if ([undoStack count] > 20) [undoStack removeObjectAtIndex:0];
    [redoStack removeAllObjects];
    [undoBtn setEnabled:YES];
    [redoBtn setEnabled:NO];
}

- (void)applyListResult:(NSDictionary *)res selectPath:(NSString *)selectPath loadResult:(NSDictionary *)loadRes {
    [apps setArray:bArr(res, @"apps")];
    [templates release]; templates = [bArr(res, @"templates") retain];
    [icons release]; icons = [bArr(res, @"icons") retain];
    NSDictionary *tree = [res objectForKey:@"provider_tree"];
    if ([tree isKindOfClass:[NSDictionary class]]) {
        [self applyProviderTree:tree];
    } else {
        [self applyProviderTree:[NSDictionary dictionary]];
    }

    NSString *pick = selectPath ?: currentAppPath;
    if (![pick length] && [apps count] && initialArgPath) pick = bStr([apps objectAtIndex:0], @"path");
    [appsList setRows:[self sidebarRows] selected:pick];
    if (loadRes && [loadRes isKindOfClass:[NSDictionary class]]) {
        [self applyLoadedAppResult:loadRes];
    } else if ([pick length] && ![pick isEqualToString:currentAppPath]) {
        [self loadAppAtPath:pick];
    } else if (![currentAppPath length]) {
        [statusLabel setStringValue:@"Pick a starter idea or describe your dream app below."];
        [self relayoutFeedKeepingBottom:NO];
    }
    [self syncActionButtons];
}

- (void)refreshAppsCatalogAndSelect:(NSString *)selectPath {
    NSDictionary *res = bCallBackend([NSDictionary dictionaryWithObject:@"list" forKey:@"op"]);
    [self applyListResult:res selectPath:selectPath loadResult:nil];
}

- (void)startupLoadThread:(id)unused {
    (void)unused;
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSDictionary *listRes = bCallBackend([NSDictionary dictionaryWithObject:@"list" forKey:@"op"]);
    NSString *pick = nil;
    if (initialArgPath && ![[[initialArgPath pathExtension] lowercaseString] isEqualToString:@"lumenapp"]) {
        pick = initialArgPath;
    }
    NSDictionary *loadRes = nil;
    if ([pick length]) {
        loadRes = bCallBackend([NSDictionary dictionaryWithObjectsAndKeys:
            @"load", @"op", pick, @"path", nil]);
    }
    NSMutableDictionary *bundle = [NSMutableDictionary dictionaryWithObject:listRes forKey:@"list"];
    if (pick) [bundle setObject:pick forKey:@"pick"];
    if (loadRes) [bundle setObject:loadRes forKey:@"load"];
    [self performSelectorOnMainThread:@selector(finishStartupLoad:) withObject:bundle waitUntilDone:NO];
    [pool drain];
}

- (void)finishStartupLoad:(NSDictionary *)bundle {
    NSDictionary *listRes = [bundle objectForKey:@"list"];
    NSString *pick = bStr(bundle, @"pick");
    NSDictionary *loadRes = [bundle objectForKey:@"load"];
    if (initialArgPath && [[[initialArgPath pathExtension] lowercaseString] isEqualToString:@"lumenapp"]) {
        [self applyListResult:listRes selectPath:nil loadResult:loadRes];
        [self presentBundleReview:initialArgPath];
    } else {
        [self applyListResult:listRes selectPath:pick loadResult:loadRes];
        if (initialErrorPath && [[NSFileManager defaultManager] fileExistsAtPath:initialErrorPath]) {
            NSData *ed = [NSData dataWithContentsOfFile:initialErrorPath];
            id err = ed ? [NSJSONSerialization JSONObjectWithData:ed options:0 error:NULL] : nil;
            if ([err isKindOfClass:[NSDictionary class]]) {
                pendingFixError = [err retain];
                if (![[[promptView textStorage] string] length]) {
                    [promptView setString:[NSString stringWithFormat:@"Fix the %@ error on line %ld: %@",
                        bStr(err, @"exc_type"), (long)bInt(err, @"line"), bStr(err, @"message")]];
                    [promptView setNeedsDisplay:YES];
                }
                LMStudioTurn *et = [[LMStudioTurn new] autorelease];
                et->kind = [@"error" copy];
                et->text = [bStr(err, @"message") copy];
                [feedView->turns addObject:et];
                feedView->showHero = NO;
                [self relayoutFeedKeepingBottom:YES];
            }
        }
        if (initialPickPath && [[NSFileManager defaultManager] fileExistsAtPath:initialPickPath]) {
            [self applyPickedElementFile:initialPickPath];
        }
    }
}

- (void)applyLoadedAppResult:(NSDictionary *)res {
    if (!bBool(res, @"ok")) {
        [statusLabel setStringValue:bStr(res, @"error")];
        return;
    }
    [currentAppPath release]; currentAppPath = [bStr(res, @"path") copy];
    NSDictionary *manifest = bDict(res, @"manifest");
    [currentAppIcon release];
    currentAppIcon = [([bStr(manifest, @"icon") length] ? bStr(manifest, @"icon") : @"box") copy];
    [currentAppAccent release];
    currentAppAccent = [([bStr(res, @"accent") length] ? bStr(res, @"accent") : @"default") copy];
    currentAppPinned = bBool(res, @"pinned");
    [currentManifestText release]; currentManifestText = [bStr(res, @"manifest_text") copy];
    [currentAppPy release]; currentAppPy = [bStr(res, @"app_py") copy];
    [outlineNodes release]; outlineNodes = [bArr(res, @"outline") retain];
    [undoStack removeAllObjects]; [redoStack removeAllObjects];
    [undoBtn setEnabled:NO]; [redoBtn setEnabled:NO];
    NSString *name = [currentAppPath lastPathComponent];
    [window setTitle:[NSString stringWithFormat:@"%@ — App Builder", name]];
    [self updateModelBudgetBar];
    [self syncActionButtons];
    [self syncIdentityControls];
    [self syncInspectorOutline];
    [self syncCodeView];
    [self updateDiagnosticsFromValidation:[res objectForKey:@"validation"]];
    [statusLabel setStringValue:[NSString stringWithFormat:@"Loaded %@", name]];

    if (![feedView->turns count]) {
        LMStudioTurn *at = [[LMStudioTurn new] autorelease];
        at->kind = [@"artifact" copy];
        at->agent = [@"Loaded from ~/Apps/" copy];
        at->appName = [name copy];
        at->appIcon = [currentAppIcon copy];
        at->appAccent = [currentAppAccent copy];
        at->pinned = currentAppPinned;
        at->appPath = [currentAppPath copy];
        at->text = [[NSString stringWithFormat:@"**%@** is ready with `%lu` controls. Describe any upgrade below, tweak controls in **Inspector**, or edit code directly.",
            name, (unsigned long)[outlineNodes count]] copy];
        NSDictionary *art = bDict(res, @"artifact");
        NSMutableDictionary *meta = [[art mutableCopy] autorelease] ?: [NSMutableDictionary dictionary];
        if (![bArr(meta, @"next_suggestions") count]) {
            [meta setObject:[NSArray arrayWithObjects:@"Add visual charts & KPI stats", @"Add search & filter bar", @"Add CSV & Markdown export", nil] forKey:@"next_suggestions"];
        }
        at->artifact = [meta retain];
        [feedView->turns addObject:at];
        feedView->showHero = NO;
        [self relayoutFeedKeepingBottom:NO];
    }
}

- (void)loadAppAtPath:(NSString *)path {
    if (![path length]) return;
    [feedView->turns removeAllObjects];
    NSDictionary *res = bCallBackend([NSDictionary dictionaryWithObjectsAndKeys:
        @"load", @"op", path, @"path", nil]);
    [self applyLoadedAppResult:res];
}

- (void)syncInspectorOutline {
    NSMutableArray *rows = [NSMutableArray array];
    for (NSDictionary *n in outlineNodes) {
        NSInteger depth = bInt(n, @"depth");
        NSMutableString *pad = [NSMutableString string];
        for (NSInteger d = 0; d < depth; d++) [pad appendString:@"  "];
        [rows addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            bStr(n, @"id"), @"key",
            [NSString stringWithFormat:@"%@%@", pad, bStr(n, @"label")], @"title",
            [NSString stringWithFormat:@"%@%@ · %@", pad, bStr(n, @"type"), bStr(n, @"id")], @"detail", nil]];
    }
    if (![selectedNodeID length] && [outlineNodes count]) {
        [selectedNodeID release];
        selectedNodeID = [bStr([outlineNodes objectAtIndex:0], @"id") copy];
    }
    [outlineList setRows:rows selected:selectedNodeID];
    [self populateInspectorForNodeID:selectedNodeID];
}

- (void)populateInspectorForNodeID:(NSString *)nid {
    NSDictionary *found = nil;
    for (NSDictionary *n in outlineNodes) {
        if ([bStr(n, @"id") isEqualToString:nid]) { found = n; break; }
    }
    if (!found) return;
    [[propForm fieldForKey:@"label"] setStringValue:bStr(found, @"label")];
    [[propForm fieldForKey:@"action"] setStringValue:bStr(found, @"action")];
    [[propForm fieldForKey:@"placeholder"] setStringValue:bStr(found, @"placeholder")];
    NSString *role = bStr(found, @"role");
    NSInteger ridx = [roleChoice indexOfItemWithTitle:[role length] ? role : @"tonal"];
    if (ridx != NSNotFound) [roleChoice selectItemAtIndex:ridx];
    NSString *ic = bStr(found, @"icon");
    NSInteger iidx = [iconChoice indexOfItemWithTitle:[ic length] ? ic : @"box"];
    if (iidx != NSNotFound) [iconChoice selectItemAtIndex:iidx];
    [destructiveSwitch setState:bBool(found, @"destructive") ? NSOnState : NSOffState];
}

- (void)syncCodeView {
    NSString *src = (activeCodeFile == 0) ? currentManifestText : currentAppPy;
    [codeView setString:src ?: @""];
}

- (void)updateDiagnosticsFromValidation:(NSDictionary *)validation {
    NSMutableArray *rows = [NSMutableArray array];
    for (NSDictionary *err in bArr(validation, @"errors")) {
        [rows addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            bStr(err, @"path"), @"key",
            bStr(err, @"error"), @"title",
            bStr(err, @"fix"), @"detail", nil]];
    }
    for (NSDictionary *warn in bArr(validation, @"warnings")) {
        [rows addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            bStr(warn, @"path"), @"key",
            bStr(warn, @"warning"), @"title",
            @"Warning", @"detail", nil]];
    }
    [diagnostics release]; diagnostics = [rows retain];
    [diagList setRows:rows selected:nil];
}

- (void)selectAppRow:(NSString *)path {
    [self loadAppAtPath:path];
}

- (void)selectOutlineRow:(NSString *)nid {
    [selectedNodeID release]; selectedNodeID = [nid copy];
    [self populateInspectorForNodeID:nid];
}

- (void)selectDiagnosticRow:(NSString *)diagKey {
    activeMode = 2;
    [modeSegments setSelectedIndex:2];
    activeCodeFile = [diagKey hasPrefix:@"app.py"] ? 1 : 0;
    [fileSegments setSelectedIndex:activeCodeFile];
    [self syncCodeView];
    [self layoutAll];
}

- (void)modeChanged:(id)sender {
    (void)sender;
    [self switchToMode:[modeSegments selectedIndex]];
}

- (void)codeFileChanged:(id)sender {
    (void)sender;
    if (activeCodeFile == 0) { [currentManifestText release]; currentManifestText = [[[codeView textStorage] string] copy]; }
    else { [currentAppPy release]; currentAppPy = [[[codeView textStorage] string] copy]; }
    activeCodeFile = [fileSegments selectedIndex];
    [self syncCodeView];
}

- (void)launchAppFromCard:(id)sender {
    NSInteger idx = [sender tag];
    NSString *target = currentAppPath;
    if (idx >= 0 && idx < (NSInteger)[feedView->turns count]) {
        LMStudioTurn *t = [feedView->turns objectAtIndex:(NSUInteger)idx];
        if ([t->appPath length]) target = t->appPath;
    }
    if (![target length]) return;
    NSDictionary *res = bCallBackend([NSDictionary dictionaryWithObjectsAndKeys:
        @"run", @"op", target, @"path", nil]);
    if (bBool(res, @"ok")) {
        NSString *mode = bStr(res, @"mode");
        [statusLabel setStringValue:[mode isEqualToString:@"reloaded"]
            ? [NSString stringWithFormat:@"Reloaded in %.0f ms", [[res objectForKey:@"reload_ms"] doubleValue]]
            : @"Running live beside App Builder"];
    } else {
        [statusLabel setStringValue:bStr(res, @"error")];
    }
}

- (void)runCurrentApp:(id)sender {
    (void)sender;
    if (![currentAppPath length]) return;
    NSDictionary *res = bCallBackend([NSDictionary dictionaryWithObjectsAndKeys:
        @"run", @"op", currentAppPath, @"path", nil]);
    if (bBool(res, @"ok")) {
        NSString *mode = bStr(res, @"mode");
        [statusLabel setStringValue:[mode isEqualToString:@"reloaded"]
            ? [NSString stringWithFormat:@"Reloaded in %.0f ms", [[res objectForKey:@"reload_ms"] doubleValue]]
            : @"Running live beside App Builder"];
    } else {
        [statusLabel setStringValue:bStr(res, @"error")];
    }
}

- (void)showNewAppSheet:(id)sender {
    (void)sender;
    LMFormSheet *sheet = [LMFormSheet presentFormIn:window
                                             header:LMSizeHeader
                                              title:@"New Personal App"
                                        explanation:@"Creates a live folder in ~/Apps/ using one of the built-in starters."
                                            confirm:@"Create App"
                                             target:self
                                             action:@selector(newAppSheetDone:)];
    [sheet addField:@"name" label:@"App Name" required:YES value:@"MyTracker" help:@"Letters, numbers and spaces." remedy:@"Enter a short app name."];
    NSMutableArray *tplLabels = [NSMutableArray array];
    for (NSDictionary *t in templates) [tplLabels addObject:bStr(t, @"title")];
    LMChoice *picker = [[[LMChoice alloc] initWithFrame:NSZeroRect] autorelease];
    [picker addItemsWithTitles:tplLabels];
    [sheet addControl:@"template" label:@"Starter Template" control:picker help:@"All starters include Dark/Light support and 320px compact layout."];
}

- (void)newAppSheetDone:(LMFormSheet *)sheet {
    if (![sheet confirmed]) return;
    NSString *nm = [sheet stringForKey:@"name"];
    LMChoice *picker = (LMChoice *)[sheet controlForKey:@"template"];
    NSInteger idx = [picker isKindOfClass:[LMChoice class]] ? [picker indexOfSelectedItem] : 0;
    NSString *tid = (idx >= 0 && idx < (NSInteger)[templates count]) ? bStr([templates objectAtIndex:(NSUInteger)idx], @"id") : @"tracker";
    NSDictionary *res = bCallBackend([NSDictionary dictionaryWithObjectsAndKeys:
        @"create", @"op", nm, @"name", tid, @"template_id", nil]);
    if (!bBool(res, @"ok")) {
        [statusLabel setStringValue:bStr(res, @"error")];
        return;
    }
    [self refreshAppsCatalogAndSelect:bStr(res, @"path")];
    [statusLabel setStringValue:[NSString stringWithFormat:@"Created %@ in ~/Apps/. Press Run (Ctrl+R) to open it.", nm]];
}

- (void)applyNodeChanges:(id)sender {
    (void)sender;
    if (![currentAppPath length] || ![selectedNodeID length]) return;
    [self pushUndoSnapshot];
    NSDictionary *patch = [NSDictionary dictionaryWithObjectsAndKeys:
        [propForm stringForKey:@"label"] ?: @"", @"label",
        [propForm stringForKey:@"action"] ?: @"", @"action",
        [propForm stringForKey:@"placeholder"] ?: @"", @"placeholder",
        [roleChoice titleOfSelectedItem] ?: @"tonal", @"role",
        [iconChoice titleOfSelectedItem] ?: @"box", @"icon",
        [NSNumber numberWithBool:([destructiveSwitch state] == NSOnState)], @"destructive", nil];
    NSDictionary *res = bCallBackend([NSDictionary dictionaryWithObjectsAndKeys:
        @"patch_node", @"op", currentAppPath, @"path", selectedNodeID, @"id", patch, @"patch", nil]);
    if (!bBool(res, @"ok")) {
        [self updateDiagnosticsFromValidation:[res objectForKey:@"validation"]];
        [statusLabel setStringValue:bStr(res, @"error")];
        return;
    }
    [currentManifestText release]; currentManifestText = [bStr(res, @"manifest_text") copy];
    [outlineNodes release]; outlineNodes = [bArr(res, @"outline") retain];
    [self syncInspectorOutline];
    [self syncCodeView];
    [self updateDiagnosticsFromValidation:[res objectForKey:@"validation"]];
    [statusLabel setStringValue:bBool(res, @"reloaded") ? @"Applied and hot-reloaded live window" : @"Saved app.json"];
}

- (void)submitForm:(LMForm *)form { [self applyNodeChanges:form]; }

- (void)saveCodeChanges:(id)sender {
    (void)sender;
    if (![currentAppPath length]) return;
    if (activeCodeFile == 0) { [currentManifestText release]; currentManifestText = [[[codeView textStorage] string] copy]; }
    else { [currentAppPy release]; currentAppPy = [[[codeView textStorage] string] copy]; }
    [self pushUndoSnapshot];
    NSDictionary *res = bCallBackend([NSDictionary dictionaryWithObjectsAndKeys:
        @"save", @"op", currentAppPath, @"path",
        currentManifestText ?: @"{}", @"manifest_text",
        currentAppPy ?: @"", @"app_py", nil]);
    [self updateDiagnosticsFromValidation:[res objectForKey:@"validation"]];
    if (bBool(res, @"ok")) {
        [statusLabel setStringValue:bBool(res, @"reloaded") ? @"Saved and hot-reloaded" : @"Saved"];
    } else {
        [statusLabel setStringValue:bStr(res, @"error")];
    }
}

- (void)undoRevision:(id)sender {
    (void)sender;
    if (![undoStack count] || ![currentAppPath length]) return;
    [redoStack addObject:[NSDictionary dictionaryWithObjectsAndKeys:
        currentManifestText ?: @"{}", @"manifest_text", currentAppPy ?: @"", @"app_py", nil]];
    NSDictionary *snap = [[[undoStack lastObject] retain] autorelease];
    [undoStack removeLastObject];
    NSDictionary *res = bCallBackend([NSDictionary dictionaryWithObjectsAndKeys:
        @"save", @"op", currentAppPath, @"path",
        bStr(snap, @"manifest_text"), @"manifest_text",
        bStr(snap, @"app_py"), @"app_py", nil]);
    if (bBool(res, @"ok")) {
        [currentManifestText release]; currentManifestText = [bStr(snap, @"manifest_text") copy];
        [currentAppPy release]; currentAppPy = [bStr(snap, @"app_py") copy];
        [self syncCodeView];
        [self loadAppAtPath:currentAppPath];
        [statusLabel setStringValue:@"Undid last change"];
    }
    [undoBtn setEnabled:[undoStack count] > 0];
    [redoBtn setEnabled:[redoStack count] > 0];
}

- (void)redoRevision:(id)sender {
    (void)sender;
    if (![redoStack count] || ![currentAppPath length]) return;
    [undoStack addObject:[NSDictionary dictionaryWithObjectsAndKeys:
        currentManifestText ?: @"{}", @"manifest_text", currentAppPy ?: @"", @"app_py", nil]];
    NSDictionary *snap = [[[redoStack lastObject] retain] autorelease];
    [redoStack removeLastObject];
    NSDictionary *res = bCallBackend([NSDictionary dictionaryWithObjectsAndKeys:
        @"save", @"op", currentAppPath, @"path",
        bStr(snap, @"manifest_text"), @"manifest_text",
        bStr(snap, @"app_py"), @"app_py", nil]);
    if (bBool(res, @"ok")) {
        [currentManifestText release]; currentManifestText = [bStr(snap, @"manifest_text") copy];
        [currentAppPy release]; currentAppPy = [bStr(snap, @"app_py") copy];
        [self syncCodeView];
        [self loadAppAtPath:currentAppPath];
        [statusLabel setStringValue:@"Redid change"];
    }
    [undoBtn setEnabled:[undoStack count] > 0];
    [redoBtn setEnabled:[redoStack count] > 0];
}

- (void)syncIdentityControls {
    syncingPickers = YES;
    NSInteger ii = [appIconChoice indexOfItemWithTitle:[currentAppIcon length] ? currentAppIcon : @"box"];
    if (ii != NSNotFound) [appIconChoice selectItemAtIndex:ii];
    NSInteger ai = [appAccentChoice indexOfItemWithTitle:[currentAppAccent length] ? currentAppAccent : @"default"];
    if (ai != NSNotFound) [appAccentChoice selectItemAtIndex:ai];
    [pinDockBtn setTitle:currentAppPinned ? @"Pinned to Dock ✓" : @"Pin to Dock"];
    [pinDockBtn setIcon:currentAppPinned ? LMIconCheck : LMIconStar];
    syncingPickers = NO;
}

- (void)appIdentityChanged:(id)sender {
    (void)sender;
    if (syncingPickers || ![currentAppPath length]) return;
    NSString *ic = [appIconChoice titleOfSelectedItem] ?: @"box";
    NSString *ac = [appAccentChoice titleOfSelectedItem] ?: @"default";
    NSDictionary *res = bCallBackend([NSDictionary dictionaryWithObjectsAndKeys:
        @"update_identity", @"op", currentAppPath, @"path", ic, @"icon", ac, @"accent", nil]);
    if (!bBool(res, @"ok")) {
        [statusLabel setStringValue:bStr(res, @"error")];
        return;
    }
    [currentAppIcon release]; currentAppIcon = [bStr(res, @"icon") copy];
    [currentAppAccent release]; currentAppAccent = [bStr(res, @"accent") copy];
    [currentManifestText release]; currentManifestText = [bStr(res, @"manifest_text") copy];
    for (LMStudioTurn *t in feedView->turns) {
        if ([t->kind isEqualToString:@"artifact"]) {
            [t->appIcon release]; t->appIcon = [currentAppIcon copy];
            [t->appAccent release]; t->appAccent = [currentAppAccent copy];
        }
    }
    [self syncCodeView];
    [self relayoutFeedKeepingBottom:NO];
    [statusLabel setStringValue:bBool(res, @"reloaded") ? @"Updated app icon & color (reloaded live)" : @"Updated app icon & color"];
}

- (void)togglePinDock:(id)sender {
    (void)sender;
    if (![currentAppPath length]) return;
    BOOL want = !currentAppPinned;
    NSDictionary *res = bCallBackend([NSDictionary dictionaryWithObjectsAndKeys:
        @"toggle_pin", @"op", currentAppPath, @"path",
        [NSNumber numberWithBool:want], @"pinned", nil]);
    if (!bBool(res, @"ok")) {
        [statusLabel setStringValue:bStr(res, @"error")];
        return;
    }
    currentAppPinned = bBool(res, @"pinned");
    for (LMStudioTurn *t in feedView->turns) {
        if ([t->kind isEqualToString:@"artifact"]) t->pinned = currentAppPinned;
    }
    [self syncIdentityControls];
    [self relayoutFeedKeepingBottom:NO];
    [statusLabel setStringValue:currentAppPinned ? @"Pinned to your Dock!" : @"Removed from Dock pins"];
}

- (void)previewFreshSampleData:(id)sender {
    (void)sender;
    if (![currentAppPath length]) return;
    NSDictionary *res = bCallBackend([NSDictionary dictionaryWithObjectsAndKeys:
        @"preview_fresh", @"op", currentAppPath, @"path", nil]);
    if (bBool(res, @"ok")) {
        [statusLabel setStringValue:@"Opened clean Sample Preview window (your real data is untouched)."];
    } else {
        [statusLabel setStringValue:bStr(res, @"error")];
    }
}

- (void)pickElementClicked:(id)sender {
    (void)sender;
    if (![currentAppPath length] || buildingPrompt) return;
    const char *runEnv = getenv("LUMEN_RUN");
    if (!runEnv || !*runEnv) runEnv = getenv("XDG_RUNTIME_DIR");
    NSString *baseDir = (runEnv && *runEnv) ? [NSString stringWithUTF8String:runEnv] : @"/tmp";
    [pickReplyPath release];
    pickReplyPath = [[baseDir stringByAppendingPathComponent:
        [NSString stringWithFormat:@"lumen-builder-pick-%d.json", getpid()]] copy];
    unlink([pickReplyPath UTF8String]);
    NSDictionary *res = bCallBackend([NSDictionary dictionaryWithObjectsAndKeys:
        @"pick_element", @"op", currentAppPath, @"path", pickReplyPath, @"reply_file", nil]);
    if (!bBool(res, @"ok")) {
        [statusLabel setStringValue:bStr(res, @"error")];
        return;
    }
    [statusLabel setStringValue:@"Click any control or card in your running app to target it here…"];
    [pickPollTimer invalidate];
    pickDeadline = LMMotionNow() + 60.0;
    pickPollTimer = [NSTimer scheduledTimerWithTimeInterval:0.25
                                                     target:self
                                                   selector:@selector(pollPickElement:)
                                                   userInfo:nil
                                                    repeats:YES];
}

- (void)pollPickElement:(NSTimer *)timer {
    (void)timer;
    if (![pickReplyPath length] || LMMotionNow() > pickDeadline) {
        [pickPollTimer invalidate]; pickPollTimer = nil;
        return;
    }
    if ([[NSFileManager defaultManager] fileExistsAtPath:pickReplyPath]) {
        [pickPollTimer invalidate]; pickPollTimer = nil;
        NSString *p = [[pickReplyPath retain] autorelease];
        [self applyPickedElementFile:p];
    }
}

- (void)applyPickedElementFile:(NSString *)path {
    NSData *d = [NSData dataWithContentsOfFile:path];
    unlink([path UTF8String]);
    if (!d) return;
    id obj = [NSJSONSerialization JSONObjectWithData:d options:0 error:NULL];
    if (![obj isKindOfClass:[NSDictionary class]]) return;
    NSDictionary *info = (NSDictionary *)obj;
    NSString *appPath = bStr(info, @"app_path");
    NSString *nid = bStr(info, @"node_id");
    NSString *ntype = bStr(info, @"type");
    NSString *lbl = bStr(info, @"label");
    if ([appPath length] && ![appPath isEqualToString:currentAppPath]) {
        [self refreshAppsCatalogAndSelect:appPath];
    }
    if ([nid length]) {
        [selectedNodeID release]; selectedNodeID = [nid copy];
        [self syncInspectorOutline];
        NSString *draft = [NSString stringWithFormat:@"Change the \"%@\" %@ (id: %@): ",
            [lbl length] ? lbl : nid, [ntype length] ? ntype : @"control", nid];
        [self switchToMode:0];
        [promptView setString:draft];
        [promptView setSelectedRange:NSMakeRange([draft length], 0)];
        [promptView setNeedsDisplay:YES];
        [window makeKeyAndOrderFront:nil];
        [NSApp activateIgnoringOtherApps:YES];
        [window makeFirstResponder:promptView];
        [statusLabel setStringValue:[NSString stringWithFormat:@"Targeted “%@” — describe your change and press Update.", [lbl length] ? lbl : nid]];
    }
}

- (void)syncActionButtons {
    BOOL hasApp = ([currentAppPath length] > 0);
    [runBtn setEnabled:hasApp && !buildingPrompt];
    [pickBtn setEnabled:hasApp && !buildingPrompt];
    [shareBtn setEnabled:hasApp && !buildingPrompt];
    [filesBtn setEnabled:hasApp];
    [pinDockBtn setEnabled:hasApp && !buildingPrompt];
    [appIconChoice setEnabled:hasApp && !buildingPrompt];
    [appAccentChoice setEnabled:hasApp && !buildingPrompt];
    [sendPromptBtn setEnabled:!buildingPrompt];
    [providerChoice setEnabled:!buildingPrompt && [providersCatalog count] > 0];
    [modelChoice setEnabled:!buildingPrompt && [providersCatalog count] > 0];
    [effortChoice setEnabled:!buildingPrompt && [currentEffortIDs count] > 0];
    [sendPromptBtn setTitle:hasApp ? @"Update" : @"Build"];
}

- (void)pollAIProgress:(NSTimer *)timer {
    (void)timer;
    if (!buildingPrompt || ![aiProgressPath length]) return;
    NSData *data = [NSData dataWithContentsOfFile:aiProgressPath];
    if (!data) return;
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if ([obj isKindOfClass:[NSDictionary class]]) {
        NSDictionary *dict = (NSDictionary *)obj;
        [feedView->telemetry release];
        feedView->telemetry = [dict retain];
        NSString *hl = bStr(dict, @"headline");
        if ([hl length]) [statusLabel setStringValue:hl];
        bUpdateTheatreProgress(feedView->theatreProgress, dict);
        [feedView setNeedsDisplay:YES];
    }
}

- (void)sendAIPrompt:(id)sender {
    (void)sender;
    NSString *prompt = [[[promptView textStorage] string] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![prompt length] || buildingPrompt) return;
    buildingPrompt = YES;
    [aiSpinner setWorking:YES];
    [aiSpinner setHidden:NO];
    [self syncActionButtons];

    LMStudioTurn *ut = [[LMStudioTurn new] autorelease];
    ut->kind = [@"user" copy];
    ut->text = [prompt copy];
    [feedView->turns addObject:ut];
    feedView->showHero = NO;
    feedView->isSynthesizing = YES;
    feedView->synthStartAt = LMMotionNow();
    [feedView->promptKeywords release];
    feedView->promptKeywords = [bExtractPromptKeywords(prompt) retain];
    [feedView->telemetry release];
    feedView->telemetry = [[NSDictionary dictionaryWithObjectsAndKeys:
        @"thinking", @"stage",
        [NSNumber numberWithInteger:0], @"stage_index",
        @"Mapping out your app architecture…", @"headline",
        nil] retain];
    [feedView->synthAgentLabel release];
    feedView->synthAgentLabel = [[self activeAuthorDisplayStamp] copy];
    [feedView->synthPromptTitle release];
    feedView->synthPromptTitle = [([currentAppPath length] ? [NSString stringWithFormat:@"Upgrading %@", [currentAppPath lastPathComponent]] : @"Crafting your new app…") copy];
    [feedView syncAnimationState];
    [self relayoutFeedKeepingBottom:YES];

    [lastSentPrompt release];
    lastSentPrompt = [prompt copy];
    [preTurnManifestText release];
    preTurnManifestText = [currentManifestText copy];
    [preTurnAppPy release];
    preTurnAppPy = [currentAppPy copy];
    [promptView setString:@""];
    [promptView setNeedsDisplay:YES];

    const char *runEnv = getenv("LUMEN_RUN");
    if (!runEnv || !*runEnv) runEnv = getenv("XDG_RUNTIME_DIR");
    NSString *baseDir = (runEnv && *runEnv) ? [NSString stringWithUTF8String:runEnv] : @"/tmp";
    [aiProgressPath release];
    aiProgressPath = [[baseDir stringByAppendingPathComponent:
        [NSString stringWithFormat:@"lumen-builder-progress-%d.json", getpid()]] copy];
    unlink([aiProgressPath UTF8String]);
    [aiProgressTimer invalidate];
    aiProgressTimer = [NSTimer scheduledTimerWithTimeInterval:0.18
                                                       target:self
                                                     selector:@selector(pollAIProgress:)
                                                     userInfo:nil
                                                      repeats:YES];

    NSMutableDictionary *req = [NSMutableDictionary dictionary];
    [req setObject:aiProgressPath forKey:@"progress_file"];
    NSString *akey = [self activeAuthorKey];
    if ([akey length]) [req setObject:akey forKey:@"author_key"];
    if ([selectedEffortID length]) [req setObject:selectedEffortID forKey:@"effort"];
    if (![currentAppPath length]) {
        [statusLabel setStringValue:@"Building your new app in ~/Apps…"];
        [req setObject:@"ai_create" forKey:@"op"];
        [req setObject:prompt forKey:@"prompt"];
    } else {
        [statusLabel setStringValue:@"Synthesizing app upgrade…"];
        [self pushUndoSnapshot];
        [req setObject:@"ai_turn" forKey:@"op"];
        [req setObject:currentAppPath forKey:@"path"];
        [req setObject:prompt forKey:@"prompt"];
        if (pendingFixError) {
            [req setObject:pendingFixError forKey:@"error_context"];
            [pendingFixError release]; pendingFixError = nil;
        }
    }
    [NSThread detachNewThreadSelector:@selector(aiTurnThread:) toTarget:self withObject:req];
}

- (void)aiTurnThread:(NSDictionary *)req {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSDictionary *res = bCallBackend(req);
    [self performSelectorOnMainThread:@selector(finishAITurn:) withObject:res waitUntilDone:NO];
    [pool drain];
}

- (void)finishAITurn:(NSDictionary *)res {
    NSTimeInterval took = MAX(0.0, LMMotionNow() - feedView->synthStartAt);
    buildingPrompt = NO;
    feedView->isSynthesizing = NO;
    [aiProgressTimer invalidate]; aiProgressTimer = nil;
    if ([aiProgressPath length]) {
        unlink([aiProgressPath UTF8String]);
        [aiProgressPath release]; aiProgressPath = nil;
    }
    [aiSpinner setWorking:NO];
    [aiSpinner setHidden:YES];
    [self syncActionButtons];

    if (!bBool(res, @"ok")) {
        BOOL isInfo = bBool(res, @"info");
        LMStudioTurn *et = [[LMStudioTurn new] autorelease];
        et->kind = [isInfo ? @"info" : @"error" copy];
        et->infoTitle = [bStr(res, @"info_title") copy];
        et->agent = [bStr(res, @"agent") copy];
        et->text = [bStr(res, @"error") copy];
        et->detail = [bStr(res, @"detail") copy];
        [feedView->turns addObject:et];
        if (!isInfo && ![[[promptView textStorage] string] length] && [lastSentPrompt length]) {
            [promptView setString:lastSentPrompt];
            [promptView setNeedsDisplay:YES];
        }
        [feedView syncAnimationState];
        [self relayoutFeedKeepingBottom:YES];
        [statusLabel setStringValue:isInfo ? @"App unchanged — see note above." : bStr(res, @"error")];
        return;
    }

    if (!bBool(res, @"created") && [preTurnManifestText length] && [preTurnAppPy length]) {
        [undoStack addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            preTurnManifestText, @"manifest_text",
            preTurnAppPy, @"app_py", nil]];
        if ([undoStack count] > 20) [undoStack removeObjectAtIndex:0];
        [redoStack removeAllObjects];
        [undoBtn setEnabled:YES];
        [redoBtn setEnabled:NO];
    }
    NSDictionary *art = bDict(res, @"artifact");
    NSString *newPath = bBool(res, @"created") ? bStr(res, @"path") : currentAppPath;
    if ([newPath length]) {
        [currentAppPath release]; currentAppPath = [newPath copy];
    }
    NSString *iconName = bStr(art, @"icon");
    if ([iconName length]) {
        [currentAppIcon release]; currentAppIcon = [iconName copy];
    }
    NSString *accName = bStr(res, @"accent");
    if ([accName length]) {
        [currentAppAccent release]; currentAppAccent = [accName copy];
    }
    currentAppPinned = bBool(res, @"pinned");
    [currentManifestText release]; currentManifestText = [bStr(res, @"manifest_text") copy];
    [currentAppPy release]; currentAppPy = [bStr(res, @"app_py") copy];
    [outlineNodes release]; outlineNodes = [bArr(res, @"outline") retain];
    if ([currentAppPath length]) {
        [window setTitle:[NSString stringWithFormat:@"%@ — App Builder", [currentAppPath lastPathComponent]]];
    }
    [self syncIdentityControls];
    [self syncInspectorOutline];
    [self syncCodeView];
    [self updateDiagnosticsFromValidation:[res objectForKey:@"validation"]];

    BOOL ranLive = bBool(res, @"reloaded");
    if (bBool(res, @"created") && autoRunAfterBuild && [currentAppPath length]) {
        NSDictionary *runRes = bCallBackend([NSDictionary dictionaryWithObjectsAndKeys:
            @"run", @"op", currentAppPath, @"path", nil]);
        ranLive = bBool(runRes, @"ok");
    }

    LMStudioTurn *at = [[LMStudioTurn new] autorelease];
    at->kind = [@"artifact" copy];
    at->agent = [bStr(res, @"agent") copy];
    at->appName = [([bStr(art, @"name") length] ? bStr(art, @"name") : [currentAppPath lastPathComponent]) copy];
    at->appIcon = [(currentAppIcon ?: @"box") copy];
    at->appAccent = [(currentAppAccent ?: @"default") copy];
    at->pinned = currentAppPinned;
    at->appPath = [currentAppPath copy];
    at->text = [bStr(res, @"summary") copy];
    at->note = [bStr(res, @"note") copy];
    at->elapsed = [bFormatClock(took) copy];
    at->repaired = bBool(res, @"repaired");
    at->runningLive = ranLive;
    at->unifiedDiff = [bStr(art, @"unified_diff") copy];
    at->artifact = [art retain];
    [feedView->turns addObject:at];

    feedView->celebrationStart = LMMotionNow();
    feedView->celebrationUntil = feedView->celebrationStart + 0.90;
    [feedView syncAnimationState];

    if (bBool(res, @"created")) {
        NSDictionary *listRes = bCallBackend([NSDictionary dictionaryWithObject:@"list" forKey:@"op"]);
        [apps setArray:bArr(listRes, @"apps")];
        [appsList setRows:[self sidebarRows] selected:currentAppPath];
        [self syncActionButtons];
        [statusLabel setStringValue:ranLive
            ? [NSString stringWithFormat:@"Created %@ — running live beside App Builder!", [currentAppPath lastPathComponent]]
            : [NSString stringWithFormat:@"Created %@ in ~/Apps/. Press Run (Ctrl+R) to open it.", [currentAppPath lastPathComponent]]];
    } else {
        [statusLabel setStringValue:bBool(res, @"reloaded")
            ? @"Updated and auto-refreshed live window!"
            : @"Updated in ~/Apps/ — press Run (Ctrl+R) to open it."];
    }
    [self relayoutFeedKeepingBottom:YES];
}

- (void)shareCurrentApp:(id)sender {
    (void)sender;
    if (![currentAppPath length]) return;
    NSSavePanel *panel = [NSSavePanel savePanel];
    [panel setTitle:@"Share App"];
    [panel setAllowedFileTypes:[NSArray arrayWithObject:@"lumenapp"]];
    [panel setNameFieldStringValue:[NSString stringWithFormat:@"%@.lumenapp", [currentAppPath lastPathComponent]]];
    if ([panel runModal] != NSOKButton) return;
    NSString *dest = [[panel URL] path];
    NSDictionary *res = bCallBackend([NSDictionary dictionaryWithObjectsAndKeys:
        @"export", @"op", currentAppPath, @"path", dest, @"dest", nil]);
    [statusLabel setStringValue:bBool(res, @"ok")
        ? [NSString stringWithFormat:@"Exported %@ (personal data stripped)", [dest lastPathComponent]]
        : bStr(res, @"error")];
}

- (void)importBundlePrompt:(id)sender {
    (void)sender;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setTitle:@"Import App Bundle"];
    [panel setAllowedFileTypes:[NSArray arrayWithObject:@"lumenapp"]];
    if ([panel runModal] != NSOKButton) return;
    [self presentBundleReview:[[panel URL] path]];
}

- (void)presentBundleReview:(NSString *)bundlePath {
    NSDictionary *info = bCallBackend([NSDictionary dictionaryWithObjectsAndKeys:
        @"inspect_bundle", @"op", bundlePath, @"bundle", nil]);
    if (!bBool(info, @"ok")) {
        [statusLabel setStringValue:bStr(info, @"error")];
        return;
    }
    [pendingBundlePath release]; pendingBundlePath = [bundlePath copy];
    NSDictionary *caps = [info objectForKey:@"capabilities"];
    NSMutableArray *notes = [NSMutableArray array];
    if (bBool(caps, @"uses_database")) [notes addObject:@"Local SQLite database inside its own folder"];
    if (bBool(caps, @"uses_files")) [notes addObject:@"Open/Save files you choose"];
    if (bBool(caps, @"uses_microphone")) [notes addObject:@"Microphone recording (only when you press Record)"];
    if (bBool(caps, @"uses_reminders")) [notes addObject:@"Background reminders while closed (off unless you allow it)"];
    if (bBool(caps, @"uses_network")) [notes addObject:@"Network access (off unless you allow it)"];
    if (bBool(caps, @"supports_companion")) [notes addObject:@"Wi-Fi Companion layout (off until you choose Share on Wi-Fi…; starts View only)"];
    if (![notes count]) [notes addObject:@"Runs offline in its own folder"];
    NSString *desc = [NSString stringWithFormat:@"%@\n\nCapabilities:\n• %@",
        bStr(info, @"description"), [notes componentsJoinedByString:@"\n• "]];
    LMReview *sheet = [LMReview presentIn:window
                                   header:LMSizeHeader
                                    title:[NSString stringWithFormat:@"Add “%@” to My Apps?", bStr(info, @"name")]
                              explanation:desc
                                  confirm:@"Add to My Apps"
                                   target:self
                                   action:@selector(bundleReviewDone:)];
    [sheet setConstructive:YES];
    if (bBool(caps, @"uses_reminders")) {
        [sheet offerOption:@"Allow background reminders while closed"];
    }
}

- (void)bundleReviewDone:(LMReview *)sheet {
    if (![sheet confirmed] || ![pendingBundlePath length]) return;
    BOOL allowReminders = [sheet optionChecked];
    NSDictionary *res = bCallBackend([NSDictionary dictionaryWithObjectsAndKeys:
        @"install_bundle", @"op", pendingBundlePath, @"bundle",
        [NSNumber numberWithBool:NO], @"allow_network",
        [NSNumber numberWithBool:allowReminders], @"allow_reminders", nil]);
    [pendingBundlePath release]; pendingBundlePath = nil;
    if (!bBool(res, @"ok")) {
        [statusLabel setStringValue:bStr(res, @"error")];
        return;
    }
    [self refreshAppsCatalogAndSelect:bStr(res, @"path")];
    [self runCurrentApp:nil];
}

- (void)showInFiles:(id)sender {
    (void)sender;
    if (![currentAppPath length]) return;
    [NSTask launchedTaskWithLaunchPath:@"/usr/bin/xdg-open" arguments:[NSArray arrayWithObject:currentAppPath]];
}

- (void)layoutAll {
    NSRect b = [contentHost bounds];
    CGFloat W = NSWidth(b), H = NSHeight(b);
    CGFloat topH = LMHeaderClass() ? (CGFloat)LMSizeHeader : 0.0;
    CGFloat sbW = 224.0;
    [newIdeaBtn setFrame:NSMakeRect(12, topH + 12, sbW - 24, 34)];
    [newAppBtn setFrame:NSMakeRect(12, topH + 52, sbW - 24, 30)];
    [appsList setFrame:NSMakeRect(12, topH + 92, sbW - 24, MAX(100, H - topH - 144))];
    [filesBtn setFrame:NSMakeRect(12, H - 44, sbW - 24, 32)];

    CGFloat dx = sbW + 16, dw = MAX(320, W - dx - 16);
    [modeSegments setFrame:NSMakeRect(dx, topH + 12, 244, 32)];
    [undoBtn setFrame:NSMakeRect(dx + 254, topH + 12, 32, 32)];
    [redoBtn setFrame:NSMakeRect(dx + 290, topH + 12, 32, 32)];
    [pickBtn setFrame:NSMakeRect(W - 392, topH + 12, 128, 32)];
    [shareBtn setFrame:NSMakeRect(W - 256, topH + 12, 124, 32)];
    [runBtn setFrame:NSMakeRect(W - 124, topH + 12, 108, 32)];
    [statusLabel setFrame:NSMakeRect(dx, H - 26, dw, 18)];

    NSRect body = NSMakeRect(dx, topH + 54, dw, MAX(220, H - topH - 86));
    [buildPane setFrame:body];
    [buildPane setHidden:(activeMode != 0)];
    [inspectorPane setFrame:body];
    [inspectorPane setHidden:(activeMode != 1)];
    [codePane setFrame:body];
    [codePane setHidden:(activeMode != 2)];

    CGFloat bw = NSWidth(body), bh = NSHeight(body);
    CGFloat dockH = budgetBarVisible ? 156.0 : 122.0;
    CGFloat feedH = MAX(120, bh - dockH - 10);
    [feedScroll setFrame:NSMakeRect(0, 0, bw, feedH)];
    [feedView layoutFeedForWidth:MAX(280.0, [feedScroll contentSize].width)];

    [composerDock setFrame:NSMakeRect(0, feedH + 10, bw, dockH)];
    NSScrollView *promptScroll = [promptView enclosingScrollView];
    CGFloat sendW = 104.0;
    CGFloat promptW = MAX(140.0, bw - sendW - 36.0);
    [promptScroll setFrame:NSMakeRect(12, 10, promptW, 64.0)];
    [promptView setFrame:NSMakeRect(0, 0, MAX(120.0, promptW - 18.0), 64.0)];
    [[promptView textContainer] setContainerSize:NSMakeSize(MAX(116.0, promptW - 22.0), 1e7)];
    [sendPromptBtn setFrame:NSMakeRect(bw - sendW - 12.0, 22.0, sendW, 40.0)];
    [aiSpinner setFrame:NSMakeRect(bw - sendW - 38.0, 32.0, 20.0, 20.0)];

    // 3-Tier Agent -> Model -> Thinking selector strip
    CGFloat barY = 84.0;
    if (![connectAIBtn isHidden]) {
        [connectAIBtn setFrame:NSMakeRect(12, barY, 196.0, 28.0)];
    } else {
        CGFloat cx = 12.0;
        CGFloat avail = bw - 24.0;
        BOOL hasEffort = ![effortChoice isHidden];
        CGFloat pW = MIN(184.0, MAX(126.0, floor(avail * 0.28)));
        CGFloat eW = hasEffort ? 96.0 : 0.0;
        CGFloat labelsW = 42.0 + 44.0 + (hasEffort ? 60.0 : 0.0);
        CGFloat mW = MAX(130.0, MIN(280.0, avail - pW - eW - labelsW - (hasEffort ? 28.0 : 14.0)));

        [agentLbl setFrame:NSMakeRect(cx, barY + 5, 42, 18)]; cx += 42.0;
        [providerChoice setFrame:NSMakeRect(cx, barY, pW, 28)]; cx += pW + 12.0;
        [modelLbl setFrame:NSMakeRect(cx, barY + 5, 44, 18)]; cx += 44.0;
        [modelChoice setFrame:NSMakeRect(cx, barY, mW, 28)]; cx += mW + 12.0;
        if (hasEffort) {
            [effortLbl setFrame:NSMakeRect(cx, barY + 5, 60, 18)]; cx += 60.0;
            [effortChoice setFrame:NSMakeRect(cx, barY, eW, 28)];
        }
    }

    if (budgetBarVisible) {
        CGFloat rowY = 120.0;
        CGFloat meterW = 72.0;
        CGFloat btnW = [budgetSwitchBtn isHidden] ? 0.0 : 148.0;
        [budgetMeter setFrame:NSMakeRect(12.0, rowY + 10.0, meterW, LMSizeMeterTrack)];
        CGFloat lblX = 12.0 + meterW + 10.0;
        CGFloat lblW = MAX(80.0, bw - lblX - (btnW > 0 ? btnW + 20.0 : 12.0));
        [budgetLabel setFrame:NSMakeRect(lblX, rowY + 4.0, lblW, 18.0)];
        if (btnW > 0) {
            [budgetSwitchBtn setFrame:NSMakeRect(bw - btnW - 12.0, rowY, btnW, 26.0)];
        }
    }

    // App Identity strip at top of Inspector
    [identityLabel setFrame:NSMakeRect(0, 8, 92, 20)];
    [appIconChoice setFrame:NSMakeRect(96, 2, 130, 30)];
    [appAccentChoice setFrame:NSMakeRect(236, 2, 120, 30)];
    [pinDockBtn setFrame:NSMakeRect(368, 2, 148, 30)];

    CGFloat inspTop = 44.0;
    CGFloat inspH = MAX(160, bh - inspTop);
    CGFloat outW = MIN(260, floor(bw * 0.38));
    [outlineList setFrame:NSMakeRect(0, inspTop, outW, inspH)];
    CGFloat fx = outW + 16, fw = MAX(200, bw - fx);
    [propForm setFrame:NSMakeRect(fx, inspTop, fw, 240)];
    [roleChoice setFrame:NSMakeRect(fx, inspTop + 250, 150, 32)];
    [iconChoice setFrame:NSMakeRect(fx + 162, inspTop + 250, 150, 32)];
    [destructiveSwitch setFrame:NSMakeRect(fx, inspTop + 294, 180, 28)];
    [applyNodeBtn setFrame:NSMakeRect(fx, inspTop + 334, 148, 34)];

    [fileSegments setFrame:NSMakeRect(0, 0, 200, 32)];
    [saveCodeBtn setFrame:NSMakeRect(bw - 130, 0, 130, 32)];
    NSScrollView *codeScrollView = [codeView enclosingScrollView];
    CGFloat codeH = MAX(120, bh - 160);
    [codeScrollView setFrame:NSMakeRect(0, 42, bw, codeH)];
    [codeView setFrame:NSMakeRect(0, 0, MAX(120, bw - 20), codeH)];
    [[codeView textContainer] setContainerSize:NSMakeSize(MAX(100, bw - 24), 1e7)];
    [diagList setFrame:NSMakeRect(0, bh - 108, bw, 108)];
}

- (void)windowDidResize:(NSNotification *)note { (void)note; [self layoutAll]; }

- (void)windowWillClose:(NSNotification *)note {
    (void)note;
    [aiProgressTimer invalidate];
    aiProgressTimer = nil;
    [pickPollTimer invalidate];
    pickPollTimer = nil;
    [feedView stopAnimTimer];
}

- (BOOL)application:(NSApplication *)app openFile:(NSString *)filename {
    (void)app;
    if (!window) return YES;
    if ([[[filename pathExtension] lowercaseString] isEqualToString:@"lumenapp"]) {
        [self presentBundleReview:filename];
    } else if ([filename length]) {
        [self refreshAppsCatalogAndSelect:filename];
    }
    [window makeKeyAndOrderFront:nil];
    return YES;
}

- (void)installMainMenu {
    // Match processName initially so GNUstep never prepends a duplicate empty application menu.
    NSString *procName = [[NSProcessInfo processInfo] processName];
    NSMenu *bar = [[[NSMenu alloc] initWithTitle:procName] autorelease];

    NSMenu *appMenu = LMSubmenu(bar, procName);
    NSMenuItem *newIdeaItem = [appMenu addItemWithTitle:@"New App Idea" action:@selector(startNewIdea:) keyEquivalent:@"N"];
    [newIdeaItem setKeyEquivalentModifierMask:NSCommandKeyMask | NSShiftKeyMask];
    [newIdeaItem setTarget:self];
    [[appMenu addItemWithTitle:@"New from Template…" action:@selector(showNewAppSheet:) keyEquivalent:@"n"] setTarget:self];
    [appMenu addItem:[NSMenuItem separatorItem]];
    [[appMenu addItemWithTitle:@"AI Models & Settings…" action:@selector(openAISettings:) keyEquivalent:@","] setTarget:self];
    [appMenu addItem:[NSMenuItem separatorItem]];
    [[appMenu addItemWithTitle:@"Quit App Builder" action:@selector(terminate:) keyEquivalent:@"q"] setTarget:NSApp];

    NSMenu *editMenu = LMSubmenu(bar, @"Edit");
    [editMenu addItemWithTitle:@"Undo" action:@selector(undo:) keyEquivalent:@"z"];
    [editMenu addItemWithTitle:@"Redo" action:@selector(redo:) keyEquivalent:@"Z"];
    [editMenu addItem:[NSMenuItem separatorItem]];
    [editMenu addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
    [editMenu addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
    [editMenu addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
    [editMenu addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];

    NSMenu *appsMenu = LMSubmenu(bar, @"Apps");
    [[appsMenu addItemWithTitle:@"Run / Reload" action:@selector(runCurrentApp:) keyEquivalent:@"r"] setTarget:self];
    NSMenuItem *previewItem = [appsMenu addItemWithTitle:@"Preview with Fresh Sample Data" action:@selector(previewFreshSampleData:) keyEquivalent:@"R"];
    [previewItem setKeyEquivalentModifierMask:NSCommandKeyMask | NSShiftKeyMask];
    [previewItem setTarget:self];
    NSMenuItem *pickMenuItem = [appsMenu addItemWithTitle:@"Pick Element in Running App…" action:@selector(pickElementClicked:) keyEquivalent:@"P"];
    [pickMenuItem setKeyEquivalentModifierMask:NSCommandKeyMask | NSShiftKeyMask];
    [pickMenuItem setTarget:self];
    autoRunMenuItem = [appsMenu addItemWithTitle:@"Auto-Open New Apps" action:@selector(toggleAutoRun:) keyEquivalent:@""];
    [autoRunMenuItem setTarget:self];
    [autoRunMenuItem setState:autoRunAfterBuild ? NSOnState : NSOffState];
    [appsMenu addItem:[NSMenuItem separatorItem]];
    [[appsMenu addItemWithTitle:@"Pin / Unpin on Dock" action:@selector(togglePinDock:) keyEquivalent:@""] setTarget:self];
    [[appsMenu addItemWithTitle:@"Export App File…" action:@selector(shareCurrentApp:) keyEquivalent:@"e"] setTarget:self];
    [[appsMenu addItemWithTitle:@"Import App Bundle…" action:@selector(importBundlePrompt:) keyEquivalent:@"i"] setTarget:self];
    [[appsMenu addItemWithTitle:@"Show in Files" action:@selector(showInFiles:) keyEquivalent:@""] setTarget:self];

    NSMenu *winMenu = LMSubmenu(bar, @"Window");
    [winMenu addItemWithTitle:@"Minimize" action:@selector(performMiniaturize:) keyEquivalent:@"m"];
    [winMenu addItemWithTitle:@"Close Window" action:@selector(performClose:) keyEquivalent:@"w"];

    [NSApp setMainMenu:bar];
    [[[NSApp mainMenu] itemAtIndex:0] setTitle:@"App Builder"];
    [NSApp setWindowsMenu:winMenu];
}

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    (void)note;
    [[LMLifetime shared] handleTerminationOnMainThread];
    [self installMainMenu];

    CGFloat topH = LMHeaderClass() ? (CGFloat)LMSizeHeader : 0.0;
    NSRect frame = NSMakeRect(0, 0, 1080, 680 + topH);
    window = [[LMDocumentWindow alloc] initWithContentRect:frame
        styleMask:NSTitledWindowMask | NSClosableWindowMask | NSMiniaturizableWindowMask | NSResizableWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    [window setTitle:@"App Builder"];
    [window setAcceptsMouseMovedEvents:YES];
    [window setDelegate:self];
    [window setContentMinSize:NSMakeSize(780, 560 + topH)];
    [[LMLifetime shared] openWindow:window];

    contentHost = [[[LMBuilderFlipped alloc] initWithFrame:frame] autorelease];
    [window setContentView:contentHost];
    if (LMHeaderClass()) [LMHeaderClass() attachTo:contentHost title:@"App Builder"];

    newIdeaBtn = bMakeButton(@"New Idea", @"Start a brand-new AI app idea", self, @selector(startNewIdea:), NSZeroRect);
    [newIdeaBtn setIcon:LMIconStar];
    [newIdeaBtn setTonal:YES];
    [contentHost addSubview:newIdeaBtn];

    newAppBtn = bMakeButton(@"Templates…", @"Create from an offline starter template", self, @selector(showNewAppSheet:), NSZeroRect);
    [newAppBtn setIcon:LMIconPlus];
    [newAppBtn setOutlined:YES];
    [contentHost addSubview:newAppBtn];

    appsList = [[[LMBuilderList alloc] initWithFrame:NSZeroRect] autorelease];
    [appsList setTracksHoveredRow:YES];
    [appsList setShowIcons:YES];
    [appsList setOwner:self];
    [appsList setSelectSel:@selector(selectAppRow:)];
    [appsList setListTitle:@"My Apps"];
    [contentHost addSubview:appsList];

    filesBtn = bMakeButton(@"Show in Files", @"Open app folder in Files", self, @selector(showInFiles:), NSZeroRect);
    [filesBtn setIcon:LMIconFolder];
    [filesBtn setOutlined:YES];
    [contentHost addSubview:filesBtn];

    modeSegments = [[[LMSegments alloc] initWithFrame:NSZeroRect
                                               labels:[NSArray arrayWithObjects:@"Build", @"Inspector", @"Code", nil]
                                               target:self
                                               action:@selector(modeChanged:)] autorelease];
    [modeSegments setEqualWidths:NO];
    [contentHost addSubview:modeSegments];

    undoBtn = bMakeButton(@"", @"Undo revision", self, @selector(undoRevision:), NSZeroRect);
    [undoBtn setIcon:LMIconUndo]; [undoBtn setEnabled:NO];
    [contentHost addSubview:undoBtn];
    redoBtn = bMakeButton(@"", @"Redo revision", self, @selector(redoRevision:), NSZeroRect);
    [redoBtn setIcon:LMIconRedo]; [redoBtn setEnabled:NO];
    [contentHost addSubview:redoBtn];
    pickBtn = bMakeButton(@"Pick Element", @"Click any control in your running app to target it for an edit", self, @selector(pickElementClicked:), NSZeroRect);
    [pickBtn setIcon:LMIconSearch]; [pickBtn setOutlined:YES];
    [contentHost addSubview:pickBtn];
    shareBtn = bMakeButton(@"Export App…", @"Export .lumenapp without personal data", self, @selector(shareCurrentApp:), NSZeroRect);
    [shareBtn setIcon:LMIconSend]; [shareBtn setOutlined:YES];
    [contentHost addSubview:shareBtn];
    runBtn = bMakeButton(@"Run", @"Run or hot-reload app", self, @selector(runCurrentApp:), NSZeroRect);
    [runBtn setIcon:LMIconPlay]; [runBtn setPrimary:YES];
    [contentHost addSubview:runBtn];

    statusLabel = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
    [statusLabel setEditable:NO]; [statusLabel setBezeled:NO]; [statusLabel setDrawsBackground:NO];
    [statusLabel setFont:LMFontWeight(12, 400)];
    [statusLabel setTextColor:LMRawColor(LMPaletteCurrent().muted)];
    [contentHost addSubview:statusLabel];

    // Build Pane (Flagship Stage + Composer Dock)
    buildPane = [[[LMBuilderFlipped alloc] initWithFrame:NSZeroRect] autorelease];
    feedScroll = [[[LMScrollView alloc] initWithFrame:NSZeroRect] autorelease];
    [feedScroll setHasVerticalScroller:YES];
    [feedScroll setHasHorizontalScroller:NO];
    [feedScroll setAutohidesScrollers:YES];
    [feedScroll setBorderType:NSNoBorder];
    [feedScroll setDrawsBackground:NO];
    feedView = [[[LMStudioFeedView alloc] initWithFrame:NSMakeRect(0, 0, 720, 420)] autorelease];
    feedView->controller = self;
    [feedScroll setDocumentView:feedView];
    [buildPane addSubview:feedScroll];

    LMPalette pal = LMPaletteCurrent();
    composerDock = [[[LMBuilderPlate alloc] initWithFrame:NSZeroRect] autorelease];
    NSScrollView *psv = [[[NSScrollView alloc] initWithFrame:NSZeroRect] autorelease];
    [psv setHasVerticalScroller:YES];
    [psv setAutohidesScrollers:YES];
    [psv setBorderType:NSBezelBorder];
    promptView = [[[LMBuilderPromptView alloc] initWithFrame:NSZeroRect] autorelease];
    [promptView setDelegate:self];
    [promptView setPromptOwner:self];
    [promptView setSendSel:@selector(sendAIPrompt:)];
    [promptView setPlaceholder:@"Describe an app to build, or ask for an upgrade… (Ctrl+Enter)"];
    [promptView setEditable:YES]; [promptView setRichText:NO];
    [promptView setFont:LMFontWeight(13.5, 400)];
    [promptView setDrawsBackground:YES];
    [promptView setBackgroundColor:LMRawColor(pal.canvas)];
    [promptView setTextColor:LMRawColor(pal.ink)];
    [promptView setInsertionPointColor:LMRawColor(pal.ink)];
    [promptView setVerticallyResizable:YES];
    [promptView setHorizontallyResizable:NO];
    [promptView setTextContainerInset:NSMakeSize(10, 8)];
    [[promptView textContainer] setWidthTracksTextView:YES];
    [promptView setAutoresizingMask:NSViewWidthSizable];
    [psv setDocumentView:promptView];
    [composerDock addSubview:psv];

    aiSpinner = [[[LMLoadingIndicator alloc] initWithFrame:NSZeroRect] autorelease];
    [aiSpinner setHidden:YES];
    [composerDock addSubview:aiSpinner];

    sendPromptBtn = bMakeButton(@"Build", @"Build or update app (Ctrl+Enter)", self, @selector(sendAIPrompt:), NSZeroRect);
    [sendPromptBtn setIcon:LMIconStar];
    [sendPromptBtn setPrimary:YES];
    [composerDock addSubview:sendPromptBtn];

    agentLbl = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
    [agentLbl setEditable:NO]; [agentLbl setBezeled:NO]; [agentLbl setDrawsBackground:NO];
    [agentLbl setFont:LMFontWeight(11.5, 500)];
    [agentLbl setTextColor:LMRawColor(pal.muted)];
    [agentLbl setStringValue:@"Agent:"];
    [composerDock addSubview:agentLbl];

    providerChoice = [[[LMChoice alloc] initWithFrame:NSZeroRect pullsDown:NO] autorelease];
    [providerChoice setAutoenablesItems:NO];
    [[providerChoice menu] setAutoenablesItems:NO];
    [providerChoice setTarget:self];
    [providerChoice setAction:@selector(providerChoiceChanged:)];
    [providerChoice setToolTip:@"Choose AI provider"];
    [composerDock addSubview:providerChoice];

    modelLbl = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
    [modelLbl setEditable:NO]; [modelLbl setBezeled:NO]; [modelLbl setDrawsBackground:NO];
    [modelLbl setFont:LMFontWeight(11.5, 500)];
    [modelLbl setTextColor:LMRawColor(pal.muted)];
    [modelLbl setStringValue:@"Model:"];
    [composerDock addSubview:modelLbl];

    modelChoice = [[[LMChoice alloc] initWithFrame:NSZeroRect pullsDown:NO] autorelease];
    [modelChoice setAutoenablesItems:NO];
    [[modelChoice menu] setAutoenablesItems:NO];
    [modelChoice setTarget:self];
    [modelChoice setAction:@selector(modelChoiceChanged:)];
    [modelChoice setToolTip:@"Choose AI model"];
    [composerDock addSubview:modelChoice];

    effortLbl = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
    [effortLbl setEditable:NO]; [effortLbl setBezeled:NO]; [effortLbl setDrawsBackground:NO];
    [effortLbl setFont:LMFontWeight(11.5, 500)];
    [effortLbl setTextColor:LMRawColor(pal.muted)];
    [effortLbl setStringValue:@"Thinking:"];
    [effortLbl setHidden:YES];
    [composerDock addSubview:effortLbl];

    effortChoice = [[[LMChoice alloc] initWithFrame:NSZeroRect pullsDown:NO] autorelease];
    [effortChoice setTarget:self];
    [effortChoice setAction:@selector(effortChoiceChanged:)];
    [effortChoice setToolTip:@"Choose thinking level"];
    [effortChoice setHidden:YES];
    [composerDock addSubview:effortChoice];

    connectAIBtn = bMakeButton(@"Connect AI Models…", @"Open System Settings → Actions & AI", self, @selector(openAISettings:), NSZeroRect);
    [connectAIBtn setTonal:YES];
    [connectAIBtn setIcon:LMIconSliders];
    [connectAIBtn setHidden:YES];
    [composerDock addSubview:connectAIBtn];

    budgetMeter = [[[LMMeter alloc] initWithFrame:NSZeroRect] autorelease];
    [budgetMeter setLeft:100];
    [budgetMeter setHidden:YES];
    [composerDock addSubview:budgetMeter];

    budgetLabel = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
    [budgetLabel setEditable:NO]; [budgetLabel setBezeled:NO]; [budgetLabel setDrawsBackground:NO];
    [budgetLabel setFont:LMFontWeight(11.5, 500)];
    [budgetLabel setTextColor:LMRawColor(pal.muted)];
    [budgetLabel setHidden:YES];
    [composerDock addSubview:budgetLabel];

    budgetSwitchBtn = bMakeButton(@"Switch to Cloud", @"Switch to a connected cloud model for larger apps", self, @selector(switchToSuggestedCloud:), NSZeroRect);
    [budgetSwitchBtn setTonal:YES];
    [budgetSwitchBtn setFont:LMFontWeight(11.5, 600)];
    [budgetSwitchBtn setHidden:YES];
    [composerDock addSubview:budgetSwitchBtn];

    [buildPane addSubview:composerDock];
    [contentHost addSubview:buildPane];

    // Inspector Pane
    inspectorPane = [[[LMBuilderFlipped alloc] initWithFrame:NSZeroRect] autorelease];
    identityLabel = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
    [identityLabel setEditable:NO]; [identityLabel setBezeled:NO]; [identityLabel setDrawsBackground:NO];
    [identityLabel setFont:LMFontWeight(12.5, 600)];
    [identityLabel setTextColor:LMRawColor(pal.muted)];
    [identityLabel setStringValue:@"App Identity:"];
    [inspectorPane addSubview:identityLabel];

    appIconChoice = [[[LMChoice alloc] initWithFrame:NSZeroRect] autorelease];
    [appIconChoice addItemsWithTitles:[NSArray arrayWithObjects:@"box", @"gauge", @"table", @"notes", @"folder", @"camera", @"mic", @"share", @"chart", @"contacts", @"calendar", @"globe", @"code", @"layers", @"check", @"plus", @"search", @"trash", @"edit", @"play", @"settings", @"sparkles", @"mail", nil]];
    [appIconChoice setTarget:self]; [appIconChoice setAction:@selector(appIdentityChanged:)];
    [inspectorPane addSubview:appIconChoice];

    appAccentChoice = [[[LMChoice alloc] initWithFrame:NSZeroRect] autorelease];
    [appAccentChoice addItemsWithTitles:[NSArray arrayWithObjects:@"default", @"cobalt", @"emerald", @"sunset", @"violet", @"rose", @"amber", @"slate", nil]];
    [appAccentChoice setTarget:self]; [appAccentChoice setAction:@selector(appIdentityChanged:)];
    [inspectorPane addSubview:appAccentChoice];

    pinDockBtn = bMakeButton(@"Pin to Dock", @"Pin or unpin this app on your Dock", self, @selector(togglePinDock:), NSZeroRect);
    [pinDockBtn setTonal:YES]; [pinDockBtn setIcon:LMIconStar];
    [inspectorPane addSubview:pinDockBtn];

    outlineList = [[[LMBuilderList alloc] initWithFrame:NSZeroRect] autorelease];
    [outlineList setTracksHoveredRow:YES]; [outlineList setOwner:self];
    [outlineList setSelectSel:@selector(selectOutlineRow:)];
    [outlineList setListTitle:@"Control Outline"];
    [inspectorPane addSubview:outlineList];

    propForm = [[[LMForm alloc] initWithFrame:NSMakeRect(0, 0, 320, 220) title:@"Control Properties" action:@"Apply" resultExample:@"" delegate:self] autorelease];
    [propForm setHosted:YES];
    [propForm addField:@"label" label:@"Label / Title" required:NO value:@"" help:@"" remedy:@"Enter a display label or title."];
    [propForm addField:@"action" label:@"Action Handler" required:NO value:@"" help:@"Matches @app.action in app.py." remedy:@"Enter an @app.action handler name."];
    [propForm addField:@"placeholder" label:@"Placeholder" required:NO value:@"" help:@"" remedy:@"Enter placeholder hint text."];
    [inspectorPane addSubview:propForm];

    roleChoice = [[[LMChoice alloc] initWithFrame:NSZeroRect] autorelease];
    [roleChoice addItemsWithTitles:[NSArray arrayWithObjects:@"primary", @"tonal", @"outlined", @"subtle", nil]];
    [inspectorPane addSubview:roleChoice];

    iconChoice = [[[LMChoice alloc] initWithFrame:NSZeroRect] autorelease];
    [iconChoice addItemsWithTitles:[NSArray arrayWithObjects:@"box", @"gauge", @"table", @"notes", @"folder", @"camera", @"mic", @"share", @"chart", @"contacts", @"calendar", @"globe", @"code", @"layers", @"check", @"plus", @"search", @"trash", @"edit", @"play", @"settings", @"sparkles", @"mail", nil]];
    [inspectorPane addSubview:iconChoice];

    destructiveSwitch = [[[NSButton alloc] initWithFrame:NSZeroRect] autorelease];
    [destructiveSwitch setButtonType:NSSwitchButton];
    [destructiveSwitch setTitle:@"Destructive action"];
    [inspectorPane addSubview:destructiveSwitch];

    applyNodeBtn = bMakeButton(@"Apply Changes", @"Save app.json and reload live window", self, @selector(applyNodeChanges:), NSZeroRect);
    [applyNodeBtn setPrimary:YES];
    [inspectorPane addSubview:applyNodeBtn];
    [contentHost addSubview:inspectorPane];

    // Code Pane
    codePane = [[[LMBuilderFlipped alloc] initWithFrame:NSZeroRect] autorelease];
    fileSegments = [[[LMSegments alloc] initWithFrame:NSZeroRect
                                               labels:[NSArray arrayWithObjects:@"app.json", @"app.py", nil]
                                               target:self
                                               action:@selector(codeFileChanged:)] autorelease];
    [codePane addSubview:fileSegments];
    saveCodeBtn = bMakeButton(@"Save & Reload", @"Validate, save and reload app", self, @selector(saveCodeChanges:), NSZeroRect);
    [saveCodeBtn setPrimary:YES];
    [codePane addSubview:saveCodeBtn];

    NSScrollView *codeScroll = [[[NSScrollView alloc] initWithFrame:NSZeroRect] autorelease];
    [codeScroll setHasVerticalScroller:YES];
    codeView = [[[NSTextView alloc] initWithFrame:NSZeroRect] autorelease];
    [codeView setEditable:YES]; [codeView setRichText:NO];
    [codeView setFont:[NSFont userFixedPitchFontOfSize:13]];
    [codeView setDrawsBackground:YES];
    [codeView setBackgroundColor:LMRawColor(pal.controlBg)];
    [codeView setTextColor:LMRawColor(pal.ink)];
    [codeView setVerticallyResizable:YES];
    [codeView setHorizontallyResizable:NO];
    [codeView setTextContainerInset:NSMakeSize(12, 12)];
    [[codeView textContainer] setWidthTracksTextView:YES];
    [codeView setAutoresizingMask:NSViewWidthSizable];
    [codeScroll setDocumentView:codeView];
    [codePane addSubview:codeScroll];

    diagList = [[[LMBuilderList alloc] initWithFrame:NSZeroRect] autorelease];
    [diagList setOwner:self]; [diagList setSelectSel:@selector(selectDiagnosticRow:)];
    [diagList setListTitle:@"Validation Diagnostics"];
    [codePane addSubview:diagList];
    [contentHost addSubview:codePane];

    [self layoutAll];
    [self syncActionButtons];
    [statusLabel setStringValue:@"Loading ~/Apps…"];

    [window setInitialFirstResponder:(NSView *)promptView];
    [window center];
    [window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    [NSThread detachNewThreadSelector:@selector(startupLoadThread:) toTarget:self withObject:nil];
}

@end

static void __attribute__((constructor)) bConfigureInstalledRuntime(void) {
    const char *cfg = getenv("GNUSTEP_CONFIG_FILE");
    if ((!cfg || !*cfg) && access("/usr/lib/lumenstep/runtime.conf", R_OK) == 0) {
        setenv("GNUSTEP_CONFIG_FILE", "/usr/lib/lumenstep/runtime.conf", 1);
        setenv("LUMEN_INSTALLED", "1", 0);
    }
    const char *inst = getenv("LUMEN_INSTALLED");
    if (inst && *inst) {
        setenv("LUMEN_PERSONAL", "1", 0);
    }
    const char *wl = getenv("WAYLAND_DISPLAY");
    const char *nat = getenv("LUMEN_NATIVE");
    if ((wl && *wl) || (nat && *nat)) {
        setenv("LUMEN_NATIVE", "1", 0);
        setenv("LUMEN_DESKTOP", "1", 0);
    }
}

static NSString *bResolveThemePath(void) {
    NSArray *cands = [NSArray arrayWithObjects:
        @"/usr/lib/lumenstep/work/build/Lumen.theme",
        @"/work/build/Lumen.theme",
        @"/theme/Lumen.theme",
        @"/usr/lib/GNUstep/Themes/Lumen.theme",
        @"/usr/local/lib/GNUstep/Themes/Lumen.theme",
        nil];
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *path in cands) {
        BOOL isDir = NO;
        if ([fm fileExistsAtPath:path isDirectory:&isDir] && isDir) return path;
    }
    return nil;
}

int main(int argc, const char *argv[]) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSString *openPath = nil, *errPath = nil, *pickPath = nil;
    for (int i = 1; i < argc; i++) {
        NSString *arg = [NSString stringWithUTF8String:argv[i]];
        if ([arg isEqualToString:@"--fix"] && i + 2 < argc) {
            openPath = [NSString stringWithUTF8String:argv[++i]];
            errPath = [NSString stringWithUTF8String:argv[++i]];
        } else if ([arg isEqualToString:@"--pick"] && i + 1 < argc) {
            pickPath = [NSString stringWithUTF8String:argv[++i]];
        } else if ([arg hasPrefix:@"-"]) {
            if (([arg hasPrefix:@"-GS"] || [arg hasPrefix:@"-NS"] || [arg hasPrefix:@"-Lumen"]) && i + 1 < argc) {
                i++;
            }
        } else if (!openPath) {
            openPath = arg;
        }
    }
    const char *wl = getenv("WAYLAND_DISPLAY");
    const char *disp = getenv("DISPLAY");
    const char *nat = getenv("LUMEN_NATIVE");
    if ((!wl || !*wl) && (!disp || !*disp)) {
        fprintf(stderr, "lumen-app-builder: No Wayland session found (WAYLAND_DISPLAY is not set). Run inside a LumenStep Wayland session.\n");
        [pool drain];
        return 1;
    }
    [[NSProcessInfo processInfo] setProcessName:@"LumenAppBuilder"];
    NSMutableDictionary *defs = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        @"YES", @"GSSuppressAppIcon",
        @"NSWindows95InterfaceStyle", @"NSInterfaceStyleDefault",
        @"NSWindows95InterfaceStyle", @"NSMenuInterfaceStyle",
        nil];
    if ((wl && *wl) || (nat && *nat) || (!disp || !*disp)) {
        [defs setObject:@"libgnustep-wayland" forKey:@"GSBackend"];
    }
    NSString *themePath = bResolveThemePath();
    if ([themePath length]) {
        [defs setObject:themePath forKey:@"GSTheme"];
    }
    [[NSUserDefaults standardUserDefaults] registerDefaults:defs];
    NSApplication *app = [NSApplication sharedApplication];
    LMAppBuilderController *ctrl = [[LMAppBuilderController alloc] initWithOpenPath:openPath fixError:errPath pickFile:pickPath];
    [app setDelegate:ctrl];
    [app run];
    [ctrl release];
    [pool drain];
    return 0;
}
