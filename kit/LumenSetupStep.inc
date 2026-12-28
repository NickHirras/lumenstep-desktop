// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenSetupStep.h"
#import "LumenSetup.inc"
#import "LumenForm.inc"

NSString *LMSetupWord(NSDictionary *words, NSString *role) {
    id found = [words objectForKey:role];
    return [found isKindOfClass:[NSString class]] ? found : @"";
}

NSArray *LMSetupWordsMissing(NSDictionary *words, NSArray *roles) {
    NSMutableArray *missing = [NSMutableArray array];
    for (NSString *role in roles) {
        if (![[words objectForKey:role] isKindOfClass:[NSString class]]) [missing addObject:role];
    }
    return missing;
}

// A page's words, with the explanation left out when the app has none.
static LMSetupPage *LMSetupStepPage(NSString *identifier, NSString *title, NSString *message) {
    return [LMSetupPage pageWithIdentifier:identifier title:title message:[message length] ? message : nil];
}

@implementation LMSetupClock
- (id)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    time = [self label:@"" font:LMSetupFont(LMTypeDisplaySize, YES) role:LMSetupRoleInk];
    zone = [self label:@"" font:LMSetupFont(LMTypeHeadingSize, YES) role:LMSetupRoleInk];
    return self;
}
- (void)setTime:(NSString *)clock zone:(NSString *)name {
    if ([[time stringValue] isEqual:clock ?: @""] && [[zone stringValue] isEqual:name ?: @""]) return;
    [time setStringValue:clock ?: @""];
    [time setHidden:![clock length]];
    [zone setStringValue:name ?: @""];
    [zone setFont:LMSetupFont([clock length] ? LMTypeHeadingSize : LMTypeTitleSize, YES)];
    [self arrange];
}
- (CGFloat)heightForWidth:(CGFloat)width {
    BOOL timed = ![time isHidden];
    CGFloat height = timed ? MAX(LMSetupLine(LMTypeDisplayHeight), LMSetupTextHeight([time stringValue], [time font], width)) + LMSpace1 : 0;
    return height + MAX(timed ? LMSetupLine(LMTypeHeadingHeight) : LMSetupLine(LMTypeTitleHeight),
                        LMSetupTextHeight([zone stringValue], [zone font], width));
}
- (void)arrange {
    CGFloat width = NSWidth([self bounds]), y = 0;
    if (![time isHidden]) y = [self place:time x:0 y:y width:width minimum:LMSetupLine(LMTypeDisplayHeight)] + LMSpace1;
    [self place:zone x:0 y:y width:width minimum:[time isHidden] ? LMSetupLine(LMTypeTitleHeight) : LMSetupLine(LMTypeHeadingHeight)];
}
@end

@implementation LMSetupTryField
- (id)initWithTitle:(NSString *)label help:(NSString *)text {
    if (!(self = [super initWithFrame:NSZeroRect])) return nil;
    title = [self label:label font:LMSetupFont(LMTypeLabelSize, NO) role:LMSetupRoleInk];
    help = [self label:text font:LMSetupFont(LMTypeCaptionSize, NO) role:LMSetupRoleMuted];
    LMLabeledField *entry = [[[LMLabeledField alloc] initWithFrame:NSZeroRect] autorelease];
    [entry setFieldLabel:title];
    [entry setFont:LMSetupFont(LMTypeLabelSize, NO)];
    field = entry;
    [self addSubview:field];
    [self recolor:nil];
    return self;
}
- (NSTextField *)field { return field; }
- (CGFloat)lmFieldHeight { return MAX(LMSizeControl, LMSetupLine(LMTypeLabelHeight) + LMSpace3); }
- (void)recolor:(NSNotification *)note {
    [super recolor:note];
    LMPalette p = LMPaletteCurrent();
    [field setTextColor:LMRawColor(p.ink)];
    [field setBackgroundColor:LMRawColor(p.controlBg)];
}
- (CGFloat)heightForWidth:(CGFloat)width {
    return LMSetupLine(LMTypeLabelHeight) + LMSpace1 + [self lmFieldHeight] + LMSpace1
        + MAX(LMSetupLine(LMTypeCaptionHeight), LMSetupTextHeight([help stringValue], [help font], width));
}
- (void)arrange {
    CGFloat width = NSWidth([self bounds]);
    [title setFrame:NSMakeRect(0, 0, width, LMSetupLine(LMTypeLabelHeight))];
    [field setFrame:NSMakeRect(0, LMSetupLine(LMTypeLabelHeight) + LMSpace1, width, [self lmFieldHeight])];
    [self place:help x:0 y:NSMaxY([field frame]) + LMSpace1 width:width minimum:LMSetupLine(LMTypeCaptionHeight)];
}
@end

@implementation LMSetupFormPane
- (id)initWithForm:(LMForm *)value {
    if (!(self = [super initWithFrame:NSZeroRect])) return nil;
    form = value;
    [form setTextScale:LMSetupTextScale() touch:NO];
    [self addSubview:form];
    waiting = [[[LMSetupWaiting alloc] initWithFrame:NSZeroRect] autorelease];
    [waiting setHidden:YES];
    [self addSubview:waiting];
    status = [self label:@"" font:LMSetupFont(LMTypeLabelSize, NO) role:LMSetupRoleMuted];
    return self;
}
- (LMForm *)form { return form; }
- (BOOL)isWaiting { return ![waiting isHidden]; }
- (void)setWaiting:(NSString *)reason {
    if (reason) [status setStringValue:@""];
    [waiting setReason:reason working:reason != nil];
    [waiting setHidden:reason == nil];
    [self arrange];
    [self fitPage];
}
- (void)setStatus:(NSString *)message attention:(BOOL)attention {
    [self setWaiting:nil];
    [status setStringValue:message ?: @""];
    [self setRole:attention ? LMSetupRoleAttention : LMSetupRoleMuted forLabel:status];
    [self arrange];
    [self fitPage];
    if ([message length]) [status scrollRectToVisible:[status bounds]];
    LMSetupAnnounce(status, message);
}
// Under the form: the wait, or a sentence, whole.
- (CGFloat)lmStatusHeightForWidth:(CGFloat)width {
    CGFloat said = [[status stringValue] length]
        ? LMSetupTextHeight([status stringValue], [status font], width) : 0;
    return MAX(MAX(LMSizeLoadingContainer, said), [waiting isHidden] ? 0 : [waiting heightForWidth:width]);
}
// All of the form, so that one thing scrolls and not a form inside a page.
- (CGFloat)lumenSetupLeastHeightForWidth:(CGFloat)width {
    CGFloat least = [form contentHeightForWidth:width] + LMSpace2 + [self lmStatusHeightForWidth:width];
    if (width != NSWidth([self bounds])) [form contentHeight];
    return least;
}
- (void)arrange {
    NSRect b = [self bounds];
    CGFloat room = [self lmStatusHeightForWidth:NSWidth(b)], line = room + LMSpace2;
    [form setFrame:NSMakeRect(0, 0, NSWidth(b), MAX(1, NSHeight(b) - line))];
    [waiting setFrame:NSMakeRect(0, NSHeight(b) - room, NSWidth(b), room)];
    // The sentence is read with the answer it is about, so it sits under the
    // last field, and at the foot of the pane only where the form scrolls.
    CGFloat under = MIN(NSHeight(b) - room, [form contentHeight] + LMSpace2);
    [status setFrame:NSMakeRect(0, under, NSWidth(b), room)];
}
@end
