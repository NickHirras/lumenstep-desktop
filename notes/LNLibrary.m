// SPDX-License-Identifier: GPL-2.0-or-later
#import "LNLibrary.h"
#import "LNRecognition.h"
#import "LNArtboard.h"

NSString *LNID(void) { return [[NSUUID UUID] UUIDString]; }
static id keyOf(NSDictionary *d) { return [d objectForKey:@"id"]; }
static NSArray *items(NSDictionary *n) { return [n objectForKey:@"objects"]; }
static NSDictionary *change(NSDictionary *n, NSString *field, id value) {
    NSMutableDictionary *out = [NSMutableDictionary dictionaryWithDictionary:n];
    [out setObject:value forKey:field];
    // Deleting even one stroke can change a word, including through a
    // linked note. Moves and resizes preserve identity and the reading.
    if ([field isEqual:@"objects"] && [LNHandwriting(n) count] && !LNPreservesInk(items(n),value)) {
        NSMutableDictionary *live = [NSMutableDictionary dictionary];
        for (NSDictionary *item in value)
            if (LNIsHandwritingStroke(item)) [live setObject:item forKey:keyOf(item)];
        for (NSDictionary *old in items(n)) {
            NSDictionary *next = [live objectForKey:keyOf(old)];
            if (next && next!=old && [[old objectForKey:@"points"] count]!=[[next objectForKey:@"points"] count])
                [live removeObjectForKey:keyOf(old)];
        }
        NSMutableArray *kept = [NSMutableArray array];
        for (id entry in LNHandwriting(n)) {
            if (![entry isKindOfClass:[NSDictionary class]]) continue;
            id keys = [entry objectForKey:@"ids"];
            if (![keys isKindOfClass:[NSArray class]] || ![keys count]) continue;
            BOOL complete = YES;
            for (NSString *key in keys) if (![live objectForKey:key]) { complete = NO; break; }
            if (complete) [kept addObject:entry];
        }
        [out setObject:kept forKey:@"handwriting"];
    }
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
    for (NSString *field in [NSArray arrayWithObjects:@"layers",@"activeLayer",nil])
        if ([note objectForKey:field]) [link setObject:[note objectForKey:field] forKey:field];
    [link setObject:kept forKey:@"objects"];
    return [[NSArray arrayWithObject:link] arrayByAddingObjectsFromArray:library];
}
NSArray *LNEdit(NSArray *library, NSString *key, NSArray *objects) {
    NSDictionary *note = LNFind(library,key);
    NSString *root = [note objectForKey:@"source"] ?: key;
    if (!note || [items(note) isEqual:objects]) return library;
    // Underlays always paint first. Even Send to Back, a lasso or a linked
    // selection cannot replace a source page or bury ink underneath it.
    if ([note objectForKey:@"document"]) {
        NSMutableArray *ordered=[NSMutableArray array];
        for (NSDictionary *o in items(note))
            if ([[o objectForKey:@"locked"] boolValue]) [ordered addObject:o];
        for (NSDictionary *o in objects)
            if (![[o objectForKey:@"locked"] boolValue]) [ordered addObject:o];
        if ([items(note) isEqual:ordered]) return library;
        objects=ordered;
    }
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
static BOOL publicText(NSDictionary *o) {
    return [LNKind(o) isEqual:@"text"] || [LNKind(o) isEqual:@"check"] || LNShape(o) || LNConnector(o);
}
static BOOL matches(NSDictionary *note, NSString *query, BOOL local) {
    if (!query || (local && LNHandwritingMatch(note,query))) return YES;
    NSMutableArray *fields = [NSMutableArray arrayWithArray:[note objectForKey:@"collections"]];
    [fields addObject:[note objectForKey:@"title"]];
    for (NSDictionary *o in (local ? items(note) : LNVisibleArtwork(note))) if ((local || publicText(o)) && [o objectForKey:@"text"])
        [fields addObject:[o objectForKey:@"text"]];
    for (NSString *s in fields) if ([s rangeOfString:query options:NSCaseInsensitiveSearch].length) return YES;
    return NO;
}
// Project only public scalar fields. Live references, private ink, future
// metadata and endpoints outside this particular view stay in Notes.
NSArray *LNSharedObjects(NSArray *objects) {
    NSMutableDictionary *byID=[NSMutableDictionary dictionary];
    for (NSDictionary *o in objects) [byID setObject:o forKey:LNKey(o)];
    NSArray *fields=[@"id type x y w h color width locked page" componentsSeparatedByString:@" "];
    NSArray *ends=[NSArray arrayWithObjects:@"from",@"to",nil];
    NSMutableArray *out=[NSMutableArray array];
    for (NSDictionary *o in objects) {
        NSMutableDictionary *row=[NSMutableDictionary dictionary];
        for (NSString *key in fields) {
            id value=[o objectForKey:key];
            if ([value isKindOfClass:[NSString class]] || [value isKindOfClass:[NSNumber class]])
                [row setObject:value forKey:key];
        }
        id text=[o objectForKey:@"text"], checked=[o objectForKey:@"checked"];
        if (publicText(o) && [text isKindOfClass:[NSString class]]) [row setObject:text forKey:@"text"];
        if ([LNKind(o) isEqual:@"check"] && [checked isKindOfClass:[NSNumber class]])
            [row setObject:checked forKey:@"checked"];
        id author=[o objectForKey:@"attribution"], anchor=[o objectForKey:@"anchor"];
        if ([author isEqual:@"Assistant"] || [author isEqual:@"Ink conversion"])
            [row setObject:author forKey:@"attribution"];
        if (anchor && [byID objectForKey:anchor]) [row setObject:anchor forKey:@"anchor"];
        if (LNConnector(o)) {
            for (NSString *key in ends) {
                id endpoint=[o objectForKey:key];
                if (endpoint && LNShape([byID objectForKey:endpoint])) [row setObject:endpoint forKey:key];
            }
            if ([[o objectForKey:@"route"] isEqual:@"elbow"]) [row setObject:@"elbow" forKey:@"route"];
            id track=[o objectForKey:@"track"];
            if ([track isKindOfClass:[NSNumber class]]) [row setObject:track forKey:@"track"];
        }
        [out addObject:row];
    }
    return out;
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
        if (!matches(n,query,![[request objectForKey:@"agent"] boolValue])) continue;
        NSMutableDictionary *row = [NSMutableDictionary dictionary];
        for (NSString *k in [NSArray arrayWithObjects:@"id",@"revision",@"title",@"collections",nil])
            [row setObject:[n objectForKey:k] forKey:k];
        if (read) {
            NSMutableArray *content = [NSMutableArray array];
            if ([[request objectForKey:@"agent"] boolValue]) [content addObjectsFromArray:LNSharedObjects(LNVisibleArtwork(n))];
            else for (NSDictionary *o in items(n)) {
                NSMutableDictionary *obj = [NSMutableDictionary dictionaryWithDictionary:o];
                [obj removeObjectsForKeys:[NSArray arrayWithObjects:@"points",@"png",@"sourceInk",@"sourceFrame",@"target",@"ids",@"crop",nil]];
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
// IDs for additions are always assigned here. Drop no unknown properties
// silently (in particular no file paths).
#import "LNDiagram.h"

static BOOL drawingNumber(id n, double low, double high) {
    return [n isKindOfClass:[NSNumber class]] && strcmp([n objCType],@encode(BOOL)) &&
        isfinite([n doubleValue]) && [n doubleValue]>=low && [n doubleValue]<=high;
}
static BOOL drawingColor(id color) {
    if (!stringOK(color,7) || [color length]!=7 || ![color hasPrefix:@"#"]) return NO;
    NSCharacterSet *hex = [NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdefABCDEF"];
    return [[color substringFromIndex:1] rangeOfCharacterFromSet:[hex invertedSet]].location==NSNotFound;
}
static BOOL drawingBool(id n) {
    return [n isKindOfClass:[NSNumber class]] && !strcmp([n objCType],@encode(BOOL));
}
static BOOL allowedFields(NSDictionary *request, NSString *names) {
    NSArray *keys = [names componentsSeparatedByString:@" "];
    for (id k in request) if (![keys containsObject:k]) return NO;
    return YES;
}

// Updates and additions share the same value limits. An update only
// validates fields it changes. Attached coordinates follow the nodes.
static BOOL validDrawing(NSDictionary *o, NSDictionary *old, BOOL draft) {
    NSDictionary *target = old ?: o;
    if (!publicText(target) || [[target objectForKey:@"locked"] boolValue]) return NO;
    for (id key in [NSArray arrayWithObjects:@"x",@"y",@"w",@"h",nil]) {
        id value = [o objectForKey:key];
        if (old && !value) continue;
        if ([old objectForKey:@"from"] || [old objectForKey:@"to"] || !drawingNumber(value,-100000,100000)) return NO;
    }
    id text = [o objectForKey:@"text"], checked = [o objectForKey:@"checked"], color = [o objectForKey:@"color"];
    if (text && !stringOK(text,draft ? 16384 : 4096)) return NO;
    if ([text length] && (LNConnector(target) || LNShape(target)) &&
        !LNDiagramLabel(text,LNConnector(target) ? 32 : 80)) return NO;
    if (checked && (![LNKind(target) isEqual:@"check"] || !drawingBool(checked))) return NO;
    return !color || drawingColor(color);
}

NSDictionary *LNPatchedObject(NSDictionary *old, NSDictionary *update) {
    if (![update isKindOfClass:[NSDictionary class]] || ![LNKey(old) isEqual:LNKey(update)] ||
        !allowedFields(update,@"id text checked color x y w h") || !validDrawing(update,old,NO)) return nil;
    NSMutableDictionary *next = [NSMutableDictionary dictionaryWithDictionary:old];
    [next addEntriesFromDictionary:update];
    return [next isEqual:old] ? nil : next;
}

static NSArray *additions(NSArray *entries, BOOL draft, NSDictionary *existingByID);

NSArray *LNAdditions(NSDictionary *request) {
    if (![request isKindOfClass:[NSDictionary class]]) return nil;
    NSString *action = [request objectForKey:@"action"];
    BOOL draft = [action isEqual:@"draft"], diagram = [action isEqual:@"diagram"];
    NSString *fields = draft ? @"action agent title text inbox" : diagram ? @"action agent title nodes edges id revision" :
        [action isEqual:@"compose"] ? @"action agent title objects" :
        [action isEqual:@"propose"] ? @"action agent id revision objects" : nil;
    if (!fields || !allowedFields(request,fields)) return nil;
    id agent = [request objectForKey:@"agent"], inbox = [request objectForKey:@"inbox"];
    if ((agent && !drawingBool(agent)) || (inbox && ([agent boolValue] || !drawingBool(inbox)))) return nil;
    if (![action isEqual:@"propose"] && !nonempty([request objectForKey:@"title"],200)) return nil;
    id target = [request objectForKey:@"id"], revision = [request objectForKey:@"revision"];
    if ((target || revision) && (!nonempty(target,128) || !nonempty(revision,128))) return nil;
    if (diagram) return LNLayoutDiagram([request objectForKey:@"nodes"],[request objectForKey:@"edges"]);

    NSArray *entries = [request objectForKey:@"objects"];
    if (draft) {
        if (!nonempty([request objectForKey:@"text"],16384)) return nil;
        entries = [NSArray arrayWithObject:[NSDictionary dictionaryWithObjectsAndKeys:
            @"text",@"type",[request objectForKey:@"text"],@"text",
            [NSNumber numberWithInt:42],@"x",[NSNumber numberWithInt:42],@"y",
            [NSNumber numberWithInt:460],@"w",[NSNumber numberWithInt:320],@"h",nil]];
    }
    return additions(entries,draft,nil);
}

NSArray *LNLinkedAdditions(NSArray *entries, NSDictionary *existingByID) {
    return additions(entries,NO,existingByID);
}

static NSArray *additions(NSArray *entries, BOOL draft, NSDictionary *existingByID) {
    if (![entries isKindOfClass:[NSArray class]] || ![entries count] || [entries count]>64) return nil;
    NSMutableDictionary *names = [NSMutableDictionary dictionary];
    NSMutableArray *out = [NSMutableArray array];
    // Register every key before resolving endpoints. Agents can choose paint
    // order independently of which objects happen to reference each other.
    for (NSDictionary *o in entries) {
        if (![o isKindOfClass:[NSDictionary class]] ||
            !allowedFields(o,@"type x y w h text checked key color width route from to")) return nil;
        NSString *kind = LNKind(o), *key = [o objectForKey:@"key"];
        if (!validDrawing(o,nil,draft)) return nil;
        BOOL writing = [kind isEqual:@"check"] || [kind isEqual:@"text"];
        id text = [o objectForKey:@"text"];
        id width = [o objectForKey:@"width"], color = [o objectForKey:@"color"], route = [o objectForKey:@"route"];
        if (width && (writing || !drawingNumber(width,1,16))) return nil;
        if (route && (![kind isEqual:@"arrow"] || ![route isEqual:@"elbow"])) return nil;
        if (key && (!LNDiagramKey(key) || [names objectForKey:key] || [existingByID objectForKey:key])) return nil;
        NSMutableDictionary *item = [NSMutableDictionary dictionaryWithDictionary:o];
        [item removeObjectForKey:@"key"];
        [item setObject:LNID() forKey:@"id"];
        if (!width) [item setObject:[NSNumber numberWithInt:2] forKey:@"width"];
        if (!color) [item setObject:[NSString stringWithFormat:@"#%06X",LMAccentSeed] forKey:@"color"];
        if (!text && writing) [item setObject:@"" forKey:@"text"];
        if (!writing && ![text length]) [item removeObjectForKey:@"text"];
        if (key) [names setObject:item forKey:key];
        [out addObject:item];
    }
    NSMutableArray *resolved = [NSMutableArray array];
    for (NSMutableDictionary *item in out) {
        NSDictionary *from = nil, *to = nil;
        for (NSString *end in [NSArray arrayWithObjects:@"from",@"to",nil]) {
            NSString *key = [item objectForKey:end];
            if (!key) continue;
            if (!LNConnector(item) || !LNDiagramKey(key)) return nil;
            NSDictionary *shape = [names objectForKey:key] ?: [existingByID objectForKey:key];
            if (!LNShape(shape)) return nil;
            if ([end isEqual:@"from"]) from = shape; else to = shape;
        }
        if (from && from == to) return nil;
        [resolved addObject:(from || to) ? LNAttach(item,from,to) : item];
    }
    return resolved;
}
