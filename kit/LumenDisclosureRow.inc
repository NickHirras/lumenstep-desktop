// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenDisclosureRow.h"
#import "LumenBar.inc"

// Digits keep one width, so a running time does not push the words beside it.
static CGFloat lmRowTextWidth(NSAttributedString *text) {
    CGFloat width = 0;
    NSRange run;
    for (NSUInteger i = 0; i < [text length]; i = NSMaxRange(run)) {
        NSDictionary *attributes = [text attributesAtIndex:i effectiveRange:&run];
        width += LMMeasureTabularString([[text string] substringWithRange:run], attributes).width;
    }
    return ceil(width);
}
static void lmRowTextDraw(NSAttributedString *text, NSRect slot) {
    CGFloat x = NSMinX(slot);
    NSRange run;
    for (NSUInteger i = 0; i < [text length]; i = NSMaxRange(run)) {
        NSDictionary *attributes = [text attributesAtIndex:i effectiveRange:&run];
        NSString *part = [[text string] substringWithRange:run];
        NSSize size = LMMeasureTabularString(part, attributes);
        LMDrawTabularString(part, NSMakePoint(x, floor(NSMidY(slot) - size.height / 2)), attributes);
        x += size.width;
    }
}
static NSAttributedString *lmRowTextCut(NSAttributedString *text, CGFloat width, BOOL start) {
    NSUInteger length = [text length];
    if (!length || ceil([text size].width) <= width) return text;
    NSAttributedString *mark = [[[NSAttributedString alloc] initWithString:@"…"
        attributes:[text attributesAtIndex:start ? 0 : length - 1 effectiveRange:NULL]] autorelease];
    CGFloat room = width - ceil([mark size].width);
    NSUInteger low = 0, high = length, kept = 0;
    while (low < high) {
        NSUInteger middle = low + (high - low + 1) / 2, whole = middle;
        // Half of a composed character is never measured or shown. The typesetter does not return from one.
        if (middle < length) {
            NSRange edge = [[text string] rangeOfComposedCharacterSequenceAtIndex:start ? length - middle : middle];
            if (start && edge.location < length - middle) whole = length - NSMaxRange(edge);
            else if (!start) whole = edge.location;
        }
        NSRange part = start ? NSMakeRange(length - whole, whole) : NSMakeRange(0, whole);
        if (room > 0 && (!whole || [[text attributedSubstringFromRange:part] size].width <= room)) {
            low = middle;
            kept = whole;
        } else high = middle - 1;
    }
    NSMutableAttributedString *cut = [[[text attributedSubstringFromRange:
        start ? NSMakeRange(length - kept, kept) : NSMakeRange(0, kept)] mutableCopy] autorelease];
    if (start) [cut insertAttributedString:mark atIndex:0];
    else [cut appendAttributedString:mark];
    return cut;
}

@implementation LMDisclosureRow
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        rowSymbol = -1;
        textScale = 1;
        cutWidth = -1;
        [self setTitle:@""];
        [self setDrawsSelectedBackground:NO];
    }
    return self;
}
- (void)dealloc {
    [rowLabel release];
    [rowSuffix release];
    [rowTrailing release];
    [cutLabel release];
    [spokenName release];
    [symbolInk release];
    [super dealloc];
}
- (void)setLabel:(NSAttributedString *)label suffix:(NSAttributedString *)suffix trailing:(NSAttributedString *)trailing {
    BOOL same = (rowLabel == label || [rowLabel isEqual:label]) && (rowSuffix == suffix || [rowSuffix isEqual:suffix]) &&
        (rowTrailing == trailing || [rowTrailing isEqual:trailing]);
    if (same) return;
    [rowLabel autorelease]; rowLabel = [label copy];
    [rowSuffix autorelease]; rowSuffix = [suffix copy];
    [rowTrailing autorelease]; rowTrailing = [trailing copy];
    suffixWidth = lmRowTextWidth(rowSuffix);
    trailingWidth = lmRowTextWidth(rowTrailing);
    cutWidth = -1;
    [self setNeedsDisplay:YES];
}
- (void)setSpoken:(NSString *)name help:(NSString *)help {
    if (![spokenName isEqual:name]) { [spokenName release]; spokenName = [name copy]; }
    if (![help isEqual:[self toolTip]] && (help || [self toolTip])) [self setToolTip:help];
}
- (void)setSymbol:(NSInteger)icon ink:(NSColor *)ink {
    if (rowSymbol == icon && (symbolInk == ink || [symbolInk isEqual:ink])) return;
    if (rowSymbol != icon) cutWidth = -1;
    rowSymbol = icon;
    [symbolInk autorelease];
    symbolInk = [ink retain];
    [self setNeedsDisplay:YES];
}
- (void)setExpanded:(BOOL)open {
    if (expanded == open) return;
    expanded = marked = open;  // the shared state turns the chevron
    [self setNeedsDisplay:YES];
}
- (BOOL)isExpanded { return expanded; }
- (void)setShowsChevron:(BOOL)flag {
    if (chevronHidden == !flag) return;
    chevronHidden = !flag;
    [self setNeedsDisplay:YES];
}
- (void)setCutsStart:(BOOL)flag {
    if (cutsStart != flag) cutWidth = -1;
    cutsStart = flag;
}
- (void)setTextScale:(CGFloat)scale {
    if (textScale == scale) return;
    textScale = scale;
    cutWidth = -1;
    [self setNeedsDisplay:YES];
}
- (CGFloat)rowHeight {
    return MAX(LMSizeCompactRow, ceil(LMTypeLabelHeight * textScale) + 2 * (LMSpace1 + LMStrokeFocus));
}
- (CGFloat)symbolSide { return LMSizeIcon * textScale; }
- (CGFloat)labelInset { return LMSpace1 + [self symbolSide] + LMSpace1; }
- (CGFloat)labelStart { return [self labelInset] + (rowSymbol >= 0 ? [self symbolSide] + LMSpace2 : 0); }
// How it went gives way when the label would keep too little room.
- (BOOL)showsTrailing {
    CGFloat room = NSWidth([self bounds]) - [self labelStart] - LMSpace2 - suffixWidth;
    return trailingWidth > 0 && room - trailingWidth - LMSpace3 >= MIN(ceil([rowLabel size].width), room / 3);
}
- (NSAttributedString *)fittedLabel {
    CGFloat room = NSWidth([self bounds]) - [self labelStart] - LMSpace2 - suffixWidth;
    if ([self showsTrailing]) room -= trailingWidth + LMSpace3;
    if (cutWidth != room) {
        cutWidth = room;
        [cutLabel autorelease];
        cutLabel = [lmRowTextCut(rowLabel, MAX(0, room), cutsStart) retain];
        isCut = cutLabel != rowLabel;
    }
    return cutLabel;
}
- (BOOL)isCut { [self fittedLabel]; return isCut; }
- (void)lmCornerRadiiTopLeft:(CGFloat *)tl topRight:(CGFloat *)tr bottomRight:(CGFloat *)br bottomLeft:(CGFloat *)bl {
    *tl = *tr = *br = *bl = LMRadiusControl;
}
- (void)drawRect:(NSRect)area {
    LMPalette p = palette = LMPaletteCurrent();
    [super drawRect:area];  // the wash, the press and the focus ring. The title is empty
    BOOL rtl = LMViewIsRTL(self);
    NSRect b = [self bounds];
    CGFloat side = [self symbolSide], height = NSHeight(b);
    NSColor *quiet = LMRawColor(p.mutedStrong);
    // A mark that moves in the chevron's place redraws that place alone, many times a second.
    if (!chevronHidden) {
        NSRect box = LMLogicalRect(b, NSMakeRect(LMSpace1, floor((height - side) / 2), side, side), rtl);
        NSBezierPath *path = [NSBezierPath bezierPath];
        [path moveToPoint:NSMakePoint(7.5, 5)];
        [path lineToPoint:NSMakePoint(12.5, 10)];
        [path lineToPoint:NSMakePoint(7.5, 15)];
        [path transformUsingAffineTransform:lmIconTransform(box, rtl, [self symbolProgress] * M_PI_2)];
        [path setLineWidth:LMStrokeIcon * textScale];
        [path setLineCapStyle:NSRoundLineCapStyle];
        [path setLineJoinStyle:NSRoundLineJoinStyle];
        [quiet setStroke];
        [path stroke];
    }
    if (rowSymbol >= 0) {
        CGFloat inset = 2 * textScale;
        NSRect box = LMLogicalRect(b, NSMakeRect([self labelInset], floor((height - side) / 2), side, side), rtl);
        LMDrawIcon((LMIcon)rowSymbol, NSInsetRect(box, inset, inset), symbolInk ?: quiet, rtl);
    }
    CGFloat x = [self labelStart];
    if (!NSIntersectsRect(area, LMLogicalRect(b, NSMakeRect(x, 0, NSWidth(b) - x, height), rtl))) return;
    NSAttributedString *label = [self fittedLabel];
    NSSize size = [label size];
    [label drawAtPoint:LMLogicalRect(b, NSMakeRect(x, floor((height - size.height) / 2), ceil(size.width), size.height), rtl).origin];
    x += ceil(size.width);
    lmRowTextDraw(rowSuffix, LMLogicalRect(b, NSMakeRect(x, 0, suffixWidth, height), rtl));
    if ([self showsTrailing])
        lmRowTextDraw(rowTrailing, LMLogicalRect(b, NSMakeRect(NSWidth(b) - LMSpace2 - trailingWidth, 0, trailingWidth, height), rtl));
}
- (NSString *)accessibilityLabel { return spokenName ?: [rowLabel string] ?: @""; }
- (BOOL)accessibilityExpanded { return expanded; }
- (BOOL)accessibilitySelected { return NO; }
@end
