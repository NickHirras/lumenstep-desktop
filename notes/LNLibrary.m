// SPDX-License-Identifier: GPL-2.0-or-later
#import "LNLibrary.h"
#import "LNGeometry.h"

NSString *LNID(void) { return [[NSUUID UUID] UUIDString]; }
static id keyOf(NSDictionary *d) { return [d objectForKey:@"id"]; }
static NSArray *items(NSDictionary *n) { return [n objectForKey:@"objects"]; }
static NSDictionary *change(NSDictionary *n, NSString *field, id value) {
    NSMutableDictionary *out = [NSMutableDictionary dictionaryWithDictionary:n];
    [out setObject:value forKey:field];
    [out setObject:LNID() forKey:@"revision"];
    return out;
}
NSDictionary *LNBlank(NSString *title, NSArray *collections) {
    return [NSDictionary dictionaryWithObjectsAndKeys:LNID(),@"id",LNID(),@"revision",
        title,@"title",collections,@"collections",[NSNumber numberWithBool:NO],@"shared",
        @"plain",@"paper",[NSArray array],@"objects",nil];
}
NSDictionary *LNFind(NSArray *library, NSString *key) {
    for (NSDictionary *n in library) if ([keyOf(n) isEqual:key]) return n;
    return nil;
}
NSArray *LNVisible(NSArray *library) {
    NSMutableArray *out = [NSMutableArray array];
    for (NSDictionary *n in library) if (![n objectForKey:@"trash"]) [out addObject:n];
    return out;
}
NSArray *LNChange(NSArray *library, NSString *key, NSString *field, id value) {
    NSMutableArray *out = [NSMutableArray array];
    for (NSDictionary *n in library)
        [out addObject:[keyOf(n) isEqual:key] ? change(n,field,value) : n];
    return out;
}
NSArray *LNReissue(NSArray *snapshot, NSArray *live) {
    NSMutableArray *out = [NSMutableArray array];
    // History restores content, never grants. Undoing a deletion, or redoing
    // a creation, restores the note privately even if it once had access.
    NSMutableSet *allowed = [NSMutableSet set];
    for (NSDictionary *n in live) if (![n objectForKey:@"trash"] && [[n objectForKey:@"shared"] boolValue])
        [allowed addObject:keyOf(n)];
    for (NSDictionary *n in snapshot) {
        BOOL shared = ![n objectForKey:@"trash"] && [allowed containsObject:keyOf(n)];
        [out addObject:change(n,@"shared",[NSNumber numberWithBool:shared])];
    }
    return out;
}
NSArray *LNKeep(NSArray *library, NSString *key, NSArray *selection) {
    NSDictionary *note = LNFind(library,key);
    NSMutableArray *kept = [NSMutableArray array];
    NSSet *ids = [NSSet setWithArray:selection];
    for (NSDictionary *o in items(note)) if ([ids containsObject:keyOf(o)]) [kept addObject:o];
    if (![kept count]) return library;
    NSMutableDictionary *link = [NSMutableDictionary dictionaryWithDictionary:
        LNBlank(@"Linked selection",[note objectForKey:@"collections"])];
    [link setObject:([note objectForKey:@"source"] ?: key) forKey:@"source"];
    [link setObject:[note objectForKey:@"paper"] forKey:@"paper"];
    [link setObject:kept forKey:@"objects"];
    return [[NSArray arrayWithObject:link] arrayByAddingObjectsFromArray:library];
}
NSArray *LNEdit(NSArray *library, NSString *key, NSArray *objects) {
    NSDictionary *note = LNFind(library,key);
    NSString *root = [note objectForKey:@"source"] ?: key;
    if (!note || [items(note) isEqual:objects]) return library;
    BOOL linked = NO;
    for (NSDictionary *n in library) if ([[n objectForKey:@"source"] isEqual:root]) {
        linked = YES; break;
    }
    if (!linked) return LNChange(library,key,@"objects",[NSArray arrayWithArray:LNReconnect(objects)]);
    NSMutableArray *out = [NSMutableArray array];
    NSMutableSet *old = [NSMutableSet set];
    NSMutableDictionary *byID = [NSMutableDictionary dictionary];
    NSMutableArray *added = [NSMutableArray array];
    for (NSDictionary *o in items(note)) [old addObject:keyOf(o)];
    for (NSDictionary *o in objects) {
        [byID setObject:o forKey:keyOf(o)];
        if (![old containsObject:keyOf(o)]) [added addObject:o];
    }
    for (NSDictionary *n in library) {
        if ([keyOf(n) isEqual:key]) {
            [out addObject:change(n,@"objects",[NSArray arrayWithArray:objects])];
        } else if ([keyOf(n) isEqual:root] || [[n objectForKey:@"source"] isEqual:root]) {
            NSMutableArray *result = [NSMutableArray array];
            for (NSDictionary *o in items(n)) {
                id next = [old containsObject:keyOf(o)] ? [byID objectForKey:keyOf(o)] : o;
                if (next) [result addObject:next];
            }
            if ([keyOf(n) isEqual:root]) [result addObjectsFromArray:added];
            [out addObject:[items(n) isEqual:result] ? n : change(n,@"objects",result)];
        } else [out addObject:n];
    }
    NSArray *complete = items(LNFind(out,root));
    NSArray *reconnected = LNReconnect(complete);
    if (complete==reconnected || [complete isEqual:reconnected]) return out;
    for (NSDictionary *o in reconnected) [byID setObject:o forKey:keyOf(o)];
    NSArray *updated = LNChange(out,root,@"objects",reconnected);
    for (NSDictionary *n in out) if ([[n objectForKey:@"source"] isEqual:root]) {
        NSMutableArray *subset = [NSMutableArray array];
        for (NSDictionary *o in items(n)) [subset addObject:[byID objectForKey:keyOf(o)]];
        if (![items(n) isEqual:subset]) updated=LNChange(updated,keyOf(n),@"objects",subset);
    }
    return updated;
}
NSDictionary *LNError(NSString *message) {
    return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:NO],@"ok",message,@"error",nil];
}
BOOL LNLocked(void) {
    NSDictionary *env = [[NSProcessInfo processInfo] environment];
    for (NSString *name in [NSArray arrayWithObjects:@"LUMEN_RUN",@"XDG_RUNTIME_DIR",nil]) {
        NSString *dir = [env objectForKey:name];
        if ([dir length] && [[NSFileManager defaultManager] fileExistsAtPath:
                [dir stringByAppendingPathComponent:@"locked"]]) return YES;
    }
    return NO;
}
static BOOL stringOK(id s, NSUInteger limit) {
    return [s isKindOfClass:[NSString class]] && [s length] <= limit &&
        [s rangeOfString:[NSString stringWithFormat:@"%C",(unichar)0]].location == NSNotFound;
}
static BOOL nonempty(id s, NSUInteger limit) {
    return stringOK(s,limit) && [[s stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]] length];
}
static BOOL matches(NSDictionary *note, NSString *query) {
    if (!query) return YES;
    NSMutableArray *fields = [NSMutableArray arrayWithArray:[note objectForKey:@"collections"]];
    [fields addObject:[note objectForKey:@"title"]];
    for (NSDictionary *o in items(note)) if ([o objectForKey:@"text"]) [fields addObject:[o objectForKey:@"text"]];
    for (NSString *s in fields) if ([s rangeOfString:query options:NSCaseInsensitiveSearch].length) return YES;
    return NO;
}
NSDictionary *LNRead(NSArray *library, NSDictionary *request) {
    NSString *action = [request objectForKey:@"action"];
    BOOL read = [action isEqual:@"read"];
    NSString *query = [action isEqual:@"search"] ? [request objectForKey:@"query"] : nil;
    if ([action isEqual:@"search"] && !nonempty(query,256)) return LNError(@"Enter a search phrase.");
    if (!read && ![action isEqual:@"list"] && !query) return LNError(@"Unknown Notes command.");
    NSMutableArray *rows = [NSMutableArray array];
    for (NSDictionary *n in LNVisible(library)) {
        if ([[request objectForKey:@"agent"] boolValue] && ![[n objectForKey:@"shared"] boolValue]) continue;
        if (read && ![keyOf(n) isEqual:keyOf(request)]) continue;
        if (!matches(n,query)) continue;
        NSMutableDictionary *row = [NSMutableDictionary dictionary];
        for (NSString *k in [NSArray arrayWithObjects:@"id",@"revision",@"title",@"collections",nil])
            [row setObject:[n objectForKey:k] forKey:k];
        if (read) {
            NSMutableArray *content = [NSMutableArray array];
            for (NSDictionary *o in items(n)) {
                NSMutableDictionary *obj = [NSMutableDictionary dictionaryWithDictionary:o];
                [obj removeObjectsForKeys:[NSArray arrayWithObjects:@"points",@"png",@"sourceInk",@"sourceFrame",nil]];
                [content addObject:obj];
            }
            [row setObject:content forKey:@"objects"];
            return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:YES],@"ok",row,@"note",nil];
        }
        [rows addObject:row];
    }
    if (read) return LNError(@"That note is unavailable.");
    return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:YES],@"ok",rows,@"notes",nil];
}
// Only additions can cross the proposal boundary. IDs are always assigned
// here. Drop no unknown properties silently (in particular no file paths).
NSArray *LNAdditions(NSDictionary *request) {
    NSArray *entries = [request objectForKey:@"objects"];
    BOOL draft = [[request objectForKey:@"action"] isEqual:@"draft"];
    if (draft) {
        if (!nonempty([request objectForKey:@"title"],200) || !nonempty([request objectForKey:@"text"],16384)) return nil;
        entries = [NSArray arrayWithObject:[NSDictionary dictionaryWithObjectsAndKeys:
            @"text",@"type",[request objectForKey:@"text"],@"text",
            [NSNumber numberWithInt:42],@"x",[NSNumber numberWithInt:42],@"y",
            [NSNumber numberWithInt:460],@"w",[NSNumber numberWithInt:320],@"h",nil]];
    }
    if (![entries isKindOfClass:[NSArray class]] || ![entries count] || [entries count]>64) return nil;
    NSArray *types = [NSArray arrayWithObjects:@"text",@"check",@"rect",@"ellipse",@"arrow",nil];
    NSArray *geometry = [NSArray arrayWithObjects:@"x",@"y",@"w",@"h",nil];
    NSArray *keys = [geometry arrayByAddingObjectsFromArray:[NSArray arrayWithObjects:@"text",@"checked",@"type",nil]];
    NSMutableArray *out = [NSMutableArray array];
    for (NSDictionary *o in entries) {
        if (![o isKindOfClass:[NSDictionary class]] || ![types containsObject:[o objectForKey:@"type"]]) return nil;
        for (id k in o) if (![keys containsObject:k]) return nil;
        for (id k in geometry) {
            id v = [o objectForKey:k];
            if (![v isKindOfClass:[NSNumber class]] || !strcmp([v objCType],@encode(BOOL)) || !isfinite([v doubleValue]) || fabs([v doubleValue])>100000) return nil;
        }
        if ([o objectForKey:@"text"] && !stringOK([o objectForKey:@"text"],draft ? 16384 : 4096)) return nil;
        NSString *type=[o objectForKey:@"type"];
        BOOL check=[type isEqual:@"check"];
        if (!check && ![type isEqual:@"text"] && [[o objectForKey:@"text"] length]) return nil;
        id checked = [o objectForKey:@"checked"];
        if (checked && !check) return nil;
        if (checked && (![checked isKindOfClass:[NSNumber class]] ||
            strcmp([checked objCType],@encode(BOOL)))) return nil;
        NSMutableDictionary *obj = [NSMutableDictionary dictionaryWithDictionary:o];
        [obj setObject:LNID() forKey:@"id"];
        [obj setObject:[NSNumber numberWithDouble:2] forKey:@"width"];
        [obj setObject:@"#4263EB" forKey:@"color"];
        if (![obj objectForKey:@"text"]) [obj setObject:@"" forKey:@"text"];
        [out addObject:obj];
    }
    return out;
}
