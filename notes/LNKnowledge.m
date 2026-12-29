// SPDX-License-Identifier: GPL-2.0-or-later
#import "LNKnowledge.h"
#import "LNCollections.h"
#import "LNLibrary.h"
#import "LNRecognition.h"

static NSString *keyOf(NSDictionary *row) { return [row objectForKey:@"id"]; }
static NSArray *items(NSDictionary *note) { return [note objectForKey:@"objects"]; }
static BOOL string(id value) { return [value isKindOfClass:[NSString class]] && [value length]; }
static NSString *trim(NSString *text) {
    return [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}
static NSString *normalized(NSString *label) {
    return [[trim(label) precomposedStringWithCanonicalMapping] lowercaseString];
}

NSArray *LNWikiRanges(NSString *text) {
    if (!string(text) || ![text containsString:@"[["]) return [NSArray array];
    NSMutableArray *ranges = [NSMutableArray array];
    NSCharacterSet *lineBreaks = [NSCharacterSet newlineCharacterSet];
    NSCharacterSet *controls = [NSCharacterSet controlCharacterSet];
    // Restart at an inner opening bracket, so an unfinished link cannot
    // swallow the next one. A link never spans lines.
    NSUInteger start = NSNotFound;
    for (NSUInteger i=0; i<[text length]; ++i) {
        unichar c = [text characterAtIndex:i];
        if (c=='[' && i+1<[text length] && [text characterAtIndex:i+1]=='[') {
            start = i+2; ++i;
        } else if (start!=NSNotFound) {
            if (c==']' && i+1<[text length] && [text characterAtIndex:i+1]==']') {
                if ([trim([text substringWithRange:NSMakeRange(start,i-start)]) length])
                    [ranges addObject:[NSValue valueWithRange:NSMakeRange(start-2,i-start+4)]];
                start = NSNotFound; ++i;
            } else if (c=='[' || c==']' || [lineBreaks characterIsMember:c] ||
                       [controls characterIsMember:c]) start = NSNotFound;
        }
    }
    return ranges;
}

NSArray *LNWikiLabels(NSString *text) {
    NSArray *ranges = LNWikiRanges(text);
    if (![ranges count]) return [NSArray array];
    NSMutableArray *labels = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    for (NSValue *value in ranges) {
        NSRange r = [value rangeValue];
        NSString *label = trim([text substringWithRange:NSMakeRange(r.location+2,r.length-4)]);
        NSString *name = normalized(label);
        if (![seen containsObject:name]) {
            [seen addObject:name]; [labels addObject:label];
        }
    }
    return labels;
}

static NSDictionary *links(NSDictionary *note) {
    id index = [note objectForKey:@"wikiLinks"];
    return [index isKindOfClass:[NSDictionary class]] ? index : nil;
}
static NSString *boundID(NSDictionary *bindings, NSString *name) {
    if (![bindings isKindOfClass:[NSDictionary class]]) return nil;
    id value = [bindings objectForKey:name];
    return string(value) ? value : nil;
}
NSString *LNWikiTarget(NSDictionary *note, NSString *objectID, NSString *label) {
    if (!string(label) || !string(objectID)) return nil;
    label = trim(label);
    if ([label length]>=4 && [label hasPrefix:@"[["] && [label hasSuffix:@"]]"])
        label = [label substringWithRange:NSMakeRange(2,[label length]-4)];
    return boundID([links(note) objectForKey:objectID],normalized(label));
}

// The pen path appends immutable strokes. Compare identity first, avoiding a
// title index or a rescan of the page's text on every pen lift.
static BOOL sameText(NSDictionary *note, NSDictionary *old) {
    NSArray *before = items(old), *after = items(note);
    if (before==after) return YES;
    if (!LNPreservesInk(before,after)) return NO;
    for (NSUInteger i=[before count]; i<[after count]; ++i)
        if ([[after objectAtIndex:i] objectForKey:@"text"]) return NO;
    return YES;
}

// A change to the title index can only resolve an unbound label. Leave
// already bound links intact, including those pointing to a trashed note.
static BOOL hasUnresolved(NSDictionary *note) {
    NSDictionary *index = links(note);
    for (NSString *key in index) {
        NSDictionary *targets = [index objectForKey:key];
        for (NSString *name in targets) if (!boundID(targets,name)) return YES;
    }
    return NO;
}

NSArray *LNBindLinks(NSArray *next, NSArray *previous) {
    BOOL titlesChanged = !previous || [next count]!=[previous count];
    NSMutableIndexSet *changed = nil;
    if (!titlesChanged) for (NSUInteger i=0; i<[next count]; ++i) {
        NSDictionary *note = [next objectAtIndex:i], *old = [previous objectAtIndex:i];
        if (note==old) continue;
        if (![keyOf(note) isEqual:keyOf(old)] || ![[note objectForKey:@"title"] isEqual:[old objectForKey:@"title"]] ||
            !![note objectForKey:@"trash"] != !![old objectForKey:@"trash"]) {
            titlesChanged = YES; break;
        }
        if (!sameText(note,old)) {
            if (!changed) changed = [NSMutableIndexSet indexSet];
            [changed addIndex:i];
        }
    }
    if (!titlesChanged && !changed) return next;

    NSMutableDictionary *titles = [NSMutableDictionary dictionary];
    NSMutableDictionary *bindings = titlesChanged ? [NSMutableDictionary dictionary] : nil;
    NSMutableDictionary *oldPages = titlesChanged && previous ? [NSMutableDictionary dictionary] : nil;
    if (oldPages) for (NSDictionary *note in previous) [oldPages setObject:note forKey:keyOf(note)];
    for (NSDictionary *note in next) {
        // LNKeep projects the same objects into a fresh note. A projected
        // link must keep its target even if the title has since changed.
        if (bindings && links(note)) [bindings addEntriesFromDictionary:links(note)];
        if ([note objectForKey:@"trash"]) continue;
        NSString *name = normalized([note objectForKey:@"title"]);
        [titles setObject:[titles objectForKey:name] ? @"" : keyOf(note) forKey:name];
    }
    NSMutableArray *out = nil;
    for (NSUInteger i=0; i<[next count]; ++i) {
        if (!titlesChanged && ![changed containsIndex:i]) continue;
        NSDictionary *note = [next objectAtIndex:i];
        NSDictionary *old = [oldPages objectForKey:keyOf(note)];
        if (old && items(note)==items(old) && links(note)==links(old) && !hasUnresolved(note)) continue;
        NSMutableDictionary *index = [NSMutableDictionary dictionary];
        for (NSDictionary *item in items(note)) {
            NSString *key = keyOf(item);
            if (!key || ![item objectForKey:@"text"]) continue;
            NSArray *labels = LNWikiLabels([item objectForKey:@"text"]);
            if (![labels count]) continue;
            NSMutableDictionary *targets = [NSMutableDictionary dictionary];
            NSDictionary *prior = [(bindings ?: links(note)) objectForKey:key];
            for (NSString *label in labels) {
                NSString *name = normalized(label);
                NSString *target = boundID(prior,name) ?: [titles objectForKey:name];
                // An empty ID is unresolved. Only those labels are matched
                // against later titles. A missing bound ID never redirects.
                [targets setObject:target ?: @"" forKey:name];
            }
            [index setObject:targets forKey:key];
        }
        if ([index isEqual:links(note)] || (![index count] && ![note objectForKey:@"wikiLinks"])) continue;
        if (!out) out = [NSMutableArray arrayWithArray:next];
        NSMutableDictionary *updated = [NSMutableDictionary dictionaryWithDictionary:note];
        if ([index count]) [updated setObject:index forKey:@"wikiLinks"];
        else [updated removeObjectForKey:@"wikiLinks"];
        // The index is derived. Creating or renaming a private target must
        // never change another note's externally observable revision.
        [out replaceObjectAtIndex:i withObject:updated];
    }
    return out ?: next;
}

static NSMutableDictionary *row(NSDictionary *note, NSString *kind, NSString *reason) {
    return [NSMutableDictionary dictionaryWithObjectsAndKeys:keyOf(note),@"id",
        [note objectForKey:@"title"],@"title",kind,@"kind",reason,@"reason",nil];
}

// One destination per direction. If several objects mention the page,
// following the backlink should reveal all of them.
static void addConnection(NSMutableDictionary *rows, NSDictionary *destination, NSString *kind,
                          NSString *reason, NSArray *ids) {
    if (!destination) return;
    NSString *key = keyOf(destination);
    NSMutableDictionary *result = [rows objectForKey:key];
    if (!result) {
        result = row(destination,kind,reason);
        [rows setObject:result forKey:key];
    }
    if (![ids isKindOfClass:[NSArray class]] || ![ids count]) return;
    NSMutableSet *reveal = [result objectForKey:@"ids"];
    if (!reveal) {
        reveal = [NSMutableSet set];
        [result setObject:reveal forKey:@"ids"];
    }
    [reveal addObjectsFromArray:ids];
}

static NSComparisonResult compareRows(id a, id b, void *context) {
    NSComparisonResult rank = [[b objectForKey:@"score"] compare:[a objectForKey:@"score"]];
    if (rank) return rank;
    NSComparisonResult title = [[a objectForKey:@"title"] localizedCaseInsensitiveCompare:[b objectForKey:@"title"]];
    return title ?: [keyOf(a) compare:keyOf(b)];
}

static NSArray *destinations(NSDictionary *rows, NSDictionary *byID) {
    for (NSMutableDictionary *result in [rows allValues]) {
        NSSet *reveal = [result objectForKey:@"ids"];
        if (!reveal) continue;
        // An excerpt may outlive a deleted object. Reveal only live IDs,
        // in canvas order, falling back to opening the whole page.
        NSMutableArray *live = [NSMutableArray array];
        for (NSDictionary *item in items([byID objectForKey:keyOf(result)]))
            if ([reveal containsObject:keyOf(item)]) [live addObject:keyOf(item)];
        [result setObject:live forKey:@"ids"];
    }
    return [[rows allValues] sortedArrayUsingFunction:compareRows context:NULL];
}

static void outgoingLinks(NSDictionary *page, NSDictionary *byID, NSMutableDictionary *rows,
                          NSMutableArray *unresolved) {
    NSString *source = [page objectForKey:@"source"];
    if (string(source) && ![source isEqual:keyOf(page)])
        addConnection(rows,[byID objectForKey:source],@"source",@"Original note",[items(page) valueForKey:@"id"]);
    NSMutableSet *missing = [NSMutableSet set];
    for (NSDictionary *item in items(page)) {
        if ([[item objectForKey:@"type"] isEqual:@"reference"]) {
            NSString *target = [item objectForKey:@"target"];
            if (!string(target) || [target isEqual:keyOf(page)]) continue;
            NSArray *ids = [item objectForKey:@"ids"];
            BOOL excerpt = [ids isKindOfClass:[NSArray class]] && [ids count];
            addConnection(rows,[byID objectForKey:target],excerpt ? @"excerpt" : @"reference",
                excerpt ? @"Live excerpt" : @"Note link",ids);
        }
        for (NSString *label in LNWikiLabels([item objectForKey:@"text"])) {
            NSString *target = LNWikiTarget(page,keyOf(item),label);
            if ([target isEqual:keyOf(page)]) continue;
            NSDictionary *destination = target ? [byID objectForKey:target] : nil;
            if (destination) addConnection(rows,destination,@"wiki",@"Wiki link",nil);
            else if (![missing containsObject:normalized(label)]) {
                [missing addObject:normalized(label)];
                [unresolved addObject:label];
            }
        }
    }
}

static void incomingLinks(NSDictionary *other, NSString *key, NSMutableDictionary *rows) {
    if ([[other objectForKey:@"source"] isEqual:key])
        addConnection(rows,other,@"source",@"Linked selection",[items(other) valueForKey:@"id"]);
    for (NSDictionary *item in items(other)) {
        if (![[item objectForKey:@"type"] isEqual:@"reference"] || ![[item objectForKey:@"target"] isEqual:key]) continue;
        NSArray *ids = [item objectForKey:@"ids"];
        BOOL excerpt = [ids isKindOfClass:[NSArray class]] && [ids count];
        addConnection(rows,other,excerpt ? @"excerpt" : @"reference",
            excerpt ? @"Shows an excerpt" : @"Links here",[NSArray arrayWithObject:keyOf(item)]);
    }
    NSDictionary *index = links(other);
    for (NSString *objectID in index)
        if ([[[index objectForKey:objectID] allValues] containsObject:key])
            addConnection(rows,other,@"wiki",@"Mentions this note",[NSArray arrayWithObject:objectID]);
}

// Suggestions use only text the reader can see. A shared tag is a stronger
// signal than a shared word. Repetition within a page never adds weight.
static void addTerms(NSMutableSet *terms, NSString *text) {
    if (!string(text)) return;
    static NSCharacterSet *separators;
    static NSSet *ignored;
    if (!separators) {
        separators = [[[NSCharacterSet alphanumericCharacterSet] invertedSet] retain];
        ignored = [[NSSet alloc] initWithArray:[@"about after also before could first from have into linked more "
            "note notes other page selection should some than that their them then there these they this through "
            "untitled what when where which will with would your" componentsSeparatedByString:@" "]];
    }
    for (NSString *word in [normalized(text) componentsSeparatedByCharactersInSet:separators])
        if ([word length]>=4 && ![ignored containsObject:word]) [terms addObject:word];
}

static NSMutableSet *terms(NSDictionary *note) {
    NSMutableSet *words = [NSMutableSet set];
    addTerms(words,[note objectForKey:@"title"]);
    for (NSDictionary *item in items(note)) {
        addTerms(words,[item objectForKey:@"text"]);
        addTerms(words,[item objectForKey:@"caption"]);
    }
    for (id entry in LNHandwriting(note))
        if ([entry isKindOfClass:[NSDictionary class]]) addTerms(words,[entry objectForKey:@"text"]);
    return words;
}

static void suggest(NSMutableArray *results, NSDictionary *other, NSSet *tags, NSSet *words) {
    NSString *reason = nil;
    NSUInteger score = 0;
    if ([tags count]) for (NSString *tag in LNNoteTags(other)) if ([tags containsObject:tag]) {
        score += 10;
        if (!reason) reason = [@"Shared tag · #" stringByAppendingString:tag];
    }
    if ([words count]) {
        NSMutableSet *shared = terms(other);
        [shared intersectSet:words];
        score += MIN([shared count],9);
        if (!reason && [shared count]) {
            NSString *best = nil;
            for (NSString *word in shared)
                if ([word length]>[best length] || ([word length]==[best length] && [word compare:best]==NSOrderedAscending))
                    best = word;
            reason = [NSString stringWithFormat:@"Both mention “%@”",best];
        }
    }
    if (!reason) return;
    NSMutableDictionary *entry = row(other,@"related",reason);
    [entry setObject:[NSNumber numberWithUnsignedInteger:score] forKey:@"score"];
    [results addObject:entry];
}

NSDictionary *LNConnections(NSArray *library, NSString *noteID) {
    NSMutableDictionary *byID = [NSMutableDictionary dictionary];
    for (NSDictionary *note in LNVisible(library)) [byID setObject:note forKey:keyOf(note)];
    NSMutableDictionary *out = [NSMutableDictionary dictionary], *in = [NSMutableDictionary dictionary];
    NSMutableArray *missing = [NSMutableArray array], *related = [NSMutableArray array];
    NSDictionary *page = noteID ? [byID objectForKey:noteID] : nil;
    if (page) {
        outgoingLinks(page,byID,out,missing);
        NSSet *tags = [NSSet setWithArray:LNNoteTags(page)], *words = terms(page);
        for (NSString *key in byID) {
            if ([key isEqual:noteID]) continue;
            NSAutoreleasePool *pool = [NSAutoreleasePool new];
            NSDictionary *other = [byID objectForKey:key];
            incomingLinks(other,noteID,in);
            if (![in objectForKey:key] && ![out objectForKey:key]) suggest(related,other,tags,words);
            [pool drain];
        }
        [related sortUsingFunction:compareRows context:NULL];
        if ([related count]>6) [related removeObjectsInRange:NSMakeRange(6,[related count]-6)];
        for (NSMutableDictionary *entry in related) [entry removeObjectForKey:@"score"];
    }
    return [NSDictionary dictionaryWithObjectsAndKeys:destinations(out,byID),@"outgoing",
        destinations(in,byID),@"incoming",related,@"related",missing,@"unresolved",nil];
}
