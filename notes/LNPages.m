// SPDX-License-Identifier: GPL-2.0-or-later
#import "LNPageGuides.h"
#import "../kit/LumenKit.h"

// Accumulate each tint in one path. Visible guides are never saved as
// objects, so a ruler or lasso cannot accidentally grab the stationery.
static void guide(void *context, LNGuide style, NSRect line, NSString *label) {
    if (label) {
        LMDrawLabel(label,line,LMFont(LMTypeCaptionSize,YES),LMColorMuted());
        return;
    }
    NSBezierPath **paths = context;
    NSBezierPath *path = paths[style];
    if (!path) paths[style] = path = [NSBezierPath bezierPath];
    [path moveToPoint:line.origin];
    [path lineToPoint:NSMakePoint(NSMaxX(line),NSMaxY(line))];
}

static void drawSheet(NSString *paper, NSUInteger page, CGFloat zoom) {
    NSRect sheet = LNPageRect(page);
    [LMRawColor(LMPaletteCurrent().canvas) setFill];
    NSRectFill(sheet);
    [LMColorBorder() setStroke];
    NSBezierPath *edge = [NSBezierPath bezierPathWithRect:sheet];
    [edge setLineWidth:LMStrokeRule/zoom];
    [edge stroke];
    NSBezierPath *paths[LNGuideTitle] = {nil};
    LNPageGuides(paper,page,zoom,paths,guide);
    for (LNGuide style=LNMinorRule; style<LNGuideTitle; ++style) {
        NSBezierPath *path = paths[style];
        if (!path) continue;
        NSColor *ink = style==LNMarginRule ? LMColorAccentText() : LMColorMuted();
        [[ink colorWithAlphaComponent:LNGuideOpacity(style)] setStroke];
        [path setLineWidth:LNGuideWidth(style,zoom)];
        [path setLineCapStyle:NSRoundLineCapStyle];
        [path stroke];
    }
    if (zoom>=.4) {
        CGFloat size = MAX(LMTypeCaptionSize, LMTypeCaptionSize/zoom);
        NSFont *font = LMFont(size,NO);
        NSString *number = LMFormatInteger(page);
        CGFloat w = ceil([font widthOfString:number])+LMSpace1;
        NSRect footer = NSMakeRect(NSMidX(sheet)-w/2,NSMaxY(sheet)-LNPageMargin/2.-size*.7,w,size*1.4);
        LMDrawLabel(number,footer,font,LMColorMuted());
    }
}

void LNDrawNotebook(NSString *paper, NSRect region, CGFloat zoom, NSUInteger pages) {
    if (!(zoom>0) || NSIsEmptyRect(region)) return;
    [LMColorFieldBg() setFill];
    NSRectFill(region);
    if (NSMaxX(region)<0 || NSMinX(region)>LNPageWidth) return;
    // Offer a fresh sheet directly below the last one. It enters page
    // count and export only when written on or explicitly added.
    NSUInteger last = LNPageAtY(NSMaxY(region));
    if (last>pages) last = pages+(![paper isEqual:@"notebook:document"]);
    for (NSUInteger i=LNPageAtY(NSMinY(region)); i<=last; ++i) {
        if (NSIntersectsRect(region,LNPageRect(i))) drawSheet(paper,i,zoom);
    }
}
