// SPDX-License-Identifier: GPL-2.0-or-later
#import "LMailCore.h"
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

static const NSUInteger LMailBodyLimit = 32000;
static const NSUInteger LMailFieldLimit = 512;

NSString *LMailString(id value) {
    if ([value isKindOfClass:[NSString class]]) return value;
    if ([value isKindOfClass:[NSNumber class]]) return [value stringValue];
    return @"";
}

BOOL LMailBool(id value) {
    if ([value respondsToSelector:@selector(boolValue)] && ![value isKindOfClass:[NSNull class]]) return [value boolValue];
    return NO;
}

long long LMailNumber(id value) {
    if ([value isKindOfClass:[NSNumber class]] || [value isKindOfClass:[NSString class]]) return [value longLongValue];
    return 0;
}

static NSString *trim(NSString *s) {
    return [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

NSString *LMailDisplayName(NSString *sender) {
    NSString *s = trim(sender);
    NSRange lt = [s rangeOfString:@"<" options:NSBackwardsSearch];
    if (lt.location != NSNotFound && [s hasSuffix:@">"]) {
        NSString *name = trim([s substringToIndex:lt.location]);
        name = [name stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"\"'"]];
        if ([name length]) return name;
        return [s substringWithRange:NSMakeRange(lt.location + 1, [s length] - lt.location - 2)];
    }
    return s;
}

static BOOL validAddress(NSString *a) {
    NSUInteger n = [a length];
    NSRange at = [a rangeOfString:@"@" options:NSBackwardsSearch];
    if (n > 254 || at.location == NSNotFound || at.location == 0 || at.location + 1 >= n) return NO;
    NSCharacterSet *local = [NSCharacterSet characterSetWithCharactersInString:
        @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._%+'-"];
    NSCharacterSet *domainSet = [NSCharacterSet characterSetWithCharactersInString:
        @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-"];
    NSString *l = [a substringToIndex:at.location], *d = [a substringFromIndex:at.location + 1];
    if ([[l stringByTrimmingCharactersInSet:local] length] || [[d stringByTrimmingCharactersInSet:domainSet] length]) return NO;
    NSRange dot = [d rangeOfString:@"." options:NSBackwardsSearch];
    if (dot.location == NSNotFound || dot.location == 0) return NO;
    NSString *tld = [d substringFromIndex:dot.location + 1];
    NSCharacterSet *alpha = [NSCharacterSet characterSetWithCharactersInString:
        @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"];
    return [tld length] >= 2 && ![[tld stringByTrimmingCharactersInSet:alpha] length];
}

NSString *LMailRecipient(NSString *field, NSString **problem) {
    NSString *s = trim(field);
    if (![s length]) { if (problem) *problem = @"Add a recipient."; return nil; }
    NSString *candidate = s;
    NSRange lt = [s rangeOfString:@"<" options:NSBackwardsSearch];
    if (lt.location != NSNotFound) {
        if (![s hasSuffix:@">"]) { if (problem) *problem = @"Check the recipient address."; return nil; }
        candidate = [s substringWithRange:NSMakeRange(lt.location + 1, [s length] - lt.location - 2)];
        NSString *name = [s substringToIndex:lt.location];
        if ([name rangeOfString:@","].location != NSNotFound || [name rangeOfString:@";"].location != NSNotFound) {
            if (problem) *problem = @"Send to one recipient at a time.";
            return nil;
        }
    } else if ([s rangeOfString:@","].location != NSNotFound || [s rangeOfString:@";"].location != NSNotFound ||
               [s rangeOfString:@" "].location != NSNotFound) {
        if (problem) *problem = @"Send to one recipient at a time.";
        return nil;
    }
    candidate = trim(candidate);
    if (!validAddress(candidate)) { if (problem) *problem = @"That doesn’t look like an email address."; return nil; }
    return candidate;
}

static NSString *cleanText(NSString *text, BOOL multiline) {
    NSMutableString *out = [NSMutableString stringWithCapacity:[text length]];
    NSString *norm = [[text stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"]
        stringByReplacingOccurrencesOfString:@"\r" withString:@"\n"];
    for (NSUInteger i = 0; i < [norm length]; i++) {
        unichar c = [norm characterAtIndex:i];
        if (c == '\n' || c == '\t') [out appendString:multiline ? [NSString stringWithCharacters:&c length:1] : @" "];
        else if (c < 32 || c == 127) continue;
        else [out appendString:[NSString stringWithCharacters:&c length:1]];
    }
    return out;
}

NSString *LMailPrepareSend(NSString *to, NSString *subject, NSString *body,
                           NSString **address, NSString **cleanSubject, NSString **cleanBody) {
    NSString *problem = nil;
    NSString *a = LMailRecipient(to, &problem);
    if (!a) return problem;
    NSString *s = trim(cleanText(subject ?: @"", NO));
    if ([s length] > LMailFieldLimit) return @"The subject is too long.";
    NSString *b = cleanText(body ?: @"", YES);
    if (![trim(b) length]) return @"Write a message before sending.";
    if ([b length] > LMailBodyLimit) return @"The message is too long to send (limit 32,000 characters).";
    if (address) *address = a;
    if (cleanSubject) *cleanSubject = s;
    if (cleanBody) *cleanBody = b;
    return nil;
}

NSString *LMailInitials(NSString *name) {
    NSString *n = LMailDisplayName(name);
    NSRange at = [n rangeOfString:@"@"];
    if (at.location != NSNotFound && at.location > 0) n = [n substringToIndex:at.location];
    NSMutableString *out = [NSMutableString string];
    for (NSString *word in [n componentsSeparatedByCharactersInSet:
             [NSCharacterSet characterSetWithCharactersInString:@" ._-"]]) {
        if (![word length]) continue;
        NSRange r = [word rangeOfComposedCharacterSequenceAtIndex:0];
        [out appendString:[[word substringWithRange:r] uppercaseString]];
        if ([out length] >= 2) break;
    }
    return [out length] ? (NSString *)out : @"?";
}

NSString *LMailSize(long long bytes) {
    if (bytes < 1000) return [NSString stringWithFormat:@"%lld B", bytes < 0 ? 0 : bytes];
    if (bytes < 1000000) return [NSString stringWithFormat:@"%.0f KB", bytes / 1000.0];
    if (bytes < 1000000000) return [NSString stringWithFormat:@"%.1f MB", bytes / 1000000.0];
    return [NSString stringWithFormat:@"%.1f GB", bytes / 1000000000.0];
}

static NSString *prefixed(NSString *subject, NSString *prefix) {
    NSString *s = trim(subject);
    if (![s length]) return prefix;
    NSString *lower = [s lowercaseString];
    if ([lower hasPrefix:[prefix lowercaseString]]) return s;
    return [prefix stringByAppendingString:s];
}

NSString *LMailReplySubject(NSString *subject) { return prefixed(subject, @"Re: "); }
NSString *LMailForwardSubject(NSString *subject) { return prefixed(subject, @"Fwd: "); }

NSString *LMailQuote(NSString *body, NSString *sender, NSString *date) {
    NSMutableString *out = [NSMutableString stringWithString:@"\n\n"];
    NSString *who = LMailDisplayName(sender);
    // Relative labels such as "Yesterday" don't read well after "On".
    BOOL absolute = [date rangeOfCharacterFromSet:[NSCharacterSet decimalDigitCharacterSet]].location != NSNotFound;
    if (absolute) [out appendFormat:@"On %@, %@ wrote:\n", date, [who length] ? who : @"they"];
    else [out appendFormat:@"%@ wrote:\n", [who length] ? who : @"They"];
    NSString *norm = [body stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"];
    NSArray *lines = [norm componentsSeparatedByString:@"\n"];
    NSUInteger shown = 0;
    for (NSString *line in lines) {
        if (shown++ >= 200) { [out appendString:@"> […]\n"]; break; }
        [out appendString:[line length] ? [@"> " stringByAppendingString:line] : @">"];
        [out appendString:@"\n"];
    }
    return out;
}

NSString *LMailForwardBody(NSString *body, NSString *sender, NSString *subject, NSString *date) {
    NSMutableString *out = [NSMutableString stringWithString:@"\n\n---------- Forwarded message ----------\n"];
    [out appendFormat:@"From: %@\n", sender ?: @""];
    if ([date length]) [out appendFormat:@"Date: %@\n", date];
    [out appendFormat:@"Subject: %@\n\n%@\n", subject ?: @"", body ?: @""];
    return out;
}

NSString *LMailCollapse(NSString *text) {
    NSMutableString *out = [NSMutableString string];
    BOOL space = YES;
    NSUInteger limit = MIN([text length], 600);
    for (NSUInteger i = 0; i < limit; i++) {
        unichar c = [text characterAtIndex:i];
        if (c <= ' ' || c == 0x00a0) {
            if (!space) [out appendString:@" "];
            space = YES;
        } else {
            [out appendString:[NSString stringWithCharacters:&c length:1]];
            space = NO;
        }
    }
    return trim(out);
}

NSString *LMailSafeFilename(NSString *name) {
    NSString *base = LMailString(name);
    NSRange slash = [base rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"/\\"]
                                          options:NSBackwardsSearch];
    if (slash.location != NSNotFound) base = [base substringFromIndex:slash.location + 1];
    NSMutableString *out = [NSMutableString string];
    for (NSUInteger i = 0; i < [base length]; i++) {
        unichar c = [base characterAtIndex:i];
        if (c < 32 || c == 127 || c == ':' || c == '*' || c == '?' || c == '"' || c == '<' || c == '>' || c == '|') c = '_';
        [out appendString:[NSString stringWithCharacters:&c length:1]];
    }
    NSString *s = trim(out);
    while ([s hasPrefix:@"."]) s = [s substringFromIndex:1];
    if ([s length] > 120) {
        NSString *ext = [s pathExtension];
        if ([ext length] > 12) ext = @"";
        NSString *stem = [[s stringByDeletingPathExtension] substringToIndex:MIN(100, [[s stringByDeletingPathExtension] length])];
        s = [ext length] ? [stem stringByAppendingPathExtension:ext] : stem;
    }
    return [s length] ? s : @"attachment";
}

NSString *LMailUniquePath(NSString *directory, NSString *name) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *safe = LMailSafeFilename(name), *stem = [safe stringByDeletingPathExtension], *ext = [safe pathExtension];
    NSString *path = [directory stringByAppendingPathComponent:safe];
    for (int n = 2; [fm fileExistsAtPath:path] && n < 1000; n++) {
        NSString *file = [NSString stringWithFormat:@"%@ (%d)", stem, n];
        if ([ext length]) file = [file stringByAppendingPathExtension:ext];
        path = [directory stringByAppendingPathComponent:file];
    }
    return path;
}

NSData *LMailDecodeBase64(NSString *text) {
    if (![text isKindOfClass:[NSString class]]) return nil;
    static signed char table[256];
    static BOOL ready;
    if (!ready) {
        memset(table, -1, sizeof table);
        const char *chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
        for (int i = 0; i < 64; i++) table[(unsigned char)chars[i]] = (signed char)i;
        table[(unsigned char)'-'] = 62;
        table[(unsigned char)'_'] = 63;
        ready = YES;
    }
    const char *in = [text UTF8String];
    size_t len = in ? strlen(in) : 0;
    NSMutableData *out = [NSMutableData dataWithCapacity:len / 4 * 3 + 3];
    unsigned int acc = 0;
    int bits = 0;
    for (size_t i = 0; i < len; i++) {
        unsigned char c = (unsigned char)in[i];
        if (c == '=' ) break;
        if (c == '\n' || c == '\r' || c == ' ' || c == '\t') continue;
        if (table[c] < 0) return nil;
        acc = (acc << 6) | (unsigned int)table[c];
        bits += 6;
        if (bits >= 8) {
            bits -= 8;
            unsigned char byte = (unsigned char)((acc >> bits) & 0xff);
            [out appendBytes:&byte length:1];
        }
    }
    return out;
}

NSString *LMailHome(void) {
    const char *home = getenv("HOME");
    if (home && home[0] == '/') return [NSString stringWithUTF8String:home];
    return NSHomeDirectory();
}

BOOL LMailStatusFailed(NSString *status) {
    NSString *s = [status lowercaseString];
    for (NSString *word in [NSArray arrayWithObjects:@"conflict", @"rejected", @"discarded", @"invalid",
                            @"failed", @"error", @"denied", @"offline", @"unknown", @"declined", nil]) {
        if ([s isEqual:word] || [s hasPrefix:[word stringByAppendingString:@" "]]) return YES;
    }
    return NO;
}

// ---- Draft store -----------------------------------------------------------

@implementation LMailDraftStore

+ (NSString *)defaultDirectory {
    const char *override = getenv("LUMEN_MAIL_DATA_DIR");
    NSString *base;
    if (override && override[0] == '/') base = [NSString stringWithUTF8String:override];
    else {
        const char *state = getenv("XDG_STATE_HOME");
        NSString *root = (state && state[0] == '/') ? [NSString stringWithUTF8String:state]
            : [LMailHome() stringByAppendingPathComponent:@".local/state"];
        base = [root stringByAppendingPathComponent:@"lumenstep/mail"];
    }
    return [base stringByAppendingPathComponent:@"drafts"];
}

+ (NSString *)newIdentifier {
    static unsigned counter;
    return [NSString stringWithFormat:@"%lx-%x-%x", (long)time(NULL), (unsigned)getpid(), ++counter + (unsigned)(random() & 0xff)];
}

static BOOL validIdentifier(NSString *s) {
    if (![s length] || [s length] > 64) return NO;
    NSCharacterSet *ok = [NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdef-"];
    return ![[s stringByTrimmingCharactersInSet:ok] length];
}

- (id)initWithDirectory:(NSString *)path {
    if (!(self = [super init])) return nil;
    directory = [path copy];
    return self;
}

- (void)dealloc { [directory release]; [super dealloc]; }
- (NSString *)directory { return directory; }

- (NSString *)pathFor:(NSString *)identifier {
    return [directory stringByAppendingPathComponent:[NSString stringWithFormat:@"draft-%@.json", identifier]];
}

static NSInteger newestFirst(id a, id b, void *context) {
    return [[b objectForKey:@"updated"] compare:[a objectForKey:@"updated"]];
}

- (NSArray *)allDrafts {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSMutableArray *drafts = [NSMutableArray array];
    for (NSString *file in [fm contentsOfDirectoryAtPath:directory error:NULL]) {
        if (![file hasPrefix:@"draft-"] || ![file hasSuffix:@".json"]) continue;
        NSString *path = [directory stringByAppendingPathComponent:file];
        NSDictionary *attrs = [fm attributesOfItemAtPath:path error:NULL];
        if ([[attrs objectForKey:NSFileSize] unsignedLongLongValue] > 200000) continue;
        NSData *data = [NSData dataWithContentsOfFile:path];
        id parsed = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
        if (![parsed isKindOfClass:[NSDictionary class]] || !validIdentifier([parsed objectForKey:@"id"])) continue;
        [drafts addObject:parsed];
    }
    [drafts sortUsingFunction:newestFirst context:NULL];
    return drafts;
}

- (BOOL)saveDraft:(NSDictionary *)draft {
    NSString *identifier = [draft objectForKey:@"id"];
    if (!validIdentifier(identifier)) return NO;
    BOOL empty = YES;
    for (NSString *key in [NSArray arrayWithObjects:@"to", @"subject", @"body", nil]) {
        if ([trim(LMailString([draft objectForKey:key])) length]) empty = NO;
    }
    if (empty) { [self removeDraftWithIdentifier:identifier]; return YES; }
    NSFileManager *fm = [NSFileManager defaultManager];
    NSDictionary *private = [NSDictionary dictionaryWithObject:[NSNumber numberWithInt:0700] forKey:NSFilePosixPermissions];
    if (![fm fileExistsAtPath:directory] &&
        ![fm createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:private error:NULL]) return NO;
    NSMutableDictionary *entry = [NSMutableDictionary dictionary];
    for (NSString *key in [NSArray arrayWithObjects:@"id", @"source", @"from", @"to", @"subject", @"body", nil]) {
        NSString *v = LMailString([draft objectForKey:key]);
        if ([key isEqualToString:@"body"] && [v length] > 100000) v = [v substringToIndex:100000];
        [entry setObject:v forKey:key];
    }
    [entry setObject:[NSNumber numberWithDouble:[[NSDate date] timeIntervalSince1970]] forKey:@"updated"];
    NSData *data = [NSJSONSerialization dataWithJSONObject:entry options:0 error:NULL];
    NSString *temp = [[self pathFor:identifier] stringByAppendingString:@".tmp"];
    if (!data || ![fm createFileAtPath:temp contents:data attributes:
                   [NSDictionary dictionaryWithObject:[NSNumber numberWithInt:0600] forKey:NSFilePosixPermissions]]) return NO;
    // rename() replaces atomically; NSFileManager's move would refuse an existing target.
    if (rename([temp fileSystemRepresentation], [[self pathFor:identifier] fileSystemRepresentation]) != 0) {
        [fm removeItemAtPath:temp error:NULL];
        return NO;
    }
    return YES;
}

- (void)removeDraftWithIdentifier:(NSString *)identifier {
    if (validIdentifier(identifier)) [[NSFileManager defaultManager] removeItemAtPath:[self pathFor:identifier] error:NULL];
}

@end
