// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenKit.h"
#import "LumenLayout.h"
#import "LumenScroll.h"

// An immutable snapshot of local, plain-text content. Keys survive title
// changes and reordering. One LMReader owns the navigation of one window.
@interface LMArticle : NSObject {
    NSString *key, *title, *body;
}
+ (instancetype)articleWithKey:(NSString *)identifier title:(NSString *)heading body:(NSString *)text;
- (NSString *)key;
- (NSString *)title;
- (NSString *)body;
@end

// Import LumenReader.inc once per executable. No loading or I/O in the view.
@interface LMReader : NSView {
    NSArray *articles;
    NSString *selectedKey, *sample;
    NSTableView *list;
    NSTextView *text;
    LMScrollView *collection, *reader;
    NSTextField *heading, *title;
    NSButton *back;
    LMPane page;
    CGFloat scale;
    NSUInteger anchor;
    CGFloat anchorOffset, restoredY;
    BOOL rtl, updating;
}
- (instancetype)initWithFrame:(NSRect)frame title:(NSString *)name readingSample:(NSString *)measure;
- (void)setArticles:(NSArray *)items;
- (NSString *)selectedKey;
- (BOOL)selectKey:(NSString *)key;
- (void)setTextScale:(CGFloat)value rightToLeft:(BOOL)mirror;
- (NSTableView *)listView;
- (NSTextView *)textView;
- (NSString *)backTitle;
- (void)showReader:(id)sender;
- (void)showList:(id)sender;
- (BOOL)validateMenuItem:(id<NSMenuItem>)item;
@end
