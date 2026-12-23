// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import "../kit/LumenKit.h"
#import "ProcSampler.h"

void LAStartMonitor(void);
// Assistant bridge: readings, the search filter and the visible tab. Signals are never offered.
NSDictionary *LAMonitorContext(void);
NSDictionary *LAMonitorPerform(NSString *op, NSDictionary *args);

@interface LAReadout : NSView
- (void)drawFocus;
@end

@interface LAStats : LAReadout {
    LAProcSampler *sample;
    CGFloat scale;
    BOOL expanded;
    BOOL useFahrenheit;
}
- (void)update:(LAProcSampler *)snapshot scale:(CGFloat)textScale expanded:(BOOL)full;
- (void)update:(LAProcSampler *)snapshot scale:(CGFloat)textScale expanded:(BOOL)full fahrenheit:(BOOL)fahrenheit;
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
static inline NSString *LARate(double bytesPerSec) {
    return [LADiskStats formatRate:bytesPerSec];
}
static inline NSString *LAPercent(double value) {
    return [NSString stringWithFormat:@"%.1f%%",value];
}
static inline NSString *LATemp(double celsius, BOOL fahrenheit) {
    return [LATempSensor formatTemp:celsius fahrenheit:fahrenheit];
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
