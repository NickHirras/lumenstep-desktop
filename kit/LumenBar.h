// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenKit.h"
#import "LumenMotion.h"

// What a button that reports a state reports. See setStatus:.
typedef NS_ENUM(NSInteger, LMBarStatus) { LMBarStatusNone, LMBarStatusCaution, LMBarStatusCritical };

// Actual AppKit controls, including the Close target of each tab.
@interface LMBarButton : NSButton {
    LMControlMotion motion;
    LMSpring symbolPulse;
    BOOL hover, marked, tab, dirty, held, primary;
    BOOL barOutlined, barDestructive, barTonal, hideSelectedBg;
    BOOL menuOpen, copyConfirming;
    NSInteger barIcon;
    LMBarStatus barStatus;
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
// It opens what it reports, such as a limit that runs low. The button stays an ordinary one and only its icon takes the
// warning or the critical color: a red button is for what destroys. Give each status an icon of its own, and say it in words.
- (void)setStatus:(LMBarStatus)status;
- (LMBarStatus)status;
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
- (BOOL)isPressed;
- (double)pressProgress;
- (int)effectiveFontWeight;
- (NSSize)fittingSize;
- (BOOL)lmDrawsSelectedStroke;
- (void)lmCornerRadiiTopLeft:(CGFloat *)tl topRight:(CGFloat *)tr bottomRight:(CGFloat *)br bottomLeft:(CGFloat *)bl;
- (NSString *)accessibilityRole;
- (BOOL)accessibilityPerformPress;
- (void)setTabDirty:(BOOL)modified;
- (void)showMenu:(NSMenu *)menu;
@end

@class LMSplitButton;
@protocol LMSplitButtonMenuProvider <NSObject>
- (NSMenu *)menuForSplitButton:(LMSplitButton *)splitButton;
@end

// Connected verb action + chevron menu disclosure trigger (LMSizeGroupGap = 2,
// LMRadiusGroupInner = 4 inner corners, LMRadiusControlSelected = 12 latched open).
@interface LMSplitButton : NSView {
    LMBarButton *primaryButton;
    LMBarButton *menuButton;
    NSMenu *attachedMenu;
    id<LMSplitButtonMenuProvider> menuProvider;
    NSString *menuLabel;
    BOOL opensMenuOnDownArrow;
    BOOL touchTarget;
    BOOL hasCustomPalette;
    BOOL primaryStyle;
    BOOL tonalStyle;
    BOOL outlinedStyle;
    BOOL destructiveStyle;
    LMPalette customPalette;
}
- (id)initWithFrame:(NSRect)frame title:(NSString *)title target:(id)target action:(SEL)action;
- (LMBarButton *)primaryButton;
- (LMBarButton *)menuButton;
- (void)setTitle:(NSString *)title;
- (NSString *)title;
- (void)setPrimaryLabel:(NSString *)label;
- (void)setIcon:(NSInteger)symbol;
- (NSInteger)icon;
- (void)setTarget:(id)target;
- (void)setAction:(SEL)action;
- (void)setAttachedMenu:(NSMenu *)menu;
- (NSMenu *)attachedMenu;
- (void)setMenuProvider:(id<LMSplitButtonMenuProvider>)provider;
- (id<LMSplitButtonMenuProvider>)menuProvider;
- (void)setMenuLabel:(NSString *)label;
- (NSString *)menuLabel;
- (void)setOpensMenuOnDownArrow:(BOOL)flag;
- (BOOL)opensMenuOnDownArrow;
- (void)setTouchTarget:(BOOL)touch;
- (BOOL)isTouchTarget;
- (void)setPrimary:(BOOL)flag;
- (BOOL)isPrimary;
- (void)setTonal:(BOOL)flag;
- (BOOL)isTonal;
- (void)setOutlined:(BOOL)flag;
- (BOOL)isOutlined;
- (void)setDestructive:(BOOL)flag;
- (BOOL)isDestructive;
- (void)setFont:(NSFont *)font;
- (void)setEnabled:(BOOL)flag;
- (BOOL)isEnabled;
- (void)setPrimaryEnabled:(BOOL)flag;
- (BOOL)isPrimaryEnabled;
- (void)setMenuEnabled:(BOOL)flag;
- (BOOL)isMenuEnabled;
- (void)configure:(NSString *)name label:(NSString *)label menuLabel:(NSString *)menuName palette:(LMPalette)colors;
- (void)refreshAppearance;
- (void)acknowledgePress;
- (BOOL)openMenu:(id)sender;
- (BOOL)isMenuOpen;
- (void)layoutSegments;
- (NSSize)fittingSize;
- (NSString *)accessibilityRole;
- (NSString *)accessibilityLabel;
- (NSArray *)accessibilityChildren;
@end

// Connected capsule cluster of related actions or independent multi-toggles.
// Distinct from mutually-exclusive LMSegments.
@interface LMButtonGroup : NSView {
    NSMutableArray *items;
    id target;
    SEL action;
    NSString *groupLabel;
    NSFont *groupFont;
    NSInteger activatedIndex;
    BOOL toggleable;
    BOOL primaryStyle;
    BOOL tonalStyle;
    BOOL outlinedStyle;
    BOOL equalWidths;
    BOOL touchTarget;
    BOOL pillEndcaps;
    BOOL hasCustomPalette;
    LMPalette customPalette;
}
- (id)initWithFrame:(NSRect)frame labels:(NSArray *)labels target:(id)target action:(SEL)action;
- (LMBarButton *)addItemWithTitle:(NSString *)title icon:(NSInteger)symbol command:(NSString *)command target:(id)itemTarget action:(SEL)itemAction;
- (NSUInteger)itemCount;
- (NSArray *)buttons;
- (LMBarButton *)buttonAtIndex:(NSUInteger)index;
- (NSUInteger)indexOfButton:(LMBarButton *)button;
- (NSInteger)activatedIndex;
- (void)setToggleable:(BOOL)flag;
- (BOOL)isToggleable;
- (void)setSelected:(BOOL)selected atIndex:(NSUInteger)index;
- (BOOL)isSelectedAtIndex:(NSUInteger)index;
- (NSIndexSet *)selectedIndexes;
- (void)setEnabled:(BOOL)enabled atIndex:(NSUInteger)index;
- (BOOL)isEnabledAtIndex:(NSUInteger)index;
- (void)setEnabled:(BOOL)flag;
- (BOOL)isEnabled;
- (void)setPrimary:(BOOL)flag;
- (BOOL)isPrimary;
- (void)setTonal:(BOOL)flag;
- (BOOL)isTonal;
- (void)setOutlined:(BOOL)flag;
- (BOOL)isOutlined;
- (void)setEqualWidths:(BOOL)flag;
- (BOOL)equalWidths;
- (void)setTouchTarget:(BOOL)touch;
- (BOOL)isTouchTarget;
- (void)setPillEndcaps:(BOOL)pill;
- (BOOL)pillEndcaps;
- (void)setFont:(NSFont *)font;
- (void)setGroupLabel:(NSString *)label;
- (void)setPalette:(LMPalette)colors;
- (void)refreshAppearance;
- (void)layoutItems;
- (NSSize)fittingSize;
- (NSString *)accessibilityRole;
- (NSString *)accessibilityLabel;
- (NSArray *)accessibilityChildren;
@end

@interface LMBarField : NSTextField {
    NSInteger barLeadingIcon;
    BOOL barSearchMode;
    BOOL barShowsClear;
    BOOL barClearHover;
}
- (void)setSearchMode:(BOOL)flag;
- (BOOL)isSearchMode;
- (void)setLeadingIcon:(NSInteger)symbol;
- (NSInteger)leadingIcon;
- (void)setShowsClearButton:(BOOL)flag;
- (BOOL)showsClearButton;
- (BOOL)lmIsSearchField;
- (NSRect)lmClearButtonRect;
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
    BOOL leadingCue;
}
- (void)setLeadingCue:(BOOL)flag;
- (void)selectVerticalRect:(NSRect)rect palette:(LMPalette)colors animated:(BOOL)animated;
- (void)syncHorizontalSpan:(NSRect)rect palette:(LMPalette)colors;
@end
