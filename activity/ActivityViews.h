// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import "../kit/LumenKit.h"
#import "ProcSampler.h"

void LAStartMonitor(void);

@interface LAReadout : NSView
- (void)drawFocus;
@end

@interface LAStats : LAReadout {
    LAProcSampler *sample;
    CGFloat scale;
    BOOL expanded;
}
- (void)update:(LAProcSampler *)snapshot scale:(CGFloat)textScale expanded:(BOOL)full;
- (CGFloat)heightForWidth:(CGFloat)width;
@end

@interface LAInspector : LAReadout {
    NSArray *fields;
    CGFloat scale;
}
- (void)update:(LAProcessEntry *)entry detail:(LAProcessDetail *)detail scale:(CGFloat)textScale;
- (CGFloat)heightForWidth:(CGFloat)width;
@end

static inline NSString *LABytes(unsigned long long bytes) {
    return [LAProcSampler formatBytes:bytes];
}
static inline NSString *LAPercent(double value) {
    return [NSString stringWithFormat:@"%.1f%%",value];
}
static inline void LAText(NSString *text, NSRect rect, CGFloat size, BOOL bold, unsigned ink,
                          NSTextAlignment alignment) {
    if (![text length] || NSIsEmptyRect(rect)) return;
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:LMFont(size,bold), NSFontAttributeName,
        LMRawColor(ink),NSForegroundColorAttributeName,nil];
    NSString *s = LMFit(text,NSWidth(rect),attrs);
    NSSize dimensions = [s sizeWithAttributes:attrs];
    CGFloat x = alignment == NSRightTextAlignment ? NSMaxX(rect)-dimensions.width :
        alignment == NSCenterTextAlignment ? NSMidX(rect)-dimensions.width/2 : NSMinX(rect);
    [s drawAtPoint:NSMakePoint(round(x),round(NSMidY(rect)-dimensions.height/2)) withAttributes:attrs];
}
static inline void LAFill(NSRect box, unsigned color) {
    [LMRawColor(color) setFill];
    NSRectFill(box);
}
