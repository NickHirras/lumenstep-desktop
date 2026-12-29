// SPDX-License-Identifier: GPL-2.0-or-later
#import "LNBundle.h"
#import "LNExport.h"
#import "LNLibrary.h"
#import "LNKnowledge.h"
#import "LNPages.h"
#import "LNArtboard.h"

// Never archive a manifest. Project only the artwork, in both directions.
// IDs in the file are local to that file. A second import is an independent
// graph, even when the original notes still exist on this computer.
static BOOL nameOK(id s, NSUInteger limit) {
    return [s isKindOfClass:[NSString class]] && [s length] && [s length]<=limit &&
        ![s rangeOfCharacterFromSet:[NSCharacterSet controlCharacterSet]].length;
}
static BOOL number(id n, double low, double high) {
    return [n isKindOfClass:[NSNumber class]] && [n doubleValue]>=low && [n doubleValue]<=high;
}
static BOOL whole(id n, NSInteger low, NSInteger high) {
    return number(n,low,high) && [n doubleValue]==[n integerValue];
}
static BOOL list(id a, NSUInteger limit) {
    return [a isKindOfClass:[NSArray class]] && [a count]<=limit;
}
static void copyFields(NSDictionary *from, NSMutableDictionary *to, NSString *keys) {
    for (NSString *key in [keys componentsSeparatedByString:@" "]) {
        id value=[from objectForKey:key];
        if (value) [to setObject:value forKey:key];
    }
}
static NSDictionary *newIDs(NSArray *rows) {
    NSMutableDictionary *ids=[NSMutableDictionary dictionary];
    for (NSDictionary *row in rows) {
        if (![row isKindOfClass:[NSDictionary class]] || !nameOK(LNKey(row),128) ||
            [ids objectForKey:LNKey(row)]) return nil;
        [ids setObject:LNID() forKey:LNKey(row)];
    }
    return ids;
}

static BOOL copyPage(NSDictionary *note, NSMutableDictionary *out, NSDictionary *layers) {
    NSString *paper=[note objectForKey:@"paper"], *document=[note objectForKey:@"document"];
    NSArray *papers=[@"plain grid ruled dots notebook:plain notebook:grid notebook:ruled notebook:dots notebook:cornell notebook:engineering notebook:music notebook:storyboard notebook:document" componentsSeparatedByString:@" "];
    if (![papers containsObject:paper] || (document && ![[@"pdf image slides code article text"
        componentsSeparatedByString:@" "] containsObject:document])) return NO;
    NSArray *marks=[note objectForKey:@"bookmarks"];
    if (marks && !list(marks,LNPageAtY(1000000))) return NO;
    NSInteger last=0;
    for (NSNumber *mark in marks) {
        if (!whole(mark,last+1,LNPageAtY(1000000))) return NO;
        last=[mark integerValue];
    }
    copyFields(note,out,@"paper pages bookmarks document");
    NSArray *stack=[note objectForKey:@"layers"];
    if (stack && !list(stack,32)) return NO;
    NSMutableArray *result=[NSMutableArray array];
    for (NSDictionary *layer in stack) {
        if (![layer isKindOfClass:[NSDictionary class]] || !nameOK(LNKey(layer),128) ||
            ![layers objectForKey:LNKey(layer)] || !nameOK([layer objectForKey:@"title"],64)) return NO;
        for (NSString *flag in [NSArray arrayWithObjects:@"hidden",@"locked",nil])
            if ([layer objectForKey:flag] && !whole([layer objectForKey:flag],0,1)) return NO;
        if ([layer objectForKey:@"opacity"] && !number([layer objectForKey:@"opacity"],0,1)) return NO;
        NSString *key=[layers objectForKey:LNKey(layer)];
        NSMutableDictionary *row=[NSMutableDictionary dictionaryWithObject:key forKey:@"id"];
        copyFields(layer,row,@"title hidden locked opacity");
        [result addObject:row];
    }
    if ([result count]) [out setObject:result forKey:@"layers"];
    NSString *active=[note objectForKey:@"activeLayer"];
    if (active) {
        if (!nameOK(active,128) || ![layers objectForKey:active]) return NO;
        [out setObject:[layers objectForKey:active] forKey:@"activeLayer"];
    }
    return YES;
}

static BOOL copyReference(NSDictionary *item, NSMutableDictionary *out,
                          NSDictionary *notes, NSDictionary *objects, BOOL reading) {
    NSString *source=[item objectForKey:@"target"], *target=[notes objectForKey:source];
    if (!target) {
        if (reading) return NO;
        [out setObject:@"text" forKey:@"type"];
        [out setObject:@"Linked note outside this notebook" forKey:@"text"];
        return YES;
    }
    NSMutableArray *ids=[NSMutableArray array];
    for (NSString *key in [item objectForKey:@"ids"]) {
        NSString *mapped=[[objects objectForKey:source] objectForKey:key];
        if (mapped) [ids addObject:mapped];
        else if (reading) return NO;
    }
    [out setObject:target forKey:@"target"];
    [out setObject:ids forKey:@"ids"];
    NSString *crop=[item objectForKey:@"crop"];
    if (crop) {
        if (!nameOK(crop,256)) return NO;
        NSRect rect=NSRectFromString(crop);
        if (!(NSWidth(rect)>0 && NSHeight(rect)>0 && fabs(NSMinX(rect))<=1000000 &&
            fabs(NSMinY(rect))<=1000000 && NSWidth(rect)<=1000000 && NSHeight(rect)<=1000000)) return NO;
        [out setObject:NSStringFromRect(rect) forKey:@"crop"];
    }
    return YES;
}

typedef struct {
    NSUInteger objects, pixels, samples, letters, pictures;
} Budget;

static BOOL copyArtwork(NSDictionary *item, NSMutableDictionary *out, Budget *budget) {
    NSString *kind=LNKind(item);
    NSString *color=[item objectForKey:@"color"];
    if (color && ([color length]!=7 || ![color hasPrefix:@"#"] ||
        [[color substringFromIndex:1] rangeOfCharacterFromSet:[[NSCharacterSet
            characterSetWithCharactersInString:@"0123456789abcdefABCDEF"] invertedSet]].length)) return NO;
    if ([item objectForKey:@"width"] && !number([item objectForKey:@"width"],0,1024)) return NO;
    NSNumber *page=[item objectForKey:@"page"];
    if (page && !whole(page,1,LNPageAtY(1000000))) return NO;
    copyFields(item,out,@"color width locked page");
    if ([kind isEqual:@"image"]) {
        // Decode and re-encode even pictures that arrived by paste.
        NSAutoreleasePool *pool=[NSAutoreleasePool new];
        NSString *png=LNCleanPicture([item objectForKey:@"png"],&budget->pixels);
        BOOL ok=png && [png length]<=budget->pictures;
        if (ok) {
            budget->pictures-=[png length];
            [out setObject:png forKey:@"png"];
        }
        [pool drain];
        if (!ok) return NO;
        if ([item objectForKey:@"pixelWidth"] || [item objectForKey:@"pixelHeight"]) {
            if (!whole([item objectForKey:@"pixelWidth"],1,1000000) ||
                !whole([item objectForKey:@"pixelHeight"],1,1000000)) return NO;
            copyFields(item,out,@"pixelWidth pixelHeight");
        }
    } else if ([kind isEqual:@"ink"]) {
        NSUInteger count=[[item objectForKey:@"points"] count];
        if (count>budget->samples) return NO;
        budget->samples-=count;
        copyFields(item,out,@"points marker brush nibAngle smoothing");
    } else {
        NSUInteger length=[[item objectForKey:@"text"] length];
        if (length>budget->letters) return NO;
        budget->letters-=length;
        copyFields(item,out,@"text checked route track");
    }
    return YES;
}

// Bind only labels actually present in authored text. If a label points
// outside this notebook, a fresh, absent target prevents it unexpectedly
// binding to a private local note with the same title on import.
static void copyLabels(NSDictionary *note, NSDictionary *item, NSDictionary *out,
                       NSDictionary *notes, NSMutableDictionary *links, BOOL reading) {
    NSMutableDictionary *targets=[NSMutableDictionary dictionary];
    for (NSString *label in LNWikiLabels([out objectForKey:@"text"])) {
        NSString *old=LNWikiTarget(note,LNKey(item),label);
        NSString *target=old ? [notes objectForKey:old] : nil;
        if (target || reading) [targets setObject:target ?: LNID()
            forKey:[[label precomposedStringWithCanonicalMapping] lowercaseString]];
    }
    if ([targets count]) [links setObject:targets forKey:LNKey(out)];
}

static NSArray *project(NSDictionary *snapshot, BOOL reading) {
    NSArray *notes=[snapshot objectForKey:@"notes"];
    NSString *collection=[snapshot objectForKey:@"collection"];
    if (!list(notes,LNBundleNotes) || ![notes count] || (collection && !nameOK(collection,512))) return nil;
    NSArray *memberships=[NSArray arrayWithObjects:@"Inbox",
        [collection isEqual:@"Inbox"] ? nil : collection,nil];
    NSDictionary *names=newIDs(notes);
    if (!names) return nil;
    Budget budget={20000, 180*1024*1024, 240000, 1024*1024, LNBundleBytes};
    NSMutableDictionary *objectIDs=[NSMutableDictionary dictionary], *layerIDs=[NSMutableDictionary dictionary];
    for (NSDictionary *note in notes) {
        NSArray *items=[note objectForKey:@"objects"];
        if ([note objectForKey:@"trash"] || !nameOK([note objectForKey:@"title"],4096) ||
            !list(items,budget.objects) || !LNValidSnapshot(note)) return nil;
        budget.objects-=[items count];
        NSDictionary *ids=newIDs(items);
        if (!ids) return nil;
        [objectIDs setObject:ids forKey:LNKey(note)];
        NSArray *stack=[note objectForKey:@"layers"];
        NSMutableDictionary *layers=[NSMutableDictionary dictionaryWithDictionary:newIDs(stack)];
        [layers setObject:@"base" forKey:@"base"];
        [layerIDs setObject:layers forKey:LNKey(note)];
    }

    // A linked selection and its original share object identities only if
    // both are in scope. On its own, a selection becomes independent.
    for (NSDictionary *note in notes) {
        NSString *source=[note objectForKey:@"source"];
        if (!source) continue;
        if (!nameOK(source,128)) return nil;
        NSDictionary *original=LNFind(notes,source);
        if (!original && !reading) continue;
        if (!original || [original objectForKey:@"source"]) return nil;
        NSArray *stack=[original objectForKey:@"layers"] ?: [NSArray array];
        if (![stack isEqual:([note objectForKey:@"layers"] ?: [NSArray array])]) return nil;
        [layerIDs setObject:[layerIDs objectForKey:source] forKey:LNKey(note)];
        NSMutableDictionary *ids=[NSMutableDictionary dictionary];
        for (NSDictionary *item in [note objectForKey:@"objects"]) {
            NSString *key=[[objectIDs objectForKey:source] objectForKey:LNKey(item)];
            if (!key) return nil;
            [ids setObject:key forKey:LNKey(item)];
        }
        [objectIDs setObject:ids forKey:LNKey(note)];
    }
    NSMutableArray *result=[NSMutableArray array];
    NSMutableDictionary *canonical=[NSMutableDictionary dictionary];
    for (NSDictionary *note in notes) {
        NSString *title=[note objectForKey:@"title"], *source=[note objectForKey:@"source"];
        NSDictionary *ids=[objectIDs objectForKey:LNKey(note)];
        NSMutableDictionary *out=[NSMutableDictionary dictionaryWithObjectsAndKeys:
            [names objectForKey:LNKey(note)],@"id",title,@"title",nil];
        if (reading) {
            [out setObject:memberships forKey:@"collections"];
            [out setObject:LNID() forKey:@"revision"];
            [out setObject:[NSNumber numberWithBool:NO] forKey:@"shared"];
        }
        BOOL linked=source && [names objectForKey:source];
        if (linked) [out setObject:[names objectForKey:source] forKey:@"source"];
        NSDictionary *layers=[layerIDs objectForKey:LNKey(note)];
        NSMutableDictionary *groups=[NSMutableDictionary dictionary];
        NSMutableDictionary *links=[NSMutableDictionary dictionary];
        if (!copyPage(note,out,layers)) return nil;
        NSMutableArray *items=[NSMutableArray array];
        for (NSDictionary *item in [note objectForKey:@"objects"]) {
            NSString *key=[ids objectForKey:LNKey(item)];
            NSMutableDictionary *row=[NSMutableDictionary dictionaryWithObject:key forKey:@"id"];
            for (NSString *field in [NSArray arrayWithObjects:@"x",@"y",@"w",@"h",nil])
                if (!number([item objectForKey:field],-1000000,1000000)) return nil;
            copyFields(item,row,@"type x y w h");
            if ([LNKind(item) isEqual:@"reference"]) {
                if (!copyReference(item,row,names,objectIDs,reading)) return nil;
            } else if (!copyArtwork(item,row,&budget)) return nil;
            for (NSString *field in [NSArray arrayWithObjects:@"from",@"to",@"anchor",nil]) {
                NSString *old=[item objectForKey:field];
                if (!old) continue;
                if (!nameOK(old,128)) return nil;
                NSString *target=[ids objectForKey:old];
                if (target && ([field isEqual:@"anchor"] || LNConnector(item))) [row setObject:target forKey:field];
            }
            NSString *layer=[item objectForKey:@"layer"];
            if (layer) {
                if (!nameOK(layer,128)) return nil;
                NSString *mapped=[layers objectForKey:layer];
                if (!mapped && !source) return nil;
                if (mapped) [row setObject:mapped forKey:@"layer"];
            }
            NSArray *path=[item objectForKey:@"groups"];
            if (path && !list(path,LNGroupLimit)) return nil;
            for (NSString *group in path) if (!nameOK(group,128)) return nil;
            if (path && [[NSSet setWithArray:path] count]!=[path count]) return nil;
            if ([path count]) [row setObject:LNRemappedGroups(item,groups) forKey:@"groups"];
            copyLabels(note,item,row,names,links,reading);
            if (!linked) [canonical setObject:row forKey:key];
            [items addObject:row];
        }
        [out setObject:items forKey:@"objects"];
        if ([links count]) [out setObject:links forKey:@"wikiLinks"];
        [result addObject:out];
    }
    for (NSMutableDictionary *note in result) if ([note objectForKey:@"source"]) {
        NSMutableArray *items=[NSMutableArray array];
        for (NSDictionary *item in [note objectForKey:@"objects"]) {
            NSDictionary *original=[canonical objectForKey:LNKey(item)];
            if (!original || [[original objectForKey:@"locked"] boolValue]) return nil;
            [items addObject:original];
        }
        [note setObject:items forKey:@"objects"];
    }
    return result;
}

// Bound nesting and container overhead before handing untrusted bytes to
// Foundation's recursive JSON reader. A large image counts as one string.
static BOOL boundedJSON(NSData *data) {
    NSUInteger size=[data length];
    if (!size || size>LNBundleBytes) return NO;
    const uint8_t *bytes=[data bytes];
    NSUInteger depth=0, tokens=0;
    BOOL quoted=NO, ended=NO;
    for (NSUInteger i=0;i<size;i++) {
        uint8_t c=bytes[i];
        if (quoted) {
            if (c=='\\') i++;
            else if (c=='"') quoted=NO;
            else if (c<32) return NO;
            continue;
        }
        if (c==' ' || c=='\n' || c=='\r' || c=='\t') continue;
        if (ended || (!depth && c!='{')) return NO;
        if (c=='"') quoted=YES;
        else if (c=='{' || c=='[') {
            if (++depth>12) return NO;
        } else if (c=='}' || c==']') ended=!--depth;
        if ((c==',' || c==':' || c=='{' || c=='[') && ++tokens>2000000) return NO;
    }
    return ended;
}

NSData *LNBundleExport(NSDictionary *snapshot, NSError **error) {
    if (error) *error=nil;
    NSArray *notes=project(snapshot,NO);
    if (notes) {
        NSMutableDictionary *envelope=[NSMutableDictionary dictionaryWithObjectsAndKeys:
            @"org.lumenstep.notebook",@"format",[NSNumber numberWithInt:1],@"version",notes,@"notes",nil];
        copyFields(snapshot,envelope,@"collection");
        NSData *data=[NSJSONSerialization dataWithJSONObject:envelope options:0 error:NULL];
        if (boundedJSON(data)) return data;
    }
    if (error) *error=[NSError errorWithDomain:@"LumenNotes.Bundle" code:1 userInfo:
        [NSDictionary dictionaryWithObject:@"Couldn’t make an editable notebook. Check the artwork or export fewer notes."
                                    forKey:NSLocalizedDescriptionKey]];
    return nil;
}

NSArray *LNBundleCopies(NSData *data) {
    if (!boundedJSON(data)) return nil;
    @try {
        id book=[NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
        if (![book isKindOfClass:[NSDictionary class]] ||
            ![[book objectForKey:@"format"] isEqual:@"org.lumenstep.notebook"] ||
            !whole([book objectForKey:@"version"],1,1)) return nil;
        return project(book,YES);
    } @catch (NSException *exception) {
        return nil;
    }
}
