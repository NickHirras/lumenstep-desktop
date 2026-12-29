// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <Foundation/Foundation.h>

// Shared by the creator and the opener. Only a Recorder ID can follow the
// scheme. Never interpret note content as a path, a search or a launch flag.
#define LNRecordingScheme @"lumen-recording:"
static inline BOOL LNIsRecordingURI(NSString *uri) {
    if (![uri isKindOfClass:[NSString class]] || ![uri hasPrefix:LNRecordingScheme]) return NO;
    NSUInteger start = [LNRecordingScheme length], end = [uri length];
    if (end <= start || end - start > 255) return NO;
    for (NSUInteger i = start; i < end; i++) {
        unichar c = [uri characterAtIndex:i];
        if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')) continue;
        if (i == start || (c != '-' && c != '_')) return NO;
    }
    return YES;
}

// Call on the main thread. The owner receives -jobMessage: on the main thread.
void LNOpenRecording(NSString *uri, id owner);

// Worker thread only. Returns nil on launch or a message for the owner.
NSString *LNLaunchRecording(NSString *uri);
