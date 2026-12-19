// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenBeside.h"
#import <GNUstepGUI/GSDisplayServer.h>

@interface GSDisplayServer (LMBeside)
- (BOOL)lumenSplitWindow:(int)source withWindow:(int)target
           sourceMinimum:(NSSize)sourceMinimum targetMinimum:(NSSize)targetMinimum
             rightToLeft:(BOOL)rtl;
@end

static BOOL LMSplitWindows(NSWindow *source, NSWindow *target, NSSize minimum, BOOL rtl)
{
    GSDisplayServer *server = GSCurrentServer();
    if (![source isVisible] || [source isMiniaturized] ||
        ![server respondsToSelector:@selector(lumenSplitWindow:withWindow:sourceMinimum:targetMinimum:rightToLeft:)])
        return NO;
    return [server lumenSplitWindow:(int)[source windowNumber]
                         withWindow:target ? (int)[target windowNumber] : 0
                      sourceMinimum:[source minSize] targetMinimum:minimum rightToLeft:rtl];
}

BOOL LMCanOpenBeside(NSWindow *source, NSSize targetMinimum)
{
    return LMSplitWindows(source, nil, targetMinimum, NO);
}

BOOL LMPlaceBeside(NSWindow *source, NSWindow *target, BOOL rightToLeft)
{
    if (source == target || ![target isVisible] || [target isMiniaturized]) return NO;
    return LMSplitWindows(source, target, [target minSize], rightToLeft);
}
