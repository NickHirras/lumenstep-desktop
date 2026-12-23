// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenKit.h"
#import "LumenTokens.h"

// Use the visible label as the single source of the field's accessible name.
// A Gorm archive can connect fieldLabel just like a programmatic form.
@interface LMLabeledField : NSTextField {
@public
    IBOutlet NSTextField *fieldLabel;
}
- (void)setFieldLabel:(NSTextField *)value;
- (NSString *)currentValue;
@end

@implementation LMLabeledField
- (void)setFieldLabel:(NSTextField *)value {
    [value retain];
    [fieldLabel release];
    fieldLabel = value;
}
- (void)dealloc {
    [fieldLabel release];
    [super dealloc];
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
    NSBezierPath *outline = [NSBezierPath bezierPathWithRoundedRect:
        NSInsetRect([self bounds], stroke / 2, stroke / 2)
        xRadius:LMRadiusControl yRadius:LMRadiusControl];
    [outline setLineWidth:stroke];
    [LMRawColor(focus ? p.accentText :
        (p.dark ? LMPaletteDarkOutline : LMPaletteLightOutline)) set];
    [outline stroke];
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
