// SPDX-License-Identifier: GPL-2.0-or-later
// A private, atomically replaced snapshot. Read it on demand so a running
// app sees a new binding the next time someone asks for a menu.
#pragma once
#import <AppKit/AppKit.h>
#include <sys/stat.h>

static inline NSDictionary *LMShortcutSnapshot(void) {
    const char *runtime=getenv("LUMEN_RUN") ?: getenv("XDG_RUNTIME_DIR");
    if (!runtime) return nil;
    NSString *path=[NSString stringWithFormat:@"%s/input-config/shortcuts.json",runtime];
    struct stat info;
    if (stat([path fileSystemRepresentation],&info) || !S_ISREG(info.st_mode) || info.st_size>131072) return nil;
    static NSDictionary *snapshot;
    static struct stat last;
    if (!snapshot || last.st_ino!=info.st_ino || last.st_mtim.tv_sec!=info.st_mtim.tv_sec ||
        last.st_mtim.tv_nsec!=info.st_mtim.tv_nsec) {
        NSData *data=[NSData dataWithContentsOfFile:path];
        id fresh=data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
        if (![fresh isKindOfClass:[NSDictionary class]]) return nil;
        [snapshot release]; snapshot=[fresh retain]; last=info;
    }
    return snapshot;
}

static inline NSString *LMDesktopShortcut(NSString *name, NSString *fallback) {
    id keys=[LMShortcutSnapshot() objectForKey:name];
    if (![keys isKindOfClass:[NSArray class]]) return fallback;
    if (![keys count]) return @"";
    id first=[keys firstObject];
    return [first isKindOfClass:[NSString class]] && [first length]<=32 ? first : fallback;
}

// nil means this belongs to the app. An empty string means explicitly off.
static inline NSString *LMMenuDesktopShortcut(SEL action) {
    if (!action) return nil;
    if (sel_isEqual(action,@selector(lumenPasteFromHistory:))) return LMDesktopShortcut(@"clipboard",@"Super+V");
    if (sel_isEqual(action,@selector(lumenQuickInsert:))) return LMDesktopShortcut(@"quick-insert",@"Super+.");
    if (sel_isEqual(action,@selector(lumenShowActions:))) return LMDesktopShortcut(@"actions",@"Super+/");
    return nil;
}
