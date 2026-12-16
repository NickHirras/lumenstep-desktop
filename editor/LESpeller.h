// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <AppKit/AppKit.h>

// Use on the AppKit thread. Offsets are relative to the current text view.
BOOL LEMisspelled(NSString *word);
NSArray *LESuggestions(NSString *word);
NSRange LEWordAt(NSString *text, NSUInteger offset);
void LESpellHighlight(NSLayoutManager *layout, NSRange visible, BOOL enabled);
