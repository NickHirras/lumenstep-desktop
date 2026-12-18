// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenKit.h"

// A bounded slider with one keyboard, assistive and AppKit action path.
@interface LMValueSlider : NSSlider
- (double)lumenAccessibilityStep;
- (BOOL)lumenAccessibilitySetValue:(double)value;
- (BOOL)adjustForKey:(unichar)key;
@end
