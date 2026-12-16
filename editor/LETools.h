// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <AppKit/AppKit.h>

NSArray *LELanguages(void); // first is Plain Text
NSString *LEDetect(NSString *path, NSString *text);
// Names for a tab without a file, taken from its first meaningful line.
NSString *LEScratchTitle(NSString *text);
NSString *LEScratchFilename(NSString *text, NSString *language);
void LEHighlight(NSLayoutManager *layout, NSRange visible, NSString *language, BOOL dark);

NSArray *LELineCommands(void);
NSArray *LEMarkdownCommands(void);
// Returns replacement for *range, expanding it as needed. nil means no change.
NSString *LETransform(NSString *text, NSRange *range, NSString *command);
NSString *LEStripMarkdown(NSString *text);

enum { LECase = 1, LEWord = 2, LERegex = 4, LEWrap = 8, LEPrevious = 16, LEAdvance = 32 };
// Set LEAdvance on repeat to skip the current zero-length match.
// Search from end (or start for previous) of selection. NSNotFound on miss or error.
NSRange LEFind(NSString *text, NSRange selection, NSString *query, NSUInteger flags, NSString **error);
// If requested, initial receives the first match at or after selection.location (or wraps).
// Also appends each nonempty match touching page to ranges as an NSRange, if given.
NSString *LEMatchLabel(NSString *text, NSRange selection, NSString *query, NSUInteger flags,
                       NSRange page, NSMutableData *ranges, NSRange *initial, NSString **error);
// Single replaces only an exact match of selection. All searches the entire document.
// Returns replacement for *range, setting *range to affected span. nil on miss or error.
NSString *LEReplace(NSString *text, NSRange *range, NSString *query, NSString *replacement,
                    NSUInteger flags, BOOL all, NSString **error);
