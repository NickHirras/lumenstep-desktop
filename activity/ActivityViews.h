// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import "../kit/LumenKit.h"
#import "../kit/LumenScene.h"
#import "Figures.h"

void LAStartMonitor(void);
// Assistant bridge: readings, the search filter and the visible tab. Signals are never offered.
NSDictionary *LAMonitorContext(void);
NSDictionary *LAMonitorPerform(NSString *op, NSDictionary *args);

// Readings in one column. A new reading redraws the figures and charts that
// changed: see LumenScene.h.
@interface LAReadout : NSView <LMSceneView> {
    LMScene *scene;
    CGFloat scale, laidWidth, laidHeight; // What the last layout came to.
}
- (CGFloat)heightForWidth:(CGFloat)width;
- (CGFloat)layoutWidth:(CGFloat)width draw:(BOOL)draw;
@end

// The summary above the processes, or one section of the System page.
typedef enum { LASummary = 0, LAProcessor, LAMemory, LAGraphics, LATemperatures, LADisk, LANetwork, LAPower, LASectionCount } LASection;
extern NSString *const LASectionNames[LASectionCount];
// The one figure that stands for a section in the index. Nil while nothing was read for it.
NSString *LASectionHeadline(LAProcSampler *sample, LASection section, BOOL fahrenheit);

@interface LAStats : LAReadout {
    LAProcSampler *sample;
    LASection section;
    BOOL oneLine, useFahrenheit;
    BOOL slowed;            // Heat slows the processor now, not only since startup.
}
- (id)initWithSection:(LASection)which;
- (void)update:(LAProcSampler *)snapshot scale:(CGFloat)textScale fahrenheit:(BOOL)fahrenheit;
- (void)setOneLine:(BOOL)flag;      // The folded summary.
- (CGFloat)openHeightForWidth:(CGFloat)width;
- (void)setSlowed:(BOOL)flag;
- (LAProcSampler *)sample;
@end

@interface LAInspector : LAReadout {
    NSArray *fields;
}
- (void)update:(LAProcessEntry *)entry detail:(LAProcessDetail *)detail facts:(LADetailFacts *)facts
         scale:(CGFloat)textScale;
@end

// While a view gathers what a screen reader says of it, texts go here and nothing is drawn.
extern NSMutableArray *LASpoken;

// Into the scene that is being composed, or on the screen while a view draws.
static inline void LAText(NSString *text, NSRect rect, CGFloat size, BOOL bold, unsigned ink,
                          NSTextAlignment alignment) {
    if (![text length] || NSIsEmptyRect(rect)) return;
    if (LASpoken) { [LASpoken addObject:text]; return; }
    if ([LMScene composing]) {
        [[LMScene composing] addText:text rect:rect size:size bold:bold ink:ink alignment:alignment];
        return;
    }
    NSSize dimensions;
    NSString *s = LMSceneFit(text,NSWidth(rect),size,bold,&dimensions);
    CGFloat x = alignment == NSRightTextAlignment ? NSMaxX(rect)-dimensions.width :
        alignment == NSCenterTextAlignment ? NSMidX(rect)-dimensions.width/2 : NSMinX(rect);
    LMSceneDrawText(s,NSMakePoint(round(x),round(NSMidY(rect)-dimensions.height/2)),size,bold,ink);
}
static inline void LAFill(NSRect box, unsigned color) {
    if (LASpoken) return;
    if ([LMScene composing]) { [[LMScene composing] addFill:box color:color]; return; }
    [LMSceneColor(color) setFill];
    NSRectFill(box);
}
static inline void LARound(NSRect box, CGFloat radius, unsigned color, CGFloat alpha) {
    [[LMScene composing] addRound:box radius:radius color:color alpha:alpha];
}
