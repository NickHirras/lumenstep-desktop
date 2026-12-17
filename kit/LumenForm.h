// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenKit.h"
#import "LumenLayout.h"

// Import LumenForm.inc in exactly one implementation file per executable.
@class LMForm;
@protocol LMFormDelegate <NSObject>
- (BOOL)form:(LMForm *)form acceptsValue:(NSString *)value forKey:(NSString *)key;
- (void)submitForm:(LMForm *)form;
@end

// A single-column form. Validation is synchronous and must be side-effect free.
// The delegate owns the form. Give each field a unique, stable key.
@interface LMForm : NSScrollView <NSTextFieldDelegate> {
    id<LMFormDelegate> formDelegate;
    NSMutableArray *inputs;
    NSTextField *heading, *result;
    NSButton *submitButton;
    NSMutableArray *buttons;
    NSControl *accessory;
    NSTextField *accessoryHelp;
    NSString *resultExample;
    CGFloat textScale;
    BOOL touch, layingOut, submitting;
}
- (id)initWithFrame:(NSRect)frame title:(NSString *)title action:(NSString *)verb
      resultExample:(NSString *)example delegate:(id<LMFormDelegate>)delegate;
- (NSTextField *)addField:(NSString *)key label:(NSString *)label required:(BOOL)required
                    value:(NSString *)value help:(NSString *)help remedy:(NSString *)remedy;
- (NSTextField *)fieldForKey:(NSString *)key;
- (NSString *)stringForKey:(NSString *)key;
- (void)setTextScale:(CGFloat)scale touch:(BOOL)coarse;
- (void)setLeadingControl:(NSControl *)control help:(NSString *)help;
- (NSButton *)addAction:(NSString *)title target:(id)target selector:(SEL)action;
- (void)submit:(id)sender;
- (void)showResult:(NSString *)message;
@end
