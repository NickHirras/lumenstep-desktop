// SPDX-License-Identifier: LGPL-2.1-or-later
#import "LumenLink.h"
#include <ctype.h>

static const NSUInteger LMLinkLongest = 4096;

static NSString *lmLinkPart(NSString *text, NSString *pattern, NSUInteger group)
{
    static NSMutableDictionary *rules;   // Links are read on the main thread, again for each part of a reply.
    if (!rules) rules = [NSMutableDictionary new];
    NSRegularExpression *rule = [rules objectForKey:pattern];
    if (!rule) {
        rule = [NSRegularExpression regularExpressionWithPattern:pattern options:NSRegularExpressionCaseInsensitive error:NULL];
        [rules setObject:rule forKey:pattern];
    }
    NSTextCheckingResult *found = [rule firstMatchInString:text options:0 range:NSMakeRange(0, [text length])];
    if (!found || [found rangeAtIndex:group].location == NSNotFound) return nil;
    return [text substringWithRange:[found rangeAtIndex:group]];
}

// Characters that are not seen, or that turn the text around them, have no place in an address.
static BOOL lmLinkHidesSomething(NSString *text)
{
    for (NSUInteger i = 0; i < [text length]; i++) {
        unichar c = [text characterAtIndex:i];
        if (c < 0x20 || (c >= 0x7f && c < 0xa0) || c == 0xad || c == 0x34f || c == 0x61c || c == 0x115f || c == 0x1160 ||
            (c >= 0x17b4 && c <= 0x17b5) || (c >= 0x180b && c <= 0x180f) || (c >= 0x200b && c <= 0x200f) ||
            (c >= 0x2028 && c <= 0x202e) || (c >= 0x2060 && c <= 0x206f) || c == 0x3164 || c == 0xfeff || c == 0xffa0 ||
            (c >= 0xfff0 && c <= 0xfffb) || (c == 0xdb40)) return YES;
    }
    return NO;
}

// Whatever has no place in an address as its bytes, so that what is shown is what is opened.
static NSString *lmLinkEscape(NSString *text)
{
    NSMutableString *out = [NSMutableString string];
    for (const unsigned char *c = (const unsigned char *)[text UTF8String]; c && *c; c++) {
        if (*c > 0x20 && *c < 0x7f && !strchr("\"<>\\^`{|}", *c)) [out appendFormat:@"%c", *c];
        else [out appendFormat:@"%%%02X", *c];
    }
    return out;
}

static NSString *lmLinkUnescape(NSString *text)
{
    const char *from = [text UTF8String];
    NSMutableData *bytes = [NSMutableData data];
    for (; from && *from; from++) {
        char c = *from;
        if (c == '%' && isxdigit((unsigned char)from[1]) && isxdigit((unsigned char)from[2])) {
            char pair[3] = { from[1], from[2], 0 };
            c = (char)strtol(pair, NULL, 16);
            from += 2;
        }
        [bytes appendBytes:&c length:1];
    }
    return [[[NSString alloc] initWithData:bytes encoding:NSUTF8StringEncoding] autorelease] ?: text;
}

// Control characters, in the text or in its bytes. Bytes that are no text are read as such by some programs.
static BOOL lmLinkControls(NSString *text)
{
    if (lmLinkPart(text, @"(%[01][0-9a-f]|%7f)", 1)) return YES;
    text = lmLinkUnescape(text);
    for (NSUInteger i = 0; i < [text length]; i++) {
        unichar c = [text characterAtIndex:i];
        if (c < 0x20 || (c >= 0x7f && c < 0xa0) || c == 0x2028 || c == 0x2029) return YES;
    }
    return NO;
}

// The path with no . or .. in it, by its words alone.
static NSString *lmLinkClean(NSString *path)
{
    NSMutableArray *parts = [NSMutableArray array];
    for (NSString *part in [path componentsSeparatedByString:@"/"]) {
        if (![part length] || [part isEqual:@"."]) continue;
        if ([part isEqual:@".."]) [parts removeLastObject];
        else [parts addObject:part];
    }
    return [@"/" stringByAppendingString:[parts componentsJoinedByString:@"/"]];
}

@implementation LMLink

- (void)dealloc
{
    [address release]; [path release]; [host release]; [user release]; [folder release]; [reason release];
    [super dealloc];
}

- (LMLinkKind)kind { return kind; }
- (NSString *)address { return address; }
- (NSString *)path { return path; }
- (NSInteger)line { return line; }
- (NSString *)host { return host; }
- (NSString *)reason { return reason; }

- (LMLink *)refuse:(NSString *)why
{
    kind = LMLinkRefused;
    [reason release];
    reason = [why copy];
    return self;
}

- (LMLink *)readWeb:(NSString *)written
{
    [address release];
    address = [lmLinkEscape(written) copy];
    if ([written rangeOfString:@"\\"].location != NSNotFound)
        return [self refuse:@"This address is written in a way that programs read differently."];
    NSString *authority = lmLinkPart(written, @"^https?://([^/?#]*)", 1);
    NSRange at = [authority rangeOfString:@"@" options:NSBackwardsSearch];
    if (at.location != NSNotFound) {
        user = [[authority substringToIndex:at.location] copy];
        authority = [authority substringFromIndex:NSMaxRange(at)];
    }
    NSString *name = lmLinkPart(authority ?: @"", @"^(\\[[0-9a-f:.]+\\]|[^:\\[\\]]+)(?::[0-9]{0,5})?$", 1);
    if (![name length]) return [self refuse:@"This address names no site."];
    host = [[name lowercaseString] copy];
    kind = LMLinkWeb;
    return self;
}

- (LMLink *)readFile:(NSString *)written decoded:(BOOL)decoded
{
    // sidebar.py:42, sidebar.py:42:7, sidebar.py:42-50, sidebar.py#L42 and sidebar.py#L42-L50.
    NSString *ending = lmLinkPart(written, @"((?::|#L?)([0-9]{1,7})(?:[:-]L?[0-9]{1,7}|C[0-9]{1,7}(?:-L[0-9]{1,7}C[0-9]{1,7})?)?)$", 1);
    if ([ending length] && [ending length] < [written length]) {
        line = [lmLinkPart(ending, @"([0-9]+)", 1) integerValue];
        written = [written substringToIndex:[written length] - [ending length]];
    } else {
        // Part of a document, such as README.md#install.
        NSString *part = lmLinkPart(written, @"\\.[a-z0-9]{1,8}(#[^/#]*)$", 1);
        if (part) written = [written substringToIndex:[written length] - [part length]];
    }
    if (!decoded) written = lmLinkUnescape(written);
    if (![written length] || lmLinkHidesSomething(written)) return [self refuse:@"This link has hidden characters in it."];
    NSString *full = [written isEqual:@"~"] ? NSHomeDirectory()
        : [written hasPrefix:@"~/"] ? [NSHomeDirectory() stringByAppendingPathComponent:[written substringFromIndex:2]]
        : [written hasPrefix:@"/"] ? written
        : [folder length] ? [NSString stringWithFormat:@"%@/%@", folder, written] : nil;
    if (!full) return [self refuse:[NSString stringWithFormat:@"There is no folder here to look for “%@” in.", written]];
    path = [lmLinkClean(full) copy];
    [address release];
    address = [(line ? [NSString stringWithFormat:@"%@:%ld", path, (long)line] : path) copy];
    kind = LMLinkFile;
    return self;
}

static NSArray *LMMailPeople(void) { return [NSArray arrayWithObjects:@"to", @"cc", @"bcc", nil]; }

// What a mail address fills in, as (name, value), read as Mail reads it: the address before the
// question mark first, then each field.
- (NSArray *)mailFields
{
    NSMutableArray *fields = [NSMutableArray array];
    NSString *who = lmLinkUnescape(lmLinkPart(address, @"^mailto:([^?]*)", 1) ?: @"");
    [fields addObject:[NSArray arrayWithObjects:@"to", who, nil]];
    for (NSString *pair in [(lmLinkPart(address, @"^mailto:[^?]*\\?(.*)$", 1) ?: @"") componentsSeparatedByString:@"&"]) {
        NSRange equal = [pair rangeOfString:@"="];
        if (equal.location == NSNotFound) continue;
        NSString *name = [[lmLinkUnescape([pair substringToIndex:equal.location]) stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
        [fields addObject:[NSArray arrayWithObjects:name, lmLinkUnescape([pair substringFromIndex:NSMaxRange(equal)]), nil]];
    }
    return fields;
}

// One address and nothing else.
- (BOOL)isPlainMail
{
    return kind == LMLinkMail && lmLinkPart(address, @"^mailto:([^?]*)$", 1) &&
        lmLinkPart(lmLinkUnescape(address), @"^mailto:([^\\s@,;<>()\\[\\]\"\\\\?&]+@[^\\s@,;<>()\\[\\]\"\\\\?&]+)$", 1);
}

- (LMLink *)read:(NSString *)written
{
    written = [written stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    address = [lmLinkEscape([written length] > LMLinkLongest ? [written substringToIndex:LMLinkLongest] : written ?: @"") copy];
    if (![written length]) return [self refuse:@"This link leads nowhere."];
    if ([written length] > LMLinkLongest) return [self refuse:@"This address is too long to be shown whole."];
    if (lmLinkHidesSomething(written)) return [self refuse:@"This address has hidden characters in it."];
    if ([written hasPrefix:@"#"]) return [self refuse:@"This link leads to a part of a page that is not here."];
    NSString *scheme = [lmLinkPart(written, @"^([a-z][a-z0-9+.-]*):", 1) lowercaseString];
    // sidebar.py:42 has the form of an address with a scheme, and is a file.
    if (scheme && lmLinkPart(written, @"^[^:/]*(:[0-9]+(?:[:-][0-9]+)?)$", 1) &&
        ![[NSArray arrayWithObjects:@"tel", @"sms", @"callto", @"fax", nil] containsObject:scheme]) scheme = nil;
    if ([scheme isEqual:@"http"] || [scheme isEqual:@"https"]) return [self readWeb:written];
    if (!scheme && [[written lowercaseString] hasPrefix:@"www."])
        return [self readWeb:[@"https://" stringByAppendingString:written]];
    if ([scheme isEqual:@"mailto"]) {
        if (!lmLinkPart(written, @"^mailto:([^?]*[^?@\\s]@[^?@\\s]+)", 1)) return [self refuse:@"This link names nobody to write to."];
        // Nothing that is filled in may break out of its line. Only a message has lines.
        BOOL controls = lmLinkControls(lmLinkPart(address, @"^mailto:([^?]*)", 1));
        for (NSString *pair in [(lmLinkPart(address, @"^mailto:[^?]*\\?(.*)$", 1) ?: @"") componentsSeparatedByString:@"&"]) {
            NSRange equal = [pair rangeOfString:@"="];
            NSString *name = equal.location == NSNotFound ? pair : [pair substringToIndex:equal.location];
            NSString *value = equal.location == NSNotFound ? @"" : [pair substringFromIndex:NSMaxRange(equal)];
            if ([[lmLinkUnescape(name) lowercaseString] isEqual:@"body"])
                for (NSString *end in [NSArray arrayWithObjects:@"%0D", @"%0A", nil])
                    value = [value stringByReplacingOccurrencesOfString:end withString:@"" options:NSCaseInsensitiveSearch range:NSMakeRange(0, [value length])];
            controls = controls || lmLinkControls(name) || lmLinkControls(value);
        }
        if (controls) return [self refuse:@"This address has hidden characters in it."];
        for (NSArray *field in [self mailFields]) {
            if (lmLinkHidesSomething([field objectAtIndex:0]) ||
                ([LMMailPeople() containsObject:[field objectAtIndex:0]] && lmLinkHidesSomething([field objectAtIndex:1])))
                return [self refuse:@"This address has hidden characters in it."];
            if ([[field objectAtIndex:0] hasPrefix:@"attach"]) return [self refuse:@"This link would add a file of yours to a message."];
        }
        kind = LMLinkMail;
        return self;
    }
    if ([scheme isEqual:@"file"]) {
        NSString *local = lmLinkPart(written, @"^file:(?://(?:localhost)?)?(/.*)$", 1);
        if (!local || [local hasPrefix:@"//"]) return [self refuse:@"This file is on another computer."];
        return [self readFile:local decoded:NO];
    }
    if (scheme) return [self refuse:[NSString stringWithFormat:@"Links that begin with “%@:” are not opened from here.", scheme]];
    return [self readFile:written decoded:NO];
}

+ (LMLink *)linkTo:(NSString *)written from:(NSString *)folder
{
    LMLink *link = [[LMLink new] autorelease];
    link->folder = [folder copy];
    return [link read:written];
}

+ (LMLink *)placeNamed:(NSString *)text from:(NSString *)folder
{
    if ([text length] < 3 || [text length] > 1024 || lmLinkHidesSomething(text)) return nil;
    // A folder in the way, or an ending: `main` and `width` are words.
    if (!lmLinkPart(text, @"^(~?/|[^\\s:*?\"<>|=(){}\\[\\]$]*(/|\\.[a-z0-9_]{1,12}(?=$|:|#)))", 1)) return nil;
    if (lmLinkPart(text, @"^([a-z][a-z0-9+.-]*:(?![0-9]))", 1) || lmLinkPart(text, @"([\\n\\t*?\"<>|]|//| -)", 1)) return nil;
    if ([text hasPrefix:@"//"] || [text isEqual:@"/"]) return nil;
    LMLink *link = [[LMLink new] autorelease];
    link->folder = [folder copy];
    [link readFile:text decoded:YES];
    return link->kind == LMLinkFile ? link : nil;
}

- (NSString *)destination
{
    if (kind == LMLinkMail) {
        if ([self isPlainMail]) return [@"New message to " stringByAppendingString:lmLinkUnescape([address substringFromIndex:7])];
        NSMutableArray *lines = [NSMutableArray array], *others = [NSMutableArray array];
        BOOL subject = NO, body = NO;
        for (NSArray *field in [self mailFields]) {
            NSString *name = [field objectAtIndex:0], *value = [field objectAtIndex:1];
            if (![value length]) continue;
            if ([name isEqual:@"subject"]) subject = YES;
            else if ([name isEqual:@"body"]) body = YES;
            else if (![LMMailPeople() containsObject:name]) [others addObject:name];
        }
        for (NSString *name in LMMailPeople())
            for (NSArray *field in [self mailFields])
                if ([name isEqual:[field objectAtIndex:0]] && [[field objectAtIndex:1] length])
                    [lines addObject:[NSString stringWithFormat:@"%@: %@", [name capitalizedString], [field objectAtIndex:1]]];
        if (subject) [lines addObject:@"The subject is already written."];
        if (body) [lines addObject:@"The message is already written."];
        if ([others count]) [lines addObject:[@"It also sets: " stringByAppendingString:[others componentsJoinedByString:@", "]]];
        return [lines componentsJoinedByString:@"\n"];
    }
    if (kind != LMLinkFile) return address;
    NSString *shown = path, *home = NSHomeDirectory();
    if ([folder length] > 1 && [path hasPrefix:[lmLinkClean(folder) stringByAppendingString:@"/"]])
        shown = [path substringFromIndex:[lmLinkClean(folder) length] + 1];
    else if ([path isEqual:home]) shown = @"~";
    else if ([path hasPrefix:[home stringByAppendingString:@"/"]])
        shown = [@"~" stringByAppendingString:[path substringFromIndex:[home length]]];
    return line ? [NSString stringWithFormat:@"%@, line %ld", shown, (long)line] : shown;
}

// A web address as two spellings of the same one agree: scheme, host, port, path and query. The part of the
// page is left out. nil when it is none, or has a name before the host.
static NSString *lmLinkNormal(NSString *address)
{
    NSString *const rule = @"^(https?)://(\\[[0-9a-f:.]+\\]|[^/?#@:\\[\\]]+)(?::([0-9]*))?(/[^?#]*)?(\\?[^#]*)?(?:#.*)?$";
    NSString *scheme = [lmLinkPart(address, rule, 1) lowercaseString], *host = [lmLinkPart(address, rule, 2) lowercaseString];
    if (!scheme || !host) return nil;
    while ([host hasSuffix:@"."]) host = [host substringToIndex:[host length] - 1];
    NSInteger port = [lmLinkPart(address, rule, 3) integerValue], usual = [scheme isEqual:@"https"] ? 443 : 80;
    // Letters, digits and -._~ may be written as bytes and mean the same.
    NSMutableString *rest = [NSMutableString string];
    for (const char *c = [[NSString stringWithFormat:@"%@%@", lmLinkPart(address, rule, 4) ?: @"/", lmLinkPart(address, rule, 5) ?: @""] UTF8String]; *c; c++) {
        if (*c != '%' || !isxdigit((unsigned char)c[1]) || !isxdigit((unsigned char)c[2])) { [rest appendFormat:@"%c", *c]; continue; }
        char pair[3] = { c[1], c[2], 0 };
        int byte = (int)strtol(pair, NULL, 16);
        if (byte < 0x80 && (isalnum(byte) || strchr("-._~", byte))) [rest appendFormat:@"%c", byte];
        else [rest appendFormat:@"%%%02X", byte];
        c += 2;
    }
    NSRange query = [rest rangeOfString:@"?"];
    NSString *asked = query.location == NSNotFound ? @"" : [rest substringFromIndex:query.location];
    NSArray *steps = [(query.location == NSNotFound ? rest : [rest substringToIndex:query.location]) componentsSeparatedByString:@"/"];
    NSMutableArray *path = [NSMutableArray array];
    for (NSUInteger i = 1; i < [steps count]; i++) {
        NSString *step = [steps objectAtIndex:i];
        BOOL up = [step isEqual:@".."], last = i + 1 == [steps count];
        if (up) [path removeLastObject];
        if (!up && ![step isEqual:@"."]) [path addObject:step];
        else if (last) [path addObject:@""];
    }
    return [NSString stringWithFormat:@"%@://%@%@/%@%@", scheme, host, port && port != usual ? [NSString stringWithFormat:@":%ld", (long)port] : @"",
        [path componentsJoinedByString:@"/"], asked];
}

// Endings that files have. What ends in one is a file's name also where it could be a site's, such as setup.py.
static NSString *const lmLinkFiles =
    @"^(py|pyi|ipynb|md|rst|sh|bat|ps1|rs|pl|pm|js|mjs|ts|tsx|jsx|vue|json|jsonl|txt|rtf|tex|html?|css|scss|m|mm|h|hpp|c|cc|cpp|"
    @"inc|go|rb|java|kt|cs|lua|php|sql|swift|toml|ya?ml|ini|cfg|conf|log|xml|plist|gorm|svg|png|jpe?g|gif|webp|pdf|docx?|xlsx?|pptx?|"
    @"od[tsp]|csv|tsv|diff|patch|lock|service|desktop|zip|gz|xz|bz2|zst|tar|7z|deb|rpm|iso|whl|app|so|in|am|ac|mk|mp[34]|webm|mkv|"
    @"ogg|flac|wav|srt)$";

// The name of a file at the end of a path or an address: its ending, without a line. nil when it has none.
static NSString *lmLinkEnding(NSString *text)
{
    NSString *ending = lmLinkPart(text, @"(?:^|/)[^/?#]*[^/?#.]\\.([a-z0-9]{1,8})(?::[0-9]+(?:[:-][0-9]+)?|#L?[0-9][^/]*)?$", 1);
    return ending && lmLinkPart(ending, lmLinkFiles, 1) ? ending : nil;
}

// Whether a word looks like a place: an address, a host, a path, or a name with any ending. `alone`: it is all of
// the link's words. `call`: it stands before brackets, as Thread.run() does.
- (BOOL)isClaimedBy:(NSString *)word alone:(BOOL)alone call:(BOOL)call
{
    if (lmLinkPart(word, @"^([a-z][a-z0-9+.-]*://|mailto:|file:|www\\..)", 1)) return YES;
    if (lmLinkPart(word, @"^([^@/:]+@[^@/:]*[a-z][^@/:]*)$", 1)) return YES;                       // jo@example.org, not react@18
    if (lmLinkPart(word, @"^((?:~|\\.\\.?)?/[^/]|[a-z]:[/\\\\]|[^/]+(?:/[^/]+)*/$)", 1)) return YES;   // /srv/x, ~/x, ./x, C:\x and src/
    if (lmLinkPart(word, @"^((?:localhost|[0-9]{1,3}(?:\\.[0-9]{1,3}){3})(?::[0-9]+)?(?:/.*)?)$", 1)) return YES;
    if (lmLinkPart(word, @"^((?=.*[0-9])[0-9a-f:]*::[0-9a-f:]*(?:\\]:[0-9]+)?(?:/.*)?)$", 1)) return YES;  // ::1
    if (kind == LMLinkFile) {   // A line of this very file, whatever it is called: Makefile:4
        LMLink *said = [LMLink linkTo:word from:folder];
        if ([said line] && [[[said path] lastPathComponent] isEqual:[path lastPathComponent]]) return YES;
    }
    // 10 a.m., 2.10.4, v1.2-rc1 and 3.5mm are no names.
    if (lmLinkPart(word, @"^(e\\.g|i\\.e|a\\.m|p\\.m|u\\.s|u\\.k|u\\.n|e\\.u|ph\\.d)$", 1)) return NO;
    if (lmLinkEnding(word)) return YES;                                                            // src/safe.py
    if (lmLinkPart(word, @"^([^a-z0-9]*v?[0-9]+(?:[.,][0-9]+)+[^./]*)$", 1)) return NO;
    if (call) return lmLinkPart(word, @"\\.(com|org|net|edu|gov|mil|info|biz)$", 1) != nil;
    if (lmLinkPart(word, @"^(\\.(?!net$)[a-z_][^/]*)$", 1)) return YES;                              // .env
    if (lmLinkPart(word, @"^[^/:?#@]+\\.([\\p{L}\\p{N}][^/:?#@.]*)(?::[0-9]+(?:[:-][0-9]+)?)?(?:[/?#].*)?$", 1)) return YES;   // report.xyz, example.org/account
    if (lmLinkPart(word, @"/[^/?#]*[^/?#.]\\.([\\p{L}\\p{N}][^/:?#.]*)(?::[0-9]+(?:[:-][0-9]+)?)?$", 1)) return YES;  // src/data.xyz
    // src/safe is a path when nothing else is said, and TCP/IP and 24/7 are not.
    return alone && [word rangeOfString:@"/"].location != NSNotFound && (kind == LMLinkFile || ![word isEqual:[word uppercaseString]]);
}

// Whether a word names exactly the place this leads to. Shorter names count for these alone:
//  - a file or a folder by its name: sidebar.py for src/sidebar.py. A line that is said has to be the link's.
//  - a file of the web by its name, and a project by its owner's and its own: README.md, lumen/desktop
//  - a site by its host, for its first page over https: example.org for https://example.org/
//  - this computer without its scheme: localhost:3000 for http://localhost:3000/
- (BOOL)isNamedBy:(NSString *)word
{
    if (kind == LMLinkMail) {
        NSString *who = lmLinkUnescape(lmLinkPart(address, @"^mailto:([^?]*)", 1) ?: @"");
        return [who caseInsensitiveCompare:lmLinkPart(word, @"^mailto:(.+)$", 1) ?: word] == NSOrderedSame;
    }
    if (kind == LMLinkFile) {
        for (LMLink *said in [NSArray arrayWithObjects:[LMLink linkTo:word from:folder], [LMLink placeNamed:word from:folder], nil])
            if ([[said path] isEqual:path] && (![said line] || [said line] == line)) return YES;
        NSString *name = [word hasSuffix:@"/"] ? [word substringToIndex:[word length] - 1] : word;
        if (![name length] || [name rangeOfString:@"/"].location != NSNotFound) return NO;
        LMLink *said = [LMLink linkTo:name from:@"/"];
        return [name isEqual:[path lastPathComponent]] || ((![said line] || [said line] == line) &&
            [[said path] isEqual:[@"/" stringByAppendingString:[path lastPathComponent]]]);
    }
    NSString *here = lmLinkNormal(address);
    if (!lmLinkPart(word, @"^(https?://)", 1)) {
        if (lmLinkPart(word, @"^((?:localhost|127\\.0\\.0\\.1):[0-9]+(?:/.*)?)$", 1) &&
            [here isEqual:lmLinkNormal(lmLinkEscape([@"http://" stringByAppendingString:word]))]) return YES;
        NSString *way = lmLinkUnescape(lmLinkPart(address, @"^https?://[^/?#]*(/[^?#]*)", 1) ?: @"");
        BOOL slash = [word rangeOfString:@"/"].location != NSNotFound;
        if ((slash ? !lmLinkPart(word, @"^(/|[^/]*\\.)", 1) && !lmLinkPart(word, @"(\\.[^/]*)$", 1) : lmLinkEnding(word) != nil) &&
            [way hasSuffix:[@"/" stringByAppendingString:word]]) return YES;
        word = [@"https://" stringByAppendingString:word];
    }
    return here && [here isEqual:lmLinkNormal(lmLinkEscape(word))];
}

- (NSString *)warningForText:(NSString *)text
{
    if (kind == LMLinkRefused) return nil;
    if (user) return [NSString stringWithFormat:@"This address begins with “%@”, but it leads to %@.",
                                                lmLinkHidesSomething(user) ? @"a name" : user, host];
    for (NSUInteger i = 0; i < [host length]; i++)
        if ([host characterAtIndex:i] > 0x7e)
            return @"The name of this site has letters that can be mistaken for others.";
    if (host && [[@"." stringByAppendingString:host] rangeOfString:@".xn--"].location != NSNotFound)
        return @"The name of this site has letters that can be mistaken for others.";

    // What the words themselves claim. One that reads as an address or a path has to name this very place.
    NSCharacterSet *space = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSCharacterSet *around = [NSCharacterSet characterSetWithCharactersInString:@"\"'“”‘’«»<>()[]{},;!…"];
    NSString *all = [text stringByTrimmingCharactersInSet:space];
    NSArray *words = [self isNamedBy:all] ? [NSArray array] : [all componentsSeparatedByCharactersInSet:space];
    for (NSString *each in words) {
        // What stands around it in a sentence is not part of it, but an address may end in a bracket.
        NSUInteger first = 0;
        while (first < [each length] && [around characterIsMember:[each characterAtIndex:first]]) first++;
        NSString *word = [each substringFromIndex:first];
        BOOL named = [self isNamedBy:each] || [self isNamedBy:word];
        while (!named && [word length] && ([around characterIsMember:[word characterAtIndex:[word length] - 1]] ||
               [word hasSuffix:@"."] || [word hasSuffix:@":"])) {
            word = [word substringToIndex:[word length] - 1];
            named = [self isNamedBy:word];
        }
        BOOL call = lmLinkPart(each, @"^([^()/]+\\([^()/.]*\\)[^()/]*)$", 1) != nil;
        if (call) word = lmLinkPart(word, @"^([^()]+)", 1) ?: word;
        if (named || ![word length] || ![self isClaimedBy:word alone:[each isEqual:all] call:call]) continue;
        NSString *there = kind == LMLinkMail ? lmLinkUnescape(lmLinkPart(address, @"^mailto:([^?]*)", 1) ?: @"") :
            kind == LMLinkFile ? [self destination] : host;
        NSString *said = kind == LMLinkWeb ? lmLinkNormal(lmLinkEscape(lmLinkPart(word, @"^(https?://)", 1) ? word
            : [@"https://" stringByAppendingString:word])) : nil;
        if (said) {
            // The same site, but another page of it or another way to it.
            NSString *const start = @"^(https?://[^/]*)", *const site = @"^https?://(\\[[^/]*\\]|[^/:]*)";
            NSString *here = lmLinkNormal(address);
            if ([lmLinkPart(here, start, 1) isEqual:lmLinkPart(said, start, 1)]) there = [@"another page of " stringByAppendingString:host];
            else if ([lmLinkPart(here, site, 1) isEqual:lmLinkPart(said, site, 1)]) there = lmLinkPart(here, start, 1);
        }
        return [NSString stringWithFormat:@"The link says “%@”, but it leads to %@.", word, there];
    }
    if (kind == LMLinkMail && ![self isPlainMail]) return @"This link fills in more than an address.";
    return nil;
}

- (BOOL)openAddress
{
    if (kind != LMLinkWeb && kind != LMLinkMail) return NO;
    // The session's own opener asks for an app when none is chosen yet.
    NSString *opener = @"/usr/lib/lumenstep/bin/xdg-open";
    if (![[NSFileManager defaultManager] isExecutableFileAtPath:opener]) opener = @"/usr/bin/xdg-open";
    @try {
        [NSTask launchedTaskWithLaunchPath:opener arguments:[NSArray arrayWithObject:address]];
        return YES;
    } @catch (NSException *problem) {
        NSLog(@"LumenLink: %@ did not start: %@", opener, problem);
        return NO;
    }
}

@end
