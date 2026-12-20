// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenKit.h"
#import "LumenMotion.h"

// Actual AppKit controls, including the Close target of each tab.
@interface LMBarButton : NSButton {
    LMControlMotion motion;
    LMSpring symbolPulse;
    BOOL hover, marked, tab, dirty, held, primary;
    BOOL barOutlined, barDestructive, barTonal, hideSelectedBg;
    BOOL menuOpen, copyConfirming;
    NSInteger barIcon;
    NSTrackingRectTag tracking;
    NSString *command;
    LMPalette palette;
}
- (void)configure:(NSString *)name label:(NSString *)label selected:(BOOL)selected palette:(LMPalette)colors;
- (NSString *)command;
- (void)setPrimary:(BOOL)flag;
- (void)setIcon:(NSInteger)symbol;
- (NSInteger)icon;
- (void)setOutlined:(BOOL)flag;
- (BOOL)isOutlined;
- (void)setDestructive:(BOOL)flag;
- (BOOL)isDestructive;
- (void)setTonal:(BOOL)flag;
- (BOOL)isTonal;
- (void)setDrawsSelectedBackground:(BOOL)flag;
- (BOOL)drawsSelectedBackground;
- (void)lumenMenuSetOpen:(BOOL)flag;
- (BOOL)isMenuOpen;
- (void)pulseSymbol;
- (double)symbolProgress;
- (double)symbolPulseProgress;
- (void)acknowledgePress;
- (BOOL)accessibilityPerformPress;
- (void)setTabDirty:(BOOL)modified;
- (void)showMenu:(NSMenu *)menu;
@end

@interface LMBarField : NSTextField
@end

// One mark per selection group. Retarget from the displayed edges, including
// when a second tab switch arrives before the first transition finishes.
@interface LMBarMark : NSView {
    LMMarkSpring spring;
    NSTimeInterval requested;
    NSRect destination;
    unsigned ink;
}
- (void)selectRect:(NSRect)rect color:(unsigned)color animated:(BOOL)animated;
- (BOOL)isAnimating;
- (NSRect)presentedRect;
- (NSRect)destinationRect;
- (CGFloat)leftEdge;
- (CGFloat)rightEdge;
- (double)leftVelocity;
- (double)rightVelocity;
@end

// Variable-width traveling tonal pill + monochrome bottom cue for action/tool bars.
@interface LMPillMark : LMBarMark {
    LMPalette palette;
}
- (void)selectRect:(NSRect)rect palette:(LMPalette)colors animated:(BOOL)animated;
@end

// Vertical traveling tonal squircle pill + monochrome underline cue for vertical tabs.
@interface LMVerticalPillMark : LMBarMark {
    LMPalette lmMarkPalette;
}
- (void)selectVerticalRect:(NSRect)rect palette:(LMPalette)colors animated:(BOOL)animated;
- (void)syncHorizontalSpan:(NSRect)rect palette:(LMPalette)colors;
@end
