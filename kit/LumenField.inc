// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenKit.h"
#import "LumenIcons.h"
#import "LumenLayout.h"
#import "LumenTokens.h"

@interface LMProseView : NSTextView
@end

@implementation LMProseView
- (int)lumenTextInputHints { return LMInputAutoCapitalization | LMInputMultiline; }
@end

@interface LMInputField : NSTextField {
    LMInputPurpose fieldInputPurpose;
    LMInputHints fieldInputHints;
}
- (void)setInputPurpose:(LMInputPurpose)purpose hints:(LMInputHints)hints;
- (int)lumenTextInputPurpose;
- (int)lumenTextInputHints;
@end

@implementation LMInputField
- (void)setInputPurpose:(LMInputPurpose)purpose hints:(LMInputHints)hints {
    fieldInputPurpose = purpose;
    fieldInputHints = hints;
}
- (int)lumenTextInputPurpose { return fieldInputPurpose; }
- (int)lumenTextInputHints { return fieldInputHints; }
@end

@interface LMLabeledFieldCell : NSTextFieldCell
@end

// Use the visible label as the single source of the field's accessible name.
// A Gorm archive can connect fieldLabel just like a programmatic form.
// Supports optional leading 20x20 symbols and connected vertical field stacks.
@interface LMLabeledField : LMInputField {
@public
    IBOutlet NSTextField *fieldLabel;
    NSInteger fieldLeadingIcon;
    BOOL fieldSearchMode;
    BOOL connectedTop;
    BOOL connectedBottom;
}
- (void)setFieldLabel:(NSTextField *)value;
- (NSString *)currentValue;
- (void)setSearchMode:(BOOL)flag;
- (BOOL)isSearchMode;
- (BOOL)lmIsSearchField;
- (void)setLeadingIcon:(NSInteger)symbol;
- (NSInteger)leadingIcon;
- (void)setConnectedTop:(BOOL)joinTop bottom:(BOOL)joinBottom;
- (BOOL)isConnectedTop;
- (BOOL)isConnectedBottom;
- (void)lmFieldCornerRadiiTopLeft:(CGFloat *)tl topRight:(CGFloat *)tr bottomRight:(CGFloat *)br bottomLeft:(CGFloat *)bl;
@end

@implementation LMLabeledFieldCell
- (NSRect)lmAdjustedRect:(NSRect)r inView:(NSView *)cv {
    if (![cv isKindOfClass:[LMLabeledField class]]) return r;
    LMLabeledField *field = (LMLabeledField *)cv;
    if ([field leadingIcon] < 0) return r;
    NSRect b = [field bounds];
    if (NSWidth(b) < 56.0) return r;
    BOOL rtl = LMViewIsRTL(field);
    CGFloat minLeft = NSMinX(b) + (rtl ? (CGFloat)LMSpace3 : 35.0);
    CGFloat maxRight = NSMaxX(b) - (rtl ? 35.0 : (CGFloat)LMSpace3);
    CGFloat left = MAX(NSMinX(r), minLeft);
    CGFloat right = MIN(NSMaxX(r), maxRight);
    r.origin.x = left;
    r.size.width = MAX(0.0, right - left);
    return r;
}
- (NSRect)titleRectForBounds:(NSRect)r {
    return [self lmAdjustedRect:[super titleRectForBounds:r] inView:[self controlView]];
}
- (NSRect)drawingRectForBounds:(NSRect)r {
    return [self lmAdjustedRect:[super drawingRectForBounds:r] inView:[self controlView]];
}
- (void)editWithFrame:(NSRect)r inView:(NSView *)cv editor:(NSText *)ed delegate:(id)del event:(NSEvent *)ev {
    [super editWithFrame:[self lmAdjustedRect:r inView:cv] inView:cv editor:ed delegate:del event:ev];
}
- (void)selectWithFrame:(NSRect)r inView:(NSView *)cv editor:(NSText *)ed delegate:(id)del start:(NSInteger)st length:(NSInteger)len {
    [super selectWithFrame:[self lmAdjustedRect:r inView:cv] inView:cv editor:ed delegate:del start:st length:len];
}
@end

@implementation LMLabeledField
+ (Class)cellClass { return [LMLabeledFieldCell class]; }
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        fieldLeadingIcon = -1;
    }
    return self;
}
- (id)initWithCoder:(NSCoder *)coder {
    if ((self = [super initWithCoder:coder])) {
        fieldLeadingIcon = -1;
    }
    return self;
}
- (void)setFieldLabel:(NSTextField *)value {
    [value retain];
    [fieldLabel release];
    fieldLabel = value;
}
- (void)dealloc {
    [fieldLabel release];
    [super dealloc];
}
- (void)setSearchMode:(BOOL)flag {
    if (fieldSearchMode == flag) return;
    fieldSearchMode = flag;
    [self setNeedsDisplay:YES];
}
- (BOOL)isSearchMode { return fieldSearchMode; }
- (BOOL)lmIsSearchField { return fieldSearchMode; }
- (void)setLeadingIcon:(NSInteger)symbol {
    if (fieldLeadingIcon == symbol) return;
    fieldLeadingIcon = symbol;
    [self setNeedsDisplay:YES];
}
- (NSInteger)leadingIcon {
    return (fieldSearchMode && fieldLeadingIcon < 0) ? LMIconSearch : fieldLeadingIcon;
}
- (void)setConnectedTop:(BOOL)joinTop bottom:(BOOL)joinBottom {
    if (connectedTop == joinTop && connectedBottom == joinBottom) return;
    connectedTop = joinTop;
    connectedBottom = joinBottom;
    [self setNeedsDisplay:YES];
}
- (BOOL)isConnectedTop { return connectedTop; }
- (BOOL)isConnectedBottom { return connectedBottom; }
- (void)lmFieldCornerRadiiTopLeft:(CGFloat *)tl topRight:(CGFloat *)tr bottomRight:(CGFloat *)br bottomLeft:(CGFloat *)bl {
    if (fieldSearchMode) {
        NSRect b = [self bounds];
        CGFloat pill = MIN(NSWidth(b), NSHeight(b)) * 0.5;
        *tl = *tr = *br = *bl = pill;
        return;
    }
    if (!connectedTop && !connectedBottom) {
        *tl = *tr = *br = *bl = (CGFloat)LMRadiusField;
        return;
    }
    CGFloat topR = connectedTop ? (CGFloat)LMRadiusGroupInner : (CGFloat)LMRadiusFieldGroupOuter;
    CGFloat botR = connectedBottom ? (CGFloat)LMRadiusGroupInner : (CGFloat)LMRadiusFieldGroupOuter;
    *tl = *tr = topR;
    *bl = *br = botR;
}
- (NSString *)accessibilityLabel { return [fieldLabel stringValue]; }
- (id)accessibilityTitleUIElement { return fieldLabel; }
- (void)setTextColor:(NSColor *)color {
    [super setTextColor:color];
    LMSyncTextFieldEditor(self);
}
- (void)setBackgroundColor:(NSColor *)color {
    [super setBackgroundColor:color];
    LMSyncTextFieldEditor(self);
}
- (void)drawRect:(NSRect)dirty {
    [super drawRect:dirty];
    LMPalette p = LMPaletteCurrent();
    BOOL focus = [self currentEditor] != nil;
    CGFloat stroke = focus ? LMStrokeFocus : LMStrokeRule;
    CGFloat tl = LMRadiusField, tr = LMRadiusField, br = LMRadiusField, bl = LMRadiusField;
    [self lmFieldCornerRadiiTopLeft:&tl topRight:&tr bottomRight:&br bottomLeft:&bl];
    CGFloat half = stroke * 0.5;
    NSRect inset = NSInsetRect([self bounds], half, half);
    BOOL uniform = (fabs(tl - tr) < 0.01 && fabs(tl - br) < 0.01 && fabs(tl - bl) < 0.01);
    NSBezierPath *outline = uniform
        ? [NSBezierPath bezierPathWithRoundedRect:inset xRadius:MAX(0, tl - half) yRadius:MAX(0, tl - half)]
        : LMAsymmetricRoundedRect(inset, MAX(0, tl - half), MAX(0, tr - half), MAX(0, br - half), MAX(0, bl - half));
    [outline setLineWidth:stroke];
    [LMRawColor(focus ? p.accentFocus : (![self isEnabled] ? p.disabledButtonBorder : p.fieldBorder)) set];
    [outline stroke];
    NSInteger iconSym = [self leadingIcon];
    if (iconSym >= 0 && NSWidth([self bounds]) >= 48.0) {
        BOOL rtl = LMViewIsRTL(self);
        NSRect b = [self bounds];
        CGFloat side = fieldSearchMode ? 16.0 : 17.0;
        NSRect iconR = LMLogicalRect(b, NSMakeRect(10.0, round(NSMidY(b) - side * 0.5), side, side), rtl);
        unsigned hex = ![self isEnabled] ? p.disabledText : (focus ? p.accentText : p.mutedStrong);
        LMDrawIcon((LMIcon)iconSym, iconR, LMRawColor(hex), rtl);
    }
}
- (NSString *)currentValue {
    return [self currentEditor] ? [[self currentEditor] string] : [self stringValue];
}
- (void)setStringValue:(NSString *)value {
    NSString *safe = value ?: @"";
    [super setStringValue:safe];
    NSText *editor = [self currentEditor];
    if (editor && ![[editor string] isEqualToString:safe]) {
        [editor setString:safe];
    }
}
@end
