// SPDX-License-Identifier: GPL-2.0-or-later
// Shared drawing and controls for the LumenStep Gorm workspace.
#pragma once
#import <AppKit/AppKit.h>
#import "LumenKit.h"
#import "LumenMotion.h"
#import "LumenLayout.h"
#import "LumenBar.h"

enum { GormAccent=0x2166e5, GormInk=0x263247, GormMuted=0x738096, GormRule=0xe2e8f2,
       GormSide=0xf3f6fc, GormTint=0xe4edff };

// A short icon name for an interface object or class name, and its 16-unit drawing.
NSString *GormKindForClass(NSString *className);
NSString *GormKindForObject(id object);
NSString *GormClassLabel(NSString *className);
void GormGlyph(NSString *kind, NSRect rect, int hex);

enum { GormMaxSegments = 8 };

@interface GormSegments : NSView {
    NSArray *titles;
    NSInteger selected, pressed, hovered;
    LMSegmentMark mark;
    LMControlMotion cellMotions[GormMaxSegments];
    NSTrackingRectTag tracking;
    id target;
    SEL action;
    BOOL enabled, spaceDown;
}
- (void)setTitles:(NSArray *)names;
- (void)setTarget:(id)receiver action:(SEL)selector;
- (void)setSelected:(NSInteger)index;
- (void)setEnabled:(BOOL)flag;
- (NSInteger)selected;
- (CGFloat)naturalWidth;
@end

@interface GormPill : NSView {
    NSString *title, *kind;
    BOOL primary, pressed, hover, spaceDown;
    LMControlMotion motion;
    NSTrackingRectTag tracking;
    id target;
    SEL action;
}
- (id)initWithTitle:(NSString *)name kind:(NSString *)glyph primary:(BOOL)flag target:(id)receiver action:(SEL)selector;
- (void)acknowledgePress;
@end
