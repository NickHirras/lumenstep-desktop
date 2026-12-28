// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import "LMDictStore.h"
#import "LMDictHistory.h"
#import "LMDictFormatter.h"
#import "../kit/LumenScroll.h"
#import "../kit/LumenLayout.h"

@class LMUtilityWindow, LMBarField, LMPillMark, LMChoice, LMLoadingIndicator, LMTransferStatus, LMDictList, LMDictBarButton;
typedef enum { Search, History, Favorites, Links } LMDictTab;

@interface LMDictController : NSObject {
    LMUtilityWindow *window;
    NSView *surface;
    LMBarField *field;
    LMChoice *scope, *sections;
    LMDictBarButton *back, *forward, *browse, *random, *star, *copyButton, *clear, *smaller, *larger, *actual;
    LMDictBarButton *tabs[4];
    LMPillMark *mark;
    LMLoadingIndicator *progress;
    LMTransferStatus *status;
    LMScrollView *sidebar, *reader;
    LMDictList *list;
    NSTextView *text;
    LMDictStore *store;
    LMDictHistory *history;
    NSOperationQueue *worker;
    NSDictionary *request;
    NSArray *hits, *links, *definitions;
    NSString *word, *source, *query, *message, *pendingWord;
    CGFloat scale, zoom, scroll[4];
    LMTextAnchor anchor;
    LMDictTab tab, previousTab;
    LMPane page;
    BOOL submitted, closing, compact, discard, editingQuery, suggesting;
    BOOL animatingTab, progressVisible, progressScheduled, resizingSurface;
}
- (NSDictionary *)lumenMCPContext;
- (NSDictionary *)lumenMCPPerform:(NSString *)operation arguments:(NSDictionary *)args;
- (void)showWindow;
- (void)finish;
- (BOOL)prepareToQuit;
- (void)printDefinition:(id)sender;
- (LMDictStore *)store;
@end
