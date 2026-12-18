// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import "LMDictStore.h"
#import "LMDictHistory.h"
#import "LMDictFormatter.h"
#import "../kit/LumenScroll.h"
#import "../kit/LumenLayout.h"

@class LMUtilityWindow, LMBarButton, LMBarField, LMBarMark, LMChoice, LMTransferStatus, LMDictList;
typedef enum { Search, History, Favorites, Links } LMDictTab;

@interface LMDictController : NSObject {
    LMUtilityWindow *window;
    NSView *surface;
    LMBarField *field;
    LMChoice *scope, *sections;
    LMBarButton *back, *forward, *browse, *random, *star, *copyButton, *clear, *smaller, *larger, *actual;
    LMBarButton *tabs[4];
    LMBarMark *mark;
    LMTransferStatus *status;
    LMScrollView *sidebar, *reader;
    LMDictList *list;
    NSTextView *text;
    LMDictStore *store;
    LMDictHistory *history;
    NSOperationQueue *worker;
    NSDictionary *request;
    NSArray *hits, *links, *definitions;
    NSString *word, *source, *query, *message;
    CGFloat scale, zoom, scroll[4];
    LMTextAnchor anchor;
    LMDictTab tab, previousTab;
    LMPane page;
    BOOL submitted, closing, compact, discard, editingQuery;
}
- (void)showWindow;
- (void)finish;
- (BOOL)prepareToQuit;
- (LMDictStore *)store;
@end
