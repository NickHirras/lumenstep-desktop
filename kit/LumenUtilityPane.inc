// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenPaneDivider.inc"

// A utility has one trailing pane. The owner handles compact navigation,
// focus and any animated toggle. A nil defaults key leaves persistence to
// the owner's checkpoint. Only completed gestures enter that checkpoint.
@protocol LMUtilityPaneOwner
- (void)utilityPaneResized:(BOOL)finished;
- (void)toggleUtilityPane:(id)sender;
@end

@interface LMUtilityPane : LMPaneDivider <LMPaneDividerOwner> {
    NSString *name, *defaultsKey;
    LMPanePreferences prefs, snapshot;
    CGFloat width, minimum, maximum, scale;
}
- (id)initWithOwner:(NSView<LMUtilityPaneOwner> *)owner name:(NSString *)title
        defaultsKey:(NSString *)key open:(BOOL)open;
- (void)restoreWidth:(id)value;
- (LMPanePreferences)savedPreferences;
- (BOOL)isOpen;
- (void)setOpen:(BOOL)open;
- (void)reset;
- (BOOL)canDockWithMinimum:(CGFloat)workMinimum scale:(CGFloat)textScale;
- (LMUtilityLayout)layoutIn:(NSRect)area minimum:(CGFloat)workMinimum expanded:(CGFloat)expandedMinimum
        scale:(CGFloat)textScale rtl:(BOOL)rightToLeft progress:(CGFloat)progress active:(BOOL)active;
- (BOOL)cancelDrag;
@end

@implementation LMUtilityPane
- (id)initWithOwner:(NSView<LMUtilityPaneOwner> *)owner name:(NSString *)title
        defaultsKey:(NSString *)key open:(BOOL)open {
    if ((self = [super initWithOwner:owner pane:LMList])) {
        name = [title copy];
        defaultsKey = [key copy];
        NSDictionary *saved = key ? [[NSUserDefaults standardUserDefaults] dictionaryForKey:key] : nil;
        prefs.listHidden = saved ? [[saved objectForKey:@"hidden"] boolValue] : !open;
        [self restoreWidth:[saved objectForKey:@"width"]];
    }
    return self;
}
- (void)dealloc {
    [name release];
    [defaultsKey release];
    [super dealloc];
}
- (NSString *)accessibilityLabel {
    return [NSString stringWithFormat:folded ? @"Show %@" : @"Resize %@", name];
}
- (id<LMPaneDividerOwner>)resizeOwner { return self; }
- (void)toggleFold { [(id<LMUtilityPaneOwner>)[self superview] toggleUtilityPane:self]; }
- (BOOL)cancelDrag {
    if (!dragging) return NO;
    [self cancelOperation:self];
    return YES;
}
- (void)restoreWidth:(id)value {
    if ([value isKindOfClass:[NSNumber class]])
        prefs.listWidth = LMPreferredWidth([value doubleValue],0,LMLayoutListMin,LMLayoutUtilityHistoryMax);
}
- (LMPanePreferences)savedPreferences { return dragging ? snapshot : prefs; }
- (void)save {
    if (!defaultsKey) return;
    NSDictionary *state = [NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:prefs.listHidden], @"hidden",
        [NSNumber numberWithDouble:prefs.listWidth], @"width", nil];
    [[NSUserDefaults standardUserDefaults] setObject:state forKey:defaultsKey];
}
- (BOOL)isOpen { return !prefs.listHidden; }
- (void)setOpen:(BOOL)open {
    [self cancelDrag];
    if (open == [self isOpen]) return;
    prefs.listHidden = !open;
    [self save];
}
- (void)reset {
    [self cancelDrag];
    prefs = (LMPanePreferences){0};
    [self save];
    [(id<LMUtilityPaneOwner>)[self superview] utilityPaneResized:YES];
}
- (BOOL)canDockWithMinimum:(CGFloat)workMinimum scale:(CGFloat)textScale {
    NSRect bounds = [[self superview] bounds];
    return NSWidth(bounds) >= NSHeight(bounds) && NSWidth(bounds) >= workMinimum + LMLayoutListMin*textScale;
}
- (LMUtilityLayout)layoutIn:(NSRect)area minimum:(CGFloat)workMinimum expanded:(CGFloat)expandedMinimum
        scale:(CGFloat)textScale rtl:(BOOL)rightToLeft progress:(CGFloat)progress active:(BOOL)active {
    BOOL dock = [self canDockWithMinimum:workMinimum scale:textScale];
    LMUtilityLayout split = LMUtilitySplitWithWidth(area, expandedMinimum, [self isOpen],
        dock ? progress : 0, workMinimum, textScale, rightToLeft, prefs.listWidth*textScale);
    CGFloat full = NSWidth(split.pane);
    CGFloat target = NSWidth(area)-NSWidth(split.work);
    CGFloat extent = LMDraggedExtent(self, area, full, target, active && dock &&
        (progress == 0 || progress == 1));
    if (extent != target && full > 0) {
        progress = extent/full;
        split = LMUtilitySplitWithWidth(area, expandedMinimum, [self isOpen], progress,
            workMinimum, textScale, rightToLeft, prefs.listWidth*textScale);
    }
    // Keep the press geometry fixed even when the pane folds mid-drag.
    if (!dragging) {
        width = prefs.listHidden ? 0 : NSWidth(split.pane);
        scale = textScale;
        minimum = LMLayoutListMin*scale;
        maximum = MIN(NSWidth(area)-workMinimum, LMLayoutUtilityHistoryMax*scale);
    }
    // Mirror both the grip and the delta relative to a leading sidebar.
    if (active && dock && prefs.listHidden && progress <= 0)
        [self placeFoldedInBounds:area rtl:!rightToLeft];
    else
        [self placeAt:rightToLeft ? NSMaxX(split.pane) : NSMinX(split.pane)
              inBounds:area rtl:!rightToLeft visible:active && dock && (dragging || extent != target || (!prefs.listHidden && progress >= 1))];
    return split;
}
- (void)presentUtilityPane {
    [(id<LMUtilityPaneOwner>)[self superview] utilityPaneResized:NO];
}
- (void)resizePane:(LMPane)which by:(CGFloat)delta finished:(BOOL)finished {
    if (!moved) {
        snapshot = prefs;
        return;
    }
    // LMTrackPane uses window units. Save widths at normal text size.
    LMPanePreferences original = snapshot;
    original.listWidth *= scale;
    prefs = LMTrackPane(self, self, @selector(presentUtilityPane), original, which, width, delta,
        minimum, maximum, finished);
    prefs.listWidth /= scale;
    if (finished && delta) [self save];
    [(id<LMUtilityPaneOwner>)[self superview] utilityPaneResized:finished];
}
@end
