// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenMeter.h"
#import "LumenLayout.h"

CGFloat LMMeterReach(NSInteger left, NSSize track) {
    if (left <= 0) return 0;
    if (left >= 100) return track.width;
    CGFloat end = MIN(track.height, track.width / 2);
    return MAX(end, MIN(track.width - end, round(track.width * left / 100)));
}

void LMDrawMeter(NSRect track, NSInteger left, LMMeterTone tone, BOOL rtl) {
    LMDrawFadedMeter(track, left, tone, rtl, 1);
}

void LMDrawFadedMeter(NSRect track, NSInteger left, LMMeterTone tone, BOOL rtl, CGFloat alpha) {
    if (NSWidth(track) < 1 || NSHeight(track) < 1) return;
    LMPalette p = LMPaletteCurrent();
    CGFloat cap = NSHeight(track) / 2;
    unsigned hex = tone == LMMeterCritical ? p.critical : tone == LMMeterLow ? p.warning :
        tone == LMMeterFilling ? p.success : tone == LMMeterToneHeld ? p.muted : p.accentFill;
    hex = LMEnsureContrast(hex, p.track, p.dark, 3);
    [[LMRawColor(p.track) colorWithAlphaComponent:alpha] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:track xRadius:cap yRadius:cap] fill];
    CGFloat reach = LMMeterReach(left, track.size);
    if (!reach) {
        // An old reading takes no tone, so not the outline of danger either.
        if (tone == LMMeterToneHeld) return;
        // Nothing is left. A bare track would look like one that is still being read.
        NSBezierPath *edge = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(track, .5, .5) xRadius:cap yRadius:cap];
        [edge setLineWidth:LMStrokeRule];
        [[LMRawColor(hex) colorWithAlphaComponent:alpha] setStroke];
        [edge stroke];
        return;
    }
    NSRect fill = LMLogicalRect(track, NSMakeRect(NSMinX(track), NSMinY(track), reach, NSHeight(track)), rtl);
    [[LMRawColor(hex) colorWithAlphaComponent:alpha] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:fill xRadius:cap yRadius:cap] fill];
}

@implementation LMMeter
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame]))
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(lmColorsChanged:)
            name:LMAppearanceDidChangeNotification object:nil];
    return self;
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [label release];
    [super dealloc];
}
- (void)lmColorsChanged:(NSNotification *)note { [self setNeedsDisplay:YES]; }
- (void)setLeft:(NSInteger)percent {
    percent = MAX(0, MIN(100, percent));
    if (percent == left) return;
    left = percent;
    [self setNeedsDisplay:YES];
}
- (NSInteger)left { return left; }
- (LMMeterTone)tone { return LMMeterToneForBattery(left, charging, held); }
- (void)setCharging:(BOOL)filling held:(BOOL)old {
    if (filling == charging && old == held) return;
    charging = filling;
    held = old;
    [self setNeedsDisplay:YES];
}
- (void)setRightToLeft:(BOOL)flag {
    if (flag == rtl) return;
    rtl = flag;
    [self setNeedsDisplay:YES];
}
- (void)setLabel:(NSString *)sentence {
    if (label == sentence || [label isEqual:sentence]) return;
    [label release];
    label = [sentence copy];
}
- (NSString *)accessibilityLabel { return label; }
- (NSString *)accessibilityRole { return NSAccessibilityLevelIndicatorRole; }
- (void)drawRect:(NSRect)dirty { LMDrawMeter([self bounds], left, [self tone], rtl); }
@end
