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
        NSString *who = lmLinkUnescape(lmLinkPart(address, @"^mailto:([^?]*)", 1) ?: @"");
        return lmLinkHidesSomething(who) ? address : [@"New message to " stringByAppendingString:who];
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

static NSString *lmLinkSite(NSString *host)
{
    host = [host lowercaseString];
    while ([host hasSuffix:@"."]) host = [host substringToIndex:[host length] - 1];
    return [host hasPrefix:@"www."] ? [host substringFromIndex:4] : host;
}

static NSString *lmLinkBare(NSString *address)
{
    return [lmLinkPart(address, @"^https?://(?:www\\.)?(.*?)/?$", 1) ?: address lowercaseString];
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

    // What the text itself claims: every word of it that reads as an address.
    static NSString *const files =
        @"^(py|pyi|md|sh|rs|pl|pm|js|mjs|ts|tsx|jsx|json|txt|html?|css|m|mm|h|hpp|c|cc|cpp|inc|go|rb|java|kt|cs|lua|toml|ya?ml|"
        @"ini|cfg|conf|log|xml|svg|png|jpe?g|gif|webp|pdf|csv|tsv|diff|patch|lock|service|desktop|zip|gz|deb|app|so|in|am|ac|mk)$";
    NSCharacterSet *around = [NSCharacterSet characterSetWithCharactersInString:@"\"'“”‘’«»<>()[]{},;!…"];
    for (NSString *each in [text componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]) {
        NSString *word = [each stringByTrimmingCharactersInSet:around];
        while ([word hasSuffix:@"."] || [word hasSuffix:@":"]) word = [word substringToIndex:[word length] - 1];
        NSString *shown = lmLinkPart(word, @"^mailto:(.+)$", 1) ?: word;
        NSString *letter = lmLinkPart(shown, @"^([^@/:]+@[^@/:]+\\.[^@/:]+)$", 1);
        if (letter) {
            NSString *who = lmLinkUnescape(lmLinkPart(address, @"^mailto:([^?]*)", 1) ?: @"");
            if ([who caseInsensitiveCompare:letter] == NSOrderedSame) continue;
            return [NSString stringWithFormat:@"The link says “%@”, but it leads to %@.", word, kind == LMLinkMail ? who : host ?: [self destination]];
        }
        NSString *scheme = lmLinkPart(word, @"^([a-z][a-z0-9+.-]*)://", 1);
        NSString *site = lmLinkPart(word, @"^(?:[a-z][a-z0-9+.-]*://)?(?:[^/@]*@)?([^/:?#@]+\\.[^/:?#@.]{2,})(?::[0-9]+)?(?:[/?#].*)?$", 1);
        if (!site) continue;
        BOOL www = [[site lowercaseString] hasPrefix:@"www."];
        BOOL more = [word rangeOfString:[site stringByAppendingString:@"/"]].location != NSNotFound;
        NSString *last = [[site componentsSeparatedByString:@"."] lastObject];
        if (!scheme && !www && (kind == LMLinkFile || (!more && lmLinkPart(last, files, 1)) || lmLinkPart(last, @"^([0-9]+)$", 1))) continue;
        if (host && [lmLinkSite(site) isEqual:lmLinkSite(host)]) {
            // The same site, but another page than the one written out in full.
            NSString *whole = lmLinkEscape(scheme ? word : [@"https://" stringByAppendingString:word]);
            if (!more || [lmLinkBare(address) hasPrefix:lmLinkBare(whole)]) continue;
            return [NSString stringWithFormat:@"The link says “%@”, but it leads to another page of %@.", word, host];
        }
        return [NSString stringWithFormat:@"The link says “%@”, but it leads to %@.", word,
                kind == LMLinkWeb ? host : [self destination]];
    }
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
