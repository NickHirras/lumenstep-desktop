// SPDX-License-Identifier: GPL-2.0-or-later
#import "LEEditor.h"
#import "../kit/LumenBeside.inc"

// The application delegate owns the session and writer even when its first
// window has closed. Window controllers own views, never private file copies.
@implementation LEEditor (Workspace)
- (LEEditor *)anotherWindow {
    LEEditor *peer = [[LEEditor new] autorelease];
    peer->root = root;
    peer->session = session;
    [peer build];
    return peer;
}
- (void)windowDidBecomeKey:(NSNotification *)note {
    if (strip) [strip syncTabFadeSurface];
    if (!closing && tab) {
        root->front = self;
        pending = YES;
        [self checkDisk];
    }
}
- (void)windowDidResize:(NSNotification *)note { pending = YES; }
- (NSArray *)allTabs {
    NSMutableArray *items = [NSMutableArray array];
    for (LEEditor *peer in root->windows) {
        NSDictionary *frame = [(LEWindow *)peer->window utilityGeometry];
        NSUInteger index = 0;
        for (LETab *item in peer->tabs) {
            [item placeInWindow:peer->windowID index:index++ selected:item == peer->tab geometry:frame];
            [items addObject:item];
        }
    }
    return items;
}
- (void)restoreWindows:(NSArray *)items active:(NSUInteger)index {
    if (![items count]) return;
    NSMutableDictionary *groups = [NSMutableDictionary dictionary];
    LETab *selected = [items objectAtIndex:index];
    for (LETab *item in items) {
        NSString *key = item->windowID ?: @"legacy";
        LEEditor *peer = [groups objectForKey:key];
        if (!peer) {
            peer = [groups count] ? [self anotherWindow] : self;
            [groups setObject:peer forKey:key];
            if (item->windowID) {
                [peer->windowID release];
                peer->windowID = [item->windowID copy];
            }
            if (item->geometry) [(LEWindow *)peer->window restoreUtilityGeometry:item->geometry];
        }
        NSUInteger i = 0;
        for (LETab *other in peer->tabs) if (other->tabIndex <= item->tabIndex) i++;
        [peer->tabs insertObject:item atIndex:i];
        if (item->selectedInWindow || !peer->tab) peer->tab = item;
        if (item == selected) front = peer;
    }
    LEEditor *last = front;
    for (LEEditor *peer in windows) {
        [peer activate:peer == last ? selected : peer->tab];
        if (peer != last) [peer->window orderFront:nil];
    }
    front = last;
}
- (void)retireWindow {
    [[self retain] autorelease];
    closing = YES;
    [self clearSearchActivity];
    [toolbarReveal invalidate];
    [reveal invalidate];
    revision++;
    [queue cancelAllOperations];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [window setDelegate:nil];
    [text setDelegate:nil];
    [root->windows removeObjectIdenticalTo:self];
    if (root->front == self) root->front = [root->windows lastObject];
    [window close];
    if (root->front) {
        if (![root->front->window isMiniaturized]) [root->front->window makeKeyAndOrderFront:nil];
        root->front->pending = YES;
    }
    for (LETab *item in tabs) {
        [item->doc->timer invalidate];
        item->doc->timer = nil;
    }
    // The first controller stays alive as delegate. Retire its view graph too.
    [window autorelease];
    window = nil;
    [queue release]; queue = nil;
    [toolbarReveal release]; toolbarReveal = nil;
    [reveal release]; reveal = nil;
    [tabs release]; tabs = nil;
    [windowID release]; windowID = nil;
    [mode release]; mode = nil;
    [notice release]; notice = nil;
    [historyError release]; historyError = nil;
    [closingRevisions release]; closingRevisions = nil;
    [pageText release]; pageText = nil;
    [matches release]; matches = nil;
    [zeroQuery release]; zeroQuery = nil;
    [markdown release]; markdown = nil;
}
- (void)openWindowFor:(LETab *)item beside:(BOOL)beside {
    if (busy || closingTabs || comparison || (item && ![tabs containsObject:item])) return;
    if (!beside && item && [tabs count] < 2) return;
    LETab *next = beside ? [item linkedView] : item;
    if (!beside || LMCanOpenBeside(window,[window minSize])) {
        LEEditor *peer = [self anotherWindow];
        if (item) {
            [peer->tabs addObject:next];
            if (!beside) {
                NSUInteger index = [tabs indexOfObject:item];
                [tabs removeObjectIdenticalTo:item];
                if (tab == item) {
                    tab = nil;
                    [self activate:[tabs objectAtIndex:MIN(index,[tabs count]-1)]];
                } else [self layout];
                [peer scheduleSave:item];
            }
            [peer activate:next];
        } else [peer command:@"New Tab"];
        [peer->window makeKeyAndOrderFront:nil];
        if (!beside || LMPlaceBeside(window,peer->window,
            [surface userInterfaceLayoutDirection] == NSUserInterfaceLayoutDirectionRightToLeft)) {
            [self checkpoint];
            return;
        }
        peer->tab = nil;
        [peer->tabs removeAllObjects];
        [peer retireWindow];
        [window makeKeyAndOrderFront:nil];
    }
    [tabs insertObject:next atIndex:[tabs indexOfObject:item]+1];
    [self activate:next];
    NSString *reason = @"Side by side unavailable. Opened a linked tab.";
    [self message:reason];
    NSAccessibilityPostNotificationWithUserInfo(text,NSAccessibilityAnnouncementRequestedNotification,
        [NSDictionary dictionaryWithObject:reason forKey:NSAccessibilityAnnouncementKey]);
    [self checkpoint];
}
- (void)refreshPeers:(LEDocument *)document {
    for (LEEditor *peer in root->windows) {
        if (peer == self || !peer->tab) continue;
        if (peer->tab->doc == document) {
            peer->revision++;
            [peer updateMatchCount:peer->text];
            if (!peer->comparison) [peer refresh];
        } else [peer->strip arrange];
    }
}
@end
