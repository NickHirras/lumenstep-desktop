// SPDX-License-Identifier: LGPL-2.1-or-later
// Desktop-scoped floating creation action (Extended FAB & FAB Menu) and
// expressive floating contextual toolbar (LMFloatingBar).
#pragma once
#import "LumenBar.h"
#import "LumenIcons.h"
#import "LumenLayout.h"
#import "LumenMotion.h"
#import "LumenAccessibleCollection.h"
#import "LumenTypeToFind.h"

@class LMFloatingMenuOverlay;

// Primary or tonal floating creation action anchored over a collection or inbox stage.
// Supports smooth scroll-driven label collapse into a 48x48 squircle and an optional
// upward FAB menu of 2-6 related creation items on an icon-only trigger.
@interface LMFloatingAction : NSButton {
    LMControlMotion motion;
    LMSpring collapseSpring;
    LMSpring menuSpring;
    NSTimeInterval collapseFrameReq;
    BOOL hover, held, tonalStyle, collapsed, menuOpenState;
    NSInteger fabIcon;
    NSTrackingRectTag tracking;
    NSMutableArray *menuEntries;
    LMFloatingMenuOverlay *activeOverlay; // non-owning while mounted
    NSString *actionCommand;
}
- (id)initWithFrame:(NSRect)frame title:(NSString *)title icon:(NSInteger)symbol target:(id)target action:(SEL)action;
- (void)setCommand:(NSString *)name;
- (NSString *)command;
- (void)setIcon:(NSInteger)symbol;
- (NSInteger)icon;
- (void)setTonal:(BOOL)flag;
- (BOOL)isTonal;
- (void)setCollapsed:(BOOL)flag;
- (void)setCollapsed:(BOOL)flag animated:(BOOL)animated;
- (BOOL)isCollapsed;
- (double)collapseProgress;
- (void)addMenuItemWithTitle:(NSString *)itemTitle icon:(NSInteger)symbol target:(id)itemTarget action:(SEL)itemAction;
- (void)clearMenuItems;
- (NSUInteger)menuItemCount;
- (BOOL)openMenu;
- (void)closeMenu;
- (BOOL)isMenuOpen;
- (NSSize)expandedFittingSize;
- (NSSize)fittingSize;
- (void)anchorInBounds:(NSRect)stageBounds inset:(CGFloat)inset rtl:(BOOL)rtl;
+ (CGFloat)recommendedScrollBottomInset;
- (NSString *)accessibilityRole;
- (NSString *)accessibilityLabel;
- (BOOL)accessibilityExpanded;
- (BOOL)accessibilityPerformPress;
@end

// Pill-shaped elevated floating contextual toolbar (horizontal or vertical)
// for reader, media, and spatial canvas stages.
@interface LMFloatingBar : NSView {
    NSMutableArray *entries;
    NSString *barLabel;
    BOOL touchTargets;
    BOOL verticalOrientation;
    BOOL vibrantStyle;
}
- (id)initWithFrame:(NSRect)frame;
- (void)setTouchTargets:(BOOL)flag;
- (void)setVertical:(BOOL)flag;
- (BOOL)isVertical;
- (void)setVibrant:(BOOL)flag;
- (BOOL)isVibrant;
- (void)setBarLabel:(NSString *)label;
- (NSString *)barLabel;
- (LMBarButton *)addItemWithTitle:(NSString *)title icon:(NSInteger)symbol command:(NSString *)command target:(id)itemTarget action:(SEL)itemAction;
- (LMBarButton *)addToggleWithTitle:(NSString *)title icon:(NSInteger)symbol command:(NSString *)command selected:(BOOL)selected target:(id)itemTarget action:(SEL)itemAction;
- (void)addSeparator;
- (void)addControl:(NSView *)control;
- (NSUInteger)itemCount;
- (NSArray *)controls;
- (void)refreshAppearance;
- (void)layoutItems;
- (NSSize)fittingSize;
- (void)placeInBounds:(NSRect)stageBounds inset:(CGFloat)inset;
- (NSString *)accessibilityRole;
- (NSString *)accessibilityLabel;
- (NSArray *)accessibilityChildren;
@end
