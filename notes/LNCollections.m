// SPDX-License-Identifier: GPL-2.0-or-later
#import "LNCollections.h"
#import "LNRecognition.h"

static void collectTags(NSMutableSet *tags, NSString *text) {
    if (![text isKindOfClass:[NSString class]] || [text rangeOfString:@"#"].location==NSNotFound) return;
    static NSCharacterSet *letters, *word;
    if (!letters) {
        letters = [[NSCharacterSet alphanumericCharacterSet] retain];
        NSMutableCharacterSet *set = [letters mutableCopy];
        [set formUnionWithCharacterSet:[NSCharacterSet nonBaseCharacterSet]];
        [set addCharactersInString:@"-_"];
        word = set;
    }
    NSUInteger n = [text length];
    for (NSUInteger i=0; i+1<n; i++) {
        if ([text characterAtIndex:i]!='#' || (i && [word characterIsMember:[text characterAtIndex:i-1]]) ||
            ![letters characterIsMember:[text characterAtIndex:i+1]]) continue;
        NSUInteger start = ++i;
        while (i+1<n && [word characterIsMember:[text characterAtIndex:i+1]]) i++;
        [tags addObject:[[text substringWithRange:NSMakeRange(start,i+1-start)] lowercaseString]];
    }
}

NSArray *LNNoteTags(NSDictionary *note) {
    NSMutableSet *tags = [NSMutableSet set];
    id list = [note objectForKey:@"tags"];
    if ([list isKindOfClass:[NSArray class]]) for (id value in list) {
        if (![value isKindOfClass:[NSString class]]) continue;
        NSString *name = [value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if ([name hasPrefix:@"#"]) name = [name substringFromIndex:1];
        if ([name length]) [tags addObject:[name lowercaseString]];
    }
    collectTags(tags,[note objectForKey:@"title"]);
    for (NSDictionary *o in [note objectForKey:@"objects"]) {
        collectTags(tags,[o objectForKey:@"text"]);
        collectTags(tags,[o objectForKey:@"caption"]);
    }
    return [[tags allObjects] sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
}

NSString *LNFolderKey(NSString *path) { return [@"folder/" stringByAppendingString:path]; }

NSString *LNCollectionSection(NSString *key) {
    if ([key hasPrefix:@"folder/"]) return @"Collections";
    if ([key hasPrefix:@"tag/"]) return @"Tags";
    if ([key isEqual:@"open"] || [key hasPrefix:@"saved/"]) return @"Smart Collections";
    return nil;
}

// Sort by components so a complete subtree precedes the next sibling.
// Inbox (and any of its children) always comes first.
static NSComparisonResult comparePaths(id a, id b, void *context) {
    NSArray *left = [a componentsSeparatedByString:@"/"], *right = [b componentsSeparatedByString:@"/"];
    for (NSUInteger i=0; i<MIN([left count],[right count]); i++) {
        NSString *x = [left objectAtIndex:i], *y = [right objectAtIndex:i];
        if ([x isEqual:y]) continue;
        if (i==0 && [x isEqual:@"Inbox"]) return NSOrderedAscending;
        if (i==0 && [y isEqual:@"Inbox"]) return NSOrderedDescending;
        NSComparisonResult result = [x localizedCaseInsensitiveCompare:y];
        return result ?: [x compare:y];
    }
    return [left count] < [right count] ? NSOrderedAscending : [left count] > [right count] ? NSOrderedDescending : NSOrderedSame;
}

// A search combines exact #tags, in:"Project name", task/medium filters
// and ordinary words. Quotes keep a phrase together.
static NSArray *terms(NSString *query) {
    NSMutableArray *parts = [NSMutableArray array];
    NSMutableString *part = [NSMutableString string];
    NSCharacterSet *space = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    BOOL quoted = NO;
    for (NSUInteger i=0; i<[query length]; i++) {
        unichar c = [query characterAtIndex:i];
        if (c=='"') quoted = !quoted;
        else if (!quoted && [space characterIsMember:c]) {
            if ([part length]) [parts addObject:[part lowercaseString]];
            [part setString:@""];
        } else [part appendFormat:@"%C",c];
    }
    if ([part length]) [parts addObject:[part lowercaseString]];
    return parts;
}

@interface LNIndexEntry : NSObject {
@public
    NSDictionary *note;
    NSMutableSet *scopes, *filters;
    NSMutableArray *lines;
}
- (id)initWithNote:(NSDictionary *)value searches:(NSDictionary *)searches;
- (BOOL)advanceTo:(NSDictionary *)next;
- (NSString *)match:(NSArray *)parts;
@end

@implementation LNIndexEntry
- (id)initWithNote:(NSDictionary *)value searches:(NSDictionary *)searches {
    if ((self=[super init])) {
        note = [value retain];
        scopes = [[NSMutableSet alloc] initWithObjects:@"all",nil];
        filters = [NSMutableSet new];
        lines = [NSMutableArray new];
        if ([[note objectForKey:@"shared"] boolValue]) [scopes addObject:@"shared"];
        if (![[note objectForKey:@"collections"] count]) [scopes addObject:@"unfiled"];
        for (NSString *path in [note objectForKey:@"collections"]) {
            // Existing names with leading, repeated or trailing slashes remain literal.
            NSArray *segments = [path componentsSeparatedByString:@"/"];
            NSString *parent = nil;
            for (NSString *part in [segments containsObject:@""] ? [NSArray arrayWithObject:path] : segments) {
                parent = parent ? [NSString stringWithFormat:@"%@/%@",parent,part] : part;
                [scopes addObject:LNFolderKey(parent)];
                [filters addObject:[@"in:" stringByAppendingString:[parent lowercaseString]]];
            }
        }
        for (NSString *tag in LNNoteTags(note)) {
            [scopes addObject:[@"tag/" stringByAppendingString:tag]];
            [filters addObject:[@"#" stringByAppendingString:tag]];
        }
        for (NSDictionary *o in [note objectForKey:@"objects"]) {
            NSString *kind = [o objectForKey:@"type"];
            if ([kind isEqual:@"check"]) {
                if ([[o objectForKey:@"checked"] boolValue]) [filters addObject:@"is:done"];
                else { [filters addObject:@"is:open"]; [scopes addObject:@"open"]; }
            } else if ([kind isEqual:@"ink"]) [filters addObject:@"has:ink"];
            else if ([kind isEqual:@"image"]) [filters addObject:@"has:image"];
            id text = [o objectForKey:@"text"], caption = [o objectForKey:@"caption"];
            if ([text isKindOfClass:[NSString class]] && [text length]) [lines addObject:text];
            if ([caption isKindOfClass:[NSString class]] && [caption length]) [lines addObject:caption];
        }
        for (NSString *key in searches) {
            NSArray *search = [searches objectForKey:key];
            if ([scopes containsObject:[search firstObject]] && [self match:[search lastObject]]) [scopes addObject:key];
        }
    }
    return self;
}
// A new stroke in a drawing cannot change a search hit. Reuse text, tags,
// collection ancestors and smart memberships as long as nothing else changed.
- (BOOL)advanceTo:(NSDictionary *)next {
    if (note==next) return YES;
    NSArray *before = [note objectForKey:@"objects"], *after = [next objectForKey:@"objects"];
    if (![filters containsObject:@"has:ink"] || [after count]!=[before count]+1 ||
        ![[[after lastObject] objectForKey:@"type"] isEqual:@"ink"] ||
        [note objectForKey:@"title"]!=[next objectForKey:@"title"] ||
        [note objectForKey:@"shared"]!=[next objectForKey:@"shared"] ||
        [note objectForKey:@"tags"]!=[next objectForKey:@"tags"] ||
        [note objectForKey:@"collections"]!=[next objectForKey:@"collections"] ||
        [note objectForKey:@"handwriting"]!=[next objectForKey:@"handwriting"] ||
        !LNPreservesInk(before,after)) return NO;
    [note release]; note = [next retain];
    return YES;
}
- (void)dealloc {
    [note release]; [scopes release]; [filters release]; [lines release]; [super dealloc];
}
- (NSString *)match:(NSArray *)parts {
    NSString *preview = nil;
    for (NSString *part in parts) {
        if (([part hasPrefix:@"#"] && [part length]>1) || ([part hasPrefix:@"in:"] && [part length]>3) ||
            [part isEqual:@"is:open"] || [part isEqual:@"is:done"] || [part isEqual:@"has:ink"] || [part isEqual:@"has:image"]) {
            if (![filters containsObject:part]) return nil;
            continue;
        }
        if ([[note objectForKey:@"title"] rangeOfString:part options:NSCaseInsensitiveSearch].length) continue;
        BOOL found = NO;
        for (NSString *line in lines) if ([line rangeOfString:part options:NSCaseInsensitiveSearch].length) {
            preview = line; found = YES; break;
        }
        if (found) continue;
        for (NSString *label in [note objectForKey:@"collections"])
            if ([label rangeOfString:part options:NSCaseInsensitiveSearch].length) { found = YES; break; }
        if (found) continue;
        preview = LNHandwritingMatch(note,part);
        if (!preview) return nil;
    }
    return preview ?: [lines firstObject] ?: @"";
}
@end

static NSString *const defaultsKey = @"NotesSavedSearches";

@implementation LNCollections
- (void)registerSearch:(NSDictionary *)row {
    NSArray *search = [NSArray arrayWithObjects:[row objectForKey:@"scope"],terms([row objectForKey:@"query"]),nil];
    [searches setObject:search forKey:[row objectForKey:@"key"]];
    [saved addObject:row];
}
- (id)initWithDefaults:(NSUserDefaults *)defaults {
    if ((self=[super init])) {
        preferences = [defaults retain];
        saved = [NSMutableArray new];
        searches = [NSMutableDictionary new];
        index = [NSMutableDictionary new];
        keys = [NSMutableArray new]; labels = [NSMutableDictionary new]; counts = [NSMutableDictionary new];
        for (id row in [preferences arrayForKey:defaultsKey]) {
            if (![row isKindOfClass:[NSDictionary class]]) continue;
            id scope = [row objectForKey:@"scope"], query = [row objectForKey:@"query"], key = [row objectForKey:@"key"];
            if ([scope isKindOfClass:[NSString class]] && ![scope hasPrefix:@"saved/"] &&
                [[row objectForKey:@"name"] isKindOfClass:[NSString class]] &&
                [query isKindOfClass:[NSString class]] && [query length] && [key isKindOfClass:[NSString class]] &&
                [key hasPrefix:@"saved/"] && ![searches objectForKey:key]) [self registerSearch:row];
        }
    }
    return self;
}
- (void)dealloc {
    [saved release]; [index release]; [preferences release]; [keys release]; [labels release]; [counts release];
    [searches release]; [currentQuery release]; [currentTerms release]; [super dealloc];
}
- (NSArray *)keys { return keys; }
- (NSString *)title:(NSString *)key { return [labels objectForKey:key]; }
- (NSUInteger)count:(NSString *)key { return [[counts objectForKey:key] unsignedIntegerValue]; }
- (void)add:(NSString *)key label:(NSString *)label {
    [keys addObject:key]; [labels setObject:label forKey:key];
}
- (void)update:(NSArray *)notes {
    [keys removeAllObjects]; [labels removeAllObjects]; [counts removeAllObjects];
    NSMutableDictionary *next = [NSMutableDictionary dictionary];
    for (NSDictionary *note in notes) {
        NSString *key = [note objectForKey:@"id"];
        LNIndexEntry *entry = [index objectForKey:key];
        // Library edits replace immutable snapshots. Don't scan unrelated
        // drawings, long captions or text again on each lift of the pen.
        if (![entry advanceTo:note]) entry = [[[LNIndexEntry alloc] initWithNote:note searches:searches] autorelease];
        [next setObject:entry forKey:key];
        for (NSString *scope in entry->scopes)
            [counts setObject:[NSNumber numberWithUnsignedInteger:[self count:scope]+1] forKey:scope];
    }
    [index setDictionary:next];
    [self add:@"all" label:@"All Notes"]; [self add:@"unfiled" label:@"Unfiled"]; [self add:@"shared" label:@"Agent Access"];
    NSMutableArray *paths = [NSMutableArray array], *tags = [NSMutableArray array];
    for (NSString *key in counts) {
        if ([key hasPrefix:@"folder/"]) [paths addObject:[key substringFromIndex:7]];
        else if ([key hasPrefix:@"tag/"]) [tags addObject:[key substringFromIndex:4]];
    }
    [paths sortUsingFunction:comparePaths context:NULL];
    for (NSString *path in paths) [self add:LNFolderKey(path) label:path];
    [self add:@"open" label:@"Open Tasks"];
    for (NSDictionary *row in saved) [self add:[row objectForKey:@"key"] label:[row objectForKey:@"name"]];
    [tags sortUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
    for (NSString *tag in tags) [self add:[@"tag/" stringByAppendingString:tag] label:[@"#" stringByAppendingString:tag]];
}
- (NSString *)preview:(NSDictionary *)note scope:(NSString *)key query:(NSString *)query {
    LNIndexEntry *entry = [index objectForKey:[note objectForKey:@"id"]];
    if (!entry || ![entry->scopes containsObject:key]) return nil;
    if (![query length]) return [entry match:[[searches objectForKey:key] lastObject]];
    if (![currentQuery isEqual:query]) {
        [currentQuery release]; currentQuery = [query copy];
        [currentTerms release]; currentTerms = [terms(query) retain];
    }
    return [entry match:currentTerms];
}
- (BOOL)canSave:(NSString *)query scope:(NSString *)key {
    if (![query length] || [key hasPrefix:@"saved/"] || ![keys containsObject:key]) return NO;
    for (NSDictionary *row in saved)
        if ([[row objectForKey:@"scope"] isEqual:key] && [[row objectForKey:@"query"] isEqual:query]) return NO;
    return YES;
}
- (NSString *)save:(NSString *)query scope:(NSString *)key {
    if (![self canSave:query scope:key]) return nil;
    NSString *name = [key isEqual:@"all"] ? query : [NSString stringWithFormat:@"%@ · %@",[self title:key],query];
    NSString *identifier = [@"saved/" stringByAppendingString:[[NSUUID UUID] UUIDString]];
    [self registerSearch:[NSDictionary dictionaryWithObjectsAndKeys:identifier,@"key",query,@"query",key,@"scope",name,@"name",nil]];
    [index removeAllObjects];
    [preferences setObject:saved forKey:defaultsKey];
    return identifier;
}
- (void)remove:(NSString *)key {
    [searches removeObjectForKey:key];
    [index removeAllObjects];
    for (NSInteger i=[saved count]-1; i>=0; i--)
        if ([[[saved objectAtIndex:i] objectForKey:@"key"] isEqual:key]) [saved removeObjectAtIndex:i];
    [preferences setObject:saved forKey:defaultsKey];
}
@end
