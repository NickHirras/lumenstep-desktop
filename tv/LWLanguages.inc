// SPDX-License-Identifier: GPL-2.0-or-later
// What a channel is spoken in: the names of languages, and the public list of channels that says which has which.

// Everyday names, older codes, and codes that a person takes for the same language. The system names the others.
static const struct { const char *codes; const char *name; } kLangs[] = {
    {"en eng", "English"}, {"es spa", "Spanish"}, {"fr fra fre", "French"}, {"de deu ger", "German"},
    {"it ita", "Italian"}, {"pt por", "Portuguese"}, {"nl nld dut", "Dutch"}, {"el ell gre", "Greek"},
    {"pl pol", "Polish"}, {"ro ron rum", "Romanian"}, {"tr tur", "Turkish"}, {"ru rus", "Russian"},
    {"uk ukr", "Ukrainian"}, {"ar ara arb", "Arabic"}, {"he heb iw", "Hebrew"}, {"hi hin", "Hindi"},
    {"ja jpn jap", "Japanese"}, {"ko kor", "Korean"}, {"zh zho chi cmn", "Chinese"}, {"yue", "Cantonese"},
    {"sv swe", "Swedish"}, {"no nor nb nob nn nno", "Norwegian"}, {"da dan", "Danish"}, {"fi fin", "Finnish"},
    {"cs ces cze", "Czech"}, {"sk slk slo", "Slovak"}, {"sl slv", "Slovenian"}, {"hu hun", "Hungarian"},
    {"bg bul", "Bulgarian"}, {"sr srp", "Serbian"}, {"hr hrv", "Croatian"}, {"bs bos", "Bosnian"},
    {"cnr", "Montenegrin"}, {"mk mkd mac", "Macedonian"}, {"sq sqi alb", "Albanian"}, {"th tha", "Thai"},
    {"vi vie", "Vietnamese"}, {"id ind in", "Indonesian"}, {"ms msa may", "Malay"}, {"tl tgl fil", "Filipino"},
    {"fa fas per pes", "Persian"}, {"prs prd", "Dari"}, {"pa pan", "Punjabi"}, {"or ori ory", "Odia"},
    {"sw swa swh", "Swahili"}, {"ka kat geo", "Georgian"}, {"hy hye arm", "Armenian"}, {"is isl ice", "Icelandic"},
    {"cy cym wel", "Welsh"}, {"eu eus baq", "Basque"}, {"my mya bur", "Burmese"}, {"bo bod tib", "Tibetan"},
    {"ky kir", "Kyrgyz"}, {"ht hat", "Haitian Creole"}, {"lb ltz", "Luxembourgish"}
};

NSString *LWLanguageName(NSString *code) {
    NSString *low = [LWTrimString(code) lowercaseString];
    NSRange region = [low rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"-_"]];
    if (region.location != NSNotFound) low = [low substringToIndex:region.location];
    if ([low length] < 2 || [low length] > 3) return nil;
    NSString *padded = [NSString stringWithFormat:@" %@ ", low];
    const char *want = [padded UTF8String];
    for (size_t i = 0; want && i < sizeof(kLangs) / sizeof(kLangs[0]); i++) {
        char codes[64];
        snprintf(codes, sizeof(codes), " %s ", kLangs[i].codes);
        if (strstr(codes, want)) return [NSString stringWithUTF8String:kLangs[i].name];
    }
    // Codes for no language, several of them, or one nobody could tell.
    if ([[NSArray arrayWithObjects:@"und", @"mul", @"mis", @"zxx", nil] containsObject:low]) return nil;
    NSLocale *en = [[[NSLocale alloc] initWithLocaleIdentifier:@"en_US"] autorelease];
    NSString *name = [en displayNameForKey:NSLocaleLanguageCode value:low];
    return [name length] && ![[name lowercaseString] isEqualToString:low] ? name : nil;
}

NSArray *LWLanguageNames(NSString *list) {
    NSMutableArray *names = [NSMutableArray array];
    NSCharacterSet *between = [NSCharacterSet characterSetWithCharactersInString:@";,/|"];
    NSArray *nothing = [NSArray arrayWithObjects:@"undefined", @"undetermined", @"unknown", @"none", @"other",
                                                 @"multi", @"multiple", @"n/a", nil];
    for (NSString *part in [list componentsSeparatedByCharactersInSet:between]) {
        NSString *word = LWTrimString(part);
        NSString *name = LWLanguageName(word);
        // Lists write names as often as codes.
        if (!name && [word length] > 3 && [word length] <= 40 && ![nothing containsObject:[word lowercaseString]] &&
            [word rangeOfCharacterFromSet:[NSCharacterSet decimalDigitCharacterSet]].location == NSNotFound) {
            name = [word capitalizedString];
        }
        if (name && ![names containsObject:name]) [names addObject:name];
    }
    return names;
}

// Lists without languages often sort by them: "Spanish", "Arabic | News". Only a name counts. In "ES | News" and
// "AR | News" the letters are as likely to be a country.
static NSArray *LWLanguagesInGroup(NSString *group) {
    NSMutableArray *names = [NSMutableArray array];
    for (NSString *part in [group componentsSeparatedByCharactersInSet:
             [NSCharacterSet characterSetWithCharactersInString:@";,/|:"]]) {
        NSString *word = [LWTrimString(part) lowercaseString];
        for (size_t i = 0; [word length] && i < sizeof(kLangs) / sizeof(kLangs[0]); i++) {
            NSString *name = [NSString stringWithUTF8String:kLangs[i].name];
            if ([[name lowercaseString] isEqualToString:word] && ![names containsObject:name]) [names addObject:name];
        }
    }
    return names;
}

// ---- The public list ----
// iptv-org publishes the languages of each feed as an array of 46,000 objects in 8 MB of JSON. What Watch needs of it is
// kept as lines of a channel's identifier, a tab and its codes: "ert1.gr<tab>ell", "euronews.fr@english<tab>eng".

static BOOL LWIsPlainText(id value) {
    return [value isKindOfClass:[NSString class]] && [value length] &&
        [value rangeOfCharacterFromSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].location == NSNotFound;
}

static void LWAppendLanguages(NSMutableData *table, id feed) {
    if (![feed isKindOfClass:[NSDictionary class]]) return;
    id channel = [feed objectForKey:@"channel"], name = [feed objectForKey:@"id"];
    id main = [feed objectForKey:@"is_main"], codes = [feed objectForKey:@"languages"];
    if (!LWIsPlainText(channel) || ![codes isKindOfClass:[NSArray class]]) return;
    NSMutableArray *known = [NSMutableArray array];
    for (id code in codes) if (LWIsPlainText(code) && [code length] <= 3) [known addObject:code];
    if (![known count]) return;
    // A channel without a feed in its identifier means the main one.
    BOOL isMain = [main respondsToSelector:@selector(boolValue)] && [main boolValue];
    if (!isMain && !LWIsPlainText(name)) return;
    NSString *key = isMain ? channel : [NSString stringWithFormat:@"%@@%@", channel, name];
    NSString *line = [NSString stringWithFormat:@"%@\t%@\n", [key lowercaseString], [known componentsJoinedByString:@";"]];
    [table appendData:[line dataUsingEncoding:NSUTF8StringEncoding]];
}

// One object at a time, so that the whole of it is never in memory as objects.
NSData *LWLanguageTable(NSData *json) {
    NSMutableData *table = [NSMutableData data];
    const char *bytes = [json bytes];
    NSUInteger length = [json length], start = 0, depth = 0;
    BOOL quoted = NO;
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    for (NSUInteger i = 0; i < length; i++) {
        char c = bytes[i];
        if (quoted) {
            if (c == '\\') i++;
            else if (c == '"') quoted = NO;
        } else if (c == '"') {
            quoted = YES;
        } else if (c == '{') {
            if (!depth++) start = i;
        } else if (c == '}' && depth && !--depth) {
            NSData *object = [NSData dataWithBytesNoCopy:(void *)(bytes + start) length:i + 1 - start freeWhenDone:NO];
            LWAppendLanguages(table, [NSJSONSerialization JSONObjectWithData:object options:0 error:NULL]);
            [pool drain];
            pool = [NSAutoreleasePool new];
        }
    }
    [pool drain];
    return table;
}

// The names for each of these identifiers that the table knows, by the identifier in small letters.
NSDictionary *LWLanguagesInTable(NSData *table, NSSet *identifiers) {
    NSMutableDictionary *wanted = [NSMutableDictionary dictionary]; // a line's key -> the identifiers it answers
    for (NSString *identifier in identifiers) {
        NSString *low = [identifier lowercaseString];
        NSString *channel = [[low componentsSeparatedByString:@"@"] objectAtIndex:0];
        for (NSString *key in [NSSet setWithObjects:low, channel, nil]) {
            NSMutableSet *asking = [wanted objectForKey:key];
            if (!asking) [wanted setObject:asking = [NSMutableSet set] forKey:key];
            [asking addObject:low];
        }
    }
    NSMutableDictionary *found = [NSMutableDictionary dictionary], *named = [NSMutableDictionary dictionary];
    const char *at = [table bytes], *end = at + [table length];
    while (at < end) {
        NSAutoreleasePool *pool = [NSAutoreleasePool new];
        const char *stop = memchr(at, '\n', (size_t)(end - at)) ?: end;
        const char *tab = memchr(at, '\t', (size_t)(stop - at));
        NSString *key = tab ? [[[NSString alloc] initWithBytes:at length:(NSUInteger)(tab - at)
                                                      encoding:NSUTF8StringEncoding] autorelease] : nil;
        NSSet *asking = key ? [wanted objectForKey:key] : nil;
        if (asking) {
            NSString *codes = [[[NSString alloc] initWithBytes:tab + 1 length:(NSUInteger)(stop - tab - 1)
                                                      encoding:NSUTF8StringEncoding] autorelease] ?: @"";
            NSArray *names = [named objectForKey:codes];
            if (!names) [named setObject:names = LWLanguageNames(codes) forKey:codes];
            for (NSString *identifier in asking) {
                // What is said of the very feed comes before what is said of its channel.
                if ([names count] && ([key isEqualToString:identifier] || ![found objectForKey:identifier])) {
                    [found setObject:names forKey:identifier];
                }
            }
        }
        [pool drain];
        at = stop + 1;
    }
    return found;
}
