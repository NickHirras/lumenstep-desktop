// SPDX-License-Identifier: LGPL-2.1-or-later
// Shared AppKit drawing primitives. All coordinates are in points.
#pragma once
#import <AppKit/AppKit.h>

static inline NSColor *LMColor(int hex) {
    return [NSColor colorWithCalibratedRed:((hex>>16)&255)/255.
        green:((hex>>8)&255)/255. blue:(hex&255)/255. alpha:1];
}

static inline NSFont *LMFont(CGFloat size, BOOL bold) {
    NSFont *font=[NSFont fontWithName:bold?@"Inter-SemiBold":@"Inter" size:size];
    return font ?: (bold?[NSFont boldSystemFontOfSize:size]:[NSFont systemFontOfSize:size]);
}

static inline void LMFill(NSRect r, int hex, CGFloat radius) {
    if (NSIsEmptyRect(r)) return;
    [LMColor(hex) setFill];
    if (radius<=0) NSRectFill(r);
    else [[NSBezierPath bezierPathWithRoundedRect:r xRadius:radius yRadius:radius] fill];
}

static inline void LMLine(CGFloat x, CGFloat y, CGFloat x2, CGFloat y2, int hex, CGFloat width) {
    NSBezierPath *path=[NSBezierPath bezierPath];
    [path moveToPoint:NSMakePoint(x,y)];
    [path lineToPoint:NSMakePoint(x2,y2)];
    [path setLineWidth:width];
    [path setLineCapStyle:NSRoundLineCapStyle];
    [LMColor(hex) setStroke];
    [path stroke];
}

// GNUstep 0.32 can clip text despite NSLineBreakByTruncatingTail. Measure
// individual labels and keep a composed character intact at the cutoff.
static inline NSString *LMFit(NSString *s, CGFloat width, NSDictionary *attrs) {
    if ([s sizeWithAttributes:attrs].width<=width) return s;
    CGFloat remaining=width- [@"…" sizeWithAttributes:attrs].width;
    if (remaining<0) return @"";
    NSUInteger low=0, high=[s length];
    while (low<high) {
        NSUInteger mid=low+(high-low+1)/2;
        NSUInteger end=NSMaxRange([s rangeOfComposedCharacterSequenceAtIndex:mid-1]);
        if ([[s substringToIndex:end] sizeWithAttributes:attrs].width<=remaining) low=end;
        else high=mid-1;
    }
    return [[s substringToIndex:low] stringByAppendingString:@"…"];
}

static inline void LMLabel(NSString *s, CGFloat x, CGFloat y, CGFloat width,
                           CGFloat size, BOOL bold, int hex) {
    if (![s length] || width<1) return;
    NSDictionary *attrs=[NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(size,bold),NSFontAttributeName,LMColor(hex),NSForegroundColorAttributeName,nil];
    [LMFit(s,width,attrs) drawInRect:NSMakeRect(x,y,width,size+6) withAttributes:attrs];
}

// Loaded only in the nested shell. Standalone builds need no X11 headers.
@interface NSView (LMDesktopHeader)
+ (void)attachTo:(NSView *)surface title:(NSString *)title menuX:(CGFloat)x;
@end

static inline Class LMHeaderClass(void) {
    static Class header;
    if (!header && getenv("LUMEN_DESKTOP"))
        header=[[NSBundle bundleWithPath:@"/opt/LumenHeader.bundle"] principalClass];
    return header;
}
