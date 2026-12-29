// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <AppKit/AppKit.h>
#import "LNLibrary.h"
#import "../kit/LumenNotesReference.h"

static inline NSArray *LNDropTypes(void) {
    return [NSArray arrayWithObjects:NSFilenamesPboardType, NSStringPboardType, nil];
}

static inline NSDragOperation LNDropOperation(id<NSDraggingInfo> sender) {
    // Wayland offers only the type until the user releases a text drag.
    if (!([sender draggingSourceOperationMask] & NSDragOperationCopy) || LNLocked() ||
        ![[sender draggingPasteboard] availableTypeFromArray:LNDropTypes()]) return NSDragOperationNone;
    return NSDragOperationCopy;
}

static inline NSArray *LNDropRequests(NSPasteboard *board) {
    if (LNLocked()) return nil;
    // Validate the entire offer before creating the first note. Never fall
    // back to the text representation of a rejected file list.
    if ([[board types] containsObject:NSFilenamesPboardType]) {
        NSArray *paths = [board propertyListForType:NSFilenamesPboardType];
        if (![paths isKindOfClass:[NSArray class]] || ![paths count] || [paths count] > 16) return nil;
        NSMutableArray *items = [NSMutableArray array];
        for (NSString *path in paths) {
            NSDictionary *item = LMNotesFileReference(path);
            if (!item) return nil;
            [items addObject:item];
        }
        return items;
    }
    NSString *text = [board stringForType:NSStringPboardType];
    if (![text isKindOfClass:[NSString class]] || [text length] > 65536 ||
        [text rangeOfString:[NSString stringWithFormat:@"%C", (unichar)0]].length ||
        ![[text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] length]) return nil;
    return [NSArray arrayWithObject:[NSDictionary dictionaryWithObjectsAndKeys:
        @"capture", @"action", @"text", @"kind", text, @"text", nil]];
}
