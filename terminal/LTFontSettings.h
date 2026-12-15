// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import <Foundation/Foundation.h>

// A terminal process keeps one baseline for zoom and new tabs.
static inline NSDictionary *LTFontSettings(void) {
    static NSDictionary *settings;
    if (!settings) {
        NSString *path=[NSHomeDirectory() stringByAppendingPathComponent:@".config/lumenstep-terminal.json"];
        NSData *bytes=[NSData dataWithContentsOfFile:path];
        id prefs=bytes ? [NSJSONSerialization JSONObjectWithData:bytes options:0 error:NULL] : nil;
        settings=[prefs isKindOfClass:[NSDictionary class]] ? [prefs retain] : [NSDictionary new];
    }
    return settings;
}
static inline CGFloat LTBaseSize(void) {
    id n=[LTFontSettings() objectForKey:@"size"];
    int size=[n isKindOfClass:[NSNumber class]] ? [n intValue] : 13;
    return size>=9 && size<=28 ? size : 13;
}
